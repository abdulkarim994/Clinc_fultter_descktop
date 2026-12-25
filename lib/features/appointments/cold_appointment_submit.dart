import '../../data/cloud/patient_appointment_preflight.dart';
import '../../data/cloud/patient_visit_view.dart';
import '../../data/db/active_patient_cache.dart';
import '../../data/db/local_db.dart';
import '../../data/sync/conflict.dart' show mergeRemoteRow;
import '../../data/sync/context.dart';
import '../../data/sync/independent_runtime_fence.dart';
import '../../data/sync/pull.dart' show reconstruct;
import '../../data/sync/transport.dart';

/// The preview permits only an untimed, non-repeating, traditional
/// appointment. Both existing booking forms allow empty times and skip
/// slot-conflict checks for them. Timed bookings need separate server
/// availability semantics and are deliberately not implemented here.
class ColdAppointmentIntent {
  const ColdAppointmentIntent({
    required this.appointmentId,
    required this.patientId,
    required this.clinicId,
    required this.actorId,
    required this.date,
    this.service = '',
    this.notes = '',
  });
  final String appointmentId;
  final String patientId;
  final String clinicId;
  final String actorId;
  final String date;
  final String service;
  final String notes;

  void validate(DateTime today) {
    bool exact(String value) => value.isNotEmpty && value == value.trim();
    final parsed = DateTime.tryParse(date);
    String two(int n) => n.toString().padLeft(2, '0');
    final canonical = parsed == null
        ? ''
        : '${parsed.year.toString().padLeft(4, '0')}-${two(parsed.month)}-${two(parsed.day)}';
    final firstAllowed = DateTime(today.year, today.month, today.day);
    if (!exact(appointmentId) || appointmentId.length > 128 ||
        !exact(patientId) || !exact(clinicId) || !exact(actorId) ||
        !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(date) ||
        parsed == null || canonical != date || parsed.isBefore(firstAllowed) ||
        service.length > 500 || notes.length > 2000) {
      throw const FormatException('Invalid untimed appointment intent');
    }
  }
}

enum ColdAppointmentCommitStatus { committedLocally, alreadyCommittedLocally }

class ColdAppointmentCommit {
  const ColdAppointmentCommit(this.appointmentId, this.status);
  final String appointmentId;
  final ColdAppointmentCommitStatus status;
  // The server has not acknowledged the appointment mutation at this
  // boundary. A successful preflight is only a registry read.
  bool get serverConfirmed => false;
}

String _text(Object? value) => '${value ?? ''}';
bool _flag(Object? value) => value == true || _text(value) == '1';

/// Actual-save boundary only. The caller supplies the live owner/staff/traditional
/// booking permission check, including the configured writable clinic.
/// Do not invoke on form open. The fixed appointment id must be generated once
/// per user submission and reused on retry. All writes use existing local
/// repository guards, conflict merge, HLC, dirty queue and active-cache marker.
Future<ColdAppointmentCommit> submitColdUntimedAppointment({
  required SyncContext context,
  required ColdAppointmentIntent intent,
  required bool Function() mayCommitNow,
  required PatientSearchCancellation cancellation,
  DateTime? today,
}) async {
  intent.validate(today ?? DateTime.now());
  final db = context.db;
  final maintenanceWork=IndependentMaintenanceRuntime.of(db).beginActivity();
  try {
  bool current() => !context.isStaleEpoch &&
      !cancellation.isCancelled &&
      db.getOwnerUid() == intent.actorId &&
      mayCommitNow();

  void requireCurrent() {
    if (!current()) throw StateError('Appointment scope or permission changed');
  }

  Row? raw(String table, String id) {
    // Only fixed table names from this helper, not external input.
    return db.queryFirst('SELECT * FROM $table WHERE id = ? LIMIT 1', [id]);
  }

  bool existingMatches(Row row) {
    if (_text(row['owner_uid']) != intent.actorId ||
        _flag(row['_deleted']) ||
        _text(row['clinic_id']) != intent.clinicId ||
        _text(row['patient_id']) != intent.patientId) {
      return false;
    }
    final parsed = parseRowDataInPlace(Map<String, Object?>.from(row));
    return _text(parsed['date']) == intent.date &&
        _text(parsed['time']).isEmpty &&
        _text(parsed['service']) == intent.service &&
        _text(parsed['notes']) == intent.notes &&
        _text(parsed['status']) == 'pending' &&
        !_flag(parsed['isBreak']) &&
        _text(parsed['booking_kind']) == 'new' &&
        _text(parsed['uid']) == intent.actorId;
  }

  ColdAppointmentCommit? previouslyCommitted() {
    final existing = raw('appointments', intent.appointmentId);
    if (existing == null) return null;
    if (!existingMatches(existing)) {
      throw StateError('Appointment id belongs to a different operation');
    }
    // An idempotent retry must be an actual prior committed mutation.
    if (!ActivePatientCache(db).isActive(
      clinicId: intent.clinicId, patientId: intent.patientId,
    )) {
      throw StateError('Appointment activity proof is absent');
    }
    return ColdAppointmentCommit(
      intent.appointmentId, ColdAppointmentCommitStatus.alreadyCommittedLocally,
    );
  }

  requireCurrent();
  final previous = previouslyCommitted();
  if (previous != null) return previous;
  if (!context.isOnline()) {
    throw StateError('Online registry verification is required for first save');
  }
  final transport = context.transport;
  if (transport is! PatientAppointmentPreflightTransport) {
    throw UnsupportedError('Exact appointment registry verification unavailable');
  }

  // This is the only remote request (transient retry may repeat the same
  // bounded read). It fetches one registry row, never history or a calendar.
  final proof = await fetchPatientViewWithRetry<PatientAppointmentRegistryProof>(
    cancellation: cancellation,
    isCurrent: current,
    fetch: (request) => (transport as PatientAppointmentPreflightTransport).fetchPatientAppointmentRegistry(
      actorId: intent.actorId, patientId: intent.patientId,
      clinicId: intent.clinicId, cancellation: request,
    ),
  );
  requireCurrent();
  if (proof == null || proof.actorId != intent.actorId ||
      proof.clinicId != intent.clinicId || proof.row.entity != 'patients' ||
      proof.row.id != intent.patientId || proof.row.deleted ||
      proof.row.clinicId != intent.clinicId) {
    throw StateError('Appointment registry proof does not match scope');
  }

  return db.transaction(() {
    requireCurrent();
    final duplicate = previouslyCommitted();
    if (duplicate != null) return duplicate;
    final server = proof.row;

    // Never overwrite or revive a locally present registry, including a
    // foreign owner's legacy row, a tombstone, or unsent mutations. A version
    // difference must be resolved elsewhere; it is not a reason to merge old
    // evidence over a newer local edit.
    final local = raw('patients', intent.patientId);
    if (local != null) {
      if (_text(local['owner_uid']) != intent.actorId ||
          _flag(local['_deleted']) || _flag(local['_dirty']) ||
          _text(local['clinic_id']) != intent.clinicId ||
          _text(local['_hlc']) != server.hlc ||
          local['server_seq'] != server.serverSeq) {
        throw StateError('Local registry changed; no appointment saved');
      }
    } else {
      final remote = reconstruct(server)..['owner_uid'] = intent.actorId;
      mergeRemoteRow(context, 'patients', remote);
    }
    final stored = raw('patients', intent.patientId);
    if (stored == null || _text(stored['owner_uid']) != intent.actorId ||
        _flag(stored['_deleted']) || _flag(stored['_dirty']) ||
        _text(stored['clinic_id']) != intent.clinicId ||
        _text(stored['_hlc']) != server.hlc ||
        stored['server_seq'] != server.serverSeq) {
      throw StateError('Exact registry could not be verified locally');
    }
    final registry = parseRowDataInPlace(Map<String, Object?>.from(stored));
    final name = _text(registry['name']);
    final phone = _text(registry['phone']);
    if (name.isEmpty || name != _text(server.payload['name']) ||
        phone != _text(server.payload['phone'])) {
      throw StateError('Registry identity differs from verified server row');
    }

    requireCurrent();
    context.repos.appointments.upsertLocal({
      'id': intent.appointmentId,
      'uid': intent.actorId,
      'name': name,
      'patient_name': name,
      'phone': phone,
      'date': intent.date,
      'time': '',
      'service': intent.service,
      'notes': intent.notes,
      'status': 'pending',
      'booking_kind': 'new',
      'patient_id': intent.patientId,
      'clinic': intent.clinicId,
      'clinic_id': intent.clinicId,
      '_t': 'a',
    });
    final committedRow = raw('appointments', intent.appointmentId);
    if (committedRow == null || !_flag(committedRow['_dirty']) ||
        !existingMatches(committedRow) ||
        !ActivePatientCache(db).isActive(
          clinicId: intent.clinicId, patientId: intent.patientId,
        )) {
      throw StateError('Appointment commit or activity marker missing');
    }
    requireCurrent();
    return ColdAppointmentCommit(
      intent.appointmentId, ColdAppointmentCommitStatus.committedLocally,
    );
  });
  } finally {
    maintenanceWork.close();
  }
}
