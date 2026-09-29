/// القرار المحايد لاختيار تخطيط الهاتف أو سطح المكتب.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'desktop_ui_test_override.dart';

export 'desktop_ui_test_override.dart' show debugForceDesktopUi;

/// الحدّ المعتمد للفصل بين التخطيطين.
const double kDesktopBreakpoint = 1100;

/// هل المنصة الحالية منصة سطح مكتب؟
bool isDesktopPlatform() => switch (defaultTargetPlatform) {
  TargetPlatform.windows || TargetPlatform.linux || TargetPlatform.macOS => true,
  _ => false,
};

/// القرار المركزي: هل تُعرض واجهة سطح المكتب في هذا السياق؟
bool isDesktopUi(BuildContext context) {
  // ignore: invalid_use_of_visible_for_testing_member
  if (debugForceDesktopUi != null) return debugForceDesktopUi!;
  if (!isDesktopPlatform()) return false;
  return MediaQuery.sizeOf(context).width >= kDesktopBreakpoint;
}
