/// Lifecycle-owned, bounded maintenance for independent appointment display
/// snapshots only. No default activation, canonical deletion, remote writes,
/// financial/history completeness claim, or disk-reclamation size promise.
library;

import 'dart:async';
import 'dart:convert';

import '../db/local_db.dart';
import 'context.dart';
import 'independent_appointment_cleanup.dart';
import 'selective_cache_dry_run.dart' show CacheProofReader;
import 'selective_cache_policy.dart';
import 'selective_cache_storage_size.dart';
import 'sparse_sync.dart';

/// Host must certify all consumers tolerate independent sparse snapshots,
/// own a mutually exclusive local maintenance lease, and invalidate the lease
/// when a profile opens, work starts, membership changes, or host retires.
/// An unknown runtime state is null, not an empty set. Callbacks must reflect
/// the live state synchronously, including inside the final SQLite transaction.
class IndependentMaintenanceLease {
  const IndependentMaintenanceLease({required this.isCurrent,required this.isIdle,
    required this.isDrained,required this.runtimeProtections,required this.release});
  final bool Function() isCurrent,isIdle;
  final bool Function(SparseScope) isDrained;
  final Set<CacheProtection>? Function(SparseScope) runtimeProtections;
  final void Function() release;
}

enum IndependentMaintenanceStatus { disabled, unavailable, notDue, partial, completed }
class IndependentMaintenanceResult {
  const IndependentMaintenanceResult(this.status,{this.attempted=0,this.removed=0,
    this.blocked=0,this.unconfirmed=0,this.changed=0,this.storage});
  final IndependentMaintenanceStatus status;
  final int attempted,removed,blocked,unconfirmed,changed;
  /// Whole DB family pressure only; cannot attribute physical pages to cache.
  /// Never changes minimum retention or the proof requirement.
  final CacheStoragePressure? storage;
}

typedef _Position=({int mutation,int view,String clinic,String patient,String generation});
class _Sweep {
  const _Sweep({this.lastCompleted,this.started,this.after,this.raw});
  final int? lastCompleted,started;
  final _Position? after;
  final String? raw;

  static _Sweep decode(Row? row,String owner) {
    if(row==null) return const _Sweep();
    if(row['user_id']!=owner || row['value'] is! String) {
      throw const FormatException('Invalid maintenance owner');
    }
    final raw=row['value'] as String;
    final value=jsonDecode(raw);
    if(value is! Map || value.length!=4 || value['version']!=1 ||
        !value.containsKey('completed') || !value.containsKey('started') || !value.containsKey('after')) {
      throw const FormatException('Invalid maintenance state');
    }
    int? time(String key) {
      final t=value[key];
      if(t==null) return null;
      if(t is! int || t<=0) throw const FormatException('Invalid maintenance time');
      return t;
    }
    final completed=time('completed'),started=time('started');
    final cursor=value['after'];
    _Position? after;
    if(cursor!=null) {
      if(cursor is! List || cursor.length!=5 || cursor[0] is! int || cursor[1] is! int ||
          (cursor[0] as int)<=0 || (cursor[1] as int)<0 ||
          cursor.skip(2).any((v)=>v is! String || v.isEmpty || v.trim()!=v)) {
        throw const FormatException('Invalid maintenance position');
      }
      after=(mutation:cursor[0] as int,view:cursor[1] as int,clinic:cursor[2] as String,
        patient:cursor[3] as String,generation:cursor[4] as String);
    }
    if((started==null && after!=null) || (completed!=null && started!=null && started<completed)) {
      throw const FormatException('Invalid sweep ordering');
    }
    return _Sweep(lastCompleted:completed,started:started,after:after,raw:raw);
  }
  String get encoded=>jsonEncode({'version':1,'completed':lastCompleted,'started':started,
    'after':after==null?null:[after!.mutation,after!.view,after!.clinic,after!.patient,after!.generation]});
}

/// Explicitly enabled host coordinator. `start` checks immediately (startup)
/// and then at a low-priority cadence; `runDue` can also be called on resume or
/// reconnect. At most one bounded round is in flight per instance. Durable
/// owner-bound inspection progress survives restart, including partial sweeps.
class IndependentAppointmentMaintenance {
  IndependentAppointmentMaintenance({required this.context,required this.readProof,
    required this.acquireLease,this.enabled=false,this.maxScopes=4,
    this.checkInterval=selectiveCacheCheckInterval,this.pollInterval=const Duration(minutes:15),
    this.targetBytes=selectiveCacheTargetBytes,DateTime Function()? clock})
    : clock=clock??DateTime.now {
    if(maxScopes<1 || maxScopes>8 || checkInterval<selectiveCacheCheckInterval ||
        pollInterval<const Duration(minutes:1) || targetBytes<=0) {
      throw ArgumentError('Invalid independent maintenance budget');
    }
  }
  final SyncContext context;
  final CacheProofReader readProof;
  final IndependentMaintenanceLease? Function() acquireLease;
  final bool enabled;
  final int maxScopes,targetBytes;
  final Duration checkInterval,pollInterval;
  final DateTime Function() clock;
  LocalDb get db=>context.db;
  Future<IndependentMaintenanceResult>? _flight;
  Timer? _timer;
  int _lifecycle=0;

  bool get _eligible=>enabled && !context.isStaleEpoch && context.replicationAdmitted &&
      context.sparseReplication && context.independentAppointmentCache && db.keyed;

  /// No timer exists until this explicitly enabled certified host calls start.
  /// Host must call stop on retirement/log-out. Stop invalidates in-flight
  /// proof acceptance immediately even if the transport cannot cancel.
  void start() {
    if(!_eligible || _timer!=null) return;
    _timer=Timer.periodic(pollInterval,(_)=>unawaited(runDue()));
    unawaited(runDue());
  }
  void stop() {
    _timer?.cancel();
    _timer=null;
    _lifecycle++;
  }

  Future<IndependentMaintenanceResult> runDue() {
    final running=_flight;
    if(running!=null) return running;
    final c=Completer<IndependentMaintenanceResult>();
    _flight=c.future;
    unawaited(() async {
      try { c.complete(await _run(_lifecycle)); }
      catch (_) { c.complete(const IndependentMaintenanceResult(IndependentMaintenanceStatus.unavailable)); }
      finally {_flight=null;}
    }());
    return c.future;
  }

  static const _recency='CASE WHEN typeof(a.last_view_ms)=\'integer\' AND a.last_view_ms>0 THEN a.last_view_ms ELSE 0 END';
  String _key(String owner)=>'sync.independent.maintenance.v1.${jsonEncode([owner])}';
  _Sweep _read(String owner)=>_Sweep.decode(db.queryFirst('SELECT user_id,value FROM sync_meta WHERE key=?',[_key(owner)]),owner);

  /// CAS against the exact previously observed state. If another lease or
  /// account touched it, never overwrite continuation or last completed time.
  _Sweep? _write(String owner,_Sweep prior,_Sweep next,bool Function() current) {
    return db.transaction(() {
      if(!current() || _read(owner).raw!=prior.raw) return null;
      final raw=next.encoded;
      if(prior.raw==null) {
        db.execute('INSERT INTO sync_meta(key,value,user_id,updated_at) VALUES(?,?,?,datetime(\'now\'))',
          [_key(owner),raw,owner]);
      } else {
        db.execute('UPDATE sync_meta SET value=?,updated_at=datetime(\'now\') WHERE key=? AND user_id=? AND value=?',
          [raw,_key(owner),owner,prior.raw]);
      }
      if(db.queryFirst('SELECT changes() AS n')?['n']!=1) return null;
      return _Sweep(lastCompleted:next.lastCompleted,started:next.started,after:next.after,raw:raw);
    });
  }

  List<_Position> _candidates(String owner,_Sweep sweep) {
    final after=sweep.after;
    final cutoff=sweep.started!-selectiveCacheIdleAge.inMilliseconds;
    final rows=db.query('''SELECT a.last_mutation_ms AS mutation,$_recency AS recency,
      a.clinic_id,a.patient_id,a.generation FROM active_patient_cache_activity a
      WHERE a.owner_uid=? AND typeof(a.last_mutation_ms)='integer'
        AND a.last_mutation_ms>0 AND a.last_mutation_ms<=?
        AND a.clinic_id<>'' AND trim(a.clinic_id)=a.clinic_id
        AND a.patient_id<>'' AND trim(a.patient_id)=a.patient_id
        AND a.generation<>'' AND trim(a.generation)=a.generation
        AND EXISTS(SELECT 1 FROM patients p WHERE p.id=a.patient_id
          AND p.owner_uid=a.owner_uid AND p.clinic_id=a.clinic_id AND p._deleted=0)
        AND EXISTS(SELECT 1 FROM active_patient_appointment_snapshot s WHERE
          s.owner_uid=a.owner_uid AND s.clinic_id=a.clinic_id AND s.patient_id=a.patient_id AND s.generation=a.generation)
        AND NOT EXISTS(SELECT 1 FROM active_patient_appointment_suppressed s WHERE
          s.owner_uid=a.owner_uid AND s.clinic_id=a.clinic_id AND s.patient_id=a.patient_id AND s.generation=a.generation)
        ${after==null?'':'AND (a.last_mutation_ms,$_recency,a.clinic_id,a.patient_id,a.generation)>(?,?,?,?,?)'}
      ORDER BY mutation,recency,a.clinic_id,a.patient_id,a.generation LIMIT ?''',
      [owner,cutoff,if(after!=null)...[after.mutation,after.view,after.clinic,after.patient,after.generation],maxScopes+1]);
    return [for(final row in rows)(mutation:row['mutation'] as int,view:row['recency'] as int,
      clinic:row['clinic_id'] as String,patient:row['patient_id'] as String,generation:row['generation'] as String)];
  }

  Future<IndependentMaintenanceResult> _run(int lifecycle) async {
    if(!enabled) return const IndependentMaintenanceResult(IndependentMaintenanceStatus.disabled);
    final owner=db.getOwnerUid();
    if(!_eligible || owner==null || owner.isEmpty || !context.isOnline() || db.isInTransaction) {
      return const IndependentMaintenanceResult(IndependentMaintenanceStatus.unavailable);
    }
    final began=clock().millisecondsSinceEpoch;
    if(began<=0) return const IndependentMaintenanceResult(IndependentMaintenanceStatus.unavailable);
    var state=_read(owner);
    if((state.started!=null && state.started!>began) || (state.lastCompleted!=null && state.lastCompleted!>began)) {
      return const IndependentMaintenanceResult(IndependentMaintenanceStatus.unavailable);
    }
    if(state.started==null && state.lastCompleted!=null && began-state.lastCompleted!<checkInterval.inMilliseconds) {
      return const IndependentMaintenanceResult(IndependentMaintenanceStatus.notDue);
    }
    final lease=acquireLease();
    if(lease==null) return const IndependentMaintenanceResult(IndependentMaintenanceStatus.unavailable);
    bool current()=>_eligible && _lifecycle==lifecycle && db.getOwnerUid()==owner &&
        context.isOnline() && clock().millisecondsSinceEpoch>=began && lease.isCurrent() && lease.isIdle();
    var attempted=0,removed=0,blocked=0,unconfirmed=0,changed=0;
    CacheStoragePressure? storage;
    IndependentMaintenanceResult result(IndependentMaintenanceStatus status)=>IndependentMaintenanceResult(status,
      attempted:attempted,removed:removed,blocked:blocked,unconfirmed:unconfirmed,changed:changed,storage:storage);
    try {
      if(!current() || db.isInTransaction) return result(IndependentMaintenanceStatus.unavailable);
      // Read actual storage-family lengths only as advisory telemetry; unknown
      // size never becomes zero or authorizes deleting a young file.
      storage=measureSelectiveCacheStorage(db,targetBytes:targetBytes);
      if(state.started==null) {
        final started=_write(owner,state,_Sweep(lastCompleted:state.lastCompleted,started:began),current);
        if(started==null) return result(IndependentMaintenanceStatus.unavailable);
        state=started;
      }
      final candidates=_candidates(owner,state);
      final cleanup=IndependentAppointmentCleanup(context:context,readProof:readProof,
        hostCertified:current,isIdle:current,isDrained:lease.isDrained);
      for(final position in candidates.take(maxScopes)) {
        await Future<void>.delayed(Duration.zero);
        if(!current() || db.isInTransaction) return result(IndependentMaintenanceStatus.partial);
        final scope=SparseScope.patient(ownerUid:owner,clinicId:position.clinic,
          patientId:position.patient,generation:position.generation);
        attempted++;
        final outcome=await cleanup.clean(scope,now:clock(),runtimeProtections:()=>lease.runtimeProtections(scope));
        switch(outcome.status) {
          case IndependentCleanupStatus.removed: removed+=outcome.removed;
          case IndependentCleanupStatus.blocked: blocked++;
          case IndependentCleanupStatus.unconfirmed: unconfirmed++;
          case IndependentCleanupStatus.changed || IndependentCleanupStatus.rolledBack: changed++;
        }
        // A revoked fence must never advance the sweep/check stamp. A blocked
        // candidate can otherwise be advanced past and retried on next sweep.
        if(!current() || db.isInTransaction) return result(IndependentMaintenanceStatus.partial);
        final next=_write(owner,state,_Sweep(lastCompleted:state.lastCompleted,started:state.started,after:position),current);
        if(next==null) return result(IndependentMaintenanceStatus.partial);
        state=next;
      }
      if(candidates.length>maxScopes) return result(IndependentMaintenanceStatus.partial);
      final completed=_write(owner,state,_Sweep(lastCompleted:clock().millisecondsSinceEpoch),current);
      return result(completed==null?IndependentMaintenanceStatus.partial:IndependentMaintenanceStatus.completed);
    } catch (_) {
      return result(IndependentMaintenanceStatus.unavailable);
    } finally {
      try {lease.release();} catch (_) {/* A host can invalidate its own lease. */}
    }
  }
}
