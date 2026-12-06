import 'dart:io';
import 'dart:ui' as ui;

import 'package:dental_clinic_flutter/core/theme/app_theme.dart';
import 'package:dental_clinic_flutter/core/widgets/mobile_choice_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    for (final family in ['Qomra', 'Cairo']) {
      final loader = FontLoader(family);
      for (final weight in ['Regular', 'Bold']) {
        loader.addFont(rootBundle.load('assets/fonts/$family-$weight.ttf'));
      }
      await loader.load();
    }
    final root = Platform.environment['FLUTTER_ROOT'];
    if (root != null) {
      final loader = FontLoader('MaterialIcons');
      loader.addFont(
        Future.value(
          ByteData.sublistView(
            File(
              '$root/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
            ).readAsBytesSync(),
          ),
        ),
      );
      await loader.load();
    }
  });
  final options = [
    'إِبراهيم',
    'معالجة طويلة جداً لاختبار امتداد النص العربي في قائمة اختيار صغيرة',
    ...List.generate(30, (i) => 'عيادة رقم ${i + 1}'),
  ];

  Future<void> boot(
    WidgetTester t, {
    double scale = 1,
    String? selected,
    ValueChanged<String?>? onPicked,
    List<String>? choices,
    String title = 'المعالجة',
  }) async {
    t.view.physicalSize = const Size(360, 800);
    t.view.devicePixelRatio = 1;
    t.view.viewPadding = const FakeViewPadding(top: 24, bottom: 20);
    t.view.padding = const FakeViewPadding(top: 24, bottom: 20);
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(scale)),
          child: Directionality(
            textDirection: TextDirection.rtl,
            child: RepaintBoundary(
              key: const Key('picker-capture'),
              child: child!,
            ),
          ),
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                final value = await showMobileChoicePicker<String>(
                  context,
                  title: title,
                  options: choices ?? options,
                  label: (v) => v,
                  selectedValue: selected,
                );
                onPicked?.call(value);
              },
              child: const Text('افتح'),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('افتح'));
    await t.pumpAndSettle();
  }

  testWidgets('Arabic search, no results, clear, selection and large lists', (
    t,
  ) async {
    String? picked;
    await boot(t, selected: 'إِبراهيم', onPicked: (value) => picked = value);
    expect(t.testTextInput.isVisible, isFalse);
    expect(find.text('32 نتيجة'), findsOneWidget);
    final first = find.byKey(const ValueKey('mobile-choice-option-0'));
    expect(t.getSize(first).height, greaterThanOrEqualTo(48));
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);
    final search = find.byKey(const Key('mobile-choice-search'));
    await t.enterText(search, 'غير موجود');
    await t.pumpAndSettle();
    expect(find.text('لا توجد نتائج'), findsOneWidget);
    expect(find.text('0 نتيجة'), findsOneWidget);
    await t.tap(find.byKey(const Key('mobile-choice-clear')));
    await t.pumpAndSettle();
    expect(find.text('32 نتيجة'), findsOneWidget);
    await t.enterText(search, 'ابراهيم');
    await t.pumpAndSettle();
    expect(find.text('إِبراهيم'), findsOneWidget);
    expect(find.text('1 نتيجة'), findsOneWidget);
    await t.tap(first);
    await t.pumpAndSettle();
    expect(picked, 'إِبراهيم');
    expect(find.byKey(const Key('mobile-choice-shell')), findsNothing);
    expect(t.takeException(), isNull);
  });

  testWidgets('Header stays fixed across keyboard changes at enlarged text', (
    t,
  ) async {
    await boot(t, scale: 1.6);
    final header = find.byKey(const Key('mobile-choice-header'));
    final shell = find.byKey(const Key('mobile-choice-shell'));
    final search = find.byKey(const Key('mobile-choice-search'));
    final before = t.getRect(header);
    final shellBefore = t.getRect(shell);
    final longItem = find.byKey(const ValueKey('mobile-choice-option-1'));
    expect(t.getSize(longItem).width, lessThanOrEqualTo(360));
    expect(t.getSize(longItem).height, greaterThan(52));
    await t.tap(search);
    await t.pump();
    for (final inset in [150.0, 300.0, 150.0, 0.0]) {
      t.view.viewInsets = FakeViewPadding(bottom: inset);
      t.view.padding = FakeViewPadding(top: 24, bottom: inset == 0 ? 20 : 0);
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      expect(t.getRect(header).top, before.top);
      expect(t.getRect(shell), shellBefore);
      final viewport = t.getRect(
        find.byKey(const Key('mobile-choice-results')),
      );
      expect(viewport.bottom, lessThanOrEqualTo(800 - inset));
      expect(t.takeException(), isNull);
    }
    await t.enterText(search, 'عيادة رقم 30');
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('mobile-choice-option-31')));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  });

  testWidgets('Close returns no selection', (t) async {
    String? picked = 'original';
    await boot(t, onPicked: (value) => picked = value);
    await t.tap(find.byKey(const Key('mobile-choice-close')));
    await t.pumpAndSettle();
    expect(picked, isNull);
  });

  testWidgets(
    'phone clinic picker previews',
    (t) async {
      final clinics = [
        'د. عبد الكريم إبراهيم',
        'د. عبد الفتاح الدليمي',
        'د. صلاح الماعز',
        'عيادة النخبة المتخصصة في علاج وتجميل الأسنان والتركيبات',
        ...List.generate(24, (i) => 'عيادة الأسنان ${i + 1}'),
      ];
      await boot(
        t,
        choices: clinics,
        title: 'العيادة',
        selected: clinics.first,
      );
      Future<void> capture(String name) => t.runAsync(() async {
        final boundary = t.renderObject<RenderRepaintBoundary>(
          find.byKey(const Key('picker-capture')),
        );
        final image = await boundary.toImage(pixelRatio: 2);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        final dir = Directory('docs/design-preview/new-visit/phone')
          ..createSync(recursive: true);
        File(
          '${dir.path}/$name.png',
        ).writeAsBytesSync(bytes!.buffer.asUint8List());
        image.dispose();
      });
      await capture('clinic-picker');
      await t.enterText(find.byKey(const Key('mobile-choice-search')), 'عبد');
      await t.pumpAndSettle();
      await capture('clinic-picker-search');
      expect(t.takeException(), isNull);
    },
    skip: !Platform.environment.containsKey('VISIT_PREVIEWS'),
  );
}
