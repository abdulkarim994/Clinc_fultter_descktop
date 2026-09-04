/// م355/ب — **مفاتيحُ معرض المريض من مصدرٍ واحدٍ خلف مفتاح**
///
/// كان قسمُ الأشعة يقرأ من الإعدادات (`xrayKeysFor` ← `filterDeletedKeys`
/// ← `isolationFilteredKeys`). الآن، ومفتاحُ [xrayRowsSourceEnabled] مُشغَّلٌ
/// (الافتراض)، تُقرأ من جدول `xrays` ([XraysRepository.galleryRows]) بنفس
/// الدلالة — والمفتاحُ مطفأً يعيد المسارَ القديمَ حرفياً (مخرجُ طوارئ).
/// حارسُ المحذوف يُطبَّق على المسارَين: صفٌّ عاد بدمجٍ من جهازٍ قديمٍ بعد
/// حذفٍ محليٍّ لا يُبعث في العرض.
library;

import '../../data/db/local_db.dart';
import '../../data/repositories/xrays_repository.dart';
import '../../data/sync/feature_flags.dart' show isClinicXrayIsolationEnabled;
import 'xray_pipeline.dart' show filterDeletedKeys;
import 'xray_store.dart'
    show isolationFilteredKeys, xrayKeysFor, xrayRowsSourceEnabled;

/// مفاتيحُ صور [patient] المرئيةُ في ملفه داخل [clinic] (فارغةٌ = كلُّ
/// العيادات)، بالترتيب الذي يعرضه القسم.
List<String> galleryXrayKeys({
  required XraysRepository xrays,
  required LocalDb db,
  required Map<String, Object?> cfg,
  required String patient,
  Object? phone,
  String clinic = '',
}) {
  if (xrayRowsSourceEnabled(cfg)) {
    final rows = xrays.galleryRows(
      isClinicXrayIsolationEnabled() ? clinic : '',
      patient,
      phone: phone,
    );
    return filterDeletedKeys(db, [
      for (final r in rows) '${r['file_key'] ?? r['id'] ?? ''}',
    ]..removeWhere((k) => k.isEmpty));
  }
  return isolationFilteredKeys(
    cfg,
    filterDeletedKeys(db, xrayKeysFor(cfg, patient, phone: phone)),
    clinic,
  );
}
