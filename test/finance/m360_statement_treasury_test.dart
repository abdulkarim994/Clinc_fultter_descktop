/// م360 — «كشف الحساب = كلُّ ما يدخل الخزينة» (قرار المالك 2026-09-04).
///
/// ## ما يُثبته هذا الملف
///
///   ١) على عيّنة م222 (6000 صفٍّ بتركيباتٍ دَينيةٍ وغير دَينية وتحاليل
///      ودفعاتٍ عابرة): مجموعُ الكشف لكلِّ شهرٍ = `treasuryTotals.grand`
///      + `analysesTotals.total` **بالقرش**، ولكلِّ عيادةٍ على حدة.
///   ٢) كلُّ فلترٍ يطابق شريحةَ الخزينة نظيرتَه (تركيبات/تحاليل/كاش/دفعات).
///   ٣) 🔴 شواهدٌ سلبية: قراءةُ التركيبة من `amount` (السلوكُ القديم) أو
///      إسقاطُ التحاليل **يُخلّان** المساواة — فالشاهدُ يميّز فعلاً.
///   ٤) القواعدُ الحدّية: أصلُ الدين غير المدفوع وصفوف `isDebt`/`isPros`
///      لا تدخل؛ التركيبةُ الدَّينية تدخل عبر دفعتها بـ`_fullAmount`.
library;

import 'package:dental_clinic_flutter/core/money.dart' show sumMoney, toCents;
import 'package:dental_clinic_flutter/core/utils/js_compat.dart';
import 'package:dental_clinic_flutter/features/finance/statement_logic.dart';
import 'package:dental_clinic_flutter/features/finance/treasury_logic.dart';
import 'package:flutter_test/flutter_test.dart';

import 'money_db_fixture.dart';

typedef JMap = Map<String, Object?>;

int _grandCents(List<StatementGroup> g) => toCents(statementTotals(g).grand);

void main() {
  late MoneyFixture fx;
  setUpAll(() => fx = buildMoneyFixture());
  tearDownAll(() => fx.dispose());

  List<StatementGroup> st(String m,
          {Set<String>? cats, List<JMap>? pros}) =>
      financialStatement(fx.records, pros ?? fx.prosthetics, fx.debts,
          from: '$m-01', to: '$m-31', categories: cats);

  TreasurySlice slice(String m) => TreasurySlice(m,
      byIncomeDate: true,
      records: fx.records, prosthetics: fx.prosthetics, debts: fx.debts);

  int wantCents(TreasurySlice s) =>
      toCents(treasuryTotals(s).grand) + toCents(analysesTotals(s).total);

  group('م360/أ — مساواةٌ بالقرش مع الخزينة على كلِّ شهر', () {
    test('إجماليُّ الكشف = grand + تحاليل', () {
      expect(fx.months, isNotEmpty);
      var loaded = 0;
      for (final m in fx.months) {
        final s = slice(m);
        expect(_grandCents(st(m)), wantCents(s), reason: 'شهر $m');
        if (treasuryTotals(s).prosPaid > 0 && analysesTotals(s).total > 0) {
          loaded++;
        }
      }
      expect(loaded, greaterThan(0),
          reason: '🔴 لا شهرَ فيه تركيباتٌ وتحاليلُ معاً ⇒ الشاهدُ لا يحرس');
    });

    test('لكلِّ عيادة: المجموع = كاش + تحويل + مدفوع التركيبات + تحاليل',
        () {
      for (final m in fx.months) {
        final s = slice(m);
        final byClinic = {for (final g in st(m)) g.clinic: g.total};
        for (final c in fx.clinics) {
          final want = toCents(clinicCash(s, c)) +
              toCents(clinicXfer(s, c)) +
              toCents(clinicProsTotalPaid(s, c)) +
              toCents(clinicAnalyses(s, c).total);
          expect(toCents(byClinic[c] ?? 0), want, reason: '$m / $c');
        }
      }
    });
  });

  group('م360/ب — كلُّ فلترٍ يطابق شريحتَه في الخزينة', () {
    test('«تركيبات» = prosPaid (كانت صفراً)', () {
      var sum = 0;
      for (final m in fx.months) {
        final want = toCents(treasuryTotals(slice(m)).prosPaid);
        expect(_grandCents(st(m, cats: {kStatementKindPros})), want,
            reason: m);
        sum += want;
      }
      expect(sum, greaterThan(0));
    });

    test('«تحاليل» = analysesTotals.total (كانت مستبعدة)', () {
      var sum = 0;
      for (final m in fx.months) {
        final want = toCents(analysesTotals(slice(m)).total);
        expect(_grandCents(st(m, cats: {kStatementKindAnalysis})), want,
            reason: m);
        sum += want;
      }
      expect(sum, greaterThan(0));
    });

    test('«كاش» = كاش السجلات + كاش التركيبات + كاش التحاليل', () {
      for (final m in fx.months) {
        final s = slice(m);
        final want = toCents(treasuryTotals(s).cash) +
            toCents(prosPaidByMethod(s.pros, s.pdPays).cash) +
            toCents(analysesTotals(s).cash);
        expect(_grandCents(st(m, cats: {'كاش'})), want, reason: m);
      }
    });

    test('«دفعات ديون» = العادية + دفعات ديون التركيبات؛ و«دين» مرادفُها',
        () {
      var sum = 0;
      for (final m in fx.months) {
        final s = slice(m);
        var want = toCents(sumMoney(s.regDebtPays, 'amount'));
        for (final r in s.pdPays) {
          want += toCents(jsOr(r['_fullAmount'], r['amount']));
        }
        expect(_grandCents(st(m, cats: {kStatementKindDebtPay})), want,
            reason: m);
        expect(_grandCents(st(m, cats: {kStatementLegacyDebtCategory})), want,
            reason: '$m — «دين»');
        sum += want;
      }
      expect(sum, greaterThan(0));
    });

    test('سطرُ التفصيل: كاش + تحويل = الإجمالي، والتحاليلُ جزءٌ منه', () {
      for (final m in fx.months) {
        final t = statementTotals(st(m));
        expect(toCents(t.cash) + toCents(t.xfer), toCents(t.grand), reason: m);
        expect(toCents(t.analyses), toCents(analysesTotals(slice(m)).total));
      }
    });
  });

  group('م360/ج — شواهدٌ سلبية وقواعدٌ حدّية', () {
    test('🔴 قراءةُ التركيبة من amount (السلوك القديم) تُخلّ المساواة', () {
      final legacyPros = <JMap>[
        for (final p in fx.prosthetics) {...p, 'total': p['amount']},
      ];
      var broke = false;
      for (final m in fx.months) {
        if (_grandCents(st(m, pros: legacyPros)) != wantCents(slice(m))) {
          broke = true;
          break;
        }
      }
      expect(broke, isTrue,
          reason: '🔴 لو تساوى الكشفُ القديمُ مع الخزينة فالشاهدُ لا يميّز');
    });

    test('🔴 إسقاطُ التحاليل يُخلّ المساواة', () {
      final noAnalyses = {
        for (final k in kStatementKinds)
          if (k != kStatementKindAnalysis) k,
      };
      var broke = false;
      for (final m in fx.months) {
        if (_grandCents(st(m, cats: noAnalyses)) != wantCents(slice(m))) {
          broke = true;
          break;
        }
      }
      expect(broke, isTrue);
    });

    test('أصلُ الدين غير المدفوع وصفوف isDebt/isPros والتوثيقُ لا تدخل', () {
      const d = '2030-01-05';
      final recs = <JMap>[
        {'date': d, 'name': 'أ', 'clinic': 'ع1', 'payment': 'دين', 'amount': 900},
        {'date': d, 'name': 'ب', 'clinic': 'ع1', 'payment': 'كاش', 'amount': 100, 'isDebt': 1},
        {'date': d, 'name': 'ج', 'clinic': 'ع1', 'payment': 'كاش', 'amount': 100, 'isPros': 1},
        {'date': d, 'name': 'د', 'clinic': 'ع1', 'payment': 'كاش', 'amount': 100, 'service': 'مراجعة'},
        {'date': d, 'name': 'هـ', 'clinic': 'ع1', 'payment': 'كاش', 'amount': 70, 'service': 'حشو'},
      ];
      final g = financialStatement(recs, const [], const [],
          from: '2030-01-01', to: '2030-01-31');
      expect(statementTotals(g).grand, 70);
      expect(g.single.patients.single.kind, kStatementKindVisit);
    });

    test('التركيبةُ الدَّينية لا تدخل بنفسها؛ دفعتُها تدخل بـ_fullAmount', () {
      final pros = <JMap>[
        {'id': 'p1', 'date': '2030-01-05', 'name': 'س', 'clinic': 'ع1', 'payment': 'دين', 'total': 500, 'isDebt': 1, 'prosType': 'جسر'},
        {'id': 'p2', 'date': '2030-01-05', 'name': 'ص', 'clinic': 'ع1', 'payment': 'تحويل', 'total': 300, 'isDebt': 0, 'amount': 0},
      ];
      final debts = <JMap>[
        {'id': 'd1', 'type': 'prosthetic', 'prostheticId': 'p1'},
      ];
      final recs = <JMap>[
        {'date': '2030-01-06', 'name': 'س', 'clinic': 'ع1', 'payment': 'كاش', 'amount': 120, '_fullAmount': 200, 'isDebtPayment': 1, 'debtId': 'd1', 'service': 'تركيبات (دفعة أولى)'},
      ];
      List<StatementGroup> g({Set<String>? cats}) => financialStatement(
          recs, pros, debts,
          from: '2030-01-01', to: '2030-01-31', categories: cats);
      // 300 (غير الدَّينية بكامل total) + 200 (الدفعة بـ_fullAmount) — لا 500.
      expect(statementTotals(g()).grand, 500);
      final pay = g(cats: {kStatementKindDebtPay}).single.patients.single;
      expect(pay.kind, kStatementKindPros, reason: 'دفعةُ دينِ تركيبةٍ نوعُها تركيبات');
      expect(pay.amount, 200);
      expect(pay.service, 'تركيبات (دفعة أولى)');
      expect(statementTotals(g(cats: {kStatementKindPros})).grand, 500,
          reason: 'تركيبات = غير الدَّينية + دفعاتُ الدَّينية');
      expect(statementTotals(g(cats: {'تحويل'})).grand, 300);
    });
  });
}
