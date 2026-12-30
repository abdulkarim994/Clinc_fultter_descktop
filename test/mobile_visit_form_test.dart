import 'dart:io';
import 'dart:ui' as ui;

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/theme/app_theme.dart';
import 'package:dental_clinic_flutter/features/desktop/desktop_gate.dart';
import 'package:dental_clinic_flutter/features/records/add_record_screen.dart';
import 'package:dental_clinic_flutter/features/records/daily_income_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'staff_test_session.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;
  late ProviderContainer container;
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
  setUp(() {
    debugForceDesktopUi = false;
    BrandColors.darkMode = false;
    tmp = Directory.systemTemp.createTempSync('phone-visit-');
    container = ProviderContainer(
      overrides: [
        staffAdminSession(),
        dbDirProvider.overrideWithValue(tmp.path),
      ],
    );
    container.read(reposProvider).settings.set('app.config', {
      'clinics': ['عيادة الصفوة', for (var i = 1; i < 24; i++) 'العيادة $i'],
      'services': ['حشو', 'تركيبات', 'مراجعة'],
      'servicePrices': {'حشو': 150},
      'payments': ['كاش', 'تحويل'],
      'labs': ['مختبر الابتسامة', 'مختبر النور'],
      'labTypesByLab': {
        'مختبر الابتسامة': [
          {'name': 'زيركون', 'defaultPrice': 200},
        ],
        'مختبر النور': [
          {'name': 'بورسلين', 'defaultPrice': 150},
        ],
      },
      'analyses3': {'enabled': true, 'price': 50},
    });
  });
  tearDown(() {
    container.dispose();
    tmp.deleteSync(recursive: true);
    debugForceDesktopUi = null;
    BrandColors.darkMode = false;
  });

  Future<void> boot(
    WidgetTester t, {
    double width = 390,
    double height = 844,
    double scale = 1,
    bool dark = false,
    Map<String, Object?>? editEntry,
  }) async {
    t.view.physicalSize = Size(width, height);
    t.view.devicePixelRatio = 1;
    t.view.viewPadding = const FakeViewPadding(top: 24, bottom: 20);
    t.view.padding = const FakeViewPadding(top: 24, bottom: 20);
    addTearDown(t.view.reset);
    BrandColors.darkMode = dark;
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildAppTheme(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(scale)),
            child: Directionality(
              textDirection: TextDirection.rtl,
              child: RepaintBoundary(
                key: const Key('phone-capture'),
                child: child!,
              ),
            ),
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: FilledButton(
                  onPressed: () =>
                      openAddRecordSheet(context, editEntry: editEntry),
                  child: const Text('فتح الزيارة'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('فتح الزيارة'));
    await t.pumpAndSettle();
  }

  Future<void> shot(WidgetTester t, String name) async {
    if (!Platform.environment.containsKey('VISIT_PREVIEWS')) return;
    await t.runAsync(() async {
      final boundary = t.renderObject<RenderRepaintBoundary>(
        find.byKey(const Key('phone-capture')),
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
  }

  testWidgets(
    'quick entry keeps visit fields, posts centre pharmacy sales and expenses once',
    (t) async {
      final repos = container.read(reposProvider);
      repos.settings.set('app.config', {
        ...container.read(appConfigProvider),
        'extraRevenueTypes': {
          'paste': {
            'name': 'معجون',
            'price': 12.35,
            'enabled': true,
            'kind': 'pharmacy',
          },
        },
      });
      container.read(configRevProvider.notifier).state++;
      await boot(t, width: 360, height: 800);
      Finder key(String id) => find.byKey(Key(id));
      Future<void> tap(String id) async {
        await t.ensureVisible(key(id));
        await t.pumpAndSettle();
        await t.tap(key(id));
        await t.pumpAndSettle();
      }

      final frame = t.getRect(key('mobile-visit-sheet'));
      await t.enterText(key('rec-name'), 'مريم');
      await tap('entry-expense');
      await t.enterText(key('entry-expense-title'), 'أدوات');
      await t.enterText(key('entry-expense-amount'), '٢٢٫٥٠');
      await t.pumpAndSettle();
      await shot(t, 'quick-expense');
      await tap('entry-revenue');
      expect(t.getRect(key('mobile-visit-sheet')), frame);
      expect(key('revenue-select-clinic'), findsNothing);
      await t.enterText(key('revenue-patient-name'), 'مريم');
      await t.tap(find.text('الصيدلية'));
      await t.pumpAndSettle();
      await t.enterText(key('pharmacy-quantity'), '٣');
      await t.pumpAndSettle();
      expect(find.textContaining('37.05'), findsOneWidget);
      await shot(t, 'quick-pharmacy');
      await tap('entry-visit');
      expect(t.widget<TextField>(key('rec-name')).controller!.text, 'مريم');
      await tap('entry-revenue');
      await tap('entry-save-another');
      final receipt = repos.records.getAll().single;
      expect(receipt['clinic'], anyOf(isEmpty, isNull));
      expect(receipt['patient_id'], anyOf(isNull, ''));
      expect(receipt['extraRevenuePatientName'], 'مريم');
      expect(receipt['extraRevenueQuantity'], 3);
      expect(receipt['extraRevenueUnitPrice'], 12.35);
      expect(receipt['amount'], 37.05);
      expect(repos.patients.getAll(), isEmpty);
      await tap('entry-expense');
      expect(
        t.widget<TextField>(key('entry-expense-title')).controller!.text,
        'أدوات',
      );
      await tap('entry-expense-save');
      expect(repos.expenses.getAll().single['amount'], 22.5);
      expect(key('mobile-visit-sheet'), findsNothing);
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildAppTheme(),
            home: const Directionality(
              textDirection: TextDirection.rtl,
              child: Scaffold(body: DailyIncomeScreen()),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      final cell = key('daily-revenue-${receipt['id']}');
      expect(cell, findsOneWidget);
      expect(t.widget<Text>(cell).data, contains('معجون'));
      await t.tap(cell);
      await t.pumpAndSettle();
      expect(find.text('تعديل الإيراد'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'phone patient search remains usable above a landscape keyboard',
    (t) async {
      await boot(t, width: 740, height: 360);
      await t.tap(find.byKey(const Key('entry-patient-search')));
      await t.pumpAndSettle();
      t.view.viewInsets = const FakeViewPadding(bottom: 190);
      await t.pumpAndSettle();
      expect(find.byTooltip('بحث'), findsOneWidget);
      expect(t.takeException(), isNull);
      t.view.viewInsets = FakeViewPadding.zero;
      await t.pumpAndSettle();
      await t.tap(find.byType(CloseButton).last);
      await t.pumpAndSettle();
      expect(find.byKey(const Key('rec-save')), findsOneWidget);
    },
  );

  testWidgets(
    'phone sheet header stays fixed through keyboard open and close',
    (t) async {
      await boot(t);
      final title = find.text('زيارة جديدة');
      final top = t.getTopLeft(title).dy;
      for (final key in [
        'rec-name',
        'rec-file-code',
        'rec-phone',
        'rec-amount',
      ]) {
        final field = find.byKey(Key(key));
        final text = find.descendant(
          of: field,
          matching: find.byType(EditableText),
        );
        final offset = t.getCenter(text) - t.getCenter(field);
        expect(offset.distance, lessThanOrEqualTo(1), reason: '$key $offset');
      }
      await shot(t, 'default');
      await t.enterText(find.byKey(const Key('rec-phone')), '0912345678');
      t.view.viewInsets = const FakeViewPadding(bottom: 300);
      await t.pumpAndSettle();
      expect(t.getTopLeft(title).dy, closeTo(top, .5));
      await shot(t, 'keyboard');
      expect(
        t.getBottomRight(find.byKey(const Key('rec-save'))).dy,
        lessThanOrEqualTo(544),
      );
      expect(
        t
            .widget<TextField>(find.byKey(const Key('rec-phone')))
            .controller!
            .text,
        '0912345678',
      );
      t.view.viewInsets = const FakeViewPadding();
      await t.pumpAndSettle();
      expect(t.getTopLeft(title).dy, closeTo(top, .5));
      expect(t.takeException(), isNull);
    },
  );

  Future<void> pick(WidgetTester t, String key, String value) async {
    await t.ensureVisible(find.byKey(Key(key)));
    await t.tap(find.byKey(Key(key)));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const Key('mobile-choice-search')), value);
    await t.pumpAndSettle();
    await t.tap(find.text(value).last);
    await t.pumpAndSettle();
  }

  testWidgets('phone picker uses its entire field as a touch target', (
    t,
  ) async {
    await boot(t);
    final target = find.byKey(const Key('rec-clinic'));
    final bounds = t.getRect(target);
    expect(bounds.height, greaterThanOrEqualTo(48));
    await t.tapAt(Offset(bounds.center.dx, bounds.top + 2));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('mobile-choice-search')), findsOneWidget);
    await shot(t, 'form-clinic-picker');
  });

  testWidgets('edit sheet immediately shows the existing patient file code', (
    t,
  ) async {
    final repos = container.read(reposProvider);
    repos.patients.upsertLocal({
      'id': 'existing-patient',
      'name': 'ملف معروف',
      'phone': '0911111111',
      'clinic': 'عيادة الصفوة',
    });
    repos.patients.setFileCodeManually('existing-patient', '105AB');
    await boot(
      t,
      editEntry: {
        'id': 'entry-to-edit',
        'patient_id': 'existing-patient',
        'name': 'ملف معروف',
        'phone': '0911111111',
        'clinic': 'عيادة الصفوة',
        'service': 'حشو',
        'date': '2026-12-05',
        'amount': 150,
        'payment': 'كاش',
      },
    );
    expect(find.text('105AB'), findsOneWidget);
  });

  testWidgets(
    'equal file and date frames; save-more and save retain real behavior',
    (t) async {
      await boot(t);
      expect(
        t.getSize(find.byKey(const Key('mobile-date-frame'))).height,
        t.getSize(find.byKey(const Key('mobile-code-frame'))).height,
      );
      await t.enterText(find.byKey(const Key('rec-name')), 'مريض تجربة');
      await t.enterText(find.byKey(const Key('rec-phone')), '0912345678');
      await pick(t, 'rec-service', 'حشو');
      expect(
        t
            .widget<TextField>(find.byKey(const Key('rec-amount')))
            .controller!
            .text,
        '150',
      );
      Scrollable.of(
        t.element(find.byKey(const Key('rec-name'))),
      ).position.jumpTo(0);
      await t.pumpAndSettle();
      await shot(t, 'populated');
      await t.tap(find.byKey(const Key('rec-save-more')));
      await t.pumpAndSettle();
      expect(container.read(reposProvider).records.count(), 1);
      expect(find.byType(AddRecordScreen), findsOneWidget);
      expect(
        t.widget<TextField>(find.byKey(const Key('rec-name'))).controller!.text,
        isEmpty,
      );
      await t.enterText(find.byKey(const Key('rec-name')), 'مريض تجربة آخر');
      await pick(t, 'rec-service', 'حشو');
      await t.tap(find.byKey(const Key('rec-save')));
      await t.pumpAndSettle();
      expect(container.read(reposProvider).records.count(), 2);
      expect(find.byType(AddRecordScreen), findsNothing);
    },
  );

  testWidgets(
    'phone review treatment locks money without hiding clinical details',
    (t) async {
      await boot(t);
      await pick(t, 'rec-service', 'مراجعة');
      expect(find.byKey(const Key('rec-amount')), findsNothing);
      expect(find.byKey(const Key('rec-debt')), findsNothing);
      expect(find.byKey(const Key('rec-amount-locked')), findsOneWidget);
      expect(find.byKey(const Key('rec-report-tgl')), findsOneWidget);
      await pick(t, 'rec-service', 'حشو');
      expect(
        t
            .widget<TextField>(find.byKey(const Key('rec-amount')))
            .controller!
            .text,
        '150',
      );
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'phone landscape keeps the header and save action above keyboard',
    (t) async {
      await boot(t, width: 740, height: 390);
      final title = find.text('زيارة جديدة');
      final top = t.getTopLeft(title).dy;
      t.view.viewInsets = const FakeViewPadding(bottom: 160);
      await t.pumpAndSettle();
      expect(t.getTopLeft(title).dy, closeTo(top, .5));
      expect(
        t.getBottomRight(find.byKey(const Key('rec-save'))).dy,
        lessThanOrEqualTo(230),
      );
      expect(t.takeException(), isNull);
    },
  );

  for (final dark in [false, true]) {
    testWidgets('expanded prosthetics at 360, 1.45 text, dark=$dark', (
      t,
    ) async {
      await boot(t, width: 360, scale: 1.45, dark: dark);
      final top = t.getTopLeft(find.text('زيارة جديدة')).dy;
      await t.enterText(
        find.byKey(const Key('rec-name')),
        'عبد الرحمن محمد أحمد',
      );
      await t.tap(find.byKey(const Key('rec-phone2-add')));
      await t.pumpAndSettle();
      await pick(t, 'rec-service', 'تركيبات');
      await pick(t, 'rec-labname', 'مختبر الابتسامة');
      await pick(t, 'rec-prostype', 'زيركون');
      await t.ensureVisible(find.byKey(const Key('rec-prosunits')));
      await t.enterText(find.byKey(const Key('rec-prosunits')), '2');
      await t.pumpAndSettle();
      expect(
        t.widget<TextField>(find.byKey(const Key('rec-lab'))).controller!.text,
        '400',
      );
      await shot(t, dark ? 'prosthetics-dark-large' : 'prosthetics-large');
      await pick(t, 'rec-labname', 'مختبر النور');
      expect(
        find.descendant(
          of: find.byKey(const Key('rec-prostype')),
          matching: find.text('زيركون'),
        ),
        findsNothing,
      );
      expect(
        t
            .widget<TextField>(find.byKey(const Key('rec-prosunitprice')))
            .controller!
            .text,
        isEmpty,
      );
      await t.ensureVisible(find.byKey(const Key('rec-debt')));
      await t.tap(find.byKey(const Key('rec-debt')));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('rec-firstpay')), findsOneWidget);
      await t.ensureVisible(find.byKey(const Key('rec-analysis-toggle')));
      await t.tap(find.byKey(const Key('rec-analysis-toggle')));
      await t.pumpAndSettle();
      await pick(t, 'rec-analysis-pay', 'تحويل');
      expect(
        find.descendant(
          of: find.byKey(const Key('rec-analysis-pay')),
          matching: find.text('تحويل'),
        ),
        findsOneWidget,
      );
      await t.ensureVisible(find.byKey(const Key('rec-notes')));
      await t.enterText(
        find.byKey(const Key('rec-notes')),
        'موعد المتابعة بعد أسبوع',
      );
      t.view.viewInsets = const FakeViewPadding(bottom: 300);
      await t.pumpAndSettle();
      expect(t.getTopLeft(find.text('زيارة جديدة')).dy, closeTo(top, .5));
      final notes = t.getRect(find.byKey(const Key('rec-notes')));
      final footer = t.getRect(find.byKey(const Key('mobile-visit-footer')));
      expect(notes.bottom, lessThanOrEqualTo(footer.top + 1));
      expect(
        notes.top,
        greaterThan(
          t.getBottomRight(find.byKey(const Key('mobile-visit-header'))).dy,
        ),
      );
      expect(footer.bottom, lessThanOrEqualTo(544));
      await shot(t, dark ? 'expanded-keyboard-dark' : 'expanded-keyboard');
      expect(t.takeException(), isNull);
    });
  }
}
