/// م-مرحلة5 — **توحيدُ الكاش** (كاش = نقد = نقدي، مقصوصة) و**إصلاحُ أرقام
/// المصروفات العربية** في مسار الطباعة.
///
/// ## ما يُثبته هذا الملف (بالقرش — البصمةُ الماليةُ الشاملة)
///   ١) قاعدةٌ بمرادفاتٍ مختلطة ([_mixed]) **بصمتُها حقلاً بحقل** = بصمةُ القاعدة
///      نفسِها بعد تطبيع المرادفات إلى «كاش» ([_normalized]) — في الأرباح
///      الشهرية والخزينة والتحاليل ودخل العيادات والأرشيف والسنويّ. 🔴 شاهدٌ
///      سلبي: أيُّ مسارٍ بقي على `== 'كاش'` يُفرّق البصمتين.
///   ٢) **الإجماليات لا تتغيّر**: كلُّ حقلٍ إجماليٍّ في [_mixed] = نظيرُه في
///      قاعدةٍ كلُّ طرقها «تحويل» — التوحيدُ يحرّك التوزيعَ لا المجموع.
///   ٣) الكاش = مجموعُ المرادفات الثلاثة حرفياً، والمصنِّفُ القديمُ كان يعطي
///      صفراً لنفس الشهر (الشاهدُ يميّز فعلاً).
///   ٤) كشفُ الحساب: سطرُ الكاش ورقاقةُ «كاش» تلتقطان المرادفات.
///   ٥) المصروفات: `'١٥٠٠'` تُجمع 1500 (كانت 0)، والقيمُ ASCII تطابق الصيغةَ
///      القديمةَ بالقرش (تكافؤ)، والفراغُ كاشٌ في دارت **وSQL** معاً.
///
/// كلُّ التواريخ ثابتةٌ في 2025 (لا «اليوم»، لا حساسيةَ لتبدّل اليوم).
library;

import 'package:dental_clinic_flutter/core/finance/cash_payment.dart';
import 'package:dental_clinic_flutter/core/money.dart' show toCents;
import 'package:dental_clinic_flutter/features/expenses/expenses_report.dart';
import 'package:dental_clinic_flutter/features/finance/statement_logic.dart'
    hide JMap;
import 'package:flutter_test/flutter_test.dart';

import '../m164_sync_device.dart' show FakeServerBundle;
import 'money_fingerprint.dart';

const _m1 = '2025-01';
const _m2 = '2025-02';

/// قاعدةٌ صغيرةٌ محكمة: زيارات بكلِّ المرادفات، دفعةُ دينِ تركيبةٍ عابرةٌ
/// للشهر، دفعةُ دينٍ عادية، دينٌ مفتوح، وتحليل.
({List<JMap> records, List<JMap> prosthetics, List<JMap> debts}) _mixed() => (
      records: <JMap>[
        {'id': 'r1', 'date': '$_m1-10', 'name': 'سالم', 'clinic': 'ع1', 'payment': 'كاش', 'amount': 100, 'service': 'حشو'},
        {'id': 'r2', 'date': '$_m2-05', 'name': 'سالم', 'clinic': 'ع1', 'payment': 'نقد', 'amount': 200, 'service': 'حشو'},
        {'id': 'r3', 'date': '$_m2-06', 'name': 'منى', 'clinic': 'ع1', 'payment': ' نقدي ', 'amount': 50.25, 'service': 'تنظيف'},
        {'id': 'r4', 'date': '$_m2-07', 'name': 'منى', 'clinic': 'ع1', 'payment': 'تحويل', 'amount': 300, 'service': 'حشو'},
        // دفعةُ دينِ تركيبةٍ (دينها من يناير).
        {'id': 'rp', 'date': '$_m2-10', 'name': 'سالم', 'clinic': 'ع1', 'payment': 'كاش', 'amount': 300, 'isDebtPayment': 1, 'debtId': 'd1', 'service': 'تركيبات (دفعة)'},
        // دفعةُ دينٍ عادية.
        {'id': 'rd', 'date': '$_m2-15', 'name': 'منى', 'clinic': 'ع1', 'payment': 'نقد', 'amount': 50, 'isDebtPayment': 1, 'debtId': 'd2', 'service': 'دفعة دين'},
        // أصلُ دينٍ غيرُ مدفوع — لا يدخل.
        {'id': 'rx', 'date': '$_m2-01', 'name': 'منى', 'clinic': 'ع1', 'payment': 'دين', 'amount': 200, 'service': 'تقويم'},
        // تحليل.
        {'id': 'ra', 'date': '$_m2-08', 'name': 'منى', 'clinic': 'ع1', 'payment': 'نقدي', 'amount': 40, 'isAnalysis': 1, 'analysisName': 'ثلاثي'},
      ],
      prosthetics: <JMap>[
        {'id': 'p1', 'date': '$_m1-12', 'name': 'سالم', 'clinic': 'ع1', 'payment': 'دين', 'total': 1000, 'isDebt': 1, 'labValue': 400, 'prosType': 'جسر'},
        {'id': 'p2', 'date': '$_m2-20', 'name': 'منى', 'clinic': 'ع1', 'payment': 'نقد', 'total': 500, 'isDebt': 0, 'labValue': 100, 'doctorShare': 200, 'clinicShare': 200, 'prosType': 'تاج'},
      ],
      debts: <JMap>[
        {'id': 'd1', 'type': 'prosthetic', 'prostheticId': 'p1', 'date': '$_m1-12', 'clinic': 'ع1', 'name': 'سالم', 'total': 1000, 'paidAmount': 300, 'remaining': 700, 'status': 'open'},
        {'id': 'd2', 'type': 'treatment', 'recordId': 'rx', 'date': '$_m2-01', 'clinic': 'ع1', 'name': 'منى', 'total': 200, 'paidAmount': 50, 'remaining': 150, 'status': 'open'},
      ],
    );

/// نفسُ القاعدة بطرقٍ مُبدَّلة عبر [f] (لا تمسّ «دين»).
({List<JMap> records, List<JMap> prosthetics, List<JMap> debts}) _mapPay(
    String Function(String p) f) {
  final b = _mixed();
  JMap m(JMap r) {
    final p = '${r['payment'] ?? ''}';
    return p == 'دين' ? r : {...r, 'payment': f(p)};
  }

  return (
    records: [for (final r in b.records) m(r)],
    prosthetics: [for (final p in b.prosthetics) m(p)],
    debts: b.debts,
  );
}

({List<JMap> records, List<JMap> prosthetics, List<JMap> debts})
    _normalized() => _mapPay((p) => isCashPayment(p) ? 'كاش' : p);

Map<String, int> _fp(
        ({List<JMap> records, List<JMap> prosthetics, List<JMap> debts}) t) =>
    moneyFingerprint(
      records: t.records,
      prosthetics: t.prosthetics,
      debts: t.debts,
      months: const [_m1, _m2],
      clinics: const ['ع1'],
      doctorPct: 50,
    );

/// المصنِّفُ القديمُ في الخزينة/السنويّ/الأرشيف — للشاهد السلبيّ فقط.
bool _legacyIsCash(Object? p) => p == 'كاش';

/// `expensesTotals` القديمةُ حرفياً (`double.tryParse` + جمعٌ عشريّ).
({double total, double cash, double xfer}) _legacyExpensesTotals(
    List<Map<String, Object?>> rows) {
  double amount(Object? v) =>
      v is num ? v.toDouble() : (double.tryParse('${v ?? ''}') ?? 0);
  bool cash(Object? payment) {
    final p = '${payment ?? 'كاش'}';
    return p.isEmpty || p == 'كاش' || p == 'نقد' || p == 'نقدي';
  }

  var total = 0.0, c = 0.0, x = 0.0;
  for (final e in rows) {
    final a = amount(e['amount']);
    total += a;
    if (cash(e['payment'])) {
      c += a;
    } else {
      x += a;
    }
  }
  return (total: total, cash: c, xfer: x);
}

void main() {
  group('المصنِّف الموحّد', () {
    test('كاش = نقد = نقدي (مقصوصة)، والباقي ليس كاشاً', () {
      for (final p in ['كاش', 'نقد', 'نقدي', ' كاش', 'نقد ', '\tنقدي\n']) {
        expect(isCashPayment(p), isTrue, reason: '«$p»');
      }
      for (final p in [null, '', ' ', 'تحويل', 'دين', 'كاشي', 'نقدا']) {
        expect(isCashPayment(p), isFalse, reason: '«$p»');
      }
      // المصروفات: الفراغُ/الغيابُ كاشٌ (الافتراضُ المثبَّت).
      expect(isCashExpensePayment(null), isTrue);
      expect(isCashExpensePayment(''), isTrue);
      expect(isCashExpensePayment('  '), isTrue);
      expect(isCashExpensePayment(' نقد'), isTrue);
      expect(isCashExpensePayment('تحويل'), isFalse);
      expect(canonicalPaymentLabel(' نقدي '), kCashPayment);
      expect(canonicalPaymentLabel('تحويل'), 'تحويل');
    });
  });

  group('البصمة المالية — التوحيد يحرّك التوزيع لا المجموع', () {
    test('بصمةُ المرادفات المختلطة = بصمةُ «كاش» الموحّدة حقلاً بحقل', () {
      final mixed = _fp(_mixed());
      final norm = _fp(_normalized());
      expect(realMoneyProblem(mixed), isNull,
          reason: '🔴 البصمةُ يجب أن تحمل مالاً حقيقياً');
      expect(diffMoney(mixed, norm), isEmpty,
          reason: formatMoneyDiff(diffMoney(mixed, norm)));
    });

    test('🔴 الإجماليات = نظيرُها حين كلُّ الطرق «تحويل» (لا قرشَ يتحرّك)', () {
      final mixed = _fp(_mixed());
      final allXfer = _fp(_mapPay((_) => 'تحويل'));
      const totalSuffixes = [
        '/report/recTotal',
        '/report/grandTotal',
        '/report/prosRevenue',
        '/report/doctorTotal',
        '/report/clinicTotal',
        '/treasury/grand',
        '/treasury/prosPaid',
        '/treasury/debtRem',
        '/analyses/total',
        '/archive/total',
        '/clinic/ع1/revenue',
      ];
      var checked = 0;
      for (final k in mixed.keys) {
        if (!totalSuffixes.any(k.endsWith)) continue;
        expect(mixed[k], allXfer[k], reason: k);
        checked++;
      }
      expect(checked, greaterThan(10));
      // والتوزيعُ يتغيّر فعلاً (وإلا فالفحصُ أعلاه لا يميّز شيئاً).
      expect(mixed['$_m2/treasury/cash'], isNot(allXfer['$_m2/treasury/cash']));
      // وفي كلِّ موضع: كاش + تحويل = الإجمالي.
      for (final m in [_m1, _m2]) {
        expect(mixed['$m/report/recCash']! + mixed['$m/report/recXfer']!,
            mixed['$m/report/recTotal'],
            reason: m);
        expect(mixed['$m/archive/cash']! + mixed['$m/archive/xfer']!,
            mixed['$m/archive/total']! - mixed['$m/archive/prosTotal']!,
            reason: m);
      }
    });

    test('الكاش = مجموعُ المرادفات الثلاثة — والمصنِّفُ القديمُ يُسقطها', () {
      final f = _fp(_mixed());
      // فبراير: r2 «نقد» 200 + r3 « نقدي » 50.25 + rd «نقد» 50 = 300.25
      // (rp دفعةُ دينِ تركيبةٍ تُحسب في التركيبات لا في كاش السجلات).
      const want = 30025;
      expect(f['$_m2/report/recCash'], want);
      expect(f['$_m2/treasury/cash'], want);
      expect(f['$_m2/archive/cash'], want);
      // السنة: + r1 «كاش» 100.
      expect(f['2025/year/cash'], want + 10000);
      // التحاليل: «نقدي» 40 كاش.
      expect(f['$_m2/analyses/cash'], 4000);
      // حصةُ طبيب التركيبات: p2 «نقد» doctorShare 200 كاش.
      expect(f['2025/year/prosCash'], greaterThanOrEqualTo(20000));

      // 🔴 الشاهدُ السلبي: صيغةُ `== 'كاش'` القديمة على صفوف فبراير نفسِها.
      final legacy = _mixed()
          .records
          .where((r) =>
              '${r['date']}'.startsWith(_m2) &&
              r['isAnalysis'] == null &&
              r['payment'] != 'دين' &&
              r['id'] != 'rp' &&
              _legacyIsCash(r['payment']))
          .fold<int>(0, (s, r) => s + toCents(r['amount']));
      expect(legacy, 0, reason: 'القديمُ كان يعدّ كاشَ فبراير صفراً');
      expect(legacy, isNot(want));
    });
  });

  group('كشف الحساب', () {
    List<StatementGroup> st({Set<String>? cats}) {
      final t = _mixed();
      return financialStatement(t.records, t.prosthetics, t.debts,
          from: '$_m2-01', to: '$_m2-28', categories: cats);
    }

    test('سطرُ الكاش يلتقط المرادفات، وكاش + تحويل = الإجمالي', () {
      final t = statementTotals(st());
      // كاش: r2 200 + r3 50.25 + rp 300 + rd 50 + ra 40 + p2 500 = 1140.25
      expect(toCents(t.cash), 114025);
      expect(toCents(t.xfer), 30000); // r4
      expect(toCents(t.cash) + toCents(t.xfer), toCents(t.grand));
    });

    test('رقاقةُ «كاش» تشمل «نقد»/«نقدي» — و«تحويل» لا تمسّها', () {
      expect(toCents(statementTotals(st(cats: {'كاش'})).grand), 114025);
      expect(toCents(statementTotals(st(cats: {'تحويل'})).grand), 30000);
      // و«نقد» المكتوبةُ رقاقةً (طريقةٌ مُعرَّفة قديمة) تلتقط الكاشَ كلَّه.
      expect(toCents(statementTotals(st(cats: {'نقد'})).grand), 114025);
    });
  });

  group('المصروفات — أرقامٌ عربية وتكافؤ ASCII', () {
    test('🔴 «١٥٠٠» و«٢٥٫٥» تُجمعان (كانتا صفراً في مسار الطباعة)', () {
      final rows = <Map<String, Object?>>[
        {'amount': '١٥٠٠', 'payment': 'كاش', 'category': 'dental', 'date': '$_m2-01'},
        {'amount': '٢٥٫٥', 'payment': 'تحويل', 'category': 'other', 'date': '$_m2-01'},
      ];
      final t = expensesTotals(rows);
      expect(toCents(t.total), 152550);
      expect(toCents(t.cash), 150000);
      expect(toCents(t.xfer), 2550);
      // الشاهدُ السلبي: الصيغةُ القديمة تعطي صفراً.
      expect(_legacyExpensesTotals(rows).total, 0);
      final daily = buildDailyConsumption(rows, currency: 'د.ل');
      expect(toCents(daily.total), 152550);
      expect(daily.totRow.last, '1525.50 د.ل');
      expect(daily.rows.map((r) => r.last), contains('1500.00 د.ل'));
    });

    test('تكافؤٌ بالقرش مع الصيغة القديمة لكلِّ قيمةٍ ASCII', () {
      final rows = <Map<String, Object?>>[
        for (var i = 0; i < 60; i++)
          {
            'amount': i.isEven ? (i * 12.35) : '${i * 7.1}',
            'payment': ['كاش', 'تحويل', '', null, 'نقد', 'نقدي'][i % 6],
          },
      ];
      final now = expensesTotals(rows);
      final old = _legacyExpensesTotals(rows);
      expect(toCents(now.total), toCents(old.total));
      expect(toCents(now.cash), toCents(old.cash));
      expect(toCents(now.xfer), toCents(old.xfer));
    });

    test('SQL `monthExpenseTotals`: الفراغُ والمسافاتُ كاش، والإجماليُّ ثابت',
        () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      final repo = b.a.repos.expenses;
      var i = 0;
      for (final e in <(num, String?)>[
        (30, ''), // كان تحويلاً في SQL وكاشاً في دارت
        (20, 'تحويل'),
        (10, ' نقد '),
        (5, null),
        (7, 'كاش'),
      ]) {
        repo.upsertLocal({
          'id': 'e${i++}',
          'date': '$_m2-03',
          'category': 'other',
          'title': 'بند',
          'amount': e.$1,
          'payment': e.$2,
        });
      }
      final t = repo.monthExpenseTotals(_m2);
      expect(toCents(t.total), 7200);
      expect(toCents(t.cash), 5200);
      expect(toCents(t.xfer), 2000);
      // ودارت تطابق SQL حرفياً على الصفوف نفسِها.
      final dart = expensesTotals(repo.getByMonth(_m2).cast());
      expect(toCents(dart.cash), toCents(t.cash));
      expect(toCents(dart.xfer), toCents(t.xfer));
    });
  });
}
