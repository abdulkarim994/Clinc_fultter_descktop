/// Application wiring for a lifecycle-owned, thin local/remote search session.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart'
    show
        accountEpochProvider,
        authProvider,
        cloudConfigProvider,
        configRevProvider,
        localDbProvider,
        membershipClockProvider,
        membershipMonotonicClockProvider,
        membershipProvider,
        reposProvider,
        syncContextProvider;
import '../../data/repositories/patient_search_repository.dart';
import '../../data/search/patient_search_session.dart';
import '../../data/sync/feature_flags.dart' show isColdNameSearchEnabled;
import '../../data/sync/transport.dart';
import '../staff/staff_clinics.dart' show staffClinicsOf;
import '../staff/staff_session.dart' show currentStaffProvider, staffIsAdmin;
import 'patient_search_scope.dart';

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
  bool registeredOnly = false,
  Object? Function()? filterKey,
}) {
  final widgetContext = ref.context;
  final subscriptions = <ProviderSubscription<dynamic>>[];
  var alive = true;
  var refreshQueued = false;
  Timer? leaseTimer;
  DateTime? armedExpiry;
  Duration? armedDeadline;
  final retiredKey = Object();
  late final PatientSearchSession session;

  bool canRead() => alive && widgetContext.mounted;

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

  // A clinic has two independent limits. The membership is valid through
  // its last wall-clock instant, the shorter display lease expires at its
  // monotonic deadline. Wake at the earlier limit, even on an idle screen.
  void armLease(
    PatientSearchScopeSnapshot scope,
    DateTime now,
    Duration? deadline,
    Duration? displayRemaining,
  ) {
    final expiry = scope.isValid ? scope.leaseExpiresAt : null;
    final target = scope.isValid ? deadline : null;
    if (expiry == armedExpiry && target == armedDeadline) return;
    leaseTimer?.cancel();
    leaseTimer = null;
    armedExpiry = expiry;
    armedDeadline = target;
    if (!scope.isValid) return;
    var delay = expiry?.add(const Duration(milliseconds: 1)).difference(now);
    if (displayRemaining != null &&
        (delay == null || displayRemaining < delay)) {
      delay = displayRemaining;
    }
    if (delay == null) return;
    // Timers truncate fractional milliseconds. Round up and recheck both
    // clocks on wake, including an early wake or a wall-clock adjustment.
    final ms = (delay.inMicroseconds + 999) ~/ 1000;
    leaseTimer = Timer(Duration(milliseconds: ms), () {
      armedExpiry = null;
      armedDeadline = null;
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
    final deadline = membership.permissionDeadline;
    final displayRemaining = deadline == null
        ? null
        : deadline - ref.read(membershipMonotonicClockProvider)();
    final displayExpired =
        membership.permissionLeaseExpired ||
        (displayRemaining != null && displayRemaining <= Duration.zero);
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
      membershipRevoked: membership.locked || displayExpired,
      lastRenewedAt: membership.lastRenewedAt,
      now: now,
      selectedClinic: clinicFilter?.call(),
      filterKey: filterKey?.call(),
      serverEnabled:
          !onlyLocal &&
          isColdNameSearchEnabled() &&
          ref.read(cloudConfigProvider) != null,
      localOnly: onlyLocal,
      transportIdentity: sync.transport,
      contextValid:
          !sync.isStaleEpoch &&
          identical(sync.repos, repos) &&
          identical(sync.db, repos.db),
    );
    armLease(scope, now, deadline, displayRemaining);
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
    deferTypedLocal: true,
    registeredOnly: registeredOnly,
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
    scopeSnapshot: () {
      final scope = readScope();
      return (scope ?? retiredKey, scope?.isValid ?? false);
    },
    projectionForPage: () {
      final scope = readScope();
      if (scope == null || !scope.isValid) return (_) => null;
      final repos = ref.read(reposProvider);
      final staff = ref.read(currentStaffProvider);
      final allowLegacy =
          ref.read(membershipProvider).isOwner &&
          (staff == null || staffIsAdmin(staff));
      return (row) {
        if (!row.registered && !allowLegacy) return null;
        return projectPatientSearchRemoteRow(repos, scope, row);
      };
    },
    localPageSearch: (query, after, limit) {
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
    ref.listenManual(cloudConfigProvider, (_, _) => queueRefresh()),
    ref.listenManual(configRevProvider, (_, _) => queueRefresh()),
  ]);
  return session;
}
