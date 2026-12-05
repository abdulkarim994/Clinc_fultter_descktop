import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart'
    show LicenseTransport, NotificationsTransport;
import 'package:dental_clinic_flutter/data/sync/fake_server.dart'
    show FakeSyncServer;
import 'package:dental_clinic_flutter/features/auth/license_service.dart'
    show LicenseService;
import 'package:dental_clinic_flutter/features/auth/onboarding_service.dart'
    show markSetupComplete;
import 'package:dental_clinic_flutter/features/shell/app_shell.dart'
    show AppShellScreen;
import 'package:dental_clinic_flutter/main.dart';
import 'package:dental_clinic_flutter/features/auth/idle_lock.dart'
    show storeLockVerifier;
import 'package:dental_clinic_flutter/features/auth/lock_prefs.dart'
    show setLockOnStart;
import 'package:flutter/material.dart' show Key, AppLifecycleState, SizedBox;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'staff_test_session.dart' show staffAdminSession;

class _DelayedLicenseTransport implements LicenseTransport {
  final result = Completer<Map<String, Object?>>();
  int calls = 0;

  @override
  Future<Map<String, Object?>> verifyLicense(Map<String, Object?> device) {
    calls++;
    return result.future;
  }

  @override
  Future<Map<String, Object?>> activateCode(
          String code, Map<String, Object?> device) async =>
      {'enforce': false, 'status': 'active'};

  @override
  Future<Map<String, Object?>> getMySubscription() async =>
      {'enforce': false, 'status': 'active'};

  @override
  Future<List<Map<String, Object?>>> listPublicPlans() async => const [];

  @override
  Future<Map<String, Object?>> setActiveClinics(List<String> clinics) async =>
      {'active_clinics': clinics};

  @override
  Future<bool> releaseDevice(String deviceId) async => true;
}

class _DelayedVersionTransport extends FakeSyncServer
    implements NotificationsTransport {
  final result = Completer<Map<String, Object?>>();
  @override
  Future<Map<String, Object?>> getAppUpdate() => result.future;
  @override
  Future<List<Map<String, Object?>>> getMyNotifications() async => [];
  @override
  Future<void> markNotificationRead(String id) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('post_login_fast_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  testWidgets('جلسة إعدادها مكتمل تفتح الصدفة قبل رجوع فحص الترخيص الشبكي',
      (tester) async {
    final seed = ProviderContainer(overrides: [
      staffAdminSession(),
      dbDirProvider.overrideWithValue(tmp.path),
    ]);
    final auth = seed.read(authServiceProvider);
    await auth.register('doc@clinic.ly', 'secret12');
    await auth.login('doc@clinic.ly', 'secret12', remember: true);
    final db = seed.read(localDbProvider);
    seed.read(reposProvider).settings.set('app.config', {
      'centerName': 'مركز محفوظ',
      'clinics': ['ع1'],
      'services': ['كشف'],
      'bookingSystem': 'queue',
    });
    markSetupComplete(db, 'doc@clinic.ly');
    storeLockVerifier(db, 'secret12');
    setLockOnStart(db, true);
    db.execute(
      'INSERT OR REPLACE INTO metadata(key, value, updated_at) '
      "VALUES (?, ?, datetime('now'))",
      [
        'license.cache',
        jsonEncode({
          'enforce': true,
          'status': 'active',
          'plan_code': 'local-cache',
          'grace_days': 1,
        }),
      ],
    );
    db.execute(
      'INSERT OR REPLACE INTO metadata(key, value, updated_at) '
      "VALUES (?, ?, datetime('now'))",
      ['license.cache_at', '${DateTime.now().millisecondsSinceEpoch}'],
    );
    seed.dispose();

    final delayed = _DelayedLicenseTransport();
    final version = _DelayedVersionTransport();
    addTearDown(() async {
      if (!version.result.isCompleted) version.result.complete({});
      if (!delayed.result.isCompleted) {
        delayed.result.complete({'enforce': true, 'status': 'active'});
      }
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpWidget(const SizedBox());
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          staffAdminSession(),
          dbDirProvider.overrideWithValue(tmp.path),
          transportProvider.overrideWithValue(version),
          licenseServiceProvider.overrideWith(
            (ref) => LicenseService(
              ref.read(localDbProvider),
              cloud: delayed,
            ),
          ),
        ],
        child: const DentalApp(),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.byType(AppShellScreen), findsOneWidget);
    expect(find.byKey(const Key('idle-lock-title')), findsOneWidget);
    expect(find.text('يرجى الانتظار قليلاً...'), findsNothing);
    expect(delayed.result.isCompleted, isFalse,
        reason: 'الصدفة لا تنتظر استجابة الترخيص الشبكية لبدء العرض');

    expect(delayed.calls, 0);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 600));
    expect(delayed.calls, 0,
        reason: 'الاستئناف لا يتجاوز قرار النسخة المعلق قبل أثر الترخيص');
    expect(find.byKey(const Key('idle-lock-title')), findsOneWidget);
    version.result.complete({});
    await tester.pump(const Duration(milliseconds: 100));
    expect(delayed.calls, greaterThan(0));

    delayed.result.complete({
      'enforce': true,
      'status': 'active',
      'plan_code': 'local-cache',
      'grace_days': 1,
      'server_time': DateTime.now().toUtc().toIso8601String(),
    });
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byType(AppShellScreen), findsOneWidget);
    await tester.enterText(find.byKey(const Key('idle-lock-field')), 'secret12');
    await tester.tap(find.byKey(const Key('idle-lock-unlock')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byKey(const Key('idle-lock-title')), findsNothing);
  });
}
