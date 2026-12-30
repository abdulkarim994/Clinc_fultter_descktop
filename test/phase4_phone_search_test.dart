import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/cloud/clinic_permissions.dart';
import 'package:dental_clinic_flutter/data/cloud/cloud_config.dart';
import 'package:dental_clinic_flutter/data/cloud/membership_transport.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:dental_clinic_flutter/features/patients/patients_tab.dart';
import 'package:dental_clinic_flutter/features/patients/patient_profile_screen.dart';
import 'package:dental_clinic_flutter/features/patients/unified_search_section.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'staff_test_session.dart';
import 'perf/m222_counting_db.dart';

class _PhoneDb extends CountingDb {
  _PhoneDb(super.inner);
  final sql = <String>[];
  int historyPayloadRows = 0;

  @override
  List<Map<String, Object?>> query(
    String query, [
    List<Object?> params = const [],
  ]) {
    sql.add(query);
    final rows = super.query(query, params);
    if (RegExp(
      r'\b(?:records|prosthetics|debts)\b',
      caseSensitive: false,
    ).hasMatch(query)) {
      historyPayloadRows += rows.where((row) => row.containsKey('data')).length;
    }
    return rows;
  }
}

class _PhoneServer extends FakeSyncServer {
  final queries = <String>[];
  List<PatientSearchRow> searchRows = [];
  Completer<PatientSearchResult>? pending;

  @override
  Future<PatientSearchResult> searchPatientsV2Cancellable({
    required String query,
    PatientSearchCursor? after,
    int limit = 21,
    required PatientSearchCancellation cancellation,
  }) => searchPatientsV2(query: query, after: after, limit: limit);

  @override
  Future<PatientSearchResult> searchPatientsV2({
    required String query,
    PatientSearchCursor? after,
    int limit = 21,
  }) async {
    queries.add(query);
    if (pending != null) return pending!.future;
    return PatientSearchResult.ok(after == null ? searchRows : []);
  }
}

void main() {
  late Directory directory;
  late _PhoneDb db;
  late Repositories repos;
  late ProviderContainer container;
  late _PhoneServer server;
  FakeMembershipTransport? membership;
  late Duration elapsed;
  var remoteEnabled = false;

  setUp(() {
    syncFlags.resetForTest();
    remoteEnabled = false;
    membership = null;
    elapsed = Duration.zero;
    syncFlags.coldNameSearch = true;
    directory = Directory.systemTemp.createTempSync('phase4_phone_');
    db = _PhoneDb(LocalDb.open(':memory:'));
    repos = Repositories(db);
    server = _PhoneServer();
    // Seeding the fixture must not create a pending staff edit.
    repos.settings.setBaseline('app.config', {
      'clinics': ['Clinic A', 'Clinic B'],
      'services': ['Test'],
      'payments': ['Cash'],
    });
    container = ProviderContainer(
      overrides: [
        staffAdminSession(),
        membershipTransportProvider.overrideWith((ref) => membership),
        membershipMonotonicClockProvider.overrideWithValue(() => elapsed),
        dbDirProvider.overrideWithValue(directory.path),
        localDbProvider.overrideWithValue(db),
        reposProvider.overrideWithValue(repos),
        transportProvider.overrideWithValue(server),
        cloudConfigProvider.overrideWith(
          (ref) => remoteEnabled
              ? const CloudConfig(supabaseUrl: '', anonKey: '')
              : null,
        ),
        supabaseAuthProvider.overrideWithValue(null),
        onlineProvider.overrideWith((ref) => remoteEnabled),
      ],
    );
  });

  tearDown(() {
    container.dispose();
    db.close();
    directory.deleteSync(recursive: true);
    syncFlags.resetForTest();
  });

  void seed(String id, String name, String code, {String clinic = 'Clinic A'}) {
    // Preserve exact arbitrary IDs, including no-phone namesakes. No fixture
    // stamping or history is needed to make a thin registry hit searchable.
    db.execute(
      'INSERT INTO patients (id,name,phone,file_code,clinic_id,data,_deleted) '
      'VALUES (?,?,?,?,?,?,0)',
      [
        id,
        name,
        '',
        code,
        clinic,
        jsonEncode({
          'id': id,
          'name': name,
          'file_code': code,
          'clinic': clinic,
        }),
      ],
    );
  }

  Future<void> mount(WidgetTester t, Widget child) async {
    t.view.physicalSize = const Size(440, 1000);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(home: Scaffold(body: child)),
      ),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
  }

  Future<void> search(WidgetTester t, String key, String query) async {
    await t.enterText(find.byKey(Key(key)), query);
    await t.pump();
    await t.pump(const Duration(milliseconds: 650));
    await t.pump();
  }

  List<String> renderedIds(WidgetTester t) => [
    for (final tile in t.widgetList<ListTile>(find.byType(ListTile)))
      if (tile.key case ValueKey<String>(value: final key))
        if (key.startsWith('server-hit-') || key.startsWith('local-hit-'))
          key.substring(key.indexOf('-hit-') + 5),
  ];

  Future<void> more(WidgetTester t) async {
    final button = find.byKey(const Key('server-search-more'));
    await t.ensureVisible(button);
    await t.pumpAndSettle();
    await t.tap(button);
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
  }

  void enableRemote() {
    remoteEnabled = true;
    container.read(onlineProvider.notifier).state = true;
    container.invalidate(cloudConfigProvider);
  }

  testWidgets(
    'empty clinic browse disposes an initialized session without ref access',
    (t) async {
      seed('browse-id', 'Browse Person', '111AB');
      repos.records.upsertLocal({
        'id': 'browse-visit',
        'patient_id': 'browse-id',
        'name': 'Browse Person',
        'patient_name': 'Browse Person',
        'clinic': 'Clinic A',
        'date': '2026-12-06',
        'amount': 37,
        'service': 'Test',
      });
      await mount(t, const ClinicPatientsScreen(clinicName: 'Clinic A'));
      expect(
        find.byKey(const Key('patient-card-Browse Person')),
        findsOneWidget,
      );
      expect(find.textContaining('37'), findsWidgets);
      expect(find.byType(UnifiedSearchServerSection), findsNothing);
      expect(server.queries, isEmpty);
      await t.pumpWidget(const SizedBox.shrink());
      await t.pump(const Duration(milliseconds: 650));
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'ordinary clinic typing retires rich browse without loading history',
    (t) async {
      for (final (id, name, code) in [
        ('a', 'Browse Person', '111AB'),
        ('b', 'Other Person', '222CD'),
      ]) {
        seed(id, name, code);
        repos.records.upsertLocal({
          'id': 'visit-$id',
          'patient_id': id,
          'name': name,
          'patient_name': name,
          'clinic': 'Clinic A',
          'date': '2026-12-06',
          'amount': 37,
          'service': 'Test',
        });
      }
      await mount(t, const ClinicPatientsScreen(clinicName: 'Clinic A'));
      expect(
        find.byKey(const Key('patient-card-Other Person')),
        findsOneWidget,
      );
      db.historyPayloadRows = 0;
      for (final query in ['B', 'Br', 'Bro', 'Browse']) {
        await t.enterText(find.byKey(const Key('cp-search')), query);
        await t.pump(const Duration(milliseconds: 60));
        expect(
          find.byKey(const Key('patient-card-Other Person')),
          findsNothing,
        );
      }
      await t.pump(const Duration(milliseconds: 400));
      expect(renderedIds(t), ['a']);
      expect(db.historyPayloadRows, 0);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('explicit local rich mode keeps debounced financial filtering', (
    t,
  ) async {
    for (final (id, name, code) in [
      ('a', 'Browse Person', '111AB'),
      ('b', 'Other Person', '222CD'),
    ]) {
      seed(id, name, code);
      repos.records.upsertLocal({
        'id': 'visit-$id',
        'patient_id': id,
        'name': name,
        'patient_name': name,
        'clinic': 'Clinic A',
        'date': '2026-12-06',
        'amount': 37,
        'service': 'Test',
      });
    }
    await mount(t, const ClinicPatientsScreen(clinicName: 'Clinic A'));
    await t.tap(find.byKey(const Key('cp-tools')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('cp-sort-activity')));
    await t.pumpAndSettle();
    for (final query in ['B', 'Br', 'Bro', 'Browse']) {
      await t.enterText(find.byKey(const Key('cp-search')), query);
      await t.pump(const Duration(milliseconds: 60));
    }
    expect(find.byKey(const Key('patient-card-Other Person')), findsOneWidget);
    await t.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const Key('patient-card-Other Person')), findsNothing);
    expect(find.byKey(const Key('patient-card-Browse Person')), findsOneWidget);
    expect(find.byKey(const Key('phone-search-local-only')), findsOneWidget);
    expect(find.byType(UnifiedSearchServerSection), findsNothing);
    await search(t, 'cp-search', '');
    expect(find.byKey(const Key('patient-card-Other Person')), findsOneWidget);
    await t.pumpWidget(const SizedBox.shrink());
  });

  for (final clinic in [false, true]) {
    testWidgets(
      '${clinic ? 'clinic' : 'landing'} unique-visible-name automation alias opens exact local identity',
      (t) async {
        seed('unique-id', 'Unique Person', '777AB');
        seed('other-id', 'Unique Person', '999CD');
        repos.records.upsertLocal({
          'id': 'unique-visit',
          'patient_id': 'unique-id',
          'name': 'Unique Person',
          'patient_name': 'Unique Person',
          'clinic': 'Clinic A',
          'date': '2026-12-06',
          'amount': 37,
          'service': 'Test',
        });
        await mount(
          t,
          clinic
              ? const ClinicPatientsScreen(clinicName: 'Clinic A')
              : const PatientsTab(),
        );
        // Only one visible code holder, but two registry namesakes: the
        // presentation alias must not turn opening into name-based guessing.
        await search(t, clinic ? 'cp-search' : 'patient-search', '777AB');
        expect(renderedIds(t), ['unique-id']);
        final alias = find.byKey(const Key('patient-card-Unique Person'));
        expect(alias, findsOneWidget);
        expect(
          find.descendant(
            of: alias,
            matching: find.byKey(const Key('local-hit-unique-id')),
          ),
          findsOneWidget,
        );
        await t.tap(alias);
        await t.pumpAndSettle();
        final profile = t.widget<PatientProfileScreen>(
          find.byType(PatientProfileScreen),
        );
        expect(profile.patientId, 'unique-id');
        expect(profile.patientName, 'Unique Person');
        expect(profile.clinic, 'Clinic A');
        expect(server.queries, isEmpty);
        await t.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      '${clinic ? 'clinic' : 'landing'} real offline thin list pages 20/40/45 exact IDs',
      (t) async {
        final ids = [
          for (var i = 0; i < 45; i++) 'pid-${i.toString().padLeft(2, '0')}',
        ];
        for (var i = 44; i >= 0; i--) {
          seed(ids[i], 'Search Person', '${200 + i}AB');
        }
        repos.records.upsertLocal({
          'id': 'large-history',
          'patient_id': ids.first,
          'name': 'Search Person',
          'patient_name': 'Search Person',
          'clinic': 'Clinic A',
          'date': '2026-12-06',
          'amount': 10,
          'notes': 'must not load while typing ' * 10000,
        });
        await mount(
          t,
          clinic
              ? const ClinicPatientsScreen(clinicName: 'Clinic A')
              : const PatientsTab(),
        );
        db.sql.clear();
        db.historyPayloadRows = 0;
        await search(t, clinic ? 'cp-search' : 'patient-search', 'Search');
        expect(renderedIds(t), ids.take(20).toList());
        expect(find.textContaining('ملف 200AB'), findsOneWidget);
        expect(
          find.byKey(const Key('patient-card-Search Person')),
          findsNothing,
        );
        await more(t);
        expect(renderedIds(t), ids.take(40).toList());
        await more(t);
        expect(renderedIds(t), ids);
        expect(
          find.byKey(const Key('patient-card-Search Person')),
          findsNothing,
        );
        expect(find.byKey(const Key('server-search-more')), findsNothing);
        expect(
          server.queries,
          isEmpty,
          reason: 'offline must use the real local pager',
        );
        expect(
          db.historyPayloadRows,
          0,
          reason: 'typing thin identity queries must not materialize histories',
        );
        await t.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  for (final clinic in [false, true]) {
    testWidgets(
      '${clinic ? 'clinic' : 'landing'} local A and remote B namesakes retain exact codes',
      (t) async {
        seed('local-a', 'Search Person', '111AB');
        server.searchRows = const [
          PatientSearchRow(
            id: 'remote-b',
            name: 'Search Person',
            fileCode: '222CD',
            clinicId: 'Clinic A',
            bucket: 1,
            sortKey: 'search person',
          ),
        ];
        enableRemote();
        await mount(
          t,
          clinic
              ? const ClinicPatientsScreen(clinicName: 'Clinic A')
              : const PatientsTab(),
        );
        await search(t, clinic ? 'cp-search' : 'patient-search', 'Search');
        expect(renderedIds(t).toSet(), {'local-a', 'remote-b'});
        expect(
          find.byKey(const Key('patient-card-Search Person')),
          findsNothing,
        );
        for (final (id, code) in [
          ('local-a', '111AB'),
          ('remote-b', '222CD'),
        ]) {
          final row = find.byKey(
            Key('${id == 'local-a' ? 'local' : 'server'}-hit-$id'),
          );
          expect(
            find.descendant(
              of: row,
              matching: find.textContaining('ملف $code'),
            ),
            findsOneWidget,
          );
        }
        expect(server.queries, ['Search']);
        await t.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets(
    'clinic scroll keeps twenty cards and shows a skeleton only while page two waits',
    (t) async {
      enableRemote();
      server.searchRows = [
        for (var i = 0; i < 21; i++)
          PatientSearchRow(
            id: 'remote-${i.toString().padLeft(2, '0')}',
            name: 'Search Person',
            fileCode: '${100 + i}AB',
            clinicId: 'Clinic A',
            bucket: 1,
            sortKey: 'search person',
          ),
      ];
      await mount(t, const ClinicPatientsScreen(clinicName: 'Clinic A'));
      await search(t, 'cp-search', 'Search');
      final initial = renderedIds(t);
      expect(initial, hasLength(20));
      final pending = Completer<PatientSearchResult>();
      server.pending = pending;
      Finder nextSkeleton() => find.byKey(const Key('server-search-next-skeleton'));
      expect(nextSkeleton(), findsNothing);
      expect(server.queries, ['Search']);
      final moreButton = find.byKey(const Key('server-search-more'));
      await t.ensureVisible(moreButton);
      await t.pumpAndSettle();
      final position = Scrollable.of(t.element(moreButton)).position;
      position.jumpTo(position.maxScrollExtent - 200);
      await t.pump();
      await t.drag(find.byType(ListView).last, const Offset(0, -190));
      await t.pump();
      await t.pump(const Duration(milliseconds: 100));
      expect(server.queries, ['Search', 'Search']);
      expect(nextSkeleton(), findsOneWidget);
      expect(
        t.getRect(nextSkeleton()).overlaps(t.getRect(find.byType(ListView).last)),
        isTrue,
      );
      expect(renderedIds(t), initial);
      pending.complete(PatientSearchResult.ok([server.searchRows.last]));
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
      expect(nextSkeleton(), findsNothing);
      expect(renderedIds(t), [...initial, 'remote-20']);
      expect(find.byKey(const Key('server-search-more')), findsNothing);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'query change while remote request waits cannot republish old rows',
    (t) async {
      seed('old', 'Old Person', '111AB');
      seed('new', 'New Person', '222CD');
      enableRemote();
      final pending = Completer<PatientSearchResult>();
      server.pending = pending;
      await mount(t, const PatientsTab());
      await search(t, 'patient-search', 'Old');
      expect(server.queries, ['Old']);
      server.pending = null;
      await search(t, 'patient-search', 'New');
      pending.complete(
        const PatientSearchResult.ok([
          PatientSearchRow(
            id: 'old-remote',
            name: 'Old Person',
            fileCode: '333EF',
            clinicId: 'Clinic A',
            bucket: 1,
            sortKey: 'old person',
          ),
        ]),
      );
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
      expect(renderedIds(t), ['new']);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final change in ['assignment', 'records permission', 'display lease']) {
    testWidgets(
      'selected clinic loses $change with unchanged query and clears retained IDs',
      (t) async {
        db.setOwnerUid('staff');
        Membership permit(String clinic, int epoch) => Membership(
          tenantId: 'owner',
          role: 'clinic',
          clinics: [clinic],
          active: true,
          leaseDays: 7,
          lastRenewedAt: null,
          epoch: epoch,
          isOwner: false,
          permissions: ClinicPermissions(
            patientsRecords: epoch == 1 || change == 'assignment',
          ),
        );
        final channel = FakeMembershipTransport(permit('Clinic A', 1));
        membership = channel;
        final controller = container.read(membershipProvider.notifier);
        expect(await controller.renewIfDue(force: true), isTrue);
        seed('a', 'Search Person', '111AB');
        await mount(t, const ClinicPatientsScreen(clinicName: 'Clinic A'));
        await search(t, 'cp-search', 'Search');
        expect(renderedIds(t), ['a']);
        if (change == 'display lease') {
          // No navigation, database write or periodic membership refresh.
          channel.offline = true;
          elapsed = MembershipController.permissionLease;
          await t.pump(elapsed);
        } else {
          final oldContext = container.read(syncContextProvider);
          channel.current = permit(
            change == 'assignment' ? 'Clinic B' : 'Clinic A',
            2,
          );
          expect(await controller.renewIfDue(force: true), isTrue);
          expect(oldContext.isStaleEpoch, isTrue);
        }
        await t.pump();
        expect(renderedIds(t), isEmpty);
        await t.pump(const Duration(milliseconds: 650));
        await t.pump();
        expect(renderedIds(t), isEmpty);
        expect(find.byKey(const Key('server-search-more')), findsNothing);
        if (change == 'display lease') {
          channel.offline = false;
          expect(await controller.renewIfDue(force: true), isTrue);
          await t.pump();
          await t.pump(const Duration(milliseconds: 650));
          await t.pump();
          expect(renderedIds(t), ['a']);
        }
        await t.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets(
    'landing external seed and query replacement clear the old identity list',
    (t) async {
      seed('old', 'Old Search', '111AB');
      seed('new', 'New Search', '222CD');
      container.read(patientSearchProvider.notifier).state = 'Old';
      await mount(t, const PatientsTab());
      expect(renderedIds(t), ['old']);
      container.read(patientSearchProvider.notifier).state = 'New';
      await t.pump();
      await t.pump(const Duration(milliseconds: 650));
      await t.pump();
      expect(renderedIds(t), ['new']);
      expect(
        t
            .widget<TextField>(find.byKey(const Key('patient-search')))
            .controller!
            .text,
        'New',
      );
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('mounted clinic replacement invalidates unchanged query', (
    t,
  ) async {
    seed('a', 'Search Person', '111AB');
    seed('b', 'Search Person', '222CD', clinic: 'Clinic B');
    final clinic = ValueNotifier('Clinic A');
    addTearDown(clinic.dispose);
    await mount(
      t,
      ValueListenableBuilder<String>(
        valueListenable: clinic,
        builder: (_, name, _) => ClinicPatientsScreen(clinicName: name),
      ),
    );
    await search(t, 'cp-search', 'Search');
    expect(renderedIds(t), ['a']);
    clinic.value = 'Clinic B';
    await t.pump();
    await t.pump(const Duration(milliseconds: 650));
    await t.pump();
    expect(renderedIds(t), ['b']);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'rich debt filter is explicitly local-only without thin unverified tail',
    (t) async {
      seed('a', 'Search Person', '111AB');
      await mount(t, const ClinicPatientsScreen(clinicName: 'Clinic A'));
      await search(t, 'cp-search', 'Search');
      expect(renderedIds(t), ['a']);
      await t.tap(find.byKey(const Key('cp-tools')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('cp-filter-debt')));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('phone-search-local-only')), findsOneWidget);
      expect(find.textContaining('محلية فقط'), findsOneWidget);
      expect(
        renderedIds(t),
        isEmpty,
        reason: 'registry-only hit has no verified debt',
      );
      expect(find.byType(UnifiedSearchServerSection), findsNothing);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'rich-filter switch retires a pending remote query at unchanged text',
    (t) async {
      seed('a', 'Search Person', '111AB');
      enableRemote();
      final pending = Completer<PatientSearchResult>();
      server.pending = pending;
      await mount(t, const ClinicPatientsScreen(clinicName: 'Clinic A'));
      await search(t, 'cp-search', 'Search');
      final session = t
          .widget<UnifiedSearchServerSection>(
            find.byType(UnifiedSearchServerSection),
          )
          .session;
      final before = session.token;
      await t.tap(find.byKey(const Key('cp-tools')));
      // A request is deliberately held, so don't pumpAndSettle on its spinner.
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
      await t.tap(find.byKey(const Key('cp-filter-debt')));
      await t.pump(const Duration(milliseconds: 400));
      expect(session.token, greaterThan(before));
      pending.complete(
        const PatientSearchResult.ok([
          PatientSearchRow(
            id: 'remote-unverified',
            name: 'Search Person',
            fileCode: '999AB',
            clinicId: 'Clinic A',
            bucket: 1,
            sortKey: 'search person',
          ),
        ]),
      );
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
      expect(find.byType(UnifiedSearchServerSection), findsNothing);
      expect(find.textContaining('ملف 999AB'), findsNothing);
      expect(find.byKey(const Key('phone-search-local-only')), findsOneWidget);
      expect(server.queries, ['Search']);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'explicit activity sorting is local-only and can return to unified rank',
    (t) async {
      seed('a', 'Search Person', '111AB');
      await mount(t, const ClinicPatientsScreen(clinicName: 'Clinic A'));
      await search(t, 'cp-search', 'Search');
      expect(renderedIds(t), ['a']);
      await t.tap(find.byKey(const Key('cp-tools')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('cp-sort-activity')));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('phone-search-local-only')), findsOneWidget);
      expect(find.byType(UnifiedSearchServerSection), findsNothing);
      await t.tap(find.byKey(const Key('cp-tools')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('cp-sort-search')));
      await t.pumpAndSettle();
      expect(renderedIds(t), ['a']);
      expect(find.byKey(const Key('phone-search-local-only')), findsNothing);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );
}
