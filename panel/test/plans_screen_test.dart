/// اختبارات المرحلة ٧ — شاشة الخطط: القائمة بعدّادات الاستخدام، الإنشاء
/// والتعديل بمحرر المزايا (مفاتيح معروفة + JSON حر)، النسخ، الحذف الآمن،
/// والتفعيل/التعطيل. بالخادم المزيّف.
library;

import 'package:control_panel/plan_models.dart';
import 'package:control_panel/plans_screen.dart';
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

Future<void> _show(WidgetTester t, Finder f) async {
  await t.ensureVisible(f);
  await _settle(t);
}

void main() {
  group('نموذج PlanDetail', () {
    test('يقرأ الصف ويميّز المفاتيح المعروفة عن الإضافية', () {
      final p = PlanDetail.fromJson({
        'id': 'x',
        'code': 'basic',
        'name': 'Basic',
        'features': {
          'storage_mb': 1024,
          'max_clinics': 2,
          'max_devices': 3,
          'reports': true,
          'ai_assist': true,
          'notes_limit': 50,
        },
        'is_active': true,
        'subscribers': 4,
        'active_subscribers': 2,
        'codes': 1,
        'unused_codes': 1,
      });
      expect(p.storageMb, 1024);
      expect(p.maxClinics, 2);
      expect(p.maxDevices, 3);
      expect(p.flag('reports'), isTrue);
      expect(p.flag('sync'), isFalse);
      expect(p.inUse, isTrue);
      expect(p.isProtected, isFalse);
      expect(p.extraFeatures, {'ai_assist': true, 'notes_limit': 50});
    });

    test('trial محمية، وخطة بلا استخدام قابلة للحذف', () {
      final t = PlanDetail.fromJson({'id': '1', 'code': 'trial', 'name': 'T'});
      expect(t.isProtected, isTrue);
      expect(t.inUse, isFalse);
    });

    test('mbLabel: ميغا ثم غيغا ثم شرطة للصفر', () {
      expect(mbLabel(0), '—');
      expect(mbLabel(200), '200 م.ب');
      expect(mbLabel(1024), '1 غ.ب');
      expect(mbLabel(1536), '1.5 غ.ب');
    });
  });

  group('شاشة الخطط', () {
    testWidgets('تعرض البطاقات بعدّاداتها، وtrial محمية بلا زر حذف', (
      tester,
    ) async {
      final api = FakeApi();
      await tester.pumpWidget(_app(PlansScreen(api: api)));
      await _settle(tester);

      expect(api.calls, contains('plansPage'));
      expect(find.byKey(const Key('plans-list')), findsOneWidget);
      expect(find.byKey(const Key('plan-card-p1')), findsOneWidget);
      expect(find.byKey(const Key('plan-card-p2')), findsOneWidget);
      expect(find.byKey(const Key('plan-card-p3')), findsOneWidget);

      // عدّادات الاستخدام على بطاقة trial.
      expect(
        find.text('المشتركون: 3 (نشطون 1) · الأكواد: 2 (متاح 1)'),
        findsOneWidget,
      );
      // trial: شارة «محمية» ولا زر حذف؛ p3: زر حذف موجود.
      expect(find.text('محمية'), findsOneWidget);
      expect(find.byKey(const Key('plan-delete-p1')), findsNothing);
      expect(find.byKey(const Key('plan-delete-p3')), findsOneWidget);
      // p2 لها مفتاح إضافي واحد (lab_module) خارج المعروفة.
      expect(find.text('+1 إضافية'), findsOneWidget);
    });

    testWidgets('إنشاء خطة: النموذج يبني features ويستدعي upsertPlan', (
      tester,
    ) async {
      final api = FakeApi();
      await tester.pumpWidget(_app(PlansScreen(api: api)));
      await _settle(tester);

      await tester.tap(find.byKey(const Key('plans-new-fab')));
      await _settle(tester);
      expect(find.text('خطة جديدة'), findsWidgets);

      await tester.enterText(find.byKey(const Key('plan-name')), 'ذهبية');
      await tester.enterText(find.byKey(const Key('plan-code')), 'gold');
      await tester.enterText(find.byKey(const Key('plan-storage')), '512');
      await tester.enterText(find.byKey(const Key('plan-clinics')), '3');
      await _show(tester, find.byKey(const Key('plan-f-reports')));
      await tester.tap(find.byKey(const Key('plan-f-reports')));
      await _settle(tester);

      await _show(tester, find.byKey(const Key('plan-save')));
      await tester.tap(find.byKey(const Key('plan-save')));
      await _settle(tester);

      expect(api.calls, contains('upsertPlan:new:gold:active=true'));
      final saved = api.planStore.last;
      expect(saved['code'], 'gold');
      expect(saved['features'], {
        'storage_mb': 512,
        'max_clinics': 3,
        'reports': true,
      });
      // الورقة أُغلقت والقائمة تحدّثت بالخطة الجديدة.
      expect(find.byKey(const Key('plan-save')), findsNothing);
      expect(api.calls.where((c) => c == 'plansPage').length, 2);
    });

    testWidgets('رمز غير صالح يوقف الحفظ محلياً بلا نداء', (tester) async {
      final api = FakeApi();
      await tester.pumpWidget(_app(PlansScreen(api: api)));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('plans-new-fab')));
      await _settle(tester);

      await tester.enterText(find.byKey(const Key('plan-name')), 'خطة');
      await tester.enterText(find.byKey(const Key('plan-code')), 'Bad Code');
      await _show(tester, find.byKey(const Key('plan-save')));
      await tester.tap(find.byKey(const Key('plan-save')));
      await _settle(tester);

      expect(find.textContaining('حروف إنجليزية صغيرة'), findsOneWidget);
      expect(api.calls.any((c) => c.startsWith('upsertPlan')), isFalse);
    });

    testWidgets('JSON إضافي غير صالح يوقف الحفظ برسالة', (tester) async {
      final api = FakeApi();
      await tester.pumpWidget(_app(PlansScreen(api: api)));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('plans-new-fab')));
      await _settle(tester);

      await tester.enterText(find.byKey(const Key('plan-name')), 'خطة');
      await tester.enterText(find.byKey(const Key('plan-code')), 'ok_code');
      await _show(tester, find.byKey(const Key('plan-extra-json')));
      await tester.enterText(
        find.byKey(const Key('plan-extra-json')),
        'ليس json',
      );
      await _show(tester, find.byKey(const Key('plan-save')));
      await tester.tap(find.byKey(const Key('plan-save')));
      await _settle(tester);

      expect(find.textContaining('ليست JSON صالحاً'), findsOneWidget);
      expect(api.calls.any((c) => c.startsWith('upsertPlan')), isFalse);
    });

    testWidgets('تعديل خطة يملأ النموذج ويحفظ مع الإبقاء على المفاتيح الحرة', (
      tester,
    ) async {
      final api = FakeApi();
      await tester.pumpWidget(_app(PlansScreen(api: api)));
      await _settle(tester);

      await _show(tester, find.byKey(const Key('plan-edit-p2')));
      await tester.tap(find.byKey(const Key('plan-edit-p2')));
      await _settle(tester);

      // مملوء مسبقاً: الاسم والمفاتيح الإضافية (lab_module).
      expect(find.text('تعديل «Basic»'), findsOneWidget);
      expect(find.textContaining('lab_module'), findsOneWidget);

      await tester.enterText(find.byKey(const Key('plan-name')), 'Basic+');
      await _show(tester, find.byKey(const Key('plan-save')));
      await tester.tap(find.byKey(const Key('plan-save')));
      await _settle(tester);

      expect(api.calls, contains('upsertPlan:p2:basic:active=true'));
      final m = api.planStore.firstWhere((m) => m['id'] == 'p2');
      expect(m['name'], 'Basic+');
      final f = (m['features'] as Map).cast<String, dynamic>();
      expect(f['lab_module'], true); // المفتاح الحر بقي
      expect(f['reports'], true);
      expect(f['storage_mb'], 1024);
    });

    testWidgets('النسخ بحوار مملوء مسبقاً ينادي copyPlan ويحدّث القائمة', (
      tester,
    ) async {
      final api = FakeApi();
      await tester.pumpWidget(_app(PlansScreen(api: api)));
      await _settle(tester);

      await _show(tester, find.byKey(const Key('plan-copy-p2')));
      await tester.tap(find.byKey(const Key('plan-copy-p2')));
      await _settle(tester);
      expect(find.byKey(const Key('plan-copy-dialog')), findsOneWidget);
      expect(find.text('basic_copy'), findsOneWidget); // الرمز المقترح

      await tester.tap(find.byKey(const Key('copy-submit')));
      await _settle(tester);
      expect(api.calls, contains('copyPlan:p2:basic_copy'));
      expect(find.textContaining('نُسخت الخطة'), findsOneWidget);
    });

    testWidgets('تعطيل خطة نشطة يتطلب تأكيداً؛ التفعيل فوري', (tester) async {
      final api = FakeApi();
      await tester.pumpWidget(_app(PlansScreen(api: api)));
      await _settle(tester);

      // تعطيل p2 (نشطة) ⇒ حوار ثم النداء.
      await _show(tester, find.byKey(const Key('plan-toggle-p2')));
      await tester.tap(find.byKey(const Key('plan-toggle-p2')));
      await _settle(tester);
      expect(find.byKey(const Key('plan-toggle-confirm')), findsOneWidget);
      expect(api.calls.any((c) => c.startsWith('upsertPlan:p2')), isFalse);
      await tester.tap(find.byKey(const Key('toggle-yes')));
      await _settle(tester);
      expect(api.calls, contains('upsertPlan:p2:basic:active=false'));

      // تفعيل p3 (معطَّلة) ⇒ نداء مباشر بلا حوار.
      await _show(tester, find.byKey(const Key('plan-toggle-p3')));
      await tester.tap(find.byKey(const Key('plan-toggle-p3')));
      await _settle(tester);
      expect(api.calls, contains('upsertPlan:p3:old:active=true'));
    });

    testWidgets('حذف خطة مستعملة محجوب بحوار توجيهي بلا نداء', (tester) async {
      final api = FakeApi();
      await tester.pumpWidget(_app(PlansScreen(api: api)));
      await _settle(tester);

      await _show(tester, find.byKey(const Key('plan-delete-p2')));
      await tester.tap(find.byKey(const Key('plan-delete-p2')));
      await _settle(tester);

      expect(find.byKey(const Key('plan-inuse-dialog')), findsOneWidget);
      expect(find.byKey(const Key('inuse-deactivate')), findsOneWidget);
      expect(api.calls.any((c) => c.startsWith('deletePlan')), isFalse);
    });

    testWidgets('حذف خطة حرة بتأكيد ينادي deletePlan ويزيل البطاقة', (
      tester,
    ) async {
      final api = FakeApi();
      await tester.pumpWidget(_app(PlansScreen(api: api)));
      await _settle(tester);

      await _show(tester, find.byKey(const Key('plan-delete-p3')));
      await tester.tap(find.byKey(const Key('plan-delete-p3')));
      await _settle(tester);
      expect(find.byKey(const Key('plan-delete-confirm')), findsOneWidget);

      await tester.tap(find.byKey(const Key('plan-delete-yes')));
      await _settle(tester);
      expect(api.calls, contains('deletePlan:p3'));
      expect(find.byKey(const Key('plan-card-p3')), findsNothing);
    });
  });
}
