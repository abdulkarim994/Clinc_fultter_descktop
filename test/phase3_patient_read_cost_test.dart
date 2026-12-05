import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:dental_clinic_flutter/data/repositories/patient_read_repository.dart';
import 'support/phase3_patient_fixture.dart';

/// Environment and source-cardinality evidence only. Aggregate cost acceptance
/// lives in the explicit 100/1000/10000-visit performance probe.
void main() {
  test('selected root ids match parsed-name oracle without name-index scans', () {
    final fixture = Phase3PatientFixture();
    addTearDown(fixture.dispose);

    const name = Phase3PatientFixture.name;
    const selectedNames = [
      name,
      '812',
      'true',
      '[1, 2]',
      '{v: 1}',
      '\u{10ffff}',
    ];
    // Exercise the optional pre-JSON `name` column fallback explicitly. The
    // production schemas use JSON names, but historical/custom schemas may
    // retain this legacy column.
    fixture.db.execute('ALTER TABLE records ADD COLUMN name TEXT');
    fixture.insert('records', 'exact-root', {
      'id': 'exact-root',
      'name': name,
      'clinic': Phase3PatientFixture.clinic,
      'amount': 1,
    });
    fixture.insert('records', 'trimmed-root', {
      'id': 'trimmed-root',
      'name': '\u2009$name\u00a0',
      'clinic': Phase3PatientFixture.clinic,
      'amount': 2,
    });
    fixture.insert('records', 'numeric-name', {
      'id': 'numeric-name',
      'name': 812,
      'clinic': Phase3PatientFixture.clinic,
      'amount': 3,
    });
    fixture.insert('records', 'boolean-name', {
      'id': 'boolean-name',
      'name': true,
      'clinic': Phase3PatientFixture.clinic,
      'amount': 4,
    });
    for (final (id, value) in [
      ('array-name', [1, 2]),
      ('object-name', {'v': 1}),
      ('max-codepoint-trimmed-name', '\u{10ffff}\u2009'),
    ]) {
      fixture.insert('records', id, {
        'id': id,
        'name': value,
        'clinic': Phase3PatientFixture.clinic,
        'amount': 1,
      });
    }
    fixture.insert(
      'records',
      'null-json-name',
      {
        'id': 'null-json-name',
        'name': null,
        'clinic': Phase3PatientFixture.clinic,
        'amount': 5,
      },
      columns: {'patient_name': name, 'name': name},
    );
    fixture.insert(
      'records',
      'missing-json-name',
      {
        'id': 'missing-json-name',
        'clinic': Phase3PatientFixture.clinic,
        'amount': 6,
      },
      columns: {'patient_name': name, 'name': name},
    );
    fixture.insert(
      'records',
      'non-object-json-name',
      {
        'id': 'non-object-json-name',
        'clinic': Phase3PatientFixture.clinic,
        'amount': 8,
      },
      columns: {'patient_name': name, 'name': name},
    );
    fixture.db.execute(
      "UPDATE records SET data = '[]' WHERE id = 'non-object-json-name'",
    );
    fixture.insert('records', 'prefix-is-not-a-match', {
      'id': 'prefix-is-not-a-match',
      'name': '$name unrelated',
      'clinic': Phase3PatientFixture.clinic,
      'amount': 7,
    });
    fixture.insert('records', 'foreign-exact-root', {
      'id': 'foreign-exact-root',
      'name': name,
      'clinic': Phase3PatientFixture.clinic,
      'amount': 100,
    }, ownerUid: 'foreign-owner');
    fixture.insert('records', 'deleted-exact-root', {
      'id': 'deleted-exact-root',
      'name': name,
      'clinic': Phase3PatientFixture.clinic,
      'amount': 100,
    }, deleted: true);
    fixture.insert('prosthetics', 'trimmed-prosthetic-root', {
      'id': 'trimmed-prosthetic-root',
      'name': '\u00a0$name',
      'clinic': Phase3PatientFixture.clinic,
      'total': 1,
    });
    fixture.insert('debts', 'exact-debt-root', {
      'id': 'exact-debt-root',
      'name': name,
      'clinic': Phase3PatientFixture.clinic,
      'totalAmount': 1,
    });

    final queries = <PatientReadQuery>[];
    final cards = PatientReadRepository(
      fixture.db,
      onQuery: queries.add,
    ).readCards(names: selectedNames, clinics: {});
    final actualQuery = queries.singleWhere(
      (q) => q.sql.contains('phone_groups'),
    );
    const finalSelect =
        'SELECT c.*, p.phones, root_stats.root_stats, closure_stats.closure_stats';
    final finalSelectIndex = actualQuery.sql.lastIndexOf(finalSelect);
    expect(finalSelectIndex, isNonNegative);
    final rootIdsSql =
        '${actualQuery.sql.substring(0, finalSelectIndex)}'
        'SELECT kind, seq FROM root_ids ORDER BY kind, seq';
    final actualRootIds = <String>{};
    const tablesByKind = {0: 'records', 1: 'prosthetics', 2: 'debts'};
    for (final row in fixture.db.query(rootIdsSql, actualQuery.parameters)) {
      final kind = row['kind'] as int;
      final table = tablesByKind[kind]!;
      final id = fixture.db.query('SELECT id FROM $table WHERE rowid = ?', [
        row['seq'],
      ]).single['id'];
      actualRootIds.add('$kind:$id');
    }

    final wanted = {
      for (final value in selectedNames)
        if (value.trim().isNotEmpty) value.trim(),
    };
    final repos = [
      fixture.repos.records,
      fixture.repos.prosthetics,
      fixture.repos.debts,
    ];
    final expectedRootIds = <String>{};
    for (final (kind, repo) in repos.indexed) {
      for (final row in repo.getAll()) {
        final parsedName = '${row['name'] ?? ''}'.trim();
        if (wanted.contains(parsedName)) {
          expectedRootIds.add('$kind:${row['id']}');
        }
      }
    }
    expect(actualRootIds, expectedRootIds);
    Map<String, Object?> keyed(List<Map<String, Object?>> rows) => {
      for (final row in rows)
        '${row['name']}|${row['clinic']}|${row['identity']}': row,
    };
    expect(
      keyed(fixture.cardSnapshot(cards)),
      keyed(fixture.oracleCardSnapshot(fixture.oracleCards(selectedNames, {}))),
    );
    expect(actualRootIds, containsAll(['0:exact-root', '0:trimmed-root']));
    expect(actualRootIds, containsAll(['0:numeric-name', '0:boolean-name']));
    expect(
      actualRootIds,
      containsAll(['1:trimmed-prosthetic-root', '2:exact-debt-root']),
    );
    expect(
      actualRootIds,
      isNot(contains('0:null-json-name')),
      reason: 'Explicit JSON null wins over the legacy patient_name column.',
    );
    expect(actualRootIds, contains('0:missing-json-name'));
    expect(actualRootIds, contains('0:non-object-json-name'));
    expect(actualRootIds, isNot(contains('0:prefix-is-not-a-match')));
    expect(actualRootIds, isNot(contains('0:foreign-exact-root')));
    expect(actualRootIds, isNot(contains('0:deleted-exact-root')));

    final plan = fixture.db.query(
      'EXPLAIN QUERY PLAN ${actualQuery.sql}',
      actualQuery.parameters,
    );
    final planDetails = plan.map((row) => '${row['detail']}').toList();
    final scans = planDetails
        .where((detail) => detail.toUpperCase().contains('SCAN'))
        .toList();
    stdout.writeln('PHASE3_CANDIDATE_EXPLAIN_SCANS=${jsonEncode(scans)}');
    const nameIndexes = [
      'idx_records_jname',
      'idx_pros_jname',
      'idx_debts_jname',
    ];
    final nameIndexSteps = planDetails
        .where((detail) => nameIndexes.any(detail.contains))
        .toList();
    stdout.writeln(
      'PHASE3_CANDIDATE_NAME_INDEX_STEPS=${jsonEncode(nameIndexSteps)}',
    );
    expect(nameIndexSteps, isNotEmpty);
    expect(
      nameIndexSteps.where((detail) => detail.toUpperCase().contains('SCAN')),
      isEmpty,
      reason:
          'Every access to a candidate name index must be a bounded search.',
    );
    for (final index in nameIndexes) {
      expect(nameIndexSteps.any((detail) => detail.contains(index)), isTrue);
      expect(
        nameIndexSteps
            .where((detail) => detail.contains(index))
            .every((detail) => detail.toUpperCase().contains('SEARCH')),
        isTrue,
        reason: 'Expected $index to use a bounded SEARCH, not a full scan.',
      );
    }
  });

  test('root and typed closure counts honor owner and membership fences', () {
    final fixture = Phase3PatientFixture();
    addTearDown(fixture.dispose);
    fixture.seedExternalParent();
    fixture.insert('records', 'foreign-root', {
      'id': 'foreign-root',
      'name': Phase3PatientFixture.name,
      'clinic': Phase3PatientFixture.clinic,
      'phone': '0999',
      'amount': 999,
    }, ownerUid: 'foreign-owner');
    fixture.insert('records', 'deleted-root', {
      'id': 'deleted-root',
      'name': Phase3PatientFixture.name,
      'clinic': Phase3PatientFixture.clinic,
      'phone': '0888',
      'amount': 888,
    }, deleted: true);

    List<PatientReadQuery> run({required bool memberScoped}) {
      if (memberScoped) {
        fixture.db.execute('INSERT INTO sync_meta(key, value) VALUES (?, ?)', [
          'membership.cache',
          jsonEncode({
            'tenant_id': Phase3PatientFixture.owner,
            'role': 'clinic',
            'active': true,
            'clinics': [Phase3PatientFixture.clinic],
            'lease_days': 7,
          }),
        ]);
      }
      final evidence = <PatientReadQuery>[];
      final cards = PatientReadRepository(
        fixture.db,
        onQuery: evidence.add,
      ).readCards(names: [Phase3PatientFixture.name], clinics: {});
      expect(cards, isNotEmpty);
      return evidence;
    }

    final ownerWide = run(
      memberScoped: false,
    ).singleWhere((q) => q.sql.contains('root_stats'));
    expect(ownerWide.rootRows, 3);
    expect(ownerWide.closureRows, 4);

    final memberScoped = run(
      memberScoped: true,
    ).singleWhere((q) => q.sql.contains('root_stats'));
    expect(memberScoped.rootRows, 3);
    expect(memberScoped.closureRows, 3);
  });

  test(
    'oracle witness uses real encrypted SQLCipher and twenty selected names',
    () {
      final fixture = Phase3PatientFixture();
      addTearDown(fixture.dispose);
      fixture.seedExternalParent();
      final version = fixture.db.query('PRAGMA cipher_version');
      expect(version, isNotEmpty);
      expect('${version.single.values.single}', isNotEmpty);
      stdout.writeln('CIPHER_VERSION=$version');
      stdout.writeln(
        'SQLITE_VERSION=${fixture.db.query('SELECT sqlite_version()')}',
      );
      final names = fixture.repos.patients.clinicActivityPage(
        Phase3PatientFixture.clinic,
        limit: 20,
      );
      expect(names, hasLength(20));
      expect(names, contains(Phase3PatientFixture.name));
      expect(names, isNot(contains(Phase3PatientFixture.parentName)));
      expect(fixture.repos.records.getByBlobNames(names), hasLength(22));
      expect(fixture.repos.debts.getByBlobNames(names), isEmpty);
      expect(fixture.repos.debts.getById('outside-parent'), isNotNull);
      fixture.db.execute('PRAGMA wal_checkpoint(TRUNCATE)');
      final header = File(
        p.join(fixture.directory.path, 'synthetic.db'),
      ).openSync();
      try {
        expect(
          String.fromCharCodes(header.readSync(16)),
          isNot('SQLite format 3\u0000'),
        );
      } finally {
        header.closeSync();
      }
    },
  );
}
