/// م192/ب — حسم وصول العيادات: النشطة والقراءة-فقط عند تخفيض الخطة.
///
///  القرار كله من حقيقتين محليتين (بلا شبكة):
///   ١) آخر حمولة ترخيصٍ مخبَّأة (metadata: license.cache) — منها الحدّ
///      max_clinics والقائمة النشطة active_clinics (تصل ضمن features لأنها
///      تعيش في limits_override على الخادم).
///   ٢) قائمة عيادات الحساب من الإعدادات المُركَّبة (app.config → clinics).
///
///  الدلالة (مطابقة لحارس الخادم clinic_readonly_set حرفياً):
///   • لا حدّ موجب، أو العدد ضمن الحد ⇒ لا قراءة-فقط إطلاقاً (القائمة
///     النشطة تُتجاهَل — ترقيةُ الخطة تعيد كل شيء للكتابة تلقائياً).
///   • العدد فوق الحد وقائمةٌ نشطة صالحة ⇒ الزائد قراءةٌ فقط.
///   • العدد فوق الحد بلا قائمةٍ صالحة ⇒ [needsPick]: البوابة تُلزم
///     المستخدم بالاختيار قبل الدخول.
///
///  يعيش في طبقة البيانات عمداً: BaseRepository (منفذ الكتابة الوحيد)
///  يستعمله للصدّ الفعلي، والواجهات (هاتف + سطح مكتب) للعرض.
library;

import 'dart:convert';

import '../db/local_db.dart';
import '../repositories/settings_repository.dart';

/// لقطة وصول العيادات المحسومة.
class ClinicAccess {
  const ClinicAccess({
    required this.maxClinics,
    required this.activeClinics,
    required this.allClinics,
    this.subscriptionExpired = false,
    this.untilExpiry,
  });

  /// م372 — الاشتراكُ منتهٍ والإجبارُ مُشغَّل ⇒ **الحسابُ كلُّه قراءةٌ فقط**.
  ///
  /// وضِعت هنا لا في نظامٍ موازٍ عمداً: أربعةَ عشرَ موضعاً في الواجهة
  /// وحارسا طبقةِ البيانات كلُّهم يسألون سؤالاً واحداً — `isReadonly(clinic)`.
  /// فجعلُ الانتهاءِ يعني «كلُّ العيادات قراءةً فقط» يجعلهم يعملون جميعاً
  /// **بلا لمسِ واحدٍ منهم**. ولو بنينا وضعَ قراءةٍ ثانياً لتفرّق النظامان:
  /// يُصلَح أحدُهما يوماً ويُنسى الآخر (درسُ المشروع: أصلحتَ نسخةً فابحث عن
  /// نظيرها فوراً).
  final bool subscriptionExpired;
  final Duration? untilExpiry;

  /// حد الخطة — 0 يعني بلا حدّ.
  final int maxClinics;

  /// القائمة النشطة المختارة (قد تكون فارغة = لم تُختَر بعد).
  final List<String> activeClinics;

  /// كل عيادات الحساب من الإعدادات.
  final List<String> allClinics;

  /// هل عدد العيادات يتجاوز الحد الموجب؟
  bool get overLimit => maxClinics > 0 && allClinics.length > maxClinics;

  /// ══ م323 — القائمةُ النشطةُ **بلا تكرار** ══
  ///
  /// كلُّ حسابٍ للسعة يقوم على **عددِ العيادات النشطة**، لا على طولِ القائمة
  /// التي تصفها. والفرقُ بينهما ليس نظرياً: تكرارُ اسمٍ في `active_clinics`
  /// يجعل عيادةً واحدةً تستهلك **خانتين** ⇒ `remainingSlots` يُرجع صفراً
  /// والخطةُ فيها خانةٌ حرّةٌ فعلاً ⇒ `needsPick` كاذبةٌ فلا تُعرض نافذةُ
  /// الاختيار ⇒ **المالكُ يدفع ثمنَ عيادتين، يكتب في واحدة، ولا بابَ له**.
  /// وهو نقضُ قاعدة «حجبٌ بلا مخرجٍ ممنوع» بعطلِ بياناتٍ لا بقرار.
  ///
  /// 🔴 **ولماذا هنا لا في [clinicAccessOf] وحدَها**: الصفُّ المُطهَّر عند
  /// القراءة يحمي المسارَ الحقيقيَّ فقط، وهذه الحالةُ تُبنى أيضاً باستدعاءٍ
  /// مباشرٍ للصانع (الاختباراتُ · لوحةُ التحكّم · أيُّ منفذٍ يأتي غداً).
  /// فالثابتُ يُصان **في النوع** لا في نقطةِ دخولٍ واحدة.
  ///
  /// و`Set` الحرفيّ في دارت يحفظ ترتيبَ الإدخال، فقاعدةُ «أوّلُ `max`
  /// بترتيبِ الحساب» (م318) تبقى كما هي حرفياً.
  ///
  /// والمسارُ المشروعُ لا يُنتج تكراراً أصلاً — `set_active_clinics` و
  /// `admin_set_active_clinics` (0068) يُطهّران بـ`jsonb_agg(distinct …)` —
  /// فهذا صدٌّ لحالةٍ تالفةٍ تصل من تحريرِ `limits_override` مباشرةً.
  List<String> get _distinctActive => <String>{...activeClinics}.toList();

  /// هل القائمة النشطة صالحة؟ (غير فارغة، ضمن الحد، وكلها عيادات موجودة)
  ///
  /// م323 — بالمتمايزِ لا بالطول: قائمةٌ فيها اسمٌ مكرَّرٌ ثلاثاً على خطةِ
  /// عيادتين كانت **تبطل** بالطول (3 > 2) فتُعامَل معاملةَ العطل، وهي في
  /// الحقيقة اختيارٌ صالحٌ لعيادةٍ واحدة.
  bool get hasValidActive =>
      _distinctActive.isNotEmpty &&
      _distinctActive.length <= maxClinics &&
      _distinctActive.every(allClinics.contains);

  /// م194 — **الخانات المتبقية** = حدّ الخطة الحالية − النشطة الآن.
  /// هذا هو مصدر الحقيقة الوحيد للسعة: الحدّ يقرّره الاشتراك الحالي، لا
  /// عددُ ما كان مفعَّلاً سابقاً. 0 حين لا حدّ (بلا قيود أصلاً).
  int get remainingSlots {
    if (maxClinics <= 0) return 0; // بلا حدّ ⇒ لا مفهوم للخانات
    final active = effectiveActive.length;
    final free = maxClinics - active;
    return free < 0 ? 0 : free;
  }

  /// م194 — النشطة **الفعلية**: حين لا يسري وضع القيود (العدد ضمن الحد)
  /// فكل العيادات نشطة بحكم الأمر الواقع، وقائمةُ الاختيار القديمة تُتجاهَل.
  /// ══ م318 — 🔴 وحين لا يوجد اختيارٌ صالحٌ فوق الحدّ ══
  ///
  /// كانت تُرجع **فارغةً**، ويشتقُّ منها `readonlyClinics` مجموعةً فارغةً
  /// أيضاً (بشرطِ `hasValidActive` القديم) ⇒ **الكلُّ مكتوبٌ فيه** ⇒ خطةُ
  /// عيادةٍ واحدةٍ تُشغّل عيادتين. وهذا ما بلّغ عنه المالك بعد إعادةِ تسميةِ
  /// عيادةٍ نشطة (الاسمُ الجديدُ ليس في `active_clinics` فتبطل القائمة).
  ///
  /// والبديلانِ كلاهما سيّئ:
  ///   • **فتحُ الكلّ** ⇒ تجاوزُ الاشتراك بعطلِ بيانات (وهو ما كان).
  ///   • **إغلاقُ الكلّ** ⇒ عيادةٌ مشلولةٌ تماماً لو تعذّر الاختيار (وحفظُ
  ///     الاختيار يتطلّب اتصالاً) — وهو «الحجبُ القاطعُ بلا مخرج».
  ///
  /// ⇒ فالقاعدةُ الثالثة: **أوّلُ [maxClinics] بترتيبِ عيادات الحساب**
  /// نشطةٌ مؤقتاً. فيبقى العددُ المكتوبُ فيه **مساوياً لما دفع، لا أكثر**،
  /// ولا يبقى المالكُ بلا عيادةٍ يعمل عليها. و[needsPick] صادقةٌ فتُعرض
  /// نافذةُ الاختيار في الحال ليحسم بنفسه.
  ///
  /// (وفي حالةِ إعادة التسمية تحديداً يقع الاختيارُ الصحيحُ غالباً بحكمِ
  /// الترتيب: الاسمُ الجديدُ يحلّ محلَّ القديم في موضعه.)
  /// م323 — والمُرجَعُ **متمايزٌ دائماً**: هو مصدرُ [remainingSlots] و
  /// [readonlyClinics] و[inactiveClinics] جميعاً، فتكرارٌ فيه يتسرّب إلى
  /// حسابِ السعة كلِّه.
  List<String> get effectiveActive {
    if (maxClinics <= 0) return allClinics;
    if (!hasValidActive) {
      if (allClinics.length <= maxClinics) return allClinics;
      return allClinics.take(maxClinics).toList();
    }
    return _distinctActive;
  }

  /// م194 — عياداتٌ موجودة وغير نشطة (قراءة-فقط الآن) يمكن تفعيلها لو
  /// اتّسع الحدّ. هذه هي التي «تُفتح» عند ترقية الخطة.
  List<String> get inactiveClinics {
    final act = effectiveActive.toSet();
    return [
      for (final c in allClinics)
        if (!act.contains(c)) c,
    ];
  }

  /// هل يجب إلزام المستخدم باختيار العيادات النشطة؟
  ///
  /// م194 — كان الشرط `overLimit && !hasValidActive` وحده، فترقيةُ الخطة
  /// (1 ← 3 مع 5 عيادات) تُبقي قائمةَ الأمس (عيادة واحدة) «صالحة» فيبقى
  /// المستخدم عالقاً على واحدة ولا يُعرض له تفعيل عيادتين — بلاغ المالك
  /// حرفياً. القاعدة الجديدة: **الحدُّ الحالي هو المرجع دائماً** —
  ///   • عددٌ فوق الحد بلا اختيارٍ صالح ⇒ اختيارٌ إلزامي (كما كان).
  ///   • **أو** توجد خانةٌ حرّة وعيادةٌ غير نشطة تنتظرها ⇒ اختيارٌ متاح
  ///     فوراً (هذا ما يفتح الترقية).
  bool get needsPick {
    // م372 — 🔴 اشتراكٌ منتهٍ ⇒ **لا اختيارَ إلزاميّ**. وسببان:
    //  ① الاختيارُ **كتابةٌ** (`set_active_clinics`) والخادمُ يرفض كتابةَ
    //     المنتهي ⇒ نافذةٌ إلزاميةٌ لا تُتجاوز = **حجبٌ بلا مخرج** بعينه.
    //  ② وهي تسبق وضعَ القراءة في البوابة، فتحجز المنتهيَ قبل أن يرى
    //     سجلاته — وهو نقيضُ قرار المالك.
    if (subscriptionExpired) return false;
    if (maxClinics <= 0) return false;
    if (overLimit && !hasValidActive) return true;
    return remainingSlots > 0 && inactiveClinics.isNotEmpty;
  }

  /// مجموعة العيادات القراءة-فقط (فارغة حين لا يسري الوضع).
  ///
  /// ══ م318 — 🔴 **فشلٌ آمنٌ لا متساهل**: اختيارٌ غيرُ صالحٍ كان يفتح الكلّ ══
  ///
  /// **بلاغُ المالك**: «لو حوّلتها لاسمٍ ثانٍ بصير عيادتين نشطات بدل وحدة».
  ///
  /// والآلية: إعادةُ التسمية تكنس الصفوفَ و`app.config.clinics`، **ولا تمسّ
  /// `active_clinics`** — فهي تعيش في حمولة الترخيص على الخادم. فتبقى
  /// القائمةُ النشطةُ على **الاسم القديم** ⇒ `hasValidActive == false`
  /// (`every(allClinics.contains)` يسقط) ⇒ والشرطُ القديم كان يُرجع
  /// **مجموعةً فارغة** ⇒ **لا عيادةَ محميّة** ⇒ عيادتان نشطتان على خطةٍ
  /// تسمح بواحدة. أي أنّ **عطلاً في البيانات كان يُلغي الحدَّ نفسَه**.
  ///
  /// 🔴 والقاعدة: حين لا نعرف مَن النشط، **لا نفترض أنّ الكلَّ نشط**. فيُشتقّ
  /// الحجبُ من [effectiveActive] — وهي فارغةٌ في هذه الحالة بالضبط ⇒ الكلُّ
  /// محميٌّ حتى يختار المالك. و[needsPick] صادقةٌ هنا أصلاً، فالمخرجُ
  /// **فوريٌّ لا مسدود**: نافذةُ الاختيار تُعرض في الحال (ودرسُ «الحجبِ
  /// القاطع بلا مخرج» محفوظ — الحجبُ هنا مقرونٌ ببابٍ مفتوح).
  ///
  /// وحين يكون الاختيارُ صالحاً فالنتيجةُ **حرفياً كما كانت**:
  /// `effectiveActive == activeClinics`.
  /// م372 — والانتهاءُ يسبق كلَّ حسابِ حدود: **كلُّ العيادات** قراءةٌ فقط.
  Set<String> get readonlyClinics => subscriptionExpired
      ? allClinics.toSet()
      : overLimit
          ? allClinics.toSet().difference(effectiveActive.toSet())
          : const <String>{};

  /// م318 — حالةٌ لا نعرف فيها مَن النشط رغم سريان الحدّ (اختيارٌ باطلٌ —
  /// أشهرُ أسبابها إعادةُ تسميةِ عيادةٍ نشطة). تُعامَل **بتحفّظ** لا بتساهل.
  bool get enforcementUnresolved => overLimit && !hasValidActive;

  /// م194 — هل يستطيع إنشاء عيادةٍ جديدة الآن؟ (خانةٌ حرّة ضمن حدّ الخطة)
  ///
  /// 🔴 م318 — وحين يكون الاختيارُ باطلاً فـ[remainingSlots] يحسب على
  /// «لا نشطَ أصلاً» فيبدو الحدُّ فارغاً ⇒ **خانةٌ حرّةٌ من عطل**. فتُمنع
  /// الإضافةُ حتى يُحسم الاختيار (و[needsPick] تعرضه في الحال).
  /// م372 — والمنتهي لا يُنشئ عيادةً (إنشاءٌ = كتابةٌ يرفضها الخادم).
  bool get canAddClinic =>
      !subscriptionExpired &&
      (maxClinics <= 0 || (!enforcementUnresolved && remainingSlots > 0));

  /// هل هذه العيادة قراءةٌ فقط؟
  bool isReadonly(String clinic) => subscriptionExpired || readonlyClinics.contains(clinic.trim());
}

/// رسالة الصدّ الموحّدة (تظهر في الواجهة عند محاولة كتابةٍ محظورة).
String clinicReadonlyMessage(String clinic) =>
    'العيادة «$clinic» للقراءة فقط ضمن خطتك الحالية — بياناتها القديمة '
    'محفوظة ومتاحة للعرض، ولا يمكن إضافة أو تعديل بيانات فيها. '
    'لتغيير العيادة النشطة راجع مزوّد الخدمة لديك.';

/// يُرمى عند محاولة كتابةٍ لعيادةٍ قراءة-فقط — تلتقطه الواجهات لعرض رسالة.
class ClinicReadonlyException implements Exception {
  const ClinicReadonlyException(this.clinic);
  final String clinic;
  String get message => clinicReadonlyMessage(clinic);
  @override
  String toString() => message;
}

/// م372 — رسالةُ وضعِ القراءة بعد انتهاء الاشتراك.
///
/// 🔴 **تعطي مخرجاً** (قاعدةُ المالك: كلُّ حارسٍ يمنع يجب أن يقول ما العمل) —
/// وهي تفترق عن رسالة العيادة قصداً: مخرجُ تلك «راجع مزوّد الخدمة»، ومخرجُ
/// هذه **التجديدُ بكودٍ بيدك**.
const String kSubscriptionReadOnlyMessage =
    'انتهى اشتراكك — التطبيق الآن بوضع القراءة.\n\n'
    '• كل السجلات والصور محفوظة وظاهرة، والتصدير وحفظ الصور يعملان.\n'
    '• يتوقّف الإضافة والرفع وتعديل الإعدادات.\n\n'
    'للتجديد: الإعدادات ← «الاشتراك والترخيص» ← «تجديد الاشتراك»، '
    'وأدخل كوداً جديداً.';

/// يُرمى عند محاولة كتابةٍ والاشتراكُ منتهٍ — حدُّ أمانٍ في منفذ الكتابة.
class SubscriptionReadOnlyException implements Exception {
  const SubscriptionReadOnlyException();
  String get message => kSubscriptionReadOnlyMessage;
  @override
  String toString() => message;
}

/// م372 — هل الحسابُ في وضع القراءة لانتهاء اشتراكه؟ يُقرأ من التخبئة
/// المحلية فيعمل **أوفلاين** (نفسُ مصدر [clinicAccessOf]).
///
/// 🔴 **مطابقٌ حرفياً لحارس الخادم** `public.license_allows_sync`:
/// ```sql
/// if not gate.enforce then return true;            -- الإجبارُ مطفأ ⇒ اسمح
/// return exists (select 1 from subscriptions
///   where status in ('active','trial')
///     and (expires_at is null or expires_at > now()));
/// ```
/// والمطابقةُ **شرطٌ لا تجميل**: لو كان العميلُ **أشدَّ** من الخادم لمنع
/// مشتركاً دافعاً؛ ولو كان **أرخى** لسمح بكتابةٍ يرفضها الخادمُ فتبقى الصفوفُ
/// قذرةً وتُحجَر بعد ثماني دوراتٍ ⇒ **تباينٌ صامت** بين الجهاز والسحابة.
bool subscriptionReadOnly(LocalDb db) =>
    _expiredFromCache(_licenseCacheOf(db), db);

/// حمولةُ `license.cache` المفكوكة، أو خريطةٌ فارغةٌ إن غابت أو تلفت.
Map<String, Object?> _licenseCacheOf(LocalDb db) {
  final row = db.queryFirst(
    'SELECT value FROM metadata WHERE key = ?',
    const ['license.cache'],
  );
  final raw = '${row?['value'] ?? ''}';
  if (raw.isEmpty) return const {};
  try {
    final m = jsonDecode(raw);
    return m is Map ? m.cast<String, Object?>() : const {};
  } catch (_) {
    return const {}; // تخبئةٌ تالفة = لا حكم
  }
}

/// حسم الوصول من القاعدة المحلية مباشرة (بلا Riverpod — يصلح لطبقة البيانات).
///
/// رخيص عمداً: يقرأ صف تخبئة الترخيص أولاً (قراءة مفهرسة واحدة)، ولا يلمس
/// الإعدادات إلا إن وُجد حدٌّ وقائمةٌ نشطة — فالحسابات بلا سحابة/بلا حدود
/// (كل الاختبارات والوضع المحلي) تدفع كلفة صفرية تقريباً.
ClinicAccess clinicAccessOf(LocalDb db) {
  Map<String, Object?> features = const {};
  final row = db.queryFirst(
    'SELECT value FROM metadata WHERE key = ?',
    const ['license.cache'],
  );
  final raw = '${row?['value'] ?? ''}';
  // م372 — نفكّ الحمولةَ **مرةً واحدة** ونشتقّ منها الميزاتَ *وحالةَ
  // الاشتراك* معاً. (وهذا سببُ عدم استعمال `subscriptionReadOnly` هنا: هي
  // تقرأ الصفَّ بنفسها، ونداؤها لكان قراءةً ثانيةً في مسارٍ ساخنٍ يُنفَّذ
  // عند كلِّ كتابةٍ وكلِّ بناءِ واجهة. والحكمُ نفسُه — والاختبارُ يحرس
  // تطابقَهما.)
  Map<String, Object?> cache = const {};
  if (raw.isNotEmpty) {
    try {
      final m = jsonDecode(raw);
      if (m is Map) cache = m.cast<String, Object?>();
      final f = m is Map ? m['features'] : null;
      if (f is Map) features = f.cast<String, Object?>();
    } catch (_) {/* تخبئة تالفة = بلا حدود */}
  }
  final expired = _expiredFromCache(cache,db);
  final deadline = expired || cache['enforce'] != true ? null : _timeLeft(cache);
  final maxClinics = int.tryParse('${features['max_clinics'] ?? ''}') ?? 0;
  final activeRaw = features['active_clinics'];
  final active = activeRaw is List
      ? [
          for (final e in activeRaw)
            if ('$e'.trim().isNotEmpty) '$e'.trim(),
        ]
      : const <String>[];

  // بلا حدٍّ موجب لا حاجة لقراءة الإعدادات أصلاً.
  //
  // 🔴 م372 — **إلا حين يكون الاشتراكُ منتهياً**: وقتها نحتاج قائمةَ
  // العيادات كلَّها كي تصير `readonlyClinics` = الكلّ. وخطةُ المنتهي قد
  // تأتي بلا `max_clinics` إطلاقاً، فالاكتفاءُ بالشرط القديم كان يعيد
  // قائمةً **فارغةً** ⇒ `isReadonly(any)` تعيد `false` ⇒ **وضعُ القراءة
  // لا يُنفَّذ في أيٍّ من المواضع الأربعةَ عشر**. أي أنّ الحدَّ الغائبَ
  // كان يُلغي الحمايةَ كلَّها.
  if (maxClinics <= 0 && !expired) {
    return ClinicAccess(
      maxClinics: 0,
      untilExpiry: deadline,
      activeClinics: active,
      allClinics: const [],
    );
  }

  final cfg = SettingsRepository(db).get('app.config');
  final clinicsRaw = cfg is Map ? cfg['clinics'] : null;
  final all = clinicsRaw is List
      ? [
          for (final e in clinicsRaw)
            if ('$e'.trim().isNotEmpty) '$e'.trim(),
        ]
      : const <String>[];

  return ClinicAccess(
    maxClinics: maxClinics,
    activeClinics: active,
    allClinics: all,
    subscriptionExpired: expired,
    untilExpiry: deadline,
  );
}

/// م372 — حكمُ الانتهاء من حمولةٍ مفكوكةٍ سلفاً (بلا قراءةِ قاعدةٍ ثانية).
/// و[subscriptionReadOnly] غلافُها الذي يقرأ الصفَّ — والحكمُ واحد.
Duration? _timeLeft(Map<String, Object?> cache) {
  final end = DateTime.tryParse('${cache['expires_at'] ?? ''}');
  if (end == null) return null;
  final now = DateTime.now();
  final server = DateTime.tryParse('${cache['server_time'] ?? ''}');
  final received = cache['_received_at_ms'];
  if (server == null) return end.difference(now);
  final elapsed = received is int ? now.millisecondsSinceEpoch - received : 0;
  final estimate = elapsed > 0 ? server.add(Duration(milliseconds: elapsed)) : server;
  return end.difference(estimate.isAfter(now) ? estimate : now);
}

bool _expiredFromCache(Map<String, Object?> cache, LocalDb db) {
  if (cache['_session_revoked'] == true ||
      (cache['_actor'] != null && cache['_actor'] != db.getOwnerUid())) {
    return true;
  }
  if (cache.isEmpty) return false;
  if (cache['enforce'] != true) return false;
  final status = '${cache['status'] ?? ''}';
  if (status != 'active' && status != 'trial') return true;
  final left = _timeLeft(cache);
  return cache['device_block'] == true || (left != null && left <= Duration.zero);
}
