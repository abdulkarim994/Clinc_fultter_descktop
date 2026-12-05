import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/features/patients/patient_profile_screen.dart';
import 'package:dental_clinic_flutter/features/patients/patient_profile_target.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory dir;
  late ProviderContainer container;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('phase3_open_');
    container = ProviderContainer(
      overrides: [dbDirProvider.overrideWithValue(dir.path)],
    );
    container.read(localDbProvider).setOwnerUid('phase3-owner');
    addTearDown(container.dispose);
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  test('profile candidates are complete, normalized and account scoped', () {
    final repos = container.read(reposProvider);
    for (var i = 0; i < 45; i++) {
      repos.patients.upsert({
        'id': 'candidate-$i',
        'name': i.isEven ? 'إدريس سلطان' : 'ادريس سلطان',
        'phone': '091000${i.toString().padLeft(3, '0')}',
      });
    }
    repos.patients.upsert({
      'id': 'unrelated',
      'name': 'سالم محمود',
      'phone': '0919999999',
    });
    repos.patients.upsert({
      'id': 'deleted-candidate',
      'name': 'ادريس سلطان',
      'phone': '0919990000',
      '_deleted': 1,
    });

    final rows = repos.patients.profileCandidates('إدريس سلطان');
    expect(rows, hasLength(45));
    expect(rows.map((r) => r['id']).toSet(), hasLength(45));
    expect(rows.any((r) => r['id'] == 'unrelated'), isFalse);
    expect(rows.any((r) => r['id'] == 'deleted-candidate'), isFalse);
  });

  test(
    'clinic fallback follows table then alias priority after truthiness',
    () {
      final repos = container.read(reposProvider);
      final reads = repos.patientReads;

      // The exact registry alias is checked before the raw child alias. Within
      // that source, falsy JSON overrides are skipped before the SQL limit.
      repos.debts.upsert({
        'id': 'debt-exact-newest-falsy',
        'patient_id': 'registry-1',
        'patient_name': 'إدريس سلطان',
        'clinic': 'column-clinic',
        'date': '2026-12-04',
        'updated_at': '2026-12-04',
        'data': '{"clinic":false}',
      });
      repos.debts.upsert({
        'id': 'debt-exact-older-live',
        'patient_id': 'registry-1',
        'patient_name': 'إدريس سلطان',
        'clinic': 'Debt exact',
        'date': '2026-12-03',
        'updated_at': '2026-12-03',
      });
      repos.debts.upsert({
        'id': 'debt-raw-alias',
        'patient_id': 'raw-child-id',
        'patient_name': 'إدريس سلطان',
        'clinic': 'Debt raw',
        'date': '2026-12-05',
        'updated_at': '2026-12-05',
      });
      repos.records.upsert({
        'id': 'record-exact',
        'patient_id': 'registry-1',
        'patient_name': 'إدريس سلطان',
        'clinic': 'Record exact',
        'date': '2026-12-05',
      });

      expect(
        reads.firstProfileClinic(
          patientId: 'registry-1',
          rawAlias: 'raw-child-id',
        ),
        'Debt exact',
      );
    },
  );

  test('clinic fallback works in a local database without an owner UID', () {
    final db = container.read(localDbProvider);
    db.setOwnerUid(null);
    final repos = container.read(reposProvider);
    repos.patients.upsert({
      'id': 'local-patient',
      'name': 'مريض محلي',
      'phone': '0912345678',
    });
    repos.records.upsert({
      'id': 'local-record',
      'patient_id': 'local-patient',
      'name': 'مريض محلي',
      'clinic': 'Local clinic',
      'date': '2026-12-05',
    });

    expect(
      resolvePatientProfileTarget(
        repos,
        name: 'مريض محلي',
        patientId: 'local-patient',
      )?.clinic,
      'Local clinic',
    );
  });

  test('target keeps clicked clinic, normalized identity and autoPrint', () {
    final repos = container.read(reposProvider);
    repos.patients.upsert({
      'id': 'registry-1',
      'name': 'ادريس سلطان',
      'clinic_id': 'Registry clinic',
      'phone': '+218 91 123 4567',
    });

    final target = resolvePatientProfileTarget(
      repos,
      name: 'إدريس سلطان',
      patientId: 'registry-1',
      phone: '0911234567',
      clinic: 'Clicked clinic',
      identity: 'p:218911234567',
      autoPrint: true,
    );

    expect(target, isNotNull);
    expect(target!.name, 'ادريس سلطان');
    expect(target.patientId, 'registry-1');
    expect(target.clinic, 'Clicked clinic');
    expect(target.identity, 'p:911234567');
    expect(target.autoPrint, isTrue);
  });

  test('target rejects ambiguous names and does not choose a namesake', () {
    final repos = container.read(reposProvider);
    repos.patients.upsert({
      'id': 'patient-a',
      'name': 'ادريس سلطان',
      'phone': '',
      'clinic_id': 'Clinic A',
    });
    repos.patients.upsert({
      'id': 'patient-b',
      'name': 'إدريس سلطان',
      'phone': '',
      'clinic_id': 'Clinic B',
    });

    expect(resolvePatientProfileTarget(repos, name: 'ادريس سلطان'), isNull);
    expect(
      resolvePatientProfileTarget(
        repos,
        name: 'ادريس سلطان',
        patientId: 'missing-id',
      ),
      isNull,
    );
  });

  test('clinic fallback reads the prosthetics clinic_id column', () {
    final repos = container.read(reposProvider);
    repos.prosthetics.upsert({
      'id': 'pros-1',
      'patient_id': 'registry-1',
      'patient_name': 'إدريس سلطان',
      'clinic_id': 'Prosthetics clinic',
      'date': '2026-12-05',
    });

    expect(
      repos.patientReads.firstProfileClinic(
        patientId: 'registry-1',
        rawAlias: 'raw-child-id',
      ),
      'Prosthetics clinic',
    );
  });

  test(
    'factory creates the existing profile screen from a resolved target',
    () {
      const target = PatientProfileTarget(
        name: 'Patient',
        patientId: 'patient-id',
        clinic: 'Clinic',
        identity: 'none',
        autoPrint: true,
      );

      final widget = patientProfileForTarget(target);
      expect(widget, isA<PatientProfileScreen>());
      final screen = widget as PatientProfileScreen;
      expect(screen.patientName, target.name);
      expect(screen.patientId, target.patientId);
      expect(screen.clinic, target.clinic);
      expect(screen.identity, target.identity);
      expect(screen.autoPrint, isTrue);
    },
  );
}
