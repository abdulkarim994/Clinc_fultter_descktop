/// Bounded rendered readiness for real profile visits, not an elapsed delay.
library;

import 'package:dental_clinic_flutter/features/patients/patient_visits_list.dart';
import 'package:flutter_test/flutter_test.dart';

/// Recovery can finish post-frame while the last list still contains stale
/// copied arguments. Never accept live-session state in place of rendered rows.
Future<void> expectProfileVisitsReady(
  WidgetTester tester, {
  required Set<(String, String)> expectedKeys,
  required int fullCount,
  int maxFrames = 6,
}) async {
  if (maxFrames < 0) throw ArgumentError.value(maxFrames, 'maxFrames');
  final observations = <String>[];
  for (var frame = 0; frame <= maxFrames; frame++) {
    final finder = find.byType(PatientVisitsList);
    if (finder.evaluate().length == 1) {
      final list = tester.widget<PatientVisitsList>(finder);
      final keys = [
        for (final row in list.items)
          ('${row['_kind'] ?? ''}', '${row['id'] ?? ''}'),
      ];
      final contexts = {
        for (final key in list.contexts.keys) (key.kind, key.id),
      };
      observations.add(
        'frame=$frame keys=$keys count=${list.fullCount} '
        'contexts=$contexts pageError=${list.pageError} '
        'contextError=${list.contextError} unavailable=${list.isUnavailable} '
        'loading=${list.isLoading}/${list.isLoadingMore}/${list.isLoadingContexts}',
      );
      if (!list.isUnavailable &&
          list.pageError == null &&
          list.contextError == null &&
          !list.isLoading &&
          !list.isLoadingMore &&
          !list.isLoadingContexts &&
          list.fullCount == fullCount &&
          keys.length == expectedKeys.length &&
          keys.toSet().containsAll(expectedKeys) &&
          contexts.length == expectedKeys.length &&
          contexts.containsAll(expectedKeys)) {
        return;
      }
    } else {
      observations.add(
        'frame=$frame rendered-lists=${finder.evaluate().length}',
      );
    }
    if (frame < maxFrames) await tester.pump();
  }
  fail(
    'Profile visits did not render the exact expected keys $expectedKeys '
    'and count $fullCount within $maxFrames frames:\n${observations.join('\n')}',
  );
}
