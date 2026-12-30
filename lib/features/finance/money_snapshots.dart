/// S4 — **لقطاتُ المال الشهرية** (محليةٌ · لا تُزامَن · بالقروش الصحيحة).
///
/// ## القاعدةُ الحاكمة
///
/// **المنطقُ الماليُّ لا يتغيّر.** هذا الملفُ لا يحسب رقماً بنفسه: يُنادي نفسَ
/// الدوالّ التي تنادیها الشاشات ([getMonthlyReport] · [treasuryTotals] ·
/// [analysesTotals] · [monthlyClinicRows] · [monthData] · [yearTotals] ·
/// [analysesRevenue]) على صفوفِ الشهر المحلية، ثم يحفظ ما يُنتجه بالقروش.
/// فالتكافؤُ بالبناء، والاختباراتُ تُثبته حقلاً بحقل ضدّ `moneyFingerprint`.
///
/// ## ما يُخزَّن وما لا يُخزَّن أبداً
///
/// يُخزَّن (مفتاحُ `*` = كلُّ العيادات، ومفتاحُ `c:<اسم>` لكلِّ عيادةٍ):
///   `report/*` (15) · `treasury/{cash,xfer,prosDoc,prosPaid,grand}` ·
///   `analyses/{total,cash,transfer}` · `archive/{cash,xfer,prosDoc,prosTotal,
///   total,inMem}` · `clinic` (revenue,doctor,clinicShare,lab لكلِّ عيادة) ·
///   إضافاتٌ يحتاجها التقريرُ السنويُّ: `yt/*` (= `yearTotals` ببادئة الشهر) ·
///   `yr/analyses` (= `analysesRevenue`: يومُ الدخل `incomeDate`) ·
///   `exp/total` (مصروفات الشهر).
///
/// **لا يُخزَّن أبداً: `treasury/debtRem`** (مجموعُ متبقّي الديون المفتوحة
/// المؤرَّخة في الشهر). يتغيّر مع كلِّ دفعةٍ لاحقة ⇒ يُحسب **حيّاً** من الديون
/// ([liveDebtRemainingCents]). وكذلك صفوفُ العيادات المحذوفة المجمَّدة (م170)
/// تُضاف عند القراءة من الإعدادات الحية.
///
/// ## النافذة والخدمة
///
/// الأشهرُ الأقدمُ من [windowMonths] فقط تُخزَّن/تُخدَم من اللقطة؛ الحديثةُ
/// حيّةٌ دائماً. لقطةٌ قديمةٌ (إبطالٌ بمحفّز) وصفوفُها محلية ⇒ حسابٌ حيّ؛
/// وصفوفُها غيرُ محلية ⇒ [MoneySource.needsFetch] (لا رقمَ جزئيٌّ يُعرض
/// مكتملاً أبداً — المنادي يردّه إلى مسار الجلب والتغطية القائم).
///
/// ## تعريفُ «السنة = مجموع ١٢ شهراً» (مثبَّتٌ بالاختبار)
///
///   • `yearReport` / `yearlyClinicRows`: **مجموعُ ١٢ شهراً بالقروش** — وهذا
///     تعريفُهما أصلاً (profits_logic) ⇒ تطابقٌ تامٌّ.
///   • `yearTotals` (مفاتيح `year/*` في البصمة): حسابٌ مستقلٌّ على بادئة السنة
///     بجمعٍ عشريٍّ (`month_stats._sum` يطوي `double`) ⇒ قد يختلف عن مجموع
///     الأشهر **بقرشٍ واحد** عند تراكم الفاصلة. نُثبِّت التعريفَ الجديد
///     (Σ الأشهر بالقروش) ونُبلغ عن أيِّ فرقٍ مقابل `yearTotals` الكلاسيكي في
///     الاختبار — بلا إخفاء.
library;

import 'dart:convert';
import 'dart:math' show Random;

import 'package:flutter/foundation.dart' show kReleaseMode;

import '../../core/error_log.dart' show recordError;
import '../../core/money.dart' show toCents, fromCents;
import '../../core/utils/js_compat.dart';
import '../../data/db/local_db.dart' show LocalDb, parseRowDataInPlace;
import '../../data/db/schema_sql.dart'
    show kMoneySnapshotCalcVersion, moneySnapshotTriggerNames;
import '../../data/rates/rate_snapshot.dart' show resolveDoctorPct;
import '../../data/sync/local_window.dart'
    show MonthSnapshotPort, kWindowEntities, windowFetchedKeys;
import '../../data/sync/transport.dart'
    show ServerSnapshotRow;
import '../../data/sync/space_maintenance.dart' show evictedIndex;
import '../../data/repositories/repositories.dart' show Repositories;
import '../archive/month_stats.dart' show MonthData, monthData;
import 'profits_logic.dart';
import 'treasury_logic.dart'
    show TreasurySlice, analysesTotals, treasuryTotals;

export '../../data/db/schema_sql.dart' show kMoneySnapshotCalcVersion;

/// مفتاحُ كلِّ العيادات.
const String kAllClinicsKey = '*';

/// مفتاح لقطةِ عيادةٍ (اسمُها كما تعرضه الشاشة — نفسُ تجميع monthlyClinicRows).
String clinicSnapshotKey(String name) => 'c:$name';

/// الغائبُ ⇒ مُشغَّل (الافتراضُ). `false` الصريحةُ ⇒ مفتاحُ الإطفاء
/// (حسابٌ كاملٌ دائماً). أيُّ نوعٍ آخرَ ⇒ **مُطفأ** (لا نثق بما لا نفهم) —
/// نفسُ ميثاقِ `scopedMonthReadsEnabled`.
/// المصدر: `app.config.moneySnapshots`.
bool moneySnapshotsEnabled(Map<String, Object?> config) {
  final v = config['moneySnapshots'];
  if (v == null) return true;
  if (v is bool) return v;
  return false;
}

/// مصدرُ رقمِ شهرٍ مخدوم.
enum MoneySource { snapshot, live, needsFetch }

/// صفُّ عيادةٍ بالقروش.
class ClinicCents {
  const ClinicCents(
      this.name, this.revenue, this.doctor, this.clinicShare, this.lab);
  final String name;
  final int revenue, doctor, clinicShare, lab;

  @override
  bool operator ==(Object other) =>
      other is ClinicCents &&
      other.name == name &&
      other.revenue == revenue &&
      other.doctor == doctor &&
      other.clinicShare == clinicShare &&
      other.lab == lab;
  @override
  int get hashCode => Object.hash(name, revenue, doctor, clinicShare, lab);
  @override
  String toString() => '$name($revenue,$doctor,$clinicShare,$lab)';
}

/// أرقامُ شهرٍ كاملةٌ بالقروش (بلا debtRem).
class MonthMoney {
  const MonthMoney(this.main, this.clinics);
  final Map<String, int> main;
  final List<ClinicCents> clinics;

  /// فرقٌ نصيٌّ حقلاً بحقل (فارغٌ = تساوٍ تامّ).
  Map<String, String> diff(MonthMoney o) {
    final out = <String, String>{};
    for (final k in {...main.keys, ...o.main.keys}) {
      if (main[k] != o.main[k]) out[k] = '${main[k]} ⇒ ${o.main[k]}';
    }
    if (clinics.length != o.clinics.length) {
      out['clinics.length'] = '${clinics.length} ⇒ ${o.clinics.length}';
    }
    for (var i = 0; i < clinics.length && i < o.clinics.length; i++) {
      if (clinics[i] != o.clinics[i]) {
        out['clinics[$i]'] = '${clinics[i]} ⇒ ${o.clinics[i]}';
      }
    }
    return out;
  }
}

/// Complete v3 wire contract, shared by parity, storage and cached reads.
const _mainSnapshotFields = {
  'report/recCount',
  'report/recCash',
  'report/recXfer',
  'report/recTotal',
  'report/recDoctor',
  'report/recClinic',
  'report/prosCount',
  'report/prosRevenue',
  'report/prosLabCost',
  'report/prosProfit',
  'report/prosDoctor',
  'report/prosClinic',
  'report/doctorTotal',
  'report/clinicTotal',
  'report/grandTotal',
  'treasury/cash',
  'treasury/xfer',
  'treasury/prosDoc',
  'treasury/prosPaid',
  'treasury/grand',
  'analyses/total',
  'analyses/cash',
  'analyses/transfer',
  'archive/cash',
  'archive/xfer',
  'archive/prosDoc',
  'archive/prosTotal',
  'archive/total',
  'archive/inMem',
  'yt/cash',
  'yt/xfer',
  'yt/prosDoc',
  'yt/prosCash',
  'yt/prosXfer',
  'yr/analyses',
  'exp/total',
};
const _clinicSnapshotFields = {
  'revenue',
  'doctor',
  'clinicShare',
  'lab',
  'ord',
};

typedef ParsedMoneySnapshot = ({
  MonthMoney money,
  bool usesFallback,
  num doctorPct,
});

ParsedMoneySnapshot? parseMoneySnapshotRows(
  List<ServerSnapshotRow> rows,
  String month, {
  num? doctorPct,
}) {
  if (rows.isEmpty) return null;
  final first = rows.first;
  final pct = first.doctorPct;
  if (pct == null ||
      !pct.isFinite ||
      (first.usesFallback && doctorPct != null && pct != doctorPct)) {
    return null;
  }
  Map<String, int>? main;
  final keys = <String>{};
  final clinics = <int, ClinicCents>{};
  for (final r in rows) {
    if (r.month != month ||
        r.calcVersion != kMoneySnapshotCalcVersion ||
        r.usesFallback != first.usesFallback ||
        r.doctorPct != pct ||
        !keys.add(r.clinicKey)) {
      return null;
    }
    final isMain = r.clinicKey == kAllClinicsKey;
    if (!isMain && !r.clinicKey.startsWith('c:')) return null;
    final required = isMain ? _mainSnapshotFields : _clinicSnapshotFields;
    if (r.fields.length != required.length ||
        !r.fields.keys.toSet().containsAll(required)) {
      return null;
    }
    final fields = <String, int>{};
    for (final e in r.fields.entries) {
      final v = e.value;
      if (v is! num || !v.isFinite || v != v.toInt()) return null;
      fields[e.key] = v.toInt();
    }
    if (isMain) {
      main = fields;
    } else {
      final ord = fields['ord']!;
      if (ord < 0 || clinics.containsKey(ord)) return null;
      clinics[ord] = ClinicCents(
        r.clinicKey.substring(2),
        fields['revenue']!,
        fields['doctor']!,
        fields['clinicShare']!,
        fields['lab']!,
      );
    }
  }
  if (main == null ||
      !List.generate(clinics.length, (i) => i).every(clinics.containsKey)) {
    return null;
  }
  return (
    money: MonthMoney(main, [
      for (var i = 0; i < clinics.length; i++) clinics[i]!,
    ]),
    usesFallback: first.usesFallback,
    doctorPct: pct,
  );
}

class MonthServe {
  const MonthServe(this.month, this.source, this.money);
  final String month;
  final MoneySource source;

  /// null ⇔ [MoneySource.needsFetch].
  final MonthMoney? money;
  bool get needsFetch => source == MoneySource.needsFetch;
}

/// مجاميعُ `yearTotals` الكلاسيكية كمجموع أشهرٍ بالقروش.
class YearTotalsCents {
  const YearTotalsCents(
      this.cash, this.xfer, this.prosDoc, this.prosCash, this.prosXfer);
  final int cash, xfer, prosDoc, prosCash, prosXfer;
}

class YearServe {
  const YearServe._(
    this.year,
    this.months,
    this.report,
    this.clinicRows,
    this.totals,
    this.debugSources,
    this.availableReport,
  );
  final String year;
  final List<MonthServe> months;

  /// null ⇔ [needsFetch].
  final YearReport? report;

  /// Only covered months contribute; pending months stay visibly incomplete.
  /// Reuses already served months without another raw year scan.
  final YearReport availableReport;
  final List<ClinicProfitRow> clinicRows;
  final YearTotalsCents? totals;
  final Map<String, MoneySource> debugSources;

  List<String> get needsFetchMonths =>
      [for (final m in months) if (m.needsFetch) m.month];
  bool get needsFetch => report == null;
}

// ═══════════════════════════════════════════════════════════════════════════
//  الحسابُ النقيُّ لشهرٍ — نفسُ دوالّ الشاشات حرفياً
// ═══════════════════════════════════════════════════════════════════════════

int _c(num v) => toCents(v);

/// أرقامُ شهرٍ من صفوفه. [records] تحوي صفوفَ الشهر (بـ`date`) وقد تحوي
/// صفوفَ تحاليل `incomeDate` فيه؛ [debts] تكفي المرجعيةُ منها (isProsDebtPay).
MonthMoney computeMonthMoney({
  required String month,
  required List<JMap> records,
  required List<JMap> prosthetics,
  required List<JMap> debts,
  required num doctorPct,
  required int expensesCents,
}) {
  final f = <String, int>{};
  final rep = getMonthlyReport(records, prosthetics, debts, month, doctorPct);
  f['report/recCount'] = rep.recCount;
  f['report/recCash'] = _c(rep.recCash);
  f['report/recXfer'] = _c(rep.recXfer);
  f['report/recTotal'] = _c(rep.recTotal);
  f['report/recDoctor'] = _c(rep.recDoctor);
  f['report/recClinic'] = _c(rep.recClinic);
  f['report/prosCount'] = rep.prosCount;
  f['report/prosRevenue'] = _c(rep.prosRevenue);
  f['report/prosLabCost'] = _c(rep.prosLabCost);
  f['report/prosProfit'] = _c(rep.prosProfit);
  f['report/prosDoctor'] = _c(rep.prosDoctor);
  f['report/prosClinic'] = _c(rep.prosClinic);
  f['report/doctorTotal'] = _c(rep.doctorTotal);
  f['report/clinicTotal'] = _c(rep.clinicTotal);
  f['report/grandTotal'] = _c(rep.grandTotal);

  final slice = TreasurySlice(month,
      records: records, prosthetics: prosthetics, debts: debts);
  final tt = treasuryTotals(slice);
  f['treasury/cash'] = _c(tt.cash);
  f['treasury/xfer'] = _c(tt.xfer);
  f['treasury/prosDoc'] = _c(tt.prosDoc);
  f['treasury/prosPaid'] = _c(tt.prosPaid);
  f['treasury/grand'] = _c(tt.grand);
  // ⛔ treasury/debtRem: عمداً لا يُخزَّن — حيٌّ دائماً.

  final an = analysesTotals(slice);
  f['analyses/total'] = _c(an.total);
  f['analyses/cash'] = _c(an.cash);
  f['analyses/transfer'] = _c(an.transfer);

  final md =
      monthData(month, records: records, prosthetics: prosthetics, debts: debts);
  f['archive/cash'] = _c(md.cash);
  f['archive/xfer'] = _c(md.xfer);
  f['archive/prosDoc'] = _c(md.prosDoc);
  f['archive/prosTotal'] = _c(md.prosTotal);
  f['archive/total'] = _c(md.total);
  f['archive/inMem'] = md.inMem ? 1 : 0;

  // yearTotals ببادئة الشهر (مجموعُ ١٢ منها = تعريفُ «السنة» الجديد).
  final yt =
      yearTotals(month, records: records, prosthetics: prosthetics, debts: debts);
  f['yt/cash'] = _c(yt.cash);
  f['yt/xfer'] = _c(yt.xfer);
  f['yt/prosDoc'] = _c(yt.prosDoc);
  f['yt/prosCash'] = _c(yt.prosCash);
  f['yt/prosXfer'] = _c(yt.prosXfer);

  f['yr/analyses'] = _c(analysesRevenue(records, period: month));
  f['exp/total'] = expensesCents;

  final rows = monthlyClinicRows(month,
      records: records,
      prosthetics: prosthetics,
      debts: debts,
      clinics: const <String>[],
      doctorPct: doctorPct);
  return MonthMoney(f, [
    for (final r in rows)
      ClinicCents(
          r.name, _c(r.revenue), _c(r.doctor), _c(r.clinicShare), _c(r.lab)),
  ]);
}

/// هل في الصفّ لقطةُ نسبةٍ مجمَّدة (لا يعتمد على النسبة الحيّة)؟
bool _hasFrozenPct(JMap r) {
  final s = r['_rateSnapshot'];
  if (s is! Map) return false;
  return jsNumber(s['doctorPct']).isFinite;
}

// ═══════════════════════════════════════════════════════════════════════════
//  الخدمة
// ═══════════════════════════════════════════════════════════════════════════

class MoneySnapshotService {
  MoneySnapshotService(
    this.repos, {
    this.windowMonths = 6,
    DateTime Function()? now,
    bool Function()? enabled,
    this.rowsPresent,
    double? shadowSampleRate,
    Random? rng,
    this.buildOnServe = true,
    this.onMismatch,
  })  : _now = now ?? DateTime.now,
        _enabled = enabled ?? (() => true),
        _rng = rng ?? Random(),
        shadowSampleRate = shadowSampleRate ?? (kReleaseMode ? 0.02 : 1.0);

  final Repositories repos;
  LocalDb get db => repos.db;

  /// حجمُ النافذة المحلية بالأشهر. الأقدمُ منها «قديمٌ» (لقطةٌ).
  final int windowMonths;
  final DateTime Function() _now;
  final bool Function() _enabled;

  /// هل صفوفُ [month] محليةٌ **كاملةً**؟ الافتراضُ (null) = نعم (لا إخلاءَ بعد؛
  /// مرحلةُ S5 تمرّر هنا قرارَ `moneyCoverage`).
  final bool Function(String month)? rowsPresent;

  /// نسبةُ المطابقة الظلية: 1.0 في التطوير/الاختبار، عيّنةٌ صغيرةٌ في الإصدار.
  final double shadowSampleRate;
  final Random _rng;

  /// يبني اللقطةَ الناقصةَ/القديمةَ أثناء الخدمة (مرةً لكلِّ شهرٍ قديم).
  final bool buildOnServe;

  /// خطّافُ اختبارٍ/سجلّ عند عدم التطابق.
  final void Function(String month, Map<String, String> diff)? onMismatch;

  // عدّاداتٌ للاختبار والتشخيص.
  int snapshotHits = 0, liveComputes = 0, builds = 0, shadowChecks = 0;
  int mismatches = 0, needsFetchCount = 0;

  // At most two years of live display values. Both this connection's writes
  // and writes from other SQLite connections invalidate the entire memo.
  (String, int, int)? _displayRevision;
  final Map<(String, num), MonthMoney> _displayMonths = {};

  MonthMoney _displayMonth(String month, num doctorPct) {
    // total_changes() includes rolled-back writes and does not advance on
    // ROLLBACK itself. Never retain a value read from an open transaction.
    if (!db.db.autocommit) return _computeDisplayMonth(month, doctorPct);
    final revision = (
      _owner,
      (db.queryFirst('SELECT total_changes() n')!['n'] as num).toInt(),
      (db.queryFirst('PRAGMA data_version')!.values.first as num).toInt(),
    );
    if (_displayRevision != revision) {
      _displayMonths.clear();
      _displayRevision = revision;
    }
    final key = (month, doctorPct);
    final cached = _displayMonths.remove(key);
    if (cached != null) {
      _displayMonths[key] = cached;
      return cached;
    }
    final money = _computeDisplayMonth(month, doctorPct);
    if (_displayMonths.length >= 24) {
      _displayMonths.remove(_displayMonths.keys.first);
    }
    _displayMonths[key] = money;
    return money;
  }

  MonthMoney _computeDisplayMonth(String month, num doctorPct) {
    final rows = readRows(month);
    return computeMonthMoney(
      month: month,
      records: rows.records,
      prosthetics: rows.prosthetics,
      debts: rows.debts,
      doctorPct: doctorPct,
      expensesCents: _c(repos.expenses.monthExpenseTotals(month).total),
    );
  }

  int _mutationSeq = 0;

  /// عدّادٌ رتيبٌ لكلّ كتابةٍ أو إبطالٍ للقطات (حمايةُ سباقِ الرفعِ السحابي).
  int get mutationSeq => _mutationSeq;

  /// يرفع عدّادَ التحوّل عند أيّ تغييرٍ ذي صلة.
  void noteMutation() => _mutationSeq++;

  bool get enabled => _enabled();

  String get _owner => db.getOwnerUid() ?? '';

  /// أولُ شهرٍ **داخل** النافذة. ما قبله «قديم».
  String windowStartMonth() {
    final n = _now();
    var idx = n.year * 12 + (n.month - 1) - windowMonths;
    final y = idx ~/ 12;
    final m = idx % 12 + 1;
    return '${y.toString().padLeft(4, '0')}-${m.toString().padLeft(2, '0')}';
  }

  bool isOldMonth(String month) => month.compareTo(windowStartMonth()) < 0;

  bool _present(String month) =>
      !monthIsEvicted(month) && (rowsPresent?.call(month) ?? true);

  /// هل الشهرُ في فهرس الإخلاء؟ (يُستشار دائماً؛ فشلُ القراءة ⇒ نعم = مغلقٌ.)
  bool monthIsEvicted(String month) {
    try {
      return evictedIndex(db).any((e) => e.month == month) ||
          _windowEvicted(month) ||
          _belowFloorUnfetched(month);
    } catch (_) {
      return true;
    }
  }

  /// T1 — أقدمُ من عتبة النافذة ولم يُجلب كاملاً بعد ⇒ غيرُ محلي.
  bool _belowFloorUnfetched(String month) {
    final r = db.queryFirst(
        "SELECT value FROM sync_meta WHERE key = 'sync.window.floor.v1'");
    final floor = '${r?['value'] ?? ''}';
    if (floor.isEmpty || floor == 'null' || month.compareTo(floor) >= 0) {
      return false;
    }
    final f = windowFetchedKeys(db);
    return !kWindowEntities.every((e) => f.contains('$e|$month'));
  }

  bool _windowEvicted(String month) {
    final r = db.queryFirst(
        "SELECT value FROM sync_meta WHERE key = 'window.evicted.v1'");
    final raw = '${r?['value'] ?? ''}';
    if (raw.isEmpty || raw == 'null') return false;
    return (jsonDecode(raw) as List).any((e) => '$e' == month);
  }

  bool? _triggersOk;

  /// كلُّ محفّزات الإبطال المتوقَّعة موجودة؟ (مرةً لكلِّ جلسة/خدمة، مخبّأة.)
  bool triggersComplete() {
    final c = _triggersOk;
    if (c != null) return c;
    try {
      final have = {
        for (final r in db.query(
            "SELECT name FROM sqlite_master WHERE type = 'trigger' "
            "AND name LIKE 'trg_ms_%'"))
          '${r['name']}'
      };
      return _triggersOk = moneySnapshotTriggerNames().every(have.contains);
    } catch (_) {
      return _triggersOk = false;
    }
  }

  /// هل صفوفُ [month] محليةٌ كاملةً؟ (للمنادين الخارجيين.)
  bool rowsLocal(String month) => _present(month);

  // ── القراءة من الصفوف المحلية ────────────────────────────────────────

  ({List<JMap> records, List<JMap> prosthetics, List<JMap> debts}) readRows(
      String month) {
    final records = repos.records.getForMonth(month).cast<JMap>().toList();
    final prosthetics = repos.prosthetics.getForMonth(month).cast<JMap>();

    // تحاليلُ يومُ دخلها `incomeDate` في هذا الشهر وتاريخُها في غيره: تدخل
    // `analysesRevenue` وحدَها (باقي الدوالّ تُرشِّح بـ`date`).
    final upper = _nextMonth(month);
    final oc = db.ownerClause();
    final ids = {for (final r in records) '${r['id']}'};
    final extra = db.query(
      'SELECT * FROM records WHERE _deleted = 0 '
      "AND json_extract(data, '\$.incomeDate') >= ? "
      "AND json_extract(data, '\$.incomeDate') < ?${oc.sql}",
      [month, upper, ...oc.params],
    );
    for (final raw in extra) {
      if (ids.contains('${raw['id']}')) continue;
      final r = parseRowDataInPlace(Map<String, Object?>.from(raw));
      if (jsTruthy(r['isAnalysis'])) records.add(r);
    }

    final debtIds = {
      for (final r in records)
        if (jsTruthy(r['isDebtPayment']) && r['debtId'] != null)
          '${r['debtId']}',
    };
    final debts = repos.debts.getByIds(debtIds).cast<JMap>().toList();
    return (records: records, prosthetics: prosthetics, debts: debts);
  }

  /// الحسابُ الكاملُ الحيُّ لشهرٍ من صفوفه المحلية (+ هل يعتمد على النسبة الحية).
  ({MonthMoney money, bool usesFallback, int srcRows}) computeLive(
      String month, num doctorPct) {
    final rows = readRows(month);
    final exp = _c(repos.expenses.monthExpenseTotals(month).total);
    MonthMoney at(num pct) => computeMonthMoney(
        month: month,
        records: rows.records,
        prosthetics: rows.prosthetics,
        debts: rows.debts,
        doctorPct: pct,
        expensesCents: exp);
    final money = at(doctorPct);

    // يعتمد على النسبة الحيّة؟ (١) بنيوياً: صفٌّ بلا لقطةِ نسبة. (٢) وإلا بالمسبار:
    // نفسُ الحسابِ بنسبتين متطرّفتين — اختلافُهما = اعتمادٌ (لا يُفوِّته
    // موضعٌ يقرأ doctorPct ويتجاهل اللقطة).
    var uses = false;
    for (final r in [...rows.records, ...rows.prosthetics]) {
      if (jsTruthy(r['isAnalysis'])) continue;
      if (!_hasFrozenPct(r)) {
        uses = true;
        break;
      }
    }
    if (!uses) {
      uses = at(0).diff(at(100)).isNotEmpty;
    }
    return (
      money: money,
      usesFallback: uses,
      srcRows: rows.records.length + rows.prosthetics.length,
    );
  }

  // ── التخزين ──────────────────────────────────────────────────────────

  /// يبني لقطةَ الشهر من الصفوف المحلية ويخزّنها (معاملةٌ واحدة). **لا يتحقّق
  /// من أنّ الصفوفَ كاملةٌ** — المنادي مسؤول ([rowsPresent]).
  MonthMoney buildMonth(String month, num doctorPct) {
    // ممنوعٌ البناءُ لشهرٍ مُخلى من صفوفٍ جزئية.
    if (monthIsEvicted(month)) {
      throw StateError('money-snapshot: month $month evicted — no build');
    }
    final live = computeLive(month, doctorPct);
    storeSnapshot(month, live.money,
        usesFallback: live.usesFallback, doctorPct: doctorPct);
    builds++;
    return live.money;
  }

  /// يكتب لقطةً جاهزةً (للبناء واختباراتِ العبث).
  void storeSnapshot(String month, MonthMoney money,
      {required bool usesFallback, required num doctorPct}) {
    final owner = _owner;
    final now = _now().millisecondsSinceEpoch;
    db.transaction(() {
      db.execute(
          'DELETE FROM money_snapshots WHERE owner_uid = ? AND month = ?',
          [owner, month]);
      void put(String key, Map<String, int> fields) => db.execute(
            'INSERT INTO money_snapshots(owner_uid, clinic_key, month, '
            'calc_version, fields, uses_fallback, doctor_pct, built_at, stale) '
            'VALUES (?,?,?,?,?,?,?,?,0)',
            [
              owner,
              key,
              month,
              kMoneySnapshotCalcVersion,
              jsonEncode(fields),
              usesFallback ? 1 : 0,
              doctorPct.toDouble(),
              now,
            ],
          );
      put(kAllClinicsKey, money.main);
      for (var i = 0; i < money.clinics.length; i++) {
        final c = money.clinics[i];
        put(clinicSnapshotKey(c.name), {
          'revenue': c.revenue,
          'doctor': c.doctor,
          'clinicShare': c.clinicShare,
          'lab': c.lab,
          'ord': i,
        });
      }
    });
    _mutationSeq++;
  }

  /// R2 — يقبل لقطةَ الخادم لشهرٍ **قديمٍ** ويخزّنها صالحةً (stale=0) إن كانت
  /// صالحةً بنفس قاعدة [readValid]: نسخةُ حساب، نسبةُ الطبيب عند الاعتماد
  /// عليها، حقولٌ صحيحةٌ بالقروش، وصفُّ '*' موجود. يعيد true إن خُزِّنت.
  /// لا يمسّ شهراً له لقطةٌ صالحةٌ محلياً.
  bool acceptServerRows(
    String month,
    List<ServerSnapshotRow> rows,
    num doctorPct,
  ) {
    if (rows.isEmpty || !enabled || !isOldMonth(month)) return false;
    if (!triggersComplete()) return false;
    final parsed = parseMoneySnapshotRows(rows, month, doctorPct: doctorPct);
    if (parsed == null) return false;
    if (readValid(month, doctorPct) != null) return true;
    try {
      storeSnapshot(
        month,
        parsed.money,
        usesFallback: parsed.usesFallback,
        doctorPct: parsed.doctorPct,
      );
      return true;
    } catch (_) {
      // The transaction restores the previous month on any insertion failure.
      return false;
    }
  }

  /// R2 — لقطاتُ الشهر المحليةُ الصالحةُ كصفوف رفع (أو null).
  List<ServerSnapshotRow>? localRowsForUpload(String month, num doctorPct) {
    if (readValid(month, doctorPct) == null) return null;
    final rows = db.query(
      'SELECT clinic_key, calc_version, fields, uses_fallback, doctor_pct '
      'FROM money_snapshots WHERE owner_uid = ? AND month = ? AND stale = 0',
      [_owner, month],
    );
    return [
      for (final r in rows)
        ServerSnapshotRow(
          clinicKey: '${r['clinic_key']}',
          month: month,
          calcVersion: (r['calc_version'] as num).toInt(),
          fields: (jsonDecode('${r['fields']}') as Map).cast<String, Object?>(),
          usesFallback: (r['uses_fallback'] as num?) == 1,
          doctorPct: r['doctor_pct'] as num?,
        ),
    ];
  }

  /// اللقطةُ الصالحةُ للشهر أو null (غائبة · قديمة · نسخةُ حسابٍ أخرى ·
  /// نسبةٌ حيةٌ مختلفةٌ والصفوفُ تعتمد عليها).
  MonthMoney? readValid(String month, num doctorPct) {
    if (!triggersComplete()) return null;
    final rows = db.query(
      'SELECT clinic_key, calc_version, fields, uses_fallback, doctor_pct, '
      'stale FROM money_snapshots WHERE owner_uid = ? AND month = ?',
      [_owner, month],
    );
    if (rows.isEmpty) return null;
    try {
      final wire = <ServerSnapshotRow>[];
      for (final r in rows) {
        if (r['stale'] != 0 ||
            (r['uses_fallback'] != 0 && r['uses_fallback'] != 1)) {
          return null;
        }
        wire.add(
          ServerSnapshotRow(
            clinicKey: '${r['clinic_key']}',
            month: month,
            calcVersion: r['calc_version'] as int,
            fields:
                (jsonDecode('${r['fields']}') as Map).cast<String, Object?>(),
            usesFallback: r['uses_fallback'] == 1,
            doctorPct: r['doctor_pct'] as num?,
          ),
        );
      }
      return parseMoneySnapshotRows(wire, month, doctorPct: doctorPct)?.money;
    } catch (_) {
      return null;
    }
  }

  /// يُبطل لقطاتِ شهر (أو كلَّها).
  void markStale({String? month}) {
    if (month == null) {
      db.execute('UPDATE money_snapshots SET stale = 1');
    } else {
      db.execute('UPDATE money_snapshots SET stale = 1 WHERE month = ?',
          [month]);
    }
    _mutationSeq++;
  }

  /// رفعُ `calc_version` عملياً: كلُّ اللقطات قديمة (تُعدّ كذلك عند القراءة
  /// أصلاً بمقارنة النسخة؛ هذه للتنظيف الصريح).
  void invalidateAll() => markStale();

  /// 🔴 توقيفُ المحفّزات — **داخل معاملةِ الإخلاء وحدَها**. يرفض خارج معاملة
  /// (توقيفٌ عالقٌ بلا معاملةٍ = إبطالٌ صامتٌ معطَّل). الانهيارُ داخل المعاملة
  /// يُرجع العلَمَ إلى 0 مع التراجع، والإقلاعُ يصفّره في كلّ حال.
  T runWithTriggersSuspended<T>(T Function() body) {
    if (db.db.autocommit) {
      throw StateError('runWithTriggersSuspended خارج معاملة — ممنوع');
    }
    db.execute("UPDATE money_snapshot_ctl SET v = 1 WHERE k = 'suspend'");
    try {
      return body();
    } finally {
      db.execute("UPDATE money_snapshot_ctl SET v = 0 WHERE k = 'suspend'");
    }
  }

  // ── الخدمة ───────────────────────────────────────────────────────────

  bool _sampleShadow() =>
      shadowSampleRate >= 1.0 ||
      (shadowSampleRate > 0 && _rng.nextDouble() < shadowSampleRate);

  /// رقمُ شهرٍ: لقطةٌ إن صحّت، وإلا حيٌّ إن كانت الصفوفُ محلية، وإلا «يلزم جلب».
  MonthServe serveMonth(String month, num doctorPct) {
    if (!enabled) {
      // مفتاحُ الإطفاء: حسابٌ كاملٌ دائماً، بلا قراءةٍ من اللقطات ولا كتابة.
      if (!_present(month)) {
        needsFetchCount++;
        return MonthServe(month, MoneySource.needsFetch, null);
      }
      liveComputes++;
      return MonthServe(
        month,
        MoneySource.live,
        _displayMonth(month, doctorPct),
      );
    }
    final old = isOldMonth(month);
    if (old) {
      final snap = readValid(month, doctorPct);
      if (snap != null) {
        if (_present(month) && _sampleShadow()) {
          shadowChecks++;
          final live = _displayMonth(month, doctorPct);
          final d = snap.diff(live);
          if (d.isNotEmpty) {
            mismatches++;
            recordError(
                StateError('money snapshot mismatch $month: $d'),
                StackTrace.current,
                context: 'money_snapshots:shadow');
            onMismatch?.call(month, d);
            markStale(month: month);
            liveComputes++;
            return MonthServe(month, MoneySource.live, live);
          }
        }
        snapshotHits++;
        return MonthServe(month, MoneySource.snapshot, snap);
      }
    }
    if (_present(month)) {
      if (old && buildOnServe) {
        return MonthServe(month, MoneySource.live, buildMonth(month, doctorPct));
      }
      liveComputes++;
      return MonthServe(
        month,
        MoneySource.live,
        _displayMonth(month, doctorPct),
      );
    }
    needsFetchCount++;
    return MonthServe(month, MoneySource.needsFetch, null);
  }

  /// متبقّي الديون المفتوحة المؤرَّخة في الشهر — **حيٌّ دائماً** (نفسُ
  /// دلالة `treasuryTotals.debtRem` = مجموعُ `remaining` بالقروش على
  /// `date` الدَّين وstatus != 'paid').
  int liveDebtRemainingCents(String month) {
    final rows = repos.debts.getByJsonDateRange(month, _nextMonth(month));
    var c = 0;
    for (final d in rows) {
      if (d['status'] != 'paid') c += toCents(d['remaining']);
    }
    return c;
  }

  /// الشهورُ الاثنا عشر لسنة.
  List<String> monthsOfYear(String year) =>
      [for (var i = 1; i <= 12; i++) '$year-${i.toString().padLeft(2, '0')}'];

  /// تقريرُ سنةٍ = Σ ١٢ شهراً (انظر رأس الملف). نفسُ حلقةِ [yearReport] بالقروش،
  /// لكن كلُّ شهرٍ من [serveMonth].
  YearServe serveYear(
    String year,
    num doctorPct, {
    List<ClinicProfitRow> Function(String month)? frozenRowsOf,
  }) {
    final served = [
      for (final m in monthsOfYear(year)) serveMonth(m, doctorPct)
    ];
    final src = {for (final s in served) s.month: s.source};
    final complete = !served.any((s) => s.needsFetch);

    final months = <MonthProfitRow>[];
    var revC = 0, docC = 0, clinC = 0, expC = 0, labC = 0, anaC = 0;
    var tCash = 0, tXfer = 0, tProsDoc = 0, tProsCash = 0, tProsXfer = 0;
    final acc = <String, List<int>>{};
    void add(String name, num rev, num doc, num clin, [num lab = 0]) {
      final a = acc.putIfAbsent(name, () => [0, 0, 0, 0]);
      a[0] += toCents(rev);
      a[1] += toCents(doc);
      a[2] += toCents(clin);
      a[3] += toCents(lab);
    }

    for (var i = 0; i < 12; i++) {
      final s = served[i];
      final m = s.month;
      final f = s.money?.main ?? const <String, int>{};
      var mRevC = f['report/grandTotal'] ?? 0;
      var mDocC = f['report/doctorTotal'] ?? 0;
      var mClinC = f['report/clinicTotal'] ?? 0;
      final mLabC = f['report/prosLabCost'] ?? 0;
      final frozen = frozenRowsOf?.call(m) ?? const <ClinicProfitRow>[];
      for (final fr in frozen) {
        mRevC += toCents(fr.revenue);
        mDocC += toCents(fr.doctor);
        mClinC += toCents(fr.clinicShare);
      }
      final mExpC = f['exp/total'] ?? 0;
      final mAnaC = (f['yr/analyses'] ?? 0) + frozen.fold<int>(0,(sum,fr)=>sum+toCents(fr.frozenExtras));
      months.add(
        MonthProfitRow(
          month: m,
          idx: i,
          revenue: fromCents(mRevC),
          doctor: fromCents(mDocC),
          clinic: fromCents(mClinC),
          expenses: fromCents(mExpC),
          lab: fromCents(mLabC),
          analyses: fromCents(mAnaC),
        ),
      );
      revC += mRevC;
      docC += mDocC;
      clinC += mClinC;
      expC += mExpC;
      labC += mLabC;
      anaC += mAnaC;
      tCash += f['yt/cash'] ?? 0;
      tXfer += f['yt/xfer'] ?? 0;
      tProsDoc += f['yt/prosDoc'] ?? 0;
      tProsCash += f['yt/prosCash'] ?? 0;
      tProsXfer += f['yt/prosXfer'] ?? 0;

      for (final r in s.money?.clinics ?? const <ClinicCents>[]) {
        final a = acc.putIfAbsent(r.name, () => [0, 0, 0, 0]);
        a[0] += r.revenue;
        a[1] += r.doctor;
        a[2] += r.clinicShare;
        a[3] += r.lab;
      }
      for (final fr in frozen) {
        add(fr.name, fr.revenue, fr.doctor, fr.clinicShare, fr.lab);
      }
    }
    final report = YearReport(
      year: year,
      revenue: fromCents(revC),
      doctor: fromCents(docC),
      clinic: fromCents(clinC),
      expenses: fromCents(expC),
      lab: fromCents(labC),
      analyses: fromCents(anaC),
      months: months,
      complete: complete,
    );
    final clinicRows = [
      for (final e in acc.entries)
        if (e.value.any((c) => c != 0))
          ClinicProfitRow(e.key, fromCents(e.value[0]), fromCents(e.value[1]),
              fromCents(e.value[2]), fromCents(e.value[3])),
    ]..sort((a, b) => b.revenue.compareTo(a.revenue));
    return YearServe._(
      year,
      served,
      complete ? report : null,
      clinicRows,
      complete
          ? YearTotalsCents(tCash, tXfer, tProsDoc, tProsCash, tProsXfer)
          : null,
      src,
      report,
    );
  }

  /// صفُّ الأرشيف الشهريُّ لشهرٍ (أو null = يلزم جلب).
  MonthData? archiveMonth(String month, num doctorPct, {MonthServe? served}) {
    final s = served ?? serveMonth(month, doctorPct);
    final f = s.money?.main;
    if (f == null) return null;
    return MonthData(
      inMem: f['archive/inMem'] == 1,
      cash: fromCents(f['archive/cash']!),
      xfer: fromCents(f['archive/xfer']!),
      prosDoc: fromCents(f['archive/prosDoc']!),
      prosTotal: fromCents(f['archive/prosTotal']!),
      total: fromCents(f['archive/total']!),
    );
  }
}

String _nextMonth(String month) {
  final y = int.parse(month.substring(0, 4));
  final m = int.parse(month.substring(5, 7));
  final ny = m == 12 ? y + 1 : y;
  final nm = m == 12 ? 1 : m + 1;
  return '${ny.toString().padLeft(4, '0')}-${nm.toString().padLeft(2, '0')}';
}

/// نسبةُ الطبيب كما تحسبها شاشةُ الأرباح (مصدرٌ واحدٌ للمُخلي والشاشات):
/// ميزةُ النِّسب مطفأةٌ ⇒ 0، وإلا [resolveDoctorPct] (الافتراضي 50).
/// [ratesOn] هو المرجع الصريح للميزة، حتى إن اختلف عن العلم داخل [cfg].
num moneyDoctorPctOf(Map<String, Object?> cfg, bool ratesOn) =>
    resolveDoctorPct({...cfg, 'ratesEnabled': ratesOn});


/// م82 — محوّلُ [MoneySnapshotService] إلى منفذ طبقة البيانات (للمُخلي).
class MoneySnapshotPortAdapter implements MonthSnapshotPort {
  MoneySnapshotPortAdapter(this.svc);
  final MoneySnapshotService svc;

  /// المصنعُ الذي يُحقن في `LocalWindowEvictor` (بلا مطابقةٍ ظلية داخل الإخلاء).
  static MonthSnapshotPort Function(
          {required int windowMonths, required DateTime Function() now})
      factoryFor(Repositories repos) =>
          ({required int windowMonths, required DateTime Function() now}) =>
              MoneySnapshotPortAdapter(MoneySnapshotService(repos,
                  windowMonths: windowMonths, now: now, shadowSampleRate: 0.0));

  @override
  String windowStartMonth() => svc.windowStartMonth();

  @override
  bool hasValid(String month, num doctorPct) =>
      svc.readValid(month, doctorPct) != null;

  @override
  void build(String month, num doctorPct) => svc.buildMonth(month, doctorPct);

  @override
  T runWithTriggersSuspended<T>(T Function() body) =>
      svc.runWithTriggersSuspended(body);
}
