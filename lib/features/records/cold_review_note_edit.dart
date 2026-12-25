import '../../data/audit/audit_trail.dart' show recordAudit;
import '../../data/cloud/exact_review_note.dart';
import '../../data/cloud/patient_visit_view.dart';
import '../../data/db/active_patient_cache.dart';
import '../../data/db/local_db.dart';
import '../../data/sync/conflict.dart' show mergeRemoteRow;
import '../../data/sync/context.dart';
import '../../data/sync/exact_review_note_queue.dart';
import '../../data/sync/pull.dart' show reconstruct;
import '../../data/sync/transport.dart';

class ReviewNoteCommit {
  const ReviewNoteCommit(this.recordId,{required this.alreadySaved});
  final String recordId;
  final bool alreadySaved;
  bool get serverConfirmed=>false;
}

/// Actual Save only. Materialize only two exact clean canonical rows and a
/// separate durable note overlay. No ordinary financial record is marked
/// dirty, and no generic LWW, treatment saver, or legacy alias is invoked.
Future<ReviewNoteCommit> submitExactReviewNoteEdit({
  required SyncContext context,required ExactReviewNoteDraft draft,
  required PatientSearchCancellation cancellation,required bool Function() mayCommitNow,
})async{
  draft.validate();
  final db=context.db,outbox=ReviewNoteOutbox(context.db);
  bool current()=>!context.isStaleEpoch&&!cancellation.isCancelled&&
      db.getOwnerUid()==draft.actor&&mayCommitNow();
  void requireCurrent(){
    if(!current()) {
      throw StateError('Review note scope changed');
    }
  }
  requireCurrent();
  if(outbox.prior(draft)) {
    return ReviewNoteCommit(draft.record,alreadySaved:true);
  }
  if(!context.isOnline()) {
    throw StateError('Online exact review verification required');
  }
  final transport=context.transport;
  if(transport is! ExactReviewNoteTransport) {
    throw UnsupportedError('Exact review CAS unavailable');
  }
  final proof=await fetchPatientViewWithRetry<ExactReviewNoteProof>(
    cancellation:cancellation,isCurrent:current,
    fetch:(request)=>(transport as ExactReviewNoteTransport).fetchExactReviewNote(
      actor:draft.actor,patient:draft.patient,clinic:draft.clinic,
      record:draft.record,cancellation:request),
  );
  requireCurrent();
  if(proof==null||proof.registry.actorId!=draft.actor||
     proof.registry.clinicId!=draft.clinic||proof.registry.row.id!=draft.patient||
     proof.record.entity!='records'||proof.record.id!=draft.record||proof.record.deleted||
     proof.record.clinicId!=draft.clinic||proof.record.payload['patient_id']!=draft.patient||
     !isExactEditableReview(proof.record.payload)||
     '${proof.record.payload['notes']??''}'!=draft.oldNotes||
     (draft.displayedTxid!=null&&proof.record.txid!=draft.displayedTxid)||
     (draft.displayedSeq!=null&&(proof.record.serverSeq!=draft.displayedSeq||
         proof.record.hlc!=draft.displayedHlc))){
    throw StateError('Review changed; reopen before saving');
  }
  return db.transaction((){
    requireCurrent();
    if(outbox.prior(draft)) {
      return ReviewNoteCommit(draft.record,alreadySaved:true);
    }
    Row? raw(String table,String key)=>db.queryFirst('SELECT * FROM $table WHERE id=?',[key]);
    Row materialize(PullRow remote,String table){
      bool same(Row row)=>row['owner_uid']==draft.actor&&row['clinic_id']==draft.clinic&&
          row['_deleted']==0&&row['_dirty']==0&&row['server_seq']==remote.serverSeq&&row['_hlc']==remote.hlc;
      final local=raw(table,remote.id);
      if(local!=null&&!same(local)) {
        throw StateError('Local exact review revision changed');
      }
      if(local==null)mergeRemoteRow(context,table,reconstruct(remote)..['owner_uid']=draft.actor);
      final retained=raw(table,remote.id);
      if(retained==null||!same(retained)) {
        throw StateError('Exact review row unavailable');
      }
      return retained;
    }
    materialize(proof.registry.row,'patients');
    final record=materialize(proof.record,'records');
    final operation=ExactReviewNoteIntent(actor:draft.actor,patient:draft.patient,
      clinic:draft.clinic,record:draft.record,mutation:draft.mutation,
      registrySeq:proof.registry.row.serverSeq,expectedSeq:proof.record.serverSeq,
      expectedTxid:proof.record.txid,expectedHlc:proof.record.hlc!,
      newHlc:context.tick(),origin:context.deviceId,oldDigest:reviewTextDigest(draft.oldNotes),
      notes:draft.newNotes);
    if(!exactReviewRowMatches(record,operation,applied:false)||
        operation.newHlc==operation.expectedHlc) {
      throw StateError('Local review mismatch');
    }
    outbox.stage(draft,operation);
    ActivePatientCache(db).recordMutation(clinicId:draft.clinic,patientId:draft.patient,
      atMs:DateTime.now().millisecondsSinceEpoch);
    int audits()=>db.queryFirst(
       "SELECT count(*) n FROM audit_events WHERE actor_uid=? AND entity='records' "
       "AND entity_id=? AND action='review.note.edit'",[draft.actor,draft.record])?['n'] as int? ??0;
    final before=audits();
    recordAudit(db,action:'review.note.edit',entity:'records',entityId:draft.record,
      detail:{'length':draft.newNotes.length});
    if(audits()!=before+1||!ActivePatientCache(db).isActive(
       clinicId:draft.clinic,patientId:draft.patient)) {
      throw StateError('Review edit evidence missing');
    }
    requireCurrent();
    db.kickSync();
    return ReviewNoteCommit(draft.record,alreadySaved:false);
  });
}
