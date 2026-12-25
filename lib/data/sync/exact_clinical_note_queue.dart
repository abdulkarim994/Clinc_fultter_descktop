/// Durable encrypted local-only outbox; never serialized as a generic row,
/// settings key, legacy alias, or diagnostic payload.
library;
import 'dart:convert';
import 'package:crypto/crypto.dart' show sha256;
import '../cloud/exact_clinical_notes.dart';
import '../cloud/supabase_transport.dart' show TransportException;
import '../cloud/membership_transport.dart' show MembershipRevokedException;
import '../db/local_db.dart';
import 'context.dart';

const clinicalNotePendingPrefix='qa.exact.clinical.note.pending.v1.';
const clinicalNoteBlockedPrefix='qa.exact.clinical.note.blocked.v1.';
const clinicalNoteReceiptPrefix='qa.exact.clinical.note.receipt.v1.';

String _scope(String actor,String clinic,String patient)=>
    base64Url.encode(utf8.encode(jsonEncode([actor,clinic,patient]))).replaceAll('=','');
String clinicalNoteKey(String prefix,ExactClinicalNoteDraft note)=>
    '$prefix${_scope(note.actorId,note.clinicId,note.patientId)}.${note.id}';
String _bodyHash(String body)=>sha256.convert(utf8.encode(body)).toString();
Row? _metadata(LocalDb db,String key)=>db.queryFirst(
    'SELECT key,value,user_id FROM sync_meta WHERE key=?',[key]);

class ExactClinicalNoteLocalState {
  const ExactClinicalNoteLocalState(this.intent,{required this.blocked});
  final ExactClinicalNoteIntent intent;
  final bool blocked;
}
class ExactClinicalNoteOutbox {
  const ExactClinicalNoteOutbox(this.db);
  final LocalDb db;
  /// Same operation is idempotent; changing its body or scope is refused.
  bool hasPrior(ExactClinicalNoteDraft draft) {
    draft.validate();
    if(db.getOwnerUid()!=draft.actorId) {
      throw StateError('Clinical note owner changed');
    }
    for(final prefix in [clinicalNotePendingPrefix,clinicalNoteBlockedPrefix,clinicalNoteReceiptPrefix]){
      final expectedKey=clinicalNoteKey(prefix,draft);
      final suffix='.${draft.id}';
      if(db.queryFirst('''
        SELECT key FROM sync_meta WHERE user_id=? AND key>=? AND key<?
          AND substr(key,-length(?))=? AND key<>? LIMIT 1
      ''',[draft.actorId,prefix,'$prefix\uffff',suffix,suffix,expectedKey])!=null){
        throw StateError('Clinical note operation reused across scope');
      }
    }
    for(final prefix in [clinicalNotePendingPrefix,clinicalNoteBlockedPrefix]){
      final row=_metadata(db,clinicalNoteKey(prefix,draft));
      if(row==null) {
        continue;
      }
      final stored=ExactClinicalNoteIntent.decode(jsonDecode('${row['value']}')).draft;
      if(row['user_id']!=draft.actorId || stored.actorId!=draft.actorId ||
          stored.patientId!=draft.patientId || stored.clinicId!=draft.clinicId ||
          stored.id!=draft.id || stored.body!=draft.body){
        throw StateError('Clinical note operation reused');
      }
      return true;
    }
    final receipt=_metadata(db,clinicalNoteKey(clinicalNoteReceiptPrefix,draft));
    if(receipt==null) {
      return false;
    }
    final value=jsonDecode('${receipt['value']}');
    if(receipt['user_id']!=draft.actorId || value is! Map || value['digest']!=_bodyHash(draft.body)){
      throw StateError('Clinical note receipt mismatch');
    }
    return true;
  }
  void stage(ExactClinicalNoteIntent intent) {
    final d=intent.draft;
    if(!db.isInTransaction || db.getOwnerUid()!=d.actorId || hasPrior(d) ||
        intent.registrySeq<=0 || intent.localCreatedMs<=0){
      throw StateError('Exact note requires new current-owner transaction');
    }
    db.execute('INSERT INTO sync_meta(key,value,user_id) VALUES (?,?,?)',[
      clinicalNoteKey(clinicalNotePendingPrefix,d),jsonEncode(intent.toJson()),d.actorId,
    ]);
  }
  int count(String prefix,String owner)=>db.queryFirst('''
    SELECT count(*) AS n FROM sync_meta WHERE user_id=? AND key>=? AND key<?
  ''',[owner,prefix,'$prefix\uffff'])?['n'] as int? ?? 0;
  /// At most twenty local unresolved exact-scope notes; caller verifies live
  /// owner/clinic/patient/route permission before displaying any body.
  List<ExactClinicalNoteLocalState> readUnresolved({
    required String owner,required String clinic,required String patient,
  }){
    if(db.getOwnerUid()!=owner) {
      return const [];
    }
    final out=<ExactClinicalNoteLocalState>[];
    for(final prefix in [clinicalNotePendingPrefix,clinicalNoteBlockedPrefix]){
      final scope='$prefix${_scope(owner,clinic,patient)}.';
      final rows=db.query('''
        SELECT key,user_id,value FROM sync_meta
         WHERE user_id=? AND key>=? AND key<? ORDER BY key DESC LIMIT 20
      ''',[owner,scope,'$scope\uffff']);
      for(final row in rows){
        try{
          final intent=ExactClinicalNoteIntent.decode(jsonDecode('${row['value']}'));
          final d=intent.draft;
          if(d.actorId==owner && d.clinicId==clinic && d.patientId==patient &&
              row['key']==clinicalNoteKey(prefix,d)){
            out.add(ExactClinicalNoteLocalState(intent,blocked:prefix==clinicalNoteBlockedPrefix));
          }
        }catch(_){/* malformed durable intent retained, never displayed */}
      }
    }
    out.sort((a,b)=>b.intent.localCreatedMs.compareTo(a.intent.localCreatedMs));
    return List.unmodifiable(out.take(20));
  }
}
enum ExactNoteDispatchState { applied, deferred, blocked, stale }

/// One create-only intent per pass. Preserve text on conflict or rejection;
/// only a matching receipt may atomically replace it by a digest-only receipt.
Future<ExactNoteDispatchState?> dispatchOneExactClinicalNote(SyncContext ctx) async{
  final db=ctx.db;
  final owner=db.getOwnerUid();
  bool current()=>owner!=null && !ctx.isStaleEpoch &&
      db.getOwnerUid()==owner && ctx.isOnline();
  if(!current()) {
    return null;
  }
  final row=db.queryFirst('''
    SELECT key,value,user_id FROM sync_meta
     WHERE user_id=? AND key>=? AND key<? ORDER BY key LIMIT 1
  ''',[owner,clinicalNotePendingPrefix,'$clinicalNotePendingPrefix\uffff']);
  if(row==null) {
    return null;
  }
  final key='${row['key']}', value='${row['value']}';
  bool stillSame(){
    if(!current()) {
      return false;
    }
    final local=_metadata(db,key);
    return local?['user_id']==owner && local?['value']==value;
  }
  ExactNoteDispatchState block(){
    if(!stillSame()) {
      return ExactNoteDispatchState.stale;
    }
    final blocked='$clinicalNoteBlockedPrefix${key.substring(clinicalNotePendingPrefix.length)}';
    try{
      db.transaction((){
        if(!stillSame() || _metadata(db,blocked)!=null){
          throw StateError('Clinical note parking changed');
        }
        db.execute('UPDATE sync_meta SET key=? WHERE key=? AND user_id=?',[blocked,key,owner]);
      });
      return ExactNoteDispatchState.blocked;
    }catch(_){return ExactNoteDispatchState.deferred;}
  }
  final ExactClinicalNoteIntent intent;
  try{intent=ExactClinicalNoteIntent.decode(jsonDecode(value));}catch(_){return block();}
  final d=intent.draft;
  if(d.actorId!=owner || key!=clinicalNoteKey(clinicalNotePendingPrefix,d)){
    return block();
  }
  final transport=ctx.transport;
  if(transport is! ExactClinicalNoteTransport) {
    return block();
  }
  if(db.queryFirst('''
    SELECT 1 FROM patients WHERE id=? AND owner_uid=? AND clinic_id=?
      AND _deleted=0 AND _dirty=0 AND server_seq=?
  ''',[d.patientId,owner,d.clinicId,intent.registrySeq])==null){
    return block();
  }
  final ExactClinicalNoteAck ack;
  try{
    ack=await (transport as ExactClinicalNoteTransport).applyExactClinicalNote(intent);
  } on MembershipRevokedException {
    rethrow;
  } on TransportException catch(error){
    if(const {400,401,403,404,409,422}.contains(error.statusCode)) {
      return block();
    }
    return ExactNoteDispatchState.deferred;
  } on FormatException{
    return block();
  }catch(_){return ExactNoteDispatchState.deferred;}
  if(!stillSame()) {
    return ExactNoteDispatchState.stale;
  }
  if(ack.conflict || ack.createdAt==null) {
    return block();
  }
  final receipt=clinicalNoteKey(clinicalNoteReceiptPrefix,d);
  try{
    db.transaction((){
      if(!stillSame() || _metadata(db,receipt)!=null){
        throw StateError('Clinical note receipt state changed');
      }
      db.execute('INSERT INTO sync_meta(key,value,user_id) VALUES (?,?,?)',[
        receipt,jsonEncode({'protocol':1,'digest':_bodyHash(d.body),
          'created_at':ack.createdAt,'registry_seq':intent.registrySeq}),owner,
      ]);
      db.execute('DELETE FROM sync_meta WHERE key=? AND user_id=?',[key,owner]);
    });
  }catch(_){return ExactNoteDispatchState.deferred;}
  return ExactNoteDispatchState.applied;
}
