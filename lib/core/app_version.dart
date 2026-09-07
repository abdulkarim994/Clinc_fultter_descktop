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

import 'app_build.dart' show kAppStage, kAppBuildDate, kBuildDateDefine;

/// النسخة المقروءة من الحزمة (تُملأ في الإقلاع). فارغةٌ قبل التهيئة أو في
/// الاختبارات — والقارئ يسقط إلى [kAppStage] فلا يتغيّر سلوك الاختبارات.
String _installed = '';

/// م387 — 🔴 **القيمةُ التي تُقال حين لا تُعرف النسخةُ الحقيقية.**
///
/// ## بلاغُ المالك والقياس
///
/// رأى في لوحته أجهزةً تقول `v78` فسأل: «لازم تعرض رقمَ النسخة الحقيقيّ».
/// وقياسُ الخادم (2026-09-07): **66 جهازاً** تقول `v78`، وأربعةٌ اتّصلت
/// حديثاً تقول أرقامَها الحقيقية. ⇒ المسارُ سليمٌ (م355/ج · بناء 2298)،
/// **والعطبُ في قيمةِ الاحتياط**.
///
/// ## ولماذا قيمةٌ مستقلّةٌ لا [kAppStage]
///
/// 🔴 **تصحيحُ خطأٍ منّي**: غيّرتُ `kAppStage` نفسَه أوّلاً — فأسقط اختبارَ
/// م78 الذي يشترط صيغتَه `^v\d+$`. والسببُ أنّ لذلك الثابتِ **وظيفتَين**:
///   ① لصيقةُ «بطاقةِ هويّة البناء» في الإعدادات (`appBuildLabel`).
///   ② والاحتياطُ حين تتعذّر قراءةُ النسخة.
/// وخلطُهما هو الخطأ. ⇒ ① تبقى له، و② تصير لهذا الثابتِ المستقلّ.
///
/// وقيمتُه تعترف بالجهل: فرقمٌ **يبدو حقيقياً ومحدَّداً** يجعل المالكَ يقرأ
/// «هذا الجهاز على نسخةٍ قديمة» ويبني عليه قراراً، وهو في الحقيقة **لم
/// يُبلّغ شيئاً**. و«غيرُ معروف» تدفعه إلى فحصِ الجهاز لا إلى تحديثِ جهازٍ
/// قد يكون محدَّثاً سلفاً.
///
/// 🔴 وقاعدةُ المشروع: **قيمةٌ تكذب أسوأُ من قيمةٍ تعترف بالجهل** — وترويسةُ
/// `app_build.dart` نفسُها تقول إنّ رقماً متجمّداً «يقلب الأداةَ التشخيصيةَ
/// إلى مصدرِ تضليل».
const String kUnknownAppVersion = '(غير معروف)';

/// النسخة الحقيقية المثبَّتة، أو [kUnknownAppVersion] إن لم تُقرأ.
String get appVersion =>
    _installed.isEmpty ? kUnknownAppVersion : _installed;

/// هل قُرئت النسخة الحقيقية فعلاً؟ (للتشخيص لا للسلوك)
bool get appVersionIsReal => _installed.isNotEmpty;

/// م206 — زمنُ الحزمة المقروء من نظام التشغيل: `updateTime` (آخرُ كتابةٍ
/// لملف التنصيب) وإلا `installTime`. أندرويد يعطيه من مدير الحزم،
/// وويندوز من طوابع ملف التنفيذ نفسه. فارغٌ قبل التهيئة وفي الاختبارات.
DateTime? _pkgBuiltAt;

/// م206 — من أين جاء تاريخ البناء المعروض؟ للصدق في التسمية لا للسلوك:
/// تعريفُ الترجمة تاريخُ بناءٍ حقيقي، وزمنُ الحزمة تاريخُ تنصيب.
enum BuildDateSource { define, pkg, frozen }

BuildDateSource get appBuildDateSource => kBuildDateDefine.trim().isNotEmpty
    ? BuildDateSource.define
    : (_pkgBuiltAt != null ? BuildDateSource.pkg : BuildDateSource.frozen);

/// م206 — تاريخ البناء المعروض، متدرّجاً: تعريفُ الترجمة ← زمنُ الحزمة ←
/// الثابتُ المجمَّد. فلا يبقى الحقلُ كاذباً على أي منصّة.
String get appBuildDate => switch (appBuildDateSource) {
  BuildDateSource.define => kBuildDateDefine.trim(),
  BuildDateSource.pkg => _ymd(_pkgBuiltAt!),
  BuildDateSource.frozen => kAppBuildDate,
};

/// م206 — تسميةُ الحقل تتبع مصدرَه: «تاريخ البناء» حين نعرفه حقاً، و«تاريخ
/// التنصيب» حين نستدلّ عليه من ملف الحزمة — فلا نسمّي استدلالاً يقيناً.
String get appBuildDateLabel =>
    appBuildDateSource == BuildDateSource.pkg ? 'تاريخ التنصيب' : 'تاريخ البناء';

String _two(int n) => n < 10 ? '0$n' : '$n';

String _ymd(DateTime d) {
  final l = d.toLocal();
  return '${l.year}-${_two(l.month)}-${_two(l.day)}';
}

/// يقرأ النسخة من حزمة التنصيب. أفضل جهد: أي فشلٍ يُبقي السقوط الآمن.
/// يُنادى مرةً في الإقلاع قبل بناء الواجهة.
Future<void> initAppVersion() async {
  try {
    final info = await PackageInfo.fromPlatform();
    final v = info.version.trim();
    if (v.isNotEmpty) _installed = v;
    _pkgBuiltAt = info.updateTime ?? info.installTime;
  } catch (_) {
    /* منصّةٌ بلا قناة (اختبارات) — يبقى kAppStage */
  }
}

/// للاختبارات: ضبط النسخة يدوياً.
void setAppVersionForTest(String v) => _installed = v.trim();

/// للاختبارات: ضبط زمن الحزمة يدوياً (تمريرُ `null` يعيد الحالة البدئية).
void setPkgBuiltAtForTest(DateTime? at) => _pkgBuiltAt = at;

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
/// م206 — والتاريخُ صار حقيقياً هو أيضاً (كان `kAppBuildDate` المجمَّد).
String get appVersionLabel => '$appVersion • $appBuildDate';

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

/// ═══════════════════════════════════════════════════════════════════════
///  م273/و-3 — الحدُّ الأدنى المُلزِم للنسخة: **حجبٌ لا تنبيه**
/// ═══════════════════════════════════════════════════════════════════════
///
/// `shouldShowUpdate` أعلاه **إشعارٌ يُغلَق بنقرة**. وهو كافٍ لإصدارٍ
/// جديدٍ فيه تحسينات، وغيرُ كافٍ حين تتغيّر صيغةُ بياناتٍ أو يُسدُّ ثغرةٌ
/// أمنية: نسخةٌ قديمةٌ تظلّ تكتب على الخادم بصيغةٍ لم تعد مفهومة.
///
/// فهذا الحدُّ يمنع **الاستعمال** لا يُنبّه فقط. وقناتُه هي نفسُها
/// (`app_update` في إعدادات الخادم) بحقلٍ إضافيّ: `min_version`.
///
/// ## 🔴 قاعدةُ الأمان: الفشلُ يفتح لا يُغلق
///
/// حجبُ الاستعمال أخطرُ من عدمِه: عيادةٌ لا تفتح تطبيقَها لا تعمل. فأيُّ
/// شكٍّ يُفسَّر لصالح المستخدم:
///   • تعذّر جلبُ الإعداد (أوفلاين · خادمٌ متوقّف · خطأُ شبكة) ⇒ **لا حجب**.
///   • `min_version` غائبةٌ أو فارغةٌ أو غيرُ مفهومة ⇒ **لا حجب**.
///   • النسخةُ المحلية غيرُ مفهومة ⇒ **لا حجب** (لا نُعاقب على شكلٍ لم نفهمه).
/// ولا يُشترط `enabled`: هو مفتاحُ **الإشعار**، وخلطُهما يجعل إطفاءَ
/// تنبيهٍ مزعجٍ يرفع حاجزَ أمانٍ بلا قصد.
bool _hasDigit(String s) => RegExp(r'\d').hasMatch(s);

bool blockedByMinVersion({
  required Map<String, Object?> update,
  required String current,
}) {
  final raw = '${update['min_version'] ?? ''}'.trim();
  // 🔴 `_parts` **لا تُرجع فارغاً لنصٍّ بلا أرقام**: تُرجع `[0]` (كلُّ
  // مقطعٍ بلا رقمٍ يصير صفراً). فاختبارُ الفراغ وحدَه كان يحجب نسخةً
  // نصُّها غيرُ مفهوم — أسقطه اختبارٌ كتبتُه للحالة نفسِها. فالفحصُ على
  // **وجود رقمٍ أصلاً**: ما لا رقمَ فيه ليس نسخةً نقارن بها.
  if (!_hasDigit(raw) || !_hasDigit(current)) return false;
  return compareAppVersions(current, raw) < 0;
}
