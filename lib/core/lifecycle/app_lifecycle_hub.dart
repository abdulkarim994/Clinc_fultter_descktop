/// ============================================================================
///  App Lifecycle Hub — centralized WidgetsBindingObserver for timers/sync
/// ============================================================================
///
///  Tracks whether the Flutter app is currently in the foreground (`resumed`)
///  so background polling timers (NetworkStatus, SyncEngine, etc.) pause cleanly
///  when the app goes to background (`paused` / `inactive` / `hidden` /
///  `detached`) and trigger one immediate catch-up check upon returning.
///
///  Safe in headless unit tests where `WidgetsBinding` has not been initialized:
///  defaults [isForeground] to `true` and guards observer attach/detach.
library;

import 'package:flutter/foundation.dart'
    show ValueNotifier, VoidCallback, visibleForTesting;
import 'package:flutter/widgets.dart'
    show AppLifecycleState, WidgetsBinding, WidgetsBindingObserver;

class AppLifecycleHub with WidgetsBindingObserver {
  AppLifecycleHub._({bool attachToBinding = true}) {
    if (attachToBinding) ensureAttached();
  }

  /// Dedicated test instance that does not bind globally unless needed.
  @visibleForTesting
  factory AppLifecycleHub.forTest() =>
      AppLifecycleHub._(attachToBinding: false);

  static final AppLifecycleHub instance = AppLifecycleHub._();

  /// Whether the app is currently active in the foreground (`true` by default).
  final ValueNotifier<bool> isForeground = ValueNotifier<bool>(true);

  final List<VoidCallback> _onResume = <VoidCallback>[];
  final List<VoidCallback> _onBackground = <VoidCallback>[];
  bool _attached = false;

  /// Attach this observer to [WidgetsBinding] if initialized and not yet attached.
  void ensureAttached() {
    if (_attached) return;
    try {
      WidgetsBinding.instance.addObserver(this);
      _attached = true;
    } catch (_) {
      // No WidgetsBinding initialized (headless Dart/unit tests) — stay foreground=true.
    }
  }

  /// Detach from [WidgetsBinding] if attached (safe to call in headless tests).
  void detach() {
    if (!_attached) return;
    _attached = false;
    try {
      WidgetsBinding.instance.removeObserver(this);
    } catch (_) {
      // Ignore missing binding during teardown.
    }
  }

  /// Register a callback invoked when transitioning from background to resumed.
  void addOnResume(VoidCallback cb) {
    ensureAttached();
    if (!_onResume.contains(cb)) _onResume.add(cb);
  }

  /// Unregister a previously added resume callback.
  void removeOnResume(VoidCallback cb) => _onResume.remove(cb);

  /// Register a callback invoked when leaving the foreground.
  void addOnBackground(VoidCallback cb) {
    ensureAttached();
    if (!_onBackground.contains(cb)) _onBackground.add(cb);
  }

  /// Unregister a previously added background callback.
  void removeOnBackground(VoidCallback cb) => _onBackground.remove(cb);

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    handleLifecycleState(state);
  }

  /// Apply an [AppLifecycleState] transition, updating [isForeground] and
  /// notifying registered resume/background listeners on state edges.
  void handleLifecycleState(AppLifecycleState state) {
    final nextForeground = state == AppLifecycleState.resumed;
    if (isForeground.value == nextForeground) return;
    isForeground.value = nextForeground;
    final list = nextForeground
        ? List<VoidCallback>.of(_onResume)
        : List<VoidCallback>.of(_onBackground);
    for (final cb in list) {
      try {
        cb();
      } catch (_) {
        // Isolate observer callback failures from other subscribers.
      }
    }
  }
}
