/// م471 — حراسة هوية زري الرجوع والخروج في معالج الإعداد على الهاتف.
library;

import 'dart:io';
import 'dart:typed_data' show ByteData;

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/theme/app_theme.dart'
    show buildAppTheme;
import 'package:dental_clinic_flutter/features/auth/post_login_gate.dart'
    show PostLoginGate;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'staff_test_session.dart' show staffAdminSession;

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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(_loadAppFonts);
  late Directory tmp;
  late ProviderContainer container;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('m471_gate_');
    container = ProviderContainer(
      overrides: [
        staffAdminSession(),
        dbDirProvider.overrideWithValue(tmp.path),
      ],
    );
  });

  tearDown(() {
    container.dispose();
    tmp.deleteSync(recursive: true);
  });

  testWidgets('زر الرجوع دائري بحجم لمس مناسب والخروج تحته خط ذهبي', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final auth = container.read(authServiceProvider);
    await auth.register('m471-gate@clinic.ly', 'secret12');
    await auth.login('m471-gate@clinic.ly', 'secret12', remember: true);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(theme: buildAppTheme(), home: const PostLoginGate()),
      ),
    );
    await tester.pumpAndSettle(const Duration(milliseconds: 400));

    final backFinder = find.byKey(const Key('gate-setup-back'));
    final logoutFinder = find.byKey(const Key('gate-logout'));
    final underlineFinder = find.byKey(const Key('gate-logout-underline'));
    expect(backFinder, findsOneWidget);
    expect(logoutFinder, findsOneWidget);
    expect(underlineFinder, findsOneWidget);

    final back = tester.widget<IconButton>(backFinder);
    expect(back.style?.fixedSize?.resolve({}), const Size.square(46));
    expect(back.style?.shape?.resolve({}), isA<CircleBorder>());
    expect(tester.getSize(underlineFinder).width, 54);

    if (_goldens) {
      await expectLater(
        find.byType(Scaffold),
        matchesGoldenFile('goldens/m471_gate_setup.png'),
      );
    }
  });
}
