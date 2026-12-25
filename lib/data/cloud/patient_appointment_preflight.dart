import '../sync/transport.dart';

class PatientAppointmentRegistryProof {
  const PatientAppointmentRegistryProof._(this.actorId, this.clinicId, this.row);
  final String actorId;
  final String clinicId;
  final PullRow row;

  static PatientAppointmentRegistryProof decode(
    Object? value, {
    required String actorId,
    required String patientId,
    required String clinicId,
  }) {
    Never malformed() => throw const FormatException('Invalid appointment registry proof');
    if (actorId.trim().isEmpty || patientId.trim().isEmpty ||
        clinicId.trim().isEmpty || value is! Map ||
        value['version'] != 1 || value['actor'] != actorId ||
        value['tenant'] != actorId || value['scope'] != 'exact_owner_registry' ||
        value['registry'] is! Map) {
      malformed();
    }
    final registry = value['registry'] as Map;
    final payload = registry['payload'];
    final hlc = registry['_hlc'];
    final seq = registry['server_seq'];
    final txid = registry['txid'];
    final origin = registry['_origin'];
    if (registry['entity'] != 'patients' || registry['id'] != patientId ||
        registry['clinic_id'] != clinicId || registry['_deleted'] != false ||
        payload is! Map || hlc is! String ||
        !RegExp(r'^\d+:\d+:[^:]+$').hasMatch(hlc) ||
        seq is! int || seq <= 0 || txid is! int || txid <= 0 ||
        (origin != null && origin is! String)) {
      malformed();
    }
    String? optionalText(String key) {
      final item = payload[key];
      if (item == null) return null;
      if (item is! String) malformed();
      return item;
    }
    final name = optionalText('name');
    final rawId = optionalText('id');
    final rawClinic = optionalText('clinic');
    final rawClinicId = optionalText('clinic_id');
    final owner = optionalText('owner_uid');
    optionalText('phone');
    if (name == null || name.trim().isEmpty ||
        (rawId != null && rawId.isNotEmpty && rawId != patientId) ||
        (rawClinic != null && rawClinic.isNotEmpty && rawClinic != clinicId) ||
        (rawClinicId != null && rawClinicId.isNotEmpty && rawClinicId != clinicId) ||
        (owner != null && owner.isNotEmpty && owner != actorId)) {
      malformed();
    }
    return PatientAppointmentRegistryProof._(
      actorId, clinicId,
      PullRow(
        entity: 'patients', id: patientId, clinicId: clinicId,
        payload: Map.unmodifiable(Map<String, Object?>.from(payload)),
        hlc: hlc, origin: origin as String?, deleted: false,
        serverSeq: seq, txid: txid,
      ),
    );
  }
}

abstract interface class PatientAppointmentPreflightTransport {
  Future<PatientAppointmentRegistryProof> fetchPatientAppointmentRegistry({
    required String actorId,
    required String patientId,
    required String clinicId,
    required PatientSearchCancellation cancellation,
  });
}
