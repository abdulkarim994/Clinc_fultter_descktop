import 'package:flutter/material.dart';

import '../../data/repositories/repositories.dart';
import '../staff/staff_gate.dart' show staffAllowed;

/// Include explicit registrations before their first visit without loading
/// the full clinic history or deriving a file from a booking on its own.
List<String> recentBookingNames(Repositories repos, List<String> clinics) {
  if (clinics.isEmpty) return const [];
  final oc = repos.db.ownerClause();
  final marks = List.filled(clinics.length, '?').join(',');
  final standalone = repos.db.query(
    "SELECT name FROM patients WHERE _deleted=0 AND clinic_id IN ($marks) "
    "AND COALESCE(last_visit,'')='' "
    "AND json_extract(CASE WHEN json_valid(data) THEN data END,'\$.fromBooking')=1"
    "${oc.sql} ORDER BY rowid DESC LIMIT 10",
    [...clinics, ...oc.params],
  );
  return {
    for (final r in standalone) '${r['name']}',
    for (final r in repos.patients.clinicsActivityPageKeyed(clinics, limit: 10))
      r.name,
  }.take(10).toList();
}

List<Map<String, Object?>> _candidates(Repositories repos, String name) {
  final oc = repos.db.ownerClause();
  return repos.db.query(
    'SELECT id,phone,file_code FROM patients WHERE _deleted=0 AND name=?${oc.sql} ORDER BY file_code,id',
    [name.trim(), ...oc.params],
  );
}

/// Explicit selection only. Never infer a relationship from a typed name.
String selectedRegistryId(Repositories repos, String name) {
  final rows = _candidates(repos, name);
  if (rows.length == 1) return '${rows.single['id']}';
  return '';
}

/// A name is not a file identifier. Ask the operator to resolve homonyms
/// only after an explicit pick, never while typing or during a sync.
Future<({String id, String phone})?> chooseBookingFile(
  BuildContext context,
  Repositories repos,
  String name,
) async {
  final rows = _candidates(repos, name);
  if (rows.isEmpty) return (id: '', phone: '');
  String phone(Map<String, Object?> row) =>
      staffAllowed('patients.phones') ? '${row['phone'] ?? ''}'.trim() : '';
  final row = rows.length == 1
      ? rows.single
      : await showDialog<Map<String, Object?>>(
          context: context,
          builder: (ctx) => SimpleDialog(
            title: Text('اختر ملف $name'),
            children: [
              for (final item in rows)
                SimpleDialogOption(
                  onPressed: () => Navigator.pop(ctx, item),
                  child: Text(
                    [
                      if ('${item['file_code'] ?? ''}'.isNotEmpty)
                        'ملف ${item['file_code']}'
                      else
                        'بلا رقم ملف',
                      if (phone(item).isNotEmpty) phone(item),
                    ].join('  ·  '),
                  ),
                ),
              SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('إلغاء'),
              ),
            ],
          ),
        );
  if (row == null) return null;
  return (id: '${row['id']}', phone: phone(row));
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
      'fromBooking': 1,
      'clinic': clinic,
    });
    if (repos.patients.assignFileCode(pid, fingerprint: repos.db.deviceId) ==
        null) {
      throw StateError('file code');
    }
    source.upsertLocal({...live, ...bookingLink(pid)}, base: live);
    return pid;
  });
}
