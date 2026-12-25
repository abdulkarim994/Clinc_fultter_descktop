import 'dart:async';
import 'dart:convert';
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
      for (final label in ['الزيارات', 'الديون', 'الزيارات']) {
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
