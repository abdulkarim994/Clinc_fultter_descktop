import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/sync/selective_cache_dry_run.dart';
import 'package:dental_clinic_flutter/data/sync/selective_cache_policy.dart';
import 'package:dental_clinic_flutter/data/sync/selective_cache_storage_size.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

int fileBytes(String path) {
  final file = File(path);
  return file.existsSync() ? file.lengthSync() : 0;
}

void main() {
  test('encrypted SQLite samples main/WAL/SHM/journal files without writes', () {
    final directory = Directory.systemTemp.createTempSync('qa_cache_size_');
    final path = p.join(directory.path, 'synthetic.db');
    final db = LocalDb.open(path, encryptionKey: 'c' * 64)
      ..setOwnerUid('synthetic-storage-account');
    addTearDown(() {
      db.close();
      directory.deleteSync(recursive: true);
    });
    // Synthesize independent WAL growth without real patient data. No
    // checkpoint/vacuum is invoked by the telemetry under test.
    db.execute('PRAGMA wal_autocheckpoint = 0');
    db.execute('CREATE TABLE size_qa_payload(v BLOB)');
    for (var i = 0; i < 4; i++) {
      db.execute('INSERT INTO size_qa_payload VALUES (zeroblob(65536))');
    }
    final walBefore = fileBytes('$path-wal');
    expect(walBefore, greaterThan(0));
    final changesBefore = db.queryFirst('SELECT total_changes() AS n')?['n'];
    final before = measureSelectiveCacheStorage(db, targetBytes: 1);
    final size = before.database!;
    expect(size.mainFileBytes, fileBytes(path));
    expect(size.walFileBytes, walBefore);
    expect(size.shmFileBytes, fileBytes('$path-shm'));
    expect(size.journalFileBytes, fileBytes('$path-journal'));
    expect(size.databaseFamilyFileBytes,
        fileBytes(path) + walBefore + fileBytes('$path-shm') +
        fileBytes('$path-journal'));
    expect(size.pageSize, db.queryFirst('PRAGMA page_size')?['page_size']);
    expect(size.pageCount, db.queryFirst('PRAGMA page_count')?['page_count']);
    expect(size.logicalPageBytes, greaterThan(0));
    expect(size.reusablePageBytes, lessThanOrEqualTo(size.logicalPageBytes));
    expect(before.status, CacheStoragePressureStatus.databaseAboveTarget);
    expect(before.databaseOverTargetBytes, size.databaseFamilyFileBytes - 1);
    expect(before.activeCacheBytes, isNull);
    expect(before.includesExternalAttachments, isFalse);
    expect(before.cacheBudgetCertified, isFalse);
    expect(before.mayEvict, isFalse);
    expect(db.queryFirst('SELECT total_changes() AS n')?['n'], changesBefore);
    expect(fileBytes('$path-wal'), walBefore);
  });

  test('dry-run report respects configured target but never certifies cache size', () {
    final directory = Directory.systemTemp.createTempSync('qa_cache_pressure_');
    final path = p.join(directory.path, 'synthetic.db');
    final db = LocalDb.open(path, encryptionKey: 'c' * 64)
      ..setOwnerUid('synthetic-storage-account');
    addTearDown(() {
      db.close();
      directory.deleteSync(recursive: true);
    });
    final dry = SelectiveCacheDryRun(db,
      readProof: ({required owner, required clinic, required rows}) async =>
          throw StateError('Storage pressure must not request server proof'),
      isOnline: () => false, isIdle: () => true,
      runtimeProtections: (_) => null,
      targetBytes: selectiveCacheTargetBytes,
    );
    final sample = dry.measureStoragePressure();
    expect(sample.targetBytes, 250 * 1024 * 1024);
    expect(sample.status, CacheStoragePressureStatus.databaseAtOrBelowTarget);
    expect(sample.databaseOverTargetBytes, 0);
    expect(sample.activeCacheBytes, isNull);
    expect(sample.cacheBudgetCertified, isFalse);
    expect(sample.mayEvict, isFalse);
  });

  test('memory-only, no owner, and in-transaction measurement are unknown', () {
    final memory = LocalDb.open(':memory:')..setOwnerUid('synthetic');
    addTearDown(memory.close);
    expect(measureSelectiveCacheStorage(memory).status,
        CacheStoragePressureStatus.unknown);
    expect(measureSelectiveCacheStorage(memory).databaseOverTargetBytes, isNull);

    final directory = Directory.systemTemp.createTempSync('qa_cache_unknown_');
    final file = LocalDb.open(p.join(directory.path, 'synthetic.db'));
    addTearDown(() {
      file.close();
      directory.deleteSync(recursive: true);
    });
    expect(measureSelectiveCacheStorage(file).status,
        CacheStoragePressureStatus.unknown);
    file.setOwnerUid('synthetic');
    file.transaction(() {
      final report = measureSelectiveCacheStorage(file);
      expect(report.status, CacheStoragePressureStatus.unknown);
      expect(report.database, isNull);
      expect(report.mayEvict, isFalse);
    });
    expect(() => measureSelectiveCacheStorage(file, targetBytes: 0),
        throwsArgumentError);
  });
}
