/// Drive the same ScrollPosition listener that loads the next patient page.
/// The fallback button can move out of the viewport after ensureVisible()
/// triggers automatic continuation; tapping its old location is not a test
/// of the next page. Callers assert the exact IDs after every action.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> scrollToNextPatientSearchPage(WidgetTester tester) async {
  final more = find.byKey(const Key('server-search-more'));
  expect(more, findsOneWidget);
  final position = Scrollable.of(tester.element(more)).position;
  expect(position.hasContentDimensions, isTrue);
  expect(position.maxScrollExtent, greaterThan(position.minScrollExtent));
  // Deliberately begin each new scroll approach away from the threshold.
  // Changing content dimensions alone may not notify the controller, so
  // always move to the top rather than relying on a new maxScrollExtent.
  position.jumpTo(position.minScrollExtent);
  await tester.pump();
  position.jumpTo(position.maxScrollExtent);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump();
}
