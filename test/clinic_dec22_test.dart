import 'dart:async';
import 'dart:convert';
import 'package:dental_clinic_flutter/features/finance/finance_screen.dart'
    show financeRevProvider;
import 'package:dental_clinic_flutter/features/finance/money_server_close.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart'
    show PatientSearchCancellation;

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/auth/auth_contracts.dart';
import 'package:dental_clinic_flutter/data/cloud/membership_transport.dart';
import 'package:dental_clinic_flutter/data/cloud/money_close_transport.dart';
import 'package:dental_clinic_flutter/data/cloud/supabase_transport.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/features/finance/treasury_overview.dart';
import 'package:dental_clinic_flutter/features/patients/patient_view_only.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'support/phase3_patient_fixture.dart';

const owner = Phase3PatientFixture.owner;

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
  testWidgets('stalled profit read frees its slot for the next attempt', (tester) async {
    var calls = 0;
    final stalled = Completer<http.Response>();
    final remote = MoneyCloseTransport(
      baseUrl: 'https://example.invalid', anonKey: 'test',
      accessToken: () async => 'test',
      httpClient: MockClient((req) async {
        if (++calls == 1) return stalled.future;
        return http.Response(jsonEncode([{
          'month':'2024-01', 'source':'empty', 'doctor_pct':0,
          'fields':{'empty_verified':true},
        }]),200);
      }),
    );
    addTearDown(remote.close);
    final first = expectLater(remote.readMonth('2024-01'),
        throwsA(isA<MoneyCloseException>().having((e) => e.code, 'code', 'read timeout')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 12));
    await first;
    final fresh = await remote.readMonth('2024-01');
    expect(fresh.single.source, 'empty');
    expect(calls, 2);
    stalled.complete(http.Response('[]',200));
    await tester.pump();
  });

  testWidgets('retry makes one new monthly request and shows confirmed empty data',
      (tester) async {
    final f = Phase3PatientFixture();
    addTearDown(f.dispose);
    var calls = 0;
    final response = Completer<http.Response>();
    final remote = MoneyCloseTransport(
      baseUrl: 'https://example.invalid', anonKey: 'test',
      accessToken: () async => 'test',
      httpClient: MockClient((req) async {
        expect(req.url.pathSegments.last, 'read_profit_month');
        calls++;
        if (calls == 1) return http.Response('{"code":"XX000"}', 500);
        return response.future;
      }),
    );
    addTearDown(remote.close);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        dbDirProvider.overrideWithValue(f.directory.path),
        localDbProvider.overrideWithValue(f.db),
        authProvider.overrideWith(_Owner.new),
        membershipProvider.overrideWith(_Access.new),
        moneyCloseTransportProvider.overrideWithValue(remote),
      ],
      child: MaterialApp(home: Scaffold(body: Consumer(
        builder: (context, ref, child) => serverProfitBody(
          ref, '2024-01', 50, (months) => const Text('verified summary'),
        )!,
      ))),
    ));
    await tester.pump();
    await tester.pump();
    expect(calls, 1);
    await tester.tap(find.textContaining('إعادة تحميل'));
    await tester.pump();
    await tester.pump();
    expect(calls, 2);
    expect(find.textContaining('إعادة تحميل'), findsNothing);
    response.complete(http.Response(jsonEncode([{
      'month':'2024-01', 'source':'empty', 'doctor_pct':0,
      'fields':{'empty_verified':true},
    }]),200));
    await tester.pump();
    await tester.pump();
    expect(find.text('verified summary'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  test('concurrent year reads share one request and recover in two bounded halves', () async {
    final calls = <String>[];
    final remote = MoneyCloseTransport(
      baseUrl: 'https://example.invalid', anonKey: 'test',
      accessToken: () async => 'test',
      httpClient: MockClient((req) async {
        final fn = req.url.pathSegments.last;
        calls.add(fn);
        if (fn == 'get_money_year') return http.Response('{"code":"57014"}', 500);
        final keys = jsonDecode(req.body)['p_months'] as List;
        expect(keys.length, 6);
        return http.Response(jsonEncode([for(final m in keys) {
          'month':m,'doctor_pct':0,'source':'empty','fields':{'empty_verified':true},
        }]),200);
      }),
    );
    addTearDown(remote.close);
    final both = await Future.wait([remote.getYear('2024'), remote.getYear('2024')]);
    for (final rows in both) {
      expect(rows.map((r) => r.month).toSet().length, 12);
    }
    expect(calls, ['get_money_year','get_money_months','get_money_months']);
  });

  test(
    'entry search filters the registry before pagination, independent of global history',
    () async {
      final calls = <String>[];
      final transport = SupabaseTransport(
        baseUrl: 'https://example.invalid',
        anonKey: 'test',
        accessToken: () async => 'test',
        rankedSearch: true,
        httpClient: MockClient((req) async {
          calls.add(req.url.pathSegments.last);
          final body = jsonDecode(req.body);
          expect(body['p_clinic'], 'A');
          expect(body['p_limit'], 21);
          return http.Response('[]', 200);
        }),
      );
      addTearDown(transport.close);
      for (final editor in [true, false]) {
        final result = await transport.searchPatientsV2Cancellable(
          query: 'نور الهدى',
          clinic: 'A',
          registeredOnly: editor,
          cancellation: PatientSearchCancellation(),
        );
        expect(result.ok, isTrue);
      }
      expect(calls, ['clinic_registry_search', 'clinic_directory_search']);
    },
  );

  test('registry match uses exact ID and rejects unexpected rows', () async {
    var id = 'patient-1';
    final transport = SupabaseTransport(
      baseUrl: 'https://example.invalid',
      anonKey: 'test',
      accessToken: () async => 'test',
      httpClient: MockClient((req) async {
        expect(req.url.pathSegments.last, 'clinic_registry_match');
        expect(jsonDecode(req.body), {
          'p_id': 'patient-1',
          'p_name': 'أحمد علي',
        });
        return http.Response.bytes(
          utf8.encode(
            jsonEncode([
              {
                'entity': 'patients',
                'id': id,
                'payload': {'name': 'أحمد علي'},
              },
            ]),
          ),
          200,
        );
      }),
    );
    addTearDown(transport.close);
    Future load() => transport.registryMatch(
      ' أحمد علي ',
      id: 'patient-1',
      cancellation: PatientSearchCancellation(),
    );
    expect((await load()).single.id, 'patient-1');
    id = 'patient-2';
    await expectLater(load(), throwsFormatException);
    final cancelled = PatientSearchCancellation()..cancel();
    await expectLater(
      transport.registryMatch('أحمد', cancellation: cancelled),
      throwsA(isA<http.RequestAbortedException>()),
    );
  });

  test(
    'historical activity stays in selected clinic and cursor moves backwards',
    () async {
      String? clinic;
      var txid = 8;
      final transport = SupabaseTransport(
        baseUrl: 'https://example.invalid',
        anonKey: 'test',
        accessToken: () async => 'test',
        httpClient: MockClient((req) async {
          expect(req.url.pathSegments.last, 'clinic_activity_page');
          expect(jsonDecode(req.body)['p_clinic_id'], clinic);
          return http.Response(
            jsonEncode([
              {'item_key': 'debts:1', 'source_clinic': 'B', 'change_id': txid},
            ]),
            200,
          );
        }),
      );
      addTearDown(transport.close);
      Future<List<Map>> page([Map? cursor]) => transport.historyPage(
        'p1',
        clinic ?? 'A',
        cursor,
        PatientSearchCancellation(),
        activity: true,
        allClinics: clinic == null,
      );
      final first = (await page()).single;
      expect(first['source_clinic'], 'B');
      txid = 9;
      await expectLater(page(first), throwsFormatException);
      clinic = 'A';
      await expectLater(page(), throwsFormatException);
      clinic = 'B';
      expect(await page(), hasLength(1));
    },
  );

  testWidgets(
    'treasury releases verified months when the last pane closes',
    (t) async {
      final f = Phase3PatientFixture();
      addTearDown(f.dispose);
      var reads = 0;
      final client = MoneyCloseTransport(
        baseUrl: 'https://example.invalid',
        anonKey: 'test',
        accessToken: () async => 'test',
        httpClient: MockClient((req) async {
          reads++;
          return http.Response(
            jsonEncode({
              'actor': owner,
              'tenant': owner,
              'version': 1,
              'allScope': true,
              'month': '2024-02',
              'clinicCash': reads,
              'clinicXfer': 0,
              'prosCash': 0,
              'prosXfer': 0,
              'analCash': 0,
              'analXfer': 0,
              'expCash': 0,
              'expXfer': 0,
              'clinics': {},
            }),
            200,
          );
        }),
      );
      addTearDown(client.close);
      final c = ProviderContainer(
        overrides: [
          dbDirProvider.overrideWithValue(f.directory.path),
          localDbProvider.overrideWithValue(f.db),
          authProvider.overrideWith(_Owner.new),
          membershipProvider.overrideWith(_Access.new),
          moneyCloseTransportProvider.overrideWithValue(client),
        ],
      );
      final provider = treasuryMonthProvider('2024-02');
      Future<void> visit(int expected) async {
        final sub = c.listen(provider, (_, _) {});
        await t.pump();
        expect(
          c.read(provider).requireValue.amount('clinicCash'),
          expected / 100,
        );
        expect(reads, expected);
        sub.close();
        await t.pump(const Duration(milliseconds: 1));
      }

      try {
        await visit(1);
        await visit(2);
        final sub = c.listen(provider, (_, _) {});
        await t.pump();
        expect(reads, 3);
        c.read(financeRevProvider.notifier).state++;
        await t.pump(const Duration(milliseconds: 1));
        expect(reads, 4);
        sub.close();
      } finally {
        c.dispose();
      }
    },
  );

  test('push recognizes a revoked membership even with HTTP 200', () async {
    final transport = SupabaseTransport(
      baseUrl: 'https://example.invalid',
      anonKey: 'test',
      accessToken: () async => 'test',
      httpClient: MockClient(
        (_) async => http.Response('{"error":"membership_revoked"}', 200),
      ),
    );
    await expectLater(
      transport.applyChanges(const []),
      throwsA(isA<MembershipRevokedException>()),
    );
  });

  test(
    'history retries a temporary outage and rejects repeated cursors',
    () async {
      var calls = 0;
      final transport = SupabaseTransport(
        baseUrl: 'https://example.invalid',
        anonKey: 'test',
        accessToken: () async => 'test',
        httpClient: MockClient((req) async {
          if (++calls == 1) return http.Response('{}', 503);
          return http.Response('[{"item_key":"records:a","change_id":8}]', 200);
        }),
      );
      final token = PatientSearchCancellation();
      final page = await transport.historyPage('id', 'A', null, token);
      expect(calls, 2);
      await expectLater(
        transport.historyPage('id', 'A', page.single, token),
        throwsFormatException,
      );
      expect(calls, 3);
    },
  );

  testWidgets(
    'annual report keeps eleven verified months while the twelfth closes',
    (tester) async {
      final f = Phase3PatientFixture();
      addTearDown(f.dispose);
      final calls = <String>[];
      final requestedMonths = <String>[];
      Map<String, Object> empty(String month) => {
        'month': month,
        'source': 'empty',
        'doctor_pct': 50,
        'fields': {'empty_verified': true},
      };
      final remote = MoneyCloseTransport(
        baseUrl: 'https://example.invalid',
        anonKey: 'test',
        accessToken: () async => 'test',
        httpClient: MockClient((req) async {
          final fn = req.url.pathSegments.last;
          calls.add(fn);
          if (fn == 'get_money_year') {
            return http.Response(
              jsonEncode([
                for (var m = 1; m <= 11; m++)
                  empty('2024-${m.toString().padLeft(2, "0")}'),
                {
                  'month': '2024-12',
                  'source': 'unclosed',
                  'pending_reclose': true,
                },
              ]),
              200,
            );
          }
          if (fn == 'request_money_close') return http.Response('1', 200);
          requestedMonths.add(jsonDecode(req.body)['p_month'] as String);
          return http.Response(jsonEncode([empty('2024-12')]), 200);
        }),
      );
      addTearDown(remote.close);
      final container = ProviderContainer(
        overrides: [
          dbDirProvider.overrideWithValue(f.directory.path),
          localDbProvider.overrideWithValue(f.db),
          authProvider.overrideWith(_Owner.new),
          membershipProvider.overrideWith(_Access.new),
          moneyCloseTransportProvider.overrideWithValue(remote),
        ],
      );
      try {
        final provider = profitPeriodProvider('2024');
        container.listen(provider, (_, _) {});
        await tester.pump();
        expect(container.read(provider).requireValue.pending, 1);
        await tester.pump(const Duration(seconds: 20));
        await tester.pump();
        final finalState = container.read(provider);
        expect(finalState.error, isNull, reason: '${finalState.stackTrace}');
        expect(finalState.requireValue.months.length, 12, reason: '$calls');
        expect(calls, [
          'get_money_year',
          'request_money_close',
          'read_profit_month',
        ]);
        expect(requestedMonths, ['2024-12']);
      } finally {
        container.dispose();
      }
    },
  );

  test(
    'reopening a year reads cache first and requests only the changed month',
    () async {
      final f = Phase3PatientFixture();
      addTearDown(f.dispose);
      final calls = <String>[];
      final keys = [
        for (var i = 1; i <= 12; i++) '2024-${i.toString().padLeft(2, "0")}',
      ];
      Map<String, Object> empty(String m) => {
        'month': m,
        'source': 'empty',
        'doctor_pct': 50,
        'fields': {'empty_verified': true},
      };
      final remote = MoneyCloseTransport(
        baseUrl: 'https://example.invalid',
        anonKey: 'test',
        accessToken: () async => 'test',
        httpClient: MockClient((req) async {
          final fn = req.url.pathSegments.last;
          calls.add(fn);
          if (fn == 'get_money_year') {
            return http.Response(jsonEncode(keys.map(empty).toList()), 200);
          }
          if (fn == 'clinic_period_versions') {
            return http.Response(
              jsonEncode([
                for (final k in keys)
                  {'period': k, 'version_no': k == '2024-03' ? -1 : 0},
              ]),
              200,
            );
          }
          expect(jsonDecode(req.body)['p_month'], '2024-03');
          return http.Response(jsonEncode([empty('2024-03')]), 200);
        }),
      );
      addTearDown(remote.close);
      for (final reopening in [false, true]) {
        final container = ProviderContainer(
          overrides: [
            dbDirProvider.overrideWithValue(f.directory.path),
            localDbProvider.overrideWithValue(f.db),
            authProvider.overrideWith(_Owner.new),
            membershipProvider.overrideWith(_Access.new),
            moneyCloseTransportProvider.overrideWithValue(remote),
          ],
        );
        final results = <bool>[];
        final ready = Completer<void>();
        container.listen(profitPeriodProvider('2024'), (_, state) {
          if (state.hasError) {
            ready.completeError(state.error!);
            return;
          }
          final data = state.asData?.value;
          if (data == null) return;
          results.add(data.stale);
          if (!data.stale) ready.complete();
        });
        try {
          await ready.future.timeout(const Duration(seconds: 5));
          expect(results, reopening ? [true, false] : [false]);
        } finally {
          container.dispose();
        }
      }
      expect(calls, [
        'get_money_year',
        'clinic_period_versions',
        'read_profit_month',
      ]);
    },
  );

  test(
    'verified summaries persist by owner, clinic permission scope and month',
    () {
      final f = Phase3PatientFixture();
      addTearDown(f.dispose);
      final store = ProfitMonthStore(f.db, owner, 'A');
      final row = ClosedMonthRow.fromJson({
        'month': '2024-01',
        'source': 'empty',
        'doctor_pct': 50,
        'fields': {'empty_verified': true},
      });
      store.write({
        '2024-01': [row],
      }, DateTime.utc(2024, 2, 6));
      expect(
        ProfitMonthStore(f.db, owner, 'A').read('2024-01')?.rows.single.source,
        'empty',
      );
      expect(ProfitMonthStore(f.db, owner, 'B').read('2024-01'), isNull);
      expect(
        () => store.write({
          '2024-02': [row],
        }, DateTime.now()),
        throwsFormatException,
      );
      f.db.setOwnerUid('other');
      expect(store.read('2024-01'), isNull);
    },
  );

  test(
    'directory keeps historical identity and fetches only selected visits',
    () async {
      final transport = SupabaseTransport(
        baseUrl: 'https://example.invalid',
        anonKey: 'test',
        rankedSearch: true,
        accessToken: () async => 'test',
        httpClient: MockClient((req) async {
          final query = jsonDecode(req.body);
          if (req.url.path.endsWith('clinic_directory_search')) {
            expect(query['p_q'], 'ريم');
            return http.Response.bytes(
              utf8.encode(
                jsonEncode([
                  {
                    'id': 'old',
                    'registered': false,
                    'name': 'ريم',
                    'clinic_id': 'A',
                    'sort_key': 'ريم',
                    'bucket': 0,
                  },
                ]),
              ),
              200,
            );
          }
          expect(req.url.path.endsWith('clinic_history_page'), isTrue);
          expect(query['p_patient_id'], 'old');
          expect(query['p_clinic_id'], 'A');
          return http.Response('[]', 200);
        }),
      );
      final result = await transport.searchPatientsV2(query: 'ريم');
      final row = result.rows.single;
      expect(row.registered, isFalse);
      expect(
        await transport.historyPage(
          row.id,
          row.clinicId,
          null,
          PatientSearchCancellation(),
        ),
        isEmpty,
      );
    },
  );

  test(
    'treasury accepts integer cents for only one verified owner and period',
    () {
      final json = <String, Object>{
        'actor': owner,
        'tenant': owner,
        'version': 1,
        'allScope': true,
        'month': '2024-02',
        'clinicCash': 100,
        'clinicXfer': 0,
        'prosCash': 200,
        'prosXfer': 0,
        'analCash': 300,
        'analXfer': 0,
        'expCash': 10,
        'expXfer': 20,
        'clinics': {'A': 300},
      };
      TreasuryOverview parse() =>
          TreasuryOverview.parse(json, owner, '2024-02');
      expect(parse().expenses, .3);
      expect(parse().clinic('A'), 3);
      json['expCash'] = 2.1;
      expect(parse, throwsFormatException);
      json['expCash'] = 10;
      json['tenant'] = 'other';
      expect(parse, throwsFormatException);
    },
  );

  test(
    'month reads never call the annual reader even on RPC compatibility fallback',
    () async {
      final requests = <String>[];
      final remote = MoneyCloseTransport(
        baseUrl: 'https://example.invalid',
        anonKey: 'test',
        accessToken: () async => 'test',
        httpClient: MockClient((request) async {
          requests.add(request.url.pathSegments.last);
          if (requests.length == 1) {
            return http.Response('{"code":"PGRST202"}', 404);
          }
          expect(jsonDecode(request.body), {
            'p_months': ['2024-03'],
          });
          return http.Response('[]', 200);
        }),
      );
      addTearDown(remote.close);
      await remote.readMonth('2024-03');
      expect(requests, ['read_profit_month', 'get_money_months']);
    },
  );

  testWidgets(
    'cold view reads one identity and loads only selected sections without persisting',
    (t) async {
      final fixture = Phase3PatientFixture();
      addTearDown(fixture.dispose);
      final requests = <String>[];
      final transport = SupabaseTransport(
        baseUrl: 'https://example.invalid',
        anonKey: 'test',
        accessToken: () async => 'test',
        httpClient: MockClient((request) async {
          final body = jsonDecode(request.body);
          expect(body['p_patient_id'], 'synthetic');
          expect(body['p_clinic_id'], 'A');
          final section = body['p_entity'];
          requests.add(section ?? 'summary');
          final json = {
            'identity_scope': 'exact_registry_id',
            if (section == null) ...{
              'basic': {'name': 'ريم علي', 'id': 'synthetic'},
              'actor': owner,
              'tenant': owner,
              'version': 1,
            } else ...{
              'section': section,
              'rows': [
                {
                  'id': 'row',
                  'user_id': owner,
                  'clinic_id': 'A',
                  'entity': section,
                  '_deleted': false,
                  'payload': {
                    'patient_id': 'synthetic',
                    'service': 'معالجة تجريبية',
                  },
                },
              ],
              'has_more': false,
            },
          };
          return http.Response.bytes(utf8.encode(jsonEncode(json)), 200);
        }),
      );
      addTearDown(transport.close);
      final source = SyncContext(
        db: fixture.db,
        repos: fixture.repos,
        transport: transport,
      );
      await t.pumpWidget(
        ProviderScope(
          overrides: [
            authProvider.overrideWith(_Owner.new),
            membershipProvider.overrideWith(_Access.new),
            syncContextProvider.overrideWithValue(source),
          ],
          child: MaterialApp(
            home: PatientViewOnly(
              patientId: 'synthetic',
              clinic: 'A',
              owner: owner,
              source: source,
              transport: transport,
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(requests, ['summary']);
      expect(find.text('ريم علي'), findsOneWidget);
      for (final label in [
        'الزيارات',
        'الديون',
        'خطة العلاج',
        'المعلومات الطبية',
        'الزيارات',
      ]) {
        await t.tap(find.text(label));
        await t.pumpAndSettle();
      }
      expect(requests, ['summary', 'records', 'debts']);
      expect(find.text('معالجة تجريبية'), findsOneWidget);
      expect(fixture.repos.records.getById('row'), isNull);
      expect(fixture.repos.debts.getById('row'), isNull);
      await t.pumpWidget(const SizedBox());
    },
  );
}
