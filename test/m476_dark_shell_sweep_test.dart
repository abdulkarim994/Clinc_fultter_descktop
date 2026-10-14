/// م476 — مسحُ الثيم الداكن عبر شاشات الهيكل الحيّة.
///
/// يُقلّد إعداد m177 (تسجيل دخول حقيقي + إعدادات عيادة) ثم يتنقّل بين
/// التبويبات الخمسة وشاشة الإعدادات بالوضع الداكن، ويقيس الأسطحَ الفاتحة
/// والنصوصَ دون حدّ التباين 4.5:1 — **مع توقعاتٍ صارمة** (صفر عيب).
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/desktop_ui.dart'
    show debugForceDesktopUi;
import 'package:dental_clinic_flutter/core/theme/app_theme.dart';
import 'package:dental_clinic_flutter/features/auth/post_login_gate.dart';
import 'package:dental_clinic_flutter/features/patients/patient_profile_screen.dart';
import 'package:dental_clinic_flutter/main.dart';
import 'package:flutter/material.dart' hide Row;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'm476_dark_surface_harness.dart';
import 'staff_test_session.dart' show staffAdminSession;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('m476_shell_'));
  tearDown(() {
    debugForceDesktopUi = null;
    BrandColors.darkMode = false;
    tmp.deleteSync(recursive: true);
  });

  Future<void> settle(WidgetTester t) async {
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
  }

  void expectClean(WidgetTester t, String label) {
    final root = find.byType(MaterialApp);
    final light = lightSurfaces(t, root);
    final low = lowContrastText(t, root);
    // ignore: avoid_print
    print('$label LIGHT=${light.length} ${light.join(' | ')}');
    // ignore: avoid_print
    print('$label LOW=${low.length} ${low.join(' | ')}');
    expect(light, isEmpty, reason: '$label: أسطح فاتحة في الوضع الداكن');
    expect(low, isEmpty, reason: '$label: نصوص دون 4.5:1 في الوضع الداكن');
  }

  Future<void> bootDark(WidgetTester t, {Map<String, Object?>? config}) async {
    t.view.physicalSize = const Size(420, 1100);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    final s = ProviderContainer(
      overrides: [
        staffAdminSession(),
        dbDirProvider.overrideWithValue(tmp.path),
        themeModeProvider.overrideWith((ref) => 'dark'),
      ],
    );
    final auth = s.read(authServiceProvider);
    await auth.register('doc@clinic.ly', 'secret12');
    await auth.login('doc@clinic.ly', 'secret12', remember: true);
    s.read(reposProvider).settings.set('app.config', {
      'centerName': 'م',
      'clinics': ['ع1'],
      'services': ['حشو'],
      'payments': ['كاش'],
      'bookingSystem': 'queue',
      'queueMorningStart': '10:00',
      'queueSlotMin': 20,
      ...?config,
    });
    s.dispose();
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          staffAdminSession(),
          dbDirProvider.overrideWithValue(tmp.path),
          themeModeProvider.overrideWith((ref) => 'dark'),
        ],
        child: const DentalApp(),
      ),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    final ok = find.byKey(const Key('appt-notif-ok'));
    if (ok.evaluate().isNotEmpty) {
      await t.tap(ok);
      await t.pump(const Duration(milliseconds: 200));
    }
  }

  testWidgets('مسح داكن — الرئيسية والسجلات والمالية والإعدادات', (t) async {
    await bootDark(t);
    await settle(t);
    expectClean(t, 'HOME');

    await t.tap(find.text('السجلات'), warnIfMissed: false);
    await settle(t);
    expectClean(t, 'CLINICS');

    await t.tap(find.text('المالية'), warnIfMissed: false);
    await settle(t);
    expectClean(t, 'FINANCE');

    await t.tap(find.text('إضافي'), warnIfMissed: false);
    await settle(t);
    expectClean(t, 'EXTRA');

    await t.tap(find.text('الرئيسية'), warnIfMissed: false);
    await settle(t);

    await t.tap(find.byTooltip('الإعدادات'), warnIfMissed: false);
    await settle(t);
    expectClean(t, 'SETTINGS');

    expect(t.takeException(), isNull);
  });

  testWidgets('مسح داكن — لوحة الدور', (t) async {
    await bootDark(t);
    await settle(t);
    await t.tap(find.text('الحجوزات'), warnIfMissed: false);
    await settle(t);
    await t.tap(find.byKey(const Key('clinic-ع1')), warnIfMissed: false);
    await t.pumpAndSettle();
    expectClean(t, 'QUEUE');
    expect(t.takeException(), isNull);
  });

  testWidgets('مسح داكن — تبويب الحجوزات (وضع التقويم)', (t) async {
    await bootDark(t, config: {'bookingSystem': 'appointments'});
    await settle(t);
    await t.tap(find.text('الحجوزات'), warnIfMissed: false);
    await settle(t);
    expectClean(t, 'APPOINTMENTS');
    expect(t.takeException(), isNull);
  });

  testWidgets('مسح داكن — ملف المريض', (t) async {
    BrandColors.darkMode = true;
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          staffAdminSession(),
          dbDirProvider.overrideWithValue(tmp.path),
        ],
        child: MaterialApp(
          theme: buildAppTheme(dark: true),
          themeAnimationDuration: Duration.zero,
          home: const PatientProfileScreen(patientName: 'سالم'),
        ),
      ),
    );
    await t.pump(const Duration(milliseconds: 300));
    expectClean(t, 'PROFILE');
    // تبويبُ الأشعة داخل الملف (يظهر حين يسمح به المزوّد).
    final xrayTab = find.text('الأشعة');
    if (xrayTab.evaluate().isNotEmpty) {
      await t.tap(xrayTab.first, warnIfMissed: false);
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
      expectClean(t, 'PROFILE-XRAY');
    }
    expect(t.takeException(), isNull);
  });

  testWidgets('مسح داكن — بوابة ما بعد الدخول', (t) async {
    BrandColors.darkMode = true;
    final c = ProviderContainer(
      overrides: [
        staffAdminSession(),
        dbDirProvider.overrideWithValue(tmp.path),
      ],
    );
    addTearDown(c.dispose);
    final auth = c.read(authServiceProvider);
    await auth.register('m476-gate@clinic.ly', 'secret12');
    await auth.login('m476-gate@clinic.ly', 'secret12', remember: true);
    t.view.physicalSize = const Size(393, 852);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          theme: buildAppTheme(dark: true),
          themeAnimationDuration: Duration.zero,
          home: const PostLoginGate(),
        ),
      ),
    );
    await t.pump(const Duration(milliseconds: 500));
    expectClean(t, 'GATE');
    expect(t.takeException(), isNull);
  });

  testWidgets('مسح داكن — سطح المكتب (DesktopShell)', (t) async {
    debugForceDesktopUi = true;
    t.view.physicalSize = const Size(1600, 1000);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    final s = ProviderContainer(
      overrides: [
        staffAdminSession(),
        dbDirProvider.overrideWithValue(tmp.path),
        themeModeProvider.overrideWith((ref) => 'dark'),
      ],
    );
    final auth = s.read(authServiceProvider);
    await auth.register('desk@clinic.ly', 'secret12');
    await auth.login('desk@clinic.ly', 'secret12', remember: true);
    s.read(reposProvider).settings.set('app.config', {
      'centerName': 'م',
      'clinics': ['ع1'],
      'services': ['حشو'],
      'payments': ['كاش'],
    });
    s.dispose();
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          staffAdminSession(),
          dbDirProvider.overrideWithValue(tmp.path),
          themeModeProvider.overrideWith((ref) => 'dark'),
        ],
        child: const DentalApp(),
      ),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    final ok = find.byKey(const Key('appt-notif-ok'));
    if (ok.evaluate().isNotEmpty) {
      await t.tap(ok);
      await t.pump(const Duration(milliseconds: 200));
    }
    expectClean(t, 'DESKTOP-HOME');

    // تبويبات سطح المكتب الثمانية.
    for (final id in const [
      'clinics',
      'finance',
      'treasury',
      'debts',
      'expenses',
      'calendar',
    ]) {
      await t.tap(find.byKey(Key('desk-tab-$id')), warnIfMissed: false);
      await settle(t);
      expectClean(t, 'DESKTOP-$id');
    }
    expect(t.takeException(), isNull);
  });
}
