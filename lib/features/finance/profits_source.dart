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
import '../../core/money.dart' show toCents, fromCents;
import 'profits_logic.dart'
    show MonthlyReport, YearReport, MonthProfitRow;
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
/// م489 — التنفيذُ الكاملُ:
/// - الشهورُ الساخنةُ: `liveComputer(month)` (الحسابُ الحيُّ الكاملُ).
/// - الشهورُ الباردةُ: اللقطةُ المختومةُ للإيراد/الطبيب/العيادة/المختبر،
///   والمصروفاتُ والتحاليلُ من `expensesOf`/`analysesOf` إن توفرت (وإلا صفرٌ).
/// - إن كان أيُّ شهرٍ باردٍ بلا لقطةٍ صالحةٍ: تُعيد null (جارٍ التحديثُ).
/// - `complete=false` إذا اعتمد أيُّ شهرٍ على لقطةٍ (تنبيهُ م297).
YearReport? yearReportHybrid(
  LocalDb db,
  String year, {
  required MonthlyReport Function(String month) liveComputer,
  num Function(String month)? expensesOf,
  num Function(String month)? analysesOf,
  bool rollupsEnabled = false,
}) {
  // التراجعُ: مطفأٌ ⇒ null (المُستدعي يستخدم الحسابَ الحيَّ).
  if (!rollupsEnabled) return null;

  final months = <MonthProfitRow>[];
  var revC = 0, docC = 0, clinC = 0, expC = 0, labC = 0, anaC = 0;
  var usedSealed = false;

  for (var i = 0; i < 12; i++) {
    final m = '$year-${'${i + 1}'.padLeft(2, '0')}';
    MonthlyReport rep;
    if (_isHotMonth(m)) {
      rep = liveComputer(m);
    } else {
      final rollup = rollupFor(db, m);
      if (rollup == null) return null; // جارٍ التحديثُ
      rep = rollup.report;
      usedSealed = true;
    }
    final mRevC = toCents(rep.grandTotal);
    final mDocC = toCents(rep.doctorTotal);
    final mClinC = toCents(rep.clinicTotal);
    final mLabC = toCents(rep.prosLabCost);
    final mExpC = toCents(expensesOf?.call(m) ?? 0);
    final mAnaC = toCents(analysesOf?.call(m) ?? 0);
    months.add(MonthProfitRow(
      month: m,
      idx: i,
      revenue: fromCents(mRevC),
      doctor: fromCents(mDocC),
      clinic: fromCents(mClinC),
      expenses: fromCents(mExpC),
      lab: fromCents(mLabC),
      analyses: fromCents(mAnaC),
    ));
    revC += mRevC;
    docC += mDocC;
    clinC += mClinC;
    expC += mExpC;
    labC += mLabC;
    anaC += mAnaC;
  }
  return YearReport(
    year: year,
    revenue: fromCents(revC),
    doctor: fromCents(docC),
    clinic: fromCents(clinC),
    expenses: fromCents(expC),
    lab: fromCents(labC),
    analyses: fromCents(anaC),
    months: months,
    // م297 — إن اعتمدنا على لقطاتٍ فالمدى غيرُ مغطىً بالصفوفِ الحيةِ.
    complete: !usedSealed,
  );
}
