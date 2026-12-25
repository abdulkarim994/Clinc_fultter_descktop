/// Fail-closed eligibility for automatic selective patient-cache maintenance.
///
/// This file deliberately has no persistence, repository, sync-queue, or
/// DELETE dependency. A positive result is only a preflight: an eventual
/// local-only evictor must obtain exact server proofs and repeat the local
/// snapshot check in the same transaction as its completeness/index update
/// and deletion. The older month-based maintenance paths do not satisfy this
/// contract and must not be substituted for that evictor.
library;

const selectiveCacheIdleAge = Duration(days: 30);
const selectiveCacheCheckInterval = Duration(hours: 24);
const selectiveCacheTargetBytes = 250 * 1024 * 1024; // 250 MiB

/// A delayed check is fine. A backward wall clock is not permission to run.
bool selectiveCacheCheckDue(
  DateTime now,
  DateTime? lastCheck, {
  Duration interval = selectiveCacheCheckInterval,
}) =>
    interval > Duration.zero &&
    (lastCheck == null || now.difference(lastCheck) >= interval);

/// Exact identity and acknowledged revision of one materialized cache row.
/// A server proof must include explicit ownership, never infer it from
/// authorization or from the caller's local account scope.
typedef CacheRowRevision = ({
  String owner,
  String clinic,
  String entity,
  String id,
  int serverSeq,
  String hlc,
  bool deleted,
});

enum CacheProtection {
  pinned,
  open,
  inFlight,
  pendingWrite,
  dirty,
  conflict,
  quarantined,
  attachment,
  pendingUpload,
  linkedFinancialData,
  incompleteInventory,
}

enum CacheEligibility {
  candidate,
  wrongOwner,
  unavailable,
  unknownMutation,
  recentMutation,
  protected,
  incompleteRevision,
  changedLocally,
  unconfirmedRemotely,
}

/// Complete, account-scoped local inventory for a patient cache bundle. The
/// mutation timestamp must originate from a committed local edit; viewing,
/// search, network hydration and sync acknowledgements must never advance it.
/// Unknown timestamps/protection/inventory are *not* safe by default.
class PatientCacheSnapshot {
  PatientCacheSnapshot({
    required this.owner,
    required this.clinic,
    required this.patientId,
    required this.accountEpoch,
    required this.generation,
    required this.lastMutation,
    required this.inventoryComplete,
    required Set<CacheProtection> protections,
    required List<CacheRowRevision> rows,
  })  : protections = Set.unmodifiable(protections),
        rows = List.unmodifiable(rows);

  final String owner;
  final String clinic;
  final String patientId;
  final int accountEpoch;
  final String generation;
  final DateTime? lastMutation;
  final bool inventoryComplete;
  final Set<CacheProtection> protections;
  final List<CacheRowRevision> rows;
}

/// Budget is advisory: even when over budget, never evict young, protected,
/// unverified or unknown bundles. Expiration applies below budget as well.
int selectiveCacheBytesOverTarget(
  int bytes, {
  int targetBytes = selectiveCacheTargetBytes,
}) =>
    targetBytes > 0 && bytes > targetBytes ? bytes - targetBytes : 0;

CacheEligibility evaluateCacheCandidate(
  PatientCacheSnapshot snapshot, {
  required String? owner,
  required String? clinic,
  required int accountEpoch,
  required DateTime now,
  required bool online,
  required bool idle,
  Duration idleAge = selectiveCacheIdleAge,
}) {
  if (owner == null ||
      owner.trim().isEmpty ||
      owner != snapshot.owner ||
      clinic == null ||
      clinic.trim().isEmpty ||
      clinic != snapshot.clinic ||
      accountEpoch != snapshot.accountEpoch ||
      snapshot.patientId.trim().isEmpty ||
      snapshot.generation.trim().isEmpty) {
    return CacheEligibility.wrongOwner;
  }
  if (!online || !idle || idleAge <= Duration.zero) {
    return CacheEligibility.unavailable;
  }
  if (!snapshot.inventoryComplete || snapshot.protections.isNotEmpty) {
    return CacheEligibility.protected;
  }
  final mutation = snapshot.lastMutation;
  if (mutation == null || mutation.isAfter(now)) {
    return CacheEligibility.unknownMutation;
  }
  if (now.difference(mutation) < idleAge) {
    return CacheEligibility.recentMutation;
  }
  if (!_validInventory(snapshot.rows, owner, clinic)) {
    return CacheEligibility.incompleteRevision;
  }
  return CacheEligibility.candidate;
}

bool _validInventory(
    List<CacheRowRevision> rows, String owner, String clinic) {
  if (rows.isEmpty) return false;
  final identities = <(String, String)>{};
  for (final row in rows) {
    if (row.owner != owner ||
        row.clinic != clinic ||
        row.entity.trim().isEmpty ||
        row.id.trim().isEmpty ||
        row.serverSeq <= 0 ||
        row.hlc.trim().isEmpty ||
        row.deleted ||
        !identities.add((row.entity, row.id))) {
      return false;
    }
  }
  return true;
}

bool _sameRevisions(
  List<CacheRowRevision> expected,
  List<CacheRowRevision> actual,
  String owner,
  String clinic,
) =>
    expected.length == actual.length &&
    _validInventory(actual, owner, clinic) &&
    actual.toSet().containsAll(expected);

/// Compare an original local inventory with a fresh local inventory and an
/// exact, successful response from the authenticated authoritative server.
/// Missing, extra, duplicate, deleted, stale, or differently-owned rows fail.
/// A legacy PullRow without owner information is not sufficient proof.
///
/// This must never be called with cached server proofs or a partial/paginated
/// response represented as complete. Absence/failure is represented by null.
/// The caller must take [current] in its local deletion transaction; this
/// function itself never removes or changes anything.
CacheEligibility verifyCacheCandidate({
  required PatientCacheSnapshot before,
  required PatientCacheSnapshot current,
  required List<CacheRowRevision>? exactServerRows,
  required String? owner,
  required String? clinic,
  required int accountEpoch,
  required DateTime now,
  required bool online,
  required bool idle,
  Duration idleAge = selectiveCacheIdleAge,
}) {
  for (final snapshot in [before, current]) {
    final result = evaluateCacheCandidate(
      snapshot,
      owner: owner,
      clinic: clinic,
      accountEpoch: accountEpoch,
      now: now,
      online: online,
      idle: idle,
      idleAge: idleAge,
    );
    if (result != CacheEligibility.candidate) return result;
  }
  // Even if both versions are individually eligible, a changed bundle must
  // restart proof acquisition, including protection/inventory/owner checks.
  if (before.patientId != current.patientId ||
      before.generation != current.generation ||
      before.lastMutation != current.lastMutation ||
      !_sameRevisions(before.rows, current.rows, before.owner, before.clinic)) {
    return CacheEligibility.changedLocally;
  }
  if (exactServerRows == null ||
      !_sameRevisions(current.rows, exactServerRows, current.owner, current.clinic)) {
    return CacheEligibility.unconfirmedRemotely;
  }
  return CacheEligibility.candidate;
}
