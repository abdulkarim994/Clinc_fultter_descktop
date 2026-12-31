/// Optional, context-scoped phone palette. Classic tokens are never mutated.
library;

import 'dart:ui' show ImageFilter;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

// Honor the existing desktop-test guard without introducing a second flag.
// ignore: invalid_use_of_visible_for_testing_member
import '../desktop_ui_test_override.dart' show debugForceDesktopUi;
import 'app_theme.dart';

/// Platform-only gate: a narrow desktop window is still a desktop.
bool get phoneGlassAllowed =>
    // ignore: invalid_use_of_visible_for_testing_member
    debugForceDesktopUi != true &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS);

@immutable
class GlassColors extends ThemeExtension<GlassColors> {
  const GlassColors._(this._enabled);
  final bool _enabled;

  static GlassColors of(BuildContext context) =>
      active(context) ? const GlassColors._(true) : const GlassColors._(false);

  static bool active(BuildContext context) =>
      phoneGlassAllowed &&
      (Theme.of(context).extension<GlassColors>()?._enabled ?? false);

  bool get darkMode => _enabled ? true : BrandColors.darkMode;
  Color get brand900 =>
      _enabled ? const Color(0xFF06152F) : BrandColors.brand900;
  Color get brand700 =>
      _enabled ? const Color(0xFF173D8C) : BrandColors.brand700;
  Color get brand600 =>
      _enabled ? const Color(0xFF285DDA) : BrandColors.brand600;
  Color get brand => _enabled ? const Color(0xFF356EF1) : BrandColors.brand;
  Color get gold => _enabled ? const Color(0xFF9CCAFF) : BrandColors.gold;
  Color get goldLight =>
      _enabled ? const Color(0xFFD8E9FF) : BrandColors.goldLight;
  Color get goldDark =>
      _enabled ? const Color(0xFF79AEF8) : BrandColors.goldDark;
  Color get paperLight => _enabled ? brand900 : BrandColors.paperLight;
  Color get paperDark => _enabled ? brand900 : BrandColors.paperDark;
  Color get surfaceLight =>
      _enabled ? const Color(0xFF112A50) : BrandColors.surfaceLight;
  Color get surfaceDark =>
      _enabled ? const Color(0xFF112A50) : BrandColors.surfaceDark;
  Color get surface2Light =>
      _enabled ? const Color(0xFF193A69) : BrandColors.surface2Light;
  Color get surface2Dark =>
      _enabled ? const Color(0xFF193A69) : BrandColors.surface2Dark;
  Color get inkLight => _enabled ? Colors.white : BrandColors.inkLight;
  Color get inkDark => _enabled ? Colors.white : BrandColors.inkDark;
  Color get paper => _enabled ? brand900 : BrandColors.paper;
  Color get surface => _enabled ? surfaceDark : BrandColors.surface;
  Color get surface2 => _enabled ? surface2Dark : BrandColors.surface2;
  Color get ink => _enabled ? Colors.white : BrandColors.ink;
  Color get inkInverse => _enabled ? brand900 : BrandColors.inkInverse;
  Color get mut => _enabled ? const Color(0xFFC4DAFF) : BrandColors.mut;
  Color get mut2 => _enabled ? const Color(0xFFAAC9F6) : BrandColors.mut2;
  Color get faint => _enabled ? const Color(0xFF9CBCE7) : BrandColors.faint;
  Color get faint2 => _enabled ? const Color(0xFF7594BE) : BrandColors.faint2;
  Color get line => _enabled ? const Color(0x557FAFF5) : BrandColors.line;
  Color get strong => _enabled ? Colors.white : BrandColors.strong;
  Color get brandText =>
      _enabled ? const Color(0xFFE0EEFF) : BrandColors.brandText;
  Color get brandIcon =>
      _enabled ? const Color(0xFF7DDEFF) : BrandColors.brandIcon;
  Color get green => _enabled ? const Color(0xFF6EE7B7) : BrandColors.green;
  Color get expenseInk =>
      _enabled ? const Color(0xFFE7ADA5) : BrandColors.expenseInk;
  Color get red => _enabled ? const Color(0xFFFF9AAB) : BrandColors.red;
  Color get orange => _enabled ? const Color(0xFFFFCC80) : BrandColors.orange;
  LinearGradient get brandGradient => _enabled
      ? LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [brand900, const Color(0xFF123576), brand600],
        )
      : BrandColors.brandGradient;

  static const systemUiStyle = SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: Brightness.light,
    statusBarBrightness: Brightness.dark,
    systemNavigationBarColor: Color(0xFF06152F),
    systemNavigationBarIconBrightness: Brightness.light,
  );

  /// Install above Navigator, not around individual route bodies.
  static ThemeData theme(ThemeData classic) {
    if (!phoneGlassAllowed) return classic;
    const c = GlassColors._(true);
    final scheme =
        ColorScheme.fromSeed(
          seedColor: c.brand600,
          brightness: Brightness.dark,
        ).copyWith(
          primary: c.brand600,
          onPrimary: Colors.white,
          primaryContainer: c.brand700,
          onPrimaryContainer: c.ink,
          secondary: c.brandIcon,
          onSecondary: c.brand900,
          secondaryContainer: c.surface2,
          onSecondaryContainer: c.ink,
          tertiary: c.gold,
          onTertiary: c.brand900,
          surface: c.surface,
          onSurface: c.ink,
          onSurfaceVariant: c.mut,
          surfaceContainerLowest: c.brand900,
          surfaceContainerLow: c.surface,
          surfaceContainer: c.surface,
          surfaceContainerHigh: c.surface2,
          surfaceContainerHighest: c.surface2,
          outline: c.faint2,
          outlineVariant: c.line,
          error: c.red,
          onError: c.brand900,
        );
    final text = classic.textTheme.apply(bodyColor: c.ink, displayColor: c.ink);
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: BorderSide(color: c.line),
    );
    return classic.copyWith(
      brightness: Brightness.dark,
      colorScheme: scheme,
      extensions: [
        ...classic.extensions.values.where((e) => e is! GlassColors),
        c,
      ],
      scaffoldBackgroundColor: Colors.transparent,
      canvasColor: c.surface,
      cardColor: c.surface,
      dividerColor: c.line,
      disabledColor: c.faint2,
      hintColor: c.faint,
      textTheme: text,
      primaryTextTheme: classic.primaryTextTheme.apply(
        bodyColor: c.ink,
        displayColor: c.ink,
      ),
      iconTheme: IconThemeData(color: c.brandIcon),
      primaryIconTheme: IconThemeData(color: c.ink),
      appBarTheme: classic.appBarTheme.copyWith(
        backgroundColor: Colors.transparent,
        foregroundColor: c.ink,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        systemOverlayStyle: systemUiStyle,
      ),
      cardTheme: classic.cardTheme.copyWith(
        color: c.surface.withValues(alpha: .90),
        surfaceTintColor: Colors.transparent,
        shadowColor: c.brand900,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: c.line),
        ),
      ),
      dividerTheme: DividerThemeData(color: c.line),
      dialogTheme: DialogThemeData(
        backgroundColor: c.surface,
        surfaceTintColor: Colors.transparent,
        titleTextStyle: text.headlineSmall,
        contentTextStyle: text.bodyMedium,
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: c.surface,
        surfaceTintColor: Colors.transparent,
        textStyle: text.bodyMedium,
      ),
      menuTheme: MenuThemeData(
        style: MenuStyle(
          backgroundColor: WidgetStatePropertyAll(c.surface),
          surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: c.surface,
        modalBackgroundColor: c.surface,
        surfaceTintColor: Colors.transparent,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: c.surface2.withValues(alpha: .72),
        border: border,
        enabledBorder: border,
        focusedBorder: border.copyWith(
          borderSide: BorderSide(color: c.brandIcon, width: 2),
        ),
        labelStyle: TextStyle(color: c.mut),
        hintStyle: TextStyle(color: c.faint),
        prefixIconColor: c.brandIcon,
        suffixIconColor: c.brandIcon,
      ),
      textSelectionTheme: TextSelectionThemeData(
        cursorColor: c.brandIcon,
        selectionColor: c.brand.withValues(alpha: .5),
        selectionHandleColor: c.brandIcon,
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(foregroundColor: c.brandText),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: c.brandText,
          side: BorderSide(color: c.line),
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: c.brand600,
          foregroundColor: Colors.white,
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: c.brand600,
          foregroundColor: Colors.white,
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: c.surface,
        contentTextStyle: TextStyle(color: c.ink),
        actionTextColor: c.brandIcon,
      ),
      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(
          color: c.surface2,
          borderRadius: BorderRadius.circular(8),
        ),
        textStyle: TextStyle(color: c.ink),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith(
          (states) =>
              states.contains(WidgetState.selected) ? c.brandIcon : c.mut2,
        ),
        trackColor: WidgetStateProperty.resolveWith(
          (states) =>
              states.contains(WidgetState.selected) ? c.brand700 : c.surface2,
        ),
      ),
    );
  }

  @override
  GlassColors copyWith() => this;
  @override
  GlassColors lerp(covariant GlassColors? other, double t) =>
      // A missing target extension means the user is returning to classic.
      t < .5 ? this : (other ?? const GlassColors._(false));
}

/// Stable wrapper in both modes so switching never reparents the Navigator.
/// In classic mode the decoration paints nothing and the child is unchanged.
class GlassBackdrop extends StatelessWidget {
  const GlassBackdrop({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      gradient: GlassColors.active(context)
          ? GlassColors.of(context).brandGradient
          : null,
    ),
    child: child,
  );
}

/// Use sparingly on bounded cards, never as a full-screen blur.
class GlassPanel extends StatelessWidget {
  const GlassPanel({
    super.key,
    required this.child,
    this.padding,
    this.borderRadius,
  });
  final Widget child;
  final EdgeInsetsGeometry? padding;
  final BorderRadius? borderRadius;
  @override
  Widget build(BuildContext context) {
    final active = GlassColors.active(context);
    final c = GlassColors.of(context);
    final media = MediaQuery.maybeOf(context);
    final opaque =
        (media?.highContrast ?? false) || (media?.disableAnimations ?? false);
    final radius = borderRadius ?? BorderRadius.circular(20);
    // Keep every ancestor in place across preference/accessibility changes so
    // local child State, focus and form state survive without GlobalKey rescue.
    // Classic remains a visual/layout passthrough, even with explicit padding.
    return ClipRRect(
      borderRadius: radius,
      clipBehavior: active ? Clip.antiAlias : Clip.none,
      child: RepaintBoundary(
        child: BackdropFilter(
          enabled: active && !opaque,
          filter: ImageFilter.blur(sigmaX: 8, sigmaY: 8),
          child: DecoratedBox(
            decoration: active
                ? BoxDecoration(
                    color: opaque ? c.surface : c.surface.withValues(alpha: .86),
                    border: Border.all(color: c.line),
                    borderRadius: radius,
                  )
                : const BoxDecoration(),
            child: Padding(
              padding: active ? (padding ?? EdgeInsets.zero) : EdgeInsets.zero,
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}
