/// اختبارات المرحلة ٤ — شاشة الأكواد: العرض المرشَّح، التوليد بعرضٍ لمرة،
/// والإبطال. بالخادم المزيّف.
library;

import 'package:control_panel/code_models.dart';
import 'package:control_panel/codes_screen.dart';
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

void main() {
  group('نموذج CodeRow', () {
    test('durationLabel: أيام صريحة ثم نطاق ثم شرطة', () {
      CodeRow c(Map<String, dynamic> extra) =>
          CodeRow.fromJson({'id': 'x', 'code_prefix': 'DENT-XXXX', ...extra});
      expect(c({'duration_days': 30}).durationLabel, '30 يوماً');
      expect(
        c({'expires_at': '2027-01-01T00:00:00Z'}).durationLabel,
        startsWith('حتى 2027-01-01'),
      );
      expect(c({}).durationLabel, '—');
    });

    test('التسميات العربية للحالات', () {
      CodeRow c(String s) => CodeRow.fromJson({
        'id': 'x',
        'code_prefix': 'DENT-XXXX',
        'status': s,
      });
      expect(c('unused').statusLabel, 'غير مستخدَم');
      expect(c('used').statusLabel, 'مستخدَم');
      expect(c('revoked').statusLabel, 'مُبطَل');
      expect(c('unused').isUnused, isTrue);
      expect(c('used').isUnused, isFalse);
    });
  });

  group('شاشة الأكواد', () {
    testWidgets('تعرض غير المستخدَم افتراضياً، وزر الإبطال له وحده', (
      tester,
    ) async {
      final api = FakeApi();
      await tester.pumpWidget(_app(CodesScreen(api: api)));
      await _settle(tester);

      // الافتراضي «غير مستخدَم» ⇒ c1 ظاهر مع زر إبطاله، c2 (مستخدَم) مخفي.
      expect(find.byKey(const Key('code-card-c1')), findsOneWidget);
      expect(find.byKey(const Key('code-revoke-c1')), findsOneWidget);
      expect(find.byKey(const Key('code-card-c2')), findsNothing);
      expect(api.calls, contains('listCodes:unused'));
    });

    testWidgets('مرشّح «مستخدَم» يعرض c2 بلا زر إبطال', (tester) async {
      final api = FakeApi();
      await tester.pumpWidget(_app(CodesScreen(api: api)));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('codes-filter-used')));
      await _settle(tester);
      expect(find.byKey(const Key('code-card-c2')), findsOneWidget);
      expect(find.byKey(const Key('code-revoke-c2')), findsNothing);
      expect(find.text('user@clinic.ly'), findsOneWidget);
    });

    testWidgets('التوليد ينادي generateCodes ويعرض الأكواد مرةً بحوار النسخ', (
      tester,
    ) async {
      final api = FakeApi();
      await tester.pumpWidget(_app(CodesScreen(api: api)));
      await _settle(tester);

      await tester.tap(find.byKey(const Key('codes-generate-fab')));
      await _settle(tester);
      await tester.enterText(find.byKey(const Key('gen-count')), '3');
      await tester.enterText(find.byKey(const Key('gen-days')), '90');
      await tester.tap(find.byKey(const Key('gen-submit')));
      await _settle(tester);

      // نداء التوليد بالمعطيات الصحيحة + حوار العرض لمرة واحدة.
      expect(api.calls.any((c) => c.startsWith('generateCodes:3:')), isTrue);
      expect(find.byKey(const Key('generated-codes-dialog')), findsOneWidget);
      expect(find.textContaining('3 كود'), findsOneWidget);
      expect(find.byKey(const Key('copy-codes')), findsOneWidget);
      expect(find.textContaining('DENT-GEN0'), findsOneWidget);
    });

    testWidgets('الإبطال بتأكيد ينادي revokeCode', (tester) async {
      final api = FakeApi();
      await tester.pumpWidget(_app(CodesScreen(api: api)));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('code-revoke-c1')));
      await _settle(tester);
      // زر الإبطال في الحوار (نصّه «إبطال»).
      await tester.tap(find.widgetWithText(FilledButton, 'إبطال'));
      await _settle(tester);
      expect(api.calls, contains('revokeCode:c1'));
    });
  });
}
