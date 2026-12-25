/// Freshness is not coverage after local eviction. Only actual committed
/// live-row eviction invalidates alias-inclusive legacy history proofs.
library;

import '../db/local_db.dart';

const coldHistoryEvictionGenerationKey = 'patient.history.eviction_generation.v1';
const coldHistoryProofPrefix = 'cold_hist.';

int? coldHistoryEvictionGeneration(LocalDb db) {
  final row = db.queryFirst('SELECT value FROM sync_meta WHERE key=?',
      [coldHistoryEvictionGenerationKey]);
  if (row == null) return 0;
  final generation = int.tryParse('${row['value']}');
  return generation != null && generation >= 0 ? generation : null;
}

/// Runs in the same transaction as confirmed clinical-row eviction. Failed
/// proof invalidation rolls back deletion. Unknown legacy patient-name links
/// prevent narrower invalidation. Never changes clinical or pending rows.
void invalidateColdHistoryAfterEvictionInTx(LocalDb db) {
  if (!db.isInTransaction) throw StateError('Eviction proof requires transaction');
  final generation = coldHistoryEvictionGeneration(db);
  if (generation == null || generation >= 0x7ffffffffffffffe) {
    throw StateError('Invalid patient history eviction generation');
  }
  db.execute('DELETE FROM sync_meta WHERE substr(key,1,?)=?',
      [coldHistoryProofPrefix.length,coldHistoryProofPrefix]);
  db.execute('''
    INSERT OR REPLACE INTO sync_meta(key,value,user_id,updated_at)
    VALUES(?,?,?,datetime('now'))
  ''',[coldHistoryEvictionGenerationKey,'${generation+1}',db.getOwnerUid()??'']);
  if (coldHistoryEvictionGeneration(db) != generation+1) {
    throw StateError('History invalidation not persisted');
  }
}
