library;

import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import '../theme/phone_glass_theme.dart';

class ShinyFab extends StatelessWidget {
  const ShinyFab({
    super.key,
    required this.tooltip,
    required this.onTap,
    this.icon = Icons.add_rounded, // م172 — أيقونة قابلة للتخصيص
    this.gradient, // م172 — تدرج بديل (الافتراضي أخضر العلامة حرفياً)
    this.glowColor, // لون الظل (للتوافق مع الاستدعاءات القائمة)
    this.size = 58, // م172 — نسخة مصغرة لأزرار الأشعة المتراصة
  });

  final String tooltip;
  final VoidCallback onTap;

  /// م172 — أيقونة الزر (زر الحجز/الدفعة/التصوير...) — الافتراضي «+».
  final IconData icon;

  /// م172 — تدرج بديل بهوية التطبيق (مثل الذهبي للدفعات) — null = الأخضر.
  final Gradient? gradient;

  /// لون الظل — null = اللون الأساسي للزر.
  final Color? glowColor;

  /// م172 — قطر الدائرة (58 الافتراضي؛ 48 للأزرار المتراصة).
  final double size;

  @override
  Widget build(BuildContext context) {
    final glass = GlassColors.active(context);
    final colors = GlassColors.of(context);
    final side = size;
    return Tooltip(
      message: tooltip,
      child: Container(
        width: side,
        height: side,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient:
              gradient ??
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
              color: (glowColor ?? const Color(0xFF0D2B22)).withValues(
                alpha: .19,
              ),
              blurRadius: 7,
              offset: const Offset(0, 3),
            ),
          ],
        ),
        child: Material(
          color: Colors.transparent,
          shape: const CircleBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            splashColor: Colors.white.withValues(alpha: .18),
            highlightColor: Colors.white.withValues(alpha: .10),
            child: SizedBox(
              width: side,
              height: side,
              child: Icon(
                icon,
                size: side * 27 / 58,
                color: glass && gradient == null
                    ? colors.inkInverse
                    : Colors.white,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
