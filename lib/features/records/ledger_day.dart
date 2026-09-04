/// م356 — **اليومُ المفتوحُ في «دخل اليوم» — هاتفٌ ومكتبٌ بودجةٍ واحدة**
///
/// ## بلاغُ المالك (2026-09-04)
///
/// «التاريخُ بدل أن يكتب السنة: الشهرُ وتاريخُ اليوم وجنبهم اليوم، والسنةُ
/// فقط حين ننتقل إلى سنةٍ ماضية · نقرتان على البطاقة (نقرتان بالماوس على
/// المكتب) ⇒ تتوهّج وتسمح بالسحب يميناً/يساراً (أو الأسهم على المكتب)
/// للتنقّل بين إدخالات الأيام الماضية · لا يمكن التقدّمُ بعد اليوم الحقيقي ·
/// نقرةٌ واحدة تُثبِّت اليومَ المختار ويتوقّف التوهّج · زرُّ + يفتح بتاريخ
/// اليوم المفتوح · ضغطٌ مطوّل يعود فوراً لليوم».
///
/// ## التصميم
///
/// * **مصدرٌ واحد** [ledgerDayProvider] (`YYYY-MM-DD`) تقرؤه شاشتا الهاتف
///   والمكتب وزرُّ + وورقةُ الزيارة السريعة؛ و[ledgerDayArmedProvider] حالةُ
///   التوهّج (التسليح).
/// * **الاتجاه**: السحبُ يميناً / السهمُ الأيمن ⇒ يومٌ **أقدم** (الرجوعُ في
///   العربية يميناً — كسهم الرجوع في م353)، والسحبُ يساراً / السهمُ الأيسر ⇒
///   يومٌ أحدث بسقف اليوم الحقيقي ([shiftLedgerDay] لا تتجاوزه أبداً).
/// * الدوالُّ نقيّةٌ ([ledgerDayLabel] · [shiftLedgerDay]) كي تُختبر وحدَها.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show KeyDownEvent, KeyRepeatEvent, LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart' show StateProvider;

import '../../core/theme/app_theme.dart';
import '../../core/utils/js_compat.dart' show getCurrentDate;

/// أيامُ الأسبوع بفهرس `DateTime.weekday` (1 = الاثنين … 7 = الأحد).
const List<String> kLedgerWeekdays = [
  'الاثنين', 'الثلاثاء', 'الأربعاء', 'الخميس', 'الجمعة', 'السبت', 'الأحد',
];

const List<String> kLedgerMonths = [
  'يناير', 'فبراير', 'مارس', 'أبريل', 'مايو', 'يونيو',
  'يوليو', 'أغسطس', 'سبتمبر', 'أكتوبر', 'نوفمبر', 'ديسمبر',
];

/// اليومُ المفتوحُ في دفتر اليوم — الافتراضُ اليومُ الحقيقي.
final ledgerDayProvider = StateProvider<String>((_) => getCurrentDate());

/// التسليح (التوهّج): بعد نقرتَين تسمح البطاقةُ بالتنقّل بين الأيام.
final ledgerDayArmedProvider = StateProvider<bool>((_) => false);

String _two(int v) => v.toString().padLeft(2, '0');

/// `YYYY-MM-DD` من تاريخ.
String ymdOf(DateTime d) => '${d.year.toString().padLeft(4, '0')}-${_two(d.month)}-${_two(d.day)}';

/// «الجمعة 4 سبتمبر» — والسنةُ **فقط** حين تختلف عن سنة [today].
String ledgerDayLabel(String ymd, {required String today}) {
  final d = DateTime.tryParse(ymd);
  if (d == null) return ymd;
  final t = DateTime.tryParse(today);
  final base = '${kLedgerWeekdays[d.weekday - 1]} ${d.day} ${kLedgerMonths[d.month - 1]}';
  return (t != null && t.year == d.year) ? base : '$base ${d.year}';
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

/// غلافُ إيماءات البطاقة الخضراء — يُلبس بطاقةَ الهاتف وبطاقةَ المكتب معاً.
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
  }

  void _disarm() => ref.read(ledgerDayArmedProvider.notifier).state = false;

  void _shift(int delta) {
    final n = ref.read(ledgerDayProvider.notifier);
    n.state = shiftLedgerDay(n.state, delta, today: getCurrentDate());
  }

  void _backToToday() {
    ref.read(ledgerDayProvider.notifier).state = getCurrentDate();
    _disarm();
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    if (!_armed) return KeyEventResult.ignored;
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
    if (e.logicalKey == LogicalKeyboardKey.arrowRight) {
      _shift(-1); // → الأقدم (اتجاهُ الرجوع في العربية)
      return KeyEventResult.handled;
    }
    if (e.logicalKey == LogicalKeyboardKey.arrowLeft) {
      _shift(1); // ← الأحدث بسقف اليوم
      return KeyEventResult.handled;
    }
    if (e.logicalKey == LogicalKeyboardKey.escape) {
      _disarm();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _onSwipe(DragEndDetails d) {
    final v = d.primaryVelocity ?? 0;
    if (v > 120) {
      _shift(-1); // سحبٌ يميناً ⇒ يومٌ أقدم
    } else if (v < -120) {
      _shift(1); // سحبٌ يساراً ⇒ يومٌ أحدث (بسقف اليوم)
    }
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
        onHorizontalDragEnd: armed ? _onSwipe : null,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
          decoration: BoxDecoration(
            borderRadius: r,
            boxShadow: armed
                ? [
                    BoxShadow(
                      color: BrandColors.gold.withValues(alpha: .85),
                      blurRadius: 18,
                      spreadRadius: 1.5,
                    ),
                  ]
                : const [],
          ),
          child: Stack(
            children: [
              widget.child,
              if (armed)
                Positioned(
                  key: const Key('ledger-day-armed'),
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: IgnorePointer(
                    child: Container(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      decoration: BoxDecoration(
                        color: const Color.fromRGBO(0, 0, 0, .28),
                        borderRadius: BorderRadius.vertical(
                          bottom: Radius.circular(widget.radius),
                        ),
                      ),
                      child: Text(
                        widget.desktop
                            ? '◂ ▸ الأسهم تنقّل بين الأيام · نقرة للتثبيت · ضغط مطوّل لليوم'
                            : '◂ ▸ اسحب للتنقّل بين الأيام · نقرة للتثبيت · ضغط مطوّل لليوم',
                        textAlign: TextAlign.center,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: BrandColors.goldLight,
                          fontSize: 9.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
