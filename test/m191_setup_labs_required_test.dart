/// م191/ز — «لا حسابَ ناقص» (قرار المالك)، شقّان:
///
///  ١) **خطوة المختبرات إلزامية**: مختبرٌ واحد على الأقل، ولكلِّ مختبرٍ
///     تركيبةٌ واحدة على الأقل خاصةٌ به. (حراستها في
///     `m180_setup_wizard_test.dart` مع بقية خطوات المعالج.)
///
///  ٢) **الانقطاع في المنتصف لا يصنع حساباً مكتملاً** — وهي العلة
///     الأعمق: الخطوة ١ تكتب اسم المركز والعيادات في `app.config`
///     **فوراً**، فكان `isAccountConfigured` يراها صحيحةً و
///     `isSetupComplete` يختم العلمَ ترحيلاً ويدخل التطبيقَ بلا معالجةٍ
///     ولا مختبر. الحارس الآن وسمُ `setupStep` المُزامَن، ويُختبَر هنا
///     من طرف المستخدم لا من طرف الدالة: إقلاعٌ ثانٍ على حالةٍ منقطعة.
///
/// وحسابٌ قديم لا يحمل الوسم إطلاقاً يبقى ترحيلُه كما كان — يُختبَر
/// صراحةً أدناه لأنه أخطر ما قد يكسره هذا التغيير.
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
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('m191z_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  Future<void> register() async {
    final seed = ProviderContainer(
        overrides: [dbDirProvider.overrideWithValue(tmp.path)]);
    final auth = seed.read(authServiceProvider);
    await auth.register('doc@clinic.ly', 'secret12');
    await auth.login('doc@clinic.ly', 'secret12', remember: true);
    seed.dispose();
  }

  /// إقلاعُ التطبيق على القاعدة نفسها — توأمُ «أغلقه ثم فتحه».
  Future<void> launch(WidgetTester tester) async {
    await tester.pumpWidget(ProviderScope(
      overrides: [dbDirProvider.overrideWithValue(tmp.path)],
      child: const DentalApp(),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
  }

  /// م191/ز — بطاقة المختبرات صارت أطول (بطاقةٌ مبذورة + نصُّ إلزامٍ
  /// أوضح)، فزرُّ الإنهاء قد يقع تحت الطيّة في شاشة الاختبار القصيرة.
  /// التمرير إليه أولاً يبقي النقرة حقيقيةً (بلا warnIfMissed يخفي عطلاً).
  Future<void> tapFinish(WidgetTester tester) async {
    final f = find.byKey(const Key('gate-labs-finish'));
    await tester.ensureVisible(f);
    await tester.pump();
    await tester.tap(f);
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
  }

  Map<String, Object?> readCfg() {
    final chk = ProviderContainer(
        overrides: [dbDirProvider.overrideWithValue(tmp.path)]);
    addTearDown(chk.dispose);
    final v = chk.read(reposProvider).settings.get('app.config');
    return v is Map ? Map<String, Object?>.from(v) : <String, Object?>{};
  }

  /// الخطوة ١ وحدها ثم «إغلاق» التطبيق (نزع الشجرة).
  Future<void> abandonAfterStepOne(WidgetTester tester) async {
    await tester.enterText(
        find.byKey(const Key('gate-center-name')), 'مركز الأمل');
    await tester.enterText(
        find.byKey(const Key('gate-clinic-0')), 'العيادة أ');
    await tester.tap(find.byKey(const Key('gate-submit')));
    await settle(tester);
    // وصلنا الخطوة ٢ — وهنا يُغلق المستخدم التطبيق.
    expect(find.byKey(const Key('gate-services-next')), findsOneWidget);
  }

  testWidgets('الانقطاع بعد الخطوة ١: الإقلاع التالي يعود للمعالج لا للتطبيق',
      (tester) async {
    await register();
    await launch(tester);
    await abandonAfterStepOne(tester);

    // الاسم والعيادة كُتبا فعلاً — وهو ما كان يخدع الحارس القديم.
    final mid = readCfg();
    expect(mid['centerName'], 'مركز الأمل');
    expect(mid['clinics'], ['العيادة أ']);
    expect(isAccountConfigured(mid), isTrue,
        reason: 'البيانات تبدو صحيحة — لذلك كان الترحيل يقع');
    expect(setupInProgress(mid), isTrue, reason: 'الوسم يفضح النقص');

    // إقلاعٌ جديد على القاعدة نفسها.
    await launch(tester);
    await settle(tester);
    expect(find.byType(AppShellScreen), findsNothing,
        reason: 'لا دخولَ بحسابٍ ناقص');
  });

  testWidgets('الاستئناف من الخطوة ٢ بحقولٍ معبّأة — لا إعادةَ إدخال',
      (tester) async {
    await register();
    await launch(tester);
    await abandonAfterStepOne(tester);

    await launch(tester);
    await settle(tester);

    // م191/ز — نُستأنف عند المعالجات (٢) لا من أول المعالج.
    expect(find.byKey(const Key('gate-services-next')), findsOneWidget,
        reason: 'الاستئناف من الخطوة التي انقطعت عندها');
    expect(find.byKey(const Key('gate-submit')), findsNothing);
  });

  testWidgets('إتمام المعالج بعد الاستئناف يفتح التطبيق ويصمد للإقلاع التالي',
      (tester) async {
    await register();
    await launch(tester);
    await abandonAfterStepOne(tester);

    await launch(tester);
    await settle(tester);
    await tester.enterText(find.byKey(const Key('gate-svc-name-0')), 'حشو');
    final next = find.byKey(const Key('gate-services-next'));
    await tester.ensureVisible(next);
    await tester.pump();
    await tester.tap(next);
    await settle(tester);
    final ratesSkip = find.byKey(const Key('gate-rates-skip'));
    await tester.ensureVisible(ratesSkip);
    await tester.pump();
    await tester.tap(ratesSkip);
    await settle(tester);
    final labName = find.byKey(const Key('gate-lab-name-0'));
    await tester.ensureVisible(labName);
    await tester.enterText(labName, 'مخبر النور');
    final labType = find.byKey(const Key('gate-labtype-0-0'));
    await tester.ensureVisible(labType);
    await tester.enterText(labType, 'زيركون');
    await tapFinish(tester);
    await settle(tester);
    final logoSkip = find.byKey(const Key('gate-logo-skip'));
    await tester.ensureVisible(logoSkip);
    await tester.pump();
    await tester.tap(logoSkip);
    await settle(tester);
    final currencyDefault = find.byKey(const Key('gate-currency-default'));
    await tester.ensureVisible(currencyDefault);
    await tester.pump();
    await tester.tap(currencyDefault);
    await settle(tester);
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 400));
    }
    expect(find.byType(AppShellScreen), findsOneWidget);

    final cfg = readCfg();
    expect(cfg['centerName'], 'مركز الأمل',
        reason: 'ما كُتب في الخطوة ١ لم يُفقد ولا أُعيد إدخاله');
    expect(cfg['labs'], ['مخبر النور']);
    expect(setupStepOf(cfg), 3, reason: 'الوسم خُتم ولم يُحذف');
    expect(setupInProgress(cfg), isFalse);

    // الإقلاع التالي يدخل مباشرةً.
    await launch(tester);
    await settle(tester);
    expect(find.byType(AppShellScreen), findsOneWidget);
  });

  testWidgets('حسابٌ قديم بلا وسمٍ إطلاقاً: يدخل مباشرةً كما كان',
      (tester) async {
    await register();
    // محاكاة حسابٍ أُعدّ قبل م191/ز: بياناتٌ صحيحة وبلا `setupStep`.
    final seed = ProviderContainer(
        overrides: [dbDirProvider.overrideWithValue(tmp.path)]);
    seed.read(reposProvider).settings.set('app.config', {
      'centerName': 'مركز قديم',
      'clinics': ['ع1'],
      'services': ['حشو'],
      'payments': ['كاش'],
    });
    seed.dispose();
    expect(readCfg().containsKey(kSetupStepKey), isFalse);

    await launch(tester);
    await settle(tester);
    expect(find.byType(AppShellScreen), findsOneWidget,
        reason: 'الترحيل القديم سليم — لا نحبس من أتمّ إعداده سابقاً');
  });
}
