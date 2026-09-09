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
    final repos = c.read(reposProvider);
    final cfg = Map<String, Object?>.from(
      (repos.settings.get('app.config') as Map?) ?? const {},
    );
    repos.settings.set('app.config', {
      ...cfg,
      'patientMedical': {
        '$name|عيادة الاختبار|0911111111': {'age': '35'},
      },
    });
    repos.records.upsertLocal({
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

  void expectInlineStructure(WidgetTester tester) {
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
    final expectedLines = <String, String>{
      'pp-header-file-code': 'رقم الملف: 400AB',
      'pp-header-phone': 'رقم الهاتف: 0911111111',
      'pp-header-age': 'العمر: 35',
      'pp-header-medical': 'طبي: عرض المزيد',
    };
    for (final entry in expectedLines.entries) {
      final cell = find.byKey(Key(entry.key));
      final text = find.descendant(of: cell, matching: find.byType(Text));
      expect(
        text,
        findsOneWidget,
        reason: '${entry.key}: نص واحد لا عنوان وقيمة',
      );
      final widget = tester.widget<Text>(text);
      expect(
        widget.textSpan,
        isNotNull,
        reason: '${entry.key}: Text.rich واحد',
      );
      expect(widget.maxLines, 1, reason: '${entry.key}: لا التفاف للسطر');
      final actual = widget.textSpan!.toPlainText().replaceAll('\u200e', '');
      expect(
        actual,
        entry.value,
        reason: '${entry.key}: التسمية والقيمة في النص نفسه',
      );
    }
    final codeText = tester.widget<Text>(
      find.descendant(
        of: find.byKey(const Key('pp-header-file-code')),
        matching: find.byType(Text),
      ),
    );
    expect(codeText.style?.fontWeight, FontWeight.w900);
    expect(codeText.style?.fontSize, 16);
    expect(
      find.byKey(const Key('pp-file-code-manual')),
      findsNothing,
      reason: 'لا زر إدخال يدوي ظاهر',
    );
    expect(
      find.descendant(
        of: find.byKey(const Key('pp-header-file-code')),
        matching: find.byIcon(Icons.print_rounded),
      ),
      findsOneWidget,
      reason: 'زر الطباعة الوظيفي الوحيد داخل خلية رقم الملف',
    );
    expect(
      find.descendant(
        of: find.byKey(const Key('pp-header-phone')),
        matching: find.byIcon(Icons.call_rounded),
      ),
      findsOneWidget,
      reason: 'زر الاتصال الوظيفي الوحيد داخل خلية الهاتف',
    );
    for (final decorativeIcon in [
      Icons.folder_rounded,
      Icons.phone_rounded,
      Icons.cake_rounded,
      Icons.medical_information_rounded,
    ]) {
      expect(
        find.descendant(of: card, matching: find.byIcon(decorativeIcon)),
        findsNothing,
        reason: 'لا أيقونة تعريفية مكررة في خلايا البيانات',
      );
    }
  }

  void expectCellGeometry(WidgetTester tester) {
    final card = tester.getRect(find.byKey(const Key('pp-identity-card')));
    final file = tester.getRect(find.byKey(const Key('pp-header-file-code')));
    final phone = tester.getRect(find.byKey(const Key('pp-header-phone')));
    final age = tester.getRect(find.byKey(const Key('pp-header-age')));
    final medical = tester.getRect(find.byKey(const Key('pp-header-medical')));
    for (final rect in [file, phone, age, medical]) {
      expect(
        card.contains(rect.center),
        isTrue,
        reason: 'مركز الخلية داخل البطاقة',
      );
    }
    expect((file.center.dy - phone.center.dy).abs(), lessThan(1));
    expect((age.center.dy - medical.center.dy).abs(), lessThan(1));
    expect((file.center.dx - age.center.dx).abs(), lessThan(1));
    expect((phone.center.dx - medical.center.dx).abs(), lessThan(1));
    expect((file.width - phone.width).abs(), lessThanOrEqualTo(1));
    expect((age.width - medical.width).abs(), lessThanOrEqualTo(1));
  }

  testWidgets('393: التحكم يحمل الاسم والعيادة والبطاقة صفان فقط', (
    tester,
  ) async {
    await mount(tester);
    expectInlineStructure(tester);
    expectCellGeometry(tester);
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
    expectInlineStructure(tester);
    expectCellGeometry(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('المكتب يحتفظ بتخطيط الصفين وباسم وعيادة في التحكم', (
    tester,
  ) async {
    await mount(tester, desktop: true, size: const Size(1280, 800));
    expectInlineStructure(tester);
    expectCellGeometry(tester);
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
    expect(find.byKey(const Key('med-sheet')), findsOneWidget);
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
    final target = find.text('رقم الملف: 400AB');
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
    expect(find.byKey(const Key('med-sheet')), findsOneWidget);
  });

  testWidgets('غياب الكود يبقي المنح فقط ويخفي الإدخال اليدوي', (tester) async {
    await mount(tester, code: null);
    expect(find.byKey(const Key('pp-file-code-assign')), findsOneWidget);
    expect(find.byKey(const Key('pp-file-code-manual')), findsNothing);
    expect(find.byKey(const Key('pp-file-code-edit-target')), findsOneWidget);
  });
}
