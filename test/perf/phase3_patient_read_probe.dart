import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/patient_read_repository.dart';
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart';
import 'package:dental_clinic_flutter/features/patients/orphan_groups.dart';
import '../support/phase3_patient_fixture.dart';

/// Opt-in real SQLCipher probe. All ten raw samples and actual query plans are
/// emitted to the caller's uniquely named evidence log. RSS is process-wide,
/// not a claimed Dart retained-heap or peak-allocation measurement.
void main() {
  for (final visits in [100, 1000, 10000]) {
    test(
      '20 names / $visits visits: normative equivalence and cost gate',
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
        f.db.transaction(() {
          f.repos.patients.upsert({
            'id': 'synthetic-target',
            'name': names.first,
          });
          for (var i = 0; i < visits + 19; i++) {
            final name = i < visits ? names.first : names[i - visits + 1];
            final id = 'scale-$i';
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
              f.insert('debts', 'debt-$i', {
                'id': 'debt-$i',
                'name': name,
                'clinic': clinic,
                'phone': '0911',
                'recordId': id,
                'totalAmount': (i % 97) + 0.125,
                'paidAmount': 0.125,
                'remaining': i % 97,
              });
            }
            f.insert('records', 'foreign-$i', {
              'id': 'foreign-$i',
              'name': name,
              'clinic': clinic,
              'amount': 99999,
              'report': report,
            }, ownerUid: 'foreign-owner');
          }
        });
        // The production candidate has no observer. Keep a second reader with
        // the original evidence callback solely to quantify its overhead.
        // Both readers share this fixture/database and are independently
        // warmed before paired samples are retained.
        final productionReader = PatientReadRepository(f.db);
        final observedEvidence = <PatientReadQuery>[];
        final observedReader = PatientReadRepository(
          f.db,
          onQuery: observedEvidence.add,
        );
        List<ClinicPatientRow> legacyCards() {
          final r = f.repos.records.getByBlobNames(names),
              p = f.repos.prosthetics.getByBlobNames(names),
              d = f.repos.debts.getByBlobNames(names);
          return clinicPatients(
            clinic,
            patientMap: dropOrphanPatientGroups(
              buildPatientMap(r, p, d, collectEntries: false),
              records: r,
              prosthetics: p,
              debts: d,
              registeredNames: f.repos.patients.registeredAmong(names),
            ),
            records: r,
            prosthetics: p,
            debts: d,
          );
        }

        int timed(void Function() read) {
          final w = Stopwatch()..start();
          read();
          return w.elapsedMicroseconds;
        }

        final scope = f.scope();
        final baseline = legacyCards();
        final coldOldCards = timed(legacyCards);
        late List<PatientCardRead> coldCards;
        final coldNewCards = timed(
          () => coldCards = productionReader.readCards(
            names: names,
            clinics: {clinic},
          ),
        );
        expect(f.cardSnapshot(coldCards), f.oracleCardSnapshot(baseline));
        final expectedSummary = f.oracleProfile(scope);
        late Map<String, Object?> coldOptimizedProfile;
        final coldOldSummary = timed(
          () => coldOptimizedProfile = f.optimizedProfile(scope),
        );
        expect(coldOptimizedProfile, expectedSummary);
        late PatientProfileSummary coldCandidateProfile;
        final coldNewSummary = timed(() {
          coldCandidateProfile = productionReader.readProfileSummary(scope);
        });
        expect(f.summarySnapshot(coldCandidateProfile), expectedSummary);
        expect(
          f.summarySnapshot(observedReader.readProfileSummary(scope)),
          expectedSummary,
        );
        expect(
          f.cardSnapshot(
            observedReader.readCards(names: names, clinics: {clinic}),
          ),
          f.oracleCardSnapshot(baseline),
        );
        // Warm each path, including lazy schema discovery, before timing.
        legacyCards();
        productionReader.readCards(names: names, clinics: {clinic});
        observedReader.readCards(names: names, clinics: {clinic});
        f.optimizedProfile(scope);
        productionReader.readProfileSummary(scope);
        observedReader.readProfileSummary(scope);
        observedEvidence.clear();

        final samples = <Map<String, Object?>>[];
        int minimum(List<int> values) => values.reduce((a, b) => a < b ? a : b);
        int maximum(List<int> values) => values.reduce((a, b) => a > b ? a : b);

        for (var i = 0; i < 10; i++) {
          final values = <String, int>{};
          final rssBefore = ProcessInfo.currentRss;
          final operations = <String, void Function()>{
            'legacyCardsUs': legacyCards,
            'candidateCardsProductionUs': () =>
                productionReader.readCards(names: names, clinics: {clinic}),
            'candidateCardsObservedUs': () =>
                observedReader.readCards(names: names, clinics: {clinic}),
            // This is the existing scoped/lazy screen helper. The all-rows
            // oracle above is used only for correctness, never as a baseline.
            'optimizedProfileUs': () {
              f.optimizedProfile(scope);
            },
            'candidateProfileProductionUs': () {
              productionReader.readProfileSummary(scope);
            },
            'candidateProfileObservedUs': () {
              observedReader.readProfileSummary(scope);
            },
          };
          // Six balanced rotations put every path in every position over the
          // ten samples and alternate observer modes against the same DB/cache.
          const orders = [
            [
              'legacyCardsUs',
              'candidateCardsProductionUs',
              'candidateCardsObservedUs',
              'optimizedProfileUs',
              'candidateProfileProductionUs',
              'candidateProfileObservedUs',
            ],
            [
              'candidateProfileObservedUs',
              'candidateProfileProductionUs',
              'optimizedProfileUs',
              'candidateCardsObservedUs',
              'candidateCardsProductionUs',
              'legacyCardsUs',
            ],
            [
              'candidateCardsProductionUs',
              'legacyCardsUs',
              'candidateCardsObservedUs',
              'candidateProfileProductionUs',
              'optimizedProfileUs',
              'candidateProfileObservedUs',
            ],
            [
              'candidateCardsObservedUs',
              'candidateCardsProductionUs',
              'legacyCardsUs',
              'candidateProfileObservedUs',
              'candidateProfileProductionUs',
              'optimizedProfileUs',
            ],
            [
              'optimizedProfileUs',
              'candidateProfileProductionUs',
              'candidateProfileObservedUs',
              'legacyCardsUs',
              'candidateCardsProductionUs',
              'candidateCardsObservedUs',
            ],
            [
              'candidateProfileProductionUs',
              'candidateProfileObservedUs',
              'optimizedProfileUs',
              'candidateCardsProductionUs',
              'candidateCardsObservedUs',
              'legacyCardsUs',
            ],
          ];
          for (final key in orders[i % orders.length]) {
            values[key] = timed(operations[key]!);
          }
          samples.add({
            'sample': i,
            ...values,
            'candidateCardsObserverOverheadUs':
                values['candidateCardsObservedUs']! -
                values['candidateCardsProductionUs']!,
            'candidateProfileObserverOverheadUs':
                values['candidateProfileObservedUs']! -
                values['candidateProfileProductionUs']!,
            'rssBefore': rssBefore,
            'rssAfter': ProcessInfo.currentRss,
            'processMaxRss': ProcessInfo.maxRss,
          });
        }

        final oc = f.db.ownerClause();
        final marks = List.filled(names.length, '?').join(',');
        var legacyRows = 0, legacyBytes = 0, fullDecodes = 0;
        for (final table in ['records', 'prosthetics', 'debts']) {
          final sql =
              'SELECT * FROM $table WHERE _deleted = 0 AND json_extract(data, \'\$.name\') IN ($marks)${oc.sql} ORDER BY rowid';
          final params = [...names, ...oc.params];
          final rows = f.db.query(sql, params);
          legacyRows += rows.length;
          legacyBytes += utf8.encode(jsonEncode(rows)).length;
          for (final row in rows) {
            if (row['data'] is String) {
              parseRowData(row);
              fullDecodes++;
            }
          }
          stdout.writeln(
            jsonEncode({
              'visits': visits,
              'legacyDiagnosticSql': sql,
              'params': params,
              'plan': f.db.query('EXPLAIN QUERY PLAN $sql', params),
              'rows': rows.length,
            }),
          );
        }

        // Actual candidate SQL and plans are collected only after every timed
        // sample. Per-query sqlUs comes from the repository's inner stopwatch;
        // EXPLAIN and serialization/row metrics are outside accepted timers.
        observedEvidence.clear();
        observedReader.readCards(names: names, clinics: {clinic});
        final cardQueries = [...observedEvidence];
        observedEvidence.clear();
        observedReader.readProfileSummary(scope);
        final profileQueries = [...observedEvidence];
        void emitCandidatePlans(String operation, List<PatientReadQuery> qs) {
          final seen = <String>{};
          for (final q in qs) {
            final key = '${q.sql}\u0000${jsonEncode(q.parameters)}';
            if (!seen.add(key)) continue;
            stdout.writeln(
              jsonEncode({
                'visits': visits,
                'untimedCandidateDiagnostic': operation,
                'actualSql': q.sql,
                'params': q.parameters,
                'plan': f.db.query('EXPLAIN QUERY PLAN ${q.sql}', q.parameters),
                'rows': q.rows,
                'serializedBytes': q.bytes,
                'sqlUs': q.microseconds,
                'projectedCallbackRows': q.projectedRows,
                'projectedCallbackBytes': q.projectedBytes,
                'rootRows': q.rootRows,
                'closureRows': q.closureRows,
                'fullHistoryDecodes': 0,
              }),
            );
          }
          stdout.writeln(
            'UNTIMED_CANDIDATE_SQL_TOTAL=${jsonEncode({'visits': visits, 'operation': operation, 'statementCount': qs.length, 'sqlUs': qs.fold<int>(0, (sum, q) => sum + q.microseconds), 'returnedRows': qs.fold<int>(0, (sum, q) => sum + q.rows), 'serializedBytes': qs.fold<int>(0, (sum, q) => sum + q.bytes), 'projectedRows': qs.fold<int>(0, (sum, q) => sum + q.projectedRows), 'projectedBytes': qs.fold<int>(0, (sum, q) => sum + q.projectedBytes)})}',
          );
        }

        emitCandidatePlans('cards', cardQueries);
        emitCandidatePlans('profileSummary', profileQueries);

        int percentile(String key, double p) {
          final sorted = samples.map((s) => s[key] as int).toList()..sort();
          return sorted[(p * sorted.length).ceil() - 1];
        }

        Map<String, int> stats(String key) {
          final values = samples.map((s) => s[key] as int).toList();
          return {
            'min': minimum(values),
            'p50': percentile(key, 0.5),
            'p95': percentile(key, 0.95),
            'max': maximum(values),
          };
        }

        final measuredKeys = [
          'legacyCardsUs',
          'candidateCardsProductionUs',
          'candidateCardsObservedUs',
          'optimizedProfileUs',
          'candidateProfileProductionUs',
          'candidateProfileObservedUs',
          'candidateCardsObserverOverheadUs',
          'candidateProfileObserverOverheadUs',
        ];
        final result = {
          'visits': visits,
          'selectedNames': names.length,
          'coldFirstCallUs': {
            'legacyCards': coldOldCards,
            'productionCandidateCards': coldNewCards,
            'optimizedProfile': coldOldSummary,
            'productionCandidateProfile': coldNewSummary,
          },
          'acceptedTimingMode':
              'candidate onQuery is null; baseline has no observer',
          'observerOverheadMode':
              'same fixture/database; observed candidate callback, alternating with observer-null candidate in balanced order',
          'planTiming':
              'all EXPLAIN QUERY PLAN calls are outside retained timed samples',
          'legacyCardsDiagnosticRows': legacyRows,
          'legacyCardsDiagnosticSerializedBytes': legacyBytes,
          'legacyCardsFullDecodesCountedParseLoop': fullDecodes,
          'candidateDiagnosticSqlInstrumentation':
              'untimed diagnostic calls only; SQL stopwatch excludes repository observer callback',
          'samples': samples,
          for (final key in measuredKeys) key: stats(key),
        };
        stdout.writeln('PHASE3_FAIR_RESULT=${jsonEncode(result)}');

        // Preserve the existing strict acceptance threshold. Only production-
        // mode candidate samples (observer null) count toward this gate.
        for (final (before, after) in [
          ('legacyCardsUs', 'candidateCardsProductionUs'),
          ('optimizedProfileUs', 'candidateProfileProductionUs'),
        ]) {
          final oldMin = minimum(samples.map((s) => s[before] as int).toList());
          final newMax = maximum(samples.map((s) => s[after] as int).toList());
          expect(
            newMax,
            lessThan(oldMin),
            reason:
                'No demonstrated improvement beyond observed noise: $before / $after',
          );
        }
      },
      timeout: const Timeout(Duration(minutes: 15)),
    );
  }
}
