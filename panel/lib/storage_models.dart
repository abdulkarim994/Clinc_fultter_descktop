/// نماذج شاشة التخزين (المرحلة ٣) — تطابق ناتج admin_storage_page.
library;

import 'stats_models.dart' show jInt;
import 'user_models.dart' show jTime;

/// نقطة نموٍّ يومية (لرسم المنحنى).
class GrowthPoint {
  const GrowthPoint(this.day, this.used);
  final DateTime? day;
  final int used;
  factory GrowthPoint.fromJson(Map<String, dynamic> j) =>
      GrowthPoint(jTime(j['day']), jInt(j['used']));
}

/// صف تخزين مستخدم: الحصة والاستهلاك والنمو والتوقّع.
class StorageRow {
  const StorageRow({
    required this.userId,
    required this.email,
    required this.fullName,
    required this.planCode,
    required this.quotaBytes,
    required this.usedBytes,
    required this.fileCount,
    required this.measuredAt,
    required this.dailyRate,
    required this.daysToFull,
    required this.history,
  });

  final String userId, email, fullName, planCode;
  final int quotaBytes, usedBytes, fileCount;
  final DateTime? measuredAt;

  /// بايت/يوم — متوسط النمو ضمن آخر ٣٠ يوماً (0 إن لا تاريخ كافٍ).
  final int dailyRate;

  /// أيام متوقّعة حتى الامتلاء — null إن لا نموّ أو بلا بيانات كافية.
  final int? daysToFull;
  final List<GrowthPoint> history;

  double get ratio =>
      quotaBytes <= 0 ? 0 : (usedBytes / quotaBytes).clamp(0.0, 1.0);

  /// مستوى التحذير: 0 آمن · 1 عند 80٪ · 2 عند 90٪ · 3 ممتلئ 100٪.
  int get warnLevel => ratio >= 1.0
      ? 3
      : ratio >= .9
      ? 2
      : ratio >= .8
      ? 1
      : 0;

  /// هل التخزين متعقَّب فعلاً (بلغ الجهاز)؟ measuredAt غير فارغ.
  bool get isMeasured => measuredAt != null;

  factory StorageRow.fromJson(Map<String, dynamic> j) => StorageRow(
    userId: '${j['user_id'] ?? ''}',
    email: '${j['email'] ?? ''}',
    fullName: '${j['full_name'] ?? ''}'.trim(),
    planCode: '${j['plan_code'] ?? ''}',
    quotaBytes: jInt(j['quota_bytes']),
    usedBytes: jInt(j['used_bytes']),
    fileCount: jInt(j['file_count']),
    measuredAt: jTime(j['measured_at']),
    dailyRate: jInt(j['daily_rate']),
    daysToFull: j['days_to_full'] == null ? null : jInt(j['days_to_full']),
    history: [
      for (final p in (j['history'] as List? ?? const []))
        if (p is Map) GrowthPoint.fromJson(p.cast<String, dynamic>()),
    ],
  );
}
