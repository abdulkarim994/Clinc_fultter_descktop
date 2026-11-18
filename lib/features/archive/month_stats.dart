/// حسابات الأرشيف الشهري — نقل حرفي لدوال utils/helpers.js وArchiveTab.vue:
/// استثناءات getMonthRecs (لا دين/تركيبة/دفعة/طريقة «دين»/دفعة تركيبة)،
/// دفعات الديون العادية تدخل كاش/تحويل الشهر، prosTotal = مجموع التركيبات
/// غير الدين + دفعات ديون التركيبات (إصلاح FIX الموثق في الأصل)، وحصة
/// طبيب التركيبات من pdDocAmt (_docAmount عند حضوره وإلا amount).
/// الترتيب byNewestFirst: مفتاح النشاط (_activityAt وإلا التاريخ) ثم المعرف.
library;

import '../../core/finance/cash_payment.dart' show isCashPayment;
import '../../core/locked_services.dart' show isDocumentationOnly;
import '../../core/money.dart' show fromCents, toCents;
import '../../core/utils/js_compat.dart';

typedef JMap = Map<String, Object?>;

/// _activityKey — حرفياً: _activityAt المنتهي > 0، وإلا زمن التاريخ.
num activityKey(JMap? r) {
  final a = jsNumber(r?['_activityAt']);
  if (a.isFinite && a > 0) return a;
  final dateStr = '${r?['date'] ?? ''}';
  if (r?['date'] == null || dateStr.isEmpty) return 0;
  final d = DateTime.tryParse(dateStr);
  return d?.millisecondsSinceEpoch ?? 0;
}

/// byNewestFirst — الأحدث أولاً، وتعادل المفتاح يُحسم بالمعرف تنازلياً.
int byNewestFirst(JMap a, JMap b) {
  final ak = activityKey(a), bk = activityKey(b);
  if (ak != bk) return bk.compareTo(ak);
  final ai = '${a['id'] ?? ''}', bi = '${b['id'] ?? ''}';
  return ai.compareTo(bi) < 0 ? 1 : (ai.compareTo(bi) > 0 ? -1 : 0);
}

List<JMap> sortByNewest(List<JMap> arr) => [...arr]..sort(byNewestFirst);

/// م113 — قرار المالك: قوائم التاريخ تُرتَّب **بالتاريخ أولاً** (الأحدث
/// أعلى)، وعند تساوي اليوم بالأحدث نشاطاً (وقت التسجيل) ثم المعرف —
/// فسجلٌ مؤرَّخ غداً يعلو سجلات اليوم ولو سُجِّل قبلها (كان الترتيب
/// بمفتاح النشاط وحده فيخلط التواريخ).
num dateKeyOf(JMap? r) {
  final s = '${r?['date'] ?? ''}';
  if (s.isEmpty) return 0;
  final d = DateTime.tryParse(s);
  return d?.millisecondsSinceEpoch ?? 0;
}

int byDateNewestFirst(JMap a, JMap b) {
  final ad = dateKeyOf(a), bd = dateKeyOf(b);
  if (ad != bd) return bd.compareTo(ad);
  return byNewestFirst(a, b);
}

/// م343 — **المفتاحُ يُحسب مرّةً لكلِّ صفٍّ لا مرّتين لكلِّ مقارنة.**
///
/// كان `[...arr]..sort(byDateNewestFirst)`: المقارِنُ يستدعي `DateTime.tryParse`
/// على الطرفين في **كلِّ** مقارنة — ~35 ألفَ تحليلٍ نصّيٍّ لفرز 1,600 دَين،
/// قِيست **112 مث** للفرزة (بلاغُ بطء تبويب الديون على المكتب، حساب
/// `ibabd981`). فتُحسب المفاتيحُ (التاريخُ · النشاطُ · المعرّف) مرّةً لكلِّ
/// صفّ، ثمّ يُفرز بها بالمعيار نفسِه حرفاً: التاريخُ تنازلياً، ثمّ
/// `_activityAt`، ثمّ المعرّفُ تنازلياً — فالترتيبُ هو هو (حارسُ م343/أ
/// يقارنه بالمقارِن القديم على 2,000 صفٍّ بتعادلاتٍ وتواريخَ فارغة).
List<JMap> sortByDateNewest(List<JMap> arr) {
  final keyed = <(num, num, String, JMap)>[
    for (final r in arr)
      (dateKeyOf(r), activityKey(r), '${r['id'] ?? ''}', r),
  ];
  keyed.sort((a, b) {
    if (a.$1 != b.$1) return b.$1.compareTo(a.$1);
    if (a.$2 != b.$2) return b.$2.compareTo(a.$2);
    final c = a.$3.compareTo(b.$3);
    return c < 0 ? 1 : (c > 0 ? -1 : 0);
  });
  return [for (final k in keyed) k.$4];
}

/// م226 — فهرسُ الديون بالمعرّف، **مُلحَقٌ بالقائمة نفسِها**.
///
///  ## الجذرُ المقيس
///
///  `isProsDebtPay` كان يمسح قائمةَ الديون **خطّياً لكلِّ سجل**، وهو يُنادى
///  في **تسعة مواضعَ** داخل ستِّ دوالٍّ (شرائحُ الأرشيف والأرباحُ الشهرية
///  والسنوية وشرائحُ الخزينة) — أي `O(سجلات × ديون)`. عند بيانات م222:
///  أربعةُ أشهرٍ × ~2000 سجل × 1600 دَين ≈ **12.8 مليون مقارنةٍ** لكلِّ
///  بناءِ شاشةِ أرشيف. وهو مصدرُ النموِّ **الأسوأ من الخطّي** (×27.5 من
///  1000 إلى 20000 صف) المقيسِ في م222.
///
///  ## لماذا `Expando` ولم يكفِ متغيّرٌ محلي
///
///  ثلاثةٌ من المواضع داخل **قائمةِ تهيئةِ باني** `TreasurySlice`، ولا
///  يمكن التصريحُ بمتغيّرٍ محليٍّ هناك. والبديلُ تفكيكُ الباني — تغييرٌ
///  بنيويٌّ في مسارِ مالٍ بلا حاجة. و`Expando` يُلحق الفهرسَ بالقائمة
///  **بمرجعٍ ضعيف**: يُبنى مرةً لكلِّ قائمةٍ ويُجمَع معها، ويُصلح المواضعَ
///  التسعةَ بلا لمسِ موضعِ نداءٍ واحد.
///
///  ## التكافؤُ حرفياً — ثلاثةُ تفاصيلَ مقصودة
///
///   • **أولُ ظهورٍ يفوز**: المسحُ الخطّي كان يُرجع أولَ صفٍّ يطابق
///     المعرّف، فالفهرسُ يُبنى بـ`putIfAbsent` لا بالإسناد المباشر.
///   • **المفتاحُ القيمةُ الخام لا نصُّها**: الأصلُ يقارن `d['id'] ==
///     r['debtId']` بدلالة `==`. فلو كان أحدُهما عدداً والآخرُ نصّاً لأعطى
///     التنصيصُ نتيجةً مختلفة. فالفهرسُ مفاتيحُه `Object?` وبحثُه بالقيمة
///     الخام — نفسُ دلالةِ `==` بالضبط.
///   • **حارسُ التقادم**: يُحفَظ طولُ القائمة مع الفهرس، فإن تغيّر أُعيد
///     البناء. والقوائمُ هنا تُبنى جديدةً في كل قراءةٍ ولا تُعدَّل في مكانها.
final Expando<({int len, Map<Object?, JMap> byId})> _debtIdxByList =
    Expando('م226/فهرس-الديون');

Map<Object?, JMap> debtsByIdIndex(List<JMap> debts) {
  final c = _debtIdxByList[debts];
  if (c != null && c.len == debts.length) return c.byId;
  final byId = <Object?, JMap>{};
  for (final d in debts) {
    byId.putIfAbsent(d['id'], () => d); // أولُ ظهورٍ يفوز
  }
  _debtIdxByList[debts] = (len: debts.length, byId: byId);
  return byId;
}

/// isProsDebtPay — دفعة دين تركيبة (دينها المرتبط type=prosthetic).
///
/// م226 — النتيجةُ نفسُها حرفياً، والبحثُ بالفهرس بدل المسح الخطّي.
bool isProsDebtPay(JMap r, List<JMap> debts) {
  if (!jsTruthy(r['isDebtPayment']) || !jsTruthy(r['debtId'])) return false;
  final d = debtsByIdIndex(debts)[r['debtId']];
  return d != null && d['type'] == 'prosthetic';
}

/// pdDocAmt — _docAmount عند حضور المفتاح (كما في `!== undefined`) وإلا amount.
num pdDocAmt(JMap r) => r.containsKey('_docAmount')
    ? jsNumOr0(r['_docAmount'])
    : jsNumOr0(r['amount']);

double _sum(Iterable<JMap> arr, String key) =>
    arr.fold<double>(0, (s, item) => s + jsNumOr0(item[key]));

/// م-مرحلة5 — المصنِّفُ الموحّد (كاش = نقد = نقدي، مقصوصة). كان `== 'كاش'`
/// فيختلف كاشُ الأرشيف عن كاشِ الأرباح الشهرية لنفس الشهر.
bool _cash(JMap r) => isCashPayment(r['payment']);

/// prosDocEarnings — كاش/تحويل حصة طبيب التركيبات (غير الدين) + دفعات ديونها.
({num pCash, num pXfer, num pDoc}) prosDocEarnings(
    List<JMap> cp, List<JMap> pdPays) {
  final nonDebt = [...cp.where((p) => !jsTruthy(p['isDebt']))];
  final rawCash = _sum(nonDebt.where(_cash), 'doctorShare') +
      pdPays.where(_cash).fold<double>(0, (s, r) => s + pdDocAmt(r));
  final rawXfer = _sum(nonDebt.where((p) => !_cash(p)), 'doctorShare') +
      pdPays.where((r) => !_cash(r)).fold<double>(0, (s, r) => s + pdDocAmt(r));
  return (
    pCash: fromCents(toCents(rawCash)),
    pXfer: fromCents(toCents(rawXfer)),
    pDoc: fromCents(toCents(rawCash + rawXfer)),
  );
}

bool _inMonth(JMap r, String m) => '${r['date'] ?? ''}'.startsWith(m);

/// getMonthRecs — سجلات الشهر النقدية الصافية (كل الاستثناءات حرفياً).
/// نظام «التحاليل» — صفوف التحاليل (isAnalysis) معزولة مالياً بالكامل:
/// تُستبعد من أخطر حارسٍ (يغذي الأرباح + الأرشيف + الخزينة) فلا تدخل أي
/// إجمالي دخلٍ أبداً.
List<JMap> getMonthRecs(List<JMap> records, List<JMap> debts, String m) => [
      for (final r in records)
        if (_inMonth(r, m) &&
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
    ];

/// getMonthRegDebtPays — دفعات الديون العادية.
List<JMap> getMonthRegDebtPays(
        List<JMap> records, List<JMap> debts, String m) =>
    [
      for (final r in records)
        if (_inMonth(r, m) &&
            jsTruthy(r['isDebtPayment']) &&
            !isProsDebtPay(r, debts))
          r,
    ];

List<JMap> getMonthPros(List<JMap> prosthetics, String m) =>
    [for (final p in prosthetics) if (_inMonth(p, m)) p];

/// getMonthPdPays — دفعات ديون التركيبات.
List<JMap> getMonthPdPays(List<JMap> records, List<JMap> debts, String m) => [
      for (final r in records)
        if (_inMonth(r, m) && isProsDebtPay(r, debts)) r,
    ];

class MonthData {
  const MonthData({
    required this.inMem,
    required this.cash,
    required this.xfer,
    required this.prosDoc,
    required this.prosTotal,
    required this.total,
  });

  final bool inMem;
  final num cash;
  final num xfer;
  final num prosDoc;
  final num prosTotal;
  final num total;
}

/// monthData — حرفياً (بما فيه إصلاح prosTotal الموثق في الأصل).
MonthData monthData(
  String m, {
  required List<JMap> records,
  required List<JMap> prosthetics,
  required List<JMap> debts,
}) {
  final mr = getMonthRecs(records, debts, m);
  final rdp = getMonthRegDebtPays(records, debts, m);
  final mp = getMonthPros(prosthetics, m);
  final pd = getMonthPdPays(records, debts, m);
  final inMem =
      mr.isNotEmpty || mp.isNotEmpty || pd.isNotEmpty || rdp.isNotEmpty;
  final rawCash = _sum(mr.where(_cash), 'amount') +
      _sum(rdp.where(_cash), 'amount');
  final rawXfer = _sum(mr.where((r) => !_cash(r)), 'amount') +
      _sum(rdp.where((r) => !_cash(r)), 'amount');
  final prosDoc = prosDocEarnings(mp, pd).pDoc;
  final rawProsTotal =
      _sum(mp.where((p) => !jsTruthy(p['isDebt'])), 'total') +
          _sum(pd, 'amount');
  return MonthData(
    inMem: inMem,
    cash: fromCents(toCents(rawCash)),
    xfer: fromCents(toCents(rawXfer)),
    prosDoc: prosDoc,
    prosTotal: fromCents(toCents(rawProsTotal)),
    total: fromCents(toCents(rawCash + rawXfer + rawProsTotal)),
  );
}

/// أشهر البيانات الموجودة تنازلياً — months computed (بدون getKnownMonths
/// السحابية؛ القاعدة المحلية هي مصدر الحقيقة الكامل هنا).
/// م227 — **تجميعُ الصفوف بالشهر مرةً واحدة.**
///
///  ## الجذرُ المقيس
///
///  شاشةُ الأرشيف تُنادي `monthData` **لكلِّ شهر**، وكلُّ نداءٍ يمرّ على
///  القائمة **كاملةً** أربعَ مرات (`getMonthRecs` · `getMonthRegDebtPays`
///  · `getMonthPros` · `getMonthPdPays`). فأربعةُ أشهرٍ = **16 مروراً**
///  على ثمانيةِ آلافٍ وخمسِ مئة صف، و24 شهراً = 96 مروراً. وهذا مصدرُ
///  النموِّ الأسوأ من الخطّي المقيسِ في م222 (×27.5).
///
///  ## ولماذا التجميعُ في Dart لا قراءةٌ محدودةٌ من SQL
///
///  جرّبتُ القراءةَ المحدودةَ لكلِّ شهرٍ **فكانت أسوأ**: 210 ← 324 م.ث عند
///  20 ألف صف. والسببُ مقيس: بيانات العيادة أربعةُ أشهرٍ فقط ⇒ كلُّ شهرٍ
///  **ربعُ الجدول**، و**مسحُ نطاقٍ بالفهرس أبطأُ من المسح التسلسلي حين
///  يعيد ربعَ الصفوف** (بحثٌ في شجرةٍ ثم قراءةُ صفحةٍ عشوائيةٍ لكلِّ صف،
///  بدل قراءةٍ متتاليةٍ للصفحات). فأُعيد التصميمُ إلى: **قراءةٌ واحدةٌ
///  تسلسلية — وهي الأرخص — ثم تجميعٌ واحدٌ في الذاكرة.**
///
///  ## التكافؤُ مبرهَن
///
///  `_inMonth(r, m)` هو `date.startsWith(m)`، و`m` سبعةُ محارفَ دائماً.
///  فـ`date.startsWith(m)` ⟺ `date.length >= 7 && date.substring(0,7) == m`.
///  إذن دلوُ `m` **يساوي تماماً** `{r : _inMonth(r, m)}` — لا فائقاً ولا
///  ناقصاً. وصفٌّ بتاريخٍ أقصرَ من سبعةٍ لا ينتمي لأيِّ شهرٍ في الحالتين.
Map<String, List<JMap>> groupByMonth(List<JMap> rows) {
  final out = <String, List<JMap>>{};
  for (final r in rows) {
    final d = '${r['date'] ?? ''}';
    if (d.length < 7) continue;
    (out[d.substring(0, 7)] ??= <JMap>[]).add(r);
  }
  return out;
}

List<String> monthsOf(List<JMap> records, List<JMap> prosthetics) {
  final set = <String>{};
  for (final r in [...records, ...prosthetics]) {
    final d = '${r['date'] ?? ''}';
    if (d.length >= 7) set.add(d.substring(0, 7));
  }
  return set.toList()..sort((a, b) => b.compareTo(a));
}

/// سجلات تفصيل الشهر — detailRecords (نقدية + دفعات عادية + تركيبات غير
/// الدين + دفعات التركيبات) مرتبة بالأحدث.
List<JMap> detailRecords(
  String m, {
  required List<JMap> records,
  required List<JMap> prosthetics,
  required List<JMap> debts,
}) {
  final mr = getMonthRecs(records, debts, m);
  final rdp = getMonthRegDebtPays(records, debts, m);
  final mp = [
    for (final p in getMonthPros(prosthetics, m))
      if (!jsTruthy(p['isDebt'])) p,
  ];
  final pd = getMonthPdPays(records, debts, m);
  return sortByNewest([...mr, ...rdp, ...mp, ...pd]);
}
