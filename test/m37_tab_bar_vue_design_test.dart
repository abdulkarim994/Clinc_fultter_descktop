/// اختبارات م37 — شريط التبويبات بتصميم Vue الحرفي (nav-wrap/.tab-b):
///   • الشريط أبيض (لا داكن) والنشط بنقطة ذهبية 4px تحته (لا خط سفلي).
///   • أيقونات مخططة مخصصة (TabIcon) لا أيقونات Material ممتلئة.
///   • تبديل التبويب ينقل النقطة الذهبية.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/features/shell/tab_icons.dart';
import 'package:dental_clinic_flutter/main.dart';
import 'package:flutter/material.dart' hide Row;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'staff_test_session.dart' show staffAdminSession;

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('m37_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  Future<void> boot(WidgetTester tester) async {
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
      'centerName': 'مركز الاختبار',
      'clinics': ['ع1'],
      'services': ['حشو'],
      'payments': ['كاش'],
    });
    c.dispose();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          staffAdminSession(),
          dbDirProvider.overrideWithValue(tmp.path),
        ],
        child: const DentalApp(),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
  }

  testWidgets('الأيقونات المخططة ومؤشر الشريط الكلاسيكي المتحرك', (
    tester,
  ) async {
    await boot(tester);

    // خمس أيقونات مخططة مخصصة داخل شريط الهاتف الكلاسيكي.
    expect(find.byType(TabIcon), findsNWidgets(5));
    expect(find.byKey(const Key('classic-spring-nav')), findsOneWidget);
    expect(find.byKey(const Key('classic-spring-active-pill')), findsOneWidget);
    expect(find.byKey(const Key('classic-spring-tab-home')), findsOneWidget);
    expect(find.byKey(const Key('classic-spring-tab-clinics')), findsOneWidget);

    final panel = tester.widget<Container>(
      find.byKey(const Key('classic-spring-glass-panel')),
    );
    final decoration = panel.decoration! as BoxDecoration;
    expect(decoration.color!.a, closeTo(.18, .001));

    final before = tester.widget<AnimatedPositionedDirectional>(
      find.byKey(const Key('classic-spring-active-pill')),
    );
    expect(before.start, 0);

    await tester.tap(find.byKey(const Key('classic-spring-tab-clinics')));
    await tester.pump(const Duration(milliseconds: 500));
    final after = tester.widget<AnimatedPositionedDirectional>(
      find.byKey(const Key('classic-spring-active-pill')),
    );
    expect(after.start, greaterThan(before.start!));

    final activeLabel = tester.widget<Text>(find.text('السجلات'));
    expect(activeLabel.style?.fontWeight, FontWeight.w800);
    expect(activeLabel.style?.color, const Color(0xFF1B5E47));
  });
}
