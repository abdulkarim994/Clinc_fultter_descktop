import 'dart:async';
import 'dart:io';

import 'package:dental_clinic_flutter/core/error_log.dart'
    show initErrorLog, disposeErrorLog;
import 'package:dental_clinic_flutter/data/repositories/patient_read_repository.dart';
import 'package:dental_clinic_flutter/features/patients/patient_profile_reads.dart';
import 'package:dental_clinic_flutter/features/patients/patient_visits_list.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart' show SqliteException;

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

  test(
    'busy first page retries without exposing a premature failure',
    () async {
      final scope = fixture.scope();
      var calls = 0;
      final session = PatientVisitPageSession(
        PatientProfileReads(fixture.repos),
        scope,
        readPage: (_, _) async {
          calls++;
          if (calls < 3) {
            throw SqliteException(extendedResultCode: 5, message: 'busy');
          }
          return fixture.repos.patientReads.readVisitPage(scope);
        },
        readContexts: (scope, keys) async =>
            fixture.repos.patientReads.readVisitContexts(scope, keys),
      );
      addTearDown(session.dispose);
      final flight = session.loadInitial();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(session.isLoading, isTrue);
      expect(session.pageError, isNull);
      await flight;
      expect(calls, 3);
      expect(session.items, hasLength(1));
      expect(session.pageError, isNull);
    },
  );

  test('failed first-page refresh preserves rows and retries that first page', () async {
    final reads = PatientProfileReads(fixture.repos);
    var calls = 0;
    final session = PatientVisitPageSession(
      reads, fixture.scope(),
      readPage: (scope, cursor) async {
        calls++;
        expect(cursor, isNull);
        if (calls == 2) throw StateError('refresh unavailable');
        return reads.readVisitPage(scope);
      },
    );
    addTearDown(session.dispose);
    await session.loadInitial();
    expect(session.items, hasLength(1));
    await session.loadInitial();
    expect(session.items, hasLength(1));
    expect(session.pageError, isA<StateError>());
    await session.retryPage();
    expect(calls, 3);
    expect(session.items, hasLength(1));
    expect(session.pageError, isNull);
  });

  test('disposal cancels a pending transient SQLite retry', () async {
    final failed = Completer<void>();
    var calls = 0;
    final session = PatientVisitPageSession(
      PatientProfileReads(fixture.repos),
      fixture.scope(),
      readPage: (_, _) async {
        calls++;
        if (!failed.isCompleted) failed.complete();
        throw SqliteException(extendedResultCode: 5, message: 'busy');
      },
    );
    final flight = session.loadInitial();
    await failed.future;
    // Allow the catch block to install the backoff, then dispose.
    await Future<void>.microtask(() {});
    session.dispose();
    await flight;
    expect(calls, 1);
    expect(session.items, isEmpty);
  });

  testWidgets('initial loading uses a bounded skeleton, not a false empty', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: CustomScrollView(slivers: [
        PatientVisitsList(
          items: const [],
          contexts: const {},
          fullCount: 2,
          pageError: null,
          isLoading: true,
          isLoadingMore: false,
          hasMore: false,
          onMore: () async {},
          itemBuilder: (_, _, _, _) => const SizedBox.shrink(),
        ),
      ])),
    ));
    expect(find.byKey(const Key('pp-visits-loading')), findsOneWidget);
    expect(find.byKey(const Key('app-skeleton-item-0')), findsOneWidget);
    expect(find.byKey(const Key('app-skeleton-item-1')), findsOneWidget);
    expect(find.byKey(const Key('pp-visits-empty')), findsNothing);
    expect(find.byKey(const Key('pp-visits-page-error')), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('locked visit contexts retry for the loaded page only', () async {
    final scope = fixture.scope();
    var pageCalls = 0;
    var contextCalls = 0;
    final session = PatientVisitPageSession(
      PatientProfileReads(fixture.repos),
      scope,
      readPage: (_, cursor) async {
        pageCalls++;
        return fixture.repos.patientReads.readVisitPage(scope, cursor: cursor);
      },
      readContexts: (scope, keys) async {
        contextCalls++;
        if (contextCalls == 1) {
          throw SqliteException(extendedResultCode: 6, message: 'locked');
        }
        return fixture.repos.patientReads.readVisitContexts(scope, keys);
      },
    );
    addTearDown(session.dispose);
    await session.loadInitial();
    expect(pageCalls, 1);
    expect(contextCalls, 2);
    expect(session.items, hasLength(1));
    expect(session.contextError, isNull);
    expect(
      session.contexts,
      contains(const PatientVisitKey(kind: 'r', id: 'visit')),
    );
  });

  test('non-transient SQL error remains visible and is not retried', () async {
    initErrorLog(fixture.directory.path);
    addTearDown(disposeErrorLog);
    var calls = 0;
    final session = PatientVisitPageSession(
      PatientProfileReads(fixture.repos),
      fixture.scope(),
      readPage: (_, _) async {
        calls++;
        throw SqliteException(
          extendedResultCode: 1,
          message: 'Private Patient Name',
          causingStatement: 'SELECT Private Patient Name',
          parametersToStatement: ['Private Patient Name'],
        );
      },
    );
    addTearDown(session.dispose);
    await session.loadInitial();
    expect(calls, 1);
    expect(session.pageError, isA<SqliteException>());
    expect(session.isLoading, isFalse);
    final log = File('${fixture.directory.path}/errors.log').readAsStringSync();
    expect(log, contains('profile_visit_page_sqlite_1'));
    expect(log, isNot(contains('Private Patient Name')));
  });

  test(
    'revocation during busy backoff never retries or publishes visits',
    () async {
      var calls = 0;
      final session = PatientVisitPageSession(
        PatientProfileReads(fixture.repos),
        fixture.scope(),
        readPage: (_, _) async {
          calls++;
          throw SqliteException(extendedResultCode: 6, message: 'locked');
        },
      );
      addTearDown(session.dispose);
      final flight = session.loadInitial();
      fixture.db.execute(
        "INSERT OR REPLACE INTO sync_meta (key,value) VALUES ('membership.revoked','1')",
      );
      await flight;
      expect(calls, 1);
      expect(session.items, isEmpty);
      expect(session.pageError, isNotNull);
      expect(session.isLoading, isFalse);
    },
  );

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
