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

  /// هل يجب إلزام المستخدم باختيار العيادات النشطة قبل الدخول؟
  bool get needsPick => overLimit && !hasValidActive;

  /// مجموعة العيادات القراءة-فقط (فارغة حين لا يسري الوضع).
  Set<String> get readonlyClinics => (overLimit && hasValidActive)
      ? allClinics.toSet().difference(activeClinics.toSet())
      : const <String>{};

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
