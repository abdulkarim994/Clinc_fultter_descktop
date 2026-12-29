/// اختبارات المرحلة ٦ — شاشة الإعدادات: التجريبية، السماح، والمفتاح الرئيسي
/// (الإجبار) بتأكيده. بالخادم المزيّف.
library;

import 'package:control_panel/config_models.dart';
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
  await t.pump(const Duration(milliseconds: 200));
}

void main() {
  group('نموذج SystemConfig', () {
    test('يقرأ المفاتيح ويطبّق الافتراضات، وR2 مضبوط بوجود المعرّف والرمز', () {
      final c = SystemConfig.fromJson({
        'gate': {'enforce': true},
        'trial': {'enabled': false, 'days': 0},
        'license': {'grace_days': 0},
        'r2': {'account_id': 'a', 'api_token': 't'},
      });
      expect(c.enforce, isTrue);
      expect(c.trialEnabled, isFalse);
      expect(c.trialDays, 14); // 0 ⇒ افتراضي
      expect(c.graceDays, 0);
      expect(c.r2Configured, isTrue);
    });

    test('R2 غير مضبوط إن نقص الرمز', () {
      final c = SystemConfig.fromJson({
        'r2': {'account_id': 'a', 'api_token': ''},
      });
      expect(c.r2Configured, isFalse);
    });
  });

  group('شاشة الإعدادات', () {
    testWidgets('تعرض الأقسام وتبدّل الفترة التجريبية', (tester) async {
      final api = FakeApi();
      await tester.pumpWidget(_app(SettingsScreen(api: api)));
      await _settle(tester);

      expect(find.byKey(const Key('settings-list')), findsOneWidget);
      expect(find.text('الفترة التجريبية'), findsOneWidget);
      expect(find.text('الحالي: 14 يوماً'), findsOneWidget);

      // تبديل مدة التجريبية إلى 30.
      await tester.tap(find.byKey(const Key('trial-days-30')));
      await _settle(tester);
      expect(api.calls, contains('setConfig:trial:days=30'));
      expect(find.text('الحالي: 30 يوماً'), findsOneWidget);
    });

    testWidgets('تبديل فترة السماح ينادي license.grace_days', (tester) async {
      final api = FakeApi();
      await tester.pumpWidget(_app(SettingsScreen(api: api)));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('grace-days-14')));
      await _settle(tester);
      expect(api.calls, contains('setConfig:license:grace_days=14'));
    });

    testWidgets('تتحقق من الرقم المخصص وتحفظ الصفر وتفصل مهلة الخادم', (
      t,
    ) async {
      final api = FakeApi();
      await t.pumpWidget(_app(SettingsScreen(api: api)));
      await _settle(t);
      Future<void> edit(String key, String input) async {
        final chip = find.byKey(Key(key));
        await t.scrollUntilVisible(
          chip,
          180,
          scrollable: find.byType(Scrollable).first,
        );
        await t.pumpAndSettle();
        await t.tap(chip);
        await t.pumpAndSettle();
        await t.enterText(find.byKey(const Key('grace-custom-field')), input);
        await t.tap(find.byKey(const Key('grace-custom-save')));
        await t.pumpAndSettle();
      }

      await edit('grace-custom', '1.5');
      expect(api.calls.where((c) => c.startsWith('setConfig')), isEmpty);
      await t.enterText(find.byKey(const Key('grace-custom-field')), '٢٣');
      await t.tap(find.byKey(const Key('grace-custom-save')));
      await t.pumpAndSettle();
      expect(api.calls, contains('setConfig:license:grace_days=23'));
      await edit('write-grace-custom', '0');
      expect(api.calls, contains('setConfig:gate:grace_write_days=0'));
      expect(find.text('بلا مهلة'), findsOneWidget);
      expect((await api.getConfig()).graceDays, 23);
    });

    testWidgets('R2 المضبوط يظهر حالته الخضراء', (tester) async {
      final api = FakeApi();
      await tester.pumpWidget(_app(SettingsScreen(api: api)));
      await _settle(tester);
      await tester.scrollUntilVisible(
        find.textContaining('مضبوط').first,
        180,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.textContaining('مضبوط'), findsWidgets);
    });

    testWidgets('تفعيل الإجبار يتطلّب تأكيداً ثم ينادي gate.enforce=true', (
      tester,
    ) async {
      final api = FakeApi();
      await tester.pumpWidget(_app(SettingsScreen(api: api)));
      await _settle(tester);

      // النقر يفتح حوار التأكيد — لا نداء بعد (نمرّر إليه أولاً؛ أسفل القائمة).
      await tester.scrollUntilVisible(
        find.byKey(const Key('enforce-toggle')),
        180,
        scrollable: find.byType(Scrollable).first,
      );
      await _settle(tester);
      await tester.tap(find.byKey(const Key('enforce-toggle')));
      await _settle(tester);
      expect(find.byKey(const Key('enforce-confirm')), findsOneWidget);
      expect(api.calls.any((c) => c.startsWith('setConfig:gate')), isFalse);

      // التأكيد ⇒ النداء.
      await tester.tap(find.byKey(const Key('enforce-confirm-yes')));
      await _settle(tester);
      expect(api.calls, contains('setConfig:gate:enforce=true'));
    });

    testWidgets('إلغاء تأكيد الإجبار لا ينفّذ شيئاً', (tester) async {
      final api = FakeApi();
      await tester.pumpWidget(_app(SettingsScreen(api: api)));
      await _settle(tester);
      await tester.scrollUntilVisible(
        find.byKey(const Key('enforce-toggle')),
        180,
        scrollable: find.byType(Scrollable).first,
      );
      await _settle(tester);
      await tester.tap(find.byKey(const Key('enforce-toggle')));
      await _settle(tester);
      await tester.tap(find.text('إلغاء'));
      await _settle(tester);
      expect(api.calls.any((c) => c.startsWith('setConfig:gate')), isFalse);
    });
  });
}
