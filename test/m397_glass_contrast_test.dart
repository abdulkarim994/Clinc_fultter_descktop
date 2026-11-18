/// Real explorer/subscription widgets: resolved foregrounds over painted fills.
/// No screenshot approval or source-string substitute for runtime contrast.
library;

import 'dart:io';
import 'dart:math' as math;

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/theme/app_theme.dart';
import 'package:dental_clinic_flutter/core/theme/phone_glass_theme.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:dental_clinic_flutter/features/desktop/desktop_gate.dart';
import 'package:dental_clinic_flutter/features/settings/subscription_section.dart';
import 'package:dental_clinic_flutter/features/xrays/xray_explorer_screen.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'staff_test_session.dart';

const _imageKey = 'xray/fictional/1000_image.jpg';
const _image2Key = 'xray/fictional/2000_image.jpg';

class _PlansTransport implements SyncTransport, LicenseTransport {
  String status = 'active';
  @override
  Future<Map<String, Object?>> verifyLicense(
    Map<String, Object?> device,
  ) async => {
    'status': status,
    'plan_code': 'basic',
    'enforce': false,
    'features': {'storage_mb': 200, 'max_clinics': 2, 'max_devices': 3},
  };
  @override
  Future<Map<String, Object?>> getMySubscription() async => {
    'status': status,
    'plan_name': 'خطة تجريبية',
    'code_prefix': 'TEST',
  };
  @override
  Future<List<Map<String, Object?>>> listPublicPlans() async => [
    {
      'code': 'basic',
      'name': 'أساسية',
      'features': {'storage_mb': 200},
    },
    {
      'code': 'plus',
      'name': 'موسعة',
      'features': {'storage_mb': 400},
    },
  ];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Read actual render text color, including the inherited Material text style.
Color _foreground(WidgetTester tester, Finder text) {
  final rich = find.descendant(of: text, matching: find.byType(RichText));
  final paragraph = tester.renderObject<RenderParagraph>(rich.first);
  return paragraph.text.style!.color!;
}

/// Nearest painted ancestors, alpha-composited inner-to-outer. Ignores Container
/// itself (its DecoratedBox/ColoredBox already paints it), avoiding double tint.
Color _background(Element element) {
  final layers = <Color>[];
  element.visitAncestorElements((ancestor) {
    final w = ancestor.widget;
    Color? color;
    if (w is DecoratedBox && w.decoration is BoxDecoration) {
      color = (w.decoration as BoxDecoration).color;
    } else if (w is ColoredBox) {
      color = w.color;
    } else if (w is Material && w.type != MaterialType.transparency) {
      color = w.color ?? Theme.of(ancestor).canvasColor;
    }
    if (color != null) layers.add(color);
    return color?.a != 1;
  });
  expect(layers, isNotEmpty, reason: 'A real painted background must exist');
  expect(layers.last.a, 1, reason: 'Resolve through to an opaque ancestor');
  return layers.reversed.fold(
    Colors.transparent,
    (background, foreground) => Color.alphaBlend(foreground, background),
  );
}

double _ratio(Color fg, Color bg) {
  final a = Color.alphaBlend(fg, bg).computeLuminance();
  final b = bg.computeLuminance();
  return (math.max(a, b) + .05) / (math.min(a, b) + .05);
}

void _contrast(WidgetTester tester, Finder text, {double minimum = 4.5}) {
  expect(text, findsOneWidget);
  final fg = _foreground(tester, text);
  final bg = _background(tester.element(text));
  expect(
    _ratio(fg, bg),
    greaterThanOrEqualTo(minimum),
    reason: '${tester.widget<Text>(text).data}: $fg on $bg',
  );
}

void _allTextContrast(WidgetTester tester, Finder root) {
  final texts = find.descendant(of: root, matching: find.byType(Text));
  expect(texts.evaluate(), isNotEmpty);
  for (var i = 0; i < texts.evaluate().length; i++) {
    final text = texts.at(i);
    if ((tester.widget<Text>(text).data ?? '').trim().isNotEmpty) {
      _contrast(tester, text);
    }
  }
}

Color? _fill(Container c) => c.color ?? (c.decoration as BoxDecoration?)?.color;
Container _tile(WidgetTester tester, Finder root) => tester.widget<Container>(
  find.descendant(of: root, matching: find.byType(Container)).first,
);

Widget _host(ProviderContainer container, Widget child, bool glass) {
  final classic = buildAppTheme();
  return UncontrolledProviderScope(
    container: container,
    child: MaterialApp(
      theme: glass ? GlassColors.theme(classic) : classic,
      themeAnimationDuration: Duration.zero,
      builder: (context, child) => ColoredBox(
        color: GlassColors.of(context).surface,
        child: Directionality(textDirection: TextDirection.rtl, child: child!),
      ),
      home: child,
    ),
  );
}

Future<void> _frames(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  expect(tester.takeException(), isNull);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;
  late ProviderContainer container;
  late _PlansTransport transport;

  setUp(() {
    debugForceDesktopUi = false;
    BrandColors.darkMode = false;
    tmp = Directory.systemTemp.createTempSync('m397-contrast-');
    transport = _PlansTransport();
    container = ProviderContainer(
      overrides: [
        dbDirProvider.overrideWithValue(tmp.path),
        staffAdminSession(),
        transportProvider.overrideWithValue(transport),
      ],
    );
    container.read(reposProvider).settings.set('app.config', {
      'clinics': ['عيادة تجريبية'],
      'autoSync': false,
    });
  });
  tearDown(() {
    container.dispose();
    tmp.deleteSync(recursive: true);
    debugDefaultTargetPlatformOverride = null;
    debugForceDesktopUi = null;
  });

  void seedImages() {
    final repos = container.read(reposProvider);
    final bytes = Uint8List.fromList(
      img.encodePng(
        img.Image(width: 8, height: 8)..clear(img.ColorRgb8(30, 100, 80)),
      ),
    );
    for (final key in [_imageKey, _image2Key]) {
      repos.xrays.addXray(
        'مريض تجريبي',
        key,
        clinic: 'عيادة تجريبية',
        phone: '0911',
        bytes: 100,
        name: key == _imageKey ? 'صورة أولى' : 'صورة ثانية',
      );
      container.read(xrayStoreProvider).writeThumbBytes(key, bytes);
    }
    repos.xrays.addXray(
      'قديم تجريبي',
      'xray/old.jpg',
      clinic: '',
      bytes: 100,
      name: 'قديمة',
    );
  }

  testWidgets(
    'explorer real grids/lists, selection and live classic/glass toggle',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.physicalSize = const Size(393, 852);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      seedImages();
      const screen = XrayExplorerScreen();
      await tester.pumpWidget(_host(container, screen, true));
      await _frames(tester);
      final colors = GlassColors.of(
        tester.element(find.byType(XrayExplorerScreen)),
      );
      for (final key in ['xe-topbar', 'xe-storage-bar']) {
        expect(
          _fill(tester.widget<Container>(find.byKey(Key(key)))),
          colors.surface,
        );
        _allTextContrast(tester, find.byKey(Key(key)));
      }
      _allTextContrast(tester, find.byKey(const Key('xe-clinic-grid')));
      // Includes the formerly white insignia well on tagged and untagged clinics.
      for (final icon in [
        Icons.local_hospital_rounded,
        Icons.help_outline_rounded,
      ]) {
        final finder = find.byIcon(icon);
        final widget = tester.widget<Icon>(finder);
        expect(
          _ratio(widget.color!, _background(tester.element(finder))),
          greaterThanOrEqualTo(3),
        );
      }
      await tester.tap(find.byKey(const Key('xe-view-toggle')));
      await _frames(tester);
      _allTextContrast(tester, find.byKey(const Key('xe-clinic-list')));
      _allTextContrast(tester, find.byKey(const Key('xe-clinic-header')));
      await tester.tap(find.text('عيادة تجريبية'));
      await _frames(tester);
      _allTextContrast(tester, find.byKey(const Key('xe-list')));
      _allTextContrast(tester, find.byKey(const Key('xe-list-header')));
      await tester.tap(find.byKey(const Key('xe-view-toggle')));
      await _frames(tester);
      _allTextContrast(tester, find.byKey(const Key('xe-grid')));
      await tester.tap(find.text('مريض تجريبي'));
      await _frames(tester);
      _allTextContrast(tester, find.byKey(const Key('xe-items-grid')));
      final item = find.byKey(const Key('xe-item-$_imageKey'));
      expect(_fill(_tile(tester, item)), colors.surface);
      final thumbnail = tester.widget<Image>(
        find.byKey(const Key('xe-thumb-$_imageKey')),
      );
      final rawThumb = thumbnail.image;
      final originalBytes = ((rawThumb is ResizeImage
              ? rawThumb.imageProvider
              : rawThumb) as MemoryImage)
          .bytes;
      await tester.longPress(item);
      await _frames(tester);
      _allTextContrast(tester, find.byKey(const Key('xe-items-grid')));
      _allTextContrast(tester, find.byKey(const Key('xe-selection-bar')));
      await tester.tap(find.byKey(const Key('xe-view-toggle')));
      await _frames(tester);
      _allTextContrast(tester, find.byKey(const Key('xe-items-list')));
      _allTextContrast(tester, find.byKey(const Key('xe-items-header')));
      expect(
        tester.widgetList<Checkbox>(find.byType(Checkbox)).map((c) => c.value),
        containsAll([true, false]),
      );
      await tester.tap(find.byKey(const Key('xe-selection-clear')));
      await _frames(tester);
      _allTextContrast(tester, find.byKey(const Key('xe-items-list')));
      expect(_fill(_tile(tester, item)), colors.surface);

      // Same Navigator/state: every formerly-white surface has exact classic fallback.
      for (final glass in [false, true]) {
        await tester.pumpWidget(_host(container, screen, glass));
        await _frames(tester);
        final expected = glass ? colors.surface : Colors.white;
        expect(_fill(_tile(tester, item)), expected);
        for (final key in ['xe-topbar', 'xe-storage-bar']) {
          expect(
            _fill(tester.widget<Container>(find.byKey(Key(key)))),
            expected,
          );
        }
        _allTextContrast(tester, find.byKey(const Key('xe-items-list')));
        final curThumb = tester
            .widget<Image>(
              find.byKey(const Key('xe-thumb-$_imageKey')),
            )
            .image;
        expect(
          ((curThumb is ResizeImage ? curThumb.imageProvider : curThumb)
                  as MemoryImage)
              .bytes,
          orderedEquals(originalBytes),
        );
        await tester.tap(find.byKey(const Key('xe-view-toggle')));
        await _frames(tester);
        expect(_fill(_tile(tester, item)), expected);
        _allTextContrast(tester, find.byKey(const Key('xe-items-grid')));
        await tester.tap(find.byKey(const Key('xe-view-toggle')));
        await _frames(tester);
      }
      await tester.pumpWidget(const SizedBox.shrink());
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'narrow Windows rejects glass and preserves literal white surfaces',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      debugForceDesktopUi = null;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.physicalSize = const Size(393, 852);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      seedImages();
      await tester.pumpWidget(
        _host(container, const XrayExplorerScreen(), true),
      );
      await _frames(tester);
      expect(
        GlassColors.active(tester.element(find.byType(XrayExplorerScreen))),
        isFalse,
      );
      for (final key in ['xe-topbar', 'xe-storage-bar']) {
        expect(
          _fill(tester.widget<Container>(find.byKey(Key(key)))),
          Colors.white,
        );
      }
      await tester.tap(find.byKey(const Key('xe-view-toggle')));
      await _frames(tester);
      final clinic = find
          .ancestor(
            of: find.text('عيادة تجريبية'),
            matching: find.byType(InkWell),
          )
          .first;
      expect(_fill(_tile(tester, clinic)), Colors.white);
      await tester.tap(clinic);
      await _frames(tester);
      for (var i = 0; i < 2; i++) {
        final patient = find
            .ancestor(
              of: find.text('مريض تجريبي'),
              matching: find.byType(InkWell),
            )
            .first;
        expect(_fill(_tile(tester, patient)), Colors.white);
        _contrast(tester, find.text('مريض تجريبي'));
        await tester.tap(find.byKey(const Key('xe-view-toggle')));
        await _frames(tester);
      }
      await tester.tap(find.text('مريض تجريبي'));
      await _frames(tester);
      for (var i = 0; i < 2; i++) {
        expect(
          _fill(_tile(tester, find.byKey(const Key('xe-item-$_imageKey')))),
          Colors.white,
        );
        await tester.tap(find.byKey(const Key('xe-view-toggle')));
        await _frames(tester);
      }
      await tester.pumpWidget(
        _host(
          container,
          Scaffold(
            body: SingleChildScrollView(child: const SubscriptionSection()),
          ),
          true,
        ),
      );
      await _frames(tester);
      final card = find
          .ancestor(
            of: find.text('الخطة الحالية'),
            matching: find.byType(Container),
          )
          .first;
      expect(_fill(tester.widget<Container>(card)), Colors.white);
      _contrast(tester, find.text('الخطة الحالية'));
      await tester.pumpWidget(const SizedBox.shrink());
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets('explorer storage warning states keep readable remaining text', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    for (final used in [0, 8500, 9500, 10000]) {
      final db = container.read(localDbProvider);
      for (final entry in {
        'xray.storage.quota_bytes': 10000,
        'xray.storage.others_used': used,
        'xray.storage.others_known': 1,
      }.entries) {
        db.execute('INSERT OR REPLACE INTO metadata(key,value) VALUES (?,?)', [
          entry.key,
          '${entry.value}',
        ]);
      }
      await tester.pumpWidget(
        _host(container, XrayExplorerScreen(key: ValueKey(used)), true),
      );
      await _frames(tester);
      _allTextContrast(tester, find.byKey(const Key('xe-storage-bar')));
      expect(
        tester
            .widget<LinearProgressIndicator>(
              find.byType(LinearProgressIndicator),
            )
            .value,
        used / 10000,
      );
    }
    await tester.pumpWidget(const SizedBox.shrink());
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets(
    'subscription real cards, plans, statuses, dialog and live theme toggle',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.physicalSize = const Size(393, 852);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      for (final status in ['active', 'trial', 'expired', 'frozen']) {
        transport.status = status;
        final used = {
          'active': 0,
          'trial': 8500,
          'expired': 10000,
          'frozen': 9500,
        }[status]!;
        for (final entry in {
          'xray.storage.quota_bytes': 10000,
          'xray.storage.others_used': used,
          'xray.storage.others_known': 1,
        }.entries) {
          container.read(localDbProvider).execute(
            'INSERT OR REPLACE INTO metadata(key,value) VALUES (?,?)',
            [entry.key, '${entry.value}'],
          );
        }
        for (final glass in [true, false, true]) {
          final screen = Scaffold(
            body: SingleChildScrollView(
              child: SubscriptionSection(key: ValueKey(status)),
            ),
          );
          await tester.pumpWidget(_host(container, screen, glass));
          await _frames(tester);
          expect(find.byKey(const Key('subscription-body')), findsOneWidget);
          final context = tester.element(find.byType(SubscriptionSection));
          final expected = glass
              ? GlassColors.of(context).surface
              : Colors.white;
          for (final title in [
            'الخطة الحالية',
            'التخزين',
            'تفاصيل الترخيص',
            'مقارنة الباقات',
          ]) {
            final card = find
                .ancestor(
                  of: find.text(title),
                  matching: find.byType(Container),
                )
                .first;
            expect(_fill(tester.widget<Container>(card)), expected);
            // Classic legacy metadata/chip contrast is not changed by this repair.
            if (glass) _allTextContrast(tester, card);
            _contrast(tester, find.text(title));
          }
          if (glass) {
            _allTextContrast(
              tester,
              find.byKey(const Key('subscription-body')),
            );
            await tester.ensureVisible(find.byKey(const Key('sub-upgrade')));
            await tester.tap(find.byKey(const Key('sub-upgrade')));
            await _frames(tester);
            _allTextContrast(tester, find.byType(AlertDialog));
            await tester.tap(find.text('إلغاء'));
            await _frames(tester);
          }
        }
      }
      await tester.pumpWidget(const SizedBox.shrink());
      debugDefaultTargetPlatformOverride = null;
    },
  );
}
