import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/patients/patient_profile_reads.dart';
import 'package:dental_clinic_flutter/features/patients/patient_profile_identity.dart';
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/phase3_patient_fixture.dart';

class _NoAggregateReader extends PatientReadRepository {
  _NoAggregateReader(super.db);

  @override
  PatientProfileSummary readProfileSummary(PatientReadScope scope) =>
      throw StateError('Rejected aggregate must not run in explicit actions');
}

class _NoAggregateRepos extends Repositories {
  _NoAggregateRepos(super.db);

  late final PatientReadRepository _reader = _NoAggregateReader(db);

  @override
  PatientReadRepository get patientReads => _reader;
}

PatientTreatmentSummary _summary(TreatmentCardGroup group) =>
    PatientTreatmentSummary(
      service: group.service,
      isPros: group.isPros,
      paidTotal: group.paidTotal,
      grossTotal: group.grossTotal,
      count: group.records.length,
      colorIdx: group.colorIdx,
    );

void main() {
  late Phase3PatientFixture fixture;
  late Repositories repos;
  setUp(() {
    fixture = Phase3PatientFixture();
    fixture.repos.patients.upsert({
      'id': 'synthetic-target',
      'name': Phase3PatientFixture.name,
    });
    repos = _NoAggregateRepos(fixture.db);
  });
  tearDown(() => fixture.dispose());

  test('explicit treatment details never invoke the rejected aggregate', () {
    for (var i = 0; i < 41; i++) {
      fixture.insert('records', 'detail-$i', {
        'id': 'detail-$i',
        'name': Phase3PatientFixture.name,
        'clinic': Phase3PatientFixture.clinic,
        'amount': i.isEven ? 0.1 : 0.2,
        'service': 'Treatment',
      });
    }
    final scope = fixture.scope();
    final tables = readProfileActionTables(repos, scope);
    final patient = patientForClinic(
      scope.name,
      scope.clinic,
      records: tables.records,
      prosthetics: tables.prosthetics,
      debts: tables.debts,
    )!;
    final legacy = treatmentCards(
      patient: patient,
      patientName: scope.name,
      clinic: scope.clinic,
      prosthetics: tables.prosthetics,
      debts: tables.debts,
    ).single;

    final details = PatientProfileReads(
      repos,
    ).readTreatmentDetails(scope, _summary(legacy));
    expect(details, hasLength(41));
    expect(details.map((row) => row.id), legacy.records.map((row) => row.id));
    expect(
      details.fold<num>(0, (total, row) => total + row.amount),
      legacy.grossTotal,
    );
  });

  test('stale treatment totals, count, service, kind and color are denied', () {
    fixture.insert('records', 'detail', {
      'id': 'detail',
      'name': Phase3PatientFixture.name,
      'clinic': Phase3PatientFixture.clinic,
      'amount': 10,
      'service': 'Treatment',
    });
    final scope = fixture.scope();
    for (final group in [
      const PatientTreatmentSummary(
        service: 'Treatment',
        isPros: false,
        paidTotal: 9,
        grossTotal: 10,
        count: 1,
        colorIdx: 0,
      ),
      const PatientTreatmentSummary(
        service: 'Treatment',
        isPros: false,
        paidTotal: 10,
        grossTotal: 9,
        count: 1,
        colorIdx: 0,
      ),
      const PatientTreatmentSummary(
        service: 'Treatment',
        isPros: false,
        paidTotal: 10,
        grossTotal: 10,
        count: 2,
        colorIdx: 0,
      ),
      const PatientTreatmentSummary(
        service: 'Other',
        isPros: false,
        paidTotal: 10,
        grossTotal: 10,
        count: 1,
        colorIdx: 0,
      ),
      const PatientTreatmentSummary(
        service: 'Treatment',
        isPros: true,
        paidTotal: 10,
        grossTotal: 10,
        count: 1,
        colorIdx: 0,
      ),
      const PatientTreatmentSummary(
        service: 'Treatment',
        isPros: false,
        paidTotal: 10,
        grossTotal: 10,
        count: 1,
        colorIdx: 1,
      ),
    ]) {
      expect(
        () => PatientProfileReads(repos).readTreatmentDetails(scope, group),
        throwsStateError,
      );
    }
  });

  test('explicit identity uses the complete permitted local range', () {
    for (var i = 0; i < 21; i++) {
      fixture.insert('records', 'phone-$i', {
        'id': 'phone-$i',
        'name': Phase3PatientFixture.name,
        'clinic': Phase3PatientFixture.clinic,
        'amount': 10,
        'service': 'Treatment',
        'phone': i == 0 ? '1111111111' : '2222222222',
      });
    }
    final scope = fixture.scope(identity: 'p:1111111111');
    final tables = readProfileActionTables(repos, scope);
    expect(tables.records, hasLength(21));
    expect(
      readProfileEffectiveIdentity(repos, scope, tables: tables),
      'p:1111111111',
    );
    final details = PatientProfileReads(repos).readTreatmentDetails(
      scope,
      const PatientTreatmentSummary(
        service: 'Treatment',
        isPros: false,
        paidTotal: 10,
        grossTotal: 10,
        count: 1,
        colorIdx: 0,
      ),
    );
    expect(details.single.id, 'phone-0');
  });

  test(
    'explicit identity removes a split when only one local phone exists',
    () {
      fixture.insert('records', 'single-phone', {
        'id': 'single-phone',
        'name': Phase3PatientFixture.name,
        'clinic': Phase3PatientFixture.clinic,
        'amount': 10,
        'service': 'Treatment',
        'phone': '1111111111',
      });
      expect(
        readProfileEffectiveIdentity(
          repos,
          fixture.scope(identity: 'p:2222222222'),
        ),
        '',
      );
    },
  );

  test('explicit details retain first debt and complete prosthetic money', () {
    fixture.insert('prosthetics', 'prosthetic', {
      'id': 'prosthetic',
      'name': Phase3PatientFixture.name,
      'clinic': Phase3PatientFixture.clinic,
      'total': 100.25,
      'labValue': 9.5,
      'doctorShare': 31.25,
      'clinicShare': 59.5,
      'isDebt': true,
    });
    for (final (id, paid) in [('debt-first', 20.25), ('debt-second', 70.0)]) {
      fixture.insert('debts', id, {
        'id': id,
        'name': Phase3PatientFixture.name,
        'clinic': Phase3PatientFixture.clinic,
        'prostheticId': 'prosthetic',
        'total': 100.25,
        'paid': paid,
      });
    }
    final scope = fixture.scope();
    final tables = readProfileActionTables(repos, scope);
    final patient = patientForClinic(
      scope.name,
      scope.clinic,
      records: tables.records,
      prosthetics: tables.prosthetics,
      debts: tables.debts,
    )!;
    final legacy = treatmentCards(
      patient: patient,
      patientName: scope.name,
      clinic: scope.clinic,
      prosthetics: tables.prosthetics,
      debts: tables.debts,
    ).single;
    final detail = PatientProfileReads(
      repos,
    ).readTreatmentDetails(scope, _summary(legacy)).single;
    final expected = legacy.records.single;
    expect(detail.amount, expected.amount);
    expect(detail.paid, expected.paid);
    expect(detail.debt?['id'], 'debt-first');
    expect(detail.labValue, expected.labValue);
    expect(detail.doctorShare, expected.doctorShare);
    expect(detail.clinicShare, expected.clinicShare);
  });

  test(
    'scope validation rejects missing registry, missing owner and foreign DB',
    () {
      final good = fixture.scope();
      final missing = fixture.scope(patientId: 'missing-patient');
      expect(
        () => assertPatientProfileReadScope(repos, missing),
        throwsStateError,
      );
      final other = Phase3PatientFixture();
      addTearDown(other.dispose);
      expect(
        () => assertPatientProfileReadScope(other.repos, good),
        throwsStateError,
      );
      fixture.db.setOwnerUid(null);
      expect(
        () => assertPatientProfileReadScope(repos, good),
        throwsStateError,
      );
    },
  );

  test(
    'explicit treatment details cannot expand foreign-owner or other-clinic groups',
    () {
      for (final (id, service, clinic, owner) in [
        (
          'allowed',
          'Allowed',
          Phase3PatientFixture.clinic,
          Phase3PatientFixture.owner,
        ),
        ('foreign', 'Foreign', Phase3PatientFixture.clinic, 'different-owner'),
        (
          'hidden',
          'Hidden',
          Phase3PatientFixture.parentClinic,
          Phase3PatientFixture.owner,
        ),
      ]) {
        fixture.insert('records', id, {
          'id': id,
          'name': Phase3PatientFixture.name,
          'clinic': clinic,
          'service': service,
          'amount': 10,
        }, ownerUid: owner);
      }
      final scope = fixture.scope();
      for (final service in ['Foreign', 'Hidden']) {
        expect(
          () => PatientProfileReads(repos).readTreatmentDetails(
            scope,
            PatientTreatmentSummary(
              service: service,
              isPros: false,
              paidTotal: 10,
              grossTotal: 10,
              count: 1,
              colorIdx: 0,
            ),
          ),
          throwsStateError,
        );
      }
      final allowed = PatientProfileReads(repos).readTreatmentDetails(
        scope,
        const PatientTreatmentSummary(
          service: 'Allowed',
          isPros: false,
          paidTotal: 10,
          grossTotal: 10,
          count: 1,
          colorIdx: 0,
        ),
      );
      expect(allowed.single.id, 'allowed');
    },
  );

  test(
    'name-only compatibility requires a unique live registry before scope creation',
    () {
      final unique = resolvePatientProfileSource(
        repos,
        name: Phase3PatientFixture.name,
      );
      expect(unique.patientId, 'synthetic-target');
      expect(
        () => assertPatientProfileReadScope(
          repos,
          fixture.scope(patientId: unique.patientId!),
        ),
        returnsNormally,
      );
      repos.patients.upsert({
        'id': 'same-name',
        'name': Phase3PatientFixture.name,
      });
      expect(
        resolvePatientProfileSource(
          repos,
          name: Phase3PatientFixture.name,
        ).patientId,
        isNull,
      );
      expect(
        resolvePatientProfileSource(
          repos,
          name: 'No registry exists',
        ).patientId,
        isNull,
      );
    },
  );
}
