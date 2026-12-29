/// نماذج إدارة الخطط (المرحلة ٧) — صف الخطة الكامل من admin_plans_page
/// بعدّادات الاستخدام، ومساعِدات قراءة مفاتيح features المعروفة.
///
/// فلسفة المزايا: كل حدود الخطة ومفاتيحها تعيش داخل JSON واحد (features) —
/// إضافة ميزة جديدة لاحقاً لا تتطلب تعديل كود، فقط مفتاحاً جديداً يُحرَّر
/// من محرر «مفاتيح إضافية» في الشاشة ويقرؤه الخادم عبر effective_features.
library;

import 'stats_models.dart' show jInt;

class PlanDetail {
  const PlanDetail({
    required this.id,
    required this.code,
    required this.name,
    required this.description,
    required this.features,
    required this.isActive,
    required this.sort,
    required this.subscribers,
    required this.activeSubscribers,
    required this.codes,
    required this.unusedCodes,
  });

  final String id, code, name, description;
  final Map<String, dynamic> features;
  final bool isActive;
  final int sort;

  /// عدّادات الاستخدام — تحكم عرض الحذف وتنبيهات التعطيل.
  final int subscribers, activeSubscribers, codes, unusedCodes;

  /// المفاتيح المعروفة التي تملك حقولاً مخصصة في المحرر؛ ما عداها يُعرض
  /// ويُحرَّر كمفاتيح JSON إضافية حرة.
  static const knownKeys = {
    'storage_mb',
    'max_clinics',
    'max_devices',
    'allow_xray',
    'reports',
    'sync',
    'backup',
  };

  int get storageMb => jInt(features['storage_mb']);
  int get maxClinics => jInt(features['max_clinics']);
  int get maxDevices => jInt(features['max_devices']);
  bool flag(String k) => features[k] == true;

  /// مستعملة (مشتركون أو أكواد — حتى المستهلكة أثرٌ تدقيقي)؟ الحذف محجوب.
  bool get inUse => subscribers > 0 || codes > 0;

  /// «trial» عمود فقري لتعيين التجريبية — محمية من الحذف وتغيير الرمز.
  bool get isProtected => code == 'trial';

  /// المفاتيح خارج المعروفة — للعرض والتحرير الحر.
  Map<String, dynamic> get extraFeatures => {
    for (final e in features.entries)
      if (!knownKeys.contains(e.key)) e.key: e.value,
  };

  factory PlanDetail.fromJson(Map<String, dynamic> j) => PlanDetail(
    id: '${j['id'] ?? ''}',
    code: '${j['code'] ?? ''}',
    name: '${j['name'] ?? ''}',
    description: '${j['description'] ?? ''}',
    features: (j['features'] as Map?)?.cast<String, dynamic>() ?? const {},
    isActive: j['is_active'] == true,
    sort: jInt(j['sort']),
    subscribers: jInt(j['subscribers']),
    activeSubscribers: jInt(j['active_subscribers']),
    codes: jInt(j['codes']),
    unusedCodes: jInt(j['unused_codes']),
  );
}

/// نتيجة التجديد الذرّي (المرحلة ٨) — ما يعيده admin_renew_subscription،
/// تُجسَّد فوراً في ورقة المستخدم دون إعادة تحميل.
class RenewResult {
  const RenewResult({
    required this.status,
    required this.planCode,
    required this.expiresAt,
  });
  final String status, planCode;
  final DateTime? expiresAt;

  factory RenewResult.fromJson(Map<String, dynamic> j) => RenewResult(
    status: '${j['status'] ?? ''}',
    planCode: '${j['plan_code'] ?? ''}',
    expiresAt: DateTime.tryParse('${j['expires_at'] ?? ''}')?.toLocal(),
  );
}

/// تسمية تخزين مضغوطة بالميغابايت — 0 تعني «غير محدد».
String mbLabel(int mb) {
  if (mb <= 0) return '—';
  if (mb < 1024) return '$mb م.ب';
  final gb = mb / 1024;
  return '${gb.toStringAsFixed(gb == gb.roundToDouble() ? 0 : 1)} غ.ب';
}
