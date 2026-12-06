import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/cloud/membership_transport.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/patients/patient_search_scope.dart';
import 'package:dental_clinic_flutter/features/patients/patient_search_factory.dart';
import 'package:dental_clinic_flutter/features/staff/staff_session.dart';
import 'package:dental_clinic_flutter/data/cloud/cloud_config.dart';
import 'package:dental_clinic_flutter/data/search/patient_search_session.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory directory;
  late LocalDb db;
  late Repositories repos;
  final context = Object();
  final now = DateTime.utc(2026, 12, 6);

  setUp(() {
    directory = Directory.systemTemp.createTempSync('phase4_scope_');
    db = LocalDb.open('${directory.path}/scope.db', encryptionKey: 'c' * 64);
    db.setOwnerUid('owner');
    repos = Repositories(db);
  });
  tearDown(() {
    db.close();
    directory.deleteSync(recursive: true);
  });

  void metadata(String key, String value) => db.execute(
    'INSERT OR REPLACE INTO sync_meta(key,value) VALUES (?,?)',
    [key, value],
  );

  Membership member({List<String> clinics = const ['A', 'B']}) => Membership(
    tenantId: 'owner',
    role: 'clinic',
    clinics: clinics,
    active: true,
    leaseDays: 7,
    lastRenewedAt: now,
    epoch: 1,
    isOwner: false,
  );

  PatientSearchScopeSnapshot read({
    DateTime? clock,
    List<String> staff = const [],
    String? clinic,
    Membership? membership,
  }) => readPatientSearchScope(
    repos,
    contextIdentity: context,
    accountEpoch: 0,
    now: clock ?? now,
    staffClinics: staff,
    selectedClinic: clinic,
    membership: membership,
  );

  test(
    'unrestricted is distinct from explicit deny; local/no-owner survives',
    () {
      expect(read().isValid, isTrue);
      expect(read().allowedClinics, isNull);
      db.setOwnerUid(null);
      expect(read().isValid, isTrue);
      expect(read().allowedClinics, isNull);
      db.setOwnerUid('owner');
      final denied = read(membership: member(clinics: []));
      expect(denied.isValid, isFalse);
      expect(denied.allowedClinics, isEmpty);
      expect(denied, isNot(read()));
    },
  );

  test(
    'membership intersects staff; presentation filter never grants access',
    () {
      metadata('membership.cache', jsonEncode(member().toJson()));
      final permitted = read(staff: [' B ', 'C'], clinic: 'B');
      expect(permitted.allowedClinics, {'B'});
      expect(permitted.isValid, isTrue);
      final forbidden = read(staff: ['B', 'C'], clinic: 'A');
      expect(forbidden.allowedClinics, {'B'});
      expect(forbidden.isValid, isFalse);
      expect(() => permitted.allowedClinics!.add('A'), throwsUnsupportedError);
    },
  );

  test('revoked/malformed/inactive/wrong-tenant cache fails closed', () {
    metadata('membership.revoked', '1');
    expect(read().isValid, isFalse);
    metadata('membership.revoked', '');
    metadata('membership.cache', '{invalid');
    expect(read().isValid, isFalse);
    metadata(
      'membership.cache',
      jsonEncode({...member().toJson(), 'active': false}),
    );
    expect(read().isValid, isFalse);
    metadata(
      'membership.cache',
      jsonEncode({...member().toJson(), 'tenant_id': 'other'}),
    );
    expect(read().isValid, isFalse);
    db.setOwnerUid(null);
    metadata('membership.cache', jsonEncode(member().toJson()));
    expect(read().isValid, isFalse);
  });

  test(
    'lease expiration changes scope without writes; exact boundary allowed',
    () {
      metadata('membership.cache', jsonEncode(member().toJson()));
      final revision = repos.patientReads.revision;
      final before = read(clock: now.add(const Duration(days: 7)));
      final after = read(
        clock: now.add(const Duration(days: 7, milliseconds: 1)),
      );
      expect(before.isValid, isTrue);
      expect(after.isValid, isFalse);
      expect(before, isNot(after));
      expect(repos.patientReads.revision, revision);
    },
  );

  test('equal revision database and repository replacements are not equal', () {
    final original = read();
    final replacement = LocalDb.open(
      '${directory.path}/replacement.db',
      encryptionKey: 'c' * 64,
    );
    addTearDown(replacement.close);
    replacement.setOwnerUid('owner');
    final other = Repositories(replacement);
    expect(repos.patientReads.revision, other.patientReads.revision);
    final replaced = readPatientSearchScope(
      other,
      contextIdentity: context,
      accountEpoch: 0,
      now: now,
    );
    expect(original, isNot(replaced));
    final sameDbNewRepos = readPatientSearchScope(
      Repositories(db),
      contextIdentity: context,
      accountEpoch: 0,
      now: now,
    );
    expect(original, isNot(sameDbNewRepos));
    expect(read(), read());
    expect(read().hashCode, read().hashCode);
  });

  test(
    'snapshot identity includes context/epoch/auth/filter/server/local-only',
    () {
      final auth = Object();
      PatientSearchScopeSnapshot scope({
        Object? ctx,
        int epoch = 0,
        Object? login,
        Object? filter,
        bool server = false,
        bool local = false,
      }) => readPatientSearchScope(
        repos,
        contextIdentity: ctx ?? context,
        accountEpoch: epoch,
        authIdentity: login ?? auth,
        now: now,
        filterKey: filter,
        serverEnabled: server,
        localOnly: local,
      );
      final original = scope();
      expect(original, scope());
      expect(original, isNot(scope(ctx: Object())));
      expect(original, isNot(scope(epoch: 1)));
      expect(original, isNot(scope(login: Object())));
      expect(original, isNot(scope(filter: 'debt')));
      expect(original, isNot(scope(server: true)));
      expect(original, isNot(scope(local: true)));
    },
  );

  test('ordinary data writes do not invalidate an authorized open intent', () {
    final before = read();
    repos.patients.upsert({'id': 'new-registry', 'name': 'Registry Only'});
    expect(read(), before);
  });

  test(
    'remote projection preserves unrestricted blank clinic but localOnly denies',
    () {
      const row = PatientSearchRow(
        id: 'unscoped',
        name: 'Remote Patient',
        bucket: 0,
        sortKey: 'remote',
      );
      final scope = readPatientSearchScope(
        repos,
        contextIdentity: context,
        accountEpoch: 0,
        now: now,
        serverEnabled: true,
      );
      expect(projectPatientSearchRemoteRow(repos, scope, row), same(row));
      final local = readPatientSearchScope(
        repos,
        contextIdentity: context,
        accountEpoch: 0,
        now: now,
        serverEnabled: true,
        localOnly: true,
      );
      expect(projectPatientSearchRemoteRow(repos, local, row), isNull);
    },
  );

  testWidgets(
    'actual factory provides local 20+20 continuation and localOnly excludes server',
    (tester) async {
      for (var i = 0; i < 45; i++) {
        repos.patients.upsert({
          'id': 'p-${i.toString().padLeft(2, '0')}',
          'name': 'Scope Patient ${i.toString().padLeft(2, '0')}',
          'clinic_id': 'A',
        });
      }
      final server = _GatedServer();
      final sync = SyncContext(db: db, repos: repos, transport: server);
      final container = ProviderContainer(
        overrides: [
          reposProvider.overrideWithValue(repos),
          localDbProvider.overrideWithValue(db),
          syncContextProvider.overrideWithValue(sync),
          authProvider.overrideWith(_ScopeAuth.new),
          membershipProvider.overrideWith(_ScopeMembership.new),
          cloudConfigProvider.overrideWithValue(
            const CloudConfig(
              supabaseUrl: 'https://invalid.example',
              anonKey: 'test',
            ),
          ),
          membershipClockProvider.overrideWithValue(() => now),
        ],
      );
      addTearDown(container.dispose);
      final previousFlag = syncFlags.coldNameSearch;
      syncFlags.coldNameSearch = true;
      addTearDown(() => syncFlags.coldNameSearch = previousFlag);
      late PatientSearchSession session;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: _SearchHarness(
            onCreated: (s) => session = s,
            localOnly: () => true,
          ),
        ),
      );
      await session.runNow('Scope Patient');
      expect(session.hits.map((h) => h.id), [
        for (var i = 0; i < 20; i++) 'p-${i.toString().padLeft(2, '0')}',
      ]);
      await session.loadMore();
      expect(session.hits, hasLength(40));
      await session.loadMore();
      expect(session.hits.map((h) => h.id), [
        for (var i = 0; i < 45; i++) 'p-${i.toString().padLeft(2, '0')}',
      ]);
      expect(session.hasMore, isFalse);
      expect(server.calls, 0);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'actual provider revocation clears same-query pending rows; unmount has no ref access',
    (tester) async {
      final server = _GatedServer();
      final sync = SyncContext(db: db, repos: repos, transport: server);
      final container = ProviderContainer(
        overrides: [
          reposProvider.overrideWithValue(repos),
          localDbProvider.overrideWithValue(db),
          syncContextProvider.overrideWithValue(sync),
          authProvider.overrideWith(_ScopeAuth.new),
          membershipProvider.overrideWith(_ScopeMembership.new),
          cloudConfigProvider.overrideWithValue(
            const CloudConfig(
              supabaseUrl: 'https://invalid.example',
              anonKey: 'test',
            ),
          ),
          membershipClockProvider.overrideWithValue(() => now),
        ],
      );
      addTearDown(container.dispose);
      final previousFlag = syncFlags.coldNameSearch;
      syncFlags.coldNameSearch = true;
      addTearDown(() => syncFlags.coldNameSearch = previousFlag);
      late PatientSearchSession session;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: _SearchHarness(onCreated: (s) => session = s),
        ),
      );
      final pending = session.runNow('Scope Patient');
      expect(server.calls, 1);
      (container.read(membershipProvider.notifier) as _ScopeMembership)
          .revoke();
      await tester.pump();
      expect(session.query, 'Scope Patient');
      expect(session.hits, isEmpty);
      expect(session.hasMore, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
      server.result.complete(
        const PatientSearchResult.ok([
          PatientSearchRow(
            id: 'old-owner',
            name: 'Scope Patient',
            bucket: 0,
            sortKey: 'scope',
          ),
        ]),
      );
      await pending;
      await tester.pump();
      expect(session.hits, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'actual lease timer invalidates retained local rows without DB writes',
    (tester) async {
      var clock = now;
      metadata(
        'membership.cache',
        jsonEncode({
          ...member(clinics: ['A']).toJson(),
          'last_renewed_at': now
              .subtract(const Duration(days: 7))
              .add(const Duration(milliseconds: 50))
              .toIso8601String(),
        }),
      );
      repos.patients.upsert({
        'id': 'lease-patient',
        'name': 'Scope Patient',
        'clinic_id': 'A',
      });
      final sync = SyncContext(
        db: db,
        repos: repos,
        transport: FakeSyncServer(),
      );
      final container = ProviderContainer(
        overrides: [
          reposProvider.overrideWithValue(repos),
          localDbProvider.overrideWithValue(db),
          syncContextProvider.overrideWithValue(sync),
          authProvider.overrideWith(_ScopeAuth.new),
          membershipProvider.overrideWith(_ScopeMembership.new),
          cloudConfigProvider.overrideWithValue(null),
          membershipClockProvider.overrideWithValue(() => clock),
        ],
      );
      addTearDown(container.dispose);
      late PatientSearchSession session;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: _SearchHarness(
            onCreated: (s) => session = s,
            localOnly: () => true,
          ),
        ),
      );
      await session.runNow('Scope Patient');
      expect(session.hits.map((h) => h.id), ['lease-patient']);
      final revision = repos.patientReads.revision;
      final token = session.token;
      clock = now.add(const Duration(milliseconds: 51));
      await tester.pump(const Duration(milliseconds: 51));
      expect(session.token, greaterThan(token));
      expect(session.hits, isEmpty);
      expect(repos.patientReads.revision, revision);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'actual staff listener intersects membership and preserves shared local context',
    (tester) async {
      metadata('membership.cache', jsonEncode(member().toJson()));
      repos.patients.upsert({
        'id': 'a',
        'name': 'Scope Patient A',
        'clinic_id': 'A',
      });
      repos.patients.upsert({
        'id': 'b',
        'name': 'Scope Patient B',
        'clinic_id': 'B',
      });
      // Home clinic outside membership is intentional for a shared registry row.
      repos.patients.upsert({
        'id': 'shared',
        'name': 'Scope Patient Shared',
        'clinic_id': 'outside',
      });
      repos.records.upsert({
        'id': 'shared-context',
        'patient_id': 'shared',
        'patient_name': 'Scope Patient Shared',
        'clinic': 'B',
      });
      final sync = SyncContext(
        db: db,
        repos: repos,
        transport: FakeSyncServer(),
      );
      final container = ProviderContainer(
        overrides: [
          reposProvider.overrideWithValue(repos),
          localDbProvider.overrideWithValue(db),
          syncContextProvider.overrideWithValue(sync),
          authProvider.overrideWith(_ScopeAuth.new),
          membershipProvider.overrideWith(_ScopeMembership.new),
          cloudConfigProvider.overrideWithValue(null),
          membershipClockProvider.overrideWithValue(() => now),
        ],
      );
      addTearDown(container.dispose);
      late PatientSearchSession session;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: _SearchHarness(
            onCreated: (s) => session = s,
            localOnly: () => true,
          ),
        ),
      );
      await session.runNow('Scope Patient');
      expect(session.hits.map((h) => h.id).toSet(), {'a', 'b', 'shared'});
      container.read(currentStaffProvider.notifier).state = {
        'id': 'staff-1',
        'clinics': ['B'],
        'perms': {'records': true},
      };
      await tester.pump();
      expect(session.query, 'Scope Patient');
      expect(session.hits.map((h) => h.id).toSet(), {'b', 'shared'});
      expect(session.hits.singleWhere((h) => h.id == 'shared').clinicId, 'B');
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'remote staff projection drains excluded raw page using raw cursor',
    (tester) async {
      metadata('membership.cache', jsonEncode(member().toJson()));
      final server = _RawPagesServer([
        for (var i = 0; i < 20; i++)
          PatientSearchRow(
            id: 'excluded-${i.toString().padLeft(2, '0')}',
            name: 'Remote Scope',
            clinicId: 'A',
            bucket: 0,
            sortKey: i.toString().padLeft(3, '0'),
          ),
        const PatientSearchRow(
          id: 'permitted-tail',
          name: 'Remote Scope',
          clinicId: 'B',
          bucket: 0,
          sortKey: '020',
        ),
      ]);
      final container = ProviderContainer(
        overrides: [
          reposProvider.overrideWithValue(repos),
          localDbProvider.overrideWithValue(db),
          syncContextProvider.overrideWithValue(
            SyncContext(db: db, repos: repos, transport: server),
          ),
          authProvider.overrideWith(_ScopeAuth.new),
          membershipProvider.overrideWith(_ScopeMembership.new),
          cloudConfigProvider.overrideWithValue(
            const CloudConfig(
              supabaseUrl: 'https://invalid.example',
              anonKey: 'test',
            ),
          ),
          membershipClockProvider.overrideWithValue(() => now),
        ],
      );
      addTearDown(container.dispose);
      container.read(currentStaffProvider.notifier).state = {
        'id': 'staff-b',
        'clinics': ['B'],
      };
      final previousFlag = syncFlags.coldNameSearch;
      syncFlags.coldNameSearch = true;
      addTearDown(() => syncFlags.coldNameSearch = previousFlag);
      late PatientSearchSession session;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: _SearchHarness(onCreated: (s) => session = s),
        ),
      );
      await session.runNow('Remote Scope');
      expect(session.hits.map((h) => h.id), ['permitted-tail']);
      expect(server.afterIds, [null, 'excluded-19']);
      expect(session.failure, isNull);
      expect(session.hasMore, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'remote blank/home-other clinic needs exact permitted link and respects selected clinic',
    (tester) async {
      metadata('membership.cache', jsonEncode(member().toJson()));
      repos.records.upsert({
        'id': 'shared-b',
        'patient_id': 'shared-remote',
        'patient_name': 'Other display name',
        'clinic': 'B',
      });
      repos.records.upsert({
        'id': 'shared-a-first',
        'patient_id': 'shared-remote',
        'patient_name': 'Other display name',
        'clinic': 'A',
      });
      repos.records.upsert({
        'id': 'shared-blank-b',
        'patient_id': 'shared-blank',
        'patient_name': 'Other display name',
        'clinic': 'B',
      });
      // Disallowed links and namesakes must not stand in for exact permitted ID.
      repos.records.upsert({
        'id': 'blank-a',
        'patient_id': 'blank-wrong-context',
        'patient_name': 'Remote Shared',
        'clinic': 'A',
      });
      repos.records.upsert({
        'id': 'namesake-b',
        'patient_id': 'different-id',
        'patient_name': 'Remote Shared',
        'clinic': 'B',
      });
      final server = _RawPagesServer(const [
        PatientSearchRow(
          id: 'shared-remote',
          name: 'Remote Shared',
          fileCode: '42AB',
          clinicId: 'outside',
          bucket: 0,
          sortKey: 'a',
        ),
        PatientSearchRow(
          id: 'shared-blank',
          name: 'Remote Shared',
          fileCode: '43AB',
          bucket: 0,
          sortKey: 'aa',
        ),
        PatientSearchRow(
          id: 'blank-wrong-context',
          name: 'Remote Shared',
          bucket: 0,
          sortKey: 'b',
        ),
        PatientSearchRow(
          id: 'blank-no-evidence',
          name: 'Remote Shared',
          bucket: 0,
          sortKey: 'c',
        ),
        PatientSearchRow(
          id: 'unpermitted-home',
          name: 'Remote Shared',
          clinicId: 'A',
          bucket: 0,
          sortKey: 'd',
        ),
        PatientSearchRow(
          id: 'permitted-home',
          name: 'Remote Shared',
          clinicId: 'B',
          bucket: 0,
          sortKey: 'e',
        ),
      ]);
      final container = ProviderContainer(
        overrides: [
          reposProvider.overrideWithValue(repos),
          localDbProvider.overrideWithValue(db),
          syncContextProvider.overrideWithValue(
            SyncContext(db: db, repos: repos, transport: server),
          ),
          authProvider.overrideWith(_ScopeAuth.new),
          membershipProvider.overrideWith(_ScopeMembership.new),
          cloudConfigProvider.overrideWithValue(
            const CloudConfig(
              supabaseUrl: 'https://invalid.example',
              anonKey: 'test',
            ),
          ),
          membershipClockProvider.overrideWithValue(() => now),
        ],
      );
      addTearDown(container.dispose);
      container.read(currentStaffProvider.notifier).state = {
        'id': 'staff-b',
        'clinics': ['B'],
      };
      final previousFlag = syncFlags.coldNameSearch;
      syncFlags.coldNameSearch = true;
      addTearDown(() => syncFlags.coldNameSearch = previousFlag);
      late PatientSearchSession session;
      var selected = 'B';
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: _SearchHarness(
            onCreated: (s) => session = s,
            clinicFilter: () => selected,
          ),
        ),
      );
      final changes = repos.patientReads.revision;
      await session.runNow('Remote Shared');
      expect(session.hits.map((h) => h.id), [
        'shared-remote',
        'shared-blank',
        'permitted-home',
      ]);
      final shared = session.hits.first;
      expect(shared.clinicId, 'B');
      expect(shared.fileCode, '42AB');
      expect(shared.name, 'Remote Shared');
      expect(
        session.hits.singleWhere((h) => h.id == 'shared-blank').clinicId,
        'B',
      );
      expect(repos.patientReads.revision, changes);
      selected = 'A'; // Presentation cannot grant a clinic excluded by staff.
      session.refreshScope();
      await tester.pump();
      expect(session.hits, isEmpty);
      expect(server.afterIds, [null]);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
  );
}

class _ScopeAuth extends AuthController {
  @override
  AuthState build() => const SignedOut();
}

class _ScopeMembership extends MembershipController {
  @override
  MembershipState build() => const MembershipState();
  void revoke() => state = const MembershipState(revoked: true);
}

class _GatedServer extends FakeSyncServer {
  int calls = 0;
  final result = Completer<PatientSearchResult>();
  @override
  Future<PatientSearchResult> searchPatientsV2({
    required String query,
    PatientSearchCursor? after,
    int limit = 21,
  }) {
    calls++;
    return result.future;
  }

  @override
  Future<PatientSearchResult> searchPatientsV2Cancellable({
    required String query,
    PatientSearchCursor? after,
    int limit = 21,
    required PatientSearchCancellation cancellation,
  }) => searchPatientsV2(query: query, after: after, limit: limit);
}

class _SearchHarness extends ConsumerStatefulWidget {
  const _SearchHarness({
    required this.onCreated,
    this.localOnly,
    this.clinicFilter,
  });
  final void Function(PatientSearchSession) onCreated;
  final bool Function()? localOnly;
  final String? Function()? clinicFilter;
  @override
  ConsumerState<_SearchHarness> createState() => _SearchHarnessState();
}

class _SearchHarnessState extends ConsumerState<_SearchHarness> {
  late final PatientSearchSession session;
  @override
  void initState() {
    super.initState();
    session = createAppPatientSearchSession(
      ref,
      localOnly: widget.localOnly,
      clinicFilter: widget.clinicFilter,
    );
    widget.onCreated(session);
  }

  @override
  void dispose() {
    session.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session,
    builder: (_, _) => const SizedBox.shrink(),
  );
}

class _RawPagesServer extends FakeSyncServer {
  _RawPagesServer(this.rowsForSearch);
  final List<PatientSearchRow> rowsForSearch;
  final List<String?> afterIds = [];
  @override
  Future<PatientSearchResult> searchPatientsV2({
    required String query,
    PatientSearchCursor? after,
    int limit = 21,
  }) async {
    afterIds.add(after?.id);
    final start = after == null
        ? 0
        : rowsForSearch.indexWhere((r) => r.id == after.id) + 1;
    return PatientSearchResult.ok(
      rowsForSearch.skip(start).take(limit).toList(),
    );
  }

  @override
  Future<PatientSearchResult> searchPatientsV2Cancellable({
    required String query,
    PatientSearchCursor? after,
    int limit = 21,
    required PatientSearchCancellation cancellation,
  }) => searchPatientsV2(query: query, after: after, limit: limit);
}
