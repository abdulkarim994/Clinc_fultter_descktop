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
///  يراقب **نبضتي البيانات وحدَهما**، وهما تُزادان **معاً** في
///  `bumpDataRevision` — فأيُّ كتابةٍ محلية أو دمجِ مزامنةٍ يُبطله فوراً،
///  ولا شيءَ غيرُ ذلك. فمرشّحاتُ الواجهة والبحثُ والعملةُ والإعداداتُ
///  تُعيد البناءَ **بلا قراءةٍ واحدة**.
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
import '../patients/patients_tab.dart' show patientsRevProvider;
import 'finance_screen.dart' show financeRevProvider;

typedef MoneyTables = ({
  List<Map<String, Object?>> records,
  List<Map<String, Object?>> prosthetics,
  List<Map<String, Object?>> debts,
});

final moneyTablesProvider = Provider<MoneyTables>((ref) {
  ref.watch(patientsRevProvider);
  ref.watch(financeRevProvider);
  final repos = ref.watch(reposProvider);
  return (
    records: repos.records.getAll().cast<Map<String, Object?>>(),
    prosthetics: repos.prosthetics.getAll().cast<Map<String, Object?>>(),
    debts: repos.debts.getAll().cast<Map<String, Object?>>(),
  );
});
