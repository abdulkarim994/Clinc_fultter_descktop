/// اختبارات المرحلة هـ — الإشعارات داخل التطبيق (بلا Firebase):
///  • البثّ الجماعي: الحوار ينادي broadcastNotification ويعرض العدد.
///  • تحديث التطبيق: البطاقة تحفظ عبر setConfig('app_update', …).
///  • إشعار المستخدم الواحد: يمرّر الحقول الغنية (صورة/زر إجراء).
/// كلها بالخادم المزيّف (FakeApi) على نمط بقية الاختبارات.
library;

import 'package:control_panel/config_models.dart';
import 'package:control_panel/settings_screen.dart';
import 'package:control_panel/user_detail_sheet.dart';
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
  group('نموذج SystemConfig — تحديث التطبيق', () {
    test('يقرأ كتلة app_update بدفاعية', () {
      final c = SystemConfig.fromJson({
        'app_update': {
          'enabled': true,
          'version': '2.1.0',
          'url': 'https://x/apk',
          'notes': 'مزايا جديدة',
        },
      });
      expect(c.appUpdateEnabled, isTrue);
      expect(c.appUpdateVersion, '2.1.0');
      expect(c.appUpdateUrl, 'https://x/apk');
      expect(c.appUpdateNotes, 'مزايا جديدة');
    });

    test('غياب app_update ⇒ افتراضات فارغة/مطفأة', () {
      final c = SystemConfig.fromJson({});
      expect(c.appUpdateEnabled, isFalse);
      expect(c.appUpdateVersion, '');
      expect(c.appUpdateUrl, '');
      expect(c.appUpdateNotes, '');
    });
  });

  group('البثّ الجماعي (شاشة الإعدادات)', () {
    testWidgets('الحوار ينادي broadcastNotification ويعرض العدد', (
      tester,
    ) async {
      final api = FakeApi();
      await tester.pumpWidget(_app(SettingsScreen(api: api)));
      await _settle(tester);

      // البطاقة وزر الفتح موجودان أسفل القائمة.
      await tester.dragUntilVisible(
        find.byKey(const Key('broadcast-open')),
        find.byKey(const Key('settings-list')),
        const Offset(0, -260),
      );
      await tester.ensureVisible(find.byKey(const Key('broadcast-open')));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('broadcast-open')));
      await _settle(tester);

      // الحوار بحقوله.
      expect(find.byKey(const Key('bc-title')), findsOneWidget);
      await tester.enterText(find.byKey(const Key('bc-title')), 'إعلان');
      await tester.enterText(find.byKey(const Key('bc-body')), 'نص البثّ');
      await tester.enterText(
        find.byKey(const Key('bc-image')),
        'https://img/x.png',
      );
      await tester.enterText(find.byKey(const Key('bc-label')), 'افتح');
      await tester.enterText(
        find.byKey(const Key('bc-link')),
        'https://go/here',
      );
      await tester.tap(find.byKey(const Key('bc-send')));
      await _settle(tester);

      // نُودي البثّ بصورةٍ حاضرة، والعدد المُعاد (4) ظهر في SnackBar.
      expect(api.calls, contains('broadcastNotification:broadcast:img=true'));
      expect(find.textContaining('4'), findsWidgets);
    });

    testWidgets('عنوان فارغ ⇒ لا نداء بثّ', (tester) async {
      final api = FakeApi();
      await tester.pumpWidget(_app(SettingsScreen(api: api)));
      await _settle(tester);
      await tester.dragUntilVisible(
        find.byKey(const Key('broadcast-open')),
        find.byKey(const Key('settings-list')),
        const Offset(0, -260),
      );
      await tester.ensureVisible(find.byKey(const Key('broadcast-open')));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('broadcast-open')));
      await _settle(tester);
      // بلا عنوان — نرسل مباشرة.
      await tester.tap(find.byKey(const Key('bc-send')));
      await _settle(tester);
      expect(
        api.calls.any((c) => c.startsWith('broadcastNotification')),
        isFalse,
      );
    });
  });

  group('تحديث التطبيق (شاشة الإعدادات)', () {
    testWidgets('البطاقة تحفظ عبر setConfig(app_update, …)', (tester) async {
      final api = FakeApi();
      await tester.pumpWidget(_app(SettingsScreen(api: api)));
      await _settle(tester);

      // البطاقة تظهر بعد التمرير، والحقول ممتلئة من الإعداد الأولي.
      await tester.dragUntilVisible(
        find.byKey(const Key('appupdate-card')),
        find.byKey(const Key('settings-list')),
        const Offset(0, -260),
      );
      expect(find.byKey(const Key('appupdate-enabled')), findsOneWidget);

      // فعّل اللافتة وحرّر الإصدار والرابط.
      await tester.tap(find.byKey(const Key('appupdate-enabled')));
      await _settle(tester);
      await tester.enterText(
        find.byKey(const Key('appupdate-version')),
        '1.2.3',
      );
      await tester.enterText(
        find.byKey(const Key('appupdate-url')),
        'https://x/new.apk',
      );
      await tester.enterText(
        find.byKey(const Key('appupdate-notes')),
        'إصلاحات',
      );

      // احفظ.
      await tester.ensureVisible(find.byKey(const Key('appupdate-save')));
      await tester.tap(find.byKey(const Key('appupdate-save')));
      await _settle(tester);

      final saved = api.calls.firstWhere(
        (c) => c.startsWith('setConfig:app_update'),
        orElse: () => '',
      );
      expect(saved, isNotEmpty, reason: 'يجب أن يُنادى setConfig(app_update)');
      expect(saved, contains('enabled=true'));
      expect(saved, contains('version=1.2.3'));
      expect(saved, contains('url=https://x/new.apk'));
      expect(saved, contains('notes=إصلاحات'));
      // القيمة المحفوظة انعكست في الإعداد المزيّف.
      expect((api.configJson['app_update'] as Map)['enabled'], isTrue);
    });
  });

  group('إشعار المستخدم الواحد الغني (ورقة التفاصيل)', () {
    testWidgets('يمرّر الحقول الغنية إلى sendNotification', (tester) async {
      final api = FakeApi();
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

      // افتح إجراء «إرسال إشعار».
      await tester.dragUntilVisible(
        find.byKey(const Key('op-notify')),
        find.byKey(const Key('user-sheet')),
        const Offset(0, -220),
      );
      // م192/د — القائمة طالت: تثبيتٌ إضافي قبل النقر (نفس نمط _tapOp).
      await tester.ensureVisible(find.byKey(const Key('op-notify')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('op-notify')), warnIfMissed: false);
      await _settle(tester);
      await _settle(tester);

      // الحقول الغنية حاضرة في الحوار.
      expect(find.byKey(const Key('msg-image')), findsOneWidget);
      await tester.enterText(find.byKey(const Key('msg-title')), 'تنبيه');
      await tester.enterText(find.byKey(const Key('msg-body')), 'المحتوى');
      await tester.enterText(
        find.byKey(const Key('msg-image')),
        'https://img/y.png',
      );
      await tester.enterText(find.byKey(const Key('msg-label')), 'التفاصيل');
      await tester.enterText(
        find.byKey(const Key('msg-link')),
        'https://go/detail',
      );
      await tester.tap(find.byKey(const Key('msg-send')));
      await _settle(tester);

      expect(
        api.calls,
        contains(
          'sendNotificationRich:u1:notice:img=true:label=true:link=true',
        ),
      );
    });

    testWidgets('يعمل حين تُترك الحقول الغنية فارغة', (tester) async {
      final api = FakeApi();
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
      await tester.dragUntilVisible(
        find.byKey(const Key('op-notify')),
        find.byKey(const Key('user-sheet')),
        const Offset(0, -220),
      );
      // م192/د — القائمة طالت: تثبيتٌ إضافي قبل النقر (نفس نمط _tapOp).
      await tester.ensureVisible(find.byKey(const Key('op-notify')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('op-notify')), warnIfMissed: false);
      await _settle(tester);
      await _settle(tester);
      await tester.enterText(find.byKey(const Key('msg-title')), 'بلا مرفقات');
      await tester.tap(find.byKey(const Key('msg-send')));
      await _settle(tester);

      expect(
        api.calls,
        contains(
          'sendNotificationRich:u1:notice:img=false:label=false:link=false',
        ),
      );
    });
  });
}
