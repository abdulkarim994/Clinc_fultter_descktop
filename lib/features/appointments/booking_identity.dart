import '../../data/repositories/repositories.dart';
import '../../data/repositories/patients_repository.dart' show patientKeyFor;

/// Explicit selection only. Never infer a relationship from a typed name.
String selectedRegistryId(
  Repositories repos,
  String name, {
  String phone = '',
}) {
  final oc = repos.db.ownerClause();
  final rows = repos.db.query(
    "SELECT id,phone FROM patients WHERE _deleted=0 AND name=?${oc.sql} LIMIT 3",
    [name.trim(), ...oc.params],
  );
  if (rows.length == 1) return '${rows.single['id']}';
  return '';
}

Map<String, Object?> bookingLink(String id) => {
  'patient_id': id,
  'freeBooking': id.isEmpty ? 1 : 0,
};

bool freeBooking(Map<String, Object?> row) =>
    row['freeBooking'] == 1 || '${row['patient_id'] ?? ''}'.trim().isEmpty;

/// Re-read under the same write lock as the new patient and the booking.
String registerBooking(
  Repositories repos,
  Map<String, Object?> row, {
  bool queue = false,
}) {
  final source = queue ? repos.queue : repos.appointments;
  final id = '${row['id']}';
  return repos.db.transaction(() {
    final live = source.getById(id);
    if (live == null ||
        !freeBooking(live) ||
        live['_hlc'] != row['_hlc'] ||
        live['isBreak'] == 1) {
      throw StateError('changed');
    }
    final name = '${live['patient_name'] ?? live['name'] ?? ''}'.trim();
    final phone = '${live['phone'] ?? ''}'.trim();
    final clinic = '${live['clinic'] ?? live['clinic_id'] ?? ''}'.trim();
    if (name.isEmpty || clinic.isEmpty) throw StateError('identity required');
    final pid = patientKeyFor(name: name, phone: phone);
    if (pid == null ||
        repos.db.queryFirst(
              'SELECT 1 FROM patients WHERE id=? OR (name=? AND _deleted=0) LIMIT 1',
              [pid, name],
            ) !=
            null) {
      throw StateError('ambiguous');
    }
    repos.patients.upsertLocal({
      'id': pid,
      'name': name,
      'phone': phone,
      'clinic_id': clinic,
      'clinic': clinic,
    });
    if (repos.patients.assignFileCode(pid, fingerprint: repos.db.deviceId) ==
        null)
      throw StateError('file code');
    source.upsertLocal({...live, ...bookingLink(pid)}, base: live);
    return pid;
  });
}
