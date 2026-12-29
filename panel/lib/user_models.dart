/// نماذج شاشة إدارة المستخدمين — Dart نقي قابل للاختبار الوحدي.
/// الأشكال تطابق النظام المعتمد حرفياً: صف `admin_users_page` وقوائم
/// دوال 0050 (الأجهزة/الخطط/السجلات).
library;

import 'stats_models.dart' show jInt;

DateTime? jTime(Object? v) =>
    v == null ? null : DateTime.tryParse('$v')?.toLocal();

Map<String, dynamic> _m(Object? v) =>
    (v as Map?)?.cast<String, dynamic>() ?? const {};

/// حالات الاشتراك المخزنة على الخادم وتسمياتها العربية.
const statusLabels = <String, String>{
  'none': 'بلا اشتراك',
  'trial': 'تجريبي',
  'active': 'نشط',
  'expired': 'منتهٍ',
  'frozen': 'مجمَّد',
  'banned': 'محظور',
};

/// صف مستخدم كما يعيده `admin_users_page`.
class UserRow {
  const UserRow({
    required this.userId,
    required this.email,
    required this.fullName,
    required this.createdAt,
    required this.lastLogin,
    required this.lastSeen,
    required this.lastIp,
    required this.appVersion,
    required this.platform,
    required this.status,
    required this.planCode,
    required this.expiresAt,
    required this.trial,
    required this.features,
    required this.storageUsed,
    required this.storageQuota,
    required this.fileCount,
    required this.deviceCount,
    required this.clinics,
    required this.patients,
    required this.xrays,
    this.hasCounts = true,
  });

  final String userId, email, fullName;
  final DateTime? createdAt, lastLogin, lastSeen, expiresAt;
  final String lastIp, appVersion, platform;
  final String status, planCode;
  final bool trial;
  final bool hasCounts;
  final Map<String, dynamic> features;
  final int storageUsed, fileCount, deviceCount, clinics, patients, xrays;

  /// null = بلا حد مخصص (يرث حد الخطة storage_mb).
  final int? storageQuota;

  /// «منتهٍ» فعلياً ولو كانت الحالة المخزنة نشطة — التاريخ هو الحكم.
  bool get isExpired =>
      status == 'expired' ||
      (expiresAt != null &&
          expiresAt!.isBefore(DateTime.now()) &&
          (status == 'active' || status == 'trial'));

  String get statusLabel =>
      isExpired ? 'منتهٍ' : (statusLabels[status] ?? status);

  // ══════════════════════════════════════════════════════════════════
  //  م321 — حدودُ الخطة **الفعّالة** (بلاغُ المالك: «كم مسموح بالخطة»)
  // ══════════════════════════════════════════════════════════════════
  //
  // 🔴 و`features` هنا ليست حدودَ الخطة الخام: الخادمُ يُرجعها من
  // `effective_features(user)` — أي **الخطةُ مدموجةً بتجاوزات الحساب**.
  // فهي الحدُّ الذي يُطبَّق فعلاً، وهو ما يجب أن يُعرض. (مقيسٌ في الإنتاج:
  // حسابٌ على خطةٍ تسمح بخمس عيادات وحدُّه الفعّالُ **اثنتان** بتجاوز.)
  //
  // وnull تعني «لا حدَّ معروف» لا صفراً — حسابٌ بلا اشتراكٍ لا سقفَ له،
  // وعرضُ «0 من 0» يوهم بأنه ممتلئ.

  /// أقصى عياداتٍ مسموحةٌ فعلياً · null = غيرُ معروف.
  int? get maxClinics => _featInt('max_clinics');

  /// أقصى أجهزةٍ مسموحةٌ فعلياً · null = غيرُ معروف.
  int? get maxDevices => _featInt('max_devices');

  /// حدُّ التخزين بالميغابايت فعلياً · null = غيرُ معروف.
  int? get storageMb => _featInt('storage_mb');

  /// حدُّ التخزين بالبايت: التجاوزُ الصريحُ على الحساب يغلب حدَّ الخطة.
  int? get storageLimitBytes =>
      storageQuota ?? (storageMb == null ? null : storageMb! * 1024 * 1024);

  int? _featInt(String k) {
    final v = features[k];
    if (v == null) return null;
    if (v is num) return v.toInt();
    return int.tryParse('$v');
  }

  /// هل للحساب اشتراكٌ أصلاً؟ (بلا خطةٍ ⇒ لا حدودَ تُقاس)
  bool get hasPlan => planCode.isNotEmpty;

  factory UserRow.fromJson(Map<String, dynamic> j) {
    final p = _m(j['presence']);
    final s = _m(j['subscription']);
    final st = _m(j['storage']);
    final c = _m(j['counts']);
    return UserRow(
      userId: '${j['user_id'] ?? ''}',
      email: '${j['email'] ?? ''}',
      fullName: '${j['full_name'] ?? ''}'.trim(),
      createdAt: jTime(j['created_at']),
      lastLogin: jTime(p['last_login']),
      lastSeen: jTime(p['last_seen']),
      lastIp: '${p['last_ip'] ?? ''}',
      appVersion: '${p['app_version'] ?? ''}',
      platform: '${p['platform'] ?? ''}',
      status: '${s['status'] ?? 'none'}',
      planCode: '${s['plan_code'] ?? ''}',
      expiresAt: jTime(s['expires_at']),
      trial: s['trial'] == true,
      features: _m(s['features']),
      storageUsed: jInt(st['used_bytes']),
      storageQuota: st['quota_bytes'] == null ? null : jInt(st['quota_bytes']),
      fileCount: jInt(st['file_count']),
      deviceCount: jInt(j['device_count']),
      hasCounts:
          c['clinics'] != null && c['patients'] != null && c['xrays'] != null,
      clinics: jInt(c['clinics']),
      patients: jInt(c['patients']),
      xrays: jInt(c['xrays']),
    );
  }
}

/// صفحة مستخدمين (total/limit/offset/rows).
class UsersPage {
  const UsersPage({
    required this.total,
    required this.limit,
    required this.offset,
    required this.rows,
  });
  final int total, limit, offset;
  final List<UserRow> rows;

  factory UsersPage.fromJson(Map<String, dynamic> j) => UsersPage(
    total: jInt(j['total']),
    limit: jInt(j['limit']),
    offset: jInt(j['offset']),
    rows: [
      for (final r in (j['rows'] as List? ?? const []))
        if (r is Map) UserRow.fromJson(r.cast<String, dynamic>()),
    ],
  );
}

/// جهاز مرخَّص لمستخدم (جدول devices — يمتلئ مع نداءات verify_license).
class DeviceRow {
  const DeviceRow({
    required this.id,
    required this.deviceId,
    required this.platform,
    required this.model,
    required this.brand,
    required this.osVersion,
    required this.appVersion,
    required this.firstSeen,
    required this.lastSeen,
    required this.lastSync,
    required this.revoked,
  });
  final String id, deviceId, platform, model, brand, osVersion, appVersion;
  final DateTime? firstSeen, lastSeen, lastSync;
  final bool revoked;

  /// عنوان مقروء: العلامة+الطراز أو أحدهما أو معرّف الجهاز.
  String get displayName {
    if (brand.isNotEmpty && model.isNotEmpty) return '$brand $model';
    if (model.isNotEmpty) return model;
    if (brand.isNotEmpty) return brand;
    return deviceId.isEmpty ? '(جهاز)' : deviceId;
  }

  String get statusLabel => revoked ? 'مُبطَل' : 'نشط';

  factory DeviceRow.fromJson(Map<String, dynamic> j) => DeviceRow(
    id: '${j['id'] ?? ''}',
    deviceId: '${j['device_id'] ?? ''}',
    platform: '${j['platform'] ?? ''}',
    model: '${j['model'] ?? ''}',
    brand: '${j['brand'] ?? ''}',
    osVersion: '${j['os_version'] ?? ''}',
    appVersion: '${j['app_version'] ?? ''}',
    firstSeen: jTime(j['first_seen']),
    lastSeen: jTime(j['last_seen']),
    lastSync: jTime(j['last_sync']),
    revoked: j['revoked'] == true,
  );
}

/// خطة اشتراك (admin_list_plans) — التغيير بالكود عبر admin_set_plan.
class PlanRow {
  const PlanRow({
    required this.code,
    required this.name,
    required this.description,
    required this.features,
  });
  final String code, name, description;
  final Map<String, dynamic> features;

  factory PlanRow.fromJson(Map<String, dynamic> j) => PlanRow(
    code: '${j['code'] ?? ''}',
    name: '${j['name'] ?? ''}',
    description: '${j['description'] ?? ''}',
    features: _m(j['features']),
  );
}

/// سطر سجل (إداري أو نشاط) — شكل موحد للعرض.
class LogRow {
  const LogRow({required this.at, required this.title, required this.subtitle});
  final DateTime? at;
  final String title, subtitle;

  /// من admin_user_audit: {at, actor_email, action, detail}.
  factory LogRow.fromAudit(Map<String, dynamic> j) => LogRow(
    at: jTime(j['at']),
    title: '${j['action'] ?? ''}',
    subtitle: '${j['actor_email'] ?? ''}',
  );

  /// من admin_user_activity: {at, action, entity, device_id} — بلا محتوى.
  factory LogRow.fromActivity(Map<String, dynamic> j) => LogRow(
    at: jTime(j['at']),
    title:
        '${j['action'] ?? ''}${(j['entity'] ?? '') == '' ? '' : ' · ${j['entity']}'}',
    subtitle: '${j['device_id'] ?? ''}',
  );
}

/// م192/د — عيادات مستخدمٍ لحوار «العيادات النشطة» (من admin_get_clinics).
class UserClinics {
  const UserClinics({
    required this.clinics,
    required this.active,
    required this.maxClinics,
    required this.extraStorageMb,
    required this.readonly,
  });

  /// كل عيادات الحساب (أسماء — الاسم هو المعرّف في التطبيق).
  final List<String> clinics;

  /// النشطة المختارة حالياً (فارغة = لا اختيار/لا تخفيض).
  final List<String> active;

  /// حد الخطة — null/0 = بلا حد.
  final int maxClinics;

  /// المساحة الإضافية الحالية بالميغابايت (0 = لا إضافية).
  final int extraStorageMb;

  /// القراءة-فقط الفعلية كما يحسمها الخادم الآن.
  final List<String> readonly;

  static List<String> _list(Object? v) => v is List
      ? [
          for (final e in v)
            if ('$e'.trim().isNotEmpty) '$e'.trim(),
        ]
      : const [];

  factory UserClinics.fromJson(Map<dynamic, dynamic> j) => UserClinics(
    clinics: _list(j['clinics']),
    active: _list(j['active_clinics']),
    maxClinics: jInt(j['max_clinics']),
    extraStorageMb: jInt(j['extra_storage_mb']),
    readonly: _list(j['readonly']),
  );
}

/// م194 — حالة جلسة حساب: الحقبة ووقت آخر إبطال والأجهزة مع «التقط الإبطال؟».
/// م197 — حقيقةُ مساحة الحساب: ما بلّغته الأجهزة مقابل إعادة عدّ الصفوف.
///
///  وُلد من بلاغ المالك: «مساحة التخزين عم تطلع آخر شي رفعتهم مو كل صور
///  الحساب». السبب أن `report_my_storage` كتابةٌ مطلقة، فأولُ تبليغٍ من
///  جهازٍ جديد (خريطةُ أحجامه فارغة) يدهس رقم الحساب. اللوحة الآن تُظهر
///  الرقمين جنباً إلى جنب فيُرى الانحراف بالعين لا بالتخمين، ومعهما
///  تفصيلُ الدقيق مقابل المُقدَّر كي لا يُقرأ التقدير قياساً تاماً.
/// م203 — حسابُ موظفٍ كما تراه اللوحة: **بلا أي سرّ**. لا هاشَ كلمة مرور
/// ولا رمزَ استرداد ولا ملح — وجودُ الرمز فقط (`hasRecovery`) وبصمةُ آخر
/// تغييرٍ لكلمة المرور (`pwdAt`) للتشخيص.
class StaffAccount {
  const StaffAccount({
    required this.id,
    required this.username,
    required this.name,
    required this.role,
    required this.active,
    required this.hasRecovery,
    this.pwdAt,
  });

  final String id;
  final String username;
  final String name;
  final String role; // admin | staff
  final bool active;
  final bool hasRecovery;
  final String? pwdAt;

  bool get isAdmin => role == 'admin';

  factory StaffAccount.fromJson(Map<dynamic, dynamic> j) => StaffAccount(
    id: '${j['id'] ?? ''}',
    username: '${j['username'] ?? ''}',
    name: '${j['name'] ?? ''}',
    role: '${j['role'] ?? 'staff'}',
    active: j['active'] != false,
    hasRecovery: j['has_recovery'] == true,
    pwdAt: j['pwd_at'] == null ? null : '${j['pwd_at']}',
  );
}

class StorageTruth {
  const StorageTruth({
    required this.reportedBytes,
    required this.reportedFiles,
    required this.realBytes,
    required this.realFiles,
    required this.exactFiles,
    required this.estimatedFiles,
    required this.quotaBytes,
    this.rowsBytes = 0,
    this.deviceBytes = 0,
  });

  final int reportedBytes, reportedFiles;
  final int realBytes, realFiles;
  final int exactFiles, estimatedFiles;
  final int quotaBytes;

  /// م198 — مكوّنا الرقم: حقيقةُ الصفوف ومجموعُ مساهمات الأجهزة الحيّة.
  /// عرضُهما منفصلين هو ما يجعل الانحراف **قابلاً للتفسير** بدل أن يبقى
  /// رقماً معلَّقاً لا يُعرف من أين جاء.
  final int rowsBytes, deviceBytes;

  factory StorageTruth.fromJson(Map<dynamic, dynamic> j) => StorageTruth(
    reportedBytes: jInt(j['reported_bytes']),
    reportedFiles: jInt(j['reported_files']),
    realBytes: jInt(j['real_bytes']),
    realFiles: jInt(j['real_files']),
    exactFiles: jInt(j['exact_files']),
    estimatedFiles: jInt(j['estimated_files']),
    quotaBytes: jInt(j['quota_bytes']),
    rowsBytes: jInt(j['rows_bytes']),
    deviceBytes: jInt(j['device_bytes']),
  );

  /// فرقٌ يستحق التنبيه: المبلَّغ أقل من المحسوب بأكثر من ٥٪ أو بملفات.
  bool get drifted =>
      realFiles > reportedFiles ||
      (realBytes > 0 && reportedBytes < realBytes - (realBytes ~/ 20));
}

class SessionState {
  const SessionState({
    required this.epoch,
    required this.bumpedAt,
    required this.devices,
  });

  final int epoch;
  final DateTime? bumpedAt;
  final List<SessionDevice> devices;

  factory SessionState.fromJson(Map<dynamic, dynamic> j) => SessionState(
    epoch: jInt(j['epoch']),
    bumpedAt: jTime(j['bumped_at']),
    devices: [
      for (final d in (j['devices'] as List? ?? const []))
        if (d is Map) SessionDevice.fromJson(d),
    ],
  );

  /// أجهزةٌ لم تتصل بعد الإبطال — ما تزال تعمل بجلستها القديمة محلياً.
  List<SessionDevice> get pending => [
    for (final d in devices)
      if (!d.caughtUp) d,
  ];
}

class SessionDevice {
  const SessionDevice({
    required this.deviceId,
    required this.platform,
    required this.lastSeen,
    required this.caughtUp,
  });

  final String deviceId;
  final String platform;
  final DateTime? lastSeen;

  /// هل اتصل هذا الجهاز بعد آخر إبطال (فالتقطه وخرج)؟
  final bool caughtUp;

  factory SessionDevice.fromJson(Map<dynamic, dynamic> j) => SessionDevice(
    deviceId: '${j['device_id'] ?? ''}',
    platform: '${j['platform'] ?? ''}',
    lastSeen: jTime(j['last_seen']),
    caughtUp: j['caught_up'] == true,
  );
}
