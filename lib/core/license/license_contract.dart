/// م370 — **عقدُ الرخصة المشترك** في الطبقة المحايدة.
///
/// نُقل إلى `core/` لأنّ الطبقتَين تحتاجانه: `features/auth/license_service.dart`
/// تُنتجه، و`data/license/license_state.dart` تعرضه للواجهة. وقبل هذا النقل كانت
/// طبقةُ البيانات تستورده **صعوداً** من `features/` — وهي دورةُ اعتمادٍ يمنعها
/// اختبارُ م82 (`m82_phase5_structure_test.dart`).
///
/// 🔴 هذا الملفُّ **بلا أيِّ استيراد** — لا من `data/` ولا من `features/` — وهو
/// شرطُ الحياد الذي يفرضه الاختبار نفسُه.
///
/// وهو نقلٌ خالصٌ بلا تغيير سلوك: الحقولُ والخاصّاتُ كما كانت حرفياً، و
/// `license_service.dart` تُعيد تصديره فيبقى كلُّ مستورديها يعملون بلا تعديل.
library;

/// حالة الاشتراك كما يراها العميل بعد الحسم.
enum LicenseGateResult {
  allowed, // ادخل
  needsActivation, // منتهٍ/بلا اشتراك ⇒ شاشة التفعيل
  frozen, // جمّدته الإدارة
  banned, // حظرته الإدارة
  offlineExpired, // انقطع الاتصال وتجاوزنا فترة السماح
  clockTampered, // رجعت ساعة الجهاز خلف آخر وقت خادمٍ موقَّت
  deviceLimit, // تجاوز عدد الأجهزة المسموح (المرحلة ج) — يقرّره الخادم
  sessionRevoked, // م194 — أبطلت الإدارة الجلسات (ارتفعت حقبة الجلسة)
}

/// لقطة الترخيص المحسومة (للعرض والقرار).
class LicenseSnapshot {
  const LicenseSnapshot({
    required this.result,
    required this.status,
    required this.planCode,
    required this.enforce,
    required this.expiresAt,
    required this.fromCache,
    this.features = const {},
    this.deviceAllowed = true,
  });
  final LicenseGateResult result;
  final String status;
  final String planCode;
  final bool enforce;
  final DateTime? expiresAt;
  final bool fromCache; // حُسمت من التخبئة (بلا اتصال)؟

  /// المزايا الفعّالة من حمولة verify_license (max_clinics/max_devices/…)
  /// — مصدر حدود الواجهة. المرحلة ب تقرأ max_clinics منها.
  final Map<String, Object?> features;

  /// هل عدد أجهزة الحساب ضمن الحد؟ (يحسبه الخادم في verify_license) — م ج.
  final bool deviceAllowed;

  bool get allowed => result == LicenseGateResult.allowed;

  /// م372 — هل يُسمح بالدخول إلى التطبيق **في وضع القراءة** بدل الحجز على
  /// جدار التفعيل؟
  ///
  /// **قرارُ المالك**: بعد انتهاء الاشتراك يبقى **العرضُ والتصديرُ وحفظُ
  /// الصور**، ويتوقّف كلُّ إضافةٍ ورفعٍ وتعديل. وكان الحالُ قبل هذا أنّ
  /// المنتهيَ يُرمى إلى جدار التفعيل **فلا يرى سجلاتِ مرضاه إطلاقاً** — وهو
  /// يخالف القرارَ، ويخالف **رسالةَ الخادم نفسِها** التي تَعِد حرفياً
  /// `renew to sync (read/export remain available)`.
  ///
  /// 🔴 **ولا يشمل الحظرَ ولا التجميد**: قرارُ المالك أنّ `banned`/`frozen`
  /// تعليقٌ **أمنيٌّ** لا يزيله دفعٌ ولا كودٌ صالح — فمن حُجب أمنياً يبقى
  /// محجوباً، ولا يُمنح بابَ قراءةٍ خلفياً. وكذلك تلاعبُ الساعة وحدُّ
  /// الأجهزة وإبطالُ الجلسة: لكلٍّ منها مخرجُه الخاصُّ وجدارُه الخاصّ.
  ///
  /// أي أنّ البابَ مفتوحٌ لحالةٍ **واحدةٍ** فقط: «انتهى/لا اشتراك».
  bool get readOnlyEntry =>
      !allowed && result == LicenseGateResult.needsActivation;

  /// م348 — هل رفعُ صور الأشعة متاح؟ `allow_xray` الصريحةُ `false` وحدَها
  /// توقفه؛ الغيابُ = مسموح (خططٌ قديمةٌ بلا المفتاح لا تتغيّر).
  bool get xrayAllowed => features['allow_xray'] != false;

  /// حد العيادات الفعّال — 0 يعني بلا حدّ (غير معرّف).
  int get maxClinics => int.tryParse('${features['max_clinics'] ?? ''}') ?? 0;

  /// حد الأجهزة الفعّال — 0 يعني بلا حدّ.
  int get maxDevices => int.tryParse('${features['max_devices'] ?? ''}') ?? 0;

  /// م195 — تحذير المساحة **بعد** تفعيلٍ ناجح (لا منع): يحمل
  /// {used, quota, over} أو null. التفعيل نجح والاشتراك فعّال؛ رفعُ الصور
  /// وحده يبقى مصدوداً حتى يحرّر المستخدم مساحة أو يطلب إضافية.
  Map<String, Object?>? get storageOverAfter {
    final v = features['__storage_over_after'];
    return v is Map ? v.cast<String, Object?>() : null;
  }

  /// م192/ب — العيادات النشطة المختارة (فارغة = لم تُختَر/لا تخفيض).
  List<String> get activeClinics {
    final a = features['active_clinics'];
    if (a is! List) return const [];
    return [
      for (final e in a)
        if ('$e'.trim().isNotEmpty) '$e'.trim(),
    ];
  }
}
