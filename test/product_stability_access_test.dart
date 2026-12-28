import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/error_log.dart';
import 'package:dental_clinic_flutter/data/sync/error_push.dart';
import 'package:dental_clinic_flutter/data/sync/pull.dart';
import 'package:dental_clinic_flutter/data/sync/push.dart' show pushOnce;
import 'package:dental_clinic_flutter/data/sync/transport.dart' show PullRow;
import 'package:dental_clinic_flutter/features/staff/staff_session.dart'
    show staffCan;
import 'package:dental_clinic_flutter/data/cloud/clinic_permissions.dart';
import 'package:dental_clinic_flutter/data/cloud/membership_transport.dart';
import 'package:dental_clinic_flutter/data/sync/db_sync.dart';
import 'package:dental_clinic_flutter/features/auth/account_cleaner.dart';
import 'package:dental_clinic_flutter/features/auth/membership_lock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

Membership grant(
  String role, {
  int epoch = 1,
  int permissionEpoch = 1,
  String tenant = 'center',
  List<String> clinics = const ['A'],
  bool patients = true,
  bool finance = false,
}) => Membership(
  tenantId: tenant,
  role: role,
  clinics: clinics,
  active: true,
  leaseDays: 1,
  lastRenewedAt: null,
  epoch: epoch,
  isOwner: role == 'owner',
  permissionEpoch: permissionEpoch,
  permissions: ClinicPermissions(patientsRecords: patients, finance: finance),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ProviderContainer c;
  late FakeMembershipTransport server;
  late Directory dir;
  late DateTime now;
  MembershipController controller() => c.read(membershipProvider.notifier);
  setUp(() {
    dir = Directory.systemTemp.createTempSync('stability_access_');
    now = DateTime.utc(2026, 8, 1);
    server = FakeMembershipTransport(grant('clinic'))..clock = () => now;
    c = ProviderContainer(
      overrides: [
        dbDirProvider.overrideWithValue(dir.path),
        membershipClockProvider.overrideWithValue(() => now),
        membershipTransportProvider.overrideWithValue(server),
      ],
    );
    c.read(localDbProvider).setOwnerUid('actor');
  });
  tearDown(() {
    c.dispose();
    dir.deleteSync(recursive: true);
  });

  for (final role in ['admin', 'clinic']) {
    test('$role cannot write after device expiry or revocation', () async {
      server.current = grant(role);
      expect(await controller().retry(), isTrue);
      final repo = c.read(reposProvider).appointments;
      void write() => repo.upsertLocal({'id': 'draft', 'clinic': 'A'});
      write();
      now = now.add(const Duration(days: 2));
      expect(write, throwsA(isA<ClinicPermissionDeniedException>()));
      controller().recompute();
      expect(c.read(clinicDestinationAllowedProvider('calendar')), isFalse);
      expect(await controller().retry(), isTrue);
      write();
      controller().markRevoked();
      expect(write, throwsA(isA<ClinicPermissionDeniedException>()));
      expect(c.read(clinicDestinationAllowedProvider('calendar')), isFalse);
      expect(c.read(clinicMutationAllowedProvider), isFalse);
      expect(
        countAccountPending(c.read(localDbProvider)).total,
        greaterThan(0),
      );
    });
  }

  test(
    'an unauthorized pending booking survives reassignment, restart and retry',
    () async {
      expect(await controller().retry(), isTrue);
      final db = c.read(localDbProvider);
      final repo = c.read(reposProvider).appointments;
      repo.upsertLocal({'id': 'booking', 'clinic': 'A', 'name': 'local edit'});
      final original = getRowRaw(db, 'appointments', 'booking');
      server.current = grant('clinic', clinics: ['B'], epoch: 2);
      expect(await controller().retry(), isFalse);
      expect(c.read(membershipProvider).locked, isTrue);
      expect(getRowRaw(db, 'appointments', 'booking'), original);
      final held = c.read(syncContextProvider);
      expect(held.isOnline(), isFalse);
      expect(held.isStaleEpoch, isTrue);
      expect((await pushOnce(held)).attempted, 0);
      server.offline = true;
      c.invalidate(membershipProvider);
      expect(c.read(membershipProvider).locked, isTrue);
      expect(await controller().retry(), isFalse);
      expect(
        c.read(clinicSectionAllowedProvider(ClinicSection.patientsRecords)),
        isFalse,
      );
      server.offline = false;
      server.current = grant('clinic', epoch: 3);
      expect(await controller().retry(), isTrue);
      expect(held.isStaleEpoch, isTrue);
      expect(c.read(syncContextProvider).isStaleEpoch, isFalse);
      expect(getRowRaw(db, 'appointments', 'booking'), original);
      expect(countAccountPending(db).total, greaterThan(0));
    },
  );

  for (final pending in ['payment', 'queue', 'upload', 'deletion']) {
    test('role reduction preserves $pending until authorized recovery', () async {
      server.current = grant('admin');
      expect(await controller().retry(), isTrue);
      final db = c.read(localDbProvider);
      switch (pending) {
        case 'payment':
          c.read(reposProvider).records.upsertLocal({
            'id': 'r',
            'amount': 1.25,
            'clinic': 'A',
          });
        case 'queue':
          db.execute(
            "INSERT INTO sync_queue(action,table_name,record_id) VALUES('upsert','records','queued')",
          );
        case 'upload':
          db.execute(
            "INSERT INTO xrays(id,upload_status,_dirty) VALUES('image','pending',0)",
          );
        case 'deletion':
          db.execute(
            "INSERT INTO appointments(id,clinic,_deleted,_dirty) VALUES('t','A',1,1)",
          );
      }
      final before = countAccountPending(db).total;
      expect(before, greaterThan(0));
      server.current = grant('clinic', epoch: 2);
      expect(await controller().retry(), isFalse);
      expect(c.read(membershipProvider).locked, isTrue);
      expect(countAccountPending(db).total, before);
      expect(c.read(clinicMutationAllowedProvider), isFalse);
      server.current = grant('admin', epoch: 3);
      expect(await controller().retry(), isTrue);
      expect(countAccountPending(db).total, before);
    });
  }

  test('a membership cached for another actor cannot grant admin rights', () {
    setMetaValue(
      c.read(localDbProvider),
      kMembershipCacheKey,
      jsonEncode({...grant('admin').toJson(), 'local_actor_uid': 'unrelated'}),
    );
    expect(c.read(membershipProvider).isMember, isFalse);
    expect(c.read(clinicMutationAllowedProvider), isFalse);
  });

  test('unsupported roles cannot turn into unrestricted admins', () {
    expect(
      () => Membership.parse({...grant('admin').toJson(), 'role': 'other'}),
      throwsFormatException,
    );
  });

  test(
    'an earlier response cannot reintroduce patient rows after revocation',
    () async {
      expect(await controller().retry(), isTrue);
      final oldContext = c.read(syncContextProvider);
      controller().markRevoked();
      expect(oldContext.isStaleEpoch, isTrue);
      expect(
        mergePage(oldContext, [
          PullRow(
            entity: 'records',
            id: 'late',
            payload: const {'clinic': 'A'},
            hlc: '1700000000000:1:test',
            serverSeq: 1,
            txid: 1,
            deleted: false,
          ),
        ]),
        0,
      );
      expect(getRowRaw(c.read(localDbProvider), 'records', 'late'), isNull);
      expect(c.read(clinicsProvider), isEmpty);
      expect(c.read(writableClinicsProvider), isEmpty);
    },
  );

  test(
    'an account cannot use renewal to move local data to another center',
    () async {
      server.current = grant('admin');
      expect(await controller().retry(), isTrue);
      server.current = grant('admin', tenant: 'other');
      expect(await controller().retry(), isFalse);
      expect(c.read(membershipProvider).locked, isTrue);
      expect(
        c.read(clinicSectionAllowedProvider(ClinicSection.finance)),
        isFalse,
      );
      expect(
        c.read(clinicSectionAllowedProvider(ClinicSection.xrays)),
        isFalse,
      );
      server.current = grant('admin');
      expect(await controller().retry(), isTrue);
    },
  );

  test('a failed cache update cannot certify privileges on restart', () async {
    expect(await controller().retry(), isTrue);
    final db = c.read(localDbProvider);
    db.execute('''
      CREATE TEMP TRIGGER deny_cache BEFORE INSERT ON sync_meta
      WHEN NEW.key = 'membership.last_renewed_ms' BEGIN SELECT RAISE(IGNORE); END
    ''');
    server.current = grant('clinic', permissionEpoch: 2, finance: true);
    expect(await controller().retry(), isFalse);
    c.invalidate(membershipProvider);
    expect(c.read(membershipProvider).locked, isTrue);
    expect(c.read(membershipProvider).membership!.permissionEpoch, 1);
    db.execute('DROP TRIGGER deny_cache');
    expect(await controller().retry(), isTrue);
    expect(c.read(clinicSectionAllowedProvider(ClinicSection.finance)), isTrue);
  });

  test(
    'a staff read grant does not grant print, delete, payment or statements',
    () {
      final staff = {
        'role': 'staff',
        'perms': {'patients.view': true},
      };
      expect(staffCan(staff, 'patients.view'), isTrue);
      for (final permission in [
        'print',
        'records.delete',
        'records.edit',
        'debts.pay',
        'statement.view',
        'profits.view',
      ]) {
        expect(staffCan(staff, permission), isFalse, reason: permission);
        expect(staffCan({'role': 'admin'}, permission), isTrue);
      }
    },
  );

  test(
    'local diagnostics and old uploads do not include clinical fields or tokens',
    () {
      const unsafe =
          'patient_name=Jane Sample, diagnosis=abscess, amount=1.25, bearer privateToken';
      const stack =
          '#0 save (package:dental_clinic_flutter/visit.dart:20:6)\n'
          'query: SELECT * WHERE name = Jane\nhttps://example.invalid/?token=privateToken';
      initErrorLog(dir.path);
      addTearDown(disposeErrorLog);
      recordError(
        StateError(unsafe),
        StackTrace.fromString(stack),
        context: unsafe,
      );
      final local = errorLogFile(dir.path)!.readAsStringSync();
      final old = ErrorEntry(
        at: now,
        type: 'StateError',
        context: unsafe,
        message: unsafe,
        stack: stack,
      );
      final upload = jsonEncode(
        uploadPayload(
          old,
          deviceId: 'device',
          version: '1',
          platform: 'android',
        ),
      );
      for (final output in [local, upload]) {
        expect(output, contains('visit.dart:20:6'));
        for (final value in [
          'patient_name',
          'Jane',
          'abscess',
          '1.25',
          'privateToken',
          'SELECT',
          'https:',
        ]) {
          expect(output, isNot(contains(value)));
        }
      }
    },
  );

  testWidgets(
    'permission change dismisses a private route even at the same membership epoch',
    (t) async {
      expect(await controller().retry(), isTrue);
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: MaterialApp(
            home: MembershipLockGate(
              child: Builder(
                builder: (context) => Scaffold(
                  body: TextButton(
                    onPressed: () => showDialog<void>(
                      context: context,
                      builder: (_) => const AlertDialog(title: Text('private')),
                    ),
                    child: const Text('open'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await t.tap(find.text('open'));
      await t.pumpAndSettle();
      expect(find.text('private'), findsOneWidget);
      server.current = grant('clinic', permissionEpoch: 2, patients: false);
      await controller().retry();
      await t.pumpAndSettle();
      expect(find.text('private'), findsNothing);
      await t.pumpWidget(const SizedBox());
    },
  );
}
