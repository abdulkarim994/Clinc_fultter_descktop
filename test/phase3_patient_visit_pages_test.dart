import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:dental_clinic_flutter/data/repositories/patient_read_repository.dart';
import 'package:dental_clinic_flutter/features/archive/month_stats.dart'
    show byDateNewestFirst;
import 'support/phase3_patient_fixture.dart';

void main() {
  late Phase3PatientFixture fixture;
  late PatientReadRepository reads;

  setUp(() {
    fixture = Phase3PatientFixture();
    reads = fixture.repos.patientReads;
    fixture.repos.patients.upsert({
      'id': 'synthetic-target',
      'name': Phase3PatientFixture.name,
    });
  });

  tearDown(() => fixture.dispose());

  test('21 visits require exactly two bounded pages', () {
    for (var i = 0; i < 21; i++) {
      fixture.insert('records', 'page-$i', {
        'id': 'page-$i',
        'name': Phase3PatientFixture.name,
        'clinic': Phase3PatientFixture.clinic,
        'date': '2026-12-${(i + 1).toString().padLeft(2, '0')}',
        'amount': i,
      });
    }
    final scope = fixture.scope();

    final first = reads.readVisitPage(scope);
    final second = reads.readVisitPage(scope, cursor: first.cursor);
    final all = [...first.items, ...second.items];
    final allKeys = [
      for (final row in all)
        PatientVisitKey(kind: row['_kind']! as String, id: '${row['id']}'),
    ];

    expect(first.items, hasLength(20));
    expect(first.hasMore, isTrue);
    expect(second.items, hasLength(1));
    expect(second.hasMore, isFalse);
    expect(allKeys.toSet(), hasLength(21));
    expect(allKeys.map((key) => key.id).toSet(), {
      for (var i = 0; i < 21; i++) 'page-$i',
    });
    expect(first.cursor, isNotNull);
    expect(second.cursor, isNull);
    expect(() => first.items.first['_kind'] = 'p', throwsUnsupportedError);
  });

  test('all page boundaries preserve the exact visible set', () {
    final counts = [0, 1, 19, 20, 21, 40, 41];
    for (var i = 0; i < 41; i++) {
      fixture.insert('records', 'bound-$i', {
        'id': 'bound-$i',
        'name': Phase3PatientFixture.name,
        'clinic': Phase3PatientFixture.clinic,
        'date': '2026-12-05',
      });
    }
    for (final count in counts) {
      for (var i = 0; i < 41; i++) {
        fixture.db.execute('UPDATE records SET _deleted = ? WHERE id = ?', [
          i < count ? 0 : 1,
          'bound-$i',
        ]);
      }
      final scope = fixture.scope();
      final found = <PatientVisitKey>[];
      PatientVisitCursor? cursor;
      var more = true;
      while (more) {
        final page = reads.readVisitPage(scope, cursor: cursor);
        expect(page.items.length, lessThanOrEqualTo(20));
        expect(
          page.hasMore,
          count > found.length + page.items.length,
          reason: 'count=$count',
        );
        found.addAll([
          for (final row in page.items)
            PatientVisitKey(kind: row['_kind']! as String, id: '${row['id']}'),
        ]);
        cursor = page.cursor;
        more = page.hasMore;
      }
      expect(found, hasLength(count), reason: 'count=$count');
      expect(found.toSet(), hasLength(count), reason: 'count=$count');
      expect(found.map((key) => key.id).toSet(), {
        for (var i = 0; i < count; i++) 'bound-$i',
      }, reason: 'count=$count');
    }
  });

  test('21 newest excluded rows do not consume the visible-page limit', () {
    for (var i = 0; i < 21; i++) {
      fixture.insert('records', 'excluded-$i', {
        'id': 'excluded-$i',
        'name': Phase3PatientFixture.name,
        'clinic': Phase3PatientFixture.clinic,
        'date': '2026-12-31',
        'isDebt': true,
      });
    }
    fixture.insert('records', 'visible', {
      'id': 'visible',
      'name': Phase3PatientFixture.name,
      'clinic': Phase3PatientFixture.clinic,
      'date': '2026-01-01',
    });

    final page = reads.readVisitPage(fixture.scope());

    expect(page.items.map((row) => row['id']), ['visible']);
    expect(page.hasMore, isFalse);
  });

  test(
    'date, activity, id, then kind ordering matches the legacy comparator',
    () {
      final dates = <Map<String, Object?>>[
        {'id': 'old', 'date': '2025-12-31', '_activityAt': 999},
        {'id': 'invalid', 'date': 'not-a-date', '_activityAt': 8},
        {'id': 'local-offset', 'date': '2026-12-05T01:30:00+02:00'},
        {'id': 'activity-low', 'date': '2026-12-05', '_activityAt': -10},
        {'id': 'activity-high', 'date': '2026-12-05', '_activityAt': 100},
        {'id': 'same', 'date': '2026-12-05', '_activityAt': 100, '_kind': 'r'},
      ];
      for (final row in dates) {
        fixture.insert('records', 'r-${row['id']}', {
          ...row,
          'name': Phase3PatientFixture.name,
          'clinic': Phase3PatientFixture.clinic,
        });
      }
      fixture.insert('prosthetics', 'p-same', {
        'id': 'same',
        'name': Phase3PatientFixture.name,
        'clinic': Phase3PatientFixture.clinic,
        'date': '2026-12-05',
        '_activityAt': 100,
      });

      final page = reads.readVisitPage(fixture.scope(), limit: 20);
      final expected =
          [
            ...dates.map((row) => {...row, '_kind': 'r'}),
            {
              'id': 'same',
              'date': '2026-12-05',
              '_activityAt': 100,
              '_kind': 'p',
            },
          ]..sort((a, b) {
            final byLegacy = byDateNewestFirst(a, b);
            if (byLegacy != 0) return byLegacy;
            return (a['_kind'] == 'r' ? 0 : 1).compareTo(
              b['_kind'] == 'r' ? 0 : 1,
            );
          });

      expect(
        page.items.map((row) => '${row['_kind']}:${row['id']}'),
        expected.map((row) => '${row['_kind']}:${row['id']}'),
      );
    },
  );

  test('record and prosthetic with the same ID remain separate keys', () {
    for (final kind in ['records', 'prosthetics']) {
      fixture.insert(kind, 'shared', {
        'id': 'shared',
        'name': Phase3PatientFixture.name,
        'clinic': Phase3PatientFixture.clinic,
        'date': '2026-12-05',
      });
    }

    final page = reads.readVisitPage(fixture.scope());

    expect(page.items.map((row) => '${row['_kind']}:${row['id']}').toSet(), {
      'r:shared',
      'p:shared',
    });
  });

  test('cursor from another scope or stale revision is rejected', () {
    for (var i = 0; i < 21; i++) {
      fixture.insert('records', 'cursor-$i', {
        'id': 'cursor-$i',
        'name': Phase3PatientFixture.name,
        'clinic': Phase3PatientFixture.clinic,
        'date': '2026-12-${(i + 1).toString().padLeft(2, '0')}',
      });
    }
    final scope = fixture.scope();
    final cursor = reads.readVisitPage(scope).cursor!;
    final otherScope = fixture.scope(identity: 'p:0911999999');
    expect(
      () => reads.readVisitPage(otherScope, cursor: cursor),
      throwsStateError,
    );

    fixture.insert('records', 'revision-change', {
      'id': 'revision-change',
      'name': Phase3PatientFixture.name,
      'clinic': Phase3PatientFixture.clinic,
      'date': '2026-12-31',
    });
    expect(() => reads.readVisitPage(scope, cursor: cursor), throwsStateError);
  });

  test('readVisit returns the current row instead of the stale page copy', () {
    fixture.insert('records', 'fresh-row', {
      'id': 'fresh-row',
      'name': Phase3PatientFixture.name,
      'clinic': Phase3PatientFixture.clinic,
      'date': '2026-12-01',
      'amount': 10,
    });
    final scope = fixture.scope();

    fixture.db.execute('UPDATE records SET data = ? WHERE id = ?', [
      jsonEncode({
        'id': 'fresh-row',
        'name': Phase3PatientFixture.name,
        'clinic': Phase3PatientFixture.clinic,
        'date': '2026-12-02',
        'amount': 25,
      }),
      'fresh-row',
    ]);

    final fresh = reads.readVisit(
      scope,
      const PatientVisitKey(kind: 'r', id: 'fresh-row'),
    );

    expect(fresh?['amount'], 25);
    expect(fresh?['date'], '2026-12-02');
    expect(fresh?['_kind'], 'r');

    fixture.db.execute('UPDATE records SET _deleted = 1 WHERE id = ?', [
      'fresh-row',
    ]);
    expect(
      reads.readVisit(scope, const PatientVisitKey(kind: 'r', id: 'fresh-row')),
      isNull,
    );
  });

  test('readVisit enforces current identity, owner, and member fences', () {
    fixture.insert('records', 'identity-a', {
      'id': 'identity-a',
      'name': Phase3PatientFixture.name,
      'clinic': Phase3PatientFixture.clinic,
      'phone': '0911',
      'date': '2026-12-01',
    });
    fixture.insert('records', 'identity-b', {
      'id': 'identity-b',
      'name': Phase3PatientFixture.name,
      'clinic': Phase3PatientFixture.clinic,
      'phone': '0922',
      'date': '2026-12-02',
    });
    fixture.insert('records', 'foreign-owner', {
      'id': 'foreign-owner',
      'name': Phase3PatientFixture.name,
      'clinic': Phase3PatientFixture.clinic,
      'phone': '0911',
      'date': '2026-12-03',
    }, ownerUid: 'another-owner');
    fixture.insert('records', 'outside-member-clinic', {
      'id': 'outside-member-clinic',
      'name': Phase3PatientFixture.name,
      'clinic': Phase3PatientFixture.parentClinic,
      'phone': '0911',
      'date': '2026-12-04',
    });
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
    final scope = fixture.scope(identity: 'p:911');

    expect(
      reads.readVisit(
        scope,
        const PatientVisitKey(kind: 'r', id: 'identity-a'),
      )?['id'],
      'identity-a',
    );
    for (final id in [
      'identity-b',
      'foreign-owner',
      'outside-member-clinic',
      'missing',
    ]) {
      expect(
        reads.readVisit(scope, PatientVisitKey(kind: 'r', id: id)),
        isNull,
        reason: 'must not expose $id outside this profile scope',
      );
    }
    final wrongOwnerScope = PatientReadScope(
      databaseIdentity: scope.databaseIdentity,
      ownerUid: 'another-owner',
      patientId: scope.patientId,
      name: scope.name,
      clinic: scope.clinic,
      identity: scope.identity,
      revision: scope.revision,
    );
    expect(
      () => reads.readVisit(
        wrongOwnerScope,
        const PatientVisitKey(kind: 'r', id: 'identity-a'),
      ),
      throwsStateError,
    );
  });
}
