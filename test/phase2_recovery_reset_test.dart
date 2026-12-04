import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/sync/db_sync.dart';
import 'package:dental_clinic_flutter/data/sync/pull.dart';
import 'package:dental_clinic_flutter/data/sync/recovery_reset.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, Object?> _snapshot(LocalDb db) => {
  for (final row in db.query(
    "SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name",
  ))
    '${row['name']}': db
        .query('SELECT * FROM "${row['name']}"')
        .map((r) => Map<String, Object?>.from(r))
        .toList(),
};

void main() {
  late LocalDb db;
  setUp(() {
    db = LocalDb.open(':memory:');
    db.execute(
      "INSERT INTO records(id, data, _dirty, _deleted, _hlc) "
      "VALUES ('local-edit', '{}', 1, 0, '1700000000000:1:local'), "
      "('local-tombstone', '{}', 1, 1, '1700000000000:2:local')",
    );
    db.execute(
      "INSERT INTO patients(id, name, _dirty) VALUES ('patient', 'synthetic', 0)",
    );
    db.execute(
      "INSERT INTO settings(id, value, _dirty) VALUES ('app.config', '{}', 1)",
    );
    db.execute(
      "INSERT INTO sync_queue(action, table_name, record_id) VALUES ('upsert', 'records', 'local-edit')",
    );
    db.execute(
      "INSERT INTO pending_uploads(id, file_key, status) VALUES ('upload', 'synthetic-key', 'pending')",
    );
    for (final key in [
      'shadow:records:local-edit',
      'sync.attempts',
      'sync.quarantine',
      'range.fetchedMoneyMonths.v1',
      'range.debtsHistoryUpTo.v1',
      'clinical.evicted.v1',
      'sync.window.floor.v1',
      'filecode.server_floor.v1',
      'sync.archive.horizon',
      'sync.compaction.horizon',
      'sync.active_boot.v1',
    ]) {
      setMetaValue(db, key, 'protected:$key');
    }
    for (final key in [
      'license.cache',
      'local_auth_session',
      'dental_last_uid',
      'config.synthetic',
    ]) {
      db.execute('INSERT OR REPLACE INTO metadata(key, value) VALUES (?, ?)', [
        key,
        'protected:$key',
      ]);
    }
    setMetaValue(db, cursorKey, '42', 'unreliable-scope');
    setMetaValue(db, pullResumeKey, '42|100|70|9', 'other-scope');
  });
  tearDown(() => db.close());

  test(
    'reset removes only authoritative positions and durably requests hot replay',
    () {
      final before = _snapshot(db);
      resetSyncReadPositions(db);
      expect(getMetaValue(db, cursorKey), isNull);
      expect(getMetaValue(db, pullResumeKey), isNull);
      expect(getMetaValue(db, hotReplayKey), '1');
      expect(isHotReplayPending(db), isTrue);
      final after = _snapshot(db);
      final oldSync = (before['sync_meta'] as List)
          .cast<Map<String, Object?>>();
      final newSync = (after['sync_meta'] as List).cast<Map<String, Object?>>();
      expect(
        newSync.where((r) => r['key'] != hotReplayKey).toList(),
        oldSync
            .where((r) => r['key'] != cursorKey && r['key'] != pullResumeKey)
            .toList(),
      );
      before.remove('sync_meta');
      after.remove('sync_meta');
      expect(
        after,
        before,
        reason:
            'All domain, queue, upload, metadata and FTS tables survive byte-for-byte',
      );
      expect(db.queryFirst('PRAGMA synchronous')!.values.single, 2);
    },
  );

  for (final rejectedKey in [cursorKey, pullResumeKey]) {
    test(
      'SQLite rejection of $rejectedKey rolls back both deletions and intent',
      () {
        db.execute(
          '''CREATE TEMP TRIGGER reject_reset BEFORE DELETE ON sync_meta
        WHEN OLD.key = '$rejectedKey'
        BEGIN SELECT RAISE(ABORT, 'synthetic reset rejection'); END''',
        );
        final before = _snapshot(db);
        expect(() => resetSyncReadPositions(db), throwsA(isA<Exception>()));
        expect(_snapshot(db), before);
      },
    );
  }

  test('marker insert rejection rolls back both positions too', () {
    db.execute('''CREATE TEMP TRIGGER reject_intent BEFORE INSERT ON sync_meta
      WHEN NEW.key = '$hotReplayKey'
      BEGIN SELECT RAISE(ABORT, 'synthetic intent rejection'); END''');
    final before = _snapshot(db);
    expect(() => resetSyncReadPositions(db), throwsA(isA<Exception>()));
    expect(_snapshot(db), before);
  });

  test('reset and replay intent survive closing and reopening real SQLite', () {
    final dir = Directory.systemTemp.createTempSync('phase2_recovery_durable_');
    final path = '${dir.path}/replica.db';
    var disk = LocalDb.open(path);
    try {
      setMetaValue(disk, cursorKey, '42');
      setMetaValue(disk, pullResumeKey, '42|100|70|9');
      resetSyncReadPositions(disk);
      disk.close();
      disk = LocalDb.open(path);
      expect(getMetaValue(disk, cursorKey), isNull);
      expect(getMetaValue(disk, pullResumeKey), isNull);
      expect(getMetaValue(disk, hotReplayKey), '1');
      expect(isHotReplayPending(disk), isTrue);
      resetSyncReadPositions(disk);
      expect(isHotReplayPending(disk), isTrue);
    } finally {
      disk.close();
      dir.deleteSync(recursive: true);
    }
  });
}
