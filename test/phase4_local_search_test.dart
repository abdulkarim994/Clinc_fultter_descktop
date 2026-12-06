import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/patient_search_repository.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:flutter_test/flutter_test.dart';

import 'perf/m222_counting_db.dart';

class _SearchCountingDb extends CountingDb {
  _SearchCountingDb(super.inner);

  final projectedColumns = <Set<String>>[];

  @override
  List<Row> query(String sql, [List<Object?> params = const []]) {
    final rows = super.query(sql, params);
    projectedColumns.addAll(rows.map((r) => r.keys.toSet()));
    return rows;
  }

  @override
  void reset() {
    super.reset();
    projectedColumns.clear();
  }
}

void main() {
  late LocalDb raw;
  late _SearchCountingDb db;
  late Repositories repos;
  late LocalPatientSearchRepository search;

  setUp(() {
    raw = LocalDb.open(':memory:');
    raw.setOwnerUid('owner');
    db = _SearchCountingDb(raw);
    repos = Repositories(db);
    search = LocalPatientSearchRepository(repos);
  });
  tearDown(() => raw.close());

  void patient(
    String id, {
    String name = 'أحمد علي',
    String? phone,
    String? code,
    String? clinic = 'A',
    String? owner = 'owner',
    String? data,
    int deleted = 0,
  }) {
    raw.execute(
      'INSERT INTO patients '
      '(id,name,phone,file_code,clinic_id,owner_uid,data,_deleted) '
      'VALUES (?,?,?,?,?,?,?,?)',
      [id, name, phone, code, clinic, owner, data, deleted],
    );
  }

  List<String> ids(PatientSearchResult page) {
    expect(page.ok, isTrue, reason: page.detail);
    return page.rows.map((r) => r.id).toList();
  }

  test('45 registry-only same-name IDs page 20/20/5 in total ID order', () {
    final expected = [
      for (var i = 0; i < 45; i++) 'pid-${i.toString().padLeft(3, '0')}',
    ];
    for (final id in expected.reversed) {
      patient(
        id,
        name: int.parse(id.substring(4)).isEven ? 'أَحمد  علي' : 'احمد علي',
      );
    }
    final actual = <String>[];
    PatientSearchCursor? cursor;
    final sizes = <int>[];
    for (var page = 0; page < 3; page++) {
      db.reset();
      final result = search.searchPage('احمد علي', after: cursor);
      final pageIds = ids(result);
      expect(db.rowsRead, lessThanOrEqualTo(21));
      expect(db.writes, 0);
      final visible = result.rows.take(20).toList();
      sizes.add(visible.length);
      actual.addAll(pageIds.take(20));
      final last = visible.last;
      cursor = PatientSearchCursor(
        bucket: last.bucket,
        sortKey: last.sortKey,
        id: last.id,
      );
      expect(result.rows.length > 20, page < 2);
    }
    expect(sizes, [20, 20, 5]);
    expect(actual, expected);
    expect(ids(search.searchPage('احمد علي', after: cursor)), isEmpty);
  });

  test(
    'owner and effective clinic eligibility happen before limit, without a candidate cap',
    () {
      for (var i = 0; i < 650; i++) {
        patient('a-$i', clinic: 'B', owner: i.isEven ? 'foreign' : 'owner');
      }
      patient('z-home', clinic: 'A');
      patient('z-legacy', clinic: 'A', owner: null);
      patient('z-shared', clinic: 'B');
      patient('z-wrong-owner-link', clinic: 'B');
      patient('z-deleted-link', clinic: 'B');
      raw.execute(
        'INSERT INTO records (id,patient_id,clinic,owner_uid,_deleted) VALUES (?,?,?,?,?)',
        ['link', 'z-shared', 'A', 'owner', 0],
      );
      raw.execute(
        'INSERT INTO records (id,patient_id,clinic,owner_uid,_deleted) VALUES (?,?,?,?,?)',
        ['foreign-link', 'z-wrong-owner-link', 'A', 'foreign', 0],
      );
      raw.execute(
        'INSERT INTO records (id,patient_id,clinic,owner_uid,_deleted) VALUES (?,?,?,?,?)',
        ['deleted-link', 'z-deleted-link', 'A', 'owner', 1],
      );
      final page = search.searchPage('احمد', limit: 3, allowedClinics: {'A'});
      expect(ids(page), ['z-home', 'z-legacy', 'z-shared']);
      expect(page.rows.map((r) => r.clinicId), everyElement('A'));
      expect(
        ids(search.searchPage('احمد', clinic: 'A', allowedClinics: {'B'})),
        isEmpty,
      );
      expect(ids(search.searchPage('احمد', allowedClinics: {})), isEmpty);
      raw.setOwnerUid(null);
      expect(ids(search.searchPage('احمد', limit: 50)), hasLength(50));
    },
  );

  test(
    'Unicode/formatted primary and secondary phones survive malformed JSON without writes',
    () {
      patient('p1', phone: '(091) 234.567/8');
      patient('p2', phone: '+۲۱۸\t۹۱ ۲۳۴/۵۶۷۸');
      patient('p3', phone: '٠٩١٢٣٤٥٦٧٨');
      patient('p4', data: '{"phone2":"+218 (91) 234.567/8"}');
      patient('p5', data: '{"phone2":912345678}');
      patient('bad', phone: '000', data: '{');
      patient('null', data: '{"phone2":null}');
      patient('array', data: '[912345678]');
      patient('object', data: '{"phone2":{"number":"912345678"}}');
      final before = raw.query(
        'SELECT id,phone,data FROM patients ORDER BY id',
      );
      for (final q in [
        '0912345678',
        '٠٩١٢٣٤٥٦٧٨',
        '۰۹۱۲۳۴۵۶۷۸',
        '+218 (91) 234.567/8',
      ]) {
        expect(ids(search.searchPage(q)), ['p1', 'p2', 'p3', 'p4', 'p5']);
      }
      expect(
        repos.patients.searchPhoneHits('٠٩١٢٣٤٥٦٧٨')!.map((r) => r.id).toSet(),
        {'p1', 'p2', 'p3', 'p4', 'p5'},
      );
      expect(
        raw.query('SELECT id,phone,data FROM patients ORDER BY id'),
        before,
      );
      expect(db.writes, 0);
    },
  );

  test(
    'file prefixes fold digits locally and preserve exact row/code association',
    () {
      patient('a', code: '150AB');
      patient('b', code: '260CD');
      patient('c', code: '150AB');
      patient('d', code: '۱۵۰AC');
      for (final q in ['150a', '١٥٠a', '۱۵۰a']) {
        final page = search.searchPage(q);
        expect(ids(page), ['a', 'c', 'd']);
        expect(page.rows.map((r) => r.fileCode), ['150AB', '150AB', '۱۵۰AC']);
      }
      expect(ids(search.searchPage('150AB')), ['a', 'c']);
      expect(repos.patients.byFileCodePrefix('١٥٠a').map((r) => r['id']), [
        'a',
        'c',
        'd',
      ]);
      expect(repos.patients.byFileCodePrefix(r'150\'), isEmpty);
      expect(repos.patients.byFileCodePrefix('150%'), isEmpty);
    },
  );

  test(
    'short and missing-trigram normalized lookup retains every namesake',
    () {
      patient('a', name: 'أَد');
      patient('b', name: 'اد');
      patient('c', name: 'أحمد${' ' * 33}علي');
      patient('d', name: 'احمد علي');
      patient('foreign', name: 'أَد', owner: 'other');
      expect(
        repos.patients.registryByNormName('اد').map((r) => r['id']).toSet(),
        {'a', 'b'},
      );
      raw.execute('DROP TABLE patients_tri');
      expect(ids(search.searchPage('اد')), ['a', 'b']);
      expect(
        repos.patients
            .registryByNormName('احمد علي')
            .map((r) => r['id'])
            .toSet(),
        {'c', 'd'},
      );
      expect(ids(search.searchPage('احمد علي')), ['c', 'd']);
    },
  );

  test(
    'exact/prefix/contains/similar ordering has cursor-safe IDs and no similarity cap',
    () {
      patient('exact', name: 'abcdef');
      patient('prefix', name: 'abcdef long');
      patient('contains', name: 'xabcdef');
      for (var i = 0; i < 205; i++) {
        patient('similar-${i.toString().padLeft(3, '0')}', name: 'abcdeg');
      }
      final all = <PatientSearchRow>[];
      PatientSearchCursor? cursor;
      while (true) {
        final page = search.searchPage('abcdef', after: cursor, limit: 50);
        ids(page);
        all.addAll(page.rows);
        if (page.rows.length < 50) break;
        final last = page.rows.last;
        cursor = PatientSearchCursor(
          bucket: last.bucket,
          sortKey: last.sortKey,
          id: last.id,
        );
      }
      expect(all.take(3).map((r) => r.id), ['exact', 'prefix', 'contains']);
      expect(all.take(3).map((r) => r.bucket), [0, 1, 2]);
      expect(all.skip(3).map((r) => r.id), [
        for (var i = 0; i < 205; i++) 'similar-${i.toString().padLeft(3, '0')}',
      ]);
      expect(all.skip(3).map((r) => r.bucket), everyElement(3));
    },
  );

  test(
    'shared context uses live exact links and guarded clinic overrides, never namesakes',
    () {
      patient('debt', clinic: 'B');
      patient('prosthetic', clinic: 'B');
      patient('override-denied', clinic: 'B');
      patient('malformed-clinic', clinic: 'B');
      patient('namesake', clinic: 'B');
      raw.execute(
        'INSERT INTO debts (id,patient_id,data,owner_uid,_deleted) VALUES (?,?,?,?,0)',
        ['d', 'debt', '{"clinic":"A"}', 'owner'],
      );
      raw.execute(
        'INSERT INTO prosthetics (id,patient_id,clinic_id,owner_uid,_deleted) VALUES (?,?,?,?,0)',
        ['p', 'prosthetic', 'A', 'owner'],
      );
      raw.execute(
        'INSERT INTO records (id,patient_id,patient_name,clinic,data,owner_uid,_deleted) VALUES (?,?,?,?,?,?,0)',
        [
          'override',
          'override-denied',
          'أحمد علي',
          'A',
          '{"clinic":false}',
          'owner',
        ],
      );
      // Model an older corrupt DB: current unguarded JSON expression indexes
      // reject malformed history at INSERT time, before search can read it.
      // Only this isolated in-memory fixture drops those expression indexes.
      for (final index in raw.query(
        "SELECT name FROM sqlite_master WHERE type = 'index' AND tbl_name = 'records' AND instr(sql, 'json_extract') > 0",
      )) {
        final name = (index['name'] as String).replaceAll('"', '""');
        raw.execute('DROP INDEX "$name"');
      }
      raw.execute(
        'INSERT INTO records (id,patient_id,patient_name,clinic,data,owner_uid,_deleted) VALUES (?,?,?,?,?,?,0)',
        ['malformed', 'malformed-clinic', 'أحمد علي', 'A', '{', 'owner'],
      );
      // Same-name legacy activity has no registry ID and cannot authorize the
      // namesake or mint a fake canonical identity for itself.
      raw.execute(
        'INSERT INTO records (id,patient_id,patient_name,clinic,owner_uid,_deleted) VALUES (?,?,?,?,?,0)',
        ['legacy', 'أحمد علي', 'أحمد علي', 'A', 'owner'],
      );
      final page = search.searchPage(
        'احمد',
        clinic: 'A',
        allowedClinics: {'A'},
      );
      expect(ids(page), ['debt', 'malformed-clinic', 'prosthetic']);
      expect(page.rows.map((r) => r.clinicId), everyElement('A'));
    },
  );

  test(
    'thin page does not materialize history or blobs, bounds returned rows, distinguishes DB failure',
    () {
      for (var i = 0; i < 80; i++) {
        patient('p-$i', data: '{"large":"${'x' * 20000}"}');
      }
      for (var i = 0; i < 1000; i++) {
        raw.execute(
          'INSERT INTO records (id,patient_id,clinic,data) VALUES (?,?,?,?)',
          ['r-$i', 'p-0', 'A', '{"large":"${'x' * 1000}"}'],
        );
      }
      final changes = raw.query('SELECT total_changes() AS n').single['n'];
      db.reset();
      expect(ids(search.searchPage('احمد', limit: -1)), hasLength(1));
      expect(db.rowsRead, lessThanOrEqualTo(1));
      expect(db.writes, 0);
      db.reset();
      expect(ids(search.searchPage('احمد', limit: 9999)), hasLength(50));
      expect(db.rowsRead, lessThanOrEqualTo(50));
      expect(db.writes, 0);
      expect(db.queries, 1);
      expect(
        db.projectedColumns,
        everyElement({
          'id',
          'name',
          'file_code',
          'clinic_id',
          'bucket',
          'sort_key',
        }),
      );
      expect(raw.query('SELECT total_changes() AS n').single['n'], changes);
      expect(
        db.bySql.keys.any(
          (s) => RegExp(r'SELECT\s+\*', caseSensitive: false).hasMatch(s),
        ),
        isFalse,
      );
      raw.execute('DROP TABLE patients');
      final failure = search.searchPage('احمد');
      expect(failure.ok, isFalse);
      expect(failure.failure, PatientSearchFailure.unreachable);
    },
  );
}
