/// اختبارات المرحلة ١٠ — النموذج الأمني وبطاقة الحالة في الإعدادات:
/// التلخيص الأخضر، سطور الفحوص، وتحذير المحجوبين عند تفعيل الإجبار.
library;

import 'package:control_panel/security_models.dart';
import 'package:control_panel/settings_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'screens_test.dart' show FakeApi;

Widget _app(Widget home) => MaterialApp(
  builder: (context, child) => Directionality(
    textDirection: TextDirection.rtl,
    child: child ?? const SizedBox.shrink(),
  ),
  home: home,
);

Future<void> _settle(WidgetTester t) async {
  await t.pump();
  await t.pump(const Duration(milliseconds: 250));
}

Future<void> _reveal(WidgetTester t, Key k) async {
  await t.dragUntilVisible(
    find.byKey(k),
    find.byKey(const Key('settings-list')),
    const Offset(0, -300),
  );
  await _settle(t);
}

void main() {
  group('نموذج SecurityReport', () {
    test('يقرأ الفحوص وposture ويحسب الاجتياز', () {
      final r = SecurityReport.fromJson({
        'checks': [
          {'key': 'rls_all_tables', 'ok': true, 'detail': 'x'},
          {'key': 'audit_append_only', 'ok': false, 'detail': 'y'},
        ],
        'posture': {'enforce': true, 'gated_users': 2, 'grace_days': 1},
      });
      expect(r.total, 2);
      expect(r.passed, 1);
      expect(r.allGreen, isFalse);
      expect(r.enforce, isTrue);
      expect(r.gatedUsers, 2);
      // تسمية عربية معروفة + تحمّل المجهول.
      expect(r.checks.first.label, 'حماية الصفوف (RLS) على كل الجداول');
    });
  });

  group('بطاقة الحالة الأمنية', () {
    testWidgets('تعرض التلخيص والفحوص وتحذير المحجوبين', (tester) async {
      final api = FakeApi();
      await tester.pumpWidget(_app(SettingsScreen(api: api)));
      await _settle(tester);

      await _reveal(tester, const Key('sec-summary'));
      expect(api.calls, contains('securityAudit'));
      expect(find.text('اجتاز 7 من 7 فحصاً'), findsOneWidget);
      // الإجبار مفعّل + محجوبون ⇒ تحذير ظاهر.
      await _reveal(tester, const Key('sec-gated-warning'));
      expect(find.byKey(const Key('sec-gated-warning')), findsOneWidget);
      expect(find.textContaining('2 حساب غير فعّال'), findsOneWidget);
    });

    testWidgets('لا تحذير حين لا محجوبين', (tester) async {
      final api = FakeApi()..secGated = 0;
      await tester.pumpWidget(_app(SettingsScreen(api: api)));
      await _settle(tester);
      await _reveal(tester, const Key('sec-summary'));
      expect(find.byKey(const Key('sec-gated-warning')), findsNothing);
    });

    testWidgets('لا تحذير حين الإجبار مطفأ ولو وُجد محجوبون', (tester) async {
      final api = FakeApi()..secEnforce = false;
      await tester.pumpWidget(_app(SettingsScreen(api: api)));
      await _settle(tester);
      await _reveal(tester, const Key('sec-summary'));
      expect(find.byKey(const Key('sec-gated-warning')), findsNothing);
    });

    // المرحلة «و»: كتلة الضوابط الفرعية + تلميح المتأثّرين بالأجهزة (٤).
    testWidgets('تعرض كتلة الضوابط الفرعية وسطورها وتلميح تأثّر الأجهزة', (
      tester,
    ) async {
      final api = FakeApi();
      await tester.pumpWidget(_app(SettingsScreen(api: api)));
      await _settle(tester);

      await _reveal(tester, const Key('sec-guards'));
      expect(find.byKey(const Key('sec-guards')), findsOneWidget);
      // السطور الثلاثة موجودة.
      expect(find.byKey(const Key('sec-guard-storage')), findsOneWidget);
      expect(find.byKey(const Key('sec-guard-clinics')), findsOneWidget);
      expect(find.byKey(const Key('sec-guard-devices')), findsOneWidget);
      // التسميات العربية.
      expect(find.text('إجبار التخزين'), findsOneWidget);
      expect(find.text('إجبار العيادات'), findsOneWidget);
      expect(find.text('إجبار الأجهزة'), findsOneWidget);
      // devices_over_users=4 ⇒ تلميح تأثّرٍ ظاهر داخل سطر الأجهزة.
      expect(
        find.descendant(
          of: find.byKey(const Key('sec-guard-devices')),
          matching: find.textContaining('4 سيتأثّرون'),
        ),
        findsOneWidget,
      );
      // التخزين بلا متأثّرين (0) ⇒ لا تلميح تأثّرٍ في سطره.
      expect(
        find.descendant(
          of: find.byKey(const Key('sec-guard-storage')),
          matching: find.textContaining('سيتأثّرون'),
        ),
        findsNothing,
      );
    });
  });
}
