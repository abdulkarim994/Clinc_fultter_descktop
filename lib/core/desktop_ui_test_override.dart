/// Shared layout test override; both theme and layout depend on core, never each other.
library;

import 'package:flutter/foundation.dart';

/// true forces desktop layout, false forces phone layout, null uses the platform.
@visibleForTesting
bool? debugForceDesktopUi;
