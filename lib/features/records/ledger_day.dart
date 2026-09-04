/// م356/م357 — **اليومُ المفتوحُ في «دخل اليوم» — هاتفٌ ومكتبٌ بودجاتٍ مشتركة**
///
/// ## بلاغُ المالك (2026-09-04)
///
/// م356: «التاريخُ بدل أن يكتب السنة … نقرتان على البطاقة ⇒ تتوهّج وتسمح
/// بالتنقّل بين الأيام الماضية · لا تقدّمَ بعد اليوم الحقيقي · نقرةٌ تُثبِّت ·
/// زرُّ + بتاريخ اليوم المفتوح · ضغطٌ مطوّل يعود لليوم».
///
/// م357 (بعد تجربة 2298): «التوهّجُ قويٌّ جداً — اجعله بسيطاً حول حافة المربّع ·
/// السحبُ ليس على المربّع بل على وسط الشاشة (بين البحث وشريط التنقّل) · اعكس
/// الأسهمَ · تعليماتُ «اسحب للتنقّل» إشعارٌ ثانيتَين وسط الشاشة من الأسفل ·
/// التاريخُ: الشهر رقم - اليوم رقم - اليوم كتابة».
///
/// ## التصميم
///
/// * **مصدرٌ واحد** [ledgerDayProvider] (`YYYY-MM-DD`) تقرؤه شاشتا الهاتف
///   والمكتب وزرُّ + وورقةُ الزيارة السريعة؛ و[ledgerDayArmedProvider] حالةُ
///   التسليح.
/// * **البطاقةُ** ([LedgerDayGestures]): نقرتان ⇒ تسليحٌ + إشعارُ تلميحٍ ثانيتَين
///   + إطارٌ ذهبيٌّ رفيعٌ حول الحافة؛ نقرةٌ ⇒ تثبيت؛ ضغطٌ مطوّل ⇒ اليوم؛ وعلى
///   المكتب تلتقط الأسهم.
/// * **منطقةُ السحب** ([LedgerSwipeArea]) تُلبس جدولَ اليوم (وسطُ الشاشة) لا
///   البطاقةَ: حين مُسلَّحاً، **سحبٌ يساراً / السهمُ الأيسر ⇒ يومٌ أقدم**،
///   **سحبٌ يميناً / السهمُ الأيمن ⇒ يومٌ أحدث** بسقف اليوم الحقيقي
///   ([shiftLedgerDay] لا تتجاوزه أبداً).
/// * الدوالُّ نقيّةٌ ([ledgerDayLabel] · [shiftLedgerDay]) كي تُختبر وحدَها.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show KeyDownEvent, KeyRepeatEvent, LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart' show StateProvider;

import '../../core/theme/app_theme.dart';
import '../../core/utils/js_compat.dart' show getCurrentDate;
import '../../core/widgets/app_toast.dart' show showAppToast;

/// أيامُ الأسبوع بفهرس `DateTime.weekday` (1 = الاثنين … 7 = الأحد).
const List<String> kLedgerWeekdays = [
  'الاثنين', 'الثلاثاء', 'الأربعاء', 'الخميس', 'الجمعة', 'السبت', 'الأحد',
];

/// نصُّ إشعار التلميح عند التسليح (الهاتف).
const String kLedgerSwipeHint = 'اسحب يساراً للأيام السابقة ويميناً للعودة';

/// نصُّ إشعار التلميح عند التسليح (المكتب).
const String kLedgerArrowsHint = 'السهمُ الأيسر للأيام السابقة والأيمن للعودة';

/// مدةُ إشعار التلميح.
const Duration kLedgerHintDuration = Duration(seconds: 2);

/// اليومُ المفتوحُ في دفتر اليوم — الافتراضُ اليومُ الحقيقي.
final ledgerDayProvider = StateProvider<String>((_) => getCurrentDate());

/// التسليح: بعد نقرتَين تسمح منطقةُ السحب/الأسهم بالتنقّل بين الأيام.
final ledgerDayArmedProvider = StateProvider<bool>((_) => false);

String _two(int v) => v.toString().padLeft(2, '0');

/// `YYYY-MM-DD` من تاريخ.
String ymdOf(DateTime d) => '${d.year.toString().padLeft(4, '0')}-${_two(d.month)}-${_two(d.day)}';

/// «09-04 - الجمعة» (الشهر - اليوم - اسمُ اليوم)، والسنةُ **فقط** حين تختلف
/// عن سنة [today]: «2025-12-31 - الأربعاء».
String ledgerDayLabel(String ymd, {required String today}) {
  final d = DateTime.tryParse(ymd);
  if (d == null) return ymd;
  final t = DateTime.tryParse(today);
  final md = '${_two(d.month)}-${_two(d.day)}';
  final datePart = (t != null && t.year == d.year) ? md : '${d.year}-$md';
  return '$datePart - ${kLedgerWeekdays[d.weekday - 1]}';
}

/// «دخل اليوم» لليوم الحقيقي، و«دخل يوم» لما سواه.
String ledgerTitleFor(String ymd, {required String today}) =>
    ymd == today ? 'دخل اليوم' : 'دخل يوم';

/// إزاحةُ يومٍ بـ[delta] أياماً **بسقف [today]**: لا مستقبلَ أبداً.
/// (البناءُ بـ`DateTime(y, m, d + delta)` لا `add(Duration)` كي لا تُسقطنا
/// ساعةُ التوقيت الصيفي يوماً.)
String shiftLedgerDay(String ymd, int delta, {required String today}) {
  final d = DateTime.tryParse(ymd) ?? DateTime.tryParse(today) ?? DateTime.now();
  final n = ymdOf(DateTime(d.year, d.month, d.day + delta));
  return n.compareTo(today) > 0 ? today : n;
}

/// اليومُ المفتوحُ إن لم يكن اليومَ الحقيقي (لتاريخ الإدخال الافتراضي في
/// زرّ + وورقة الزيارة السريعة)، وإلا `null` = السلوكُ القائم.
String? ledgerOpenDayOrNull(String day) => day == getCurrentDate() ? null : day;

/// يزيح اليومَ المفتوح (حين مُسلَّحاً): سالبٌ = أقدم، موجبٌ = أحدث بسقف اليوم.
void shiftLedgerDayBy(WidgetRef ref, int delta) {
  final n = ref.read(ledgerDayProvider.notifier);
  n.state = shiftLedgerDay(n.state, delta, today: getCurrentDate());
}

/// م358 — الخروجُ من شاشة الدفتر (تبويبٌ آخر أو شاشةٌ أخرى) يعيد اليومَ
/// الحقيقيَّ ويُطفئ التسليحَ: يُنادى من `dispose` الشاشتَين (هاتف ومكتب)
/// **بحاوٍ التُقط في `initState`** — `ref` لا يُقرأ أثناء `dispose`.
/// أفضلُ جهد: لا يرمي إن كان الحاويُ قد أُغلق.
void resetLedgerDay(ProviderContainer container) {
  // بعد الإطار: نزعُ الشاشة يقع أثناء بناء الإطار، وتغييرُ مزوّدٍ حينها يوسم
  // ودجاتٍ تُنزَع للبناء فيُرمى — فالإعادةُ تُؤجَّل إلى ما بعد الإطار.
  WidgetsBinding.instance.addPostFrameCallback((_) {
    try {
      container.read(ledgerDayArmedProvider.notifier).state = false;
      container.read(ledgerDayProvider.notifier).state = getCurrentDate();
    } catch (_) {/* الحاويُ أُغلق مع الشاشة — لا شيءَ يُعاد */}
  });
}

/// غلافُ البطاقة الخضراء — نقرتان (تسليح + تلميح + إطارٌ رفيع) · نقرةٌ (تثبيت)
/// · ضغطٌ مطوّل (اليوم) · الأسهمُ على المكتب. **لا سحبَ هنا** (م357).
class LedgerDayGestures extends ConsumerStatefulWidget {
  const LedgerDayGestures({
    super.key,
    required this.child,
    this.desktop = false,
    this.radius = 16,
  });

  final Widget child;

  /// المكتب: يلتقط الأسهمَ من لوحة المفاتيح حين مُسلَّحاً.
  final bool desktop;
  final double radius;

  @override
  ConsumerState<LedgerDayGestures> createState() => _LedgerDayGesturesState();
}

class _LedgerDayGesturesState extends ConsumerState<LedgerDayGestures> {
  final _focus = FocusNode(debugLabel: 'ledger-day');

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  bool get _armed => ref.read(ledgerDayArmedProvider);

  void _arm() {
    ref.read(ledgerDayArmedProvider.notifier).state = true;
    _focus.requestFocus();
    // م357 — التعليماتُ إشعارٌ ثانيتَين وسط الشاشة من الأسفل، لا شريطاً في البطاقة.
    showAppToast(
      context,
      widget.desktop ? kLedgerArrowsHint : kLedgerSwipeHint,
      duration: kLedgerHintDuration,
    );
  }

  void _disarm() => ref.read(ledgerDayArmedProvider.notifier).state = false;

  void _backToToday() {
    ref.read(ledgerDayProvider.notifier).state = getCurrentDate();
    _disarm();
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    if (!_armed) return KeyEventResult.ignored;
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
    // م357 — مقلوبٌ بطلب المالك: الأيسرُ أقدم، الأيمنُ أحدث (بسقف اليوم).
    if (e.logicalKey == LogicalKeyboardKey.arrowLeft) {
      shiftLedgerDayBy(ref, -1);
      return KeyEventResult.handled;
    }
    if (e.logicalKey == LogicalKeyboardKey.arrowRight) {
      shiftLedgerDayBy(ref, 1);
      return KeyEventResult.handled;
    }
    if (e.logicalKey == LogicalKeyboardKey.escape) {
      _disarm();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final armed = ref.watch(ledgerDayArmedProvider);
    final r = BorderRadius.circular(widget.radius);
    return Focus(
      focusNode: _focus,
      onKeyEvent: _onKey,
      child: GestureDetector(
        key: const Key('ledger-day-card'),
        behavior: HitTestBehavior.opaque,
        onDoubleTap: _arm,
        onTap: armed ? _disarm : null,
        onLongPress: _backToToday,
        child: Stack(
          children: [
            widget.child,
            // م357 — توهّجٌ بسيطٌ حول الحافة: إطارٌ ذهبيٌّ رفيعٌ وظلٌّ خفيف —
            // كان ظلاً ذهبياً كثيفاً يغمر البطاقة.
            if (armed)
              Positioned.fill(
                key: const Key('ledger-day-armed'),
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: r,
                      border: Border.all(color: BrandColors.gold, width: 1.4),
                      boxShadow: [
                        BoxShadow(
                          color: BrandColors.gold.withValues(alpha: .35),
                          blurRadius: 6,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// منطقةُ السحب — تُلبس جدولَ اليوم (وسطُ الشاشة بين البحث وشريط التنقّل):
/// حين مُسلَّحاً، سحبٌ يساراً ⇒ يومٌ أقدم، وسحبٌ يميناً ⇒ يومٌ أحدث بسقف اليوم.
/// غيرَ مُسلَّحٍ لا تلتقط شيئاً (التمريرُ العموديُّ للجدول لا يُمسّ في الحالَين).
class LedgerSwipeArea extends ConsumerWidget {
  const LedgerSwipeArea({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final armed = ref.watch(ledgerDayArmedProvider);
    return GestureDetector(
      key: const Key('ledger-swipe-area'),
      behavior: HitTestBehavior.translucent,
      onHorizontalDragEnd: armed
          ? (d) {
              final v = d.primaryVelocity ?? 0;
              if (v < -120) {
                shiftLedgerDayBy(ref, -1); // يساراً ⇒ أقدم
              } else if (v > 120) {
                shiftLedgerDayBy(ref, 1); // يميناً ⇒ أحدث (بسقف اليوم)
              }
            }
          : null,
      child: child,
    );
  }
}
