/// اختبارات المرحلة ج (اللوحة) — نموذج DeviceRow وحوار الأجهزة:
/// الحقول الأغنى، الحالة، الإبطال الفردي، وإعادة التعيين الكلّية.
library;

import 'package:control_panel/user_models.dart';
import 'package:control_panel/user_detail_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'op_tap.dart';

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
  group('نموذج DeviceRow', () {
    test('العنوان المقروء والحالة يُشتقّان', () {
      final d = DeviceRow.fromJson({
        'id': 'x',
        'device_id': 'dev',
        'brand': 'Xiaomi',
        'model': 'Note 12',
        'os_version': 'Android 14',
        'revoked': false,
      });
      expect(d.displayName, 'Xiaomi Note 12');
      expect(d.statusLabel, 'نشط');
      expect(d.osVersion, 'Android 14');

      final bare = DeviceRow.fromJson({'id': 'y', 'device_id': 'abc'});
      expect(bare.displayName, 'abc'); // بلا طراز/علامة ⇒ المعرّف
      final revoked = DeviceRow.fromJson({'id': 'z', 'revoked': true});
      expect(revoked.statusLabel, 'مُبطَل');
    });
  });

  group('حوار الأجهزة', () {
    testWidgets('يعرض الأجهزة الأغنى ويبطل جهازاً ويعيد التعيين', (
      tester,
    ) async {
      final api = FakeApi();
      // نفتح الحوار عبر الشاشة الحقيقية للمستخدم.
      await tester.pumpWidget(
        _app(
          Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () =>
                    showUserDetailSheet(context, api, api.fakeUser()),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await _settle(tester);

      // افتح قسم الأجهزة.
      await tapOp(tester, 'op-devices');
      await _settle(tester);
      expect(api.calls, contains('userDevices:u1'));

      // الحقول الأغنى ظاهرة.
      expect(find.text('Xiaomi Redmi Note 12'), findsOneWidget);
      expect(find.textContaining('Android 14'), findsWidgets);
      // الجهاز المُبطَل بلا زر إبطال، النشط له زر.
      expect(find.byKey(const Key('device-revoke-d1')), findsOneWidget);
      expect(find.byKey(const Key('device-revoke-d2')), findsNothing);

      // إعادة التعيين بتأكيد.
      await tester.tap(find.byKey(const Key('devices-reset')));
      await _settle(tester);
      await tester.tap(find.text('تأكيد'));
      await _settle(tester);
      expect(api.calls, contains('resetDevices:u1'));
    });
  });
}
