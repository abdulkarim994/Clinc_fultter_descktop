import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/auth/auth_contracts.dart';
import 'package:dental_clinic_flutter/core/app_version.dart';
import 'package:dental_clinic_flutter/data/cloud/cloud_config.dart';
import 'package:dental_clinic_flutter/data/cloud/membership_transport.dart';
import 'package:dental_clinic_flutter/data/cloud/supabase_transport.dart';
import 'package:dental_clinic_flutter/data/license/clinic_access.dart';
import 'package:dental_clinic_flutter/data/license/license_state.dart';
import 'package:dental_clinic_flutter/core/theme/app_theme.dart';
import 'package:dental_clinic_flutter/core/desktop_ui.dart' show debugForceDesktopUi;
import 'package:dental_clinic_flutter/data/net/network_status.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/sync/db_sync.dart';
import 'package:dental_clinic_flutter/data/sync/account_epoch.dart';
import 'package:dental_clinic_flutter/data/sync/engine.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart';
import 'package:dental_clinic_flutter/data/sync/pull.dart';
import 'package:dental_clinic_flutter/data/sync/recovery_reset.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:dental_clinic_flutter/features/auth/license_service.dart';
import 'package:dental_clinic_flutter/features/auth/idle_lock.dart';
import 'package:dental_clinic_flutter/features/auth/lock_prefs.dart';
import 'package:dental_clinic_flutter/features/auth/onboarding_service.dart';
import 'package:dental_clinic_flutter/features/auth/post_login_gate.dart';
import 'package:dental_clinic_flutter/features/shell/app_shell.dart';
import 'package:dental_clinic_flutter/features/login/login_screen.dart';
import 'package:dental_clinic_flutter/features/settings/account_section.dart';
import 'package:dental_clinic_flutter/main.dart' show DentalApp;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'staff_test_session.dart' show staffAdminSession;

class _DelayedOwner extends FakeMembershipTransport {
  _DelayedOwner() : super(const Membership(
    tenantId: 'startup-user', role: 'owner', clinics: [], active: true,
    leaseDays: 7, lastRenewedAt: null, epoch: 1, isOwner: true,
  ));

  final pending = Completer<void>();

  @override
  Future<Membership> renewMembership() async {
    renewCalls++;
    await pending.future;
    return current;
  }
}

class _Auth extends AuthController {
  int logouts = 0;
  void selectOther() => state = const SignedIn(
    AuthUser(uid: 'other-startup-user', email: 'other@synthetic.invalid'),
  );
  @override
  AuthState build() => const SignedIn(
    AuthUser(uid: 'startup-user', email: 'startup@synthetic.invalid'),
  );
  @override
  Future<void> logout() async {
    logouts++;
    state = const SignedOut();
  }
}

class _License extends FakeSyncServer implements LicenseTransport {
  Completer<Map<String, Object?>>? pending;
  Map<String, Object?> payload = {
    'enforce': true,
    'status': 'active',
    'max_clinics': 1,
    'features': {'max_clinics': 1},
    'grace_days': 1,
  };
  int calls = 0;
  @override
  Future<Map<String, Object?>> verifyLicense(
    Map<String, Object?> device,
  ) async {
    calls++;
    return pending?.future ?? payload;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Server extends FakeSyncServer
    implements AccountProbeTransport, NotificationsTransport {
  Completer<Map<String, Object?>>? version;
  int versionCalls = 0;
  @override
  Future<Map<String, Object?>> getAppUpdate() async {
    versionCalls++;
    return version?.future ?? {};
  }

  @override
  Future<List<Map<String, Object?>>> getMyNotifications() async => [];
  @override
  Future<void> markNotificationRead(String id) async {}
  int probes = 0;
  int pulls = 0;
  int windows = 0;
  bool cancelFirstPage = false;
  final phases = <int>[];
  bool probeFails = false;
  bool probeInterrupted = false;
  bool configured = true;
  Map<String, Object?>? probePayload;
  bool omitSettings = false;
  bool pullFails = false;
  bool partialPull = false;
  Completer<void>? core;
  Completer<void>? archive;
  Completer<void>? pull;

  @override
  Future<Map<String, Object?>> accountConfigProbe() async {
    probes++;
    if (probeInterrupted && probes == 1) {
      throw TransportException('busy', statusCode: 503);
    }
    if (probeFails) throw StateError('synthetic probe offline');
    return probePayload ??
        {
          'configured': configured,
          'center_name': 'Restored',
          'clinic_count': 2,
        };
  }

  Completer<void>? clinical;
  List<PullRow> settings() => [
    for (final (i, id, value) in <(int, String, Object)>[
      (1, 'cfg:s:centerName', 'Restored'),
      (2, 'cfg:l:clinics:one', 'one'),
      (3, 'cfg:l:clinics:two', 'two'),
    ])
      PullRow(
        entity: 'settings',
        id: id,
        payload: {
          'id': id,
          'value': {'v': value},
        },
        hlc: '1700000000000:$i:server',
        deleted: false,
        serverSeq: i,
        txid: i,
      ),
  ];

  @override
  Future<BootstrapWindowPage> bootstrapWindow({
    required String since,
    BootstrapCursor? after,
    int? highWater,
    int limit = 1000,
    String? apptSince,
  }) async {
    windows++;
    phases.add(after!.phase);
    if (cancelFirstPage && windows == 1) {
      throw TransportException('cancelled', statusCode: 500, code: '57014');
    }
    if (after.phase == 3) await clinical?.future;
    if (after.phase == 0) await core?.future;
    if (after.phase == 6) await archive?.future;
    return BootstrapWindowPage(
      rows: after.phase == 1 && !omitSettings ? settings() : [],
      next: null,
      highWater: 10000,
    );
  }

  @override
  Future<PullPage> pullChanges({
    required int lower,
    int? pageTxid,
    required int pageSeq,
    int? upto,
    required int limit,
  }) async {
    pulls++;
    await pull?.future;
    if (pullFails) throw StateError('synthetic pull failure');
    if (partialPull) {
      return PullPage(
        rows: [
          if (pageSeq == 0) ...settings(),
          for (var i = pageSeq == 0 ? 4 : 1; i <= limit; i++)
            PullRow(
              entity: 'settings',
              id: 'cfg:s:synthetic${pageSeq + i}',
              payload: {
                'id': 'cfg:s:synthetic${pageSeq + i}',
                'value': {'v': 'value'},
              },
              hlc: '1700000000000:${pageSeq + i}:server',
              deleted: false,
              serverSeq: pageSeq + i,
              txid: pageSeq + i,
            ),
        ],
        safe: 10000,
      );
    }
    return PullPage(
      rows: !omitSettings && lower == 0 ? settings() : [],
      safe: 10000,
    );
  }
}

class _Pokes implements LicensePokeSource {
  final events = StreamController<void>.broadcast();
  @override
  Stream<void> pokes(String uid) => events.stream;
}

void main() {
  final measurements = <Map<String, Object?>>[];
  tearDownAll(() {
    final path = Platform.environment['PHASE2_STARTUP_TIMING'];
    if (path != null && measurements.isNotEmpty) {
      File(path).writeAsStringSync(
        const JsonEncoder.withIndent('  ').convert({
          'clock':
              'Flutter widget fake clock; settings/shell sampled every 50ms',
          'oldPresentationBaselineMs': 300 + 2800 + 500,
          'productionTiming': false,
          'paths': measurements,
        }),
      );
    }
  });
  late Directory dir;
  late LocalDb db;
  late ProviderContainer container;
  late _Server server;
  late _License license;
  late _Pokes pokes;
  late SyncEngine engine;
  var engineCreated = false;
  var useController = false;
  var cloudMode = false;
  var noProbe = false;
  late List<String> cycles;
  FakeMembershipTransport? delayedOwner;

  setUp(() {
    useController = false;
    delayedOwner = null;
    syncFlags.resetForTest();
    setAppVersionForTest('1.0.0');
    syncFlags.fastFirstSync = true;
    dir = Directory.systemTemp.createTempSync('phase2_startup_');
    db = LocalDb.open(':memory:');
    db.setOwnerUid('startup-user');
    server = _Server();
    license = _License();
    pokes = _Pokes();
    container = ProviderContainer(
      overrides: [
        staffAdminSession(),
        membershipTransportProvider.overrideWith((ref) => delayedOwner),
        dbDirProvider.overrideWithValue(dir.path),
        localDbProvider.overrideWithValue(db),
        authProvider.overrideWith(() => useController ? AuthController() : _Auth()),
        transportProvider.overrideWith(
          (ref) => noProbe ? FakeSyncServer() : server,
        ),
        cloudConfigProvider.overrideWith(
          (ref) => cloudMode
              ? const CloudConfig(supabaseUrl: '', anonKey: '')
              : null,
        ),
        gotrueClientProvider.overrideWithValue(null),
        licenseServiceProvider.overrideWith(
          (ref) => LicenseService(db, cloud: license),
        ),
        licensePokeSourceProvider.overrideWithValue(pokes),
        networkStatusProvider.overrideWith(
          (ref) => NetworkStatus(
            linkStream: const Stream<bool>.empty(),
            probe: () async => true,
          ),
        ),
      ],
    );
    cycles = [];
    engineCreated = false;
    cloudMode = false;
    noProbe = false;
  });
  tearDown(() async {
    if (engineCreated) await engine.stopEngine();
    container.dispose();
    await pokes.events.close();
    db.close();
    dir.deleteSync(recursive: true);
    syncFlags.resetForTest();
    setAppVersionForTest('');
  });

  void localSetup() =>
      container.read(reposProvider).settings.set('app.config', {
        'centerName': 'Local center',
        'clinics': ['one'],
        'services': ['exam'],
      });

  void prepareEngine() {
    if (engineCreated) return;
    engineCreated = true;
    engine = container.read(syncEngineProvider);
    engine.statusListeners.add((s) {
      if (s.phase == 'start') cycles.add(s.reason!);
    });
  }

  void twoClinics() => license.payload['features'] = {'max_clinics': 2};

  Future<void> tick(WidgetTester tester, int ms) async {
    for (var i = 0; i < ms; i += 50) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> mount(WidgetTester tester, {bool explicit = false}) async {
    prepareEngine();
    tester.view.physicalSize = const Size(1100, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      for (final gate in [server.core, server.archive, server.pull]) {
        if (gate != null && !gate.isCompleted) gate.complete();
      }
      if (server.version != null && !server.version!.isCompleted) {
        server.version!.complete({});
      }
      if (license.pending != null && !license.pending!.isCompleted) {
        license.pending!.complete(license.payload);
      }
      await tick(tester, 1000);
    });
    container.read(authProvider.notifier).justLoggedIn = explicit;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(theme: buildAppTheme(), home: const PostLoginGate()),
      ),
    );
    await tester.pump();
  }

  Future<void> release(WidgetTester tester) async {
    for (final gate in [server.core, server.archive, server.pull]) {
      if (gate != null && !gate.isCompleted) gate.complete();
    }
    await tick(tester, 1500);
  }

  Future<void> recheck(WidgetTester tester, String trigger) async {
    if (trigger == 'resume') {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    } else if (trigger == 'poke') {
      pokes.events.add(null);
    } else {
      await tester.pump(kLicenseRecheckEvery);
    }
    await tick(tester, 600);
  }

  Object? cachedLicense() => db.queryFirst(
    'SELECT value FROM metadata WHERE key = ?',
    ['license.cache'],
  )?['value'];

  test(
    'old welcome presentation baseline is 300 + 2800 + 500, excluding data',
    () {
      expect(300 + 2800 + 500, 3600);
    },
  );

  const delegated = Membership(
    tenantId: 'parent-center', role: 'clinic', clinics: ['one'], active: true,
    leaseDays: 7, lastRenewedAt: null, epoch: 1, isOwner: false,
  );
  for (final size in [const Size(390, 844), const Size(1366, 768)]) {
    testWidgets('assigned clinic opens and logs out through settings at $size',
        (tester) async {
      final desktop = size.width > 1000;
      debugForceDesktopUi = desktop;
      addTearDown(() => debugForceDesktopUi = null);
      useController = true;
      cloudMode = true;
      db.setOwnerUid(null);
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      delayedOwner = FakeMembershipTransport(delegated);
      server.omitSettings = true;
      const email = 'member@example.invalid';
      await container.read(authServiceProvider).register(email, 'secret12');
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container, child: const DentalApp(),
      ));
      await tick(tester, 300);
      expect(find.byType(LoginScreen), findsOneWidget);
      await container.read(authProvider.notifier).login(email, 'secret12', true);
      await tick(tester, 1600);
      expect(container.read(clinicsProvider), ['one']);
      expect(find.byType(AppShellScreen), findsOneWidget);
      expect(server.probes, 0);
      await tester.tap(desktop
          ? find.byKey(const Key('desk-account-chip'))
          : find.byTooltip('إعدادات الحساب'));
      await tick(tester, 500);
      final logout = find.byKey(const Key('clinic-member-logout'));
      await tester.ensureVisible(logout);
      await tester.tap(logout);
      await tick(tester, 400);
      final pulls = server.pulls;
      await tester.tap(find.byKey(const Key('clinic-member-logout-confirm')));
      await tick(tester, 800);
      expect(container.read(authProvider), isA<SignedOut>());
      expect(server.pulls, pulls);
      expect(db.getOwnerUid(), isNull);
      expect(find.byType(LoginScreen), findsOneWidget);
      expect(find.byType(AppShellScreen, skipOffstage: false), findsNothing);
      expect(find.byType(ClinicMemberAccountScreen, skipOffstage: false), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });
  }
  testWidgets('fresh clinic login survives first permission epoch without owner configuration',
      (tester) async {
    final remote = _DelayedOwner()..current = delegated;
    delayedOwner = remote;
    server.omitSettings = true;
    server.core = Completer<void>();
    final epoch = currentAccountEpoch;
    final renewal = container.read(membershipProvider.notifier).renewIfDue(force: true);
    await mount(tester, explicit: true);
    await tick(tester, 300);
    expect(find.byType(AppShellScreen), findsNothing);
    remote.pending.complete();
    await tick(tester, 850);
    expect(await renewal, isTrue);
    expect(currentAccountEpoch, greaterThan(epoch));
    expect(remote.renewCalls, 1);
    expect(server.probes, 0);
    expect(container.read(clinicsProvider), ['one']);
    expect(container.read(activeTabProvider), 'calendar');
    expect(server.phases, [1, 6, 8, 0]);
    expect(container.read(initialDataPendingProvider), isTrue);
    expect(find.byType(AppShellScreen), findsOneWidget);
    expect(find.byKey(const Key('gate-verify-retry')), findsNothing);
    await release(tester);
    expect(container.read(initialDataPendingProvider), isFalse);
    expect(container.read(clinicMutationAllowedProvider), isFalse);
    expect(server.phases, [1, 6, 8, 0, 12]);
    await tester.pumpWidget(const SizedBox());
    await container.read(syncEngineProvider).stopEngine();
  });

  testWidgets('retry loads a newly assigned clinic after access was initially empty',
      (tester) async {
    final remote = FakeMembershipTransport(const Membership(
      tenantId: 'parent-center', role: 'clinic', clinics: [], active: true,
      leaseDays: 7, lastRenewedAt: null, epoch: 1, isOwner: false,
    ));
    delayedOwner = remote;
    server.omitSettings = true;
    await mount(tester, explicit: true);
    await tick(tester, 600);
    expect(find.byType(AppShellScreen), findsNothing);
    expect(find.textContaining('لم يتم تعيين عيادة'), findsOneWidget);
    expect(server.phases, isEmpty);
    remote.current = delegated;
    await tester.tap(find.byKey(const Key('gate-verify-retry')));
    await tick(tester, 1200);
    expect(remote.renewCalls, 2);
    expect(container.read(clinicsProvider), ['one']);
    expect(find.byType(AppShellScreen), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await container.read(syncEngineProvider).stopEngine();
  });

  testWidgets('membership timeout clears the flight and a retry contacts the server',
      (tester) async {
    final remote = _DelayedOwner()..current = delegated;
    delayedOwner = remote;
    server.omitSettings = true;
    await mount(tester, explicit: true);
    await tester.pump(const Duration(seconds: 11));
    await tick(tester, 300);
    expect(find.byKey(const Key('gate-verify-retry')), findsOneWidget);
    expect(find.byType(AppShellScreen), findsNothing);
    expect(remote.renewCalls, 1);
    remote.pending.complete();
    await tick(tester, 200);
    expect(container.read(membershipProvider).membership, isNull);
    await tester.tap(find.byKey(const Key('gate-verify-retry')));
    await tick(tester, 1250);
    expect(remote.renewCalls, 2);
    expect(find.byType(AppShellScreen), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await container.read(syncEngineProvider).stopEngine();
  });

  testWidgets('restored clinic opens cached calendar offline without renewing sensitive grants',
      (tester) async {
    delayedOwner = FakeMembershipTransport(delegated)..offline = true;
    server.omitSettings = true;
    setMetaValue(db, kMembershipCacheKey, jsonEncode({
      ...delegated.toJson(), 'local_actor_uid':'startup-user',
    }));
    setMetaValue(db, kMembershipRenewedKey, '${DateTime.now().millisecondsSinceEpoch}');
    setMetaValue(db, cursorKey, '150');
    await mount(tester);
    await tick(tester, 1200);
    expect(find.byType(AppShellScreen), findsOneWidget);
    expect(container.read(membershipProvider).permissionLeaseExpired, isTrue);
    expect(container.read(activeTabProvider), 'calendar');
    expect(server.probes, 0);
    await tester.pumpWidget(const SizedBox());
    await container.read(syncEngineProvider).stopEngine();
  });

  testWidgets('failed clinic verification retries membership, never enters owner setup',
      (tester) async {
    final remote = FakeMembershipTransport(delegated)..offline = true;
    delayedOwner = remote;
    server.omitSettings = true;
    await mount(tester, explicit:true);
    await tick(tester, 600);
    expect(find.byType(AppShellScreen), findsNothing);
    expect(find.byKey(const Key('gate-verify-repair')), findsNothing);
    expect(server.probes,0);
    remote.offline = false;
    await tester.tap(find.byKey(const Key('gate-verify-retry')));
    await tick(tester, 1100);
    expect(find.byType(AppShellScreen),findsOneWidget);
    expect(server.probes,0);
    await tester.pumpWidget(const SizedBox());
    await container.read(syncEngineProvider).stopEngine();
  });

  testWidgets('revoked membership cannot reach the shell or fetch clinic data',
      (tester) async {
    delayedOwner = FakeMembershipTransport(delegated)..revoked=true;
    await mount(tester, explicit:true);
    await tick(tester,600);
    expect(find.byType(AppShellScreen),findsNothing);
    expect(find.textContaining('إيقاف صلاحية'), findsOneWidget);
    expect(server.phases,isEmpty);
    expect(server.probes,0);
  });
  testWidgets('verified owner with local data opens during background renewal',
      (tester) async {
    localSetup();
    final owner = delayedOwner = _DelayedOwner();
    setMetaValue(db, cursorKey, '100');
    setMetaValue(db, kMembershipCacheKey, jsonEncode({
      ...owner.current.toJson(), 'local_actor_uid': 'startup-user',
    }));
    setMetaValue(db, kMembershipRenewedKey, '${DateTime.now().millisecondsSinceEpoch}');
    final renewal = container.read(membershipProvider.notifier).renewIfDue(force: true);
    await mount(tester);
    await tick(tester, 1000);
    expect(find.byType(AppShellScreen), findsOneWidget);
    expect(server.probes, 0);
    owner.pending.complete();
    await tick(tester, 200);
    expect(await renewal, isTrue);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('cold owner login joins renewal and survives a cancelled settings query',
      (tester) async {
    twoClinics();
    final owner = delayedOwner = _DelayedOwner();
    server.cancelFirstPage = true;
    server.core = Completer<void>();
    final renewal = container.read(membershipProvider.notifier).renewIfDue(force: true);
    await mount(tester, explicit: true);
    await tick(tester, 1500);
    expect(server.phases, isEmpty, reason: 'no account reads before membership');
    expect(find.byType(AppShellScreen), findsNothing);
    owner.pending.complete();
    await tick(tester, 1200);
    expect(await renewal, isTrue);
    expect(owner.renewCalls, 1);
    expect(server.phases.take(4), [1, 1, 2, 0]);
    expect(find.byType(AppShellScreen), findsOneWidget);
    expect(container.read(initialDataPendingProvider), isTrue);
    expect(server.pulls, 0);
    await release(tester);
    expect(container.read(initialDataPendingProvider), isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'explicit local setup starts load before entrance, opens in 800ms without probe',
    (tester) async {
      localSetup();
      server.omitSettings = true;
      server.archive = Completer<void>();
      await mount(tester, explicit: true);
      await tick(tester, 100);
      expect(
        cycles,
        hasLength(1),
        reason: 'load starts before the 300ms entrance',
      );
      expect(
        server.probes,
        0,
        reason: 'complete local evidence needs no unused probe',
      );
      await tick(tester, 750);
      expect(find.byType(AppShellScreen), findsOneWidget);
      await release(tester);
      expect(cycles, hasLength(1));
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('verified access opens while clinical data is pending and prevents premature writes', (tester) async {
    twoClinics();
    setMetaValue(db,kMembershipCacheKey,jsonEncode({'tenant_id':'startup-user','is_owner':true}));
    setMetaValue(db,kMembershipRenewedKey,'${DateTime.now().millisecondsSinceEpoch}');
    server.clinical=Completer<void>();
    await mount(tester,explicit:true);
    try {
      await tick(tester,1500);
      expect(find.byType(AppShellScreen),findsOneWidget);
      expect(container.read(initialDataPendingProvider),isTrue);
      expect(()=>db.guardMemberWrite!('records',null),throwsStateError);
    } finally {
      server.clinical!.complete();
      await tick(tester,1500);
    }
    expect(container.read(initialDataPendingProvider),isFalse);
  });

  for (final explicit in [true, false]) {
    testWidgets(
      '${explicit ? 'explicit empty device' : 'restored cold session'} joins one restore cycle, waits for current core not settings',
      (tester) async {
        twoClinics();
        server.core = Completer<void>();
        server.archive = Completer<void>();
        await mount(tester, explicit: explicit);
        await tick(tester, 1200);
        expect(
          container
              .read(reposProvider)
              .settings
              .assembledConfig()['centerName'],
          'Restored',
        );
        expect(
          find.byType(AppShellScreen),
          findsNothing,
          reason: 'settings alone are not core completeness',
        );
        expect(cycles, hasLength(1));
        server.core!.complete();
        await tick(tester, 900);
        expect(
          find.byType(AppShellScreen),
          findsOneWidget,
          reason: 'current core releases welcome while archive remains pending',
        );
        expect(server.archive!.isCompleted, isFalse);
        await release(tester);
        expect(
          cycles,
          hasLength(1),
          reason:
              'release the losing future to expose any queued forced welcome cycle',
        );
        expect(server.pulls, 1);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  testWidgets(
    'restored clinics are checked against enforced entitlement before shell',
    (tester) async {
      server.archive = Completer<void>();
      await mount(tester);
      await tick(tester, 4500);
      expect(find.byType(AppShellScreen), findsNothing);
      expect(find.byKey(const Key('clinics-pick-save')), findsOneWidget);
      await release(tester);
      expect(cycles, hasLength(1));
      await tester.pumpWidget(const SizedBox());
    },
  );

  for (final trigger in ['resume', 'poke']) {
    testWidgets(
      'round1 I2 startup picker $trigger upgrade still waits for current core',
      (tester) async {
        cloudMode = true;
        server.core = Completer<void>();
        server.archive = Completer<void>();
        prepareEngine();
        engine.startEngine();
        await mount(tester);
        await tick(tester, 1200);
        expect(find.byKey(const Key('clinics-pick-save')), findsOneWidget);
        expect(find.byType(AppShellScreen), findsNothing);
        twoClinics();
        final before = license.calls;
        await recheck(tester, trigger);
        expect(license.calls, greaterThan(before));
        expect(
          find.byType(AppShellScreen),
          findsNothing,
          reason: 'upgraded entitlement cannot certify clinical/financial core',
        );
        expect(server.core!.isCompleted, isFalse);
        server.core!.complete();
        await tick(tester, 1200);
        expect(find.byType(AppShellScreen), findsOneWidget);
        expect(server.archive!.isCompleted, isFalse);
        await release(tester);
        expect(cycles, hasLength(1));
        await tester.pumpWidget(const SizedBox());
        await engine.stopEngine();
      },
    );
  }

  for (final fallback in [false, true]) {
    testWidgets(
      'round1 I3 completed ${fallback ? 'full pull' : 'core'} restore survives frozen entitlement recovery offline',
      (tester) async {
        twoClinics();
        if (fallback) resetSyncReadPositions(db);
        await mount(tester, explicit: true);
        await tick(tester, 1800);
        expect(find.byType(AppShellScreen), findsOneWidget);
        expect(server.probes, 1);
        expect(server.windows == 0, fallback);
        license.payload['status'] = 'frozen';
        await recheck(tester, 'poke');
        expect(find.byKey(const Key('activation-code')), findsOneWidget);
        expect(find.byType(AppShellScreen), findsNothing);
        container.read(onlineProvider.notifier).state = false;
        expect((await engine.syncNow(force: false)).status, 'offline');
        final before = license.calls;
        license.payload['status'] = 'active';
        await recheck(tester, 'poke');
        await tick(tester, 1500);
        expect(license.calls, greaterThan(before));
        expect(
          find.byType(AppShellScreen),
          findsOneWidget,
          reason: 'proven complete local core remains usable without sync',
        );
        expect(
          server.probes,
          1,
          reason: 'completed restoration is trusted locally',
        );
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  for (final denialAt in ['pending core', 'completed core']) {
    for (final status in ['frozen', 'banned']) {
      for (final denialFirst in [false, true]) {
        testWidgets(
          'round2 F1 picker upgrade cannot overwrite $status denial during $denialAt (denial first: $denialFirst)',
          (tester) async {
            cloudMode = true;
            server.core = Completer<void>();
            server.archive = Completer<void>();
            prepareEngine();
            engine.startEngine();
            await mount(tester);
            await tick(tester, 1200);
            expect(find.byKey(const Key('clinics-pick-save')), findsOneWidget);
            expect(find.byType(AppShellScreen), findsNothing);

            final upgrade = Completer<Map<String, Object?>>();
            final denial = Completer<Map<String, Object?>>();
            addTearDown(() async {
              for (final check in [upgrade, denial]) {
                if (!check.isCompleted) check.complete(license.payload);
              }
              await tick(tester, 100);
            });
            final before = license.calls;
            license.pending = upgrade;
            await recheck(tester, 'resume');
            license.pending = denial;
            await recheck(tester, 'poke');
            expect(license.calls, before + 2);
            expect(upgrade.isCompleted, isFalse);
            expect(denial.isCompleted, isFalse);
            expect(find.byKey(const Key('clinics-pick-save')), findsOneWidget);

            final beforeReply = cachedLicense();
            void approve() => upgrade.complete({
              ...license.payload,
              'features': {'max_clinics': 2},
            });
            void deny() => denial.complete({
              ...license.payload,
              'status': status,
              'features': {'max_clinics': 2},
            });
            if (denialFirst) {
              deny();
            } else {
              approve();
            }
            await tick(tester, 350);
            expect(server.core!.isCompleted, isFalse);
            if (denialAt == 'completed core') {
              server.core!.complete();
              await tick(tester, 100);
            }
            // Only the most recently started check may change the plan, even
            // while a later request is still pending and core is already ready.
            expect(find.byKey(const Key('gate-welcome-name')), findsNothing);
            expect(find.byKey(const Key('boot-spinner-percent')), findsNothing);
            expect(find.byType(AppShellScreen), findsNothing);
            final afterReply = cachedLicense();
            if (denialFirst) {
              expect(find.byKey(const Key('activation-code')), findsOneWidget);
              approve();
            } else {
              expect(afterReply, beforeReply);
              expect(clinicAccessOf(db).needsPick, isTrue);
              expect(
                find.byKey(const Key('clinics-pick-save')),
                findsOneWidget,
              );
              deny();
            }
            await tick(tester, 50);
            expect(find.byKey(const Key('activation-code')), findsOneWidget);
            expect(find.byType(AppShellScreen), findsNothing);

            // The sync completion below can launch another legitimate
            // verification. Check the original response timestamp before it.
            if (denialFirst) expect(cachedLicense(), afterReply);

            // نحرر النواة والأرشيف وكل فحص قبل الحكم؛ لا يخفي الإغلاق استمراراً قديماً.
            await release(tester);
            expect(
              container.read(licenseServiceProvider).evaluateCached().result,
              status == 'banned'
                  ? LicenseGateResult.banned
                  : LicenseGateResult.frozen,
            );
            expect(server.phases, contains(6));
            expect(cycles, hasLength(1));
            expect(
              find.byType(AppShellScreen),
              findsNothing,
              reason: 'the latest denial must survive all pending startup work',
            );
            expect(find.byKey(const Key('activation-code')), findsOneWidget);
            await tester.pumpWidget(const SizedBox());
            await engine.stopEngine();
          },
        );
      }
    }
  }

  testWidgets(
    'round1 I2 startup picker retains completed core while archive is pending',
    (tester) async {
      cloudMode = true;
      server.core = Completer<void>();
      server.archive = Completer<void>();
      prepareEngine();
      engine.startEngine();
      await mount(tester);
      await tick(tester, 1200);
      expect(find.byKey(const Key('clinics-pick-save')), findsOneWidget);
      server.core!.complete();
      await tick(tester, 500);
      expect(server.phases, contains(6));
      expect(find.byType(AppShellScreen), findsNothing);
      twoClinics();
      await recheck(tester, 'poke');
      await tick(tester, 900);
      expect(find.byType(AppShellScreen), findsOneWidget);
      expect(server.archive!.isCompleted, isFalse);
      await release(tester);
      expect(cycles, hasLength(1));
      await tester.pumpWidget(const SizedBox());
      await engine.stopEngine();
    },
  );

  testWidgets(
    'round1 I2 in-session picker returns immediately to proven local shell offline',
    (tester) async {
      localSetup();
      container.read(reposProvider).settings.set('app.config', {
        'centerName': 'Local center',
        'clinics': ['one', 'two'],
      });
      twoClinics();
      server.omitSettings = true;
      await container.read(licenseServiceProvider).evaluate();
      await mount(tester);
      await tick(tester, 200);
      expect(find.byType(AppShellScreen), findsOneWidget);
      license.payload['features'] = {'max_clinics': 1};
      await recheck(tester, 'poke');
      expect(find.byKey(const Key('clinics-pick-save')), findsOneWidget);
      container.read(onlineProvider.notifier).state = false;
      twoClinics();
      await recheck(tester, 'poke');
      expect(find.byType(AppShellScreen), findsOneWidget);
      expect(server.probes, 0);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'round1 I3 repair invalidates promoted evidence even with complete retained settings',
    (tester) async {
      twoClinics();
      await mount(tester, explicit: true);
      await tick(tester, 1800);
      expect(find.byType(AppShellScreen), findsOneWidget);
      container
          .read(reposProvider)
          .settings
          .set('app.config', <String, Object?>{});
      license.payload['status'] = 'frozen';
      await recheck(tester, 'poke');
      expect(find.byKey(const Key('activation-code')), findsOneWidget);
      server.omitSettings = true;
      license.payload['status'] = 'active';
      await recheck(tester, 'poke');
      await tick(tester, 91500);
      expect(find.byKey(const Key('gate-verify-repair')), findsOneWidget);
      localSetup();
      server.omitSettings = false;
      server.pull = Completer<void>();
      await tester.tap(find.byKey(const Key('gate-verify-repair')));
      await tick(tester, 1200);
      expect(
        find.byType(AppShellScreen),
        findsNothing,
        reason:
            'repair requires fresh core/full-pull evidence, not retained settings',
      );
      server.pull!.complete();
      await tick(tester, 1500);
      expect(find.byType(AppShellScreen), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('a transient owner probe failure recovers without the repair screen',
      (tester) async {
    twoClinics();
    server.probeInterrupted = true;
    await mount(tester, explicit: true);
    await tick(tester, 2000);
    expect(server.probes, 2);
    expect(find.byKey(const Key('gate-verify-retry')), findsNothing);
    expect(find.byType(AppShellScreen), findsOneWidget);
    expect(cycles, hasLength(1));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('failed probe remains unknown and never setup', (tester) async {
    server.probeFails = true;
    await mount(tester);
    await tick(tester, 1000);
    expect(find.byKey(const Key('gate-verify-repair')), findsOneWidget);
    expect(find.byType(AppShellScreen), findsNothing);
    expect(find.text('اسم المركز أو الطبيب'), findsNothing);
    expect(cycles, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'restore timeout with missing settings stays unknown, never setup',
    (tester) async {
      server.omitSettings = true;
      await mount(tester);
      await tick(tester, 91500);
      expect(
        find.textContaining('تعذّر تحميل إعدادات الحساب.'),
        findsOneWidget,
      );
      expect(find.byType(AppShellScreen), findsNothing);
      expect(cycles, hasLength(1));
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'successful normal pull fallback opens without a bootstrap event',
    (tester) async {
      twoClinics();
      resetSyncReadPositions(db);
      server.pull = Completer<void>();
      await mount(tester);
      await tick(tester, 1000);
      expect(find.byType(AppShellScreen), findsNothing);
      server.pull!.complete();
      await tick(tester, 1200);
      expect(find.byType(AppShellScreen), findsOneWidget);
      expect(server.windows, 0);
      await release(tester);
      expect(cycles, hasLength(1));
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'previous lifetime coreReady is not readiness for repaired empty device',
    (tester) async {
      twoClinics();
      prepareEngine();
      unawaited(engine.syncNow());
      await tick(tester, 500);
      var previousCore = false;
      unawaited(engine.coreReady.then((_) => previousCore = true));
      await tester.pump();
      expect(previousCore, isTrue);
      container
          .read(reposProvider)
          .settings
          .set('app.config', <String, Object?>{});
      resetSyncReadPositions(db);
      cycles.clear();
      server.pull = Completer<void>();
      await mount(tester);
      await tick(tester, 1000);
      // قد تصل الإعدادات من إسقاط محلي مستقل بينما السحب ما زال معلقاً.
      container.read(reposProvider).settings.set('app.config', {
        'centerName': 'Restored',
        'clinics': ['one', 'two'],
      });
      await tick(tester, 4000);
      expect(
        find.byType(AppShellScreen),
        findsNothing,
        reason: 'sticky engine.coreReady is from the previous bootstrap',
      );
      await release(tester);
      expect(find.byType(AppShellScreen), findsOneWidget);
      expect(getMetaValue(db, cursorKey), '10000');
      expect(cycles, hasLength(1));
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'warm valid enforced cache opens offline then resume shares background work',
    (tester) async {
      cloudMode = true;
      localSetup();
      await container.read(licenseServiceProvider).evaluate();
      server.archive = Completer<void>();
      server.version = Completer<Map<String, Object?>>();
      license.pending = Completer<Map<String, Object?>>();
      container.read(onlineProvider.notifier).state = false;
      await mount(tester);
      await tick(tester, 100);
      expect(find.byType(AppShellScreen), findsOneWidget);
      expect(cycles, isEmpty);
      container.read(onlineProvider.notifier).state = true;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tick(tester, 600);
      server.version!.complete({});
      license.pending!.complete(license.payload);
      await release(tester);
      expect(cycles, hasLength(1));
      expect(server.probes, 0);
      await tester.pumpWidget(const SizedBox());
      await engine.stopEngine();
    },
  );

  testWidgets(
    'cached shell checks version before license side effects, late block closes shell',
    (tester) async {
      localSetup();
      await container.read(licenseServiceProvider).evaluate();
      license.calls = 0;
      server.version = Completer<Map<String, Object?>>();
      await mount(tester);
      await tick(tester, 100);
      expect(find.byType(AppShellScreen), findsOneWidget);
      expect(
        license.calls,
        0,
        reason: 'version and license side effects must remain sequential',
      );
      server.version!.complete({'min_version': '99.0.0'});
      await tick(tester, 1000);
      expect(find.byType(AppShellScreen), findsNothing);
      expect(find.byKey(const Key('must-update-card')), findsOneWidget);
      expect(license.calls, 0);
      await tester.pumpWidget(const SizedBox());
    },
  );

  for (final trigger in ['resume', 'poke', 'tick']) {
    for (final result in ['allow', 'block', 'timeout']) {
      testWidgets(
        'round1 I1 cached $trigger joins pending version before license $result',
        (tester) async {
          localSetup();
          server.omitSettings = true;
          await container.read(licenseServiceProvider).evaluate();
          license.calls = 0;
          final cached = cachedLicense();
          expect(cached, isNotNull);
          server.version = Completer<Map<String, Object?>>();
          await mount(tester);
          await tick(tester, 100);
          expect(find.byType(AppShellScreen), findsOneWidget);
          // إشعارات الصدفة تقرأ النسخة أيضاً؛ النبضة لا تضيف قرار بوابة آخر.
          final versionCallsBeforeTrigger = server.versionCalls;
          await recheck(tester, trigger);
          expect(
            license.calls,
            0,
            reason: '$trigger cannot bypass the unresolved version decision',
          );
          expect(cachedLicense(), cached);
          expect(
            server.versionCalls,
            versionCallsBeforeTrigger,
            reason: 'all gate triggers join the pending decision',
          );
          if (result == 'timeout') {
            server.version!.completeError(
              TimeoutException('synthetic RPC timeout'),
            );
          } else {
            server.version!.complete(
              result == 'block' ? {'min_version': '99.0.0'} : {},
            );
          }
          await tick(tester, 1000);
          if (result == 'block') {
            expect(find.byKey(const Key('must-update-card')), findsOneWidget);
            expect(find.byType(AppShellScreen), findsNothing);
            expect(license.calls, 0);
          } else {
            expect(find.byType(AppShellScreen), findsOneWidget);
            expect(license.calls, greaterThan(0));
          }
          await release(tester);
          await tester.pumpWidget(const SizedBox());
        },
      );
    }
  }

  for (final obsolete in ['uid', 'epoch', 'engine', 'unmount']) {
    testWidgets(
      'round1 I1 obsolete $obsolete version cannot start live license effects',
      (tester) async {
        localSetup();
        server.omitSettings = true;
        await container.read(licenseServiceProvider).evaluate();
        license.calls = 0;
        server.version = Completer<Map<String, Object?>>();
        await mount(tester);
        await recheck(tester, 'poke');
        switch (obsolete) {
          case 'uid':
            (container.read(authProvider.notifier) as _Auth).selectOther();
          case 'epoch':
            bumpAccountEpoch();
          case 'engine':
            container.invalidate(syncEngineProvider);
          case 'unmount':
            await tester.pumpWidget(const SizedBox());
        }
        server.version!.completeError(
          TimeoutException('obsolete transport timeout'),
        );
        await tick(tester, 1000);
        expect(
          license.calls,
          0,
          reason: 'obsolete version resolution grants no live effects',
        );
        expect(find.byKey(const Key('must-update-card')), findsNothing);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  for (final invalid in ['device', 'clock', 'grace', 'expired']) {
    testWidgets(
      'enforced cached $invalid respects security while network pending',
      (tester) async {
        localSetup();
        if (invalid == 'device') license.payload['device_block'] = true;
        if (invalid == 'expired') license.payload['status'] = 'expired';
        await container.read(licenseServiceProvider).evaluate();
        if (invalid == 'clock' || invalid == 'grace') {
          final ms = DateTime.now()
              .add(Duration(days: invalid == 'clock' ? 3 : -3))
              .millisecondsSinceEpoch;
          db.execute(
            "INSERT OR REPLACE INTO metadata(key,value,updated_at) VALUES (?,?,datetime('now'))",
            [
              invalid == 'clock'
                  ? 'license.last_server_ms'
                  : 'license.cache_at',
              '$ms',
            ],
          );
        }
        license.pending = Completer<Map<String, Object?>>();
        await mount(tester);
        await tick(tester, 150);
        if (invalid == 'expired') {
          expect(find.byType(AppShellScreen), findsOneWidget);
          expect(
            subscriptionReadOnly(db),
            isTrue,
            reason:
                'expired entry is read/export only, not an entitlement bypass',
          );
        } else {
          expect(find.byType(AppShellScreen), findsNothing);
        }
        license.pending!.complete(license.payload);
        await tick(tester, 200);
        if (invalid == 'device' || invalid == 'clock') {
          expect(find.byType(AppShellScreen), findsNothing);
        }
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  testWidgets('late enforced revocation logs out an already cached shell', (
    tester,
  ) async {
    localSetup();
    license.payload['session_epoch'] = 1;
    await container.read(licenseServiceProvider).evaluate();
    license.pending = Completer<Map<String, Object?>>();
    await mount(tester);
    await tick(tester, 100);
    expect(find.byType(AppShellScreen), findsOneWidget);
    license.pending!.complete({...license.payload, 'session_epoch': 2});
    await tick(tester, 150);
    expect(container.read(authProvider), isA<SignedOut>());
    expect((container.read(authProvider.notifier) as _Auth).logouts, 1);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'empty probe overlaps security, but neither setup nor shell bypasses pending checks',
    (tester) async {
      license.pending = Completer<Map<String, Object?>>();
      server.configured = false;
      await mount(tester, explicit: true);
      await tick(tester, 100);
      expect(server.probes, 1);
      expect(license.calls, 1);
      expect(find.byType(AppShellScreen), findsNothing);
      expect(find.byKey(const Key('setup-center')), findsNothing);
      license.pending!.complete(license.payload);
      await tick(tester, 100);
      expect(find.byType(AppShellScreen), findsNothing);
      expect(cycles, isEmpty);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('malformed probe is unknown, never new setup', (tester) async {
    server.probePayload = {};
    await mount(tester);
    await tick(tester, 200);
    expect(find.byKey(const Key('gate-verify-repair')), findsOneWidget);
    expect(find.byType(AppShellScreen), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'cloud without probe and missing settings is unknown after fallback',
    (tester) async {
      cloudMode = true;
      noProbe = true;
      await mount(tester);
      await tick(tester, 500);
      expect(find.byKey(const Key('gate-verify-repair')), findsOneWidget);
      expect(find.byType(AppShellScreen), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'cycle count releases losing archive future before asserting no queued welcome cycle',
    (tester) async {
      cloudMode = true;
      twoClinics();
      server.archive = Completer<void>();
      server.core = Completer<void>();
      prepareEngine();
      engine.startEngine();
      await mount(tester, explicit: true);
      await tick(tester, 100);
      var observedCore = false;
      engine.statusListeners.add((s) {
        if (s.boot?.coreReady == true) observedCore = true;
      });
      server.core!.complete();
      await tick(tester, 4500);
      expect(find.byType(AppShellScreen), findsOneWidget);
      expect(
        server.phases,
        contains(6),
        reason:
            'readiness listener must not abort bootstrap while removing itself',
      );
      expect(
        observedCore,
        isTrue,
        reason:
            'removing the gate listener must not skip later engine observers',
      );
      expect(server.archive!.isCompleted, isFalse);
      await release(tester);
      expect(cycles, hasLength(1));
      expect(server.pulls, 1);
      await tester.pumpWidget(const SizedBox());
      await engine.stopEngine();
    },
  );

  testWidgets(
    'retry cannot promote settings from an incomplete restore to local readiness',
    (tester) async {
      twoClinics();
      server.core = Completer<void>();
      server.archive = Completer<void>();
      await mount(tester, explicit: true);
      await tick(tester, 91500);
      expect(find.byKey(const Key('gate-verify-retry')), findsOneWidget);
      expect(
        container.read(reposProvider).settings.assembledConfig()['centerName'],
        'Restored',
      );
      await tester.tap(find.byKey(const Key('gate-verify-retry')));
      await tick(tester, 1200);
      expect(
        find.byType(AppShellScreen),
        findsNothing,
        reason: 'retry still needs current core, not restored settings alone',
      );
      await release(tester);
      expect(find.byType(AppShellScreen), findsOneWidget);
      expect(cycles, hasLength(1));
      await tester.pumpWidget(const SizedBox());
    },
  );

  for (final obsolete in ['uid', 'epoch', 'engine', 'unmount']) {
    testWidgets(
      '$obsolete change rejects delayed readiness and removes startup listener',
      (tester) async {
        twoClinics();
        server.core = Completer<void>();
        server.archive = Completer<void>();
        prepareEngine();
        final original = engine;
        final listeners = original.statusListeners.length;
        await mount(tester, explicit: true);
        await tick(tester, 1200);
        expect(original.statusListeners.length, listeners + 1);
        switch (obsolete) {
          case 'uid':
            (container.read(authProvider.notifier) as _Auth).selectOther();
          case 'epoch':
            bumpAccountEpoch();
          case 'engine':
            container.invalidate(syncEngineProvider);
            expect(container.read(syncEngineProvider), isNot(same(original)));
          case 'unmount':
            await tester.pumpWidget(const SizedBox());
        }
        await release(tester);
        expect(find.byType(AppShellScreen), findsNothing);
        expect(original.statusListeners.length, lessThanOrEqualTo(listeners));
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  testWidgets(
    'failed normal pull cannot use independently arrived settings as core readiness',
    (tester) async {
      twoClinics();
      resetSyncReadPositions(db);
      server.pull = Completer<void>();
      server.pullFails = true;
      await mount(tester, explicit: true);
      await tick(tester, 100);
      var failed = false;
      engine.statusListeners.add((s) {
        if (s.phase == 'error') failed = true;
      });
      localSetup();
      await tick(tester, 500);
      server.pull!.complete();
      await tick(tester, 1000);
      expect(find.byType(AppShellScreen), findsNothing);
      expect(find.byKey(const Key('gate-verify-retry')), findsOneWidget);
      expect(failed, isTrue);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'strict entry probes while version is pending, license starts only after version',
    (tester) async {
      server.configured = false;
      server.version = Completer<Map<String, Object?>>();
      license.pending = Completer<Map<String, Object?>>();
      await mount(tester, explicit: true);
      await tick(tester, 100);
      expect(server.probes, 1);
      expect(license.calls, 0);
      expect(find.byType(TextField), findsNothing);
      server.version!.complete({});
      await tick(tester, 100);
      expect(license.calls, 1);
      expect(find.byType(TextField), findsNothing);
      license.pending!.complete(license.payload);
      await tick(tester, 100);
      expect(
        find.byType(TextField),
        findsWidgets,
        reason:
            'only an explicit new-account response after security opens setup',
      );
      expect(cycles, isEmpty);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'successful budget-yielded pull with resume marker is not full fallback readiness',
    (tester) async {
      twoClinics();
      resetSyncReadPositions(db);
      server.partialPull = true;
      prepareEngine();
      // نوقف التصريف بعد دورة جزئية ناجحة كي نقيس قرار البوابة لا الدورة التالية.
      engine.onCycleComplete = () async {
        unawaited(engine.stopEngine());
      };
      await mount(tester, explicit: true);
      await tick(tester, 1500);
      expect(server.pulls, 8);
      expect(getMetaValue(db, pullResumeKey), isNotEmpty);
      expect(
        container.read(reposProvider).settings.assembledConfig()['centerName'],
        'Restored',
      );
      expect(find.byType(AppShellScreen), findsNothing);
      expect(find.byKey(const Key('gate-verify-retry')), findsOneWidget);
      expect(cycles, hasLength(1));
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'strict local evidence skips probe without stamping setup before security',
    (tester) async {
      localSetup();
      server.omitSettings = true;
      server.version = Completer<Map<String, Object?>>();
      await mount(tester, explicit: true);
      await tick(tester, 100);
      expect(server.probes, 0);
      expect(license.calls, 0);
      expect(isSetupFlagSet(db, 'startup-user'), isFalse);
      server.version!.complete({});
      await tick(tester, 900);
      expect(find.byType(AppShellScreen), findsOneWidget);
      expect(isSetupFlagSet(db, 'startup-user'), isTrue);
      await tester.pumpWidget(const SizedBox());
    },
  );

  for (final path in [
    'explicit-local',
    'restored-cold-empty',
    'explicit-empty',
    'warm-cache-resume',
  ]) {
    testWidgets(
      'deterministic timeline $path separates settings core shell and unlock',
      (tester) async {
        twoClinics();
        final local = path == 'explicit-local' || path == 'warm-cache-resume';
        final warm = path == 'warm-cache-resume';
        if (local) localSetup();
        if (warm) {
          cloudMode = true;
          await container.read(licenseServiceProvider).evaluate();
          storeLockVerifier(db, 'secret12');
          setLockOnStart(db, true);
        }
        server.core = Completer<void>();
        server.archive = Completer<void>();
        prepareEngine();
        final started = tester.binding.clock.now();
        int elapsed() =>
            tester.binding.clock.now().difference(started).inMilliseconds;
        int? settingsMs, coreMs, shellMs, unlockedMs;
        engine.statusListeners.add((s) {
          if (s.boot?.coreReady == true) coreMs ??= elapsed();
        });
        void sample() {
          if (container
                  .read(reposProvider)
                  .settings
                  .assembledConfig()['centerName'] !=
              null) {
            settingsMs ??= elapsed();
          }
          if (find.byType(AppShellScreen).evaluate().isNotEmpty) {
            shellMs ??= elapsed();
            if (!container.read(lockedProvider)) unlockedMs ??= elapsed();
          }
        }

        await mount(tester, explicit: path.startsWith('explicit'));
        sample();
        for (var ms = 50; ms <= 4500; ms += 50) {
          if (warm && ms == 100) {
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.resumed,
            );
          }
          if (warm && ms == 500) {
            expect(find.byKey(const Key('idle-lock-title')), findsOneWidget);
            await tester.enterText(
              find.byKey(const Key('idle-lock-field')),
              'secret12',
            );
            await tester.tap(find.byKey(const Key('idle-lock-unlock')));
          }
          if (ms == 1200) server.core!.complete();
          if (ms == 2500) {
            expect(
              shellMs,
              isNotNull,
              reason: 'shell must open before archive release',
            );
            server.archive!.complete();
          }
          await tester.pump(const Duration(milliseconds: 50));
          sample();
        }
        expect(settingsMs, isNotNull);
        expect(coreMs, isNotNull);
        expect(shellMs, isNotNull);
        expect(unlockedMs, isNotNull);
        expect(cycles, hasLength(1));
        expect(server.pulls, 1);
        measurements.add({
          'path': path,
          'settingsMs': settingsMs,
          'currentCoreMs': coreMs,
          'shellMs': shellMs,
          'unlockedMs': unlockedMs,
          'archiveReleaseMs': 2450,
          'cyclesAfterAllReleases': cycles.length,
          'bootstrapRpcs': server.windows,
          'pullRpcs': server.pulls,
          'probeRpcs': server.probes,
        });
        await tester.pumpWidget(const SizedBox());
        await engine.stopEngine();
      },
    );
  }
}
