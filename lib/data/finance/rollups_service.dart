/// م484 — خدمةُ اللقطاتِ الماليةِ الشهريةِ المختومةِ.
///
/// لكلِّ شهرٍ أقدمَ من النافذةِ صفٌّ واحدٌ يحمل نتائجَه الماليةَ كاملةً،
/// مع بصمةٍ تكشف أيَّ تعديلٍ رجعيٍّ.
///
/// القواعدُ:
/// - العميلُ يحسب اللقطةَ بدوالِ `profits_logic.dart` نفسِها (لا ازدواجَ).
/// - الجدولُ محليٌّ فقط (`monthly_rollups`) — ليس كيانَ مزامنةٍ، ولا يُخلى أبداً.
/// - اللقطةُ تُقبَل فقط إذا: بصمتُها == البصمةِ الخادميةِ الحاليةِ، و
///   `logic_version` == الحاليِّ، ومجموعُ `clinic_rows` == إجماليِّ `report`.
///
/// البصمةُ بالصيغةِ الخادميةِ نفسِها (هجرة 0105):
///   amount_hash = md5(string_agg(entity||':'||id||':'||txid, ',' order by
///   entity, id))، row_count = عددُ الصفوفِ، max_txid = أكبرُ txid.
/// ⚠️ محلياً لا عمودَ `txid`، فأقربُ نظيرٍ متاحٌ هو `server_seq` (رقمُ الإدراجِ
/// الذي يمنحه الخادمُ للصف عند قبوله). تُحتسب الصفوفُ المحذوفةُ أيضاً — فالحذفُ
/// يغيّر البصمةَ كما على الخادمِ حرفياً.
library;

import 'dart:convert';

import 'package:crypto/crypto.dart' show md5;

import '../../core/money.dart' show toCents;
import '../../core/utils/js_compat.dart' show jsNumOr0, jsOr;
import '../db/local_db.dart';
import '../rates/rate_snapshot.dart' show ratesFeatureEnabled;
import '../repositories/settings_repository.dart';
import '../sync/context.dart';
import '../sync/db_sync.dart' show mergeRow;
import '../sync/feature_flags.dart' show rollupsEnabled;
import '../sync/tier_lifecycle.dart' show fetchEvictedMonth;
import '../sync/transport.dart' show MonthFetchTransport;
import '../../core/finance/profits_logic.dart'
    show
        ClinicProfitRow,
        MonthlyReport,
        getMonthlyReport,
        kProfitsLogicVersion,
        monthlyClinicRows;

/// نطاقُ اللقطةِ: معرّفُ العيادةِ أو 'all'.
typedef RollupScope = String;

/// م484 — عددُ الأشهرِ الساخنةِ (نظيرُ `kHotWindowMonths` بلا استيرادٍ دوريّ).
const int kRollupsHotWindowMonths = 6;

/// `md5('')` — بصمةُ شهرٍ خالٍ (نفسُ `coalesce(string_agg(...), '')` خادمياً).
const String _emptyHash = 'd41d8cd98f00b204e9800998ecf8427e';

/// م484 — صفُّ بصمةٍ خام: الكيانُ والمعرّفُ ورقمُ الإدراجِ — تكفي للبصمة.
class FingerprintRow {
  const FingerprintRow(this.entity, this.id, this.txid);

  final String entity;
  final String id;
  final int txid;
}

/// م484 — بصمةُ شهرٍ واحدة (نظيرُ صفِّ `month_fingerprints`).
class MonthFingerprint {
  const MonthFingerprint({
    required this.month,
    required this.rowCount,
    required this.maxTxid,
    required this.amountHash,
  });

  /// 'YYYY-MM'.
  final String month;
  final int rowCount;
  final int maxTxid;
  final String amountHash;

  static MonthFingerprint fromMap(Map<String, Object?> m) => MonthFingerprint(
        month: '${m['month'] ?? ''}',
        rowCount: (m['row_count'] as num?)?.toInt() ?? 0,
        maxTxid: (m['max_txid'] as num?)?.toInt() ?? 0,
        amountHash: '${m['amount_hash'] ?? ''}',
      );

  Map<String, Object?> toMap() => {
        'row_count': rowCount,
        'max_txid': maxTxid,
        'amount_hash': amountHash,
      };

  /// مطابقةُ بصمةٍ مخزَّنةٍ (خريطةِ حمولةِ اللقطة) لهذه البصمة.
  bool sameAs(Map<String, Object?> other) =>
      (other['row_count'] as num?)?.toInt() == rowCount &&
      (other['max_txid'] as num?)?.toInt() == maxTxid &&
      '${other['amount_hash'] ?? ''}' == amountHash;

  /// شهرٌ خالٍ تماماً — لا يُختم.
  bool get isEmpty => rowCount == 0 && amountHash == _emptyHash;
}

/// م484 — قناةُ بصماتِ الأشهرِ الخادميةِ (`month_fingerprints`، هجرة 0105).
///
/// منفصلةٌ عن [SyncTransport] كي يبقى النقلُ المزيَّفُ سليمَاً بلا تنفيذٍ لها؛
/// من يدعمها يُنفّذها (SupabaseTransport)، ومن لا فلا ختمَ ولا تحقق — فشلٌ آمن.
abstract interface class MonthFingerprintsTransport {
  /// `month_fingerprints(p_from, p_to)` بصيغة 'YYYY-MM'.
  ///
  /// كلُّ عنصرٍ: `{month, row_count, max_txid, amount_hash}`. فارغةٌ عند
  /// التعذّر — لا استثناءَ يصعد.
  Future<List<Map<String, Object?>>> monthFingerprints(
    String from,
    String to,
  );
}

/// كياناتُ البصمةِ وحقلُ تاريخِها المالي (مطابقٌ لرأس هجرة 0105).
const Map<String, String> _fpDateExpr = {
  'records': 'date',
  'prosthetics': 'date',
  'expenses': 'date',
  'debts': "CASE WHEN json_valid(data) THEN json_extract(data, '\$.date') "
      'ELSE NULL END',
  'xrays': "CASE WHEN json_valid(data) THEN json_extract(data, '\$.date') "
      'ELSE NULL END',
};

/// م484 — البصمةُ النقيّةُ نفسُ الصيغةِ الخادمية، من صفوفٍ خام.
MonthFingerprint computeMonthFingerprint(
  String month,
  Iterable<FingerprintRow> rows,
) {
  final list = rows.toList();
  list.sort((a, b) {
    final e = a.entity.compareTo(b.entity);
    return e != 0 ? e : a.id.compareTo(b.id);
  });
  final parts = <String>[];
  var maxTxid = 0;
  for (final r in list) {
    if (r.txid > maxTxid) maxTxid = r.txid;
    parts.add('${r.entity}:${r.id}:${r.txid}');
  }
  final hash = md5.convert(utf8.encode(parts.join(','))).toString();
  return MonthFingerprint(
    month: month,
    rowCount: list.length,
    maxTxid: maxTxid,
    amountHash: hash,
  );
}

/// م484 — بصمةُ شهرٍ من الصفوفِ المحلية (بما فيها المحذوفةُ — الحذفُ يغيّرها).
MonthFingerprint localFingerprint(LocalDb db, String month) {
  final rows = <FingerprintRow>[];
  _fpDateExpr.forEach((table, expr) {
    try {
      final rs = db.query(
        'SELECT id, server_seq FROM $table WHERE substr($expr, 1, 7) = ?',
        [month],
      );
      for (final r in rs) {
        rows.add(FingerprintRow(
          table,
          '${r['id'] ?? ''}',
          (r['server_seq'] as num?)?.toInt() ?? 0,
        ));
      }
    } catch (_) {
      /* جدولٌ غائبٌ ⇒ يُهمَل */
    }
  });
  return computeMonthFingerprint(month, rows);
}

/// م484 — لقطةٌ شهريةٌ مختومةٌ.
class MonthlyRollup {
  const MonthlyRollup({
    required this.scope,
    required this.month,
    required this.report,
    required this.fingerprint,
    required this.logicVersion,
    required this.computedAt,
    required this.deviceId,
    this.clinicRows = const [],
  });

  final String scope;
  final String month; // 'YYYY-MM'
  final MonthlyReport report;
  final Map<String, Object?> fingerprint; // {row_count, max_txid, amount_hash}
  final int logicVersion;
  final String computedAt;
  final String deviceId;

  /// تفصيلُ العيادات (محمولٌ للاتساقِ الداخليِّ: مجموعه == إجمالي التقرير).
  final List<ClinicProfitRow> clinicRows;

  Map<String, Object?> toJson() => {
        'month': month,
        'scope': scope,
        'clinic_id': scope == 'all' ? null : scope,
        'schema': 1,
        'logic_version': logicVersion,
        'fp': fingerprint,
        'report': report.toJson(),
        'clinic_rows': [for (final r in clinicRows) r.toJson()],
        'computed_at': computedAt,
        'device_id': deviceId,
      };

  factory MonthlyRollup.fromJson(Map<String, Object?> json) => MonthlyRollup(
        scope: '${json['scope'] ?? 'all'}',
        month: '${json['month']}',
        report: MonthlyReport.fromJson(
            (json['report'] as Map).cast<String, Object?>()),
        fingerprint: (json['fp'] as Map).cast<String, Object?>(),
        logicVersion: (json['logic_version'] as num).toInt(),
        computedAt: '${json['computed_at']}',
        deviceId: '${json['device_id']}',
        clinicRows: [
          for (final r in (json['clinic_rows'] as List? ?? const []))
            ClinicProfitRow.fromJson((r as Map).cast<String, Object?>()),
        ],
      );

  /// فحصُ الاتساقِ الداخليِّ: البصمةُ والنسخةُ.
  bool get isValid =>
      logicVersion == kProfitsLogicVersion && fingerprint.isNotEmpty;
}

// ── أدواتٌ داخلية ─────────────────────────────────────────────────────────

/// 'YYYY-MM' لأقدمِ شهرٍ بارد (خارجَ النافذةِ الساخنة).
String _coldCutoffMonth(DateTime now) {
  final d = DateTime(now.year, now.month - kRollupsHotWindowMonths, 1);
  return '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}';
}

num _pctFromConfig(Map<String, Object?> cfg) =>
    ratesFeatureEnabled(cfg) ? jsNumOr0(jsOr(cfg['doctorPct'], 50)) : 0;

/// نسبةُ الطبيبِ الفعالةُ من إعداداتِ السياق (نفسُ منطقِ شاشةِ الأرباح).
num _doctorPct(SyncContext ctx) {
  try {
    final cfg = ctx.repos.settings.get('app.config');
    if (cfg is Map) return _pctFromConfig(Map<String, Object?>.from(cfg));
  } catch (_) {}
  return 50;
}

/// نسبةُ الطبيبِ الفعالةُ من القاعدةِ مباشرةً (مسارُ الإقلاعِ بلا سياق).
num _doctorPctDb(LocalDb db) {
  try {
    final cfg = SettingsRepository(db).get('app.config');
    if (cfg is Map) return _pctFromConfig(Map<String, Object?>.from(cfg));
  } catch (_) {}
  return 50;
}

/// صفوفُ التقاريرِ الحيّةُ لشهر (مدموجةٌ من blob، بلا محذوفات).
({
  List<Map<String, Object?>> records,
  List<Map<String, Object?>> prosthetics,
  List<Map<String, Object?>> debts,
}) _reportInputs(LocalDb db, String month) {
  List<Map<String, Object?>> rows(String table, String where,
      [List<Object?> params = const []]) {
    try {
      return [
        for (final r in db.query('SELECT * FROM $table WHERE $where', params))
          mergeRow(r)!,
      ];
    } catch (_) {
      return const [];
    }
  }

  return (
    records: rows('records', 'substr(date, 1, 7) = ? AND IFNULL(_deleted,0)=0',
        [month]),
    prosthetics: rows('prosthetics',
        'substr(date, 1, 7) = ? AND IFNULL(_deleted,0)=0', [month]),
    debts: rows('debts', 'IFNULL(_deleted,0)=0'),
  );
}

/// مجموعُ إيراداتِ صفوفِ العياداتِ بالقروش.
int _clinicRowsTotalCents(List<ClinicProfitRow> rows) =>
    rows.fold<int>(0, (s, r) => s + toCents(r.revenue));

/// القاعدةُ (ج): مجموعُ `clinic_rows` == إجماليِّ `report` بالقرش.
bool internallyConsistent(
        MonthlyReport report, List<ClinicProfitRow> rows) =>
    _clinicRowsTotalCents(rows) == toCents(report.grandTotal);

/// يحسبُ التقريرَ وصفوفَ العياداتِ من الصفوفِ المحليةِ وحدَها.
({MonthlyReport report, List<ClinicProfitRow> rows}) _computeLocal(
  LocalDb db,
  String month,
  num doctorPct,
) {
  final inp = _reportInputs(db, month);
  final report =
      getMonthlyReport(inp.records, inp.prosthetics, inp.debts, month, doctorPct);
  final rows = monthlyClinicRows(
    month,
    records: inp.records,
    prosthetics: inp.prosthetics,
    debts: inp.debts,
    clinics: const [],
    doctorPct: doctorPct,
  );
  return (report: report, rows: rows);
}

/// هل صفوفُ الشهرِ متسخةٌ (تُخِلّ بالبصمة)؟ الديونُ تُفحص عالمياً لأنها تدخل
/// تقريرَ أيِّ شهرٍ عبر `isProsDebtPay`.
bool _hasDirtyMonth(LocalDb db, String month) {
  bool dirty(String sql, List<Object?> p) {
    try {
      return ((db.query(sql, p).first['c'] as num?)?.toInt() ?? 0) > 0;
    } catch (_) {
      return false;
    }
  }

  if (dirty(
      "SELECT COUNT(*) c FROM records WHERE substr(date,1,7)=? "
      'AND IFNULL(_dirty,0)!=0',
      [month])) {
    return true;
  }
  if (dirty(
      "SELECT COUNT(*) c FROM prosthetics WHERE substr(date,1,7)=? "
      'AND IFNULL(_dirty,0)!=0',
      [month])) {
    return true;
  }
  return dirty(
      'SELECT COUNT(*) c FROM debts WHERE IFNULL(_dirty,0)!=0', const []);
}

/// هل اللقطةُ المخزَّنةُ لهذا الشهرِ ما زالت مطابقةً لبصمةِ الخادمِ ونسختِه؟
bool _isCurrent(LocalDb db, String month, MonthFingerprint fp) {
  final rollup = rollupFor(db, month);
  if (rollup == null) return false;
  if (rollup.logicVersion != kProfitsLogicVersion) return false;
  if (!fp.sameAs(rollup.fingerprint)) return false;
  if (!internallyConsistent(rollup.report, rollup.clinicRows)) return false;
  return true;
}

void _store(
  LocalDb db,
  String month,
  MonthlyReport report,
  List<ClinicProfitRow> rows,
  MonthFingerprint fp,
) {
  final rollup = MonthlyRollup(
    scope: 'all',
    month: month,
    report: report,
    clinicRows: rows,
    fingerprint: fp.toMap(),
    logicVersion: kProfitsLogicVersion,
    computedAt: DateTime.now().toIso8601String(),
    deviceId: db.deviceId,
  );
  db.execute(
    'INSERT OR REPLACE INTO monthly_rollups (scope, month, payload) '
    'VALUES (?, ?, ?)',
    ['all', month, jsonEncode(rollup.toJson())],
  );
}

/// م484 — جلبُ شهرٍ مؤقتاً من الخادمِ (جهازٌ باردٌ) وحسابُه **في الذاكرة**:
/// لا كتابةَ في القاعدةِ أصلاً، فلا صفوفَ مؤقتةً تُحذَف.
///
/// تُستعمل `fetchEvictedMonth` لكيانٍ كياناً كما نصَّ التصميم، وتُبنى البصمةُ
/// من `txid` الحقيقيِّ الواصلِ من الخادم — فتطابقُ البصمةَ الخادميةَ تماماً
/// (بافتراضِ عدمِ وجودِ شواهدَ حذفٍ في الشهرِ المجلوب).
Future<({MonthlyReport report, List<ClinicProfitRow> rows, MonthFingerprint fp})?>
    _fetchMonth(SyncContext ctx, String month) async {
  final t = ctx.transport is MonthFetchTransport
      ? ctx.transport as MonthFetchTransport
      : null;
  if (t == null) return null;

  final fpRows = <FingerprintRow>[];
  final records = <Map<String, Object?>>[];
  final prosthetics = <Map<String, Object?>>[];
  for (final entity in const ['records', 'prosthetics', 'expenses', 'xrays']) {
    try {
      await fetchEvictedMonth(
        transport: t,
        entity: entity,
        month: month,
        onRow: (r) {
          fpRows.add(FingerprintRow(entity, r.id, r.txid));
          if (entity == 'records') {
            records.add({...r.payload, 'id': r.id});
          } else if (entity == 'prosthetics') {
            prosthetics.add({...r.payload, 'id': r.id});
          }
        },
      );
    } catch (_) {
      /* كيانٌ عاطلٌ ⇒ يُتخطّى */
    }
  }
  final debts = _reportInputs(ctx.db, month).debts;
  final fp = computeMonthFingerprint(month, fpRows);
  final doctorPct = _doctorPct(ctx);
  final report =
      getMonthlyReport(records, prosthetics, debts, month, doctorPct);
  final rows = monthlyClinicRows(
    month,
    records: records,
    prosthetics: prosthetics,
    debts: debts,
    clinics: const [],
    doctorPct: doctorPct,
  );
  return (report: report, rows: rows, fp: fp);
}

/// ختمُ شهرٍ واحد: محليٌّ أولاً، وإن نقصت الصفوفُ فجلبٌ مؤقتٌ من الخادم.
Future<bool> _sealMonth(
  SyncContext ctx,
  String month,
  MonthFingerprint fp,
  num doctorPct,
) async {
  final db = ctx.db;
  // ١) محليٌّ: البصمةُ المحليةُ == الخادمية ⇒ الصفوفُ كاملةٌ هنا.
  if (localFingerprint(db, month).sameAs(fp.toMap())) {
    final c = _computeLocal(db, month, doctorPct);
    if (internallyConsistent(c.report, c.rows)) {
      _store(db, month, c.report, c.rows, fp);
      return true;
    }
  }
  // ٢) جهازٌ باردٌ: جلبٌ مؤقتٌ ثم ختمٌ من الذاكرة.
  final fetched = await _fetchMonth(ctx, month);
  if (fetched == null) return false;
  if (!fetched.fp.sameAs(fp.toMap())) return false;
  if (!internallyConsistent(fetched.report, fetched.rows)) return false;
  _store(db, month, fetched.report, fetched.rows, fp);
  return true;
}

/// أقدمُ شهرٍ نطلبُ بصمتَه: أدنى شهرٍ محليٍّ أو لقطةٍ مخزَّنة، وإلا عشرُ
/// سنواتٍ قبل القطع — فلا نُثقل الخادمَ بمدىً من سبعينياتِ القرنِ الماضي.
String _fingerprintFrom(LocalDb db, String cutoff) {
  String? best;
  void consider(Object? m) {
    final s = '${m ?? ''}';
    if (s.length != 7) return;
    if (best == null || s.compareTo(best!) < 0) best = s;
  }

  try {
    consider(db
        .queryFirst('SELECT MIN(substr(date, 1, 7)) m FROM records')?['m']);
  } catch (_) {}
  try {
    consider(db.queryFirst('SELECT MIN(month) m FROM monthly_rollups')?['m']);
  } catch (_) {}
  if (best != null) return best!;
  final y = int.tryParse(cutoff.substring(0, 4)) ?? DateTime.now().year;
  final mo = int.tryParse(cutoff.substring(5, 7)) ?? 1;
  return '${(y - 10).toString().padLeft(4, '0')}-'
      '${mo.toString().padLeft(2, '0')}';
}

// ── الواجهةُ العامة ───────────────────────────────────────────────────────

/// م484 — ختمُ الأشهرِ الباردةِ المؤهلةِ.
///
/// الشهرُ المؤهلُ: أقدمُ من النافذةِ، وصفوفُه الماليةُ **كاملةٌ محلياً** (البصمةُ
/// المحليةُ == الخادمية)، ولا صفوفَ متسخةً فيه. تُطلب البصمةُ الخادميةُ **أولاً**
/// (نداءٌ واحدٌ يغطّي المدى)، ثم يُحسب التقريرُ بدوال `profits_logic` نفسِها،
/// وتُقبل اللقطةُ فقط إن طبقت البصمةُ والنسخةُ والاتساقُ الداخليُّ.
///
/// على الجهازِ الباردِ (صفوفُه مُخلاة) يُجلَب الشهرُ مؤقتاً بـ`fetchEvictedMonth`
/// ويُحسب في الذاكرة (لا صفوفَ مؤقتةً تُكتبُ فتُحذَف).
///
/// تعيد عددَ الأشهرِ المختومةِ. `0` إن غابت القناةُ الخادمية.
Future<int> sealColdMonths(
  SyncContext ctx, {
  MonthFingerprintsTransport? fingerprints,
}) async {
  final t = fingerprints ??
      (ctx.transport is MonthFingerprintsTransport
          ? ctx.transport as MonthFingerprintsTransport
          : null);
  if (t == null) return 0;

  final db = ctx.db;
  final cutoff = _coldCutoffMonth(DateTime.now());
  final doctorPct = _doctorPct(ctx);

  List<MonthFingerprint> serverFps;
  try {
    final raw = await t.monthFingerprints(_fingerprintFrom(db, cutoff), cutoff);
    serverFps = [for (final m in raw) MonthFingerprint.fromMap(m)];
  } catch (_) {
    return 0;
  }

  var sealed = 0;
  for (final fp in serverFps) {
    final month = fp.month;
    if (month.length != 7) continue;
    if (month.compareTo(cutoff) >= 0) continue; // داخلَ النافذةِ أو بعدها
    if (fp.isEmpty) continue; // شهرٌ خالٍ
    if (_isCurrent(db, month, fp)) continue; // مطابقةٌ بالفعل
    if (_hasDirtyMonth(db, month)) continue; // صفٌّ متسخٌ ⇒ لا ختم
    try {
      if (await _sealMonth(ctx, month, fp, doctorPct)) {
        sealed++;
      }
    } catch (_) {
      /* شهرٌ عاطلٌ ⇒ تخطٍّ */
    }
    // م484 — تسليمُ الخيطِ بين الأشهرِ فلا يتجمّدُ إطارٌ (عقدُ 16مث).
    await Future<void>.delayed(Duration.zero);
  }
  return sealed;
}

/// م494 — ختمٌ **فوريّ** لأشهرٍ محدَّدة (بلا بوابةِ ٢٤ ساعةً وبلا انتظارِ
/// فتحِ شاشة): يُغلق «جاري التحديث» في الجلسةِ نفسِها.
///
/// * شهرٌ **فارغٌ مؤكَّدٌ من الخادم** (`fp.isEmpty`) وصفوفُه المحليةُ فارغةٌ =
///   لقطةٌ صفريةٌ مختومةٌ — فلا تعلق سنةٌ كاملةٌ على شهرٍ بلا بياناتٍ أصلاً.
///   وإن كان فيه صفوفٌ محليةٌ (تباعدٌ مشروعٌ) فلا يُلمس حتى يدفعه المزامن.
/// * شهرٌ بصفوفٍ على الخادمِ فقط: يُجلَب مؤقتاً ويُحسب في الذاكرة (م484).
///
/// لا يرمي أبداً؛ يعيد عددَ المختومِ. `0` إن غابت القناةُ الخادمية.
Future<int> sealMonthsNow(
  SyncContext ctx, {
  required Iterable<String> months,
  MonthFingerprintsTransport? fingerprints,
}) async {
  final t = fingerprints ??
      (ctx.transport is MonthFingerprintsTransport
          ? ctx.transport as MonthFingerprintsTransport
          : null);
  if (t == null) return 0;

  final db = ctx.db;
  final need = <String>{};
  for (final m in months) {
    if (m.length == 7) need.add(m);
  }
  if (need.isEmpty) return 0;
  final sorted = need.toList()..sort();
  final doctorPct = _doctorPct(ctx);

  List<MonthFingerprint> serverFps;
  try {
    final raw = await t.monthFingerprints(sorted.first, sorted.last);
    serverFps = [for (final m in raw) MonthFingerprint.fromMap(m)];
  } catch (_) {
    return 0;
  }

  var sealed = 0;
  for (final fp in serverFps) {
    final month = fp.month;
    if (!need.contains(month)) continue;
    if (_isCurrent(db, month, fp)) continue; // مطابقةٌ بالفعل
    if (_hasDirtyMonth(db, month)) continue; // صفٌّ متسخٌ ⇒ لا ختم
    try {
      if (fp.isEmpty) {
        // إجماعُ الفراغ: الخادمُ يقول صفرَ صفٍّ، والجهازُ كذلك (بما فيها
        // الشواهد) ⇒ لقطةٌ صفريةٌ صالحةٌ تُنهي «جاري التحديث» نهائياً.
        if (!localFingerprint(db, month).isEmpty) continue;
        final c = _computeLocal(db, month, doctorPct);
        if (!internallyConsistent(c.report, c.rows)) continue;
        _store(db, month, c.report, c.rows, fp);
        sealed++;
      } else if (await _sealMonth(ctx, month, fp, doctorPct)) {
        sealed++;
      }
    } catch (_) {
      /* شهرٌ عاطلٌ ⇒ تخطٍّ */
    }
    // م484 — تسليمُ الخيطِ بين الأشهرِ فلا يتجمّدُ إطار.
    await Future<void>.delayed(Duration.zero);
  }
  return sealed;
}

/// م484 — جلبُ لقطةِ شهرٍ.
MonthlyRollup? rollupFor(LocalDb db, String month, {String scope = 'all'}) {
  try {
    final rows = db.query(
      'SELECT payload FROM monthly_rollups WHERE scope = ? AND month = ?',
      [scope, month],
    );
    if (rows.isEmpty) return null;
    final json =
        (jsonDecode('${rows.first['payload']}') as Map).cast<String, Object?>();
    final rollup = MonthlyRollup.fromJson(json);
    return rollup.isValid ? rollup : null;
  } catch (_) {
    return null;
  }
}

/// م484 — التحققُ من اللقطاتِ: يقارنُ بصمةَ كلِّ لقطةٍ مخزَّنةٍ بالبصمةِ
/// الخادميةِ الحاليةِ، ويتحقّقُ من النسخةِ والاتساقِ الداخلي.
///
/// تعيد خريطةَ الشهرِ ← صالحٌ أم لا. شهرٌ بلا لقطةٍ محليةٍ لا يظهر؛ وشهرٌ
/// تعذّرَ جلبُ بصمتِه يُعلَّم `false` (فلا يُعرض رقمٌ غيرُ موثَّق).
Future<Map<String, bool>> verifyRollups(
  LocalDb db,
  String from,
  String to, {
  MonthFingerprintsTransport? fingerprints,
}) async {
  final result = <String, bool>{};

  List<Map<String, Object?>> stored;
  try {
    stored = db.query(
      "SELECT month, payload FROM monthly_rollups WHERE scope = 'all' "
      'AND month >= ? AND month <= ?',
      [from, to],
    );
  } catch (_) {
    return result;
  }
  if (stored.isEmpty) return result;

  // البصماتُ الخادميةُ أولاً — نداءٌ واحدٌ يغطّي المدى كلَّه.
  final byMonth = <String, MonthFingerprint>{};
  if (fingerprints != null) {
    try {
      final raw = await fingerprints.monthFingerprints(from, to);
      for (final m in raw) {
        final f = MonthFingerprint.fromMap(m);
        byMonth[f.month] = f;
      }
    } catch (_) {
      /* تعذّرَ الجلب ⇒ لا بصمةَ ⇒ الأمانُ: غيرُ موثَّق */
    }
  }

  for (final r in stored) {
    final month = '${r['month']}';
    try {
      final json =
          (jsonDecode('${r['payload']}') as Map).cast<String, Object?>();
      final rollup = MonthlyRollup.fromJson(json);
      if (rollup.logicVersion != kProfitsLogicVersion) {
        result[month] = false;
        continue;
      }
      if (!internallyConsistent(rollup.report, rollup.clinicRows)) {
        result[month] = false;
        continue;
      }
      final serverFp = byMonth[month];
      result[month] =
          serverFp != null && serverFp.sameAs(rollup.fingerprint);
    } catch (_) {
      result[month] = false;
    }
  }
  return result;
}

/// م484 — إعادةُ ختمِ لقطةٍ واحدةٍ بعدما صارت `stale` (تعديلٌ رجعيٌّ أو نسخةٌ
/// منطقٌ قديمة). تستعملُ البصمةَ الخادميةَ الجاريةَ وتُعيد كتابةَ الصف.
///
/// تعيد `true` إن خُتمت. `false` إن تعذّرَ التحققُ أو غابت القناة.
Future<bool> resealMonth(
  SyncContext ctx,
  String month, {
  MonthFingerprintsTransport? fingerprints,
}) async {
  final t = fingerprints ??
      (ctx.transport is MonthFingerprintsTransport
          ? ctx.transport as MonthFingerprintsTransport
          : null);
  if (t == null) return false;
  try {
    final raw = await t.monthFingerprints(month, month);
    if (raw.isEmpty) return false;
    final fp = MonthFingerprint.fromMap(raw.first);
    if (fp.isEmpty) return false;
    if (_hasDirtyMonth(ctx.db, month)) return false;
    return await _sealMonth(ctx, month, fp, _doctorPct(ctx));
  } catch (_) {
    return false;
  }
}

// ── المستدعي (وقتحُ شاشةِ الأرباح) ────────────────────────────────────────

/// مفتاحُ بوابةِ «مرّةً يومياً» لتحديث اللقطات.
const String kRollupsRefreshGateKey = 'rollups.refresh.last';

/// م484 — تحديثُ اللقطاتِ **مرّةً يومياً عند فتحِ شاشةِ الأرباح**.
///
/// يتحقّقُ من اللقطاتِ في المدى ثم يختمُ الباردةَ الناقصةَ. **ليس حلقةً خفية**:
/// يُنادى صراحةً من الشاشة (أو من `WS3`)، وبوابةُ اليومِ تمنع تكرارَه.
///
/// [from]/[to] مدى 'YYYY-MM'؛ الافتراضي: من أقدمِ لقطةٍ مخزَّنةٍ إلى الشهرِ
/// السابقِ الحالي. يتجاهلُ النداءَ تماماً إن كان `rollupsEnabled(cfg)` مطفأً.
///
/// ⚠️ توصيةُ الوصل (WS3): في `profits_section.dart` داخل `build` — بعد
/// `final cfg = ref.watch(appConfigProvider);` — وبخلف علامةِ جلسةٍ واحدة
/// (`static bool _rollupsChecked = false;`) نادِ:
/// ```dart
/// if (rollupsEnabled(cfg) && !_rollupsChecked) {
///   _rollupsChecked = true;
///   unawaited(refreshRollupsForProfitsScreen(
///     ref.read(syncContextProvider), cfg: cfg));
/// }
/// ```
/// و`syncContextProvider` جاهزٌ في `providers.dart` (`SyncContext`). وعند
/// غيابه، استدعِ `verifyRollups(db, from, to)` وحده واتركِ الختمَ لـWS3.
Future<void> refreshRollupsForProfitsScreen(
  SyncContext ctx, {
  Map<String, Object?>? cfg,
  String? from,
  String? to,
  MonthFingerprintsTransport? fingerprints,
}) async {
  if (!rollupsEnabled(cfg)) return;
  final db = ctx.db;
  if (!_gateDue(db, kRollupsRefreshGateKey)) return;
  try {
    final range = _defaultRange(db, from: from, to: to);
    await verifyRollups(db, range.$1, range.$2, fingerprints: fingerprints);
    await sealColdMonths(ctx, fingerprints: fingerprints);
  } catch (_) {
    /* أفضلُ جهدٍ — لا يرمي */
  } finally {
    _setGate(db, kRollupsRefreshGateKey);
  }
}

(String, String) _defaultRange(LocalDb db, {String? from, String? to}) {
  final now = DateTime.now();
  final toM = to ??
      '${now.year}-${(now.month).toString().padLeft(2, '0')}';
  var fromM = from;
  if (fromM == null) {
    try {
      final r = db.queryFirst(
        'SELECT MIN(month) m FROM monthly_rollups WHERE scope = ?',
        const ['all'],
      );
      fromM = '${r?['m'] ?? ''}';
    } catch (_) {
      fromM = '';
    }
    if (fromM.length != 7) fromM = '1970-01';
  }
  return (fromM, toM);
}

bool _gateDue(LocalDb db, String key) {
  try {
    final r = db.queryFirst(
        'SELECT value FROM metadata WHERE key = ?', [key]);
    final last = int.tryParse('${r?['value'] ?? ''}') ?? 0;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    return nowMs - last >= 24 * 60 * 60 * 1000;
  } catch (_) {
    return true;
  }
}

void _setGate(LocalDb db, String key) {
  try {
    db.execute(
      'INSERT OR REPLACE INTO metadata (key, value, updated_at) '
      "VALUES (?, ?, datetime('now'))",
      [key, '${DateTime.now().millisecondsSinceEpoch}'],
    );
  } catch (_) {}
}

// ── الإقلاعُ (م489: ختمٌ محليٌّ أفضلُ جهدٍ، بلا قناةٍ خادمية) ──────────────

/// م489/م484 — تغليفُ الإقلاعِ لختمِ الأشهرِ الباردةِ (بوابةُ 24 ساعةً).
///
/// ⚠️ هذا المسارُ **محليٌّ فقط**: لا قناةَ `month_fingerprints` عندَ الإقلاع،
/// فاللقطةُ تُبصَمُ بالصيغةِ نفسِها لكن من `server_seq` المحلي. والتحقّقُ
/// الخادميُّ الحاسمُ يجري في [sealColdMonths]/[verifyRollups] من الشاشة.
/// لا يرمي أبداً، ويعملُ في الخلفيةِ بلا تجميد.
Future<void> maybeSealColdMonthsAtBoot(LocalDb db) async {
  const gateKey = 'sync.seal_rollups.last';
  try {
    if (!_gateDue(db, gateKey)) return;
    await _sealWithDb(db);
    _setGate(db, gateKey);
  } catch (_) {
    /* لا يرمي أبداً — الختمُ أفضلُ جهدٍ */
  }
}

/// ختمُ الأشهرِ الباردةِ محلياً (بلا بصمةٍ خادمية) — مسارُ الإقلاعِ وحدَه.
Future<int> _sealWithDb(LocalDb db) async {
  final now = DateTime.now();
  final cutoff = _coldCutoffMonth(now);
  final doctorPct = _doctorPctDb(db);
  var sealed = 0;

  // الأشهرُ الباردةُ التي لها صفوفٌ محلية.
  final months = <String>{};
  for (final table in const ['records', 'prosthetics']) {
    try {
      final rs = db.query(
        'SELECT DISTINCT substr(date,1,7) ym FROM $table '
        'WHERE date < ? AND IFNULL(_dirty,0)=0',
        ['$cutoff-01'],
      );
      for (final r in rs) {
        final ym = '${r['ym'] ?? ''}';
        if (ym.length == 7 && ym.compareTo(cutoff) < 0) months.add(ym);
      }
    } catch (_) {}
  }

  for (final month in months) {
    if (_hasDirtyMonth(db, month)) continue;
    final fp = localFingerprint(db, month);
    if (fp.isEmpty) continue;
    if (_isCurrent(db, month, fp)) continue;
    try {
      final c = _computeLocal(db, month, doctorPct);
      if (!internallyConsistent(c.report, c.rows)) continue;
      _store(db, month, c.report, c.rows, fp);
      sealed++;
    } catch (_) {
      /* شهرٌ عاطلٌ ⇒ تخطٍّ */
    }
    // تسليمُ الخيطِ بين الأشهر.
    await Future<void>.delayed(Duration.zero);
  }
  return sealed;
}
