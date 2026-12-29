/// اختبارات المرحلة ٢ — شاشة المستخدمين وورقة العمليات، بالخادم المزيّف.
library;

import 'dart:async';
import 'package:control_panel/home_shell.dart';
import 'package:control_panel/admin_api.dart';
import 'package:control_panel/user_models.dart';
import 'package:control_panel/users_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'op_tap.dart';

import 'screens_test.dart' show FakeApi;

Widget _app(Widget home, FakeApi api) => MaterialApp(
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

/// يمرّر إلى مفتاح عملية داخل الورقة ثم ينقره (ListView كسول). نمرّر أولاً
/// بـdragUntilVisible لبناء العنصر، ثم ensureVisible لتوسيطه بعيداً عن حواف
/// الورقة فلا تُخطئ النقرةُ الهدف، ثم ننقر.
Future<void> _tapOp(WidgetTester t, String key) => tapOp(t, key);

class _SlowStats extends FakeApi implements DirectoryApi {
  final pending = Completer<UsersPage>();
  int attempts = 0;
  @override
  Future<UsersPage> directory({
    required int limit,
    required int offset,
  }) async => UsersPage.fromJson({
    'rows': [
      {'user_id': 'u1', 'email': 'a@example.test'},
    ],
    'total': 1,
    'limit': limit,
    'offset': offset,
  });
  @override
  Future<UsersPage> listUsers({int limit = 100, int offset = 0}) async {
    if (++attempts == 1) return pending.future;
    return UsersPage(
      rows: [fakeUser()],
      total: 1,
      offset: offset,
      limit: limit,
    );
  }
}

void main() {
  testWidgets('تبقى الأسماء عند تأخر وفشل الإحصاءات ويمكن استكمالها', (
    t,
  ) async {
    final api = _SlowStats();
    await t.pumpWidget(_app(UsersScreen(api: api), api));
    await _settle(t);
    expect(find.byKey(const Key('user-card-u1')), findsOneWidget);
    expect(find.text('إحصاءات الاستخدام غير متاحة بعد'), findsOneWidget);
    api.pending.completeError(const AdminApiException('timeout'));
    await _settle(t);
    expect(find.byKey(const Key('user-card-u1')), findsOneWidget);
    await t.tap(find.text('إعادة تحميل إحصاءات الاستخدام'));
    await _settle(t);
    expect(api.attempts, 2);
    expect(find.text('إحصاءات الاستخدام غير متاحة بعد'), findsNothing);
    expect(find.byKey(const Key('user-card-u1')), findsOneWidget);
  });

  group('شاشة المستخدمين', () {
    testWidgets('تعرض البطاقات بحالاتها والبحث يرشّح', (tester) async {
      final api = FakeApi();
      await tester.pumpWidget(_app(UsersScreen(api: api), api));
      await _settle(tester);

      expect(find.byKey(const Key('user-card-u1')), findsOneWidget);
      expect(find.byKey(const Key('user-card-u2')), findsOneWidget);
      expect(find.text('نشط'), findsWidgets);
      expect(find.text('مجمَّد'), findsWidgets);

      // البحث بالبريد يرشّح إلى بطاقة واحدة.
      await tester.enterText(
        find.byKey(const Key('users-search')),
        'u1@clinic',
      );
      await _settle(tester);
      expect(find.byKey(const Key('user-card-u1')), findsOneWidget);
      expect(find.byKey(const Key('user-card-u2')), findsNothing);
    });

    testWidgets('مرشّح الحالة «مجمَّد» يبقي المجمدين فقط', (tester) async {
      final api = FakeApi();
      await tester.pumpWidget(_app(UsersScreen(api: api), api));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('users-filter-frozen')));
      await _settle(tester);
      expect(find.byKey(const Key('user-card-u1')), findsNothing);
      expect(find.byKey(const Key('user-card-u2')), findsOneWidget);
    });

    testWidgets('فتح البطاقة يعرض ورقة التفاصيل بكل مجموعات العمليات', (
      tester,
    ) async {
      final api = FakeApi();
      await tester.pumpWidget(_app(UsersScreen(api: api), api));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('user-card-u1')));
      await _settle(tester);

      expect(find.byKey(const Key('user-sheet')), findsOneWidget);
      // معلومات المواصفة: آخر IP والعيادات والمرضى ظاهرة.
      expect(find.text('آخر IP'), findsOneWidget);
      expect(find.text('10.0.0.1'), findsOneWidget);
      // مجموعات العمليات كلها حاضرة — كلٌّ يُمرَّر إليه (ListView كسول).
      for (final k in [
        'op-freeze',
        'op-ban',
        'op-plan',
        'op-expiry',
        'op-reset',
        'op-transfer',
        'op-features',
        'op-quota',
        'op-notify',
        'op-message',
        'op-devices',
        'op-activity',
        'op-audit',
        'op-logout',
        'op-delete',
      ]) {
        await tester.dragUntilVisible(
          find.byKey(Key(k)),
          find.byKey(const Key('user-sheet')),
          const Offset(0, -220),
        );
        expect(find.byKey(Key(k)), findsOneWidget, reason: k);
      }
    });

    testWidgets('تجميد مستخدم: تأكيد ⇒ نداء setStatus:frozen', (tester) async {
      final api = FakeApi();
      await tester.pumpWidget(_app(UsersScreen(api: api), api));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('user-card-u1')));
      await _settle(tester);
      await _tapOp(tester, 'op-freeze');
      await _settle(tester);
      await tester.tap(find.text('تأكيد'));
      await _settle(tester);
      expect(api.calls, contains('setStatus:u1:frozen'));
    });

    testWidgets('تغيير الخطة من المنتقي ينادي setPlan بالكود', (tester) async {
      final api = FakeApi();
      await tester.pumpWidget(_app(UsersScreen(api: api), api));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('user-card-u1')));
      await _settle(tester);
      await _tapOp(tester, 'op-plan');
      await _settle(tester);
      await tester.tap(find.byKey(const Key('plan-opt-pro')));
      await _settle(tester);
      expect(api.calls, contains('setPlan:u1:pro'));
    });

    testWidgets('حذف الحساب محمي بتأكيد كتابي — لا حذف بلا كلمة «حذف»', (
      tester,
    ) async {
      final api = FakeApi();
      await tester.pumpWidget(_app(UsersScreen(api: api), api));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('user-card-u1')));
      await _settle(tester);
      // م192/د — القائمة طالت: افتح البند بالمسار المقيس (_tapOp) بدل
      // سحبةٍ ثابتة صارت تُسقط النقرة على حافة القص.
      await _tapOp(tester, 'op-delete');
      await _settle(tester);

      // الزر معطل قبل كتابة كلمة التأكيد.
      await tester.tap(
        find.byKey(const Key('delete-confirm-btn')),
        warnIfMissed: false,
      );
      await _settle(tester);
      expect(api.calls.where((c) => c.startsWith('deleteAccount')), isEmpty);

      // كتابة «حذف» تفعّل الزر وينفَّذ الحذف.
      await tester.enterText(
        find.byKey(const Key('delete-confirm-field')),
        'حذف',
      );
      await _settle(tester);
      await tester.tap(find.byKey(const Key('delete-confirm-btn')));
      await _settle(tester);
      expect(api.calls, contains('deleteAccount:u1'));
    });

    testWidgets('إرسال إشعار بعنوان ينادي sendNotification:notice', (
      tester,
    ) async {
      final api = FakeApi();
      await tester.pumpWidget(_app(UsersScreen(api: api), api));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('user-card-u2')));
      await _settle(tester);
      await _tapOp(tester, 'op-notify');
      await _settle(tester);
      await tester.enterText(find.byKey(const Key('msg-title')), 'تنبيه');
      await tester.enterText(find.byKey(const Key('msg-body')), 'نص التنبيه');
      await tester.tap(find.byKey(const Key('msg-send')));
      await _settle(tester);
      expect(api.calls, contains('sendNotification:u2:notice'));
    });
  });

  group('صدفة التنقل', () {
    testWidgets('لا تُفتح تبويبات الإدارة قبل تأكيد العضوية', (tester) async {
      final api = FakeApi(admin: false);
      await tester.pumpWidget(_app(HomeShell(api: api), api));
      await _settle(tester);
      expect(find.byKey(const Key('dash-not-admin')), findsOneWidget);
      expect(find.byKey(const Key('nav-users')), findsNothing);
      expect(api.calls, isEmpty);
    });

    testWidgets('التبديل بين النظرة العامة والمستخدمين يحفظ الحالة', (
      tester,
    ) async {
      final api = FakeApi();
      await tester.pumpWidget(_app(HomeShell(api: api), api));
      await _settle(tester);
      expect(find.byKey(const Key('dash-list')), findsOneWidget);

      expect(api.calls, isNot(contains('listUsers')));
      expect(api.calls, isNot(contains('getConfig')));
      await tester.tap(find.byKey(const Key('nav-users')));
      await _settle(tester);
      expect(find.byKey(const Key('user-card-u1')), findsOneWidget);

      await tester.tap(find.byKey(const Key('nav-dashboard')));
      await _settle(tester);
      expect(find.byKey(const Key('dash-list')), findsOneWidget);
    });
  });
}
