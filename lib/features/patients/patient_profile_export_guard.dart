import '../../data/repositories/patient_read_repository.dart'
    show PatientReadScope;
import '../../data/repositories/repositories.dart' show Repositories;
import 'patient_profile_reads.dart' show assertPatientProfileReadScope;

/// Binds one export request to its originating local profile snapshot.
///
/// Call [permits] with freshly read repositories, scope, target and permission
/// after asynchronous preparation and immediately before exporting. This does
/// not replace the caller's mounted/request-generation checks or the central
/// print permission gate. Validation never reloads the full patient history.
class PatientProfileExportFence {
  PatientProfileExportFence({
    required this.repositories,
    required PatientReadScope scope,
    required this.targetKey,
  }) : _databaseIdentity = scope.databaseIdentity,
       _ownerUid = scope.ownerUid,
       _patientId = scope.patientId,
       _name = scope.name,
       _clinic = scope.clinic,
       _identity = scope.identity,
       _exactRegistry = scope.exactRegistry,
       _revision = scope.revision;

  final Repositories repositories;
  final String targetKey;
  final Object _databaseIdentity;
  final String _ownerUid, _patientId, _name, _clinic, _identity;
  final Object _revision;
  final bool _exactRegistry;

  /// Fails closed for a changed snapshot or unavailable live authorization.
  bool permits({
    required Repositories repositories,
    required PatientReadScope? scope,
    required String targetKey,
    required bool permitted,
  }) {
    try {
      if (!permitted ||
          scope == null ||
          !identical(repositories, this.repositories) ||
          !identical(scope.databaseIdentity, _databaseIdentity) ||
          scope.ownerUid != _ownerUid ||
          scope.patientId != _patientId ||
          scope.name != _name ||
          scope.clinic != _clinic ||
          scope.identity != _identity ||
          scope.exactRegistry != _exactRegistry ||
          scope.revision != _revision ||
          targetKey != this.targetKey) {
        return false;
      }
      // Scope equality alone cannot prove current owner/membership/lease state.
      assertPatientProfileReadScope(repositories, scope);
      return true;
    } catch (_) {
      return false;
    }
  }
}
