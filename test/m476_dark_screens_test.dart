/// م476 — فحصُ الشاشات الرئيسية بالوضع الداكن (قياسٌ على الرسم الفعلي).
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/theme/app_theme.dart';
import 'package:dental_clinic_flutter/features/login/login_screen.dart';
import 'package:dental_clinic_flutter/features/staff/staff_login_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'm476_dark_surface_harness.dart';

Widget _host(Widget home, {String dbDir = ''}) => ProviderScope(
      overrides: [dbDirProvider.overrideWithValue(dbDir)],
      child: MaterialApp(
        theme: buildAppTheme(dark: true),
        themeAnimationDuration: Duration.zero,
        builder: (context, child) => Directionality(
          textDirection: TextDirection.rtl,
          child: child!,
        ),
        home: home,
      ),
    );

void main() {
  setUp(() => BrandColors.darkMode = true);
  tearDown(() => BrandColors.darkMode = false);

  testWidgets('شاشة الدخول بالوضع الداكن', (tester) async {
    await tester.pumpWidget(_host(const LoginScreen()));
    await tester.pump(const Duration(milliseconds: 300));
    final root = find.byType(LoginScreen);
    final light = lightSurfaces(tester, root);
    final low = lowContrastText(tester, root);
    // ignore: avoid_print
    print('LOGIN_LIGHT=${light.length} ${light.join(' | ')}');
    // ignore: avoid_print
    print('LOGIN_LOW=${low.length} ${low.join(' | ')}');
  });

  testWidgets('شاشة دخول الموظفين بالوضع الداكن', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('m476_staff_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    await tester.pumpWidget(_host(const StaffLoginScreen(), dbDir: tmp.path));
    await tester.pump(const Duration(milliseconds: 300));
    final root = find.byType(StaffLoginScreen);
    final light = lightSurfaces(tester, root);
    final low = lowContrastText(tester, root);
    // ignore: avoid_print
    print('STAFF_LIGHT=${light.length} ${light.join(' | ')}');
    // ignore: avoid_print
    print('STAFF_LOW=${low.length} ${low.join(' | ')}');
  });
}
