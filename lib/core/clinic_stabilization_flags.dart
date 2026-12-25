/// Compile-time request for a deliberately restricted side-by-side QA build.
/// Flags request routes; they are not server capabilities, permissions, or
/// proof of complete local history. Keep rollout and cleanup independent.
library;

class ClinicStabilizationBuildFlags {
  const ClinicStabilizationBuildFlags({
    this.preview = false,
    this.exactProfile = false,
    this.clinicalNotes = false,
    this.exactXray = false,
    this.independentAppointments = false,
    this.unnegotiatedSparseFixture = false,
  });

  final bool preview, exactProfile, clinicalNotes, exactXray;
  final bool independentAppointments, unnegotiatedSparseFixture;

  bool get exactProfileRequested => preview || exactProfile;
  bool get clinicalNotesRequested => preview || clinicalNotes;
  bool get exactXrayRequested => preview || exactXray;

  /// Independent appointment storage must be tied to a confirmed sparse
  /// session on an encrypted device. This does not start a cleanup scheduler.
  bool independentAppointmentsAllowed({
    required bool negotiatedSparse,
    required bool encrypted,
  }) => (preview || independentAppointments) && negotiatedSparse && encrypted;

  /// The older experimental switch is for synthetic fixtures only, never a
  /// real transport and never a way to defeat negotiated rollout in this APK.
  bool sparseFixtureAllowed({required bool syntheticScopedTransport}) =>
      !preview && unnegotiatedSparseFixture && syntheticScopedTransport;
}

const clinicStabilizationBuildFlags = ClinicStabilizationBuildFlags(
  preview: bool.fromEnvironment('CLINIC_STABILIZATION_PREVIEW'),
  exactProfile: bool.fromEnvironment('PATIENT_EXACT_READ_ONLY_PREVIEW'),
  clinicalNotes: bool.fromEnvironment('PATIENT_EXACT_CLINICAL_NOTE_PREVIEW'),
  exactXray: bool.fromEnvironment('PATIENT_EXACT_XRAY_PREVIEW'),
  independentAppointments: bool.fromEnvironment('CLINIC_EXPERIMENTAL_INDEPENDENT_APPOINTMENT_CACHE'),
  unnegotiatedSparseFixture: bool.fromEnvironment('CLINIC_EXPERIMENTAL_SPARSE_SYNC'),
);
