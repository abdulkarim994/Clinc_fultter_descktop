/// Real-screen witnesses for legacy no-loss/no-eager-map search guards.
library;

import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/features/patients/patient_profile_screen.dart'
    show PatientProfileScreen;
import 'package:dental_clinic_flutter/features/patients/patients_tab.dart'
    show PatientsTab, patientMapProvider;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'staff_test_session.dart';

class _LandingGuardHarness {
  _LandingGuardHarness(WidgetTester tester) {
    final directory = Directory.systemTemp.createTempSync('search_guard_');
    addTearDown(() => directory.deleteSync(recursive: true));
    db = LocalDb.open(':memory:');
    addTearDown(db.close);
    final repos = Repositories(db);
    final transport = FakeSyncServer();
    repos.settings.set('app.config', {
      'clinics': ['Guard Clinic'],
      'services': ['Test'],
      'payments': ['Cash'],
    });
    container = ProviderContainer(
      overrides: [
        staffAdminSession(),
        dbDirProvider.overrideWithValue(directory.path),
        localDbProvider.overrideWithValue(db),
        reposProvider.overrideWithValue(repos),
        transportProvider.overrideWithValue(transport),
        cloudConfigProvider.overrideWithValue(null),
        supabaseAuthProvider.overrideWithValue(null),
        syncContextProvider.overrideWithValue(
          SyncContext(
            db: db,
            repos: repos,
            transport: transport,
            isOnline: () => false,
          ),
        ),
        patientMapProvider.overrideWith((ref) {
          aggregateMapBuilds++;
          return const {};
        }),
      ],
    );
    addTearDown(container.dispose);
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
  }

  late final LocalDb db;
  late final ProviderContainer container;
  int aggregateMapBuilds = 0;

  void seed(int index) {
    final suffix = index.toString().padLeft(3, '0');
    final row = {
      'id': 'guard-$suffix',
      'name': 'Search $suffix',
      'clinic': 'Guard Clinic',
    };
    db.execute(
      'INSERT INTO patients(id,name,phone,file_code,clinic_id,data,_deleted) '
      'VALUES(?,?,?,?,?,?,0)',
      [row['id'], row['name'], '', '', row['clinic'], jsonEncode(row)],
    );
  }

  Future<void> mount(WidgetTester tester) async {
    tester.view.physicalSize = const Size(440, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: Scaffold(body: PatientsTab())),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> search(WidgetTester tester, String query) async {
    final field = find.byKey(const Key('patient-search'));
    if (field.evaluate().isEmpty) {
      // The landing list virtualizes the header after paging to its footer.
      await tester.scrollUntilVisible(
        field,
        -500,
        scrollable: find.byType(Scrollable).first,
        maxScrolls: 100,
      );
    }
    await tester.ensureVisible(field);
    await tester.enterText(field, query);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 650));
    await tester.pump();
  }

  List<String> renderedIds(WidgetTester tester) => [
    for (final tile in tester.widgetList<ListTile>(find.byType(ListTile)))
      if (tile.key case ValueKey<String>(value: final key))
        if (key.startsWith('local-hit-')) key.substring('local-hit-'.length),
  ];
}

Future<void> verifyLandingSearchDoesNotLosePagedResults(
  WidgetTester tester,
) async {
  final harness = _LandingGuardHarness(tester);
  for (var i = 0; i < 62; i++) {
    harness.seed(i);
  }
  await harness.mount(tester);
  // Query the tail before any broad enumeration can populate a result cache.
  await harness.search(tester, 'Search 061');
  expect(harness.renderedIds(tester).first, 'guard-061');
  expect(harness.aggregateMapBuilds, 0);
  await harness.search(tester, 'Search');
  for (final count in [20, 40, 60, 62]) {
    expect(harness.renderedIds(tester), [
      for (var i = 0; i < count; i++) 'guard-${i.toString().padLeft(3, '0')}',
    ]);
    expect(harness.aggregateMapBuilds, 0);
    final more = find.byKey(const Key('server-search-more'));
    if (count < 62) {
      expect(more, findsOneWidget);
      await tester.ensureVisible(more);
      await tester.pumpAndSettle();
      await tester.tap(more);
      await tester.pumpAndSettle();
    } else {
      expect(more, findsNothing);
    }
  }
  await harness.search(tester, 'Search 061');
  expect(harness.renderedIds(tester).first, 'guard-061');
  expect(harness.aggregateMapBuilds, 0);
  expect(tester.takeException(), isNull);
}

Future<void> verifyEmptyLandingDoesNotBuildPatientMap(
  WidgetTester tester,
) async {
  final harness = _LandingGuardHarness(tester)..seed(0);
  await harness.mount(tester);
  expect(find.byKey(const Key('clinic-card-Guard Clinic')), findsOneWidget);
  expect(find.byKey(const Key('patient-search')), findsOneWidget);
  expect(find.byKey(const Key('local-hit-guard-000')), findsNothing);
  expect(harness.aggregateMapBuilds, 0);
  // Positive control: the provider spy is active, not an unwired counter.
  harness.container.read(patientMapProvider);
  expect(harness.aggregateMapBuilds, 1);
  expect(tester.takeException(), isNull);
}

/// Real search -> exact registry opener -> real profile header, not call spelling.
Future<void> verifyProfileHeaderUsesExactRegistryIdentity(
  WidgetTester tester,
) async {
  final harness = _LandingGuardHarness(tester);
  harness.db.setOwnerUid('guard-owner');
  for (final suffix in ['selected', 'namesake']) {
    final row = {
      'id': 'guard-$suffix',
      'name': 'Guard Namesake',
      'clinic': 'Guard Clinic',
      'fileCode': suffix == 'selected' ? '701AA' : '902BB',
    };
    harness.db.execute(
      'INSERT INTO patients(id,name,phone,file_code,clinic_id,data,_deleted) '
      'VALUES(?,?,?,?,?,?,0)',
      [
        row['id'],
        row['name'],
        '',
        row['fileCode'],
        row['clinic'],
        jsonEncode(row),
      ],
    );
  }
  await harness.mount(tester);
  await harness.search(tester, 'Guard Namesake');
  for (final (id, ownCode, otherCode) in [
    ('guard-selected', '701AA', '902BB'),
    ('guard-namesake', '902BB', '701AA'),
  ]) {
    await tester.tap(find.byKey(Key('local-hit-$id')));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<PatientProfileScreen>(find.byType(PatientProfileScreen))
          .patientId,
      id,
    );
    final header = find.byKey(const Key('pp-header-file-code'));
    expect(header, findsOneWidget);
    final headerText = tester
        .widgetList<Text>(
          find.descendant(of: header, matching: find.byType(Text)),
        )
        .map((text) => text.data ?? '')
        .join(' ');
    expect(headerText, contains(ownCode));
    expect(headerText, isNot(contains(otherCode)));
    await tester.tap(find.byKey(const Key('pp-back')));
    await tester.pumpAndSettle();
  }

  // A stale result must not borrow the surviving namesake's registry identity.
  harness.db.execute(
    "UPDATE patients SET _deleted = 1 WHERE id = 'guard-selected'",
  );
  expect(
    tester
        .widget<ListTile>(find.byKey(const Key('local-hit-guard-selected')))
        .onTap,
    isNotNull,
  );
  await tester.tap(find.byKey(const Key('local-hit-guard-selected')));
  await tester.pumpAndSettle();
  expect(find.byKey(const Key('pp-header-file-code')), findsNothing);
  expect(find.byType(PatientProfileScreen), findsNothing);
  expect(find.byKey(const Key('patient-search')), findsOneWidget);

  final changed = jsonEncode({
    'id': 'guard-selected',
    'name': 'Unrelated Changed Name',
    'clinic': 'Guard Clinic',
    'fileCode': '701AA',
  });
  harness.db.execute(
    "UPDATE patients SET _deleted = 0, name = ?, data = ? WHERE id = 'guard-selected'",
    ['Unrelated Changed Name', changed],
  );
  expect(
    tester
        .widget<ListTile>(find.byKey(const Key('local-hit-guard-selected')))
        .onTap,
    isNotNull,
  );
  await tester.tap(find.byKey(const Key('local-hit-guard-selected')));
  await tester.pumpAndSettle();
  expect(find.byKey(const Key('pp-header-file-code')), findsNothing);
  expect(find.byType(PatientProfileScreen), findsNothing);
  expect(find.byKey(const Key('patient-search')), findsOneWidget);
  expect(tester.takeException(), isNull);
}
