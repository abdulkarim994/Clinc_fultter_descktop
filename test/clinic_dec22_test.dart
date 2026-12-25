import 'dart:convert';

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
