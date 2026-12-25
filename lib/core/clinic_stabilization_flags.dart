/// Compile-time request for a deliberately restricted side-by-side QA build.
/// Flags request routes; they are not server capabilities, permissions, or
/// proof of complete local history. Keep rollout and cleanup independent.
library;

class ClinicStabilizationBuildFlags {
  const ClinicStabilizationBuildFlags({
    this.preview = false,
    this.previewOwnerUid = '',
    this.exactProfile = false,
    this.clinicalNotes = false,
    this.exactXray = false,
    this.independentAppointments = false,
    this.unnegotiatedSparseFixture = false,
  }) : _matchedPreview = false;

  const ClinicStabilizationBuildFlags._active(String uid)
      : preview = true, previewOwnerUid = uid, _matchedPreview = true,
        exactProfile = false, clinicalNotes = false, exactXray = false,
        independentAppointments = false, unnegotiatedSparseFixture = false;

  final String previewOwnerUid;
  final bool _matchedPreview;
  final bool preview, exactProfile, clinicalNotes, exactXray;
  final bool independentAppointments, unnegotiatedSparseFixture;

  bool get hasPreviewOwner => previewOwnerUid.isNotEmpty &&
      previewOwnerUid.trim() == previewOwnerUid;

  /// The raw umbrella request is inert. Resolve it only against a live
  /// signed-in cloud UID and matching local owner at the host boundary.
  /// A mismatched umbrella ignores any accidentally combined old QA flags.
  ClinicStabilizationBuildFlags forSignedInOwner(String? uid) {
    if (!preview) return this;
    if (hasPreviewOwner && uid == previewOwnerUid) {
      return ClinicStabilizationBuildFlags._active(previewOwnerUid);
    }
    return ClinicStabilizationBuildFlags(preview:true,previewOwnerUid:previewOwnerUid);
  }

  bool get exactProfileRequested => _matchedPreview || (!preview && exactProfile);
  bool get clinicalNotesRequested => _matchedPreview || (!preview && clinicalNotes);
  bool get exactXrayRequested => _matchedPreview || (!preview && exactXray);

  /// Independent appointment storage must be tied to a confirmed sparse
  /// session on an encrypted device. This does not start a cleanup scheduler.
  bool independentAppointmentsAllowed({
    required bool negotiatedSparse,
    required bool encrypted,
  }) => (_matchedPreview || (!preview && independentAppointments)) &&
      negotiatedSparse && encrypted;

  /// The older experimental switch is for synthetic fixtures only, never a
  /// real transport and never a way to defeat negotiated rollout in this APK.
  bool sparseFixtureAllowed({required bool syntheticScopedTransport}) =>
      !preview && unnegotiatedSparseFixture && syntheticScopedTransport;
}

const clinicStabilizationBuildFlags = ClinicStabilizationBuildFlags(
  preview: bool.fromEnvironment('CLINIC_STABILIZATION_PREVIEW'),
  previewOwnerUid: String.fromEnvironment('CLINIC_STABILIZATION_PREVIEW_OWNER_UID'),
  exactProfile: bool.fromEnvironment('PATIENT_EXACT_READ_ONLY_PREVIEW'),
  clinicalNotes: bool.fromEnvironment('PATIENT_EXACT_CLINICAL_NOTE_PREVIEW'),
  exactXray: bool.fromEnvironment('PATIENT_EXACT_XRAY_PREVIEW'),
  independentAppointments: bool.fromEnvironment('CLINIC_EXPERIMENTAL_INDEPENDENT_APPOINTMENT_CACHE'),
  unnegotiatedSparseFixture: bool.fromEnvironment('CLINIC_EXPERIMENTAL_SPARSE_SYNC'),
);
