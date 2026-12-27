import '../../core/utils/ar_normalize.dart' show normPhone;
import '../../data/repositories/repositories.dart';
import 'clinic_scope.dart' show medicalScopedKey, medicalScopedRead;

/// Preserve readable legacy keys for unique patients. Namesakes may use a
/// proven unique phone key but must never inherit an unqualified name key.
class ProfileSettingsIdentity {
  const ProfileSettingsIdentity(this.name, this.phone, this.exactOnly);
  final String name, phone;
  final bool exactOnly;

  static ProfileSettingsIdentity resolve(
    Repositories repos,
    String patientId,
    String name,
    String phone,
  ) {
    final legacy = ProfileSettingsIdentity(name, phone, false);
    if (patientId.isEmpty) return legacy;
    final matches = repos.patients.profileCandidates(name);
    final others = matches.where((row) => row['id'] != patientId);
    if (others.isEmpty && matches.any((row) => row['id'] == patientId)) {
      return legacy;
    }
    final normalized = normPhone(phone);
    if (normalized.isNotEmpty &&
        !others.any((r) => normPhone('${r['phone'] ?? ''}') == normalized)) {
      return ProfileSettingsIdentity(name, phone, true);
    }
    return byId(patientId);
  }

  static ProfileSettingsIdentity byId(String id) =>
      ProfileSettingsIdentity('@registry/${Uri.encodeComponent(id)}', '', true);

  Object? readMedical(Object? map, String clinic) {
    if (map is! Map) return null;
    return exactOnly
        ? map[medicalScopedKey(name, clinic, phone)]
        : medicalScopedRead(map, name, clinic, phone, rowPhone: phone);
  }
}
