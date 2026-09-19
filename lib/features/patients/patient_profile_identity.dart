/// م438/ب — حلُّ معرّف المريض للملاحة إلى ملفّه.
///
/// القاعدة: PatientProfileScreen لا تستقبل `patient_id` خاماً من سجل/دين/
/// تركيبة. تستقبل دائماً `patients.id` حيّاً من سجل المرضى.
///
/// لماذا: الصفوف القديمة قد تحمل اسماً خاماً أو `n:<اسم>` أو `p:<هاتف>:<اسم>`
/// أو alias سابقاً، بينما صف patients الحالي قد يحمل معرّفاً مخصصاً/حديثاً.
/// تمرير raw child patient_id يجعل الزيارات تظهر بالـfallback الاسمي، لكن
/// صف المريض (ورقم الملف) والتجميعة المالية يفشلان أو يصفران.
library;

import '../../core/utils/ar_normalize.dart' show normAr, normPhone;
import '../../core/utils/js_compat.dart' show jsTruthy;

typedef PatientProfileSource =
    ({String? patientId, String? phone, String? phone2});

PatientProfileSource resolvePatientProfileSource(
  dynamic repos, {
  required String name,
  String patientId = '',
  String phone = '',
  String identity = '',
}) {
  String registryPhone(Map<String, Object?> row) {
    final value = '${row['phone'] ?? ''}';
    if (normPhone(value).isNotEmpty) return value;
    final id = '${row['id'] ?? ''}';
    return id.startsWith('p:') ? id.split(':')[1] : '';
  }

  bool sameName(Map row) =>
      normAr('${row['name'] ?? ''}').trim() == normAr(name).trim();

  final raw = patientId.trim();
  if (raw.isNotEmpty) {
    final exact = repos.patients.getById(raw);
    if (exact is Map &&
        '${exact['id'] ?? ''}' == raw &&
        sameName(exact)) {
      final row = Map<String, Object?>.from(exact);
      return (
        patientId: raw,
        phone: registryPhone(row),
        phone2: '${row['phone2'] ?? ''}',
      );
    }
    // م438/ب — raw child id غير الموجود ليس دليلاً أن المريض غير موجود.
    // نعامله كتلميح فقط ونحلّه إلى صف patients الحيّ أدناه. لا fallback إلى
    // أول اسم: المطابقة يجب أن تكون فريدة وبالهاتف/identity حين يتوفران.
  }

  String? selectedPhone;
  if (identity.startsWith('p:')) {
    selectedPhone = normPhone(identity.substring(2));
  } else if (identity == 'none') {
    selectedPhone = '';
  } else if (normPhone(phone).isNotEmpty) {
    selectedPhone = normPhone(phone);
  } else if (raw.startsWith('p:')) {
    selectedPhone = normPhone(raw.substring(2).split(':').first);
  }

  final candidates = (repos.patients.getAll() as List)
      .cast<Map<String, Object?>>()
      .where(
        (row) =>
            !jsTruthy(row['_deleted']) &&
            sameName(row) &&
            (selectedPhone == null ||
                normPhone(registryPhone(row)) == selectedPhone),
      )
      .toList();

  if (candidates.length != 1) {
    return (patientId: null, phone: selectedPhone, phone2: null);
  }
  final row = candidates.single;
  final id = '${row['id'] ?? ''}'.trim();
  if (id.isEmpty) {
    return (patientId: null, phone: selectedPhone, phone2: null);
  }
  return (
    patientId: id,
    phone: registryPhone(row),
    phone2: '${row['phone2'] ?? ''}',
  );
}

String identityForPatientProfileSource(PatientProfileSource source) {
  final phone = normPhone(source.phone);
  return phone.isEmpty ? 'none' : 'p:$phone';
}
