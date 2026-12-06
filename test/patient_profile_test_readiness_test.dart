import 'package:dental_clinic_flutter/data/repositories/patient_read_models.dart';
import 'package:dental_clinic_flutter/features/patients/patient_visits_list.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'patient_profile_test_readiness.dart';

Widget _list({String? defect}) {
  final key = PatientVisitKey(kind: 'r', id: defect == 'key' ? 'other' : 'r1');
  return MaterialApp(
    home: CustomScrollView(
      slivers: [
        PatientVisitsList(
          items: [
            {'_kind': key.kind, 'id': key.id},
          ],
          contexts: defect == 'context'
              ? {}
              : {key: PatientVisitContext(installmentLabel: '')},
          fullCount: defect == 'count' ? 2 : 1,
          pageError: defect == 'error'
              ? StateError('persistent rejection')
              : null,
          isUnavailable: defect == 'unavailable',
          isLoading: defect == 'loading',
          isLoadingMore: false,
          hasMore: false,
          onMore: () async {},
          itemBuilder: (_, _, _, _) => const SizedBox(height: 24),
        ),
      ],
    ),
  );
}

void main() {
  for (final defect in [
    'key',
    'context',
    'count',
    'error',
    'unavailable',
    'loading',
  ]) {
    testWidgets('render readiness fails closed for persistent $defect', (
      tester,
    ) async {
      await tester.pumpWidget(_list(defect: defect));
      TestFailure? failure;
      try {
        await expectProfileVisitsReady(
          tester,
          expectedKeys: {('r', 'r1')},
          fullCount: 1,
          maxFrames: 2,
        );
      } on TestFailure catch (error) {
        failure = error;
      }
      expect(
        failure,
        isA<TestFailure>().having(
          (error) => error.message,
          'bounded diagnostic',
          contains('within 2 frames'),
        ),
      );
    });
  }

  testWidgets('render readiness requires an actual rendered list', (
    tester,
  ) async {
    await tester.pumpWidget(const SizedBox.shrink());
    TestFailure? failure;
    try {
      await expectProfileVisitsReady(
        tester,
        expectedKeys: {('r', 'r1')},
        fullCount: 1,
        maxFrames: 2,
      );
    } on TestFailure catch (error) {
      failure = error;
    }
    expect(
      failure,
      isA<TestFailure>().having(
        (error) => error.message,
        'missing-list diagnostic',
        contains('rendered-lists=0'),
      ),
    );
  });

  testWidgets(
    'render readiness advances bounded frames through post-frame publication',
    (tester) async {
      var recovered = false;
      late StateSetter update;
      await tester.pumpWidget(
        StatefulBuilder(
          builder: (context, setState) {
            update = setState;
            return _list(defect: recovered ? null : 'error');
          },
        ),
      );
      WidgetsBinding.instance.addPostFrameCallback((_) {
        update(() => recovered = true);
      });
      await expectProfileVisitsReady(
        tester,
        expectedKeys: {('r', 'r1')},
        fullCount: 1,
        maxFrames: 2,
      );
      expect(recovered, isTrue);
    },
  );
}
