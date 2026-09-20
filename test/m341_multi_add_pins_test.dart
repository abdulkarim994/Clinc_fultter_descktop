/// م341 — 🔴 **إضافةٌ متعدّدةٌ بلا إغلاق، وتثبيتُ العيادة والتاريخ**
///
/// ## طلبُ المالك (2026-09-03)
///
/// «إضافة زر إضافة متعدد مرة واحدة بدون إغلاق نافذة الإدخال الجديد من
/// الهاتف والكمبيوتر + إمكانية تجميد الخيارات بحيث عند إضافة تبقى نفسها
/// مثل العيادة المعالجة والتاريخ (لأن مرات ضيف بتاريخ قديم)».
///
/// ## القياسُ قبل التغيير (`add_record_screen.dart`)
///
/// * بعد الحفظ الناجح: `date = getCurrentDate()` **دائماً** (سطر 844)، ثمّ
///   `widget.onSaved?.call()` — وهو على الهاتف `Navigator.pop` وعلى المكتب
///   إغلاقُ اللوح. فلا سبيلَ لإضافةٍ ثانيةٍ بلا إعادة فتحٍ، ولا لإبقاء تاريخٍ
///   قديمٍ مختار.
/// * العيادةُ لا تُصفَّر بعد الحفظ في الشاشة نفسِها، لكنّ إعادةَ الفتح تُنشئ
///   حالةً جديدةً (`clinic = clinics.first`).
///
/// ## القرارُ الافتراضيُّ (أُبلغ المالكُ في الخطة ولم يعترض)
///
/// التثبيتُ **لجلسة التطبيق** لا يُحفظ في الإعدادات ولا يتزامن: سجلٌّ يُضاف
/// بتاريخٍ قديمٍ مثبَّتٍ سهواً يدخل دفترَ يومٍ آخر — فالمشبكُ ظاهرٌ دائماً،
/// ويزول بإعادة التشغيل.
///
/// ## ما يحرسه هذا الملف
///
/// §أ «حفظ وإضافة أخرى» يحفظ **ولا يُغلق** ويُفرغ الاسمَ — على الجهازين.
/// §ب بلا تثبيتٍ يعود التاريخُ إلى اليوم بعد الحفظ (السلوكُ القديم حرفاً).
/// §ج مع تثبيت التاريخ يبقى التاريخُ المختار بعد الحفظ **وبعد إعادة الفتح**.
/// §د مع تثبيت العيادة تبقى العيادةُ المختارة بعد إعادة الفتح.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/features/desktop/desktop_gate.dart';
import 'package:dental_clinic_flutter/features/desktop/widgets/add_record_dock.dart';
import 'package:dental_clinic_flutter/features/records/add_record_screen.dart'
    show AddRecordScreen;
import 'package:dental_clinic_flutter/features/records/record_entry_pins.dart';
import 'package:dental_clinic_flutter/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import 'staff_test_session.dart' show staffAdminSession;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;
  late ProviderContainer probe;
  setUp(() => tmp = Directory.systemTemp.createTempSync('m341_'));
  tearDown(() {
    debugForceDesktopUi = null;
    probe.dispose();
    tmp.deleteSync(recursive: true);
  });

  List<Override> ov() => [
        staffAdminSession(),
        dbDirProvider.overrideWithValue(tmp.path),
      ];

  Future<void> boot(WidgetTester t, {required bool desktop}) async {
    debugForceDesktopUi = desktop;
    t.view.physicalSize =
        desktop ? const Size(1600, 1000) : const Size(420, 1200);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    final c0 = ProviderContainer(overrides: ov());
    final auth = c0.read(authServiceProvider);
    await auth.register('doc@clinic.ly', 'secret12');
    await auth.login('doc@clinic.ly', 'secret12', remember: true);
    c0.read(reposProvider).settings.set('app.config', {
      'centerName': 'مركز الاختبار',
      'clinics': ['ع1', 'ع2'],
      'services': ['حشو', 'قلع'],
      'payments': ['كاش', 'تحويل'],
    });
    c0.dispose();
    probe = ProviderContainer(overrides: ov());
    await t.pumpWidget(ProviderScope(overrides: ov(), child: const DentalApp()));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
  }

  ProviderContainer appContainer(WidgetTester t) =>
      ProviderScope.containerOf(t.element(find.byType(DentalApp)));

  Future<void> openPhoneSheet(WidgetTester t) async {
    await t.tap(find.byKey(const Key('fab-add')), warnIfMissed: false);
    await t.pumpAndSettle();
    expect(find.byType(AddRecordScreen), findsOneWidget);
  }

  Future<void> openDesktopPanel(WidgetTester t) async {
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyN);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await t.pumpAndSettle();
    expect(find.byType(AddRecordSidePanel), findsOneWidget);
  }

  Future<void> fillMinimal(WidgetTester t, String name) async {
    await t.enterText(find.byKey(const Key('rec-name')), name);
    await t.enterText(find.byKey(const Key('rec-amount')), '100');
    await t.pumpAndSettle();
  }

  int recordsCount() => probe.read(reposProvider).records.count();

  String shownDate(WidgetTester t) {
    final texts = find.descendant(
        of: find.byKey(const Key('rec-date')), matching: find.byType(Text));
    return texts.evaluate().map((e) => (e.widget as Text).data ?? '').join(' ');
  }

  // ══════════════════════════════════════════════════════════════════════
  group('م341/أ — «حفظ وإضافة أخرى» لا يُغلق', () {
    testWidgets('🔴 الهاتف: الورقةُ تبقى مفتوحةً والاسمُ يُفرغ والسجلُّ يُحفظ',
        (t) async {
      await boot(t, desktop: false);
      await openPhoneSheet(t);
      final before = recordsCount();
      await fillMinimal(t, 'مريض أول');
      final more = find.byKey(const Key('rec-save-more'));
      expect(more, findsOneWidget,
          reason: '🔴 لا زرَّ «حفظ وإضافة أخرى» — كلُّ حفظٍ يُغلق الورقة');
      await t.ensureVisible(more);
      await t.tap(more);
      await t.pumpAndSettle();
      expect(recordsCount(), before + 1, reason: 'السجلُّ لم يُحفظ');
      expect(find.byType(AddRecordScreen), findsOneWidget,
          reason: '🔴 الورقةُ أُغلقت بعد الحفظ رغم طلب «إضافة أخرى»');
      final nameField =
          t.widget<TextField>(find.byKey(const Key('rec-name')));
      expect(nameField.controller?.text ?? '', isEmpty,
          reason: 'الاسمُ لم يُفرغ للإدخال التالي');
    });

    testWidgets('🔴 المكتب: اللوحُ يبقى مفتوحاً بعد «حفظ وإضافة أخرى»',
        (t) async {
      await boot(t, desktop: true);
      await openDesktopPanel(t);
      final before = recordsCount();
      await fillMinimal(t, 'مريض مكتب');
      await t.tap(find.byKey(const Key('rec-save-more')));
      await t.pumpAndSettle();
      expect(recordsCount(), before + 1);
      expect(find.byType(AddRecordSidePanel), findsOneWidget,
          reason: '🔴 اللوحُ أُغلق — onSaved نُودي مع «إضافة أخرى»');
    });

    testWidgets('فحصٌ مضادّ: «حفظ الزيارة» العاديُّ ما زال يُغلق الورقة',
        (t) async {
      await boot(t, desktop: false);
      await openPhoneSheet(t);
      await fillMinimal(t, 'مريض عادي');
      final save = find.byKey(const Key('rec-save'));
      await t.ensureVisible(save);
      await t.tap(save);
      await t.pumpAndSettle();
      expect(find.byType(AddRecordScreen), findsNothing,
          reason: 'السلوكُ القديم يجب أن يبقى حرفاً');
    });

    // م443 — 🔴 يومُ العرض المفتوح يُثبَّت: «حفظ وإضافة أخرى» تبقى عليه
    // (بلاغ المالك 20-09: «أضغط مرتين على دخل اليوم وأسحب ليومٍ سابق —
    // بزر + يتبعه، لكن الإضافة التالية بتاريخ اليوم الحقيقي»).
    testWidgets(
        '🔴 م443 — ورقةٌ بيوم عرضٍ سابق: الحفظُ وإضافةُ أخرى يبقيان على اليوم نفسِه',
        (t) async {
      await boot(t, desktop: false);
      // نفتح الورقة بيوم عرضٍ سابق (توأم السحب في بطاقة دخل اليوم):
      // initialDate يملأ الحقل عند الفتح — وبعد الحفظ يجب أن يبقى لا أن
      // يرجع لليوم الحقيقي.
      final prevDay = '2026-09-18'; // سابقٌ ليوم الاختبار الحقيقي
      // نفتح الورقة مباشرةً كـScaffold مستقل بحاويها الخاص (لا حاوي
      // DentalApp المستهلَك — عابر المزود يُرمى فيه فينهار). النموذج نفسُه
      // بـ initialDate كما تمرّره زرُّ + الحقيقي.
      final sheet = ProviderContainer(overrides: ov());
      addTearDown(sheet.dispose);
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: sheet,
          child: MaterialApp(
            home: Scaffold(
              body: AddRecordScreen(compact: true, initialDate: prevDay),
            ),
          ),
        ),
      );
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      expect(find.byType(AddRecordScreen), findsOneWidget);
      expect(shownDate(t), contains('2026/09/18'),
          reason: 'الورقةُ لم تفتح بيوم العرض');

      await fillMinimal(t, 'مريض يوم سابق');
      final more = find.byKey(const Key('rec-save-more'));
      await t.ensureVisible(more);
      await t.tap(more);
      await t.pumpAndSettle();
      // تاريخٌ غيرُ اليوم ⇒ يسأل التطبيقُ عن يوم الدخل (م101) — نجيب بتاريخ
      // الوثيقة كما يفعل المستخدم (وإلا بقي الحوار ولم يُحفظ شيء — عيبُ
      // الشاهد لا الكود، درس م341 نفسِه).
      final incomeDoc = find.byKey(const Key('income-day-doc'));
      if (incomeDoc.evaluate().isNotEmpty) {
        await t.tap(incomeDoc);
        await t.pumpAndSettle();
      }
      expect(find.byType(AddRecordScreen), findsOneWidget,
          reason: 'الورقةُ أُغلقت رغم «إضافة أخرى»');
      // 🔴 الجذر: بعد الحفظ يرجع التاريخ إلى startDate(today) لأن pinDate
      // لم يُفعَّل بيوم العرض — فيجب أن يبقى على 2026/09/18.
      expect(shownDate(t), contains('2026/09/18'),
          reason: '🔴 م443 — الإضافة التالية رجعت لليوم الحقيقي بدل المختار');
      // والتثبيت فُعِّل للجلسة: إعادة فتح الورقة تبدأ باليوم نفسه.
      await t.tap(find.byKey(const Key('rec-save')));
      await t.pumpAndSettle();
      // وقد يفتح حوارَ يوم الدخل ثانيةً (الحفظُ الأخير أيضاً بتاريخ سابق).
      final incomeDoc2 = find.byKey(const Key('income-day-doc'));
      if (incomeDoc2.evaluate().isNotEmpty) {
        await t.tap(incomeDoc2);
        await t.pumpAndSettle();
      }
      // نعيد الفتح على حاوي الورقة نفسِه (recordEntryPinsProvider عالميٌّ
      // لكلِّ حاوي — فنقرأ الحالة من حاويها لا من حاوي التطبيق).
      // التثبيت على حاوي الورقة — ونتحقق أن الفتح الجديد يستعيده.
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: sheet,
          child: MaterialApp(
            home: Scaffold(
              body: AddRecordScreen(compact: true),
            ),
          ),
        ),
      );
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      expect(shownDate(t), contains('2026/09/18'),
          reason: '🔴 م443 — إعادة الفتح لم تستعد يوم العرض المثبَّت');
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م341/ب-ج — تثبيتُ التاريخ', () {
    testWidgets('🔴 بلا تثبيت: التاريخُ يعود إلى اليوم بعد الحفظ (القديمُ حرفاً)',
        (t) async {
      await boot(t, desktop: false);
      // نُثبّت التاريخَ عبر حالة الجلسة **بلا** مشبك — فيُهمَل.
      appContainer(t).read(recordEntryPinsProvider.notifier).state =
          const RecordEntryPins(date: '2026-08-01', pinDate: false);
      await openPhoneSheet(t);
      expect(shownDate(t), isNot(contains('2026/08/01')),
          reason: 'تاريخٌ غيرُ مثبَّتٍ لا يُستعاد');
    });

    testWidgets('🔴 مع التثبيت: التاريخُ المختارُ يبقى بعد الحفظ وبعد إعادة الفتح',
        (t) async {
      await boot(t, desktop: false);
      appContainer(t).read(recordEntryPinsProvider.notifier).state =
          const RecordEntryPins(date: '2026-08-01', pinDate: true);
      await openPhoneSheet(t);
      expect(shownDate(t), contains('2026/08/01'),
          reason: '🔴 التاريخُ المثبَّتُ لم يُستعاد عند الفتح');
      final pin = find.byKey(const Key('rec-pin-date'));
      expect(pin, findsOneWidget, reason: '🔴 لا مشبكَ للتاريخ في الشاشة');

      await fillMinimal(t, 'مريض بتاريخ قديم');
      await t.ensureVisible(find.byKey(const Key('rec-save-more')));
      await t.tap(find.byKey(const Key('rec-save-more')));
      await t.pumpAndSettle();
      // تاريخٌ غيرُ اليوم ⇒ يسأل التطبيقُ عن يوم الدخل (م101) — نختار تاريخَ
      // الوثيقة كما يفعل المستخدم. (أوّلُ صياغةٍ لم تُجب فبقي الحوارُ مفتوحاً
      // ولم يُحفظ شيء — عيبُ الشاهد لا الكود.)
      final incomeDoc = find.byKey(const Key('income-day-doc'));
      if (incomeDoc.evaluate().isNotEmpty) {
        await t.tap(incomeDoc);
        await t.pumpAndSettle();
      }
      expect(shownDate(t), contains('2026/08/01'),
          reason: '🔴 التاريخُ عاد إلى اليوم رغم التثبيت');
      // بالاستعلام المباشر: حاويةُ الفحص بلا نطاقِ مالكٍ فـgetAll تعود فارغة.
      final last = probe
          .read(localDbProvider)
          .queryFirst('SELECT date FROM records ORDER BY rowid DESC LIMIT 1');
      expect('${last?['date']}', '2026-08-01',
          reason: 'السجلُّ حُفظ بالتاريخ المثبَّت');
    });

    testWidgets('نقرةُ المشبك تُثبّت وتُطلق، والحالةُ في الجلسة', (t) async {
      await boot(t, desktop: false);
      await openPhoneSheet(t);
      final pin = find.byKey(const Key('rec-pin-date'));
      await t.ensureVisible(pin);
      await t.tap(pin);
      await t.pumpAndSettle();
      expect(appContainer(t).read(recordEntryPinsProvider).pinDate, isTrue);
      await t.tap(pin);
      await t.pumpAndSettle();
      expect(appContainer(t).read(recordEntryPinsProvider).pinDate, isFalse);
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م341/د — تثبيتُ العيادة', () {
    testWidgets('🔴 العيادةُ المثبَّتةُ تُستعاد عند إعادة الفتح', (t) async {
      await boot(t, desktop: false);
      appContainer(t).read(recordEntryPinsProvider.notifier).state =
          const RecordEntryPins(clinic: 'ع2', pinClinic: true);
      await openPhoneSheet(t);
      expect(find.byKey(const Key('rec-pin-clinic')), findsOneWidget,
          reason: '🔴 لا مشبكَ للعيادة');
      final dd = t.widget<DropdownButtonFormField<String>>(
          find.byKey(const Key('rec-clinic')));
      expect(dd.initialValue, 'ع2',
          reason: '🔴 العيادةُ عادت إلى الأولى رغم التثبيت');
    });
  });
}
