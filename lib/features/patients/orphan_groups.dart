/// ف4/الديون — 🔴 **الدَّينُ وحدَه لا يُنشئ بطاقةَ مريض** (طبقةُ الخريطة).
///
/// ## البلاغ
///
/// بطاقةُ مريضٍ إجماليُّها **صفر**. السبب: `buildPatientMap` يُنشئ مجموعةً
/// لكلِّ اسمٍ يظهر في الديون، ودَينٌ أصلُه (سجلُّه) غيرُ محليٍّ يُحسب زيارةً
/// بمدفوعه (`agg.total += paidAmount`) — فالدَّينُ اليتيمُ غيرُ المسدَّد يلد
/// بطاقةً بصفر. وكذلك **دفعةُ دَينٍ يتيمة** (`isDebtPayment`) تلد مجموعةً بلا
/// زيارةٍ ولا مبلغ.
///
/// ## القاعدة (مرآةُ `PatientsRepository.clinicOrderRows` حرفياً)
///
/// مجموعةٌ (اسم|عيادة[|هوية]) **تبقى** إن كان فيها:
///   • سجلٌّ **ليس دفعةَ دَين**، أو تركيبة؛ أو
///   • دَينٌ **واسمُها مسجَّلٌ** في جدول المرضى (ديونُ ما قبل م308 المستقلّة
///     لمرضى لهم ملف — تبقى ظاهرة).
/// وما عدا ذلك يسقط: الدَّينُ اليتيم · دفعةُ الدَّين اليتيمة.
///
/// ## 🔴 لماذا مُرشِّحٌ **بعد** البناء لا تعديلٌ داخل `buildPatientMap`
///
///   ١) **لا يُمسّ قرشٌ لمريضٍ باقٍ**: المرشِّحُ يحذف مُدخلاتٍ كاملةً من
///      الخريطة ولا يلمس مجمِّعاً باقياً ⇒ إجماليّاتُ كلِّ من له سجلٌّ
///      **هي هي بالقرش** بالبناء (ويثبته اختبارُ التكافؤ).
///   ٢) `buildPatientMap` يبقى دالّةً نقيّةً بلا قاعدة؛ وملفُّ المريض
///      (`patientForClinic`) والبحثُ لا يتغيّران.
///   ٣) معرفةُ التسجيل تأتي من القاعدة ([registeredNames]) فيمرّرها المنادي.
library;

import '../../core/utils/js_compat.dart' show jsTruthy;
import 'patients_logic.dart' show IdentityIndex, JMap, PatientAgg, identityOfRow;

/// يحذف من [map] كلَّ مجموعةٍ لا «مُنشِئَ» لها (انظر أعلى الملف).
///
/// [records]/[prosthetics]/[debts] **نفسُ القوائم** الممرَّرة إلى
/// `buildPatientMap` لبناء [map]، و[groupByClinic] نفسُ قيمته هناك.
/// [registeredNames] أسماءُ جدول المرضى الحيّة مشذَّبةً
/// (`PatientsRepository.registeredPatientNames`).
///
/// تُعيد خريطةً **جديدة** (لا تعدّل [map]) بنفس المفاتيح والمجمِّعات للباقين.
Map<String, PatientAgg> dropOrphanPatientGroups(
  Map<String, PatientAgg> map, {
  required List<JMap> records,
  required List<JMap> prosthetics,
  required List<JMap> debts,
  required Set<String> registeredNames,
  bool groupByClinic = true,
}) {
  if (map.isEmpty) return map;

  String keyOf(JMap r) {
    final nm = '${r['name'] ?? ''}'.trim();
    final cl = groupByClinic ? '${r['clinic'] ?? ''}'.trim() : '';
    return '$nm\u0000$cl';
  }

  // الصفوفُ المُنشِئة: سجلٌّ ليس دفعةَ دَين، أو تركيبة.
  final creatorRows = <String, List<JMap>>{};
  for (final r in records) {
    if (jsTruthy(r['isDebtPayment'])) continue;
    if ('${r['name'] ?? ''}'.trim().isEmpty) continue;
    (creatorRows[keyOf(r)] ??= <JMap>[]).add(r);
  }
  for (final p in prosthetics) {
    if ('${p['name'] ?? ''}'.trim().isEmpty) continue;
    (creatorRows[keyOf(p)] ??= <JMap>[]).add(p);
  }
  final debtRows = <String, List<JMap>>{};
  for (final d in debts) {
    if ('${d['name'] ?? ''}'.trim().isEmpty) continue;
    (debtRows[keyOf(d)] ??= <JMap>[]).add(d);
  }

  // حلّالُ الهوية يُبنى **عند الحاجة فقط** (مجموعةٌ منقسمةٌ بالهاتف) — وهو
  // نفسُ الحلّال الذي قسّم به `buildPatientMap` فلا تفترق الهويّتان.
  IdentityIndex? idx;
  bool anyOf(List<JMap>? rows, String identity) {
    if (rows == null || rows.isEmpty) return false;
    if (identity.isEmpty) return true;
    idx ??= IdentityIndex(records, prosthetics, debts);
    for (final r in rows) {
      if (identityOfRow(r, idx) == identity) return true;
    }
    return false;
  }

  final out = <String, PatientAgg>{};
  map.forEach((k, a) {
    final key = '${a.name}\u0000${groupByClinic ? a.clinic : ''}';
    final keep = anyOf(creatorRows[key], a.identity) ||
        (registeredNames.contains(a.name) &&
            anyOf(debtRows[key], a.identity));
    if (keep) out[k] = a;
  });
  return out;
}
