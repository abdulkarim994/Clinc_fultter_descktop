/// م191/هـ+و — قراران للمالك في الشاشة الرئيسية والتنقل المالي:
///
///  • **زر تقرير تسليم الوردية** يُخفى كلياً ما لم يكن نظام الصلاحيات
///    والمسؤولين مفعَّلاً (وجود حساب موظفٍ واحد على الأقل). العلة كانت
///    أن `staffAllowed` تفشل **مفتوحةً** بلا جلسة — وهو الصحيح للوضع
///    الفردي — فكان الزر يظهر للطبيب المنفرد ويُخرج تقريراً مكرراً
///    لتقرير اليوم. وقفل اليوم يبقى ظاهراً في الحالتين.
///
///  • **الرجوع من قسمٍ مالي فرعي** يعود إلى **تبويب المالية** لا إلى
///    الرئيسية — نقضاً لآخر حلقةٍ من م173 بقرار المالك. هنا نغطّي
///    «الأرباح» و«الديون»؛ ومسار الخزينة ثلاثي المستويات مغطّى في
///    `m173_back_nav_test.dart`.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/features/desktop/desktop_gate.dart'
    show debugForceDesktopUi;
import 'package:dental_clinic_flutter/features/shell/app_shell.dart'
    show activeTabProvider;
import 'package:dental_clinic_flutter/features/staff/staff_gate.dart'
    show staffSystemEnabled;
import 'package:dental_clinic_flutter/features/staff/staff_session.dart'
    show kCurrentStaff;
import 'package:dental_clinic_flutter/features/staff/staff_store.dart'
    show StaffStore;
import 'package:dental_clinic_flutter/main.dart';
import 'package:flutter/material.dart' hide Row;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'staff_test_session.dart' show staffAdminSession;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('m191_');
    kCurrentStaff = null;
  });
  tearDown(() {
    debugForceDesktopUi = null;
    kCurrentStaff = null;
    tmp.deleteSync(recursive: true);
  });

  /// إقلاع الصدفة. [withStaff] يزرع حساب إدارةٍ حقيقياً فيصير النظام
  /// مفعَّلاً — ومعرّفه **نفس** معرّف جلسة الاختبار (`test-admin`) وإلا
  /// طردنا حارسُ م180 إلى شاشة الدخول (جلسةٌ لمستخدمٍ غير موجود).
  Future<ProviderContainer> boot(
    WidgetTester tester, {
    required bool withStaff,
    bool desktop = false,
  }) async {
    debugForceDesktopUi = desktop;
    tester.view.physicalSize =
        desktop ? const Size(1600, 1000) : const Size(420, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final seed = ProviderContainer(overrides: [
      staffAdminSession(),
      dbDirProvider.overrideWithValue(tmp.path),
    ]);
    final auth = seed.read(authServiceProvider);
    await auth.register('doc@clinic.ly', 'secret12');
    await auth.login('doc@clinic.ly', 'secret12', remember: true);
    final repos = seed.read(reposProvider);
    repos.settings.set('app.config', {
      'centerName': 'مركز الاختبار',
      'clinics': ['ع1'],
      'services': ['حشو'],
      'payments': ['كاش'],
    });
    if (withStaff) {
      StaffStore(repos.settings).upsert(
        id: 'test-admin',
        username: 'admin',
        name: 'الإدارة',
        role: 'admin',
      );
    }
    expect(staffSystemEnabled(repos.settings), withStaff,
        reason: 'حالة تفعيل النظام هي ما يقيسه الاختبار');
    seed.dispose();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          staffAdminSession(),
          dbDirProvider.overrideWithValue(tmp.path),
        ],
        child: const DentalApp(),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final ok = find.byKey(const Key('appt-notif-ok'));
    if (ok.evaluate().isNotEmpty) {
      await tester.tap(ok);
      await tester.pump(const Duration(milliseconds: 200));
    }
    return ProviderScope.containerOf(
      tester.element(find.byType(DentalApp)),
      listen: false,
    );
  }

  Future<void> back(WidgetTester tester) async {
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  }

  group('م191/هـ — زر الوردية تابعٌ لتفعيل نظام الموظفين', () {
    testWidgets('الوضع الفردي: الوردية مخفية وقفل اليوم ظاهر',
        (tester) async {
      await boot(tester, withStaff: false);
      expect(find.byKey(const Key('shift-report')), findsNothing,
          reason: 'بلا موظفين لا ورديةَ تُسلَّم');
      expect(find.byKey(const Key('daily-lock')), findsOneWidget,
          reason: 'قفل اليوم يبقى طبيعياً في الوضع الفردي');
      expect(tester.takeException(), isNull);
    });

    testWidgets('النظام مفعَّل: الوردية تظهر مع قفل اليوم', (tester) async {
      await boot(tester, withStaff: true);
      expect(find.byKey(const Key('shift-report')), findsOneWidget);
      expect(find.byKey(const Key('daily-lock')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('الكمبيوتر توأمٌ حرفي: مخفيةٌ فرداً وظاهرةٌ بالنظام',
        (tester) async {
      await boot(tester, withStaff: false, desktop: true);
      expect(find.byKey(const Key('desk-shift-report')), findsNothing);
      expect(find.byKey(const Key('desk-daily-lock')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('الكمبيوتر بالنظام المفعَّل: الوردية ظاهرة', (tester) async {
      await boot(tester, withStaff: true, desktop: true);
      expect(find.byKey(const Key('desk-shift-report')), findsOneWidget);
      expect(find.byKey(const Key('desk-daily-lock')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('م191/و — الرجوع من قسمٍ مالي يعود لتبويب المالية', () {
    /// كل قسمٍ مالي: فتحه ثم رجوعٌ واحد يعيد لبطاقات المالية، ورجوعٌ
    /// ثانٍ يبلغ الرئيسية. البطاقة `fin-seg-*` شاهدُ أننا في التبويب.
    Future<void> expectBackToFinance(
      WidgetTester tester,
      ProviderContainer c,
      String section,
    ) async {
      await tester.tap(find.byKey(Key('fin-seg-$section')));
      await tester.pumpAndSettle();
      expect(find.byKey(Key('fin-seg-$section')), findsNothing,
          reason: 'شاشة القسم مفتوحة فوق قائمة البطاقات');

      await back(tester);
      expect(c.read(activeTabProvider), 'finance',
          reason: 'قسم «$section» ⇒ رجوع ⇒ تبويب المالية لا الرئيسية');
      expect(find.byKey(Key('fin-seg-$section')), findsOneWidget,
          reason: 'قائمة بطاقات المالية عادت للظهور');
    }

    testWidgets('الأرباح ثم الديون: كلاهما يعود للمالية ثم للرئيسية',
        (tester) async {
      final c = await boot(tester, withStaff: false);
      await tester.tap(find.text('المالية'));
      await tester.pumpAndSettle();
      expect(c.read(activeTabProvider), 'finance');

      await expectBackToFinance(tester, c, 'profits');
      await expectBackToFinance(tester, c, 'debts');

      // الحلقة الباقية من م173: من التبويب نفسه ⇒ الرئيسية.
      await back(tester);
      expect(c.read(activeTabProvider), 'home',
          reason: 'رجوعٌ من التبويب يبلغ الرئيسية (م173 لم تُنقض كلها)');
      expect(tester.takeException(), isNull);
    });

    testWidgets('كشف الحساب كذلك — وهو قسمٌ داخل الأرباح', (tester) async {
      final c = await boot(tester, withStaff: false);
      await tester.tap(find.text('المالية'));
      await tester.pumpAndSettle();
      await expectBackToFinance(tester, c, 'statement');
      expect(tester.takeException(), isNull);
    });
  });
}
