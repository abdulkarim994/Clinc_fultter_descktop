import 'dart:async';

import 'package:dental_clinic_flutter/data/repositories/patient_read_repository.dart';
import 'package:dental_clinic_flutter/data/sync/engine.dart'
    show PatientHistoryOutcome;
import 'package:dental_clinic_flutter/features/patients/patient_profile_reads.dart'
    show PatientProfileReads, readProfileActionTables;
import 'package:dental_clinic_flutter/features/patients/patient_profile_session.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/phase3_patient_fixture.dart';

PatientProfileSummary _summary(String identity) => PatientProfileSummary(
  totals: const PatientReadTotals(),
  analysisTotal: 0,
  visitCount: 0,
  visibleVisitCount: 0,
  headerPhone: '',
  effectiveIdentity: identity,
  treatments: const [],
);

const _historyOutcome = PatientHistoryOutcome(
  merged: 0,
  ok: true,
  capped: false,
);

PatientVisitPage _page(
  String id, {
  PatientVisitCursor? cursor,
  bool hasMore = false,
}) => PatientVisitPage(
  items: [
    <String, Object?>{'id': id, '_kind': 'r'},
  ],
  cursor: cursor,
  hasMore: hasMore,
);

PatientVisitCursor _cursor(Phase3PatientFixture fixture, String id) =>
    PatientVisitCursor(
      dateKey: 1,
      activityKey: 1,
      id: id,
      kind: 'r',
      scope: fixture.scope(),
    );

PatientReadScope _otherScope(Phase3PatientFixture fixture) => PatientReadScope(
  databaseIdentity: fixture.repos.patientReads.databaseIdentity,
  ownerUid: Phase3PatientFixture.owner,
  patientId: 'synthetic-other',
  name: 'Synthetic Other',
  clinic: Phase3PatientFixture.clinic,
  identity: '',
  revision: fixture.repos.patientReads.revision,
);

void main() {
  late Phase3PatientFixture fixture;

  setUp(() => fixture = Phase3PatientFixture());
  tearDown(() => fixture.dispose());

  test('concurrent loadMore calls share one page request', () async {
    final more = Completer<PatientVisitPage>();
    var pageCalls = 0;
    final session = PatientProfileSession(
      fixture.repos.patientReads,
      fixture.scope(),
      fetchHistory: () async => _historyOutcome,
      readSummary: (_) async => _summary(''),
      readPage: (_, cursor) {
        pageCalls++;
        if (cursor == null) {
          return Future.value(
            _page('first', cursor: _cursor(fixture, 'first'), hasMore: true),
          );
        }
        return more.future;
      },
    );

    await session.loadInitial();
    final firstMore = session.loadMore();
    final duplicateMore = session.loadMore();
    expect(pageCalls, 2);

    more.complete(_page('second'));
    await Future.wait([firstMore, duplicateMore]);
    expect(session.items.map((row) => row['id']), ['first', 'second']);
    expect(session.hasMore, isFalse);
    session.dispose();
  });

  test('failed loadMore preserves rows and can be retried', () async {
    var pageCalls = 0;
    final session = PatientProfileSession(
      fixture.repos.patientReads,
      fixture.scope(),
      fetchHistory: () async => _historyOutcome,
      readSummary: (_) async => _summary(''),
      readPage: (_, cursor) async {
        pageCalls++;
        if (cursor == null) {
          return _page('kept', cursor: _cursor(fixture, 'kept'), hasMore: true);
        }
        if (pageCalls == 2) throw StateError('temporary page failure');
        return _page('retried');
      },
    );

    await session.loadInitial();
    await session.loadMore();
    expect(session.items.map((row) => row['id']), ['kept']);
    expect(session.hasMore, isTrue);
    expect(session.pageError, isA<StateError>());

    await session.loadMore();
    expect(session.items.map((row) => row['id']), ['kept', 'retried']);
    expect(session.hasMore, isFalse);
    expect(session.pageError, isNull);
    session.dispose();
  });

  test(
    'late summary from a replaced scope cannot overwrite the new snapshot',
    () async {
      final oldSummary = Completer<PatientProfileSummary>();
      var summaryCalls = 0;
      final session = PatientProfileSession(
        fixture.repos.patientReads,
        fixture.scope(),
        fetchHistory: () async => _historyOutcome,
        readSummary: (scope) {
          summaryCalls++;
          return summaryCalls == 1
              ? oldSummary.future
              : Future.value(_summary('new-scope'));
        },
        readPage: (scope, _) async => _page(scope.patientId),
      );

      final oldLoad = session.loadInitial();
      session.replaceScope(_otherScope(fixture));
      await session.loadInitial();
      oldSummary.complete(_summary('old-scope'));
      await oldLoad;

      expect(session.scope.patientId, 'synthetic-other');
      expect(session.summary?.effectiveIdentity, 'new-scope');
      expect(session.items.single['id'], 'synthetic-other');
      session.dispose();
    },
  );

  test('late page from a replaced scope is discarded', () async {
    final oldPage = Completer<PatientVisitPage>();
    final oldPageStarted = Completer<void>();
    final session = PatientProfileSession(
      fixture.repos.patientReads,
      fixture.scope(),
      fetchHistory: () async => _historyOutcome,
      readSummary: (_) async => _summary(''),
      readPage: (scope, _) {
        if (scope.patientId == 'synthetic-target') {
          oldPageStarted.complete();
          return oldPage.future;
        }
        return Future.value(_page(scope.patientId));
      },
    );

    final oldLoad = session.loadInitial();
    await oldPageStarted.future;
    session.replaceScope(_otherScope(fixture));
    await session.loadInitial();
    oldPage.complete(_page('stale-target-row'));
    await oldLoad;

    expect(session.items.single['id'], 'synthetic-other');
    expect(session.scope.patientId, 'synthetic-other');
    session.dispose();
  });

  test('disposing the session fences a late local read', () async {
    final pendingSummary = Completer<PatientProfileSummary>();
    final session = PatientProfileSession(
      fixture.repos.patientReads,
      fixture.scope(),
      fetchHistory: () async => _historyOutcome,
      readSummary: (_) => pendingSummary.future,
      readPage: (_, _) async => _page('late-row'),
    );

    final load = session.loadInitial();
    session.dispose();
    pendingSummary.complete(_summary(''));
    await load;

    expect(session.items, isEmpty);
    expect(session.summary, isNull);
    expect(session.isDisposed, isTrue);
  });

  test(
    'initial local reads do not await history and history starts once',
    () async {
      final history = Completer<PatientHistoryOutcome>();
      var historyCalls = 0;
      final session = PatientProfileSession(
        fixture.repos.patientReads,
        fixture.scope(),
        fetchHistory: () {
          historyCalls++;
          return history.future;
        },
        readSummary: (_) async => _summary(''),
        readPage: (_, _) async => _page('local-row'),
      );

      await session.loadInitial();
      expect(session.items.single['id'], 'local-row');
      expect(session.historyStarted, isFalse);

      session.startHistoryAfterFirstFrame();
      session.startHistoryAfterFirstFrame();
      expect(historyCalls, 1);
      expect(session.isHistoryLoading, isTrue);

      final historyFinished = Completer<void>();
      session.addListener(() {
        if (session.historyOutcome != null && !historyFinished.isCompleted) {
          historyFinished.complete();
        }
      });
      history.complete(_historyOutcome);
      await historyFinished.future;
      expect(session.historyOutcome, _historyOutcome);
      expect(session.isHistoryLoading, isFalse);
      session.dispose();
    },
  );

  test('treatment details expand a fresh summary only on explicit request', () {
    fixture.repos.patients.upsert({
      'id': 'synthetic-target',
      'name': Phase3PatientFixture.name,
      'phone': '0900',
    });
    fixture.repos.records.upsert({
      'id': 'detail-visit',
      'name': Phase3PatientFixture.name,
      'patient_name': Phase3PatientFixture.name,
      'patient_id': 'synthetic-target',
      'clinic': Phase3PatientFixture.clinic,
      'date': '2026-12-05',
      'amount': 125.5,
      'service': 'Synthetic service',
    });
    final scope = fixture.scope();
    final summary = fixture.repos.patientReads.readProfileSummary(scope);

    expect(summary.treatments, hasLength(1));
    final details = PatientProfileReads(
      fixture.repos,
    ).readTreatmentDetails(scope, summary.treatments.single);

    expect(details, hasLength(1));
    expect(details.single.id, 'detail-visit');
    expect(details.single.amount, 125.5);
  });

  test('action tables are scope checked and become stale after a write', () {
    fixture.repos.patients.upsert({
      'id': 'synthetic-target',
      'name': Phase3PatientFixture.name,
    });
    fixture.repos.records.upsert({
      'id': 'scoped-action-row',
      'name': Phase3PatientFixture.name,
      'patient_name': Phase3PatientFixture.name,
      'patient_id': 'synthetic-target',
      'clinic': Phase3PatientFixture.clinic,
      'date': '2026-12-05',
      'amount': 10,
    });
    final scope = fixture.scope();

    final tables = readProfileActionTables(fixture.repos, scope);
    expect(tables.records.map((row) => row['id']), ['scoped-action-row']);
    expect(tables.prosthetics, isEmpty);
    expect(tables.debts, isEmpty);

    fixture.repos.records.upsert({
      'id': 'newer-action-row',
      'name': Phase3PatientFixture.name,
      'patient_name': Phase3PatientFixture.name,
      'patient_id': 'synthetic-target',
      'clinic': Phase3PatientFixture.clinic,
      'date': '2026-12-06',
      'amount': 5,
    });
    expect(
      () => readProfileActionTables(fixture.repos, scope),
      throwsStateError,
    );
  });
}
