import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/data/repositories/patient_read_repository.dart';
import 'package:dental_clinic_flutter/features/patients/patient_read_adapters.dart';
import 'package:dental_clinic_flutter/features/patients/orphan_groups.dart';
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/phase3_patient_fixture.dart';

/// Diagnostic alternative to the recursive aggregate: keep the indexed root
/// lookup and existing Dart reducers, but project only fields used by cards.
/// This measures JSON payload reduction separately from UI integration.
void main() {
  for (final visits in [100, 1000, 10000]) {
    test(
      'indexed field projection at $visits visits',
      () {
        final f = Phase3PatientFixture();
        addTearDown(f.dispose);
        final names = [
          Phase3PatientFixture.name,
          for (var i = 1; i < 20; i++) 'Synthetic scale $i',
        ];
        const clinic = Phase3PatientFixture.clinic;
        final report = {
          'entries': [
            for (var i = 0; i < 80; i++)
              {'tooth': i, 'notes': 'synthetic large report payload ' * 20},
          ],
        };
        f.seedExternalParent();
        f.db.transaction(() {
          f.repos.patients.upsert({
            'id': 'synthetic-target',
            'name': names.first,
          });
          f.insert('debts', 'projection-outside-first', {
            'id': 'projection-outside-first',
            'name': 'Synthetic outside dependency',
            'clinic': clinic,
            'recordId': 'projection-0',
            'paidAmount': 7.125,
            'totalAmount': 8,
            'remaining': 0.875,
          });
          for (var i = 0; i < visits + 19; i++) {
            final name = i < visits ? names.first : names[i - visits + 1];
            final id = 'projection-$i';
            final debt = i % 15 == 0;
            f.insert(
              'records',
              id,
              {
                'id': id,
                'name': name,
                'clinic': clinic,
                'phone': '0911',
                'amount': (i % 97) + 0.125,
                'date': '2026-12-05',
                'service': 'Synthetic service',
                'isDebt': debt,
                'report': report,
                'notes': 'not projected' * 50,
              },
              columns: {'patient_id': 'synthetic-target'},
            );
            if (debt) {
              f.insert('debts', 'projection-debt-$i', {
                'id': 'projection-debt-$i',
                'name': name,
                'clinic': clinic,
                'phone': '0911',
                'recordId': id,
                'totalAmount': (i % 97) + 0.125,
                'paidAmount': 0.125,
                'remaining': i % 97,
              });
            }
          }
        });

        List<ClinicPatientRow> legacyCards() {
          final recs = f.repos.records.getByBlobNames(names).cast<JMap>();
          final pros = f.repos.prosthetics.getByBlobNames(names).cast<JMap>();
          final debts = f.repos.debts.getByBlobNames(names).cast<JMap>();
          final map = dropOrphanPatientGroups(
            buildPatientMap(recs, pros, debts, collectEntries: false),
            records: recs,
            prosthetics: pros,
            debts: debts,
            registeredNames: f.repos.patients.registeredAmong(names),
          );
          return clinicPatients(
            clinic,
            patientMap: map,
            records: recs,
            prosthetics: pros,
            debts: debts,
          );
        }

        final projectionReader = PatientReadRepository(f.db);
        List<ClinicPatientRow> projectedCards() => readProjectedPatientCards(
          f.repos,
          names: names,
          clinics: {clinic},
          reader: projectionReader,
        );

        Map<String, Object?> snapshot(List<ClinicPatientRow> rows) => {
          for (final row in rows)
            '${row.agg.name}|${row.agg.clinic}|${row.agg.identity}': {
              'total': row.agg.total,
              'grossTotal': row.agg.grossTotal,
              'debtTotal': row.agg.debtTotal,
              'debtRemaining': row.agg.debtRemaining,
              'lastDate': row.agg.lastDate,
              'lastMod': row.agg.lastMod,
              'lastActivity': row.agg.lastActivity,
              'sawActivity': row.agg.sawActivity,
              'firstClinic': row.agg.firstClinic,
              'anyPros': row.agg.anyPros,
              'anyReport': row.agg.anyReport,
              'services': row.agg.services.toList()..sort(),
              'allPhones': row.agg.allPhones.toList()..sort(),
              'hasDebt': row.hasDebt,
              'hasPros': row.hasPros,
              'hasReport': row.hasReport,
              'phones': row.phones,
              'archived': row.archived,
            },
        };

        // One selected-name debt is deliberately linked to a first debt whose
        // own name falls outside this page; the full-scope oracle must still use
        // that first link for the visit's financial value.
        final expected = snapshot(f.oracleCards(names, {clinic}));
        expect(snapshot(projectedCards()), expected);
        legacyCards();
        projectedCards();
        final samples = <Map<String, int>>[];
        for (var i = 0; i < 10; i++) {
          late int legacyUs, projectedUs;
          void runLegacy() {
            final watch = Stopwatch()..start();
            legacyCards();
            legacyUs = watch.elapsedMicroseconds;
          }

          void runProjected() {
            final watch = Stopwatch()..start();
            projectedCards();
            projectedUs = watch.elapsedMicroseconds;
          }

          if (i.isEven) {
            runLegacy();
            runProjected();
          } else {
            runProjected();
            runLegacy();
          }
          samples.add({'legacyUs': legacyUs, 'projectedUs': projectedUs});
        }
        final projectionQueries = <PatientReadQuery>[];
        final evidenceReader = PatientReadRepository(
          f.db,
          onQuery: projectionQueries.add,
        );
        readProjectedPatientCards(
          f.repos,
          names: names,
          clinics: {clinic},
          reader: evidenceReader,
        );
        int median(String key) {
          final sorted = samples.map((sample) => sample[key]!).toList()..sort();
          return sorted[sorted.length ~/ 2];
        }

        Map<String, int> stats(String key) {
          final sorted = samples.map((sample) => sample[key]!).toList()..sort();
          return {
            'min': sorted.first,
            'p50': sorted[sorted.length ~/ 2],
            'p95': sorted[(0.95 * sorted.length).ceil() - 1],
            'max': sorted.last,
          };
        }

        stdout.writeln(
          'PHASE3_PROJECTION=${jsonEncode({
            'visits': visits,
            'samples': samples,
            'p50Us': {'legacy': median('legacyUs'), 'projected': median('projectedUs')},
            'legacyStatsUs': stats('legacyUs'),
            'projectedStatsUs': stats('projectedUs'),
            'legacyReturnedRows': visits + 19 + ((visits + 14) ~/ 15),
            'projectionStatements': projectionQueries.where((query) => query.sql.contains('projection')).length,
            'projectionRows': projectionQueries.where((query) => query.sql.contains('projection')).fold<int>(0, (sum, query) => sum + query.rows),
            'projectionSerializedBytes': projectionQueries.where((query) => query.sql.contains('projection')).fold<int>(0, (sum, query) => sum + query.bytes),
            'projectionReadQueries': projectionQueries.where((query) => query.sql.contains('projection')).length,
          })}',
        );
        for (final query in projectionQueries.where(
          (query) => query.sql.contains('projection'),
        )) {
          stdout.writeln(
            'PHASE3_PROJECTION_PLAN=${jsonEncode({'sql': query.sql, 'parameters': query.parameters, 'plan': f.db.query('EXPLAIN QUERY PLAN ${query.sql}', query.parameters)})}',
          );
        }
        expect(
          stats('projectedUs')['max'],
          lessThan(stats('legacyUs')['min']!),
          reason: 'projected cards must beat the full legacy timing range',
        );
      },
      timeout: const Timeout(Duration(minutes: 10)),
    );
  }
}
