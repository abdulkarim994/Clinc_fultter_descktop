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

import 'dart:async' show unawaited;

import '../../data/db/local_db.dart';
import '../../data/sync/coverage_guard.dart' show isMonthComplete;
import '../../core/money.dart' show toCents, fromCents;
import 'profits_logic.dart'
    show MonthlyReport, YearReport, MonthProfitRow, ClinicProfitRow;
import 'rollups_service.dart' show rollupFor, maybeSealColdMonthsAtBoot;

/// الأشهرُ الساخنةُ (داخلَ النافذةِ).
const int kHotWindowMonths = 6;

/// م485 — هل جُدولَ الختمُ في هذه الدورةِ؟ (يمنع تكرارَ الجدولةِ عند كلِّ بناء).
bool _sealScheduled = false;

/// م485 — جدولةُ ختمِ الأشهرِ الباردةِ (أفضلُ جهدٍ، بلا انتظارٍ ولا رمي).
///
/// تُنادى عندَ لقاءِ شهرٍ باردٍ بلا لقطةٍ صالحةٍ، فتُشغَّل الختمةُ في الخلفيةِ
/// ببوابةِ 24 ساعةً نفسِها المستخدمةِ عندَ الإقلاع. الجدولةُ مرّةٌ واحدةٌ لكلِّ
/// دورةِ تشغيلٍ — فلا يتحوّلُ كلُّ بناءِ شاشةٍ إلى عمليةِ ختم.
void _scheduleSealing(LocalDb db) {
  if (_sealScheduled) return;
  _sealScheduled = true;
  unawaited(maybeSealColdMonthsAtBoot(db));
}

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
    this.clinicRows,
  });

  final MonthlyReport? report;
  final HybridStatus status;
  final String month;

  /// صفوفُ العياداتِ من اللقطةِ المختومةِ حين تكون هي البرهانَ الوحيدَ
  /// (الشهرُ مُخلىً واللقطةُ صالحة). وإلا null ويحسب المُستدعي الصفوفَ حياً.
  final List<ClinicProfitRow>? clinicRows;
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

  // شهرٌ تغطيتُه ناقصةٌ ولقطتُه مختومة: اللقطةُ هي البرهانُ، لا المسحُ
  // الحيُّ للصفوفِ المتبقية (قد يكون شهراً ساخناً أُخليَ أو لم يُجلب).
  if (!isMonthComplete(db, month)) {
    final sealed = rollupFor(db, month);
    if (sealed != null) {
      return HybridMonthReport(
        report: sealed.report,
        status: HybridStatus.sealed,
        month: month,
        clinicRows: sealed.clinicRows,
      );
    }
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

  // غائبةٌ أو باطلةٌ: جارٍ التحديثُ — وجدولةُ الختمِ في الخلفيةِ.
  _scheduleSealing(db);
  return HybridMonthReport(
    report: null,
    status: HybridStatus.updating,
    month: month,
  );
}

/// م485 — تقريرُ سنةٍ هجينٌ: التقريرُ مع حالةِ مصدرِه.
class HybridYearReport {
  const HybridYearReport({
    required this.report,
    required this.status,
    required this.year,
    this.missingMonths = const [],
  });

  /// التقريرُ الكاملُ، أو null حين `updating` (شهرٌ باردٌ بلا لقطةٍ صالحةٍ)
  /// أو حين التراجعِ (مطفأٌ) فيحسب المُستدعي الحسابَ الحيَّ بنفسِه.
  final YearReport? report;
  final HybridStatus status;
  final String year;

  /// م494 — **كلُّ** الأشهرِ الباردةِ الناقصةِ (لا الواقفَ عندها فقط)،
  /// فيبصمها المُستدعي دفعةً واحدةً عبر `sealMonthsNow` وتزول «جاري التحديث».
  final List<String> missingMonths;
}

/// م485 — تقريرُ سنةٍ هجينٌ: يجمع 12 شهراً (الساخنَ حياً والباردَ من اللقطاتِ).
///
/// - الشهورُ الساخنةُ: `liveComputer(month)` (الحسابُ الحيُّ الكاملُ).
/// - الشهورُ الباردةُ: اللقطةُ المختومةُ.
/// - المصروفاتُ والتحاليلُ تُمرَّر من `expensesOf`/`analysesOf` إن توفرت.
/// - إن كان أيُّ شهرٍ باردٍ بلا لقطةٍ صالحةٍ: الحالةُ `updating` والتقريرُ null
///   مع جدولةِ الختمِ — فلا يُعرض رقمٌ ناقصٌ بصمتٍ.
/// - `complete=false` إذا اعتمد أيُّ شهرٍ على لقطةٍ (تنبيهُ م297).
///
/// **السنةُ = مجموعُ أشهرها حرفياً** (نفسُ ضمانة [YearReport] في profits_logic):
/// فكلُّ الحقولِ (الإيراد/الطبيب/العيادة/المختبرات/المصروفات/التحاليل) مجاميعُ
/// قروشٍ تُجمَع، والنِّسَبُ والمتوسطات (`net`/`netOff`/`marginPct`) مشتقّةٌ من
/// المجاميع — فلا حاجةَ لتخزينِ بسطٍ ومقامٍ في اللقطة.
HybridYearReport yearReportHybrid(
  LocalDb db,
  String year, {
  required MonthlyReport Function(String month) liveComputer,
  num Function(String month)? expensesOf,
  num Function(String month)? analysesOf,
  bool rollupsEnabled = false,
}) {
  // التراجعُ: مطفأٌ ⇒ الحالةُ live والتقريرُ null (المُستدعي يحسب حياً).
  if (!rollupsEnabled) {
    return HybridYearReport(
      report: null,
      status: HybridStatus.live,
      year: year,
    );
  }

  // م494 — نجمع **كلَّ** الأشهرِ الباردةِ الناقصةِ دفعةً واحدة (لا الشهرَ
  // الواقفَ عندها فقط)، فيُختم الجميعُ بنبضةٍ واحدةٍ وزوالُ «جاري التحديث».
  final missing = <String>[];
  for (var i = 0; i < 12; i++) {
    final m = '$year-${'${i + 1}'.padLeft(2, '0')}';
    if (_isHotMonth(m)) continue;
    if (rollupFor(db, m) == null) missing.add(m);
  }
  if (missing.isNotEmpty) {
    _scheduleSealing(db);
    return HybridYearReport(
      report: null,
      status: HybridStatus.updating,
      year: year,
      missingMonths: missing,
    );
  }

  final months = <MonthProfitRow>[];
  var revC = 0, docC = 0, clinC = 0, expC = 0, labC = 0, anaC = 0;
  var usedSealed = false;

  for (var i = 0; i < 12; i++) {
    final m = '$year-${'${i + 1}'.padLeft(2, '0')}';
    MonthlyReport rep;
    if (rollupsEnabled && !isMonthComplete(db, m)) {
      final sealed = rollupFor(db, m);
      if (sealed == null) {
        // تغطيةٌ ناقصةٌ بلا لقطة: لا نجمع شهراً حياً ناقصاً في إجماليِّ السنة.
        _scheduleSealing(db);
        return HybridYearReport(
          report: null,
          status: HybridStatus.updating,
          year: year,
          missingMonths: [m],
        );
      }
      rep = sealed.report;
      usedSealed = true;
    } else if (_isHotMonth(m)) {
      rep = liveComputer(m);
    } else {
      final rollup = rollupFor(db, m);
      if (rollup == null) {
        // دفاعٌ ثانويٌّ (الفرزُ أعلاه يسبق الحلقة): «جارٍ التحديثُ» + جدولةُ
        // الختمِ.
        _scheduleSealing(db);
        return HybridYearReport(
          report: null,
          status: HybridStatus.updating,
          year: year,
          missingMonths: [m],
        );
      }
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
  return HybridYearReport(
    year: year,
    status: usedSealed ? HybridStatus.sealed : HybridStatus.live,
    report: YearReport(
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
    ),
  );
}

/// م485 — سنواتُ الأرباحِ من اللقطاتِ **زائدَ** سنواتِ البياناتِ المحليةِ.
///
/// بعدَ إخلاءِ صفوفِ سنةٍ كاملةٍ تختفي من مسحِ السجلاتِ والتركيباتِ، فتبقى
/// اللقطةُ الشهريةُ شاهدةً عليها — فتُضافُ سنواتُ `monthly_rollups` إلى
/// [localYears] فلا تسقط سنةٌ قديمةٌ من المنتقي. والسنةُ الحاليةُ حاضرةٌ دائماً
/// (وإلا اختفت سنةٌ جديدةٌ بلا بياناتٍ فلم يستطع المالكُ اختيارَها)، والترتيبُ
/// تنازليٌّ مطابقٌ لـ`profitYears`.
List<String> profitYearsHybrid(
  LocalDb db, {
  List<String> localYears = const [],
}) {
  final ys = <String>{
    for (final y in localYears)
      if (y.length == 4) y,
    '${DateTime.now().year}',
  };
  try {
    final rows = db.query(
      "SELECT DISTINCT substr(month, 1, 4) AS y FROM monthly_rollups "
      "WHERE scope = 'all' AND length(month) >= 4",
    );
    for (final r in rows) {
      final y = '${r['y']}';
      if (y.length == 4) ys.add(y);
    }
  } catch (_) {
    // جدولُ اللقطاتِ غائبٌ ⇒ سنواتٌ محليةٌ فقط.
  }
  return ys.toList()..sort((a, b) => b.compareTo(a));
}
