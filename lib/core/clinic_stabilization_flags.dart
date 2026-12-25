/// Compile-time request for a deliberately restricted side-by-side QA build.
/// Flags request routes; they are not server capabilities, permissions, or
/// proof of complete local history. Keep rollout and cleanup independent.
library;

import 'dart:convert' show utf8;
import 'package:crypto/crypto.dart' show sha256;

class ClinicStabilizationBuildFlags {
  const ClinicStabilizationBuildFlags({
    this.preview = false,
    this.previewOwnerUid = '',
    this.previewOwnerUidSha256 = '',
    this.exactProfile = false,
    this.clinicalNotes = false,
    this.exactXray = false,
    this.independentAppointments = false,
    this.multiClinicStartupDiagnostic = false,
    this.unnegotiatedSparseFixture = false,
  }) : _matchedPreview = false;

  const ClinicStabilizationBuildFlags._active(this.previewOwnerUid,this.previewOwnerUidSha256,
      this.multiClinicStartupDiagnostic)
      : preview = true, _matchedPreview = true,
        exactProfile = false, clinicalNotes = false, exactXray = false,
        independentAppointments = false, unnegotiatedSparseFixture = false;

  final String previewOwnerUid, previewOwnerUidSha256;
  final bool _matchedPreview;
  final bool preview, exactProfile, clinicalNotes, exactXray;
  final bool independentAppointments, unnegotiatedSparseFixture, multiClinicStartupDiagnostic;

  /// Exactly one selector is allowed. In particular an invalid digest cannot
  /// fall back to a supplied plaintext UID, and whitespace is never normalized.
  bool get hasPreviewOwner {
    final plainSet = previewOwnerUid.isNotEmpty;
    final digestSet = previewOwnerUidSha256.isNotEmpty;
    if (plainSet == digestSet) return false;
    if (plainSet) return previewOwnerUid.trim() == previewOwnerUid;
    return previewOwnerUidSha256.length == 64 &&
        RegExp(r'^[0-9a-f]{64}$').hasMatch(previewOwnerUidSha256);
  }

  /// The raw umbrella request is inert. Resolve it only against a live
  /// signed-in cloud UID and matching local owner at the host boundary.
  /// A mismatched umbrella ignores any accidentally combined old QA flags.
  ClinicStabilizationBuildFlags forSignedInOwner(String? uid) {
    if (!preview) return this;
    if (hasPreviewOwner && uid != null && uid.isNotEmpty && uid.trim() == uid) {
      final matched = previewOwnerUid.isNotEmpty
          ? uid == previewOwnerUid
          : sha256.convert(utf8.encode(uid)).toString() == previewOwnerUidSha256;
      if (matched) {
        // In digest mode the effective flag does not retain the plaintext UID.
        return ClinicStabilizationBuildFlags._active(previewOwnerUid,previewOwnerUidSha256,
            multiClinicStartupDiagnostic);
      }
    }
    return ClinicStabilizationBuildFlags(preview:true,previewOwnerUid:previewOwnerUid,
        previewOwnerUidSha256:previewOwnerUidSha256,
        multiClinicStartupDiagnostic:multiClinicStartupDiagnostic);
  }

  /// Diagnostic mode never grants admission or enters a normal app shell.
  bool get multiClinicStartupDiagnosticRequested => _matchedPreview && multiClinicStartupDiagnostic;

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
  previewOwnerUidSha256: String.fromEnvironment('CLINIC_STABILIZATION_PREVIEW_OWNER_UID_SHA256'),
  exactProfile: bool.fromEnvironment('PATIENT_EXACT_READ_ONLY_PREVIEW'),
  clinicalNotes: bool.fromEnvironment('PATIENT_EXACT_CLINICAL_NOTE_PREVIEW'),
  exactXray: bool.fromEnvironment('PATIENT_EXACT_XRAY_PREVIEW'),
  independentAppointments: bool.fromEnvironment('CLINIC_EXPERIMENTAL_INDEPENDENT_APPOINTMENT_CACHE'),
  multiClinicStartupDiagnostic: bool.fromEnvironment('CLINIC_STABILIZATION_MULTI_CLINIC_STARTUP_DIAGNOSTIC'),
  unnegotiatedSparseFixture: bool.fromEnvironment('CLINIC_EXPERIMENTAL_SPARSE_SYNC'),
);
