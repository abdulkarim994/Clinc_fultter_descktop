/// منطق الخزينة — نقل حرفي لحسابات TreasuryTab.vue:
/// شرائح الشهر (نقدية صافية/تركيبات/دفعات ديون التركيبات/دفعات الديون
/// العادية/ديون الشهر المفتوحة)، مجاميع كل عيادة (كاش/تحويل/مدفوع
/// التركيبات/ديونها)، حصص دفعة التركيبة الثلاث (مخبر/طبيب/عيادة —
/// prosPayLab/Doc/Clin بحقول _labAmount/_docAmount المجمّدة وإلا الاشتقاق
/// المتوافق مع الأرشيف)، تجميع التركيبات بالمريض ببطاقات قابلة للتوسّع،
/// الدفعات العابرة للشهور، والفلاتر (اسم/نطاق تاريخ) وأنماط الفرز الأربعة.
library;

import '../../core/finance/cash_payment.dart' show isCashPayment;
import '../../core/money.dart' show fromCents, quantize, shareCents, sumMoney, toCents;
import '../../core/locked_services.dart' show isDocumentationOnly;
import '../../core/utils/js_compat.dart';
import '../archive/month_stats.dart' show isProsDebtPay, sortByDateNewest;

typedef JMap = Map<String, Object?>;

const sortModes = ['date-desc', 'date-asc', 'name-asc', 'name-desc'];
const sortLabels = {
  'date-desc': 'التاريخ (الأحدث)',
  'date-asc': 'التاريخ (الأقدم)',
  'name-asc': 'الاسم (أ-ي)',
  'name-desc': 'الاسم (ي-أ)',
};

/// شرائح شهر الخزينة — moRecs/moPros/moPdPays/moRegDebtPays/moDebts.
class TreasurySlice {
  TreasurySlice(
    this.month, {
    required List<JMap> records,
    required List<JMap> prosthetics,
    required List<JMap> debts,
  }) : recs = [
         for (final r in records)
           // نظام «التحاليل» — صفوف التحاليل معزولة عن دخل الخزينة النقدي
           // (لا تدخل grand/كاش/تحويل)؛ قسمها المستقل [analyses] أدناه.
           if ('${r['date'] ?? ''}'.startsWith(month) &&
               !jsTruthy(r['isAnalysis']) &&
               // م253 — «مراجعة» توثيقٌ لا مال: تُستثنى من هذا الحارس فلا
               // يظهر لها صفٌّ في أيِّ عرضٍ ماليّ (قرارُ المالك صريح).
               !isDocumentationOnly(r['service']) &&
               !jsTruthy(r['isDebt']) &&
               !jsTruthy(r['isPros']) &&
               !jsTruthy(r['isDebtPayment']) &&
               r['payment'] != 'دين' &&
               !isProsDebtPay(r, debts))
             r,
       ],
       analyses = [
         // صفوف تحاليل الشهر (العزل المالي): مصدر قسم «التحاليل» وحده.
         for (final r in records)
           if ('${r['date'] ?? ''}'.startsWith(month) &&
               jsTruthy(r['isAnalysis']))
             r,
       ],
       pros = [
         for (final p in prosthetics)
           if ('${p['date'] ?? ''}'.startsWith(month)) p,
       ],
       pdPays = [
         for (final r in records)
           if ('${r['date'] ?? ''}'.startsWith(month) &&
               isProsDebtPay(r, debts))
             r,
       ],
       regDebtPays = [
         for (final r in records)
           if ('${r['date'] ?? ''}'.startsWith(month) &&
               jsTruthy(r['isDebtPayment']) &&
               !isProsDebtPay(r, debts))
             r,
       ],
       openDebts = [
         for (final d in debts)
           if ('${d['date'] ?? ''}'.startsWith(month) && d['status'] != 'paid')
             d,
       ];

  final String month;
  final List<JMap> recs;

  /// نظام «التحاليل» — صفوف تحاليل الشهر (isAnalysis)، معزولة تماماً عن
  /// [recs] والمجاميع (grand). تُغذّي قسم «التحاليل» وحده.
  final List<JMap> analyses;
  final List<JMap> pros;
  final List<JMap> pdPays;
  final List<JMap> regDebtPays;
  final List<JMap> openDebts;
}

// م85 — الجمع بالقروش الصحيحة (انظر core/money.dart). لا انجراف تراكميّ.
num _sum(Iterable<JMap> arr, String key) => sumMoney(arr, key);

/// جمعُ قيمةٍ مشتقّة لكل صفّ بالقروش الصحيحة ثم إعادتها ديناراً.
num _sumBy(Iterable<JMap> arr, num Function(JMap) f) {
  var c = 0;
  for (final r in arr) {
    c += toCents(f(r));
  }
  return fromCents(c);
}

// م-مرحلة5 — المصنِّفُ الموحّد: كاش = نقد = نقدي (مقصوصةً)، وكلُّ ما
// عداها تحويل. كان هنا `== 'كاش'` حرفياً فتذهب «نقد» إلى التحويل بينما
// الأرباحُ الشهرية تعدّها كاشاً. المجاميعُ (cash + xfer) لا تتغيّر.
bool _cash(JMap r) => isCashPayment(r['payment']);

num clinicCash(TreasurySlice s, String cli) =>
    _sum(
      s.recs.where((r) => r['clinic'] == cli && _cash(r)),
      'amount',
    ) +
    _sum(
      s.regDebtPays.where((r) => r['clinic'] == cli && _cash(r)),
      'amount',
    );

num clinicXfer(TreasurySlice s, String cli) =>
    _sum(
      s.recs.where((r) => r['clinic'] == cli && !_cash(r)),
      'amount',
    ) +
    _sum(
      s.regDebtPays.where((r) => r['clinic'] == cli && !_cash(r)),
      'amount',
    );

/// حصة طبيب التركيبات لعيادة — prosDocEarnings.pDoc.
num clinicProsDoc(TreasurySlice s, String cli) {
  final cp = [...s.pros.where((p) => p['clinic'] == cli)];
  final pd = [...s.pdPays.where((r) => r['clinic'] == cli)];
  return _prosDocEarnings(cp, pd);
}

num _pdDocAmt(JMap r) => r.containsKey('_docAmount')
    ? jsNumOr0(r['_docAmount'])
    : jsNumOr0(r['amount']);

num _prosDocEarnings(List<JMap> cp, List<JMap> pd) {
  final nonDebt = cp.where((p) => !jsTruthy(p['isDebt']));
  return _sum(nonDebt, 'doctorShare') + _sumBy(pd, _pdDocAmt);
}

/// المدفوع فعلاً للتركيبات (عرض): غير الدين كاملة + دفعات ديونها.
num prosTotalPaid(List<JMap> cp, List<JMap> pdPays) {
  final nonDebtPaid = _sum(cp.where((p) => !jsTruthy(p['isDebt'])), 'total');
  final debtPaid = _sumBy(
    pdPays,
    (r) => jsNumOr0(jsOr(r['_fullAmount'], r['amount'])),
  );
  return nonDebtPaid + debtPaid;
}

num clinicProsTotalPaid(TreasurySlice s, String cli) => prosTotalPaid(
  [...s.pros.where((p) => p['clinic'] == cli)],
  [...s.pdPays.where((r) => r['clinic'] == cli)],
);

// ── م157 — صفوف جدول التركيبات الجديد (حالات + دفعات ديون مستقلة) ──────────

/// صفٌّ واحد في جدول التركيبات (م157): حالة تركيب أنشئت هذا الشهر، أو
/// دفعة دينٍ وردت هذا الشهر لحالةٍ من شهرٍ سابق (صفٌّ مستقل موسوم).
class ProsCaseRow {
  ProsCaseRow({
    required this.id,
    required this.debtId,
    required this.date,
    required this.name,
    this.patientId = '',
    required this.lab,
    required this.work,
    required this.units,
    required this.total,
    required this.paid,
    required this.remaining,
    required this.labShare,
    this.clinic = '',
    this.isDebtPay = false,
    this.otherMonthPays = const [],
  });

  /// م158 — هوية الصف: معرّف التركيبة (حالة) أو معرّف سجل الدفعة
  /// (صف دفعة دين) — كل صفٍّ معالجةٌ مستقلة بتفاصيلها الخاصة.
  final String id;

  /// معرّف الدين المرتبط — فارغ لغير الدين.
  final String debtId;

  /// تاريخ إنشاء الحالة (أو تاريخ الدفعة لصف دفعة الدين).
  final String date;
  final String name;

  /// م410 — معرّف المريض الدقيق لفتح الملف؛ الاسم يبقى للعرض فقط.
  final String patientId;

  /// م379 — عيادةُ الصفِّ **صريحةً**. لازمةٌ لفتح ملفِّ المريض من الاسم:
  /// حكمةُ م89 أنّ استنتاجَ العيادة بمسح الأسماء يتوقّف عند أوّل تطابقٍ
  /// فيخطف سميٌّ في عيادةٍ أخرى الوجهةَ. والقيمةُ في اليد أصلاً عند البناء
  /// (الصفوفُ مُرشَّحةٌ بالعيادة)، فتمريرُها مجانيٌّ وتركُها ثغرةٌ مقصودة.
  final String clinic;

  /// اسم المعمل.
  final String lab;

  /// نوع العمل (prosType).
  final String work;

  /// عدد الوحدات (0 = غير مسجل).
  final num units;
  final num total;
  final num paid;
  final num remaining;

  /// نصيب المعمل المنسوب لهذا الصف (لسطر «قيم المعامل» في الإجمالي).
  final num labShare;

  /// صفُّ دفعة دينٍ مستقل (حالة من شهرٍ سابق دُفع عليها هذا الشهر).
  final bool isDebtPay;

  /// دفعات الحالة الواقعة خارج شهر العرض — لإشارة التعجب بتلميحها
  /// (السلوك المالي القديم: كل دفعة تُحتسب في شهر دفعها).
  final List<({String date, num amount})> otherMonthPays;
}

/// بناء صفوف جدول التركيبات (م157) — نقيٌّ للعرض فقط، لا يمسّ أي
/// احتساب مالي: حالات الشهر كما هي، ودفعات الشهر لحالات الشهور السابقة
/// صفوفاً مستقلة موسومة «دفعة دين» (لا تُدمج بغيرها). [allDebts] كامل
/// جدول الديون (لا مقصوص الشهر) لقراءة المتبقي والدفعات بتواريخها.
List<ProsCaseRow> prosCaseRows(
  TreasurySlice s,
  String cli, {
  required List<JMap> allDebts,
  required List<JMap> allPros,
  required num doctorPct,
}) {
  JMap? prosById(Object? id) {
    if (id == null) return null;
    for (final p in allPros) {
      if (p['id'] == id) return p;
    }
    return null;
  }

  JMap? debtOfPros(Object? prosId) {
    for (final d in allDebts) {
      if (d['type'] == 'prosthetic' && d['prostheticId'] == prosId) return d;
    }
    return null;
  }

  JMap? debtById(Object? id) {
    for (final d in allDebts) {
      if (d['id'] == id) return d;
    }
    return null;
  }

  List<({String date, num amount})> otherPays(JMap? debt) {
    if (debt == null) return const [];
    final inst = debt['installments'];
    if (inst is! List) return const [];
    return [
      for (final it in inst.whereType<Map>())
        if (!'${it['date'] ?? ''}'.startsWith(s.month))
          (date: '${it['date'] ?? ''}', amount: jsNumOr0(it['amount'])),
    ];
  }

  final out = <ProsCaseRow>[];

  // ① حالات الشهر — صفٌّ لكل تركيبة أنشئت في شهر العرض.
  for (final p in s.pros.where((p) => p['clinic'] == cli)) {
    final isDebt = jsTruthy(p['isDebt']);
    final debt = isDebt ? debtOfPros(p['id']) : null;
    final total = jsNumOr0(p['total']);
    out.add(
      ProsCaseRow(
        clinic: cli, // م379
        id: '${p['id'] ?? ''}',
        debtId: '${debt?['id'] ?? ''}',
        date: '${p['date'] ?? ''}',
        name: '${jsOr(p['name'], 'بدون اسم')}',
        patientId: '${p['patient_id'] ?? ''}',
        lab: '${p['labName'] ?? ''}'.trim(),
        work: () {
          final t = '${p['prosType'] ?? ''}'.trim();
          return (t.isEmpty || t == 'null') ? 'تركيبات' : t;
        }(),
        units: jsNumOr0(p['prosUnits']),
        total: total,
        paid: isDebt ? jsNumOr0(debt?['paidAmount']) : total,
        remaining: isDebt ? jsNumOr0(debt?['remaining']) : 0,
        labShare: jsNumOr0(p['labValue']),
        otherMonthPays: otherPays(debt),
      ),
    );
  }

  // ② دفعات الشهر لحالات الشهور السابقة — صفوفٌ مستقلة موسومة.
  for (final r in s.pdPays.where((r) => r['clinic'] == cli)) {
    final debt = debtById(r['debtId']);
    // حالة الدفعة أنشئت هذا الشهر؟ مدفوعها ظاهرٌ في صف حالتها أعلاه.
    if (debt != null && '${debt['date'] ?? ''}'.startsWith(s.month)) {
      continue;
    }
    // التركيبة الأصلية من شهرٍ سابق (ليست في شريحة الشهر): حقول
    // المعمل/نوع العمل/الوحدات من صفّها الأصلي عبر prostheticId،
    // وإلا فمن service الدين احتياطاً.
    final origin = prosById(debt?['prostheticId']);
    final work = '${origin?['prosType'] ?? debt?['service'] ?? ''}'
        .trim()
        .replaceAll('null', '');
    out.add(
      ProsCaseRow(
        clinic: cli, // م379
        id: '${r['id'] ?? ''}',
        debtId: '${r['debtId'] ?? ''}',
        date: '${r['date'] ?? ''}',
        name: '${jsOr(r['name'], 'بدون اسم')}',
        patientId: () {
          for (final row in [r, debt, origin]) {
            final id = '${row?['patient_id'] ?? ''}'.trim();
            if (id.isNotEmpty) return id;
          }
          return '';
        }(),
        lab: '${origin?['labName'] ?? ''}'.trim().replaceAll('null', ''),
        work: work.isEmpty ? 'تركيبات' : work,
        units: jsNumOr0(origin?['prosUnits']),
        total: jsNumOr0(jsOr(r['_fullAmount'], r['amount'])),
        paid: jsNumOr0(jsOr(r['_fullAmount'], r['amount'])),
        remaining: jsNumOr0(debt?['remaining']),
        labShare: prosPayLab(r, doctorPct),
        isDebtPay: true,
        otherMonthPays: otherPays(debt),
      ),
    );
  }

  out.sort((a, b) => b.date.compareTo(a.date));
  return out;
}

/// م158 — دفعات الحالة الواحدة (كل الشهور) لجدول تفاصيلها المستقل:
/// كل صفٍّ في جدول التركيبات معالجةٌ منفصلة بتفاصيلها الخاصة —
/// • غير الدين: دفعتها الكاملة الواحدة بحصصها المجمدة.
/// • الدَّينية: كل سجلات دفعات دينها (عبر كل الشهور) بحصصها المحسوبة.
/// • صف «دفعة دين» المستقل: سجل دفعته وحده.
/// الصفوف الناتجة بنفس مفاتيح جدول التفاصيل المعتاد
/// (date/amount/payment/lab/doc/clin).
List<JMap> prosCaseDetailRows(
  ProsCaseRow c, {
  required List<JMap> allRecords,
  required List<JMap> allPros,
  required num doctorPct,
}) {
  List<JMap> payRow(JMap r) => [
    {
      'date': r['date'],
      'amount': jsNumOr0(jsOr(r['_fullAmount'], r['amount'])),
      'payment': r['payment'],
      'lab': prosPayLab(r, doctorPct),
      'doc': prosPayDoc(r, doctorPct),
      'clin': prosPayClin(r, doctorPct),
    },
  ];

  // صف «دفعة دين» المستقل — سجل الدفعة وحده.
  if (c.isDebtPay) {
    for (final r in allRecords) {
      if (r['id'] == c.id) return payRow(r);
    }
    return const [];
  }

  // حالة دَينية — كل دفعات دينها عبر الشهور (الدفعة الأولى ضمنها).
  if (c.debtId.isNotEmpty) {
    final out = <JMap>[
      for (final r in allRecords)
        if (jsTruthy(r['isDebtPayment']) && '${r['debtId']}' == c.debtId)
          ...payRow(r),
    ];
    out.sort((a, b) => '${b['date'] ?? ''}'.compareTo('${a['date'] ?? ''}'));
    return out;
  }

  // غير الدين — دفعتها الكاملة الواحدة بحصصها المجمدة.
  for (final p in allPros) {
    if (p['id'] == c.id) {
      return [
        {
          'date': p['date'],
          'amount': p['total'],
          'payment': p['payment'],
          'lab': p['labValue'],
          'doc': p['doctorShare'],
          'clin': p['clinicShare'],
        },
      ];
    }
  }
  return const [];
}

/// م156 — توزيع «المدفوع للتركيبات» على كاش/تحويل بنفس مقادير
/// [prosTotalPaid] حرفياً (غير الدين بكامل قيمتها + دفعات ديونها
/// بمبلغها الكامل) — فيبقى cash + xfer == prosTotalPaid دائماً.
/// حقل الطريقة موجود على الصفين (اصطلاح المستودع: كاش وإلا فتحويل).
({num cash, num xfer}) prosPaidByMethod(List<JMap> cp, List<JMap> pdPays) {
  bool isCash(JMap r) => _cash(r);
  num pdAmt(JMap r) => jsNumOr0(jsOr(r['_fullAmount'], r['amount']));
  final nonDebt = [...cp.where((p) => !jsTruthy(p['isDebt']))];
  final cash =
      _sum(nonDebt.where(isCash), 'total') +
      _sumBy(pdPays.where(isCash), pdAmt);
  final xfer =
      _sum(nonDebt.where((p) => !isCash(p)), 'total') +
      _sumBy(pdPays.where((r) => !isCash(r)), pdAmt);
  return (cash: cash, xfer: xfer);
}

List<JMap> clinicOpenDebts(TreasurySlice s, String cli) => [
  ...s.openDebts.where((d) => d['clinic'] == cli),
];

num clinicDebtRemaining(TreasurySlice s, String cli) =>
    _sum(clinicOpenDebts(s, cli), 'remaining');

// ── نظام «التحاليل» — مجاميع الدخل المخبري المعزول ─────────────────────────

/// تحاليل عيادةٍ للشهر: الإجمالي وتوزيعه كاش/تحويل. معزولٌ عن grand
/// (لا يُجمَع مع دخل الخزينة إطلاقاً) — قرار العزل المالي المثبت.
({num total, num cash, num transfer}) clinicAnalyses(
  TreasurySlice s,
  String cli,
) {
  final rows = s.analyses.where((r) => r['clinic'] == cli);
  final cash = _sum(rows.where(_cash), 'amount');
  final transfer = _sum(rows.where((r) => !_cash(r)), 'amount');
  return (total: cash + transfer, cash: cash, transfer: transfer);
}

/// إجمالي تحاليل الشهر كله (كل العيادات): الإجمالي وكاش/تحويل — منفصلٌ
/// عن grand بالبناء (يُعرض في سطرٍ مستقل بشريط الإجماليات).
({num total, num cash, num transfer}) analysesTotals(TreasurySlice s) {
  final cash = _sum(s.analyses.where(_cash), 'amount');
  final transfer = _sum(
    s.analyses.where((r) => !_cash(r)),
    'amount',
  );
  return (total: cash + transfer, cash: cash, transfer: transfer);
}

/// الإجماليات العليا — totalCash/totalXfer/totalProsDoc/grandTotal/totalDebtRem.
({num cash, num xfer, num prosDoc, num prosPaid, num grand, num debtRem})
treasuryTotals(TreasurySlice s) {
  final cash =
      _sum(s.recs.where(_cash), 'amount') +
      _sum(s.regDebtPays.where(_cash), 'amount');
  final xfer =
      _sum(s.recs.where((r) => !_cash(r)), 'amount') +
      _sum(s.regDebtPays.where((r) => !_cash(r)), 'amount');
  final prosDoc = _prosDocEarnings(s.pros, s.pdPays);
  final prosPaid = prosTotalPaid(s.pros, s.pdPays);
  final debtRem = _sum(s.openDebts, 'remaining');
  return (
    cash: cash,
    xfer: xfer,
    prosDoc: prosDoc,
    prosPaid: prosPaid,
    // م111 — قرار المالك (2026-08-03): «المحصّل» = كل المقبوض فعلاً
    // بالشهر = كاش + تحويل + **كامل المدفوع للتركيبات** — فيطابق صفَّ
    // الدخل المعروض فوقه حرفياً. المعادلة الموروثة (كاش + تحويل + حصة
    // الطبيب من التركيبات فقط) كانت خليطاً غير متسق: السجلات بكاملها
    // والتركيبات بحصة الطبيب وحدها، فلا يطابق الرقمُ شيئاً حوله
    // (بلاغ فرق 19,191/19,320 — الفرق 129 = كامل التركيبة − حصة طبيبها).
    grand: cash + xfer + prosPaid,
    debtRem: debtRem,
  );
}

// ── حصص دفعة التركيبة (prosPayLab/Doc/Clin حرفياً) ─────────────────────────

num prosPayLab(JMap r, num doctorPct) {
  if (r.containsKey('_labAmount')) return quantize(r['_labAmount']);
  final dp = doctorPct;
  final full = jsNumOr0(jsOr(r['_fullAmount'], r['amount']));
  final doc = jsNumOr0(r['_docAmount']);
  if (dp <= 0 || full <= 0 || doc <= 0) {
    final c = toCents(full - doc * 100 / (dp == 0 ? 1 : dp));
    return c > 0 ? fromCents(c) : 0;
  }
  final c = toCents(full - (doc * 100 / dp));
  return c > 0 ? fromCents(c) : 0;
}

num prosPayDoc(JMap r, num doctorPct) {
  if (r.containsKey('_docAmount')) return quantize(r['_docAmount']);
  final fullC = toCents(jsOr(r['_fullAmount'], r['amount']));
  final labC = toCents(prosPayLab(r, doctorPct));
  return fromCents(shareCents(fullC - labC, doctorPct));
}

/// حصة العيادة = ما تبقى من الدفعة بعد المخبر والطبيب — مستقلة عن النسبة
/// الحية بالبناء (توافق الأرشيف الموثق في الأصل).
num prosPayClin(JMap r, num doctorPct) {
  final fullC = toCents(jsOr(r['_fullAmount'], r['amount']));
  final labC = toCents(prosPayLab(r, doctorPct));
  final docC = toCents(prosPayDoc(r, doctorPct));
  final clinC = fullC - labC - docC;
  return clinC > 0 ? fromCents(clinC) : 0;
}

// ── عناصر التفصيل والتجميع ──────────────────────────────────────────────────

/// عناصر فئة التفصيل لعيادة — detailItems.
List<JMap> detailItems(TreasurySlice s, String category, String cli) {
  final recs = [...s.recs.where((r) => r['clinic'] == cli)];
  final rdp = [...s.regDebtPays.where((r) => r['clinic'] == cli)];
  final pros = [...s.pros.where((p) => p['clinic'] == cli)];
  final pd = [...s.pdPays.where((r) => r['clinic'] == cli)];
  // نظام «التحاليل» — بنود تحاليل العيادة (معزولة عن باقي الفئات).
  if (category == 'anal') {
    return sortByDateNewest([...s.analyses.where((r) => r['clinic'] == cli)]);
  }
  if (category == 'cash') {
    return sortByDateNewest([
      ...recs.where(_cash),
      ...rdp.where(_cash),
    ]);
  }
  if (category == 'xfer') {
    return sortByDateNewest([
      ...recs.where((r) => !_cash(r)),
      ...rdp.where((r) => !_cash(r)),
    ]);
  }
  return sortByDateNewest([
    ...pros.where((p) => !jsTruthy(p['isDebt'])),
    ...pd,
  ]);
}

class ProsGroup {
  ProsGroup(this.name);

  final String name;
  final List<JMap> items = [];
  num total = 0;
  num docTotal = 0;
  num clinTotal = 0;
  num labTotal = 0;
}

/// تجميع تركيبات العيادة بالمريض — prosGrouped حرفياً (التركيبة `_t=p`
/// بمجاميع صفّها إن لم تكن ديناً؛ الدفعة بحصصها الثلاث؛ الترتيب بأقدم
/// تاريخ داخل المجموعة تنازلياً بين المجموعات).
List<ProsGroup> prosGrouped(TreasurySlice s, String cli, num doctorPct) {
  final cp = [...s.pros.where((p) => p['clinic'] == cli)];
  final pd = [...s.pdPays.where((r) => r['clinic'] == cli)];
  final map = <String, ProsGroup>{};
  final centsMap = <String, List<int>>{};
  for (final p in cp) {
    final k = '${jsOr(p['name'], 'بدون اسم')}';
    final g = map.putIfAbsent(k, () => ProsGroup(k));
    final acc = centsMap.putIfAbsent(k, () => [0, 0, 0, 0]);
    g.items.add({...p, '_t': 'p'});
    acc[0] += toCents(p['total']);
    if (!jsTruthy(p['isDebt'])) {
      acc[1] += toCents(p['labValue']);
      acc[2] += toCents(p['doctorShare']);
      acc[3] += toCents(p['clinicShare']);
    }
  }
  for (final r in pd) {
    final k = '${jsOr(r['name'], 'بدون اسم')}';
    final g = map.putIfAbsent(k, () => ProsGroup(k));
    final acc = centsMap.putIfAbsent(k, () => [0, 0, 0, 0]);
    g.items.add(r);
    acc[1] += toCents(prosPayLab(r, doctorPct));
    acc[2] += toCents(prosPayDoc(r, doctorPct));
    acc[3] += toCents(prosPayClin(r, doctorPct));
  }
  for (final e in map.entries) {
    final acc = centsMap[e.key]!;
    e.value
      ..total = fromCents(acc[0])
      ..labTotal = fromCents(acc[1])
      ..docTotal = fromCents(acc[2])
      ..clinTotal = fromCents(acc[3]);
  }
  String earliest(ProsGroup g) => g.items.fold<String>('', (d, r) {
    final rd = '${r['date'] ?? ''}';
    return (d.isEmpty || (rd.isNotEmpty && rd.compareTo(d) < 0)) ? rd : d;
  });
  final out = map.values.toList()
    ..sort((a, b) => earliest(b).compareTo(earliest(a)));
  return out;
}

/// الدفعات العابرة للشهور لمجموعة — getCrossMonthPayments: أقساط ديون
/// المجموعة الواقعة خارج شهر العرض.
List<JMap> crossMonthPayments(
  ProsGroup g,
  List<JMap> records,
  List<JMap> debts,
  String month,
) {
  final out = <JMap>[];
  for (final item in g.items) {
    if (item['_t'] != 'p') continue;
    JMap? debt;
    for (final d in debts) {
      if (d['prostheticId'] == item['id']) {
        debt = d;
        break;
      }
    }
    if (debt == null) continue;
    for (final r in records) {
      if (jsTruthy(r['isDebtPayment']) &&
          r['debtId'] == debt['id'] &&
          !'${r['date'] ?? ''}'.startsWith(month)) {
        out.add(r);
      }
    }
  }
  return out;
}

// ── الفلاتر والفرز ──────────────────────────────────────────────────────────

bool matchDate(String? d, String from, String to) {
  if (d == null || d.isEmpty) return true;
  if (from.isNotEmpty && d.compareTo(from) < 0) return false;
  if (to.isNotEmpty && d.compareTo(to) > 0) return false;
  return true;
}

bool matchName(String? name, String q) => q.isEmpty || (name ?? '').contains(q);

List<JMap> applySorting(List<JMap> arr, String mode) {
  final sorted = [...arr];
  int byDate(JMap a, JMap b) =>
      '${a['date'] ?? ''}'.compareTo('${b['date'] ?? ''}');
  int byName(JMap a, JMap b) =>
      '${a['name'] ?? ''}'.compareTo('${b['name'] ?? ''}');
  switch (mode) {
    case 'date-desc':
      sorted.sort((a, b) => byDate(b, a));
    case 'date-asc':
      sorted.sort(byDate);
    case 'name-asc':
      sorted.sort(byName);
    case 'name-desc':
      sorted.sort((a, b) => byName(b, a));
  }
  return sorted;
}

/// عناصر التفصيل بعد الفلاتر والفرز — filteredDetailItems.
List<JMap> filteredDetailItems(
  TreasurySlice s,
  String category,
  String cli, {
  String name = '',
  String from = '',
  String to = '',
  String sort = 'date-desc',
}) => applySorting([
  for (final r in detailItems(s, category, cli))
    if (matchName('${r['name'] ?? ''}', name) &&
        matchDate(r['date'] as String?, from, to))
      r,
], sort);

/// مجموع التفصيل — filteredDetailTotal (تركيبات: مجموع حصص الطبيب للمجموعات).
num filteredDetailTotal(List<JMap> items) {
  var totalC = 0;
  for (final r in items) {
    totalC += toCents(jsOr(r['amount'], r['doctorShare']));
  }
  return fromCents(totalC);
}

// ── م13: ترقيم الدفعات وبنية الحالات (installments.js + TreasuryTab) ────────

/// أقساط الدين الحية (بلا شواهد الحذف) — activeInstallments.
List<JMap> activeInstallments(JMap? debt) => [
  for (final x in [...?(debt?['installments'] as List?)])
    if (x is Map && !jsTruthy(x['_deleted'])) Map<String, Object?>.from(x),
];

num _toMs(Object? v) {
  final n = num.tryParse('$v');
  if (n != null && n > 0) return n;
  if (v is String && v.isNotEmpty) {
    final t = DateTime.tryParse(v)?.millisecondsSinceEpoch;
    if (t != null) return t;
  }
  return 0;
}

/// مفتاح **زمنِ الإدخال** للقسط — createdAt ثم نشاط/تعديل سجل دفعته ثم
/// تاريخه. م238: صار مفتاحاً **ثانوياً** يفصل بين دفعتَي يومٍ واحد، بعد أن
/// كان المفتاحَ الأول فيقود الترقيمَ كلَّه.
num _entryKey(JMap inst, Map<String, JMap>? recById) {
  final created = _toMs(inst['createdAt']);
  if (created > 0) return created;
  final rec = recById?['${inst['recordId'] ?? ''}'];
  if (rec != null) {
    final act = _toMs(rec['_activityAt']);
    if (act > 0) return act;
    final mod = _toMs(rec['_mod']);
    if (mod > 0) return mod;
  }
  return _toMs(inst['date']);
}

/// م238 — مفتاح **تاريخِ الدفعة**: هو ما يراه المالكُ في القائمة، فهو ما
/// يجب أن يقود الترقيم. يرتدُّ إلى مفتاح الإدخال حين لا تاريخَ للقسط،
/// فلا يتقدّم قسطٌ بلا تاريخٍ إلى الصدارة بمفتاحٍ صفريّ.
num _dateKey(JMap inst, Map<String, JMap>? recById) {
  final d = _toMs(inst['date']);
  return d > 0 ? d : _entryKey(inst, recById);
}

/// الأقساط مرقمة كرونولوجياً بثبات — numberedInstallments حرفياً
/// (الحذف لا يعيد الترقيم؛ فهرس السجلات يُبنى للأقساط القديمة بلا
/// createdAt أو بلا تاريخ).
///
/// م238 — **ترتيبُ المفاتيح صُحِّح** (بلاغ المالك 2026-08-28: «دفعة 2 أقدم
/// من دفعة 1»). كان `createdAt` — أي زمنُ **الإدخال** — هو المفتاحَ الأول،
/// فيتبع الترقيمُ ترتيبَ الطباعة لا التواريخَ المعروضة. وكلُّ من أرَّخ
/// دفعةً بتاريخٍ سابقٍ بعد إدخالِ لاحقةٍ رأى ترقيماً يناقض قائمتَه.
/// والترتيبُ الآن: **تاريخُ الدفعة** ← زمنُ الإدخال (فاصلاً داخل اليوم)
/// ← المعرّف (حتميةٌ على كلِّ الأجهزة كما كان).
///
/// ⚠️ `seq` **عرضيٌّ محضٌ**: لا يدخل أيَّ جمعٍ ولا رصيدٍ ولا مبلغٍ —
/// المجاميعُ تُشتقُّ من `amount` وحدَه. فالتصحيحُ لا يحرّك قرشاً.
List<JMap> numberedInstallments(JMap? debt, List<JMap> records) {
  final active = activeInstallments(debt);
  if (active.isEmpty) return const [];
  Map<String, JMap>? recById;
  if (records.isNotEmpty &&
      active.any(
        (el) => _toMs(el['createdAt']) == 0 || _toMs(el['date']) == 0,
      )) {
    final needed = {
      for (final el in active)
        if (jsTruthy(el['recordId'])) '${el['recordId']}',
    };
    recById = {
      for (final r in records)
        if (needed.contains('${r['id']}')) '${r['id']}': r,
    };
  }
  final sorted = [...active]
    ..sort((a, b) {
      // م238 — تاريخُ الدفعة أولاً.
      final ad = _dateKey(a, recById), bd = _dateKey(b, recById);
      if (ad != bd) return ad.compareTo(bd);
      // ثم زمنُ الإدخال — يفصل دفعتَي اليوم نفسِه بترتيب إدخالهما.
      final ak = _entryKey(a, recById), bk = _entryKey(b, recById);
      if (ak != bk) return ak.compareTo(bk);
      // كسر التعادل بالمعرّف — حتمية على كل الأجهزة (حرفية الأصل).
      return '${a['id'] ?? ''}'.compareTo('${b['id'] ?? ''}');
    });
  return [
    for (var i = 0; i < sorted.length; i++) {...sorted[i], 'seq': i + 1},
  ];
}

/// قائمة الدفعات **للعرض**: الأحدث أعلى القائمة مع احتفاظ كل دفعة
/// برقمها الكرونولوجي الثابت — installmentsForDisplay حرفياً.
List<JMap> installmentsForDisplay(JMap? debt, List<JMap> records) =>
    numberedInstallments(debt, records).reversed.toList();

/// رقم «دفعة N» لسجل دفعة — installmentSeqForRecord حرفياً.
int installmentSeqForRecord(JMap? debt, List<JMap> records, JMap record) {
  final list = numberedInstallments(debt, records);
  if (list.isEmpty) return 1;
  final rid = '${record['id'] ?? ''}';
  for (final x in list) {
    if ('${x['recordId'] ?? ''}' == rid || '${x['id'] ?? ''}' == rid) {
      return jsNumOr0(x['seq']).toInt();
    }
  }
  return list.length;
}

/// حالة تركيبة بدفعاتها — getCasesWithPayments حرفياً.
class ProsCase {
  const ProsCase({
    required this.pros,
    required this.payments,
    required this.paid,
    required this.remaining,
    this.debt,
  });

  final JMap pros;
  final List<JMap> payments; // كل دفعة تحمل _seq
  final num paid;
  final num remaining;
  final JMap? debt;
}

/// الحالات بالأحدث أولاً؛ دفعات كل حالة عبر دينها المرتبط برقمها الثابت
/// وبالأحدث أولاً؛ الكاش paid = الإجمالي وremaining = 0.
List<ProsCase> getCasesWithPayments(
  List<JMap> items,
  List<JMap> debts,
  List<JMap> records,
) {
  final cases = sortByDateNewest([...items.where((r) => r['_t'] == 'p')]);
  final pays = [...items.where((r) => r['_t'] != 'p')];
  return [
    for (final p in cases)
      () {
        JMap? debt;
        for (final d in debts) {
          if (d['prostheticId'] == p['id']) {
            debt = d;
            break;
          }
        }
        final casePays = debt != null
            ? sortByDateNewest([
                for (final r in pays)
                  if (r['debtId'] == debt['id'])
                    {...r, '_seq': installmentSeqForRecord(debt, records, r)},
              ])
            : <JMap>[];
        final paid = debt != null
            ? jsNumOr0(debt['paidAmount'])
            : (jsTruthy(p['isDebt']) ? 0 : jsNumOr0(p['total']));
        final remaining = debt != null ? jsNumOr0(debt['remaining']) : 0;
        return ProsCase(
          pros: p,
          payments: casePays,
          paid: paid,
          remaining: remaining,
          debt: debt,
        );
      }(),
  ];
}
