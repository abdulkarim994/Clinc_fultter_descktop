/// م470 — **قراءاتٌ مقصورةٌ لشاشاتِ المال** بدل `moneyTablesProvider`
/// (التاريخُ كلُّه في الذاكرة).
///
/// ## القاعدةُ الحديدية لكلِّ دالّةٍ هنا
///
/// «**SQL يُضيّق، وDart يحكم**» (م291 · م303): لكلِّ موضعٍ حدّدنا الشرطَ
/// الذي يطبّقه كودُه الأصليُّ على الجداول الكاملة، ثم نجلب بـSQL مجموعةً
/// **أعمَّ مضمونةً** من كلِّ صفٍّ يمكن أن يقبله ذلك الشرط — ويبقى الشرطُ
/// الأصليُّ نفسُه يُطبَّق عليها بلا تغيير. فلا حكمَ ينتقل إلى الاستعلام.
///
/// ## وثلاثةُ ثوابتَ تقوم عليها البراهين (لا افتراضات)
///
///   • **الترتيب**: `getAll()` بلا `ORDER BY` ومرشِّحُ المالك بـ`+` (م469)
///     ⇒ مسحٌ بترتيب `rowid`. وكلُّ جلبٍ هنا **بترتيب `rowid`** كذلك
///     (`getByIdsInTableOrder` أو `ORDER BY rowid`) ⇒ المجموعةُ المُحضَرةُ
///     **تسلسلٌ جزئيٌّ من الجدول بترتيبه** — فـ«أوّلُ مطابقٍ» و`sort` غيرُ
///     المستقرّ في دارت يعطيان النتيجةَ نفسَها حرفياً.
///   • **العمودُ مصدرُ حقيقةِ حقلِه**: `prepareForStorage` يضع كلَّ حقلٍ
///     معروفٍ في عموده ولا يُدخله الكتلة، ولا `json_set` في المشروع كلِّه.
///     والاستثناءُ الوحيدُ ردمُ `phase2a` لـ`debtId` — وقد نسخ قيمةَ الكتلةِ
///     إلى العمود **نفسَها** ⇒ `records.debtId` مطابقٌ للصفِّ المدموج.
///   • **لا صفَّ بلا معرّف**: كلُّ مسارِ كتابةٍ (`upsert` · الدمج) يرفض
///     المعرّفَ الفارغ — ولذلك تُسقط `getByIds*` القيمتين `''`/`'null'`
///     أصلاً (سابقةُ م294/م302/م303).
library;

import '../../data/db/visit_indexes.dart'
    show revenueFlagExpression, revenueIncomeExpression;
import 'dart:convert' show jsonDecode;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../data/db/local_db.dart' show parseRowDataInPlace;
import '../../data/repositories/base_repository.dart' show BaseRepository;
import '../../data/repositories/repositories.dart' show Repositories;
import '../appointments/appointments_tab.dart' show apptRevProvider;
import '../patients/patients_tab.dart' show patientsRevProvider;
import '../records/home_logic.dart' show kNoClinic;
import 'finance_screen.dart' show financeRevProvider;
import '../../data/sync/money_coverage.dart'
    show moneyCoverage, moneyMonthsOfClosed, monthsIn;
import '../appointments/appointments_range.dart' show apptRangeFetcherProvider;
import 'money_coverage_registry.dart' show trackMoneyClosedRange;
import 'money_tables.dart'
    show
        MoneyTables,
        moneyTablesProvider,
        scopedDebtReadsProvider,
        scopedMonthReadsProvider;
import 'treasury_logic.dart' show ProsCaseRow;

final _identRe = RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$');

/// معرّفاتُ الصفوف التي [expr] فيها يساوي إحدى [values] — **بلا كتلة**.
///
/// ولا يُسقط أيَّ قيمة (بخلاف `getIdsByJsonFieldIn` الذي يُسقط `''`/`'null'`):
/// الشرطُ الأصليُّ في بعض المواضع يقبلهما، فالإسقاطُ هنا كان سيُضيّق.
/// والتجزئةُ إلزاميةٌ (حدُّ متغيّرات SQLite 999).
Set<String> _idsWhereIn(
    BaseRepository repo, String expr, Iterable<Object> values) {
  final want = values.toSet().toList();
  if (want.isEmpty) return const {};
  final db = repo.db;
  final oc = db.ownerClause();
  final out = <String>{};
  const chunk = 500;
  for (var i = 0; i < want.length; i += chunk) {
    final slice =
        want.sublist(i, i + chunk > want.length ? want.length : i + chunk);
    final marks = List.filled(slice.length, '?').join(',');
    for (final r in db.query(
      'SELECT id FROM ${repo.tableName} '
      'WHERE _deleted = 0 AND $expr IN ($marks)${oc.sql}',
      [...slice, ...oc.params],
    )) {
      out.add('${r['id']}');
    }
  }
  return out;
}

/// تعبيرُ حقلٍ في الكتلة — مفهرسٌ متى وُجد فهرسُ التعبيرِ نفسِه حرفياً.
String _jsonExpr(String field) {
  if (!_identRe.hasMatch(field)) {
    throw ArgumentError('اسمُ حقلٍ غيرُ مقبول: «$field»');
  }
  return "json_extract(data, '\$.$field')";
}

/// قيمٌ «رخوة» لمقارنةٍ نصّيةٍ في دارت (`'${v}' == s`).
///
/// 🔴 الكودُ الأصليُّ في بعض المواضع يقارن **نصَّ** القيمة، فحقلٌ مخزَّنٌ
/// رقماً `5` في الكتلة يطابق المعرّفَ `'5'`. و`json_extract` يُرجع حينها
/// عدداً، والعددُ في SQLite **لا يساوي نصّاً أبداً** ⇒ كانت SQL ستُسقطه.
/// فتُمرَّر الصيغةُ العدديةُ أيضاً متى كان نصُّها الدارتيُّ هو القيمةَ نفسَها.
List<Object> _looseKeys(Iterable<String> values) => [
      for (final v in values) ...[
        v,
        if (int.tryParse(v) case final i? when '$i' == v) i,
        if (double.tryParse(v) case final d? when '$d' == v) d,
      ],
    ];

// ═══════════════════════════════════════════════════════════════════════════
//  ١) دفترُ اليوم — بحثان بالمعرّف (إضافةُ تحليل · تعديلُ سجل)
// ═══════════════════════════════════════════════════════════════════════════

/// م470 — المرشَّحون لبحثِ «السجلُّ ذو المعرّف [id]» (كان مسحَ الجدول كلِّه).
///
/// الشرطُ الأصليُّ `'${r['id']}' == id` ⇒ لا يقبل إلا صفَّ هذا المعرّف،
/// والمعرّفُ مفتاحٌ أوّليٌّ نصّيّ ⇒ الجلبُ به مجموعةٌ أعمُّ مضمونة.
List<Map<String, Object?>> recordsForIdLookup(Repositories repos, String id) =>
    repos.records.getByIdsInTableOrder([id]).cast<Map<String, Object?>>();

/// أوّلُ سجلٍّ معرّفُه [id] — حلقةُ دفترِ اليوم الأصليةُ حرفياً (نسخةٌ منه).
Map<String, Object?>? firstRecordWithId(Iterable<Map<String, Object?>> records, String id) {
  for (final r in records) {
    if ('${r['id']}' == id) return Map<String, Object?>.from(r);
  }
  return null;
}

/// م470 — المرشَّحون لدَينِ «تعديل السجل»، **بترتيب الجدول**.
///
/// الشرطُ الأصليُّ (أوّلُ مطابقٍ يفوز):
/// `'${m[link] ?? ''}' == rowId  ||  ('$eDebtId' غيرُ فارغ && '${m['id']}' == '$eDebtId')`
///   • الشقُّ الأوّل: `link` حقلٌ في الكتلة (`recordId`/`prostheticId`) ولا
///     عمودَ له ⇒ فهرساه (م302/م303)، **بالقيمِ الرخوة** لأن المقارنةَ نصّية.
///     و`rowId` غيرُ فارغٍ دائماً (الشاشةُ تنسحب قبلها) فشقُّ `?? ''` لا يقبل
///     صفّاً بلا رابط.
///   • الشقُّ الثاني: المفتاحُ الأوّليّ.
List<Map<String, Object?>> editDebtCandidates(
  Repositories repos, {
  required String link,
  required String rowId,
  required Object? eDebtId,
}) {
  final did = '${eDebtId ?? ''}';
  return repos.debts
      .getByIdsInTableOrder({
        ..._idsWhereIn(repos.debts, _jsonExpr(link), _looseKeys([rowId])),
        if (did.isNotEmpty) did,
      })
      .cast<Map<String, Object?>>();
}

/// حلقةُ «تعديل السجل» الأصليةُ حرفياً: أوّلُ دَينٍ يطابق.
Map<String, Object?>? findEditDebt(
  Iterable<Object?> debts, {
  required String link,
  required String rowId,
  required Object? eDebtId,
}) {
  for (final x in debts) {
    final m = Map<String, Object?>.from(x as Map);
    if ('${m[link] ?? ''}' == rowId ||
        ('${eDebtId ?? ''}'.isNotEmpty && '${m['id']}' == '$eDebtId')) {
      return m;
    }
  }
  return null;
}

// ═══════════════════════════════════════════════════════════════════════════
//  ٢) مختبراتُ المكتب — تاريخُ المختبرات المُعرَّفة كلُّه، لا الجداولُ كلُّها
// ═══════════════════════════════════════════════════════════════════════════

/// م470 — جداولُ شاشةِ المختبرات المكتبية لمختبراتِ الإعدادات [labs].
///
/// 🔴 **ولا تُقصَر بالشهر** (حكمُ م293 قائم): `labCases`/`labCasesCount`
/// تمرّ على تاريخِ المختبر كلِّه. لكنّ **كلَّ** مستهلكٍ في الشاشة يبدأ
/// بـ`p['labName'] == lab` لـ`lab` من [labs] حصراً ⇒ فالمُحضَر:
///   • التركيبات: `labName ∈ labs` (مساواةٌ صارمةٌ في دارت ⇒ نصٌّ مطابق).
///   • الديون: `prostheticId ∈ معرّفاتِها` — شرطُ `labCases` الصارم
///     `d['prostheticId'] == p['id']`، **بترتيب الجدول** (أوّلُ مطابقٍ يفوز).
///   • السجلات: `debtId ∈ معرّفاتِ تلك الديون` — شرطُ دفعاتِ تاريخِ الحالة
///     `r['debtId'] == d['id']`، بترتيب الجدول (الفرزُ بعدها غيرُ مستقرّ).
///
/// ⚠️ **كلفةٌ معلنة**: `labName` بلا فهرسٍ (مسحُ SQL لجدول التركيبات وحدَه،
/// بلا فكِّ كتلٍ في دارت) · و`records.debtId` **بلا فهرسٍ أيضاً** ⇒ مسحُ
/// SQL للسجلات. أرخصُ بكثيرٍ من `getAll()` (لا خرائطَ دارت لمليون صفّ)،
/// ويصير بحثاً مفهرساً تلقائياً متى أُضيف `idx_records_debtid`.
MoneyTables labsDeskTables(Repositories repos, List<String> labs) {
  final prosthetics = repos.prosthetics
      .getByIdsInTableOrder(
          _idsWhereIn(repos.prosthetics, _jsonExpr('labName'), labs))
      .cast<Map<String, Object?>>();
  final debts = repos.debts
      .getByIdsInTableOrder(_idsWhereIn(repos.debts, _jsonExpr('prostheticId'),
          [for (final p in prosthetics) '${p['id']}']))
      .cast<Map<String, Object?>>();
  final records = repos.records
      .getByIdsInTableOrder(_idsWhereIn(
          repos.records, 'debtId', [for (final d in debts) '${d['id']}']))
      .cast<Map<String, Object?>>();
  return (records: records, prosthetics: prosthetics, debts: debts);
}

/// المفتاحُ نصُّ JSON لقائمة المختبرات: القائمةُ لا تتساوى بنيوياً فلا
/// تصلح مفتاحاً لعائلة (كلُّ بناءٍ كان سيُعيد القراءة).
///
/// ومخرجُ الطوارئ: أيُّ مفتاحِ تقصيرٍ مطفأٍ ⇒ المصدرُ الكاملُ **نفسُه حرفياً**
/// (نمطُ `rangeMoneyTablesProvider`).
final labsDeskTablesProvider =
    Provider.autoDispose.family<MoneyTables, String>((ref, labsJson) {
  if (!ref.watch(scopedMonthReadsProvider) ||
      !ref.watch(scopedDebtReadsProvider)) {
    return ref.watch(moneyTablesProvider);
  }
  // نفسُ النبضات التي يراقبها المصدرُ الكامل — فلا يُفقد إبطالٌ.
  ref.watch(patientsRevProvider);
  ref.watch(financeRevProvider);
  ref.watch(apptRevProvider);
  final labs = [for (final l in jsonDecode(labsJson) as List) '$l'];
  return labsDeskTables(ref.watch(reposProvider), labs);
});

// ═══════════════════════════════════════════════════════════════════════════
//  ٣) الخزينة — `allDebts`/`allPros` لجدول التركيبات (م157) بلا التاريخ كلِّه
// ═══════════════════════════════════════════════════════════════════════════

/// م470 — `allDebts`/`allPros` التي تحتاجها `prosCaseRows` لشريحةٍ من [tb].
///
/// `prosCaseRows` لا تلمسهما إلا بثلاثةِ بحوثٍ بمفتاح، ومداخلُها كلُّها من
/// صفوف [tb] نفسِها (`s.pros ⊆ tb.prosthetics` و`s.pdPays ⊆ tb.records`):
///   • `debtOfPros(p['id'])`: أوّلُ دَينٍ `prostheticId == p['id']` ⇒ فهرسُ
///     `idx_debts_jpros` بمعرّفات تركيبات [tb] (مساواةٌ صارمة).
///   • `debtById(r['debtId'])`: المفتاحُ الأوّليّ بمعرّفات ديون سجلات [tb].
///   • `prosById(debt['prostheticId'])` ودَينُه من البحث السابق حصراً ⇒
///     المفتاحُ الأوّليّ بـ`prostheticId` تلك الديون.
/// **وهذا هو قيدُ م157 نفسُه**: التركيبةُ الأمُّ ودَينُها من شهرٍ سابق
/// يُجلبان **بالمعرّف** لا بالشهر — فلا تسقط دفعةٌ عابرةٌ للشهور.
///
/// والديونُ **بترتيب الجدول**: `debtOfPros` يأخذ أوّلَ مطابق، وتكرارُ
/// `prostheticId` بيانٌ شاذٌّ ممكن (م303).
///
/// ومخرجا الطوارئ: [scopedMonth] مطفأٌ ⇒ [tb] هو المصدرُ الكاملُ نفسُه
/// فيُعاد جدولاه **حرفياً** (السلوكُ القديم)؛ و[scopedDebts] مطفأٌ ⇒ ديونُ
/// [tb] الكاملةُ (`getAll()` في المصدر المقصور) كما كانت.
({List<Map<String, Object?>> debts, List<Map<String, Object?>> prosthetics}) prosCaseLinkTables(
  Repositories repos,
  MoneyTables tb, {
  required bool scopedMonth,
  required bool scopedDebts,
}) {
  if (!scopedMonth) return (debts: tb.debts, prosthetics: tb.prosthetics);
  final needed = repos.debts
      .getByIdsInTableOrder({
        for (final r in tb.records)
          if (r['debtId'] != null) '${r['debtId']}',
        ..._idsWhereIn(repos.debts, _jsonExpr('prostheticId'), [
          for (final p in tb.prosthetics)
            if (p['id'] != null) '${p['id']}',
        ]),
      })
      .cast<Map<String, Object?>>();
  final pros = repos.prosthetics
      .getByIdsInTableOrder({
        for (final d in needed)
          if (d['prostheticId'] != null) '${d['prostheticId']}',
      })
      .cast<Map<String, Object?>>();
  return (debts: scopedDebts ? needed : tb.debts, prosthetics: pros);
}

/// مفتاحُ حالةٍ في جدول التركيبات — سجلٌّ بنيويُّ المساواة (لا `ProsCaseRow`
/// الذي يُعاد بناؤه كلَّ إطار فيُبطل الذاكرة). والحقولُ الثلاثةُ هي كلُّ ما
/// تقرؤه `prosCaseDetailRows` من الحالة لتختار صفوفَها.
typedef ProsCaseKey = ({String id, String debtId, bool isDebtPay});

ProsCaseKey prosCaseKeyOf(ProsCaseRow c) =>
    (id: c.id, debtId: c.debtId, isDebtPay: c.isDebtPay);

/// م470 — `allRecords`/`allPros` التي تحتاجها `prosCaseDetailRows` لـ[cases].
///
/// لكلِّ حالةٍ فرعٌ واحدٌ من ثلاثة، وكلٌّ بحثٌ بمفتاح:
///   • صفُّ «دفعة دين»: أوّلُ سجلٍّ `r['id'] == c.id` ⇒ المفتاحُ الأوّليّ.
///   • حالةٌ دَينية: `isDebtPayment && '${r['debtId']}' == c.debtId` ⇒ عمودُ
///     `debtId` (مصدرُ حقيقته — رأسُ الملف). و`c.debtId` معرّفُ دَينٍ نصّيٌّ
///     فالمقارنةُ النصّيةُ على العمود تطابق نصَّ الصفِّ المدموج. بترتيب
///     الجدول لأن الفرزَ بعدها بالتاريخ غيرُ مستقرّ.
///   • غيرُ الدَّينية: أوّلُ تركيبةٍ `p['id'] == c.id` ⇒ المفتاحُ الأوّليّ.
///
/// ⚠️ `records.debtId` بلا فهرس ⇒ مسحُ SQL (لا فكَّ كتلٍ في دارت) — ويصير
/// مفهرساً تلقائياً متى أُضيف `idx_records_debtid`.
({List<Map<String, Object?>> records, List<Map<String, Object?>> prosthetics}) prosCaseDetailTables(
    Repositories repos, Iterable<ProsCaseKey> cases) {
  final recIds = <String>{};
  final debtIds = <String>{};
  final prosIds = <String>{};
  for (final c in cases) {
    if (c.isDebtPay) {
      recIds.add(c.id);
    } else if (c.debtId.isNotEmpty) {
      debtIds.add(c.debtId);
    } else {
      prosIds.add(c.id);
    }
  }
  final records = repos.records
      .getByIdsInTableOrder({
        ...recIds,
        ..._idsWhereIn(repos.records, 'debtId', debtIds),
      })
      .cast<Map<String, Object?>>();
  final prosthetics =
      repos.prosthetics.getByIdsInTableOrder(prosIds).cast<Map<String, Object?>>();
  return (records: records, prosthetics: prosthetics);
}

/// م470 — مسارُ الطباعة: [prosCaseDetailTables] طازجةً عند الطلب، ومخرجُ
/// الطوارئ ([scoped] مطفأٌ) القراءتان الكاملتان حرفياً كما كانتا.
({List<Map<String, Object?>> records, List<Map<String, Object?>> prosthetics}) prosCaseDetailTablesFor(
  Repositories repos,
  Iterable<ProsCaseKey> cases, {
  required bool scoped,
}) =>
    scoped
        ? prosCaseDetailTables(repos, cases)
        : (
            records: repos.records.getAll().cast<Map<String, Object?>>(),
            prosthetics: repos.prosthetics.getAll().cast<Map<String, Object?>>(),
          );

/// م470 — تفاصيلُ الحالة المفتوحة **مذكَّرةً لكلِّ نبضةِ بيانات** بدل
/// قراءتين كاملتين في كلِّ بناءٍ لجدول التركيبات (خطُّ م300 الأساس).
///
/// ويراقب النبضاتِ الثلاث: كانت القراءةُ الكاملةُ في `build` طازجةً مع كلِّ
/// بناء، وكلُّ كتابةٍ تزيد إحداها ⇒ لا تقادمَ يُكسَب.
///
/// ومخرجُ الطوارئ (م470): `scopedMonthReads` مطفأٌ ⇒ الجدولان الكاملان
/// (نفسُ صفوفِ `getAll()` بترتيبها) كما كان قبل هذا البند.
final prosCaseDetailTablesProvider = Provider.autoDispose
    .family<({List<Map<String, Object?>> records, List<Map<String, Object?>> prosthetics}), ProsCaseKey>(
        (ref, k) {
  if (!ref.watch(scopedMonthReadsProvider)) {
    final full = ref.watch(moneyTablesProvider);
    return (records: full.records, prosthetics: full.prosthetics);
  }
  ref.watch(patientsRevProvider);
  ref.watch(financeRevProvider);
  ref.watch(apptRevProvider);
  return prosCaseDetailTables(ref.watch(reposProvider), [k]);
});

// ═══════════════════════════════════════════════════════════════════════════
//  ٤) كشفُ الحساب — مدىً مغلق `[from..to]`
// ═══════════════════════════════════════════════════════════════════════════

/// صفوفُ جدولٍ تاريخُها في المدى المغلق — **شرطُ `financialStatement` نفسُه**.
///
/// شرطُه `'${d ?? ''}'` بين [from] و[to] بمقارنةٍ نصّية، و`date` عمودٌ نصّيٌّ
/// معروف. والمقارنتان متطابقتان: الحدّان تاريخان ASCII، وأوّلُ حرفٍ مختلفٍ
/// عنهما يُرتَّب ترتيباً واحداً في UTF-8 (SQLite) وUTF-16 (دارت).
/// والتاريخُ الغائبُ نصُّه `''` فلا يدخل إلا إن كان [from] فارغاً ⇒ يُضاف
/// `date IS NULL` حينها وحدَها. و`ORDER BY rowid`: الفرزُ بعدها غيرُ مستقرّ.
///
/// E2 — [nameQuery]/[clinics] مرشّحان **أعمّان مضمونان** (مجموعةٌ فوقيّة):
/// `financialStatement` يعيد تطبيقَ شرطَيه الدقيقَين بعدهما، فالمخرجُ لا
/// يتغيّر وإنّما لا تُحمَّل (ولا تُحلَّل كتلتُها) صفوفُ غير المطابقين.
/// الاسمُ: `r['name']` من الكتلة ⇒ `instr(...)>0` على الكتلة أو على عمود
/// `patient_name` احتياطاً. العيادةُ: تُطبَّق على جدولٍ بعمود `clinic` فقط.
List<Map<String, Object?>> _closedRangeRows(
  BaseRepository repo,
  String from,
  String to, {
  String nameQuery = '',
  Set<String> clinics = const {},
  bool hasClinicColumn = false,
}) {
  final db = repo.db;
  final oc = db.ownerClause();
  final nullDay = from.isEmpty ? ' OR date IS NULL' : '';
  final extra = StringBuffer();
  final extraParams = <Object?>[];
  final q = nameQuery.trim();
  if (q.isNotEmpty) {
    extra.write(" AND (instr(IFNULL(json_extract(data, '\$.name'), ''), ?) > 0"
        " OR instr(IFNULL(json_extract(data, '\$.extraRevenuePatientName'), ''), ?) > 0"
        ' OR instr(IFNULL(patient_name, \'\'), ?) > 0)');
    extraParams.addAll([q, q, q]);
  }
  if (clinics.isNotEmpty && hasClinicColumn) {
    final marks = List.filled(clinics.length, '?').join(',');
    // «بدون عيادة» ⇒ يُضاف الفارغُ/الغائب في العمود والكتلة (فوقيّ).
    final noClinic = clinics.contains(kNoClinic);
    extra.write(' AND (clinic IN ($marks)'
        " OR json_extract(data, '\$.clinic') IN ($marks)"
        "${noClinic ? " OR IFNULL(clinic, '') = '' OR IFNULL(json_extract(data, '\$.clinic'), '') IN ('', '0')" : ''}"
        ')');
    extraParams.addAll([...clinics, ...clinics]);
  }
  // Keep the common range indexed. Only receipts may be collected in
  // a different month. Testing rowid also handles a receipt matching both.
  final carry = repo.tableName == 'records';
  final carried = carry ? '''
      OR rowid IN (
        SELECT rowid FROM records WHERE _deleted=0
        AND $revenueFlagExpression IS NOT NULL
        AND $revenueIncomeExpression BETWEEN ? AND ?
      )''' : '';
  final rows = db.query(
    'SELECT * FROM ${repo.tableName} WHERE _deleted = 0 '
    'AND ((date >= ? AND date <= ?)$nullDay$carried)$extra${oc.sql} ORDER BY rowid',
    [from, to, if (carry) ...[from, to], ...extraParams, ...oc.params],
  );
  return [for (final r in rows) parseRowDataInPlace(r)];
}

/// م470 — جداولُ كشفِ الحساب لمدىً مغلق.
///
/// الديونُ لا تُلمس في `financialStatement` إلا عبر `isProsDebtPay(r, debts)`
/// لـ`r` من صفوف المدى ⇒ بحثٌ بـ`r['debtId']` ⇒ المفتاحُ الأوّليّ بديون
/// صفوف المدى (نفسُ برهانِ م302). ومخرجُ الطوارئ [scopedDebts] مطفأٌ ⇒
/// الجدولُ كاملاً كما كان.
MoneyTables statementTables(
  Repositories repos, {
  required String from,
  required String to,
  required bool scopedDebts,
  String nameQuery = '',
  Set<String> clinics = const {},
}) {
  final records = _closedRangeRows(repos.records, from, to,
      nameQuery: nameQuery, clinics: clinics, hasClinicColumn: true);
  final prosthetics =
      _closedRangeRows(repos.prosthetics, from, to, nameQuery: nameQuery);
  final debts = scopedDebts
      ? repos.debts
          .getByIdsInTableOrder({
            for (final r in records)
              if (r['debtId'] != null) '${r['debtId']}',
          })
          .cast<Map<String, Object?>>()
      : repos.debts.getAll().cast<Map<String, Object?>>();
  return (records: records, prosthetics: prosthetics, debts: debts);
}

/// مدى كشف الحساب — سجلٌّ بنيويُّ المساواة فيصلح مفتاحاً لعائلة.
typedef StatementRange = ({String from, String to});

/// م470 — كشفُ الحساب **مذكَّرٌ ومقصورٌ على مداه**. يُعاد بناءُ الشاشة مع
/// كلِّ حرفٍ في البحث وكلِّ فلتر — ولا واحدٌ منها يغيّر المفتاح.
///
/// ومخرجُ الطوارئ: `scopedMonthReads` مطفأٌ ⇒ المصدرُ الكاملُ **نفسُه
/// حرفياً** (نمطُ `rangeMoneyTablesProvider`).
final statementTablesProvider =
    Provider.autoDispose.family<MoneyTables, StatementRange>((ref, r) {
  // م-مرحلة5 — مدى الكشف «معروضٌ» ما دام مراقَباً (انظر `trackMoneyRange`).
  trackMoneyClosedRange(ref, r.from, r.to);
  if (!ref.watch(scopedMonthReadsProvider)) {
    return ref.watch(moneyTablesProvider);
  }
  ref.watch(patientsRevProvider);
  ref.watch(financeRevProvider);
  ref.watch(apptRevProvider);
  return statementTables(ref.watch(reposProvider),
      from: r.from, to: r.to, scopedDebts: ref.watch(scopedDebtReadsProvider));
});

/// E2 — كشفُ الحساب مع الاسم والعيادة مدفوعَين إلى SQL. المفتاحُ يحمل
/// الفلاترَ؛ [clinics] مضمومةٌ بفاصلٍ `\u0001` ليبقى المفتاحُ بنيويَّ المساواة.
typedef StatementQuery = ({String from, String to, String name, String clinics});

final statementTablesFilteredProvider =
    Provider.autoDispose.family<MoneyTables, StatementQuery>((ref, k) {
  // R3 — كشفُ مريضٍ: لا يُسجَّل مدى أشهرٍ للجلب (يُجلب تاريخُ المريض وحدَه
  // عبر [statementPatientHistoryProvider]). كشفُ العيادة كلِّها: الجلبُ
  // مسقوفٌ بـ12 شهراً (الأحدث) — انظر [statementFetchRange].
  // S1 — مسارُ «تاريخ المريض» فقط لاسمٍ يطابق مريضاً مسجَّلاً واحداً تماماً
  // ونجح جلبُه كاملاً؛ وإلا (جزئي/متعدد/مجهول/فشل/سقف) ⇒ مدى الأشهر المسقوف.
  var patientMode = false;
  if (statementPatientScoped(k.name) &&
      statementPatientExact(ref.read(reposProvider), k.name)) {
    final h = ref.watch(statementPatientHistoryProvider(
        (from: k.from, to: k.to, name: k.name.trim())));
    // أثناء التحميل/التأخير لا يُسجَّل مدى (الجلبُ جارٍ)؛ الفشلُ ⇒ المدى.
    patientMode = h.isLoading || h.value == true;
  }
  if (!patientMode) {
    final fr = statementFetchRange(k.from, k.to);
    trackMoneyClosedRange(ref, fr.from, fr.to);
  }
  if (!ref.watch(scopedMonthReadsProvider)) {
    return ref.watch(moneyTablesProvider);
  }
  ref.watch(patientsRevProvider);
  ref.watch(financeRevProvider);
  ref.watch(apptRevProvider);
  return statementTables(ref.watch(reposProvider),
      from: k.from,
      to: k.to,
      scopedDebts: ref.watch(scopedDebtReadsProvider),
      nameQuery: k.name,
      clinics: {
        for (final c in k.clinics.split('\u0001'))
          if (c.isNotEmpty) c,
      });
});


/// R3 — سقفُ أشهر الجلب لكشف العيادة كلِّها.
const int kStatementFetchCapMonths = 12;

/// R3 — الكشفُ «لمريض» متى كتب المستخدمُ اسماً (حرفان فأكثر).
bool statementPatientScoped(String name) => name.trim().length >= 2;

/// R3 — مدى الجلب لكشف العيادة: آخرُ [kStatementFetchCapMonths] شهراً من
/// المدى المطلوب. [capped] ⇒ المدى المعروضُ أوسعُ مما يُجلب (يُنبَّه المستخدم).
({String from, String to, bool capped}) statementFetchRange(
    String from, String to) {
  final mm = moneyMonthsOfClosed(from, to);
  if (mm == null) return (from: from, to: to, capped: false);
  final ms = monthsIn(mm);
  if (ms.length <= kStatementFetchCapMonths) {
    return (from: from, to: to, capped: false);
  }
  final first = ms[ms.length - kStatementFetchCapMonths];
  return (from: '$first-01', to: to, capped: true);
}

typedef StatementPatientKey = ({String from, String to, String name});

/// S1 — مهلةُ التأخير بعد توقف الكتابة قبل جلب تاريخ المريض.
final statementPatientDebounceProvider =
    Provider<Duration>((ref) => const Duration(milliseconds: 600));

/// S1 — هل [name] (بعد القصّ) يطابق **تماماً** اسمَ مريضٍ مسجَّلٍ واحدٍ، ولا
/// يحوي اسمَ أيِّ مريضٍ آخر (فالمرشّحُ في الكشف substring)؟ وإلا فالجلبُ
/// بالاسم لا يغطي ما سيُعرض.
bool statementPatientExact(Repositories repos, String name) {
  final q = name.trim();
  if (q.isEmpty) return false;
  try {
    final db = repos.patients.db;
    final oc = db.ownerClause();
    final rows = db.query(
        'SELECT name FROM patients WHERE _deleted = 0 AND instr(name, ?) > 0'
        '${oc.sql} LIMIT 3',
        [q, ...oc.params]);
    if (rows.length != 1) return false;
    return '${rows.first['name'] ?? ''}'.trim() == q;
  } catch (_) {
    return false;
  }
}

/// R3/S1 — جلبُ **تاريخِ المريض** لاسمٍ يطابق مريضاً مسجَّلاً تماماً، بعد
/// تأخيرٍ ~600ms من توقف الكتابة. القيمة true فقط إن كان الجلبُ ناجحاً
/// وكاملاً (لا سقف 2000، لا بلا اتصال/مُطفأ/جارٍ)؛ false ⇒ تعود الشاشةُ إلى
/// مدى الأشهر (الشريطُ ينبّه) وتُظهر رسالةَ الفشل. لا يرمي.
final statementPatientHistoryProvider = FutureProvider.autoDispose
    .family<bool, StatementPatientKey>((ref, k) async {
  final name = k.name.trim();
  if (!statementPatientScoped(name)) return false;
  try {
    if (!statementPatientExact(ref.read(reposProvider), name)) return false;
    final f = ref.read(apptRangeFetcherProvider);
    final mm = moneyMonthsOfClosed(k.from, k.to);
    if (f != null && mm != null) {
      final ctx = ref.read(syncContextProvider);
      if (moneyCoverage(ctx, f, mm).covered) return true;
    }
    var disposed = false;
    ref.onDispose(() => disposed = true);
    final d = ref.read(statementPatientDebounceProvider);
    if (d > Duration.zero) await Future<void>.delayed(d);
    if (disposed) return false;
    final o = await ref
        .read(syncEngineProvider)
        .fetchPatientHistoryOutcome(name: name);
    if (disposed) return false;
    if (o.merged > 0) {
      ref.read(financeRevProvider.notifier).state++;
      ref.read(patientsRevProvider.notifier).state++;
    }
    return o.ok && !o.capped;
  } catch (_) {
    return false;
  }
});
