/// Local-only reclamation of independent confirmed projections. Host idle
/// fence must certify coverage; no default scheduler. No canonical/remote writes.
library;
import 'dart:async';
import '../db/active_patient_cache.dart';
import '../db/local_db.dart';
import 'context.dart';
import 'entities.dart';
import 'review_note_protection.dart' show hasUnresolvedReviewNotes;
import 'independent_appointment_snapshot.dart';
import 'independent_runtime_fence.dart';
import 'selective_cache_dry_run.dart' show CacheProofReader;
import 'selective_cache_policy.dart';
import 'selective_cache_proof.dart';
import 'sparse_sync.dart';

enum IndependentCleanupStatus { removed, blocked, changed, unconfirmed, rolledBack }
typedef IndependentCleanupResult = ({IndependentCleanupStatus status,int removed});
typedef _Capture=({int mutation,int cursor,List<CacheRowRevision> rows,IndependentWriteWitness witness});

class IndependentAppointmentCleanup {
  IndependentAppointmentCleanup({required this.context,required this.readProof,
      required this.isIdle,required this.isDrained,this.hostCertified=_no});
  final SyncContext context;
  final CacheProofReader readProof;
  final bool Function() isIdle,hostCertified;
  final bool Function(SparseScope) isDrained;
  bool _busy=false;
  static bool _no()=>false;
  LocalDb get db=>context.db;
  bool _exists(String sql,[List<Object?> args=const []])=>db.queryFirst(sql,args)!=null;

  _Capture? _capture(SparseScope sparse,DateTime now,Set<CacheProtection>? Function() runtime) {
    if (context.isStaleEpoch || !context.sparseReplication || !context.independentAppointmentCache ||
        !context.replicationAdmitted || sparse.isControl || !hostCertified() ||
        !context.isOnline() || !isIdle() || !isDrained(sparse)) {
      return null;
    }
    if (hasUnresolvedReviewNotes(db)) return null;
    final protections=runtime();
    if (protections==null || protections.isNotEmpty) return null;
    final scope=(owner:sparse.ownerUid,clinic:sparse.clinicId!,patient:sparse.patientId!,generation:sparse.generation!);
    if (!appointmentSnapshotScopeCurrent(db,scope) || appointmentSnapshotSuppressed(db,scope)) return null;
    final marker=ActivePatientCache(db).activity(clinicId:scope.clinic,patientId:scope.patient);
    final mutation=marker?['last_mutation_ms'];
    if (mutation is! int || mutation<=0 || mutation>now.subtract(selectiveCacheIdleAge).millisecondsSinceEpoch) return null;
    final cursor=int.tryParse('${db.queryFirst('SELECT value FROM sync_meta WHERE key=?',[sparse.cursorKey])?['value']??''}');
    if (cursor==null || cursor<=0 || _exists('SELECT 1 FROM sync_meta WHERE key=?',[sparse.resumeKey])) return null;
    // Global conservative guards cover unknown owners/IDs in legacy queues.
    if (_exists("SELECT 1 FROM sync_queue WHERE IFNULL(status,'pending')<>'done' LIMIT 1") ||
        _exists('SELECT 1 FROM pending_uploads LIMIT 1') ||
        _exists('SELECT 1 FROM audit_events WHERE IFNULL(pushed,0)<>1 LIMIT 1') ||
        _exists("SELECT 1 FROM conflict_log WHERE local_json IS NULL OR local_json<>'null' OR resolved_to IS NULL OR resolved_to<>'remote' LIMIT 1")) {
      return null;
    }
    for(final table in syncEntities) {
      if (_exists('SELECT 1 FROM $table WHERE IFNULL(_dirty,1)<>0 LIMIT 1')) return null;
    }
    for(final table in const ['sync_meta','metadata']) {
      if (_exists("""SELECT 1 FROM $table WHERE key LIKE 'sync.sparse.write.conflict.v1.%'
        OR key LIKE 'qa.appointment.note.cas.v1.%'
        OR key LIKE 'qa.exact.clinical.note.pending.v1.%'
        OR key LIKE 'qa.exact.clinical.note.blocked.v1.%'
        OR key LIKE 'xray.upload.attempt.%'
        OR key LIKE 'xray.upload.reserved.%' OR
        (key IN ('sync.quarantine','dental_xray_pending_deletes') AND COALESCE(value,'') NOT IN ('','null','[]')) LIMIT 1""")) {
        return null;
      }
    }
    final raw=db.query('''SELECT row_id,server_seq,hlc,deleted
      FROM active_patient_appointment_snapshot WHERE $appointmentSnapshotWhere
      ORDER BY row_id LIMIT ?''',[...appointmentSnapshotArgs(scope),selectiveCacheProofMaxRows+1]);
    if(raw.isEmpty || raw.length>selectiveCacheProofMaxRows) return null;
    final revisions=<CacheRowRevision>[];
    for(final row in raw) {
      // Proof API cannot certify deleted rows. Never discard a tombstone or partial inventory.
      if (row['deleted']!=0 || row['row_id'] is! String || row['server_seq'] is! int ||
          row['hlc'] is! String || (row['server_seq'] as int)<=0 || (row['hlc'] as String).isEmpty ||
          _exists('SELECT 1 FROM appointments WHERE id=?',[row['row_id']])) {
        return null;
      }
      revisions.add((owner:scope.owner,clinic:scope.clinic,entity:'appointments',
        id:row['row_id'] as String,serverSeq:row['server_seq'] as int,hlc:row['hlc'] as String,deleted:false));
    }
    final witness=captureIndependentWriteWitness(db);
    if(witness==null) return null;
    return (mutation:mutation,cursor:cursor,rows:List.unmodifiable(revisions),witness:witness);
  }
  bool _same(List<CacheRowRevision> expected,List<CacheRowRevision>? actual)=>
      actual!=null && expected.length==actual.length && actual.toSet().length==actual.length &&
      actual.toSet().containsAll(expected);

  Future<IndependentCleanupResult> clean(SparseScope sparse,{required DateTime now,
      required Set<CacheProtection>? Function() runtimeProtections}) async {
    if(_busy || db.isInTransaction) return (status:IndependentCleanupStatus.blocked,removed:0);
    _busy=true;
    try {
      final before=db.transaction(()=>_capture(sparse,now,runtimeProtections));
      if(before==null) return (status:IndependentCleanupStatus.blocked,removed:0);
      List<CacheRowRevision>? proof;
      try {
        proof=await readProof(owner:sparse.ownerUid,clinic:sparse.clinicId!,rows:before.rows)
            .timeout(const Duration(seconds:15));
      } catch (_) {
        return (status:IndependentCleanupStatus.unconfirmed,removed:0);
      }
      if(db.isInTransaction) return (status:IndependentCleanupStatus.changed,removed:0);
      return db.transaction(() {
        final after=_capture(sparse,now,runtimeProtections);
        if(after==null || after.mutation!=before.mutation || after.cursor!=before.cursor ||
            after.witness!=before.witness ||
            !_same(before.rows,after.rows)) {
          return (status:IndependentCleanupStatus.changed,removed:0);
        }
        if(!_same(after.rows,proof)) return (status:IndependentCleanupStatus.unconfirmed,removed:0);
        final scope=(owner:sparse.ownerUid,clinic:sparse.clinicId!,patient:sparse.patientId!,generation:sparse.generation!);
        final args=appointmentSnapshotArgs(scope);
        for(final row in after.rows) {
          db.execute('''DELETE FROM active_patient_appointment_snapshot
            WHERE $appointmentSnapshotWhere AND row_id=? AND server_seq=? AND hlc=? AND deleted=0''',
            [...args,row.id,row.serverSeq,row.hlc]);
          if(db.queryFirst('SELECT changes() AS n')?['n']!=1) throw StateError('Snapshot revision changed');
        }
        db.execute('''INSERT INTO active_patient_appointment_suppressed(owner_uid,clinic_id,patient_id,generation)
          VALUES(?,?,?,?)''',args);
        // Current suppressed cursor remains; next real edit rotates and resets.
        return (status:IndependentCleanupStatus.removed,removed:after.rows.length);
      });
    } catch (_) {
      return (status:IndependentCleanupStatus.rolledBack,removed:0);
    } finally { _busy=false; }
  }
}
