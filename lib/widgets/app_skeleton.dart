/// Unified skeleton loading system (§16):
///   • [AppSkeletonScope] — drives a single shared [AnimationController] with
///     opacity-only [FadeTransition] inside [RepaintBoundary], respects
///     [MediaQuery.disableAnimationsOf], and pauses on non-resumed app
///     lifecycle states via [WidgetsBindingObserver].
///   • [AppSkeletonGate] — silent reveal gate using an [AnimationController]
///     (default 180ms, zero Timer / zero Future.delayed) with an invisible
///     bounds-preserving placeholder so fast operations never flash skeletons
///     and revealed skeletons cause zero layout shift.
///   • [AppSkeleton] — bounded (`kMaxSkeletonAnimatedItems = 8`), RTL & Dark
///     Mode aware skeleton variants ([AppSkeletonVariant]).
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Hard cap on simultaneously rendered/animated skeleton items per skeleton list.
const int kMaxSkeletonAnimatedItems = 8;

/// Default silent reveal delay before showing skeletons.
const Duration kDefaultSkeletonDelay = Duration(milliseconds: 180);

/// Visual presets for [AppSkeleton].
enum AppSkeletonVariant {
  textLine,
  patientCard,
  searchRow,
  kpiCard,
  tableRow,
  mediaTile,
  circle,
  custom,
}

class _AppSkeletonScopeInherited extends InheritedWidget {
  const _AppSkeletonScopeInherited({
    required this.opacity,
    required this.isAnimating,
    required this.textDirection,
    required super.child,
  });

  final Animation<double> opacity;
  final bool isAnimating;
  final TextDirection? textDirection;

  @override
  bool updateShouldNotify(_AppSkeletonScopeInherited oldWidget) =>
      opacity != oldWidget.opacity ||
      isAnimating != oldWidget.isAnimating ||
      textDirection != oldWidget.textDirection;
}

/// Shared pulse driver for descendant [AppSkeleton] widgets.
///
/// Uses a single [AnimationController] with [WidgetsBindingObserver] so the
/// ticker pauses automatically when the app is not [AppLifecycleState.resumed]
/// or when reduced motion ([MediaQuery.disableAnimationsOf]) is active.
class AppSkeletonScope extends StatefulWidget {
  const AppSkeletonScope({
    super.key,
    required this.child,
    this.duration = const Duration(milliseconds: 1100),
    this.enabled = true,
    this.textDirection,
  });

  final Widget child;
  final Duration duration;
  final bool enabled;
  final TextDirection? textDirection;

  /// Returns the shared opacity animation if an [AppSkeletonScope] ancestor exists.
  static Animation<double>? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<_AppSkeletonScopeInherited>()
      ?.opacity;

  /// Whether the nearest [AppSkeletonScope] ticker is currently animating.
  static bool isAnimatingOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<_AppSkeletonScopeInherited>()
          ?.isAnimating ??
      false;

  static TextDirection? textDirectionOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<_AppSkeletonScopeInherited>()
      ?.textDirection;

  @override
  State<AppSkeletonScope> createState() => _AppSkeletonScopeState();
}

class _AppSkeletonScopeState extends State<AppSkeletonScope>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _controller;
  late final Animation<double> _opacity;
  bool _resumed = true;
  bool _isAnimating = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: widget.duration);
    _opacity = Tween<double>(begin: 0.42, end: 0.92).animate(
      CurvedAnimation(parent: _controller, curve: Curves.easeInOut),
    );
    final life = WidgetsBinding.instance.lifecycleState;
    _resumed = life == null || life == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncAnimation();
  }

  @override
  void didUpdateWidget(covariant AppSkeletonScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.duration != widget.duration) {
      _controller.duration = widget.duration;
    }
    _syncAnimation();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final nextResumed = state == AppLifecycleState.resumed;
    if (nextResumed == _resumed) return;
    _resumed = nextResumed;
    _syncAnimation();
  }

  void _syncAnimation() {
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final tickerActive = TickerMode.valuesOf(context).enabled;
    final shouldAnimate =
        widget.enabled && _resumed && !disableAnimations && tickerActive;

    if (shouldAnimate) {
      if (!_controller.isAnimating) {
        _controller.repeat(reverse: true);
      }
      if (!_isAnimating) {
        setState(() => _isAnimating = true);
      }
    } else {
      if (_controller.isAnimating) {
        _controller.stop(canceled: false);
      }
      if (disableAnimations) {
        _controller.value = 0.7;
      }
      if (_isAnimating) {
        setState(() => _isAnimating = false);
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    Widget child = _AppSkeletonScopeInherited(
      opacity: _opacity,
      isAnimating: _isAnimating,
      textDirection: widget.textDirection,
      child: widget.child,
    );
    if (widget.textDirection != null) {
      child = Directionality(
        textDirection: widget.textDirection!,
        child: child,
      );
    }
    return child;
  }
}

/// Silent reveal gate that delays skeleton presentation by [delay] (default
/// 180ms) using an [AnimationController] (zero [Timer], zero [Future.delayed]).
///
/// While waiting inside the delay window, renders an invisible `Opacity(0.0)`
/// bounds-matching placeholder so fast operations draw zero skeletons and
/// delayed reveals cause zero layout shift.
class AppSkeletonGate extends StatefulWidget {
  const AppSkeletonGate({
    super.key,
    required this.isLoading,
    required this.skeletonBuilder,
    required this.builder,
    this.hasData = false,
    this.hasError = false,
    this.errorBuilder,
    this.delay = kDefaultSkeletonDelay,
    this.silentPlaceholder,
    this.placeholderWidth,
    this.placeholderHeight,
    this.textDirection,
  });

  final bool isLoading;
  final bool hasData;
  final bool hasError;
  final Duration delay;
  final WidgetBuilder? errorBuilder;
  final WidgetBuilder skeletonBuilder;
  final WidgetBuilder builder;
  final Widget? silentPlaceholder;
  final double? placeholderWidth;
  final double? placeholderHeight;
  final TextDirection? textDirection;

  @override
  State<AppSkeletonGate> createState() => _AppSkeletonGateState();
}

class _AppSkeletonGateState extends State<AppSkeletonGate>
    with SingleTickerProviderStateMixin {
  AnimationController? _delayController;
  bool _revealed = false;

  bool get _shouldGate =>
      widget.isLoading && !widget.hasData && !widget.hasError;

  @override
  void initState() {
    super.initState();
    if (_shouldGate) {
      if (widget.delay <= Duration.zero) {
        _revealed = true;
      } else {
        _startDelay();
      }
    }
  }

  void _startDelay() {
    _revealed = false;
    final ctl = _delayController ??= AnimationController(
      vsync: this,
      duration: widget.delay,
    )..addStatusListener(_onDelayStatus);
    ctl.duration = widget.delay;
    ctl.forward(from: 0);
  }

  void _onDelayStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed &&
        mounted &&
        _shouldGate &&
        !_revealed) {
      setState(() => _revealed = true);
    }
  }

  void _stopDelay() {
    _delayController?.stop();
    _delayController?.reset();
    _revealed = false;
  }

  @override
  void didUpdateWidget(covariant AppSkeletonGate oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldShouldGate =
        oldWidget.isLoading && !oldWidget.hasData && !oldWidget.hasError;

    if (!_shouldGate) {
      _stopDelay();
      return;
    }

    if (!oldShouldGate) {
      if (widget.delay <= Duration.zero) {
        _revealed = true;
      } else {
        _startDelay();
      }
      return;
    }

    if (oldWidget.delay != widget.delay && !_revealed) {
      if (widget.delay <= Duration.zero) {
        _delayController?.stop();
        _revealed = true;
      } else {
        _startDelay();
      }
    }
  }

  @override
  void dispose() {
    _delayController?.removeStatusListener(_onDelayStatus);
    _delayController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    Widget wrapDir(Widget child) {
      final dir = widget.textDirection;
      return dir == null ? child : Directionality(textDirection: dir, child: child);
    }

    if (widget.hasError && !widget.hasData && widget.errorBuilder != null) {
      return wrapDir(widget.errorBuilder!(context));
    }

    if (!_shouldGate) {
      return wrapDir(widget.builder(context));
    }

    if (!_revealed) {
      return wrapDir(
        Opacity(
          opacity: 0.0,
          child: IgnorePointer(
            child: ExcludeSemantics(
              child: widget.silentPlaceholder ??
                  SizedBox(
                    width: widget.placeholderWidth,
                    height: widget.placeholderHeight,
                  ),
            ),
          ),
        ),
      );
    }

    final skeleton = widget.skeletonBuilder(context);
    if (AppSkeletonScope.maybeOf(context) != null) {
      return wrapDir(skeleton);
    }
    return AppSkeletonScope(
      textDirection: widget.textDirection,
      child: skeleton,
    );
  }
}

/// Bounded skeleton placeholder widget supporting RTL, Dark Mode, and shared
/// [AppSkeletonScope] opacity-only animation inside [RepaintBoundary].
class AppSkeleton extends StatelessWidget {
  const AppSkeleton({
    super.key,
    this.variant = AppSkeletonVariant.textLine,
    this.itemCount = 1,
    this.width,
    this.height,
    this.spacing = 8.0,
    this.borderRadius,
    this.padding,
    this.textDirection,
    this.customBuilder,
  });

  final AppSkeletonVariant variant;
  final int itemCount;
  final double? width;
  final double? height;
  final double spacing;
  final BorderRadiusGeometry? borderRadius;
  final EdgeInsetsGeometry? padding;
  final TextDirection? textDirection;
  final WidgetBuilder? customBuilder;

  /// Effective rendered/animated count capped at [kMaxSkeletonAnimatedItems].
  static int effectiveCount(int requested) =>
      requested <= 0 ? 0 : math.min(requested, kMaxSkeletonAnimatedItems);

  @override
  Widget build(BuildContext context) {
    final count = effectiveCount(itemCount);
    if (count == 0) return const SizedBox.shrink();

    final scopeOpacity = AppSkeletonScope.maybeOf(context);
    final dir =
        textDirection ??
        AppSkeletonScope.textDirectionOf(context) ??
        Directionality.of(context);

    Widget buildContent(BuildContext ctx, Animation<double> opacity) {
      final isDark = Theme.of(ctx).brightness == Brightness.dark;
      final base = isDark ? const Color(0xFF23302B) : const Color(0xFFE3EAE6);
      final highlight =
          isDark ? const Color(0xFF2E3F38) : const Color(0xFFD3DDD8);
      final cardBg =
          isDark ? const Color(0xFF1A2420) : const Color(0xFFF6F9F7);
      final border =
          isDark ? const Color(0xFF2D3C36) : const Color(0xFFE0E8E3);

      Widget singleItem(int index) {
        final bone = _buildVariant(
          ctx,
          base: base,
          highlight: highlight,
          cardBg: cardBg,
          border: border,
        );
        return RepaintBoundary(
          key: Key('app-skeleton-item-$index'),
          child: FadeTransition(
            opacity: opacity,
            child: bone,
          ),
        );
      }

      final Widget body = count == 1
          ? singleItem(0)
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < count; i++) ...[
                  if (i > 0) SizedBox(height: spacing),
                  singleItem(i),
                ],
              ],
            );

      final padded = padding == null ? body : Padding(padding: padding!, child: body);
      return ExcludeSemantics(
        child: Directionality(textDirection: dir, child: padded),
      );
    }

    if (scopeOpacity != null) {
      return buildContent(context, scopeOpacity);
    }

    return AppSkeletonScope(
      textDirection: dir,
      child: Builder(
        builder: (innerCtx) => buildContent(
          innerCtx,
          AppSkeletonScope.maybeOf(innerCtx) ??
              const AlwaysStoppedAnimation<double>(0.7),
        ),
      ),
    );
  }

  Widget _bone(
    Color color, {
    double? w,
    required double h,
    BorderRadiusGeometry? radius,
    BoxShape shape = BoxShape.rectangle,
  }) =>
      Container(
        width: w,
        height: h,
        decoration: BoxDecoration(
          color: color,
          shape: shape,
          borderRadius:
              shape == BoxShape.circle
                  ? null
                  : (radius ?? BorderRadius.circular(6)),
        ),
      );

  Widget _buildVariant(
    BuildContext context, {
    required Color base,
    required Color highlight,
    required Color cardBg,
    required Color border,
  }) {
    switch (variant) {
      case AppSkeletonVariant.textLine:
        return _bone(
          base,
          w: width,
          h: height ?? 13,
          radius: borderRadius ?? BorderRadius.circular(6),
        );

      case AppSkeletonVariant.circle:
        final size = width ?? height ?? 40.0;
        return SizedBox(
          width: size,
          height: size,
          child: _bone(base, w: size, h: size, shape: BoxShape.circle),
        );

      case AppSkeletonVariant.patientCard:
        return Container(
          width: width,
          height: height ?? 72,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: cardBg,
            borderRadius: borderRadius ?? BorderRadius.circular(14),
            border: Border.all(color: border, width: 0.8),
          ),
          child: Row(
            children: [
              _bone(highlight, w: 40, h: 40, shape: BoxShape.circle),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    FractionallySizedBox(
                      widthFactor: 0.65,
                      alignment: AlignmentDirectional.centerStart,
                      child: _bone(base, h: 12.5),
                    ),
                    const SizedBox(height: 8),
                    FractionallySizedBox(
                      widthFactor: 0.45,
                      alignment: AlignmentDirectional.centerStart,
                      child: _bone(highlight, h: 10),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              _bone(base, w: 46, h: 13),
            ],
          ),
        );

      case AppSkeletonVariant.searchRow:
        return Container(
          width: width,
          height: height ?? 52,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: cardBg,
            borderRadius: borderRadius ?? BorderRadius.circular(12),
            border: Border.all(color: border, width: 0.8),
          ),
          child: Row(
            children: [
              _bone(highlight, w: 32, h: 32, shape: BoxShape.circle),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    FractionallySizedBox(
                      widthFactor: 0.58,
                      alignment: AlignmentDirectional.centerStart,
                      child: _bone(base, h: 11.5),
                    ),
                    const SizedBox(height: 6),
                    FractionallySizedBox(
                      widthFactor: 0.38,
                      alignment: AlignmentDirectional.centerStart,
                      child: _bone(highlight, h: 9.5),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );

      case AppSkeletonVariant.kpiCard:
        return Container(
          width: width,
          height: height ?? 84,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: cardBg,
            borderRadius: borderRadius ?? BorderRadius.circular(12),
            border: Border.all(color: border, width: 0.8),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              FractionallySizedBox(
                widthFactor: 0.5,
                alignment: AlignmentDirectional.centerStart,
                child: _bone(highlight, h: 10),
              ),
              const SizedBox(height: 8),
              FractionallySizedBox(
                widthFactor: 0.72,
                alignment: AlignmentDirectional.centerStart,
                child: _bone(base, h: 16),
              ),
              const SizedBox(height: 8),
              FractionallySizedBox(
                widthFactor: 0.4,
                alignment: AlignmentDirectional.centerStart,
                child: _bone(highlight, h: 9),
              ),
            ],
          ),
        );

      case AppSkeletonVariant.tableRow:
        return Container(
          width: width,
          height: height ?? 36,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Row(
            children: [
              Expanded(flex: 2, child: _bone(base, h: 11)),
              const SizedBox(width: 8),
              Expanded(child: _bone(highlight, h: 11)),
              const SizedBox(width: 8),
              Expanded(child: _bone(base, h: 11)),
              const SizedBox(width: 8),
              Expanded(child: _bone(highlight, h: 11)),
            ],
          ),
        );

      case AppSkeletonVariant.mediaTile:
        return Container(
          width: width,
          height: height ?? 88,
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: cardBg,
            borderRadius: borderRadius ?? BorderRadius.circular(12),
            border: Border.all(color: border, width: 0.8),
          ),
          child: Row(
            children: [
              _bone(
                highlight,
                w: 64,
                h: 64,
                radius: BorderRadius.circular(10),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    FractionallySizedBox(
                      widthFactor: 0.7,
                      alignment: AlignmentDirectional.centerStart,
                      child: _bone(base, h: 12),
                    ),
                    const SizedBox(height: 8),
                    FractionallySizedBox(
                      widthFactor: 0.45,
                      alignment: AlignmentDirectional.centerStart,
                      child: _bone(highlight, h: 10),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );

      case AppSkeletonVariant.custom:
        if (customBuilder != null) return customBuilder!(context);
        return _bone(
          base,
          w: width,
          h: height ?? 24,
          radius: borderRadius ?? BorderRadius.circular(8),
        );
    }
  }
}
