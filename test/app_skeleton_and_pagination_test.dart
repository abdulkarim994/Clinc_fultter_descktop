/// Verification suite for:
///   1) Unified `AppSkeleton`, `AppSkeletonScope`, and `AppSkeletonGate` (§16):
///      - zero Timer / Future.delayed
///      - silent 180ms reveal gate (no flash when hasData == true or < 180ms)
///      - hard cap of 8 animated items (itemCount: 25 -> 8)
///      - MediaQuery(disableAnimations: true) & AppLifecycleState pause/resume
///      - RTL, Dark Mode, and errorBuilder
///   2) True SQL keyset pagination (`clinicActivityPage`, `clinicsActivityPage`,
///      `clinicPageRowsProvider`, `clinicsPageRowsProvider`), `VACUUM`-safe FTS
///      joins (`p.id = f.pid`), batch lookup (`getByPatientIds` /
///      `linkedRowsByPatientIds`), and `buildLandingSearchFallbackMap`
///   3) Arabic tatweel + multi-space normalization parity (`محـمد   علي` ==
///      `محمد علي`), `RecentPatientNameField` 250ms debounce + 20-item cap,
///      `PatientSearchSession.onCancelInFlight`, and `DebtsCloudSearchSession`
///      `pageSize + 1` exact `hasMore`.
library;

import 'dart:async';
import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart' show reposProvider;
import 'package:dental_clinic_flutter/core/search/normalize.dart'
    show normalizeSearchName;
import 'package:dental_clinic_flutter/core/utils/ar_normalize.dart'
    show arNorm, arNormSql, normAr;
import 'package:dental_clinic_flutter/data/cloud/debts_cloud_fake.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/search/patient_search_session.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:dental_clinic_flutter/features/appointments/recent_patient_name_field.dart';
import 'package:dental_clinic_flutter/features/finance/debts_cloud_search.dart';
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart'
    show buildLandingSearchFallbackMap;
import 'package:dental_clinic_flutter/features/patients/patients_tab.dart'
    show
        clinicPageRowsProvider,
        clinicsPageKeyOf,
        clinicsPageRowsProvider,
        kClinicPageSize,
        patientsRevProvider;
import 'package:dental_clinic_flutter/widgets/app_skeleton.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class _GatedPatientSearchTransport implements UnifiedPatientSearchTransport {
  _GatedPatientSearchTransport(this.inner);

  final FakeSyncServer inner;
  final Map<String, Completer<void>> gates = {};

  @override
  Future<PatientSearchResult> searchPatientsV2({
    required String query,
    PatientSearchCursor? after,
    int limit = 21,
  }) async {
    final g = gates[query];
    if (g != null) await g.future;
    return inner.searchPatientsV2(query: query, after: after, limit: limit);
  }
}

void main() {
  group('1. Unified AppSkeleton & AppSkeletonGate', () {
    test('app_skeleton.dart uses zero Timer and zero Future.delayed', () {
      final live = File('lib/widgets/app_skeleton.dart')
          .readAsLinesSync()
          .where((l) {
            final t = l.trimLeft();
            return !t.startsWith('//') && !t.startsWith('///');
          })
          .join('\n');
      expect(live.contains('Timer'), isFalse);
      expect(live.contains('Future.delayed'), isFalse);
      expect(live.contains('AnimationController'), isTrue);
      expect(live.contains('WidgetsBindingObserver'), isTrue);
      expect(live.contains('disableAnimationsOf'), isTrue);
    });

    testWidgets('hasData == true renders content immediately with zero skeleton',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AppSkeletonGate(
              isLoading: true,
              hasData: true,
              skeletonBuilder: (_) => const AppSkeleton(
                variant: AppSkeletonVariant.patientCard,
              ),
              builder: (_) => const Text('Existing Data'),
            ),
          ),
        ),
      );

      expect(find.text('Existing Data'), findsOneWidget);
      expect(find.byType(AppSkeleton), findsNothing);

      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Existing Data'), findsOneWidget);
      expect(find.byType(AppSkeleton), findsNothing);
    });

    testWidgets('resolving before 180ms stops gate and renders zero skeleton',
        (tester) async {
      var loading = true;
      var hasData = false;
      late StateSetter setOuterState;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                setOuterState = setState;
                return AppSkeletonGate(
                  isLoading: loading,
                  hasData: hasData,
                  placeholderHeight: 72,
                  skeletonBuilder: (_) => const AppSkeleton(
                    variant: AppSkeletonVariant.patientCard,
                  ),
                  builder: (_) => const Text('Fast Loaded'),
                );
              },
            ),
          ),
        ),
      );

      // Inside silent 180ms window: Opacity 0.0 placeholder, zero AppSkeleton.
      expect(find.byType(AppSkeleton), findsNothing);
      expect(find.text('Fast Loaded'), findsNothing);
      final silentOpacity = tester.widget<Opacity>(find.byType(Opacity).first);
      expect(silentOpacity.opacity, 0.0);

      await tester.pump(const Duration(milliseconds: 120));
      expect(find.byType(AppSkeleton), findsNothing);

      // Data resolves at 120ms (< 180ms).
      setOuterState(() {
        loading = false;
        hasData = true;
      });
      await tester.pump();
      expect(find.text('Fast Loaded'), findsOneWidget);
      expect(find.byType(AppSkeleton), findsNothing);

      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byType(AppSkeleton), findsNothing);
    });

    testWidgets('reveals skeleton after 180ms and caps itemCount 25 -> 8',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: AppSkeletonGate(
                isLoading: true,
                hasData: false,
                placeholderHeight: 72,
                skeletonBuilder: (_) => const AppSkeleton(
                  variant: AppSkeletonVariant.patientCard,
                  itemCount: 25,
                ),
                builder: (_) => const Text('Done'),
              ),
            ),
          ),
        ),
      );

      await tester.pump(const Duration(milliseconds: 170));
      expect(find.byType(AppSkeleton), findsNothing);

      await tester.pump(const Duration(milliseconds: 20));
      expect(find.byType(AppSkeleton), findsOneWidget);
      expect(AppSkeleton.effectiveCount(25), kMaxSkeletonAnimatedItems);
      expect(find.byKey(const Key('app-skeleton-item-0')), findsOneWidget);
      expect(find.byKey(const Key('app-skeleton-item-7')), findsOneWidget);
      expect(find.byKey(const Key('app-skeleton-item-8')), findsNothing);
      expect(
        find.descendant(
          of: find.byType(AppSkeleton),
          matching: find.byType(FadeTransition),
        ),
        findsNWidgets(8),
      );
    });

    testWidgets('disableAnimations stops ticker; lifecycle paused/resumed works',
        (tester) async {
      addTearDown(
        () => tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        ),
      );
      var disableAnim = false;
      var isAnimating = false;
      late StateSetter setOuterState;

      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (context, setState) {
              setOuterState = setState;
              return MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  disableAnimations: disableAnim,
                ),
                child: Scaffold(
                  body: AppSkeletonScope(
                    child: Builder(
                      builder: (ctx) {
                        isAnimating = AppSkeletonScope.isAnimatingOf(ctx);
                        return const AppSkeleton(
                          variant: AppSkeletonVariant.searchRow,
                        );
                      },
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      );

      double skeletonOpacity() => tester
          .widget<FadeTransition>(
            find
                .descendant(
                  of: find.byType(AppSkeleton),
                  matching: find.byType(FadeTransition),
                )
                .first,
          )
          .opacity
          .value;

      expect(isAnimating, isTrue);
      final t1 = skeletonOpacity();
      await tester.pump(const Duration(milliseconds: 200));
      final t2 = skeletonOpacity();
      expect(t2, isNot(t1));

      // Pause app lifecycle -> ticker stops.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(isAnimating, isFalse);
      final p1 = skeletonOpacity();
      await tester.pump(const Duration(milliseconds: 200));
      final p2 = skeletonOpacity();
      expect(p2, p1);

      // Resume app lifecycle -> ticker resumes.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(isAnimating, isTrue);
      final r1 = skeletonOpacity();
      await tester.pump(const Duration(milliseconds: 200));
      final r2 = skeletonOpacity();
      expect(r2, isNot(r1));

      // MediaQuery disableAnimations = true -> ticker stops.
      setOuterState(() => disableAnim = true);
      await tester.pump();
      expect(isAnimating, isFalse);
      final d1 = skeletonOpacity();
      await tester.pump(const Duration(milliseconds: 200));
      final d2 = skeletonOpacity();
      expect(d2, d1);
    });

    testWidgets('supports RTL, Dark Mode, all variants, and errorBuilder',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: Scaffold(
              body: SingleChildScrollView(
                child: Column(
                  children: [
                    AppSkeletonGate(
                      isLoading: false,
                      hasData: false,
                      hasError: true,
                      errorBuilder: (_) => const Text('خطأ تحميل'),
                      skeletonBuilder: (_) => const AppSkeleton(),
                      builder: (_) => const Text('محتوى'),
                    ),
                    for (final v in AppSkeletonVariant.values)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: AppSkeleton(
                          variant: v,
                          textDirection: TextDirection.rtl,
                          customBuilder: (_) => const SizedBox(height: 20),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );

      expect(tester.takeException(), isNull);
      expect(find.text('خطأ تحميل'), findsOneWidget);
      expect(find.text('محتوى'), findsNothing);
      final dirWidget = tester.widget<Directionality>(
        find
            .descendant(
              of: find.byType(AppSkeleton).first,
              matching: find.byType(Directionality),
            )
            .first,
      );
      expect(dirWidget.textDirection, TextDirection.rtl);
    });
  });

  group('2. Keyset Pagination, VACUUM-Safe FTS, & Batch Lookups', () {
    late Directory tmp;
    late LocalDb db;
    late Repositories repos;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('skel_pag_');
      db = LocalDb.open(p.join(tmp.path, 'd.db'));
      repos = Repositories(db);
    });

    tearDown(() {
      db.close();
      tmp.deleteSync(recursive: true);
    });

    test('clinicActivityPage & clinicsActivityPage keyset parity across 3 pages',
        () {
      // Seed 50 patients in ع1 and 25 in ع2, including cross-clinic overlap
      // where a patient has higher act in ع2 and lower act in ع1!
      for (var i = 0; i < 50; i++) {
        final name = 'مريض_${i.toString().padLeft(2, '0')}';
        repos.records.upsertLocal({
          'id': 'r-c1-$i',
          'name': name,
          'patient_name': name,
          'clinic': 'ع1',
          'date': '2026-06-01',
          '_activityAt': 10000 - i * 100,
          'service': 'كشف',
          'amount': 50,
          'isDebt': 0,
          'isPros': 0,
          'isDebtPayment': 0,
        });
      }
      // Cross-clinic overlap: مريض_40 has VERY high act in ع2 (99999),
      // while its ع1 activity is only 6000!
      repos.records.upsertLocal({
        'id': 'r-c2-overlap',
        'name': 'مريض_40',
        'patient_name': 'مريض_40',
        'clinic': 'ع2',
        'date': '2026-06-15',
        '_activityAt': 99999,
        'service': 'كشف',
        'amount': 50,
        'isDebt': 0,
        'isPros': 0,
        'isDebtPayment': 0,
      });
      for (var i = 0; i < 24; i++) {
        final name = 'فرعي_${i.toString().padLeft(2, '0')}';
        repos.records.upsertLocal({
          'id': 'r-c2-$i',
          'name': name,
          'patient_name': name,
          'clinic': 'ع2',
          'date': '2026-06-02',
          '_activityAt': 9500 - i * 150,
          'service': 'كشف',
          'amount': 50,
          'isDebt': 0,
          'isPros': 0,
          'isDebtPayment': 0,
        });
      }

      // Single clinic keyset pagination: 20 + 20 + 10 == 50, zero dupes/skips.
      final fullSingle = repos.patients.clinicOrderedNames('ع1');
      expect(fullSingle, hasLength(50));
      final collectedSingle = <String>[];
      ({int act, String name})? cursor;
      for (;;) {
        final page = repos.patients.clinicActivityPageKeyed(
          'ع1',
          limit: 20,
          after: cursor,
        );
        if (page.isEmpty) break;
        collectedSingle.addAll([for (final e in page) e.name]);
        cursor = (act: page.last.act, name: page.last.name);
      }
      expect(collectedSingle, fullSingle);
      expect(collectedSingle.toSet(), hasLength(50));

      // Multi-clinic keyset pagination across ['ع1', 'ع2']: 74 unique names.
      final fullMerged = repos.patients.clinicsActivityPage(
        const ['ع1', 'ع2'],
        limit: 200,
      );
      expect(fullMerged, hasLength(74));
      expect(fullMerged.first, 'مريض_40');

      final collectedMerged = <String>[];
      cursor = null;
      for (;;) {
        final page = repos.patients.clinicsActivityPageKeyed(
          const ['ع1', 'ع2'],
          limit: 20,
          after: cursor,
        );
        if (page.isEmpty) break;
        collectedMerged.addAll([for (final e in page) e.name]);
        cursor = (act: page.last.act, name: page.last.name);
      }
      expect(collectedMerged, fullMerged);
      expect(collectedMerged.toSet(), hasLength(74));

      // Provider-level sequential + jump + revision invalidation parity.
      final container = ProviderContainer(
        overrides: [reposProvider.overrideWithValue(repos)],
      );
      addTearDown(container.dispose);

      final p0 = container.read(
        clinicPageRowsProvider((clinic: 'ع1', offset: 0, limit: kClinicPageSize)),
      );
      final p1 = container.read(
        clinicPageRowsProvider(
          (clinic: 'ع1', offset: 20, limit: kClinicPageSize),
        ),
      );
      final p2 = container.read(
        clinicPageRowsProvider(
          (clinic: 'ع1', offset: 40, limit: kClinicPageSize),
        ),
      );
      final pNames = [
        for (final r in [...p0.rows, ...p1.rows, ...p2.rows]) r.agg.name,
      ];
      expect(pNames, fullSingle);

      // Multi-clinic provider sequential + jump offset 40 without prior 20.
      final key2 = clinicsPageKeyOf(const ['ع1', 'ع2']);
      final m0 = container.read(
        clinicsPageRowsProvider(
          (clinicsJoined: key2, offset: 0, limit: kClinicPageSize),
        ),
      );
      final mJump = container.read(
        clinicsPageRowsProvider(
          (clinicsJoined: key2, offset: 40, limit: kClinicPageSize),
        ),
      );
      expect({for (final r in m0.rows) r.agg.name}, fullMerged.sublist(0, 20).toSet());
      expect(m0.rows.where((r) => r.agg.name == 'مريض_40'), hasLength(2));
      expect({for (final r in mJump.rows) r.agg.name}, fullMerged.sublist(40, 60).toSet());

      // Revision bump clears cursor cache cleanly.
      repos.records.upsertLocal({
        'id': 'r-new-top',
        'name': 'مريض_جديد_فوق',
        'patient_name': 'مريض_جديد_فوق',
        'clinic': 'ع1',
        'date': '2026-07-01',
        '_activityAt': 200000,
        'service': 'كشف',
        'amount': 50,
        'isDebt': 0,
        'isPros': 0,
        'isDebtPayment': 0,
      });
      container.read(patientsRevProvider.notifier).state++;
      final p0After = container.read(
        clinicPageRowsProvider((clinic: 'ع1', offset: 0, limit: kClinicPageSize)),
      );
      expect(p0After.rows.map((r) => r.agg.name), contains('مريض_جديد_فوق'));
      expect(p0After.rows.map((r) => r.agg.name), isNot(contains('مريض_19')));
      expect(repos.patients.clinicActivityPage('ع1', limit: 1).first, 'مريض_جديد_فوق');
    });

    test('FTS trigram & unicode61 searches survive SQLite VACUUM rowid shifts',
        () {
      for (var i = 0; i < 15; i++) {
        repos.patients.upsertLocal({
          'id': 'pt-$i',
          'name': i == 12 ? 'زهراء السالم' : 'حذف_$i',
          'phone': '09100000$i',
        });
      }
      // Hard-delete rows 0..10 so VACUUM compacts & renumbers patients.rowid!
      db.execute("DELETE FROM patients WHERE id != 'pt-12'");
      db.db.execute('VACUUM');

      final triHits = repos.patients.searchNameHits('زهراء');
      expect(triHits, isNotNull);
      expect(triHits!.map((e) => e.id), contains('pt-12'));

      expect(repos.patients.containsNamePids('زهراء'), contains('pt-12'));
      expect(repos.patients.containsNormNames('زهراء'), contains('زهراء السالم'));
      expect(
        repos.patients.registryByNormName('زهراء السالم').map((r) => r['id']),
        contains('pt-12'),
      );
      expect(
        repos.patients.searchByName('زهراء').map((r) => r['id']),
        contains('pt-12'),
      );
    });

    test('getByPatientIds, linkedRowsByPatientIds, & buildLandingSearchFallbackMap',
        () {
      repos.patients.upsertLocal({
        'id': 'p-1',
        'patient_id': 'p-1',
        'name': 'ليلى عمر',
        'phone': '0911112222',
      });
      repos.records.upsertLocal({
        'id': 'rec-1',
        'patient_id': 'p-1',
        'name': 'ليلى عمر',
        'patient_name': 'ليلى عمر',
        'clinic': 'ع1',
        'date': '2026-05-10',
        'service': 'حشو',
        'amount': 120,
        'isDebt': 0,
        'isPros': 0,
        'isDebtPayment': 0,
      });

      final batchPatients = repos.patients.getByPatientIds(['p-1', 'missing']);
      expect(batchPatients.keys, {'p-1'});
      expect(batchPatients['p-1']!['name'], 'ليلى عمر');

      final linked = repos.patients.linkedRowsByPatientIds(['p-1']);
      expect(linked.records, hasLength(1));
      expect(linked.records.single['id'], 'rec-1');

      final fallbackMap = buildLandingSearchFallbackMap(
        'ليلي',
        repos: repos,
        phoneMode: false,
      );
      expect(fallbackMap, isNotEmpty);
      expect(fallbackMap.values.first.name, 'ليلى عمر');
    });
  });

  group('3. Arabic Normalization, Debounced Recent Field, & Session Hooks', () {
    test('محـمد   علي == محمد علي across normalizeSearchName, arNorm, normAr, arNormSql',
        () {
      const messy = 'محـمد   علي';
      const clean = 'محمد علي';

      expect(normalizeSearchName(messy), clean);
      expect(normalizeSearchName(messy), normalizeSearchName(clean));
      expect(arNorm(messy), clean);
      expect(arNorm(messy), arNorm(clean));
      expect(normAr(messy), clean);
      expect(normAr(messy), normAr(clean));

      final tmp = Directory.systemTemp.createTempSync('ar_sql_');
      final db = LocalDb.open(p.join(tmp.path, 'd.db'));
      addTearDown(() {
        db.close();
        tmp.deleteSync(recursive: true);
      });

      final sqlMessy =
          db.query("SELECT ${arNormSql("'$messy'")} AS v").first['v'];
      final sqlClean =
          db.query("SELECT ${arNormSql("'$clean'")} AS v").first['v'];
      expect(sqlMessy, clean);
      expect(sqlMessy, sqlClean);

      // Stored patients.name remains untouched!
      final repos = Repositories(db);
      repos.patients.upsertLocal({'id': 'p-tat', 'name': messy});
      expect(repos.patients.getById('p-tat')!['name'], messy);
    });

    testWidgets('RecentPatientNameField normalizes tatweel, debounces 250ms, caps at 20',
        (tester) async {
      final ctl = TextEditingController();
      final focus = FocusNode();
      addTearDown(() {
        ctl.dispose();
        focus.dispose();
      });
      final names = [
        'محمد علي',
        for (var i = 1; i <= 25; i++) 'مريض رقم $i',
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: Scaffold(
              body: Padding(
                padding: const EdgeInsets.all(24),
                child: RecentPatientNameField(
                  fieldId: 'recent-test',
                  controller: ctl,
                  focusNode: focus,
                  recentNames: names,
                  onSelected: (_) {},
                  decoration: const InputDecoration(labelText: 'الاسم'),
                ),
              ),
            ),
          ),
        ),
      );

      // Empty query -> capped at 20 items (0..19, never 20+).
      await tester.tap(find.byKey(const Key('recent-test-recent-open')));
      await tester.pumpAndSettle();
      final scrollable = find.descendant(
        of: find.byKey(const Key('recent-test-recent-menu')),
        matching: find.byType(Scrollable),
      );
      await tester.scrollUntilVisible(
        find.byKey(const Key('recent-test-recent-19')),
        80,
        scrollable: scrollable,
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('recent-test-recent-19')), findsOneWidget);
      expect(find.byKey(const Key('recent-test-recent-20')), findsNothing);

      // Dismiss popup, type 'محـمد   علي', verify 250ms debounce + normalized match!
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('recent-test')),
        'محـمد   علي',
      );
      await tester.pump(const Duration(milliseconds: 260));
      await tester.tap(find.byKey(const Key('recent-test-recent-open')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('recent-test-recent-0')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('recent-test-recent-menu')),
          matching: find.text('محمد علي'),
        ),
        findsOneWidget,
      );
      expect(find.byKey(const Key('recent-test-recent-1')), findsNothing);
    });

    test('PatientSearchSession invokes onCancelInFlight on supersede and dispose',
        () async {
      final srv = FakeSyncServer();
      final gated = _GatedPatientSearchTransport(srv);
      final gate1 = Completer<void>();
      final gate2 = Completer<void>();
      gated.gates['أح'] = gate1;
      gated.gates['أحمد'] = gate2;

      var cancels = 0;
      final session = PatientSearchSession(
        transport: () => gated,
        isOnline: () => true,
        onCancelInFlight: () => cancels++,
      );

      final req1 = session.runNow('أح');
      await Future<void>.delayed(Duration.zero);
      expect(cancels, 0);

      // Superseding query triggers onCancelInFlight.
      final req2 = session.runNow('أحمد');
      await Future<void>.delayed(Duration.zero);
      expect(cancels, 1);

      // Disposing while req2 is in flight triggers onCancelInFlight again.
      session.dispose();
      expect(cancels, 2);

      gate1.complete();
      gate2.complete();
      await Future.wait([req1, req2]);
    });

    test('DebtsCloudSearchSession uses pageSize + 1 for exact hasMore',
        () async {
      List<FakeServerDebt> makeDebts(int count) => [
            for (var i = 0; i < count; i++)
              FakeServerDebt(
                id: 'd-${i.toString().padLeft(3, '0')}',
                payload: {
                  'name': 'سالم $i',
                  'date': '2026-04-${((i % 28) + 1).toString().padLeft(2, '0')}',
                  'totalAmount': 100,
                  'paidAmount': 0,
                  'remaining': 100,
                  'status': 'unpaid',
                },
              ),
          ];

      // Exactly 20 rows (== pageSize): hasMore MUST be false!
      final exactSession = DebtsCloudSearchSession(
        FakeDebtsCloudSearch(debts: makeDebts(20)),
      );
      await exactSession.search(const DebtsCloudCriteria(q: 'سالم'));
      expect(exactSession.rows, hasLength(20));
      expect(exactSession.hasMore, isFalse);

      // 21 rows (== pageSize + 1): hasMore MUST be true on page 1, false after page 2!
      final overSession = DebtsCloudSearchSession(
        FakeDebtsCloudSearch(debts: makeDebts(21)),
      );
      await overSession.search(const DebtsCloudCriteria(q: 'سالم'));
      expect(overSession.rows, hasLength(20));
      expect(overSession.hasMore, isTrue);

      await overSession.more();
      expect(overSession.rows, hasLength(21));
      expect(overSession.hasMore, isFalse);
    });
  });
}
