import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/cloud/membership_transport.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/features/patients/patients_tab.dart';
import 'package:dental_clinic_flutter/features/patients/patient_profile_screen.dart';
import 'package:dental_clinic_flutter/features/staff/staff_session.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import 'perf/m222_counting_db.dart';
import 'staff_test_session.dart';

class _LegacyDb extends CountingDb {
  _LegacyDb(super.inner);
  final projections = <Map<String, Object?>>[];
  final sql = <String>[];

  @override
  List<Map<String, Object?>> query(String query, [List<Object?> args = const []]) {
    final rows = super.query(query, args);
    sql.add(query);
    if (RegExp(r'\b(records|prosthetics|debts)\b').hasMatch(query)) {
      projections.addAll(rows);
    }
    return rows;
  }
}

class _NavigationTrace extends NavigatorObserver {
  int pushes = 0;
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    pushes++;
    super.didPush(route, previousRoute);
  }
}

void main() {
  late Directory dir;
  late _LegacyDb db;
  late Repositories repos;
  late ProviderContainer container;
  late DateTime now;
  late SyncContext sync;
  late Override staffOverride;
  late _NavigationTrace navigation;

  List<Override> overrides({LocalDb? database, Repositories? repositories, SyncContext? context}) => [
    staffOverride,
    dbDirProvider.overrideWithValue(dir.path),
    localDbProvider.overrideWithValue(database ?? db),
    reposProvider.overrideWithValue(repositories ?? repos),
    cloudConfigProvider.overrideWithValue(null),
    supabaseAuthProvider.overrideWithValue(null),
    membershipClockProvider.overrideWithValue(() => now),
    syncContextProvider.overrideWithValue(context ?? sync),
  ];

  setUp(() {
    dir = Directory.systemTemp.createTempSync('phase4_legacy_');
    db = _LegacyDb(LocalDb.open(':memory:'));
    repos = Repositories(db);
    now = DateTime.utc(2026, 12, 6);
    repos.settings.set('app.config', {
      'clinics': ['Clinic A', 'Clinic B'],
      'services': ['Test'],
      'payments': ['Cash'],
    });
    final server = FakeSyncServer();
    sync = SyncContext(db: db, repos: repos, transport: server, isOnline: () => false);
    staffOverride = staffAdminSession();
    navigation = _NavigationTrace();
    container = ProviderContainer(overrides: overrides());
  });

  tearDown(() {
    container.dispose();
    db.close();
    dir.deleteSync(recursive: true);
  });

  void record(String id, String name, {
    String clinic = 'Clinic A', String? pid, String? owner,
    String phone = '', Object? payment = false,
  }) {
    repos.records.bulkUpsert([{
      'id': id, 'name': name, 'patient_name': name,
      'clinic': clinic, 'patient_id': pid, 'owner_uid': owner,
      'phone': phone, 'date': '2026-07-20', 'service': 'Source service $id',
      'notes': 'Source note $id', 'amount': 12500,
      'isDebtPayment': payment,
    }]);
  }

  void registry(String id, String name) => db.execute(
    'INSERT INTO patients(id,name,phone,file_code,clinic_id,_deleted) '
    'VALUES(?,?,?,?,?,0)', [id, name, '0999999999', '999ZZ', 'Clinic A'],
  );

  void membership(List<String> clinics) {
    db.setOwnerUid('owner');
    final value = Membership(
      tenantId: 'owner', role: 'clinic', clinics: clinics, active: true,
      leaseDays: 1, lastRenewedAt: now, epoch: 1, isOwner: false,
    );
    db.execute('INSERT OR REPLACE INTO sync_meta(key,value) VALUES(?,?)',
      ['membership.cache', jsonEncode(value.toJson())]);
  }

  Future<void> mount(WidgetTester t, {bool clinic = false}) async {
    t.view.physicalSize = const Size(440, 1000);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(navigatorObservers: [navigation], home: Scaffold(body: clinic
        ? const ClinicPatientsScreen(clinicName: 'Clinic A')
        : const PatientsTab())),
    ));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
  }

  Future<void> search(WidgetTester t, String query, {bool clinic = false}) async {
    await t.enterText(find.byKey(Key(clinic ? 'cp-search' : 'patient-search')), query);
    await t.pump();
    await t.pump(const Duration(milliseconds: 650));
    await t.pump();
  }

  Finder card(String id, {String table = 'records'}) =>
    find.byKey(Key('legacy-history-$table-$id'));

  ListTile tile(WidgetTester t, String id) => t.widget<ListTile>(card(id));

  TextField input(WidgetTester t, bool clinic) =>
    t.widget<TextField>(find.byKey(Key(clinic ? 'cp-search' : 'patient-search')));

  void change(TextField field, String text, {bool notify = true}) {
    field.controller!.text = text;
    if (notify) field.onChanged!(text);
  }

  void noImmediateWork(VoidCallback callback) {
    db.sql.clear();
    final pushes = navigation.pushes;
    callback();
    expect(db.sql, isEmpty, reason: 'Obsolete callbacks must reject before even reading scope SQL');
    expect(navigation.pushes, pushes, reason: 'A dead/unavailable route is still stale navigation');
  }

  for (final clinic in [false, true]) {
    for (final more in [false, true]) {
      for (final restore in [false, true]) {
        testWidgets('${clinic ? 'clinic' : 'landing'} retained ${more ? 'More' : 'tap'} rejects ${restore ? 'A-B-A' : 'A-B'} before and after replacement frame', (t) async {
          for (var i = 0; i < 21; i++) {
            record('a${i.toString().padLeft(2, '0')}', 'Intent Alpha');
          }
          record('b', 'Intent Beta');
          await mount(t, clinic: clinic);
          await search(t, 'Alpha', clinic: clinic);
          final VoidCallback old = more
            ? t.widget<TextButton>(find.byKey(const Key('legacy-history-more'))).onPressed!
            : tile(t, 'a00').onTap!;
          final field = input(t, clinic);
          change(field, 'Beta');
          if (restore) change(field, 'Alpha');
          noImmediateWork(old); // No pump between onChanged and callback.
          await t.pump();
          await t.pump(const Duration(milliseconds: 650));
          await t.pump();
          noImmediateWork(old); // A new widget configuration cannot bless old closures.
          expect(find.byKey(const Key('legacy-history-screen')), findsNothing);
          if (!restore) await search(t, 'Alpha', clinic: clinic);
          if (more) {
            t.widget<TextButton>(find.byKey(const Key('legacy-history-more'))).onPressed!();
            await t.pump();
            expect(card('a20'), findsOneWidget);
            expect(find.byKey(const Key('legacy-history-more')), findsNothing);
          } else {
            tile(t, 'a00').onTap!();
            await t.pumpAndSettle();
            expect(find.text('Source service a00'), findsOneWidget);
          }
          await t.pumpWidget(const SizedBox.shrink());
        });
      }
    }

    for (final restore in [false, true]) {
      testWidgets('${clinic ? 'clinic' : 'landing'} opened route retires on unobserved ${restore ? 'A-B-A' : 'A-B'} intent', (t) async {
        record('a', 'Intent Alpha');
        await mount(t, clinic: clinic);
        await search(t, 'Alpha', clinic: clinic);
        final field = input(t, clinic);
        tile(t, 'a').onTap!();
        await t.pumpAndSettle();
        expect(find.text('Source note a'), findsOneWidget);
        change(field, 'Beta');
        if (restore) change(field, 'Alpha');
        db.sql.clear();
        await t.pump(const Duration(seconds: 1));
        await t.pump();
        expect(find.byKey(const Key('legacy-history-unavailable')), findsOneWidget);
        expect(find.text('Source note a'), findsNothing);
        expect(db.sql.where((s) => s.contains(' AS notes')), isEmpty);
        await t.pump(const Duration(seconds: 1));
        expect(find.byKey(const Key('legacy-history-unavailable')), findsOneWidget);
        await t.pumpWidget(const SizedBox.shrink());
      });
    }

    testWidgets('${clinic ? 'clinic' : 'landing'} programmatic controller clear/restore invalidates retained source', (t) async {
      record('a', 'Intent Alpha');
      await mount(t, clinic: clinic);
      await search(t, 'Alpha', clinic: clinic);
      final tap = tile(t, 'a').onTap!;
      final field = input(t, clinic);
      field.controller!.clear();
      change(field, 'Alpha', notify: false);
      noImmediateWork(tap);
      await t.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('${clinic ? 'clinic' : 'landing'} unchanged caret does not retire current source', (t) async {
      record('a', 'Intent Alpha');
      await mount(t, clinic: clinic);
      await search(t, 'Alpha', clinic: clinic);
      final tap = tile(t, 'a').onTap!;
      input(t, clinic).controller!.selection = const TextSelection.collapsed(offset: 0);
      tap();
      await t.pumpAndSettle();
      expect(find.text('Source service a'), findsOneWidget);
      await t.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('${clinic ? 'clinic' : 'landing'} restored search mode cannot revive retained tap or More', (t) async {
      for (var i = 0; i < 21; i++) { record('a$i', 'Intent Alpha'); }
      await mount(t, clinic: clinic);
      await search(t, 'Alpha', clinic: clinic);
      final tap = tile(t, 'a0').onTap!;
      final more = t.widget<TextButton>(find.byKey(const Key('legacy-history-more'))).onPressed!;
      if (clinic) {
        final tools = t.widget<PopupMenuButton<String>>(find.byKey(const Key('cp-tools')));
        tools.onSelected!('mode:phone');
        tools.onSelected!('mode:name');
      } else {
        final tools = t.widget<PopupMenuButton<bool>>(find.byKey(const Key('search-phone-mode')));
        tools.onSelected!(true);
        tools.onSelected!(false);
      }
      noImmediateWork(tap);
      noImmediateWork(more);
      await t.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('landing external seed A-B-A before a frame invalidates retained tap and More', (t) async {
    for (var i = 0; i < 21; i++) { record('a$i', 'Intent Alpha'); }
    await mount(t);
    await search(t, 'Alpha');
    final tap = tile(t, 'a0').onTap!;
    final more = t.widget<TextButton>(find.byKey(const Key('legacy-history-more'))).onPressed!;
    container.read(patientSearchProvider.notifier).state = 'Beta';
    container.read(patientSearchProvider.notifier).state = 'Alpha';
    noImmediateWork(tap);
    noImmediateWork(more);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('landing own debounced provider echo preserves the opened current route', (t) async {
    record('a', 'Intent Alpha');
    await mount(t);
    change(input(t, false), 'Alpha');
    await t.pump(); // Render the legacy source before the 280ms provider echo.
    tile(t, 'a').onTap!();
    await t.pumpAndSettle();
    await t.pump(const Duration(milliseconds: 650));
    expect(container.read(patientSearchProvider), 'Alpha');
    expect(find.text('Source note a'), findsOneWidget);
    expect(find.byKey(const Key('legacy-history-unavailable')), findsNothing);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('clinic rich-filter restoration cannot revive old callbacks', (t) async {
    for (var i = 0; i < 21; i++) { record('a$i', 'Intent Alpha'); }
    await mount(t, clinic: true);
    await search(t, 'Alpha', clinic: true);
    final tap = tile(t, 'a0').onTap!;
    final more = t.widget<TextButton>(find.byKey(const Key('legacy-history-more'))).onPressed!;
    final tools = t.widget<PopupMenuButton<String>>(find.byKey(const Key('cp-tools')));
    tools.onSelected!('debt');
    tools.onSelected!('debt');
    noImmediateWork(tap);
    noImmediateWork(more);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('retained tap after origin disposal touches neither SQL nor navigation', (t) async {
    record('a', 'Intent Alpha');
    await mount(t);
    await search(t, 'Alpha');
    final tap = tile(t, 'a').onTap!;
    await t.pumpWidget(const SizedBox.shrink());
    noImmediateWork(tap);
  });

  testWidgets('clinic replacement A-B-A retires old callbacks but permits new selection', (t) async {
    for (var i = 0; i < 21; i++) { record('a$i', 'Intent Alpha'); }
    await mount(t, clinic: true);
    await search(t, 'Alpha', clinic: true);
    final tap = tile(t, 'a0').onTap!;
    final more = t.widget<TextButton>(find.byKey(const Key('legacy-history-more'))).onPressed!;
    for (final clinic in ['Clinic B', 'Clinic A']) {
      await t.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: MaterialApp(navigatorObservers: [navigation], home: Scaffold(
          body: ClinicPatientsScreen(clinicName: clinic))),
      ));
    }
    noImmediateWork(tap);
    noImmediateWork(more);
    tile(t, 'a0').onTap!();
    await t.pumpAndSettle();
    expect(find.text('Source service a0'), findsOneWidget);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Arabic bulk history is searchable and opens the exact source read-only', (t) async {
    record('r1', 'أحمد الطيّب');
    record('r2', 'احمد سالم', clinic: 'Clinic B');
    record('r3', 'خالد المهدي');
    await mount(t);
    await search(t, 'أَحْمَد');
    expect(card('r1'), findsOneWidget);
    expect(card('r2'), findsOneWidget);
    expect(card('r3'), findsNothing);
    expect(find.byKey(const Key('legacy-history-local-label')), findsOneWidget);
    final writes = db.writes;
    await t.tap(card('r1'));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('legacy-history-screen')), findsOneWidget);
    expect(find.text('Source service r1'), findsOneWidget);
    expect(find.text('Source note r1'), findsOneWidget);
    expect(find.text('Source service r2'), findsNothing);
    expect(find.byType(PatientProfileScreen), findsNothing);
    expect(find.byType(TextField), findsNothing);
    expect(db.writes, writes);
    expect(db.query('SELECT id FROM patients'), isEmpty);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('local no-phone long-name alias opens real historical content', (t) async {
    repos.records.upsertLocal({
      'id': 'r1', 'name': 'عبدالرحمن الهاشمي الطويل',
      'clinic': 'Clinic A', 'service': 'حشو عصب تجميلي',
    });
    await mount(t);
    await search(t, 'عبدالرحمن');
    await t.tap(find.byKey(const Key('patient-card-عبدالرحمن الهاشمي الطويل')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('legacy-history-screen')), findsOneWidget);
    expect(find.text('حشو عصب تجميلي'), findsOneWidget);
    expect(find.byType(PatientProfileScreen), findsNothing);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('canonical namesake stays separate and lends no metadata to history', (t) async {
    registry('canonical', 'Namesake');
    record('legacy', 'Namesake', phone: '0912345678');
    record('linked', 'Namesake', pid: 'canonical');
    await mount(t);
    await search(t, 'Namesake');
    expect(find.byKey(const Key('local-hit-canonical')), findsOneWidget);
    expect(card('legacy'), findsOneWidget);
    expect(card('linked'), findsNothing);
    await t.ensureVisible(card('legacy'));
    await t.tap(card('legacy'));
    await t.pumpAndSettle();
    expect(find.text('Source service legacy'), findsOneWidget);
    expect(find.text('Source service linked'), findsNothing);
    expect(find.textContaining('999ZZ'), findsNothing);
    expect(find.textContaining('0999999999'), findsNothing);
    expect(find.byType(PatientProfileScreen), findsNothing);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('stored phone is a normalized query fact, never a file-code match', (t) async {
    record('phone', 'Phone legacy', phone: '+218 91 234 5678');
    await mount(t);
    await search(t, '٠٩١٢٣٤٥٦٧٨');
    expect(card('phone'), findsOneWidget);
    await search(t, '999ZZ');
    expect(card('phone'), findsNothing);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('source-specific creators exclude orphan debt and truthy payment rows', (t) async {
    record('visit', 'Creator');
    record('payment', 'Creator', payment: true);
    record('text-payment', 'Creator', payment: 'false');
    repos.debts.upsertLocal({'id': 'debt', 'name': 'Creator', 'clinic': 'Clinic A'});
    repos.prosthetics.upsertLocal({'id': 'pros', 'name': 'Creator', 'clinic': 'Clinic A'});
    await mount(t);
    await search(t, 'Creator');
    expect(card('visit'), findsOneWidget);
    expect(card('pros', table: 'prosthetics'), findsOneWidget);
    expect(card('payment'), findsNothing);
    expect(card('text-payment'), findsNothing);
    expect(card('debt', table: 'debts'), findsNothing);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('owner, member, staff and selected-clinic fences intersect', (t) async {
    record('a', 'Scoped', owner: 'owner');
    record('b', 'Scoped', clinic: 'Clinic B', owner: 'owner');
    record('foreign', 'Scoped', owner: 'foreign');
    record('null-owner', 'Scoped');
    membership(['Clinic A', 'Clinic B']);
    container.read(currentStaffProvider.notifier).state = {
      'id': 'staff', 'role': 'admin', 'clinics': ['Clinic A'],
    };
    await mount(t, clinic: true);
    await search(t, 'Scoped', clinic: true);
    expect(card('a'), findsOneWidget);
    expect(card('null-owner'), findsOneWidget);
    expect(card('b'), findsNothing);
    expect(card('foreign'), findsNothing);
    await t.pumpWidget(const SizedBox.shrink());
  });

  for (final table in ['records', 'prosthetics']) {
    for (final restricted in [false, true]) {
      testWidgets('$table JSON clinic overrides stay literal (${restricted ? 'scoped' : 'unrestricted'})', (t) async {
        final clinicColumn = table == 'records' ? 'clinic' : 'clinic_id';
        final variants = <String, Map<String, Object?>>{
          'missing': {}, 'null': {'clinic': null}, 'blank': {'clinic': ''},
          'number': {'clinic': 7}, 'other': {'clinic': 'Clinic B'},
          'allowed': {'clinic': 'Clinic A'},
        };
        for (final entry in variants.entries) {
          db.execute('INSERT INTO $table(id,patient_name,$clinicColumn,data,_deleted) VALUES(?,?,?,?,0)',
            [entry.key, 'Clinic semantics', 'Clinic A', jsonEncode({
              'name': 'Clinic semantics', ...entry.value,
            })]);
        }
        if (restricted) membership(['Clinic A']);
        await mount(t, clinic: restricted);
        await search(t, 'Clinic semantics', clinic: restricted);
        for (final id in variants.keys) {
          expect(card(id, table: table),
            !restricted || id == 'missing' || id == 'allowed'
              ? findsOneWidget : findsNothing, reason: id);
        }
        await t.pumpWidget(const SizedBox.shrink());
      });
    }
  }

  testWidgets('exact links including tombstones and payload storage-ID overrides are not legacy cards', (t) async {
    registry('live', 'Other registry name');
    registry('tombstone', 'Deleted registry name');
    db.execute("UPDATE patients SET _deleted=1 WHERE id='tombstone'");
    record('column-link', 'Provenance', pid: 'live');
    record('tombstone-link', 'Provenance', pid: 'tombstone');
    record('json-link', 'Provenance');
    record('spoof-id', 'Provenance');
    record('unresolved-link', 'Provenance', pid: 'absent-id');
    record('exact-id', 'Provenance');
    db.execute(r"UPDATE records SET data=json_set(data,'$.patient_id','live') WHERE id='json-link'");
    db.execute(r"UPDATE records SET data=json_set(data,'$.id','elsewhere') WHERE id='spoof-id'");
    db.execute(r"UPDATE records SET data=json_set(data,'$.id','exact-id') WHERE id='exact-id'");
    await mount(t);
    await search(t, 'Provenance');
    for (final id in ['column-link', 'tombstone-link', 'json-link', 'spoof-id']) {
      expect(card(id), findsNothing, reason: id);
    }
    expect(card('unresolved-link'), findsOneWidget);
    expect(card('exact-id'), findsOneWidget);
    await t.pumpWidget(const SizedBox.shrink());
  });

  for (final denial in ['empty', 'expired', 'revoked', 'corrupt']) {
    testWidgets('$denial membership fails closed for legacy discovery', (t) async {
      record('r', 'Denied');
      membership(denial == 'empty' ? [] : ['Clinic A']);
      if (denial == 'expired') now = now.add(const Duration(days: 2));
      if (denial == 'revoked') {
        db.execute("INSERT OR REPLACE INTO sync_meta(key,value) VALUES('membership.revoked','1')");
      }
      if (denial == 'corrupt') {
        db.execute("UPDATE sync_meta SET value='{' WHERE key='membership.cache'");
      }
      await mount(t);
      await search(t, 'Denied');
      expect(card('r'), findsNothing);
      await t.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final mutation in ['relink', 'delete', 'move', 'owner', 'staff', 'expiry', 'account', 'repository', 'database', 'context']) {
    testWidgets('$mutation between render and tap cannot open stale source', (t) async {
      record('r', 'Stale');
      if (mutation == 'expiry') membership(['Clinic A']);
      await mount(t);
      await search(t, 'Stale');
      final tap = tile(t, 'r').onTap!;
      LocalDb? replacement;
      switch (mutation) {
        case 'relink':
          registry('new-pid', 'Stale');
          db.execute("UPDATE records SET patient_id='new-pid' WHERE id='r'");
        case 'delete':
          db.execute("UPDATE records SET _deleted=1 WHERE id='r'");
        case 'move':
          db.execute(r"UPDATE records SET data=json_set(data,'$.clinic','Clinic B') WHERE id='r'");
        case 'owner':
          db.execute("UPDATE records SET owner_uid='foreign' WHERE id='r'");
          db.setOwnerUid('owner');
        case 'staff':
          container.read(currentStaffProvider.notifier).state = {
            'id': 'other', 'role': 'admin', 'clinics': ['Clinic B'],
          };
        case 'expiry':
          now = now.add(const Duration(days: 2));
        case 'account':
          container.read(accountEpochProvider.notifier).state++;
        case 'repository':
          final next = Repositories(db);
          container.updateOverrides(overrides(
            repositories: next,
            context: SyncContext(
              db: db, repos: next, transport: FakeSyncServer(), isOnline: () => false,
            ),
          ));
        case 'database':
          replacement = LocalDb.open(':memory:');
          container.updateOverrides(overrides(database: replacement));
        case 'context':
          container.updateOverrides(overrides(context: SyncContext(
            db: db, repos: repos, transport: FakeSyncServer(), isOnline: () => false,
          )));
      }
      tap(); // Deliberately retain the rendered callback without another frame.
      await t.pumpAndSettle();
      expect(find.byKey(const Key('legacy-history-screen')), findsNothing);
      expect(find.byType(PatientProfileScreen), findsNothing);
      await t.pumpWidget(const SizedBox.shrink());
      replacement?.close();
    });
  }

  testWidgets('opened source revokes content when live staff scope narrows', (t) async {
    record('r', 'Opened');
    await mount(t);
    await search(t, 'Opened');
    await t.tap(card('r'));
    await t.pumpAndSettle();
    expect(find.text('Source note r'), findsOneWidget);
    container.read(currentStaffProvider.notifier).state = {
      'id': 'other', 'role': 'admin', 'clinics': ['Clinic B'],
    };
    await t.pumpAndSettle();
    expect(find.text('Source note r'), findsNothing);
    expect(find.byKey(const Key('legacy-history-unavailable')), findsOneWidget);
    db.sql.clear();
    container.read(currentStaffProvider.notifier).state = testAdminStaff;
    await t.pumpAndSettle();
    await t.pump(const Duration(seconds: 1));
    expect(find.text('Source note r'), findsNothing);
    expect(find.byKey(const Key('legacy-history-unavailable')), findsOneWidget);
    expect(db.sql.where((s) => s.contains(' AS notes')), isEmpty);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('prosthetic destination projects only the exact selected type/date/notes', (t) async {
    record('distractor', 'Prosthetic source');
    repos.prosthetics.upsertLocal({
      'id': 'p', 'name': 'Prosthetic source', 'clinic': 'Clinic A',
      'type': 'Exact prosthetic type', 'date': '2026-08-19',
      'notes': 'Exact prosthetic notes', 'amount': 938271,
    });
    await mount(t);
    await search(t, 'Prosthetic source');
    final writes = db.writes;
    t.widget<ListTile>(card('p', table: 'prosthetics')).onTap!();
    await t.pumpAndSettle();
    expect(find.text('Exact prosthetic type'), findsOneWidget);
    expect(find.text('2026-08-19'), findsOneWidget);
    expect(find.text('Exact prosthetic notes'), findsOneWidget);
    expect(find.text('Source service distractor'), findsNothing);
    expect(find.textContaining('938271'), findsNothing);
    expect(find.byType(PatientProfileScreen), findsNothing);
    expect(find.byType(TextField), findsNothing);
    expect(db.writes, writes);
    expect(db.query('SELECT id FROM patients'), isEmpty);
    await t.pumpWidget(const SizedBox.shrink());
  });

  for (final mutation in ['relink', 'delete', 'membership', 'expiry']) {
    testWidgets('opened source retires after direct $mutation without provider notification', (t) async {
      record('r', 'Opened mutation');
      if (mutation == 'expiry' || mutation == 'membership') membership(['Clinic A']);
      await mount(t);
      await search(t, 'Opened mutation');
      await t.tap(card('r'));
      await t.pumpAndSettle();
      expect(find.text('Source note r'), findsOneWidget);
      switch (mutation) {
        case 'relink':
          registry('new-pid', 'Other name');
          db.execute("UPDATE records SET patient_id='new-pid' WHERE id='r'");
        case 'delete':
          db.execute("UPDATE records SET _deleted=1 WHERE id='r'");
        case 'membership':
          db.execute("INSERT OR REPLACE INTO sync_meta(key,value) VALUES('membership.revoked','1')");
        case 'expiry':
          now = now.add(const Duration(days: 2));
      }
      await t.pump(const Duration(seconds: 1));
      await t.pump();
      expect(find.text('Source note r'), findsNothing);
      expect(find.byKey(const Key('legacy-history-unavailable')), findsOneWidget);
      await t.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('45 source cards continue beyond old caps without typing payloads or writes', (t) async {
    for (var i = 44; i >= 0; i--) {
      record('r${i.toString().padLeft(2, '0')}', 'Paged legacy');
    }
    await mount(t);
    db.projections.clear();
    db.sql.clear();
    final writes = db.writes;
    await search(t, 'Paged');
    List<String> ids() => [
      for (final tile in t.widgetList<ListTile>(find.byType(ListTile)))
        if (tile.key case ValueKey<String>(value: final key))
          if (key.startsWith('legacy-history-records-')) key,
    ];
    final expected = [for (var i = 0; i < 45; i++)
      'legacy-history-records-r${i.toString().padLeft(2, '0')}'];
    expect(ids(), expected.take(20).toList());
    for (final count in [40, 45]) {
      final more = find.byKey(const Key('legacy-history-more'));
      await t.ensureVisible(more);
      await t.pumpAndSettle();
      await t.tap(more);
      await t.pumpAndSettle();
      expect(ids().length, count);
      expect(ids().toSet().length, count);
      expect(ids(), expected.take(count).toList());
    }
    expect(find.byKey(const Key('legacy-history-more')), findsNothing);
    expect(db.projections.where((r) => r.containsKey('data')), isEmpty);
    expect(db.projections.where((r) => r.containsKey('amount') || r.containsKey('notes')), isEmpty);
    expect(db.sql.where((s) => s.contains('pr_fold(')), isEmpty);
    expect(db.writes, writes);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('cold stored-phone query discovers an authorized tail beyond first page', (t) async {
    for (var i = 44; i >= 0; i--) {
      record('r${i.toString().padLeft(2, '0')}', 'Paged legacy',
        phone: i == 44 ? '0912345678' : '0920000000');
    }
    await mount(t);
    await search(t, '٠٩١٢٣٤٥٦٧٨');
    expect(card('r44'), findsOneWidget);
    expect(card('r00'), findsNothing);
    expect(find.byKey(const Key('legacy-history-more')), findsNothing);
    await t.pumpWidget(const SizedBox.shrink());
  });

  for (final mutation in ['replacement', 'dispose']) {
    testWidgets('retained continuation after $mutation cannot read the old repository', (t) async {
      for (var i = 0; i < 21; i++) {
        record('r$i', 'Continuation provenance');
      }
      await mount(t);
      await search(t, 'Continuation provenance');
      final more = t.widget<TextButton>(find.byKey(const Key('legacy-history-more'))).onPressed!;
      LocalDb? nextDb;
      if (mutation == 'replacement') {
        nextDb = LocalDb.open(':memory:');
        final nextRepos = Repositories(nextDb);
        nextRepos.records.bulkUpsert([{
          'id': 'new-source', 'name': 'Continuation provenance',
          'patient_name': 'Continuation provenance', 'clinic': 'Clinic A',
        }]);
        container.updateOverrides(overrides(
          database: nextDb,
          repositories: nextRepos,
          context: SyncContext(
            db: nextDb, repos: nextRepos, transport: FakeSyncServer(), isOnline: () => false,
          ),
        ));
      } else {
        await t.pumpWidget(const SizedBox.shrink());
      }
      db.projections.clear();
      more(); // Retained callback, before a replacement build / after disposal.
      expect(db.projections, isEmpty);
      await t.pumpAndSettle();
      if (mutation == 'replacement') {
        expect(card('new-source'), findsOneWidget);
        expect(card('r0'), findsNothing);
      }
      await t.pumpWidget(const SizedBox.shrink());
      nextDb?.close();
    });
  }
}
