/// م480 — حارسُ التغطيةِ الماليةِ: لا رقمَ ناقصَ بصمتٍ أبداً.
///
/// ## المشكلة (1-ب)
///
/// بعد إخلاءٍ (يدويٍّ اليومَ أو تلقائيٍّ لاحقاً)، قد تعرض شاشةٌ ماليةٌ رقماً
/// **ناقصاً بصمتٍ** — لأنَّ جزءاً من المدى المُخلى غائبٌ محلياً. وهذا مرفوضٌ:
/// إمّا الرقمُ الكاملُ، أو حالةٌ صريحةٌ «غيرُ مكتملٍ» مع زرِّ جلبٍ.
///
/// ## الحلّ
///
/// جدولٌ محليٌّ `evicted_months(tbl, ym)` يُسجَّل فيه كلُّ (جدول، شهرٍ ماليٍّ)
/// أُخليَ **قبلَ DELETE وفي المعاملةِ نفسِها**. و`coverageFor` تفحص مدىً من
/// الأشهرِ فتُعيد الأشهرَ الناقصةَ. والشاشاتُ الماليةُ الستُّ موصولةٌ به:
/// الكشفُ (م479)، الأرباحُ (`profits_section`/`profits_desktop`)، الخزينةُ
/// (`treasury_desktop`)، إدارةُ العيادةِ (`clinic_admin`)، والتحاليلُ.
///
/// ## القاعدةُ المحافظةُ
///
/// شهرٌ بلا سجلِّ إخلاءٍ (جهازٌ قديمٌ) قبلَ `coverage.unknown_before` ⇒
/// يُعامل `missing` (لا «مكتملٌ» ظنّاً). «غيرُ مكتملٍ» خيرٌ من رقمٍ ناقصٍ.
library;

import '../db/local_db.dart';

/// م480 — الجداولُ الماليةُ التي تُفحص تغطيتُها.
///
/// `records` تُخلى فعلاً؛ و`prosthetics`/`debts` لا تُخليان اليومَ لكنَّ
/// الفحصَ يشملها تحسّباً (التسجيلُ عامٌّ).
const kCoverageTables = ['records', 'prosthetics', 'debts'];

/// م480 — مفتاحُ ميتا لحدِّ «غيرِ المعروفِ» (ترحيلُ الأجهزةِ القديمةِ).
const kCoverageUnknownBeforeKey = 'coverage.unknown_before';

/// م480 — نتيجةُ فحصِ تغطيةِ مدىً.
typedef CoverageResult = ({
  /// الأشهرُ الناقصةُ (`YYYY-MM`) — مُخلاةٌ أو غيرُ معروفةٍ.
  Set<String> missingMonths,
  /// `true` إن كان المدى مكتملاً كلُّه.
  bool isComplete,
});

/// م480 — أشهرُ `[fromYm..toYm]` (`YYYY-MM` كلاهما).
List<String> coverageMonths(String fromYm, String toYm) {
  final out = <String>[];
  var y = int.parse(fromYm.substring(0, 4));
  var m = int.parse(fromYm.substring(5, 7));
  final ey = int.parse(toYm.substring(0, 4));
  final em = int.parse(toYm.substring(5, 7));
  while (y < ey || (y == ey && m <= em)) {
    out.add('${y.toString().padLeft(4, '0')}-${m.toString().padLeft(2, '0')}');
    if (++m > 12) {
      m = 1;
      y++;
    }
    if (out.length > 240) break; // حدٌّ أمنيٌّ (20 سنةً)
  }
  return out;
}

/// م480 — يفحص تغطيةَ مدىً من الأشهرِ الماليةِ.
///
/// يُعيد الأشهرَ الناقصةَ: المُسجَّلةَ في `evicted_months` لأيِّ جدولٍ ماليٍّ،
/// زائدَ الأشهرِ قبلَ `coverage.unknown_before` (ترحيلُ الأجهزةِ القديمةِ).
/// فارغةٌ ⇒ المدى مكتملٌ.
///
/// الزمنُ المستهدفُ: ≤ 5 ملي ثانيةٍ لعشرِ سنواتٍ (استعلامٌ واحدٌ).
CoverageResult coverageFor(LocalDb db, String fromYm, String toYm) {
  final months = coverageMonths(fromYm, toYm);
  if (months.isEmpty) return (missingMonths: const {}, isComplete: true);

  // الأشهرُ المُخلاةُ المسجَّلةُ.
  final missing = <String>{};
  try {
    final marks = List.filled(kCoverageTables.length, '?').join(',');
    final rows = db.query(
      'SELECT DISTINCT ym FROM evicted_months '
      'WHERE tbl IN ($marks) AND ym >= ? AND ym <= ?',
      [...kCoverageTables, fromYm, toYm],
    );
    for (final r in rows) {
      final ym = '${r['ym'] ?? ''}';
      if (ym.length == 7) missing.add(ym);
    }
  } catch (_) {
    // الجدولُ غيرُ موجودٍ (قبلَ الهجرةِ) ⇒ لا شيءَ مُخلى.
  }

  // ترحيلُ الأجهزةِ القديمةِ: ما قبلَ الحدِّ غيرُ معروفٍ ⇒ ناقصٌ.
  try {
    final rows = db.query(
      "SELECT value FROM metadata WHERE key = ?",
      [kCoverageUnknownBeforeKey],
    );
    if (rows.isNotEmpty) {
      final cutoff = '${rows.first['value'] ?? ''}';
      if (cutoff.length >= 7) {
        final cutoffYm = cutoff.substring(0, 7);
        for (final m in months) {
          if (m.compareTo(cutoffYm) < 0) missing.add(m);
        }
      }
    }
  } catch (_) {/* بلا حدٍّ */}

  final inRange = missing.where((m) =>
      m.compareTo(fromYm) >= 0 && m.compareTo(toYm) <= 0).toSet();
  return (missingMonths: inRange, isComplete: inRange.isEmpty);
}

/// م480 — يُسجِّل (جدول، شهر) كمُخلى — **قبلَ DELETE وفي المعاملةِ نفسِها**.
///
/// يُستدعى من `evictCold`/`evictColdSafe` قبلَ الحذفِ. `INSERT OR IGNORE`
/// يجعله آمناً للتكرارِ.
void logEvictedMonths(
  LocalDb db,
  Iterable<(String tbl, String ym)> entries,
) {
  final now = DateTime.now().millisecondsSinceEpoch;
  for (final e in entries) {
    if (e.$2.length != 7) continue;
    db.execute(
      'INSERT OR IGNORE INTO evicted_months (tbl, ym, evicted_at) '
      'VALUES (?, ?, ?)',
      [e.$1, e.$2, now],
    );
  }
}

/// م480 — يمسح سجلَّ (جدول، شهر) **بعدَ نجاحِ الدمجِ فقط**.
///
/// يُستدعى من `fetchEvictedMonth`/`restoreAllEvicted` بعدَ الدمجِ الناجحِ.
/// الفشلُ يُبقي السجلَّ (يُعاد الجلبُ).
void clearEvictedMonth(LocalDb db, String tbl, String ym) {
  db.execute(
    'DELETE FROM evicted_months WHERE tbl = ? AND ym = ?',
    [tbl, ym],
  );
}

/// م480 — هل الشهرُ مكتملٌ محلياً؟
bool isMonthComplete(LocalDb db, String ym) =>
    coverageFor(db, ym, ym).isComplete;

/// م480 — ترحيلُ لمرةٍ واحدةٍ للأجهزةِ التي أخلت قبلَ هذه المرحلةِ.
///
/// 1. ينسخ الفهرسَ القديمَ (ميتا `evictedIndexKey`) إلى جدولِ `evicted_months`.
/// 2. إن لم يكن هناك سجلٌّ قديمٌ إطلاقاً (لا ميتا ولا جدولَ) وكان هناك بياناتٌ
///    ماليةٌ، فلا يمكن الجزمُ بعدمِ حدوثِ إخلاءٍ غيرِ مسجَّلٍ (قبلَ م472 لم
///    يكن هناك تسجيلٌ) ⇒ يُضبط `coverage.unknown_before` على أقدمِ تاريخٍ
///    محليٍّ. وكلُّ شهرٍ قبله يُعامل `missing` (محافظٌ).
///
/// يُستدعى مرةً واحدةً عند الترقيةِ (يُحمى بعلَمِ ميتا).
void migrateOldEvictionLog(LocalDb db) {
  const flagKey = 'coverage.migrated_v480';
  try {
    final done = db.query(
      "SELECT value FROM metadata WHERE key = ?",
      [flagKey],
    );
    if (done.isNotEmpty) return; // تمَّ الترحيلُ سابقاً.
  } catch (_) {}

  var hadOldLog = false;

  // 1. انسخ الفهرسَ القديمَ من الميتا.
  try {
    final rows = db.query(
      "SELECT value FROM metadata WHERE key = 'evicted_index'",
    );
    if (rows.isNotEmpty) {
      final raw = '${rows.first['value'] ?? ''}';
      // الشكلُ: JSON لقائمةِ "entity|month".
      final items = raw
          .replaceAll('[', '')
          .replaceAll(']', '')
          .replaceAll('"', '')
          .split(',')
          .map((s) => s.trim())
          .where((s) => s.contains('|'));
      for (final item in items) {
        final parts = item.split('|');
        if (parts.length == 2 && parts[1].length == 7) {
          hadOldLog = true;
          db.execute(
            'INSERT OR IGNORE INTO evicted_months (tbl, ym, evicted_at) '
            'VALUES (?, ?, ?)',
            [parts[0], parts[1], 0],
          );
        }
      }
    }
  } catch (_) {}

  // 2. إن لم يكن هناك سجلٌّ قديمٌ وكان هناك بياناتٌ ⇒ حدٌّ مجهولٌ.
  if (!hadOldLog) {
    try {
      final rows = db.query(
        'SELECT MIN(date) AS d FROM records '
        'WHERE _deleted = 0 AND date IS NOT NULL AND date != ?',
        [''],
      );
      final oldest = '${rows.first['d'] ?? ''}';
      if (oldest.length >= 7) {
        db.execute(
          "INSERT OR REPLACE INTO metadata (key, value) VALUES (?, ?)",
          [kCoverageUnknownBeforeKey, oldest],
        );
      }
    } catch (_) {}
  }

  try {
    db.execute(
      "INSERT OR REPLACE INTO metadata (key, value) VALUES (?, ?)",
      [flagKey, '1'],
    );
  } catch (_) {}
}
