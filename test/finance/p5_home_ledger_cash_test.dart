/// مراجعة wave B — **دفترُ اليوم يتبع قرارَ الكاش الموحّد** (قرار المالك:
/// «كاش» = «نقد» = «نقدي»، والمسافاتُ حول القيمة لا تهمّ).
///
/// قبل المراجعة كان دفترُ اليوم (`ledgerTotals.paidBy` · `dayAnalysesTotals`
/// · `AnalysisLink.isCash`) يقارن بالتسمية حرفياً: سجلُّ «نقد» يدخل المدفوعَ
/// الكليّ لكنه **يغيب عن بطاقة الكاش** (مفتاحٌ مستقلٌّ لا تقرؤه الشاشتان
/// `paidBy['كاش']`)، وتحليلُ «نقدي» يُحسب تحويلاً. والآن:
///   • توزيعُ الطريقة بمفتاحٍ قانوني: المرادفاتُ كلُّها على «كاش».
///   • **المجاميعُ لا تتغيّر بقرش** (القيمة/المدفوع/الصافي) — التوزيعُ وحدَه.
///   • 🔴 شاهدٌ سلبي: التوزيعُ بالتسمية الخام (السلوكُ القديم حرفياً) يُعطي
///     كاشاً أصغرَ ومفتاحاً «نقد» مستقلاً — فلو أُزيل التوحيدُ سقط الاختبار.
///
/// لا أزمنةَ في التوقّعات؛ اليومُ ثابتٌ ويُمرَّر صراحةً (`day:`).
library;

import 'package:dental_clinic_flutter/core/money.dart' show toCents;
import 'package:dental_clinic_flutter/features/records/home_logic.dart';
import 'package:flutter_test/flutter_test.dart';

const _day = '2025-03-10';

Map<String, Object?> _rec(String id, String pay, num amount,
        {bool analysis = false}) =>
    {
      'id': id,
      'date': _day,
      'name': 'مريض $id',
      'clinic': 'ع1',
      'service': analysis ? 'تحليل' : 'حشو',
      'payment': pay,
      'amount': amount,
      if (analysis) 'isAnalysis': 1,
      if (analysis) 'analysisName': 'سكر',
    };

/// نسخةٌ بالتسمية القانونية (المرادفات ⇒ «كاش» حرفياً).
List<Map<String, Object?>> _normalized(List<Map<String, Object?>> rows) => [
      for (final r in rows)
        {
          ...r,
          'payment': const {'كاش', 'نقد', 'نقدي'}
                  .contains('${r['payment']}'.trim())
              ? 'كاش'
              : r['payment'],
        },
    ];

Map<String, int> _fp(LedgerTotals t) => {
      'count': t.count,
      'value': toCents(t.value),
      'paid': toCents(t.paid),
      'remaining': toCents(t.remaining),
      'expense': toCents(t.expense),
      'net': toCents(t.net),
      for (final e in t.paidBy.entries) 'paidBy.${e.key}': toCents(e.value),
      for (final e in t.expenseBy.entries)
        'expenseBy.${e.key}': toCents(e.value),
    };

void main() {
  final records = [
    _rec('r1', 'كاش', 100),
    _rec('r2', 'نقد', 200),
    _rec('r3', ' نقدي ', 50.5),
    _rec('r4', 'تحويل', 300),
  ];

  group('مراجعة wave B — دفترُ اليوم والكاشُ الموحّد', () {
    test('المرادفاتُ كلُّها على «كاش»، والمجاميعُ كما هي بالقرش', () {
      final rows = todayLedgerRows(records, const [], const [], day: _day);
      expect(rows, hasLength(4));
      final t = ledgerTotals(rows);
      expect(t.paidBy.keys.toSet(), {'كاش', 'تحويل'},
          reason: 'لا مفتاحَ «نقد»/«نقدي» مستقلاً بجانب «كاش»');
      expect(toCents(t.paidBy['كاش']), 35050); // 100 + 200 + 50.5
      expect(toCents(t.paidBy['تحويل']), 30000);
      expect(toCents(t.paid), 65050);
      expect(toCents(t.paidBy['كاش']) + toCents(t.paidBy['تحويل']),
          toCents(t.paid),
          reason: 'كاش + تحويل = المدفوع الكلي');
    });

    test('بصمةُ الدفتر بالمرادفات = بصمتُه بعد توحيد التسمية (حقلاً بحقل)',
        () {
      final a = ledgerTotals(
          todayLedgerRows(records, const [], const [], day: _day));
      final b = ledgerTotals(todayLedgerRows(
          _normalized(records), const [], const [], day: _day));
      expect(_fp(a), _fp(b));
    });

    test('🔴 شاهدٌ سلبي: التوزيعُ بالتسمية الخام (القديم) يُسقط «نقد» من الكاش',
        () {
      final rows = todayLedgerRows(records, const [], const [], day: _day);
      // نسخةٌ حرفيةٌ من توزيع main قبل المراجعة: المفتاحُ = الطريقةُ كما هي.
      final legacy = <String, num>{};
      for (final x in rows) {
        if (x.isExpense || x.paid == 0) continue;
        x.effectiveParts.forEach((pm, amt) {
          if (amt != 0) legacy[pm] = (legacy[pm] ?? 0) + amt;
        });
      }
      expect(toCents(legacy['كاش']), 10000);
      expect(legacy.containsKey('نقد'), isTrue);
      final t = ledgerTotals(rows);
      expect(toCents(t.paidBy['كاش']), isNot(toCents(legacy['كاش'])),
          reason: 'لو عاد المفتاحُ الخام لتطابقا — فالاختبارُ يميّز فعلاً');
      // والمجموعُ نفسُه في الطريقتين (التوحيدُ لا يمسّ إلا التوزيع).
      var legacySum = 0;
      legacy.forEach((_, v) => legacySum += toCents(v));
      expect(legacySum, toCents(t.paid));
    });

    test('تحاليلُ اليوم: «نقدي»/« نقد» كاش، والمجموعُ لا يتغيّر', () {
      final an = [
        _rec('a1', 'نقدي', 40, analysis: true),
        _rec('a2', ' نقد', 15, analysis: true),
        _rec('a3', 'كاش', 5, analysis: true),
        _rec('a4', 'تحويل', 10, analysis: true),
        _rec('a5', 'دين', 7, analysis: true),
      ];
      final a = dayAnalysesTotals(an, day: _day);
      expect(toCents(a.cash), 6000);
      expect(toCents(a.transfer), 1700, reason: '«دين» ليس كاشاً كما كان');
      expect(toCents(a.cash) + toCents(a.transfer), 7700);
      final b = dayAnalysesTotals(_normalized(an), day: _day);
      expect(toCents(b.cash), toCents(a.cash));
      expect(toCents(b.transfer), toCents(a.transfer));
    });

    test('AnalysisLink.isCash بالمصنِّف الموحّد', () {
      bool cash(String p) =>
          AnalysisLink(name: 'سكر', amount: 1, payment: p).isCash;
      expect(cash('كاش'), isTrue);
      expect(cash('نقد'), isTrue);
      expect(cash(' نقدي '), isTrue);
      expect(cash('تحويل'), isFalse);
      expect(cash('دين'), isFalse);
      expect(cash(''), isFalse);
    });
  });
}
