import 'dart:convert';
import 'dart:io';
import 'package:dental_clinic_flutter/features/records/form_draft.dart';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/cloud/supabase_transport.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart' show LocalDb;
import 'package:dental_clinic_flutter/data/db/worker_db_isolate.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/auth/account_cleaner.dart';
import 'package:dental_clinic_flutter/features/settings/system_health.dart';
import 'package:dental_clinic_flutter/features/finance/installment_dialog.dart';
import 'package:dental_clinic_flutter/features/staff/staff_session.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test(
    'support exports only typed counters, no logs, session identifiers or clinical payloads',
    () {
      final report =
          jsonDecode(
                supportSummary(
                  network: NetPhase.offline,
                  queue: const PendingCounts(
                    dirty: 2,
                    quarantined: 1,
                    uploads: 4,
                  ),
                  integrity: Integrity.unknown,
                  release: ReleaseState.unknown,
                  bytes: null,
                  lastSuccessfulSync: null,
                  schema: 101,
                  cloud: true,
                  running: false,
                  archiveValid: null,
                ),
              )
              as Map;
      expect(
        report.keys,
        unorderedEquals([
          'format',
          'version',
          'os',
          'schema',
          'cloud',
          'network',
          'running',
          'pending',
          'failed',
          'uploads',
          'last_sync_ms',
          'database_bytes',
          'integrity',
          'release',
          'unexpired_archive',
        ]),
      );
      expect(report['failed'], 1);
      expect(report['last_sync_ms'], isNull);
      expect(report['unexpired_archive'], isNull);
    },
  );
  test(
    'one-session endpoint accepts opaque targets only and never retries on 401',
    () async {
      final target = 'a7' * 32;
      var calls = 0;
      final client = SupabaseTransport(
        baseUrl: 'https://example.invalid',
        anonKey: 'public',
        accessToken: () async => 'fake',
        httpClient: MockClient((r) async {
          expect(r.method, 'POST');
          expect(r.url.path, '/rest/v1/rpc/end_other_session_v6');
          expect(jsonDecode(r.body), {'target': target});
          expect(r.headers['Authorization'], 'Bearer fake');
          calls++;
          return calls == 1
              ? http.Response('true', 200)
              : http.Response('', 401);
        }),
      );
      addTearDown(client.close);
      await expectLater(client.signOutSession('invalid'), throwsArgumentError);
      expect(calls, 0);
      expect(await client.signOutSession(target), isTrue);
      await expectLater(client.signOutSession(target), throwsStateError);
      expect(calls, 2);
    },
  );
  testWidgets(
    'form draft survives immediate teardown, scopes and respects changed base values',
    (t) async {
      final db = LocalDb.open(':memory:')..setOwnerUid('a');
      addTearDown(db.close);
      final scope = ProviderContainer(
        overrides: [
          localDbProvider.overrideWithValue(db),
          cloudConfigProvider.overrideWithValue(null),
          dbDirProvider.overrideWithValue('.'),
        ],
      );
      addTearDown(scope.dispose);
      late WidgetRef ref;
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: scope,
          child: Consumer(
            builder: (ctx, r, child) {
              ref = r;
              return const SizedBox();
            },
          ),
        ),
      );
      String open(String base, {String? value, bool save = false}) {
        final field = TextEditingController(text: base);
        final d = FormDraft(ref, 'settings', {'centerName': field})..attach();
        final initial = field.text;
        if (value != null) field.text = value;
        if (save) d.saved(['centerName']);
        d.dispose();
        field.dispose();
        return initial;
      }

      open('old', value: 'new');
      db.setOwnerUid('b');
      expect(open('old'), 'old');
      db.setOwnerUid('a');
      expect(open('server'), 'server');
      expect(open('old', save: true), 'new');
      expect(open('old'), 'old');
    },
  );

  test(
    'session review and logout target only other sessions and never replay',
    () async {
      final paths = <String>[];
      final client = SupabaseTransport(
        baseUrl: 'https://example.invalid',
        anonKey: 'public',
        accessToken: () async => 'fake',
        httpClient: MockClient((r) async {
          expect(r.headers['Authorization'], 'Bearer fake');
          paths.add(r.url.path);
          if (paths.length == 1) return http.Response('{"sessions":[]}', 200);
          expect(r.url.queryParameters['scope'], 'others');
          return http.Response('', 401);
        }),
      );
      addTearDown(client.close);
      expect((await client.ownerHealth())['sessions'], isEmpty);
      await expectLater(client.signOutOtherSessions(), throwsStateError);
      expect(paths, ['/rest/v1/rpc/owner_health_v6', '/auth/v1/logout']);
    },
  );
  test(
    'SQLCipher check and derived index rebuild preserve pending operations',
    () async {
      final root = Directory.systemTemp.createTempSync();
      addTearDown(() => root.deleteSync(recursive: true));
      final path = '${root.path}/test.sqlite';
      final key = 'ab' * 32;
      final db = LocalDb.open(path, encryptionKey: key);
      addTearDown(db.close);
      Repositories(db).records.upsertLocal({
        'id': 'a',
        'name': 'Private',
        'date': '2026-06-01',
        'amount': '5.30',
      });
      final before = db.query('select * from records');
      expect(await runWithWorkerDb(path, key, quickCheck), Integrity.ok);
      expect(await rebuildPatientActivityInWorker(path, key), isTrue);
      expect(db.query('select * from records'), before);
      expect(countAccountPending(db).dirty, greaterThan(0));
    },
  );
  testWidgets(
    'payment stays single from opening and rechecks staff before commit',
    (t) async {
      final db = LocalDb.open(':memory:');
      addTearDown(db.close);
      const debt = {
        'id': 'a',
        'name': 'Synthetic',
        'remaining': 20,
        'totalAmount': 20,
        'clinic': 'A',
      };
      final scope = ProviderContainer(
        overrides: [
          localDbProvider.overrideWithValue(db),
          cloudConfigProvider.overrideWithValue(null),
          dbDirProvider.overrideWithValue('.'),
        ],
      );
      addTearDown(scope.dispose);
      scope.read(reposProvider).debts.upsertLocal(debt);
      late Future<InstallmentOutcome?> Function() open;
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: scope,
          child: MaterialApp(
            home: Consumer(
              builder: (ctx, ref, _) {
                open = () => showInstallmentDialog(ctx, ref, debt);
                return const Scaffold();
              },
            ),
          ),
        ),
      );
      final first = open();
      final duplicate = open();
      await t.pumpAndSettle();
      expect(find.byKey(const Key('inst-confirm')), findsOneWidget);
      await t.tap(find.text('إلغاء'));
      await t.pumpAndSettle();
      expect(await first, isNull);
      expect(await duplicate, isNull);
      final next = open();
      await t.pumpAndSettle();
      await t.enterText(find.byKey(const Key('inst-amount')), '10');
      scope.read(currentStaffProvider.notifier).state = {'role': 'staff'};
      await t.tap(find.byKey(const Key('inst-confirm')));
      await t.pumpAndSettle();
      expect(await next, isNull);
      expect(scope.read(reposProvider).records.getAll(), isEmpty);
    },
  );
  for (final width in [320.0, 1200.0]) {
    testWidgets(
      'local health respects unknown values and small screens $width',
      (t) async {
        t.view.physicalSize = Size(width, 850);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        final db = LocalDb.open(':memory:');
        addTearDown(db.close);
        await t.pumpWidget(
          ProviderScope(
            overrides: [
              localDbProvider.overrideWithValue(db),
              cloudConfigProvider.overrideWithValue(null),
              dbDirProvider.overrideWithValue('.'),
            ],
            child: const MaterialApp(
              home: Directionality(
                textDirection: TextDirection.rtl,
                child: Scaffold(
                  body: SingleChildScrollView(child: SystemHealthSection()),
                ),
              ),
            ),
          ),
        );
        await t.pump();
        expect(find.text('وضع محلي'), findsOneWidget);
        await t.tap(find.byKey(const Key('health-check')));
        await t.pumpAndSettle();
        expect(find.text('سليمة'), findsOneWidget);
        expect(find.byKey(const Key('health-sessions')), findsNothing);
        final activity = find.byKey(const Key('health-activity'));
        await t.ensureVisible(activity);
        await t.pumpAndSettle();
        await t.tap(activity);
        await t.pumpAndSettle();
        expect(find.text('سجل النشاط'), findsOneWidget);
        expect(t.takeException(), isNull);
      },
    );
  }
}
