/// ============================================================================
///  م360 — «كشف الحساب = كلُّ ما يدخل الخزينة» (قرار المالك 2026-09-04)
/// ============================================================================
///
///  بلاغ المالك: «كشف الحساب لا يضمن قيم أو دفعات التركيبات أو قيم
///  التحاليل … أضفها لكشف الحساب وخيار الفلترة فيها اجعله أشمل … كشف
///  الحساب عبارة عن أي قيم تدخل الخزينة».
///
///  الجذر المقيس: `financialStatement` القديم (م99 في home_logic) كان يقرأ
///  التركيبةَ من عمود `amount` — ومسارُ الكتابة **لا يملأه** (القيمةُ في
///  `total`) فسقطت كلُّ التركيبات غير الدَّينية من الكشف — ويستبعد صفوفَ
///  التحاليل كلياً، ولا يستبعد صفوفَ `isPros`/`isDebt` كما تفعل الخزينة.
///
///  الحلُّ: قواعدُ **الخزينة نفسها** ([TreasurySlice] وقرار م111) على مدىً
///  حرٍّ `[from..to]` بدل الشهر، صفاً صفاً:
///    • علاجات: سجلٌ ليس تحليلاً ولا توثيقاً (م253) ولا `isDebt`/`isPros`
///      ولا دفعةً، و`payment ≠ «دين»` (أصلُ دينٍ غير مدفوع) — بمبلغه.
///    • دفعات ديون: `isDebtPayment` لدينٍ عاديّ — بمبلغها.
///    • تركيبات: غيرُ الدَّينية بكامل `total`؛ ودفعاتُ ديونها
///      ([isProsDebtPay]) بـ `_fullAmount ?? amount` — تماماً كما في
///      `prosTotalPaid`/`prosPaidByMethod`.
///    • تحاليل: صفوف `isAnalysis` بمبلغها — نوعٌ مستقلٌّ **ظاهرٌ ومفلتَر**
///      (عزلُ التحاليل عن دخل الخزينة والأرباح محفوظٌ هناك؛ وهنا تدخل
///      الكشفَ لأنها تدخل الخزينة فعلاً — وسطرُ التفصيل يُظهر «منها تحاليل»).
///  فيكون مجموعُ الكشف لشهرٍ = `treasuryTotals.grand + analysesTotals.total`
///  **بالقرش** (شاهد m360)، والقاعدةُ الموروثة من م23 «المبالغُ الموجبة فقط»
///  محفوظة.
///
///  الفلترةُ أشمل: بُعدان — **طريقةُ الدفع** (كاش/تحويل/… المُعرَّفة) و**النوع**
///  ([kStatementKinds]) — والفئاتُ المختارةُ تُطابَق بـ«أو» كما في م99
///  («كاش + تركيبات معاً»)، ودفعةُ دينِ تركيبةٍ تُطابق «تركيبات» و«دفعات
///  ديون» كلتيهما. «دين» القديمة مرادفٌ لـ«دفعات ديون».
library;

import 'extra_revenue.dart' show revenueDay, revenuePatient, pharmacyReceipt, receiptDescription;

import '../../core/finance/cash_payment.dart' show isCashPayment;
import '../../core/locked_services.dart' show isDocumentationOnly;
import '../../core/money.dart' show fromCents, toCents;
import '../../core/utils/js_compat.dart';
import '../archive/month_stats.dart' show isProsDebtPay;
import '../records/home_logic.dart' show kNoClinic;

typedef JMap = Map<String, Object?>;

/// أنواعُ حركات الكشف — بُعدٌ مستقلٌّ عن طريقة الدفع.
const kStatementKindVisit = 'علاجات';
const kStatementKindPros = 'تركيبات';
const kStatementKindDebtPay = 'دفعات ديون';
const kStatementKindAnalysis = 'إيرادات إضافية';

/// ترتيبُ رقائق «النوع» في الفلاتر.
const kStatementKinds = [
  kStatementKindVisit,
  kStatementKindPros,
  kStatementKindDebtPay,
  kStatementKindAnalysis,
];

/// اسمُ فئةِ الدين في م99 — يُقبل مرادفاً لـ[kStatementKindDebtPay].
const kStatementLegacyDebtCategory = 'دين';

/// صفُّ كشفٍ واحد: `payment` طريقةُ الدفع كما خُزِّنت، و`kind` النوع.
typedef StatementRow = ({
  String id,
  String name,
  num amount,
  String payment,
  String service,
  String date,
  String kind,
});

/// مجموعةُ عيادةٍ في الكشف (الأحدثُ أولاً داخلها).
class StatementGroup {
  const StatementGroup(this.clinic, this.total, this.patients);

  final String clinic;
  final num total;
  final List<StatementRow> patients;
}

// م-مرحلة5 — المصنِّفُ الموحّد: كاش = نقد = نقدي (مقصوصة) — كان «كاش»
// وحدها فيختلف كاشُ الكشف عن كاشِ الخزينة (شاهد m360) متى كُتب «نقد».
bool _isCash(String p) => isCashPayment(p);

/// يبني الكشفَ بقواعد الخزينة (انظر رأس الملف). [clinics]/[categories]
/// فارغتان أو null = الكل؛ [nameQuery] فارغ = الكل.
List<StatementGroup> financialStatement(
  List<JMap> records,
  List<JMap> prosthetics,
  List<JMap> debts, {
  required String from,
  required String to,
  Set<String>? clinics,
  Set<String>? categories,
  String nameQuery = '',
  bool includeRefunds = false,
}) {
  bool inRange(Object? d) {
    final s = '${d ?? ''}';
    return s.compareTo(from) >= 0 && s.compareTo(to) <= 0;
  }

  num sortKey(JMap r) => r.containsKey('createdAt')
      ? jsNumOr0(r['createdAt'])
      : jsNumOr0(r['_mod']);

  final q = nameQuery.trim();
  bool nameOk(JMap r) => q.isEmpty || '${r['name'] ?? ''}'.contains(q);
  bool clinicOk(String c) =>
      clinics == null || clinics.isEmpty || clinics.contains(c);

  final cats = categories ?? const <String>{};
  bool catOk(String method, String kind, {bool debtPay = false}) {
    if (cats.isEmpty) return true;
    // م453 — النوع وطريقة الدفع بُعدان متلازمان لا OR: اختيار «علاجات»
    // يجب ألا يمرّر دفعة تركيبات لأنها تحويل/كاش. وإذا اختيرت طريقة دفع
    // وحدها تبقى كل الأنواع بهذه الطريقة كما كان.
    final typeChoices = cats
        .where(
          (c) =>
              kStatementKinds.contains(c) || c == kStatementLegacyDebtCategory,
        )
        .toSet();
    final paymentChoices = cats.difference(typeChoices);
    final debtPayChoice =
        debtPay &&
        (typeChoices.contains(kStatementKindDebtPay) ||
            typeChoices.contains(kStatementLegacyDebtCategory));
    // دفعةُ دين التركيبة مصنّفةٌ «تركيبات»، لكنها تظلُّ ضمن مرشّح «دفعات
    // ديون»/«دين» أيضاً — كما تدخل مجموع الخزينة.
    final kindOk =
        typeChoices.isEmpty || typeChoices.contains(kind) || debtPayChoice;
    // م-مرحلة5 — رقاقةُ طريقةٍ نقدية («كاش») تلتقط مرادفاتها («نقد»/«نقدي»)
    // أيضاً، فيطابق مجموعُ الكشف المفلتَر بـ«كاش» سطرَ «كاش» في التفصيل.
    final paymentOk = paymentChoices.isEmpty ||
        paymentChoices.contains(method) ||
        (isCashPayment(method) && paymentChoices.any(isCashPayment));
    return kindOk && paymentOk;
  }

  final tagged =
      <
        ({
          JMap row,
          String clinic,
          String kind,
          String service,
          num amount,
          num key,
        })
      >[];

  void add(
    JMap r, {
    required String kind,
    required num amount,
    required String service,
    bool debtPay = false,
  }) {
    // Keep the historical receipts-only export available. The interactive
    // reconciliation includes signed refunds and ignores zero-value rows.
    final cents = toCents(amount);
    if (cents == 0 || (cents < 0 && !includeRefunds)) return;
    final c = jsTruthy(r['clinic']) ? '${r['clinic']}' : kNoClinic;
    final method = '${r['payment'] ?? ''}';
    if (!clinicOk(c) || !catOk(method, kind, debtPay: debtPay) || !nameOk(r)) {
      return;
    }
    tagged.add((
      row: r,
      clinic: c,
      kind: kind,
      service: service,
      amount: fromCents(cents),
      key: sortKey(r),
    ));
  }

  final receipts = <String>{};
  for (final r in records) {
    final analysis = jsTruthy(r['isAnalysis']);
    final day = analysis ? revenueDay(r) : r['date'];
    if (!inRange(day)) continue;
    final service = '${r['service'] ?? ''}'.trim();
    // تحاليل — نوعٌ مستقلٌّ (TreasurySlice.analyses).
    if (analysis) {
      final id = '${r['id'] ?? ''}';
      if (id.isNotEmpty && !receipts.add(id)) continue;
      final an = '${r['analysisName'] ?? ''}'.trim();
      final label = service.isEmpty
          ? (an.isEmpty ? kStatementKindAnalysis : an)
          : (an.isEmpty || service.contains(an) ? service : '$service · $an');
      add(
        {...r,'date':day,'name':revenuePatient(r)},
        kind: kStatementKindAnalysis,
        amount: jsNumOr0(r['amount']),
        service: pharmacyReceipt(r) ? receiptDescription(r) : label,
      );
      continue;
    }
    // دفعاتُ الديون (regDebtPays/pdPays) — قبل أيِّ استبعادٍ آخر كالخزينة.
    if (jsTruthy(r['isDebtPayment'])) {
      final pros = isProsDebtPay(r, debts);
      final label = service.isEmpty
          ? 'دفعة دين'
          : (service.contains('دفعة') ? service : 'دفعة دين · $service');
      add(
        r,
        kind: pros ? kStatementKindPros : kStatementKindDebtPay,
        amount: pros
            ? jsNumOr0(jsOr(r['_fullAmount'], r['amount']))
            : jsNumOr0(r['amount']),
        service: label,
        debtPay: true,
      );
      continue;
    }
    // recs — بشروط الخزينة حرفياً.
    if (isDocumentationOnly(r['service'])) continue;
    if (jsTruthy(r['isDebt']) || jsTruthy(r['isPros'])) continue;
    if (r['payment'] == 'دين') continue;
    add(
      r,
      kind: kStatementKindVisit,
      amount: jsNumOr0(r['amount']),
      service: service,
    );
  }

  for (final p in prosthetics) {
    if (!inRange(p['date'])) continue;
    // الدَّينيةُ يدخل مالُها عبر دفعاتها (pdPays) لا هنا — كالخزينة.
    if (jsTruthy(p['isDebt'])) continue;
    final t = '${p['prosType'] ?? ''}'.trim().replaceAll('null', '');
    add(
      p,
      kind: kStatementKindPros,
      amount: jsNumOr0(p['total']),
      service: t.isEmpty ? kStatementKindPros : '$kStatementKindPros · $t',
    );
  }

  // م114 — بالتاريخ أولاً ثم الأحدثُ إنشاءً ضمن اليوم.
  tagged.sort((a, b) {
    final c = '${b.row['date'] ?? ''}'.compareTo('${a.row['date'] ?? ''}');
    return c != 0 ? c : b.key.compareTo(a.key);
  });

  final groups = <String, List<StatementRow>>{};
  final cents = <String, int>{};
  for (final t in tagged) {
    final r = t.row;
    cents[t.clinic] = (cents[t.clinic] ?? 0) + toCents(t.amount);
    (groups[t.clinic] ??= []).add((
      // م445 — معرّف صف ثابت للعرض/التحديد فقط: لا يُكتب ولا يغيّر
      // البيانات، لكنه يمنع صفين متشابهين من مشاركة تحديدٍ واحد.
      id: '${r['id'] ?? ''}',
      name: jsTruthy(r['name']) ? '${r['name']}' : '—',
      amount: t.amount,
      payment: '${r['payment'] ?? ''}',
      service: t.service,
      date: '${r['date'] ?? ''}',
      kind: t.kind,
    ));
  }
  return [
    for (final e in groups.entries)
      StatementGroup(e.key, fromCents(cents[e.key] ?? 0), e.value),
  ];
}

/// مجاميعُ الكشف بعد الفلاتر — بالقروش الصحيحة (م85): الإجمالي، وتوزيعه
/// كاش/غير كاش (اصطلاحُ الخزينة: كاش وإلا فتحويل، فـ cash + xfer == grand)،
/// و«منها تحاليل» (جزءٌ من الإجمالي لا إضافةٌ عليه).
({num grand, num cash, num xfer, num analyses}) statementTotals(
  List<StatementGroup> groups,
) {
  var g = 0, c = 0, x = 0, a = 0;
  for (final grp in groups) {
    for (final r in grp.patients) {
      final v = toCents(r.amount);
      g += v;
      if (_isCash(r.payment)) {
        c += v;
      } else {
        x += v;
      }
      if (r.kind == kStatementKindAnalysis) a += v;
    }
  }
  return (
    grand: fromCents(g),
    cash: fromCents(c),
    xfer: fromCents(x),
    analyses: fromCents(a),
  );
}
