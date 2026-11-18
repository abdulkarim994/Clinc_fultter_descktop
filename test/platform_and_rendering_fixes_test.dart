import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/auth/auth_contracts.dart';
import 'package:dental_clinic_flutter/core/device/hardware_id.dart';
import 'package:dental_clinic_flutter/core/theme/phone_glass_theme.dart';
import 'package:dental_clinic_flutter/data/cloud/cloud_config.dart';
import 'package:dental_clinic_flutter/data/cloud/r2_client.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/features/auth/idle_lock.dart';
import 'package:dental_clinic_flutter/features/auth/lock_prefs.dart';
import 'package:dental_clinic_flutter/features/desktop/widgets/desktop_table.dart';
import 'package:dental_clinic_flutter/features/finance/finance_screen.dart'
    show PulseCountBadge, PulseCountBadgeState;
import 'package:dental_clinic_flutter/main.dart' show configureImageCacheLimits;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

class _FakeR2HttpClient extends http.BaseClient {
  _FakeR2HttpClient(this.items);

  final List<Map<String, String>> items;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request.url.path.startsWith('/list/')) {
      final body = utf8.encode(jsonEncode({'items': items}));
      return http.StreamedResponse(Stream.value(body), 200);
    }
    return http.StreamedResponse(const Stream.empty(), 404);
  }
}

class _FakeSignedInAuth extends AuthController {
  @override
  AuthState build() =>
      const SignedIn(AuthUser(uid: 'u1', email: 'u1@example.com'));
}

void main() {
  group('1. Android 7.0, R8 shrinking, ProGuard & Low-RAM ImageCache', () {
    test('build.gradle.kts enables minSdk 24, R8 minify & resource shrinking',
        () {
      final gradle = File('android/app/build.gradle.kts').readAsStringSync();
      expect(gradle, contains('minSdk = maxOf(flutter.minSdkVersion, 24)'));
      expect(gradle, contains('isMinifyEnabled = true'));
      expect(gradle, contains('isShrinkResources = true'));
      expect(gradle, contains('"proguard-rules.pro"'));
      expect(gradle.contains(RegExp(r'splits\s*\{')), isFalse);
    });

    test('proguard-rules.pro preserves SQLCipher, Flutter & native plugins', () {
      final file = File('android/app/proguard-rules.pro');
      expect(file.existsSync(), isTrue);
      final rules = file.readAsStringSync();
      expect(rules, contains('net.sqlcipher.**'));
      expect(rules, contains('io.flutter.**'));
      expect(rules, contains('io.flutter.plugins.camera.**'));
      expect(rules, contains('com.lib.flutter_blue_plus.**'));
      expect(rules, contains('dev.steenbakker.mobile_scanner.**'));
      expect(rules, contains('io.flutter.plugins.localauth.**'));
      expect(rules, contains('com.it_nomads.fluttersecurestorage.**'));
      expect(rules, contains('com.google.crypto.tink.**'));
    });

    testWidgets('configureImageCacheLimits sets bounded low-RAM limits',
        (tester) async {
      final cache = PaintingBinding.instance.imageCache;
      final prevMaxSize = cache.maximumSize;
      final prevMaxBytes = cache.maximumSizeBytes;
      addTearDown(() {
        cache.maximumSize = prevMaxSize;
        cache.maximumSizeBytes = prevMaxBytes;
      });

      configureImageCacheLimits();
      expect(cache.maximumSize, Platform.isAndroid ? 80 : 160);
      expect(
        cache.maximumSizeBytes,
        Platform.isAndroid ? (32 << 20) : (64 << 20),
      );
    });
  });

  group('2. R2 safeSegment Arabic filename matching & sync lifecycle/cap', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('p5_r2_'));
    tearDown(() => tmp.deleteSync(recursive: true));

    test('normalizeR2FileSegment matches R2 worker safeSegment rules', () {
      expect(normalizeR2FileSegment('أشعة_١.jpg'), '______.jpg');
      expect(normalizeR2FileSegment('  xray 01.png  '), 'xray_01.png');
      expect(normalizeR2FileSegment(''), 'xray.jpg');
      expect(normalizeR2FileSegment('   '), 'xray.jpg');
    });

    test('xrayPipelineProvider.findUploaded matches Arabic filenames via R2',
        () async {
      final r2 = R2Client(
        workerUrl: 'https://r2.test',
        accessToken: () async => 'tok',
        httpClient: _FakeR2HttpClient([
          {
            'key': 'u1/pref/1700000000000_xray_______.jpg',
            'name': 'xray_______.jpg',
          },
        ]),
      );
      final c = ProviderContainer(
        overrides: [
          dbDirProvider.overrideWithValue(tmp.path),
          r2ClientProvider.overrideWithValue(r2),
        ],
      );
      addTearDown(c.dispose);

      final pipeline = c.read(xrayPipelineProvider);
      expect(pipeline, isNotNull);
      expect(pipeline!.findUploaded, isNotNull);

      final matched = await pipeline.findUploaded!('أحمد علي', 'xray_أشعة_١.jpg');
      expect(matched, 'u1/pref/1700000000000_xray_______.jpg');

      final missing = await pipeline.findUploaded!('أحمد علي', 'other.jpg');
      expect(missing, isNull);
    });

    test('syncEngineProvider.debugIdleCapMs honors configured syncMin', () {
      final c = ProviderContainer(
        overrides: [dbDirProvider.overrideWithValue(tmp.path)],
      );
      addTearDown(c.dispose);

      final repos = c.read(reposProvider);
      final engine = c.read(syncEngineProvider);

      // Default 30 minutes (not clamped to 60s).
      expect(engine.debugIdleCapMs, 30 * 60 * 1000);

      // Custom 15 minutes honored directly.
      repos.settings.set('app.config', {'syncMin': 15});
      expect(engine.debugIdleCapMs, 15 * 60 * 1000);

      // Below minimum floor (5 minutes) clamps to 5 minutes.
      repos.settings.set('app.config', {'syncMin': 2});
      expect(engine.debugIdleCapMs, 5 * 60 * 1000);
    });

    testWidgets('xrayUploadQueueProvider pauses on paused and resumes on resumed',
        (tester) async {
      final r2 = R2Client(
        workerUrl: 'https://r2.test',
        accessToken: () async => 'tok',
        httpClient: _FakeR2HttpClient(const []),
      );
      final c = ProviderContainer(
        overrides: [
          dbDirProvider.overrideWithValue(tmp.path),
          cloudConfigProvider.overrideWithValue(
            const CloudConfig(
              supabaseUrl: 'https://sb.test',
              anonKey: 'anon',
              r2WorkerUrl: 'https://r2.test',
            ),
          ),
          r2ClientProvider.overrideWithValue(r2),
          authProvider.overrideWith(_FakeSignedInAuth.new),
        ],
      );
      addTearDown(c.dispose);

      final q = c.read(xrayUploadQueueProvider);
      expect(q, isNotNull);
      q!.start();
      addTearDown(() {
        q.stop();
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      });
      expect(q.running, isTrue);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      expect(q.running, isFalse);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      expect(q.running, isTrue);
      q.stop();
      await tester.pump();
    });
  });

  group('3. HardwareId Windows x64/x86 FFI', () {
    test('HardwareId.resolve() reads valid GUID via FFI on Windows', () async {
      if (!Platform.isWindows) return;
      final guid = HardwareId.readMachineGuidFfiForTest();
      expect(guid, isNotNull);
      expect(
        guid,
        matches(RegExp(r'^[0-9a-fA-F-]{8,}$')),
      );
      await HardwareId.resolve();
      expect(HardwareId.resolved, isTrue);
      expect(HardwareId.raw, isNotNull);
    });
  });

  group('4. IdleLockScope lifecycle pause, Isolate verifyLockAsync & busy guard',
      () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('p5_lock_'));
    tearDown(() => tmp.deleteSync(recursive: true));

    test('verifyLockAsync works for both :memory: fallback and file-backed DB',
        () async {
      final memDb = LocalDb.open(':memory:');
      addTearDown(memDb.close);
      storeLockPin(memDb, '2468');
      expect(await verifyLockAsync(memDb, '2468'), isTrue);
      expect(await verifyLockAsync(memDb, '9999'), isFalse);

      final fileDb = LocalDb.open(p.join(tmp.path, 'lock_iso.db'));
      addTearDown(fileDb.close);
      storeLockVerifier(fileDb, 'secret-pass');
      expect(await verifyLockAsync(fileDb, 'secret-pass'), isTrue);
      expect(await verifyLockAsync(fileDb, 'wrong-pass'), isFalse);
    });

    testWidgets(
        'IdleLockScope pauses periodic timer when paused and locks on resume',
        (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            dbDirProvider.overrideWithValue(tmp.path),
            idleTimeoutProvider.overrideWithValue(
              const Duration(milliseconds: 25),
            ),
          ],
          child: const MaterialApp(
            home: IdleLockScope(
              child: Scaffold(body: Text('home-body')),
            ),
          ),
        ),
      );
      final container = ProviderScope.containerOf(
        tester.element(find.text('home-body')),
      );
      final db = container.read(localDbProvider);
      storeLockPin(db, '2468');
      setLockOnStart(db, true);

      expect(container.read(lockedProvider), isFalse);
      addTearDown(
        () => tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        ),
      );

      // Pause app: periodic 30s ticker is cancelled.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 40)),
      );
      await tester.pump(const Duration(seconds: 35));
      expect(
        container.read(lockedProvider),
        isFalse,
        reason: 'Timer is paused while app is backgrounded',
      );

      // Resume app: wall-clock elapsed >= timeout triggers immediate lock.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(container.read(lockedProvider), isTrue);
      expect(find.byKey(const Key('idle-lock-title')), findsOneWidget);
    });

    testWidgets('Lock overlay _busy guard prevents double-tap race on unlock',
        (tester) async {
      final completer = Completer<bool>();
      var calls = 0;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            dbDirProvider.overrideWithValue(tmp.path),
            lockVerifyProvider.overrideWithValue((db, pwd) {
              calls++;
              return completer.future;
            }),
          ],
          child: const MaterialApp(
            home: IdleLockScope(
              child: Scaffold(body: Text('unlocked-content')),
            ),
          ),
        ),
      );

      final container = ProviderScope.containerOf(
        tester.element(find.text('unlocked-content')),
      );
      final db = container.read(localDbProvider);
      storeLockPin(db, '2468');
      container.read(lockedProvider.notifier).state = true;
      await tester.pump();

      expect(find.byKey(const Key('idle-lock-title')), findsOneWidget);
      await tester.enterText(find.byKey(const Key('idle-lock-field')), '2468');
      await tester.tap(find.byKey(const Key('idle-lock-unlock')));
      await tester.pump();

      // While async verification is in flight, button is disabled and re-submit
      // cannot start a second verification.
      final btn = tester.widget<FilledButton>(
        find.byKey(const Key('idle-lock-unlock')),
      );
      expect(btn.onPressed, isNull);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(calls, 1);

      completer.complete(true);
      await tester.pump();
      expect(container.read(lockedProvider), isFalse);
      expect(find.byKey(const Key('idle-lock-title')), findsNothing);
    });
  });

  group('5. Rendering & Desktop Polish', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('p5_ui_'));
    tearDown(() => tmp.deleteSync(recursive: true));

    testWidgets(
        'PulseCountBadge uses RepaintBoundary and pauses for disableAnimations, TickerMode, and lifecycle',
        (tester) async {
      Future<void> pumpBadge({
        bool disableAnimations = false,
        bool tickerEnabled = true,
        bool enableInTest = true,
      }) async {
        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(disableAnimations: disableAnimations),
              child: TickerMode(
                enabled: tickerEnabled,
                child: Scaffold(
                  body: Center(
                    child: PulseCountBadge(
                      count: 4,
                      enablePulseInTest: enableInTest,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      }

      await pumpBadge();
      addTearDown(
        () => tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        ),
      );
      final state = tester.state<PulseCountBadgeState>(
        find.byType(PulseCountBadge),
      );
      expect(
        find.descendant(
          of: find.byType(PulseCountBadge),
          matching: find.byType(RepaintBoundary),
        ),
        findsOneWidget,
      );
      expect(state.debugAnimating, isTrue);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(state.debugAnimating, isFalse);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(state.debugAnimating, isTrue);

      await pumpBadge(tickerEnabled: false);
      expect(state.debugAnimating, isFalse);

      await pumpBadge(disableAnimations: true);
      expect(state.debugAnimating, isFalse);
      await tester.pumpAndSettle();

      // Default test mode (enableInTest: false) settles cleanly too.
      await pumpBadge(enableInTest: false);
      await tester.pumpAndSettle();
    });

    testWidgets('GlassPanel wraps BackdropFilter inside RepaintBoundary',
        (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: GlassPanel(child: Text('glass-child')),
          ),
        ),
      );
      expect(
        find.ancestor(
          of: find.byType(BackdropFilter),
          matching: find.byType(RepaintBoundary),
        ),
        findsWidgets,
      );
    });

    testWidgets('DesktopDataTable renders, filters, and memoizes filtered rows',
        (tester) async {
      final ctl = DeskTableController<Map<String, Object?>>();
      addTearDown(ctl.dispose);
      final rows = <Map<String, Object?>>[
        {'id': '1', 'name': 'أحمد'},
        {'id': '2', 'name': 'سالم'},
        {'id': '3', 'name': 'منى'},
      ];

      Widget buildTable(List<Map<String, Object?>> data) => ProviderScope(
            overrides: [dbDirProvider.overrideWithValue(tmp.path)],
            child: MaterialApp(
              locale: const Locale('ar'),
              home: Scaffold(
                body: SizedBox(
                  width: 900,
                  height: 500,
                  child: DesktopDataTable<Map<String, Object?>>(
                    tableId: 'p5.test',
                    controller: ctl,
                    rows: data,
                    rowId: (r) => '${r['id']}',
                    searchText: (r) => '${r['name']}',
                    columns: [
                      DeskCol.text<Map<String, Object?>>(
                        id: 'name',
                        label: 'الاسم',
                        value: (r) => '${r['name']}',
                        flex: 1,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );

      await tester.pumpWidget(buildTable(rows));
      await tester.pump();

      expect(find.text('أحمد'), findsOneWidget);
      expect(find.text('سالم'), findsOneWidget);
      expect(find.text('منى'), findsOneWidget);
      expect(ctl.debugFilterComputeCount, 1);

      // Rebuild with identical rows/query/sort hits memoized cache.
      await tester.pumpWidget(buildTable(rows));
      expect(ctl.debugFilterComputeCount, 1);

      // Search recomputes once and filters accurately.
      await tester.enterText(
        find.byKey(const Key('desk-search-p5.test')),
        'سالم',
      );
      await tester.pump();
      expect(ctl.debugFilterComputeCount, 2);
      expect(
        find.descendant(
          of: find.byType(ListView),
          matching: find.text('سالم'),
        ),
        findsOneWidget,
      );
      expect(find.text('أحمد'), findsNothing);
      expect(find.text('منى'), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  });
}
