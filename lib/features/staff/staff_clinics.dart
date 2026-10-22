/// م-عزل (قرار المالك ج) — ربطُ الموظف بعياداته.
///
///  • الحقل `clinics` (قائمة معرّفات عيادات = اسم العيادة بعد التشذيب، وهو عينُه
///    `sync_rows.clinic_id` و`app.config['clinics']` — انظر `clinicKeyFor`) يُخزَّن
///    **داخل قيمة** صفّ الإعدادات `staff:<id>` أي `payload.value.clinics` على
///    الخادم — وهو المسارُ الذي تقرؤه `app_private.can_see_row` أولاً.
///  • الغياب أو القائمة الفارغة = «كل العيادات» (لا ترحيل للصفوف القديمة).
///    ⚠ لكن على جهاز **حساب عيادة** يُخفي الخادمُ صفَّ موظفٍ بلا عيادات تماماً
///    (قاعدة can_see_row للأعضاء) فلا يستطيع الدخول هناك.
///  • موظفٌ مسجَّلٌ محلياً وله عيادات ⇒ قوائمُ الاختيار تُرشَّح إلى عياداته،
///    **بتقاطعٍ** مع ترشيح العضوية (حساب العيادة) لا بدلاً منه.
library;

import '../../data/cloud/membership_transport.dart'
    show Membership, filterClinicsForMembership;
import 'staff_store.dart';

/// نصُّ التلميح المعروض تحت اختيار العيادات في محرّر الموظف.
const String kStaffClinicsHintAr =
    'بلا اختيار = كل العيادات (على جهاز المالك). '
    'تنبيه: على جهاز حساب عيادة، الموظف بلا عيادات لا يظهر ولا يمكنه الدخول — '
    'اختر له عيادة واحدة على الأقل ليظهر هناك.';

/// عيادات الموظف [u] (مُشذَّبة، بلا تكرار، بالترتيب الأصلي). الغياب/غير قائمة ⇒ فارغة.
List<String> staffClinicsOf(Map<String, Object?>? u) {
  final raw = u?['clinics'];
  if (raw is! List) return const <String>[];
  final seen = <String>{};
  final out = <String>[];
  for (final e in raw) {
    final c = '$e'.trim();
    if (c.isNotEmpty && seen.add(c)) out.add(c);
  }
  return out;
}

/// ترشيحُ قائمة عيادات بحسب الموظف المسجَّل محلياً. فارغة/غائبة ⇒ القائمة كما هي.
List<String> filterClinicsForStaff(List<String> all, Map<String, Object?>? staff) {
  final mine = staffClinicsOf(staff);
  if (mine.isEmpty) return all;
  final allowed = mine.toSet();
  return [
    for (final c in all)
      if (allowed.contains(c.trim())) c,
  ];
}

/// التقاطع: ترشيح العضوية ثم ترشيح الموظف (المصدر الواحد لقوائم الاختيار).
List<String> filterClinicsForSession(
  List<String> all, {
  Membership? membership,
  Map<String, Object?>? staff,
}) =>
    filterClinicsForStaff(filterClinicsForMembership(all, membership), staff);

extension StaffClinicsStore on StaffStore {
  /// يضبط عيادات الموظف [id] بلا لمس بقية حقول الصف. القائمة الفارغة تُزيل
  /// الحقل (= كل العيادات). لا يكتب شيئاً إن لم يتغيّر (لا صفَّ متسخاً بلا داعٍ).
  void setClinics(String id, Iterable<String> clinics) {
    final existing = settings.get(StaffStore.rowKey(id));
    if (existing is! Map) return;
    final next = <String>{
      for (final c in clinics)
        if (c.trim().isNotEmpty) c.trim(),
    }.toList()
      ..sort();
    final cur = [...staffClinicsOf(Map<String, Object?>.from(existing))]..sort();
    final hadKey = existing.containsKey('clinics');
    if (next.isEmpty && !hadKey) return;
    if (next.isNotEmpty &&
        hadKey &&
        next.length == cur.length &&
        [for (var i = 0; i < next.length; i++) next[i] == cur[i]]
            .every((b) => b)) {
      return;
    }
    final m = Map<String, Object?>.from(existing);
    if (next.isEmpty) {
      m.remove('clinics');
    } else {
      m['clinics'] = next;
    }
    settings.set(StaffStore.rowKey(id), m);
  }

  /// عيادات الموظف [id] من الصف الحيّ (فارغة = الكل).
  List<String> clinicsOf(String id) {
    final v = settings.get(StaffStore.rowKey(id));
    return v is Map ? staffClinicsOf(Map<String, Object?>.from(v)) : const [];
  }
}
