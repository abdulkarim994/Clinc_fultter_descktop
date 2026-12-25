import 'dart:async';

import 'package:dental_clinic_flutter/data/repositories/patient_read_repository.dart';
import 'package:dental_clinic_flutter/features/patients/patient_profile_reads.dart';
import 'package:dental_clinic_flutter/features/patients/patient_visits_list.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/phase3_patient_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Phase3PatientFixture fixture;
  setUp(() {
    fixture = Phase3PatientFixture();
    fixture.repos.patients.upsert({
      'id': 'synthetic-target',
      'name': Phase3PatientFixture.name,
    });
    fixture.insert('records', 'visit', {
      'id': 'visit',
      'name': Phase3PatientFixture.name,
      'clinic': Phase3PatientFixture.clinic,
      'amount': 10,
    });
  });
  tearDown(() => fixture.dispose());

  test('transient page failures recover and failed refresh keeps existing visits', () async {
    final scope = fixture.scope();
    final page = fixture.repos.patientReads.readVisitPage(scope);
    var calls = 0;
    final session = PatientVisitPageSession(PatientProfileReads(fixture.repos), scope,
      readPage: (_, cursor) async {
        expect(cursor, isNull);
        calls++;
        if (calls <= 2) throw TimeoutException('temporary');
        if (calls == 4) throw StateError('permanent');
        return page;
      });
    addTearDown(session.dispose);
    await Future.wait([session.loadInitial(), session.loadInitial()]);
    expect(calls, 3);
    expect(session.pageError, isNull);
    expect(session.items, isNotEmpty);
    await session.loadInitial();
    expect(session.items, isNotEmpty);
    expect(session.pageError, isNotNull);
    await session.retryPage();
    expect(calls, 5);
    expect(session.pageError, isNull);
  });

  for (final change in ['membership', 'owner', 'revision']) {
    test('suspended page clears state after live $change loss', () async {
      final scope = fixture.scope();
      final page = fixture.repos.patientReads.readVisitPage(scope);
      final pending = Completer<PatientVisitPage>();
      final session = PatientVisitPageSession(
        PatientProfileReads(fixture.repos),
        scope,
        readPage: (_, _) => pending.future,
        readContexts: (_, _) async => {},
      );
      addTearDown(session.dispose);
      final flight = session.loadInitial();
      switch (change) {
        case 'membership':
          fixture.db.execute(
            "INSERT OR REPLACE INTO sync_meta (key,value) VALUES ('membership.revoked','1')",
          );
        case 'owner':
          fixture.db.setOwnerUid('different-owner');
        case 'revision':
          fixture.db.execute(
            "INSERT OR REPLACE INTO sync_meta (key,value) VALUES ('test.revision','1')",
          );
      }
      pending.complete(page);
      await flight;
      expect(session.items, isEmpty);
      expect(session.contexts, isEmpty);
      expect(session.pageError, isNotNull);
      expect(session.isLoading, isFalse);
      expect(session.isLoadingMore, isFalse);
    });
  }

  test('suspended context clears already loaded rows on revocation', () async {
    final pending = Completer<Map<PatientVisitKey, PatientVisitContext>>();
    final entered = Completer<void>();
    final session = PatientVisitPageSession(
      PatientProfileReads(fixture.repos),
      fixture.scope(),
      readContexts: (_, _) {
        entered.complete();
        return pending.future;
      },
    );
    addTearDown(session.dispose);
    final flight = session.loadInitial();
    await entered.future;
    expect(session.items, hasLength(1));
    fixture.db.execute(
      "INSERT OR REPLACE INTO sync_meta (key,value) VALUES ('membership.revoked','1')",
    );
    pending.complete({
      const PatientVisitKey(kind: 'r', id: 'visit'): PatientVisitContext(
        installmentLabel: 'stale label',
      ),
    });
    await flight;
    expect(session.items, isEmpty);
    expect(session.contexts, isEmpty);
    expect(session.pageError, isNotNull);
    expect(session.isLoading, isFalse);
  });

  testWidgets('missing context is visibly unavailable instead of hidden', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CustomScrollView(
            slivers: [
              PatientVisitsList(
                items: const [
                  {'_kind': 'r', 'id': 'visit'},
                ],
                contexts: const {},
                fullCount: 1,
                pageError: null,
                isLoading: false,
                isLoadingMore: false,
                hasMore: false,
                onMore: () async {},
                itemBuilder: (_, _, _, _) => const Text('Loaded visit'),
              ),
            ],
          ),
        ),
      ),
    );
    expect(find.text('Loaded visit'), findsOneWidget);
    expect(
      find.byKey(const Key('pp-visit-context-unavailable')),
      findsOneWidget,
    );
  });

  test(
    'context retry is single flight and uses only missing stable keys',
    () async {
      for (var i = 0; i < 40; i++) {
        fixture.insert('records', 'retry-$i', {
          'id': 'retry-$i',
          'name': Phase3PatientFixture.name,
          'clinic': Phase3PatientFixture.clinic,
          'amount': 10,
        });
      }
      final batches = <List<PatientVisitKey>>[];
      final retryPending =
          Completer<Map<PatientVisitKey, PatientVisitContext>>();
      var failing = true;
      var retryStarted = false;
      final session = PatientVisitPageSession(
        PatientProfileReads(fixture.repos),
        fixture.scope(),
        readContexts: (_, keys) async {
          batches.add(keys);
          if (failing) throw StateError('Context unavailable');
          if (!retryStarted) {
            retryStarted = true;
            return retryPending.future;
          }
          return {
            for (final key in keys)
              key: PatientVisitContext(installmentLabel: 'correct'),
          };
        },
      );
      addTearDown(session.dispose);
      await session.loadInitial();
      await session.loadMore();
      expect(session.items, hasLength(40));
      expect(session.contextError, isNotNull);
      expect(session.pageError, isNull);
      failing = false;
      final retry = session.retryContexts();
      final duplicate = session.retryContexts();
      expect(batches, hasLength(3));
      retryPending.complete({
        for (final key in batches.last)
          key: PatientVisitContext(installmentLabel: 'correct'),
      });
      await Future.wait([retry, duplicate]);
      expect(batches.map((batch) => batch.length), [20, 20, 20, 20]);
      expect(batches.expand((batch) => batch).toSet(), hasLength(40));
      expect(session.items, hasLength(40));
      expect(session.contexts, hasLength(40));
      expect(session.contextError, isNull);
      expect(session.isLoadingContexts, isFalse);
    },
  );

  test(
    'incomplete contexts are errors and retry excludes successful keys',
    () async {
      fixture.insert('records', 'second', {
        'id': 'second',
        'name': Phase3PatientFixture.name,
        'clinic': Phase3PatientFixture.clinic,
        'amount': 10,
      });
      var calls = 0;
      final batches = <List<PatientVisitKey>>[];
      final session = PatientVisitPageSession(
        PatientProfileReads(fixture.repos),
        fixture.scope(),
        readContexts: (_, keys) async {
          batches.add(keys);
          calls++;
          return {
            for (final key in calls == 1 ? keys.take(1) : keys)
              key: PatientVisitContext(installmentLabel: 'correct'),
          };
        },
      );
      addTearDown(session.dispose);
      await session.loadInitial();
      expect(session.items, hasLength(2));
      expect(session.contexts, hasLength(1));
      expect(session.contextError, isNotNull);
      await session.retryContexts();
      expect(batches.map((keys) => keys.length), [2, 1]);
      expect(session.contexts, hasLength(2));
      expect(session.contextError, isNull);
    },
  );

  test(
    'retry suspended across revision loss clears rows and stops loading',
    () async {
      final pending = Completer<Map<PatientVisitKey, PatientVisitContext>>();
      var calls = 0;
      final session = PatientVisitPageSession(
        PatientProfileReads(fixture.repos),
        fixture.scope(),
        readContexts: (_, _) {
          calls++;
          if (calls == 1) throw StateError('unavailable');
          return pending.future;
        },
      );
      addTearDown(session.dispose);
      await session.loadInitial();
      final flight = session.retryContexts();
      fixture.db.execute(
        "INSERT OR REPLACE INTO sync_meta (key,value) VALUES ('test.revision','1')",
      );
      pending.complete({
        const PatientVisitKey(kind: 'r', id: 'visit'): PatientVisitContext(
          installmentLabel: 'stale',
        ),
      });
      await flight;
      expect(session.items, isEmpty);
      expect(session.contexts, isEmpty);
      expect(session.pageError, isNotNull);
      expect(session.isLoadingContexts, isFalse);
    },
  );

  testWidgets('context failure preserves rows and offers a retry action', (
    tester,
  ) async {
    var retries = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CustomScrollView(
            slivers: [
              PatientVisitsList(
                items: const [
                  {'_kind': 'r', 'id': 'visit'},
                ],
                contexts: const {},
                fullCount: 1,
                pageError: null,
                contextError: StateError('unavailable'),
                onRetryContexts: () async {
                  retries++;
                },
                isLoading: false,
                isLoadingMore: false,
                hasMore: false,
                onMore: () async {},
                itemBuilder: (_, _, _, _) => const Text('Loaded visit'),
              ),
            ],
          ),
        ),
      ),
    );
    expect(find.text('Loaded visit'), findsOneWidget);
    expect(find.byKey(const Key('pp-visits-context-error')), findsOneWidget);
    await tester.tap(find.byKey(const Key('pp-visit-context-retry')));
    expect(retries, 1);
  });

  test(
    'suspended more rejects owner loss and clears the earlier page',
    () async {
      for (var i = 0; i < 20; i++) {
        fixture.insert('records', 'more-$i', {
          'id': 'more-$i',
          'name': Phase3PatientFixture.name,
          'clinic': Phase3PatientFixture.clinic,
          'amount': 10,
        });
      }
      final scope = fixture.scope();
      final first = fixture.repos.patientReads.readVisitPage(scope);
      final more = fixture.repos.patientReads.readVisitPage(
        scope,
        cursor: first.cursor,
      );
      final pending = Completer<PatientVisitPage>();
      final session = PatientVisitPageSession(
        PatientProfileReads(fixture.repos),
        scope,
        readPage: (_, cursor) async => cursor == null ? first : pending.future,
      );
      addTearDown(session.dispose);
      await session.loadInitial();
      expect(session.items, hasLength(20));
      final flight = session.loadMore();
      fixture.db.setOwnerUid('different-owner');
      pending.complete(more);
      await flight;
      expect(session.items, isEmpty);
      expect(session.pageError, isNotNull);
      expect(session.isLoadingMore, isFalse);
    },
  );

  test('replaced database scope cannot accept an old suspended page', () async {
    final scope = fixture.scope();
    final page = fixture.repos.patientReads.readVisitPage(scope);
    final pending = Completer<PatientVisitPage>();
    final session = PatientVisitPageSession(
      PatientProfileReads(fixture.repos),
      scope,
      readPage: (_, _) => pending.future,
    );
    addTearDown(session.dispose);
    final flight = session.loadInitial();
    final other = Phase3PatientFixture();
    addTearDown(other.dispose);
    session.replaceScope(other.scope());
    pending.complete(page);
    await flight;
    expect(session.items, isEmpty);
    expect(session.contexts, isEmpty);
    expect(session.isLoading, isFalse);
  });

  test('disposed context completion cannot publish or notify', () async {
    final pending = Completer<Map<PatientVisitKey, PatientVisitContext>>();
    final entered = Completer<void>();
    final session = PatientVisitPageSession(
      PatientProfileReads(fixture.repos),
      fixture.scope(),
      readContexts: (_, _) {
        entered.complete();
        return pending.future;
      },
    );
    var notifications = 0;
    session.addListener(() => notifications++);
    final flight = session.loadInitial();
    await entered.future;
    session.dispose();
    final before = notifications;
    pending.complete({
      const PatientVisitKey(kind: 'r', id: 'visit'): PatientVisitContext(
        installmentLabel: 'stale',
      ),
    });
    await flight;
    expect(notifications, before);
    expect(session.items, isEmpty);
    expect(session.contexts, isEmpty);
    expect(session.isLoading, isFalse);
  });
}
