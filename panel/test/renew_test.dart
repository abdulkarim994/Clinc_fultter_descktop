/// اختبارات المرحلة ٨ — بطاقة التجديد والترقية في ورقة المستخدم:
/// الرقاقات والمدة المخصصة، الخطة مع التجديد، «من اليوم»، المعاينة،
/// التأكيد، والتجسيد الفوري للنتيجة. بالخادم المزيّف.
library;

import 'package:control_panel/users_screen.dart';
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

/// يفتح ورقة المستخدم u1 ويعيد الخادم المزيّف.
Future<FakeApi> _openSheet(WidgetTester tester) async {
  final api = FakeApi();
  await tester.pumpWidget(_app(UsersScreen(api: api)));
  await _settle(tester);
  await tester.tap(find.byKey(const Key('user-card-u1')));
  await _settle(tester);
  expect(find.byKey(const Key('user-sheet')), findsOneWidget);
  return api;
}

Future<void> _reveal(WidgetTester tester, Key k) async {
  await tester.dragUntilVisible(
    find.byKey(k),
    find.byKey(const Key('user-sheet')),
    const Offset(0, -220),
  );
  await _settle(tester);
}

void main() {
  group('بطاقة التجديد والترقية', () {
    testWidgets('تظهر بمعاينة وتاريخٍ يجدّد بالرقاقة المختارة', (tester) async {
      final api = await _openSheet(tester);

      await _reveal(tester, const Key('renew-preview'));
      expect(find.byKey(const Key('renew-preview')), findsOneWidget);

      // اختيار +365 (بعد كشف الرقاقة نفسها) ثم تجديد — الحوار يلخّص ثم النداء.
      await _reveal(tester, const Key('renew-days-365'));
      await tester.tap(find.byKey(const Key('renew-days-365')));
      await _settle(tester);
      await _reveal(tester, const Key('renew-submit'));
      await tester.tap(find.byKey(const Key('renew-submit')));
      await _settle(tester);
      // الرقاقة خلف الحوار تحمل النص ذاته — لذا findsWidgets لا findsOneWidget.
      expect(find.textContaining('+365 يوماً'), findsWidgets);
      await tester.tap(find.widgetWithText(FilledButton, 'تجديد'));
      await _settle(tester);

      expect(api.calls, contains('renew:u1:365:-:fromNow=false'));
      // التجسيد الفوري: نتيجة الخادم (2026-09-01 + 365) في إشعار النجاح.
      expect(find.textContaining('2027-09-01'), findsWidgets);
    });

    testWidgets('المدة المخصصة تغلب الرقاقات', (tester) async {
      final api = await _openSheet(tester);
      await _reveal(tester, const Key('renew-custom'));
      await tester.enterText(find.byKey(const Key('renew-custom')), '45');
      await _settle(tester);
      await _reveal(tester, const Key('renew-submit'));
      await tester.tap(find.byKey(const Key('renew-submit')));
      await _settle(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'تجديد'));
      await _settle(tester);
      expect(api.calls, contains('renew:u1:45:-:fromNow=false'));
    });

    testWidgets('الترقية مع التجديد تمرّر رمز الخطة', (tester) async {
      final api = await _openSheet(tester);
      await _reveal(tester, const Key('renew-plan'));
      await tester.tap(find.byKey(const Key('renew-plan')));
      await _settle(tester);
      await tester.tap(find.text('Pro (pro)').last);
      await _settle(tester);

      await _reveal(tester, const Key('renew-submit'));
      await tester.tap(find.byKey(const Key('renew-submit')));
      await _settle(tester);
      expect(find.textContaining('الخطة الجديدة: pro'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'تجديد'));
      await _settle(tester);

      expect(api.calls, contains('renew:u1:90:pro:fromNow=false'));
      // التجسيد الفوري: الخطة الفعالة صارت pro (تظهر في خيار «إبقاء الحالية»
      // بعد إعادة تعيين الاختيار — يشتق من التجاوز المحلي للنتيجة).
      await _reveal(tester, const Key('renew-plan'));
      expect(find.textContaining('إبقاء الحالية (pro)'), findsOneWidget);
    });

    testWidgets('«من اليوم» يُمرَّر للخادم ويغيّر المعاينة', (tester) async {
      final api = await _openSheet(tester);
      await _reveal(tester, const Key('renew-from-now'));
      await tester.tap(find.byKey(const Key('renew-from-now')));
      await _settle(tester);
      // المعاينة الآن من اليوم لا من 2099 (انتهاء u1 المزيّف بعيد).
      final previewText = tester
          .widget<Text>(find.byKey(const Key('renew-preview')))
          .data!;
      expect(previewText.contains('2100'), isFalse);

      await _reveal(tester, const Key('renew-submit'));
      await tester.tap(find.byKey(const Key('renew-submit')));
      await _settle(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'تجديد'));
      await _settle(tester);
      expect(api.calls, contains('renew:u1:90:-:fromNow=true'));
    });

    testWidgets('مدة غير صالحة توقف محلياً بلا نداء ولا حوار', (tester) async {
      final api = await _openSheet(tester);
      await _reveal(tester, const Key('renew-custom'));
      await tester.enterText(find.byKey(const Key('renew-custom')), '0');
      await _settle(tester);
      await _reveal(tester, const Key('renew-submit'));
      await tester.tap(find.byKey(const Key('renew-submit')));
      await _settle(tester);
      expect(find.textContaining('بين يوم واحد و3650'), findsOneWidget);
      expect(api.calls.any((c) => c.startsWith('renew:')), isFalse);
    });

    testWidgets('إلغاء التأكيد لا ينفّذ شيئاً', (tester) async {
      final api = await _openSheet(tester);
      await _reveal(tester, const Key('renew-submit'));
      await tester.tap(find.byKey(const Key('renew-submit')));
      await _settle(tester);
      await tester.tap(find.text('إلغاء'));
      await _settle(tester);
      expect(api.calls.any((c) => c.startsWith('renew:')), isFalse);
    });
  });
}
