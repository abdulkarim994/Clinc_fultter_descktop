import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/data/db/patient_read_functions.dart';
import 'package:dental_clinic_flutter/data/repositories/patient_read_repository.dart';
import 'package:dental_clinic_flutter/features/patients/orphan_groups.dart';
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/phase3_patient_fixture.dart';

// Diagnostic only. Acceptance remains the unchanged ten-sample, three-scale
// phase3_patient_read_probe.dart; these stage timings never authorize UI wiring.
void main() {
  for (final count in [100, 1000]) {
    test(
      'corrective SQL stage diagnostic $count',
      () {
        final f = Phase3PatientFixture();
        addTearDown(f.dispose);
        final report = {
          'entries': [
            for (var i = 0; i < 80; i++)
              {'tooth': i, 'notes': 'synthetic large report payload ' * 20},
          ],
        };
        final names = [
          Phase3PatientFixture.name,
          for (var i = 1; i < 20; i++) 'Synthetic scale $i',
        ];
        f.db.transaction(() {
          f.repos.patients.upsert({
            'id': 'synthetic-target',
            'name': names.first,
          });
          for (var i = 0; i < count + 19; i++) {
            final id = 'corrective-$i';
            final name = i < count ? names.first : names[i - count + 1];
            f.insert(
              'records',
              id,
              {
                'id': id,
                'name': name,
                'clinic': Phase3PatientFixture.clinic,
                'phone': '0911',
                'amount': (i % 97) + 0.125,
                'date': '2026-12-05',
                'service': 'Synthetic service',
                'isDebt': i % 15 == 0,
                'report': report,
                'notes': 'not projected' * 50,
              },
              columns: {'patient_id': 'synthetic-target'},
            );
            if (i % 15 == 0) {
              f.insert('debts', 'corrective-debt-$i', {
                'id': 'corrective-debt-$i',
                'name': name,
                'clinic': Phase3PatientFixture.clinic,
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
              'clinic': Phase3PatientFixture.clinic,
              'amount': 99999,
              'report': report,
            }, ownerUid: 'foreign-owner');
          }
        });
        final evidence = <PatientReadQuery>[];
        final reader = PatientReadRepository(f.db, onQuery: evidence.add);
        final cards = reader.readCards(
          names: names,
          clinics: {Phase3PatientFixture.clinic},
        );
        expect(
          f.cardSnapshot(cards),
          f.oracleCardSnapshot(
            f.oracleCards(names, {Phase3PatientFixture.clinic}),
          ),
        );
        final query = evidence.singleWhere(
          (q) => q.sql.contains('phone_groups'),
        );
        final end = query.sql.lastIndexOf(
          'SELECT c.*, p.phones, root_stats.root_stats, closure_stats.closure_stats',
        );
        final prefix = query.sql.substring(0, end);
        final stages = <String, String>{
          'roots': 'SELECT count(*) n FROM root_ids',
          'closure': 'SELECT count(*) n FROM closure',
          'source': 'SELECT sum(length(payload)) n FROM source',
          'metadata':
              'SELECT sum(length(nm || cl || text_id || own || coalesce(id_key,\'\') || coalesce(record_key,\'\') || coalesce(pros_key,\'\') || debtId || recordId || prostheticId || analysisOf)) n FROM metadata',
          'resolved': 'SELECT sum(length(iph)) n FROM resolved',
          'feed': 'SELECT sum(length(payload)) n FROM feed',
          'complete': query.sql.substring(end),
        };
        for (final entry in stages.entries) {
          final sql = '$prefix${entry.value}';
          final values = <int>[];
          selectPatientRead(f.db, sql, query.parameters);
          for (var i = 0; i < 3; i++) {
            final timer = Stopwatch()..start();
            selectPatientRead(f.db, sql, query.parameters);
            values.add(timer.elapsedMicroseconds);
          }
          stdout.writeln(
            'CORRECTIVE_STAGE=${jsonEncode({'count': count, 'stage': entry.key, 'us': values})}',
          );
        }
        final oldIndexSql = query.sql
            .replaceAll('idx_records_jname_read', 'idx_records_jname')
            .replaceAll('idx_pros_jname_read', 'idx_pros_jname')
            .replaceAll('idx_debts_jname_read', 'idx_debts_jname');
        for (final (label, sql) in [
          (
            'oldIndexRoots',
            '${oldIndexSql.substring(0, oldIndexSql.lastIndexOf('SELECT c.*, p.phones, root_stats.root_stats, closure_stats.closure_stats'))}SELECT count(*) n FROM root_ids',
          ),
          ('oldIndexComplete', oldIndexSql),
        ]) {
          selectPatientRead(f.db, sql, query.parameters);
          final values = <int>[];
          for (var i = 0; i < 3; i++) {
            final timer = Stopwatch()..start();
            final rows = selectPatientRead(f.db, sql, query.parameters);
            values.add(timer.elapsedMicroseconds);
            if (label == 'oldIndexComplete') {
              expect(
                jsonEncode(rows),
                jsonEncode(
                  selectPatientRead(f.db, query.sql, query.parameters),
                ),
              );
            }
          }
          stdout.writeln(
            'CORRECTIVE_VARIANT=${jsonEncode({'count': count, 'variant': label, 'us': values})}',
          );
        }
        void legacyCards() {
          final r = f.repos.records.getByBlobNames(names);
          final p = f.repos.prosthetics.getByBlobNames(names);
          final d = f.repos.debts.getByBlobNames(names);
          clinicPatients(
            Phase3PatientFixture.clinic,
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

        final production = PatientReadRepository(f.db);
        final scope = f.scope();
        final operations = <String, void Function()>{
          'legacyCards': legacyCards,
          'candidateCards': () => production.readCards(
            names: names,
            clinics: {Phase3PatientFixture.clinic},
          ),
          'legacyProfile': () => f.optimizedProfile(scope),
          'candidateProfile': () => production.readProfileSummary(scope),
        };
        for (final run in operations.values) {
          run();
        }
        for (var i = 0; i < 3; i++) {
          final values = <String, int>{};
          final entries = i.isEven
              ? operations.entries
              : operations.entries.toList().reversed;
          for (final entry in entries) {
            final timer = Stopwatch()..start();
            entry.value();
            values[entry.key] = timer.elapsedMicroseconds;
          }
          stdout.writeln(
            'CORRECTIVE_END_TO_END=${jsonEncode({'count': count, 'sample': i, 'diagnosticOnly': true, 'us': values})}',
          );
        }
      },
      timeout: const Timeout(Duration(minutes: 5)),
    );
  }
}
