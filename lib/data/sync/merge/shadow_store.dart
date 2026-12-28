/// ============================================================================
///  Shadow (baseline) store — literal port of sync/merge/shadowStore.js
/// ============================================================================
///
///  The 3-way merge needs a BASE: the last value this device knew the server
///  had for a row. Stored in the EXISTING `sync_meta` key/value store (zero
///  schema migration, fully additive):
///    key  = `shadow:<entity>:<id>`
///    value= JSON of the row's DOMAIN fields only.
library;

import 'dart:convert';

import '../../db/local_db.dart';
import '../db_sync.dart';
import 'merge_engine.dart' show missing;

String _keyFor(String entity, String id) => 'shadow:$entity:$id';

/// Read the baseline domain snapshot for a row, or null if none yet.
Map<String, Object?>? getShadow(LocalDb db, String entity, String? id,
    {bool strict = false}) {
  if (entity.isEmpty || id == null || id.isEmpty) return null;
  try {
    final row = db.queryFirst('SELECT value FROM sync_meta WHERE key = ?',
        [_keyFor(entity, id)]);
    final value = row?['value'];
    if (value == null) return null; // New local row or a cleared tombstone.
    final parsed = jsonDecode(value as String);
    if (parsed is! Map) throw const FormatException('Invalid merge baseline');
    return Map<String, Object?>.from(parsed);
  } catch (_) {
    // A pending change cannot safely infer deletions from a damaged base.
    if (strict) rethrow;
    return null;
  }
}

/// Write/replace the baseline domain snapshot for a row.
void setShadow(LocalDb db, String entity, String id, Object? domain,
    {bool strict = false}) {
  if (entity.isEmpty || id.isEmpty || domain == null) return;
  final write = strict ? writeMetaValue : setMetaValue;
  write(db, _keyFor(entity, id), jsonEncode(domain));
}

/// Clear the baseline (row deleted / tombstoned) to keep the store bounded.
void clearShadow(LocalDb db, String entity, String id) {
  try {
    setMetaValue(db, _keyFor(entity, id), null);
  } catch (_) {/* best-effort */}
}

/// Apply a planner's shadow instruction:
///   [missing] → leave untouched · null → clear · map → set.
void applyShadowPlan(LocalDb db, String entity, String id, Object? baseline) {
  if (identical(baseline, missing)) return;
  if (baseline == null) {
    writeMetaValue(db, _keyFor(entity, id), null);
    return;
  }
  setShadow(db, entity, id, baseline, strict: true);
}
