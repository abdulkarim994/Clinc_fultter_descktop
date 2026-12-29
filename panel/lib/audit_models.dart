/// نماذج سجل العمليات الشامل (المرحلة ٩) — صف admin_audit مع تسمية عربية
/// للفعل وأيقونته وفئته، وتفاصيل قبل/بعد الخام للعرض في حوار.
library;

import 'user_models.dart' show jTime;

/// فئة الفعل — تلوّن الرقاقة وتجمع المرشّحات.
enum AuditCategory {
  subscription,
  status,
  limits,
  codes,
  comms,
  system,
  danger,
}

class AuditEntry {
  const AuditEntry({
    required this.id,
    required this.at,
    required this.actorEmail,
    required this.action,
    required this.targetEmail,
    required this.detail,
  });

  final int id;
  final DateTime? at;
  final String actorEmail, action, targetEmail;
  final Map<String, dynamic> detail;

  factory AuditEntry.fromJson(Map<String, dynamic> j) => AuditEntry(
    id: (j['id'] as num?)?.toInt() ?? 0,
    at: jTime(j['at']),
    actorEmail: '${j['actor_email'] ?? ''}',
    action: '${j['action'] ?? ''}',
    targetEmail: '${j['target_email'] ?? ''}',
    detail: (j['detail'] as Map?)?.cast<String, dynamic>() ?? const {},
  );

  /// تسمية عربية لكل فعل معروف — وإلا الفعل الخام (سجلّ يتوسّع بلا كسر).
  String get label => _meta[action]?.$1 ?? action;
  AuditCategory get category => _meta[action]?.$2 ?? AuditCategory.system;

  /// هل للتفاصيل صورة قبل/بعد؟ (عمليات upsert/renew تحفظها.)
  bool get hasBeforeAfter =>
      detail.containsKey('before') || detail.containsKey('after');
}

/// خريطة الأفعال ⇒ (تسمية عربية، فئة). المفاتيح مطابقة لقيم action على
/// الخادم عبر كل الهجرات (0049–0056).
const Map<String, (String, AuditCategory)> _meta = {
  // الاشتراك
  'set_plan': ('تغيير الخطة', AuditCategory.subscription),
  'set_expiry': ('تعديل الانتهاء', AuditCategory.subscription),
  'renew': ('تجديد/ترقية', AuditCategory.subscription),
  'reset_license': ('إعادة تعيين الترخيص', AuditCategory.subscription),
  'transfer': ('نقل الترخيص', AuditCategory.subscription),
  'transfer_license': ('نقل الترخيص', AuditCategory.subscription),
  // الحالة
  'set_status': ('تغيير الحالة', AuditCategory.status),
  // الحدود
  'set_features': ('تعديل الحدود', AuditCategory.limits),
  'set_storage_quota': ('حد التخزين', AuditCategory.limits),
  // الأكواد
  'codes_generated': ('توليد أكواد', AuditCategory.codes),
  'code_activated': ('تفعيل كود', AuditCategory.codes),
  'code_revoked': ('إبطال كود', AuditCategory.codes),
  // الخطط
  'plan_create': ('إنشاء خطة', AuditCategory.system),
  'plan_update': ('تعديل خطة', AuditCategory.system),
  'plan_copy': ('نسخ خطة', AuditCategory.system),
  'plan_delete': ('حذف خطة', AuditCategory.system),
  // النظام
  'set_config': ('تغيير إعداد', AuditCategory.system),
  // التواصل
  'send_notification': ('إرسال إشعار', AuditCategory.comms),
  // الخطر
  'delete_account': ('حذف حساب', AuditCategory.danger),
  'hard_logout': ('خروج إجباري', AuditCategory.danger),
  'revoke_device': ('إبطال جهاز', AuditCategory.danger),
};

/// تسمية الفئة العربية — لرقاقات المرشّح.
String auditCategoryLabel(AuditCategory c) => switch (c) {
  AuditCategory.subscription => 'الاشتراك',
  AuditCategory.status => 'الحالة',
  AuditCategory.limits => 'الحدود',
  AuditCategory.codes => 'الأكواد',
  AuditCategory.comms => 'التواصل',
  AuditCategory.system => 'النظام',
  AuditCategory.danger => 'الخطر',
};

/// صفحة سجل مرقَّمة — total للتحميل التدريجي.
class AuditPage {
  const AuditPage({required this.total, required this.rows});
  final int total;
  final List<AuditEntry> rows;

  factory AuditPage.fromJson(Map<String, dynamic> j) => AuditPage(
    total: (j['total'] as num?)?.toInt() ?? 0,
    rows: [
      for (final r in (j['rows'] as List? ?? const []))
        if (r is Map) AuditEntry.fromJson(r.cast<String, dynamic>()),
    ],
  );
}
