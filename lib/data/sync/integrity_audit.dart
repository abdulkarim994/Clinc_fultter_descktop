/// م498 — **حراسةُ سلامةِ اللقطاتِ المختومةِ** (بصمة 0105).
///
/// ## لماذا
/// اللقطةُ المختومةُ بديلُ الحقيقةِ عن أشهرٍ أُخليت صفوفُها: تُقرأ الأرباحُ
/// منها بلا إعادةِ حساب. فتلفُ حمولتِها أو انحرافُ بصمتِها عن الخادمِ يعني
/// **رقماً مالياً خاطئاً بصمت** — أخطرُ من خطأٍ يُرمى. هذه الحراسةُ عيّنةٌ
/// دوريةٌ تقارنُ اللقطاتِ المخزَّنةَ ببصمةِ `month_fingerprints` الخادمية
/// (نفسُ صيغةِ الختم 0105) وبالنسخةِ المنطقيةِ والاتساقِ الداخلي.
///
/// ## عقدُ الأمان
/// لا تكتب شيئاً، ولا ترمي أبداً. تعذّرُ القناةِ أو غيابُها ⇒
/// `available: false` بلا أيِّ إنذارٍ كاذب (فشلٌ آمن) — والإنذارُ فقط حين
/// تُقاس لقطةٌ وتُخالف.
library;

import 'dart:convert';

import '../../core/finance/profits_logic.dart' show kProfitsLogicVersion;
import '../db/local_db.dart';
import '../finance/rollups_service.dart';
import 'context.dart';

/// نوعُ الانحرافِ المكتشَف.
enum IntegrityIssueKind {
  /// اللقطةُ المطلوبةُ غيرُ موجودةٍ أو تعذّرَ فكُّ حمولتِها.
  missingSnapshot,

  /// نسخةُ منطقِ الحسابِ قديمةٌ (اللقطةُ لم تُعَدْ ختمُها بعد ترقيةِ المنطق).
  logicVersion,

  /// بصمةُ الشهرِ المحليةُ لا تطابق بصمةَ الخادمِ (0105).
  fingerprint,

  /// التقريرُ لا يساوي مجموعَ صفوفِ العيادات (فسادٌ داخلي).
  internal,

  /// الشهرُ غائبٌ من ردِّ الخادمِ (نطاقٌ ناقص) — يُنبَّه ولا يُحسم.
  noServerFingerprint,
}

class IntegrityIssue {
  const IntegrityIssue(this.month, this.kind, {this.detail = ''});

  final String month;
  final IntegrityIssueKind kind;
  final String detail;

  @override
  String toString() => '$month:${kind.name}${detail.isEmpty ? '' : '($detail)'}';
}

class IntegrityReport {
  const IntegrityReport({
    required this.checked,
    required this.available,
    required this.issues,
  });

  /// عددُ اللقطاتِ التي فُحصتْ فعلاً.
  final int checked;

  /// هل قِيست البصماتُ الخادمية؟ (false = فشلٌ آمنٌ بلا حكم.)
  final bool available;
  final List<IntegrityIssue> issues;

  bool get ok => available && issues.isEmpty;
}

/// يفحصُ أحدثَ [sample] لقطةٍ مختومةٍ (شهراً شهراً).
///
/// [fingerprints] تُحقَن في الاختبارات؛ وإلا فالنقلُ إن نفّذ
/// [MonthFingerprintsTransport] (الإنتاج: `SupabaseTransport`).
Future<IntegrityReport> auditSealedSnapshots(
  SyncContext ctx, {
  MonthFingerprintsTransport? fingerprints,
  int sample = 3,
}) async {
  final db = ctx.db;
  final months = _sealedMonths(db, sample);
  if (months.isEmpty) {
    return const IntegrityReport(
        checked: 0, available: false, issues: <IntegrityIssue>[]);
  }
  final t = fingerprints ??
      (ctx.transport is MonthFingerprintsTransport
          ? ctx.transport as MonthFingerprintsTransport
          : null);
  if (t == null) {
    return IntegrityReport(
        checked: 0, available: false, issues: const <IntegrityIssue>[]);
  }

  List<Map<String, Object?>> raw;
  try {
    final sorted = [...months]..sort();
    raw = await t.monthFingerprints(sorted.first, sorted.last);
  } catch (_) {
    return IntegrityReport(
        checked: 0, available: false, issues: const <IntegrityIssue>[]);
  }
  if (raw.isEmpty) {
    return IntegrityReport(
        checked: 0, available: false, issues: const <IntegrityIssue>[]);
  }
  final byMonth = <String, Map<String, Object?>>{
    for (final r in raw) '${r['month'] ?? ''}': r,
  };

  final issues = <IntegrityIssue>[];
  for (final month in months) {
    // فكُّ الحمولةِ مباشرةً (لا `rollupFor` التي تُخفي النسخةَ القديمةَ
    // كأنها غائبة) — كي نميّزَ «تلف/غياب» من «نسخةُ منطقٍ قديمة».
    final rollup = _rawRollup(db, month);
    if (rollup == null) {
      issues.add(IntegrityIssue(month, IntegrityIssueKind.missingSnapshot));
      continue;
    }
    if (rollup.logicVersion != kProfitsLogicVersion) {
      issues.add(IntegrityIssue(
        month,
        IntegrityIssueKind.logicVersion,
        detail: '${rollup.logicVersion} != $kProfitsLogicVersion',
      ));
    }
    final server = byMonth[month];
    if (server == null) {
      issues.add(
          IntegrityIssue(month, IntegrityIssueKind.noServerFingerprint));
      continue;
    }
    final sfp = MonthFingerprint.fromMap(server);
    if (!sfp.sameAs(rollup.fingerprint)) {
      issues.add(IntegrityIssue(
        month,
        IntegrityIssueKind.fingerprint,
        detail: 'server=${sfp.rowCount}/${sfp.maxTxid}/'
            '${sfp.amountHash.substring(0, sfp.amountHash.length.clamp(0, 8))}',
      ));
    }
    if (!internallyConsistent(rollup.report, rollup.clinicRows)) {
      issues.add(IntegrityIssue(month, IntegrityIssueKind.internal));
    }
  }
  return IntegrityReport(
      checked: months.length, available: true, issues: issues);
}

MonthlyRollup? _rawRollup(LocalDb db, String month) {
  try {
    final rows = db.query(
      'SELECT payload FROM monthly_rollups WHERE scope = ? AND month = ?',
      ['all', month],
    );
    if (rows.isEmpty) return null;
    final json =
        (jsonDecode('${rows.first['payload']}') as Map).cast<String, Object?>();
    return MonthlyRollup.fromJson(json);
  } catch (_) {
    return null;
  }
}

List<String> _sealedMonths(LocalDb db, int sample) {
  try {
    final rows = db.query(
      'SELECT month FROM monthly_rollups WHERE scope = ? '
      'ORDER BY month DESC LIMIT ?',
      ['all', sample < 1 ? 1 : sample],
    );
    return [for (final r in rows) '${r['month'] ?? ''}']
        .where((m) => m.length == 7)
        .toList();
  } catch (_) {
    return const [];
  }
}
