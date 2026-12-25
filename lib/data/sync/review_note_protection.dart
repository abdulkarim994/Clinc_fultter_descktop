import 'dart:convert';
import '../db/local_db.dart';

const reviewNotePendingPrefix='qa.review.note.pending.v1.';
const reviewNoteBlockedPrefix='qa.review.note.blocked.v1.';
const reviewNoteReceiptPrefix='qa.review.note.receipt.v1.';
String reviewNoteKey(String prefix,String owner,String record)=>'$prefix${jsonEncode([owner,record])}';
String reviewNoteReceiptKey(String owner,String mutation)=>'$reviewNoteReceiptPrefix${jsonEncode([owner,mutation])}';
/// Global fail-closed cleanup guard, including malformed/foreign markers.
bool hasUnresolvedReviewNotes(LocalDb db){
  try{
    for(final table in const ['sync_meta','metadata']){
      if(db.queryFirst('SELECT 1 FROM $table WHERE key LIKE ? OR key LIKE ? LIMIT 1',
          ['$reviewNotePendingPrefix%','$reviewNoteBlockedPrefix%'])!=null) {
        return true;
      }
    }
    return false;
  }catch(_){return true;}
}
/// Null means malformed/unknown marker: hold all generic record writes.
Set<String>? protectedReviewNoteRecords(LocalDb db){
  try{
    final ids=<String>{};
    for(final table in const ['sync_meta','metadata']){
      for(final prefix in [reviewNotePendingPrefix,reviewNoteBlockedPrefix]){
        for(final row in db.query('SELECT key FROM $table WHERE key LIKE ?',['$prefix%'])){
          final raw=jsonDecode((row['key'] as String).substring(prefix.length));
          if(raw is! List||raw.length!=2||raw[0] is! String||raw[1] is! String||
             (raw[0] as String).isEmpty||(raw[1] as String).isEmpty) {
            return null;
          }
          ids.add(raw[1] as String);
        }
      }
    }
    return ids;
  }catch(_){return null;}
}

/// Device-local unresolved foreign/unknown intents must show attention, not
/// a falsely clean sync badge. Counts contain no owner or clinical fields.
int reviewNoteAttentionCount(LocalDb db,String? currentOwner){
  try{
    int total=0;
    for(final prefix in [reviewNotePendingPrefix,reviewNoteBlockedPrefix]){
      if(prefix==reviewNoteBlockedPrefix||currentOwner==null){
        total+=db.queryFirst('SELECT count(*) n FROM sync_meta WHERE key LIKE ?',
          ['$prefix%'])?['n'] as int? ??0;
      }else{
        total+=db.queryFirst('SELECT count(*) n FROM sync_meta WHERE key LIKE ? '
          'AND (user_id IS NULL OR user_id<>?)',['$prefix%',currentOwner])?['n'] as int? ??0;
      }
      total+=db.queryFirst('SELECT count(*) n FROM metadata WHERE key LIKE ?',
        ['$prefix%'])?['n'] as int? ??0;
    }
    return total;
  }catch(_){return 1;}
}
