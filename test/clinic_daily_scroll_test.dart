import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/theme/app_theme.dart';
import 'package:dental_clinic_flutter/core/utils/js_compat.dart';
import 'package:dental_clinic_flutter/features/records/daily_income_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'staff_test_session.dart';

void main() {
  testWidgets(
    'income table shows the last expense above the floating controls and restores them on reversal',
    (t) async {
      final tmp = Directory.systemTemp.createTempSync('ledger-ui-');
      final c = ProviderContainer(
        overrides: [
          staffAdminSession(),
          dbDirProvider.overrideWithValue(tmp.path),
        ],
      );
      addTearDown(() {
        c.dispose();
        tmp.deleteSync(recursive: true);
      });
      if (t.binding is AutomatedTestWidgetsFlutterBinding) {
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = const Size(375, 715);
        addTearDown(t.view.resetPhysicalSize);
        addTearDown(t.view.resetDevicePixelRatio);
      }
      final repos = c.read(reposProvider);
      for (var i = 0; i < 50; i++) {
        repos.expenses.upsertLocal({
          'id': 'item$i',
          'title': 'fee$i',
          'ledgerUtc': DateTime.utc(2026,12,31,9,i).toIso8601String(),
          'ledgerOffset':120,
          'category': 'other',
          'amount': 12.75,
          'date': getCurrentDate(),
          'payment': 'كاش',
        });
        repos.db.execute("UPDATE expenses SET _mod=? WHERE id=?", [
          DateTime.now().millisecondsSinceEpoch - i * 1000,
          'item$i',
        ]);
      }
      final events = <bool>[];
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: MaterialApp(
            theme: buildAppTheme(),
            home: Directionality(
              textDirection: TextDirection.rtl,
              child: Scaffold(
                body: NotificationListener<LedgerChrome>(
                  onNotification: (e) {
                    events.add(e.hidden);
                    return true;
                  },
                  child: const DailyIncomeScreen(),
                ),
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.text('المصروفات').first);
      await t.pumpAndSettle();
      final view = find.byType(CustomScrollView).first;
      await t.drag(view, const Offset(0, -480));
      await t.pumpAndSettle();
      expect(events.last, isTrue);
      final state = t.state<ScrollableState>(
        find.descendant(of: view, matching: find.byType(Scrollable)).first,
      );
      state.position.jumpTo(state.position.maxScrollExtent);
      await t.pumpAndSettle();
      expect(find.text('fee49'), findsOneWidget);
      expect(
        t.getBottomLeft(find.text('fee49')).dy,
        lessThan(t.getBottomLeft(view).dy - 155),
      );
      await t.drag(view, const Offset(0, 300));
      await t.pumpAndSettle();
      expect(events.last, isFalse);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    },
  );
}
