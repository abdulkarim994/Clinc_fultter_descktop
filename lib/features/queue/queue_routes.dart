/// الاسم الملاحي الوحيد للوحة الحجز بالدور على الهاتف.
/// يميّزه جذر التطبيق عند اختيار نمط أيقونات شريط النظام؛ لا يغيّر
/// الخلفية أو محتوى اللوحة ولا يؤثر في حجز الموعد التقليدي.
library;

import 'package:flutter/material.dart';

const String kQueueBoardRouteName = '/queue-board';

/// يراقب الـRoute الأعلى لا تبويب «calendar» الواقع خلف لوحة الدور.
/// تغيّر الحالة بعد الإطار ليتحدث جذر MaterialApp دون بناء متزامن خطِر.
class QueueBoardRouteObserver extends NavigatorObserver {
  final queueBoardVisible = ValueNotifier<bool>(false);
  bool _disposed = false;

  void _update(Route<dynamic>? top) {
    final visible = top?.settings.name == kQueueBoardRouteName;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_disposed && queueBoardVisible.value != visible) {
        queueBoardVisible.value = visible;
      }
    });
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didPush(route, previousRoute);
    _update(route);
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didPop(route, previousRoute);
    _update(previousRoute);
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    super.didReplace(newRoute: newRoute, oldRoute: oldRoute);
    _update(newRoute);
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didRemove(route, previousRoute);
    if (route.settings.name == kQueueBoardRouteName) _update(previousRoute);
  }

  void dispose() {
    _disposed = true;
    queueBoardVisible.dispose();
  }
}
