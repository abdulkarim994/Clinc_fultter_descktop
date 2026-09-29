/// اختبارات م180/ج — معالج الإعداد ثلاثي الخطوات (قرار المالك):
/// المركز والعيادات ⇒ «حفظ ومتابعة» ⇒ المعالجات وأسعارها ⇒ «حفظ ومتابعة»
/// ⇒ المختبرات وأنواعها ⇒ «حفظ وإنهاء» ⇒ شاشة البدء بالسلوك القديم.
///
/// العقد المحروس هنا: **علم الإكمال يُختم في الخطوة الأخيرة وحدها** —
/// فمن انقطع في المنتصف يعود للمعالج لا للتطبيق.
///
/// م191/ز — والخطوة الأخيرة صارت **إلزامية** (قرار المالك): مختبرٌ واحد
/// على الأقل ولكلِّ مختبرٍ تركيبةٌ واحدة على الأقل. فاختبار «المختبرات
/// اختيارية» أدناه انقلب إلى نقيضه، وبطاقةُ المختبر الأولى صارت مبذورةً
/// فلا حاجة لنقر «إضافة مختبر» أولاً.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/locked_services.dart'
    show kLockedServices;
import 'package:dental_clinic_flutter/data/rates/rate_snapshot.dart'
    show clinicRatePeriodsKey;
import 'package:dental_clinic_flutter/features/auth/onboarding_service.dart';
import 'package:dental_clinic_flutter/features/shell/app_shell.dart';
import 'package:dental_clinic_flutter/main.dart';
import 'package:flutter/material.dart' hide Row;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('m180c_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  Future<void> bootFresh(WidgetTester tester) async {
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

  Future<void> tapVisible(WidgetTester tester, Key key) async {
    final target = find.byKey(key);
    await tester.ensureVisible(target);
    await tester.pump();
    await tester.tap(target);
  }

  Future<void> skipRates(WidgetTester tester) async {
    await tapVisible(tester, const Key('gate-rates-skip'));
    await settle(tester);
  }

  Future<void> finishWithDefaultCurrency(WidgetTester tester) async {
    final skip = find.byKey(const Key('gate-logo-skip'));
    await tester.ensureVisible(skip);
    await tester.pump();
    await tester.tap(skip);
    await settle(tester);
    final keepDefault = find.byKey(const Key('gate-currency-default'));
    await tester.ensureVisible(keepDefault);
    await tester.pump();
    await tester.tap(keepDefault);
    for (var i = 0; i < 3; i++) {
      await tester.pump(const Duration(milliseconds: 400));
    }
  }

  Future<void> tapSetupBack(WidgetTester tester) async {
    final button = find.byKey(const Key('gate-setup-back'));
    await tester.ensureVisible(button);
    await tester.pump();
    await tester.tap(button);
    await settle(tester);
  }

  Future<void> tapSetupLogout(WidgetTester tester) async {
    final button = find.byKey(const Key('gate-logout'));
    await tester.ensureVisible(button);
    await tester.pump();
    await tester.tap(button);
  }

  Map<String, Object?> readCfg() {
    final chk = ProviderContainer(
      overrides: [dbDirProvider.overrideWithValue(tmp.path)],
    );
    addTearDown(chk.dispose);
    final v = chk.read(reposProvider).settings.get('app.config');
    return v is Map ? Map<String, Object?>.from(v) : <String, Object?>{};
  }

  /// علم الإكمال الخام للـ uid الفعلي للجلسة (لا للبريد): الحكم على
  /// «هل خُتم الإعداد؟» دون تمريره عبر isSetupComplete الذي يرحّل ويختم.
  bool setupFlag(WidgetTester tester) {
    final c = ProviderScope.containerOf(
      tester.element(find.byType(DentalApp)),
      listen: false,
    );
    final auth = c.read(authProvider);
    final uid = auth is SignedIn ? auth.user.uid : '';
    return isSetupFlagSet(c.read(localDbProvider), uid);
  }

  testWidgets('الخطوات الثلاث بمحتوى حقيقي تكتب المفاتيح كلها ثم تُنهي', (
    tester,
  ) async {
    await bootFresh(tester);
    // ── الخطوة ١: المركز والعيادات ──
    expect(find.byKey(const Key('gate-step-dot-0')), findsOneWidget);
    expect(find.byKey(const Key('gate-setup-back')), findsOneWidget);
    expect(find.byKey(const Key('gate-logout')), findsOneWidget);
    expect(
      tester
          .widget<IconButton>(find.byKey(const Key('gate-setup-back')))
          .onPressed,
      isNull,
      reason: 'الخطوة الأولى لا تملك خطوة سابقة للعودة إليها',
    );
    await tester.enterText(
      find.byKey(const Key('gate-center-name')),
      'مركز الصفوة',
    );
    await tester.enterText(find.byKey(const Key('gate-clinic-0')), 'عيادة أ');
    await tester.tap(find.byKey(const Key('gate-add-clinic')));
    await settle(tester);
    await tester.enterText(find.byKey(const Key('gate-clinic-1')), 'عيادة ب');
    await tester.tap(find.byKey(const Key('gate-submit')));
    await settle(tester);

    // ── الخطوة ٢: المعالجات وأسعارها ──
    expect(find.byKey(const Key('gate-svc-name-0')), findsOneWidget);
    expect(setupFlag(tester), isFalse, reason: 'لا ختم قبل الخطوة الأخيرة');
    // م181 — «تركيبات» صف مثبت (لا اسم يحرَّر ولا سعر ولا حذف) يُكتب
    // تلقائياً في ذيل القائمة — صفان حرّان فقط مبذوران.
    expect(find.byKey(const Key('gate-svc-locked-تركيبات')), findsOneWidget);
    expect(
      find.byKey(const Key('gate-svc-name-2')),
      findsNothing,
      reason: 'الصف الثالث كان «تركيبات» وصار مثبتاً بلا محرِّرات',
    );
    await tester.enterText(find.byKey(const Key('gate-svc-name-0')), 'حشو');
    await tester.enterText(find.byKey(const Key('gate-svc-price-0')), '150');
    await tester.enterText(find.byKey(const Key('gate-svc-name-1')), 'تنظيف');
    await tester.enterText(find.byKey(const Key('gate-svc-price-1')), '80');
    await tapVisible(tester, const Key('gate-services-next'));
    await settle(tester);

    // ── سؤال تفعيل النسب اختياري؛ هذا المسار يختار «تخطَّ» ──
    expect(find.byKey(const Key('gate-rates-enable')), findsOneWidget);
    await skipRates(tester);

    // ── خطوة المختبرات وأنواعها ──
    expect(find.byKey(const Key('gate-add-lab')), findsOneWidget);
    expect(setupFlag(tester), isFalse);
    // م191/ز — بطاقة المختبر الأولى مبذورةٌ سلفاً (الخطوة إلزامية).
    expect(find.byKey(const Key('gate-lab-name-0')), findsOneWidget);
    await tester.enterText(
      find.byKey(const Key('gate-lab-name-0')),
      'مخبر النور',
    );
    await tester.enterText(find.byKey(const Key('gate-labtype-0-0')), 'زيركون');
    await tester.enterText(find.byKey(const Key('gate-labprice-0-0')), '300');
    await tester.tap(find.byKey(const Key('gate-add-labtype-0')));
    await settle(tester);
    await tester.enterText(
      find.byKey(const Key('gate-labtype-0-1')),
      'بورسلان',
    );
    await tester.enterText(find.byKey(const Key('gate-labprice-0-1')), '200');
    await tapFinish(tester);
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 400));
    }
    expect(find.byKey(const Key('gate-logo-skip')), findsOneWidget);
    await tester.tap(find.byKey(const Key('gate-logo-skip')));
    await settle(tester);
    await tester.enterText(find.byKey(const Key('gate-currency-input')), 'د.ك');
    await tester.tap(find.byKey(const Key('gate-currency-save')));
    for (var i = 0; i < 3; i++) {
      await tester.pump(const Duration(milliseconds: 400));
    }

    // ── النتيجة: الصدفة + كل المفاتيح مكتوبة + الختم ──
    expect(find.byType(AppShellScreen), findsOneWidget);
    final cfg = readCfg();
    expect(cfg['centerName'], 'مركز الصفوة');
    expect(cfg['clinics'], ['عيادة أ', 'عيادة ب']);
    // م253 — يُقرأ من **مصدر الحقيقة** لا يُثبَّت حرفياً: المعالجاتُ
    // المثبَّتةُ صارت اثنتين («تركيبات» ثم «مراجعة»)، وتثبيتُ القائمة
    // هنا كان يُسقط الاختبارَ على **آليةٍ** تغيّرت لا على قرارٍ تغيّر
    // (القرارُ المحروس: المعالجُ يكتب المفاتيحَ كلَّها ثم يختم).
    // وبهذه الصياغة يبقى الحاجزُ صحيحاً لأيِّ مثبَّتةٍ تُضاف لاحقاً.
    expect(cfg['services'], ['حشو', 'تنظيف', ...kLockedServices]);
    expect((cfg['servicePrices'] as Map)['حشو'], 150);
    expect((cfg['servicePrices'] as Map)['تنظيف'], 80);
    expect(cfg['labs'], ['مخبر النور']);
    expect(cfg['currency'], 'د.ك');
    expect(
      cfg['ratesEnabled'],
      isFalse,
      reason: 'تخطّي سؤال النسب يترك الميزة معطّلة',
    );
    final types = (cfg['labTypesByLab'] as Map)['مخبر النور'] as List;
    expect(types.length, 2);
    expect((types[0] as Map)['name'], 'زيركون');
    expect((types[0] as Map)['defaultPrice'], 300);
    expect((types[1] as Map)['name'], 'بورسلان');
    expect(setupFlag(tester), isTrue);
  });

  testWidgets('م467 — رجوع/تقدم يحفظ الحقول ويمنع تكرار عناصر الإعداد', (
    tester,
  ) async {
    await bootFresh(tester);
    await tester.enterText(
      find.byKey(const Key('gate-center-name')),
      'مركز الرجوع',
    );
    await tester.enterText(
      find.byKey(const Key('gate-clinic-0')),
      'عيادة رجوع',
    );
    await tester.tap(find.byKey(const Key('gate-submit')));
    await settle(tester);
    expect(find.byKey(const Key('gate-logout')), findsOneWidget);
    expect(find.byKey(const Key('gate-setup-back')), findsOneWidget);
    expect(find.byKey(const Key('gate-logout')), findsOneWidget);
    await tapSetupBack(tester);
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('gate-center-name')))
          .controller!
          .text,
      'مركز الرجوع',
    );
    await tester.tap(find.byKey(const Key('gate-submit')));
    await settle(tester);

    await tester.enterText(find.byKey(const Key('gate-svc-name-0')), 'حشو');
    await tester.enterText(find.byKey(const Key('gate-svc-price-0')), '150');
    await tapVisible(tester, const Key('gate-services-next'));
    await settle(tester);
    expect(find.byKey(const Key('gate-setup-back')), findsOneWidget);
    expect(find.byKey(const Key('gate-logout')), findsOneWidget);

    await tapSetupBack(tester);
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('gate-svc-name-0')))
          .controller!
          .text,
      'حشو',
    );
    await tapVisible(tester, const Key('gate-services-next'));
    await settle(tester);
    final afterForward = readCfg();
    expect(afterForward['services'], [
      'حشو',
      'حشو عصب خلفي',
      ...kLockedServices,
    ]);

    await skipRates(tester);
    expect(find.byKey(const Key('gate-setup-back')), findsOneWidget);
    expect(find.byKey(const Key('gate-logout')), findsOneWidget);
    await tester.enterText(
      find.byKey(const Key('gate-lab-name-0')),
      'مختبر واحد',
    );
    await tester.enterText(find.byKey(const Key('gate-labtype-0-0')), 'زيركون');
    await tapSetupBack(tester);
    await skipRates(tester);
    await settle(tester);
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('gate-lab-name-0')))
          .controller!
          .text,
      'مختبر واحد',
    );
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('gate-labtype-0-0')))
          .controller!
          .text,
      'زيركون',
    );
    await tester.ensureVisible(find.byKey(const Key('gate-labs-finish')));
    await tester.tap(find.byKey(const Key('gate-labs-finish')));
    await settle(tester);
    expect(find.byKey(const Key('gate-setup-back')), findsOneWidget);
    expect(find.byKey(const Key('gate-logout')), findsOneWidget);
    await finishWithDefaultCurrency(tester);
    final cfg = readCfg();
    expect(cfg['services'], ['حشو', 'حشو عصب خلفي', ...kLockedServices]);
    expect(cfg['labs'], ['مختبر واحد']);
  });

  testWidgets('م467 — تسجيل الخروج يلغي الحقول الجزئية قبل إنهاء الجلسة', (
    tester,
  ) async {
    await bootFresh(tester);
    await tester.enterText(
      find.byKey(const Key('gate-center-name')),
      'مركز مؤقت',
    );
    await tester.enterText(
      find.byKey(const Key('gate-clinic-0')),
      'عيادة مؤقتة',
    );
    await tester.tap(find.byKey(const Key('gate-submit')));
    await settle(tester);
    await tester.enterText(
      find.byKey(const Key('gate-svc-name-0')),
      'معالجة مؤقتة',
    );
    await tapVisible(tester, const Key('gate-services-next'));
    await settle(tester);
    final signedInContainer = ProviderScope.containerOf(
      tester.element(find.byType(DentalApp)),
      listen: false,
    );
    final signedIn = signedInContainer.read(authProvider) as SignedIn;
    final uid = signedIn.user.uid;
    await tapSetupLogout(tester);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final c = ProviderScope.containerOf(
      tester.element(find.byType(DentalApp)),
      listen: false,
    );
    expect(c.read(authProvider), isA<SignedOut>());
    final cfg = readCfg();
    expect(cfg['centerName'], '');
    expect(cfg['clinics'], isEmpty);
    expect(cfg['services'], isEmpty);
    expect(cfg['labs'], isEmpty);
    expect(cfg[kSetupStepKey], 0);
    expect(cfg[kSetupRateChoicePendingKey], isFalse);
    expect(cfg[kSetupLabsPendingKey], isFalse);
    expect(cfg[kSetupLogoPendingKey], isFalse);
    expect(
      isSetupFlagSet(signedInContainer.read(localDbProvider), uid),
      isFalse,
    );
  });

  testWidgets('م466 — اختيار تفعيل النسب يُحفظ قبل خطوة المختبرات', (
    tester,
  ) async {
    await bootFresh(tester);
    await tester.enterText(
      find.byKey(const Key('gate-center-name')),
      'مركز النسب',
    );
    await tester.enterText(find.byKey(const Key('gate-clinic-0')), 'ع1');
    await tester.tap(find.byKey(const Key('gate-submit')));
    await settle(tester);
    await tester.enterText(find.byKey(const Key('gate-svc-name-0')), 'حشو');
    await tapVisible(tester, const Key('gate-services-next'));
    await settle(tester);
    await tester.tap(find.byKey(const Key('gate-rates-enable')));
    await settle(tester);
    expect(find.byKey(const Key('gate-rates-window-confirm')), findsOneWidget);
    await tester.tap(find.byKey(const Key('gate-rates-window-confirm')));
    await settle(tester);
    expect(find.byKey(const Key('gate-rates-apply-all')), findsOneWidget);
    await tester.tap(find.byKey(const Key('gate-rates-apply-all')));
    await settle(tester);
    final saveRates = find.byKey(const Key('gate-rates-selection-save'));
    await tester.ensureVisible(saveRates);
    await tester.tap(saveRates);
    await settle(tester);
    final cfg = readCfg();
    expect(cfg['ratesEnabled'], isTrue);
    expect((cfg[clinicRatePeriodsKey] as List), isNotEmpty);
    expect(cfg[kSetupLabsPendingKey], isTrue);
    expect(find.byKey(const Key('gate-lab-name-0')), findsOneWidget);
    expect(
      setupFlag(tester),
      isFalse,
      reason: 'اختيار النسب لا يختم إعداد الحساب قبل المختبرات والشعار والعملة',
    );
  });

  /// م191/ز — كان اسمه «المختبرات اختيارية» ويوثّق العلة؛ صار يحرس نقيضها.
  testWidgets('م191/ز — «حفظ وإنهاء» بلا مختبر يُمنع ولا يُختم الإعداد', (
    tester,
  ) async {
    await bootFresh(tester);
    await tester.enterText(find.byKey(const Key('gate-center-name')), 'مركز');
    await tester.enterText(find.byKey(const Key('gate-clinic-0')), 'ع1');
    await tester.tap(find.byKey(const Key('gate-submit')));
    await settle(tester);
    await tapVisible(tester, const Key('gate-services-next'));
    await settle(tester);
    await skipRates(tester);
    // البطاقة المبذورة فارغةُ الاسم ⇒ الإنهاء مرفوض.
    await tapFinish(tester);
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 400));
    }
    expect(
      find.byType(AppShellScreen),
      findsNothing,
      reason: 'لا دخول للتطبيق بحسابٍ بلا مختبرات',
    );
    expect(find.byKey(const Key('gate-error')), findsOneWidget);
    expect(
      find.byKey(const Key('gate-add-lab')),
      findsOneWidget,
      reason: 'ما زلنا في خطوة المختبرات',
    );
    expect(readCfg().containsKey('labs'), isFalse);
    expect(setupFlag(tester), isFalse, reason: 'العلم لم يُختم');
  });

  testWidgets('م191/ز — مختبرٌ بلا تركيبةٍ يُمنع، ورسالته تسمّيه', (
    tester,
  ) async {
    await bootFresh(tester);
    await tester.enterText(find.byKey(const Key('gate-center-name')), 'مركز');
    await tester.enterText(find.byKey(const Key('gate-clinic-0')), 'ع1');
    await tester.tap(find.byKey(const Key('gate-submit')));
    await settle(tester);
    await tapVisible(tester, const Key('gate-services-next'));
    await settle(tester);
    await skipRates(tester);
    // اسمٌ بلا نوع تركيبةٍ واحد.
    await tester.enterText(
      find.byKey(const Key('gate-lab-name-0')),
      'مخبر الأمل',
    );
    await tapFinish(tester);
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 400));
    }
    expect(find.byType(AppShellScreen), findsNothing);
    expect(
      find.textContaining('مخبر الأمل'),
      findsWidgets,
      reason: 'الرسالة تسمّي المختبر الناقص لا رفضاً مبهماً',
    );
    expect(setupFlag(tester), isFalse);

    // إكمال التركيبة يفكّ المنع فوراً.
    await tester.enterText(find.byKey(const Key('gate-labtype-0-0')), 'زيركون');
    await tapFinish(tester);
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 400));
    }
    await finishWithDefaultCurrency(tester);
    expect(find.byType(AppShellScreen), findsOneWidget);
    final types = (readCfg()['labTypesByLab'] as Map)['مخبر الأمل'] as List;
    expect((types.first as Map)['name'], 'زيركون');
    expect(setupFlag(tester), isTrue);
  });

  testWidgets('م191/ز — مختبرٌ ثانٍ بلا اسم يُمنع (لا يُتخطّى صامتاً)', (
    tester,
  ) async {
    await bootFresh(tester);
    await tester.enterText(find.byKey(const Key('gate-center-name')), 'مركز');
    await tester.enterText(find.byKey(const Key('gate-clinic-0')), 'ع1');
    await tester.tap(find.byKey(const Key('gate-submit')));
    await settle(tester);
    await tapVisible(tester, const Key('gate-services-next'));
    await settle(tester);
    await skipRates(tester);
    await tester.enterText(
      find.byKey(const Key('gate-lab-name-0')),
      'مخبر أول',
    );
    await tester.enterText(find.byKey(const Key('gate-labtype-0-0')), 'زيركون');
    // بطاقةٌ ثانية تُترك فارغة تماماً.
    await tester.tap(find.byKey(const Key('gate-add-lab')));
    await settle(tester);
    await tapFinish(tester);
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 400));
    }
    expect(find.byType(AppShellScreen), findsNothing);
    expect(find.byKey(const Key('gate-error')), findsOneWidget);
    expect(setupFlag(tester), isFalse);
  });

  testWidgets('الخطوة ٢ إلزامية: تفريغ كل المعالجات يمنع المتابعة', (
    tester,
  ) async {
    await bootFresh(tester);
    await tester.enterText(find.byKey(const Key('gate-center-name')), 'مركز');
    await tester.enterText(find.byKey(const Key('gate-clinic-0')), 'ع1');
    await tester.tap(find.byKey(const Key('gate-submit')));
    await settle(tester);
    // م181 — الصفان الحرّان فقط يُفرَّغان («تركيبات» المثبتة لا تُحرَّر
    // أصلاً) — ويبقى الشرط: معالجة حرة واحدة على الأقل.
    for (var i = 0; i < 2; i++) {
      await tester.enterText(find.byKey(Key('gate-svc-name-$i')), '');
    }
    await tapVisible(tester, const Key('gate-services-next'));
    await settle(tester);
    expect(find.byKey(const Key('gate-error')), findsOneWidget);
    expect(
      find.byKey(const Key('gate-add-lab')),
      findsNothing,
      reason: 'لا انتقال للخطوة الثالثة',
    );
  });
}
