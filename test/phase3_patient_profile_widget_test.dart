import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/repositories/patient_read_repository.dart'
    show
        PatientReadScope,
        PatientVisitContext,
        PatientVisitCursor,
        PatientVisitKey,
        PatientVisitPage;
import 'package:dental_clinic_flutter/data/repositories/repositories.dart'
    show Repositories;
import 'package:dental_clinic_flutter/data/sync/engine.dart'
    show PatientHistoryOutcome;
import 'package:dental_clinic_flutter/features/patients/patient_profile_reads.dart'
    show PatientProfileReads, PatientVisitPageSession;
import 'package:dental_clinic_flutter/features/patients/patient_profile_session.dart'
    show PatientProfileSession;
import 'package:dental_clinic_flutter/features/patients/patient_profile_screen.dart';
import 'package:dental_clinic_flutter/features/patients/patient_visits_list.dart';
import 'package:dental_clinic_flutter/features/patients/patients_tab.dart'
    show patientsRevProvider;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart' show ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';

import 'support/phase3_patient_fixture.dart';

class _ReposSwitch extends ChangeNotifier {
  _ReposSwitch(this.repos);

  Repositories repos;

  void switchTo(Repositories next) {
    repos = next;
    notifyListeners();
  }
}

final _reposSwitchProvider = ChangeNotifierProvider<_ReposSwitch>(
  (ref) => throw StateError('The widget test must override this provider'),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory directory;
  late ProviderContainer container;
  late Phase3PatientFixture fixture;
  final List<ProviderContainer> extraContainers = [];
  final List<Phase3PatientFixture> extraFixtures = [];

  setUp(() {
    fixture = Phase3PatientFixture();
    fixture.repos.patients.upsert({
      'id': 'synthetic-target',
      'name': Phase3PatientFixture.name,
    });
    directory = Directory.systemTemp.createTempSync('phase3_profile_widget_');
    container = ProviderContainer(
      overrides: [dbDirProvider.overrideWithValue(directory.path)],
    );
    container.read(localDbProvider).setOwnerUid('phase3-widget-owner');
    container.read(reposProvider).patients.upsert({
      'id': 'patient-1',
      'name': 'Patient One',
      'clinic_id': 'Clinic A',
    });
  });

  tearDown(() {
    for (final extra in extraContainers) {
      extra.dispose();
    }
    extraContainers.clear();
    for (final extra in extraFixtures) {
      extra.dispose();
    }
    extraFixtures.clear();
    container.dispose();
    if (directory.existsSync()) directory.deleteSync(recursive: true);
    fixture.dispose();
  });

  void seedFixtureVisits(int start, int end) {
    fixture.db.transaction(() {
      for (var i = start; i < end; i++) {
        fixture.insert('records', 'widget-visit-$i', {
          'id': 'widget-visit-$i',
          'name': Phase3PatientFixture.name,
          'patient_name': Phase3PatientFixture.name,
          'patient_id': 'synthetic-target',
          'clinic': Phase3PatientFixture.clinic,
          'date': '2026-12-05',
          'amount': i + 1,
          'service': 'Synthetic visit $i',
        });
      }
    });
  }

  Widget pageHarness(
    PatientVisitPageSession session,
    int fullCount, {
    void Function()? onRowBuilt,
  }) => MaterialApp(
    home: Scaffold(
      body: SizedBox(
        height: 360,
        child: CustomScrollView(
          slivers: [
            AnimatedBuilder(
              animation: session,
              builder: (context, _) => PatientVisitsList(
                items: session.items,
                contexts: session.contexts,
                fullCount: fullCount,
                pageError: session.pageError,
                isLoading: session.isLoading,
                isLoadingMore: session.isLoadingMore,
                hasMore: session.hasMore,
                onMore: session.loadMore,
                itemBuilder: (context, item, index, visitContext) {
                  onRowBuilt?.call();
                  return SizedBox(height: 60, child: Text('${item['id']}'));
                },
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Future<void> mountProfile(WidgetTester tester) async {
    tester.view.physicalSize = const Size(900, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: PatientProfileScreen(
            patientName: 'Patient One',
            patientId: 'patient-1',
            clinic: 'Clinic A',
          ),
        ),
      ),
    );
    await tester.pump();
    // View audit and the real disabled/offline history transport can each
    // advance revision. Let the bounded page recover those fresh snapshots.
    await tester.pump();
    await tester.pump();
  }

  ProviderContainer containerForRepos(Repositories repos) {
    final switcher = _ReposSwitch(repos);
    final switched = ProviderContainer(
      overrides: [
        dbDirProvider.overrideWithValue(directory.path),
        _reposSwitchProvider.overrideWith((ref) => switcher),
        reposProvider.overrideWith(
          (ref) => ref.watch(_reposSwitchProvider).repos,
        ),
      ],
    );
    extraContainers.add(switched);
    return switched;
  }

  Future<void> mountProfileIn(
    WidgetTester tester,
    ProviderContainer scope,
  ) async {
    tester.view.physicalSize = const Size(900, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: scope,
        child: const MaterialApp(
          home: PatientProfileScreen(
            patientName: Phase3PatientFixture.name,
            patientId: 'synthetic-target',
            clinic: Phase3PatientFixture.clinic,
          ),
        ),
      ),
    );
    await tester.pump();
  }

  void addProfileVisit(Phase3PatientFixture target, String id, String service) {
    target.insert('records', id, {
      'id': id,
      'name': Phase3PatientFixture.name,
      'patient_name': Phase3PatientFixture.name,
      'patient_id': 'synthetic-target',
      'clinic': Phase3PatientFixture.clinic,
      'date': '2026-12-05',
      'amount': 10,
      'service': service,
    });
  }

  Future<void> switchMountedProfile(
    WidgetTester tester,
    ProviderContainer scope,
    Repositories next,
  ) async {
    scope.read(_reposSwitchProvider).switchTo(next);
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 10));
  }

  testWidgets('profile renders no more than the bounded first visit page', (
    tester,
  ) async {
    final db = container.read(localDbProvider);
    for (var i = 0; i < 100; i++) {
      final id = 'visit-$i';
      final data = <String, Object?>{
        'id': id,
        'name': 'Patient One',
        'patient_name': 'Patient One',
        'patient_id': 'patient-1',
        'clinic': 'Clinic A',
        'date': '2026-12-${(i % 28 + 1).toString().padLeft(2, '0')}',
        'amount': i + 1,
        'service': 'Checkup $i',
      };
      db.execute(
        'INSERT INTO records (id, owner_uid, _deleted, patient_name, patient_id, data) '
        'VALUES (?, ?, 0, ?, ?, ?)',
        [id, db.getOwnerUid(), 'Patient One', 'patient-1', jsonEncode(data)],
      );
    }
    expect(
      container.read(reposProvider).records.getByExactPatientId('patient-1'),
      hasLength(100),
    );

    await mountProfile(tester);

    expect(find.text('السجلات (100)'), findsOneWidget);
    expect(find.text('المحمّل: 20'), findsOneWidget);
    // Real profile routes prefetch near the end. The explicit action remains
    // available for keyboard users and is covered by the page harness.
    for (final count in [40, 60]) {
      for (var step = 0; step < 15; step++) {
        if (tester
                .widget<PatientVisitsList>(find.byType(PatientVisitsList))
                .items
                .length >=
            count) {
          break;
        }
        await tester.drag(
          find.byType(CustomScrollView).first,
          const Offset(0, -400),
        );
        await tester.pumpAndSettle();
      }
      final list = tester.widget<PatientVisitsList>(
        find.byType(PatientVisitsList),
      );
      expect(list.items, hasLength(count));
      expect(list.items.map((v) => v['id']).toSet(), hasLength(count));
    }
  });

  testWidgets(
    '100, 1,000, and 10,000 visits keep the first page bounded and lazy',
    (tester) async {
      var seeded = 0;
      for (final total in [100, 1000, 10000]) {
        seedFixtureVisits(seeded, total);
        seeded = total;
        final reads = PatientProfileReads(fixture.repos);
        var pageReads = 0;
        final contextBatches = <int>[];
        final session = PatientVisitPageSession(
          reads,
          fixture.scope(),
          readPage: (scope, cursor) async {
            pageReads++;
            return reads.readVisitPage(scope, cursor: cursor);
          },
          readContexts: (scope, keys) async {
            contextBatches.add(keys.length);
            return reads.readVisitContexts(scope, keys);
          },
        );
        await session.loadInitial();

        expect(session.items, hasLength(20), reason: 'total=$total');
        expect(session.hasMore, isTrue, reason: 'total=$total');
        expect(pageReads, 1, reason: 'initial list must read one page');
        expect(contextBatches, [20], reason: 'contexts stay page-bounded');

        var rowBuilds = 0;
        await tester.pumpWidget(
          pageHarness(session, total, onRowBuilt: () => rowBuilds++),
        );
        await tester.pump();
        expect(find.text('السجلات ($total)'), findsOneWidget);
        expect(find.text('المحمّل: 20'), findsOneWidget);
        expect(rowBuilds, greaterThan(0));
        expect(rowBuilds, lessThan(20), reason: 'lazy rendering for $total');

        await tester.pumpWidget(const SizedBox.shrink());
        session.dispose();
      }
    },
  );

  testWidgets(
    'record and prosthetic rows with the same ID have distinct keys',
    (tester) async {
      final scope = fixture.scope();
      final session = PatientVisitPageSession(
        PatientProfileReads(fixture.repos),
        scope,
        readPage: (_, _) async => PatientVisitPage(
          items: [
            {'id': 'shared-id', '_kind': 'r'},
            {'id': 'shared-id', '_kind': 'p'},
          ],
          cursor: null,
          hasMore: false,
        ),
        readContexts: (_, _) async =>
            const <PatientVisitKey, PatientVisitContext>{},
      );
      await session.loadInitial();
      await tester.pumpWidget(pageHarness(session, 2));
      await tester.pump();

      expect(
        find.byKey(
          const ValueKey<PatientVisitKey>(
            PatientVisitKey(kind: 'r', id: 'shared-id'),
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.byKey(
          const ValueKey<PatientVisitKey>(
            PatientVisitKey(kind: 'p', id: 'shared-id'),
          ),
        ),
        findsOneWidget,
      );

      final recordFinder = find.byKey(
        const ValueKey<PatientVisitKey>(
          PatientVisitKey(kind: 'r', id: 'shared-id'),
        ),
      );
      final prostheticFinder = find.byKey(
        const ValueKey<PatientVisitKey>(
          PatientVisitKey(kind: 'p', id: 'shared-id'),
        ),
      );
      final recordElement = tester.element(recordFinder);
      final prostheticElement = tester.element(prostheticFinder);
      await session.loadInitial();
      await tester.pump();
      expect(tester.element(recordFinder), same(recordElement));
      expect(tester.element(prostheticFinder), same(prostheticElement));

      await tester.pumpWidget(const SizedBox.shrink());
      session.dispose();
    },
  );

  testWidgets('failed more-page retains rows and a retry reaches 40', (
    tester,
  ) async {
    final scope = fixture.scope();
    final pendingMore = Completer<PatientVisitPage>();
    final requestedContextSizes = <int>[];
    var continuationCalls = 0;
    PatientVisitCursor cursor() => PatientVisitCursor(
      dateKey: 1,
      activityKey: 1,
      id: 'first-19',
      kind: 'r',
      scope: scope,
    );
    PatientVisitPage makePage(
      String prefix, {
      PatientVisitCursor? nextCursor,
    }) => PatientVisitPage(
      items: [
        for (var i = 0; i < 20; i++) {'id': '$prefix-$i', '_kind': 'r'},
      ],
      cursor: nextCursor,
      hasMore: nextCursor != null,
    );
    final session = PatientVisitPageSession(
      PatientProfileReads(fixture.repos),
      scope,
      readPage: (_, pageCursor) {
        if (pageCursor == null) {
          return Future.value(makePage('first', nextCursor: cursor()));
        }
        continuationCalls++;
        if (continuationCalls == 1) return pendingMore.future;
        return Future.value(makePage('second'));
      },
      readContexts: (_, keys) async {
        requestedContextSizes.add(keys.length);
        return const <PatientVisitKey, PatientVisitContext>{};
      },
    );
    await session.loadInitial();
    await tester.pumpWidget(pageHarness(session, 40));
    await tester.pump();

    await tester.scrollUntilVisible(
      find.byKey(const Key('pp-visit-more')),
      400,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.byKey(const Key('pp-visit-more')));
    await tester.pump();
    expect(session.isLoadingMore, isTrue);
    expect(continuationCalls, 1);
    expect(
      tester
          .widget<TextButton>(find.byKey(const Key('pp-visit-more')))
          .onPressed,
      isNull,
      reason: 'the in-flight request is not launchable twice',
    );

    pendingMore.completeError(StateError('temporary page failure'));
    await tester.pump();
    await tester.pump();
    expect(session.items, hasLength(20));
    expect(session.items.first['id'], 'first-0');
    expect(session.items.last['id'], 'first-19');
    expect(session.pageError, isA<StateError>());
    expect(find.byKey(const Key('pp-visits-page-error')), findsOneWidget);
    expect(find.byKey(const Key('pp-visit-retry')), findsOneWidget);

    await tester.tap(find.byKey(const Key('pp-visit-retry')));
    await tester.pump();
    await tester.pump();
    expect(session.items, hasLength(40));
    expect(session.items[20]['id'], 'second-0');
    expect(session.pageError, isNull);
    expect(session.hasMore, isFalse);
    expect(continuationCalls, 2);
    expect(requestedContextSizes, [20, 20]);
    expect(requestedContextSizes.every((size) => size <= 20), isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
    session.dispose();
  });

  testWidgets('local first page renders while remote history remains pending', (
    tester,
  ) async {
    seedFixtureVisits(0, 30);
    final history = Completer<PatientHistoryOutcome>();
    final historySession = PatientProfileSession(
      fixture.repos.patientReads,
      fixture.scope(),
      fetchHistory: () => history.future,
    );
    historySession.startHistoryAfterFirstFrame();
    final pageSession = PatientVisitPageSession(
      PatientProfileReads(fixture.repos),
      fixture.scope(),
    );

    await pageSession.loadInitial();
    await tester.pumpWidget(pageHarness(pageSession, 30));
    await tester.pump();

    expect(historySession.isHistoryLoading, isTrue);
    expect(pageSession.items, hasLength(20));
    expect(find.text('المحمّل: 20'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    historySession.dispose();
    pageSession.dispose();
  });

  testWidgets(
    'repository replacement rebinds visits when database revisions are equal',
    (tester) async {
      final replacement = Phase3PatientFixture();
      extraFixtures.add(replacement);
      replacement.repos.patients.upsert({
        'id': 'synthetic-target',
        'name': Phase3PatientFixture.name,
      });
      addProfileVisit(fixture, 'old-db-row', 'Old database visit');
      addProfileVisit(replacement, 'new-db-row', 'New database visit');
      expect(
        fixture.repos.patientReads.revision,
        replacement.repos.patientReads.revision,
        reason: 'both fixture databases start with equivalent local changes',
      );
      final scope = containerForRepos(fixture.repos);

      await mountProfileIn(tester, scope);
      expect(find.text('Old database visit'), findsOneWidget);

      await switchMountedProfile(tester, scope, replacement.repos);

      expect(find.text('Old database visit'), findsNothing);
      expect(find.text('New database visit'), findsOneWidget);
    },
  );

  testWidgets(
    'repository replacement rebinds visits when database revisions differ',
    (tester) async {
      final replacement = Phase3PatientFixture();
      extraFixtures.add(replacement);
      replacement.repos.patients.upsert({
        'id': 'synthetic-target',
        'name': Phase3PatientFixture.name,
      });
      addProfileVisit(fixture, 'old-db-row', 'Old database visit');
      addProfileVisit(replacement, 'new-db-row', 'New database visit');
      replacement.insert('records', 'other-row', {
        'id': 'other-row',
        'name': 'Unrelated patient',
        'patient_name': 'Unrelated patient',
        'patient_id': 'other-patient',
        'clinic': Phase3PatientFixture.clinic,
        'date': '2026-12-05',
      });
      expect(
        fixture.repos.patientReads.revision,
        isNot(replacement.repos.patientReads.revision),
      );
      final scope = containerForRepos(fixture.repos);

      await mountProfileIn(tester, scope);
      expect(find.text('Old database visit'), findsOneWidget);

      await switchMountedProfile(tester, scope, replacement.repos);

      expect(find.text('Old database visit'), findsNothing);
      expect(find.text('New database visit'), findsOneWidget);
    },
  );

  testWidgets('lost visit scope clears old rows and shows unavailable retry', (
    tester,
  ) async {
    final replacement = Phase3PatientFixture();
    extraFixtures.add(replacement);
    replacement.insert('records', 'other-row', {
      'id': 'other-row',
      'name': 'Unrelated patient',
      'patient_name': 'Unrelated patient',
      'patient_id': 'other-patient',
      'clinic': Phase3PatientFixture.clinic,
      'date': '2026-12-05',
    });
    addProfileVisit(fixture, 'old-db-row', 'Old database visit');
    expect(
      fixture.repos.patientReads.revision,
      isNot(replacement.repos.patientReads.revision),
    );
    final scope = containerForRepos(fixture.repos);

    await mountProfileIn(tester, scope);
    expect(find.text('Old database visit'), findsOneWidget);

    await switchMountedProfile(tester, scope, replacement.repos);

    expect(find.text('Old database visit'), findsNothing);
    expect(find.byKey(const Key('pp-visit-unavailable')), findsOneWidget);
    expect(find.byKey(const Key('pp-visit-retry')), findsOneWidget);
  });

  testWidgets('lost owner scope clears loaded visits instead of falling back', (
    tester,
  ) async {
    final db = container.read(localDbProvider);
    const visitId = 'owner-scoped-visit';
    final data = <String, Object?>{
      'id': visitId,
      'name': 'Patient One',
      'patient_name': 'Patient One',
      'patient_id': 'patient-1',
      'clinic': 'Clinic A',
      'date': '2026-12-05',
      'amount': 25,
      'service': 'Owner scoped visit',
    };
    db.execute(
      'INSERT INTO records (id, owner_uid, _deleted, patient_name, patient_id, data) '
      'VALUES (?, ?, 0, ?, ?, ?)',
      [
        visitId,
        db.getOwnerUid(),
        'Patient One',
        'patient-1',
        jsonEncode(data),
      ],
    );

    await mountProfile(tester);
    await tester.scrollUntilVisible(
      find.text('Owner scoped visit'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Owner scoped visit'), findsOneWidget);

    final repos = container.read(reposProvider);
    final currentScope = PatientReadScope(
      databaseIdentity: repos.patientReads.databaseIdentity,
      ownerUid: db.getOwnerUid()!,
      patientId: 'patient-1',
      name: 'Patient One',
      clinic: 'Clinic A',
      identity: '',
      revision: repos.patientReads.revision,
    );
    expect(repos.patientReads.readVisitPage(currentScope).items, hasLength(1));

    db.setOwnerUid(null);
    container.read(patientsRevProvider.notifier).state++;
    await tester.pump();
    await tester.pump();

    expect(find.text('Owner scoped visit'), findsNothing);
    expect(find.byKey(const Key('pp-visit-unavailable')), findsOneWidget);
    expect(find.byKey(const Key('pp-visit-retry')), findsOneWidget);
    expect(
      () => repos.patientReads.readVisitPage(currentScope),
      throwsStateError,
      reason: 'A missing owner must reject page reads; no unbounded fallback.',
    );
    await tester.tap(find.byKey(const Key('pp-visit-retry')));
    await tester.pump();
    expect(find.text('Owner scoped visit'), findsNothing);
    expect(find.byKey(const Key('pp-visit-unavailable')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
