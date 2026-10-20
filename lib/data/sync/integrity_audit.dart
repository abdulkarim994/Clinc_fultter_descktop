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

import '../../core/error_log.dart' show recordError;
import '../../core/finance/profits_logic.dart' show kProfitsLogicVersion;
import '../db/local_db.dart';
import '../finance/rollups_service.dart';
import 'context.dart';
import 'db_sync.dart' show getMetaValue, setMetaValue;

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

/// مفتاحُ آخرِ حراسةٍ ناجحةٍ في `sync_meta` (بوابةُ اليوم).
const String integrityAuditLastKey = 'sync.integrity.last_audit';

/// مفتاحُ آخرِ ما وُجد من انحرافات (JSON) — يقرؤه التشخيص، ويُفرَّغ عند
/// فحصٍ سليم.
const String integrityAuditIssuesKey = 'sync.integrity.last_issues';

/// دوريةُ الحراسة: مرّةٌ يومياً (مع دورةِ الإخلاء/الإقلاع).
const Duration kIntegrityAuditInterval = Duration(days: 1);

/// م498 — **الحراسةُ الدورية**: تُنادى من دورةِ الإخلاءِ (م486) فتُفحصُ
/// اللقطاتُ مرّةً يومياً بلا حجب. تُسجّلُ وقتَ الفحصِ الناجحِ ونتيجتَه في
/// `sync_meta`، وعند وجود انحرافٍ تُضافُ إلى `errors.log` (يرفعها م331 إلى
/// الخادم) فيعلم المالكُ بتلفٍ/انحرافٍ مبكراً بدل أن يكتشفه عند الحاجة.
///
/// فشلُ القناة (`available=false`) **لا يُسجَّل** كي تُعاد المحاولةُ في
/// التشغيل التالي، ولا يُنتج إنذاراً كاذباً.
Future<IntegrityReport?> maybeAuditIntegrity(
  SyncContext ctx, {
  DateTime? now,
  Duration every = kIntegrityAuditInterval,
  MonthFingerprintsTransport? fingerprints,
  int sample = 3,
}) async {
  final db = ctx.db;
  final t = now ?? DateTime.now();
  final last = int.tryParse('${getMetaValue(db, integrityAuditLastKey) ?? ''}') ?? 0;
  if (last > 0 && t.millisecondsSinceEpoch - last < every.inMilliseconds) {
    return null;
  }
  final rep = await auditSealedSnapshots(ctx,
      fingerprints: fingerprints, sample: sample);
  if (!rep.available) return rep;
  setMetaValue(db, integrityAuditLastKey, '${t.millisecondsSinceEpoch}');
  if (rep.issues.isEmpty) {
    setMetaValue(db, integrityAuditIssuesKey, '');
    return rep;
  }
  final payload = [
    for (final i in rep.issues)
      {'month': i.month, 'kind': i.kind.name, 'detail': i.detail},
  ];
  setMetaValue(db, integrityAuditIssuesKey, jsonEncode(payload));
  recordError(
    StateError('integrity audit: ${rep.issues.map((i) => i.toString()).join(' · ')}'),
    null,
    context: 'م498 حراسة اللقطات',
  );
  return rep;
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
