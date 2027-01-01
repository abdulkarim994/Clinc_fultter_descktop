import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart' show cloudConfigProvider, membershipProvider;

/// null is unrestricted owner/local scope; an empty set denies every row.
/// Never infer clinic membership from settings that may not have synced yet.
final clinicBookingScopeProvider = Provider<Set<String>?>((ref) {
  final state = ref.watch(membershipProvider);
  if (state.locked || state.permissionLeaseExpired) return const {};
  final membership = state.membership;
  if (membership == null) {
    return ref.watch(cloudConfigProvider) == null ? null : const {};
  }
  return membership.isClinicScoped
      ? {for (final clinic in membership.clinics) clinic.trim()}
      : null;
});

List<Map<String, Object?>> scopeClinicBookingRows(
  List<Map<String, Object?>> rows,
  Set<String>? scope,
) => scope == null
    ? rows
    : [
        for (final row in rows)
          if (scope.contains(
            '${'${row['clinic'] ?? ''}'.trim().isNotEmpty ? row['clinic'] : row['clinic_id'] ?? ''}'
                .trim(),
          ))
            row,
      ];
