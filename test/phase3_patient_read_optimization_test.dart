import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/patient_read_repository.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/phase3_patient_fixture.dart';

void main() {
  test(
    'page readers do not install card-only indexes as an opening side effect',
    () {
      final f = Phase3PatientFixture();
      addTearDown(f.dispose);
      f.repos.patients.upsert({
        'id': 'synthetic-target',
        'name': Phase3PatientFixture.name,
      });
      final reader = PatientReadRepository(f.db);
      reader.readVisitPage(f.scope());
      expect(
        f.db.query(
          "SELECT name FROM sqlite_master WHERE type = 'index' AND name LIKE '%jname_read'",
        ),
        isEmpty,
      );
      reader.readCards(names: [Phase3PatientFixture.name], clinics: {});
      expect(
        f.db.query(
          "SELECT name FROM sqlite_master WHERE type = 'index' AND name LIKE '%jname_read'",
        ),
        hasLength(3),
      );
    },
  );

  test(
    'covering root indexes install on an existing database without changing rows',
    () {
      final f = Phase3PatientFixture();
      addTearDown(f.dispose);
      f.insert('records', 'existing-optimization-row', {
        'id': 'existing-optimization-row',
        'name': Phase3PatientFixture.name,
        'clinic': Phase3PatientFixture.clinic,
        'amount': 7.125,
      });
      for (final index in [
        'idx_records_jname_read',
        'idx_pros_jname_read',
        'idx_debts_jname_read',
      ]) {
        f.db.execute('DROP INDEX IF EXISTS $index');
      }
      final before = f.db.query('SELECT * FROM records');
      final existing = LocalDb.open(
        '${f.directory.path}/synthetic.db',
        encryptionKey: 'c' * 64,
      );
      addTearDown(existing.close);
      existing.setOwnerUid(Phase3PatientFixture.owner);
      final reader = PatientReadRepository(existing);
      final cards = reader.readCards(
        names: [Phase3PatientFixture.name],
        clinics: {},
      );
      expect(existing.query('SELECT * FROM records'), before);
      expect(
        existing.query(
          "SELECT name FROM sqlite_master WHERE type = 'index' AND name IN ('idx_records_jname_read', 'idx_pros_jname_read', 'idx_debts_jname_read')",
        ),
        hasLength(3),
      );
      expect(cards.single.totals.total, 7.125);
    },
  );

  test('ordinary name roots never read history data pages for eligibility', () {
    final f = Phase3PatientFixture();
    addTearDown(f.dispose);
    for (final (table, id, name) in [
      ('records', 'optimization-exact', Phase3PatientFixture.name),
      (
        'prosthetics',
        'optimization-trim',
        '\u2009${Phase3PatientFixture.name}\u00a0',
      ),
      ('debts', 'optimization-debt', Phase3PatientFixture.name),
    ]) {
      f.insert(table, id, {
        'id': id,
        'name': name,
        'clinic': Phase3PatientFixture.clinic,
        'amount': 0.125,
        'total': 0.125,
        'report': {
          'entries': [
            {'notes': 'large synthetic payload ' * 2000},
          ],
        },
      });
    }
    final evidence = <PatientReadQuery>[];
    final reader = PatientReadRepository(f.db, onQuery: evidence.add);
    final cards = reader.readCards(
      names: [Phase3PatientFixture.name],
      clinics: {},
    );
    expect(
      f.cardSnapshot(cards),
      f.oracleCardSnapshot(f.oracleCards([Phase3PatientFixture.name], {})),
    );
    final query = evidence.singleWhere((q) => q.sql.contains('phone_groups'));
    final end = query.sql.lastIndexOf(
      'SELECT c.*, p.phones, root_stats.root_stats, closure_stats.closure_stats',
    );
    final sql = '${query.sql.substring(0, end)}SELECT kind, seq FROM root_ids';
    final vm = f.db.query('EXPLAIN $sql', query.parameters);
    final dataByRootPage = <int, int>{};
    for (final table in ['records', 'prosthetics', 'debts']) {
      final page =
          f.db.query(
                'SELECT rootpage FROM sqlite_master WHERE type = ? AND name = ?',
                ['table', table],
              ).single['rootpage']
              as int;
      final data =
          f.db
                  .query('PRAGMA table_info($table)')
                  .singleWhere((r) => r['name'] == 'data')['cid']
              as int;
      dataByRootPage[page] = data;
    }
    final sourceCursors = <int, int>{
      for (final op in vm)
        if (op['opcode'] == 'OpenRead' && dataByRootPage.containsKey(op['p2']))
          op['p1'] as int: dataByRootPage[op['p2']]!,
    };
    expect(
      vm.where(
        (op) => op['opcode'] == 'Column' && sourceCursors[op['p1']] == op['p2'],
      ),
      isEmpty,
      reason:
          'Root identity/owner filtering must use covering name metadata, not parse full report JSON twice.',
    );
  });
}
