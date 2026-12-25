/// Non-destructive size telemetry for the currently open local database.
/// The storage is shared with canonical records, indices and pending changes:
/// SQLite file length is NOT the size of evictable patient cache rows.
/// No file content, path, patient ID or owner identifier leaves this module.
library;

import 'dart:io';

import '../db/local_db.dart';
import 'account_epoch.dart';
import 'selective_cache_policy.dart';

enum CacheStoragePressureStatus {
  unknown,
  databaseAtOrBelowTarget,
  databaseAboveTarget,
}

/// Sampled file *lengths*, not filesystem allocated-block counts. WAL/SHM
/// and rollback journal are included separately; logical page bytes and
/// reusable freelist bytes are informative, never added to the file total.
class CacheDatabaseSize {
  const CacheDatabaseSize({
    required this.mainFileBytes,
    required this.walFileBytes,
    required this.shmFileBytes,
    required this.journalFileBytes,
    required this.pageSize,
    required this.pageCount,
    required this.freelistCount,
  });

  final int mainFileBytes, walFileBytes, shmFileBytes, journalFileBytes;
  final int pageSize, pageCount, freelistCount;

  int get databaseFamilyFileBytes =>
      mainFileBytes + walFileBytes + shmFileBytes + journalFileBytes;
  int get logicalPageBytes => pageSize * pageCount;
  int get reusablePageBytes => pageSize * freelistCount;
}

class CacheStoragePressure {
  const CacheStoragePressure({
    required this.targetBytes,
    required this.database,
  });

  final int targetBytes;

  /// Null means unmeasurable, not zero (memory-only DB, file access failure,
  /// concurrent change, stale account, or unsupported storage layout).
  final CacheDatabaseSize? database;

  CacheStoragePressureStatus get status {
    final sample = database;
    if (sample == null) return CacheStoragePressureStatus.unknown;
    return sample.databaseFamilyFileBytes > targetBytes
        ? CacheStoragePressureStatus.databaseAboveTarget
        : CacheStoragePressureStatus.databaseAtOrBelowTarget;
  }

  /// Pressure of the complete main database file family, not removable bytes.
  int? get databaseOverTargetBytes {
    final sample = database;
    if (sample == null) return null;
    return selectiveCacheBytesOverTarget(sample.databaseFamilyFileBytes,
        targetBytes: targetBytes);
  }

  // Shared SQLite storage cannot attribute page/index/WAL bytes to a cache
  // generation. External attachments are not measured by this probe either.
  int? get activeCacheBytes => null;
  bool get includesExternalAttachments => false;
  bool get cacheBudgetCertified => false;
  bool get mayEvict => false;
}

typedef _Pages = ({int size, int count, int free});
typedef _Lengths = ({int main, int wal, int shm, int journal});

/// No VACUUM, checkpoint, file enumeration, transaction, or row scan. A
/// closed/stale/in-memory/unstable DB returns unknown rather than extrapolate
/// from JSON or treat an inaccessible WAL as zero. A stable double sample
/// is still observational: it is not a transactionally guaranteed eviction
/// budget and does not measure attachments outside the SQLite file family.
CacheStoragePressure measureSelectiveCacheStorage(
  LocalDb db, {
  int targetBytes = selectiveCacheTargetBytes,
}) {
  if (targetBytes <= 0) throw ArgumentError.value(targetBytes, 'targetBytes');
  CacheStoragePressure unknown() =>
      CacheStoragePressure(targetBytes: targetBytes, database: null);

  final owner = db.getOwnerUid();
  final epoch = currentAccountEpoch;
  bool current() => owner != null && owner.isNotEmpty &&
      db.getOwnerUid() == owner && currentAccountEpoch == epoch &&
      !db.isInTransaction;
  if (!current()) return unknown();

  try {
    // main is the already-open SQLCipher/SQLite file, not a reconstructed
    // path from account IDs or filesystem discovery. No attached disk DB
    // may be silently ignored.
    final databases = db.query('PRAGMA database_list');
    final main = databases.where((row) => row['name'] == 'main').toList();
    if (main.length != 1 ||
        databases.any((row) => row['name'] != 'main' &&
            (row['name'] != 'temp' || row['file'] != ''))) {
      return unknown();
    }
    final path = main.single['file'];
    if (path is! String || path.isEmpty || path == ':memory:') {
      return unknown();
    }

    _Pages? pages() {
      int? read(String pragma) {
        final result = db.queryFirst('PRAGMA $pragma');
        if (result == null || result.length != 1) return null;
        final value = result.values.single;
        return value is int ? value : null;
      }
      final size = read('page_size');
      final count = read('page_count');
      final free = read('freelist_count');
      if (size == null || size <= 0 || size > 65536 ||
          count == null || count <= 0 || count > 0xffffffff ||
          free == null || free < 0 || free > count) {
        return null;
      }
      return (size: size, count: count, free: free);
    }

    _Lengths? lengths() {
      final mainBytes = _fileLength(path, mustExist: true);
      final wal = _fileLength('$path-wal');
      final shm = _fileLength('$path-shm');
      final journal = _fileLength('$path-journal');
      if (mainBytes == null || mainBytes <= 0 || wal == null || shm == null ||
          journal == null) {
        return null;
      }
      return (main: mainBytes, wal: wal, shm: shm, journal: journal);
    }

    final beforePages = pages();
    final beforeFiles = lengths();
    final afterFiles = lengths();
    final afterPages = pages();
    if (!current() || beforePages == null || beforeFiles == null ||
        beforeFiles != afterFiles || beforePages != afterPages) {
      return unknown();
    }
    return CacheStoragePressure(
      targetBytes: targetBytes,
      database: CacheDatabaseSize(
        mainFileBytes: beforeFiles.main,
        walFileBytes: beforeFiles.wal,
        shmFileBytes: beforeFiles.shm,
        journalFileBytes: beforeFiles.journal,
        pageSize: beforePages.size,
        pageCount: beforePages.count,
        freelistCount: beforePages.free,
      ),
    );
  } catch (_) {
    // No exception/path logging for patient-storage diagnostics.
    return unknown();
  }
}

int? _fileLength(String path, {bool mustExist = false}) {
  try {
    final type = FileSystemEntity.typeSync(path, followLinks: false);
    // Do not follow a sidecar symlink, directory, socket or special file.
    if (type != FileSystemEntityType.file &&
        type != FileSystemEntityType.notFound) {
      return null;
    }
    final bytes = File(path).lengthSync();
    return bytes < 0 ? null : bytes;
  } on FileSystemException catch (error) {
    // ENOENT/ERROR_FILE_NOT_FOUND is the expected absent sidecar. Access
    // denied, unsupported metadata and other I/O errors are UNKNOWN.
    if (!mustExist && error.osError?.errorCode == 2) return 0;
    return null;
  }
}
