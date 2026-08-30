/// م230 — **مصدرٌ واحدٌ مذكّرٌ لجداول المال، لكلِّ الشاشات وكلتا النسختين.**
///
///  ## لماذا وُجد هذا الملف
///
///  بناه م225 داخل شاشةِ لوحةِ المكتب باسمٍ يبدأ بـ«desk»، فاستفادت منه
///  نسخةُ **المكتب** وحدَها — والاسمُ نفسُه كان جزءاً من سبب الغفلة. وسأل المالكُ: «الإصلاحُ على نسخة
///  الديسكتوب والهاتف صح؟» — والجوابُ المقيس كان **لا**.
///
///  فجردتُ الشاشاتَ غيرَ المكتبية فوجدتُ **سبعاً** تقرأ الجداولَ في `build`،
///  ومنها ما فيه العيبُ نفسُه حرفياً: `debts_section.dart` (ديونُ الهاتف)
///  فيها `onChanged: (_) => setState(() {})` مع `getAll()` في البناء — أي
///  **مسحٌ كاملٌ لكلِّ حرفٍ يُكتب**، وهو بالضبط ما أُصلح للمكتب في م225.
///
///  فنُقل المزوّدُ إلى ملفٍ محايدٍ وسُمّي باسمٍ لا يذكر منصّة، كي لا يعود
///  أحدٌ يظنّه خاصاً بالمكتب.
///
///  ## القيدُ الحاكمُ في تصميمه
///
///  يراقب **نبضاتِ البيانات وحدَها**: `patientsRev` و`financeRev` (تُزادان
///  معاً في `bumpDataRevision`) و`apptRev`. فأيُّ كتابةٍ محلية أو دمجِ
///  مزامنةٍ يُبطله فوراً، ولا شيءَ غيرُ ذلك. فمرشّحاتُ الواجهة والبحثُ
///  والعملةُ والإعداداتُ تُعيد البناءَ **بلا قراءةٍ واحدة**.
///
///  ودخولُ `apptRev` هنا **تصحيحٌ فرضه القياس** لا زينة: مسارٌ حقيقيٌّ يكتب
///  سجلَّ زيارةٍ يحمل حقلَ موعدٍ ثم يزيد `apptRev` وحدَه. ولمّا افترضتُ
///  الانفصالَ أسقطت الحزمةُ ثلاثةَ اختبارات (م169) لأن الموعدَ المشتقَّ
///  اختفى من جدول الأسبوع. والكتابةُ لكلِّ حرفٍ لا تمسّ `apptRev`، فلا
///  ينقص من المكسب شيء.
///
///  ولا يقرأ المصادقة — **درسُ م219** حيث أسقطت دورةُ اعتمادٍ 478 اختباراً.
///
///  ## ولماذا مصدرٌ **واحدٌ** لا واحدٌ لكلِّ شاشة
///
///  الشاشاتُ تقرأ **نفسَ الجداول الثلاثة**. فمصدرٌ لكلِّ شاشةٍ يعني نسخاً
///  متعدّدةً في الذاكرة، وعملاً مضاعفاً عند كلِّ نبضة، **واحتمالَ أن تُبطَل
///  إحداها دون الأخرى فتظهر شاشتان بأرقامٍ مختلفةٍ لحظةً**. فالوحدةُ هنا
///  قرارُ صحّةٍ قبل أن تكون قرارَ أداء.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../appointments/appointments_tab.dart' show apptRevProvider;
import '../patients/patients_tab.dart' show patientsRevProvider;
import 'finance_screen.dart' show financeRevProvider;

typedef MoneyTables = ({
  List<Map<String, Object?>> records,
  List<Map<String, Object?>> prosthetics,
  List<Map<String, Object?>> debts,
});

/// م280/ي-1 — **مفتاحُ القراءة المقصورة على الشهر. مطفأٌ افتراضياً.**
///
/// قاعدةُ المالك: كلُّ ميزةٍ عاليةِ الأثر تُشحن مطفأةً حتى يأذن بعد تجريب.
/// وإطفاؤه يُعيد السلوكَ القديمَ **لحظياً** بلا تحديثِ نسخة، لأن
/// [monthMoneyTablesProvider] يرجع حينها إلى الجداول الكاملة نفسِها.
///
/// المصدر: `app.config.scopedMonthReads` — قيمةٌ صريحةٌ `true` وحدَها تُشغّل.
bool scopedMonthReadsEnabled(Map<String, Object?> config) =>
    config['scopedMonthReads'] == true;

final scopedMonthReadsProvider = Provider<bool>(
    (ref) => scopedMonthReadsEnabled(ref.watch(appConfigProvider)));

/// م280/ي-1 — جداولُ المال **لشهرٍ واحد**: السجلاتُ والتركيباتُ من الفهرس،
/// **والديونُ كاملةٌ دائماً**.
///
/// ## متى يُستعمل هذا بدل [moneyTablesProvider]
///
/// في شاشةٍ **كلُّ ما تعرضه محسوبٌ على شهرٍ واحد** (الخزينة مثلاً). ولا
/// يُستعمل حيث يلزم مدىً أوسع: الأرشيفُ (كلُّ الشهور) · قائمةُ السنوات ·
/// المواعيدُ · دفترُ اليوم.
///
/// ## 🔴 لماذا الديونُ كاملةٌ ولا تُقصَر
///
/// (١) يُراجَع إليها **بالمعرّف** لتصنيف صفٍّ (`isProsDebtPay`) وقد يكون
/// الدَّينُ من شهرٍ آخرَ تماماً — فتقصيرُها يُغيّر أرقاماً (مُثبَتٌ في م279:
/// **98 حقلاً**). و(٢) قاعدةُ المالك: **الديونُ لا تُبرَّد أبداً**.
/// وجدولُها بلا عمود `date` أصلاً، فالتقصيرُ ممتنعٌ بنيوياً لا بشرطٍ يُنسى.
///
/// ## والإطفاءُ يعطي **نفسَ الكائن حرفياً**
///
/// عند الإطفاء يُعاد [moneyTablesProvider] نفسُه — لا نسخةٌ ولا مسارٌ
/// موازٍ — فلا يمكن أن يتباعد السلوكان ما دام المفتاحُ مطفأً.
final monthMoneyTablesProvider =
    Provider.family<MoneyTables, String>((ref, month) {
  if (!ref.watch(scopedMonthReadsProvider)) {
    return ref.watch(moneyTablesProvider);
  }
  // نفسُ النبضات التي يراقبها المصدرُ الكامل — فلا يُفقد إبطالٌ.
  ref.watch(patientsRevProvider);
  ref.watch(financeRevProvider);
  ref.watch(apptRevProvider);
  final repos = ref.watch(reposProvider);
  return (
    records: repos.records.getForMonth(month).cast<Map<String, Object?>>(),
    prosthetics:
        repos.prosthetics.getForMonth(month).cast<Map<String, Object?>>(),
    debts: repos.debts.getAll().cast<Map<String, Object?>>(),
  );
});

final moneyTablesProvider = Provider<MoneyTables>((ref) {
  ref.watch(patientsRevProvider);
  ref.watch(financeRevProvider);
  // م231 — **نبضةُ المواعيد نبضةُ بياناتٍ أيضاً، بالقياس لا بالافتراض.**
  //
  // كتبتُ أولاً أن الانفصالَ صحيحٌ في الاتجاهين، فأسقطت الحزمةُ ثلاثةَ
  // اختبارات: مسارٌ حقيقيٌّ يكتب **سجلَّ زيارةٍ** يحمل حقلَ موعدٍ ثم يزيد
  // `apptRev` **وحدَه**، فبقيت جداولُ المال على نسختها القديمة واختفى
  // الموعدُ المشتقُّ من جدول الأسبوع. فالافتراضُ كان خاطئاً والقياسُ أصلحه.
  //
  // والثمنُ ضئيلٌ ومحسوب: الحجزُ فعلُ مستخدمٍ نادرٌ (مرّاتٌ في الساعة) لا
  // حرفٌ في حقلِ بحث — فيُعيد قراءةً واحدةً بعده. أمّا الكتابةُ لكلِّ حرف
  // فلا تمسّ `apptRev` إطلاقاً، فكلُّ مكاسبِ م225…م231 باقيةٌ كما هي.
  ref.watch(apptRevProvider);
  final repos = ref.watch(reposProvider);
  return (
    records: repos.records.getAll().cast<Map<String, Object?>>(),
    prosthetics: repos.prosthetics.getAll().cast<Map<String, Object?>>(),
    debts: repos.debts.getAll().cast<Map<String, Object?>>(),
  );
});
