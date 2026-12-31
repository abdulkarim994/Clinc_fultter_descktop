import 'dart:io';
import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/theme/app_theme.dart';
import 'package:dental_clinic_flutter/data/audit/recycle_bin.dart';
import 'package:dental_clinic_flutter/features/records/entry_workspace.dart';
import 'package:dental_clinic_flutter/features/settings/recycle_section.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'staff_test_session.dart';

void main() {
  testWidgets(
    'registered employee only, ceiling, signed balance and recycle category',
    (t) async {
      // IntegrationTestWidgetsFlutterBinding leaves platform IME ownership
      // enabled. Bind the test keyboard to the current editing client, so
      // Windows cannot replay the previous editing value after focus changes.
      if (!t.testTextInput.isRegistered) {
        t.testTextInput.register();
        addTearDown(t.testTextInput.unregister);
      }
      final tmp = Directory.systemTemp.createTempSync('payroll-ui-');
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
      final repos = c.read(reposProvider);
      repos.employees.upsertLocal({
        'id': 'e',
        'name': 'Test E',
        'active': 1,
        'base_salary': 100,
        'created_at': '2026-12-01',
      });
      Future<void> show(Widget child) async {
        await t.pumpWidget(
          UncontrolledProviderScope(
            container: c,
            child: MaterialApp(
              theme: buildAppTheme(),
              home: Directionality(
                textDirection: TextDirection.rtl,
                child: Scaffold(body: SafeArea(child: child)),
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
      }

      Finder key(String id) => find.byKey(Key(id));
      Future<void> tap(Finder finder) async {
        await t.ensureVisible(finder);
        await t.pumpAndSettle();
        await t.tap(finder);
        await t.pumpAndSettle();
      }

      await show(
        EntryWorkspace(
          visit: const SizedBox(),
          desktop: Platform.isWindows,
          onClose: () {},
          initialDate: '2026-12-12',
        ),
      );
      await tap(key('entry-expense'));
      final cat = key('entry-expense-category');
      final first = t.getTopLeft(cat);
      final second = t.getTopLeft(key('entry-expense-title'));
      expect(
        first.dy < second.dy || (first.dy == second.dy && first.dx > second.dx),
        isTrue,
      );
      await tap(cat);
      await tap(find.text('سحب من الراتب').last);
      expect(key('entry-expense-title'), findsNothing);
      await tap(key('entry-expense-employee'));
      await tap(find.text('Test E').last);
      await t.enterText(key('entry-expense-amount'), '101');
      await t.tap(key('entry-expense-save'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
      expect(key('salary-limit-dialog'), findsOneWidget);
      expect(find.text('المبلغ يتجاوز المتبقّي من الراتب'), findsOneWidget);
      expect(repos.expenses.getAll(), isEmpty);
      await t.tap(find.text('موافق'));
      await t.pumpAndSettle();
      await tap(key('entry-expense-amount'));
      await t.enterText(key('entry-expense-amount'), '100');
      await t.tap(key('entry-expense-save'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
      expect(find.text('سحب كامل الراتب المتبقي'), findsOneWidget);
      await t.tap(find.text('إلغاء'));
      await t.pumpAndSettle();
      expect(repos.expenses.getAll(), isEmpty);
      await tap(key('entry-expense-amount'));
      await t.enterText(key('entry-expense-amount'), '80.25');
      await t.pumpAndSettle();
      expect(
        t.widget<TextField>(key('entry-expense-amount')).controller!.text,
        '80.25',
      );
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pumpAndSettle();
      final another = key('entry-save-another');
      expect(t.widget<OutlinedButton>(another).onPressed, isNotNull);
      await tap(another);
      await t.pump(const Duration(milliseconds: 350));
      await t.pumpAndSettle();
      expect(
        repos.expenses.monthTotal('2026-12'),
        80.25,
        reason: t
            .widgetList<Text>(find.byType(Text))
            .map((w) => w.data)
            .join(' | '),
      );
      final id = repos.expenses.getAll().single['id'] as String;
      recycleSingle(repos.expenses, id);
      await show(ListView(children: const [RecycleSection()]));
      await tap(find.text('المصروفات والسحوبات'));
      expect(find.byTooltip('استعادة'), findsOneWidget);
      expect(find.byTooltip('حذف نهائي'), findsOneWidget);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );
}
