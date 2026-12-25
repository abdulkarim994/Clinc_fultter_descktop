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
    // Corroborate SQLite's open path against the actual synthetic file. Do
    // not emit the path in the test failure reason.
    final mainRows = db.query('PRAGMA database_list')
        .where((row) => row['name'] == 'main').toList();
    expect(mainRows, hasLength(1));
    final reportedPath = mainRows.single['file'];
    expect(reportedPath is String && reportedPath.isNotEmpty, isTrue,
        reason: 'SQLCipher has a verifiable main file');
    expect(File(reportedPath as String).resolveSymbolicLinksSync() ==
        File(path).resolveSymbolicLinksSync(), isTrue,
        reason: 'SQLCipher main path corroborates storage fixture');
    // In WAL mode the journal is absent. Dart typeSync alone cannot
    // distinguish this from inaccessible paths; the native length lookup
    // must carry the exact supported missing-file error.
    expect(FileSystemEntity.typeSync('$path-journal', followLinks: false),
        FileSystemEntityType.notFound);
    expect(() => File('$path-journal').lengthSync(),
        throwsA(isA<FileSystemException>().having(
            (error) => error.osError?.errorCode, 'missing-file OS code', 2)));
    // SQLCipher's keyed PRAGMA page_size is a codec override: unlike
    // ordinary SQLite, its single cell is decimal TEXT and the column is
    // called cipher_page_size. Do not silently use a default page size.
    final sizeRows = db.query('PRAGMA page_size');
    expect(sizeRows, hasLength(1));
    expect(sizeRows.single.keys.single, 'cipher_page_size');
    final rawPageSize = sizeRows.single.values.single;
    expect(rawPageSize, '4096');
    final countRows = db.query('PRAGMA page_count');
    final freeRows = db.query('PRAGMA freelist_count');
    expect(countRows, hasLength(1));
    expect(freeRows, hasLength(1));
    expect(countRows.single.values.single, isA<int>());
    expect(freeRows.single.values.single, isA<int>());
    final before = measureSelectiveCacheStorage(db, targetBytes: 1);
    expect(before.database, isNotNull,
        reason: 'Storage sample unavailable: ${before.unknownReason}');
    final size = before.database!;
    expect(size.mainFileBytes, fileBytes(path));
    expect(size.walFileBytes, walBefore);
    expect(size.shmFileBytes, fileBytes('$path-shm'));
    expect(size.journalFileBytes, 0);
    expect(size.journalFileBytes, fileBytes('$path-journal'));
    expect(size.databaseFamilyFileBytes,
        fileBytes(path) + walBefore + fileBytes('$path-shm') +
        fileBytes('$path-journal'));
    expect(size.pageSize, int.parse(rawPageSize as String));
    expect(size.pageCount, countRows.single.values.single);
    expect(size.freelistCount, freeRows.single.values.single);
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

  test('unkeyed SQLite retains ordinary INTEGER page metadata', () {
    final directory = Directory.systemTemp.createTempSync('qa_plain_pages_');
    final db = LocalDb.open(p.join(directory.path, 'synthetic.db'))
      ..setOwnerUid('synthetic-storage-account');
    addTearDown(() {
      db.close();
      directory.deleteSync(recursive: true);
    });
    final raw = db.query('PRAGMA page_size');
    expect(raw, hasLength(1));
    expect(raw.single.keys.single, 'page_size');
    expect(raw.single.values.single, isA<int>());
    final report = measureSelectiveCacheStorage(db);
    expect(report.database, isNotNull,
        reason: 'Storage sample unavailable: ${report.unknownReason}');
    expect(report.database!.pageSize, raw.single.values.single);
    expect(report.mayEvict, isFalse);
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
    expect(sample.status, CacheStoragePressureStatus.databaseAtOrBelowTarget,
        reason: 'Storage sample unavailable: ${sample.unknownReason}');
    expect(sample.databaseOverTargetBytes, 0);
    expect(sample.activeCacheBytes, isNull);
    expect(sample.cacheBudgetCertified, isFalse);
    expect(sample.mayEvict, isFalse);
  });

  test('a non-file optional sidecar is unknown, not zero bytes', () {
    final directory = Directory.systemTemp.createTempSync('qa_invalid_sidecar_');
    final path = p.join(directory.path, 'synthetic.db');
    final db = LocalDb.open(path, encryptionKey: 'c' * 64)
      ..setOwnerUid('synthetic-storage-account');
    final journalDirectory = Directory('$path-journal');
    addTearDown(() {
      if (journalDirectory.existsSync()) journalDirectory.deleteSync();
      db.close();
      directory.deleteSync(recursive: true);
    });
    expect(FileSystemEntity.typeSync(journalDirectory.path, followLinks: false),
        FileSystemEntityType.notFound);
    journalDirectory.createSync();
    final sample = measureSelectiveCacheStorage(db);
    expect(sample.status, CacheStoragePressureStatus.unknown);
    expect(sample.unknownReason, CacheStorageUnknownReason.optionalSidecar);
    expect(sample.database, isNull);
    expect(sample.mayEvict, isFalse);
  });

  test('dangling optional sidecar link is unknown, not absence', () {
    if (Platform.isWindows) return; // Link creation requires extra privileges.
    final directory = Directory.systemTemp.createTempSync('qa_link_sidecar_');
    final path = p.join(directory.path, 'synthetic.db');
    final db = LocalDb.open(path, encryptionKey: 'c' * 64)
      ..setOwnerUid('synthetic-storage-account');
    final journalLink = Link('$path-journal');
    addTearDown(() {
      if (journalLink.existsSync()) journalLink.deleteSync();
      db.close();
      directory.deleteSync(recursive: true);
    });
    journalLink.createSync(p.join(directory.path, 'absent-target'));
    expect(FileSystemEntity.typeSync(journalLink.path, followLinks: false),
        FileSystemEntityType.link);
    final sample = measureSelectiveCacheStorage(db);
    expect(sample.unknownReason, CacheStorageUnknownReason.optionalSidecar);
    expect(sample.database, isNull);
    expect(sample.mayEvict, isFalse);
  });

  test('memory-only, no owner, and in-transaction measurement are unknown', () {
    final memory = LocalDb.open(':memory:')..setOwnerUid('synthetic');
    addTearDown(memory.close);
    expect(measureSelectiveCacheStorage(memory).status,
        CacheStoragePressureStatus.unknown);
    expect(measureSelectiveCacheStorage(memory).databaseOverTargetBytes, isNull);
    expect(measureSelectiveCacheStorage(memory).unknownReason,
        CacheStorageUnknownReason.mainPath);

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
      expect(report.unknownReason, CacheStorageUnknownReason.accountOrTransaction);
      expect(report.mayEvict, isFalse);
    });
    expect(() => measureSelectiveCacheStorage(file, targetBytes: 0),
        throwsArgumentError);
  });
}
