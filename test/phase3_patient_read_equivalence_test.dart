import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/patient_read_repository.dart';
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart';
import 'package:dental_clinic_flutter/features/patients/orphan_groups.dart';
import 'package:dental_clinic_flutter/features/patients/patients_tab.dart';
import 'package:dental_clinic_flutter/features/patients/patient_read_adapters.dart';
import 'package:dental_clinic_flutter/features/patients/archive_store.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/phase3_patient_fixture.dart';

/// The named correction in spec §4.2 is characterized separately from aggregate
/// acceptance. Only the existing full-scope oracle is normative for new reads.
void main() {
  late Phase3PatientFixture fixture;
  late ProviderContainer container;

  setUp(() {
    fixture = Phase3PatientFixture();
    container = ProviderContainer(
      overrides: [reposProvider.overrideWithValue(fixture.repos)],
    );
  });
  tearDown(() {
    container.dispose();
    fixture.dispose();
  });

  List<ClinicPatientRow> actualDefaultPage() {
    final page = container.read(
      clinicPageRowsProvider((
        clinic: Phase3PatientFixture.clinic,
        offset: 0,
        limit: 20,
      )),
    );
    expect(page.totalNames, 20);
    return page.rows
        .where((r) => r.agg.name == Phase3PatientFixture.name)
        .toList();
  }

  test('named correction: old page is 10/20/30, normative scope is 40/20', () {
    fixture.seedExternalParent();
    final actual = actualDefaultPage();
    final expected = fixture.fullScopeOracle();
    stdout.writeln('DEFAULT_PAGE=${jsonEncode(fixture.snapshot(actual))}');
    stdout.writeln(
      'FULL_SCOPE_ORACLE=${jsonEncode(fixture.snapshot(expected))}',
    );
    fixture.printSqlEvidence();
    final actualPhone = actual
        .singleWhere((r) => r.agg.identity == 'p:911')
        .agg;
    final expectedPhone = expected
        .singleWhere((r) => r.agg.identity == 'p:911')
        .agg;
    expect(actualPhone.total.runtimeType, expectedPhone.total.runtimeType);
    expect(actual.map((r) => r.agg.total), [10.0, 20.0, 30.0]);
    expect(expected.map((r) => r.agg.total), [40.0, 20.0]);
    expect(actualPhone.total, 10.0);
    expect(expectedPhone.total, 40.0);
  });

  test(
    'lazy resolver preserves inherited identity for projected page roots',
    () {
      fixture.seedExternalParent();
      final recs = fixture.repos.records.getByBlobNames([
        Phase3PatientFixture.name,
      ]).cast<JMap>();
      final pros = fixture.repos.prosthetics.getByBlobNames([
        Phase3PatientFixture.name,
      ]).cast<JMap>();
      final debts = fixture.repos.debts.getByBlobNames([
        Phase3PatientFixture.name,
      ]).cast<JMap>();
      final resolver = LazyIdentityResolver(
        records: (id) => fixture.repos.records.getById(id),
        prosthetics: (id) => fixture.repos.prosthetics.getById(id),
        debts: (id) => fixture.repos.debts.getById(id),
      );
      final map = dropOrphanPatientGroups(
        buildPatientMap(
          recs,
          pros,
          debts,
          collectEntries: false,
          identityResolver: resolver,
        ),
        records: recs,
        prosthetics: pros,
        debts: debts,
        registeredNames: fixture.repos.patients.registeredAmong([
          Phase3PatientFixture.name,
        ]),
      );
      final actual = clinicPatients(
        Phase3PatientFixture.clinic,
        patientMap: map,
        records: recs,
        prosthetics: pros,
        debts: debts,
      ).where((row) => row.agg.name == Phase3PatientFixture.name).toList();

      expect(
        fixture.snapshot(actual),
        fixture.snapshot(fixture.fullScopeOracle()),
      );
      expect(resolver.fetchCount, greaterThan(0));
    },
  );

  test('aggregate cards preserve the legacy raw money', () {
    fixture.seedExternalParent();
    final cards = PatientReadRepository(fixture.db).readCards(
      names: [Phase3PatientFixture.name],
      clinics: {Phase3PatientFixture.clinic},
    );
    expect(cards, hasLength(2));
    final actual = cards.singleWhere((r) => r.identity == 'p:911');
    final expected = fixture
        .fullScopeOracle()
        .singleWhere((r) => r.agg.identity == 'p:911')
        .agg;
    expect(actual.totals.total, expected.total);
    expect(actual.totals.total.runtimeType, expected.total.runtimeType);
    expect(cards, hasLength(2));
    expect(
      fixture.cardSnapshot(cards),
      fixture.oracleCardSnapshot(fixture.fullScopeOracle()),
    );
  });

  test('profile aggregate preserves totals, analyses and treatment groups', () {
    fixture.repos.patients.upsert({
      'id': 'synthetic-target',
      'name': Phase3PatientFixture.name,
      'phone': '0999',
    });
    fixture.insert('records', 'visit', {
      'id': 'visit',
      'name': Phase3PatientFixture.name,
      'clinic': Phase3PatientFixture.clinic,
      'amount': 100,
      'phone': '0911',
    });
    fixture.insert('records', 'analysis', {
      'id': 'analysis',
      'name': Phase3PatientFixture.name,
      'clinic': Phase3PatientFixture.clinic,
      'amount': 5,
      'isAnalysis': true,
    });
    final scope = fixture.scope();
    final summary = fixture.repos.patientReads.readProfileSummary(scope);
    expect(summary.totals.total, 100);
    expect(fixture.summarySnapshot(summary), fixture.oracleProfile(scope));
  });

  void checkCards({
    List<String> names = const [Phase3PatientFixture.name],
    Set<String> clinics = const {},
    Set<String>? allowed,
  }) {
    final actual = fixture.repos.patientReads.readCards(
      names: names,
      clinics: clinics,
    );
    final expected = fixture.oracleCards(names, clinics, allowed: allowed);
    Map<String, Object?> keyed(List<Map<String, Object?>> rows) => {
      for (final r in rows) '${r['name']}|${r['clinic']}|${r['identity']}': r,
    };
    expect(
      keyed(fixture.cardSnapshot(actual)),
      keyed(fixture.oracleCardSnapshot(expected)),
    );
    final projected = readProjectedPatientCards(
      fixture.repos,
      names: names,
      clinics: clinics,
    );
    expect(
      keyed(fixture.oracleCardSnapshot(projected)),
      keyed(fixture.oracleCardSnapshot(expected)),
    );
    for (final c in actual) {
      expect(() => c.services.add('not mutable'), throwsUnsupportedError);
      expect(() => c.allPhones.add('not mutable'), throwsUnsupportedError);
    }
  }

  const name = Phase3PatientFixture.name, clinic = Phase3PatientFixture.clinic;
  void row(
    String table,
    String id,
    Map<String, Object?> values, {
    Map<String, Object?> columns = const {},
    String? owner,
    bool deleted = false,
  }) => fixture.insert(
    table,
    id,
    {'id': id, 'name': name, 'clinic': clinic, ...values},
    columns: columns,
    ownerUid: owner,
    deleted: deleted,
  );
  void checkProfile({String identity = ''}) {
    fixture.repos.patients.upsert({
      'id': 'synthetic-target',
      'name': name,
      'phone': '0999',
    });
    final scope = fixture.scope(identity: identity);
    final actual = fixture.repos.patientReads.readProfileSummary(scope);
    expect(fixture.summarySnapshot(actual), fixture.oracleProfile(scope));
    expect(() => actual.treatments.clear(), throwsUnsupportedError);
  }

  for (final value in [
    null,
    0,
    false,
    true,
    '',
    '0',
    '١٢٫٥',
    'invalid',
    [],
    {'v': 1},
  ]) {
    test(
      'JSON precedence, null/zero/text/boolean/object: ${jsonEncode(value)}',
      () {
        row(
          'records',
          'r',
          {
            'amount': value,
            'total': 7,
            'phone': '0911',
            'report': {
              'entries': [1],
            },
            'isDebt': false,
          },
          columns: {'amount': 991, '_mod': 5},
        );
        row('prosthetics', 'p', {
          'amount': value,
          'total': value,
          'phone2': '09-44',
        });
        row('debts', 'd', {
          'totalAmount': value,
          'total': 3,
          'paidAmount': value,
          'remaining': value,
          'type': 'prosthetic',
          'labValue': value,
          'labPaid': value,
        });
        checkCards();
        checkProfile();
      },
    );
  }

  test(
    'absent JSON money uses column; lexical dates and negative activity retain types',
    () {
      row(
        'records',
        'a',
        {
          'date': '1959-03-02',
          '_activityAt': -5,
          '_mod': -9,
          'report': [],
          'phone': '0911',
        },
        columns: {'amount': 0.125},
      );
      row('records', 'b', {
        'date': 'invalid',
        '_activityAt': 'Infinity',
        'report': {'entries': []},
      });
      checkCards();
      checkProfile();
    },
  );

  test('source-order fractional sums are not SQL SUM or rounded cents', () {
    for (final (i, value) in [1e16, 1.0, -1e16, 0.1, 0.2, 0.3].indexed) {
      row('records', 'r$i', {'amount': value, 'service': 'fraction'});
    }
    row('prosthetics', 'p', {'amount': 0.1, 'total': 0.1});
    row('debts', 'd', {'totalAmount': 0.2, 'paidAmount': 0.2});
    checkCards();
    checkProfile();
  });

  test(
    'first debt wins with typed numeric/string IDs and same IDs across tables',
    () {
      row('records', 'r', {
        'id': 17,
        'amount': 100,
        'isDebt': true,
        'service': 'debt',
      });
      row('records', 'collision', {'amount': 3, 'isDebt': 1});
      row('prosthetics', 'collision', {'total': 200, 'isDebt': true});
      row('debts', 'string', {'recordId': '17', 'paidAmount': 90});
      row('debts', 'first', {
        'recordId': 17,
        'paidAmount': 0.1,
        'remaining': 99.9,
      });
      row('debts', 'last', {'recordId': 17.0, 'paidAmount': 0.2});
      row('debts', 'pros', {
        'prostheticId': 'collision',
        'paidAmount': 40,
        'type': 'prosthetic',
      });
      row('records', 'payment', {
        'debtId': 'first',
        'isDebtPayment': true,
        'amount': 0.1,
      });
      checkCards();
      checkProfile();
    },
  );

  test('Unicode trim, raw-vs-trimmed badges and cross-clinic phone union', () {
    row('records', 'a', {
      'name': '\u00a0$name\u2009',
      'clinic': '\u2009$clinic\u00a0',
      'phone': '0911',
      'amount': 2,
    });
    row('records', 'b', {'phone': '0911', 'phone2': '09-22', 'amount': 1});
    row('records', 'c', {
      'clinic': 'Other clinic',
      'phone': '0911',
      'phone2': '09-33',
    });
    row('debts', 'd', {'name': ' $name ', 'remaining': 5});
    checkCards();
    checkProfile();
  });

  test(
    'first matching debt outside selected names remains a money dependency',
    () {
      row('records', 'outside-debt-visit', {
        'phone': '0911',
        'isDebt': true,
        'amount': 100,
      });
      row(
        'debts',
        'outside-first-debt',
        {
          'name': 'Outside selected names',
          'recordId': 'outside-debt-visit',
          'phone': '0911',
          'paidAmount': 7,
          'totalAmount': 100,
          'remaining': 93,
        },
        columns: {
          'patient_id': 'outside-registry',
          'patient_name': 'Outside selected names',
        },
      );
      row('debts', 'outside-later-debt', {
        'name': 'Outside selected names',
        'recordId': 'outside-debt-visit',
        'phone': '0911',
        'paidAmount': 99,
        'totalAmount': 100,
        'remaining': 1,
      });
      final expected = fixture.oracleCards([name], {});
      expect(expected.single.agg.total, 7);
      final queries = <PatientReadQuery>[];
      final actual = PatientReadRepository(
        fixture.db,
        onQuery: queries.add,
      ).readCards(names: [name], clinics: {});
      expect(
        fixture.cardSnapshot(actual),
        fixture.oracleCardSnapshot(expected),
      );

      final cardQuery = queries.singleWhere(
        (q) => q.sql.contains('phone_groups'),
      );
      final plan = fixture.db.query(
        'EXPLAIN QUERY PLAN ${cardQuery.sql}',
        cardQuery.parameters,
      );
      expect(
        plan.any(
          (r) => '${r['detail']}'.contains(
            'SEARCH d0 USING INDEX idx_debts_jrecord',
          ),
        ),
        isTrue,
        reason: 'The outside-name first-debt dependency must be indexed.',
      );
    },
  );

  test(
    'raw then minted then typed inherited links; cycle, self and precedence',
    () {
      row('records', 'a', {
        'phone': '0911',
        'patient_id': 'p:922:Name',
        'amount': 1,
      });
      row('records', 'b', {
        'patient_id': 'p:922:Name',
        'phone': '',
        'amount': 2,
      });
      row('records', 'c', {'debtId': 'parent', 'recordId': 'b', 'amount': 3});
      row('debts', 'parent', {
        'name': 'External',
        'clinic': 'Other',
        'recordId': 'a',
      });
      row('records', 'cycle-a', {
        'recordId': 'cycle-b',
        'analysisOf': 'a',
        'amount': 4,
      });
      row('records', 'cycle-b', {'recordId': 'cycle-a', 'amount': 5});
      row('records', 'self', {'recordId': 'self', 'amount': 6});
      row('debts', 'self', {'phone': '0999', 'name': 'External'});
      checkCards();
    },
  );

  test(
    'deleted/foreign parents do not resolve; orphan debt/payment and registration',
    () {
      row('records', 'a', {'phone': '0911', 'amount': 1});
      row('records', 'b', {'phone': '0922', 'amount': 2});
      row('records', 'c', {'debtId': 'foreign', 'amount': 3});
      row('records', 'd', {'debtId': 'deleted', 'amount': 4});
      row('debts', 'foreign', {'phone': '0911'}, owner: 'foreign-owner');
      row('debts', 'deleted', {'phone': '0922'}, deleted: true);
      row('debts', 'orphan', {'name': 'Orphan', 'totalAmount': 50});
      row('records', 'orphan-pay', {
        'name': 'Orphan pay',
        'isDebtPayment': true,
        'amount': 5,
      });
      checkCards(names: [name, 'Orphan', 'Orphan pay']);
      fixture.repos.patients.upsert({
        'id': 'orphan-registry',
        'name': 'Orphan',
      });
      checkCards(names: [name, 'Orphan', 'Orphan pay']);
      checkProfile(identity: 'none');
    },
  );

  test('archival old key is unsplit-only, new key isolates display phone', () {
    row('records', 'a', {'phone': '0911', 'amount': 1});
    row('records', 'b', {'phone': '0922', 'amount': 2});
    final archive = PatientArchiveStore(fixture.repos.settings);
    archive.archive(name, clinic);
    checkCards();
    archive.archive(name, clinic, '0911');
    checkCards();
  });

  test(
    'membership restricts both parents and selection, even with empty clinics',
    () {
      fixture.seedExternalParent();
      fixture.db.execute('INSERT INTO sync_meta(key, value) VALUES (?, ?)', [
        'membership.cache',
        jsonEncode({
          'tenant_id': Phase3PatientFixture.owner,
          'role': 'clinic',
          'active': true,
          'clinics': [clinic],
          'lease_days': 7,
        }),
      ]);
      checkCards(allowed: {clinic});
      expect(
        fixture.repos.patientReads.readCards(
          names: [name],
          clinics: {Phase3PatientFixture.parentClinic},
        ),
        isEmpty,
      );
    },
  );

  test(
    'scope rejects DB, owner, revision, deleted registry and mismatched name',
    () {
      fixture.repos.patients.upsert({'id': 'synthetic-target', 'name': name});
      final scope = fixture.scope();
      fixture.db.execute(
        "UPDATE patients SET name = 'Changed' WHERE id = 'synthetic-target'",
      );
      expect(
        () => fixture.repos.patientReads.readProfileSummary(scope),
        throwsStateError,
      );
      fixture.db.setOwnerUid('foreign-owner');
      expect(
        () => fixture.repos.patientReads.readProfileSummary(scope),
        throwsStateError,
      );
      fixture.db.setOwnerUid(Phase3PatientFixture.owner);
      final wrong = fixture.scope();
      expect(
        () => fixture.repos.patientReads.readProfileSummary(wrong),
        throwsStateError,
      );
    },
  );

  test('same-name parent control agrees across the two existing paths', () {
    fixture.seedExternalParent(parentHasSelectedName: true);
    final actual = actualDefaultPage();
    final expected = fixture.fullScopeOracle();
    expect(fixture.snapshot(actual), fixture.snapshot(expected));
    expect(actual, hasLength(2));
    expect(actual.singleWhere((r) => r.agg.identity == 'p:911').agg.total, 40);
  });

  test('exact-ID aliases do not create unrelated treatment entries', () {
    row('records', 'own', {'amount': 10, 'service': 'own'});
    row('records', 'alias', {
      'name': 'Different alias',
      'amount': 100,
      'service': 'unrelated',
    });
    row('prosthetics', 'alias-pros', {'name': 'Different alias', 'total': 200});
    checkCards(names: [name, 'Different alias']);
    checkProfile();
  });

  test(
    'exact normalized ID keeps stored financial name and raw treatment name distinct',
    () {
      const stored = 'ادريس', raw = 'إدريس', pid = 'n:ادريس';
      fixture.repos.patients.upsert({
        'id': pid,
        'name': stored,
        'phone': '0999',
      });
      row(
        'records',
        'stored-name',
        {'name': stored, 'amount': 10},
        columns: {'patient_id': pid, 'patient_name': stored},
      );
      row(
        'records',
        'alias-column',
        {'name': stored, 'amount': 20},
        columns: {'patient_id': 'old-id', 'patient_name': stored},
      );
      row(
        'prosthetics',
        'stored-pros',
        {'name': stored, 'total': 30},
        columns: {'patient_id': pid, 'patient_name': stored},
      );
      final scope = fixture.scope(patientId: pid, patientName: raw);
      expect(
        fixture.summarySnapshot(
          fixture.repos.patientReads.readProfileSummary(scope),
        ),
        fixture.oracleProfile(scope),
      );
    },
  );

  test(
    'profile preserves second legacy identity filter with outside-name parent',
    () {
      row('records', 'a', {'phone': '0911', 'amount': 1});
      row('records', 'b', {'phone': '0922', 'amount': 2});
      row('records', 'child', {'debtId': 'outside', 'amount': 3});
      row(
        'debts',
        'outside',
        {'name': 'Outside', 'clinic': 'Outside clinic', 'phone': '0911'},
        columns: {'patient_id': 'outside', 'patient_name': 'Outside'},
      );
      checkProfile(identity: 'p:911');
    },
  );

  test(
    'cycle root reentry preserves legacy branch priority across typed links',
    () {
      row('records', 'root', {
        'debtId': 'cycle-parent',
        'recordId': 'second',
        'amount': 1,
      });
      row('debts', 'cycle-parent', {
        'name': 'Outside',
        'recordId': 'root',
        'prostheticId': 'third',
      });
      row('records', 'second', {'phone': '0922', 'amount': 2});
      row('prosthetics', 'third', {'phone': '0911', 'amount': 3, 'total': 3});
      checkCards();
    },
  );

  test(
    'null and empty parsed IDs match only corresponding first typed debts',
    () {
      row('records', 'null-id', {'id': null, 'isDebt': true, 'amount': 100});
      row('records', 'empty-id', {'id': '', 'isDebt': true, 'amount': 200});
      row('debts', 'null-debt', {'recordId': null, 'paidAmount': 3});
      row('debts', 'empty-debt', {'recordId': '', 'paidAmount': 4});
      checkCards();
      checkProfile();
    },
  );

  test('large integer debt keys do not collide through double conversion', () {
    row('records', 'large', {
      'id': 9007199254740993,
      'amount': 100,
      'isDebt': true,
    });
    row('debts', 'neighbor', {'recordId': 9007199254740992, 'paidAmount': 3});
    row('debts', 'exact', {'recordId': 9007199254740993, 'paidAmount': 4});
    checkCards();
    checkProfile();
  });

  test(
    'legacy null-owner rows stay eligible without admitting foreign-owner rows',
    () {
      row(
        'records',
        'legacy-owner',
        {'phone': '0911', 'amount': 5},
        columns: {'owner_uid': null},
      );
      row('records', 'foreign-owner', {
        'phone': '0911',
        'amount': 500,
      }, owner: 'foreign-owner');
      checkCards();
      checkProfile();
    },
  );

  test(
    'none identity retains secondary phone union without assigning identity',
    () {
      row('records', 'a', {'phone': '0911', 'amount': 1});
      row('records', 'b', {'phone': '0922', 'amount': 2});
      row('records', 'none', {'phone2': '09-33', 'amount': 3});
      checkCards();
      checkProfile(identity: 'none');
    },
  );

  test(
    'explicit report hints override nested payload using legacy truthiness',
    () {
      for (final (i, hint) in [false, 0, '', null, true, [], {}].indexed) {
        row('records', 'report-$i', {
          'name': '$name $i',
          '_hasReport': hint,
          'report': {
            'entries': [1],
          },
          'amount': 1,
        });
      }
      checkCards(names: [for (var i = 0; i < 7; i++) '$name $i']);
    },
  );

  test('empty profile is valid and registry-only null header is sanitized', () {
    fixture.repos.patients.upsert({
      'id': 'synthetic-target',
      'name': name,
      'phone': 'null',
    });
    final scope = fixture.scope();
    expect(
      fixture.summarySnapshot(
        fixture.repos.patientReads.readProfileSummary(scope),
      ),
      fixture.oracleProfile(scope),
    );
  });

  test(
    'literal null visit phone follows raw legacy header instead of registry sanitization',
    () {
      row('records', 'literal-null', {'phone': 'null', 'amount': 5});
      checkProfile();
    },
  );

  test(
    'member profile uses only permitted rows and rejects another clinic',
    () {
      row('records', 'own-clinic', {'phone': '0911', 'amount': 5});
      row('records', 'outside-clinic', {
        'clinic': 'Other',
        'phone': '0922',
        'amount': 500,
      });
      fixture.repos.patients.upsert({'id': 'synthetic-target', 'name': name});
      fixture.db.execute('INSERT INTO sync_meta(key, value) VALUES (?, ?)', [
        'membership.cache',
        jsonEncode({
          'tenant_id': Phase3PatientFixture.owner,
          'role': 'clinic',
          'active': true,
          'clinics': [clinic],
          'lease_days': 7,
        }),
      ]);
      final scope = fixture.scope(identity: 'p:911');
      expect(
        fixture.summarySnapshot(
          fixture.repos.patientReads.readProfileSummary(scope),
        ),
        fixture.oracleProfile(scope, allowed: {clinic}),
      );
      expect(
        () => fixture.repos.patientReads.readProfileSummary(
          fixture.scope(patientClinic: 'Other'),
        ),
        throwsStateError,
      );
    },
  );

  test(
    'foreign database, deleted registry, revoked and expired lease are rejected',
    () {
      fixture.repos.patients.upsert({'id': 'synthetic-target', 'name': name});
      final other = Phase3PatientFixture();
      try {
        expect(
          () => other.repos.patientReads.readProfileSummary(fixture.scope()),
          throwsStateError,
        );
      } finally {
        other.dispose();
      }
      fixture.db.execute(
        "UPDATE patients SET _deleted = 1 WHERE id = 'synthetic-target'",
      );
      expect(
        () => fixture.repos.patientReads.readProfileSummary(fixture.scope()),
        throwsStateError,
      );
      fixture.db.execute(
        "INSERT INTO sync_meta(key, value) VALUES ('membership.revoked', '1')",
      );
      expect(
        () => fixture.repos.patientReads.readCards(names: [name], clinics: {}),
        throwsStateError,
      );
      fixture.db.execute(
        "DELETE FROM sync_meta WHERE key = 'membership.revoked'",
      );
      fixture.db.execute('INSERT INTO sync_meta(key, value) VALUES (?, ?)', [
        'membership.cache',
        jsonEncode({
          'tenant_id': Phase3PatientFixture.owner,
          'role': 'clinic',
          'active': true,
          'clinics': [clinic],
          'lease_days': 1,
          'last_renewed_at': '2020-01-01T00:00:00Z',
        }),
      ]);
      expect(
        () => fixture.repos.patientReads.readCards(names: [name], clinics: {}),
        throwsStateError,
      );
    },
  );

  test(
    'aggregate reads persist no writes and DTOs carry no history payload',
    () {
      row('records', 'a', {
        'amount': 5,
        'report': {
          'entries': [1],
        },
        'notes': 'raw-only',
      });
      fixture.repos.patients.upsert({'id': 'synthetic-target', 'name': name});
      final scope = fixture.scope();
      final before = fixture.db.queryFirst('SELECT total_changes() AS n')!['n'];
      final cards = fixture.repos.patientReads.readCards(
        names: [name],
        clinics: {},
      );
      final summary = fixture.repos.patientReads.readProfileSummary(scope);
      expect(
        fixture.db.queryFirst('SELECT total_changes() AS n')!['n'],
        before,
      );
      expect(() => (cards.single as dynamic).entries, throwsNoSuchMethodError);
      expect(() => (summary as dynamic).records, throwsNoSuchMethodError);
      for (final path in ['lib/data/repositories/patient_read_models.dart']) {
        final model = File(path).readAsStringSync();
        expect(model, isNot(contains('package:flutter')));
        expect(model, isNot(contains('/features/')));
        // Aggregate DTOs cannot carry raw history. Visit pages and contexts
        // intentionally carry bounded rows under the Slice 4 contract, so this
        // restriction applies to each aggregate class, not the shared file.
        for (final name in [
          'PatientReadScope',
          'PatientReadTotals',
          'PatientCardRead',
          'PatientTreatmentSummary',
          'PatientProfileSummary',
        ]) {
          final start = model.indexOf('class $name {');
          expect(start, isNonNegative, reason: '$name must remain guarded');
          final nextClass = model.indexOf('\nclass ', start + 1);
          final aggregate = model.substring(
            start,
            nextClass < 0 ? model.length : nextClass,
          );
          expect(aggregate, isNot(contains('List<Row>')), reason: name);
          expect(aggregate, isNot(contains('Map<String')), reason: name);
        }
      }
    },
  );

  test(
    'current JSON expression indexes reject malformed storage, parser keeps columns',
    () {
      row('records', 'malformed', {'amount': 99}, columns: {'amount': 17.25});
      expect(
        () => fixture.db.execute(
          "UPDATE records SET data = '{malformed' WHERE id = 'malformed'",
        ),
        throwsA(predicate((e) => '$e'.contains('malformed JSON'))),
      );
      expect(
        parseRowData({
          'id': 'malformed',
          'amount': 17.25,
          'data': '{malformed',
        })!['amount'],
        17.25,
      );
      // Valid non-object JSON is storable and follows the same column fallback.
      fixture.db.execute(
        "UPDATE records SET data = '[]' WHERE id = 'malformed'",
      );
      expect(fixture.repos.records.getById('malformed')!['amount'], 17.25);
      checkCards();
      checkProfile();
    },
  );

  test(
    'malformed JSON parser preserves columns rather than throwing or zeroing',
    () {
      final actual = parseRowData({
        'id': 'synthetic-parser-witness',
        'amount': 17.25,
        '_deleted': 0,
        'data': '{malformed',
      })!;
      expect(actual['amount'], 17.25);
      expect(actual['data'], '{malformed');
      expect(actual.containsKey('_deleted'), isFalse);
      expect(recordAmount(actual), 17.25);
    },
  );
}
