import 'dart:io';
import 'package:dental_clinic_flutter/data/db/bootstrap.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/db/migrations.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart' show sqlite3;

void main() {
  test(
    'partial DDL and version bump roll back together with a nonempty outbox',
    () {
      final dir = Directory.systemTemp.createTempSync();
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}/upgrade.db';
      final local = LocalDb.open(path);
      Repositories(local).records.upsertLocal({
        'id': 'visit',
        'name': 'test',
        'date': '2026-10-09',
        'amount': 2.25,
      });
      final raw = local.db;
      raw.execute(
        "insert into sync_queue(action,table_name,record_id,data)values('insert','records','visit','pending')",
      );
      raw.execute('pragma user_version=100');
      final row = local.query('select * from records');
      final queue = local.query('select * from sync_queue');
      expect(
        () => atomicSchemaUpgrade<void>(raw, () {
          raw.execute('alter table records add column abandoned text');
          raw.execute(
            'delete from sync_queue;delete from records;pragma user_version=101',
          );
          throw StateError('interrupted');
        }),
        throwsStateError,
      );
      expect(SqliteMigrationShim(raw).getUserVersion(), 100);
      expect(local.query('select * from sync_queue'), queue);
      expect(local.query('select * from records'), row);
      expect(
        () =>
            atomicSchemaUpgrade(raw, () => raw.execute('delete from records')),
        throwsStateError,
      );
      local.close();
      final next = LocalDb.open(path);
      addTearDown(next.close);
      expect(
        SqliteMigrationShim(next.db).getUserVersion(),
        kLatestSchemaVersion,
      );
      expect(next.query('select * from sync_queue'), queue);
      expect(next.query('select * from records'), row);
    },
  );
  test('an older client refuses a newer schema before any writes', () {
    final db = sqlite3.openInMemory();
    addTearDown(db.close);
    db.execute('pragma user_version=${kLatestSchemaVersion + 1}');
    expect(() => bootstrapSchema(db), throwsStateError);
    expect(db.select('select name from sqlite_master'), isEmpty);
  });
}
