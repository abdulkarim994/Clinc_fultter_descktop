/// م455/ج — نفس شاشة الحجز بالدور المرفقة: Root MaterialApp يتحول إلى
/// أيقونات نظام زيتية داكنة عند دفع QueueBoardScreen، ثم يعود بعد الرجوع.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/features/queue/queue_screen.dart'
    show QueueBoardScreen;
import 'package:dental_clinic_flutter/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemUiOverlayStyle;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'staff_test_session.dart' show staffAdminSession;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('الجذر يغيّر لون الأيقونات للوحة الدور لا لقائمة العيادات',
      (tester) async {
    final dir = Directory.systemTemp.createTempSync('m455c-queue-ui-');
    addTearDown(() => dir.deleteSync(recursive: true));
    tester.view.physicalSize = const Size(420, 950);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final overrides = [
      staffAdminSession(),
      dbDirProvider.overrideWithValue(dir.path),
    ];
    final seed = ProviderContainer(overrides: overrides);
    final auth = seed.read(authServiceProvider);
    await auth.register('doc@clinic.ly', 'secret12');
    await auth.login('doc@clinic.ly', 'secret12', remember: true);
    seed.read(reposProvider).settings.set('app.config', {
      'centerName': 'مركز',
      'clinics': ['ع1'],
      'services': ['حشو'],
      'payments': ['كاش'],
      'bookingSystem': 'queue',
    });
    seed.dispose();

    await tester.pumpWidget(ProviderScope(
      overrides: overrides,
      child: const DentalApp(),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    AnnotatedRegion<SystemUiOverlayStyle> root() =>
        tester.widget<AnnotatedRegion<SystemUiOverlayStyle>>(
          find.byKey(const Key('app-system-ui-region')),
        );
    expect(root().value.statusBarIconBrightness, Brightness.light);
    expect(root().value.statusBarColor, Colors.transparent);

    await tester.tap(find.text('الحجوزات'), warnIfMissed: false);
    await tester.pump(const Duration(milliseconds: 400));
    expect(root().value.statusBarIconBrightness, Brightness.light,
        reason: 'قائمة العيادات في التبويب ليست لوحة الحجز بالدور');

    await tester.tap(find.byKey(const Key('clinic-ع1')), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(find.byType(QueueBoardScreen), findsOneWidget);
    expect(root().value.statusBarIconBrightness, Brightness.dark,
        reason: 'داخل لوحة الدور فقط تظهر أيقونات زيتية داكنة');
    expect(root().value.statusBarColor, Colors.transparent,
        reason: 'الخلفية الحالية لا تتغير');

    Navigator.of(tester.element(find.byType(QueueBoardScreen))).pop();
    await tester.pumpAndSettle();
    expect(root().value.statusBarIconBrightness, Brightness.light,
        reason: 'الرجوع يعيد شريط بقية الشاشات كما في 2383');
  });
}
