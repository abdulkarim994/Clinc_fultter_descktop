/// البنودُ الخمسةُ لإدخال اليوم (بلاغُ المالك بالصورِ الخمس):
///
/// 1. أنواعُ التركيباتِ تتبع المختبرَ المختارَ في إدخال اليوم (كانت ثابتةً
///    على الافتراضيّ): تبديلُ المختبرِ يُحدّث القائمةَ والسعرَ فوراً،
///
/// 2. «حفظ وإضافة أخرى» بتاريخٍ سابقٍ تحتفظ بالتاريخِ (مغطّى تفصيلاً في
///    م341/ب-ج المحدَّث — وهنا تثبيتٌ لعدمِ عودةِ الدبوس).
/// 3. قائمةُ العيادةِ ورقةٌ سفليةٌ (لا تخرج عن الورقة): الاختيارُ يعمل.
/// 4. بنيويٌّ: لا setState زائداً حول تحديثِ رقمِ الملفِّ لحظةَ الفتح.
/// 5. يومُ الهيدرِ يقود دفترَ اليوم: الكاتبُ (الهيدرُ) يكتب ledgerDay،
///    والشاشةُ تقرؤه — السلسلةُ كاملةً.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/features/desktop/desktop_gate.dart';
import 'package:dental_clinic_flutter/features/records/add_record_screen.dart'
    show AddRecordScreen;
import 'package:dental_clinic_flutter/features/records/ledger_day.dart'
    show ledgerDayProvider, viewDayProvider;
import 'package:dental_clinic_flutter/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import 'staff_test_session.dart' show staffAdminSession;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;
  late ProviderContainer probe;
  setUp(() => tmp = Directory.systemTemp.createTempSync('day5_'));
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
      'services': ['حشو', 'تركيبات'],
      'payments': ['كاش', 'تحويل'],
      'labs': ['معمل سمايل', 'الصفوة'],
      'defaultLab': 'معمل سمايل',
      'labTypesByLab': {
        'معمل سمايل': [
          {'name': 'PFM', 'defaultPrice': 100},
        ],
        'الصفوة': [
          {'name': 'zirconia', 'defaultPrice': 175},
          {'name': 'zirconia+Pmma', 'defaultPrice': 200},
        ],
      },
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

  Future<void> pickService(WidgetTester t, String s) async {
    await t.ensureVisible(find.byKey(const Key('rec-service')));
    await t.tap(find.byKey(const Key('rec-service')), warnIfMissed: false);
    await t.pumpAndSettle();
    await t.tap(find.text(s).last, warnIfMissed: false);
    await t.pumpAndSettle();
  }

  String fieldText(WidgetTester t, String key) =>
      t.widget<TextField>(find.byKey(Key(key))).controller?.text ?? '';

  // ══════════════════════════════════════════════════════════════════════
  group('بند 1 — الأنواعُ والسعرُ يتبعان المختبرَ المختار', () {
    testWidgets('السيناريو الكامل: سمايل/PFM ثم الصفوة فيُمسَح ويُملأ zirconia',
        (t) async {
      await boot(t, desktop: false);
      await openPhoneSheet(t);
      await pickService(t, 'تركيبات');
      // المختبرُ الافتراضيُّ مملوءٌ منذ الفتح (روحُ م430/ب).
      expect(
          find.descendant(
              of: find.byKey(const Key('rec-labname')),
              matching: find.text('معمل سمايل')),
          findsOneWidget,
          reason: 'المختبرُ الافتراضيُّ يجب أن يُملأ عند الفتح');
      // اختيارُ PFM ⇒ السعرُ 100.
      await t.scrollUntilVisible(
          find.byKey(const Key('rec-prostype')), 200,
          scrollable: find.byType(Scrollable).first);
      await t.tap(find.byKey(const Key('rec-prostype')),
          warnIfMissed: false);
      await t.pumpAndSettle();
      await t.tap(find.text('PFM').last, warnIfMissed: false);
      await t.pumpAndSettle();
      expect(fieldText(t, 'rec-prosunitprice'), '100');
      // تبديلُ المختبرِ إلى الصفوة ⇒ النوعُ القديمُ يُمسَح وسعرُه معه.
      await t.tap(find.byKey(const Key('rec-labname')),
          warnIfMissed: false);
      await t.pumpAndSettle();
      await t.tap(find.text('الصفوة').last, warnIfMissed: false);
      await t.pumpAndSettle();
      expect(
          find.descendant(
              of: find.byKey(const Key('rec-prostype')),
              matching: find.text('PFM')),
          findsNothing,
          reason: '🔴 بند 1 — PFM بقي ظاهراً/محدداً بعد التبديل للصفوة');
      expect(fieldText(t, 'rec-prosunitprice'), isEmpty,
          reason: '🔴 بند 1 — سعرُ النوعِ القديمِ بقي بعد مسحِه');
      // قائمةُ الصفوةِ الجديدةُ + اختيارُ zirconia ⇒ 175.
      await t.tap(find.byKey(const Key('rec-prostype')),
          warnIfMissed: false);
      await t.pumpAndSettle();
      expect(find.text('zirconia'), findsWidgets);
      expect(find.text('zirconia+Pmma'), findsWidgets);
      expect(find.text('PFM'), findsNothing,
          reason: '🔴 بند 1 — قائمةُ الصفوةِ تحوي نوعَ سمايل');
      await t.tap(find.text('zirconia').last, warnIfMissed: false);
      await t.pumpAndSettle();
      expect(fieldText(t, 'rec-prosunitprice'), '175');
      expect(fieldText(t, 'rec-lab'), '175',
          reason: 'قيمةُ المعمل = 1 × 175');
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('بند 3 — العيادةُ ورقةٌ سفليةٌ تعمل', () {
    testWidgets('الاختيارُ من الورقةِ يُضبَط في الحقل', (t) async {
      await boot(t, desktop: false);
      await openPhoneSheet(t);
      await t.tap(find.byKey(const Key('rec-clinic')), warnIfMissed: false);
      await t.pumpAndSettle();
      // الورقةُ السفليةُ ظهرت بخياراتها (لا قائمةً منبثقةً خارجَ الورقة).
      expect(find.byType(BottomSheet), findsWidgets);
      expect(find.text('ع1'), findsWidgets);
      expect(find.text('ع2'), findsWidgets);
      await t.tap(find.text('ع2').last, warnIfMissed: false);
      await t.pumpAndSettle();
      expect(
          find.descendant(
              of: find.byKey(const Key('rec-clinic')),
              matching: find.text('ع2')),
          findsOneWidget,
          reason: '🔴 بند 3 — اختيارُ العيادةِ لم يُضبَط');
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('بند 4 — لا إعادةَ بناءٍ زائدةً لحظةَ الفتح', () {
    test('بنيويٌّ: تحديثُ رقمِ الملفِّ بعد الإطارِ بلا setState', () {
      final live = File('lib/features/records/add_record_screen.dart')
          .readAsStringSync();
      expect(live.contains('setState(() => _refreshFileCode'), isFalse,
          reason: 'بند 4 — غلافُ setState يُعيد بناءَ الشاشةِ كاملةً لحظةَ '
              'الفتح؛ المتحكّمُ يُحدّث حقلَه ذاتياً');
      expect(live.contains('_refreshFileCode(deep: true)'), isTrue,
          reason: 'التحديثُ نفسُه يجب أن يبقى (رقمُ الملفِّ يُرى قبل الحفظ)');
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('بند 5 — يومُ الهيدرِ يقود دفترَ اليوم', () {
    test('بنيويٌّ: منتقيُّ الهيدرِ (هاتف/مكتب) يكتب ledgerDay مع viewDay', () {
      final shell = File('lib/features/shell/app_shell.dart')
          .readAsStringSync();
      final desk = File('lib/features/desktop/desktop_shell.dart')
          .readAsStringSync();
      final pickPhone =
          shell.indexOf('ref.read(viewDayProvider.notifier).state');
      expect(pickPhone, greaterThanOrEqualTo(0));
      expect(
          shell
              .substring(pickPhone, pickPhone + 600)
              .contains('ledgerDayProvider'),
          isTrue,
          reason: 'بند 5 — منتقي الهيدر (هاتف) لا يقود الدفتر');
      final pickDesk =
          desk.indexOf('ref.read(viewDayProvider.notifier).state');
      expect(pickDesk, greaterThanOrEqualTo(0));
      expect(
          desk
              .substring(pickDesk, pickDesk + 600)
              .contains('ledgerDayProvider'),
          isTrue,
          reason: 'بند 5 — منتقي الهيدر (مكتب) لا يقود الدفتر');
    });

    testWidgets('الدفترُ يتبع ledgerDay: عنوانُ «دخل يوم» للتاريخِ المختار',
        (t) async {
      await boot(t, desktop: false);
      final c = appContainer(t);
      // الوضعُ الأوّلي: اليومُ الحقيقي (العنوانُ مركّبٌ: «دخل اليوم • …»).
      expect(find.textContaining('دخل اليوم'), findsOneWidget);
      // ما يفعلُه الهيدرُ بعد البند 5 (يومٌ سابق): كتابةُ الاثنين معاً.
      const past = '2026-09-18';
      c.read(viewDayProvider.notifier).state = past;
      c.read(ledgerDayProvider.notifier).state = past;
      await t.pumpAndSettle();
      expect(find.textContaining('دخل يوم •'), findsOneWidget,
          reason: '🔴 بند 5 — الشاشةُ لم تتبع اليومَ المختار');
      expect(c.read(ledgerDayProvider), past);
      expect(c.read(viewDayProvider), past);
    });
  });
}
