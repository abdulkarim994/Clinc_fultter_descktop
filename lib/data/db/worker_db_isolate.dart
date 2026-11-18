/// ============================================================================
///  Worker DB Isolate Helper — concurrent WAL SQLite/SQLCipher worker runs
/// ============================================================================
///
///  Runs heavy read/aggregate or maintenance SQLite queries on a background
///  [Isolate.run] connection against a file-backed WAL database so the main UI
///  isolate stays responsive while respecting SQLCipher encryption and
///  `busy_timeout`.
library;

import 'dart:isolate';

import 'package:sqlite3/sqlite3.dart';

import 'db_key.dart' show pragmaKeyLiteral;
import 'patient_activity_sql.dart' show patientActivityFlag, rebuildSql;

bool _isFileBackedPath(String dbPath) =>
    dbPath.isNotEmpty && dbPath != ':memory:';

/// Open a worker [Database] connection to [dbPath] inside
/// [Isolate.run], configure SQLCipher/WAL pragmas, invoke [fn], and always
/// close the worker connection in `finally`.
///
/// Only runs on file-backed DBs (`dbPath.isNotEmpty && dbPath != ':memory:'`).
Future<T> runWithWorkerDb<T>(
  String dbPath,
  String? encryptionKey,
  T Function(Database db) fn,
) {
  if (!_isFileBackedPath(dbPath)) {
    throw ArgumentError.value(
      dbPath,
      'dbPath',
      'runWithWorkerDb requires a file-backed database path',
    );
  }
  return Isolate.run(() {
    final db = sqlite3.open(dbPath);
    try {
      if (encryptionKey != null && encryptionKey.isNotEmpty) {
        if (db.select('PRAGMA cipher_version').isEmpty) {
          throw StateError(
            'SQLCipher encryption requested but sqlite3 binary lacks cipher support.',
          );
        }
        db.execute('PRAGMA key = ${pragmaKeyLiteral(encryptionKey)};');
        db.execute('PRAGMA cipher_compatibility = 4;');
      }
      db.execute('PRAGMA busy_timeout = 5000;');
      db.execute('PRAGMA temp_store = MEMORY;');
      return fn(db);
    } finally {
      try {
        db.close();
      } catch (_) {}
    }
  });
}

/// Rebuild the derived `patient_activity` table in a background worker isolate
/// (for large DBs where synchronous startup rebuild is deferred).
///
/// Returns `true` if the rebuild completed, or `false` if [dbPath] is not
/// file-backed (e.g., `:memory:`).
Future<bool> rebuildPatientActivityInWorker(
  String dbPath,
  String? encryptionKey,
) async {
  if (!_isFileBackedPath(dbPath)) return false;
  return runWithWorkerDb(dbPath, encryptionKey, (db) {
    db.execute('BEGIN IMMEDIATE');
    try {
      for (final stmt in rebuildSql()) {
        db.execute(stmt);
      }
      db.execute(
        "INSERT OR REPLACE INTO metadata(key, value) VALUES (?, '1')",
        [patientActivityFlag],
      );
      db.execute('COMMIT');
    } catch (_) {
      try {
        db.execute('ROLLBACK');
      } catch (_) {}
      rethrow;
    }
    return true;
  });
}
