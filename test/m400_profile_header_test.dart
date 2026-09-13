/// م409 — ترويسة الملف: شبكة هوية 2×2 بسطر واحد متوازن داخل كل خلية.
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

const _name = 'اسم طويل جداً لاختبار بقاء ترويسة ملف المريض مقروءة';
const _clinic = 'عيادة الاختبار';

void main() {
  late Directory dir;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('m405_header_');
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
    String? code = '139XJ',
    Map<String, Object?>? staff,
    Size size = const Size(393, 900),
    double scale = 1,
    String patientName = _name,
    String clinicName = _clinic,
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
      'id': 'p405',
      'name': patientName,
      'clinic_id': clinicName,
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
        '$patientName|$clinicName|0911111111': {'age': '35'},
      },
    });
    repos.records.upsertLocal({
      'id': 'r405',
      'patient_name': patientName,
      'clinic': clinicName,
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
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: PatientProfileScreen(
              patientName: patientName,
              clinic: clinicName,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 30));
  }

  String plainText(Text widget) =>
      (widget.data ?? widget.textSpan?.toPlainText() ?? '')
          .replaceAll('\u202A', '')
          .replaceAll('\u202C', '')
          .replaceAll('\u200e', '');

  Finder textIn(Finder parent, String text) => find.descendant(
    of: parent,
    matching: find.byWidgetPredicate(
      (widget) => widget is Text && plainText(widget).contains(text),
    ),
  );

  Text oneTextIn(WidgetTester tester, Finder parent, String text) {
    final finder = textIn(parent, text);
    expect(finder, findsOneWidget, reason: '$text داخل $parent');
    return tester.widget<Text>(finder);
  }

  void expectInfoCard(WidgetTester tester) {
    final card = find.byKey(const Key('pp-identity-card'));
    expect(card, findsOneWidget);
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

    final file = find.byKey(const Key('pp-header-file-code'));
    final phone = find.byKey(const Key('pp-header-phone'));
    final age = find.byKey(const Key('pp-header-age'));
    final medical = find.byKey(const Key('pp-medical'));
    final fileLabel = oneTextIn(tester, file, 'رقم الملف');
    final phoneLabel = oneTextIn(tester, phone, 'رقم الهاتف');
    final ageLabel = oneTextIn(tester, age, 'العمر');
    final fileValue = oneTextIn(tester, file, '139XJ');
    final phoneValue = oneTextIn(tester, phone, '0911111111');
    final ageValue = oneTextIn(tester, age, '35');

    for (final label in [fileLabel, phoneLabel, ageLabel]) {
      expect(label.style?.fontSize, 11, reason: 'التسمية مختصرة وهادئة');
      expect(label.style?.fontWeight, FontWeight.w700);
    }
    for (final value in [fileValue, phoneValue, ageValue]) {
      expect(
        value.style?.fontSize,
        13,
        reason: 'الرمز والهاتف والعمر بالقيمة نفسها داخل الشبكة',
      );
      expect(value.style?.fontWeight, FontWeight.w800);
    }
    expect(fileValue.style?.fontSize, phoneValue.style?.fontSize);
    expect(fileValue.style?.fontSize, ageValue.style?.fontSize);
    expect(fileValue.style?.fontWeight, FontWeight.w800);
    expect(
      fileValue.style?.color,
      isNot(fileLabel.style?.color),
      reason: 'رقم الملف يبقى بارزاً عن تسميته الهادئة',
    );
    final facts = find.byKey(const Key('pp-identity-facts'));
    expect(facts, findsOneWidget);
    final factsColumn = tester.widget<Column>(facts);
    expect(factsColumn.children, hasLength(2));
    expect(
      factsColumn.children.whereType<Row>(),
      hasLength(2),
      reason: 'بطاقة الهوية تحتوي صفين ثابتين فقط',
    );
    expect(factsColumn.children, everyElement(isA<Row>()));
    expect(
      find.descendant(of: facts, matching: find.byType(Wrap)),
      findsNothing,
      reason: 'لا يضيف التخطيط المتجاوب صفاً ثالثاً عبر Wrap',
    );
    expect(
      find.descendant(of: facts, matching: find.byType(Column)),
      findsNothing,
      reason: 'لا تكديس تسمية فوق قيمة داخل خلايا الهوية',
    );
    for (final text in tester.widgetList<Text>(
      find.descendant(of: facts, matching: find.byType(Text)),
    )) {
      expect(
        text.overflow,
        isNot(TextOverflow.ellipsis),
        reason: 'حقائق الهوية لا تختصر بنقاط',
      );
    }
    for (final pair in [
      (
        tester.getRect(find.byWidget(fileLabel)),
        tester.getRect(find.byWidget(fileValue)),
      ),
      (
        tester.getRect(find.byWidget(phoneLabel)),
        tester.getRect(find.byWidget(phoneValue)),
      ),
      (
        tester.getRect(find.byWidget(ageLabel)),
        tester.getRect(find.byWidget(ageValue)),
      ),
    ]) {
      expect(
        (pair.$2.top - pair.$1.top).abs(),
        lessThanOrEqualTo(4),
        reason: 'التسمية والقيمة على السطر نفسه وفي المحاذاة العمودية ذاتها',
      );
      expect(
        (pair.$2.center.dy - pair.$1.center.dy).abs(),
        lessThanOrEqualTo(2),
        reason: 'مركز التسمية والقيمة متطابق تقريباً',
      );
    }
    final medicalLabel = oneTextIn(tester, medical, 'طبي:');
    final medicalValue = oneTextIn(tester, medical, 'المعلومات الطبية');
    expect(medicalLabel.style?.fontSize, 11);
    expect(medicalValue.style?.fontSize, fileValue.style?.fontSize);
    expect(medicalValue.style?.fontWeight, fileValue.style?.fontWeight);
    expect(
      (tester.getRect(find.byWidget(medicalLabel)).top -
              tester.getRect(find.byWidget(medicalValue)).top)
          .abs(),
      lessThanOrEqualTo(4),
      reason: 'تسمية الفعل الطبي وفعلها على السطر نفسه',
    );

    final fileRect = tester.getRect(file);
    final phoneRect = tester.getRect(phone);
    final ageRect = tester.getRect(age);
    final medicalCell = find.byKey(const Key('pp-header-medical'));
    final medicalRect = tester.getRect(medicalCell);
    final medicalButtonRect = tester.getRect(medical);
    for (final rect in [phoneRect, ageRect, medicalRect]) {
      expect(rect.height, closeTo(fileRect.height, 0.1));
      expect(rect.width, closeTo(fileRect.width, 0.1));
    }
    expect(fileRect.top, closeTo(phoneRect.top, 0.1));
    expect(ageRect.top, closeTo(medicalRect.top, 0.1));
    expect(ageRect.top, greaterThanOrEqualTo(fileRect.bottom));
    expect(ageRect.top, greaterThanOrEqualTo(phoneRect.bottom));
    expect(ageRect.height, closeTo(medicalButtonRect.height, 0.1));
    expect(ageRect.width, closeTo(medicalButtonRect.width, 0.1));
    expect(plainText(fileValue), '139XJ');
    expect(plainText(phoneValue), '0911111111');
    expect(
      phoneValue.data,
      contains('\u202A'),
      reason: 'رقم الهاتف معزول LTR داخل سطح RTL',
    );

    expect(
      find.descendant(of: card, matching: find.byType(VerticalDivider)),
      findsNothing,
      reason: 'البطاقة ليست جدولاً ذا خطوط عمودية',
    );
    expect(
      find.descendant(of: card, matching: find.byType(Divider)),
      findsNothing,
      reason: 'لا شبكة أو فواصل ثقيلة بين الحقائق',
    );
    expect(
      find.descendant(of: file, matching: find.byIcon(Icons.print_rounded)),
      findsOneWidget,
      reason: 'طباعة واحدة ملاصقة لرقم الملف',
    );
    expect(
      find.descendant(of: phone, matching: find.byIcon(Icons.call_rounded)),
      findsOneWidget,
      reason: 'اتصال واحد ملاصق للهاتف',
    );
    expect(
      find.descendant(
        of: medical,
        matching: find.byIcon(Icons.medical_information_rounded),
      ),
      findsOneWidget,
    );
    expect(textIn(medical, 'المعلومات الطبية'), findsOneWidget);
    expect(textIn(medical, 'عرض المزيد'), findsNothing);
    expect(tester.widget<TextButton>(medical).onPressed, isNotNull);

    final cardRect = tester.getRect(card);
    final callRect = tester.getRect(find.byKey(const Key('pp-call')));
    expect(cardRect.contains(phoneRect.center), isTrue);
    expect(phoneRect.contains(callRect.center), isTrue);
  }

  void expectInlineHeader(WidgetTester tester) {
    final controls = find.byKey(const Key('pp-header-controls'));
    final name = find.byKey(const Key('pp-header-name'));
    final clinic = find.byKey(const Key('pp-header-clinic'));
    final back = find.byKey(const Key('pp-back'));
    final actions = find.byKey(const Key('pp-actions'));
    for (final finder in [controls, name, clinic, back, actions]) {
      expect(finder, findsOneWidget);
    }

    final controlsRect = tester.getRect(controls);
    final nameRect = tester.getRect(name);
    final clinicRect = tester.getRect(clinic);
    final backRect = tester.getRect(back);
    final actionsRect = tester.getRect(actions);
    expect(nameRect.center.dx, greaterThan(clinicRect.center.dx));
    expect(nameRect.right, greaterThan(controlsRect.center.dx));
    expect(clinicRect.left, lessThan(controlsRect.center.dx));
    expect(backRect.right, closeTo(controlsRect.right, 0.1));
    expect(actionsRect.left, closeTo(controlsRect.left, 0.1));
  }

  testWidgets('393: الاسم يمين والعيادة يسار والأزرار عند الحافتين', (
    tester,
  ) async {
    await mount(tester);
    expectInlineHeader(tester);
    expectInfoCard(tester);
    final name = tester.widget<Text>(find.byKey(const Key('pp-header-name')));
    expect(name.style?.fontSize, 21);
    expect(name.style?.fontWeight, FontWeight.w900);
    expect(tester.takeException(), isNull);
  });

  testWidgets('اسم عيادة عربي طويل كامل ويلتف بلا ellipsis', (tester) async {
    const longClinic =
        'عيادة الأسنان التخصصية الشاملة للعلاج والتقويم وزراعة الأسنان للأطفال والكبار';
    await mount(
      tester,
      patientName: 'ليلى',
      clinicName: longClinic,
      size: const Size(393, 900),
    );
    expectInlineHeader(tester);
    final clinicFinder = find.byKey(const Key('pp-header-clinic'));
    final clinicText = tester.widget<Text>(clinicFinder);
    expect(plainText(clinicText), longClinic);
    expect(clinicText.overflow, isNot(TextOverflow.ellipsis));
    expect(clinicText.maxLines == null || clinicText.maxLines! > 1, isTrue);
    expect(
      tester.getSize(clinicFinder).height,
      greaterThan(24),
      reason: 'الاسم الطويل يستعمل أكثر من سطر داخل منطقته',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('360 وخط 1.45 يتكدس عند الضرورة بلا overflow', (tester) async {
    await mount(tester, size: const Size(360, 800), scale: 1.45);
    expectInfoCard(tester);
    final controls = tester.getRect(
      find.byKey(const Key('pp-header-controls')),
    );
    final name = tester.getRect(find.byKey(const Key('pp-header-name')));
    final clinic = tester.getRect(find.byKey(const Key('pp-header-clinic')));
    final back = tester.getRect(find.byKey(const Key('pp-back')));
    expect(name.top, greaterThan(back.bottom));
    expect(clinic.top, greaterThan(name.bottom));
    expect(controls.contains(name.center), isTrue);
    expect(controls.contains(clinic.center), isTrue);

    // حتى عند التكبير تظل الحقائق في صفين: ملف/هاتف ثم عمر/معلومات.
    final file = tester.getRect(find.byKey(const Key('pp-header-file-code')));
    final phone = tester.getRect(find.byKey(const Key('pp-header-phone')));
    final age = tester.getRect(find.byKey(const Key('pp-header-age')));
    final medical = tester.getRect(find.byKey(const Key('pp-header-medical')));
    expect((file.center.dy - phone.center.dy).abs(), lessThanOrEqualTo(1));
    expect((age.center.dy - medical.center.dy).abs(), lessThanOrEqualTo(1));
    expect(age.top, greaterThanOrEqualTo(file.bottom));
    expect(age.top, greaterThanOrEqualTo(phone.bottom));
    expect(tester.takeException(), isNull);
  });

  testWidgets('393 وخط 1.45 يبقي بطاقة المعلومات والزر الطبي بلا overflow', (
    tester,
  ) async {
    await mount(tester, size: const Size(393, 800), scale: 1.45);
    expectInfoCard(tester);
    expect(find.byKey(const Key('pp-header-name')), findsOneWidget);
    expect(find.byKey(const Key('pp-header-clinic')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('المكتب يحتفظ بالهرمية ويعرض الحقائق أفقياً في عرض واسع', (
    tester,
  ) async {
    await mount(tester, desktop: true, size: const Size(1280, 800));
    expectInlineHeader(tester);
    expectInfoCard(tester);
    final file = tester.getRect(find.byKey(const Key('pp-header-file-code')));
    final phone = tester.getRect(find.byKey(const Key('pp-header-phone')));
    final age = tester.getRect(find.byKey(const Key('pp-header-age')));
    final medical = tester.getRect(find.byKey(const Key('pp-header-medical')));
    // الصفان ثابتان حتى في العرض الواسع: ملف/هاتف ثم عمر/معلومات.
    expect((file.center.dy - phone.center.dy).abs(), lessThanOrEqualTo(1));
    expect((age.center.dy - medical.center.dy).abs(), lessThanOrEqualTo(1));
    expect(age.top, greaterThanOrEqualTo(file.bottom));
    expect(age.top, greaterThanOrEqualTo(phone.bottom));
    expect(file.width, greaterThan(file.height));
    expect(tester.takeException(), isNull);
  });

  testWidgets('النقر المزدوج يحافظ على التحرير والزر الطبي يفتح النافذة', (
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

  testWidgets('زر المعلومات الطبية المستقل يفتح نافذة المعلومات بنقرة واحدة', (
    tester,
  ) async {
    await mount(tester);
    await tester.tap(find.byKey(const Key('pp-medical')));
    await tester.pump();
    expect(find.byKey(const Key('med-sheet')), findsOneWidget);
  });

  testWidgets('حجب الهاتف لا يخفي الاتصال ويحجب الزر الطبي', (tester) async {
    await mount(
      tester,
      staff: const {
        'id': 'restricted',
        'role': 'staff',
        'perms': {'patients.phones': false, 'patients.medical': false},
      },
    );
    expect(
      textIn(find.byKey(const Key('pp-header-phone')), '0911111111'),
      findsNothing,
    );
    expect(find.byKey(const Key('pp-call')), findsOneWidget);
    expect(find.byKey(const Key('pp-medical')), findsNothing);
  });

  testWidgets('الرمز يحرر يدوياً بالنقر المزدوج والطباعة من أيقونتها فقط', (
    tester,
  ) async {
    await mount(tester);
    final target = find.byKey(const Key('pp-file-code-edit-target'));
    final printButton = find.byKey(const Key('pp-file-code'));
    expect(
      find.descendant(of: target, matching: printButton),
      findsNothing,
      reason: 'هدف النقر المزدوج هو نص الرمز، لا أيقونة الطباعة',
    );

    await tester.tap(target);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byKey(const Key('file-code-manual')), findsNothing);
    expect(
      find.byKey(const Key('fc-save')),
      findsNothing,
      reason: 'النقرة المفردة على الرمز لا تفتح بطاقة الطباعة',
    );

    await tester.tap(printButton);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('fc-save')),
      findsOneWidget,
      reason: 'أيقونة الطباعة وحدها تفتح بطاقة الطباعة',
    );
    await tester.tapAt(const Offset(2, 2));
    await tester.pumpAndSettle();

    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(target);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(target);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('file-code-manual')), findsOneWidget);
  });

  testWidgets('غياب الكود يبقي المنح فقط ويخفي الإدخال اليدوي', (tester) async {
    await mount(tester, code: null);
    expect(find.byKey(const Key('pp-file-code-assign')), findsOneWidget);
    expect(find.byKey(const Key('pp-file-code-manual')), findsNothing);
    expect(find.byKey(const Key('pp-file-code-edit-target')), findsOneWidget);
  });
}
