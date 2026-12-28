import 'dart:async';
import 'package:dental_clinic_flutter/data/db/visit_indexes.dart';
import 'package:dental_clinic_flutter/data/repositories/patient_read_repository.dart';
import 'package:dental_clinic_flutter/data/search/patient_search_session.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'support/phase3_patient_fixture.dart';

class _Delayed implements UnifiedPatientSearchTransport {
  final queries = <String, Completer<PatientSearchResult>>{};
  @override
  Future<PatientSearchResult> searchPatientsV2({
    required String query,
    PatientSearchCursor? after,
    int limit = 21,
  }) => (queries[query] = Completer<PatientSearchResult>()).future;
}

PatientSearchRow hit(String text) => PatientSearchRow(
  id: text,
  name: text,
  fileCode: '',
  clinicId: 'A',
  bucket: 0,
  sortKey: text,
);

void main() {
  testWidgets(
    'typed text coalesces local and remote work, then rejects stale pages',
    (t) async {
      final transport = _Delayed();
      final reads = <String>[];
      var projections = 0;
      var allowed = true;
      final s = PatientSearchSession(
        transport: () => transport,
        isOnline: () => true,
        scopeSnapshot: () => ('A', allowed),
        projectionForPage: () {
          projections++;
          return (r) => r;
        },
        deferTypedLocal: true,
        localPageSearch: (q, _, _) {
          reads.add(q);
          return PatientSearchResult.ok([hit(q)]);
        },
      );
      addTearDown(s.dispose);
      for (final q in ['اح', 'احم', 'احمد', 'احمد']) {
        s.setQuery(q);
      }
      await t.pump(const Duration(milliseconds: 119));
      expect(reads, isEmpty);
      expect(transport.queries, isEmpty);
      await t.pump(const Duration(milliseconds: 1));
      expect(reads, ['احمد']);
      expect(s.hits.single.id, 'احمد');
      expect(transport.queries, isEmpty);
      await t.pump(const Duration(milliseconds: 130));
      expect(transport.queries.keys, ['احمد']);
      s.setQuery('علي');
      transport.queries['احمد']!.complete(
        PatientSearchResult.ok([hit('قديم')]),
      );
      await t.pump(const Duration(milliseconds: 300));
      transport.queries['علي']!.complete(
        PatientSearchResult.ok([hit('علي 1'), hit('علي 2')]),
      );
      await t.pump();
      expect(projections, 1);
      expect(reads, ['احمد', 'علي']);
      expect(s.hits.map((h) => h.id), ['علي', 'علي 1', 'علي 2']);
      allowed = false;
      expect(s.hits, isEmpty);
    },
  );
  testWidgets('leaving the screen cancels even local-only typing', (t) async {
    int reads = 0;
    final s = PatientSearchSession(
      transport: () => null,
      isOnline: () => false,
      deferTypedLocal: true,
      localPageSearch: (q, _, _) {
        reads++;
        return PatientSearchResult.ok([hit(q)]);
      },
    );
    s.setQuery('ر');
    expect(s.loadingFirstPage, isTrue);
    await t.pump(const Duration(milliseconds: 120));
    expect(s.hits.single.id, 'ر');
    expect(s.loadingFirstPage, isFalse);
    s.setQuery('');
    expect(s.loadingFirstPage, isFalse);
    expect(s.hits, isEmpty);
    s.setQuery('رامي');
    s.dispose();
    await t.pump(const Duration(milliseconds: 300));
    expect(reads, 1);
  });
  test('two source seeks retain the same ID on both sides of a cursor', () {
    final f = Phase3PatientFixture();
    addTearDown(f.dispose);
    const clinic = Phase3PatientFixture.clinic;
    f.repos.patients.upsert({
      'id': 'synthetic-target',
      'name': Phase3PatientFixture.name,
      'clinic_id': clinic,
    });
    final plans = <String>[];
    final repo = PatientReadRepository(
      f.db,
      onQuery: (q) {
        if (q.sql.contains('WITH v AS')) {
          final plan = f.db.query('EXPLAIN QUERY PLAN ${q.sql}', q.parameters);
          plans.addAll(plan.map((p) => p['detail'].toString()));
        }
      },
    );
    for (final table in ['records', 'prosthetics']) {
      for (int i = 0; i < 23; i++) {
        final id = i.toString().padLeft(3, '0');
        f.insert(table, id, {
          'id': id,
          'clinic': clinic,
          'date': '2026-02-03',
          '_activityAt': 1,
        });
      }
      f.insert(table, 'deleted', {'clinic': clinic}, deleted: true);
      f.insert(table, 'other', {'clinic': 'other'});
      f.insert(table, 'debt', {'clinic': clinic, 'isDebt': true});
      f.insert(table, 'analysis', {'clinic': clinic, 'isAnalysis': true});
      f.insert(table, 'foreign', {'clinic': clinic}, ownerUid: 'other');
      f.insert(table, 'relative', {'date': 'now', 'clinic': 'other'});
    }
    // Test these expressions separately, because the existing name/phone
    // indexes on the live schema correctly refuse malformed JSON at insert.
    final fallback = f.db.queryFirst("""
      WITH item(data,date,isDebt) AS (VALUES ('{','now',0))
      SELECT $visitEpochSql d,$visitActivitySql a FROM item
      WHERE ${visitVisibilitySql('records')}
    """);
    expect(fallback!['d'], 0);
    expect(fallback['a'], 0);
    final scope = PatientReadScope(
      databaseIdentity: repo.databaseIdentity,
      ownerUid: Phase3PatientFixture.owner,
      patientId: 'synthetic-target',
      name: Phase3PatientFixture.name,
      clinic: clinic,
      identity: '',
      revision: repo.revision,
      exactRegistry: true,
    );
    final seen = <String>[];
    PatientVisitCursor? cursor;
    do {
      final page = repo.readVisitPage(scope, cursor: cursor, limit: 3);
      seen.addAll(page.items.map((item) => "${item['id']}${item['_kind']}"));
      cursor = page.cursor;
      expect(seen.length, lessThanOrEqualTo(46));
    } while (cursor != null);
    expect(seen, [
      for (int i = 22; i >= 0; i--)
        for (final k in ['r', 'p']) "${i.toString().padLeft(3, '0')}$k",
    ]);
    for (final table in ['records', 'prosthetics']) {
      expect(
        plans.any((line) => line.contains('idx_visit_page_$table')),
        isTrue,
      );
    }
  });
}
