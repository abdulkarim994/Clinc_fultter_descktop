import '../../data/audit/audit_trail.dart' show recordAudit;
import '../../data/cloud/exact_clinical_notes.dart';
import '../../data/cloud/patient_appointment_preflight.dart';
import '../../data/cloud/patient_visit_view.dart';
import '../../data/db/active_patient_cache.dart';
import '../../data/db/local_db.dart';
import '../../data/sync/context.dart';
import '../../data/sync/independent_runtime_fence.dart';
import '../../data/sync/conflict.dart' show mergeRemoteRow;
import '../../data/sync/exact_clinical_note_queue.dart';
import '../../data/sync/pull.dart' show reconstruct;
import '../../data/sync/transport.dart';

class ExactClinicalNoteCommit {
  const ExactClinicalNoteCommit(this.id,{required this.alreadySaved});
  final String id;
  final bool alreadySaved;
  bool get serverConfirmed=>false;
}
/// Confirmed Save only. No legacy setting, finance, medical or treatment
/// row is accessed. Registry+outbox+activity+audit commit atomically.
Future<ExactClinicalNoteCommit> submitColdExactClinicalNote({
  required SyncContext context,required ExactClinicalNoteDraft draft,
  required bool Function() mayCommitNow,required PatientSearchCancellation cancellation,
})async{
  draft.validate();
  final db=context.db;
  final maintenanceWork=IndependentMaintenanceRuntime.of(db).beginActivity();
  try {
  bool current()=>!context.isStaleEpoch && !cancellation.isCancelled &&
      db.getOwnerUid()==draft.actorId && mayCommitNow();
  void requireCurrent(){
    if(!current()) {
      throw StateError('Exact clinical note scope changed');
    }
  }
  final outbox=ExactClinicalNoteOutbox(db);
  requireCurrent();
  if(outbox.hasPrior(draft)){
    return ExactClinicalNoteCommit(draft.id,alreadySaved:true);
  }
  if(!context.isOnline()) {
    throw StateError('Online exact clinical note verification required');
  }
  final transport=context.transport;
  if(transport is! ExactClinicalNoteTransport || transport is! PatientAppointmentPreflightTransport){
    throw UnsupportedError('Exact clinical note protocol unavailable');
  }
  final enabled=await fetchPatientViewWithRetry<bool>(
    cancellation:cancellation,isCurrent:current,
    fetch:(request)=>(transport as ExactClinicalNoteTransport)
        .verifyExactClinicalNoteCapability(draft.actorId,request),
  );
  requireCurrent();
  if(enabled!=true) {
    throw UnsupportedError('Exact clinical note QA enrollment unavailable');
  }
  final proof=await fetchPatientViewWithRetry<PatientAppointmentRegistryProof>(
    cancellation:cancellation,isCurrent:current,
    fetch:(request)=>(transport as PatientAppointmentPreflightTransport)
      .fetchPatientAppointmentRegistry(actorId:draft.actorId,patientId:draft.patientId,
        clinicId:draft.clinicId,cancellation:request),
  );
  requireCurrent();
  if(proof==null || proof.actorId!=draft.actorId || proof.clinicId!=draft.clinicId ||
      proof.row.entity!='patients' || proof.row.id!=draft.patientId ||
      proof.row.clinicId!=draft.clinicId || proof.row.deleted){
    throw StateError('Exact clinical note registry mismatch');
  }
  return db.transaction((){
    requireCurrent();
    if(outbox.hasPrior(draft)){
      return ExactClinicalNoteCommit(draft.id,alreadySaved:true);
    }
    final server=proof.row;
    Row? raw()=>db.queryFirst('SELECT * FROM patients WHERE id=?',[draft.patientId]);
    bool verified(Row row)=>row['owner_uid']==draft.actorId &&
        row['clinic_id']==draft.clinicId && row['_deleted']==0 &&
        row['_dirty']==0 && row['server_seq']==server.serverSeq && row['_hlc']==server.hlc;
    final existing=raw();
    if(existing!=null && !verified(existing)) {
      throw StateError('Exact local registry changed');
    }
    if(existing==null){
      mergeRemoteRow(context,'patients',reconstruct(server)..['owner_uid']=draft.actorId);
    }
    final registry=raw();
    if(registry==null || !verified(registry)) {
      throw StateError('Exact clinical registry unavailable');
    }
    final now=DateTime.now().millisecondsSinceEpoch;
    outbox.stage(ExactClinicalNoteIntent(draft,server.serverSeq,now));
    ActivePatientCache(db).recordMutation(clinicId:draft.clinicId,patientId:draft.patientId,atMs:now);
    int audits()=>db.queryFirst(
      "SELECT count(*) AS n FROM audit_events WHERE actor_uid=? "
      "AND entity='exact_clinical_notes' AND entity_id=? AND action='clinical.note.add'",
      [draft.actorId,draft.id])?['n'] as int? ?? 0;
    final before=audits();
    recordAudit(db,action:'clinical.note.add',entity:'exact_clinical_notes',
      entityId:draft.id,detail:{'length':draft.body.length});
    if(audits()!=before+1 || !ActivePatientCache(db).isActive(
        clinicId:draft.clinicId,patientId:draft.patientId)){
      throw StateError('Exact clinical note commit evidence absent');
    }
    requireCurrent();
    db.kickSync();
    return ExactClinicalNoteCommit(draft.id,alreadySaved:false);
  });
  } finally {
    maintenanceWork.close();
  }
}
