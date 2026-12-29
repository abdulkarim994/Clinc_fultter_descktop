import 'package:flutter/material.dart';

import '../../data/repositories/repositories.dart' show Repositories;
import 'patient_profile_identity.dart'
    show resolvePatientProfileSource, identityForPatientProfileSource;
import 'patient_profile_screen.dart' show PatientProfileScreen;

/// Fully resolved, immutable navigation data for one live registry row.
class PatientProfileTarget {
  const PatientProfileTarget({
    required this.name,
    required this.patientId,
    required this.clinic,
    required this.identity,
    required this.autoPrint,
    this.phone = '',
    this.phone2 = '',
    this.fileCode = '',
  });

  final String name;
  final String patientId;
  final String clinic;
  final String identity;
  final bool autoPrint;
  final String phone;
  final String phone2;
  final String fileCode;

  Map<String, String> get visitDraft => {
    'patient_id': patientId,
    'name': name,
    'phone': phone,
    'clinic': clinic,
  };
}

/// Resolves a clicked row to a live registry identity using local reads only.
/// An ambiguous or stale identity never falls through to a same-name profile.
PatientProfileTarget? resolvePatientProfileTarget(
  Repositories repos, {
  required String name,
  String patientId = '',
  String phone = '',
  String clinic = '',
  String identity = '',
  bool autoPrint = false,
}) {
  if (name.trim().isEmpty) return null;
  final source = resolvePatientProfileSource(
    repos,
    name: name,
    patientId: patientId,
    phone: phone,
    identity: identity,
  );
  final exactId = source.patientId?.trim() ?? '';
  if (exactId.isEmpty) return null;

  final row = repos.patients.getById(exactId);
  if (row == null || '${row['id'] ?? ''}' != exactId) return null;

  var resolvedClinic = clinic.trim();
  if (resolvedClinic.isEmpty) {
    resolvedClinic = '${row['clinic'] ?? row['clinic_id'] ?? ''}'.trim();
  }
  if (resolvedClinic.isEmpty) {
    try {
      resolvedClinic =
          repos.patientReads
              .firstProfileClinic(patientId: exactId, rawAlias: patientId)
              ?.trim() ??
          '';
    } on StateError {
      return null;
    }
  }
  if (resolvedClinic.isEmpty) return null;

  return PatientProfileTarget(
    name: '${row['name'] ?? name}',
    patientId: exactId,
    clinic: resolvedClinic,
    identity: identityForPatientProfileSource(source),
    autoPrint: autoPrint,
    phone: source.phone ?? phone,
    phone2: source.phone2 ?? '',
    fileCode: '${row['file_code'] ?? ''}'.trim(),
  );
}

/// The single constructor path for profile screens across navigation surfaces.
Widget patientProfileForTarget(PatientProfileTarget target) =>
    PatientProfileScreen(
      patientName: target.name,
      patientId: target.patientId,
      clinic: target.clinic,
      identity: target.identity,
      autoPrint: target.autoPrint,
    );

/// Show the identity on the first painted frame, including when the platform
/// would otherwise slide it in while local details are being read.
class PatientProfileRoute<T> extends MaterialPageRoute<T> {
  PatientProfileRoute(Widget profile) : super(builder: (_) => profile);
  @override
  Duration get transitionDuration => Duration.zero;
}
