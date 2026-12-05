import '../../core/utils/ar_normalize.dart' show normAr;
import '../../data/repositories/repositories.dart' show Repositories;
import '../../data/sync/context.dart' show SyncContext;

/// Result of the pre-navigation registry identity check.
enum PatientRegistryOpenResult { ready, missing, nameMismatch, staleContext }

/// Ensures that a profile target is backed by the exact live registry row.
///
/// A cold lookup is allowed to populate only the registry. The caller must
/// still provide the exact ID from the clicked result; a name-only response,
/// an alternate ID, or a response arriving after the account context changed
/// cannot authorize navigation.
Future<PatientRegistryOpenResult> ensurePatientRegistryIdentity({
  required Repositories repos,
  required SyncContext contextAtStart,
  required SyncContext Function() currentContext,
  required Repositories Function() currentRepos,
  required String patientId,
  required String patientName,
  required Future<void> Function(String name) searchCold,
}) async {
  final id = patientId.trim();
  final name = patientName.trim();
  if (id.isEmpty || name.isEmpty) return PatientRegistryOpenResult.missing;

  bool stale() {
    final now = currentContext();
    return !identical(now, contextAtStart) ||
        contextAtStart.isStaleEpoch ||
        now.isStaleEpoch;
  }

  var row = repos.patients.getById(id);
  if (row == null) {
    try {
      await searchCold(name);
    } catch (_) {
      return PatientRegistryOpenResult.missing;
    }
    if (stale()) return PatientRegistryOpenResult.staleContext;
    final nowRepos = currentRepos();
    if (!identical(nowRepos, repos)) {
      return PatientRegistryOpenResult.staleContext;
    }
    row = nowRepos.patients.getById(id);
  } else if (stale()) {
    return PatientRegistryOpenResult.staleContext;
  }

  if (row == null) return PatientRegistryOpenResult.missing;
  final rowName = normAr('${row['name'] ?? ''}').trim();
  if (rowName != normAr(name).trim()) {
    return PatientRegistryOpenResult.nameMismatch;
  }
  return PatientRegistryOpenResult.ready;
}
