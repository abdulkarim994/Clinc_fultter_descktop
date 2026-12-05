import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/data/db/patient_read_functions.dart';
import 'package:dental_clinic_flutter/data/repositories/patient_read_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

import '../support/phase3_patient_fixture.dart';

class _NoopFoldState {
  int rows = 0;
}

/// Keeps SQLite's aggregate callback boundary and every SQL argument
/// expression, but removes the production fold's per-row Dart work.
class _NoopFold implements AggregateFunction<_NoopFoldState> {
  const _NoopFold();

  @override
  AggregateContext<_NoopFoldState> createContext() =>
      AggregateContext(_NoopFoldState());

  @override
  void step(SqliteArguments args, AggregateContext<_NoopFoldState> context) {
    context.value.rows++;
  }

  @override
  Object finalize(AggregateContext<_NoopFoldState> context) =>
      context.value.rows;
}

void main() {
  for (final visits in [100, 1000, 10000]) {
    test(
      'isolate SQL projection from patient fold at $visits visits',
      () {
        final f = Phase3PatientFixture();
        addTearDown(f.dispose);
        const clinic = Phase3PatientFixture.clinic;
        final names = [
          Phase3PatientFixture.name,
          for (var i = 1; i < 20; i++) 'Synthetic scale $i',
        ];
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
            }, ownerUid: 'foreign-owner');
          }
        });

        f.db.db.createAggregateFunction(
          functionName: 'pr_fold_diag_noop',
          argumentCount: const AllowedArgumentCount(51),
          function: const _NoopFold(),
        );
        final evidence = <PatientReadQuery>[];
        final reader = PatientReadRepository(f.db, onQuery: evidence.add);
        reader.readCards(names: names, clinics: {clinic});
        final cardQuery = evidence.singleWhere(
          (q) => q.sql.contains('phone_groups'),
        );
        evidence.clear();
        final scope = f.scope();
        reader.readProfileSummary(scope);
        final profileQuery = evidence.singleWhere(
          (q) => q.sql.contains('summary_feed'),
        );

        final cases = [('cards', cardQuery), ('profileSummary', profileQuery)];
        for (final (operation, query) in cases) {
          expect(query.sql.split('pr_fold(').length - 1, 1);
          final noopSql = query.sql.replaceFirst(
            'pr_fold(',
            'pr_fold_diag_noop(',
          );
          final noopStatement = f.db.db.prepare(noopSql);
          try {
            // Warm both prepared variants before retaining samples.
            for (var i = 0; i < 2; i++) {
              selectPatientRead(f.db, query.sql, query.parameters);
              noopStatement.select(query.parameters);
              noopStatement.reset();
            }
            final actualUs = <int>[];
            final noopUs = <int>[];
            for (var i = 0; i < 10; i++) {
              void runActual() {
                final timer = Stopwatch()..start();
                selectPatientRead(f.db, query.sql, query.parameters);
                actualUs.add(timer.elapsedMicroseconds);
              }

              void runNoop() {
                final timer = Stopwatch()..start();
                noopStatement.select(query.parameters);
                timer.stop();
                noopStatement.reset();
                noopUs.add(timer.elapsedMicroseconds);
              }

              if (i.isEven) {
                runActual();
                runNoop();
              } else {
                runNoop();
                runActual();
              }
            }
            List<int> sorted(List<int> values) => [...values]..sort();
            Map<String, int> stats(List<int> values) {
              final s = sorted(values);
              return {'min': s.first, 'p50': s[4], 'p95': s[9], 'max': s.last};
            }

            final result = {
              'visits': visits,
              'operation': operation,
              'timing':
                  'main prepared SQL statement only; 10 alternating samples',
              'actualFoldRows': query.projectedRows,
              'actualFoldPayloadBytes': query.projectedBytes,
              'actualFold': stats(actualUs),
              'noopFoldSameSqlExpressions': stats(noopUs),
              'estimatedDartFoldBodyAndFinalizeUsP50':
                  stats(actualUs)['p50']! - stats(noopUs)['p50']!,
            };
            stdout.writeln('PHASE3_BREAKDOWN=${jsonEncode(result)}');
          } finally {
            noopStatement.close();
          }
        }
      },
      timeout: const Timeout(Duration(minutes: 10)),
    );
  }
}
