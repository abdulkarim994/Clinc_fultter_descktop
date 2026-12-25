import 'dart:async';
import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/cloud/cloud_config.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/engine.dart';
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:dental_clinic_flutter/features/desktop/desktop_gate.dart';
import 'package:dental_clinic_flutter/features/desktop/screens/records_desktop.dart';
import 'package:dental_clinic_flutter/features/desktop/widgets/split_view.dart';
import 'package:dental_clinic_flutter/features/patients/patient_profile_screen.dart';
import 'package:dental_clinic_flutter/features/patients/unified_search_section.dart';
import 'package:dental_clinic_flutter/features/staff/staff_session.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'staff_test_session.dart';
import 'patient_search_scroll_controls.dart';
import 'perf/m222_counting_db.dart';

typedef Json = Map<String, Object?>;

class _SearchTransport implements SyncTransport, UnifiedPatientSearchTransport {
  List<PatientSearchRow> rows = [];
  int requests = 0;

  @override
  Future<PatientSearchResult> searchPatientsV2({
    required String query,
    PatientSearchCursor? after,
    int limit = 21,
  }) async {
    requests++;
    final matches = rows.where((r) => r.name.contains(query)).toList();
    final start = after == null
        ? 0
        : matches.indexWhere((r) => r.id == after.id) + 1;
    return PatientSearchResult.ok(matches.skip(start).take(limit).toList());
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RegistryEngine implements SyncEngine {
  final release = Completer<List<Json>>();
  int requests = 0;

  @override
  Future<List<Json>> searchColdPatientsNow(String query) {
    requests++;
    return release.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

PatientSearchRow _remote(
  String id,
  String name,
  String code, {
  String clinic = 'ع1',
}) => PatientSearchRow(
  id: id,
  name: name,
  fileCode: code,
  clinicId: clinic,
  bucket: 0,
  sortKey: name,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late CountingDb db;
  late Repositories repos;
  late ProviderContainer container;
  late _SearchTransport transport;
  late _RegistryEngine engine;
  late Map<String, Object?> staff;
  var online = true;

  setUp(() {
    syncFlags.resetForTest();
    syncFlags.phoneIdentity = true;
    syncFlags.coldNameSearch = true;
    debugForceDesktopUi = true;
    directory = Directory.systemTemp.createTempSync('phase4_desktop_');
    db = CountingDb(LocalDb.open(':memory:'));
    repos = Repositories(db);
    repos.settings.set('app.config', {
      'clinics': ['ع1', 'ع2'],
      'services': ['حشو'],
      'payments': ['كاش'],
    });
    online = true;
    transport = _SearchTransport();
    engine = _RegistryEngine();
    staff = {...testAdminStaff};
    final context = SyncContext(
      db: db,
      repos: repos,
      transport: transport,
      isOnline: () => online,
    );
    container = ProviderContainer(
      overrides: [
        currentStaffProvider.overrideWith((ref) => staff),
        dbDirProvider.overrideWithValue(directory.path),
        localDbProvider.overrideWithValue(db),
        reposProvider.overrideWithValue(repos),
        cloudConfigProvider.overrideWithValue(
          const CloudConfig(
            supabaseUrl: 'https://example.invalid',
            anonKey: 'test',
          ),
        ),
        transportProvider.overrideWithValue(transport),
        syncContextProvider.overrideWithValue(context),
        syncEngineProvider.overrideWithValue(engine),
        patientProfileHistoryFetcherProvider.overrideWithValue(
          (_, _) async =>
              const PatientHistoryOutcome(merged: 0, ok: true, capped: false),
        ),
      ],
    );
  });

  tearDown(() {
    container.dispose();
    db.close();
    directory.deleteSync(recursive: true);
    debugForceDesktopUi = null;
    syncFlags.resetForTest();
  });

  void seed(
    String id,
    String name,
    String code, {
    bool visit = false,
    String clinic = 'ع1',
  }) {
    repos.patients.upsertLocal({
      'id': id,
      'name': name,
      'phone': '0911111111',
      'clinic': clinic,
      'clinic_id': clinic,
      'file_code': code,
    });
    if (visit) {
      repos.records.upsertLocal({
        'id': 'visit-$id',
        'patient_id': id,
        'name': name,
        'phone': '0911111111',
        'clinic': clinic,
        'date': '2026-12-06',
        'service': 'حشو',
        'amount': 150,
        'payment': 'كاش',
      });
    }
  }

  Future<void> mount(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          builder: (_, child) =>
              Directionality(textDirection: TextDirection.rtl, child: child!),
          home: const Scaffold(body: DesktopRecordsScreen()),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<void> search(WidgetTester tester, String query) async {
    await tester.enterText(find.byKey(const Key('dr-patient-search')), query);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 650));
    await tester.pump();
  }

  Future<void> tap(WidgetTester tester, String key) async {
    final finder = find.byKey(Key(key));
    expect(finder, findsOneWidget);
    await tester.ensureVisible(finder);
    await tester.pump();
    expect(finder.hitTestable(), findsOneWidget);
    await tester.tap(finder);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump();
  }

  Future<void> finishRegistry(WidgetTester tester) async {
    // The engine completer is created in setUp's real async zone. Drain that
    // zone as well as fake frames so the opener genuinely completes in-test.
    await tester.runAsync(() async {
      engine.release.complete([]);
      await Future<void>(() {});
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
  }

  PatientProfileScreen profile(WidgetTester tester) =>
      tester.widget<PatientProfileScreen>(find.byType(PatientProfileScreen));

  Set<String> renderedIds(WidgetTester tester) => tester
      .widgetList<ListTile>(find.byType(ListTile))
      .map((w) => w.key)
      .whereType<ValueKey<String>>()
      .map((k) => k.value)
      .where((k) => k.startsWith('server-hit-') || k.startsWith('local-hit-'))
      .map((k) => k.substring(k.indexOf('-hit-') + 5))
      .toSet();

  testWidgets(
    'namesake local A and remote B show their own codes and open exact embedded IDs',
    (tester) async {
      seed('patient-a', 'سالم', '143XJ', visit: true);
      transport.rows = [_remote('patient-b', 'سالم', '245XJ')];
      await mount(tester);
      await search(tester, 'سالم');
      expect(renderedIds(tester), {'patient-a', 'patient-b'});
      expect(find.textContaining('143XJ'), findsOneWidget);
      expect(find.textContaining('245XJ'), findsOneWidget);
      expect(find.byKey(const Key('dr-patient-card-سالم')), findsNothing);
      await tap(tester, 'local-hit-patient-a');
      expect(profile(tester).patientId, 'patient-a');
      expect(profile(tester).clinic, 'ع1');
      expect(find.byType(DetailHost), findsOneWidget);
      await search(tester, 'سالم');
      await tap(tester, 'server-hit-patient-b');
      expect(engine.requests, 1);
      final session = tester
          .widget<UnifiedSearchServerSection>(
            find.byType(UnifiedSearchServerSection),
          )
          .session;
      final tokenAtOpen = session.token;
      seed('patient-b', 'سالم', '245XJ');
      await finishRegistry(tester);
      expect(
        profile(tester).patientId,
        'patient-b',
        reason:
            'token $tokenAtOpen -> ${session.token}; query ${session.query}; '
            'registry B ${repos.patients.getById('patient-b')?['id']}; '
            'opening ${find.byKey(const Key('server-hit-opening')).evaluate().length}',
      );
      expect(profile(tester).clinic, 'ع1');
      expect(find.byType(DesktopRecordsScreen), findsOneWidget);
    },
  );

  testWidgets(
    'offline registry-only 45 matches expose exact local 20 then 40 then 45 IDs',
    (tester) async {
      online = false;
      for (var i = 0; i < 45; i++) {
        seed('local-${i.toString().padLeft(2, '0')}', 'سالم', '${14300 + i}');
      }
      await mount(tester);
      await tap(tester, 'dr-clinic-card-ع1');
      await search(tester, 'سالم');
      Set<String> expected(int count) => {
        for (var i = 0; i < count; i++) 'local-${i.toString().padLeft(2, '0')}',
      };
      expect(renderedIds(tester), expected(20));
      await scrollToNextPatientSearchPage(tester);
      expect(renderedIds(tester), expected(40));
      await scrollToNextPatientSearchPage(tester);
      expect(renderedIds(tester), expected(45));
      expect(find.byKey(const Key('server-search-more')), findsNothing);
      expect(transport.requests, 0);
      await tap(tester, 'dr-clinic-open-back');
      expect(renderedIds(tester), expected(20));
      expect(find.byKey(const Key('server-search-more')), findsOneWidget);
    },
  );

  testWidgets(
    'mixed twenty-local twenty-remote query resets budget across clinics and opens exact new-clinic ID',
    (tester) async {
      String id(String source, int i) =>
          '$source-${i.toString().padLeft(2, '0')}';
      final localIds = {for (var i = 0; i < 20; i++) id('local', i)};
      final firstClinicIds = {
        ...localIds,
        for (var i = 0; i < 20; i++) id('remote', i),
      };
      final secondClinicIds = {for (var i = 20; i < 25; i++) id('remote', i)};
      for (var i = 0; i < 20; i++) {
        seed(id('local', i), 'سالم', '${14300 + i}');
      }
      transport.rows = [
        for (var i = 0; i < 25; i++)
          _remote(
            id('remote', i),
            'سالم',
            '${24500 + i}',
            clinic: i < 20 ? 'ع1' : 'ع2',
          ),
      ];
      await mount(tester);
      await tap(tester, 'dr-clinic-card-ع1');
      await search(tester, 'سالم');
      expect(renderedIds(tester), localIds);
      await scrollToNextPatientSearchPage(tester);
      expect(renderedIds(tester), firstClinicIds);
      expect(find.byKey(const Key('dr-patient-card-سالم')), findsNothing);

      // The real back control changes presentation scope without changing text.
      // Its new session budget must be twenty, not the previous scope's forty.
      await tap(tester, 'dr-clinic-open-back');
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('dr-patient-search')))
            .controller!
            .text,
        'سالم',
      );
      expect(renderedIds(tester), localIds);
      await scrollToNextPatientSearchPage(tester);
      expect(renderedIds(tester), firstClinicIds);
      await scrollToNextPatientSearchPage(tester);
      expect(renderedIds(tester), {...firstClinicIds, ...secondClinicIds});
      expect(find.byKey(const Key('server-search-more')), findsNothing);

      // All names/phones are equal; only this second-clinic PID may open.
      await tap(tester, 'server-hit-remote-24');
      expect(engine.requests, 1);
      seed('remote-24', 'سالم', '24524', clinic: 'ع2');
      await finishRegistry(tester);
      expect(profile(tester).patientId, 'remote-24');
      expect(profile(tester).clinic, 'ع2');
      expect(find.byType(DetailHost), findsOneWidget);
      await search(tester, 'سالم');
      expect(renderedIds(tester), secondClinicIds);
      expect(find.textContaining('24524'), findsWidgets);
      expect(profile(tester).patientId, 'remote-24');
      expect(find.byKey(const Key('server-search-more')), findsNothing);
    },
  );

  testWidgets(
    'late pending registry open A cannot erase newer nonempty query B',
    (tester) async {
      transport.rows = [
        _remote('remote-a', 'سالم', '143XJ'),
        _remote('remote-b', 'مازن', '245XJ'),
      ];
      await mount(tester);
      await search(tester, 'سالم');
      await tap(tester, 'server-hit-remote-a');
      expect(engine.requests, 1);
      await search(tester, 'مازن');
      seed('remote-a', 'سالم', '143XJ');
      await finishRegistry(tester);
      final field = tester.widget<TextField>(
        find.byKey(const Key('dr-patient-search')),
      );
      expect(field.controller!.text, 'مازن');
      expect(find.byType(PatientProfileScreen), findsNothing);
      expect(renderedIds(tester), {'remote-b'});
    },
  );

  testWidgets(
    'rich filter is explicitly local only and changed sort clears keyboard target',
    (tester) async {
      seed('patient-a', 'سالم', '143XJ', visit: true);
      transport.rows = [_remote('remote-b', 'سالم', '245XJ')];
      await mount(tester);
      await tap(tester, 'dr-clinic-card-ع1');
      // Focus a browse row, then change the actual view through its tools menu.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tap(tester, 'dr-tools');
      await tap(tester, 'dr-sort-name');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(find.byType(PatientProfileScreen), findsNothing);
      await search(tester, 'سالم');
      expect(find.textContaining('محلي'), findsWidgets);
      expect(find.byKey(const Key('server-hit-remote-b')), findsNothing);
      expect(transport.requests, 0);
      final richCard = find.byKey(const Key('dr-patient-card-سالم'));
      expect(
        find.descendant(of: richCard, matching: find.text('150')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: richCard, matching: find.textContaining('143XJ')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'already opened embedded detail remains while refining master query',
    (tester) async {
      seed('patient-a', 'سالم', '143XJ');
      seed('patient-b', 'مازن', '245XJ');
      await mount(tester);
      await search(tester, 'سالم');
      await tap(tester, 'dr-patient-card-سالم');
      final state = tester.state(find.byType(PatientProfileScreen));
      await search(tester, 'مازن');
      expect(profile(tester).patientId, 'patient-a');
      expect(tester.state(find.byType(PatientProfileScreen)), same(state));
      expect(renderedIds(tester), {'patient-b'});
      expect(find.byType(DetailHost), findsOneWidget);
    },
  );

  testWidgets(
    'ordinary thin query never reads legacy aggregate histories or opens an ignored row by keyboard',
    (tester) async {
      seed('patient-a', 'سالم', '143XJ', visit: true);
      await mount(tester);
      await tap(tester, 'dr-clinic-card-ع1');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      db.reset();
      await search(tester, 'سالم');
      expect(renderedIds(tester), {'patient-a'});
      expect(
        db.bySql.keys.where(
          (sql) => RegExp(
            r'SELECT\s+\*\s+FROM\s+(records|prosthetics|debts|debt_payments)',
            caseSensitive: false,
          ).hasMatch(sql),
        ),
        isEmpty,
      );
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(find.byType(PatientProfileScreen), findsNothing);
    },
  );

  testWidgets(
    'live revocation clears selected clinic and retained search metadata',
    (tester) async {
      seed('patient-a', 'سالم', '143XJ', visit: true);
      await mount(tester);
      await tap(tester, 'dr-clinic-card-ع1');
      await search(tester, 'سالم');
      expect(renderedIds(tester), {'patient-a'});
      expect(find.byKey(const Key('dr-clinic-open-name')), findsOneWidget);
      container.read(membershipProvider.notifier).markRevoked();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(renderedIds(tester), isEmpty);
      expect(find.byKey(const Key('dr-clinic-open-name')), findsNothing);
      expect(find.byType(PatientProfileScreen), findsNothing);
    },
  );

  testWidgets(
    'shared patient home clinic outside staff permit still opens linked permitted clinical pane',
    (tester) async {
      seed('shared-pid', 'سالم', '143XJ', visit: true);
      repos.patients.upsertLocal({
        ...repos.patients.getById('shared-pid')!,
        'clinic': 'ع2',
        'clinic_id': 'ع2',
      });
      staff = {
        ...testAdminStaff,
        'clinics': ['ع1'],
      };
      await mount(tester);
      await search(tester, 'سالم');
      expect(renderedIds(tester), {'shared-pid'});
      await tap(tester, 'local-hit-shared-pid');
      expect(profile(tester).patientId, 'shared-pid');
      expect(profile(tester).clinic, 'ع1');
      expect(find.byType(DetailHost), findsOneWidget);
    },
  );
}
