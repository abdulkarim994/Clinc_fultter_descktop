import 'dart:convert';

import '../../data/audit/audit_trail.dart' show recordAudit;
import '../../data/cloud/patient_appointment_edit_preflight.dart';
import '../../data/cloud/patient_appointment_preflight.dart';
import '../../data/cloud/patient_visit_view.dart';
import '../../data/db/active_patient_cache.dart';
import '../../data/db/local_db.dart';
import '../../data/sync/appointment_note_cas_queue.dart';
import '../../data/sync/conflict.dart' show asServerRecord,normalizeServerRow;
import '../../data/sync/context.dart';
import '../../data/sync/db_sync.dart';
import '../../data/sync/merge/descriptors.dart' show splitSyncColumns;
import '../../data/sync/merge/merge_engine.dart' show deepEqual;
import '../../data/sync/merge/row_fmeta.dart' show readRowFMeta;
import '../../data/sync/pull.dart' show reconstruct;
import '../../data/sync/push.dart' show quarantineKey;
import '../../data/sync/sparse_write_conflicts.dart';
import '../../data/sync/transport.dart';
import 'cold_appointment_note_edit.dart';

/// An ephemeral comparison shown only to the current authorized owner. It
/// cannot be submitted until a second exact server read verifies the same
/// revision and local pending intent. No note is logged or exported.
class AppointmentNoteRebasePreview {
  const AppointmentNoteRebasePreview._(this._intent,this._remote,this._marker);
  final AppointmentNoteCasIntent _intent;
  final PullRow _remote;
  final String _marker;
  String get localNotes => _intent.notes;
  String get serverNotes => '${_remote.payload['notes'] ?? ''}';
}

Map<String,Object?> _nonNoteDomain(Row row) {
  final domain=Map<String,Object?>.from(splitSyncColumns(row).domain)
    ..remove('notes')..remove('_fmeta');
  // Nullable promoted SQL columns may not appear in the wire payload.
  domain.removeWhere((_,value)=>value==null);
  return domain;
}

Row _serverDomain(PullRow row,String owner) => normalizeServerRow('appointments',
    asServerRecord(reconstruct(row)..['owner_uid']=owner));

bool _samePending(Row? row, AppointmentNoteCasIntent intent) => row != null &&
    row['owner_uid']==intent.ownerUid && row['patient_id']==intent.patientId &&
    row['clinic_id']==intent.clinicId && isDirty(row) && !isTombstone(row) &&
    row['_hlc']==intent.newHlc && row['server_seq']==intent.expectedSeq &&
    '${row['notes']??''}'==intent.notes && isColdEditableAppointment(row,intent.ownerUid);

Row? _pendingLocal(LocalDb db,AppointmentNoteCasIntent intent) {
  final raw=db.queryFirst('SELECT owner_uid,patient_id,clinic_id,_dirty,_deleted,_hlc,server_seq '
      'FROM appointments WHERE id=?',[intent.appointmentId]);
  if(raw==null || raw['owner_uid']!=intent.ownerUid || raw['patient_id']!=intent.patientId ||
      raw['clinic_id']!=intent.clinicId || raw['_dirty']!=1 || raw['_deleted']!=0 ||
      raw['_hlc']!=intent.newHlc || raw['server_seq']!=intent.expectedSeq) {
    return null;
  }
  return getRowRaw(db,'appointments',intent.appointmentId);
}

String? _pendingMarker(LocalDb db,AppointmentNoteCasIntent intent) {
  final row=db.queryFirst('SELECT value,user_id FROM sync_meta WHERE key=?',
      [appointmentCasKey(intent.ownerUid,intent.appointmentId)]);
  if (row == null || row['user_id'] != intent.ownerUid) return null;
  return row['value'] as String?;
}

Future<AppointmentNoteRebasePreview> prepareAppointmentNoteRebase({
  required SyncContext context,required String owner,required String patientId,
  required String clinicId,required String appointmentId,
  required bool Function() mayCommitNow,required PatientSearchCancellation cancellation,
}) async {
  final db=context.db;
  bool current()=>!context.isStaleEpoch && context.replicationAdmitted && !cancellation.isCancelled &&
      db.getOwnerUid()==owner && context.isOnline() && mayCommitNow();
  void check(){if(!current())throw StateError('Appointment conflict scope changed');}
  check();
  final intent=confirmedAppointmentNoteConflict(db,owner,appointmentId);
  if(intent==null || intent.patientId!=patientId || intent.clinicId!=clinicId ||
      !ActivePatientCache(db).isActive(clinicId:clinicId,patientId:patientId) ||
      !_samePending(_pendingLocal(db,intent),intent) ||
      sparseWriteBlockedKeys(db).contains('appointments:$appointmentId')) {
    throw StateError('No verified resolvable appointment conflict');
  }
  final marker=_pendingMarker(db,intent);
  if(marker==null)throw StateError('Pending intent unavailable');
  final t=context.transport;
  if(t is! AppointmentNoteCasTransport || t is! PatientAppointmentPreflightTransport ||
      t is! PatientAppointmentEditTransport) {
    throw UnsupportedError('Exact note protocol unavailable');
  }
  final protocol=await fetchPatientViewWithRetry<bool>(cancellation:cancellation,
      isCurrent:current,fetch:(request)=>(t as AppointmentNoteCasTransport)
        .verifyAppointmentNoteCasProtocol(owner,request));
  check();
  if(protocol!=true)throw UnsupportedError('Server note protocol unavailable');
  final registry=await fetchPatientViewWithRetry<PatientAppointmentRegistryProof>(
    cancellation:cancellation,isCurrent:current,
    fetch:(request)=>(t as PatientAppointmentPreflightTransport).fetchPatientAppointmentRegistry(
      actorId:owner,patientId:patientId,clinicId:clinicId,cancellation:request));
  check();
  if(registry==null || registry.actorId!=owner || registry.clinicId!=clinicId ||
      registry.row.id!=patientId || registry.row.entity!='patients' ||
      registry.row.deleted || registry.row.clinicId!=clinicId) {
    throw StateError('Registry proof mismatch');
  }
  final registryLocal=db.queryFirst('SELECT * FROM patients WHERE id=? AND owner_uid=? '
      'AND clinic_id=? AND _dirty=0 AND _deleted=0',[patientId,owner,clinicId]);
  final localRegistry=registryLocal==null?null:parseRowDataInPlace(registryLocal);
  if(localRegistry==null || '${localRegistry['name']??''}'!='${registry.row.payload['name']??''}' ||
      '${localRegistry['phone']??''}'!='${registry.row.payload['phone']??''}') {
    throw StateError('Local registry proof mismatch');
  }
  final remote=await fetchPatientViewWithRetry<PatientAppointmentEditProof>(
    cancellation:cancellation,isCurrent:current,
    fetch:(request)=>(t as PatientAppointmentEditTransport).fetchExactAppointmentForNotes(
      actorId:owner,patientId:patientId,clinicId:clinicId,appointmentId:appointmentId,cancellation:request));
  check();
  final row=remote?.row;
  final local=_pendingLocal(db,intent);
  if(row==null || row.entity!='appointments' || row.id!=appointmentId || row.deleted ||
      row.clinicId!=clinicId || row.payload['patient_id']!=patientId ||
      row.serverSeq<=intent.expectedSeq || row.txid<=intent.expectedTxid ||
      row.hlc==null || row.hlc==intent.newHlc ||
      '${row.payload['notes']??''}'==intent.notes ||
      !isColdEditableAppointment(row.payload,owner) ||
      _pendingMarker(db,intent)!=marker || !_samePending(local,intent) ||
      !deepEqual(_nonNoteDomain(local!),_nonNoteDomain(_serverDomain(row,owner)))) {
    // An unknown receipt, changed scheduling/other fields, or a local edit
    // is not a notes-only conflict we can safely resolve. Retain the intent.
    throw StateError('Appointment changed outside the supported notes-only conflict');
  }
  return AppointmentNoteRebasePreview._(intent,row,marker);
}

/// Requires the explicit confirmed preview and a fresh mutation ID. The old
/// receipt stays immutable. The desired note stays in the new durable intent;
/// all non-note fields are verified unchanged. No server write occurs here.
Future<ColdAppointmentNoteCommit> confirmAppointmentNoteRebase({
  required SyncContext context,required AppointmentNoteRebasePreview preview,
  required String newMutationId,required bool Function() mayCommitNow,
  required PatientSearchCancellation cancellation,
}) async {
  final old=preview._intent;
  if(newMutationId.isEmpty || newMutationId.length>128 ||
      newMutationId.trim()!=newMutationId || newMutationId==old.mutationId) {
    throw const FormatException('Invalid new conflict mutation ID');
  }
  final fresh=await prepareAppointmentNoteRebase(context:context,owner:old.ownerUid,
      patientId:old.patientId,clinicId:old.clinicId,appointmentId:old.appointmentId,
      mayCommitNow:mayCommitNow,cancellation:cancellation);
  final remote=fresh._remote;
  if(fresh._marker!=preview._marker || remote.hlc!=preview._remote.hlc ||
      remote.serverSeq!=preview._remote.serverSeq || remote.txid!=preview._remote.txid ||
      !deepEqual(remote.payload,preview._remote.payload)) {
    throw StateError('Comparison expired; refresh');
  }
  final db=context.db;
  bool current()=>!context.isStaleEpoch && context.replicationAdmitted && !cancellation.isCancelled &&
      db.getOwnerUid()==old.ownerUid && context.isOnline() && mayCommitNow();
  return db.transaction(() {
    final local=_pendingLocal(db,old);
    final oldReceipt=appointmentCasReceiptKey(old.ownerUid,old.mutationId);
    final newReceipt=appointmentCasReceiptKey(old.ownerUid,newMutationId);
    final oldReceiptRow=db.queryFirst('SELECT value FROM sync_meta WHERE key=? AND user_id=?',
        [oldReceipt,old.ownerUid]);
    final oldReceiptValue=oldReceiptRow==null?null:jsonDecode('${oldReceiptRow['value']}');
    if(!current() || _pendingMarker(db,old)!=preview._marker || !_samePending(local,old) ||
        !deepEqual(_nonNoteDomain(local!),_nonNoteDomain(_serverDomain(remote,old.ownerUid))) ||
        oldReceiptValue is! Map || oldReceiptValue['appointment']!=old.appointmentId ||
        oldReceiptValue['patient']!=old.patientId || oldReceiptValue['clinic']!=old.clinicId ||
        oldReceiptValue['seq']!=old.expectedSeq || oldReceiptValue['txid']!=old.expectedTxid ||
        oldReceiptValue['base']!=old.expectedHlc || oldReceiptValue['hlc']!=old.newHlc ||
        db.queryFirst('SELECT 1 FROM sync_meta WHERE key=?',[newReceipt])!=null) {
      throw StateError('Pending conflict changed');
    }
    // Restore the exact confirmed base only within this transaction. A
    // failure rolls everything back to the original pending row and marker.
    context.receive(remote.hlc);
    context.repos.appointments.upsert(_serverDomain(remote,old.ownerUid));
    context.repos.appointments.updateLocal(old.appointmentId,{'notes':old.notes});
    final edited=getRowRaw(db,'appointments',old.appointmentId);
    final hlc='${edited?['_hlc']??''}';
    if(edited==null || !isDirty(edited) || isTombstone(edited) ||
        edited['owner_uid']!=old.ownerUid || edited['patient_id']!=old.patientId ||
        edited['clinic_id']!=old.clinicId || edited['server_seq']!=remote.serverSeq ||
        '${edited['notes']??''}'!=old.notes || hlc.isEmpty || hlc==old.newHlc ||
        hlc==remote.hlc || readRowFMeta(edited)['notes']!=hlc ||
        !deepEqual(_nonNoteDomain(edited),_nonNoteDomain(_serverDomain(remote,old.ownerUid)))) {
      throw StateError('Confirmed note rebase not safely committed');
    }
    final replacement=AppointmentNoteCasIntent(ownerUid:old.ownerUid,
        mutationId:newMutationId,patientId:old.patientId,clinicId:old.clinicId,
        appointmentId:old.appointmentId,expectedSeq:remote.serverSeq,
        expectedTxid:remote.txid,expectedHlc:remote.hlc!,newHlc:hlc,
        origin:context.deviceId,notes:old.notes);
    final markerKey=appointmentCasKey(old.ownerUid,old.appointmentId);
    db.execute('DELETE FROM sync_meta WHERE key=? AND user_id=? AND value=?',
        [markerKey,old.ownerUid,preview._marker]);
    replacement.persist(db);
    // Clear only this ordinary quarantine entry. Other conflicts stay parked.
    final saved=db.queryFirst('SELECT value,user_id FROM sync_meta WHERE key=?',[quarantineKey]);
    if(saved!=null){
      final raw=jsonDecode('${saved['value']}');
      // Legacy generic quarantine metadata is device-scoped: setMetaJson
      // writes an empty user_id. This is not an explicitly foreign owner.
      // Exact current owner/row/intent proof above still gates this edit.
      final quarantineOwner=saved['user_id'];
      if(raw is! List || (quarantineOwner!=null && quarantineOwner!='' &&
          quarantineOwner!=old.ownerUid)) {
        throw StateError('Invalid quarantine state');
      }
      db.execute('UPDATE sync_meta SET value=? WHERE key=?',
          [jsonEncode(raw.where((k)=>k!='appointments:${old.appointmentId}').toList()),quarantineKey]);
    }
    int auditCount()=>db.queryFirst('SELECT count(*) n FROM audit_events WHERE actor_uid=? '
        "AND entity='appointments' AND entity_id=? AND action='appointment.note.rebase'",
        [old.ownerUid,old.appointmentId])?['n'] as int? ?? 0;
    final before=auditCount();
    recordAudit(db,action:'appointment.note.rebase',entity:'appointments',
        entityId:old.appointmentId,detail:{'old_seq':old.expectedSeq,'new_seq':remote.serverSeq});
    if(auditCount()!=before+1 || !current())throw StateError('Conflict audit unavailable');
    return ColdAppointmentNoteCommit(old.appointmentId,ColdAppointmentNoteStatus.committedLocally);
  });
}
