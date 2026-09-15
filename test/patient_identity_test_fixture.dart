/// Test-only adapter for old UI fixtures that predate the mandatory patient_id
/// invariant. It simulates the already-completed identity backfill: every
/// unambiguous child row is linked to one concrete patients row before boot.
library;

import 'package:dental_clinic_flutter/core/utils/ar_normalize.dart'
    show normAr, normPhone;

void stampPatientIdentityFixtures(dynamic repos) {
  final patients = <Map<String, Object?>>[
    for (final row in repos.patients.getAll()) Map<String, Object?>.from(row),
  ];

  Map<String, Object?>? destination(
    Map<String, Object?> row, {
    String preferredId = '',
  }) {
    final name = '${row['patient_name'] ?? row['name'] ?? ''}'.trim();
    if (name.isEmpty) return null;
    final phone = normPhone(row['phone']);
    final sameName = [
      for (final p in patients)
        if (normAr('${p['name'] ?? ''}').trim() == normAr(name).trim()) p,
    ];
    final exactPhone = [
      for (final p in sameName)
        if (phone.isNotEmpty && normPhone(p['phone']) == phone) p,
    ];
    if (exactPhone.length == 1) return exactPhone.single;
    if (phone.isEmpty && sameName.length == 1) return sameName.single;
    if (phone.isEmpty && sameName.isNotEmpty) return null;

    final safePhone = phone.isEmpty ? 'no-phone' : phone;
    final occupiedPreferred =
        preferredId.isNotEmpty &&
        patients.any((p) => '${p['id']}' == preferredId);
    final id = preferredId.isNotEmpty && !occupiedPreferred
        ? preferredId
        : 'fixture:$safePhone:$name';
    final created = <String, Object?>{
      'id': id,
      'patient_id': id,
      'name': name,
      if (phone.isNotEmpty) 'phone': '${row['phone']}',
    };
    repos.patients.upsertLocal(created);
    patients.add(created);
    return created;
  }

  final tables = <String, List<dynamic>>{
    'records': repos.records.getAll(),
    'debts': repos.debts.getAll(),
    'prosthetics': repos.prosthetics.getAll(),
    'appointments': repos.appointments.getAll(),
    'xrays': repos.xrays.getAll(),
  };
  for (final entry in tables.entries) {
    for (final raw in entry.value) {
      final row = Map<String, Object?>.from(raw as Map);
      final currentId = '${row['patient_id'] ?? ''}'.trim();
      final phone = normPhone(row['phone']);
      Map<String, Object?>? current;
      if (currentId.isNotEmpty) {
        for (final patient in patients) {
          if ('${patient['id']}' == currentId) {
            current = patient;
            break;
          }
        }
      }
      final currentMatches =
          current != null &&
          normAr('${current['name'] ?? ''}').trim() ==
              normAr('${row['patient_name'] ?? row['name'] ?? ''}').trim() &&
          (phone.isEmpty || normPhone(current['phone']) == phone);
      if (currentMatches) continue;
      final patient = destination(row, preferredId: currentId);
      if (patient == null) continue;
      repos.db.execute('UPDATE ${entry.key} SET patient_id = ? WHERE id = ?', [
        '${patient['id']}',
        '${row['id']}',
      ]);
    }
  }
}
