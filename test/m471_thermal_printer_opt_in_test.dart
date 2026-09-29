/// م471 — الطابعة الحرارية لا تتفعّل ولا تختار جهازاً من إعدادات متزامنة قديمة.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/theme/app_theme.dart'
    show buildAppTheme;
import 'package:dental_clinic_flutter/features/printing/ble_transport.dart'
    show BleThermalTransport;
import 'package:dental_clinic_flutter/features/printing/printer_picker.dart'
    show thermalTransportFactory;
import 'package:dental_clinic_flutter/features/printing/thermal_printer_preferences.dart';
import 'package:dental_clinic_flutter/features/printing/thermal_protocol.dart'
    show PrinterFamily;
import 'package:dental_clinic_flutter/features/printing/thermal_transport.dart';
import 'package:dental_clinic_flutter/features/settings/settings_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

final _goldens = Platform.environment.containsKey('GOLDENS');

Future<void> _loadAppFonts() async {
  Future<void> load(String family, List<String> files) async {
    final loader = FontLoader(family);
    for (final fileName in files) {
      final bytes = File('assets/fonts/$fileName').readAsBytesSync();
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
  final root = Platform.environment['FLUTTER_ROOT'];
  if (root == null) return;
  final icons = File(
    '$root/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
  );
  if (!icons.existsSync()) return;
  final loader = FontLoader('MaterialIcons');
  loader.addFont(Future.value(ByteData.view(icons.readAsBytesSync().buffer)));
  await loader.load();
}

class _FakeTransport implements ThermalTransport {
  _FakeTransport(this.devices);
  final List<ThermalDevice> devices;

  @override
  bool get isSupported => true;

  @override
  Future<List<ThermalDevice>> scan({
    Duration timeout = const Duration(seconds: 5),
  }) async => devices;

  @override
  Future<List<ThermalDevice>> bondedDevices() async => devices;

  @override
  Future<ThermalLink> connect(
    String deviceId, {
    Duration timeout = const Duration(seconds: 12),
  }) async => _FakeLink();
}

class _FakeLink implements ThermalLink {
  @override
  Future<void> write(Uint8List chunk) async {}

  @override
  Future<void> close() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(_loadAppFonts);
  late Directory tmp;
  late ProviderContainer container;
  late _FakeTransport transport;
  var permissionRequests = 0;
  var permissionGranted = true;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('m471_printer_');
    permissionRequests = 0;
    permissionGranted = true;
    transport = _FakeTransport(const [
      ThermalDevice(id: 'paired-zj', name: 'ZJ-58'),
    ]);
    thermalTransportFactory = () => transport;
    container = ProviderContainer(
      overrides: [
        dbDirProvider.overrideWithValue(tmp.path),
        thermalPrinterPermissionRequestProvider.overrideWithValue(() async {
          permissionRequests++;
          return permissionGranted;
        }),
      ],
    );
    // Simulate an old synchronized config that used to auto-select this PC name.
    container.read(reposProvider).settings.set('app.config', {
      'centerName': 'مركز الاختبار',
      'doctorPct': 50,
      'clinicRates': {
        'clinics': {
          'ع1': {
            'treatments': {'حشو': 40},
            'prosthetics': 30,
          },
        },
      },
      'clinics': ['ع1'],
      'services': ['حشو', 'تركيبات'],
      'payments': ['كاش'],
      'labs': ['مخبر النور'],
      'thermalPrinterEnabled': true,
      'thermalPrinter': {'id': 'old-device', 'name': 'DESKTOP-UCMH4J3'},
    });
  });

  tearDown(() {
    container.dispose();
    tmp.deleteSync(recursive: true);
    thermalTransportFactory = () => const BleThermalTransport();
  });

  Future<void> openPrinterSection(WidgetTester tester) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildAppTheme(),
          home: const SettingsScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final row = find.byKey(const Key('group-printer'));
    await tester.scrollUntilVisible(
      row,
      250,
      scrollable: find
          .descendant(
            of: find.byKey(const ValueKey('settings-hub')),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pumpAndSettle();
    await tester.tap(row);
    await tester.pumpAndSettle();
  }

  testWidgets('old synchronized printer stays off and is not auto-selected', (
    tester,
  ) async {
    await openPrinterSection(tester);
    final toggle = tester.widget<SwitchListTile>(
      find.byKey(const Key('printer-enabled')),
    );
    expect(toggle.value, isFalse);
    expect(find.byKey(const Key('printer-pick')), findsNothing);
    expect(permissionRequests, 0);
    expect(
      readThermalPrinterPreferences(container.read(localDbProvider)).enabled,
      isFalse,
    );
    if (_goldens) {
      await expectLater(
        find.byType(Scaffold),
        matchesGoldenFile('goldens/m471_printer_off.png'),
      );
    }
  });

  testWidgets('explicit opt-in requests access then lists paired devices', (
    tester,
  ) async {
    await openPrinterSection(tester);
    await tester.tap(find.byKey(const Key('printer-enabled')));
    await tester.pumpAndSettle();

    expect(permissionRequests, 1);
    expect(find.byKey(const Key('bonded-paired-zj')), findsOneWidget);
    expect(
      tester
          .widget<SwitchListTile>(find.byKey(const Key('printer-enabled')))
          .value,
      isFalse,
      reason: 'لا يتفعّل الخيار قبل اختيار الطابعة صراحةً',
    );

    await tester.tap(find.byKey(const Key('bonded-paired-zj')));
    await tester.pumpAndSettle();
    final prefs = readThermalPrinterPreferences(
      container.read(localDbProvider),
    );
    expect(prefs.enabled, isTrue);
    expect(prefs.device?['id'], 'paired-zj');
    expect(prefs.device?['name'], 'ZJ-58');
    expect(prefs.device?['family'], PrinterFamily.escPos.name);
    final synced =
        container.read(reposProvider).settings.get('app.config') as Map;
    expect(
      synced['thermalPrinterEnabled'],
      isTrue,
      reason: 'قيمة قديمة في app.config تبقى غير موثوقة ولا تُقرأ تلقائياً',
    );
    expect((synced['thermalPrinter'] as Map)['id'], 'old-device');

    await tester.tap(find.byKey(const Key('printer-enabled')));
    await tester.pumpAndSettle();
    final disabled = readThermalPrinterPreferences(
      container.read(localDbProvider),
    );
    expect(disabled.enabled, isFalse);
    expect(disabled.device, isNull);
    expect(find.byKey(const Key('printer-pick')), findsNothing);
  });

  testWidgets('denied nearby-device permission leaves printing disabled', (
    tester,
  ) async {
    permissionGranted = false;
    await openPrinterSection(tester);
    await tester.tap(find.byKey(const Key('printer-enabled')));
    await tester.pumpAndSettle();
    expect(permissionRequests, 1);
    expect(find.byKey(const Key('bonded-paired-zj')), findsNothing);
    expect(
      tester
          .widget<SwitchListTile>(find.byKey(const Key('printer-enabled')))
          .value,
      isFalse,
    );
    expect(
      readThermalPrinterPreferences(container.read(localDbProvider)).enabled,
      isFalse,
    );
  });
}
