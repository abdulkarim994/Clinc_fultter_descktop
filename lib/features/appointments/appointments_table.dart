/// م231 — **مصدرٌ واحدٌ مذكّرٌ لجدول المواعيد، لكلتا النسختين.**
///
///  ## لماذا مزوّدٌ منفصل — وتصحيحٌ لما ظننتُه أولاً
///
///  كتبتُ أولاً أن «الانفصالَ صحيحٌ في الاتجاهين»: أن كتابةَ الموعد تزيد
///  `apptRev` وحدَه فلا تُبطل جداولَ المال. **وهذا أبطله القياس**: مسارٌ
///  حقيقيٌّ يكتب **سجلَّ زيارةٍ** يحمل حقلَ موعدٍ ثم يزيد `apptRev` وحدَه،
///  فأسقطت الحزمةُ ثلاثةَ اختبارات (م169) لأن الموعدَ المشتقَّ من السجل
///  اختفى من جدول الأسبوع. فصار `apptRev` مراقَباً في `MoneyTables` أيضاً.
///
///  ويبقى الملفُّ منفصلاً لسببٍ قائم: جدولُ المواعيد **ليس** جدولَ مال،
///  ولا يحتاجه إلا شاشاتُ المواعيد. فدمجُه في `MoneyTables` يُحمّل كلَّ
///  شاشةٍ ماليةٍ قراءةَ جدولٍ لا تستعمله.
///
///  ## المكسبُ المقيس
///
///  تبويبُ المواعيد يُعاد بناؤه عند **كلِّ نقرةٍ على يوم** (وعلى «اليوم»،
///  وعلى منتقي التاريخ، وعلى مرشّح الأرشيف) — ولا واحدةٌ منها تكتب صفاً.
///  وكان كلُّ بناءٍ يقرأ **أربعةَ جداولَ كاملة = 224.4 م.ث** عند 20 ألف صف.
///  الآن صفرُ قراءةٍ بعد الأولى.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/utils/js_compat.dart' show getCurrentDate;
import '../../core/utils/week_start.dart' show addDaysYmd;
import '../../data/repositories/appointments_repository.dart'
    show AppointmentsRepository;
import 'booking_scope.dart';
import 'appt_lifecycle.dart' show archivedIdsToPurge;
import 'appointments_tab.dart' show apptRevProvider;

/// A1 — عددُ أيام الماضي المقروءة في قوائم المواعيد (سياسةُ الاحتفاظ
/// المحلية: آخر شهر + كلُّ القادم).
const int kApptListBackDays = 31;

/// A1 — **نافذةُ المواعيد: من (اليوم − 31 يوماً) فصاعداً** بدل الجدول كاملاً.
/// استعلامٌ بنطاقٍ على idx_appts_date. الأسبوعُ المعروض يُقرأ بنطاقه
/// (getByDateRange) في الجدولة، والتعارضُ بيومِه، والسلسلةُ بـrepeatGroup،
/// والصفُّ المفرد بـgetById.
final appointmentsTableProvider = Provider<List<Map<String, Object?>>>((ref) {
  ref.watch(apptRevProvider);
  final today = getCurrentDate();
  final from = addDaysYmd(today, -kApptListBackDays);
  return scopeClinicBookingRows(
    ref.watch(reposProvider).appointments.getFromDate(from)
        .cast<Map<String, Object?>>(),
    ref.watch(clinicBookingScopeProvider),
  );
});

/// A1 — معرّفاتُ الأرشيف الواجبُ حذفُه (أقدم من يومين): النافذةُ + الصفوفُ
/// النهائيةُ الأقدمُ منها فقط — فالتنظيفُ لا يفوّت أرشيفاً قديماً ولا يقرأ
/// الماضيَ كلَّه.
List<String> apptArchivePurgeIds(AppointmentsRepository repo, String today) {
  final from = addDaysYmd(today, -kApptListBackDays);
  return archivedIdsToPurge([
    ...repo.getFromDate(from).cast<Map<String, Object?>>(),
    ...repo.getTerminalBefore(from).cast<Map<String, Object?>>(),
  ], today);
}

/// A1 — صفوفُ نطاقٍ [from,to] (شاملٌ) مفتاحُه سجلٌّ — لمن يحتاج نطاقاً مذكّراً.
final apptRangeProvider = Provider.autoDispose
    .family<List<Map<String, Object?>>, ({String from, String to})>((ref, k) {
  ref.watch(apptRevProvider);
  return scopeClinicBookingRows(
    ref.watch(reposProvider).appointments.getByDateRange(k.from, k.to)
        .cast<Map<String, Object?>>(),
    ref.watch(clinicBookingScopeProvider),
  );
});

/// FX2 — صفوفُ نطاقٍ [from,to] (شاملٌ) **أيّاً كان موقعُه**: داخل النافذةِ
/// (≥ اليوم−31) أو خارجَها (أسبوعٌ/يومٌ أقدم) — بالاستعلام بالنطاق على
/// idx_appts_date دائماً، فلا يُعرض يومٌ قديمٌ فارغاً وفي الجهاز صفوفُه.
/// (النافذةُ [appointmentsTableProvider] للقوائم فقط؛ أيّ عرضٍ بتاريخٍ
/// يختاره المستخدم يمرّ من هنا.)
List<Map<String, Object?>> apptRowsForRange(
  AppointmentsRepository repo,
  String from,
  String to,
) =>
    repo.getByDateRange(from, to).cast<Map<String, Object?>>();

/// هل النطاقُ يقع (كلُّه أو جزئياً) خارج نافذة القوائم؟
bool apptRangeOutsideWindow(String from, String today) =>
    from.compareTo(addDaysYmd(today, -kApptListBackDays)) < 0;
