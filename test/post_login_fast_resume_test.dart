import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart'
    show LicenseTransport;
import 'package:dental_clinic_flutter/features/auth/license_service.dart'
    show LicenseService;
import 'package:dental_clinic_flutter/features/auth/onboarding_service.dart'
    show markSetupComplete;
import 'package:dental_clinic_flutter/features/shell/app_shell.dart'
    show AppShellScreen;
import 'package:dental_clinic_flutter/main.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'staff_test_session.dart' show staffAdminSession;

class _DelayedLicenseTransport implements LicenseTransport {
  final result = Completer<Map<String, Object?>>();

  @override
  Future<Map<String, Object?>> verifyLicense(Map<String, Object?> device) =>
      result.future;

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
    db.execute(
      'INSERT OR REPLACE INTO metadata(key, value, updated_at) '
      "VALUES (?, ?, datetime('now'))",
      [
        'license.cache',
        jsonEncode({
          'enforce': false,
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
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          staffAdminSession(),
          dbDirProvider.overrideWithValue(tmp.path),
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
    expect(find.text('يرجى الانتظار قليلاً...'), findsNothing);
    expect(delayed.result.isCompleted, isFalse,
        reason: 'الصدفة لا تنتظر استجابة الترخيص الشبكية لبدء العرض');

    delayed.result.complete({
      'enforce': false,
      'status': 'active',
      'plan_code': 'local-cache',
      'grace_days': 1,
      'server_time': DateTime.now().toUtc().toIso8601String(),
    });
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byType(AppShellScreen), findsOneWidget);
  });
}
