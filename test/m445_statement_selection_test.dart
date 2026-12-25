/// م445 — تحديد متعدد في كشف الحساب: ضغط مطوّل + مجموع + نسبة.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/utils/js_compat.dart' show getCurrentDate;
import 'package:dental_clinic_flutter/features/finance/statement_section.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory dir;
  late ProviderContainer c;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('m445_');
    c = ProviderContainer(overrides: [dbDirProvider.overrideWithValue(dir.path)]);
    final repos = c.read(reposProvider);
    repos.settings.set('app.config', {
      'centerName': 'مركز الاختبار',
      'clinics': ['ع1'],
      'payments': ['كاش', 'تحويل'],
    });
    final day = getCurrentDate();
    repos.records.upsert({
      'id': 'st-a',
      'name': 'أحمد طويل الاسم',
      'patient_name': 'أحمد طويل الاسم',
      'clinic': 'ع1',
      'service': 'حشو',
      'payment': 'كاش',
      'amount': 100,
      'date': day,
      '_mod': 1,
    });
    repos.records.upsert({
      'id': 'st-b',
      'name': 'ليلى',
      'patient_name': 'ليلى',
      'clinic': 'ع1',
      'service': 'حشو عصب',
      'payment': 'تحويل',
      'amount': 250,
      'date': day,
      '_mod': 2,
    });
  });

  tearDown(() {
    c.dispose();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  Future<void> mount(WidgetTester t) async {
    t.view.physicalSize = const Size(420, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: const MaterialApp(
          home: Scaffold(body: StatementSection()),
        ),
      ),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
  }

  testWidgets('🔴 ضغط مطوّل يحدد صفاً وتحديد متعدد يجمع القيم و40% منه',
      (t) async {
    await mount(t);
    expect(find.byKey(const Key('st-list')), findsNothing);
    expect(find.byKey(const Key('st-total')), findsNothing);
    await t.tap(find.byKey(const Key('st-show')));
    await t.pumpAndSettle();
    final a = find.byKey(const Key('st-row-st-a'));
    final b = find.byKey(const Key('st-row-st-b'));
    expect(a, findsOneWidget);
    expect(b, findsOneWidget);

    // لا شريط قبل التحديد.
    expect(find.byKey(const Key('st-selection-bar')), findsNothing);
    await t.longPress(a);
    await t.pump();
    expect(find.byKey(const Key('st-selection-bar')), findsOneWidget,
        reason: '🔴 الضغط المطوّل لم يسلّح تحديد الصف');
    expect(find.textContaining('100'), findsWidgets);

    // نقرة بعد التسليح تضيف الصف الثاني: 100 + 250 = 350.
    await t.tap(b);
    await t.pump();
    final total = t.widget<Text>(find.byKey(const Key('st-selection-total'))).data!;
    expect(total, contains('2 صف'));
    expect(total, contains('350'),
        reason: '🔴 مجموع الصفين المحددين ليس 350');

    // زر النسبة: 40% من 350 = 140 بالقروش الصحيحة.
    await t.tap(find.byKey(const Key('st-selection-percent')));
    await t.pump();
    await t.enterText(find.byKey(const Key('st-selected-percent-input')), '40');
    await t.tap(find.byKey(const Key('st-selected-percent-confirm')));
    await t.pump();
    final pct =
        t.widget<Text>(find.byKey(const Key('st-selection-percent-value'))).data!;
    expect(pct, contains('140'),
        reason: '🔴 40% من 350 يجب أن تكون 140');

    // فك التحديد لا يكتب أو يحذف صفاً.
    await t.tap(find.byKey(const Key('st-selection-clear')));
    await t.pump();
    expect(find.byKey(const Key('st-selection-bar')), findsNothing);
    expect(c.read(reposProvider).records.count(), 2,
        reason: '🔴 التحديد أو النسبة غيّرا بيانات الصفوف');
  });
}
