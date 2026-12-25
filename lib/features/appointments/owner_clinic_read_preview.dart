/// Bounded multi-clinic reader preview is separate from sparse admission and
/// never authorizes edits, eviction, or all-clinic totals.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../data/cloud/exact_configured_clinics.dart';

final multiClinicOwnerReadOnlyPreviewProvider = Provider<bool>((ref) {
  final flags = ref.watch(clinicStabilizationRuntimeFlagsProvider);
  final member = ref.watch(membershipProvider);
  final clinics = exactConfiguredClinics(ref.watch(appConfigProvider));
  return flags.preview && flags.exactProfileRequested &&
      member.membership?.isOwner == true &&
      member.membership?.active == true && !member.locked &&
      clinics != null && clinics.length > 1;
});

final scopedCalendarReaderEnabledProvider = Provider<bool>((ref) =>
    ref.watch(sparseReplicationProvider) ||
    ref.watch(multiClinicOwnerReadOnlyPreviewProvider));
