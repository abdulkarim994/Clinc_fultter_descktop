import '../sync/transport.dart';

String _text(Object? value) => '${value ?? ''}';
bool _zero(Object? value) =>
    value == null || value == false || value == 0 || value == '0' || value == '';

/// A deliberately narrow subset of ordinary bookings: notes-only edits
/// cannot alter scheduling, queue membership, financial or recurrence state.
bool isColdEditableAppointment(JsonMap payload, String actorId) {
  final notes = payload['notes'];
  final date = payload['date'];
  return payload['uid'] == actorId &&
      payload['status'] == 'pending' &&
      payload['booking_kind'] == 'new' &&
      _text(payload['time']).isEmpty &&
      _zero(payload['isBreak']) &&
      _text(payload['repeatGroup']).isEmpty &&
      (_text(payload['repeat']).isEmpty || payload['repeat'] == 'none') &&
      _text(payload['repeatMode']).isEmpty &&
      _text(payload['repeatIndex']).isEmpty &&
      _text(payload['repeatCount']).isEmpty &&
      date is String && RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(date) &&
      (notes == null || notes is String);
}

/// Read one exact primary key through the existing tenant-filtered read-only
/// member_sync_rows view. No new SQL or service-role credentials.
class PatientAppointmentEditProof {
  const PatientAppointmentEditProof._(this.row);
  final PullRow row;

  static PatientAppointmentEditProof decode(
    Object? value, {
    required String actorId,
    required String patientId,
    required String clinicId,
    required String appointmentId,
  }) {
    Never malformed() =>
        throw const FormatException('Invalid exact appointment edit proof');
    if (value is! List || value.length != 1 || value.single is! Map) {
      malformed();
    }
    final raw = value.single as Map;
    final payload = raw['payload'];
    final hlc = raw['_hlc'];
    final seq = raw['server_seq'];
    final txid = raw['txid'];
    final origin = raw['_origin'];
    if (raw['user_id'] != actorId || raw['entity'] != 'appointments' ||
        raw['id'] != appointmentId || raw['clinic_id'] != clinicId ||
        raw['_deleted'] != false || payload is! Map ||
        hlc is! String || !RegExp(r'^\d+:\d+:[^:]+$').hasMatch(hlc) ||
        seq is! int || seq <= 0 || txid is! int || txid <= 0 ||
        (origin != null && origin is! String)) {
      malformed();
    }
    final map = Map<String, Object?>.from(payload);
    if (map['patient_id'] != patientId ||
        (_text(map['id']).isNotEmpty && map['id'] != appointmentId) ||
        (_text(map['clinic']).isNotEmpty && map['clinic'] != clinicId) ||
        (_text(map['clinic_id']).isNotEmpty && map['clinic_id'] != clinicId) ||
        (_text(map['owner_uid']).isNotEmpty && map['owner_uid'] != actorId) ||
        !isColdEditableAppointment(map, actorId)) {
      malformed();
    }
    return PatientAppointmentEditProof._(PullRow(
      entity: 'appointments', id: appointmentId, clinicId: clinicId,
      payload: Map.unmodifiable(map), hlc: hlc, origin: origin as String?,
      deleted: false, serverSeq: seq, txid: txid,
    ));
  }
}

abstract interface class PatientAppointmentEditTransport {
  Future<PatientAppointmentEditProof> fetchExactAppointmentForNotes({
    required String actorId,
    required String patientId,
    required String clinicId,
    required String appointmentId,
    required PatientSearchCancellation cancellation,
  });
}
