/// اختبارات م31 — الإعداد الإلزامي وبوابة ما بعد الدخول:
///   • isAccountConfigured: يتطلب اسم مركز حقيقي (≠ الافتراضي) + عيادة+.
///   • isSetupComplete: بيانات ناقصة ⇒ غير مكتمل مهما كان العلم؛ بيانات
///     صحيحة وعلم غير مضبوط ⇒ ترحيل يضبط العلم.
///   • البوابة الإجبارية في الواجهة: حساب جديد ⇒ شاشة الإعداد، وإكمالها
///     يفتح الرئيسية؛ وتصمد عبر إعادة التشغيل (العلم دائم per-uid).
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/features/auth/onboarding_service.dart';
import 'package:dental_clinic_flutter/features/shell/app_shell.dart';
import 'package:dental_clinic_flutter/main.dart';
import 'package:flutter/material.dart' hide Row;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('م31/1 — قاعدة الإعداد (نقية)', () {
    test('isAccountConfigured: الاسم الافتراضي أو بلا عيادة ⇒ غير مُعَدّ', () {
      expect(isAccountConfigured(null), isFalse);
      expect(
        isAccountConfigured({
          'centerName': '',
          'clinics': ['ع'],
        }),
        isFalse,
      );
      expect(
        isAccountConfigured({
          'centerName': 'DENTSHINE',
          'clinics': ['ع'],
        }),
        isFalse,
        reason: 'الاسم الافتراضي لا يُعدّ إعداداً',
      );
      // م180/٦ — الاسم الافتراضي **القديم** يبقى غير مكتمل أيضاً: حسابٌ
      // قائم به لا يجوز أن يُعتبر مُعَدّاً فجأة بعد إعادة التسمية.
      expect(
        isAccountConfigured({
          'centerName': 'طب الأسنان الرقمي',
          'clinics': ['ع'],
        }),
        isFalse,
        reason: 'الاسم الافتراضي القديم كذلك',
      );
      expect(
        isAccountConfigured({'centerName': 'مركز', 'clinics': const []}),
        isFalse,
      );
      expect(
        isAccountConfigured({
          'centerName': 'مركز',
          'clinics': ['ع'],
        }),
        isTrue,
      );
    });
  });

  group('م31/2 — isSetupComplete والترحيل', () {
    late Directory tmp;
    late ProviderContainer c;
    setUp(() {
      tmp = Directory.systemTemp.createTempSync('m31_');
      c = ProviderContainer(
        overrides: [dbDirProvider.overrideWithValue(tmp.path)],
      );
    });
    tearDown(() {
      c.dispose();
      tmp.deleteSync(recursive: true);
    });

    test('بيانات ناقصة ⇒ غير مكتمل ولو ضُبط العلم', () {
      final db = c.read(localDbProvider);
      markSetupComplete(db, 'u1');
      expect(
        isSetupComplete(db, 'u1', {'centerName': '', 'clinics': []}),
        isFalse,
      );
    });

    test('إلغاء الإعداد يعيد حقول الحساب الأصلية ولا يمس الحقول الأخرى', () {
      final cfg = <String, Object?>{
        'centerName': 'مركز سابق',
        'clinics': ['عيادة سابقة'],
        'services': ['تنظيف'],
        'payments': ['كاش'],
        'currency': 'د.ل',
      };
      final snapshot = captureSetupRollback(cfg);
      final partial = <String, Object?>{
        ...cfg,
        kSetupRollbackKey: snapshot,
        'centerName': 'مركز جزئي',
        'clinics': ['عيادة جزئية'],
        'services': ['حشو'],
      };
      restoreSetupRollback(partial);
      expect(partial['centerName'], 'مركز سابق');
      expect(partial['clinics'], ['عيادة سابقة']);
      expect(partial['services'], ['تنظيف']);
      expect(partial['payments'], ['كاش']);
      expect(partial['currency'], 'د.ل');
      expect(partial[kSetupRollbackKey], isFalse);
      expect(setupInProgress(partial), isFalse);
    });

    test('بيانات صحيحة وعلم غير مضبوط ⇒ ترحيل يضبط العلم ويعدّه مكتملاً', () {
      final db = c.read(localDbProvider);
      expect(isSetupFlagSet(db, 'u2'), isFalse);
      final cfg = {
        'centerName': 'مركز',
        'clinics': ['ع'],
      };
      expect(isSetupComplete(db, 'u2', cfg), isTrue);
      expect(isSetupFlagSet(db, 'u2'), isTrue, reason: 'رُحّل العلم');
    });

    // ══ م191/ز — ثغرة «الحساب الناقص» ══
    // الخطوة ١ تكتب الاسم والعيادات فوراً، فمن أغلق التطبيق عندها كانت
    // بياناته تبدو صحيحة فيرحّله الحارس ويدخله بلا معالجةٍ ولا مختبر.
    test('معالجٌ جارٍ (setupStep=1) ⇒ غير مكتمل ولا يُرحَّل', () {
      final db = c.read(localDbProvider);
      final cfg = {
        'centerName': 'مركز',
        'clinics': ['ع'],
        kSetupStepKey: 1,
      };
      expect(
        isSetupComplete(db, 'u3', cfg),
        isFalse,
        reason: 'انقطع بعد الخطوة ١ ⇒ حسابٌ ناقص',
      );
      expect(
        isSetupFlagSet(db, 'u3'),
        isFalse,
        reason: 'لا يُختم العلم بالترحيل هنا',
      );
    });

    test('معالجٌ جارٍ (setupStep=2) ⇒ غير مكتمل كذلك', () {
      final db = c.read(localDbProvider);
      final cfg = {
        'centerName': 'مركز',
        'clinics': ['ع'],
        'services': ['حشو'],
        kSetupStepKey: 2,
      };
      expect(isSetupComplete(db, 'u4', cfg), isFalse);
      expect(isSetupFlagSet(db, 'u4'), isFalse);
    });

    test('خطوة الشعار الاختيارية تمنع الإكمال بعد حفظ المختبرات', () {
      final db = c.read(localDbProvider);
      final cfg = {
        'centerName': 'مركز',
        'clinics': ['ع'],
        'services': ['حشو'],
        'labs': ['مخبر'],
        kSetupStepKey: 3,
        kSetupLogoPendingKey: true,
      };
      expect(setupInProgress(cfg), isTrue);
      expect(isSetupComplete(db, 'u-logo', cfg), isFalse);
      expect(isSetupFlagSet(db, 'u-logo'), isFalse);
    });

    test('معالجٌ مختوم (setupStep=3) ⇒ مكتملٌ ويُرحَّل كالمعتاد', () {
      final db = c.read(localDbProvider);
      final cfg = {
        'centerName': 'مركز',
        'clinics': ['ع'],
        kSetupStepKey: 3,
      };
      expect(isSetupComplete(db, 'u5', cfg), isTrue);
      expect(isSetupFlagSet(db, 'u5'), isTrue);
    });

    test('العلم المضبوط يغلب الوسم — من أتمّ الإعداد لا يُعاد إليه', () {
      final db = c.read(localDbProvider);
      markSetupComplete(db, 'u6');
      final cfg = {
        'centerName': 'مركز',
        'clinics': ['ع'],
        kSetupStepKey: 1, // وسمٌ عالقٌ من جهازٍ آخر
      };
      expect(isSetupComplete(db, 'u6', cfg), isTrue);
    });

    test('حسابٌ قديم بلا المفتاح إطلاقاً ⇒ ترحيلُه كما كان حرفياً', () {
      final db = c.read(localDbProvider);
      final cfg = {
        'centerName': 'مركز',
        'clinics': ['ع'],
      };
      expect(setupInProgress(cfg), isFalse);
      expect(isSetupComplete(db, 'u7', cfg), isTrue);
      expect(isSetupFlagSet(db, 'u7'), isTrue);
    });

    test('خطوة الاستئناف تُقصَر على المدى 0..2', () {
      expect(setupResumeStep(null), 0);
      expect(setupResumeStep({}), 0);
      expect(setupResumeStep({kSetupStepKey: 1}), 1);
      expect(setupResumeStep({kSetupStepKey: 2}), 2);
      expect(setupResumeStep({kSetupStepKey: 3}), 2);
    });
  });

  group('م31/3 — البوابة الإجبارية في الواجهة', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('m31w_'));
    tearDown(() => tmp.deleteSync(recursive: true));

    testWidgets('حساب جديد ⇒ شاشة الإعداد؛ إكمالها يفتح الرئيسية وتصمد', (
      tester,
    ) async {
      final seed = ProviderContainer(
        overrides: [dbDirProvider.overrideWithValue(tmp.path)],
      );
      final auth = seed.read(authServiceProvider);
      await auth.register('doc@clinic.ly', 'secret12');
      await auth.login('doc@clinic.ly', 'secret12', remember: true);
      seed.dispose();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [dbDirProvider.overrideWithValue(tmp.path)],
          child: const DentalApp(),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      // بوابة الإعداد الإجبارية (لا الرئيسية).
      expect(find.text('مرحباً بك'), findsOneWidget);
      expect(find.byType(AppShellScreen), findsNothing);

      // معالج الإعداد: المركز والعيادات، المعالجات، سؤال النسب، المختبرات، ثم الشعار الاختياري.
      // الخطوة ١: اسم + عيادة ثم «حفظ ومتابعة».
      await tester.enterText(
        find.byKey(const Key('gate-center-name')),
        'مركز الأمل',
      );
      await tester.enterText(
        find.byKey(const Key('gate-clinic-0')),
        'العيادة أ',
      );
      await tester.tap(find.byKey(const Key('gate-submit')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      // الخطوة ٢: المعالجات مبذورة بالافتراضية — «حفظ ومتابعة».
      expect(find.byKey(const Key('gate-svc-name-0')), findsOneWidget);
      await tester.ensureVisible(find.byKey(const Key('gate-services-next')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('gate-services-next')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.ensureVisible(find.byKey(const Key('gate-rates-skip')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('gate-rates-skip')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      // المختبرات إلزامية: مختبرٌ واحد بتركيبةٍ واحدة على الأقل.
      await tester.enterText(
        find.byKey(const Key('gate-lab-name-0')),
        'مخبر الأمل',
      );
      await tester.enterText(
        find.byKey(const Key('gate-labtype-0-0')),
        'زيركون',
      );
      await tester.ensureVisible(find.byKey(const Key('gate-labs-finish')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('gate-labs-finish')));
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 400));
      }
      await tester.ensureVisible(find.byKey(const Key('gate-logo-skip')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('gate-logo-skip')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const Key('gate-currency-default')), findsOneWidget);
      await tester.ensureVisible(
        find.byKey(const Key('gate-currency-default')),
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('gate-currency-default')));
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 400));
      }
      expect(find.byType(AppShellScreen), findsOneWidget);

      // الإعداد حُفظ والعلم دائم ⇒ يصمد عبر إعادة تشغيل التطبيق.
      final chk = ProviderContainer(
        overrides: [dbDirProvider.overrideWithValue(tmp.path)],
      );
      addTearDown(chk.dispose);
      final cfg = chk.read(reposProvider).settings.get('app.config') as Map;
      expect(cfg['centerName'], 'مركز الأمل');
      expect(cfg['clinics'], ['العيادة أ']);
      expect(cfg['currency'], 'د.ل');
      expect(cfg[kSetupRateChoicePendingKey], isFalse);
      expect(cfg[kSetupLabsPendingKey], isFalse);
      expect(cfg[kSetupLogoPendingKey], isFalse);
      expect(
        isSetupComplete(
          chk.read(localDbProvider),
          'doc@clinic.ly',
          Map<String, Object?>.from(cfg),
        ),
        isTrue,
      );
    });

    testWidgets('نموذج الإعداد يمنع الحفظ بلا اسم مركز', (tester) async {
      final seed = ProviderContainer(
        overrides: [dbDirProvider.overrideWithValue(tmp.path)],
      );
      final auth = seed.read(authServiceProvider);
      await auth.register('doc@clinic.ly', 'secret12');
      await auth.login('doc@clinic.ly', 'secret12', remember: true);
      seed.dispose();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [dbDirProvider.overrideWithValue(tmp.path)],
          child: const DentalApp(),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      // عيادة بلا اسم مركز ⇒ خطأ، وتبقى شاشة الإعداد.
      await tester.enterText(find.byKey(const Key('gate-clinic-0')), 'ع1');
      await tester.tap(find.byKey(const Key('gate-submit')));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byKey(const Key('gate-error')), findsOneWidget);
      expect(find.byType(AppShellScreen), findsNothing);
    });
  });
}
