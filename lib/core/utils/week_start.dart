/// م-مرحلة6 — **بداية الأسبوع: السبت** (قرار المالك 2026-10-22).
///
/// مصدرٌ واحدٌ لكلِّ شاشةٍ تعرض أسابيع: شريط أيام الهاتف، شبكة الشهر
/// (`calendarCells`)، الجدولة الأسبوعية المكتبية، ونطاق قراءة المواعيد.
///
///  • الإعداد: مفتاحٌ بسيطٌ في `app.config` اسمه [kWeekStartKey] بقيمةٍ
///    افتراضيةٍ [kWeekStartDefault] = 'sat'. لا واجهةَ لتغييره (غير مطلوبة)،
///    وغيابُه أو قيمةٌ غير معروفة ⇒ السبت.
///  • التواريخ محليةٌ نصية `YYYY-MM-DD` كما في كل المشروع. الحساب بمنشئ
///    `DateTime(y, m, d - n)` المحلي لا بطرح `Duration` — فلا ينزلق يومٌ عند
///    تغيّر التوقيت الصيفي.
library;

/// مفتاح الإعداد في `app.config`.
const String kWeekStartKey = 'weekStart';

/// القيمة الافتراضية: السبت.
const String kWeekStartDefault = 'sat';

/// رقم يوم بداية الأسبوع (`DateTime.saturday`… ) من قيمة الإعداد.
/// 'sat' (الافتراضي) | 'sun' | 'mon' — وأي شيءٍ آخر ⇒ السبت.
int weekStartWeekday([Object? raw]) {
  switch ('${raw ?? kWeekStartDefault}'.trim().toLowerCase()) {
    case 'sun':
      return DateTime.sunday;
    case 'mon':
      return DateTime.monday;
    default:
      return DateTime.saturday;
  }
}

/// رقم يوم بداية الأسبوع من خريطة `app.config` (المفتاح [kWeekStartKey]).
int weekStartWeekdayOf(Map<String, Object?>? cfg) =>
    weekStartWeekday(cfg == null ? null : cfg[kWeekStartKey]);

/// كم يوماً يبعد [d] عن بداية أسبوعه (0..6).
int weekOffsetOf(DateTime d, {int startWeekday = DateTime.saturday}) =>
    (d.weekday - startWeekday + 7) % 7;

/// بداية أسبوع [d] (منتصف الليل المحلي). الافتراضي السبت.
DateTime weekStartOf(DateTime d, {int startWeekday = DateTime.saturday}) =>
    DateTime(d.year, d.month, d.day - weekOffsetOf(d, startWeekday: startWeekday));

/// `YYYY-MM-DD` محلي.
String ymdOf(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

/// يحلّل `YYYY-MM-DD` إلى منتصف ليلٍ محلي (null إن تعذّر).
DateTime? parseYmd(String s) {
  final d = DateTime.tryParse('${s.trim()}T00:00:00');
  return d == null ? null : DateTime(d.year, d.month, d.day);
}

/// [ymd] مُزاحاً بعدد [days] (محلياً، بلا انزلاق التوقيت الصيفي).
String addDaysYmd(String ymd, int days) {
  final d = parseYmd(ymd);
  if (d == null) return ymd;
  return ymdOf(DateTime(d.year, d.month, d.day + days));
}

/// بداية أسبوع تاريخٍ نصي `YYYY-MM-DD` (يعيد المُدخل إن تعذّر تحليله).
String weekStartYmd(String ymd, {int startWeekday = DateTime.saturday}) {
  final d = parseYmd(ymd);
  if (d == null) return ymd;
  return ymdOf(weekStartOf(d, startWeekday: startWeekday));
}

/// آخر يومٍ في أسبوع يبدأ بـ[weekStart] (`YYYY-MM-DD`).
String weekEndYmd(String weekStart) => addDaysYmd(weekStart, 6);

/// أسماء الأيام العربية الكاملة بترتيب `DateTime.weekday` (الاثنين=1).
const List<String> kArWeekdayNames = [
  'الاثنين', 'الثلاثاء', 'الأربعاء', 'الخميس', 'الجمعة', 'السبت', 'الأحد',
];

/// الاسم العربي الكامل ليومِ [d].
String arWeekdayName(DateTime d) => kArWeekdayNames[d.weekday - 1];
