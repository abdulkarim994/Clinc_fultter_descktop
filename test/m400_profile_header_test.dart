/// م402 — هوية المريض المضغوطة: صف التحكم ثم صفّان متساويان فقط.
library;

import 'dart:io';
import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/theme/app_theme.dart';
import 'package:dental_clinic_flutter/features/desktop/desktop_gate.dart'
    show debugForceDesktopUi;
import 'package:dental_clinic_flutter/features/patients/patient_profile_screen.dart';
import 'package:dental_clinic_flutter/features/staff/staff_session.dart'
    show applyStaffSession;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory dir;
  const name = 'اسم طويل جداً لاختبار بقاء ترويسة ملف المريض مقروءة';
  setUp(() {
    dir = Directory.systemTemp.createTempSync('m402_header_');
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
    String? code = '400AB',
    Map<String, Object?>? staff,
    Size size = const Size(393, 900),
    double scale = 1,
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
      'name': name,
      'clinic_id': 'عيادة الاختبار',
      'phone': '0911111111',
      'file_code': ?code,
    });
    c.read(reposProvider).records.upsertLocal({
      'id': 'r400',
      'patient_name': name,
      'clinic': 'عيادة الاختبار',
      'phone': '0911111111',
      'service': 'فحص',
      'payment': 'كاش',
      'amount': 0,
      'date': '2026-01-01',
    });
    await tester.pump();
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          theme: buildAppTheme(dark: false),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: const Directionality(
            textDirection: TextDirection.rtl,
            child: PatientProfileScreen(
              patientName: name,
              clinic: 'عيادة الاختبار',
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 30));
  }

  void expectCompactStructure(
    WidgetTester tester, {
    bool compactHeight = true,
  }) {
    final card = find.byKey(const Key('pp-identity-card'));
    expect(card, findsOneWidget);
    expect(find.byKey(const Key('pp-header-name')), findsOneWidget);
    expect(find.byKey(const Key('pp-header-clinic')), findsOneWidget);
    for (final key in [
      'pp-header-file-code',
      'pp-header-phone',
      'pp-header-age',
      'pp-header-medical',
      'pp-file-code',
      'pp-call',
      'pp-medical',
    ]) {
      expect(
        find.descendant(of: card, matching: find.byKey(Key(key))),
        findsOneWidget,
        reason: key,
      );
    }
    expect(
      find.descendant(
        of: card,
        matching: find.byKey(const Key('pp-header-name')),
      ),
      findsNothing,
    );
    expect(
      find.byKey(const Key('pp-file-code-manual')),
      findsNothing,
      reason: 'لا زر إدخال يدوي ظاهر',
    );
    if (compactHeight) {
      expect(
        tester.getRect(card).height,
        lessThanOrEqualTo(130),
        reason: 'صفان متساويان بلا فراغ عمودي',
      );
    }
  }

  testWidgets('393: التحكم يحمل الاسم والعيادة والبطاقة صفان فقط', (
    tester,
  ) async {
    await mount(tester);
    expectCompactStructure(tester);
    final controls = tester.getRect(
      find.byKey(const Key('pp-header-controls')),
    );
    expect(
      controls.contains(
        tester.getRect(find.byKey(const Key('pp-header-name'))).center,
      ),
      isTrue,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('360 وخط 1.45 بلا overflow', (tester) async {
    await mount(tester, size: const Size(360, 800), scale: 1.45);
    expectCompactStructure(tester, compactHeight: false);
    expect(tester.takeException(), isNull);
  });

  testWidgets('المكتب يحتفظ بتخطيط الصفين وباسم وعيادة في التحكم', (
    tester,
  ) async {
    await mount(tester, desktop: true, size: const Size(1280, 800));
    expectCompactStructure(tester);
    expect(
      tester.getRect(find.byKey(const Key('pp-header-name'))).width,
      greaterThan(
        tester.getRect(find.byKey(const Key('pp-header-clinic'))).width,
      ),
    );
  });

  testWidgets('النقر المزدوج يفتح مسارات الإدخال والزر الطبي يفتح النافذة', (
    tester,
  ) async {
    await mount(tester);
    await tester.tap(find.byKey(const Key('pp-phone-edit-target')));
    await tester.pump(const Duration(milliseconds: 100));
    expect(
      find.byKey(const Key('pp-edit-phone')),
      findsNothing,
      reason: 'النقرة المفردة لا تحرر',
    );
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.byKey(const Key('pp-phone-edit-target')));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.byKey(const Key('pp-phone-edit-target')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('pp-edit-phone')), findsOneWidget);
    await tester.tap(find.text('إلغاء'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('pp-age-medical-target')));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.byKey(const Key('pp-age-medical-target')));
    await tester.pumpAndSettle();
    expect(find.text('المعلومات الطبية'), findsOneWidget);
  });

  testWidgets('حجب الهاتف لا يخفي الاتصال', (tester) async {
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

  testWidgets('الملف يحرر يدوياً بالنقر المزدوج فقط', (tester) async {
    await mount(tester);
    final target = find.text('ملف 400AB');
    await tester.tap(target);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byKey(const Key('file-code-manual')), findsNothing);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(target);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(target);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('file-code-manual')), findsOneWidget);
  });

  testWidgets('عرض المزيد يفتح نافذة المعلومات الطبية بنقرة واحدة', (
    tester,
  ) async {
    await mount(tester);
    await tester.tap(find.byKey(const Key('pp-medical')));
    await tester.pump();
    expect(find.text('المعلومات الطبية'), findsOneWidget);
  });

  testWidgets('غياب الكود يبقي المنح فقط ويخفي الإدخال اليدوي', (tester) async {
    await mount(tester, code: null);
    expect(find.byKey(const Key('pp-file-code-assign')), findsOneWidget);
    expect(find.byKey(const Key('pp-file-code-manual')), findsNothing);
    expect(find.byKey(const Key('pp-file-code-edit-target')), findsOneWidget);
  });
}
