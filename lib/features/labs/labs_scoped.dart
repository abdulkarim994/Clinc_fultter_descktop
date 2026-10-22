/// المرحلة 8 — **المختبرات بفترةٍ مقصورة** بدل تاريخ المختبرات كلّه.
///
/// ## العلّة (مقيسةٌ في م470 وموثّقةٌ في `labsDeskTables`)
///
/// شاشةُ المختبرات المكتبية كانت تُحضر **تاريخَ كلِّ مختبرٍ** (مسحُ SQL
/// بلا فهرسٍ على `labName` ثم ديونُ كلِّ تركيبةٍ ودفعاتُها) فقط لتعرض شهراً
/// واحداً + عدّادَي «نشطة/مستحق». هذا الملفُّ يفصل الأمرين:
///
///   • **الفترة** (شهرٌ أو سنةٌ): تركيباتُ المختبرات المُعرَّفة ذاتُ التاريخ
///     في المدى `[from, toExcl)` + ديونُها + دفعاتُ تلك الديون (فهرسا
///     `idx_pros_date` و`idx_pros_jlabname`/`idx_debts_jpros`/
///     `idx_records_debtid`).
///   • **المستحقُّ المفتوح** (أيَّ فترة): استعلامٌ محدودٌ منفصل — حجمُه
///     بعددِ **المفتوح** لا بعمر التاريخ.
///
/// ## القاعدة: «SQL يُضيّق، وDart يحكم» (م291)
///
/// حالةُ التحصيل تُحسب في [labCases] **بلا أيِّ تعديل** (لا حكمَ مالياً
/// هنا). والمجموعةُ المُحضَرةُ لكلِّ حالةٍ **أعمُّ مضمونة**: تركيبتُها
/// ودَينُها الأوّلُ بترتيب الجدول وكلُّ دفعاتِ ذلك الدَّين — فكلُّ حالةٍ
/// تُحسب بالمدخلاتِ نفسِها التي كانت تُحسب بها على التاريخ الكامل.
///
/// ### إغلاقُ مجموعة «المستحق المفتوح» (برهانٌ لا احتمال)
/// حالةٌ «دين» في [labCases] تستلزم: (`isDebt` صادق **أو** يوجد دَين) **و**
/// ليس (دَينٌ `status == 'paid'` أو …). فإن وُجد دَينٌ فحالتُه غيرُ
/// `paid` ⇒ هو في [openDebtsSuperset] (عمودُ `status` مصدرُ حقيقته).
/// وإن لم يوجد دَينٌ فـ`isDebt` صادقٌ ⇒ يُغطّيه استعلامُ «مُعلَّمٌ بلا دَين».
/// وتكرارُ `prostheticId` (دَينان لتركيبة): نجلب **كلَّ** ديونها بترتيب
/// الجدول فيبقى «أوّلُ مطابقٍ يفوز» كما كان.
library;

import 'dart:convert' show jsonDecode;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart' show StateProvider;

import '../../app/providers.dart';
import '../../core/utils/js_compat.dart' show jsOr;
import '../../data/db/local_db.dart' show parseRowDataInPlace;
import '../../data/repositories/base_repository.dart' show BaseRepository;
import '../../data/repositories/repositories.dart' show Repositories;
import '../appointments/appointments_tab.dart' show apptRevProvider;
import '../finance/finance_screen.dart' show financeRevProvider;
import '../finance/money_tables.dart'
    show
        MoneyRange,
        MoneyTables,
        monthRange,
        moneyTablesProvider,
        scopedDebtReadsProvider,
        scopedMonthReadsProvider,
        yearsRange;
import '../finance/scoped_money_reads.dart' show labsDeskTablesProvider;
import '../patients/patients_tab.dart' show patientsRevProvider;
import 'labs_logic.dart';

// ═══════════════════════════════════════════════════════════════════════════
//  حالةُ الفلاتر المشتركة بين الهاتف والمكتب
// ═══════════════════════════════════════════════════════════════════════════

/// سنةٌ مختارةٌ (`YYYY`) تُحلّ محلَّ الشهر؛ `null` = اتبع الشهرَ المختار.
final labsPeriodYearProvider = StateProvider<String?>((ref) => null);

/// فلترُ العيادة؛ `null` = كلُّ العيادات.
final labsClinicFilterProvider = StateProvider<String?>((ref) => null);

/// الفترةُ الفعلية: سنةٌ صحيحةٌ إن اختيرت وإلا [month].
String labsEffectivePeriod(String month, String? yearOverride) =>
    (yearOverride != null && yearOverride.length == 4) ? yearOverride : month;

/// مدى الفترة (`YYYY` ⇒ سنة، غيرُ ذلك ⇒ شهر). مدىً فاسدٌ ⇒ فارغٌ آمن.
MoneyRange labsRangeOf(String period) =>
    period.length == 4 ? yearsRange([period]) : monthRange(period);

bool _validRange(MoneyRange r) =>
    r.from.isNotEmpty && r.toExcl.isNotEmpty && r.from.compareTo(r.toExcl) < 0;

bool _inPeriod(Map<String, Object?> row, String period) =>
    '${row['date'] ?? ''}'.startsWith(period);

String _clinicOf(Map<String, Object?> p) =>
    '${jsOr(p['clinic'], jsOr(p['clinic_id'], ''))}';

/// تركيباتُ [rows] التي عيادتُها [clinic] — `null` ⇒ [rows] نفسُها (بلا نسخ).
List<Map<String, Object?>> labsFilterByClinic(
        List<Map<String, Object?>> rows, String? clinic) =>
    clinic == null
        ? rows
        : [
            for (final p in rows)
              if (_clinicOf(p) == clinic) p,
          ];

/// عياداتٌ مميّزةٌ تظهر في [rows] (لقائمة الفلتر)، مرتّبةً.
List<String> labsClinicsOfRows(Iterable<Map<String, Object?>> rows) {
  final s = <String>{
    for (final p in rows)
      if (_clinicOf(p).trim().isNotEmpty) _clinicOf(p),
  };
  return s.toList()..sort();
}

// ═══════════════════════════════════════════════════════════════════════════
//  القراءةُ المقصورة
// ═══════════════════════════════════════════════════════════════════════════

const String _labExpr = "json_extract(data, '\$.labName')";
const String _prosLinkExpr = "json_extract(data, '\$.prostheticId')";

/// معرّفاتُ صفوفِ [repo] التي [expr] فيها يساوي إحدى [values] (تجزئةٌ ≤500).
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

/// ديونُ [pros] ثم دفعاتُ تلك الديون — **بترتيب الجدول** (أوّلُ مطابقٍ يفوز).
({List<Map<String, Object?>> debts, List<Map<String, Object?>> records})
    _linked(Repositories repos, List<Map<String, Object?>> pros) {
  final debts = repos.debts
      .getByIdsInTableOrder(_idsWhereIn(repos.debts, _prosLinkExpr,
          [for (final p in pros) '${p['id']}']))
      .cast<Map<String, Object?>>();
  final records = repos.records
      .getByIdsInTableOrder(_idsWhereIn(
          repos.records, 'debtId', [for (final d in debts) '${d['id']}']))
      .cast<Map<String, Object?>>();
  return (debts: debts, records: records);
}

/// تركيباتُ المختبرات [labs] التي تاريخُها في [r] — بترتيب الجدول.
List<Map<String, Object?>> labsPeriodProsthetics(
    Repositories repos, List<String> labs, MoneyRange r) {
  final labSet = labs.toSet();
  if (labSet.isEmpty || !_validRange(r)) return const [];
  // مختبراتُ الإعدادات عددُها بالعشرات؛ فوق حدِّ متغيّرات SQLite نسقط إلى
  // مدى التاريخ وحدَه ونُرشِّح في دارت (نفسُ النتيجة).
  if (labSet.length > 900) {
    return [
      for (final p in repos.prosthetics.getForRange(r.from, r.toExcl))
        if (labSet.contains(p['labName'])) p,
    ];
  }
  final db = repos.db;
  final oc = db.ownerClause();
  final marks = List.filled(labSet.length, '?').join(',');
  final rows = db.query(
    'SELECT * FROM prosthetics WHERE _deleted = 0 AND date >= ? AND date < ? '
    'AND $_labExpr IN ($marks)${oc.sql} ORDER BY rowid',
    [r.from, r.toExcl, ...labSet, ...oc.params],
  );
  return [for (final row in rows) parseRowDataInPlace(row)];
}

/// جداولُ **الفترة**: تركيبات المختبرات في [r] + ديونُها + دفعاتُها.
MoneyTables labsPeriodTables(
    Repositories repos, List<String> labs, MoneyRange r) {
  final pros = labsPeriodProsthetics(repos, labs, r);
  final l = _linked(repos, pros);
  return (records: l.records, prosthetics: pros, debts: l.debts);
}

/// جداولُ **المستحقّ المفتوح** (أيَّ فترة): مرشّحاتُ الحالات غير المحصَّلة.
///
/// ⚠️ مجموعةٌ أعمُّ — [labsDeskViews] تُبقي منها `financialStatus == 'دين'`
/// بمنطقِ [labCases] نفسِه.
MoneyTables labsOpenDueTables(Repositories repos, List<String> labs) {
  final labSet = labs.toSet();
  if (labSet.isEmpty) return (records: const [], prosthetics: const [], debts: const []);
  final candidate = <String>{};
  // (١) تركيباتُ ديونٍ غيرِ مسدَّدةٍ (فهرس status).
  // ⚡ عمودُ الوصلة وحدَه (بلا تحليل كتلة 8 آلاف دَين) — فرعُ `openDebtsSuperset`
  // الثلاثةُ نفسُها حرفياً.
  {
    final oc = repos.db.ownerClause();
    final branches = [
      for (final w in const [
        "status < 'paid'",
        "status > 'paid'",
        'status IS NULL',
      ])
        "SELECT $_prosLinkExpr AS pid FROM debts INDEXED BY idx_debts_status "
            'WHERE _deleted = 0 AND $w${oc.sql}',
    ];
    for (final r in repos.db.query(branches.join(' UNION ALL '),
        [for (var i = 0; i < branches.length; i++) ...oc.params])) {
      final id = r['pid'];
      if (id != null && '$id'.isNotEmpty) candidate.add('$id');
    }
  }
  // (٢) مُعلَّمةٌ `isDebt` ولا دَينَ لها (حالةُ «دين» بلا صفِّ دَين).
  //
  // ⚡ كان `NOT EXISTS (SELECT … FROM debts WHERE json_extract(d.data,…) =
  // prosthetics.id)` **مترابطاً** فيمسح SQLite جدول الديون كلَّه لكلِّ تركيبة
  // (51 ث عند 100 ألف صف: EXPLAIN = `SCAN d`). الآن: المُعلَّمات بفهرس
  // `idx_pros_jlabname` ثم «أيُّها له دَين» ببحثٍ مفهرسٍ دفعياً
  // (`idx_debts_jpros`) — **المجموعةُ نفسُها** (أعمُّ مضمونة، يحكم Dart).
  if (labSet.length <= 900) {
    final db = repos.db;
    final oc = db.ownerClause();
    final marks = List.filled(labSet.length, '?').join(',');
    final flagged = <String>[
      for (final r in db.query(
        'SELECT id FROM prosthetics WHERE _deleted = 0 '
        'AND $_labExpr IN ($marks) '
        "AND json_extract(data, '\$.isDebt') IS NOT NULL${oc.sql}",
        [...labSet, ...oc.params],
      ))
        '${r['id']}',
    ];
    final withDebt = <String>{};
    const chunk = 500;
    for (var i = 0; i < flagged.length; i += chunk) {
      final slice = flagged.sublist(
          i, i + chunk > flagged.length ? flagged.length : i + chunk);
      final m = List.filled(slice.length, '?').join(',');
      for (final r in db.query(
        'SELECT $_prosLinkExpr AS pid FROM debts '
        'WHERE _deleted = 0 AND $_prosLinkExpr IN ($m)${oc.sql}',
        [...slice, ...oc.params],
      )) {
        withDebt.add('${r['pid']}');
      }
    }
    for (final id in flagged) {
      if (!withDebt.contains(id)) candidate.add(id);
    }
  }
  // حدُّ المختبرات يبقى صارماً كـ`labCases` (`p['labName'] == lab`).
  final pros = [
    for (final p in repos.prosthetics.getByIdsInTableOrder(candidate))
      if (labSet.contains(p['labName'])) p,
  ];
  final l = _linked(repos, pros);
  return (records: l.records, prosthetics: pros, debts: l.debts);
}

/// ما تحتاجه شاشةُ المختبرات: جداولُ الفترة + جداولُ المستحق المفتوح.
class LabsDeskData {
  const LabsDeskData({required this.period, required this.open});
  final MoneyTables period;
  final MoneyTables open;
}

LabsDeskData labsDeskDataScoped(
        Repositories repos, List<String> labs, String period) =>
    LabsDeskData(
      period: labsPeriodTables(repos, labs, labsRangeOf(period)),
      open: labsOpenDueTables(repos, labs),
    );

/// نفسُ البيانات من الجداول **الكاملة** — مخرجُ الطوارئ (مفاتيحُ التقصير
/// مطفأةٌ) ومرجعُ التكافؤ في الاختبارات (هو المنطقُ القديم حرفياً).
LabsDeskData labsDeskDataFromFull(
    MoneyTables full, List<String> labs, String period) {
  final labSet = labs.toSet();
  return LabsDeskData(
    period: (
      records: full.records,
      debts: full.debts,
      prosthetics: [
        for (final p in full.prosthetics)
          if (labSet.contains(p['labName']) && _inPeriod(p, period)) p,
      ],
    ),
    open: full,
  );
}

// ═══════════════════════════════════════════════════════════════════════════
//  العرضُ (محسوبٌ بـ[labCases] بلا تعديل)
// ═══════════════════════════════════════════════════════════════════════════

class LabDeskView {
  const LabDeskView({
    required this.cases,
    required this.openCases,
    required this.monthValue,
  });

  /// حالاتُ الفترة (بعد فلتر العيادة).
  final List<LabCase> cases;

  /// **كلُّ** الحالات غيرِ المحصَّلة في أيِّ فترة (بعد فلتر العيادة).
  final List<LabCase> openCases;

  /// قيمةُ المختبر في الفترة (`labMonthValue`).
  final num monthValue;

  /// المفتوحُ **خارجَ** الفترة المعروضة (يظهر دائماً تحت الجدول).
  List<LabCase> openOutsidePeriod(String period) => [
        for (final c in openCases)
          if (!_inPeriod(c.row, period)) c,
      ];
}

Map<String, LabDeskView> labsDeskViews(
  List<String> labs,
  LabsDeskData data, {
  required String period,
  String? clinic,
  String sortOrder = 'newest',
}) {
  final pPros = labsFilterByClinic(data.period.prosthetics, clinic);
  final oPros = labsFilterByClinic(data.open.prosthetics, clinic);
  final out = <String, LabDeskView>{};
  for (final lab in labs) {
    if (out.containsKey(lab)) continue;
    final cases = [
      for (final c in labCases(lab,
          prosthetics: pPros,
          debts: data.period.debts,
          records: data.period.records,
          sortOrder: sortOrder))
        if (_inPeriod(c.row, period)) c,
    ];
    final open = [
      for (final c in labCases(lab,
          prosthetics: oPros,
          debts: data.open.debts,
          records: data.open.records,
          sortOrder: sortOrder))
        if (c.financialStatus == 'دين') c,
    ];
    out[lab] = LabDeskView(
      cases: cases,
      openCases: open,
      monthValue: labMonthValue(lab, prosthetics: pPros, month: period),
    );
  }
  return out;
}

// ═══════════════════════════════════════════════════════════════════════════
//  المزوّدات
// ═══════════════════════════════════════════════════════════════════════════

/// مفتاحُ عائلة المكتب: نصُّ JSON للمختبرات (القائمةُ لا تتساوى بنيوياً) +
/// الفترة. سجلٌّ بنيويُّ المساواة ⇒ لا قراءةَ جديدةَ بلا تغيّرِ المفتاح.
typedef LabsDeskKey = ({String labsJson, String period});

/// بياناتُ شاشة المختبرات المكتبية — **مذكَّرةٌ لكلِّ نبضةِ بيانات**.
///
/// مخرجُ الطوارئ: أيُّ مفتاحِ تقصيرٍ مطفأٍ ⇒ المصدرُ الكاملُ القديمُ
/// ([labsDeskTablesProvider]) مرشَّحاً في دارت — النتيجةُ نفسُها.
final labsDeskDataProvider =
    Provider.autoDispose.family<LabsDeskData, LabsDeskKey>((ref, k) {
  final labs = [for (final l in jsonDecode(k.labsJson) as List) '$l'];
  if (!ref.watch(scopedMonthReadsProvider) ||
      !ref.watch(scopedDebtReadsProvider)) {
    return labsDeskDataFromFull(
        ref.watch(labsDeskTablesProvider(k.labsJson)), labs, k.period);
  }
  ref.watch(patientsRevProvider);
  ref.watch(financeRevProvider);
  ref.watch(apptRevProvider);
  return labsDeskDataScoped(ref.watch(reposProvider), labs, k.period);
});

/// تركيباتُ فترةٍ للهاتف (بطاقاتُ المختبرات وجدولُ المختبر) — تركيباتٌ فقط،
/// فلا ديونَ ولا سجلاتٍ تُقرأ لشاشةٍ لا تعرض حالةَ التحصيل.
///
/// مخرجُ الطوارئ كـ`monthMoneyTablesProvider`: المفتاحُ مطفأٌ ⇒ الجدولُ
/// الكاملُ (و`labMonthRows` ترشّح بالفترة على أيِّ حال).
final labsPeriodProsProvider = Provider.autoDispose
    .family<List<Map<String, Object?>>, String>((ref, period) {
  if (!ref.watch(scopedMonthReadsProvider)) {
    return ref.watch(moneyTablesProvider).prosthetics;
  }
  ref.watch(patientsRevProvider);
  ref.watch(financeRevProvider);
  ref.watch(apptRevProvider);
  final r = labsRangeOf(period);
  return ref
      .watch(reposProvider)
      .prosthetics
      .getForRange(r.from, r.toExcl)
      .cast<Map<String, Object?>>();
});

/// سنواتٌ فيها تركيبات (+ السنةُ الحالية دائماً) لقائمة الفترة، تنازلياً.
final labsYearsProvider = Provider.autoDispose<List<String>>((ref) {
  ref.watch(patientsRevProvider);
  ref.watch(financeRevProvider);
  final ys = <String>{
    ...ref.watch(reposProvider).prosthetics.distinctYears(),
    '${DateTime.now().year}',
  };
  return ys.toList()..sort((a, b) => b.compareTo(a));
});
