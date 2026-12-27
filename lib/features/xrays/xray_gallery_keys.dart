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
  String patientId = '',
  Object? phone,
  String clinic = '',
}) {
  if (patientId.trim().isNotEmpty) {
    final owner = db.getOwnerUid();
    if (owner == null || owner.isEmpty || clinic.trim().isEmpty) {
      return const [];
    }
    final rows = db.query(
      "SELECT id,file_key FROM xrays WHERE _deleted=0 AND patient_id=? "
      "AND clinic_id=? AND owner_uid=? ORDER BY created_at,id",
      [patientId.trim(), clinic.trim(), owner],
    );
    return filterDeletedKeys(
      db,
      [for (final row in rows) '${row['file_key'] ?? row['id'] ?? ''}']
        ..removeWhere((k) => k.isEmpty),
    );
  }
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
