/// Read-only clinic selector contract. Never stringify/trim malformed config
/// values or silently broaden a selection to every clinic.
library;

import 'dart:convert';

List<String>? exactConfiguredClinics(Map<String, Object?> config) {
  final raw = config['clinics'];
  if (raw is! List || raw.isEmpty) return null;
  final result = <String>[];
  final seen = <String>{};
  for (final value in raw) {
    if (value is! String ||
        value.isEmpty ||
        value.trim() != value ||
        utf8.encode(value).length > 512 ||
        !seen.add(value)) {
      return null;
    }
    result.add(value);
  }
  return List.unmodifiable(result);
}

String exactConfiguredClinicKey(List<String> clinics) => jsonEncode(clinics);
