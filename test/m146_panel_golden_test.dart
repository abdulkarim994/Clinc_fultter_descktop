/// م146 — لقطاتٌ ذهبية للوح «زيارة جديدة» الجانبي (عقد التصميم «د»).
///
/// الغرض مزدوج:
///  1) توليد صورٍ حقيقية للتصميم (بخطوط التطبيق) يراجعها المشرف والمالك
///     قبل الدمج — تُولَّد محلياً بـ:
///     GOLDENS=1 flutter test test/m146_panel_golden_test.dart --update-goldens
///  2) حارس اللاتمرير: على 1366×768 بأسوأ حالة (تركيبات + دين معاً) يجب
///     ألا يفيض أي RenderFlex (الفيض يُسقط الاختبار تلقائياً) وأن يبقى
///     زر الحفظ داخل حدود الشاشة بلا تمرير.
///
/// اللقطات تقفز في CI (لا متغير GOLDENS) — مقارنة البكسل عبر أجهزةٍ
/// مختلفة هشّة، والحارس الوظيفي (اللاتمرير) يُشغَّل دائماً.
library;

import 'dart:io';
import 'dart:typed_data' show ByteData;

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/features/desktop/desktop_gate.dart';
import 'package:dental_clinic_flutter/main.dart';
import 'package:flutter/material.dart' hide Row;
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart'
    show EventChannel, FontLoader, LogicalKeyboardKey, MethodChannel;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'staff_test_session.dart' show staffAdminSession;

final _goldens = Platform.environment.containsKey('GOLDENS');

/// InputDecorator can occupy 44px while painting a shorter outline inside it.
/// Measure its painted container from a descendant, not the TextField bounds.
({Rect frame, Rect content}) _paintedFieldGeometry(
  WidgetTester tester,
  String key,
) {
  final field = find.byKey(Key(key));
  final decoratorFinder = find.descendant(
    of: field,
    matching: find.byType(InputDecorator),
  );
  expect(decoratorFinder, findsOneWidget, reason: key);
  final decorator = tester.widget<InputDecorator>(decoratorFinder);
  final editable = find.descendant(
    of: decoratorFinder,
    matching: find.byType(EditableText),
  );
  final content = editable.evaluate().isNotEmpty
      ? editable
      : find.byWidget(decorator.child!);
  final container = InputDecorator.containerOf(tester.element(content));
  expect(container, isNotNull, reason: '$key must have a painted container');
  return (
    frame: container!.localToGlobal(Offset.zero) & container.size,
    content: tester.getRect(content),
  );
}

void _expectConsistentPaintedFieldHeights(WidgetTester tester) {
  // The identity row draws its outline in a DecoratedBox around FileCodeBox.
  final identityFrame = tester.getRect(
    find
        .ancestor(
          of: find.byKey(const Key('rec-file-code')),
          matching: find.byType(DecoratedBox),
        )
        .first,
  );
  expect(identityFrame.height, closeTo(44, .1));
  for (final key in ['rec-name', 'rec-clinic', 'rec-phone', 'rec-date']) {
    final frame = tester.getRect(
      find
          .ancestor(
            of: find.byKey(Key(key)),
            matching: find.byType(DecoratedBox),
          )
          .first,
    );
    expect(frame.height, closeTo(identityFrame.height, .1), reason: key);
  }
  for (final key in [
    'rec-file-code',
    'rec-name',
    'rec-clinic',
    'rec-phone',
    'rec-date',
  ]) {
    final f = find.byKey(Key(key));
    final frame = tester.getRect(
      find.ancestor(of: f, matching: find.byType(DecoratedBox)).first,
    );
    final edit = find.descendant(of: f, matching: find.byType(EditableText));
    final child = edit.evaluate().isEmpty
        ? find.descendant(of: f, matching: find.byType(Text)).first
        : edit;
    final delta = tester.getRect(child).center - frame.center;
    expect(delta.distance, lessThanOrEqualTo(1), reason: '$key offset $delta');
  }
  final dateText = find
      .descendant(
        of: find.byKey(const Key('rec-date')),
        matching: find.byType(Text),
      )
      .first;
  final dateParagraph = tester.renderObject<RenderParagraph>(dateText);
  expect(
    dateParagraph.getMaxIntrinsicWidth(double.infinity),
    lessThanOrEqualTo(dateParagraph.size.width + .1),
    reason: 'The full date must fit, including its last digit',
  );
  for (final key in [
    'rec-service',
    'rec-amount',
    'rec-labname',
    'rec-prostype',
    'rec-prosunits',
    'rec-prosunitprice',
    'rec-lab',
    'rec-firstpay',
    'rec-phone2',
    'rec-notes',
  ]) {
    final geometry = _paintedFieldGeometry(tester, key);
    expect(
      (geometry.content.center - geometry.frame.center).distance,
      lessThanOrEqualTo(1),
      reason: key,
    );
    expect(
      geometry.frame.height,
      closeTo(identityFrame.height, .1),
      reason: '$key outline must match the identity row, not just its widget',
    );
    expect(
      geometry.content.top,
      greaterThanOrEqualTo(geometry.frame.top - .1),
      reason: '$key content must fit above the bottom border',
    );
    expect(
      geometry.content.bottom,
      lessThanOrEqualTo(geometry.frame.bottom + .1),
      reason: '$key content must fit inside the painted outline',
    );
  }
}

/// تحميل خطوط التطبيق الحقيقية كي لا تُرسم اللقطات بمربعات Ahem.
Future<void> _loadAppFonts() async {
  Future<void> load(String family, List<String> files) async {
    final loader = FontLoader(family);
    for (final f in files) {
      final bytes = File('assets/fonts/$f').readAsBytesSync();
      loader.addFont(Future.value(ByteData.view(bytes.buffer)));
    }
    await loader.load();
  }

  await load('Qomra', [
    'Qomra-Regular.ttf',
    'Qomra-Medium.ttf',
    'Qomra-Bold.ttf',
  ]);
  await load('Cairo', [
    'Cairo-Regular.ttf',
    'Cairo-SemiBold.ttf',
    'Cairo-Bold.ttf',
  ]);
  // خط الأيقونات من كاش فلاتر — بدونه تُرسم الأيقونات مربعاتٍ فارغة في
  // اللقطات. المسار يُحلّ من FLUTTER_ROOT (تضبطه أداة flutter test)، وإن
  // غاب الملف نتجاوز بهدوء: الأيقونات تلزم اللقطات المحلية فقط، وحارس
  // اللاتمرير على CI لا يحتاجها.
  final root = Platform.environment['FLUTTER_ROOT'];
  if (root != null) {
    final iconsFile = File(
      '$root/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
    );
    if (iconsFile.existsSync()) {
      final iconsLoader = FontLoader('MaterialIcons');
      final iconBytes = iconsFile.readAsBytesSync();
      iconsLoader.addFont(Future.value(ByteData.view(iconBytes.buffer)));
      await iconsLoader.load();
    }
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;
  setUpAll(() async {
    await _loadAppFonts();
    // كتم قناتَي connectivity_plus — لا تنفيذ لهما في بيئة الاختبار،
    // واستثناءاتهما غير المتزامنة تُفشل اختبارات اللقطات دون داعٍ.
    binding.defaultBinaryMessenger.setMockStreamHandler(
      const EventChannel('dev.fluttercommunity.plus/connectivity_status'),
      MockStreamHandler.inline(
        onListen: (args, events) => events.success(const ['wifi']),
      ),
    );
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('dev.fluttercommunity.plus/connectivity'),
      (call) async => const ['wifi'],
    );
  });
  setUp(() => tmp = Directory.systemTemp.createTempSync('m146_'));
  tearDown(() {
    debugForceDesktopUi = null;
    tmp.deleteSync(recursive: true);
  });

  Future<void> boot(
    WidgetTester tester, {
    Size size = const Size(1600, 1000),
    bool dark = false,
    double scale = 1,
  }) async {
    debugForceDesktopUi = true;
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final c = ProviderContainer(
      overrides: [
        staffAdminSession(),
        dbDirProvider.overrideWithValue(tmp.path),
      ],
    );
    final auth = c.read(authServiceProvider);
    await auth.register('doc@clinic.ly', 'secret12');
    await auth.login('doc@clinic.ly', 'secret12', remember: true);
    c.read(reposProvider).settings.set('app.config', {
      'centerName': 'عيادة الصفوة',
      'clinics': [
        'الصفوة',
        'النخبة',
        'عيادة الدكتور عبدالرحمن السنوسي لطب وجراحة الأسنان',
      ],
      'labs': ['مختبر الابتسامة', 'مختبر النور'],
      'labTypesByLab': {
        'مختبر الابتسامة': [
          {'name': 'زيركون', 'defaultPrice': 200},
        ],
        'مختبر النور': [
          {'name': 'بورسلين', 'defaultPrice': 150},
        ],
      },
      'services': ['حشو', 'قلع', 'تركيبات', 'تنظيف'],
      'payments': ['كاش', 'تحويل'],
      'servicePrices': {'حشو': 150, 'تركيبات': 900},
      // التحاليل الثلاثية مفعّلة كي تظهر في اللقطات.
      'analyses3': {'price': 50, 'enabled': true},
    });
    c.dispose();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          staffAdminSession(),
          themeModeProvider.overrideWith((ref) => dark ? 'dark' : 'light'),
          fontScaleProvider.overrideWith((ref) => scale),
          dbDirProvider.overrideWithValue(tmp.path),
        ],
        child: const DentalApp(),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
  }

  Future<void> openPanel(WidgetTester tester) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    // م370 — نبضةٌ ثانيةٌ تُتمّ حركةَ انزلاق اللوح. مقيسٌ على 1366×768:
    // بعد النبضة الأولى يكون اللوح ما زال داخلاً فمركزُ `rec-service` على
    // x = -18.2 (و`rec-save` كلُّه سالبٌ) ⇒ أيُّ نقرةٍ تقع خارج الشاشة.
    // يستقرّ عند x = 636.5 بعد ~300ms إضافية. ونبضةٌ صريحةٌ لا
    // `pumpAndSettle` — فالأخيرةُ لا تعود مع أيِّ حركةٍ دائمةٍ في الشجرة.
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<void> pickDebt(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('rec-debt-toggle')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 260));
  }

  Future<void> pickService(WidgetTester tester, String s) async {
    await tester.tap(find.byKey(const Key('rec-service')));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(find.text(s).last);
    await tester.pump(const Duration(milliseconds: 260));
  }

  testWidgets('لقطة: الحالة الافتراضية 1600×1000', (tester) async {
    await boot(tester);
    await openPanel(tester);
    await expectLater(
      find.byType(DentalApp),
      matchesGoldenFile('goldens/m146_panel_default.png'),
    );
  }, skip: !_goldens);

  testWidgets('لقطة: تركيبات مفتوحة 1600×1000', (tester) async {
    await boot(tester);
    await openPanel(tester);
    await pickService(tester, 'تركيبات');
    await expectLater(
      find.byType(DentalApp),
      matchesGoldenFile('goldens/m146_panel_pros.png'),
    );
  }, skip: !_goldens);

  testWidgets('لقطة: دين + تحاليل معاً 1600×1000', (tester) async {
    await boot(tester);
    await openPanel(tester);
    await pickDebt(tester);
    await tester.tap(find.byKey(const Key('rec-analysis-toggle')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 260));
    await expectLater(
      find.byType(DentalApp),
      matchesGoldenFile('goldens/m146_panel_debt_analysis.png'),
    );
  }, skip: !_goldens);

  for (final size in [
    const Size(1366, 768),
    const Size(1600, 1000),
    const Size(1100, 650),
  ]) {
    testWidgets(
      'All expanded visit fields visible without scrolling at $size',
      (tester) async {
        await boot(tester, size: size);
        await openPanel(tester);
        await pickService(tester, 'تركيبات');
        await pickDebt(tester);
        await tester.tap(find.byKey(const Key('rec-analysis-toggle')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.byKey(const Key('rec-phone2-add')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump(const Duration(milliseconds: 400));
        _expectConsistentPaintedFieldHeights(tester);
        if (_goldens) {
          await expectLater(
            find.byType(DentalApp),
            matchesGoldenFile('goldens/expanded-${size.width.toInt()}.png'),
          );
        }
        final panel = tester.getRect(
          find.byKey(const Key('desktop-visit-form')),
        );
        for (final key in [
          'rec-labname',
          'rec-prostype',
          'rec-prosunits',
          'rec-prosunitprice',
          'rec-lab',
          'pros-net',
          'pros-doc',
          'pros-clin',
          'rec-firstpay',
          'rec-analysis-pay',
          'rec-phone2',
          'rec-notes',
          'rec-save',
        ]) {
          final finder = find.byKey(Key(key));
          expect(finder, findsOneWidget);
          final r = tester.getRect(finder);
          expect(r.top, greaterThanOrEqualTo(panel.top - 1), reason: key);
          expect(r.bottom, lessThanOrEqualTo(panel.bottom), reason: key);
          expect(r.left, greaterThanOrEqualTo(0), reason: key);
          expect(r.right, lessThanOrEqualTo(size.width), reason: key);
          expect(
            finder.hitTestable(),
            findsOneWidget,
            reason: '$key must be hittable',
          );
        }
        final form = find.byKey(const Key('desktop-visit-form'));
        for (final element
            in find
                .descendant(of: form, matching: find.byType(Scrollable))
                .evaluate()) {
          final state = (element as StatefulElement).state as ScrollableState;
          expect(
            state.position.maxScrollExtent,
            0,
            reason: 'No overflowing form scrollable',
          );
        }
        for (final key in [
          'rec-clinic',
          'rec-service',
          'rec-labname',
          'rec-prostype',
        ]) {
          await tester.tap(find.byKey(Key(key)));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 250));
          final popup = find.byKey(const Key('desktop-choice-popup'));
          final rect = tester.getRect(popup);
          expect(
            panel.inflate(1).contains(rect.topLeft),
            isTrue,
            reason: '$key $rect in $panel',
          );
          expect(
            panel.inflate(1).contains(rect.bottomRight),
            isTrue,
            reason: '$key $rect in $panel',
          );
          Navigator.of(tester.element(popup)).pop();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 250));
        }
        final amountBeforeFocus = _paintedFieldGeometry(tester, 'rec-amount');
        await tester.tap(find.byKey(const Key('rec-amount')));
        await tester.pump(const Duration(milliseconds: 220));
        expect(
          tester
              .widget<InputDecorator>(
                find.descendant(
                  of: find.byKey(const Key('rec-amount')),
                  matching: find.byType(InputDecorator),
                ),
              )
              .isFocused,
          isTrue,
        );
        expect(
          _paintedFieldGeometry(tester, 'rec-amount').frame,
          amountBeforeFocus.frame,
          reason: 'Focusing an amount must preserve the painted field size',
        );
        final nameFrame = find
            .ancestor(
              of: find.byKey(const Key('rec-name')),
              matching: find.byType(DecoratedBox),
            )
            .first;
        final beforeNameFocus = tester.getRect(nameFrame);
        await tester.tap(find.byKey(const Key('rec-name')));
        await tester.pump(const Duration(milliseconds: 220));
        final focusedBorder =
            (tester.widget<DecoratedBox>(nameFrame).decoration as BoxDecoration)
                    .border!
                as Border;
        expect(
          focusedBorder.top.width,
          1.5,
          reason: 'Identity inputs must show keyboard/pointer focus',
        );
        expect(tester.getRect(nameFrame), beforeNameFocus);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final fixture in [
    (dark: true, size: const Size(1600, 1000), golden: 'visit-dark-enlarged'),
    (
      dark: false,
      size: const Size(1100, 650),
      golden: 'visit-compact-enlarged',
    ),
  ]) {
    testWidgets(
      'Populated prosthetics enlarged ${fixture.size} dark=${fixture.dark}',
      (t) async {
        await boot(t, size: fixture.size, dark: fixture.dark, scale: 1.15);
        await openPanel(t);
        await pickService(t, 'تركيبات');
        await pickDebt(t);
        await t.tap(find.byKey(const Key('rec-analysis-toggle')));
        await t.pump();
        await t.enterText(
          find.byKey(const Key('rec-name')),
          'عبدالرحمن محمد عبدالله السنوسي المصراتي',
        );
        await t.enterText(find.byKey(const Key('rec-phone')), '0912345678');
        await t.tap(find.byKey(const Key('rec-phone2-add')));
        await t.pump();
        await t.enterText(find.byKey(const Key('rec-phone2')), '0923456789');
        await t.enterText(
          find.byKey(const Key('rec-notes')),
          'تركيبات زيركون للفك العلوي',
        );
        await t.tap(find.byKey(const Key('rec-clinic')));
        await t.pumpAndSettle();
        await t.tap(
          find.text('عيادة الدكتور عبدالرحمن السنوسي لطب وجراحة الأسنان').last,
        );
        await t.pumpAndSettle();
        await t.enterText(find.byKey(const Key('rec-amount')), '1200');
        await t.tap(find.byKey(const Key('rec-labname')));
        await t.pumpAndSettle();
        await t.tap(find.text('مختبر الابتسامة').last);
        await t.pumpAndSettle();
        await t.tap(find.byKey(const Key('rec-prostype')));
        await t.pumpAndSettle();
        await t.tap(find.text('زيركون').last);
        await t.pumpAndSettle();
        await t.enterText(find.byKey(const Key('rec-prosunits')), '2');
        await t.enterText(find.byKey(const Key('rec-firstpay')), '300');
        await t.pump();
        expect(
          t
              .widget<TextField>(find.byKey(const Key('rec-lab')))
              .controller!
              .text,
          '400',
        );
        _expectConsistentPaintedFieldHeights(t);
        expect(
          t.getRect(find.byKey(const Key('rec-save'))).bottom,
          lessThanOrEqualTo(fixture.size.height),
        );
        expect(
          t.getRect(find.byKey(const Key('dock-title'))).top,
          greaterThan(t.getRect(find.byKey(const Key('desk-workspace'))).top),
          reason: 'The visit title must stay below the app header and banners',
        );
        if (_goldens) {
          await expectLater(
            find.byType(DentalApp),
            matchesGoldenFile('goldens/${fixture.golden}.png'),
          );
        }
        await t.tap(find.byKey(const Key('rec-labname')));
        await t.pumpAndSettle();
        await t.tap(find.text('مختبر النور').last);
        await t.pumpAndSettle();
        expect(find.text('زيركون'), findsNothing);
        expect(t.takeException(), isNull);
      },
    );
  }

  testWidgets('لقطة + حارس اللاتمرير: أسوأ حالة على 1366×768', (tester) async {
    await boot(tester, size: const Size(1366, 768));
    await openPanel(tester);
    await pickService(tester, 'تركيبات');
    await pickDebt(tester);
    // أي RenderFlex overflow يُسقط الاختبار هنا تلقائياً.
    // زر الحفظ يجب أن يبقى داخل حدود الشاشة بلا تمرير.
    final saveRect = tester.getRect(find.byKey(const Key('rec-save')));
    expect(
      saveRect.bottom,
      lessThanOrEqualTo(768),
      reason: 'زر الحفظ خرج عن الشاشة — ميزانية اللاتمرير انكسرت',
    );
    if (_goldens) {
      await expectLater(
        find.byType(DentalApp),
        matchesGoldenFile('goldens/m146_panel_worstcase_768.png'),
      );
    }
  });
}
