/// Local-only inspection for selective cache maintenance. NO evictor.
///
/// Existing canonical and sparse-replicated rows share the same SQLite tables;
/// activity and sparse cursor drainage do not establish which rows are safe to
/// discard, legacy identity resolution, or complete restoration. This diagnostic
/// reads bounded metadata and may prove exact revisions, but cannot certify
/// deletion. It deliberately cannot mutate a row, queue, cursor, or attachment.
library;

import 'review_note_protection.dart' show hasUnresolvedReviewNotes;
import 'dart:convert';

import '../db/active_patient_cache.dart';
import '../db/local_db.dart';
import 'account_epoch.dart';
import 'selective_cache_policy.dart';
import 'selective_cache_proof.dart';
import 'selective_cache_storage_size.dart';

typedef ActiveCacheScope = ({String clinic, String patient, String generation});
typedef CacheProofReader = Future<List<CacheRowRevision>?> Function({
  required String owner,
  required String clinic,
  required List<CacheRowRevision> rows,
});

enum CacheDryRunStatus {
  skipped,
  blocked,
  changedDuringProof,
  proofUnavailable,
  exactRevisionsButIncompleteInventory,
}

class CacheDryRunResult {
  CacheDryRunResult(
    this.status, {
    this.rowCount = 0,
    this.payloadBytes = 0,
    Set<CacheProtection> protections = const {},
  }) : protections = Set.unmodifiable(protections);

  final CacheDryRunStatus status;
  final int rowCount;

  /// Approximate sum of existing JSON payload bytes, not physical disk space
  /// or removable bytes (SQLite pages and attachment files are separate).
  final int payloadBytes;
  final Set<CacheProtection> protections;

  /// A revision proof never authorizes cleanup of shared canonical storage.
  bool get mayEvict => false;
}

class SelectiveCacheDryRun {
  SelectiveCacheDryRun(this.db, {
    required this.readProof,
    required this.isOnline,
    required this.isIdle,
    required this.runtimeProtections,
    this.idleAge = selectiveCacheIdleAge,
    this.checkInterval = selectiveCacheCheckInterval,
    this.targetBytes = selectiveCacheTargetBytes,
  }) {
    if (idleAge <= Duration.zero ||
        checkInterval <= Duration.zero ||
        targetBytes <= 0) {
      throw ArgumentError('Invalid selective cache maintenance configuration');
    }
  }

  final LocalDb db;
  final CacheProofReader readProof;
  final bool Function() isOnline;
  final bool Function() isIdle;

  /// Host must check open profile, pinned state, and in-flight work for this
  /// exact generation. Unknown host state is represented by null, not empty.
  final Set<CacheProtection>? Function(ActiveCacheScope) runtimeProtections;
  final Duration idleAge;
  final Duration checkInterval;
  final int targetBytes;

  bool isDue(DateTime now, DateTime? lastCheck) =>
      selectiveCacheCheckDue(now, lastCheck, interval: checkInterval);

  int overTarget(int measuredBytes) =>
      selectiveCacheBytesOverTarget(measuredBytes, targetBytes: targetBytes);

  /// Actual sampled database-family pressure, not JSON bytes or a cleanup
  /// authorization. No active-cache-only byte allocation is currently proven.
  CacheStoragePressure measureStoragePressure() =>
      measureSelectiveCacheStorage(db, targetBytes: targetBytes);

  /// Bounded candidate sweep, oldest mutation first. Viewing does not extend
  /// age. This diagnostic reads only the first bounded candidate set; an
  /// automatic scheduler must add durable per-account sweep continuation.
  List<ActiveCacheScope> dueScopes(DateTime now, {int limit = 20}) {
    if (limit < 1 || limit > 100) throw ArgumentError.value(limit);
    final owner = db.getOwnerUid();
    if (owner == null || owner.isEmpty) return const [];
    final cutoff = now.subtract(idleAge).millisecondsSinceEpoch;
    return [
      for (final row in db.query('''
        SELECT clinic_id,patient_id,generation
        FROM active_patient_cache_activity
        WHERE owner_uid = ? AND last_mutation_ms > 0
          AND last_mutation_ms <= ?
          AND clinic_id <> '' AND patient_id <> '' AND generation <> ''
        ORDER BY last_mutation_ms,clinic_id,patient_id LIMIT ?
      ''', [owner, cutoff, limit]))
        (
          clinic: row['clinic_id'] as String,
          patient: row['patient_id'] as String,
          generation: row['generation'] as String,
        ),
    ];
  }

  /// Proof is attempted only when locally known protections permit it. After
  /// the network await, repeat the local inspection inside one transaction,
  /// including marker generation, account epoch, runtime locks and revisions.
  Future<CacheDryRunResult> inspect(ActiveCacheScope scope, {
    required DateTime now,
  }) async {
    final owner = db.getOwnerUid();
    if (owner == null || owner.isEmpty) {
      return CacheDryRunResult(CacheDryRunStatus.skipped);
    }
    final epoch = currentAccountEpoch;
    bool current() => currentAccountEpoch == epoch && db.getOwnerUid() == owner &&
        isOnline() && isIdle();
    try {
      if (!current()) return CacheDryRunResult(CacheDryRunStatus.skipped);
      final before = db.transaction(() => _snapshot(scope, owner, now));
      if (before == null) return CacheDryRunResult(CacheDryRunStatus.skipped);
      if (before.protections.isNotEmpty || before.rows.isEmpty) {
        return before.result(CacheDryRunStatus.blocked);
      }
      final proof = await readProof(
        owner: owner,
        clinic: scope.clinic,
        rows: List.unmodifiable(before.rows),
      );
      if (!current()) {
        return CacheDryRunResult(CacheDryRunStatus.changedDuringProof);
      }
      return db.transaction(() {
        if (!current()) {
          return CacheDryRunResult(CacheDryRunStatus.changedDuringProof);
        }
        final after = _snapshot(scope, owner, now);
        if (after == null ||
            after.protections.isNotEmpty ||
            before.lastMutation != after.lastMutation ||
            !before.sameRows(after.rows)) {
          return CacheDryRunResult(CacheDryRunStatus.changedDuringProof);
        }
        if (proof == null || !after.sameRows(proof)) {
          return after.result(CacheDryRunStatus.proofUnavailable);
        }
        return after.result(CacheDryRunStatus.exactRevisionsButIncompleteInventory);
      });
    } catch (_) {
      // Diagnostics never include identity, row contents or transport errors.
      return CacheDryRunResult(CacheDryRunStatus.proofUnavailable);
    }
  }

  _Inventory? _snapshot(ActiveCacheScope scope, String owner, DateTime now) {
    if (scope.clinic.trim().isEmpty ||
        scope.patient.trim().isEmpty ||
        scope.generation.trim().isEmpty) {
      return null;
    }
    final marker = ActivePatientCache(db).activity(
      clinicId: scope.clinic, patientId: scope.patient);
    final mutation = marker?['last_mutation_ms'];
    if (marker?['generation'] != scope.generation ||
        mutation is! int ||
        mutation <= 0 ||
        mutation > now.subtract(idleAge).millisecondsSinceEpoch) {
      return null;
    }

    final inventory = _Inventory(mutation);
    final runtime = runtimeProtections(scope);
    if (runtime == null) {
      inventory.protections.add(CacheProtection.inFlight);
    } else {
      inventory.protections.addAll(runtime);
    }
    bool exists(String sql, [List<Object?> params = const []]) =>
        db.queryFirst(sql, params) != null;

    // Queue rows and file uploads do not always carry an exact patient ID.
    // Conservatively block any outstanding work (including legacy/null owner).
    if (hasUnresolvedReviewNotes(db)) {
      inventory.protections.add(CacheProtection.pendingWrite);
    }
    if (exists("SELECT 1 FROM sync_queue WHERE IFNULL(status,'pending') <> 'done' LIMIT 1")) {
      inventory.protections.add(CacheProtection.pendingWrite);
    }
    if (exists("SELECT 1 FROM pending_uploads WHERE IFNULL(status,'pending') <> 'done' LIMIT 1")) {
      inventory.protections.add(CacheProtection.pendingUpload);
    }
    if (exists('SELECT 1 FROM conflict_log WHERE seen <> 1 OR seen IS NULL LIMIT 1')) {
      inventory.protections.add(CacheProtection.conflict);
    }
    final quarantine = db.queryFirst(
      "SELECT value FROM sync_meta WHERE key = 'sync.quarantine'")?['value'];
    if (quarantine != null) {
      final list = jsonDecode(quarantine as String);
      if (list is! List || list.isNotEmpty) {
        inventory.protections.add(CacheProtection.quarantined);
      }
    }
    if (exists('''
      SELECT 1 FROM debts WHERE patient_id = ?
        AND ${LocalDb.ownerPredicate()} LIMIT 1
    ''', [scope.patient, owner])) {
      inventory.protections.add(CacheProtection.linkedFinancialData);
    }
    if (exists('''
      SELECT 1 FROM xrays WHERE patient_id = ?
        AND ${LocalDb.ownerPredicate()} LIMIT 1
    ''', [scope.patient, owner])) {
      inventory.protections.add(CacheProtection.attachment);
    }

    // The exact registry and child IDs below are only a *known* subset.
    // Legacy aliases and external blob references cannot be certified here.
    // Do not load patient JSON into Dart: only metadata/SQL-derived guards.
    for (final entity in const ['patients','records','prosthetics','appointments']) {
      final identity = entity == 'patients' ? 'id' : 'patient_id';
      final extra = entity == 'records'
        ? "CASE WHEN IFNULL(isDebt,0) <> 0 OR IFNULL(isDebtPayment,0) <> 0 OR IFNULL(debtId,'') <> '' THEN 1 ELSE 0 END"
        : '0';
      final rows = db.query('''
        SELECT id,owner_uid,clinic_id,server_seq,_hlc,_dirty,_deleted,
          IFNULL(length(CAST(data AS BLOB)),0) AS payload_bytes,
          CASE WHEN data IS NULL THEN 0 WHEN NOT json_valid(data) THEN 1
               WHEN IFNULL(json_extract(data,'\$._dirty'),0) <> 0 THEN 1
               ELSE 0 END AS unsafe_payload,
          $extra AS financial_link
        FROM $entity
        WHERE $identity = ? AND ${LocalDb.ownerPredicate()}
        LIMIT ?
      ''', [scope.patient, owner, selectiveCacheProofMaxRows + 1 - inventory.rows.length]);
      if (entity == 'patients' && rows.length != 1) {
        inventory.protections.add(CacheProtection.incompleteInventory);
      }
      for (final row in rows) {
        if (row['owner_uid'] != owner || row['clinic_id'] != scope.clinic ||
            row['id'] is! String || (row['id'] as String).isEmpty ||
            row['server_seq'] is! int || (row['server_seq'] as int) <= 0 ||
            row['_hlc'] is! String || (row['_hlc'] as String).isEmpty ||
            row['_deleted'] != 0) {
          inventory.protections.add(CacheProtection.incompleteInventory);
          continue;
        }
        if (row['_dirty'] != 0 || row['unsafe_payload'] != 0) {
          inventory.protections.add(CacheProtection.dirty);
        }
        if (row['financial_link'] != 0) {
          inventory.protections.add(CacheProtection.linkedFinancialData);
        }
        inventory.rows.add((
          owner: owner, clinic: scope.clinic, entity: entity,
          id: row['id'] as String, serverSeq: row['server_seq'] as int,
          hlc: row['_hlc'] as String, deleted: false,
        ));
        inventory.payloadBytes += row['payload_bytes'] as int;
      }
      if (inventory.rows.length > selectiveCacheProofMaxRows) {
        inventory.protections.add(CacheProtection.incompleteInventory);
        break;
      }
    }
    return inventory;
  }
}

class _Inventory {
  _Inventory(this.lastMutation);
  final int lastMutation;
  final protections = <CacheProtection>{};
  final rows = <CacheRowRevision>[];
  int payloadBytes = 0;

  bool sameRows(List<CacheRowRevision> other) =>
      rows.length == other.length && other.toSet().length == other.length &&
      other.toSet().containsAll(rows);

  CacheDryRunResult result(CacheDryRunStatus status) => CacheDryRunResult(
    status,
    rowCount: rows.length,
    payloadBytes: payloadBytes,
    protections: {...protections, CacheProtection.incompleteInventory},
  );
}
