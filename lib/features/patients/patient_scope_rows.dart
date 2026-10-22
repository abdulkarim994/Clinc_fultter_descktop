/// S2-B — صفوفُ **مريضٍ واحد** (سجلات/تركيبات/ديون) بالفهارس بدل `getAll`.
///
/// تُستعمل مسارات الهوية والحذف والتعديل التي كانت تقرأ الجداولَ الثلاثة
/// كاملةً ثم تُرشِّح باسمٍ أو `patient_id`. هنا: صفوفُ الاسم (فهرسُ التعبير
/// `idx_*_jname`) وصفوفُ المعرّف الدقيق (`idx_*_patient_id`) ثم إغلاقُ
/// الروابط صعوداً (آباءُ الدفعات/الديون) عبر [scopedRowsForNames] — فيبقى
/// `IdentityIndex` المبنيُّ عليها مساوياً لما يبنيه على الجداول كاملةً لهذا
/// المريض (أسماؤه كلُّها محمَّلةٌ بكلِّ صفوفها عبر العيادات).
library;

import '../../data/repositories/repositories.dart' show Repositories;
import 'patients_logic.dart' show JMap;
import 'scoped_list_rows.dart' show ScopedListRows, scopedRowsForNames;

ScopedListRows patientScopedRows(
  Repositories repos, {
  required String name,
  String patientId = '',
}) {
  final names = <String>{name.trim()}..remove('');
  final pid = patientId.trim();
  if (pid.isNotEmpty) {
    for (final rows in [
      repos.records.getByPatientId(pid),
      repos.prosthetics.getByPatientId(pid),
      repos.debts.getByPatientId(pid),
    ]) {
      for (final r in rows.cast<JMap>()) {
        final n = '${r['name'] ?? ''}'.trim();
        if (n.isNotEmpty) names.add(n);
      }
    }
  }
  return scopedRowsForNames(names, repos);
}

/// هل بقي للمريض أثرٌ (سجلٌّ/تركيبةٌ/دَين حيّ) — [exact] بالمعرّف الدقيق وإلا
/// بالاسم. استعلاماتٌ مفهرسةٌ بدل `getAll` ×3.
bool patientHasAnyRows(Repositories repos,
    {required String name, String exact = ''}) {
  if (exact.isNotEmpty) {
    bool pidMatch(Iterable rows) => rows
        .cast<JMap>()
        .any((r) => '${r['patient_id'] ?? ''}'.trim() == exact);
    return pidMatch(repos.records.getByPatientId(exact)) ||
        pidMatch(repos.prosthetics.getByPatientId(exact)) ||
        pidMatch(repos.debts.getByPatientId(exact));
  }
  final n = {name.trim()};
  return repos.records.getByBlobNames(n).isNotEmpty ||
      repos.prosthetics.getByBlobNames(n).isNotEmpty ||
      repos.debts.getByBlobNames(n).isNotEmpty;
}
