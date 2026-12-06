import 'dart:io';

import 'package:dental_clinic_flutter/data/repositories/patient_read_repository.dart'
    show PatientVisitKey;
import 'package:dental_clinic_flutter/features/patients/patient_profile_reads.dart'
    show PatientProfileReads, readProfileActionTables;
import 'package:dental_clinic_flutter/features/records/record_saver.dart'
    show addAnalysisToVisit;
import 'package:dental_clinic_flutter/features/settings/analyses3.dart'
    show kTriAnalysesCfgKey;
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

  test(
    'action reads include the complete local range beyond the first page',
    () {
      for (var i = 0; i < 41; i++) {
        fixture.insert('records', 'action-$i', {
          'id': 'action-$i',
          'name': Phase3PatientFixture.name,
          'clinic': Phase3PatientFixture.clinic,
          'date': '2026-12-05',
          'amount': i + 1,
          'service': 'Synthetic treatment',
        });
      }
      final scope = fixture.scope();

      final firstPage = fixture.repos.patientReads.readVisitPage(scope);
      final actionTables = readProfileActionTables(fixture.repos, scope);

      expect(firstPage.items, hasLength(20));
      expect(firstPage.hasMore, isTrue);
      expect(actionTables.records, hasLength(41));
      expect(actionTables.records.map((row) => row['id']).toSet(), {
        for (var i = 0; i < 41; i++) 'action-$i',
      });
    },
  );

  test('treatment details are read explicitly from a summary-only group', () {
    for (var i = 0; i < 1000; i++) {
      fixture.insert('records', 'treatment-$i', {
        'id': 'treatment-$i',
        'name': Phase3PatientFixture.name,
        'clinic': Phase3PatientFixture.clinic,
        'date': '2026-12-05',
        'amount': i + 1,
        'service': 'Synthetic treatment',
      });
    }
    final scope = fixture.scope();
    final summary = fixture.repos.patientReads.readProfileSummary(scope);
    final treatment = summary.treatments.single;

    expect(treatment.count, 1000);
    final details = PatientProfileReads(
      fixture.repos,
    ).readTreatmentDetails(scope, treatment);

    expect(details, hasLength(1000));
    expect(details.map((row) => row.id).toSet(), {
      for (var i = 0; i < 1000; i++) 'treatment-$i',
    });
  });

  test(
    'treatment dialog fetches details on demand instead of summary rows',
    () {
      final source = File(
        'lib/features/patients/patient_profile_screen.dart',
      ).readAsStringSync();
      final start = source.indexOf('_openTreatmentDetail(');
      final end = source.indexOf('/// م64', start);
      expect(start, isNonNegative);
      expect(end, greaterThan(start));
      final detailPath = source.substring(start, end);

      expect(
        detailPath,
        contains('PatientProfileReads(repos).readTreatmentDetails('),
      );
      expect(detailPath, isNot(contains('for (final r in c.records)')));
    },
  );

  test('last-visit action uses an explicit scoped action read', () {
    final source = File(
      'lib/features/patients/patient_profile_screen.dart',
    ).readAsStringSync();
    final start = source.indexOf('JMap? _lastVisitEntry()');
    final end = source.indexOf('/// إضافة تحليلٍ ثلاثيٍّ', start);
    expect(start, isNonNegative);
    expect(end, greaterThan(start));
    final actionPath = source.substring(start, end);

    expect(actionPath, contains('readProfileActionTables('));
    expect(
      actionPath,
      contains('readProfileEffectiveIdentity(repos, scope, tables: tables)'),
    );
    expect(actionPath, isNot(contains('readProfileSummary')));
    expect(actionPath, isNot(contains('_records')));
  });

  test('profile analysis action forwards a scoped visit identity', () {
    final source = File(
      'lib/features/patients/patient_profile_screen.dart',
    ).readAsStringSync();
    final start = source.indexOf('Future<void> _addTriAnalysisToLastVisit()');
    final end = source.indexOf('/// تعديل بيانات المريض', start);
    expect(start, isNonNegative);
    expect(end, greaterThan(start));
    final actionPath = source.substring(start, end);

    expect(actionPath, contains('visitScope: scope'));
    expect(
      actionPath,
      contains('visitKey: PatientVisitKey(kind: visitKind, id: visitId)'),
    );
  });

  test('analysis prompt forwards the scoped visit to the final writer', () {
    final source = File(
      'lib/features/records/analysis_actions.dart',
    ).readAsStringSync();

    expect(
      source,
      contains('_readScopedAnalysisVisit(repos, visitScope, visitKey!)'),
    );
    expect(source, contains('repos.patientReads.readVisit(scope, key)'));
    expect(source, contains('visitScope: visitScope'));
    expect(source, contains('visitKey: visitKey'));
  });

  test('analysis writer rejects a visit that left the scoped profile', () {
    fixture.insert('records', 'stale-visit', {
      'id': 'stale-visit',
      'name': Phase3PatientFixture.name,
      'clinic': Phase3PatientFixture.clinic,
      'date': '2026-12-05',
      'amount': 100,
      'service': 'Synthetic treatment',
    });
    final scope = fixture.scope();
    final visitKey = PatientVisitKey(kind: 'r', id: 'stale-visit');

    expect(fixture.repos.patientReads.readVisit(scope, visitKey), isNotNull);
    fixture.db.execute('UPDATE records SET _deleted = 1 WHERE id = ?', [
      'stale-visit',
    ]);

    final added = addAnalysisToVisit(
      fixture.repos,
      analysisOf: 'stale-visit',
      patientName: Phase3PatientFixture.name,
      patientId: scope.patientId,
      clinic: scope.clinic,
      date: '2026-12-05',
      cfg: {
        kTriAnalysesCfgKey: {'enabled': true, 'price': 50},
      },
      payment: 'كاش',
      visitScope: scope,
      visitKey: visitKey,
    );

    expect(added, isFalse);
    expect(
      fixture.repos.records.getAll().where((row) => row['isAnalysis'] == 1),
      isEmpty,
    );
  });

  test('analysis writer accepts a fresh visit in the scoped profile', () {
    fixture.insert('records', 'current-visit', {
      'id': 'current-visit',
      'name': Phase3PatientFixture.name,
      'clinic': Phase3PatientFixture.clinic,
      'date': '2026-12-05',
      'amount': 100,
      'service': 'Synthetic treatment',
    });
    final scope = fixture.scope();
    final visitKey = PatientVisitKey(kind: 'r', id: 'current-visit');

    final added = addAnalysisToVisit(
      fixture.repos,
      analysisOf: 'current-visit',
      patientName: Phase3PatientFixture.name,
      patientId: scope.patientId,
      clinic: scope.clinic,
      date: '2026-12-05',
      cfg: {
        kTriAnalysesCfgKey: {'enabled': true, 'price': 50},
      },
      payment: 'كاش',
      visitScope: scope,
      visitKey: visitKey,
    );

    expect(added, isTrue);
    final analyses = fixture.repos.records.getAll().where(
      (row) => row['isAnalysis'] == 1,
    );
    expect(analyses, hasLength(1));
    expect(analyses.single['analysisOf'], 'current-visit');
  });
}
