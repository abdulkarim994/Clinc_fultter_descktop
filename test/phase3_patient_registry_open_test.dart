import 'dart:async';
import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/features/patients/patient_registry_open.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory dir;
  late LocalDb db;
  late Repositories repos;
  late SyncContext context;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('phase3_registry_open_');
    db = LocalDb.open(p.join(dir.path, 'dental.db'));
    db.setOwnerUid('phase3-owner');
    repos = Repositories(db);
    context = SyncContext(db: db, repos: repos, transport: FakeSyncServer());
  });

  tearDown(() {
    db.close();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  test('local registry identity opens without a cold search', () async {
    repos.patients.upsert({
      'id': 'local-id',
      'name': 'إدريس سلطان',
      'clinic_id': 'Clinic A',
    });
    var searches = 0;

    final result = await ensurePatientRegistryIdentity(
      repos: repos,
      contextAtStart: context,
      currentContext: () => context,
      currentRepos: () => repos,
      patientId: 'local-id',
      patientName: 'ادريس سلطان',
      searchCold: (_) async => searches++,
    );

    expect(result, PatientRegistryOpenResult.ready);
    expect(searches, 0);
  });

  test(
    'cold registry search requires the exact returned ID and name',
    () async {
      final release = Completer<void>();
      var searches = 0;
      Future<void> search() async {
        searches++;
        await release.future;
        repos.patients.upsert({
          'id': 'server-id',
          'name': 'ادريس سلطان',
          'clinic_id': 'Clinic A',
        });
      }

      final pending = ensurePatientRegistryIdentity(
        repos: repos,
        contextAtStart: context,
        currentContext: () => context,
        currentRepos: () => repos,
        patientId: 'server-id',
        patientName: 'إدريس سلطان',
        searchCold: (_) => search(),
      );
      await Future<void>.delayed(Duration.zero);
      expect(searches, 1);
      release.complete();

      expect(await pending, PatientRegistryOpenResult.ready);
    },
  );

  test(
    'a successful search with a different name cannot open the target',
    () async {
      final result = await ensurePatientRegistryIdentity(
        repos: repos,
        contextAtStart: context,
        currentContext: () => context,
        currentRepos: () => repos,
        patientId: 'server-id',
        patientName: 'إدريس سلطان',
        searchCold: (_) async {
          repos.patients.upsert({
            'id': 'server-id',
            'name': 'سالم محمود',
            'clinic_id': 'Clinic A',
          });
        },
      );

      expect(result, PatientRegistryOpenResult.nameMismatch);
    },
  );

  test(
    'an account/context change during cold search rejects opening',
    () async {
      final release = Completer<void>();
      final pending = ensurePatientRegistryIdentity(
        repos: repos,
        contextAtStart: context,
        currentContext: () => context,
        currentRepos: () => repos,
        patientId: 'server-id',
        patientName: 'إدريس سلطان',
        searchCold: (_) async {
          await release.future;
          repos.patients.upsert({
            'id': 'server-id',
            'name': 'إدريس سلطان',
            'clinic_id': 'Clinic A',
          });
        },
      );
      context.invalidate();
      release.complete();

      expect(await pending, PatientRegistryOpenResult.staleContext);
    },
  );

  test('both cold entry points use registry search, not history fetch', () {
    final unified = File(
      'lib/features/patients/unified_search_section.dart',
    ).readAsStringSync();
    final debts = File(
      'lib/features/finance/debts_cloud_search_panel.dart',
    ).readAsStringSync();

    for (final source in [unified, debts]) {
      expect(source.contains('ensurePatientRegistryIdentity('), isTrue);
      expect(source.contains('searchColdPatientsNow'), isTrue);
      expect(source.contains('fetchPatientHistoryNow'), isFalse);
    }
  });

  test('both awaited profile opens lock repeated taps before awaiting', () {
    final unified = File(
      'lib/features/patients/unified_search_section.dart',
    ).readAsStringSync();
    final debts = File(
      'lib/features/finance/debts_cloud_search_panel.dart',
    ).readAsStringSync();

    final unifiedOpen = unified.substring(
      unified.indexOf('Future<void> _open(PatientSearchHit h'),
    );
    final debtsOpen = debts.substring(
      debts.indexOf('Future<void> _open(DebtCloudRow row)'),
    );

    expect(
      unifiedOpen,
      contains(RegExp(r'_opening = h\.id;\s*if \(needsColdSearch\)')),
    );
    expect(
      debtsOpen,
      contains(RegExp(r'_opening = row\.id;\s*if \(needsColdSearch\)')),
    );
  });
}
