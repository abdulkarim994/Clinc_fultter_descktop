/// اختبارات المرحلة ٩ — شاشة سجل العمليات: العرض المرقَّم، ترشيح الفئة،
/// البحث بالبريد، حوار التفاصيل (قبل/بعد وبسيط)، والتحميل التدريجي.
library;

import 'package:control_panel/audit_models.dart';
import 'package:control_panel/audit_screen.dart';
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

/// القائمة كسولة — نمرّر إليها لكشف عنصرٍ أسفلها (كفعل المستخدم).
Future<void> _reveal(WidgetTester t, Key k) async {
  await t.dragUntilVisible(
    find.byKey(k),
    find.byKey(const Key('audit-list')),
    const Offset(0, -280),
  );
  await _settle(t);
}

void main() {
  group('نماذج السجل', () {
    test('AuditEntry: تسمية عربية وفئة وصورة قبل/بعد', () {
      final renew = AuditEntry.fromJson({
        'id': 1,
        'action': 'renew',
        'actor_email': 'a@x.ly',
        'target_email': 'u@x.ly',
        'detail': {
          'before': {'s': 'expired'},
          'after': {'s': 'active'},
        },
      });
      expect(renew.label, 'تجديد/ترقية');
      expect(renew.category, AuditCategory.subscription);
      expect(renew.hasBeforeAfter, isTrue);

      final unknown = AuditEntry.fromJson({'id': 2, 'action': 'weird_new_op'});
      expect(unknown.label, 'weird_new_op'); // يتحمّل أفعالاً غير معروفة
      expect(unknown.category, AuditCategory.system);
      expect(unknown.hasBeforeAfter, isFalse);
    });

    test('AuditPage تقرأ total والصفوف', () {
      final p = AuditPage.fromJson({
        'total': 12,
        'rows': [
          {'id': 3, 'action': 'set_status'},
        ],
      });
      expect(p.total, 12);
      expect(p.rows.single.category, AuditCategory.status);
    });
  });

  group('شاشة السجل', () {
    testWidgets('تعرض أول صفحة وزر «حمّل المزيد» ما دام ثمة بقية', (
      tester,
    ) async {
      final api = FakeApi();
      await tester.pumpWidget(_app(AuditScreen(api: api)));
      await _settle(tester);

      expect(find.byKey(const Key('audit-list')), findsOneWidget);
      expect(api.calls, contains('auditPage:-:-:30:0'));
      // أحدث عملية id=50 على القمة.
      expect(find.byKey(const Key('audit-row-50')), findsOneWidget);
      // الصفحة الأولى 30 من 50 ⇒ زر التحميل ظاهر بعد التمرير إليه.
      await _reveal(tester, const Key('audit-load-more'));
      expect(find.byKey(const Key('audit-load-more')), findsOneWidget);
    });

    testWidgets('التحميل التدريجي يجلب الصفحة التالية بالإزاحة الصحيحة', (
      tester,
    ) async {
      final api = FakeApi();
      await tester.pumpWidget(_app(AuditScreen(api: api)));
      await _settle(tester);

      await _reveal(tester, const Key('audit-load-more'));
      await tester.tap(find.byKey(const Key('audit-load-more')));
      await _settle(tester);
      expect(api.calls, contains('auditPage:-:-:30:30'));
      // بعد جلب الكل (50) يختفي زر التحميل.
      expect(find.byKey(const Key('audit-load-more')), findsNothing);
    });

    testWidgets('ترشيح الفئة يعيد التحميل ويظهر أفعال الفئة فقط', (
      tester,
    ) async {
      // سطح عريض كي تتّسع كل رقاقات الفئات دون تمرير أفقي هشّ.
      tester.view.physicalSize = const Size(1600, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final api = FakeApi();
      await tester.pumpWidget(_app(AuditScreen(api: api)));
      await _settle(tester);

      await tester.tap(find.byKey(const Key('audit-cat-danger')));
      await _settle(tester);
      // أُعيد التحميل من الصفر.
      expect(
        api.calls.where((c) => c.startsWith('auditPage:-:-:30:0')).length,
        greaterThanOrEqualTo(2),
      );
      // كل الصفوف الظاهرة من فئة الخطر (delete_account).
      expect(find.text('حذف حساب'), findsWidgets);
      expect(find.text('تغيير الخطة'), findsNothing);
    });

    testWidgets('البحث بالبريد يمرّر النص للخادم', (tester) async {
      final api = FakeApi();
      await tester.pumpWidget(_app(AuditScreen(api: api)));
      await _settle(tester);

      await tester.enterText(find.byKey(const Key('audit-search')), 'user7@');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await _settle(tester);
      expect(
        api.calls.any((c) => c.startsWith('auditPage:-:user7@:30:0')),
        isTrue,
      );
    });

    testWidgets('النقر على عملية تجديد يفتح حوار قبل/بعد', (tester) async {
      final api = FakeApi();
      await tester.pumpWidget(_app(AuditScreen(api: api)));
      await _settle(tester);

      // id=46 فعله renew (46 % 7 == 4) ⇒ له صورة قبل/بعد.
      await tester.tap(find.byKey(const Key('audit-row-46')));
      await _settle(tester);
      expect(find.byKey(const Key('audit-detail-dialog')), findsOneWidget);
      expect(find.text('قبل'), findsOneWidget);
      expect(find.text('بعد'), findsOneWidget);
    });
  });
}
