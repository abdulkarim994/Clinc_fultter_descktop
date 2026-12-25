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

/// Fixed diagnostic categories only: never an exception message, file name,
/// patient identifier or database payload.
enum CacheStorageUnknownReason {
  accountOrTransaction,
  databaseLayout,
  mainPath,
  pageMetadata,
  mainFile,
  optionalSidecar,
  unstableSample,
  readFailure,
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
    this.unknownReason,
  });

  final int targetBytes;

  /// Null means unmeasurable, not zero (memory-only DB, file access failure,
  /// concurrent change, stale account, or unsupported storage layout).
  final CacheDatabaseSize? database;
  final CacheStorageUnknownReason? unknownReason;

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
  CacheStoragePressure unknown(CacheStorageUnknownReason reason) =>
      CacheStoragePressure(targetBytes: targetBytes, database: null,
          unknownReason: reason);

  final owner = db.getOwnerUid();
  final epoch = currentAccountEpoch;
  bool current() => owner != null && owner.isNotEmpty &&
      db.getOwnerUid() == owner && currentAccountEpoch == epoch &&
      !db.isInTransaction;
  if (!current()) return unknown(CacheStorageUnknownReason.accountOrTransaction);

  try {
    // main is the already-open SQLCipher/SQLite file, not a reconstructed
    // path from account IDs or filesystem discovery. No attached disk DB
    // may be silently ignored.
    final databases = db.query('PRAGMA database_list');
    final main = databases.where((row) => row['name'] == 'main').toList();
    if (main.length != 1 ||
        databases.any((row) => row['name'] != 'main' &&
            (row['name'] != 'temp' ||
                (row['file'] != '' && row['file'] != null)))) {
      return unknown(CacheStorageUnknownReason.databaseLayout);
    }
    final path = main.single['file'];
    if (path is! String || path.isEmpty || path == ':memory:') {
      return unknown(CacheStorageUnknownReason.mainPath);
    }

    _Pages? pages() {
      int? read(String pragma) {
        final result = db.queryFirst('PRAGMA $pragma');
        if (result == null || result.length != 1) return null;
        final value = result.values.single;
        if (value is int) return value;
        // SQLCipher intercepts encrypted PRAGMA page_size and returns
        // its page size as decimal TEXT (column cipher_page_size), not
        // SQLite's normal INTEGER page_size. Accept only an exact bounded
        // ASCII integer representation; no generic string coercion,
        // whitespace, sign, fractional, exponent or hexadecimal parsing.
        if (value is String && value.isNotEmpty && value.length <= 10 &&
            value.codeUnits.every((c) => c >= 48 && c <= 57)) {
          final parsed = int.tryParse(value);
          return parsed != null && parsed <= 0xffffffff ? parsed : null;
        }
        // Some native adapters expose an exact integral numeric pragma as
        // a double. Do not round fractional or invalid results.
        if (value is num && value.isFinite && value >= 0 &&
            value <= 0xffffffff && value == value.toInt()) {
          return value.toInt();
        }
        return null;
      }
      final size = read('page_size');
      final count = read('page_count');
      final free = read('freelist_count');
      if (size == null || size < 512 || size > 65536 ||
          (size & (size - 1)) != 0 ||
          count == null || count <= 0 || count > 0xffffffff ||
          free == null || free < 0 || free > count) {
        return null;
      }
      return (size: size, count: count, free: free);
    }

    CacheStorageUnknownReason fileFailure = CacheStorageUnknownReason.mainFile;
    _Lengths? lengths() {
      final mainBytes = _fileLength(path, mustExist: true);
      if (mainBytes == null) {
        fileFailure = CacheStorageUnknownReason.mainFile;
        return null;
      }
      final wal = _fileLength('$path-wal');
      final shm = _fileLength('$path-shm');
      final journal = _fileLength('$path-journal');
      if (wal == null || shm == null || journal == null) {
        fileFailure = CacheStorageUnknownReason.optionalSidecar;
        return null;
      }
      // A newly opened file-backed database can still have all logical
      // pages in the WAL before its first checkpoint. A stable empty main
      // file is valid only with actual nonempty WAL bytes, not with no file.
      if (mainBytes == 0 && wal == 0) {
        fileFailure = CacheStorageUnknownReason.mainFile;
        return null;
      }
      return (main: mainBytes, wal: wal, shm: shm, journal: journal);
    }

    final beforePages = pages();
    if (beforePages == null) return unknown(CacheStorageUnknownReason.pageMetadata);
    final beforeFiles = lengths();
    if (beforeFiles == null) return unknown(fileFailure);
    final afterFiles = lengths();
    if (afterFiles == null) return unknown(fileFailure);
    final afterPages = pages();
    if (afterPages == null) return unknown(CacheStorageUnknownReason.pageMetadata);
    if (!current() || beforeFiles != afterFiles || beforePages != afterPages) {
      return unknown(CacheStorageUnknownReason.unstableSample);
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
    return unknown(CacheStorageUnknownReason.readFailure);
  }
}

int? _fileLength(String path, {bool mustExist = false}) {
  try {
    final type = FileSystemEntity.typeSync(path, followLinks: false);
    // Do not follow a sidecar symlink, directory, socket or special file.
    if (type == FileSystemEntityType.notFound) {
      if (mustExist) return null;
      // typeSync collapses both missing paths and lookup failures. The
      // native length probe preserves stat/GetFileAttributes errors. Dart
      // SDK versions differ in whether that error has a typed exception,
      // so accept only ENOENT (POSIX) or ERROR_FILE_NOT_FOUND (Windows).
      // Access denied, invalid path, missing parent (Windows code 3), and
      // any unsupported platform/error remain unknown. Never follow a
      // dangling link or accept a path that appears between probes.
      try {
        File(path).lengthSync();
        return null;
      } on FileSystemException catch (error) {
        final supported = Platform.isLinux || Platform.isAndroid ||
            Platform.isMacOS || Platform.isIOS || Platform.isWindows;
        if (!supported || error.osError?.errorCode != 2) return null;
        return FileSystemEntity.typeSync(path, followLinks: false) ==
                FileSystemEntityType.notFound
            ? 0 : null;
      }
    }
    if (type != FileSystemEntityType.file) return null;
    final bytes = File(path).lengthSync();
    return bytes < 0 ? null : bytes;
  } on FileSystemException {
    // Even an optional sidecar that disappeared after being observed is an
    // inconsistent sample, not proof it was absent throughout the probe.
    return null;
  }
}
