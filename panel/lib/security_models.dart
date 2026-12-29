/// نماذج التقرير الأمني (المرحلة ١٠) — ما تعيده admin_security_audit:
/// فحوصٌ خضراء/حمراء + لقطة وضعٍ (posture) تُبرز حالة الإجبار والمحجوبين.
library;

import 'stats_models.dart' show jInt;

class SecurityCheck {
  const SecurityCheck({
    required this.key,
    required this.ok,
    required this.detail,
  });
  final String key;
  final bool ok;
  final String detail;

  /// تسمية عربية للفحص — وإلا المفتاح الخام (يتحمّل فحوصاً مستقبلية).
  String get label =>
      const {
        'rls_all_tables': 'حماية الصفوف (RLS) على كل الجداول',
        'definer_search_path': 'تثبيت مسار البحث لكل الدوال المرتفعة',
        'audit_append_only': 'سجل التدقيق غير قابل للعبث (إلحاق فقط)',
        'codes_hashed': 'الأكواد مخزَّنة مجزَّأة لا نصّاً',
        'activate_rate_limited': 'تقييد معدّل محاولات التفعيل',
        'admins_present': 'وجود حسابات إدارة',
        'offline_grace': 'فترة سماح دون اتصال مضبوطة',
      }[key] ??
      key;

  factory SecurityCheck.fromJson(Map<String, dynamic> j) => SecurityCheck(
    key: '${j['key'] ?? ''}',
    ok: j['ok'] == true,
    detail: '${j['detail'] ?? ''}',
  );
}

class SecurityReport {
  const SecurityReport({
    required this.checks,
    required this.enforce,
    required this.trialEnabled,
    required this.graceDays,
    required this.admins,
    required this.gatedUsers,
    required this.rateLimitRows,
    this.enforceStorage = false,
    this.enforceClinics = false,
    this.enforceDevices = false,
    this.storageOverUsers = 0,
    this.clinicsOverUsers = 0,
    this.devicesOverUsers = 0,
  });

  final List<SecurityCheck> checks;
  final bool enforce, trialEnabled;
  final int graceDays, admins, gatedUsers, rateLimitRows;

  // المرحلة «و»: أعلام الإجبار الفرعية + أعداد المتأثّرين لكلٍّ منها.
  final bool enforceStorage, enforceClinics, enforceDevices;
  final int storageOverUsers, clinicsOverUsers, devicesOverUsers;

  int get passed => checks.where((c) => c.ok).length;
  int get total => checks.length;
  bool get allGreen => checks.isNotEmpty && passed == total;

  factory SecurityReport.fromJson(Map<String, dynamic> j) {
    final p = (j['posture'] as Map?)?.cast<String, dynamic>() ?? const {};
    return SecurityReport(
      checks: [
        for (final c in (j['checks'] as List? ?? const []))
          if (c is Map) SecurityCheck.fromJson(c.cast<String, dynamic>()),
      ],
      enforce: p['enforce'] == true,
      trialEnabled: p['trial_enabled'] == true,
      graceDays: jInt(p['grace_days']),
      admins: jInt(p['admins']),
      gatedUsers: jInt(p['gated_users']),
      rateLimitRows: jInt(p['rate_limit_rows']),
      enforceStorage: p['enforce_storage'] == true,
      enforceClinics: p['enforce_clinics'] == true,
      enforceDevices: p['enforce_devices'] == true,
      storageOverUsers: jInt(p['storage_over_users']),
      clinicsOverUsers: jInt(p['clinics_over_users']),
      devicesOverUsers: jInt(p['devices_over_users']),
    );
  }
}
