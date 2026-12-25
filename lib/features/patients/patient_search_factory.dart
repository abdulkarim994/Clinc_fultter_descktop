/// Application wiring for a lifecycle-owned, thin local/remote search session.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart'
    show
        accountEpochProvider,
        appConfigProvider,
        clinicsProvider,
        authProvider,
        cloudConfigProvider,
        configRevProvider,
        localDbProvider,
        membershipClockProvider,
        membershipProvider,
        onlineProvider,
        reposProvider,
        syncContextProvider;
import '../../data/repositories/patient_search_repository.dart';
import '../../data/cloud/exact_configured_clinics.dart';
import '../appointments/owner_clinic_read_preview.dart';
import '../../data/search/patient_search_session.dart';
import '../../data/sync/feature_flags.dart' show isColdNameSearchEnabled;
import '../../data/sync/transport.dart';
import '../staff/staff_clinics.dart' show staffClinicsOf;
import '../staff/staff_session.dart' show currentStaffProvider;
import 'patient_search_scope.dart';

/// No directory requests on local-only/offline/legacy transports.
bool thinDirectoryAvailable(WidgetRef ref) =>
    ref.read(cloudConfigProvider) != null &&
    ref.read(onlineProvider) &&
    ref.read(syncContextProvider).isOnline() &&
    isColdNameSearchEnabled() &&
    ref.read(syncContextProvider).transport is ThinPatientDirectoryTransport;

/// Multi-clinic reader mode never guesses a clinic for an empty browse.
bool explicitOwnerClinicDirectoryMode(WidgetRef ref) {
  if (ref.read(multiClinicOwnerReadOnlyPreviewProvider)) return true;
  if (!ref.read(syncContextProvider).sparseReplication) return false;
  final clinics = exactConfiguredClinics(ref.read(appConfigProvider));
  return clinics == null || clinics.length > 1;
}

/// Only configured and session-permitted clinic names are presented.
List<String> explicitOwnerDirectoryClinics(WidgetRef ref) {
  final configured = exactConfiguredClinics(ref.read(appConfigProvider));
  final allowed = ref.read(clinicsProvider);
  return [
    for (final clinic in configured ?? const <String>[])
      if (allowed.contains(clinic)) clinic,
  ];
}

/// Create in initState (never build), dispose with the owning widget. All
/// WidgetRef access is synchronous and gated by the captured context's mounted
/// state. Session disposal closes manual subscriptions and the lease timer;
/// callbacks/futures retained by obsolete work never read a disposed WidgetRef.
///
/// Caller-owned clinic/rich-filter changes must call session.refreshScope().
/// Provider changes and wall-clock lease expiry also refresh the same query.
/// The session rechecks the live value at dispatch, publication and hit access.
PatientSearchSession createAppPatientSearchSession(
  WidgetRef ref, {
  String? Function()? clinicFilter,
  bool Function()? localOnly,
  Object? Function()? filterKey,
  bool Function()? directoryEnabled,
  bool Function()? exactDebtDirectory,
  bool Function()? suppressLocalSearch,
}) {
  final widgetContext = ref.context;
  final subscriptions = <ProviderSubscription<dynamic>>[];
  var alive = true;
  var refreshQueued = false;
  Timer? leaseTimer;
  DateTime? armedExpiry;
  final retiredKey = Object();
  late final PatientSearchSession session;

  bool canRead() => alive && widgetContext.mounted;

  bool directoryAllowed() => canRead() &&
      (directoryEnabled?.call() ?? false) && thinDirectoryAvailable(ref) &&
      (!explicitOwnerClinicDirectoryMode(ref) ||
        explicitOwnerDirectoryClinics(ref).contains(clinicFilter?.call()));

  void queueRefresh() {
    if (!canRead() || refreshQueued) return;
    refreshQueued = true;
    // Riverpod may deliver invalidation while an ancestor is rebuilding. Never
    // synchronously notify ListenableBuilder/setState from that provider/build.
    scheduleMicrotask(() {
      refreshQueued = false;
      if (canRead()) session.refreshScope();
    });
  }

  void armLease(PatientSearchScopeSnapshot scope, DateTime now) {
    final expiry = scope.isValid ? scope.leaseExpiresAt : null;
    if (expiry == armedExpiry) return;
    leaseTimer?.cancel();
    leaseTimer = null;
    armedExpiry = expiry;
    if (expiry == null) return;
    // Existing lease policy permits the exact final instant (strict >).
    final remaining = expiry
        .add(const Duration(milliseconds: 1))
        .difference(now);
    leaseTimer = Timer(remaining.isNegative ? Duration.zero : remaining, () {
      if (canRead()) queueRefresh();
    });
  }

  PatientSearchScopeSnapshot? readScope() {
    if (!canRead()) return null;
    final repos = ref.read(reposProvider);
    final sync = ref.read(syncContextProvider);
    final membership = ref.read(membershipProvider);
    final staff = ref.read(currentStaffProvider);
    final now = ref.read(membershipClockProvider)();
    final onlyLocal = localOnly?.call() ?? false;
    final scope = readPatientSearchScope(
      repos,
      contextIdentity: sync,
      accountEpoch: ref.read(accountEpochProvider),
      authIdentity: ref.read(authProvider),
      staffIdentity: staff == null
          ? null
          : (
              staff['id'],
              staff['username'],
              staff['role'],
              jsonEncode(staff['perms']),
            ),
      staffClinics: staffClinicsOf(staff),
      membership: membership.membership,
      membershipRevoked: membership.revoked,
      lastRenewedAt: membership.lastRenewedAt,
      now: now,
      selectedClinic: clinicFilter?.call(),
      filterKey: (filterKey?.call(), directoryAllowed(),
          explicitOwnerClinicDirectoryMode(ref)
              ? exactConfiguredClinicKey(explicitOwnerDirectoryClinics(ref))
              : null),
      serverEnabled:
          !onlyLocal &&
          isColdNameSearchEnabled() &&
          ref.read(cloudConfigProvider) != null,
      localOnly: onlyLocal,
      transportIdentity: sync.transport,
      contextValid:
          !sync.isStaleEpoch &&
          (!explicitOwnerClinicDirectoryMode(ref) || clinicFilter?.call() == null ||
              explicitOwnerDirectoryClinics(ref).contains(clinicFilter?.call())) &&
          identical(sync.repos, repos) &&
          identical(sync.db, repos.db),
    );
    armLease(scope, now);
    return scope;
  }

  void cleanup() {
    if (!alive) return;
    alive = false;
    leaseTimer?.cancel();
    leaseTimer = null;
    for (final subscription in subscriptions) {
      subscription.close();
    }
    subscriptions.clear();
  }

  session = PatientSearchSession(
    transport: () {
      final scope = readScope();
      if (scope == null || !scope.isValid || !scope.serverEnabled) return null;
      final transport = ref.read(syncContextProvider).transport;
      return transport is UnifiedPatientSearchTransport
          ? transport as UnifiedPatientSearchTransport
          : null;
    },
    isOnline: () => canRead() && ref.read(syncContextProvider).isOnline(),
    serverEnabled: () => readScope()?.serverEnabled ?? false,
    clinicFilter: () => readScope()?.selectedClinic,
    scopeKey: () => readScope() ?? retiredKey,
    scopeValid: () => readScope()?.isValid ?? false,
    remoteRowProjection: (row) {
      final scope = readScope();
      if (scope == null) return null;
      if (session.directoryActive || ref.read(syncContextProvider).sparseReplication ||
          ref.read(multiClinicOwnerReadOnlyPreviewProvider)) {
        final clinic = row.clinicId.trim();
        if (!scope.isValid || !scope.serverEnabled ||
            (scope.selectedClinic != null && scope.selectedClinic != clinic) ||
            !scope.permitsClinic(clinic) ||
            (explicitOwnerClinicDirectoryMode(ref) &&
                !explicitOwnerDirectoryClinics(ref).contains(clinic))) {
          return null;
        }
        return row;
      }
      return projectPatientSearchRemoteRow(ref.read(reposProvider), scope, row);
    },
    localPageSearch: (query, after, limit) {
      if (suppressLocalSearch?.call() == true ||
          ref.read(multiClinicOwnerReadOnlyPreviewProvider)) {
        return const PatientSearchResult.ok([]);
      }
      final scope = readScope();
      if (scope == null || !scope.isValid) {
        return const PatientSearchResult.ok([]);
      }
      return LocalPatientSearchRepository(ref.read(reposProvider)).searchPage(
        query,
        after: after,
        limit: limit,
        clinic: scope.selectedClinic,
        allowedClinics: scope.allowedClinics,
      );
    },
    remoteScopedPage: (query, after, limit, cancellation) {
      if (!canRead()) {
        return Future.value(const PatientSearchResult.failed(
          PatientSearchFailure.unreachable,
        ));
      }
      final sync = ref.read(syncContextProvider);
      if (!sync.sparseReplication && !ref.read(multiClinicOwnerReadOnlyPreviewProvider)) {
        return null; // v2 compatibility mode.
      }
      final scope = readScope();
      final transport = sync.transport;
      if (scope == null || !scope.isValid || !scope.serverEnabled ||
          transport is! ScopedPatientSearchTransport) {
        return Future.value(const PatientSearchResult.failed(
          PatientSearchFailure.unreachable,
        ));
      }
      return (transport as ScopedPatientSearchTransport).searchPatientsScopedV3(
        query: query,
        clinic: scope.selectedClinic,
        allowedClinics: explicitOwnerClinicDirectoryMode(ref)
            ? explicitOwnerDirectoryClinics(ref).toSet()
            : scope.allowedClinics,
        after: after,
        limit: limit,
        cancellation: cancellation,
      );
    },
    directoryEnabled: directoryAllowed,
    remoteDirectoryPage: (after, limit, cancellation) {
      final scope = readScope();
      final transport = ref.read(syncContextProvider).transport;
      if (scope == null || !scope.isValid || !scope.serverEnabled ||
          transport is! ThinPatientDirectoryTransport) {
        return Future.value(const PatientSearchResult.failed(
          PatientSearchFailure.unreachable,
        ));
      }
      if (exactDebtDirectory?.call() == true) {
        if (!ref.read(syncContextProvider).sparseReplication ||
            transport is! ExactDebtPatientDirectoryTransport) {
          return Future.value(const PatientSearchResult.failed(
            PatientSearchFailure.unreachable,
          ));
        }
        return (transport as ExactDebtPatientDirectoryTransport).listExactDebtPatients(
          clinic: scope.selectedClinic,
          allowedClinics: scope.allowedClinics,
          after: after,
          limit: limit,
          cancellation: cancellation,
        );
      }
      if (explicitOwnerClinicDirectoryMode(ref)) {
        final selected = scope.selectedClinic;
        if (selected == null ||
            !explicitOwnerDirectoryClinics(ref).contains(selected) ||
            transport is! OwnerClinicPatientDirectoryTransport) {
          return Future.value(const PatientSearchResult.failed(
            PatientSearchFailure.unreachable,
          ));
        }
        return (transport as OwnerClinicPatientDirectoryTransport).listOwnerClinicPatients(
          clinic: selected, after: after, limit: limit, cancellation: cancellation,
        );
      }
      return (transport as ThinPatientDirectoryTransport).listThinPatients(
        clinic: scope.selectedClinic,
        allowedClinics: scope.allowedClinics,
        after: after,
        limit: limit,
        cancellation: cancellation,
      );
    },
    onDispose: cleanup,
  );

  // listenManual is supported outside build and is additionally widget-owned.
  // Explicit close also makes early session disposal independent of the widget.
  subscriptions.addAll([
    ref.listenManual(reposProvider, (_, _) => queueRefresh()),
    ref.listenManual(localDbProvider, (_, _) => queueRefresh()),
    ref.listenManual(syncContextProvider, (_, _) => queueRefresh()),
    ref.listenManual(accountEpochProvider, (_, _) => queueRefresh()),
    ref.listenManual(authProvider, (_, _) => queueRefresh()),
    ref.listenManual(membershipProvider, (_, _) => queueRefresh()),
    ref.listenManual(currentStaffProvider, (_, _) => queueRefresh()),
    ref.listenManual(onlineProvider, (_, _) => queueRefresh()),
    ref.listenManual(cloudConfigProvider, (_, _) => queueRefresh()),
    ref.listenManual(appConfigProvider, (_, _) => queueRefresh()),
    ref.listenManual(multiClinicOwnerReadOnlyPreviewProvider, (_, _) => queueRefresh()),
    ref.listenManual(configRevProvider, (_, _) => queueRefresh()),
  ]);
  if (directoryAllowed()) session.setQuery('');
  return session;
}
