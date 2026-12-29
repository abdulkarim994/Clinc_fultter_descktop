import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:dental_clinic_flutter/data/cloud/session_rpc_client.dart';
import 'package:dental_clinic_flutter/data/cloud/supabase_transport.dart';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/license/clinic_access.dart';
import 'package:dental_clinic_flutter/data/license/license_state.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/push.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:dental_clinic_flutter/features/auth/license_service.dart';
import 'package:dental_clinic_flutter/features/finance/month_reopen_screen.dart';
import 'package:dental_clinic_flutter/features/staff/staff_session.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, Object?> license({String status = 'active', int epoch = 1}) => {
  'enforce': true,
  'status': status,
  'session_epoch': epoch,
  'server_time': DateTime.now().toUtc().toIso8601String(),
  'grace_days': 1,
};

class _Cloud extends FakeSyncServer implements LicenseTransport {
  Map<String, Object?> payload = license();
  Completer<Map<String, Object?>>? waiting;
  int pushes = 0;
  @override
  Future<Map<String, Object?>> verifyLicense(Map<String, Object?> d) async =>
      waiting?.future ?? Future.value(payload);
  @override
  Future<List<ApplyAck>> applyChanges(List<WireOp> ops) {
    pushes++;
    return super.applyChanges(ops);
  }

  @override
  Future<Map<String, Object?>> activateCode(
    String c,
    Map<String, Object?> d,
  ) async => payload;
  @override
  Future<Map<String, Object?>> getMySubscription() async => payload;
  @override
  Future<List<Map<String, Object?>>> listPublicPlans() async => [];
  @override
  Future<Map<String, Object?>> setActiveClinics(List<String> c) async => {};
  @override
  Future<bool> releaseDevice(String id) async => false;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Cloud server;
  late ProviderContainer c;
  late LocalDb db;
  late Directory tmp;
  late LicenseService service;
  setUp(() {
    server = _Cloud();
    tmp = Directory.systemTemp.createTempSync('access_expiry_');
    c = ProviderContainer(
      overrides: [
        dbDirProvider.overrideWithValue(tmp.path),
        transportProvider.overrideWithValue(server),
      ],
    );
    db = c.read(localDbProvider)..setOwnerUid('actor-a');
    service = c.read(licenseServiceProvider);
  });
  tearDown(() {
    c.dispose();
    tmp.deleteSync(recursive: true);
  });
  Future<LicenseSnapshot> expire() async {
    server.payload = license(status: 'expired');
    final snapshot = await service.evaluate();
    c.read(currentLicenseProvider.notifier).state = snapshot;
    c.read(clinicAccessRevProvider.notifier).state++;
    return snapshot;
  }

  test(
    'A closed session blocks cached access without refreshing or clearing pending work',
    () async {
      await service.evaluate();
      final repos = c.read(reposProvider);
      repos.records.upsertLocal({'id': 'pending', 'clinic': 'A', 'value': 22});
      var refreshes = 0;
      var token = 'old';
      var closed = 0;
      var reply = '{"code":"PT401","message":"session_expired"}';
      final client = SessionRpcClient(
        MockClient((_) async => http.Response(reply, 401)),
        currentToken: () async => token,
        onClosed: () {
          closed++;
          service.markSessionClosed();
        },
      );
      final cloud = SupabaseTransport(
        baseUrl: 'https://example.test',
        anonKey: 'test',
        accessToken: () async => 'old',
        onUnauthorized: () async {
          refreshes++;
          return null;
        },
        httpClient: client,
      );
      addTearDown(cloud.close);
      token = 'new';
      await expectLater(
        cloud.verifyLicense({}),
        throwsA(isA<http.ClientException>()),
      );
      expect([closed, refreshes], [0, 0]);
      token = 'old';
      reply = '{"code":"PGRST301","message":"JWT expired"}';
      await expectLater(
        cloud.verifyLicense({}),
        throwsA(isA<TransportException>()),
      );
      expect([closed, refreshes], [0, 1]);
      expect(service.evaluateCached().result, LicenseGateResult.allowed);
      final pending = server.waiting = Completer<Map<String, Object?>>();
      final lateVerification = service.evaluate();
      reply = '{"code":"PT401","message":"session_expired"}';
      await expectLater(
        cloud.verifyLicense({}),
        throwsA(isA<http.ClientException>()),
      );
      pending.complete(license());
      expect((await lateVerification).result, LicenseGateResult.sessionRevoked);
      expect([closed, refreshes], [1, 1]);
      expect(service.evaluateCached().result, LicenseGateResult.sessionRevoked);
      expect(repos.records.getById('pending'), isNotNull);
      expect((await pushOnce(c.read(syncContextProvider))).attempted, 0);
      service.afterInteractiveLogin();
      expect((await service.evaluate()).result, LicenseGateResult.allowed);
      expect((await pushOnce(c.read(syncContextProvider))).attempted, 1);
    },
  );
  test(
    'An open financial action checks the current staff and plan at dispatch',
    () async {
      expect(c.read(canReopenMonthProvider), isTrue);
      c.read(currentStaffProvider.notifier).state = {
        'role': 'staff',
        'perms': {'finance.view': true},
      };
      expect(c.read(canReopenMonthProvider), isFalse);
      c.read(currentStaffProvider.notifier).state = {'role': 'admin'};
      expect(c.read(canReopenMonthProvider), isTrue);
      await expire();
      expect(c.read(canReopenMonthProvider), isFalse);
    },
  );
  test(
    'Expired subscription keeps reads and pauses changes until one successful renewal',
    () async {
      final repos = c.read(reposProvider);
      final ctx = c.read(syncContextProvider);
      repos.records.upsertLocal({
        'id': 'pending',
        'clinic': 'unlisted',
        'value': 22,
      });
      expect((await expire()).readOnlyEntry, isTrue);
      expect(repos.records.getById('pending'), isNotNull);
      expect((await pushOnce(ctx)).attempted, 0);
      expect(server.pushes, 0);
      expect(
        db.queryFirst(
          "SELECT _dirty FROM records WHERE id='pending'",
        )!['_dirty'],
        1,
      );
      expect(
        () => repos.records.delete('pending'),
        throwsA(isA<SubscriptionReadOnlyException>()),
      );
      expect(
        () => repos.records.delete('missing'),
        throwsA(isA<SubscriptionReadOnlyException>()),
      );
      expect(
        () => repos.records.bulkUpsert([
          {'id': 'batch'},
        ]),
        throwsA(isA<SubscriptionReadOnlyException>()),
      );
      repos.records.upsert({
        'id': 'download',
        'clinic': 'unlisted',
        'value': 42,
      });
      expect(repos.records.getById('download'), isNotNull);
      server.payload = license();
      expect((await service.activate('test')).allowed, isTrue);
      expect((await pushOnce(ctx)).pushed, 1);
      expect((await pushOnce(ctx)).attempted, 0);
      expect(server.pushes, 1);
    },
  );
  test(
    'Unknown and empty clinic labels are read-only too, with no expiry date',
    () async {
      await expire();
      expect(c.read(membershipProvider).locked, isFalse);
      expect(c.read(clinicAccessProvider).isReadonly(''), isTrue);
      expect(c.read(clinicAccessProvider).isReadonly('old'), isTrue);
      expect(c.read(clinicMutationAllowedProvider), isFalse);
      expect(c.read(licenseDaysLeftProvider), -1);
      expect(c.read(xrayAllowedProvider), isTrue);
      expect(c.read(xrayUploadAllowedProvider), isFalse);
    },
  );
  test('Expiry within the last 24 hours is never displayed as today', () async {
    server.payload = license()
      ..['expires_at'] = DateTime.now()
          .subtract(const Duration(minutes: 5))
          .toIso8601String();
    c.read(currentLicenseProvider.notifier).state = await service.evaluate();
    expect(c.read(licenseDaysLeftProvider), -1);
  });
  test(
    'Exact expiry and an old display clock cannot re-enable a write',
    () async {
      final time = DateTime.now().toUtc().add(const Duration(minutes: 10));
      server.payload = license()
        ..['expires_at'] = time.toIso8601String()
        ..['server_time'] = time.toIso8601String();
      expect((await service.evaluate()).readOnlyEntry, isTrue);
      expect(subscriptionReadOnly(db), isTrue);
    },
  );
  test('A different actor never inherits a late licence response', () async {
    server.waiting = Completer();
    final result = service.evaluate();
    db.setOwnerUid('actor-b');
    server.waiting!.complete(license(status: 'expired'));
    await result;
    expect(service.hasCachedSnapshot, isFalse);
  });
  test('An older verification cannot undo an activation', () async {
    server.waiting = Completer();
    final old = service.evaluate();
    await service.activate('test');
    server.waiting!.complete(license(status: 'expired'));
    expect((await old).allowed, isTrue);
    expect(subscriptionReadOnly(db), isFalse);
  });
  test(
    'Two independent device caches observe a revocation and retain pending work',
    () async {
      final second = LocalDb.open(':memory:')..setOwnerUid('actor-a');
      addTearDown(second.db.close);
      final b = LicenseService(second, cloud: server);
      await service.evaluate();
      await b.evaluate();
      c.read(reposProvider).records.upsertLocal({'id': 'pending'});
      server.payload = license(epoch: 2);
      expect((await b.evaluate()).result, LicenseGateResult.sessionRevoked);
      expect(
        (await service.evaluate()).result,
        LicenseGateResult.sessionRevoked,
      );
      expect(service.evaluateCached().result, LicenseGateResult.sessionRevoked);
      expect((await pushOnce(c.read(syncContextProvider))).attempted, 0);
      expect(c.read(reposProvider).records.getById('pending'), isNotNull);
    },
  );
  test('An expired plan cannot override a blocked device', () async {
    server.payload = license(status: 'expired')..['device_block'] = true;
    expect((await service.evaluate()).result, LicenseGateResult.deviceLimit);
  });
  test(
    'A verified expiry remains readable even after the subscription grace window',
    () async {
      await expire();
      db.execute("UPDATE metadata SET value=? WHERE key='license.cache_at'", [
        '${DateTime.now().subtract(const Duration(days: 10)).millisecondsSinceEpoch}',
      ]);
      expect(service.evaluateCached().readOnlyEntry, isTrue);
      for (final status in ['banned', 'frozen']) {
        server.payload = license(status: status);
        expect((await service.evaluate()).readOnlyEntry, isFalse);
      }
    },
  );
}
