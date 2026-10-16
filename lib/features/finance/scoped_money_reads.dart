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

import 'dart:convert' show jsonDecode;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../data/db/local_db.dart' show LocalDb, parseRowDataInPlace;
import '../../data/repositories/base_repository.dart' show BaseRepository;
import '../../data/repositories/repositories.dart' show Repositories;
import '../appointments/appointments_tab.dart' show apptRevProvider;
import '../patients/patients_tab.dart' show patientsRevProvider;
import 'finance_screen.dart' show financeRevProvider;
import 'statement_logic.dart'
    show
        kStatementKindAnalysis,
        kStatementKindDebtPay,
        kStatementKindPros,
        kStatementKinds,
        kStatementKindVisit,
        kStatementLegacyDebtCategory;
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
/// م479 — الشرطُ الآن عبر [_rangeWhere] المشتركِ مع مجاميعِ SQL.
List<Map<String, Object?>> _closedRangeRows(BaseRepository repo, String from, String to) {
  final db = repo.db;
  final w = _rangeWhere(db, from, to);
  final rows = db.query(
    'SELECT * FROM ${repo.tableName} WHERE ${w.sql} ORDER BY rowid',
    w.params,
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
}) {
  final records = _closedRangeRows(repos.records, from, to);
  final prosthetics = _closedRangeRows(repos.prosthetics, from, to);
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

// ═══════════════════════════════════════════════════════════════════════════
//  م479 — الكشفُ الماليُّ المحصور: المجاميعُ بـ SQL والصفوفُ بصفحاتٍ
// ═══════════════════════════════════════════════════════════════════════════
//
//  المشكلة: `statementTables` يقرأ كلَّ صفوفِ المدى (`SELECT *`) دفعةً واحدةً
//  على خيط الواجهة — ومدى 2020→اليوم على عيادةٍ كبيرة = تجمّد/إغلاق.
//  (قيس في م478-أ: 571,982 صفاً، 33.5 ثانية.)
//
//  المبدأ: المجاميعُ لا تحتاج تحميلَ الصفوف، والصفوفُ لا تُعرض كلُّها.
//  • المجاميعُ: `SUM` بـ SQL **بالقروش الصحيحة**، بشرطٍ منسوخٍ حرفياً من
//    `_closedRangeRows` عبر [_rangeWhere]، ومنطقِ أنواعٍ مطابقٍ لـ
//    `financialStatement` حرفياً (يُثبته الاختبارُ الذهبيُّ بالقرش).
//  • الصفوفُ: صفحاتُ keyset `(date, id)` بحدٍّ 200، والواجهةُ `ListView`
//    بدل `Column` — فلا تُحمَّل أكثرُ من صفحةٍ في أيِّ لحظة.
//  • السقفُ: إن تجاوز العددُ [kStatementDetailCap] عُرضت المجاميعُ +
//    تجميعٌ شهريٌّ، والتفاصيلُ لكلِّ شهرٍ على حدة. والمجاميعُ لا تتأثّر
//    بالسقف أبداً (يُسقطه الاختبارُ إن حدث).
//  • الـ PDF: فوق [kStatementPdfCap] «ملخّصٌ شهريٌّ» معنونٌ بذلك —
//    لا PDF تفصيليٌّ مقطوعٌ أبداً.
//
//  ومخرجُ الطوارئ: علَمُ `statementPagedEnabled` مطفأٌ ⇒ المسارُ الحاليُّ
//  حرفياً (يُفعَّل بعد تطابقٍ ذهبيٍّ بالقرش 100%).

/// م479 — سقفُ صفوفِ التفاصيلِ المعروضةِ في الكشف.
///
/// قيمةٌ أوليةٌ (مقيسةٌ في م478-أ: 5000 صف = 126 مث) — تُعاد معايرتُها بعد
/// قياسٍ على جهازٍ حقيقيّ. تغييرُها لا يغيّر أيَّ إجماليٍّ (اختبار 9).
const kStatementDetailCap = 5000;

/// م479 — سقفُ صفوفِ الـ PDF التفصيليِّ.
///
/// قيمةٌ أوليةٌ — لكنَّ قياسَ م478-أ أثبت أنَّ `simpleTablePdf` **يرمي
/// استثناءً فوق ~753 صفاً** (20 صفحةً حدُّ الحزمة). فالقيمةُ الفعليةُ
/// المطبَّقةُ هي أصغرُ القيمتين، وفوقها PDF «ملخّصٌ شهريٌّ».
const kStatementPdfCap = 20000;

/// م479 — الحدُّ الفعليُّ لصفوفِ الـ PDF (يُحترم حدُّ الحزمةِ المقيسُ).
const kStatementPdfHardCap = 753;

/// م479 — شرطُ المدى المغلقِ **المشتركُ**.
///
/// يُبنى حرفياً كما في `_closedRangeRows`: التاريخُ النصّيُّ `[from..to]`
/// (أو `date IS NULL` حين يكون `from` فارغاً)، و`_deleted = 0`، ومرشِّحُ
/// المالك. أيُّ اختلافٍ بين المسارين خطأٌ يُسقطه الاختبارُ الذهبيُّ.
({String sql, List<Object?> params}) _rangeWhere(
  LocalDb db,
  String from,
  String to,
) {
  final oc = db.ownerClause();
  final nullDay = from.isEmpty ? ' OR date IS NULL' : '';
  return (
    sql: '_deleted = 0 AND ((date >= ? AND date <= ?)$nullDay)${oc.sql}',
    params: [from, to, ...oc.params],
  );
}

/// م479 — حقلٌ بدمجِ الكتلةِ فوق العمود.
///
/// مطابقٌ لـ `parseRowDataInPlace` حرفياً (`row.addAll(parsed)`): قيمةُ
/// الكتلةِ إن وُجد المسارُ (حتى لو `null` صريحٌ)، وإلا قيمةُ العمود.
String _mergedField(String field, String column) =>
    "(CASE WHEN json_type(data, '\$.$field') IS NOT NULL "
    "THEN json_extract(data, '\$.$field') ELSE $column END)";

/// م479 — `jsTruthy` لحقلِ علَمٍ في الكتلة (مخزَّنٌ عدداً `0/1`).
///
/// `jsTruthy`: null⇒خطأ، bool⇒نفسُها، num⇒≠0، نصٌّ⇒غيرُ فارغٍ، كائنٌ⇒صحيحٌ.
/// الأعلامُ تُكتب عدداً (`0/1`) فالمعادلُ `= 1`. وإن كان للعلَمِ عمودٌ
/// ([column]) دُمجت الكتلةُ فوقَه كما في `parseRowDataInPlace` (`addAll`).
String _flagTrue(String field, [String? column]) {
  final blob = "json_extract(data, '\$.$field')";
  final merged = column == null
      ? blob
      : "(CASE WHEN json_type(data, '\$.$field') IS NOT NULL "
            "THEN $blob ELSE $column END)";
  return "($merged = 1)";
}

/// م479 — مجاميعُ الكشفِ بـ SQL **بالقروش الصحيحة**.
///
/// مطابقةٌ بالقرشِ لمجاميعِ المسارِ الحاليِّ (`financialStatement` +
/// `statementTotals`) لكلِّ تركيبةِ فلاتر — يُثبتها الاختبارُ الذهبيُّ.
/// الشرطُ (`WHERE`) من [_rangeWhere] المشتركِ، ومنطقُ الأنواعِ والفلاترِ
/// منسوخٌ من `financialStatement` حرفياً:
///
/// • السجلاتُ: تحليلٌ (`isAnalysis`) بمبلغِه؛ دفعةُ دينٍ (`isDebtPayment`)
///   — لدينِ تركيبةٍ (`isProsDebtPay`) بـ `_fullAmount ?? amount` وإلا
///   بمبلغِها؛ وتُستبعد خدمةُ التوثيقِ (`مراجعة`) و`isDebt`/`isPros`
///   و`payment = 'دين'`؛ والباقي «علاجاتٌ» بمبلغِه.
/// • التركيباتُ: غيرُ الدَّينيةِ (`isDebt`) بكاملِ `total`.
/// • المبالغُ الموجبةُ فقطُ (م23)؛ والتقريبُ `ROUND(x * 100)` مطابقٌ لـ
///   `toCents` (`(x * 100).round()`) — وكلاهما نصفٌ لأعلى للموجب.
/// • «كاش» في الكشفِ = `TRIM(payment) = 'كاش'` **حرفياً** (لا المرادفاتُ).
/// • العيادةُ: `clinic` العمودُ (أو «بدون عيادة» عند غيابِها).
/// • الاسمُ: `instr(name, q) > 0` (مطابقٌ لـ `contains` — وحسّاسٌ لحالة
///   الأحرفِ كما في دارت، لا `LIKE`).
/// • الفئاتُ: بُعدا النوعِ وطريقةِ الدفعِ كما في `catOk` — ودفعةُ دينِ
///   التركيبةِ تطابق «تركيبات» و«دفعات ديون» كلتيهما، و«دين» القديمةُ
///   مرادفٌ لـ«دفعات ديون».
///
/// تُعاد القروشُ أعداداً صحيحةً (`int`) — لا `double` أبداً.
///
/// 🔴 أيُّ حالةٍ لا يتطابق فيها SQL تُحسب بالمسارِ الحاليِّ **على دفعاتٍ**
/// ولا يُخترع منطقٌ جديدٌ — لكنَّ الاختبارَ الذهبيَّ يُثبت التطابقَ الكاملَ
/// قبل التفعيل.
({int grandC, int cashC, int xferC, int analysesC}) statementTotalsSql(
  Repositories repos, {
  required String from,
  required String to,
  Set<String>? clinics,
  Set<String>? categories,
  String nameQuery = '',
}) {
  final q = nameQuery.trim();

  // ── مرشِّحاتُ دارت ⇒ SQL ──────────────────────────────────────────
  // العيادات.
  final clinicList = clinics?.where((c) => c.isNotEmpty).toList() ?? [];
  String clinicSqlFor(String clinicExpr) => clinicList.isEmpty
      ? ''
      : " AND (CASE WHEN TRIM(COALESCE($clinicExpr,'')) = '' "
            "THEN 'بدون عيادة' ELSE TRIM($clinicExpr) END) "
            'IN (${List.filled(clinicList.length, '?').join(',')})';

  // الفئاتُ: تُقسَّم إلى أنواعٍ وطرقِ دفعٍ كما في `catOk` تماماً.
  final cats = categories ?? const <String>{};
  final typeChoices = {
    for (final c in cats)
      if (kStatementKinds.contains(c)) c
      else if (c == kStatementLegacyDebtCategory) kStatementKindDebtPay,
  };
  final paymentChoices = cats
      .where((c) => !kStatementKinds.contains(c) && c != kStatementLegacyDebtCategory)
      .toList();
  String paymentSqlFor(String paymentExpr) => paymentChoices.isEmpty
      ? ''
      : " AND TRIM(COALESCE($paymentExpr,'')) IN "
        '(${List.filled(paymentChoices.length, '?').join(',')})';

  // الاسمُ: `contains` ⇒ `instr` (لا `LIKE` — حسّاسٌ لحالة الأحرف).
  final nameSql = q.isEmpty ? '' : " AND instr(COALESCE(${_mergedField('name', "''")},''), ?) > 0";

  // ── حقولُ كلِّ جدولٍ (عمودٌ أم كتلةٌ) ────────────────────────────────
  // السجلاتُ: `payment`/`clinic`/`amount` أعمدةٌ (phase2a) تُدمج الكتلةُ فوقَها.
  // التركيباتُ: لا أعمدةَ لـ`payment`/`clinic`/`total` — الكتلةُ فقط.
  // (`clinic_id` عمودٌ لكنَّ دارت تقرأ `clinic` من الكتلةِ.)
  final recPayment = _mergedField('payment', 'payment');
  final recClinic = _mergedField('clinic', 'clinic');
  String prosBlob(String f) => "json_extract(data, '\$.$f')";
  final prosPayment = prosBlob('payment');
  final prosClinic = prosBlob('clinic');

  // ── منطقُ الأنواعِ (مطابقٌ لـ `financialStatement`) ────────────────
  // دفعةُ دينِ التركيبةِ: دينُها من نوعِ `prosthetic`.
  // `debtId` عمودٌ في السجلاتِ (phase2a) — والكتلةُ تدمج فوقَه.
  final debtIdMerged = _mergedField('debtId', 'debtId');
  final debtsTable = repos.debts.tableName;
  final prosPayCheck = "EXISTS (SELECT 1 FROM $debtsTable d WHERE d._deleted = 0 "
      "AND d.id = $debtIdMerged "
      "AND json_extract(d.data, '\$.type') = 'prosthetic')";

  // نوعُ صفِّ السجلاتِ.
  // `isDebt`/`isPros`/`isDebtPayment` أعمدةٌ (phase2a) — تُدمج الكتلةُ فوقَها.
  // `isAnalysis` في الكتلةِ فقط.
  final isDebtPayFlag = _flagTrue('isDebtPayment', 'isDebtPayment');
  final recKindExpr = "(CASE "
      "WHEN ${_flagTrue('isAnalysis')} THEN '$kStatementKindAnalysis' "
      "WHEN $isDebtPayFlag THEN "
      "(CASE WHEN $prosPayCheck THEN '$kStatementKindPros' "
      "ELSE '$kStatementKindDebtPay' END) "
      "WHEN TRIM(COALESCE(service,'')) = 'مراجعة' THEN '__skip__' "
      "WHEN ${_flagTrue('isDebt', 'isDebt')} OR ${_flagTrue('isPros', 'isPros')} THEN '__skip__' "
      "WHEN TRIM(COALESCE($recPayment,'')) = 'دين' THEN '__skip__' "
      "ELSE '$kStatementKindVisit' END)";

  // قروشُ صفِّ السجلاتِ (المبلغُ النوعيُّ × 100 مقرَّباً).
  final recAmountMerged = _mergedField('amount', 'amount');
  final recCentsExpr = "(CAST(ROUND("
      "(CASE WHEN $prosPayCheck "
      "THEN COALESCE(json_extract(data, '\$._fullAmount'), $recAmountMerged, 0) "
      "ELSE COALESCE($recAmountMerged, 0) END) * 100"
      ") AS INTEGER))";

  // نوعُ صفِّ التركيباتِ (الدَّينيةُ تُستبعد — مالُها عبر دفعاتِها).
  // `isDebt` في الكتلةِ فقط (لا عمودَ في التركيباتِ).
  final prosKindExpr = "(CASE WHEN ${_flagTrue('isDebt')} THEN '__skip__' "
      "ELSE '$kStatementKindPros' END)";

  // قروشُ صفِّ التركيباتِ (`total` الكاملُ — في الكتلةِ فقط).
  final prosCents =
      "(CAST(ROUND(COALESCE(json_extract(data, '\$.total'), 0) * 100) AS INTEGER))";

  // مرشِّحُ الفئاتِ لكلِّ جدولٍ (علَمُ دفعةِ الدينِ يختلف بينَهما).
  String typeWhereFor(String kindExpr, String debtPayFlag) {
    if (typeChoices.isEmpty) return '';
    final marks = typeChoices.map((_) => '?').join(',');
    return ' AND ($kindExpr IN ($marks)'
        " OR ($debtPayFlag AND 'دفعات ديون' IN ($marks)))";
  }

  final recTypeWhere = typeWhereFor(recKindExpr, isDebtPayFlag);
  // التركيباتُ ليست دفعاتِ دينٍ أبداً (`debtPay: false` في `financialStatement`).
  final prosTypeWhere = typeWhereFor(prosKindExpr, '(1 = 0)');

  ({int grandC, int cashC, int xferC, int analysesC}) sumTable(
    BaseRepository repo, {
    required String kindExpr,
    required String centsExpr,
    required String typeWhere,
    required String paymentExpr,
    required String clinicExpr,
  }) {
    final db = repo.db;
    final w = _rangeWhere(db, from, to);
    final isCash = "TRIM(COALESCE($paymentExpr,'')) = 'كاش'";
    final sql =
        'SELECT '
        "SUM(CASE WHEN $isCash THEN $centsExpr ELSE 0 END) AS c_c, "
        "SUM(CASE WHEN NOT ($isCash) THEN $centsExpr ELSE 0 END) AS x_c, "
        "SUM(CASE WHEN $kindExpr = '$kStatementKindAnalysis' THEN $centsExpr ELSE 0 END) AS a_c, "
        'SUM($centsExpr) AS g_c '
        'FROM ${repo.tableName} WHERE ${w.sql} '
        "AND $kindExpr != '__skip__' "
        'AND $centsExpr > 0 '
        '${clinicSqlFor(clinicExpr)}$typeWhere${paymentSqlFor(paymentExpr)}$nameSql';
    final params = <Object?>[
      ...w.params,
      ...clinicList,
      ...typeChoices,
      ...typeChoices, // لدفعةِ دينِ التركيبةِ (تطابقُ النوعين)
      ...paymentChoices,
      if (q.isNotEmpty) q,
    ];
    final rows = db.query(sql, params);
    final r = rows.isEmpty ? <String, Object?>{} : rows.first;
    int v(Object? x) => (x as num?)?.toInt() ?? 0;
    return (
      grandC: v(r['g_c']),
      cashC: v(r['c_c']),
      xferC: v(r['x_c']),
      analysesC: v(r['a_c']),
    );
  }

  final a = sumTable(
    repos.records,
    kindExpr: recKindExpr,
    centsExpr: recCentsExpr,
    typeWhere: recTypeWhere,
    paymentExpr: recPayment,
    clinicExpr: recClinic,
  );
  final b = sumTable(
    repos.prosthetics,
    kindExpr: prosKindExpr,
    centsExpr: prosCents,
    typeWhere: prosTypeWhere,
    paymentExpr: prosPayment,
    clinicExpr: prosClinic,
  );
  return (
    grandC: a.grandC + b.grandC,
    cashC: a.cashC + b.cashC,
    xferC: a.xferC + b.xferC,
    analysesC: a.analysesC + b.analysesC,
  );
}

/// م479 — عددُ صفوفِ الكشفِ في المدى (قبل أيِّ تحميلٍ).
///
/// يُستعمل لاتّخاذِ قرارِ السقفِ: إن تجاوز [kStatementDetailCap] عُرضت
/// المجاميعُ والتجميعُ الشهريُّ بدلَ التفاصيلِ المسطّحةِ. العددُ هنا لصفوفِ
/// المدى الخامِ (قبل فلاترِ الأنواع) — تقديرٌ آمنٌ يُبقي القرارَ متحفّظاً.
int statementCount(
  Repositories repos, {
  required String from,
  required String to,
}) {
  var total = 0;
  for (final repo in [repos.records, repos.prosthetics]) {
    final db = repo.db;
    final w = _rangeWhere(db, from, to);
    final rows = db.query(
      'SELECT COUNT(*) AS n FROM ${repo.tableName} WHERE ${w.sql}',
      w.params,
    );
    total += ((rows.first['n'] as num?) ?? 0).toInt();
  }
  return total;
}

/// م479 — صفحةُ كشفٍ واحدةٌ بترتيبِ keyset `(date, id)` الثابتِ الحتميِّ.
///
/// تُعيد صفوفاً خاماً (مدموجةَ الكتلةِ) جاهزةً لـ `financialStatement`.
/// [afterDate]/[afterId] مفتاحُ الصفحةِ السابقةِ (null للأولى)، و[limit]
/// حجمُ الصفحةِ (200 افتراضياً). الترتيبُ تصاعديٌّ بـ `(date, id)` —
/// حتميٌّ حتى مع تواريخَ مكرّرةٍ (يُثبته الاختبار).
///
/// 🔴 تُستعمل مع `statementTotalsSql` للمجاميع — لا تُحسب المجاميعُ من
/// الصفوفِ المحمَّلةِ أبداً (يُسقطه الاختبارُ 7).
List<Map<String, Object?>> statementPage(
  Repositories repos, {
  required String from,
  required String to,
  required String table,
  String? afterDate,
  String? afterId,
  int limit = 200,
}) {
  final repo = table == repos.prosthetics.tableName ? repos.prosthetics : repos.records;
  final db = repo.db;
  final w = _rangeWhere(db, from, to);
  final keyset = (afterDate != null && afterId != null)
      ? ' AND ((date > ?) OR (date = ? AND id > ?))'
      : '';
  final params = <Object?>[
    ...w.params,
    if (afterDate != null && afterId != null) ...[afterDate, afterDate, afterId],
    limit,
  ];
  final rows = db.query(
    'SELECT * FROM ${repo.tableName} WHERE ${w.sql}$keyset '
    'ORDER BY date ASC, id ASC LIMIT ?',
    params,
  );
  return [for (final r in rows) parseRowDataInPlace(r)];
}

/// م479 — هل يُبنى PDF تفصيليٌّ أم «ملخّصٌ شهريٌّ»؟
///
/// الحدُّ المطبَّقُ هو [kStatementPdfHardCap] المقيسُ لا [kStatementPdfCap]
/// النظريُّ: `simpleTablePdf` يرمي استثناءً فوق ~753 صفاً (حدُّ الحزمةِ
/// عشرون صفحةً)، فالتفصيليُّ فوقَه **مستحيلٌ** لا «ناقصٌ». فوقه ⇒ ملخّصٌ
/// شهريٌّ دائماً، ولا يُطبع أوَّلُ N صفٍّ أبداً (اختبار 8).
bool statementPdfShouldSummarize(int count) => count > kStatementPdfHardCap;

/// م479 — أشهرُ المدى المغلق `[from..to]` بصيغة `YYYY-MM` تصاعداً.
///
/// حدٌّ أمنيٌّ 120 شهراً (10 سنوات) كما في واجهةِ «فوق السقف»: لا يعلّق
/// العرضُ على مدىً شاذّ.
List<String> statementMonthsInRange(String from, String to) {
  if (from.length < 7 || to.length < 7) return const [];
  final months = <String>[];
  var y = int.tryParse(from.substring(0, 4)) ?? 0;
  var m = int.tryParse(from.substring(5, 7)) ?? 0;
  final endY = int.tryParse(to.substring(0, 4)) ?? y;
  final endM = int.tryParse(to.substring(5, 7)) ?? m;
  if (y == 0 || m < 1) return const [];
  while (y < endY || (y == endY && m <= endM)) {
    months.add('${y.toString().padLeft(4, '0')}-${m.toString().padLeft(2, '0')}');
    if (++m > 12) {
      m = 1;
      y++;
    }
    if (months.length > 120) break;
  }
  return months;
}

/// م479 — التجميعُ الشهريُّ للكشفِ بجمعِ [statementTotalsSql] على حدودِ
/// الشهر — نفسُ ما تعرضه واجهةُ «فوق السقف» حرفياً.
///
/// 🔴 لا يُشتقُّ أيُّ رقمٍ من صفوفٍ محمَّلةٍ (يُسقطه الاختبارُ 7)، ومجموعُ
/// الإجمالياتِ الشهرية = الإجماليِّ الكامل بالقرش (نفسُ استعلامِ المجاميع).
List<({String ym, int grandC})> statementMonthlyTotals(
  Repositories repos, {
  required String from,
  required String to,
  Set<String>? clinics,
  Set<String>? categories,
  String nameQuery = '',
}) {
  // حدودُ الشهر مُقيَّدةٌ بحدَّي المدى حتى لا يُحتسب شهرٌ جزئيٌّ كاملاً
  // (`-01`/`-31` وحدهما يجمعان صفوفاً خارجَ المدى فيُخالفان الإجمالي).
  String later(String a, String b) => a.compareTo(b) >= 0 ? a : b;
  String earlier(String a, String b) => a.compareTo(b) <= 0 ? a : b;
  return [
    for (final ym in statementMonthsInRange(from, to))
      (
        ym: ym,
        grandC: statementTotalsSql(
          repos,
          from: later('$ym-01', from),
          to: earlier('$ym-31', to),
          clinics: clinics,
          categories: categories,
          nameQuery: nameQuery,
        ).grandC,
      ),
  ];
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
  if (!ref.watch(scopedMonthReadsProvider)) {
    return ref.watch(moneyTablesProvider);
  }
  ref.watch(patientsRevProvider);
  ref.watch(financeRevProvider);
  ref.watch(apptRevProvider);
  return statementTables(ref.watch(reposProvider),
      from: r.from, to: r.to, scopedDebts: ref.watch(scopedDebtReadsProvider));
});
