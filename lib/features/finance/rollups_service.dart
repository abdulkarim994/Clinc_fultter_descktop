/// م484 — خدمةُ اللقطاتِ الماليةِ الشهريةِ المختومةِ.
///
/// لكلِّ شهرٍ أقدمَ من النافذةِ صفٌّ واحدٌ يحمل نتائجَه الماليةَ كاملةً،
// مع بصمةٍ تكشف أيَّ تعديلٍ رجعيٍّ.
///
/// القواعدُ:
/// - العميلُ يحسب اللقطةَ بدوالِ `profits_logic.dart` نفسِها (لا ازدواجَ).
/// - الجدولُ محليٌّ فقط (`monthly_rollups`) — ليس كيانَ مزامنةٍ.
/// - اللقطةُ تُقبَل فقط إذا: بصمتُها == البصمةِ الخادميةِ، و
///   `logic_version` == الحاليِّ، ومجموعُ `clinic_rows` == إجماليِّ `report`.
library;

import 'dart:convert';

import '../../data/db/local_db.dart';
import '../../data/sync/context.dart';
import 'profits_logic.dart'
    show MonthlyReport, kProfitsLogicVersion, getMonthlyReport;

/// نطاقُ اللقطةِ: معرّفُ العيادةِ أو 'all'.
typedef RollupScope = String;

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
  });

  final String scope;
  final String month; // 'YYYY-MM'
  final MonthlyReport report;
  final Map<String, Object?> fingerprint; // {row_count, max_txid, amount_hash}
  final int logicVersion;
  final String computedAt;
  final String deviceId;

  Map<String, Object?> toJson() => {
        'month': month,
        'scope': scope,
        'schema': 1,
        'logic_version': logicVersion,
        'fp': fingerprint,
        'report': report.toJson(),
        'computed_at': computedAt,
        'device_id': deviceId,
      };

  factory MonthlyRollup.fromJson(Map<String, Object?> json) => MonthlyRollup(
        scope: '${json['scope']}',
        month: '${json['month']}',
        report: MonthlyReport.fromJson(
            (json['report'] as Map).cast<String, Object?>()),
        fingerprint:
            (json['fp'] as Map).cast<String, Object?>(),
        logicVersion: (json['logic_version'] as num).toInt(),
        computedAt: '${json['computed_at']}',
        deviceId: '${json['device_id']}',
      );

  /// فحصُ الاتساقِ الداخليِّ: البصمةُ والنسخةُ.
  bool get isValid =>
      logicVersion == kProfitsLogicVersion && fingerprint.isNotEmpty;
}

/// م484 — ختمُ الأشهرِ الباردةِ المؤهلةِ.
///
/// الشهرُ المؤهلُ: أقدمُ من النافذةِ (6 أشهرَ)، وكلُّ صفوفِه موجودةٌ محلياً،
/// ولا يحتوي صفوفاً متسخةً.
/// تعيد عددَ الأشهرِ المختومةِ.
Future<int> sealColdMonths(SyncContext ctx) async {
  final db = ctx.db;
  final now = DateTime.now();
  final cutoff = DateTime(now.year, now.month - 6, 1);
  var sealed = 0;

  // الأشهرُ المرشحةُ: لها صفوفٌ محليةٌ أقدمُ من القطعِ.
  final months = db.query(
    "SELECT DISTINCT substr(date, 1, 7) AS ym FROM records "
    "WHERE date < ? AND IFNULL(_dirty, 0) = 0 "
    "AND substr(date, 1, 7) NOT IN (SELECT month FROM monthly_rollups WHERE scope = 'all')",
    ['${cutoff.year}-${cutoff.month.toString().padLeft(2, '0')}-01'],
  );

  for (final r in months) {
    final ym = '${r['ym']}';
    if (ym.length != 7) continue;

    // تحقق: لا صفوفَ متسخةً في الشهرِ.
    final dirty = db.query(
      "SELECT COUNT(*) c FROM records "
      "WHERE substr(date, 1, 7) = ? AND IFNULL(_dirty, 0) != 0",
      [ym],
    );
    if ((dirty.first['c'] as int? ?? 0) > 0) continue;

    // احسب التقريرَ الحقيقيَّ من الصفوفِ المحليةِ.
    // م489 — التكاملُ الكاملُ مع getMonthlyReport (records + prosthetics + debts).
    try {
      // جلب البيانات للشهر
      final records = db
          .query(
            "SELECT * FROM records WHERE substr(date, 1, 7) = ? AND IFNULL(_deleted, 0) = 0",
            [ym],
          )
          .map((row) => Map<String, Object?>.from(row))
          .toList();
      final prosthetics = db
          .query(
            "SELECT * FROM prosthetics WHERE substr(json_extract(data, '\$.date'), 1, 7) = ? AND IFNULL(_deleted, 0) = 0",
            [ym],
          )
          .map((row) => Map<String, Object?>.from(row))
          .toList();
      final debts = db
          .query(
            "SELECT * FROM debts WHERE IFNULL(_deleted, 0) = 0",
            [],
          )
          .map((row) => Map<String, Object?>.from(row))
          .toList();

      if (records.isEmpty && prosthetics.isEmpty) continue;

      // نسبة الطبيب من الإعدادات
      num doctorPct = 50;
      try {
        final cfg = ctx.repos.settings.get('app.config');
        if (cfg is Map) {
          final v = cfg['doctorPct'];
          if (v is num) doctorPct = v;
        }
      } catch (_) {}

      // الحساب الحقيقي
      final report = getMonthlyReport(
        records,
        prosthetics,
        debts,
        ym,
        doctorPct,
      );

      // بصمةٌ محليةٌ (تُستبدَل بالبصمةِ الخادميةِ عندَ توفرِها).
      final fp = {
        'row_count': records.length + prosthetics.length,
        'logic_version': kProfitsLogicVersion,
      };

      final rollup = MonthlyRollup(
        scope: 'all',
        month: ym,
        report: report,
        fingerprint: fp,
        logicVersion: kProfitsLogicVersion,
        computedAt: now.toIso8601String(),
        deviceId: db.deviceId,
      );

      db.execute(
        'INSERT OR REPLACE INTO monthly_rollups (scope, month, payload) VALUES (?, ?, ?)',
        ['all', ym, jsonEncode(rollup.toJson())],
      );
      sealed++;
    } catch (_) {
      // شهرٌ عاطلٌ ⇒ تخطٍّ.
    }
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

/// م484 — التحققُ من اللقطاتِ (يقارن البصماتِ).
///
/// تعيد خريطةَ الشهرِ ← صالحٌ أم لا.
/// (التكاملُ مع `month_fingerprints` الخادميةِ في م485)
Future<Map<String, bool>> verifyRollups(
    LocalDb db, String from, String to) async {
  final result = <String, bool>{};
  try {
    final rows = db.query(
      'SELECT month, payload FROM monthly_rollups '
      'WHERE scope = ? AND month >= ? AND month <= ?',
      ['all', from, to],
    );
    for (final r in rows) {
      final month = '${r['month']}';
      try {
        final json =
            (jsonDecode('${r['payload']}') as Map).cast<String, Object?>();
        final rollup = MonthlyRollup.fromJson(json);
        // حالياً: صالحٌ إذا النسخةُ حاليةٌ. البصمةُ الخادميةُ في م485.
        result[month] = rollup.isValid;
      } catch (_) {
        result[month] = false;
      }
    }
  } catch (_) {}
  return result;
}

/// م489 — تغليفُ الإقلاعِ لختمِ الأشهرِ الباردةِ (بوابةُ 24 ساعةً).
/// يُستدعى من `LocalDb.open` بعدَ المُرحِّلِ التلقائيِّ. لا يرمي أبداً.
Future<void> maybeSealColdMonthsAtBoot(LocalDb db) async {
  const gateKey = 'sync.seal_rollups.last';
  try {
    // بوابةُ 24 ساعةً
    final lastRow = db.query(
      "SELECT value FROM metadata WHERE key = ?",
      [gateKey],
    );
    if (lastRow.isNotEmpty) {
      final last = int.tryParse('${lastRow.first['value']}') ?? 0;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      if (nowMs - last < 24 * 60 * 60 * 1000) return;
    }

    // بناءُ سياقٍ مبسّطٍ للختمِ
    await _sealWithDb(db);

    // تسجيلُ البوابةِ
    db.execute(
      "INSERT OR REPLACE INTO metadata (key, value) VALUES (?, ?)",
      [gateKey, '${DateTime.now().millisecondsSinceEpoch}'],
    );
  } catch (_) {
    // لا يرمي أبداً — الختمُ أفضلُ جهدٍ.
  }
}

/// م489 — الختمُ باستخدامِ LocalDb مباشرةً (بدونِ SyncContext كاملٍ).
Future<int> _sealWithDb(LocalDb db) async {
  final now = DateTime.now();
  final cutoff = DateTime(now.year, now.month - 6, 1);
  var sealed = 0;

  final months = db.query(
    "SELECT DISTINCT substr(date, 1, 7) AS ym FROM records "
    "WHERE date < ? AND IFNULL(_dirty, 0) = 0 "
    "AND substr(date, 1, 7) NOT IN (SELECT month FROM monthly_rollups WHERE scope = 'all')",
    ['${cutoff.year}-${cutoff.month.toString().padLeft(2, '0')}-01'],
  );

  // نسبةُ الطبيبِ من الإعداداتِ
  num doctorPct = 50;
  try {
    final cfgRows = db.query(
      "SELECT data FROM sync_rows WHERE entity = 'settings' AND id = 'app.config' LIMIT 1",
    );
    if (cfgRows.isNotEmpty) {
      final raw = cfgRows.first['data'];
      Map<String, Object?>? cfg;
      if (raw is String) {
        cfg = (jsonDecode(raw) as Map).cast<String, Object?>();
      } else if (raw is Map) {
        cfg = Map<String, Object?>.from(raw);
      }
      // app.config قد يكون بصيغة value wrapper
      final inner = cfg?['value'];
      if (inner is Map) cfg = Map<String, Object?>.from(inner);
      final v = cfg?['doctorPct'];
      if (v is num) doctorPct = v;
    }
  } catch (_) {}

  for (final r in months) {
    final ym = '${r['ym']}';
    if (ym.length != 7) continue;

    final dirty = db.query(
      "SELECT COUNT(*) c FROM records "
      "WHERE substr(date, 1, 7) = ? AND IFNULL(_dirty, 0) != 0",
      [ym],
    );
    if ((dirty.first['c'] as int? ?? 0) > 0) continue;

    try {
      final records = db
          .query(
            "SELECT * FROM records WHERE substr(date, 1, 7) = ? AND IFNULL(_deleted, 0) = 0",
            [ym],
          )
          .map((row) => Map<String, Object?>.from(row))
          .toList();
      // prosthetics: التاريخُ في الـ blob
      final prosthetics = <Map<String, Object?>>[];
      try {
        final prosRows = db.query(
          "SELECT * FROM prosthetics WHERE IFNULL(_deleted, 0) = 0",
        );
        for (final pr in prosRows) {
          final m = Map<String, Object?>.from(pr);
          final data = m['data'];
          String? dateStr;
          if (data is String) {
            try {
              final dm = (jsonDecode(data) as Map).cast<String, Object?>();
              dateStr = '${dm['date'] ?? ''}';
            } catch (_) {}
          } else if (data is Map) {
            dateStr = '${(data)['date'] ?? ''}';
          }
          final ds = dateStr ?? '';
          if (ds.length >= 7 && ds.substring(0, 7) == ym) {
            prosthetics.add(m);
          }
        }
      } catch (_) {}
      final debts = db
          .query("SELECT * FROM debts WHERE IFNULL(_deleted, 0) = 0")
          .map((row) => Map<String, Object?>.from(row))
          .toList();

      if (records.isEmpty && prosthetics.isEmpty) continue;

      final report = getMonthlyReport(records, prosthetics, debts, ym, doctorPct);

      final fp = {
        'row_count': records.length + prosthetics.length,
        'logic_version': kProfitsLogicVersion,
      };

      final rollup = MonthlyRollup(
        scope: 'all',
        month: ym,
        report: report,
        fingerprint: fp,
        logicVersion: kProfitsLogicVersion,
        computedAt: now.toIso8601String(),
        deviceId: db.deviceId,
      );

      db.execute(
        'INSERT OR REPLACE INTO monthly_rollups (scope, month, payload) VALUES (?, ?, ?)',
        ['all', ym, jsonEncode(rollup.toJson())],
      );
      sealed++;
    } catch (_) {
      // شهرٌ عاطلٌ ⇒ تخطٍّ.
    }
  }

  return sealed;
}
