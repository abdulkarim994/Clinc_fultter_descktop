import 'dart:convert';

import '../../data/audit/audit_trail.dart' show recordAudit;
import '../../data/cloud/patient_appointment_edit_preflight.dart';
import '../../data/cloud/patient_appointment_preflight.dart';
import '../../data/cloud/patient_visit_view.dart';
import '../../data/db/active_patient_cache.dart';
import '../../data/db/local_db.dart';
import '../../data/sync/appointment_note_cas_queue.dart';
import '../../data/sync/conflict.dart' show mergeRemoteRow;
import '../../data/sync/context.dart';
import '../../data/sync/independent_runtime_fence.dart';
import '../../data/sync/merge/row_fmeta.dart' show readRowFMeta;
import '../../data/sync/pull.dart' show reconstruct;
import '../../data/sync/transport.dart';

class ColdAppointmentNoteEdit {
  const ColdAppointmentNoteEdit({
    required this.mutationId,required this.actorId,required this.patientId,
    required this.clinicId,required this.appointmentId,
    required this.displayedTxid,required this.oldNotes,required this.newNotes,
  });
  final String mutationId,actorId,patientId,clinicId,appointmentId;
  final int displayedTxid;
  final String oldNotes,newNotes;

  void validate() {
    if ([mutationId,actorId,patientId,clinicId,appointmentId]
          .any((id)=>id.isEmpty || id!=id.trim() || id.length>128) ||
        displayedTxid<=0 || newNotes.length>2000 ||
        newNotes!=newNotes.trim() || oldNotes==newNotes) {
      throw const FormatException('Invalid or unchanged appointment notes');
    }
  }
}

enum ColdAppointmentNoteStatus { committedLocally, alreadyCommittedLocally }

class ColdAppointmentNoteCommit {
  const ColdAppointmentNoteCommit(this.appointmentId,this.status);
  final String appointmentId;
  final ColdAppointmentNoteStatus status;
  bool get serverConfirmed => false;
}

String _text(Object? value)=>'${value??''}';
bool _flag(Object? value)=>value==true || value==1 || value=='1';

/// Executes only on a confirmed notes save in QA. The owner registry proof
/// and exact appointment version are bounded reads. The eventual server write
/// is a distinct CAS protocol, never a full-row last-writer-wins upsert.
Future<ColdAppointmentNoteCommit> submitColdAppointmentNoteEdit({
  required SyncContext context,required ColdAppointmentNoteEdit intent,
  required bool Function() mayCommitNow,
  required PatientSearchCancellation cancellation,
}) async {
  intent.validate();
  final db=context.db;
  final maintenanceWork=IndependentMaintenanceRuntime.of(db).beginActivity();
  try {
  bool current()=>!context.isStaleEpoch && !cancellation.isCancelled &&
      db.getOwnerUid()==intent.actorId && mayCommitNow();
  void requireCurrent(){
    if(!current()) throw StateError('Appointment edit scope changed');
  }
  Row? raw(String table,String id)=>
      db.queryFirst('SELECT * FROM $table WHERE id=? LIMIT 1',[id]);

  final markerKey=appointmentCasKey(intent.actorId,intent.appointmentId);
  final receiptKey=appointmentCasReceiptKey(intent.actorId,intent.mutationId);
  Row? metadata(String key)=>db.queryFirst(
    'SELECT key,user_id,value FROM sync_meta WHERE key=?',[key]);
  ColdAppointmentNoteCommit? previous(){
    final receipt=metadata(receiptKey);
    if(receipt==null)return null;
    final value=jsonDecode('${receipt['value']}');
    final row=raw('appointments',intent.appointmentId);
    if(receipt['user_id']!=intent.actorId || value is! Map ||
        value['appointment']!=intent.appointmentId ||
        value['patient']!=intent.patientId || value['clinic']!=intent.clinicId ||
        value['txid']!=intent.displayedTxid ||
        row==null || row['owner_uid']!=intent.actorId ||
        row['patient_id']!=intent.patientId || row['clinic_id']!=intent.clinicId ||
        _flag(row['_deleted']) || _text(parseRowDataInPlace(row)['notes'])!=intent.newNotes ||
        !ActivePatientCache(db).isActive(clinicId:intent.clinicId,patientId:intent.patientId)) {
      throw StateError('Appointment edit receipt no longer matches');
    }
    return ColdAppointmentNoteCommit(intent.appointmentId,
        ColdAppointmentNoteStatus.alreadyCommittedLocally);
  }

  requireCurrent();
  final prior=previous();
  if(prior!=null)return prior;
  if(metadata(markerKey)!=null)throw StateError('Appointment edit already pending');
  if(!context.isOnline())throw StateError('Online exact appointment verification required');
  final transport=context.transport;
  if(transport is! PatientAppointmentPreflightTransport ||
      transport is! PatientAppointmentEditTransport ||
      transport is! AppointmentNoteCasTransport) {
    throw UnsupportedError('Exact appointment note CAS protocol unavailable');
  }
  final protocol=await fetchPatientViewWithRetry<bool>(
    cancellation:cancellation,isCurrent:current,
    fetch:(request)=>(transport as AppointmentNoteCasTransport)
        .verifyAppointmentNoteCasProtocol(intent.actorId,request),
  );
  requireCurrent();
  if(protocol!=true)throw UnsupportedError('Server appointment note CAS v1 unavailable');
  final registry=await fetchPatientViewWithRetry<PatientAppointmentRegistryProof>(
    cancellation:cancellation,isCurrent:current,
    fetch:(request)=>(transport as PatientAppointmentPreflightTransport)
        .fetchPatientAppointmentRegistry(actorId:intent.actorId,patientId:intent.patientId,
          clinicId:intent.clinicId,cancellation:request),
  );
  requireCurrent();
  if(registry==null || registry.actorId!=intent.actorId ||
      registry.clinicId!=intent.clinicId || registry.row.id!=intent.patientId ||
      registry.row.entity!='patients' || registry.row.deleted ||
      registry.row.clinicId!=intent.clinicId) {
    throw StateError('Appointment registry proof mismatch');
  }
  final appointment=await fetchPatientViewWithRetry<PatientAppointmentEditProof>(
    cancellation:cancellation,isCurrent:current,
    fetch:(request)=>(transport as PatientAppointmentEditTransport)
        .fetchExactAppointmentForNotes(actorId:intent.actorId,patientId:intent.patientId,
          clinicId:intent.clinicId,appointmentId:intent.appointmentId,cancellation:request),
  );
  requireCurrent();
  if(appointment==null || appointment.row.txid!=intent.displayedTxid ||
      appointment.row.id!=intent.appointmentId || appointment.row.entity!='appointments' ||
      appointment.row.deleted || appointment.row.clinicId!=intent.clinicId ||
      appointment.row.payload['patient_id']!=intent.patientId ||
      _text(appointment.row.payload['notes'])!=intent.oldNotes ||
      !isColdEditableAppointment(appointment.row.payload,intent.actorId)) {
    throw StateError('Appointment changed; reopen before editing');
  }

  return db.transaction((){
    requireCurrent();
    final duplicate=previous();
    if(duplicate!=null)return duplicate;
    if(metadata(markerKey)!=null)throw StateError('Appointment edit already pending');
    Row materialize(PullRow proof,String table){
      bool same(Row row)=>row['owner_uid']==intent.actorId &&
          row['clinic_id']==intent.clinicId && !_flag(row['_dirty']) &&
          !_flag(row['_deleted']) && row['_hlc']==proof.hlc &&
          row['server_seq']==proof.serverSeq;
      final existing=raw(table,proof.id);
      if(existing!=null && !same(existing)){
        throw StateError('Local row changed; edit not saved');
      }
      if(existing==null){
        mergeRemoteRow(context,table,reconstruct(proof)..['owner_uid']=intent.actorId);
      }
      final verified=raw(table,proof.id);
      if(verified==null || !same(verified)){
        throw StateError('Exact row could not be verified locally');
      }
      return parseRowDataInPlace(verified);
    }
    final localRegistry=materialize(registry.row,'patients');
    if(_text(localRegistry['name'])!=_text(registry.row.payload['name']) ||
        _text(localRegistry['phone'])!=_text(registry.row.payload['phone'])){
      throw StateError('Local registry identity differs');
    }
    final local=materialize(appointment.row,'appointments');
    if(local['patient_id']!=intent.patientId ||
        _text(local['notes'])!=intent.oldNotes ||
        !isColdEditableAppointment(local,intent.actorId)){
      throw StateError('Local appointment differs');
    }
    requireCurrent();
    context.repos.appointments.updateLocal(intent.appointmentId,{'notes':intent.newNotes});
    final edited=raw('appointments',intent.appointmentId);
    if(edited==null)throw StateError('Appointment edit missing');
    final parsed=parseRowDataInPlace(edited);
    final newHlc=_text(parsed['_hlc']);
    if(!_flag(edited['_dirty']) || edited['patient_id']!=intent.patientId ||
        edited['clinic_id']!=intent.clinicId ||
        _text(parsed['notes'])!=intent.newNotes ||
        !isColdEditableAppointment(parsed,intent.actorId) ||
        newHlc.isEmpty || newHlc==appointment.row.hlc ||
        readRowFMeta(parsed)['notes']!=newHlc ||
        !ActivePatientCache(db).isActive(clinicId:intent.clinicId,patientId:intent.patientId)){
      throw StateError('Appointment edit was not committed safely');
    }
    final operation=AppointmentNoteCasIntent(
      ownerUid:intent.actorId,mutationId:intent.mutationId,
      patientId:intent.patientId,clinicId:intent.clinicId,appointmentId:intent.appointmentId,
      expectedSeq:appointment.row.serverSeq,expectedTxid:appointment.row.txid,
      expectedHlc:appointment.row.hlc!,
      newHlc:newHlc,origin:context.deviceId,notes:intent.newNotes,
    );
    operation.persist(db);
    int audits()=>db.queryFirst(
      "SELECT count(*) AS n FROM audit_events WHERE actor_uid=? "
      "AND entity='appointments' AND entity_id=? AND action='appointment.note.edit'",
      [intent.actorId,intent.appointmentId])?['n'] as int? ?? 0;
    final before=audits();
    recordAudit(db,action:'appointment.note.edit',entity:'appointments',
      entityId:intent.appointmentId,detail:{'length':intent.newNotes.length});
    if(audits()!=before+1)throw StateError('Appointment edit audit missing');
    requireCurrent();
    return ColdAppointmentNoteCommit(intent.appointmentId,
        ColdAppointmentNoteStatus.committedLocally);
  });
  } finally {
    maintenanceWork.close();
  }
}
