/// Read permissions controlled by the clinic owner for a clinic account.
/// Appointments and queue access are intentionally not represented here.
class ClinicPermissions {
  const ClinicPermissions({
    this.patientsRecords = false,
    this.xrays = false,
    this.finance = false,
    this.inventory = false,
  });

  final bool patientsRecords;
  final bool xrays;
  final bool finance;
  final bool inventory;

  static const keys = <String>{
    'patients_records',
    'xrays',
    'finance',
    'inventory',
  };

  factory ClinicPermissions.fromJson(Map<dynamic, dynamic>? json) {
    final source = json ?? const <String, Object?>{};
    for (final key in source.keys) {
      if (key is! String || !keys.contains(key)) {
        throw FormatException('Unknown clinic permission: $key');
      }
      if (source[key] is! bool) {
        throw FormatException('Clinic permission must be boolean: $key');
      }
    }
    return ClinicPermissions(
      patientsRecords: source['patients_records'] as bool? ?? false,
      xrays: source['xrays'] as bool? ?? false,
      finance: source['finance'] as bool? ?? false,
      inventory: source['inventory'] as bool? ?? false,
    );
  }

  Map<String, bool> toJson() => {
    'patients_records': patientsRecords,
    'xrays': xrays,
    'finance': finance,
    'inventory': inventory,
  };
}
