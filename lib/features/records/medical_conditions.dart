/// م345 — **قائمةُ الأمراض العامة قابلةٌ للتعديل من الإعدادات — ومتزامنة**
///
/// ## طلبُ المالك (2026-09-03)
///
/// «الأمراض العامة ببطاقة الملاحظات الطبية ثابت حالياً — أضف خيار بالإعدادات
/// يجعل إمكانية إضافة أمراض أخرى أو التعديل على الحالي ممكنة أو حذف، وتزامن
/// سحابياً».
///
/// ## القياسُ قبل التغيير
///
/// `medConditions` ثابتٌ في الكود (`medical_info_dialog.dart`، 8 عناصر)،
/// وقاعدةُ «حمل للإناث فقط» مبنيةٌ على الاسم. ولا مفتاحَ في `app.config`
/// لهذه القائمة.
///
/// ## التصميم
///
/// * المصدرُ `config.medConditions` (قائمةُ نصوص). الغيابُ أو الفراغُ ⇒
///   **الافتراضياتُ الثمانيةُ** كما كانت — فلا يتغيّر شيءٌ عند من لم يعدّل.
/// * التزامن: مفتاحٌ غيرُ مدرجٍ في `configStrategy.fields` ⇒ **3-way LWW**
///   للقائمة كلِّها (`descriptors.dart`: «any unlisted config key → 3-way
///   LWW»). حذفٌ على جهازٍ يصل الآخرَ — بلا واصفٍ جديد.
/// * 🔴 **حذفُ مرضٍ من القائمة لا يمحو ما سُجّل للمرضى**: المريضُ الذي حُفظ
///   له «الربو» قبل حذفه يبقى «الربو» في بطاقته موسوماً «سابق». لا نقصَ
///   صامت — وهو قرارٌ افتراضيٌّ عُرض على المالك في الخطة.
library;

/// القائمةُ الحرفيةُ الأصلية — MED_CONDITIONS (م109).
const List<String> kDefaultMedConditions = [
  'السكري', 'ضغط الدم', 'حمل', 'أمراض القلب',
  'الغدة الدرقية', 'حساسية الأدوية', 'الربو', 'أمراض الكلى',
];

/// مفتاحُ القائمة في `app.config`.
const String kMedConditionsCfgKey = 'medConditions';

/// قائمةُ الأمراض من الإعدادات — أو الافتراضياتُ حين لا قائمةَ صالحة.
///
/// تُنقّى: نصوصٌ غيرُ فارغةٍ مشذّبةٌ بلا تكرار (بترتيبها). قائمةٌ خاويةٌ
/// بعد التنقية تُعامَل كغياب — فلا يستطيع تعديلٌ خاطئٌ إخفاءَ القسم كلِّه.
List<String> medConditionsOf(Map<String, Object?>? config) {
  final raw = config?[kMedConditionsCfgKey];
  if (raw is! List) return kDefaultMedConditions;
  final seen = <String>{};
  final out = <String>[
    for (final e in raw)
      if ('$e'.trim().isNotEmpty && seen.add('$e'.trim())) '$e'.trim(),
  ];
  return out.isEmpty ? kDefaultMedConditions : out;
}

/// القائمةُ التي يعرضها الحوار: الأمراضُ المضبوطةُ **وبعدها** ما حُفظ للمريض
/// ولم يبقَ في القائمة (موسوماً «سابق» في العرض) — فلا يختفي مرضٌ مسجَّل.
List<String> medConditionsForPatient(
  List<String> configured,
  Iterable<String> saved,
) =>
    [
      ...configured,
      for (final s in saved)
        if (s.trim().isNotEmpty && !configured.contains(s.trim())) s.trim(),
    ];
