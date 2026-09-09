/// M398 — real widget coverage for the phone-only classic-light spring nav.
library;

import 'dart:async';
import 'dart:io';
import 'dart:ui' show Tristate;

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/desktop_ui_test_override.dart';
import 'package:dental_clinic_flutter/core/theme/app_theme.dart';
import 'package:dental_clinic_flutter/data/net/network_status.dart';
import 'package:dental_clinic_flutter/features/patients/patients_tab.dart'
    show PatientsTab, openClinicProvider;
import 'package:dental_clinic_flutter/features/shell/app_shell.dart';
import 'package:dental_clinic_flutter/main.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'staff_test_session.dart' show staffAdminSession;

const _pill = Key('classic-spring-active-pill');
const _nav = Key('classic-spring-nav');
const _glassPanel = Key('classic-spring-glass-panel');

Future<ProviderContainer> _container({
  bool dark = false,
  bool glass = false,
  String? tabBarPosition,
}) async {
  final dir = Directory.systemTemp.createTempSync('m398_');
  final c = ProviderContainer(
    overrides: [
      dbDirProvider.overrideWithValue(dir.path),
      staffAdminSession(),
      networkStatusProvider.overrideWith(
        (_) => NetworkStatus(
          linkStream: const Stream.empty(),
          probe: () async => true,
        ),
      ),
    ],
  );
  final db = c.read(localDbProvider);
  final auth = c.read(authServiceProvider);
  await auth.register('m398@clinic.ly', 'secret12');
  await auth.login('m398@clinic.ly', 'secret12', remember: true);
  db.execute('INSERT OR REPLACE INTO metadata(key,value) VALUES (?,?)', [
    'dental_theme',
    dark ? 'dark' : 'light',
  ]);
  if (glass) {
    db.execute('INSERT OR REPLACE INTO metadata(key,value) VALUES (?,?)', [
      'dental_phone_glass',
      'true',
    ]);
  }
  c.read(reposProvider).settings.set('app.config', {
    'centerName': 'مركز الاختبار',
    'clinics': ['ع1'],
    'services': ['حشو'],
    'payments': ['كاش'],
    'tabBarPosition': ?tabBarPosition,
  });
  addTearDown(() {
    c.dispose();
    dir.deleteSync(recursive: true);
  });
  return c;
}

Future<void> _pumpApp(
  WidgetTester tester,
  ProviderContainer container, {
  bool disableAnimations = false,
  bool highContrast = false,
  Size size = const Size(393, 852),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MediaQuery(
      data: MediaQueryData(
        disableAnimations: disableAnimations,
        highContrast: highContrast,
      ),
      child: UncontrolledProviderScope(
        container: container,
        child: const DentalApp(),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
}

void _phoneTest(String description, WidgetTesterCallback body) {
  testWidgets(description, (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    BrandColors.darkMode = false;
    debugForceDesktopUi = null;
    try {
      await body(tester);
    } finally {
      debugDefaultTargetPlatformOverride = null;
      debugForceDesktopUi = null;
      BrandColors.darkMode = false;
    }
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  _phoneTest(
    'classic light bottom uses one moving pill, semantics, and 48px targets',
    (tester) async {
      final c = await _container();
      await _pumpApp(tester, c);

      expect(find.byKey(_nav), findsOneWidget);
      expect(find.byKey(_pill), findsOneWidget);
      expect(find.byType(AnimatedPositionedDirectional), findsOneWidget);
      expect(find.byType(BackdropFilter), findsOneWidget);
      // The phone classic nav is over the body, not a Scaffold-reserved lane.
      expect(
        tester.widget<Scaffold>(find.byType(Scaffold)).bottomNavigationBar,
        isNull,
      );
      final navRect = tester.getRect(find.byKey(_nav));
      final patientsRect = tester.getRect(find.byType(AppShellScreen));
      expect(navRect.top, lessThan(patientsRect.bottom));
      final panel = tester.widget<Container>(find.byKey(_glassPanel));
      final decoration = panel.decoration! as BoxDecoration;
      expect((decoration.color!).a, closeTo(.18, .001));
      final before = tester.widget<AnimatedPositionedDirectional>(
        find.byKey(_pill),
      );
      expect(before.duration, const Duration(milliseconds: 450));
      expect(before.start, isZero);

      for (final tab in shellTabs) {
        final target = find.byKey(Key('classic-spring-tab-${tab.id}'));
        expect(target, findsOneWidget);
        expect(tester.getSize(target).height, greaterThanOrEqualTo(48));
      }
      expect(
        tester
            .getSemantics(find.byKey(const Key('classic-spring-tab-home')))
            .flagsCollection
            .isSelected,
        Tristate.isTrue,
      );

      await tester.tap(find.byKey(const Key('classic-spring-tab-finance')));
      await tester.pump();
      expect(c.read(activeTabProvider), 'finance');
      final after = tester.widget<AnimatedPositionedDirectional>(
        find.byKey(_pill),
      );
      expect(after.start, greaterThan(before.start!));
      expect(
        tester
            .getSemantics(find.byKey(const Key('classic-spring-tab-finance')))
            .flagsCollection
            .isSelected,
        Tristate.isTrue,
      );
    },
  );

  _phoneTest('classic spring honors disableAnimations', (tester) async {
    final c = await _container();
    await _pumpApp(tester, c, disableAnimations: true);
    final pill = tester.widget<AnimatedPositionedDirectional>(
      find.byKey(_pill),
    );
    expect(pill.duration, Duration.zero);
    expect(find.byType(BackdropFilter), findsNothing);
    final panel = tester.widget<Container>(find.byKey(_glassPanel));
    expect(((panel.decoration! as BoxDecoration).color!).a, 1);
  });

  _phoneTest('classic glass overlays a populated patients page', (
    tester,
  ) async {
    final c = await _container();
    c.read(reposProvider).patients.upsertLocal({
      'id': 'm398-patient',
      'name': 'مريض تحت الزجاج',
      'clinic': 'ع1',
    });
    c.read(reposProvider).records.upsertLocal({
      'id': 'm398-record',
      'name': 'مريض تحت الزجاج',
      'patient_name': 'مريض تحت الزجاج',
      'clinic': 'ع1',
      'date': '2026-01-01',
      'service': 'حشو',
    });
    await _pumpApp(tester, c);
    await tester.tap(find.byKey(const Key('classic-spring-tab-clinics')));
    c.read(openClinicProvider.notifier).state = 'ع1';
    await tester.pump();

    expect(c.read(reposProvider).records.getAll(), isNotEmpty);
    final navRect = tester.getRect(find.byKey(_nav));
    // The populated PatientsTab still extends into the nav's vertical range;
    // a reserved Scaffold bottomNavigationBar would end it above this point.
    expect(
      tester.getRect(find.byType(PatientsTab)).bottom,
      greaterThan(navRect.top),
    );
  });

  _phoneTest('high contrast uses the opaque no-blur fallback', (tester) async {
    final c = await _container();
    await _pumpApp(tester, c, highContrast: true);
    expect(find.byType(BackdropFilter), findsNothing);
    final panel = tester.widget<Container>(find.byKey(_glassPanel));
    expect(((panel.decoration! as BoxDecoration).color!).a, 1);
  });

  _phoneTest('classic dark leaves the existing bottom nav branch untouched', (
    tester,
  ) async {
    final c = await _container(dark: true);
    await _pumpApp(tester, c);
    expect(find.byKey(_pill), findsNothing);
    expect(find.byKey(_nav), findsNothing);
  });

  _phoneTest(
    'glass nav remains exact and does not mount the classic spring pill',
    (tester) async {
      final c = await _container(glass: true);
      await _pumpApp(tester, c);
      expect(find.byKey(_pill), findsNothing);
      expect(find.byKey(_nav), findsNothing);
    },
  );

  _phoneTest('classic top preference preserves the nonfloating nav layout', (
    tester,
  ) async {
    final c = await _container(tabBarPosition: 'top');
    await _pumpApp(tester, c);
    expect(find.byKey(_pill), findsNothing);
    expect(find.byKey(_nav), findsNothing);
  });

  testWidgets('desktop gate remains outside the phone spring-nav branch', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    debugForceDesktopUi = true;
    BrandColors.darkMode = false;
    try {
      final c = await _container();
      await _pumpApp(tester, c, size: const Size(1200, 852));
      expect(find.byKey(_pill), findsNothing);
      expect(find.byKey(_nav), findsNothing);
    } finally {
      debugDefaultTargetPlatformOverride = null;
      debugForceDesktopUi = null;
      BrandColors.darkMode = false;
    }
  });
}
