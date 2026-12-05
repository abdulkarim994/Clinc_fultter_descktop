import 'dart:convert';

import 'package:dental_clinic_flutter/data/repositories/patient_read_repository.dart';
import 'package:dental_clinic_flutter/features/patients/patient_read_adapters.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/phase3_patient_fixture.dart';

void main() {
  test('projected card adapter matches full-scope inherited identity', () {
    final f = Phase3PatientFixture();
    addTearDown(f.dispose);
    f.seedExternalParent();
    final rows = readProjectedPatientCards(
      f.repos,
      names: [Phase3PatientFixture.name],
      clinics: {Phase3PatientFixture.clinic},
    );
    expect(f.snapshot(rows), f.snapshot(f.fullScopeOracle()));
    expect(rows.every((row) => row.agg.entries.isEmpty), isTrue);
  });

  test(
    'card sources never return reports, notes, installments or raw data',
    () {
      final f = Phase3PatientFixture();
      addTearDown(f.dispose);
      f.insert('records', 'r', {
        'id': 'r',
        'name': Phase3PatientFixture.name,
        'clinic': Phase3PatientFixture.clinic,
        'amount': 10,
        'report': {
          'entries': [1, 2, 3],
        },
        'notes': 'large detail' * 10000,
      });
      final queries = <PatientReadQuery>[];
      final reader = PatientReadRepository(f.db, onQuery: queries.add);
      final sources = reader.readCardSources([Phase3PatientFixture.name]);
      expect(sources.records, hasLength(1));
      expect(sources.records.single['_hasReport'], 1);
      for (final row in [
        ...sources.records,
        ...sources.prosthetics,
        ...sources.debts,
      ]) {
        for (final field in ['data', 'report', 'notes', 'installments']) {
          expect(row.containsKey(field), isFalse);
        }
      }
      expect(jsonEncode(sources.records).length, lessThan(2000));
      expect(queries.where((q) => q.sql.contains('projection')), hasLength(3));
    },
  );
}
