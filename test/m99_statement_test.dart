/// اختبارات م99 — الكشف المالي: الفلترة متعددة الاختيار، البحث، والأحدث
/// أولاً، مع حفظ قواعد م23. المنطق النقي financialStatement هو قلب الميزة.
///
/// م360 — الكشفُ صار «كلَّ ما يدخل الخزينة»: التركيبةُ تُقرأ من `total`
/// (لا `amount` الذي لا يملؤه مسارُ الكتابة)، والتحاليلُ نوعٌ ظاهر،
/// و`payment` طريقةُ الدفع الفعلية و`kind` النوع. الأرقامُ أدناه محدَّثة.
library;

import 'package:dental_clinic_flutter/features/finance/statement_logic.dart';
import 'package:flutter_test/flutter_test.dart';

typedef JMap = Map<String, Object?>;

JMap _r({
  required String name,
  required num amount,
  required String date,
  String clinic = 'ع1',
  String payment = 'كاش',
  String service = 'حشو',
  int createdAt = 0,
  bool isDebtPayment = false,
  Map<String, Object?> extra = const {},
}) =>
    {
      'name': name,
      'amount': amount,
      'date': date,
      'clinic': clinic,
      'payment': payment,
      'service': service,
      'createdAt': createdAt,
      if (isDebtPayment) 'isDebtPayment': true,
      ...extra,
    };

num _grand(List<StatementGroup> g) => g.fold<num>(0, (s, e) => s + e.total);

void main() {
  final recs = [
    _r(name: 'أحمد', amount: 100, date: '2026-08-01', clinic: 'ع1', payment: 'كاش', createdAt: 10),
    _r(name: 'هدى', amount: 200, date: '2026-08-01', clinic: 'ع1', payment: 'تحويل', createdAt: 30),
    _r(name: 'سالم', amount: 400, date: '2026-08-02', clinic: 'ع2', payment: 'كاش', createdAt: 40),
    _r(name: 'دفعة', amount: 50, date: '2026-08-02', clinic: 'ع2', payment: 'دين', createdAt: 50, isDebtPayment: true),
    _r(name: 'دَين', amount: 900, date: '2026-08-02', clinic: 'ع2', payment: 'دين'),
    // م360 — تحليلٌ (كان مستبعداً كلياً).
    _r(name: 'تحليل', amount: 60, date: '2026-08-01', clinic: 'ع1', payment: 'كاش', service: 'تحاليل', createdAt: 5, extra: {'isAnalysis': 1, 'analysisName': 'CBC'}),
  ];
  final pros = [
    // م360 — كما يكتبها التطبيق فعلاً: amount=0 والقيمةُ في total.
    _r(name: 'تاج', amount: 0, date: '2026-08-01', clinic: 'ع1', payment: 'كاش', service: '', createdAt: 20, extra: {'total': 700, 'prosType': 'زيركون', 'isDebt': 0}),
  ];
  const debts = <JMap>[];

  List<StatementGroup> st({
    String from = '2026-08-01',
    String to = '2026-08-02',
    Set<String>? clinics,
    Set<String>? categories,
    String nameQuery = '',
  }) =>
      financialStatement(recs, pros, debts,
          from: from,
          to: to,
          clinics: clinics,
          categories: categories,
          nameQuery: nameQuery);

  group('م99/أ — المدى والإجمالي', () {
    test('المدى الكامل: كل المقبوض بلا الدين غير المدفوع', () {
      // 100+200+400+50 + تركيبات 700 + تحاليل 60 = 1510 (الدين 900 مستبعد).
      expect(_grand(st()), 1510);
    });

    test('يوم واحد يحصر النتائج', () {
      expect(_grand(st(from: '2026-08-02', to: '2026-08-02')), 450,
          reason: '400 + دفعة 50');
    });
  });

  group('م99/ب — فلترة متعددة الاختيار', () {
    test('عيادات متعددة', () {
      final g = st(clinics: {'ع2'});
      expect(_grand(g), 450);
      expect(g.every((x) => x.clinic == 'ع2'), isTrue);
    });

    test('فئات متعددة: كاش + تركيبات معاً (أو)', () {
      // كاش 100+400+60 + تركيبات 700 (كاش أيضاً — تُحسب مرةً واحدة) = 1260.
      expect(_grand(st(categories: {'كاش', 'تركيبات'})), 1260);
    });

    test('فئة الدين تلتقط الدفعات فقط لا أصل الدين — بالاسمين', () {
      expect(_grand(st(categories: {'دين'})), 50, reason: 'دفعة الدين فقط');
      expect(_grand(st(categories: {kStatementKindDebtPay})), 50);
    });

    test('م360 — فئة التحاليل', () {
      final g = st(categories: {kStatementKindAnalysis});
      expect(_grand(g), 60);
      expect(g.single.patients.single.service, 'تحاليل · CBC');
    });

    test('العيادة + الفئة تتراكبان', () {
      expect(_grand(st(clinics: {'ع1'}, categories: {'تحويل'})), 200);
    });
  });

  group('م99/ج — البحث والفرز', () {
    test('البحث بالاسم يرشّح', () {
      final g = st(nameQuery: 'سالم');
      expect(_grand(g), 400);
      expect(g.single.patients.single.name, 'سالم');
    });

    test('الأحدث إضافةً أولاً داخل العيادة', () {
      final names =
          st(clinics: {'ع1'}).single.patients.map((p) => p.name).toList();
      expect(names.first, 'هدى', reason: 'createdAt 30 هو الأحدث');
      expect(names, ['هدى', 'تاج', 'أحمد', 'تحليل']);
    });

    test('م360 — النوع في kind وطريقةُ الدفع الفعلية في payment', () {
      final row = st(clinics: {'ع1'}, categories: {'تركيبات'})
          .single
          .patients
          .single;
      expect(row.kind, kStatementKindPros);
      expect(row.payment, 'كاش');
      expect(row.service, 'تركيبات · زيركون');
      expect(row.amount, 700);
      final pay = st(categories: {'دين'}).single.patients.single;
      expect(pay.kind, kStatementKindDebtPay);
      expect(pay.payment, 'دين');
      expect(pay.service, 'دفعة دين · حشو');
    });
  });
}
