/// ============================================================================
///  م87 — تفضيلات القفل: محليّة لكل جهاز لا مُزامَنة
/// ============================================================================
///
///  لماذا محليّة لا في `app.config` المُزامَن
///  ─────────────────────────────────────────
///  «عطِّل القفل» قرارُ **ثقةٍ بجهازٍ بعينه** — حاسوب العيادة المقفول في
///  غرفة الطبيب غير اللوح المتنقّل عند الاستقبال. ولو خُزّن في الإعداد
///  المُزامَن لانتشر «القفل معطَّل» إلى كل الأجهزة، فيُلغى الأمان حيث هو
///  ألزم. والبصمة أصلاً مربوطةٌ بعتاد الجهاز، فلا معنى لمزامنتها.
///
///  فتُخزَّن في `sync_meta` المحلية بمفتاح المالك — نفس مكان مُتحقِّق القفل
///  (م79) ونفس ضماناته: لا تغادر الجهاز، ولا تدخل حمولة المزامنة.
///
///  الافتراضات (م97 — قرار المالك)
///  ──────────────────────────────
///    • قفل الإقلاع: **معطَّل** افتراضاً (الغياب = معطَّل). كان مُفعَّلاً
///      (م87)، وقلبه المالك في م97: القفل خدمةٌ يفعّلها من يريدها، وشرطُ
///      تفعيلها تعيينُ «رمز قفل التطبيق» أولاً (بوابة الإعدادات) — فلا
///      يصل أحدٌ إلى قفلٍ لا مفتاح له.
///    • البصمة: **معطَّلة** افتراضاً، وتفعيلُها مشروطٌ بالرمز نفسه —
///      فالبصمة بوابةُ تسريعٍ فوق الرمز لا بديلاً عنه.
library;

import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;

import '../../data/db/local_db.dart';
import '../../data/sync/db_sync.dart' show getMetaValue, setMetaValue;

const String _kLockOnStartKey = 'auth.lock_on_start';
const String _kBiometricKey = 'auth.biometric_enabled';

String _owner(LocalDb db) => db.getOwnerUid() ?? '';

// المفتاح نفسه الذي يكتبه idle_lock؛ إبقاء القراءة هنا يتجنب اعتماداً
// دائرياً ويحرس التفضيلات حتى لو وصل سجل قديم/مزامن مباشرة.
bool _hasUnlockVerifier(LocalDb db) =>
    '${getMetaValue(db, 'auth.lock_verifier') ?? ''}'.isNotEmpty;

/// هل يبدأ التطبيق مقفلاً على الإقلاع البارد؟ الغياب ⇒ **لا** (م97:
/// معطَّل حتى يفعّله المالك بعد تعيين رمزه).
bool lockOnStartEnabled(LocalDb db) {
  final v = getMetaValue(db, _kLockOnStartKey);
  return v != null && '$v' == '1' && _hasUnlockVerifier(db);
}

void setLockOnStart(LocalDb db, bool enabled) {
  try {
    final effective = enabled && _hasUnlockVerifier(db);
    setMetaValue(db, _kLockOnStartKey, effective ? '1' : '0', _owner(db));
  } catch (_) {/* أفضل جهد */}
}

/// م206 — هل تُطرَح البصمة أصلاً على هذه المنصّة؟ **الكمبيوتر: لا** (قرار
/// المالك: «تفعيل الحماية للبصمة بالكمبيوتر ألغِها، فقط بالرقم حالياً»).
///
/// والقرارُ موضعُه هنا لا في الواجهة: إخفاءُ زرٍّ يترك المفتاحَ المخزَّن
/// نافذاً في المنطق (`idle_lock` كان يقبل البصمةَ وحدها وسيلةَ فتحٍ ويعرضها
/// على الغطاء)، فتبقى الميزةُ عاملةً بلا مقبضٍ يوقفها — وهو بالضبط ما تنهى
/// عنه قاعدةُ المالك: الإنفاذُ في المنطق والواجهةُ مكمِّلة.
bool biometricPlatformSupported() => switch (defaultTargetPlatform) {
  TargetPlatform.android || TargetPlatform.iOS => true,
  _ => false,
};

/// هل فعّل المالك دخول البصمة على هذا الجهاز؟ الغياب ⇒ لا (اختياريّ).
/// وعلى منصّةٍ لا تُطرَح فيها ⇒ لا مهما كان المخزَّن (م206) — فتصير كلُّ
/// القراءات صحيحةً بموضعٍ واحد. والقيمةُ المخزَّنة لا تُمسّ: هاتفُ المالك
/// نفسِه (بقاعدةٍ منقولة) يستعيدها كما كانت.
bool biometricEnabled(LocalDb db) =>
    biometricPlatformSupported() &&
    // م453 — البصمة تسريع فوق القفل عند البدء، لا قفل مستقل بلا شاشة قفل.
    lockOnStartEnabled(db) &&
    '${getMetaValue(db, _kBiometricKey) ?? ''}' == '1';

void setBiometricEnabled(LocalDb db, bool enabled) {
  try {
    // لا تسمح بسجل بصمة وحيد: فعّل قفل البدء أولاً (والواجهة تطلب PIN).
    final effective = enabled && lockOnStartEnabled(db);
    setMetaValue(db, _kBiometricKey, effective ? '1' : '0', _owner(db));
  } catch (_) {/* أفضل جهد */}
}
