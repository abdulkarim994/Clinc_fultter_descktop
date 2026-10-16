/// م485 — مصدرُ الأرباحِ الهجينُ.
///
/// الهدفُ: فتحُ الأرباحِ الشهريةِ والسنويةِ في أجزاءٍ من الألفِ من الثانيةِ
/// مهما كان عمرُ الحسابِ.
///
/// القاعدةُ:
/// - داخلَ النافذةِ (آخرُ 6 أشهرَ): `getMonthlyReport` من الصفوفِ المحليةِ.
/// - خارجَها: `rollupFor(month).report`، وإن غابت اللقطةُ أو بطلت:
///   حالةُ «جارٍ التحديثُ» + جدولةُ الختمِ.
///
/// التراجعُ: إطفاءُ `rollupsEnabled` ⇒ تمريرٌ إلى الحسابِ الحيِّ.
library;

import '../../data/db/local_db.dart';
import 'profits_logic.dart' show MonthlyReport, YearReport;
import 'rollups_service.dart' show rollupFor;

/// الأشهرُ الساخنةُ (داخلَ النافذةِ).
const int kHotWindowMonths = 6;

/// م485 — هل الشهرُ داخلَ النافذةِ الساخنةِ؟
bool _isHotMonth(String month) {
  // month بصيغة 'YYYY-MM'
  try {
    final now = DateTime.now();
    final parts = month.split('-');
    final y = int.parse(parts[0]);
    final m = int.parse(parts[1]);
    final monthDate = DateTime(y, m, 1);
    final cutoff = DateTime(now.year, now.month - kHotWindowMonths, 1);
    return !monthDate.isBefore(cutoff);
  } catch (_) {
    return true; // عندَ الشكِّ: حيٌّ (آمنٌ).
  }
}

/// م485 — حالةُ التقريرِ الهجينِ.
enum HybridStatus {
  /// حُسب حياً (داخلَ النافذةِ).
  live,

  /// من لقطةٍ مختومةٍ صالحةٍ.
  sealed,

  /// اللقطةُ غائبةٌ أو باطلةٌ — «جارٍ التحديثُ».
  updating,
}

/// م485 — تقريرُ شهرٍ هجينٌ.
class HybridMonthReport {
  const HybridMonthReport({
    required this.report,
    required this.status,
    required this.month,
  });

  final MonthlyReport? report;
  final HybridStatus status;
  final String month;
}

/// م485 — تقريرُ شهرٍ: حيٌّ داخلَ النافذةِ، ومختومٌ خارجَها.
///
/// [liveComputer]: دالةٌ تحسب التقريرَ الحيَّ (تُستدعى فقط داخلَ النافذةِ).
HybridMonthReport monthReportHybrid(
  LocalDb db,
  String month, {
  required MonthlyReport Function() liveComputer,
  bool rollupsEnabled = false,
}) {
  // التراجعُ: مطفأٌ ⇒ حيٌّ دائماً.
  if (!rollupsEnabled) {
    return HybridMonthReport(
      report: liveComputer(),
      status: HybridStatus.live,
      month: month,
    );
  }

  // داخلَ النافذةِ: حيٌّ.
  if (_isHotMonth(month)) {
    return HybridMonthReport(
      report: liveComputer(),
      status: HybridStatus.live,
      month: month,
    );
  }

  // خارجَها: اللقطةُ.
  final rollup = rollupFor(db, month);
  if (rollup != null) {
    return HybridMonthReport(
      report: rollup.report,
      status: HybridStatus.sealed,
      month: month,
    );
  }

  // غائبةٌ أو باطلةٌ: جارٍ التحديثُ.
  // TODO: جدولةُ الختمِ في الخلفيةِ.
  return HybridMonthReport(
    report: null,
    status: HybridStatus.updating,
    month: month,
  );
}

/// م485 — تقريرُ سنةٍ هجينٌ: يجمع 12 شهراً (الساخنَ حياً والباردَ من اللقطاتِ).
///
/// تعيد null إذا كان أيُّ شهرٍ في حالةِ «جارٍ التحديثُ».
YearReport? yearReportHybrid(
  LocalDb db,
  String year, {
  required MonthlyReport Function(String month) liveComputer,
  bool rollupsEnabled = false,
}) {
  // TODO م485: التكاملُ الكاملُ مع YearReport يتطلب جمعَ 12 شهراً.
  // حالياً: هيكلٌ أساسيٌّ.
  return null;
}
