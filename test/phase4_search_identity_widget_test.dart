import 'dart:async';
import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/cloud/patient_visit_view.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/search/patient_search_session.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/engine.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:dental_clinic_flutter/features/patients/unified_search_section.dart';
import 'package:dental_clinic_flutter/features/patients/patient_profile_target.dart';
import 'package:dental_clinic_flutter/features/patients/cloud_patient_profile.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

const _name = 'أحمد علي';
const _clinic = 'Clinic A';
typedef Json = Map<String, Object?>;

class _SearchTransport implements UnifiedPatientSearchTransport {
  _SearchTransport(this.rows);
  List<PatientSearchRow> rows;
  bool fail = false;

  @override
  Future<PatientSearchResult> searchPatientsV2({
    required String query,
    PatientSearchCursor? after,
    int limit = 21,
  }) async {
    if (fail) {
      return const PatientSearchResult.failed(PatientSearchFailure.unreachable);
    }
    final start = after == null
        ? 0
        : rows.indexWhere((row) => row.id == after.id) + 1;
    return PatientSearchResult.ok(rows.skip(start).take(limit).toList());
  }
}

// Navigation must not perform either RPC here: those are owned by the
// profile route after its own authorization check.
class _ExactViewTransport extends FakeSyncServer
    implements PatientExactSummaryTransport, PatientVisitViewTransport {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('Unexpected eager profile fetch: ${invocation.memberName}');
}

class _ColdEngine implements SyncEngine {
  // Allocate on the first widget-side lookup, inside its fake-async zone.
  late final release = Completer<void>();
  int requests = 0;
  VoidCallback? onRelease;
  Future<void> Function(String)? waitForLookup;

  @override
  Future<List<Json>> searchColdPatientsNow(String query) async {
    requests++;
    final wait = waitForLookup;
    if (wait == null) {
      await release.future;
    } else {
      await wait(query);
    }
    onRelease?.call();
    return [];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _NavigationObserver extends NavigatorObserver {
  int pushes = 0;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    pushes++;
    super.didPush(route, previousRoute);
  }
}

PatientSearchRow _row(
  String id, {
  String clinic = _clinic,
  String code = '',
  String name = _name,
  int bucket = 0,
}) => PatientSearchRow(
  id: id,
  name: name,
  clinicId: clinic,
  fileCode: code,
  bucket: bucket,
  sortKey: name,
);

void main() {
  late Directory dir;
  late LocalDb db;
  late Repositories repos;
  late ProviderContainer container;
  late _ColdEngine engine;
  late _SearchTransport transport;
  late PatientSearchSession session;
  late List<String> opened;
  late SyncContext syncContext;
  String? clinicFilter;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('phase4_identity_widget_');
    db = LocalDb.open(p.join(dir.path, 'dental.db'));
    db.setOwnerUid('phase4-widget-owner');
    repos = Repositories(db);
    engine = _ColdEngine();
    transport = _SearchTransport([]);
    opened = [];
    clinicFilter = null;
    syncContext = SyncContext(
      db: db,
      repos: repos,
      transport: FakeSyncServer(),
    );
    container = ProviderContainer(
      overrides: [
        localDbProvider.overrideWithValue(db),
        reposProvider.overrideWithValue(repos),
        syncContextProvider.overrideWithValue(syncContext),
        syncEngineProvider.overrideWithValue(engine),
        clinicsProvider.overrideWithValue([_clinic]),
      ],
    );
    session = PatientSearchSession(
      transport: () => transport,
      isOnline: () => true,
      clinicFilter: () => clinicFilter,
      debounce: Duration.zero,
    );
  });

  tearDown(() {
    session.dispose();
    container.dispose();
    db.close();
    dir.deleteSync(recursive: true);
  });

  Future<void> mount(
    WidgetTester tester, {
    Set<String> localKeys = const {},
    bool localCard = false,
    bool showAllHits = false,
    String? localOnlyLabel,
    String? legacyCardKeyPrefix,
    bool usePhoneNavigation = false,
    ValueChanged<PatientProfileTarget>? onOpenThinTarget,
    NavigatorObserver? observer,
  }) async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          navigatorObservers: [?observer],
          home: Scaffold(
            body: ListView(
              children: [
                if (localCard)
                  const ListTile(
                    key: Key('legacy-local-A'),
                    title: Text(_name),
                  ),
                UnifiedSearchServerSection(
                  session: session,
                  localKeys: localKeys,
                  hasLocalResults: localCard,
                  showAllHits: showAllHits,
                  localOnlyLabel: localOnlyLabel,
                  legacyCardKeyPrefix: legacyCardKeyPrefix,
                  onOpenThinTarget: onOpenThinTarget,
                  onOpenSelected: usePhoneNavigation
                      ? null
                      : (hit, clinic) => opened.add('${hit.id}|$clinic'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  void seed(String id, {String name = _name}) {
    repos.patients.upsert({'id': id, 'name': name, 'clinic_id': _clinic});
  }

  void withLocal(List<PatientSearchHit> hits) {
    session.dispose();
    session = PatientSearchSession(
      transport: () => transport,
      isOnline: () => true,
      localSearch: (_) => hits,
      clinicFilter: () => clinicFilter,
      debounce: Duration.zero,
    );
  }

  testWidgets('exact cloud hit selects thin target without registry hydration',
      (tester) async {
    container.dispose();
    syncContext = SyncContext(
      db: db, repos: repos, transport: _ExactViewTransport(),
    );
    container = ProviderContainer(
      overrides: [
        localDbProvider.overrideWithValue(db),
        reposProvider.overrideWithValue(repos),
        syncContextProvider.overrideWithValue(syncContext),
        syncEngineProvider.overrideWithValue(engine),
        clinicsProvider.overrideWithValue([_clinic]),
        patientExactReadOnlyPreviewProvider.overrideWithValue(true),
      ],
    );
    seed('same-name-local');
    transport.rows = [_row('exact-cloud-id')];
    await session.runNow('أحمد');
    PatientProfileTarget? target;
    await mount(tester, showAllHits: true,
      onOpenThinTarget: (value) => target = value);
    await tester.tap(find.byKey(const Key('server-hit-exact-cloud-id')));
    await tester.pump();
    expect(target?.patientId, 'exact-cloud-id');
    expect(target?.name, _name);
    expect(target?.clinic, _clinic);
    expect(engine.requests, 0);
    expect(repos.patients.getById('exact-cloud-id'), isNull);
    expect(repos.patients.getById('same-name-local'), isNotNull);
    expect(opened, isEmpty);
  });

  for (final prefix in ['patient-card-', 'dr-patient-card-']) {
    testWidgets('unique legacy alias $prefix taps the existing exact-ID row', (
      tester,
    ) async {
      seed('B');
      transport.rows = [_row('B')];
      await session.runNow('أحمد');
      await mount(tester, showAllHits: true, legacyCardKeyPrefix: prefix);

      final alias = find.byKey(Key('$prefix$_name'));
      expect(alias, findsOneWidget);
      expect(tester.widget(alias), isA<KeyedSubtree>());
      expect(
        find.descendant(
          of: alias,
          matching: find.byKey(const ValueKey(('B', _clinic))),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: alias,
          matching: find.byKey(const Key('server-hit-B')),
        ),
        findsOneWidget,
      );
      expect(find.byType(ListTile), findsOneWidget);
      await tester.tap(alias);
      await tester.pumpAndSettle();
      expect(opened, ['B|Clinic A']);
      expect(engine.requests, 0);
    });
  }

  for (final remoteClinic in [_clinic, 'Clinic B', '']) {
    testWidgets('namesakes never get a legacy alias ($remoteClinic)', (
      tester,
    ) async {
      withLocal(const [
        PatientSearchHit(id: 'A', name: _name, clinicId: _clinic, bucket: 0),
      ]);
      transport.rows = [_row('B', clinic: remoteClinic)];
      await session.runNow('أحمد');
      await mount(
        tester,
        showAllHits: true,
        legacyCardKeyPrefix: 'patient-card-',
      );

      expect(find.byKey(const Key('patient-card-$_name')), findsNothing);
      expect(find.byKey(const ValueKey(('A', _clinic))), findsOneWidget);
      expect(find.byKey(ValueKey(('B', remoteClinic))), findsOneWidget);
      expect(find.byKey(const Key('local-hit-A')), findsOneWidget);
      expect(find.byKey(const Key('server-hit-B')), findsOneWidget);
      expect(find.byType(ListTile), findsNWidgets(2));
    });
  }

  testWidgets(
    'legacy aliases use exact raw spelling, not normalized-name equivalence',
    (tester) async {
      const otherRawName = 'احمد علي';
      withLocal(const [
        PatientSearchHit(id: 'A', name: _name, clinicId: _clinic, bucket: 0),
      ]);
      transport.rows = [_row('B', name: otherRawName)];
      await session.runNow('أحمد');
      await mount(
        tester,
        showAllHits: true,
        legacyCardKeyPrefix: 'patient-card-',
      );

      expect(find.byKey(const Key('patient-card-$_name')), findsOneWidget);
      expect(
        find.byKey(const Key('patient-card-$otherRawName')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('local-hit-A')), findsOneWidget);
      expect(find.byKey(const Key('server-hit-B')), findsOneWidget);
    },
  );

  testWidgets('legacy aliases are disabled by default', (tester) async {
    transport.rows = [_row('B')];
    await session.runNow('أحمد');
    await mount(tester, showAllHits: true);
    expect(find.byKey(const Key('patient-card-$_name')), findsNothing);
    expect(find.byKey(const Key('dr-patient-card-$_name')), findsNothing);
    expect(find.byKey(const Key('server-hit-B')), findsOneWidget);
  });

  testWidgets('combined rendered list retains local A and exact remote B', (
    tester,
  ) async {
    withLocal(const [
      PatientSearchHit(
        id: 'A',
        name: _name,
        clinicId: _clinic,
        fileCode: '101A',
        bucket: 0,
      ),
    ]);
    transport.rows = [_row('B', code: '202B')];
    await session.runNow('أحمد');
    await mount(tester, showAllHits: true);

    expect(find.byKey(const Key('local-hit-A')), findsOneWidget);
    expect(find.byKey(const Key('server-hit-B')), findsOneWidget);
    expect(find.textContaining('101A'), findsOneWidget);
    expect(find.textContaining('202B'), findsOneWidget);
    expect(find.byIcon(Icons.storage_outlined), findsOneWidget);
    expect(find.byIcon(Icons.cloud_outlined), findsOneWidget);
    seed('B');
    await tester.tap(find.byKey(const Key('server-hit-B')));
    await tester.pumpAndSettle();
    expect(opened, ['B|Clinic A']);
  });

  testWidgets('same canonical ID is rendered once with server file code', (
    tester,
  ) async {
    withLocal(const [
      PatientSearchHit(
        id: 'A',
        name: _name,
        clinicId: _clinic,
        fileCode: 'old-code',
      ),
    ]);
    transport.rows = [_row('A', code: '101A')];
    await session.runNow('أحمد');
    await mount(tester, showAllHits: true);

    expect(find.byKey(const Key('local-hit-A')), findsNothing);
    expect(find.byKey(const Key('server-hit-A')), findsOneWidget);
    expect(find.textContaining('101A'), findsOneWidget);
    expect(find.textContaining('old-code'), findsNothing);
  });

  testWidgets('duplicate file codes do not merge distinct registry IDs', (
    tester,
  ) async {
    withLocal(const [
      PatientSearchHit(
        id: 'A',
        name: _name,
        clinicId: _clinic,
        fileCode: '101A',
        bucket: 0,
      ),
    ]);
    transport.rows = [_row('B', code: '101A')];
    await session.runNow('أحمد');
    await mount(tester, showAllHits: true);
    expect(find.byKey(const Key('local-hit-A')), findsOneWidget);
    expect(find.byKey(const Key('server-hit-B')), findsOneWidget);
    expect(find.textContaining('101A'), findsNWidgets(2));
  });

  for (final remoteClinic in ['', 'Clinic B']) {
    testWidgets(
      'same ID in different or unknown clinic remains distinct ($remoteClinic)',
      (tester) async {
        withLocal(const [
          PatientSearchHit(id: 'A', name: _name, clinicId: _clinic, bucket: 0),
        ]);
        transport.rows = [_row('A', clinic: remoteClinic)];
        await session.runNow('أحمد');
        await mount(tester, showAllHits: true);
        expect(find.byKey(const ValueKey(('A', _clinic))), findsOneWidget);
        expect(find.byKey(ValueKey(('A', remoteClinic))), findsOneWidget);
        expect(find.byKey(const Key('local-hit-A')), findsOneWidget);
        expect(find.byKey(const Key('server-hit-A')), findsOneWidget);
      },
    );
  }

  testWidgets('rendered More reveals next page without losing loaded IDs', (
    tester,
  ) async {
    transport.rows = List.generate(
      21,
      (i) => _row('id-${i.toString().padLeft(2, '0')}'),
    );
    await session.runNow('أحمد');
    await mount(tester, showAllHits: true);
    expect(find.byType(ListTile), findsNWidgets(20));
    expect(find.byKey(const Key('server-hit-id-20')), findsNothing);
    final more = find.byKey(const Key('server-search-more'));
    await tester.ensureVisible(more);
    await tester.pumpAndSettle();
    await tester.tap(more);
    await tester.pumpAndSettle();
    expect(find.byType(ListTile), findsNWidgets(21));
    for (var i = 0; i < 21; i++) {
      expect(
        find.byKey(Key('server-hit-id-${i.toString().padLeft(2, '0')}')),
        findsOneWidget,
      );
    }
    expect(find.byKey(const Key('server-search-more')), findsNothing);
    expect(find.byKey(const Key('search-no-results')), findsNothing);
  });

  testWidgets('error and retry are not empty-success rendering', (
    tester,
  ) async {
    transport.fail = true;
    await session.runNow('أحمد');
    await mount(tester, showAllHits: true);
    expect(find.byKey(const Key('server-search-error')), findsOneWidget);
    expect(find.byKey(const Key('search-no-results')), findsNothing);
    transport.fail = false;
    transport.rows = [_row('B', code: '202B')];
    await tester.tap(find.byKey(const Key('server-search-retry')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('server-hit-B')), findsOneWidget);
    expect(find.byKey(const Key('server-search-error')), findsNothing);
  });

  testWidgets('local-only label accompanies real local session hits', (
    tester,
  ) async {
    session.dispose();
    session = PatientSearchSession(
      transport: () => null,
      isOnline: () => false,
      serverEnabled: () => false,
      localSearch: (_) => const [
        PatientSearchHit(id: 'A', name: _name, clinicId: _clinic),
      ],
    );
    await session.runNow('أحمد');
    await mount(tester, showAllHits: true, localOnlyLabel: 'نتائج محلية فقط');
    expect(find.byKey(const Key('search-local-only-label')), findsOneWidget);
    expect(find.byKey(const Key('local-hit-A')), findsOneWidget);
    expect(find.byKey(const Key('search-no-results')), findsNothing);
  });

  testWidgets('exact remote ranks before fuzzy local in actual widget', (
    tester,
  ) async {
    withLocal(const [
      PatientSearchHit(
        id: 'fuzzy',
        name: 'أحمد عادل',
        clinicId: _clinic,
        bucket: 3,
      ),
    ]);
    transport.rows = [_row('exact', bucket: 0)];
    await session.runNow('أحمد');
    await mount(tester, showAllHits: true);

    final exact = find.byKey(const Key('server-hit-exact'));
    final fuzzy = find.byKey(const Key('local-hit-fuzzy'));
    expect(exact, findsOneWidget);
    expect(fuzzy, findsOneWidget);
    expect(tester.getTopLeft(exact).dy, lessThan(tester.getTopLeft(fuzzy).dy));
  });

  testWidgets('missing file codes are honest and long identity labels wrap', (
    tester,
  ) async {
    tester.view.resetPhysicalSize();
    tester.view.physicalSize = const Size(320, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    transport.rows = [
      _row('B', clinic: '', code: '202B-very-long-distinguishing-file-code'),
      _row('C'),
    ];
    await session.runNow('أحمد');
    await mount(tester, showAllHits: true);
    final subtitle =
        tester.widget<ListTile>(find.byKey(const Key('server-hit-B'))).subtitle!
            as Text;
    expect(subtitle.overflow, isNot(TextOverflow.ellipsis));
    expect(subtitle.maxLines, isNull);
    expect(subtitle.data, contains('العيادة غير محددة'));
    expect(find.textContaining('رقم الملف غير متاح'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final remoteClinic in [_clinic, '']) {
    testWidgets('legacy local namesake never hides exact B ($remoteClinic)', (
      tester,
    ) async {
      seed('A');
      transport.rows = [_row('B', clinic: remoteClinic, code: '202B')];
      await session.runNow('أحمد');
      await mount(tester, localKeys: {'احمد علي|Clinic A'}, localCard: true);

      expect(find.byKey(const Key('legacy-local-A')), findsOneWidget);
      expect(find.byKey(const Key('server-hit-B')), findsOneWidget);
      expect(find.textContaining('202B'), findsOneWidget);
    });
  }

  testWidgets('repeat tap opens exact B once and retains its clinic', (
    tester,
  ) async {
    seed('B');
    transport.rows = [_row('B', code: '202B')];
    await session.runNow('أحمد');
    await mount(tester);

    final tile = tester.widget<ListTile>(find.byKey(const Key('server-hit-B')));
    tile.onTap!();
    tile.onTap!();
    await tester.pump();

    expect(opened, ['B|Clinic A']);
    expect(engine.requests, 0);
  });

  testWidgets('unmount during cold registry await is safe and never opens', (
    tester,
  ) async {
    transport.rows = [_row('B')];
    await session.runNow('أحمد');
    await mount(tester);
    await tester.tap(find.byKey(const Key('server-hit-B')));
    await tester.pump();
    expect(engine.requests, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    engine.release.complete();
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(opened, isEmpty);
  });

  for (final failedLookup in [false, true]) {
    testWidgets(
      'unmounted phone cold ${failedLookup ? 'failure' : 'success'} never uses context or navigates',
      (tester) async {
        final observer = _NavigationObserver();
        transport.rows = [_row('B')];
        await session.runNow('أحمد');
        await mount(tester, usePhoneNavigation: true, observer: observer);
        await tester.tap(find.byKey(const Key('server-hit-B')));
        await tester.pump();
        expect(engine.requests, 1);
        expect(observer.pushes, 1);
        engine.onRelease = () => seed('B');
        await tester.pumpWidget(const SizedBox.shrink());
        if (failedLookup) {
          engine.release.completeError(
            StateError('controlled cold lookup failure'),
          );
        } else {
          engine.release.complete();
        }
        await tester.pumpAndSettle();

        expect(observer.pushes, 1);
        expect(find.byKey(const Key('app-toast')), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'obsolete cold completion cannot clear the newer intent spinner',
    (tester) async {
      final oldGate = Completer<void>();
      final currentGate = Completer<void>();
      const nextName = 'سالم محمود';
      engine.waitForLookup = (name) async {
        if (name == _name) {
          await oldGate.future;
          seed('B');
        } else {
          await currentGate.future;
          seed('C', name: nextName);
        }
      };
      transport.rows = [_row('B')];
      await session.runNow('أحمد');
      await mount(tester);
      await tester.tap(find.byKey(const Key('server-hit-B')));
      await tester.pump();
      transport.rows = [_row('C', name: nextName)];
      await session.runNow('سالم');
      await tester.pump();
      await tester.tap(find.byKey(const Key('server-hit-C')));
      await tester.pump();
      expect(engine.requests, 2);
      expect(find.byKey(const Key('server-hit-opening')), findsOneWidget);

      oldGate.complete();
      await tester.pump();
      expect(opened, isEmpty);
      expect(find.byKey(const Key('server-hit-opening')), findsOneWidget);
      expect(
        tester.widget<ListTile>(find.byKey(const Key('server-hit-C'))).onTap,
        isNull,
      );

      currentGate.complete();
      await tester.pumpAndSettle();
      expect(opened, ['C|Clinic A']);
      expect(find.byKey(const Key('server-hit-opening')), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'repeated cold taps hydrate once and open only selected exact ID',
    (tester) async {
      transport.rows = [_row('B')];
      await session.runNow('أحمد');
      await mount(tester);
      final tile = tester.widget<ListTile>(
        find.byKey(const Key('server-hit-B')),
      );
      tile.onTap!();
      tile.onTap!();
      await tester.pump();
      expect(engine.requests, 1);
      engine.onRelease = () => seed('B');
      engine.release.complete();
      await tester.pumpAndSettle();
      expect(opened, ['B|Clinic A']);
    },
  );

  for (final invalid in ['wrong ID', 'wrong name', 'retired context']) {
    testWidgets('cold registry $invalid cannot authorize the selected hit', (
      tester,
    ) async {
      transport.rows = [_row('B')];
      await session.runNow('أحمد');
      await mount(tester);
      await tester.tap(find.byKey(const Key('server-hit-B')));
      await tester.pump();
      engine.onRelease = () {
        if (invalid == 'wrong ID') {
          seed('A');
        } else {
          seed('B', name: invalid == 'wrong name' ? 'شخص مختلف' : _name);
        }
      };
      if (invalid == 'retired context') syncContext.invalidate();
      engine.release.complete();
      await tester.pumpAndSettle();
      expect(opened, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  for (final changeClinic in [false, true]) {
    testWidgets(
      'cold open expires on ${changeClinic ? 'clinic' : 'nonempty query'} change',
      (tester) async {
        transport.rows = [_row('B')];
        await session.runNow('أحمد');
        await mount(tester);
        await tester.tap(find.byKey(const Key('server-hit-B')));
        await tester.pump();
        expect(engine.requests, 1);
        engine.onRelease = () => seed('B');
        if (changeClinic) {
          clinicFilter = 'Clinic B';
        } else {
          await session.runNow('استعلام جديد');
        }
        engine.release.complete();
        await tester.pumpAndSettle();

        expect(opened, isEmpty);
        expect(tester.takeException(), isNull);
        if (!changeClinic) expect(session.query, 'استعلام جديد');
      },
    );
  }
}
