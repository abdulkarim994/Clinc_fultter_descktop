import 'dart:io';

import 'package:dental_clinic_flutter/features/patients/patient_profile_reads.dart'
    show readProfilePrintTables;
import 'package:flutter_test/flutter_test.dart';

import 'support/phase3_patient_fixture.dart';

void main() {
  late Phase3PatientFixture fixture;

  setUp(() {
    fixture = Phase3PatientFixture();
    fixture.repos.patients.upsert({
      'id': 'synthetic-target',
      'name': Phase3PatientFixture.name,
    });
  });

  tearDown(() => fixture.dispose());

  test('print reads all 41 local visits even when the visible page has 20', () {
    for (var i = 0; i < 41; i++) {
      fixture.insert('records', 'print-$i', {
        'id': 'print-$i',
        'name': Phase3PatientFixture.name,
        'clinic': Phase3PatientFixture.clinic,
        'date': '2026-12-05',
        'amount': i + 1,
        'service': 'Synthetic treatment',
      });
    }
    final scope = fixture.scope();

    final firstPage = fixture.repos.patientReads.readVisitPage(scope);
    final printTables = readProfilePrintTables(fixture.repos, scope);

    expect(firstPage.items, hasLength(20));
    expect(firstPage.hasMore, isTrue);
    expect(printTables.records, hasLength(41));
    expect(printTables.records.map((row) => row['id']).toSet(), {
      for (var i = 0; i < 41; i++) 'print-$i',
    });
  });

  test(
    'patient printing obtains fresh complete tables before building the PDF',
    () {
      final source = File(
        'lib/features/patients/patient_profile_screen.dart',
      ).readAsStringSync();
      final start = source.indexOf('Future<void> _printPatientSummary(');
      final end = source.indexOf('\nclass _Section', start);
      expect(start, isNonNegative);
      expect(end, greaterThan(start));
      final printPath = source.substring(start, end);

      expect(printPath, contains('readProfilePrintTables('));
      expect(printPath, contains('await patientFilePdf('));
      expect(printPath, isNot(contains('_cache().aggTables(')));
    },
  );
}
