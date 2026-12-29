/// نماذج إعدادات النظام (المرحلة ٦) — تطابق مفاتيح app_private.config:
/// gate{enforce} · trial{enabled,days} · license{grace_days} · r2{...}.
library;

import 'stats_models.dart' show jInt;

class SystemConfig {
  const SystemConfig({
    required this.enforce,
    required this.trialEnabled,
    required this.trialDays,
    required this.graceDays,
    this.writeGraceDays = 7,
    required this.r2Configured,
    this.appUpdateEnabled = false,
    this.appUpdateVersion = '',
    this.appUpdateUrl = '',
    this.appUpdateNotes = '',
    this.appUpdateForceAll = false,
    this.appMinVersion = '',
  });

  /// بوابة الإجبار — المفتاح الرئيسي: false = النظام خامد (لا حجب).
  final bool enforce;

  /// الفترة التجريبية للحسابات الجديدة.
  final bool trialEnabled;
  final int trialDays;

  /// أيام السماح دون اتصال قبل طلب إعادة التحقق.
  final int graceDays;
  final int writeGraceDays;

  /// هل اعتمادات R2 مضبوطة؟ (لا نكشف الرمز نفسه في الواجهة أبداً.)
  final bool r2Configured;

  /// المرحلة هـ: إعداد «تحديث التطبيق» العام — لافتة تحديثٍ داخل التطبيق.
  final bool appUpdateEnabled;
  final String appUpdateVersion;
  final String appUpdateUrl;
  final String appUpdateNotes;

  /// م196 — «إرسال إشعار التحديث لكل النسخ»: عند التعطيل يظهر الإشعار
  /// فقط للنسخ الأقدم من الإصدار المحدد؛ وعند التفعيل يُرسل للجميع.
  final bool appUpdateForceAll;

  /// م274/و-3 — أدنى نسخةٍ **مدعومة**: من هو أقدمُ منها يُحجَب عن الاستعمال
  /// (لا يُنبَّه). فارغٌ = لا حجبَ إطلاقاً، وهو الافتراض.
  final String appMinVersion;

  factory SystemConfig.fromJson(Map<String, dynamic> j) {
    Map<String, dynamic> sec(String k) =>
        (j[k] as Map?)?.cast<String, dynamic>() ?? const {};
    final gate = sec('gate');
    final trial = sec('trial');
    final lic = sec('license');
    final r2 = sec('r2');
    final upd = sec('app_update');
    return SystemConfig(
      enforce: gate['enforce'] == true,
      trialEnabled: trial['enabled'] == true,
      trialDays: jInt(trial['days']) == 0 ? 14 : jInt(trial['days']),
      graceDays: int.tryParse('${lic['grace_days']}') ?? 7,
      writeGraceDays: int.tryParse('${gate['grace_write_days']}') ?? 7,
      r2Configured:
          r2['configured'] == true ||
          '${r2['account_id'] ?? ''}'.isNotEmpty &&
              '${r2['api_token'] ?? ''}'.isNotEmpty,
      appUpdateEnabled: upd['enabled'] == true,
      appUpdateVersion: '${upd['version'] ?? ''}',
      appUpdateUrl: '${upd['url'] ?? ''}',
      appUpdateNotes: '${upd['notes'] ?? ''}',
      appUpdateForceAll: upd['force_all'] == true,
      appMinVersion: '${upd['min_version'] ?? ''}',
    );
  }
}
