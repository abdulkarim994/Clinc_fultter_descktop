/// م281/ي-1 — وصلُ **الأرباح** بالقراءة المقصورة، على المنصّتين معاً.
///
/// ## ما يختلف عن الخزينة
///
/// الخزينةُ شهرٌ واحدٌ ونقطة. أمّا الأرباحُ فثلاثةُ عروضٍ بثلاثةِ مدَياتٍ
/// مختلفة، **ولكلٍّ مصيدتُه**:
///
///   • **الشهرية** ⇒ شهرٌ واحد. كالخزينة.
///   • **السنوية** ⇒ السنةُ المختارة **والسابقةُ معاً**، لأن التقريرَ
///     يعرض مقارنةَ العام بالعام. قراءةُ سنةٍ واحدةٍ تُسقط المقارنةَ صامتةً.
///   • **قائمةُ السنوات** ⇒ **كلُّ** السنوات. وهذه أخطرُ الثلاث: لو حُسبت
///     من القوائم المقصورة لرأت سنتين فقط، فتختفي سنواتٌ من المنتقي ولا
///     يستطيع المالكُ اختيارَها إطلاقاً.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/features/finance/money_tables.dart';
import 'package:dental_clinic_flutter/features/finance/profits_logic.dart';
import 'package:flutter_test/flutter_test.dart';

import 'money_db_fixture.dart';

String liveCode(String path) => File(path)
    .readAsLinesSync()
    .where((l) {
      final t = l.trimLeft();
      return !t.startsWith('//') && !t.startsWith('///');
    })
    .join('\n');

/// 🔴 **المقارنةُ بالقروش الصحيحة لا بالعشريات.**
///
/// جمعُ الأعداد العشرية في الحاسوب **غيرُ تجميعيّ**: (أ+ب)+ج قد يخالف
/// أ+(ب+ج) في آخر بتّاتها. والقراءةُ المقصورةُ تُرجع الصفوفَ بترتيبٍ آخر،
/// فيختلف تراكمُ الجمع بمقدار **جزءٍ من عشرة ملايين** — وهو **ليس فرقاً
/// ماليّاً**: المالُ يُعرض ويُخزَّن بالقرش.
///
/// فتُقارن القروشُ، **ويُحرَس أنّ الفرقَ الخامَ دون نصفِ قرشٍ فعلاً** —
/// كي لا تُخفي هذه المقارنةُ فرقاً حقيقياً وسط الضجيج.
int cents(num v) => (v * 100).round();

void expectSameMoney(List<num> scoped, List<num> full, {required String why}) {
  expect(scoped.length, full.length, reason: why);
  for (var i = 0; i < full.length; i++) {
    final raw = (scoped[i] - full[i]).abs();
    expect(raw < 0.005, isTrue,
        reason: '$why — الفرقُ الخامُ $raw يبلغ قرشاً أو أكثر عند الحقل $i');
    expect(cents(scoped[i]), cents(full[i]),
        reason: '$why — اختلفت القروشُ عند الحقل $i');
  }
}

const _mobile = 'lib/features/finance/profits_section.dart';
const _desktop = 'lib/features/desktop/screens/profits_desktop.dart';

void main() {
  group('م281 — الأرباحُ على القراءة المقصورة', () {
    late MoneyFixture fx;

    setUpAll(() => fx = buildMoneyFixture());
    tearDownAll(() => fx.dispose());

    test('١ — الشهرية: صفرُ فرقٍ على حقول التقرير الخمسةَ عشر', () {
      for (final m in fx.months) {
        final full = getMonthlyReport(
            fx.records, fx.prosthetics, fx.debts, m, 50);
        final scoped = getMonthlyReport(
            fx.repos.records.getForMonth(m).cast(),
            fx.repos.prosthetics.getForMonth(m).cast(),
            fx.debts,
            m,
            50);
        // العددان (recCount/prosCount) صحيحان فيُقارَنان تماماً.
        expect([scoped.recCount, scoped.prosCount],
            [full.recCount, full.prosCount], reason: 'عددُ صفوف $m اختلف');
        expectSameMoney(
          [
            scoped.recCash, scoped.recXfer, scoped.recTotal,
            scoped.recDoctor, scoped.recClinic,
            scoped.prosRevenue, scoped.prosLabCost, scoped.prosProfit,
            scoped.prosDoctor, scoped.prosClinic, scoped.doctorTotal,
            scoped.clinicTotal, scoped.grandTotal,
          ],
          [
            full.recCash, full.recXfer, full.recTotal,
            full.recDoctor, full.recClinic,
            full.prosRevenue, full.prosLabCost, full.prosProfit,
            full.prosDoctor, full.prosClinic, full.doctorTotal,
            full.clinicTotal, full.grandTotal,
          ],
          why: 'شهر $m',
        );
      }
    });

    test('٢ — السنوية: صفرُ فرقٍ بمدى السنتين (المختارة والسابقة)', () {
      final years = {for (final m in fx.months) m.substring(0, 4)};
      for (final y in years) {
        final prev = '${int.parse(y) - 1}';
        final r = yearsRange([prev, y]);
        final scopedRecs = fx.repos.records
            .getForRange(r.from, r.toExcl)
            .cast<Map<String, Object?>>();
        final scopedPros = fx.repos.prosthetics
            .getForRange(r.from, r.toExcl)
            .cast<Map<String, Object?>>();

        num expensesOf(String m) => 0;
        final full = yearReport(y,
            records: fx.records,
            prosthetics: fx.prosthetics,
            debts: fx.debts,
            doctorPct: 50,
            expensesOf: expensesOf);
        final scoped = yearReport(y,
            records: scopedRecs,
            prosthetics: scopedPros,
            debts: fx.debts,
            doctorPct: 50,
            expensesOf: expensesOf);

        // التقريرُ السنويُّ = مجموعُ أشهره حرفياً، فمقارنةُ الإجماليات
        // تكفي لكشفِ أيِّ شهرٍ ضاع.
        expect(scoped.months.length, full.months.length);
        for (var i = 0; i < full.months.length; i++) {
          expectSameMoney([scoped.months[i].revenue],
              [full.months[i].revenue],
              why: 'شهرُ ${full.months[i].month} في سنة $y');
        }

        final ytFull = yearTotals(y,
            records: fx.records,
            prosthetics: fx.prosthetics,
            debts: fx.debts);
        final ytScoped = yearTotals(y,
            records: scopedRecs, prosthetics: scopedPros, debts: fx.debts);
        expectSameMoney(
            [ytScoped.cash, ytScoped.xfer, ytScoped.prosDoc,
              ytScoped.prosCash, ytScoped.prosXfer],
            [ytFull.cash, ytFull.xfer, ytFull.prosDoc,
              ytFull.prosCash, ytFull.prosXfer],
            why: 'إجماليُّ سنة $y');
      }
    });

    test('٣ — 🔴 قائمةُ السنوات من القاعدة تطابق حسابَها الكامل', () {
      final fromDb = <String>{
        ...fx.repos.records.distinctYears(),
        ...fx.repos.prosthetics.distinctYears(),
        '${DateTime.now().year}',
      }.toList()
        ..sort((a, b) => b.compareTo(a));
      final fromFull = profitYears(fx.records, fx.prosthetics);
      expect(fromDb, fromFull,
          reason: 'قائمةُ السنوات اختلفت — سنةٌ تختفي من المنتقي');
      // والسنةُ الحاليةُ موجودةٌ دائماً ولو بلا بيانات (وإلا لم يستطع
      // المالكُ اختيارَها في يناير).
      expect(fromDb, contains('${DateTime.now().year}'));
    });

    test('٤ — 🔴 الشاهدُ السالب: مدى سنةٍ واحدةٍ يُسقط المقارنةَ السنوية',
        () {
      // العيبُ المُعاد عمداً: قراءةُ السنةِ المختارة وحدَها. الشاهدُ يجب
      // أن يُظهر فرقاً في **السنة السابقة** — وإلا فاختبارُ ٢ لا يحرس.
      final y = fx.months.first.substring(0, 4);
      final prev = '${int.parse(y) - 1}';

      // نبني بياناتٍ في السنة السابقة كي يكون للمقارنة معنى.
      fx.records.add({
        'id': 'y1-prevyear',
        'patient_name': 'مريضُ السنةِ السابقة',
        'name': 'مريضُ السنةِ السابقة',
        'date': '$prev-06-15',
        'clinic': fx.clinics.first,
        'amount': 777,
        'payment': 'كاش',
        'service': 'زيارة',
      });

      final bothRange = yearsRange([prev, y]);
      final bothRecs =
          fx.repos.records.getForRange(bothRange.from, bothRange.toExcl);
      // القراءةُ من القاعدة لا ترى الصفَّ المضافَ في الذاكرة، فنحاكي
      // المدى على القائمة نفسِها لتكون المقارنةُ عادلة.
      List<Map<String, Object?>> inRange(String from, String toExcl) => [
            for (final r in fx.records)
              if ('${r['date'] ?? ''}'.compareTo(from) >= 0 &&
                  '${r['date'] ?? ''}'.compareTo(toExcl) < 0)
                r,
          ];
      expect(bothRecs, isNotNull); // استُعمل للتأكّد أنّ المدى يُبنى

      num expensesOf(String m) => 0;
      final prevFromBoth = yearReport(prev,
          records: inRange(bothRange.from, bothRange.toExcl),
          prosthetics: fx.prosthetics,
          debts: fx.debts,
          doctorPct: 50,
          expensesOf: expensesOf);
      final onlyRange = yearsRange([y]);
      final prevFromOne = yearReport(prev,
          records: inRange(onlyRange.from, onlyRange.toExcl),
          prosthetics: fx.prosthetics,
          debts: fx.debts,
          doctorPct: 50,
          expensesOf: expensesOf);

      expect(prevFromBoth.revenue == prevFromOne.revenue, isFalse,
          reason: '🔴 مدى سنةٍ واحدةٍ لم يُسقط شيئاً ⇒ اختبارُ ٢ لا يحرس '
              'المقارنةَ السنوية');

      fx.records.removeWhere((r) => r['id'] == 'y1-prevyear');
    });

    test('٥ — مدى السنتين لا يبتلع سنةً ثالثة', () {
      final r = yearsRange(['2025', '2026']);
      expect(r.from, '2025-01');
      expect(r.toExcl, '2027-01');
      // وسنواتٌ فاسدةٌ أو فارغةٌ ⇒ مدىً فارغٌ لا مفتوح.
      expect(yearsRange(const <String>[]).from, '');
      expect(yearsRange(['سيء']).from, '');
      expect(fx.repos.records.getForRange('', '').length, 0);
      // ومدىً مقلوبٌ لا يسحب الجدول.
      expect(fx.repos.records.getForRange('2026-09', '2026-01').length, 0);
    });

    test('٦ — 🔴 حارسُ النظير: التوأمان كلاهما على المصدر المقصور', () {
      for (final f in [_mobile, _desktop]) {
        final code = liveCode(f);
        expect(code.contains('monthMoneyTablesProvider('), isTrue,
            reason: '$f لا يستعمل مصدرَ الشهر المقصور (§17-٣)');
        expect(code.contains('rangeMoneyTablesProvider('), isTrue,
            reason: '$f لا يستعمل مصدرَ المدى للعرض السنويّ (§17-٣)');
        expect(code.contains('profitYearsProvider'), isTrue,
            reason: '$f يحسب السنواتَ بمسحِ القوائم لا من القاعدة');
      }
    });

    test('٧ — 🔴 عائلتا المزوّد `autoDispose` — وإلا نما الاستهلاكُ بالزمن',
        () {
      // اكتشافٌ من التنفيذ: عائلةُ مزوّدٍ بلا تخلُّصٍ تلقائيٍّ تحتفظ بمُدخلةٍ
      // لكلِّ مفتاحٍ **إلى الأبد**. فالتنقُّلُ بين الشهور يُراكم نسخاً حتى
      // تعود القاعدةُ كلُّها إلى الذاكرة — **فيُبطَل مكسبُ ي-1 من حيث جاء**،
      // ويُنقض حارسُ م229/٥ («ذاكرتان لنفس البيانات») من بابٍ خفيّ.
      final src = liveCode('lib/features/finance/money_tables.dart');
      for (final fam in const [
        'monthMoneyTablesProvider',
        'rangeMoneyTablesProvider',
      ]) {
        final i = src.indexOf('final $fam');
        expect(i, greaterThan(0), reason: '$fam غير موجود');
        final decl = src.substring(i, src.indexOf('(ref', i));
        expect(decl.contains('autoDispose'), isTrue,
            reason: '🔴 $fam بلا autoDispose ⇒ الذاكرةُ تنمو بعددِ الشهور '
                'التي زارها المستخدم، وهو نقيضُ «لا ينمو مع الزمن»');
      }
    });

    test('٨ — 🔴 لا يُحسب `profitYears` من قوائمَ مقصورة', () {
      // المصيدةُ الأخطر: `profitYears(records, prosthetics)` على قوائمَ
      // مقصورةٍ يرى سنتين فقط ⇒ تختفي سنواتٌ من المنتقي **بصمت**.
      for (final f in [_mobile, _desktop]) {
        expect(liveCode(f).contains('profitYears('), isFalse,
            reason: '$f يستدعي profitYears على قوائمَ قد تكون مقصورة');
      }
    });
  });
}
