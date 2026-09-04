/// م225 (مرحلة واحد من خطة م223) — **أوقفْ إعادةَ القراءة بلا سبب.**
///
///  ثلاثةُ إصلاحاتٍ كلُّها **تكافؤُ نتائجَ**، مقيسةٌ على بيانات م222:
///
///   ١. **آخرُ استعلامٍ ماليٍّ كان يمسح جدولَه.** `debts` وحدَه بلا عمود
///      `date` — تاريخُه في المدوّنة — فبقي تقريرُه الشهري على
///      `LIKE` فوق `json_extract`، ولا فهرسَ لذلك إطلاقاً (`SCAN debts`).
///      صار **شرطَ نطاقٍ على التعبير نفسِه** مع **فهرسِ تعبيرٍ** مطابق:
///      `SEARCH debts USING INDEX idx_debts_data_date`.
///
///   ٢. **شاشةُ الديون كانت تمسح الجدولَ مع كلِّ حرف** (12,800 صفٍّ لثمانية
///      أحرف). صارت القائمةُ من مزوّدٍ مذكّرٍ يراقب نبضتي البيانات وحدَهما.
///      قِيس: 244.9 ← 46.7 م.ث (‎5.2×) و12,800 ← 1,600 صفاً.
///
///   ٣. **لوحةُ المكتب كانت تمسح ثلاثةَ جداولَ مع كلِّ ضغطةِ مرشّح.** قِيس
///      لست ضغطات: 1,313 ← 240 م.ث (‎5.5×) و69,000 ← 11,500 صفاً.
///
///  **ولا رقمَ ماليَّ تغيّر:** حاجزُ م222 (النيّةُ المرجعية == قاعدةُ العميل
///  == إنتاج Postgres) أُعيد تشغيلُه على المراحل الأربع بعد كلِّ إصلاح.
///
///  ## لماذا الحرّاسُ هنا مزيجٌ من سلوكٍ ومصدر
///
///  التكافؤُ الحسابيُّ يُقاس **سلوكياً على قاعدةٍ حقيقية** — وهو الأهم.
///  أمّا «القراءةُ لا تتكرّر» فخصيصةُ **بنيةٍ** لا ناتج: مزوّدٌ يراقب نبضةً
///  خطأً (البحثَ أو المرشّحَ أو الإعدادات) يعود إلى الانحدار نفسِه وتبقى
///  كلُّ النتائج صحيحة — فلا يكشفه إلا حارسٌ على البنية.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/core/utils/uid.dart' show genId;
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// نصُّ عضوٍ واحدٍ من صنف: من توقيعه إلى إغلاقه (`\n  }` بمسافتين).
String _memberBody(String src, String signature) {
  final start = src.indexOf(signature);
  expect(start, greaterThan(0), reason: 'لم يُعثر على التوقيع: $signature');
  final end = src.indexOf('\n  }', start);
  expect(end, greaterThan(start));
  return src.substring(start, end);
}

int _count(String h, String n) =>
    (h.length - h.replaceAll(n, '').length) ~/ n.length;

void main() {
  group('م225/١ — تقريرُ الديون الشهري: نفسُ الرقم، وفهرسٌ بدل المسح', () {
    late Directory tmp;
    late LocalDb db;
    late Repositories repos;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('m225_');
      db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'));
      db.setOwnerUid('u1');
      repos = Repositories(db);
    });
    tearDown(() {
      db.close();
      tmp.deleteSync(recursive: true);
    });

    /// دَينٌ غيرُ مسدَّدٍ بتاريخٍ في المدوّنة (لا عمودَ `date` في `debts`).
    void seedDebt(String date, double remaining, {String status = 'unpaid'}) {
      repos.debts.upsertLocal({
        'id': genId(),
        'patient_name': 'مريض $date',
        'total_amount': remaining,
        'paid_amount': 0,
        'remaining': remaining,
        'status': status,
        'date': date, // ← يهبط في المدوّنة، وهو ما يقرؤه التقرير
        'clinic': 'ع1',
      });
    }

    test('الحدودُ الحرجة: الشهرُ يشمل حدَّيه ولا يتعدّاهما', () {
      // آخرُ يومٍ من السابق · أولُ الشهر · منتصفُه · آخرُه · أولُ التالي.
      seedDebt('2026-07-31', 100);
      seedDebt('2026-08-01', 200);
      seedDebt('2026-08-15', 300);
      seedDebt('2026-08-31', 400);
      seedDebt('2026-09-01', 500);

      final t = repos.debts.getMonthlyTotals('2026-08');
      expect(t, isNotNull);
      expect(t!.count, 3, reason: 'ثلاثةُ ديونٍ داخل أغسطس');
      expect(t.remaining, 900, reason: '200 + 300 + 400 — والحدودُ خارجه');
    });

    test('ديسمبر: النطاقُ يعبر السنةَ صحيحاً', () {
      seedDebt('2026-11-30', 10);
      seedDebt('2026-12-01', 20);
      seedDebt('2026-12-31', 30);
      seedDebt('2027-01-01', 40);
      final t = repos.debts.getMonthlyTotals('2026-12')!;
      expect(t.count, 2);
      expect(t.remaining, 50);
    });

    test('فبراير الكبيسة: 29 شباط داخلٌ في الشهر', () {
      seedDebt('2024-02-29', 77);
      seedDebt('2024-03-01', 88);
      final t = repos.debts.getMonthlyTotals('2024-02')!;
      expect(t.count, 1);
      expect(t.remaining, 77);
    });

    test('المسدَّدُ لا يُحتسب، وصفٌّ بلا تاريخٍ يسقط كما كان', () {
      seedDebt('2026-08-10', 500, status: 'paid');
      seedDebt('2026-08-11', 60);
      // دَينٌ بلا تاريخٍ في المدوّنة إطلاقاً — كان يسقط بـLIKE ويسقط بالنطاق.
      repos.debts.upsertLocal({
        'id': genId(),
        'patient_name': 'بلا تاريخ',
        'remaining': 999,
        'status': 'unpaid',
        'clinic': 'ع1',
      });
      final t = repos.debts.getMonthlyTotals('2026-08')!;
      expect(t.count, 1, reason: 'المسدَّدُ وعديمُ التاريخ خارجَ الحساب');
      expect(t.remaining, 60);
    });

    test('صيغةٌ شاذّة تتراجع إلى السلوك القديم بلا انفجار', () {
      seedDebt('2026-08-05', 25);
      for (final bad in ['2026', '2026-13', 'شهر', '2026-1', '2026/08']) {
        // لا يرمي، ويعيد نتيجةً (قد تكون صفراً) — الأهمُّ ألا يسقط.
        expect(() => repos.debts.getMonthlyTotals(bad), returnsNormally,
            reason: 'مدخل: $bad');
      }
      expect(repos.debts.getMonthlyTotals(''), isNull);
      expect(repos.debts.getMonthlyTotals(null), isNull);
    });

    test('الفهرسُ موجودٌ والخطةُ صارت فهرسيةً لا مسحاً', () {
      for (var i = 1; i <= 60; i++) {
        seedDebt('2026-08-${i % 28 + 1}'.replaceAllMapped(
            RegExp(r'-(\d)$'), (m) => '-0${m[1]}'), i * 1.0);
      }
      final idx = db.query(
          "SELECT name FROM sqlite_master WHERE type='index' "
          "AND name='idx_debts_data_date'");
      expect(idx, isNotEmpty,
          reason: 'فهرسُ التعبير جزءٌ من المخطَّط، فيصل الأجهزةَ القائمة');

      String planOf(String sql, List<Object?> ps) => db
          .query('EXPLAIN QUERY PLAN $sql', ps)
          .map((r) => '${r['detail']}')
          .join(' | ');

      final rangePlan = planOf(
          "SELECT COUNT(*) FROM debts WHERE _deleted = 0 "
          "AND status != 'paid' "
          "AND json_extract(data,'\$.date') >= ? "
          "AND json_extract(data,'\$.date') < ?",
          ['2026-08-01', '2026-09-01']);
      final likePlan = planOf(
          "SELECT COUNT(*) FROM debts WHERE _deleted = 0 "
          "AND status != 'paid' "
          "AND IFNULL(json_extract(data,'\$.date'),'') LIKE ?",
          ['2026-08%']);

      expect(rangePlan.toUpperCase(), contains('IDX_DEBTS_DATA_DATE'),
          reason: 'هذا هو مكسبُ م225 — فهرسٌ على التعبير نفسِه');
      expect(likePlan.toUpperCase(), contains('SCAN'),
          reason: 'ونظيرٌ يُثبت أن LIKE كان يمسح الجدول');
    });
  });

  group('م225/٢ — القراءةُ لا تتكرّر: حارسُ البنية', () {
    test('شاشةُ الديون: البناءُ لا يقرأ الجدولَ، والمزوّدُ مذكّرٌ صحيحاً', () {
      final src = File('lib/features/desktop/screens/debts_desktop.dart')
          .readAsStringSync();
      final build = _memberBody(src, 'Widget build(BuildContext context)');
      expect(build.contains('.getAll()'), isFalse,
          reason: 'الجذر: مسحٌ كاملٌ مع كلِّ حرفٍ يُكتب');
      // م230 — صار من **المصدر المشترك** لا من مزوّدٍ خاصٍّ بهذه الشاشة:
      // نسختان مذكّرتان لنفس الجدول تعنيان عملاً مضاعفاً واحتمالَ اختلافِ
      // شاشتين لحظةً. فالمزوّدُ الخاصُّ حُذف والمصدرُ واحد.
      // م303 — صارت اللوحةُ تقرأ **مقصورَ اليوم** (`dayMoneyTablesProvider`)،
      // وهو يُعيد `moneyTablesProvider` نفسَه حرفياً عند إطفاء مفتاحِه.
      // فمكسبُ م225 (لا مسحَ في البناء · مصدرٌ مذكَّرٌ مشترك) قائمٌ كما هو —
      // والحارسُ يقبل أيَّ مصدرٍ مذكَّرٍ من `money_tables.dart` ويرفض المسح.
      // م311 — وصارت تقرأ **الديونَ وحدَها** (`debtsOnlyProvider`): مصدرٌ
      // مذكَّرٌ في الملفِّ المشترك بنفسِ النبضات ونفسِ نتيجةِ `getAll()`،
      // والفرقُ في **ما لا يُقرأ** (السجلاتُ والتركيباتُ بلا مستهلك).
      expect(
          const [
            'moneyTablesProvider',
            'dayTablesProvider',
            'debtsOnlyProvider',
          ].any((n) => build.contains('ref.watch($n)')),
          isTrue,
          reason: 'اللوحةُ يجب أن تقرأ من مصدرٍ مذكَّرٍ مشترك');
      expect(src.contains('final desktopDebtsListProvider'), isFalse,
          reason: 'لا مزوّدَ ثانياً لنفس الجدول');

      final ms = File('lib/features/finance/money_tables.dart')
          .readAsStringSync();
      final prov = ms.substring(
          ms.indexOf('final moneyTablesProvider'),
          ms.indexOf('});', ms.indexOf('final moneyTablesProvider')));
      // يراقب نبضاتِ البيانات وحدَها — لا البحثَ ولا المرشّحَ ولا الإعدادات.
      expect(prov.contains('financeRevProvider'), isTrue);
      expect(prov.contains('patientsRevProvider'), isTrue);
      for (final wrong in [
        'debtsClinicFilterProvider',
        'appConfigProvider',
        'currencyProvider',
      ]) {
        expect(prov.contains(wrong), isFalse,
            reason: 'مراقبةُ $wrong تُبطل الذاكرةَ بلا تغيّرِ بيانات '
                '⇒ عودةٌ للانحدار مع كلِّ نتيجةٍ صحيحة');
      }
    });

    test('لوحةُ المكتب: البناءُ لا يمسح الجداولَ الثلاثة', () {
      final src = File('lib/features/desktop/screens/home_desktop.dart')
          .readAsStringSync();
      final build = _memberBody(src, 'Widget build(BuildContext context)');
      // م303 — صارت اللوحةُ تقرأ **مقصورَ اليوم** (`dayMoneyTablesProvider`)،
      // وهو يُعيد `moneyTablesProvider` نفسَه حرفياً عند إطفاء مفتاحِه.
      // فمكسبُ م225 (لا مسحَ في البناء · مصدرٌ مذكَّرٌ مشترك) قائمٌ كما هو —
      // والحارسُ يقبل أيَّ مصدرٍ مذكَّرٍ من `money_tables.dart` ويرفض المسح.
      // م356 — الدفترُ يتنقّل بين الأيام: المصدرُ المقصورُ صار عائلةً
      // `dayTablesForProvider(day)` (نفسُ الجسم حرفياً) — والحارسُ يقبلها.
      expect(
          const [
            'ref.watch(moneyTablesProvider)',
            'ref.watch(dayTablesProvider)',
            'ref.watch(dayTablesForProvider(day))',
          ].any(build.contains),
          isTrue,
          reason: 'اللوحةُ يجب أن تقرأ من مصدرٍ مذكَّرٍ مشترك');
      for (final t in ['records.getAll()', 'prosthetics.getAll()',
        'debts.getAll()']) {
        expect(build.contains(t), isFalse, reason: 'مسحٌ في البناء: $t');
      }
      // والقوائمُ ما زالت تصل الحسابات نفسَها — لم نحذف حساباً.
      expect(build.contains('todayLedgerRows(records, pros, debts, day: day)'), isTrue);

      // م230 — المزوّدُ انتقل إلى ملفٍ مشتركٍ باسمٍ محايد (`money_tables.dart`)
      // لأن نسخةَ الهاتف كانت محرومةً منه. فالحارسُ يقرؤه من موضعه الجديد.
      final ms = File('lib/features/finance/money_tables.dart')
          .readAsStringSync();
      final prov = ms.substring(
          ms.indexOf('final moneyTablesProvider'),
          ms.indexOf('});', ms.indexOf('final moneyTablesProvider')));
      expect(prov.contains('patientsRevProvider'), isTrue);
      expect(prov.contains('financeRevProvider'), isTrue);
      for (final wrong in [
        'rowTagsProvider',
        'appConfigProvider',
        'expensesRefreshProvider',
      ]) {
        expect(prov.contains(wrong), isFalse,
            reason: 'لا يغيّر صفوفَ السجلات/التركيبات/الديون: $wrong');
      }
      // ويجب أن يُنتج الثلاثةَ معاً — لا واحداً منها.
      expect(_count(prov, '.getAll()'), 3);
    });

    test('مزوّدٌ مذكّرٌ لا يقرأ المصادقة — درسُ م219 محفوظ', () {
      // دورةُ الاعتماد التي أسقطت 478 اختباراً كانت من مراقبةِ المصادقة
      // داخل سلسلة القاعدة. المزوّدان الجديدان لا يفعلانها.
      for (final f in [
        'lib/features/desktop/screens/debts_desktop.dart',
        'lib/features/finance/money_tables.dart',
      ]) {
        final src = File(f).readAsStringSync();
        for (final name in [
          'final desktopDebtsListProvider',
          'final moneyTablesProvider',
        ]) {
          final i = src.indexOf(name);
          if (i < 0) continue;
          final prov = src.substring(i, src.indexOf('});', i));
          expect(prov.contains('authProvider'), isFalse,
              reason: 'مراقبةُ المصادقة في سلسلة القاعدة = دورةُ اعتماد');
        }
      }
    });
  });
}
