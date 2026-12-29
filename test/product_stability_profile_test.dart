import 'dart:async';
import 'package:dental_clinic_flutter/core/utils/ar_normalize.dart';
import 'package:dental_clinic_flutter/data/cloud/clinic_permissions.dart';
import 'package:dental_clinic_flutter/features/patients/patient_search_scope.dart';
import 'dart:convert';
import 'dart:typed_data';
import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/auth/auth_contracts.dart';
import 'package:dental_clinic_flutter/data/cloud/membership_transport.dart';
import 'package:dental_clinic_flutter/features/patients/patient_profile_screen.dart';
import 'package:dental_clinic_flutter/features/patients/patient_visits_list.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:dental_clinic_flutter/data/cloud/supabase_transport.dart';
import 'package:dental_clinic_flutter/data/repositories/patient_read_repository.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/engine.dart';
import 'package:dental_clinic_flutter/data/sync/patient_retention.dart';
import 'package:dental_clinic_flutter/features/patients/patient_profile_reads.dart';
import 'package:dental_clinic_flutter/features/patients/profile_history_review.dart';
import 'package:dental_clinic_flutter/features/patients/profile_pages.dart';
import 'package:dental_clinic_flutter/features/xrays/xray_gallery_keys.dart';
import 'package:dental_clinic_flutter/features/xrays/xray_store.dart';
import 'package:dental_clinic_flutter/features/patients/profile_settings_identity.dart';
import 'package:dental_clinic_flutter/features/patients/clinic_scope.dart';
import 'package:dental_clinic_flutter/features/patients/treatment_plan_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'support/phase3_patient_fixture.dart';

const owner = Phase3PatientFixture.owner,
    id = 'registered-1',
    clinic = 'عيادة أ',
    name = 'نور عبد الرحمن';

class _Owner extends AuthController {
  @override
  AuthState build() =>
      const SignedIn(AuthUser(uid: owner, email: 'test@example.invalid'));
}

class _Access extends MembershipController {
  @override
  MembershipState build() => const MembershipState(
    membership: Membership(
      tenantId: owner,
      role: 'owner',
      clinics: [],
      active: true,
      leaseDays: 1,
      lastRenewedAt: null,
      epoch: 1,
      isOwner: true,
    ),
  );
}

void main() {
  late Phase3PatientFixture f;
  setUp(() {
    f = Phase3PatientFixture();
    for (final pid in [id, 'other']) {
      f.repos.patients.upsert({
        'id': pid,
        'name': name,
        'phone': '0912345678',
        'clinic_id': clinic,
      });
    }
  });
  tearDown(() => f.dispose());
  PatientReadScope scope() => PatientReadScope(
    databaseIdentity: f.repos.patientReads.databaseIdentity,
    ownerUid: owner,
    patientId: id,
    name: name,
    clinic: clinic,
    identity: '',
    revision: f.repos.patientReads.revision,
    exactRegistry: true,
  );
  Map<String, Object?> visit(String key) => {
    'id': key,
    'patient_id': id,
    'name': name,
    'patient_name': name,
    'clinic': clinic,
    'date': '2026-11-06',
    'service': 'كشف',
    'amount': 5,
  };

  test(
    '60 visits across two sources including equal IDs, no name or clinic fallback',
    () {
      for (int i = 0; i < 30; i++) {
        f.repos.records.upsert(visit('v$i'));
        f.repos.prosthetics.upsert(visit('v$i'));
      }
      f.repos.records.upsert({...visit('unlinked'), 'patient_id': name});
      f.repos.records.upsert({...visit('other'), 'patient_id': 'other'});
      f.repos.records.upsert({...visit('clinic'), 'clinic': 'ب'});
      f.repos.records.upsert({...visit('debt'), 'isDebt': 1});
      f.repos.records.upsert({...visit('analysis'), 'isAnalysis': 1});
      f.insert(
        'records',
        'conflicting-payload',
        {...visit('conflicting-payload'), 'patient_id': 'other'},
        columns: {'patient_id': id},
      );
      final queries = <PatientReadQuery>[];
      final reads = PatientReadRepository(f.db, onQuery: queries.add);
      final s = scope();
      expect(reads.readExactHeader(s).count, 60);
      final seen = <(Object?, Object?)>{};
      PatientVisitCursor? cursor;
      for (final n in [20, 40, 60]) {
        queries.clear();
        final page = reads.readVisitPage(s, cursor: cursor);
        expect(page.items, hasLength(20));
        expect(queries.every((q) => q.rows <= 21), isTrue);
        for (final v in page.items) {
          expect(v['id'], startsWith('v'));
          seen.add((v['id'], v['_kind']));
        }
        expect(seen, hasLength(n));
        cursor = page.cursor;
        expect(page.hasMore, n != 60);
      }
      final print = readProfilePrintTables(f.repos, s);
      expect(print.records.map((e) => e['id']), isNot(contains('unlinked')));
      expect(print.prosthetics, hasLength(30));
    },
  );

  test('stamped columns and legacy JSON agree on linked debt and payment', () {
    f.repos.records.upsert({...visit('a'), 'isDebt': 1, 'amount': 100});
    f.repos.records.upsert({
      ...visit('b'),
      'isDebtPayment': 1,
      'debtId': 'd',
      'amount': 25,
    });
    f.repos.debts.upsert({
      ...visit('d'),
      'recordId': 'a',
      'total_amount': 100,
      'paid_amount': 25,
      'remaining': 75,
    });
    final s = scope();
    final h = f.repos.patientReads.readExactHeader(s);
    expect([h.count, h.gross, h.paid, h.remaining], [1, 10000, 2500, 7500]);
    expect(f.repos.patientReads.readVisitPage(s).items.single['id'], 'b');
  });

  test('appointment and image review is explicit, scoped and reversible', () {
    final alias = 'p:${normPhone('0912345678')}:${normAr(name)}';
    f.repos.appointments.upsert({
      ...visit('appt'),
      'patient_id': alias,
      'phone': '0912345678',
      'time': '14:00',
    });
    f.repos.xrays.upsert({
      'id': 'image',
      'patient_name': name,
      'name': 'بانوراما',
      'clinic_id': clinic,
      'patient_id': null,
      'file_key': 'abc.jpg',
      'thumbnail_data': 'only-copy',
      'upload_status': 'pending',
      'created_at': '2026-11-07T10:00:00Z',
    });
    final review = ProfileHistoryReview(f.repos, scope(), () => true);
    expect(review.legacy.searchPage(name, clinic: clinic).cards, isEmpty);
    final cards = review.candidates().cards;
    expect(cards.map((e) => e.table), ['appointments', 'xrays']);
    expect(cards.first.service, contains('14:00'));
    expect(cards.last.service, 'بانوراما');
    expect(cards.last.name, name);
    expect(cards.last.date, '2026-11-07');
    expect(
      review.legacy.readSelected(
        cards.last,
        allowedClinics: {clinic},
        clinic: clinic,
      ),
      isNull,
    );
    review.link(cards.first);
    expect(f.repos.appointments.getById('appt')!['patient_id'], id);
    expect(() => review.link(cards.last), throwsStateError);
    review.link(review.candidates().cards.single);
    expect(f.repos.xrays.getById('image')!['patient_id'], id);
    expect(review.candidates().cards, isEmpty);
    final entries = review.journal();
    expect(entries, hasLength(2));
    for (final e in entries) {
      review.undo(e.key);
      expect(() => review.undo(e.key), throwsStateError);
    }
    final image = f.repos.xrays.getById('image')!;
    expect(image['patient_id'], isNull);
    expect(image['name'], 'بانوراما');
    expect(image['file_key'], 'abc.jpg');
    expect(image['upload_status'], 'pending');
    expect(image['thumbnail_data'], 'only-copy');
    expect(f.repos.appointments.getById('appt')!['patient_id'], alias);
    expect(f.repos.appointments.getById('appt')!['time'], '14:00');
    expect(
      f.db.query(
        "SELECT action FROM audit_events WHERE action LIKE 'history.%'",
      ),
      hasLength(4),
    );
  });

  testWidgets(
    'owner can cancel, confirm and undo in a narrow Arabic review dialog',
    (t) async {
      t.view.physicalSize = const Size(360, 740);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      f.repos.appointments.upsert({
        ...visit('appt'),
        'patient_id': null,
        'time': '14:00',
        'phone': '0912345678',
      });
      final review = ProfileHistoryReview(f.repos, scope(), () => true);
      int changed = 0;
      await t.pumpWidget(
        MaterialApp(
          builder: (context, child) =>
              Directionality(textDirection: TextDirection.rtl, child: child!),
          home: Scaffold(
            body: Builder(
              builder: (ctx) => TextButton(
                onPressed: () =>
                    showHistoryReview(ctx, review, () => changed++),
                child: const Text('مراجعة'),
              ),
            ),
          ),
        ),
      );
      Future<void> tap(String caption) async {
        final item = find.text(caption);
        expect(item, findsOneWidget);
        await t.ensureVisible(item);
        await t.tap(item);
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
      }

      await tap('مراجعة');
      await tap('ربط');
      await tap('إلغاء');
      expect(changed, 0);
      expect(f.repos.appointments.getById('appt')!['patient_id'], isNull);
      await tap('ربط');
      await tap('تأكيد');
      expect(changed, 1);
      expect(f.repos.appointments.getById('appt')!['patient_id'], id);
      await tap('تراجع');
      await tap('تأكيد');
      expect(changed, 2);
      expect(f.repos.appointments.getById('appt')!['patient_id'], isNull);
      expect(find.text('تم التراجع'), findsOneWidget);
      await tap('إغلاق');
    },
  );

  test('an ignored review journal write rolls the link back', () {
    f.repos.appointments.upsert({...visit('a'), 'patient_id': null});
    f.db.execute("""CREATE TRIGGER fail_review BEFORE INSERT ON sync_meta
      WHEN NEW.key LIKE 'profile.link.%' BEGIN SELECT RAISE(IGNORE); END""");
    final review = ProfileHistoryReview(f.repos, scope(), () => true);
    final card = review.candidates().cards.single;
    expect(() => review.link(card), throwsStateError);
    expect(f.repos.appointments.getById('a')!['patient_id'], isNull);
    expect(review.journal(), isEmpty);
    expect(
      f.db.query(
        "SELECT action FROM audit_events WHERE action LIKE 'history.%'",
      ),
      isEmpty,
    );
  });

  test('no breaks, foreign rows, contradictory links or deleted identities', () {
    for (final item in [
      'break',
      'tombstone',
      'alias',
      'wrong',
      'foreign',
      'conflict',
    ]) {
      f.repos.appointments.upsert({
        ...visit(item),
        'patient_id': switch (item) {
          'alias' => 'p:999:${normAr(name)}',
          'tombstone' => 'other',
          _ => null,
        },
        if (item == 'break') 'isBreak': 1,
        if (item == 'wrong') 'clinic_id': 'ب',
        if (item == 'alias') 'phone': '0912345678',
      });
    }
    f.db.execute("UPDATE patients SET _deleted=1 WHERE id='other'");
    f.db.execute(
      "UPDATE appointments SET owner_uid='other' WHERE id='foreign'",
    );
    f.db.execute(
      "UPDATE appointments SET data=json_set(data,'\$.patient_id','fake') WHERE id='conflict'",
    );
    final review = ProfileHistoryReview(f.repos, scope(), () => true);
    final cards = review.candidates().cards;
    expect(cards.map((e) => e.storageId), ['alias', 'conflict']);
    for (final card in cards) {
      expect(() => review.link(card), throwsStateError);
    }
    expect(review.journal(), isEmpty);
  });

  test('a debt installment blocks a historical move and a later undo', () {
    f.repos.records.upsert({...visit('loose'), 'patient_id': null});
    final review = ProfileHistoryReview(f.repos, scope(), () => true);
    final card = review.candidates().cards.single;
    review.link(card);
    f.repos.debts.upsert({
      ...visit('debt'),
      'installments': [
        {'record_id': 'loose', 'amount': 5},
      ],
    });
    expect(() => review.undo(review.journal().single.key), throwsStateError);
    expect(f.repos.records.getById('loose')!['patient_id'], id);
    f.repos.records.upsert({...visit('loose'), 'patient_id': null});
    expect(
      () => review.link(review.candidates().cards.single),
      throwsStateError,
    );
  });

  test(
    'only an explicit audited action can associate an unlinked row, undo survives reopening',
    () {
      f.repos.records.upsert({...visit('loose'), 'patient_id': null});
      f.repos.records.upsert({...visit('other'), 'patient_id': 'other'});
      final review = ProfileHistoryReview(f.repos, scope(), () => true);
      expect(f.repos.patientReads.readExactHeader(scope()).count, 0);
      final candidate = review.candidates().cards.single;
      review.link(candidate);
      expect(f.repos.patientReads.readExactHeader(scope()).count, 1);
      expect(f.repos.records.getById('loose')!['_dirty'], 1);
      final again = ProfileHistoryReview(f.repos, scope(), () => true);
      final key = again.journal().single.key;
      again.undo(key);
      expect(again.journal().single.undone, isTrue);
      expect(again.candidates().cards.single.storageId, 'loose');
      expect(f.repos.records.getById('loose')!['patient_id'], isNull);
      expect(() => again.undo(key), throwsStateError);
      again.link(again.candidates().cards.single);
      f.repos.records.updateLocal('loose', {'amount': 18});
      expect(() => again.undo(again.journal().first.key), throwsStateError);
      expect(f.repos.records.getById('loose')!['amount'], 18);
    },
  );

  test(
    'revoked permission, conflicting phone and changed source reject association',
    () {
      var allowed = true;
      f.repos.records.upsert({
        ...visit('loose'),
        'patient_id': null,
        'phone': '0999999999',
      });
      final review = ProfileHistoryReview(f.repos, scope(), () => allowed);
      final card = review.candidates().cards.single;
      expect(() => review.link(card), throwsStateError);
      f.repos.records.updateLocal('loose', {'phone': '0912345678'});
      expect(() => review.link(card), throwsStateError);
      allowed = false;
      expect(() => review.candidates(), throwsStateError);
      expect(f.repos.patientReads.readExactHeader(scope()).count, 0);
    },
  );

  test('edit leases are separate per owner and are renewed on edits', () {
    void edit(int month) => retainPatientEdit(
      f.db,
      'records',
      visit('x'),
      now: DateTime(2026, month, 1),
    );
    edit(1);
    edit(4);
    f.db.setOwnerUid('another');
    edit(2);
    expect(editedPatients(f.db, '2026-03'), isEmpty);
    f.db.setOwnerUid(owner);
    expect(editedPatients(f.db, '2026-03'), {id});
  });

  test(
    'X-ray patient and clinic IDs take precedence and only cloud bytes can be evicted',
    () {
      for (final (key, pid, cl) in [
        ('a', id, clinic),
        ('b', 'other', clinic),
        ('c', id, 'ب'),
      ]) {
        f.repos.xrays.addXray(name, key, patientId: pid, clinic: cl);
      }
      expect(
        galleryXrayKeys(
          xrays: f.repos.xrays,
          db: f.db,
          cfg: {},
          patient: name,
          patientId: id,
          clinic: clinic,
        ),
        ['a'],
      );
      final store = XrayStore(
        repos: f.repos,
        baseDir: f.directory.path,
        uid: owner,
      );
      store.writeFileBytes('pending', Uint8List.fromList([1, 2]));
      final bytes = Uint8List(1 << 20);
      for (int i = 0; i < 36; i++) {
        store.cacheDownload('k$i', bytes);
      }
      expect(
        store.downloadedBytes,
        lessThanOrEqualTo(XrayStore.downloadBudget),
      );
      expect(store.fileBytes('k0'), isNull);
      expect(store.fileBytes('k35'), isNotNull);
      expect(store.fileBytes('pending'), [1, 2]);
      store.close();
      store.cacheDownload('late', bytes);
      expect(store.downloadedBytes, 0);
    },
  );

  ProfilePages pages(Future<http.Response> Function(http.Request) handle) {
    final transport = SupabaseTransport(
      baseUrl: 'https://test.invalid',
      anonKey: 'test',
      accessToken: () async => 'test',
      httpClient: MockClient(handle),
    );
    final ctx = SyncContext(db: f.db, repos: f.repos, transport: transport);
    final pages = ProfilePages(
      engine: SyncEngine(ctx),
      transport: transport,
      actor: owner,
      id: id,
      owner: owner,
      clinic: clinic,
      current: () => true,
    );
    addTearDown(pages.dispose);
    return pages;
  }

  http.Response response(
    Map body, {
    String pid = id,
    int count = 60,
    int size = 20,
    int start = 0,
  }) {
    final section = body['p_section'];
    final meta = {'section': section, 'clinic': clinic, 'patient': id};
    final rows = [
      for (int i = start; i < start + size; i++)
        {
          'entity': 'records',
          'id': 'v$i',
          'user_id': owner,
          'clinic_id': clinic,
          'server_seq': i + 1,
          '_hlc': '1730200000000:0:synthetic',
          'txid': i + 1,
          '_origin': 'synthetic',
          '_deleted': false,
          'payload': {...visit('v$i'), 'patient_id': pid},
        },
    ];
    return http.Response.bytes(
      utf8.encode(
        jsonEncode({
          ...meta,
          'actor': owner,
          'tenant': owner,
          'version': 1,
          'rows': rows,
          'count': start == 0 ? count : null,
          'next': start + size >= count
              ? null
              : {
                  ...meta,
                  'id': rows.last['id'],
                  'entity': 'records',
                  'date': '2026-11-06',
                  'activity': 0,
                },
        }),
      ),
      200,
    );
  }

  test(
    'one page per request, independent sections, explicit complete print',
    () async {
      final calls = <String>[];
      final p = pages((req) async {
        final body = jsonDecode(req.body) as Map;
        calls.add(body['p_section']);
        if (body['p_section'] == 'print') {
          return response(body, count: 60, size: 60);
        }
        if (body['p_section'] != 'visits') {
          return response(body, count: 0, size: 0);
        }
        return response(body, start: body['p_after'] == null ? 0 : 20);
      });
      await Future.wait([p.next('visits'), p.next('visits')]);
      expect(p.section('visits').failed, isFalse);
      expect(calls, ['visits']);
      expect(f.repos.patientReads.readExactHeader(scope()).count, 20);
      await p.next('visits');
      expect(f.repos.patientReads.readExactHeader(scope()).count, 40);
      await p.next('debts');
      await p.next('debts');
      expect(calls, ['visits', 'visits', 'debts']);
      expect(await p.preparePrint(), isTrue);
      expect(readProfilePrintTables(f.repos, scope()).records, hasLength(60));
    },
  );
  test(
    'a mismatched row fails the entire page, then a real retry succeeds',
    () async {
      var calls = 0;
      final p = pages(
        (req) async =>
            response(jsonDecode(req.body), pid: ++calls == 1 ? 'other' : id),
      );
      await p.next('visits');
      expect(p.section('visits').failed, isTrue);
      expect(f.repos.records.getById('v0'), isNull);
      await p.next('visits');
      expect(calls, 2);
      expect(p.section('visits').failed, isFalse);
      expect(f.repos.records.getById('v0'), isNotNull);
    },
  );
  test(
    'switching profile in flight discards old response before merge',
    () async {
      final started = Completer<void>(), release = Completer<void>();
      final p = pages((req) async {
        started.complete();
        await release.future;
        return response(jsonDecode(req.body));
      });
      final work = p.next('visits');
      await started.future;
      p.engine.ctx.invalidate();
      release.complete();
      await work;
      expect(f.repos.records.getById('v0'), isNull);
    },
  );
  testWidgets(
    'opening a real Supabase route reads just the summary and visits, debt on demand',
    (t) async {
      final calls = <String>[];
      final p = pages((req) async {
        final body = jsonDecode(req.body) as Map;
        if (req.url.path.endsWith('/fetch_patient_exact_view_summary')) {
          calls.add('header');
          return http.Response(
            jsonEncode({
              'identity_scope': 'exact_registry_id',
              'version': 1,
              'actor': owner,
              'tenant': owner,
              'basic': {'id': id},
              'has_unlinked_name_matches': false,
              'known_financial_cents': {
                'gross': 30000,
                'paid': 30000,
                'remaining': 0,
              },
            }),
            200,
          );
        }
        calls.add(body['p_section'] as String);
        return body['p_section'] == 'visits'
            ? response(body, start: body['p_after'] == null ? 0 : 20)
            : response(body, size: 0, count: 0);
      });
      final c = ProviderContainer(
        overrides: [
          dbDirProvider.overrideWithValue(f.directory.path),
          localDbProvider.overrideWithValue(f.db),
          reposProvider.overrideWithValue(f.repos),
          authProvider.overrideWith(_Owner.new),
          membershipProvider.overrideWith(_Access.new),
          syncContextProvider.overrideWithValue(p.engine.ctx),
          syncEngineProvider.overrideWithValue(p.engine),
        ],
      );
      addTearDown(c.dispose);
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: const MaterialApp(
            home: PatientProfileScreen(
              patientId: id,
              clinic: clinic,
              patientName: name,
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(calls, unorderedEquals(['header', 'visits']));
      PatientVisitsList list() =>
          t.widget<PatientVisitsList>(find.byType(PatientVisitsList));
      expect(list().items, hasLength(20));
      expect(list().fullCount, 60);
      for (int i = 0; i < 14 && list().items.length < 40; i++) {
        await t.drag(
          find.byType(CustomScrollView).first,
          const Offset(0, -365),
        );
        await t.pumpAndSettle();
      }
      expect(list().items, hasLength(40));
      expect(list().contextError, isNull);
      expect(calls.where((v) => v == 'visits'), hasLength(2));
      t
          .widget<CustomScrollView>(find.byType(CustomScrollView).first)
          .controller!
          .jumpTo(0);
      await t.pumpAndSettle();
      await t.ensureVisible(find.byKey(const Key('psec-debts')));
      await t.tap(find.byKey(const Key('psec-debts')));
      await t.pumpAndSettle();
      expect(calls.last, 'debts');
      expect(calls, hasLength(4));
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    },
  );
  test('same name and same phone cannot share medical data or plan keys', () {
    final a = ProfileSettingsIdentity.resolve(f.repos, id, name, '0912345678');
    final b = ProfileSettingsIdentity.resolve(
      f.repos,
      'other',
      name,
      '0912345678',
    );
    expect(a.name, isNot(b.name));
    final cfg = medicalScopedWrite(
      {clinicScopedKey(name, clinic): 'ambiguous'},
      a.name,
      clinic,
      a.phone,
      'target',
    );
    expect(a.readMedical(cfg, clinic), 'target');
    expect(b.readMedical(cfg, clinic), isNull);
    expect(a.readMedical(cfg, 'ب'), isNull);
    final plans = TreatmentPlanStore(f.repos.settings);
    plans.add(a.name, clinic, 'اختبار', phone: a.phone);
    expect(
      plans.preview(a.name, clinic, phone: a.phone, exactOnly: a.exactOnly),
      hasLength(1),
    );
    expect(
      plans.preview(b.name, clinic, phone: b.phone, exactOnly: b.exactOnly),
      isEmpty,
    );
  });
  test(
    'clinic logins use a verified actor binding, never a foreign or expired cache',
    () async {
      const tenant = 'synthetic-clinic-owner';
      final access = Membership(
        tenantId: tenant,
        role: 'clinic',
        clinics: const [clinic],
        active: true,
        leaseDays: 5,
        lastRenewedAt: DateTime.now(),
        epoch: 5,
        isOwner: false,
        permissions: const ClinicPermissions(patientsRecords: true),
      );
      void bind(String actor, {bool permitted = true}) {
        f.db.execute(
          "INSERT OR REPLACE INTO sync_meta(key,value) VALUES('membership.cache',?)",
          [
            jsonEncode({
              ...access.toJson(),
              'local_actor_uid': actor,
              'permissions': {'patients_records': permitted},
            }),
          ],
        );
      }

      bool valid(String cl) => readPatientSearchScope(
        f.repos,
        contextIdentity: f.db,
        membership: access,
        accountEpoch: 1,
        selectedClinic: cl,
        now: DateTime.now(),
      ).isValid;
      bind(owner);
      expect(valid(clinic), isTrue);
      expect(valid('other'), isFalse);
      final transport = SupabaseTransport(
        baseUrl: 'https://test.invalid',
        anonKey: 'test',
        accessToken: () async => 'test',
        httpClient: MockClient((req) async {
          final payload = jsonDecode(
            utf8.decode(
              response(jsonDecode(req.body), size: 1, count: 1).bodyBytes,
            ),
          );
          payload['tenant'] = tenant;
          payload['rows'][0]['user_id'] = tenant;
          return http.Response.bytes(utf8.encode(jsonEncode(payload)), 200);
        }),
      );
      final ctx = SyncContext(db: f.db, repos: f.repos, transport: transport);
      final pages = ProfilePages(
        engine: SyncEngine(ctx),
        transport: transport,
        actor: owner,
        tenant: tenant,
        id: id,
        owner: owner,
        clinic: clinic,
        current: () => valid(clinic),
      );
      addTearDown(pages.dispose);
      await pages.next('visits');
      expect(pages.section('visits').failed, isFalse);
      expect(
        f.repos.patientReads.readVisitPage(scope()).items.single['owner_uid'],
        owner,
      );
      expect(readProfilePrintTables(f.repos, scope()).records, hasLength(1));
      bind('different-account');
      expect(valid(clinic), isFalse);
      expect(
        () => f.repos.patientReads.readVisitPage(scope()),
        throwsStateError,
      );
      expect(() => readProfilePrintTables(f.repos, scope()), throwsStateError);
      bind(owner, permitted: false);
      expect(valid(clinic), isFalse);
      expect(
        () => f.repos.patientReads.readVisitPage(scope()),
        throwsStateError,
      );
      bind(owner);
      f.db.execute(
        "INSERT INTO sync_meta(key,value) VALUES('membership.last_renewed_ms','1')",
      );
      expect(valid(clinic), isFalse);
      expect(
        () => f.repos.patientReads.readVisitPage(scope()),
        throwsStateError,
      );
    },
  );
  test('explicit print rejects a repeated or truncated final page', () async {
    for (final overlap in [true, false]) {
      var calls = 0;
      final source = pages((req) async {
        final body = jsonDecode(req.body);
        if (++calls == 1) return response(body, count: 201, size: 200);
        return response(body, count: overlap ? 1 : 0, size: overlap ? 1 : 0);
      });
      expect(await source.preparePrint(), isFalse);
      expect(calls, 2);
    }
  });
  test('a repeated cursor does not advance the active visit page', () async {
    final source = pages((req) async => response(jsonDecode(req.body)));
    await source.next('visits');
    await source.next('visits');
    expect(source.section('visits').failed, isTrue);
    expect(f.repos.patientReads.readExactHeader(scope()).count, 20);
  });
}
