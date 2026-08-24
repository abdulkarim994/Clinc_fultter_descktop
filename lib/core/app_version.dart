/// م196 — نسخة التطبيق **الحقيقية المثبَّتة** ومقارنة الإصدارات الدلالية.
///
///  العلّة (بلاغ المالك): سطر «نسخة التطبيق» في «حول التطبيق» كان يعرض
///  `kAppStage` — ثابتاً يُحدَّث يدوياً فتجمّد على `v78` بينما المستخدم على
///  بناءٍ أحدث. وترويسة app_build.dart تصرّح بغرض الحقل: أن يتأكد المالك أن
///  كل أجهزته على النسخة نفسها. رقمٌ متجمّد يقلب الأداة التشخيصية إلى مصدر
///  تضليل — والأسوأ أن **نظام إشعار التحديث** كان يقارن به.
///
///  الحل: `package_info_plus` يقرأ النسخة من حزمة التنصيب نفسها — أندرويد
///  وويندوز بالمنطق ذاته، بلا أي تعديل على خط بناء الويندوز (الرقم يأتي من
///  `--build-name` الذي يمرّره السكربت/الـworkflow أصلاً).
///
///  والمقارنة **دلالية جزءاً-جزءاً** لا نصية: `1.2.10` أحدث من `1.2.9`
///  (المقارنة النصية تقلبها لأن '1' < '9').
library;

import 'package:package_info_plus/package_info_plus.dart';

import 'app_build.dart' show kAppStage, kAppBuildDate;

/// النسخة المقروءة من الحزمة (تُملأ في الإقلاع). فارغةٌ قبل التهيئة أو في
/// الاختبارات — والقارئ يسقط إلى [kAppStage] فلا يتغيّر سلوك الاختبارات.
String _installed = '';

/// النسخة الحقيقية المثبَّتة، أو [kAppStage] إن لم تُقرأ بعد.
String get appVersion => _installed.isEmpty ? kAppStage : _installed;

/// هل قُرئت النسخة الحقيقية فعلاً؟ (للتشخيص لا للسلوك)
bool get appVersionIsReal => _installed.isNotEmpty;

/// يقرأ النسخة من حزمة التنصيب. أفضل جهد: أي فشلٍ يُبقي السقوط الآمن.
/// يُنادى مرةً في الإقلاع قبل بناء الواجهة.
Future<void> initAppVersion() async {
  try {
    final info = await PackageInfo.fromPlatform();
    final v = info.version.trim();
    if (v.isNotEmpty) _installed = v;
  } catch (_) {
    /* منصّةٌ بلا قناة (اختبارات) — يبقى kAppStage */
  }
}

/// للاختبارات: ضبط النسخة يدوياً.
void setAppVersionForTest(String v) => _installed = v.trim();

/// م196 — مقارنة إصدارات **دلالية**: تعيد سالباً إن كان [a] أقدم من [b]،
/// صفراً إن تساويا، وموجباً إن كان [a] أحدث.
///
/// تتحمّل: بادئة `v` (v78) · لواحق البناء (`1.2.6+14` و`1.2.6-beta`) ·
/// أعداداً مختلفة من الأجزاء (`1.2` مقابل `1.2.0` متساويان) · ومقاطع غير
/// رقمية (تُهمَل بدل أن تُفسد الحكم).
int compareAppVersions(String a, String b) {
  final pa = _parts(a);
  final pb = _parts(b);
  final n = pa.length > pb.length ? pa.length : pb.length;
  for (var i = 0; i < n; i++) {
    final x = i < pa.length ? pa[i] : 0;
    final y = i < pb.length ? pb[i] : 0;
    if (x != y) return x < y ? -1 : 1;
  }
  return 0;
}

List<int> _parts(String raw) {
  var s = raw.trim();
  if (s.isEmpty) return const [];
  // أسقط بادئة v/V ولاحقة البناء أو ما بعد شَرطة.
  if (s.startsWith('v') || s.startsWith('V')) s = s.substring(1);
  final plus = s.indexOf('+');
  if (plus >= 0) s = s.substring(0, plus);
  final dash = s.indexOf('-');
  if (dash >= 0) s = s.substring(0, dash);
  final out = <int>[];
  for (final seg in s.split('.')) {
    final digits = RegExp(r'\d+').firstMatch(seg)?.group(0);
    out.add(digits == null ? 0 : (int.tryParse(digits) ?? 0));
  }
  // اقطع الأصفار الذيلية كي يتساوى «1.2» و«1.2.0».
  while (out.length > 1 && out.last == 0) {
    out.removeLast();
  }
  return out;
}

/// م196 — لافتة «حول التطبيق»: النسخة الحقيقية + تاريخ البناء.
String get appVersionLabel => '$appVersion • $kAppBuildDate';

/// م196 — هل يجب إظهار إشعار تحديثٍ للنسخة الحالية؟
///
///   • `enabled = false` ⇒ لا إشعار مهما كان.
///   • `target` فارغة ⇒ لا إشعار (لا شيء نقارن به).
///   • `forceAll = true` ⇒ إشعارٌ لكل النسخ (رسالةٌ مهمة لا مجرد تنبيه
///     بإصدارٍ جديد) — قرار المالك.
///   • غير ذلك ⇒ إشعارٌ **فقط** إن كانت النسخة الحالية أقدم من المستهدفة.
bool shouldShowUpdate({
  required bool enabled,
  required String target,
  required String current,
  bool forceAll = false,
}) {
  if (!enabled) return false;
  if (target.trim().isEmpty) return false;
  if (forceAll) return true;
  return compareAppVersions(current, target) < 0;
}
