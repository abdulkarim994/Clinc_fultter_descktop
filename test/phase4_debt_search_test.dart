import 'dart:async';
import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/cloud/debts_cloud_transport.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/engine.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:dental_clinic_flutter/features/finance/debts_cloud_search.dart';
import 'package:dental_clinic_flutter/features/finance/debts_cloud_search_panel.dart';
import 'package:dental_clinic_flutter/features/staff/staff_session.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

DebtCloudRow row(
  int i, {
  String name = 'أحمد علي',
  String? date,
  String clinic = 'A',
}) => DebtCloudRow(
  id: 'd${i.toString().padLeft(3, '0')}',
  patientId: 'p$i',
  patientName: name,
  clinic: clinic,
  fileCode: null,
  date: date ?? (i < 40 ? '2026-12-06' : ''),
  total: 100,
  paid: 20,
  remaining: 80,
  status: 'partial',
  type: 'regular',
);

class _Transport implements DebtsCloudSearchTransport {
  final queries = <DebtsCloudQuery>[];
  final pending = <Completer<List<DebtCloudRow>>>[];
  @override
  Future<List<DebtCloudRow>> searchDebts(DebtsCloudQuery query) {
    queries.add(query);
    final gate = Completer<List<DebtCloudRow>>();
    pending.add(gate);
    return gate.future;
  }
}

class _ColdEngine implements SyncEngine {
  final release = Completer<void>();
  int calls = 0;
  VoidCallback? hydrate;
  @override
  Future<List<Map<String, Object?>>> searchColdPatientsNow(String query) async {
    calls++;
    await release.future;
    hydrate?.call();
    return [];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _CancellableTransport extends _Transport
    implements CancellableDebtsCloudSearchTransport {
  final cancellations = <PatientSearchCancellation>[];
  @override
  Future<List<DebtCloudRow>> searchDebtsCancellable(
    DebtsCloudQuery query,
    PatientSearchCancellation cancellation,
  ) {
    cancellations.add(cancellation);
    return super.searchDebts(query);
  }
}

void main() {
  test('page size is bounded to 1 through 49 plus one lookahead', () {
    expect(
      () => DebtsCloudSearchSession(null, pageSize: 0),
      throwsArgumentError,
    );
    expect(
      () => DebtsCloudSearchSession(null, pageSize: 50),
      throwsArgumentError,
    );
    expect(DebtsCloudSearchSession(null, pageSize: 1).pageSize, 1);
    expect(DebtsCloudSearchSession(null, pageSize: 49).pageSize, 49);
  });

  test(
    'failed More retries exact cursor, retains 20 and reaches 40 single-flight',
    () async {
      final t = _Transport();
      final s = DebtsCloudSearchSession(t);
      final first = s.search(const DebtsCloudCriteria(q: 'أحمد'));
      t.pending[0].complete(List.generate(21, row));
      await first;
      final more = s.more();
      await s.more();
      expect(t.queries.length, 2);
      t.pending[1].completeError(StateError('offline'));
      await more;
      expect(s.rows.map((r) => r.id), List.generate(20, (i) => row(i).id));
      expect(s.error, isTrue);
      final retry = s.retry();
      await s.retry();
      expect(t.queries.length, 3);
      expect(t.queries[2].afterId, row(19).id);
      expect(t.queries[2].afterDate, row(19).date);
      expect(s.rows, hasLength(20));
      t.pending[2].complete(List.generate(21, (i) => row(i + 20)));
      await retry;
      expect(s.rows.map((r) => r.id), List.generate(40, (i) => row(i).id));
      expect(s.error, isFalse);
      final last = s.more();
      t.pending[3].complete(List.generate(5, (i) => row(i + 40)));
      await last;
      expect(s.rows.map((r) => r.id), List.generate(45, (i) => row(i).id));
      expect(s.hasMore, isFalse);
    },
  );

  test(
    'repeated raw page is explicit error, not endless More or empty success',
    () async {
      final t = _Transport();
      final s = DebtsCloudSearchSession(t);
      final first = s.search(const DebtsCloudCriteria(q: 'أحمد'));
      t.pending[0].complete(List.generate(21, row));
      await first;
      final more = s.more();
      t.pending[1].complete(List.generate(21, row));
      await more;
      expect(s.rows, hasLength(20));
      expect(s.error, isTrue);
      expect(s.noResults, isFalse);
      expect(s.hasMore, isFalse);
      await s.more();
      expect(t.queries, hasLength(2));
    },
  );

  test(
    'duplicate-only advancing raw page uses raw cursor, not last visible debt',
    () async {
      final t = _Transport();
      final s = DebtsCloudSearchSession(t);
      final first = s.search(const DebtsCloudCriteria(q: 'أحمد'));
      t.pending[0].complete(List.generate(21, row));
      await first;
      final overlap = s.more();
      t.pending[1].complete(
        List.generate(21, (i) => row(i, date: '2026-12-05')),
      );
      await overlap;
      expect(s.rows, hasLength(20));
      expect(s.hasMore, isTrue);
      final more = s.more();
      expect(t.queries.last.afterId, row(19).id);
      expect(t.queries.last.afterDate, '2026-12-05');
      t.pending[2].complete([row(99)]);
      await more;
      expect(s.rows.map((r) => r.id), [
        ...List.generate(20, (i) => row(i).id),
        row(99).id,
      ]);
    },
  );

  test(
    'supported cancellation owns only superseded/disposed debt request',
    () async {
      final t = _CancellableTransport();
      final s = DebtsCloudSearchSession(t);
      final first = s.search(const DebtsCloudCriteria(q: 'أحمد'));
      final unrelated = PatientSearchCancellation();
      s.invalidate();
      expect(t.cancellations.single.isCancelled, isTrue);
      final next = s.search(const DebtsCloudCriteria(q: 'باسم'));
      expect(t.cancellations.last.isCancelled, isFalse);
      expect(unrelated.isCancelled, isFalse);
      t.pending[0].complete([row(1)]);
      await first;
      expect(s.loading, isTrue);
      expect(s.rows, isEmpty);
      s.dispose();
      expect(t.cancellations.last.isCancelled, isTrue);
      t.pending[1].complete([row(2)]);
      await next;
      expect(s.rows, isEmpty);
      expect(unrelated.isCancelled, isFalse);
    },
  );

  test(
    'invalidate fences old first page before replacement debounce dispatch',
    () async {
      final t = _Transport();
      final s = DebtsCloudSearchSession(t);
      final first = s.search(const DebtsCloudCriteria(q: 'أحمد'));
      s.invalidate();
      t.pending[0].complete([row(1)]);
      await first;
      expect(s.rows, isEmpty);
      expect(s.searched, isFalse);
      expect(s.loading, isFalse);
    },
  );

  test(
    'oversized raw reply is protocol failure, not silently truncated success',
    () async {
      final t = _Transport();
      final s = DebtsCloudSearchSession(t);
      final first = s.search(const DebtsCloudCriteria(q: 'أحمد'));
      t.pending[0].complete(List.generate(22, row));
      await first;
      expect(s.error, isTrue);
      expect(s.rows, isEmpty);
      expect(s.noResults, isFalse);
    },
  );

  test(
    'obsolete error cannot change the new request spinner or results',
    () async {
      final t = _Transport();
      final s = DebtsCloudSearchSession(t);
      final first = s.search(const DebtsCloudCriteria(q: 'أحمد'));
      final second = s.search(const DebtsCloudCriteria(q: 'باسم'));
      t.pending[0].completeError(StateError('obsolete failure'));
      await first;
      expect(s.loading, isTrue);
      expect(s.error, isFalse);
      expect(s.rows, isEmpty);
      t.pending[1].complete([row(99)]);
      await second;
      expect(s.rows.single.id, row(99).id);
    },
  );

  for (final more in [false, true]) {
    test(
      'scope switch drops ${more ? 'More' : 'initial'} reply and clears cursor',
      () async {
        final t = _Transport();
        Object scope = Object();
        final s = DebtsCloudSearchSession(
          t,
          scopeKey: () => scope,
          scopeValid: () => true,
        );
        var pending = s.search(const DebtsCloudCriteria(q: 'أحمد'));
        if (more) {
          t.pending[0].complete(List.generate(21, row));
          await pending;
          pending = s.more();
        }
        scope = Object();
        t.pending.last.complete(List.generate(21, (i) => row(i + 20)));
        await pending;
        expect(s.rows, isEmpty);
        expect(s.hasMore, isFalse);
        final fresh = s.search(const DebtsCloudCriteria(q: 'أحمد'));
        expect(t.queries.last.afterId, isNull);
        t.pending.last.complete([row(99)]);
        await fresh;
        expect(s.rows.single.id, row(99).id);
      },
    );

    test(
      'dispose drops ${more ? 'More' : 'initial'} reply and prevents dispatch',
      () async {
        final t = _Transport();
        final s = DebtsCloudSearchSession(t);
        var pending = s.search(const DebtsCloudCriteria(q: 'أحمد'));
        if (more) {
          t.pending[0].complete(List.generate(21, row));
          await pending;
          pending = s.more();
        }
        s.dispose();
        t.pending.last.complete([row(99)]);
        await pending;
        expect(s.rows, isEmpty);
        final calls = t.queries.length;
        await s.search(const DebtsCloudCriteria(q: 'أحمد'));
        expect(t.queries.length, calls);
      },
    );
  }

  test(
    'initial null dynamic transport can recover on retry in the same scope',
    () async {
      DebtsCloudSearchTransport? live;
      final s = DebtsCloudSearchSession(null, transport: () => live);
      await s.search(const DebtsCloudCriteria(q: 'أحمد'));
      expect(s.error, isTrue);
      expect(s.noResults, isFalse);
      final t = _Transport();
      live = t;
      final retry = s.retry();
      t.pending.single.complete([row(1)]);
      await retry;
      expect(s.rows.single.id, row(1).id);
    },
  );

  test('retained rows clear on scope validity loss without dispatch', () async {
    final t = _Transport();
    var valid = true;
    final s = DebtsCloudSearchSession(t, scopeValid: () => valid);
    final first = s.search(const DebtsCloudCriteria(q: 'أحمد'));
    t.pending[0].complete(List.generate(21, row));
    await first;
    valid = false;
    expect(s.rows, isEmpty);
    expect(s.hasMore, isFalse);
    await s.retry();
    expect(t.queries, hasLength(1));
  });

  test('transport replacement never sends previous transport cursor', () async {
    final firstTransport = _Transport();
    var live = firstTransport;
    final s = DebtsCloudSearchSession(null, transport: () => live);
    final first = s.search(const DebtsCloudCriteria(q: 'أحمد'));
    firstTransport.pending.single.complete(List.generate(21, row));
    await first;
    final replacement = _Transport();
    live = replacement;
    await s.more();
    expect(s.rows, isEmpty);
    expect(replacement.queries, isEmpty);
    final retry = s.retry();
    expect(replacement.queries.single.afterId, isNull);
    replacement.pending.single.complete([row(99)]);
    await retry;
    expect(s.rows.single.id, row(99).id);
  });

  group('mounted shared debt panel', () {
    late Directory dir;
    late LocalDb db;
    late Repositories repos;
    late SyncContext sync;
    late ProviderContainer container;
    late _Transport t;
    late _ColdEngine engine;
    late List<String> opened;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('phase4_debt_');
      db = LocalDb.open(p.join(dir.path, 'test.db'));
      repos = Repositories(db);
      sync = SyncContext(db: db, repos: repos, transport: FakeSyncServer());
      engine = _ColdEngine();
      t = _Transport();
      opened = [];
      container = ProviderContainer(
        overrides: [
          dbDirProvider.overrideWithValue(dir.path),
          cloudConfigProvider.overrideWithValue(null),
          localDbProvider.overrideWithValue(db),
          reposProvider.overrideWithValue(repos),
          syncContextProvider.overrideWith((ref) => sync),
          syncEngineProvider.overrideWithValue(engine),
        ],
      );
    });
    tearDown(() {
      container.dispose();
      db.close();
      dir.deleteSync(recursive: true);
    });

    Future<void> mount(WidgetTester tester, {String clinic = ''}) async {
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: Scaffold(
              body: DebtsCloudSearchPanel(
                transport: t,
                clinic: clinic,
                onOpenPatient: (r) => opened.add(r.patientId),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    Future<void> search(WidgetTester tester) async {
      await tester.enterText(find.byKey(const Key('debts-cloud-name')), 'أحمد');
      await tester.pump(const Duration(milliseconds: 301));
      await tester.pump();
    }

    Future<void> finishCold(WidgetTester tester) async {
      // The fake is constructed in setUp's real async zone. Release it there
      // and drain that event turn before checking the widget's awaited opener.
      await tester.runAsync(() async {
        engine.release.complete();
        await Future<void>.delayed(Duration.zero);
      });
      await tester.pump();
    }

    testWidgets('A completing during B debounce never publishes A', (
      tester,
    ) async {
      await mount(tester);
      await search(tester);
      await tester.enterText(find.byKey(const Key('debts-cloud-name')), 'باسم');
      t.pending[0].complete([row(1)]);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byKey(const Key('debts-cloud-row-d001')), findsNothing);
      expect(t.queries, hasLength(1));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('clinic update clears loaded rows without query change', (
      tester,
    ) async {
      await mount(tester, clinic: 'A');
      await search(tester);
      t.pending[0].complete([row(1)]);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('debts-cloud-row-d001')), findsOneWidget);
      await mount(tester, clinic: 'B');
      expect(find.byKey(const Key('debts-cloud-row-d001')), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('context loss clears loaded rows with unchanged query', (
      tester,
    ) async {
      await mount(tester);
      await search(tester);
      t.pending[0].complete([row(1)]);
      await tester.pumpAndSettle();
      sync.invalidate();
      sync = SyncContext(db: db, repos: repos, transport: FakeSyncServer());
      container.invalidate(syncContextProvider);
      await tester.pump();
      await tester.pump();
      expect(find.byKey(const Key('debts-cloud-row-d001')), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets(
      'live staff clinic shrink clears rows and expires pending open',
      (tester) async {
        container.read(currentStaffProvider.notifier).state = {
          'id': 'staff',
          'role': 'admin',
          'clinics': ['A', 'B'],
        };
        await mount(tester, clinic: 'A');
        await search(tester);
        t.pending[0].complete([row(1)]);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('debts-cloud-row-d001')));
        await tester.pump();
        expect(engine.calls, 1);
        container.read(currentStaffProvider.notifier).state = {
          'id': 'staff',
          'role': 'admin',
          'clinics': ['B'],
        };
        await tester.pump();
        expect(find.byKey(const Key('debts-cloud-row-d001')), findsNothing);
        engine.hydrate = () => repos.patients.upsert({
          'id': 'p1',
          'name': 'أحمد علي',
          'clinic_id': 'A',
        });
        await finishCold(tester);
        expect(opened, isEmpty);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'terminal page excluded by live staff permits shows honest empty',
      (tester) async {
        container.read(currentStaffProvider.notifier).state = {
          'id': 'staff',
          'role': 'admin',
          'clinics': ['A'],
        };
        await mount(tester);
        await search(tester);
        t.pending[0].complete([row(1, clinic: 'B')]);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('debts-cloud-row-d001')), findsNothing);
        expect(find.byKey(const Key('debts-cloud-empty')), findsOneWidget);
        expect(find.byKey(const Key('debts-cloud-more')), findsNothing);
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'excluded page keeps More reachable and uses raw cursor to later allowed rows',
      (tester) async {
        container.read(currentStaffProvider.notifier).state = {
          'id': 'staff',
          'role': 'admin',
          'clinics': ['A'],
        };
        await mount(tester);
        await search(tester);
        t.pending[0].complete(List.generate(21, (i) => row(i, clinic: 'B')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('debts-cloud-empty')), findsNothing);
        expect(find.byKey(const Key('debts-cloud-more')), findsOneWidget);
        await tester.tap(find.byKey(const Key('debts-cloud-more')));
        await tester.pump();
        expect(t.queries.last.afterId, row(19).id);
        expect(t.queries.last.afterDate, row(19).date);
        t.pending[1].complete(List.generate(5, (i) => row(i + 20)));
        await tester.pumpAndSettle();
        for (var i = 20; i < 25; i++) {
          expect(
            find.byKey(ValueKey('debts-cloud-row-${row(i).id}')),
            findsOneWidget,
          );
        }
        expect(find.byKey(const Key('debts-cloud-empty')), findsNothing);
        expect(find.byKey(const Key('debts-cloud-more')), findsNothing);
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets('panel unmount cancels supported in-flight search', (
      tester,
    ) async {
      final cancellable = _CancellableTransport();
      t = cancellable;
      await mount(tester);
      await search(tester);
      expect(cancellable.cancellations.single.isCancelled, isFalse);
      await tester.pumpWidget(const SizedBox());
      expect(cancellable.cancellations.single.isCancelled, isTrue);
      t.pending.single.complete([row(1)]);
      await tester.pump();
      expect(opened, isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'panel Retry resumes failed More instead of clearing page one',
      (tester) async {
        await mount(tester);
        await search(tester);
        t.pending[0].complete(List.generate(21, row));
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(
          find.byKey(const Key('debts-cloud-more')),
          350,
          scrollable: find.descendant(
            of: find.byKey(const Key('debts-cloud-list')),
            matching: find.byType(Scrollable),
          ),
        );
        await tester.tap(find.byKey(const Key('debts-cloud-more')));
        await tester.pump();
        t.pending[1].completeError(StateError('offline'));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('debts-cloud-error')), findsOneWidget);
        await tester.tap(find.byKey(const Key('debts-cloud-retry')));
        await tester.pump();
        expect(t.queries, hasLength(3));
        expect(t.queries[2].afterId, row(19).id);
        expect(t.queries[2].afterDate, row(19).date);
        final duringRetry = tester.widget<ListView>(
          find.byKey(const Key('debts-cloud-list')),
        );
        expect(duringRetry.childrenDelegate.estimatedChildCount, 21);
        t.pending[2].complete(List.generate(21, (i) => row(i + 20)));
        await tester.pumpAndSettle();
        final completed = tester.widget<ListView>(
          find.byKey(const Key('debts-cloud-list')),
        );
        expect(completed.childrenDelegate.estimatedChildCount, 41);
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'same-name debts retain exact patient IDs and local open does no cold/history read',
      (tester) async {
        repos.patients.upsert({
          'id': 'p1',
          'name': 'أحمد علي',
          'clinic_id': 'A',
        });
        repos.patients.upsert({
          'id': 'p2',
          'name': 'أحمد علي',
          'clinic_id': 'A',
        });
        final before = repos.patients.getAll().length;
        await mount(tester);
        await search(tester);
        t.pending[0].complete([row(1), row(2)]);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('debts-cloud-row-d001')), findsOneWidget);
        expect(find.byKey(const Key('debts-cloud-row-d002')), findsOneWidget);
        expect(repos.patients.getAll().length, before);
        await tester.tap(find.byKey(const Key('debts-cloud-row-d002')));
        await tester.pump();
        await tester.pump();
        expect(opened, ['p2']);
        expect(engine.calls, 0);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'successful cold open checks the exact debt patient, not namesake',
      (tester) async {
        repos.patients.upsert({
          'id': 'namesake',
          'name': 'أحمد علي',
          'clinic_id': 'A',
        });
        await mount(tester);
        await search(tester);
        t.pending[0].complete([row(1)]);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('debts-cloud-row-d001')));
        await tester.pump();
        expect(engine.calls, 1);
        engine.hydrate = () => repos.patients.upsert({
          'id': 'p1',
          'name': 'أحمد علي',
          'clinic_id': 'A',
        });
        await finishCold(tester);
        expect(repos.patients.getById('p1'), isNotNull);
        expect(opened, ['p1']);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );

    for (final unmount in [false, true]) {
      testWidgets(
        'cold open expires on ${unmount ? 'unmount' : 'new query intent'}',
        (tester) async {
          await mount(tester);
          await search(tester);
          t.pending[0].complete([row(1)]);
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('debts-cloud-row-d001')));
          await tester.pump();
          expect(engine.calls, 1);
          engine.hydrate = () => repos.patients.upsert({
            'id': 'p1',
            'name': 'أحمد علي',
            'clinic_id': 'A',
          });
          if (unmount) {
            await tester.pumpWidget(const SizedBox());
          } else {
            await tester.enterText(
              find.byKey(const Key('debts-cloud-name')),
              'باسم',
            );
          }
          await finishCold(tester);
          expect(tester.takeException(), isNull);
          expect(opened, isEmpty);
          await tester.pumpWidget(const SizedBox());
        },
      );
    }
  });
}
