/// م455 — قائمة آخر 10 مرضى: four visible, scroll to rest, selection populates field.
library;

import 'package:dental_clinic_flutter/features/appointments/recent_patient_name_field.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('سهم الاسم يعرض آخر المرضى بقائمة قصيرة قابلة للتمرير', (t) async {
    final ctl = TextEditingController();
    final focus = FocusNode();
    String? selected;
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Padding(
          padding: const EdgeInsets.all(24),
          child: RecentPatientNameField(
            fieldId: 'test-name',
            controller: ctl,
            focusNode: focus,
            recentNames: [for (var i = 1; i <= 10; i++) 'مريض $i'],
            onSelected: (v) => selected = v,
            decoration: const InputDecoration(labelText: 'اسم المريض'),
          ),
        ),
      ),
    ));
    await t.tap(find.byKey(const Key('test-name-recent-open')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('test-name-recent-0')), findsOneWidget);
    expect(find.byKey(const Key('test-name-recent-3')), findsOneWidget);
    expect(
      t.getSize(find.byKey(const Key('test-name-recent-menu'))).height,
      lessThanOrEqualTo(184),
      reason: '🔴 مساحة القائمة يجب أن تعرض 3–4 صفوف لا كل الأسماء دفعة واحدة',
    );
    final listScroll = find.descendant(
      of: find.byKey(const Key('test-name-recent-menu')),
      matching: find.byType(Scrollable),
    );
    await t.scrollUntilVisible(
      find.byKey(const Key('test-name-recent-9')),
      80,
      scrollable: listScroll,
    );
    await t.pumpAndSettle();
    expect(find.byKey(const Key('test-name-recent-9')), findsOneWidget);
    await t.tap(find.byKey(const Key('test-name-recent-9')));
    await t.pumpAndSettle();
    expect(ctl.text, 'مريض 10');
    expect(selected, 'مريض 10');
    ctl.dispose();
    focus.dispose();
  });
}
