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
  });

  /// حد الخطة — 0 يعني بلا حدّ.
  final int maxClinics;

  /// القائمة النشطة المختارة (قد تكون فارغة = لم تُختَر بعد).
  final List<String> activeClinics;

  /// كل عيادات الحساب من الإعدادات.
  final List<String> allClinics;

  /// هل عدد العيادات يتجاوز الحد الموجب؟
  bool get overLimit => maxClinics > 0 && allClinics.length > maxClinics;

  /// هل القائمة النشطة صالحة؟ (غير فارغة، ضمن الحد، وكلها عيادات موجودة)
  bool get hasValidActive =>
      activeClinics.isNotEmpty &&
      activeClinics.length <= maxClinics &&
      activeClinics.every(allClinics.contains);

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
  List<String> get effectiveActive {
    if (maxClinics <= 0) return allClinics;
    if (!hasValidActive) {
      // بلا اختيارٍ صالح: كل ما يسعه الحدّ نشطٌ ضمنياً (وما زاد يحتاج اختياراً).
      return allClinics.length <= maxClinics ? allClinics : const [];
    }
    return activeClinics;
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
    if (maxClinics <= 0) return false;
    if (overLimit && !hasValidActive) return true;
    return remainingSlots > 0 && inactiveClinics.isNotEmpty;
  }

  /// مجموعة العيادات القراءة-فقط (فارغة حين لا يسري الوضع).
  Set<String> get readonlyClinics => (overLimit && hasValidActive)
      ? allClinics.toSet().difference(activeClinics.toSet())
      : const <String>{};

  /// م194 — هل يستطيع إنشاء عيادةٍ جديدة الآن؟ (خانةٌ حرّة ضمن حدّ الخطة)
  bool get canAddClinic => maxClinics <= 0 || remainingSlots > 0;

  /// هل هذه العيادة قراءةٌ فقط؟
  bool isReadonly(String clinic) => readonlyClinics.contains(clinic.trim());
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
  if (raw.isNotEmpty) {
    try {
      final m = jsonDecode(raw);
      final f = m is Map ? m['features'] : null;
      if (f is Map) features = f.cast<String, Object?>();
    } catch (_) {/* تخبئة تالفة = بلا حدود */}
  }
  final maxClinics = int.tryParse('${features['max_clinics'] ?? ''}') ?? 0;
  final activeRaw = features['active_clinics'];
  final active = activeRaw is List
      ? [
          for (final e in activeRaw)
            if ('$e'.trim().isNotEmpty) '$e'.trim(),
        ]
      : const <String>[];

  // بلا حدٍّ موجب لا حاجة لقراءة الإعدادات أصلاً.
  if (maxClinics <= 0) {
    return ClinicAccess(
      maxClinics: 0,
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
  );
}
