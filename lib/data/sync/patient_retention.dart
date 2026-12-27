import 'dart:convert';

import '../db/local_db.dart';
import 'transport.dart' show PullRow;

/// The current calendar month plus this many preceding calendar months.
const retainedPreviousMonths = 1;

// Local metadata only. The owner is checked again before any cache removal.
const _edit = 'patient.edit.v1:';
const _ownerEdit = 'patient.edit.v2:';
String _editPrefix(String owner) => '$_ownerEdit${Uri.encodeComponent(owner)}:';
const _read = 'patient.read.v1:';
const _tables = {'records', 'prosthetics'};

String _month(DateTime date) =>
    '${date.year}-${date.month.toString().padLeft(2, "0")}';

/// Record the intent only on a local write. Downloading or scrolling never
/// extends the edit lease. Unsynced rows have their own unconditional guard.
void retainPatientEdit(LocalDb db, String entity, Map row, {DateTime? now}) {
  final owner = db.getOwnerUid();
  if (owner == null || owner.isEmpty || entity == 'settings') return;
  final id = (entity == 'patients' ? row['id'] : row['patient_id'])
      ?.toString()
      .trim();
  if (id == null || id.isEmpty) return;
  db.execute(
    'INSERT OR REPLACE INTO sync_meta(key,value,user_id) VALUES(?,?,?)',
    ['${_editPrefix(owner)}$id', _month(now ?? DateTime.now()), owner],
  );
}

Set<String> editedPatients(LocalDb db, String windowStart) {
  final owner = db.getOwnerUid();
  if (owner == null) return const {};
  final active = <String>{};
  for (final prefix in [_edit, _editPrefix(owner)]) {
    db.execute(
      'DELETE FROM sync_meta WHERE key GLOB ? AND value < ? AND user_id=?',
      ['$prefix*', windowStart, owner],
    );
    for (final row in db.query(
      'SELECT key FROM sync_meta WHERE key GLOB ? AND user_id=?',
      ['$prefix*', owner],
    )) {
      active.add((row['key'] as String).substring(prefix.length));
    }
  }
  return active;
}

/// Tag only copies that were absent before a bounded history read. A later
/// change to the server sequence makes a tag ineligible. Never tag debts,
/// tombstones, local writes, or previously stored unrelated data.
class HistoryCopies {
  HistoryCopies._(this.owner, this.missing);
  final String owner;
  final Map<String, Map<String, int>> missing;

  static HistoryCopies? capture(LocalDb db, List<PullRow> rows) {
    final owner = db.getOwnerUid();
    if (owner == null || owner.isEmpty) return null;
    final missing = <String, Map<String, int>>{};
    for (final row in rows) {
      if (!_tables.contains(row.entity) ||
          row.deleted ||
          row.serverSeq <= 0 ||
          row.id.isEmpty) {
        continue;
      }
      (missing[row.entity] ??= {})[row.id] = row.serverSeq;
    }
    for (final entry in missing.entries) {
      final ids = entry.value;
      for (final old in db.query(
        'SELECT id FROM ${entry.key} WHERE id IN (SELECT value FROM json_each(?))',
        [jsonEncode(ids.keys.toList())],
      )) {
        ids.remove(old['id']);
      }
    }
    return HistoryCopies._(owner, missing);
  }

  void mark(LocalDb db, {DateTime? now}) {
    if (owner != db.getOwnerUid()) return;
    final time = (now ?? DateTime.now()).toUtc().toIso8601String();
    for (final entry in missing.entries) {
      if (entry.value.isEmpty) continue;
      db.execute(
        '''
        INSERT OR REPLACE INTO sync_meta(key,value,user_id,updated_at)
        SELECT ? || r.id, CAST(r.server_seq AS TEXT), ?, ?
          FROM json_each(?) j JOIN ${entry.key} r ON r.id=j.key
         WHERE r.server_seq=j.value AND r._dirty=0 AND r._deleted=0
           AND r.owner_uid=?
      ''',
        ['$_read${entry.key}:', owner, time, jsonEncode(entry.value), owner],
      );
    }
  }
}

/// Only these proven server copies may be released from an already partial
/// month. That month stays marked incomplete. Never rebuild totals from it.
Set<String> expiredCopies(
  LocalDb db,
  String table,
  String month,
  DateTime now,
) {
  final owner = db.getOwnerUid();
  if (!_tables.contains(table) || owner == null) return const {};
  return {
    for (final r in db.query(
      '''
      SELECT r.id FROM $table r JOIN sync_meta m ON m.key=? || r.id
      WHERE r.owner_uid=? AND m.user_id=? AND r.server_seq>0 AND r._dirty=0 AND r._deleted=0
        AND CAST(r.server_seq AS TEXT)=m.value AND m.updated_at<?
        AND r.date>=? AND r.date<?
    ''',
      [
        '$_read$table:',
        owner,
        owner,
        now.toUtc().subtract(const Duration(days: 1)).toIso8601String(),
        '$month-01',
        '$month-32',
      ],
    ))
      r['id'] as String,
  };
}

void forgetCopies(LocalDb db, String table, List<String> ids) {
  if (!_tables.contains(table)) return;
  db.execute(
    'DELETE FROM sync_meta WHERE user_id=? AND key IN (SELECT ? || value FROM json_each(?))',
    [db.getOwnerUid(), '$_read$table:', jsonEncode(ids)],
  );
}
