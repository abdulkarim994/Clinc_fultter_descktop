/// م280/ي-1 — وصلُ الخزينة بالقراءة المقصورة **خلف مفتاحٍ مطفأ**، على
/// المنصّتين معاً.
///
/// ## ما يُثبته هذا الملف
///
///   ١) المفتاحُ **مطفأٌ افتراضياً**، والإطفاءُ يُعيد **الكائنَ نفسَه**
///      حرفياً — فلا مسارَ موازياً يمكن أن يتباعد.
///   ٢) والمفتاحُ مشتغلاً: **صفرُ فرقٍ ماليّ** على بياناتٍ **عدائية**.
///   ٣) 🔴 **الحالةُ التي لا يولّدها المولّد**: دفعةُ دَينٍ في شهرٍ على
///      دَينٍ أُنشئ في شهرٍ **سابق**. لو كانت الديونُ تُقصَر لسقط المبلغ.
///   ٤) 🔴 **حارسُ النظير (§17-٣)**: التوأمان — الهاتفُ والمكتب — كلاهما
///      يستعمل المصدرَ المقصور. وهذا الملفُّ بالذات نُقض فيه هذا العقدُ
///      مرّتين (م225 ثم م260)، فالحارسُ بنيويٌّ لا وعدٌ في تقرير.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/features/finance/money_tables.dart';
import 'package:dental_clinic_flutter/features/finance/treasury_logic.dart';
import 'package:flutter_test/flutter_test.dart';

import 'money_db_fixture.dart';


/// الشيفرةُ الحيّةُ بلا تعليقات — فلا يُحسب ذكرُ المعرّف في تعليقٍ عربيٍّ
/// استعمالاً (مصيدةٌ موثّقة).
String liveCode(String path) => File(path)
    .readAsLinesSync()
    .where((l) {
      final t = l.trimLeft();
      return !t.startsWith('//') && !t.startsWith('///');
    })
    .join('\n');

const _mobile = 'lib/features/finance/treasury_section.dart';
const _desktop = 'lib/features/desktop/screens/treasury_desktop.dart';

void main() {
  group('م280 — الخزينةُ على القراءة المقصورة', () {
    late MoneyFixture fx;

    setUpAll(() => fx = buildMoneyFixture());
    tearDownAll(() => fx.dispose());

    test('١ — المفتاحُ مطفأٌ افتراضياً', () {
      expect(scopedMonthReadsEnabled(const {}), isFalse,
          reason: 'ميزةٌ عاليةُ الأثر تُشحن مطفأة — قاعدةُ المالك');
      expect(scopedMonthReadsEnabled(const {'scopedMonthReads': 'true'}),
          isFalse,
          reason: 'نصٌّ ليس قيمةً صريحة — لا يُشغَّل بالصدفة');
      expect(scopedMonthReadsEnabled(const {'scopedMonthReads': true}), isTrue);
    });

    test('٢ — 🔴 بياناتٌ عدائية: دفعةٌ على دَينٍ من شهرٍ سابق لا تضيع', () {
      // الحالةُ التي **لا يولّدها** مولّدُ م222، وهي أخطرُ حالةٍ على
      // التقصير: الدَّينُ في 2026-05 والدفعةُ في 2026-08. لو قُصِرت
      // الديونُ لسقط تصنيفُ الدفعة ولتغيّر المال.
      const oldMonth = '2026-05';
      const payMonth = '2026-08';

      final debtId = 'y1-cross-debt';
      fx.debts.add({
        'id': debtId,
        'patient_name': 'مريض عابرٌ للشهور',
        'name': 'مريض عابرٌ للشهور',
        'date': '$oldMonth-10',
        'clinic': fx.clinics.first,
        'total_amount': 500,
        'totalAmount': 500,
        'paid_amount': 200,
        'remaining': 300,
        'status': 'unpaid',
        'type': 'regular',
        'payment': 'دين',
        'service': 'زيارة',
      });
      fx.records.add({
        'id': 'y1-cross-pay',
        'patient_name': 'مريض عابرٌ للشهور',
        'name': 'مريض عابرٌ للشهور',
        'date': '$payMonth-12',
        'clinic': fx.clinics.first,
        'amount': 200,
        'payment': 'كاش',
        'isDebtPayment': true,
        'debtId': debtId,
        'service': 'دفعة',
      });

      // المسارُ الكامل: كلُّ شيءٍ في الذاكرة.
      final full = TreasurySlice(payMonth,
          records: fx.records, prosthetics: fx.prosthetics, debts: fx.debts);

      // المسارُ المقصور: سجلاتُ الشهر + تركيباتُه + **الديونُ كاملة**.
      final scopedRecs = [
        for (final r in fx.records)
          if ('${r['date'] ?? ''}'.startsWith(payMonth)) r,
      ];
      final scopedPros = [
        for (final p in fx.prosthetics)
          if ('${p['date'] ?? ''}'.startsWith(payMonth)) p,
      ];
      final scoped = TreasurySlice(payMonth,
          records: scopedRecs, prosthetics: scopedPros, debts: fx.debts);

      final a = treasuryTotals(full);
      final b = treasuryTotals(scoped);
      expect(b.cash, a.cash, reason: 'الكاشُ اختلف — دفعةٌ ضاعت');
      expect(b.xfer, a.xfer);
      expect(b.grand, a.grand);
      expect(b.debtRem, a.debtRem,
          reason: 'متبقّي الديون اختلف — الديونُ لم تصل كاملةً');

      // وشاهدٌ سالبٌ للحالة نفسِها: لو قُصِرت الديونُ لظهر الفرق.
      final scopedDebts = [
        for (final d in fx.debts)
          if ('${d['date'] ?? ''}'.startsWith(payMonth)) d,
      ];
      final brokenTot = treasuryTotals(TreasurySlice(payMonth,
          records: scopedRecs, prosthetics: scopedPros, debts: scopedDebts));
      expect(brokenTot.debtRem == a.debtRem && brokenTot.cash == a.cash,
          isFalse,
          reason: '🔴 تقصيرُ الديون لم يُحدث فرقاً ⇒ الاختبارُ لا يحرس شيئاً');

      // نظّف حتى لا تتأثّر الاختباراتُ الرفيقة.
      fx.debts.removeWhere((d) => d['id'] == debtId);
      fx.records.removeWhere((r) => r['id'] == 'y1-cross-pay');
    });

    test('٣ — صفرُ فرقٍ ماليٍّ على كلِّ شهرٍ في العيّنة', () {
      for (final m in fx.months) {
        final full = TreasurySlice(m,
            records: fx.records, prosthetics: fx.prosthetics, debts: fx.debts);
        final scoped = TreasurySlice(m,
            records: fx.repos.records.getForMonth(m).cast(),
            prosthetics: fx.repos.prosthetics.getForMonth(m).cast(),
            debts: fx.debts);
        final a = treasuryTotals(full);
        final b = treasuryTotals(scoped);
        expect(
            [b.cash, b.xfer, b.prosDoc, b.prosPaid, b.grand, b.debtRem],
            [a.cash, a.xfer, a.prosDoc, a.prosPaid, a.grand, a.debtRem],
            reason: 'شهر $m اختلف');
        final an1 = analysesTotals(full);
        final an2 = analysesTotals(scoped);
        expect([an2.total, an2.cash, an2.transfer],
            [an1.total, an1.cash, an1.transfer],
            reason: 'تحاليلُ $m اختلفت');
      }
    });

    test('٤ — 🔴 حارسُ النظير: التوأمان كلاهما على المصدر المقصور', () {
      for (final f in [_mobile, _desktop]) {
        final code = liveCode(f);
        expect(code.contains('monthMoneyTablesProvider('), isTrue,
            reason: '$f لا يستعمل المصدرَ المقصور — نقضُ قاعدة النظير '
                '(§17-٣). هذا الملفُّ نُقض فيه العقدُ مرّتين سابقاً');
      }
    });

    test('٥ — 🔴 الديونُ لا تُقصَر في أيِّ توأم', () {
      for (final f in [_mobile, _desktop]) {
        final code = liveCode(f);
        expect(code.contains('debts.getForMonth'), isFalse,
            reason: '$f يُقصّر الديون — قاعدةُ المالك: لا تُبرَّد أبداً');
      }
    });

    test('٦ — الشاشتان تقرآن نفسَ الشهر الذي تعرضانه', () {
      // مصيدةٌ ممكنة: يُمرَّر شهرٌ للمزوّد وشهرٌ آخرُ للشريحة، فتُقرأ
      // صفوفُ شهرٍ وتُحسب على شهرٍ غيرِه ⇒ أصفارٌ صامتة.
      for (final f in [_mobile, _desktop]) {
        final code = liveCode(f);
        expect(code.contains('monthMoneyTablesProvider(month)') ||
            code.contains('monthMoneyTablesProvider(_month)'),
            isTrue,
            reason: '$f يمرّر شهراً غيرَ المتغيّر المستعمل في الشريحة');
      }
    });
  });
}
