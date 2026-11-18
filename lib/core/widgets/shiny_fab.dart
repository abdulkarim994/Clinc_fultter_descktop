/// م468/ب — استعادة التوهج النابض السابق مع إبقاء شريط اللمعان المتحرك
/// محذوفاً. التدرج والزر يبقيان ثابتين مع الحفاظ على استجابة اللمس.
///
/// م107 — استُخرجت من شاشة ملف المريض إلى مكوّن مشترك: تستعملها بطاقة
/// المريض (الزيارة السريعة) **والصدفة** (زر «+» بالرئيسية) بهوية واحدة
/// حرفياً (طلب المالك: تطابق تام).
library;

import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import '../theme/phone_glass_theme.dart';

class ShinyFab extends StatefulWidget {
  const ShinyFab({
    super.key,
    required this.tooltip,
    required this.onTap,
    this.icon = Icons.add_rounded, // م172 — أيقونة قابلة للتخصيص
    this.gradient, // م172 — تدرج بديل (الافتراضي أخضر العلامة حرفياً)
    this.glowColor, // لون التوهج النابض (للتوافق مع الاستدعاءات القائمة)
    this.size = 58, // م172 — نسخة مصغرة لأزرار الأشعة المتراصة
  });

  final String tooltip;
  final VoidCallback onTap;

  /// م172 — أيقونة الزر (زر الحجز/الدفعة/التصوير...) — الافتراضي «+».
  final IconData icon;

  /// م172 — تدرج بديل بهوية التطبيق (مثل الذهبي للدفعات) — null = الأخضر.
  final Gradient? gradient;

  /// لون التوهج النابض — null = اللون الأساسي للزر.
  final Color? glowColor;

  /// م172 — قطر الدائرة (58 الافتراضي؛ 48 للأزرار المتراصة).
  final double size;

  @override
  State<ShinyFab> createState() => _ShinyFabState();
}

class _ShinyFabState extends State<ShinyFab>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2200),
  );

  @override
  void initState() {
    super.initState();
    if (!WidgetsBinding.instance.runtimeType.toString().contains('Test')) {
      _controller.repeat();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduceMotion =
        GlassColors.active(context) &&
        (MediaQuery.disableAnimationsOf(context) ||
            MediaQuery.accessibleNavigationOf(context));
    if (reduceMotion) {
      _controller.stop();
      _controller.value = 0;
    } else if (!_controller.isAnimating &&
        !WidgetsBinding.instance.runtimeType.toString().contains('Test')) {
      _controller.repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final glass = GlassColors.active(context);
    final colors = GlassColors.of(context);
    final side = widget.size;
    final base = glass ? colors.brandIcon : BrandColors.brand600;
    return Tooltip(
      message: widget.tooltip,
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          final t = _controller.value;
          // استعادة التوهج النابض السابق فقط؛ لا شريط لمعان متحرك.
          final glow = 0.35 + 0.2 * (0.5 - (t - 0.5).abs()) * 2;
          return Container(
            width: side,
            height: side,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient:
                  widget.gradient ??
                  (glass
                      ? LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [colors.brandIcon, colors.gold],
                        )
                      : BrandColors.brandGradient),
              border: Border.all(
                color: glass
                    ? colors.line.withValues(alpha: .85)
                    : const Color.fromRGBO(201, 162, 75, .48),
                width: 1.2,
              ),
              boxShadow: [
                BoxShadow(
                  color: (widget.glowColor ?? base).withValues(alpha: glow),
                  blurRadius: 18,
                  spreadRadius: 1,
                ),
                BoxShadow(
                  color: glass
                      ? const Color(0x66030B24)
                      : const Color.fromRGBO(10, 48, 36, .34),
                  blurRadius: 12,
                  offset: const Offset(0, 6),
                ),
              ],
            ),
            child: Material(
                    color: Colors.transparent,
                    shape: const CircleBorder(),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: widget.onTap,
                      splashColor: Colors.white.withValues(alpha: .18),
                      highlightColor: Colors.white.withValues(alpha: .10),
                      child: SizedBox(
                        width: side,
                        height: side,
                        child: Icon(
                          widget.icon,
                          size: side * 27 / 58,
                          color: glass && widget.gradient == null
                              ? colors.inkInverse
                              : Colors.white,
                        ),
                      ),
                    ),
                  ),
          );
        },
      ),
    );
  }
}
