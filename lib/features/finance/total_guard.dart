/// حارسُ الإجمالياتِ المالية: لا يُعاد رقمٌ نهائيٌّ إلا إذا كانت تغطيةُ
/// المدى مُثبتة، أو سدّت لقطةٌ مختومةٌ كلَّ شهرٍ ناقص.
///
/// يعيد استعمال [coverageFor] (إخلاءٌ / `coverage.unknown_before`) و
/// [rollupFor] (لقطةٌ مختومة) وعلامتَي التمهيدِ الساخن (`hotBoot*` /
/// `historyFloor`). لا علَمَ ميزةٍ يُبدَّل هنا.
library;

import '../../data/db/local_db.dart';
import '../../data/sync/coverage_guard.dart'
    show coverageFor, coverageMonths;
import '../../data/sync/db_sync.dart' show getMetaValue;
import '../../data/sync/hot_window_bootstrap.dart'
    show historyFloorKey, hotBootKey, hotBootStartedKey;
import 'rollups_service.dart' show rollupFor;

/// حالةُ إجماليِّ مدى.
enum MoneyTotalKind {
  /// الصفوفُ المحليةُ تغطي المدى، أو كلُّ ثغرةٍ لها لقطةٌ مختومة.
  finalTotal,

  /// شهرٌ مُخلى أو غيرُ معروفٍ أو قبلَ أرضيةِ التاريخ، بلا لقطةٍ تسدّه.
  partial,

  /// تمهيدُ النافذةِ الساخنةِ بدأ ولم يكتمل — المحليُّ ليس برهاناً.
  syncing,
}

class MoneyRangeAssessment {
  const MoneyRangeAssessment({
    required this.kind,
    required this.missingMonths,
  });

  final MoneyTotalKind kind;

  /// الأشهرُ (`YYYY-MM`) التي منعت الرقمَ النهائي.
  final Set<String> missingMonths;

  bool get isFinal => kind == MoneyTotalKind.finalTotal;

  bool get needsFetch => !isFinal;
}

/// عبارةٌ قصيرةٌ مكانَ الرقمِ حين لا يجوز عرضُه نهائياً.
String withheldTotalLabel(MoneyTotalKind kind) =>
    kind == MoneyTotalKind.syncing ? 'جارٍ التحميل' : 'غير مكتمل';

/// الرقمُ المنسَّق إن كان المدى نهائياً، وإلا عبارةُ النقص.
String moneyTotalText(MoneyRangeAssessment assessment, String formattedFinal) =>
    assessment.isFinal ? formattedFinal : withheldTotalLabel(assessment.kind);

/// هل تمهيدُ النافذةِ الساخنةِ ما زال جارياً على هذا الجهاز؟
///
/// الغيابُ (جهازٌ قديمٌ أو اختبارٌ بلا مفاتيح) يعني «ليس قيدَ التمهيد».
bool hotBootInProgress(LocalDb db) {
  try {
    final started =
        '${getMetaValue(db, hotBootStartedKey) ?? ''}'.isNotEmpty;
    final done = '${getMetaValue(db, hotBootKey) ?? ''}'.isNotEmpty;
    return started && !done;
  } catch (_) {
    return false;
  }
}

/// تقييمُ مدىً ماليٍّ (`YYYY-MM`).
///
/// [sealedRollupCoversGaps]: في الأرباح، لقطةٌ مختومةٌ صالحةٌ تُثبت الشهرَ
/// حتى لو غابت صفوفُه. الخزينةُ والكشفُ ودخلُ اليوم لا تمرّر هذا — لقطةُ
/// الأرباحِ لا تحمل تفصيلَ الكاش/التحويل.
MoneyRangeAssessment assessMoneyRange(
  LocalDb db,
  String fromYm,
  String toYm, {
  bool sealedRollupCoversGaps = false,
}) {
  if (fromYm.length < 7 || toYm.length < 7) {
    return const MoneyRangeAssessment(
      kind: MoneyTotalKind.partial,
      missingMonths: {},
    );
  }
  final months = coverageMonths(fromYm, toYm);
  if (months.isEmpty) {
    return const MoneyRangeAssessment(
      kind: MoneyTotalKind.finalTotal,
      missingMonths: {},
    );
  }

  final missing = <String>{...coverageFor(db, fromYm, toYm).missingMonths};

  final floor = '${getMetaValue(db, historyFloorKey) ?? ''}';
  if (floor.length >= 7) {
    final floorYm = floor.substring(0, 7);
    for (final m in months) {
      if (m.compareTo(floorYm) < 0) missing.add(m);
    }
  }

  if (sealedRollupCoversGaps) {
    missing.removeWhere((m) => rollupFor(db, m) != null);
  }

  // أثناءَ التمهيدِ الصفوفُ المحليةُ قد تكون جزءاً من النافذةِ فقط.
  // اللقطةُ المختومةُ وحدَها برهانٌ لا يعتمد على ما وصلَ من السحب.
  if (hotBootInProgress(db)) {
    final unsealed = <String>{
      for (final m in months)
        if (rollupFor(db, m) == null) m,
    };
    if (!sealedRollupCoversGaps || unsealed.isNotEmpty) {
      return MoneyRangeAssessment(
        kind: MoneyTotalKind.syncing,
        missingMonths: {...missing, ...unsealed},
      );
    }
  }

  if (missing.isNotEmpty) {
    return MoneyRangeAssessment(
      kind: MoneyTotalKind.partial,
      missingMonths: missing,
    );
  }
  return const MoneyRangeAssessment(
    kind: MoneyTotalKind.finalTotal,
    missingMonths: {},
  );
}

/// مصروفاتُ شهر: لا تُخلى مع السجلات، فالنقصُ هو التمهيدُ أو ما قبلَ
/// أرضيةِ التاريخ (لم تُجلب بعد).
MoneyRangeAssessment assessExpenseMonth(LocalDb db, String month) {
  if (month.length < 7) {
    return const MoneyRangeAssessment(
      kind: MoneyTotalKind.partial,
      missingMonths: {},
    );
  }
  if (hotBootInProgress(db)) {
    return MoneyRangeAssessment(
      kind: MoneyTotalKind.syncing,
      missingMonths: {month},
    );
  }
  final floor = '${getMetaValue(db, historyFloorKey) ?? ''}';
  if (floor.length >= 7 && month.compareTo(floor.substring(0, 7)) < 0) {
    return MoneyRangeAssessment(
      kind: MoneyTotalKind.partial,
      missingMonths: {month},
    );
  }
  return const MoneyRangeAssessment(
    kind: MoneyTotalKind.finalTotal,
    missingMonths: {},
  );
}

/// ديونٌ مدى الحياة: الجدولُ لا يُخلى، لكنّ التمهيدَ الناقصَ أو سجلَّ
/// إخلاءِ ديونٍ يجعل الإجماليَّ غيرَ نهائي. `unknown_before` خاصٌّ
/// بالسجلاتِ فلا يُسقط دفترَ الديونِ المحليَّ.
MoneyRangeAssessment assessDebtsLifetime(LocalDb db) {
  if (hotBootInProgress(db)) {
    return const MoneyRangeAssessment(
      kind: MoneyTotalKind.syncing,
      missingMonths: {},
    );
  }
  final holes = _evictedDebtMonths(db, null, null);
  if (holes.isNotEmpty) {
    return MoneyRangeAssessment(
      kind: MoneyTotalKind.partial,
      missingMonths: holes,
    );
  }
  return const MoneyRangeAssessment(
    kind: MoneyTotalKind.finalTotal,
    missingMonths: {},
  );
}

/// نطاقُ ديونٍ (`YYYY-MM-DD`). الثغرةُ: إخلاءُ ديونٍ، أو شهرٌ قبلَ أرضيةِ
/// التاريخ، أو تمهيدٌ لم يكتمل.
MoneyRangeAssessment assessDebtsRange(
  LocalDb db,
  String fromYmd,
  String toYmd,
) {
  if (fromYmd.length < 7 || toYmd.length < 7) {
    return const MoneyRangeAssessment(
      kind: MoneyTotalKind.partial,
      missingMonths: {},
    );
  }
  final fromYm = fromYmd.substring(0, 7);
  final toYm = toYmd.substring(0, 7);
  final months = coverageMonths(fromYm, toYm);
  if (hotBootInProgress(db)) {
    return MoneyRangeAssessment(
      kind: MoneyTotalKind.syncing,
      missingMonths: months.toSet(),
    );
  }
  final missing = _evictedDebtMonths(db, fromYm, toYm);
  final floor = '${getMetaValue(db, historyFloorKey) ?? ''}';
  if (floor.length >= 7) {
    final floorYm = floor.substring(0, 7);
    for (final m in months) {
      if (m.compareTo(floorYm) < 0) missing.add(m);
    }
  }
  if (missing.isNotEmpty) {
    return MoneyRangeAssessment(
      kind: MoneyTotalKind.partial,
      missingMonths: missing,
    );
  }
  return const MoneyRangeAssessment(
    kind: MoneyTotalKind.finalTotal,
    missingMonths: {},
  );
}

Set<String> _evictedDebtMonths(LocalDb db, String? fromYm, String? toYm) {
  final out = <String>{};
  try {
    final rows = fromYm == null
        ? db.query(
            "SELECT DISTINCT ym FROM evicted_months WHERE tbl = 'debts'",
          )
        : db.query(
            "SELECT DISTINCT ym FROM evicted_months WHERE tbl = 'debts' "
            'AND ym >= ? AND ym <= ?',
            [fromYm, toYm],
          );
    for (final r in rows) {
      final ym = '${r['ym'] ?? ''}';
      if (ym.length == 7) out.add(ym);
    }
  } catch (_) {}
  return out;
}
