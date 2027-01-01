import 'dart:io';
import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/cloud/clinic_permissions.dart';
import 'package:dental_clinic_flutter/data/cloud/membership_transport.dart';
import 'package:dental_clinic_flutter/features/auth/account_cleaner.dart';
import 'package:dental_clinic_flutter/data/sync/db_sync.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

Membership member({
  int epoch = 1,
  List<String> clinics = const ['A'],
  ClinicPermissions permissions = const ClinicPermissions(
    patientsRecords: true,
  ),
}) => Membership(
  tenantId: 'tenant',
  role: 'clinic',
  clinics: clinics,
  active: true,
  leaseDays: 7,
  lastRenewedAt: null,
  epoch: epoch,
  isOwner: false,
  permissions: permissions,
  permissionEpoch: epoch,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late ProviderContainer container;
  late FakeMembershipTransport transport;
  late Duration elapsed;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('permission_session_');
    elapsed = Duration.zero;
    transport = FakeMembershipTransport(member());
    container = ProviderContainer(
      overrides: [
        dbDirProvider.overrideWithValue(dir.path),
        membershipTransportProvider.overrideWithValue(transport),
        membershipMonotonicClockProvider.overrideWithValue(() => elapsed),
      ],
    );
  });
  tearDown(() {
    container.dispose();
    dir.deleteSync(recursive: true);
  });

  test('assigned name and finance permissions work before config bootstrap',()async{
    transport.current=member(permissions:const ClinicPermissions(finance:true,patientsRecords:true));
    await container.read(membershipProvider.notifier).renewIfDue(force:true);
    expect(container.read(centerNameProvider),'A');
    expect(container.read(appConfigProvider)['clinics'],['A']);
    expect(container.read(clinicsProvider),['A']);
    for(final id in ['profits','statement','treasury','finance','clinics','calendar']){
      expect(container.read(clinicDestinationAllowedProvider(id)),isTrue,reason:id);
    }
    expect(container.read(clinicMutationAllowedProvider),isFalse);
    elapsed=const Duration(minutes:15);
    container.read(membershipProvider.notifier).recompute();
    for(final id in ['profits','statement','treasury','finance','clinics']){
      expect(container.read(clinicDestinationAllowedProvider(id)),isFalse,reason:id);
    }
    expect(container.read(clinicDestinationAllowedProvider('calendar')),isTrue);
  });

  test(
    'membership parses permissions and permission epoch, old responses deny',
    () {
      final json = member(epoch: 8).toJson();
      expect(Membership.parse(json).permissions.patientsRecords, isTrue);
      expect(Membership.parse(json).permissionEpoch, 8);
      json.remove('permissions');
      json.remove('permission_epoch');
      expect(Membership.parse(json).permissions.patientsRecords, isFalse);
      expect(Membership.parse(json).permissionEpoch, 8);
    },
  );

  test(
    'sensitive lease expires at 15 monotonic minutes; bookings stay usable',
    () async {
      final controller = container.read(membershipProvider.notifier);
      await controller.renewIfDue(force: true);
      expect(
        container.read(
          clinicSectionAllowedProvider(ClinicSection.patientsRecords),
        ),
        isTrue,
      );
      expect(
        container.read(clinicSectionAllowedProvider(ClinicSection.finance)),
        isFalse,
      );
      elapsed = const Duration(minutes: 15);
      controller.recompute();
      expect(container.read(membershipProvider).permissionLeaseExpired, isTrue);
      expect(
        container.read(
          clinicSectionAllowedProvider(ClinicSection.patientsRecords),
        ),
        isFalse,
      );
      expect(container.read(membershipProvider).locked, isFalse);
      transport.offline = true;
      await controller.renewIfDue(force: true);
      expect(container.read(membershipProvider).permissionLeaseExpired, isTrue);
      transport.offline = false;
      await controller.retry();
      expect(
        container.read(membershipProvider).permissionLeaseExpired,
        isFalse,
      );
    },
  );

  test(
    'restart cannot restore a display lease from stored wall clock',
    () async {
      await container.read(membershipProvider.notifier).renewIfDue(force: true);
      container.invalidate(membershipProvider);
      expect(container.read(membershipProvider).permissionLeaseExpired, isTrue);
      expect(
        container.read(
          clinicSectionAllowedProvider(ClinicSection.patientsRecords),
        ),
        isFalse,
      );
      await container.read(membershipProvider.notifier).retry();
      expect(
        container.read(
          clinicSectionAllowedProvider(ClinicSection.patientsRecords),
        ),
        isTrue,
      );
    },
  );

  test(
    'epoch change clears downloaded projections and preserves authorized pending bookings',
    () async {
      final controller = container.read(membershipProvider.notifier);
      await controller.renewIfDue(force: true);
      final db = container.read(localDbProvider);
      db.execute(
        "INSERT INTO records(id, patient_name, clinic, amount, data, _dirty) VALUES('r','P','A',200,'{}',0)",
      );
      db.execute(
        "INSERT INTO appointments(id, clinic, data, _dirty) VALUES('keep','A','{}',1),('remove','B','{}',0)",
      );
      db.execute(
        "INSERT INTO sync_queue(action,table_name,record_id,status) VALUES('upsert','records','r','done'),('upsert','appointments','keep','pending'),('upsert','appointments','remove','done')",
      );
      setMetaValue(db, 'cursor', '999');
      final export = File('${dir.path}/exports/private.csv')
        ..createSync(recursive: true);
      export.writeAsStringSync('private');
      transport.current = member(
        epoch: 2,
        permissions: const ClinicPermissions(),
      );
      await controller.renewIfDue(force: true);
      expect(db.query('SELECT * FROM records'), isEmpty);
      expect(db.query('SELECT id FROM appointments').map((r) => r['id']), [
        'keep',
      ]);
      expect(
        db.query('SELECT record_id FROM sync_queue').map((r) => r['record_id']),
        ['keep'],
      );
      expect(export.existsSync(), isFalse);
      expect(
        container.read(
          clinicSectionAllowedProvider(ClinicSection.patientsRecords),
        ),
        isFalse,
      );
    },
  );

  test(
    'clinic writes deny records/settings/deletes but allow assigned bookings',
    () async {
      await container.read(membershipProvider.notifier).renewIfDue(force: true);
      final repos = container.read(reposProvider);
      expect(
        () => repos.records.upsertLocal({'id': 'r', 'clinic': 'A'}),
        throwsA(isA<ClinicPermissionDeniedException>()),
      );
      expect(
        () => repos.settings.set('staff:x', {}),
        throwsA(isA<ClinicPermissionDeniedException>()),
      );
      expect(
        () => repos.appointments.upsertLocal({'id': 'b', 'clinic': 'B'}),
        throwsA(isA<ClinicPermissionDeniedException>()),
      );
      repos.appointments.upsertLocal({'id': 'a', 'clinic': 'A'});
      expect(
        () => repos.appointments.delete('a'),
        throwsA(isA<ClinicPermissionDeniedException>()),
      );
      expect(repos.appointments.getById('a'), isNotNull);
    },
  );

  test('owner cleanup is a no-op, owner lease never blocks', () async {
    final owner = Membership(
      tenantId: 'tenant',
      role: 'owner',
      clinics: const [],
      active: true,
      leaseDays: 7,
      lastRenewedAt: null,
      epoch: 0,
      isOwner: true,
    );
    transport.current = owner;
    await container.read(membershipProvider.notifier).renewIfDue(force: true);
    final repos = container.read(reposProvider);
    repos.records.upsertLocal({
      'id': 'owner-record',
      'clinic': 'B',
      'amount': 300,
    });
    purgeClinicPermissionData(repos.db, dataDir: dir.path, membership: owner);
    elapsed = const Duration(days: 400);
    container.read(membershipProvider.notifier).recompute();
    expect(repos.records.getById('owner-record'), isNotNull);
    expect(container.read(membershipProvider).permissionLeaseExpired, isFalse);
  });
}
