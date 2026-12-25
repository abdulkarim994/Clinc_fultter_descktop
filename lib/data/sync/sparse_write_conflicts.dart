/// Durable, account-scoped stop markers for sparse writes which cannot safely
/// use the legacy whole-row LWW endpoint. No patient payload is copied into
/// this metadata; the original dirty row remains the source of truth.
library;

import 'dart:convert';

import '../db/local_db.dart';
import 'context.dart';
import 'db_sync.dart';
import 'entities.dart';
import 'appointment_note_cas_queue.dart';
import 'merge/shadow_store.dart';

const sparseWriteConflictPrefix = 'sync.sparse.write.conflict.v1.';

String sparseWriteConflictMarkerKey(String owner, String entity, String id) =>
    '$sparseWriteConflictPrefix${jsonEncode([owner, entity, id])}';
String sparseRowKey(String entity, String id) => '$entity:$id';

/// A corrupt/foreign marker fails closed instead of making a row pushable.
Set<String> sparseWriteBlockedKeys(LocalDb db) {
  final owner = db.getOwnerUid();
  final keys = <String>{};
  for (final row in db.query('SELECT key,user_id FROM sync_meta WHERE key LIKE ?',
      ['$sparseWriteConflictPrefix%'])) {
    final key = row['key'] as String;
    final parts = jsonDecode(key.substring(sparseWriteConflictPrefix.length));
    if (owner == null || parts is! List || parts.length != 3 ||
        parts[0] != owner || row['user_id'] != owner ||
        parts[1] is! String || !syncEntities.contains(parts[1]) ||
        parts[2] is! String || (parts[2] as String).isEmpty) {
      throw const FormatException('Invalid sparse conflict marker scope');
    }
    keys.add(sparseRowKey(parts[1] as String, parts[2] as String));
  }
  return keys;
}

void recordSparseWriteBlock(SyncContext ctx, String entity, Row local,
    {required String reason, Row? remote}) {
  final owner = ctx.db.getOwnerUid();
  final id = local['id'];
  if (ctx.isStaleEpoch || owner == null || owner.isEmpty || id is! String || id.isEmpty ||
      !syncEntities.contains(entity)) {
    throw StateError('Invalid sparse conflict scope');
  }
  final key = sparseWriteConflictMarkerKey(owner, entity, id);
  // Strict SQL: metadata failure must fail the enclosing scoped transaction,
  // never allow a lost marker to certify a successful pull.
  ctx.db.execute('''
    INSERT INTO sync_meta(key,value,user_id,updated_at)
    VALUES (?,?,?,datetime('now')) ON CONFLICT(key) DO NOTHING
  ''', [key, jsonEncode({
    'reason': reason, 'local_seq': local['server_seq'],
    'local_hlc': local['_hlc'], 'remote_seq': remote?['server_seq'],
    'remote_hlc': remote?['_hlc'],
  }), owner]);
  if (ctx.db.queryFirst('SELECT 1 FROM sync_meta WHERE key=? AND user_id=?',
      [key,owner]) == null) {
    throw StateError('Sparse conflict marker not persisted');
  }
}

/// Keep dirty values during a sparse pull, regardless of HLC ordering.
/// Matching base revisions are not conflicts, but still require an atomic
/// write protocol before an existing row can be sent. Dedicated note CAS
/// owns its own guarded receipt and must retain its local row until ACK.
bool preserveSparseDirtyRow(SyncContext ctx, String entity, Row? local, Row remote) {
  if (!ctx.sparseReplication || !isDirty(local)) return false;
  final row = local!;
  final id = row['id'] as String;
  final owner = ctx.db.getOwnerUid();
  if (entity == 'appointments' && owner != null && ctx.db.queryFirst(
      'SELECT 1 FROM sync_meta WHERE key=? AND user_id=?',
      [appointmentCasKey(owner,id),owner]) != null) {
    return true;
  }
  final localSeq = int.tryParse('${row['server_seq'] ?? ''}');
  final remoteSeq = int.tryParse('${remote['server_seq'] ?? ''}');
  if (entity == 'settings' || remoteSeq == null ||
      ((localSeq == null || remoteSeq > localSeq) &&
          (row['_hlc'] != remote['_hlc'] || isTombstone(row) != isTombstone(remote)))) {
    recordSparseWriteBlock(ctx,entity,row, reason: 'remote_revision_changed',remote: remote);
  }
  // Even an old/equal base must not overwrite the original dirty row.
  return true;
}

/// Only never-synced live appends may use the generic endpoint in sparse
/// mode. Existing and ambiguous rows require a dedicated revision protocol.
/// This is a guard, not an automatic conflict resolver or universal CAS.
bool canPushSparseAppend(SyncContext ctx, String entity, Row row) {
  if (!ctx.sparseReplication) return true;
  final id = row['id'];
  if (id is! String || id.isEmpty || !syncEntities.contains(entity)) return false;
  final stored = ctx.db.queryFirst('SELECT server_seq FROM $entity WHERE id=?', [id]);
  if (entity == 'settings' || stored == null || stored['server_seq'] != null ||
      row['server_seq'] != null || isTombstone(row) ||
      getShadow(ctx.db,entity,id) != null) {
    recordSparseWriteBlock(ctx,entity,row, reason: 'revision_protocol_required');
    return false;
  }
  return true;
}
