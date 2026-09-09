/// م400 — ترويسة ملف المريض: تحقق واجهي على الهاتف والمكتب، لا حراس نصية.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/theme/app_theme.dart';
import 'package:dental_clinic_flutter/core/theme/phone_glass_theme.dart';
import 'package:dental_clinic_flutter/features/desktop/desktop_gate.dart'
    show debugForceDesktopUi;
import 'package:dental_clinic_flutter/features/patients/patient_profile_screen.dart';
import 'package:dental_clinic_flutter/features/staff/staff_session.dart'
    show applyStaffSession;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory dir;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('m400_header_');
    applyStaffSession(null);
  });
  tearDown(() {
    debugForceDesktopUi = null;
    applyStaffSession(null);
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  Future<void> mount(
    WidgetTester tester, {
    bool desktop = false,
    bool glass = false,
    String? code = '400AB',
    Map<String, Object?>? staff,
    Size size = const Size(393, 900),
    double textScale = 1,
  }) async {
    debugForceDesktopUi = desktop;
    applyStaffSession(staff);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final c = ProviderContainer(
      overrides: [dbDirProvider.overrideWithValue(dir.path)],
    );
    addTearDown(c.dispose);
    c.read(reposProvider).patients.upsert({
      'id': 'p400',
      'name': 'اسم طويل جداً لاختبار بقاء ترويسة ملف المريض مقروءة',
      'clinic_id': 'عيادة الاختبار',
      'phone': '0911111111',
      if (code != null) 'file_code': code,
    });
    c.read(reposProvider).records.upsertLocal({
      'id': 'r400',
      'patient_name': 'اسم طويل جداً لاختبار بقاء ترويسة ملف المريض مقروءة',
      'clinic': 'عيادة الاختبار',
      'phone': '0911111111',
      'service': 'فحص',
      'payment': 'كاش',
      'amount': 0,
      'date': '2026-01-01',
    });
    // تصريف مؤقّت HLC الناتج عن زرع البيانات قبل انتهاء اختبار الودجة.
    await tester.pump();
    final theme = glass
        ? GlassColors.theme(buildAppTheme(dark: false))
        : buildAppTheme(dark: false);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          theme: theme,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: const Directionality(
            textDirection: TextDirection.rtl,
            child: PatientProfileScreen(
              patientName:
                  'اسم طويل جداً لاختبار بقاء ترويسة ملف المريض مقروءة',
              clinic: 'عيادة الاختبار',
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
  }

  testWidgets('الهاتف يعرض تحكماً منفصلاً وشبكة معلومات قابلة للالتفاف', (
    tester,
  ) async {
    await mount(tester);
    expect(find.byKey(const Key('pp-header-controls')), findsOneWidget);
    expect(find.byKey(const Key('pp-header-phone-grid')), findsOneWidget);
    expect(find.byKey(const Key('pp-header-desktop-grid')), findsNothing);
    for (final key in [
      'pp-back',
      'pp-actions',
      'pp-header-name',
      'pp-header-clinic',
      'pp-header-file-code',
      'pp-header-phone',
      'pp-header-age',
      'pp-call',
      'pp-medical',
      'pp-file-code',
      'pp-file-code-manual',
    ]) {
      expect(find.byKey(Key(key)), findsOneWidget, reason: key);
    }
    expect(tester.takeException(), isNull, reason: 'لا overflow عند 393');
  });

  testWidgets('المكتب يستعمل ثلاثة أعمدة ولا يكرر مفاتيح التعديل', (
    tester,
  ) async {
    await mount(tester, desktop: true, size: const Size(1280, 800));
    final grid = tester.widget<GridView>(
      find.byKey(const Key('pp-header-desktop-grid')),
    );
    expect(
      (grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount)
          .crossAxisCount,
      3,
    );
    expect(find.byKey(const Key('pp-file-code-manual')), findsOneWidget);
    expect(find.byKey(const Key('pp-actions')), findsOneWidget);
    expect(
      (tester.widget<InkWell>(find.byKey(const Key('pp-actions')))).onTap,
      isNotNull,
    );
    expect(
      (tester.widget<InkWell>(find.byKey(const Key('pp-back')))).onTap,
      isNotNull,
    );
  });

  testWidgets('الكلاسيكي الهاتفي فقط يضع طبقة نظام داكنة فوق لون الورق', (
    tester,
  ) async {
    await mount(tester);
    final annotation = tester.widget<AnnotatedRegion<SystemUiOverlayStyle>>(
      find.ancestor(
        of: find.byKey(const Key('pp-header-controls')),
        matching: find.byType(AnnotatedRegion<SystemUiOverlayStyle>),
      ),
    );
    expect(annotation.value.statusBarColor, BrandColors.paper);
    expect(annotation.value.statusBarIconBrightness, Brightness.dark);
  });

  testWidgets('الزجاج لا يفرض طبقة الكريم الخاصة بالملف', (tester) async {
    await mount(tester, glass: true);
    expect(
      find.ancestor(
        of: find.byKey(const Key('pp-header-controls')),
        matching: find.byType(AnnotatedRegion<SystemUiOverlayStyle>),
      ),
      findsNothing,
    );
  });

  testWidgets('بلا إذن الهاتف الرقم لا يظهر والاتصال يبقى', (tester) async {
    await mount(
      tester,
      staff: const {
        'id': 'restricted',
        'role': 'staff',
        'perms': {'patients.phones': false, 'patients.medical': false},
      },
    );
    expect(find.text('0911111111'), findsNothing);
    expect(find.byKey(const Key('pp-call')), findsOneWidget);
    expect(find.byKey(const Key('pp-medical')), findsNothing);
  });

  testWidgets('غياب الكود يبقي مساري المنح والإدخال اليدوي ظاهرين', (
    tester,
  ) async {
    await mount(tester, code: null);
    expect(find.byKey(const Key('pp-file-code-assign')), findsOneWidget);
    expect(find.byKey(const Key('pp-file-code-manual')), findsOneWidget);
  });

  testWidgets('360 وخط كبير لا يطرح overflow في الترويسة', (tester) async {
    await mount(tester, size: const Size(360, 800), textScale: 1.45);
    // شاهد سلبي: لو أُعيد ملف الكود إلى Row ضيق يفشل هذا السيناريو؛ المسار
    // المنتج يستعمل Wrap داخله وشبكة الهاتف بعرض محسوب.
    expect(tester.takeException(), isNull);
  });
}
