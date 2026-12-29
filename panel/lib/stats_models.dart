/// نماذج عدّادات اللوحة — Dart نقي بلا أي اعتماد على Flutter أو الشبكة،
/// فتُختبر التحويلات وحدياً كما تفعل دوال المنطق في تطبيق العيادة.
///
/// الشكل يطابق **النظام المعتمد على الخادم** (قرار المالك 2026‑08‑05):
/// دالة `admin_monitor_snapshot` + قسم `r2` الذي تلحقه دالة الحافة
/// `admin-monitor` من إعدادات Cloudflare الخاصة.
library;

/// قراءة عدد صحيح متسامحة: jsonb قد يصل int أو num أو نصاً.
int jInt(Object? v) => switch (v) {
  int i => i,
  num n => n.toInt(),
  String s => int.tryParse(s) ?? 0,
  _ => 0,
};

Map<String, dynamic> _sec(Map<String, dynamic> j, String k) =>
    j[k] is Map ? (j[k] as Map).cast<String, dynamic>() : const {};

/// لقطة المراقبة الكاملة — نداء واحد يغذّي اللوحة كلها.
class MonitorSnapshot {
  const MonitorSnapshot({
    this.backup = const BackupHealth(),
    required this.usersTotal,
    required this.activeNow,
    required this.newToday,
    required this.newWeek,
    required this.newMonth,
    required this.banned,
    required this.frozen,
    required this.expiringSoon,
    required this.subsActive,
    required this.subsTrial,
    required this.subsExpired,
    required this.dbBytes,
    required this.dbLimitBytes,
    required this.sbStorageBytes,
    required this.sbStorageObjects,
    required this.sbStorageLimitBytes,
    required this.r2Configured,
    required this.r2Bytes,
    required this.r2Objects,
    required this.r2LimitBytes,
    required this.r2TrackedBytes,
    required this.r2TrackedFiles,
    required this.r2FromFallback,
  });

  final BackupHealth backup;

  // users
  final int usersTotal, activeNow, newToday, newWeek, newMonth;
  final int banned, frozen, expiringSoon;
  // subscriptions
  final int subsActive, subsTrial, subsExpired;
  // db (حصة الخطة المجانية 500MB تعيدها الدالة نفسها)
  final int dbBytes, dbLimitBytes;
  // تخزين سوبابيس (حصة 5GB)
  final int sbStorageBytes, sbStorageObjects, sbStorageLimitBytes;
  // R2 عبر Cloudflare — يتفعّل حين تُضبط الاعتمادات في app_private.config
  final bool r2Configured;
  final int r2Bytes, r2Objects, r2LimitBytes;
  // إجماليات R2 المتعقَّبة داخلياً (storage_usage) — تعمل قبل الربط.
  final int r2TrackedBytes, r2TrackedFiles;
  // true = وصلنا عبر RPC الاحتياطي (دالة الحافة تعذّرت) فقسم r2 غائب.
  final bool r2FromFallback;

  double get dbRatio =>
      dbLimitBytes <= 0 ? 0 : (dbBytes / dbLimitBytes).clamp(0.0, 1.0);
  double get sbStorageRatio => sbStorageLimitBytes <= 0
      ? 0
      : (sbStorageBytes / sbStorageLimitBytes).clamp(0.0, 1.0);
  double get r2Ratio =>
      r2LimitBytes <= 0 ? 0 : (r2Bytes / r2LimitBytes).clamp(0.0, 1.0);

  factory MonitorSnapshot.fromJson(
    Map<String, dynamic> j, {
    bool fromFallback = false,
  }) {
    final users = _sec(j, 'users');
    final subs = _sec(j, 'subscriptions');
    final db = _sec(j, 'db');
    final sb = _sec(j, 'supabase_storage');
    final tot = _sec(j, 'storage_totals');
    final r2 = _sec(j, 'r2');
    return MonitorSnapshot(
      backup: BackupHealth.fromJson(_sec(j, 'backup')),
      usersTotal: jInt(users['total']),
      activeNow: jInt(users['active_now']),
      newToday: jInt(users['new_today']),
      newWeek: jInt(users['new_week']),
      newMonth: jInt(users['new_month']),
      banned: jInt(users['banned']),
      frozen: jInt(users['frozen']),
      expiringSoon: jInt(users['expiring_soon']),
      subsActive: jInt(subs['active']),
      subsTrial: jInt(subs['trial']),
      subsExpired: jInt(subs['expired']),
      dbBytes: jInt(db['size_bytes']),
      dbLimitBytes: jInt(db['limit_bytes']) == 0
          ? 524288000
          : jInt(db['limit_bytes']),
      sbStorageBytes: jInt(sb['used_bytes']),
      sbStorageObjects: jInt(sb['objects']),
      sbStorageLimitBytes: jInt(sb['limit_bytes']) == 0
          ? 5368709120
          : jInt(sb['limit_bytes']),
      r2Configured: r2['configured'] == true,
      r2Bytes: jInt(r2['used_bytes']),
      r2Objects: jInt(r2['objects']),
      r2LimitBytes: jInt(r2['limit_bytes']) == 0
          ? 10737418240
          : jInt(r2['limit_bytes']),
      r2TrackedBytes: jInt(tot['used_bytes']),
      r2TrackedFiles: jInt(tot['file_count']),
      r2FromFallback: fromFallback,
    );
  }
}

/// تنسيق حجمٍ بالبايت إلى نص عربي مقروء — عشرية واحدة تكفي الإدارة.
String humanBytes(int bytes) {
  if (bytes < 1024) return '$bytes ب';
  final kb = bytes / 1024;
  if (kb < 1024) return '${kb.toStringAsFixed(1)} ك.ب';
  final mb = kb / 1024;
  if (mb < 1024) return '${mb.toStringAsFixed(1)} م.ب';
  return '${(mb / 1024).toStringAsFixed(2)} غ.ب';
}

/// وقت الخادم هو مرجع صلاحية النسخة. تصل الحقول فارغة مع خادم أقدم.
class BackupHealth {
  const BackupHealth({
    this.now,
    this.latest,
    this.expires,
    this.format,
    this.includesImages = false,
    this.checked = false,
    this.lastCheck,
    this.checkedArchive,
    this.elapsedMs,
    this.unresolvedLinks,
  });

  final DateTime? now, latest, expires, lastCheck, checkedArchive;
  final int? format, elapsedMs, unresolvedLinks;
  final bool includesImages, checked;

  bool get hasArchive =>
      now != null &&
      latest != null &&
      expires != null &&
      !latest!.isAfter(now!) &&
      expires!.isAfter(latest!);
  bool get expired => hasArchive && !now!.isBefore(expires!);
  bool get overdue =>
      hasArchive && now!.difference(latest!) > const Duration(days: 1);
  bool get hasCheck =>
      now != null &&
      lastCheck != null &&
      checkedArchive != null &&
      !lastCheck!.isAfter(now!) &&
      !checkedArchive!.isAfter(lastCheck!) &&
      elapsedMs != null;

  factory BackupHealth.fromJson(Map<String, dynamic> json) {
    DateTime? date(Object? v) =>
        v is String ? DateTime.tryParse(v)?.toUtc() : null;
    int? count(Object? v) => v is int && v >= 0 ? v : null;
    final latest = _sec(json, 'latest');
    final drill = _sec(json, 'drill');
    return BackupHealth(
      now: date(json['now']),
      latest: date(latest['at']),
      expires: date(latest['expires_at']),
      format: count(latest['format']),
      includesImages: latest['objects'] == true,
      checked: latest['checked'] == true,
      lastCheck: date(drill['at']),
      checkedArchive: date(drill['source_at']),
      elapsedMs: count(drill['elapsed_ms']),
      unresolvedLinks: count(drill['unresolved_links']),
    );
  }
}
