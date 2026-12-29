/// م356 — 🔴 **بطاقةُ «دخل اليوم»: تاريخٌ مختصر، ونقرتان للتنقّل بين الأيام**
///
/// بلاغُ المالك (2026-09-04): «التاريخُ بلا سنة: الشهرُ واليومُ واسمُ اليوم،
/// والسنةُ حين ننتقل لسنةٍ ماضية · نقرتان على البطاقة ⇒ توهّجٌ وسحبٌ
/// يميناً/يساراً (أو الأسهم على المكتب) للتنقّل بين الأيام الماضية · لا تقدّمَ
/// بعد اليوم الحقيقي · نقرةٌ تُثبِّت اليومَ ويتوقّف التوهّج · زرُّ + بتاريخ
/// اليوم المفتوح · ضغطٌ مطوّل يعود لليوم».
///
/// ## القياسُ قبل التغيير (2297)
/// * البطاقةُ تعرض `2026-09-04` وتقرأ `getCurrentDate()` في 9 مواضع بالهاتف
///   و9 بالمكتب — لا مفهومَ «يومٍ مفتوح».
///
/// ## ما يحرسه هذا الملف
/// §أ الدوالُّ النقيّة: التسمية (السنةُ فقط عند اختلافها) · الإزاحةُ بسقف اليوم.
/// §ب `todayLedgerRows(day:)` يعرض اليومَ المطلوب.
/// §ج الهاتف: نقرتان ⇒ توهّج · سحبٌ يميناً ⇒ أمس (صفوفُ أمس تظهر واليومُ
///    يختفي) · سحبٌ يساراً ⇒ اليوم · سحبٌ يساراً ثانيةً لا يتجاوزه · نقرةٌ تُثبِّت ·
///    ضغطٌ مطوّل يعود لليوم.
/// §د المكتب: الأسهمُ حين مُسلَّحاً فقط · Esc يُطفئ.
/// §هـ حرّاسُ مصدر: زرُّ + في الصدفتَين وورقةُ الزيارة السريعة تفتح بتاريخ
///    اليوم المفتوح، والمكتبُ والهاتفُ كلاهما على الودجة المشتركة.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/utils/js_compat.dart' show getCurrentDate;
import 'package:dental_clinic_flutter/features/records/daily_income_screen.dart';
import 'package:dental_clinic_flutter/features/records/home_logic.dart';
import 'package:dental_clinic_flutter/features/records/ledger_day.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import 'staff_test_session.dart' show staffAdminSession;

String _live(String path) => File(path)
    .readAsLinesSync()
    .where((l) => !l.trimLeft().startsWith('//'))
    .join('\n');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('م356/أ — الدوالُّ النقيّة', () {
    test('🔴 التسمية (م357): الشهر رقم - اليوم رقم - اليوم كتابة، والسنةُ فقط حين تختلف', () {
      expect(ledgerDayLabel('2026-09-04', today: '2026-09-04'), '09-04 - الجمعة');
      expect(ledgerDayLabel('2026-01-01', today: '2026-09-04'), '01-01 - الخميس',
          reason: 'نفسُ السنة ⇒ بلا سنة');
      expect(ledgerDayLabel('2025-12-31', today: '2026-09-04'), '2025-12-31 - الأربعاء',
          reason: '🔴 سنةٌ ماضية ⇒ تُكتب السنة');
      expect(ledgerDayLabel('سيّئ', today: '2026-09-04'), 'سيّئ', reason: 'تاريخٌ تالفٌ يُعاد كما هو');
      expect(ledgerTitleFor('2026-09-04', today: '2026-09-04'), 'دخل اليوم');
      expect(ledgerTitleFor('2026-09-03', today: '2026-09-04'), 'دخل يوم');
    });

    test('🔴 الإزاحةُ بسقف اليوم: لا مستقبلَ أبداً، وعبورُ الشهر والسنة صحيح', () {
      const today = '2026-09-04';
      expect(shiftLedgerDay(today, -1, today: today), '2026-09-03');
      expect(shiftLedgerDay('2026-09-01', -1, today: today), '2026-08-31');
      expect(shiftLedgerDay('2026-01-01', -1, today: today), '2025-12-31');
      expect(shiftLedgerDay('2026-09-03', 1, today: today), today);
      expect(shiftLedgerDay(today, 1, today: today), today, reason: '🔴 السقفُ اليومُ الحقيقي');
      expect(shiftLedgerDay('2026-09-10', -1, today: today), today,
          reason: 'يومٌ مستقبليٌّ شاذٌّ يُرجَع إلى السقف');
      expect(ledgerOpenDayOrNull(getCurrentDate()), isNull);
      expect(ledgerOpenDayOrNull('2020-01-01'), '2020-01-01');
    });
  });

  group('م356/ب — دفترُ يومٍ محدَّد', () {
    test('todayLedgerRows(day:) يعرض صفوفَ اليوم المطلوب وحدَها', () {
      final today = getCurrentDate();
      final y = shiftLedgerDay(today, -1, today: today);
      Map<String, Object?> rec(String id, String name, String date) => {
            'id': id,
            'name': name,
            'date': date,
            'service': 'حشو',
            'payment': 'كاش',
            'amount': 100,
            'clinic': 'ع1',
            'createdAt': 1,
          };
      final recs = [rec('a', 'اليومي', today), rec('b', 'الأمسي', y)];
      expect(todayLedgerRows(recs, [], []).map((r) => r.name), ['اليومي']);
      expect(todayLedgerRows(recs, [], [], day: y).map((r) => r.name), ['الأمسي']);
      expect(todayLedgerRows(recs, [], [], day: today).map((r) => r.name), ['اليومي']);
    });
  });

  group('م356/ج — الهاتف', () {
    late Directory tmp;
    late ProviderContainer container;
    setUp(() => tmp = Directory.systemTemp.createTempSync('m356_'));
    tearDown(() => tmp.deleteSync(recursive: true));

    List<Override> ov() => [
      staffAdminSession(),
      dbDirProvider.overrideWithValue(tmp.path),
    ];

    Future<void> seed() async {
      final s = ProviderContainer(overrides: ov());
      final auth = s.read(authServiceProvider);
      await auth.register('doc@clinic.ly', 'secret12');
      await auth.login('doc@clinic.ly', 'secret12', remember: true);
      final repos = s.read(reposProvider);
      repos.settings.set('app.config', {
        'centerName': 'م',
        'clinics': ['ع1'],
        'services': ['حشو'],
        'payments': ['كاش'],
      });
      final today = getCurrentDate();
      final y = shiftLedgerDay(today, -1, today: today);
      void rec(String id, String name, String date, int amount) => repos.records.upsertLocal({
            'id': id,
            'name': name,
            'patient_name': name,
            'date': date,
            'service': 'حشو',
            'payment': 'كاش',
            'amount': amount,
            'clinic': 'ع1',
            'createdAt': DateTime.parse(date).millisecondsSinceEpoch + 1000,
          });
      rec('r-today', 'زيد اليومي', today, 100);
      rec('r-yest', 'عمرو الأمسي', y, 250);
      s.dispose();
    }

    Future<void> pump(WidgetTester t) async {
      container = ProviderContainer(overrides: ov());
      addTearDown(container.dispose);
      t.view.physicalSize = const Size(420, 1200);
      t.view.devicePixelRatio = 1.0;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            home: Directionality(
              textDirection: TextDirection.rtl,
              child: Scaffold(body: DailyIncomeScreen()),
            ),
          ),
        ),
      );
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
    }

    final card = find.byKey(const Key('ledger-day-card'));
    final armed = find.byKey(const Key('ledger-day-armed'));
    // م357 — السحبُ على الجدول (وسطُ الشاشة) لا على البطاقة.
    final swipe = find.byKey(const Key('ledger-swipe-area'));
    String label(WidgetTester t) => t.widget<Text>(find.byKey(const Key('ledger-day-label'))).data!;

    Future<void> doubleTap(WidgetTester t) async {
      await t.tap(card);
      await t.pump(const Duration(milliseconds: 60));
      await t.tap(card);
      // م361 — نبضةُ الهالة (نحو 7 ثوانٍ ثمّ تستقرّ) تجعل `pumpAndSettle`
      // هنا يتخطّى عمرَ إشعار التلميح (ثانيتان) فيختفي قبل التحقّق منه.
      // فالانتظارُ صار بمقدارِ مهلةِ تمييز النقرة وحدَها — والتأكيداتُ
      // المحروسةُ (ظهورُ الإشعار ثمّ انقضاؤه) كما هي حرفياً.
      await t.pump(const Duration(milliseconds: 350));
    }

    testWidgets('🔴 نقرتان ⇒ إطارٌ رفيعٌ + إشعارُ تلميح؛ سحبُ الجدول يساراً ⇒ أمس؛ يميناً ⇒ اليوم؛ ولا يتجاوزه',
        (t) async {
      await seed();
      await pump(t);
      final today = getCurrentDate();
      final y = shiftLedgerDay(today, -1, today: today);
      expect(find.text('زيد اليومي'), findsOneWidget);
      expect(find.text('عمرو الأمسي'), findsNothing);
      expect(label(t), startsWith('دخل اليوم • '));
      expect(label(t).contains(today.substring(0, 4)), isFalse,
          reason: '🔴 كانت تكتب السنةَ والشهرَ رقمياً');
      expect(label(t), endsWith(kLedgerWeekdays[DateTime.parse(today).weekday - 1]),
          reason: 'م357 — الشهر - اليوم - اليومُ كتابةً');
      expect(armed, findsNothing);
      expect(swipe, findsOneWidget, reason: 'م357 — منطقةُ السحب هي الجدول');

      // سحبٌ قبل التسليح لا يفعل شيئاً — لا على الجدول ولا على البطاقة.
      await t.fling(swipe, const Offset(-300, 0), 1200);
      await t.pumpAndSettle();
      expect(container.read(ledgerDayProvider), today, reason: 'لا تنقّلَ بلا نقرتَين');

      await doubleTap(t);
      expect(armed, findsOneWidget, reason: '🔴 لا إطارَ تسليح');
      expect(container.read(ledgerDayArmedProvider), isTrue);
      expect(find.text(kLedgerSwipeHint), findsOneWidget,
          reason: '🔴 م357 — التعليماتُ إشعارٌ لا شريطٌ داخل البطاقة');
      await t.pump(const Duration(milliseconds: 2600));
      await t.pumpAndSettle();
      expect(find.text(kLedgerSwipeHint), findsNothing, reason: 'إشعارُ ثانيتَين ثم يختفي');
      expect(armed, findsOneWidget, reason: 'التسليحُ باقٍ بعد اختفاء الإشعار');

      // م433 — السحبُ يعمل من أي مكانٍ في المحتوى — **بما فيه البطاقة**
      // (قرار المالك: «لا Slider في المنتصف»). فسحبُ البطاقة يساراً ⇒ أمس…
      // ونعود يميناً فوراً كي تكمل بقيةُ الاختبار من اليوم الحقيقي.
      await t.fling(card, const Offset(-300, 0), 1200);
      await t.pumpAndSettle();
      expect(container.read(ledgerDayProvider), y,
          reason: 'م433 — السحبُ يعمل من البطاقة أيضاً');
      await t.fling(card, const Offset(300, 0), 1200);
      await t.pumpAndSettle();
      expect(container.read(ledgerDayProvider), today, reason: 'عدنا لليوم');

      await t.fling(swipe, const Offset(-300, 0), 1200); // يساراً ⇒ أقدم (م357 مقلوب)
      await t.pumpAndSettle();
      expect(container.read(ledgerDayProvider), y);
      expect(find.text('عمرو الأمسي'), findsOneWidget, reason: '🔴 صفوفُ أمس لا تظهر');
      expect(find.text('زيد اليومي'), findsNothing);
      expect(label(t), startsWith('دخل يوم • '));
      expect(armed, findsOneWidget, reason: 'التسليحُ يبقى أثناء التنقّل');

      await t.fling(swipe, const Offset(300, 0), 1200); // يميناً ⇒ أحدث
      await t.pumpAndSettle();
      expect(container.read(ledgerDayProvider), today);
      expect(find.text('زيد اليومي'), findsOneWidget);

      await t.fling(swipe, const Offset(300, 0), 1200);
      await t.pumpAndSettle();
      expect(container.read(ledgerDayProvider), today, reason: '🔴 تجاوزَ اليومَ الحقيقي');
      expect(t.takeException(), isNull);
    });

    testWidgets('م433 — سحبٌ خفيفٌ تحت العتبة لا يبدّل اليوم (لا تنقّلَ عرضيّ)', (t) async {
      await seed();
      await pump(t);
      final today = getCurrentDate();
      await doubleTap(t);
      expect(container.read(ledgerDayArmedProvider), isTrue);

      // سحبٌ بسرعةٍ دون عتبة 120 — يجب ألّا يبدّل اليوم (حراسةٌ ضد
      // التنقّل العرضيّ حين صارت منطقةُ السحب كلَّ الشاشة).
      await t.fling(swipe, const Offset(-300, 0), 80);
      await t.pumpAndSettle();
      expect(container.read(ledgerDayProvider), today,
          reason: '🔴 سحبٌ تحت العتبة بدّل اليوم — العتبةُ مكسورة');
      expect(t.takeException(), isNull);
    });

    testWidgets('🔴 م433 — نقرةٌ واحدة لا تُطفئ التوهّج؛ نقرتان تُطفئانه؛ ضغطٌ مطوّل يعود لليوم', (t) async {
      await seed();
      await pump(t);
      final today = getCurrentDate();
      final y = shiftLedgerDay(today, -1, today: today);
      await doubleTap(t);
      await t.fling(swipe, const Offset(-300, 0), 1200);
      await t.pumpAndSettle();
      expect(container.read(ledgerDayProvider), y);

      // م433 — 🔴 النقرةُ الواحدة **لا تُطفئ** (قرار المالك الصريح):
      // «لا تقم بإيقاف التوهج بضغطة واحدة» — كانت تُطفئ منذ م356.
      await t.tap(card);
      await t.pumpAndSettle(const Duration(milliseconds: 400)); // مهلةُ تمييز النقرة
      expect(container.read(ledgerDayArmedProvider), isTrue,
          reason: '🔴 م433 — النقرةُ الواحدة أطفأت التوهّج — ممنوع');
      expect(armed, findsOneWidget, reason: 'التوهّجُ باقٍ بعد نقرةٍ واحدة');
      expect(container.read(ledgerDayProvider), y, reason: 'اليومُ المختارُ ثابت');
      expect(ledgerOpenDayOrNull(container.read(ledgerDayProvider)), y,
          reason: 'زرُّ + سيفتح بتاريخ اليوم المفتوح');

      // والسحبُ يبقى يعمل — لا «تثبيت» بنقرةٍ واحدة بعد الآن.
      await t.fling(swipe, const Offset(300, 0), 1200);
      await t.pumpAndSettle();
      expect(container.read(ledgerDayProvider), today, reason: 'السحبُ يعمل ما دام مسلَّحاً');
      await t.fling(swipe, const Offset(-300, 0), 1200);
      await t.pumpAndSettle();
      expect(container.read(ledgerDayProvider), y);

      // م433 — الإطفاءُ بنقرتين — ثم لا سحبَ يُحرّك اليوم.
      await doubleTap(t);
      await t.pumpAndSettle(const Duration(milliseconds: 900)); // يكتمل التلاشي
      expect(container.read(ledgerDayArmedProvider), isFalse,
          reason: '🔴 م433 — نقرتان لم تُطفئا التوهّج');
      expect(armed, findsNothing, reason: 'التوهّجُ انطفأ بعد التلاشي');
      await t.fling(swipe, const Offset(300, 0), 1200);
      await t.pumpAndSettle();
      expect(container.read(ledgerDayProvider), y, reason: 'بعد الإطفاء لا سحبَ يُحرّك اليوم');

      await t.longPress(card);
      await t.pumpAndSettle();
      expect(container.read(ledgerDayProvider), today, reason: '🔴 الضغطُ المطوّل لم يعد لليوم');
      expect(find.text('زيد اليومي'), findsOneWidget);
      expect(t.takeException(), isNull);
    });
  });

  group('م356/د — المكتب: الأسهم', () {
    testWidgets('🔴 الأسهمُ تعمل حين مُسلَّحاً فقط، بسقف اليوم، وEsc يُطفئ', (t) async {
      final c = ProviderContainer();
      addTearDown(c.dispose);
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: const MaterialApp(
            home: Scaffold(
              body: Center(
                child: LedgerDayGestures(
                  desktop: true,
                  child: SizedBox(width: 250, height: 90, child: ColoredBox(color: Colors.green)),
                ),
              ),
            ),
          ),
        ),
      );
      final today = getCurrentDate();
      final y = shiftLedgerDay(today, -1, today: today);
      final card = find.byKey(const Key('ledger-day-card'));

      await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await t.pump();
      expect(c.read(ledgerDayProvider), today, reason: 'بلا تسليحٍ لا تنقّل');

      await t.tap(card);
      await t.pump(const Duration(milliseconds: 60));
      await t.tap(card);
      await t.pumpAndSettle();
      expect(c.read(ledgerDayArmedProvider), isTrue);
      // (م359 — الهالةُ صارت في زخرفة البطاقة نفسِها؛ هنا ودجةُ إيماءاتٍ عارية.)
      expect(find.text(kLedgerArrowsHint), findsOneWidget, reason: 'إشعارُ تلميح المكتب');

      // م357 — مقلوب: الأيسرُ أقدم، الأيمنُ أحدث.
      await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await t.pump();
      expect(c.read(ledgerDayProvider), y, reason: '🔴 السهمُ الأيسر ⇒ يومٌ أقدم');
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await t.pump();
      expect(c.read(ledgerDayProvider), today);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await t.pump();
      expect(c.read(ledgerDayProvider), today, reason: '🔴 تجاوزَ اليوم');
      await t.pump(const Duration(seconds: 3)); // انقضاءُ إشعار التلميح
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pump();
      expect(c.read(ledgerDayArmedProvider), isFalse);
      expect(t.takeException(), isNull);
    });
  });

  group('م356/هـ — حرّاسُ مصدر', () {
    test('زرُّ + في الصدفتَين وورقةُ الزيارة السريعة يفتحان بتاريخ اليوم المفتوح، والبطاقتان على الودجة المشتركة', () {
      final shell = _live('lib/features/shell/app_shell.dart');
      expect(shell, contains('ledgerOpenDayOrNull(ref.read(ledgerDayProvider))'));
      final desk = _live('lib/features/desktop/desktop_shell.dart');
      expect(desk, contains('ledgerOpenDayOrNull(ref.read(ledgerDayProvider))'));
      final phone = _live('lib/features/records/daily_income_screen.dart');
      expect(phone, contains('LedgerDayGestures('));
      expect(phone, contains('LedgerSwipeArea('), reason: 'م357 — السحبُ على الجدول');
      expect(phone, contains('final day = ledgerOpenDayOrNull(_day)'));
      expect(phone.contains('getCurrentDate(),\n        )) {'), isFalse,
          reason: 'حارسُ اليوم المقفل على اليوم المفتوح');
      final home = _live('lib/features/desktop/screens/home_desktop.dart');
      expect(home, contains('LedgerDayGestures('));
      expect(home, contains('LedgerSwipeArea('), reason: 'م357 — السحبُ على الجدول');
      expect(home, contains('final day = ledgerOpenDayOrNull(_day)'));
      for (final screen in [phone, home]) {
        expect('initialDate: day,'.allMatches(screen), hasLength(2));
        expect(screen, contains('initialPatient: target.visitDraft'));
        expect(screen, contains('patientId: target.patientId'));
      }
      expect(home, contains('dayTablesForProvider(day)'));
      expect(phone, contains('dayTablesForProvider(day)'));
      final add = _live('lib/features/records/add_record_screen.dart');
      expect(add, contains('late String date = widget.initialDate ?? getCurrentDate();'));
      final qv = _live('lib/features/patients/quick_visit_sheet.dart');
      expect(qv, contains('late String date = widget.initialDate ?? getCurrentDate();'));
    });
  });
}
