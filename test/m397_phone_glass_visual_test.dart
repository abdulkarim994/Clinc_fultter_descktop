/// Actual phone shell visual/widget regression. Fictional, temporary local DB only.
/// Run with --no-pub; PNGs are diagnostic captures, not approved golden baselines.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/theme/app_theme.dart';
import 'package:dental_clinic_flutter/core/theme/phone_glass_theme.dart';
import 'package:dental_clinic_flutter/core/utils/js_compat.dart';
import 'package:dental_clinic_flutter/features/desktop/desktop_gate.dart';
import 'package:dental_clinic_flutter/features/records/add_record_screen.dart';
import 'package:dental_clinic_flutter/features/records/daily_income_screen.dart';
import 'package:dental_clinic_flutter/features/shell/app_shell.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'staff_test_session.dart';

const _captureKey = Key('m397-screen-capture');
late Directory _previewDirectory;

Directory _flutterSdk() {
  bool isSdk(Directory root) =>
      Directory.fromUri(root.uri.resolve('packages/flutter/')).existsSync() &&
      Directory.fromUri(root.uri.resolve('bin/cache/dart-sdk/')).existsSync();

  final configuredRoot = Platform.environment['FLUTTER_ROOT'];
  if (configuredRoot != null && configuredRoot.isNotEmpty) {
    final root = Directory(configuredRoot);
    if (isSdk(root)) return root;
  }

  final configFile = File('.dart_tool/package_config.json').absolute;
  final config = jsonDecode(configFile.readAsStringSync()) as Map<String, dynamic>;
  for (final package in config['packages'] as List<dynamic>) {
    final entry = package as Map<String, dynamic>;
    if (entry['name'] != 'flutter') continue;
    final packageRoot = Directory.fromUri(
      configFile.uri.resolve(entry['rootUri'] as String),
    );
    final root = packageRoot.parent.parent;
    if (isSdk(root)) return root;
  }
  throw StateError(
    'Flutter SDK required: set a valid FLUTTER_ROOT or run flutter pub get '
    'to populate .dart_tool/package_config.json.',
  );
}

class _ActualShellHost extends ConsumerWidget {
  const _ActualShellHost({required this.textScale});

  final double textScale;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final classic = buildAppTheme();
    final glass = ref.watch(phoneGlassProvider);
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: glass ? GlassColors.theme(classic) : classic,
      themeAnimationDuration: Duration.zero,
      builder: (context, child) => RepaintBoundary(
        key: _captureKey,
        child: MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: Directionality(
            textDirection: TextDirection.rtl,
            child: GlassBackdrop(child: child!),
          ),
        ),
      ),
      home: const AppShellScreen(),
    );
  }
}

Future<void> _fonts() async {
  for (final entry in {
    'Qomra': ['Qomra-Regular.ttf', 'Qomra-Medium.ttf', 'Qomra-Bold.ttf'],
    'Cairo': ['Cairo-Regular.ttf', 'Cairo-SemiBold.ttf', 'Cairo-Bold.ttf'],
  }.entries) {
    final loader = FontLoader(entry.key);
    for (final name in entry.value) {
      loader.addFont(rootBundle.load('assets/fonts/$name'));
    }
    await loader.load();
  }
  final root = _flutterSdk();
  final file = File.fromUri(
    root.uri.resolve(
      'bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
    ),
  );
  expect(
    file.existsSync(),
    isTrue,
    reason: 'Actual Material icon font required',
  );
  final loader = FontLoader('MaterialIcons');
  loader.addFont(Future.value(ByteData.sublistView(file.readAsBytesSync())));
  await loader.load();
}

Future<void> _frames(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 450));
  await tester.pump();
}

Future<void> _shot(WidgetTester tester, String name) async {
  await tester.pump();
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_captureKey),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 3);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    final dir = _previewDirectory;
    expect(
      dir.parent.existsSync(),
      isTrue,
      reason: 'Verify output parent before mkdir',
    );
    if (!dir.existsSync()) dir.createSync();
    final path = '${dir.path}/$name.png';
    File(path).writeAsBytesSync(bytes!.buffer.asUint8List());
    image.dispose();
    // ignore: avoid_print
    print('M397_SCREENSHOT $path');
  });
}

Finder _nav(String label) => find.byWidgetPredicate(
  (w) =>
      w is Semantics &&
      w.properties.label == label &&
      w.properties.button == true,
);

Finder _period(String label) => find
    .ancestor(
      of: find.text(label),
      matching: find.byWidgetPredicate(
        (w) => w.runtimeType.toString() == '_PeriodActionButton',
      ),
    )
    .first;

bool _selected(WidgetTester tester, String label) {
  // The production control is private; inspect its public immutable selected field.
  final dynamic control = tester.widget(_period(label));
  return control.selected as bool;
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final previews = Platform.environment['GLASS_PREVIEWS'];
    if (previews != null) {
      _previewDirectory = Directory(previews);
    } else {
      _previewDirectory = Directory.systemTemp.createTempSync('m397-previews-');
      addTearDown(() {
        if (_previewDirectory.existsSync()) {
          _previewDirectory.deleteSync(recursive: true);
        }
      });
    }
    await _fonts();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('dev.fluttercommunity.plus/connectivity'),
      (_) async => const ['none'],
    );
    binding.defaultBinaryMessenger.setMockStreamHandler(
      const EventChannel('dev.fluttercommunity.plus/connectivity_status'),
      MockStreamHandler.inline(
        onListen: (_, events) => events.success(const ['none']),
      ),
    );
  });

  for (final scenario in const [
    (size: Size(393, 852), scale: 1.45),
    (size: Size(360, 800), scale: 1.45),
    (size: Size(393, 852), scale: 1.0),
  ]) {
    final size = scenario.size;
    final textScale = scenario.scale;
    for (final glass in [true, false]) {
      final tag =
          '${glass ? 'glass' : 'classic'}_${size.width.toInt()}x${size.height.toInt()}_${(textScale * 100).round()}';
      testWidgets('M397 actual shell $tag RTL, controls and navigation', (
        tester,
      ) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        debugForceDesktopUi = false;
        BrandColors.darkMode = false;
        final tmp = Directory.systemTemp.createTempSync('m397-fictional-');
        final container = ProviderContainer(
          overrides: [
            dbDirProvider.overrideWithValue(tmp.path),
            staffAdminSession(),
          ],
        );
        addTearDown(() {
          container.dispose();
          tmp.deleteSync(recursive: true);
          debugDefaultTargetPlatformOverride = null;
          debugForceDesktopUi = null;
          tester.view.reset();
        });
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        final repos = container.read(reposProvider);
        repos.settings.set('app.config', {
          'centerName': 'مركز تجريبي للأسنان',
          'clinics': ['عيادة تجريبية'],
          'services': ['حشو'],
          'payments': ['كاش', 'تحويل'],
          'mobileDailyCompactTable': true,
          'autoSync': false,
          'showApptNotification': false,
        });
        final today = getCurrentDate();
        for (var i = 0; i < 3; i++) {
          repos.records.upsertLocal({
            'id': 'fictional-$i',
            'name': ['سالم تجريبي', 'ليلى تجريبية', 'أحمد افتراضي'][i],
            'patient_name': ['سالم تجريبي', 'ليلى تجريبية', 'أحمد افتراضي'][i],
            'clinic': 'عيادة تجريبية',
            'date': today,
            'service': 'حشو',
            'payment': 'كاش',
            'amount': 100 + i * 50,
            'paid': 100 + i * 50,
            'createdAt': DateTime.parse(today)
                .add(Duration(hours: i == 1 ? 18 : 9, minutes: i * 10))
                .millisecondsSinceEpoch,
          });
        }
        // Exercise real local opt-in persistence and provider, not a mocked palette.
        expect(container.read(phoneGlassProvider), isFalse);
        if (glass) {
          container.read(localDbProvider).execute(
            'INSERT OR REPLACE INTO metadata(key,value) VALUES (?,?)',
            ['dental_phone_glass', 'glass'],
          );
          container.invalidate(phoneGlassProvider);
          expect(container.read(phoneGlassProvider), isTrue);
        }
        final errors = <String>[];
        final original = FlutterError.onError;
        FlutterError.onError = (details) {
          errors.add(details.toString());
          // Collect across all captures, then fail explicitly; never suppress a failure.
          // ignore: avoid_print
          print('M397_FRAME_ERROR [$tag] $details');
        };
        addTearDown(() => FlutterError.onError = original);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: _ActualShellHost(textScale: textScale),
          ),
        );
        await _frames(tester);
        expect(find.byType(DailyIncomeScreen), findsOneWidget);
        final context = tester.element(find.byType(DailyIncomeScreen));
        expect(GlassColors.active(context), glass);
        expect(Directionality.of(context), TextDirection.rtl);
        expect(MediaQuery.textScalerOf(context).scale(10), 10 * textScale);
        for (final name in ['سالم تجريبي', 'ليلى تجريبية', 'أحمد افتراضي']) {
          expect(find.text(name), findsWidgets, reason: 'Actual seeded daily records');
        }
        await _shot(tester, '${tag}_daily_before');

        for (final label in [
          'كل اليوم',
          'صباحي',
          'مسائي',
          'المتبقي',
          'المصروفات',
        ]) {
          final before = _selected(tester, label);
          await tester.tap(_period(label));
          await _frames(tester);
          expect(
            _selected(tester, label),
            label == 'المتبقي' || label == 'المصروفات' ? !before : true,
          );
          await _shot(
            tester,
            '${tag}_selected_${['كل اليوم', 'صباحي', 'مسائي', 'المتبقي', 'المصروفات'].indexOf(label)}',
          );
        }
        if (glass) {
          final bodyBounds = tester.getRect(find.byType(DailyIncomeScreen));
          final firstNavBounds = tester.getRect(_nav(shellTabs.first.label));
          for (final tab in shellTabs) {
            final nav = _nav(tab.label);
            expect(nav, findsOneWidget);
            final bounds = tester.getRect(nav);
            expect(bounds.top, closeTo(firstNavBounds.top, .01),
                reason: 'All five nav targets must occupy one row');
            expect(bounds.bottom, closeTo(firstNavBounds.bottom, .01),
                reason: 'Single-row capsule targets must align');
            expect(bounds.width, greaterThanOrEqualTo(48), reason: tab.label);
            expect(bounds.height, greaterThanOrEqualTo(48), reason: tab.label);
            expect(
              bounds.top,
              greaterThanOrEqualTo(bodyBounds.bottom),
              reason: 'Nav cannot obscure real content',
            );
            expect(bounds.bottom, lessThanOrEqualTo(size.height));
            expect(bounds.left, greaterThanOrEqualTo(0));
            expect(bounds.right, lessThanOrEqualTo(size.width));
            await tester.tap(nav);
            await _frames(tester);
            expect(container.read(activeTabProvider), tab.id);
            expect(
              tester.widget<Semantics>(_nav(tab.label)).properties.selected,
              isTrue,
            );
            await _shot(tester, '${tag}_tab_${tab.id}');
          }
          await tester.tap(_nav('الرئيسية'));
          await _frames(tester);
          await tester.tap(find.byKey(const Key('fab-add')));
          await _frames(tester);
          expect(find.byType(AddRecordScreen), findsOneWidget);
          expect(
            GlassColors.active(tester.element(find.byType(AddRecordScreen))),
            isTrue,
          );
          await _shot(tester, '${tag}_add_record');
          await tester.ensureVisible(find.byKey(const Key('rec-service')));
          await tester.tap(find.byKey(const Key('rec-service')));
          await _frames(tester);
          expect(find.text('حشو'), findsNWidgets(2),
              reason: 'Real service dropdown must open with its seeded option');
          await _frames(tester); // Complete staggered menu-item fade before capture.
          await _shot(tester, '${tag}_service_dropdown');
          await tester.tap(find.text('حشو').last);
          await _frames(tester);
          expect(find.text('حشو'), findsOneWidget,
              reason: 'Dropdown selection must close the overlay');
          if (textScale == 1.0) {
            for (final entry in {
              'rec-name': 'مريم افتراضية',
              'rec-phone': '0500000000',
              'rec-amount': '250',
            }.entries) {
              final field = find.byKey(Key(entry.key));
              await tester.ensureVisible(field);
              await tester.enterText(field, entry.value);
              await _frames(tester);
              expect(tester.widget<TextField>(field).controller!.text, entry.value);
            }
            FocusManager.instance.primaryFocus?.unfocus();
            await tester.ensureVisible(find.byKey(const Key('rec-name')));
            await _frames(tester);
            await _shot(tester, '${tag}_add_record_populated');
          }
        }
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        FlutterError.onError = original;
        debugDefaultTargetPlatformOverride = null;
        debugForceDesktopUi = null;
        expect(
          errors,
          isEmpty,
          reason: 'Actual render/frame errors collected across $tag captures',
        );
      });
    }
  }
}
