/// Local-only pending overlay. It never makes a financial record dirty or
/// falls back to generic LWW; even an unrelated legacy edit is held while a
/// review note CAS remains unresolved for that record.
library;
import 'dart:convert';
import 'package:crypto/crypto.dart' show sha256;
import '../cloud/exact_review_note.dart';
import '../cloud/membership_transport.dart' show MembershipRevokedException;
import '../cloud/supabase_transport.dart' show TransportException;
import '../db/local_db.dart';
import 'context.dart';
import 'merge/descriptors.dart' show splitSyncColumns;
import 'merge/row_fmeta.dart' show readRowFMeta;
import 'merge/shadow_store.dart' show setShadow;

import 'review_note_protection.dart';
export 'review_note_protection.dart';
String reviewTextDigest(String text)=>sha256.convert(utf8.encode(text)).toString();
Row? _meta(LocalDb db,String key)=>db.queryFirst('SELECT key,value,user_id FROM sync_meta WHERE key=?',[key]);
Row? _row(LocalDb db,String table,String id)=>db.queryFirst('SELECT * FROM $table WHERE id=?',[id]);

class ReviewNoteOverlay {
  const ReviewNoteOverlay(this.intent,{required this.blocked});
  final ExactReviewNoteIntent intent;
  final bool blocked;
}
class ReviewNoteOutbox {
  const ReviewNoteOutbox(this.db);
  final LocalDb db;
  int count(String prefix,String owner)=>db.queryFirst(
    'SELECT count(*) n FROM sync_meta WHERE user_id=? AND key LIKE ?',
    [owner,'$prefix%'])?['n'] as int? ??0;
  ReviewNoteOverlay? read({required String owner,required String patient,required String clinic,required String record}){
    if(db.getOwnerUid()!=owner) {
      return null;
    }
    for(final prefix in [reviewNotePendingPrefix,reviewNoteBlockedPrefix]){
      final row=_meta(db,reviewNoteKey(prefix,owner,record));
      if(row==null) {
        continue;
      }
      try{
        final r=ExactReviewNoteIntent.decode(jsonDecode('${row['value']}'));
        if(row['user_id']==owner&&r.actor==owner&&r.patient==patient&&r.clinic==clinic&&r.record==record){
          return ReviewNoteOverlay(r,blocked:prefix==reviewNoteBlockedPrefix);
        }
      }catch(_){/* preserve malformed intent; do not display */}
    }
    return null;
  }
  bool prior(ExactReviewNoteDraft d){
    if(db.getOwnerUid()!=d.actor) {
      throw StateError('Review note owner changed');
    }
    final receipt=_meta(db,reviewNoteReceiptKey(d.actor,d.mutation));
    final pending=_meta(db,reviewNoteKey(reviewNotePendingPrefix,d.actor,d.record));
    final blocked=_meta(db,reviewNoteKey(reviewNoteBlockedPrefix,d.actor,d.record));
    if(receipt==null){
      if(pending!=null||blocked!=null) {
        throw StateError('Review note already pending');
      }
      return false;
    }
    final v=jsonDecode('${receipt['value']}');
    if(receipt['user_id']!=d.actor||v is! Map||v['patient']!=d.patient||
        v['clinic']!=d.clinic||v['record']!=d.record||v['old_digest']!=reviewTextDigest(d.oldNotes)||
        v['new_digest']!=reviewTextDigest(d.newNotes)||v['displayed_txid']!=d.displayedTxid||
        v['displayed_seq']!=d.displayedSeq||v['displayed_hlc']!=d.displayedHlc){
      throw StateError('Review mutation reused');
    }
    if(v['state']=='applied') {
      return true;
    }
    final row=pending??blocked;
    if(row==null||row['user_id']!=d.actor) {
      throw StateError('Review pending intent missing');
    }
    final r=ExactReviewNoteIntent.decode(jsonDecode('${row['value']}'));
    if(r.mutation!=d.mutation||r.actor!=d.actor||r.record!=d.record||
        r.patient!=d.patient||r.clinic!=d.clinic||r.notes!=d.newNotes){
      throw StateError('Review pending receipt mismatch');
    }
    return true;
  }
  void stage(ExactReviewNoteDraft d,ExactReviewNoteIntent r){
    if(!db.isInTransaction||prior(d)||r.actor!=d.actor||r.patient!=d.patient||
        r.clinic!=d.clinic||r.record!=d.record||r.mutation!=d.mutation||r.notes!=d.newNotes){
      throw StateError('Review note requires verified new transaction');
    }
    db.execute('INSERT INTO sync_meta(key,value,user_id) VALUES (?,?,?)',[
      reviewNoteKey(reviewNotePendingPrefix,r.actor,r.record),jsonEncode(r.toJson()),r.actor]);
    db.execute('INSERT INTO sync_meta(key,value,user_id) VALUES (?,?,?)',[
      reviewNoteReceiptKey(r.actor,r.mutation),jsonEncode({'state':'pending',
        'patient':r.patient,'clinic':r.clinic,'record':r.record,
        'old_digest':r.oldDigest,'new_digest':reviewTextDigest(r.notes),
        'displayed_txid':d.displayedTxid,'displayed_seq':d.displayedSeq,'displayed_hlc':d.displayedHlc}),r.actor]);
  }
}
bool exactReviewRowMatches(Row? raw,ExactReviewNoteIntent r,{required bool applied,int? serverSeq}){
  if(raw==null||raw['owner_uid']!=r.actor||raw['clinic_id']!=r.clinic||
      raw['patient_id']!=r.patient||raw['_deleted']!=0||raw['_dirty']!=0) {
    return false;
  }
  final row=parseRowDataInPlace(Map<String,Object?>.from(raw));
  if(row['id']!=r.record||row['owner_uid']!=r.actor||row['clinic_id']!=r.clinic||
      row['patient_id']!=r.patient||
      (row['clinic']!=null&&row['clinic']!=''&&row['clinic']!=r.clinic)||
      !isExactEditableReview(row)) {
    return false;
  }
  final notes='${row['notes']??''}';
  if(applied){
    final seq=raw['server_seq'];
    return seq is int&&seq>r.expectedSeq&&(serverSeq==null||seq==serverSeq)&&
        raw['_hlc']==r.newHlc&&notes==r.notes;
  }
  return raw['server_seq']==r.expectedSeq&&raw['_hlc']==r.expectedHlc&&
      reviewTextDigest(notes)==r.oldDigest;
}
enum ReviewNoteDispatchState{applied,deferred,blocked,stale}
Future<ReviewNoteDispatchState?> dispatchOneReviewNote(SyncContext ctx)async{
  final db=ctx.db,owner=ctx.db.getOwnerUid();
  bool current()=>owner!=null&&!ctx.isStaleEpoch&&db.getOwnerUid()==owner&&ctx.isOnline();
  if(!current()) {
    return null;
  }
  final row=db.queryFirst('SELECT key,value,user_id FROM sync_meta WHERE user_id=? AND key LIKE ? ORDER BY key LIMIT 1',
      [owner,'$reviewNotePendingPrefix%']);
  if(row==null) {
    return null;
  }
  final key='${row['key']}',value='${row['value']}';
  bool stillSame(){
    if(!current()) {
      return false;
    }
    final local=_meta(db,key);
    return local?['user_id']==owner&&local?['value']==value;
  }
  ReviewNoteDispatchState block(){
    if(!stillSame()) {
      return ReviewNoteDispatchState.stale;
    }
    final blocked='$reviewNoteBlockedPrefix${key.substring(reviewNotePendingPrefix.length)}';
    try{
      db.transaction((){
        if(!stillSame()||_meta(db,blocked)!=null) {
          throw StateError('Review park changed');
        }
        db.execute('UPDATE sync_meta SET key=? WHERE key=? AND user_id=?',[blocked,key,owner]);
      });
      return ReviewNoteDispatchState.blocked;
    }catch(_){return ReviewNoteDispatchState.deferred;}
  }
  final ExactReviewNoteIntent r;
  try{r=ExactReviewNoteIntent.decode(jsonDecode(value));}catch(_){return block();}
  if(r.actor!=owner||key!=reviewNoteKey(reviewNotePendingPrefix,r.actor,r.record)) {
    return block();
  }
  final transport=ctx.transport;
  if(transport is! ExactReviewNoteTransport) {
    return block();
  }
  final registry=_row(db,'patients',r.patient);
  final local=_row(db,'records',r.record);
  if(registry==null||registry['owner_uid']!=owner||registry['clinic_id']!=r.clinic||
      registry['_deleted']!=0||registry['_dirty']!=0||registry['server_seq']!=r.registrySeq||
      (!exactReviewRowMatches(local,r,applied:false)&&!exactReviewRowMatches(local,r,applied:true))){
    return block();
  }
  final ExactReviewNoteAck ack;
  try{ack=await (transport as ExactReviewNoteTransport).patchExactReviewNote(r);}
  on MembershipRevokedException{rethrow;}
  on TransportException catch(e){
    if(const {400,401,403,404,409,422}.contains(e.statusCode)) {
      return block();
    }
    return ReviewNoteDispatchState.deferred;
  }on FormatException{return block();}catch(_){return ReviewNoteDispatchState.deferred;}
  if(!stillSame()) {
    return ReviewNoteDispatchState.stale;
  }
  final seq=ack.serverSeq;
  if(ack.conflict||seq==null||seq<=r.expectedSeq) {
    return block();
  }
  // A matching server receipt is not permission to overwrite a newer local
  // revision. Park the original overlay on a mismatch; it stays recoverable.
  final after=_row(db,'records',r.record);
  if(!exactReviewRowMatches(after,r,applied:false)&&
      !exactReviewRowMatches(after,r,applied:true,serverSeq:seq)) {
    return block();
  }
  try{
    db.transaction((){
      if(!stillSame()) {
        throw StateError('Review ack state changed');
      }
      final latest=_row(db,'records',r.record);
      if(exactReviewRowMatches(latest,r,applied:false)){
        final parsed=parseRowDataInPlace(Map<String,Object?>.from(latest!));
        final updated={...parsed,'notes':r.notes,'_hlc':r.newHlc,'_origin':r.origin,
          'server_seq':seq,'_dirty':0,'_fmeta':{...readRowFMeta(parsed),'notes':r.newHlc}};
        // Only acknowledged notes/causal metadata; no dirty or clinical
        // activity mutation on receipt, no financial row rewrite over newer revision.
        ctx.repos.records.upsert(updated);
        setShadow(db,'records',r.record,splitSyncColumns(updated).domain);
      }
      if(!exactReviewRowMatches(_row(db,'records',r.record),r,applied:true,serverSeq:seq)){
        throw StateError('Review receipt version changed');
      }
      final receipt=reviewNoteReceiptKey(r.actor,r.mutation);
      final saved=_meta(db,receipt);
      if(saved==null||saved['user_id']!=owner) {
        throw StateError('Review receipt missing');
      }
      final data=jsonDecode('${saved['value']}');
      if(data is! Map||data['state']!='pending'||data['record']!=r.record||
          data['new_digest']!=reviewTextDigest(r.notes)) {
        throw StateError('Review receipt mismatch');
      }
      db.execute('UPDATE sync_meta SET value=? WHERE key=? AND user_id=?',
        [jsonEncode({...data,'state':'applied','server_seq':seq}),receipt,owner]);
      db.execute('DELETE FROM sync_meta WHERE key=? AND user_id=?',[key,owner]);
    });
    return ReviewNoteDispatchState.applied;
  }catch(_){return block();}
}
