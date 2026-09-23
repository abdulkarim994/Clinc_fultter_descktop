/// م455/ج — شاشة الدور فقط تطلب أيقونات شريط نظام داكنة.
/// الخلفية والهيدر وباقي التبويبات لا تتغير من نمط 2383.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/core/theme/phone_glass_theme.dart';
import 'package:dental_clinic_flutter/main.dart'
    show kDentalSystemUiStyle, statusBarStyleForQueueBooking;
import 'package:dental_clinic_flutter/features/queue/queue_routes.dart'
    show QueueBoardRouteObserver, kQueueBoardRouteName;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('خارج الحجز بالدور يبقى نمط 2383 بحذافيره', () {
    for (final base in [kDentalSystemUiStyle, GlassColors.systemUiStyle]) {
      final result = statusBarStyleForQueueBooking(base, isQueueBooking: false);
      expect(identical(result, base), isTrue,
          reason: 'تغيير تبويب آخر غير الدور ممنوع');
      expect(result.statusBarColor, Colors.transparent);
      expect(result.statusBarIconBrightness, Brightness.light);
      expect(result.statusBarBrightness, Brightness.dark);
    }
  });

  test('شاشة الدور: داكنة الأيقونات فقط والخلفية كما في 2383', () {
    for (final base in [kDentalSystemUiStyle, GlassColors.systemUiStyle]) {
      final result = statusBarStyleForQueueBooking(base, isQueueBooking: true);
      expect(result.statusBarIconBrightness, Brightness.dark);
      expect(result.statusBarBrightness, Brightness.light);
      expect(result.statusBarColor, base.statusBarColor,
          reason: 'شريط الدور يبقى شفافاً فوق خلفيته الفاتحة الحالية');
      expect(result.systemNavigationBarColor, base.systemNavigationBarColor);
      expect(result.systemNavigationBarIconBrightness,
          base.systemNavigationBarIconBrightness);
    }
  });

  testWidgets('الـRoute العليا وحدها هي لوحة الدور، ثم يعاد نمط بقية الصفحات',
      (tester) async {
    final observer = QueueBoardRouteObserver();
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
      navigatorKey: navigator,
      navigatorObservers: [observer],
      home: const Scaffold(body: Text('الرئيسية')),
    ));
    await tester.pump();
    expect(observer.queueBoardVisible.value, isFalse);

    navigator.currentState!.push(MaterialPageRoute<void>(
      settings: const RouteSettings(name: kQueueBoardRouteName),
      builder: (_) => const Scaffold(body: Text('لوحة الدور')),
    ));
    await tester.pumpAndSettle();
    expect(observer.queueBoardVisible.value, isTrue);

    navigator.currentState!.push(MaterialPageRoute<void>(
      builder: (_) => const Scaffold(body: Text('صفحة أخرى')),
    ));
    await tester.pumpAndSettle();
    expect(observer.queueBoardVisible.value, isFalse,
        reason: 'صفحة فوق الدور يجب أن تعود إلى نمط الشريط العادي');

    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(observer.queueBoardVisible.value, isTrue);
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(observer.queueBoardVisible.value, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    observer.dispose();
  });

  test('اسما الدخول للدور متطابقان، ونمط الشريط في الجذر لا AppShell', () {
    final main = File('lib/main.dart').readAsStringSync();
    final shell = File('lib/features/shell/app_shell.dart').readAsStringSync();
    final queue = File('lib/features/queue/queue_screen.dart').readAsStringSync();
    final profile = File('lib/features/patients/patient_profile_screen.dart')
        .readAsStringSync();
    expect(main.contains('_queueRouteObserver.queueBoardVisible.value'), isTrue);
    expect(main.contains('navigatorObservers: [_queueRouteObserver]'), isTrue);
    expect(main.contains('isQueueBooking: queueBookingVisible'), isTrue);
    expect(queue.contains('settings: const RouteSettings(name: kQueueBoardRouteName)'),
        isTrue);
    expect(profile.contains('settings: const RouteSettings(name: kQueueBoardRouteName)'),
        isTrue);
    expect(shell.contains('statusBarColor: GlassColors.of(context).brand900'),
        isFalse, reason: 'تكرار تعديل 2384 في AppShell يغيّر المكان الخطأ');
  });
}
