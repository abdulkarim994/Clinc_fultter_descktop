import 'dart:convert';

import 'package:dental_clinic_flutter/app/payment_revision.dart';
import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/money.dart';
import 'package:dental_clinic_flutter/core/widgets/money_input.dart';
import 'package:dental_clinic_flutter/data/cloud/money_close_transport.dart';
import 'package:dental_clinic_flutter/features/appointments/appointments_tab.dart';
import 'package:dental_clinic_flutter/features/finance/finance_screen.dart';
import 'package:dental_clinic_flutter/features/finance/debt_actions.dart'
    show payDebtInstallment;
import 'package:dental_clinic_flutter/features/finance/financial_changes.dart';
import 'package:dental_clinic_flutter/features/finance/treasury_overview.dart';
import 'package:dental_clinic_flutter/features/patients/patients_tab.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/phase3_patient_fixture.dart';

void main() {
  testWidgets(
    'payment refreshes one clinic and two affected periods, not another treasury or appointment list',
    (t) async {
      final f = Phase3PatientFixture();
      addTearDown(f.dispose);
      for (final clinic in ['A', 'B']) {
        f.repos.records.upsertLocal({
          'id': 'base-$clinic',
          'name': 'patient-$clinic',
          'patient_name': 'patient-$clinic',
          'date': '2025-12-01',
          'amount': 10,
          'clinic': clinic,
          'payment': 'كاش',
        });
      }
      f.repos.debts.upsertLocal({
        'id': 'd',
        'name': 'patient-A',
        'clinic': 'A',
        'type': 'regular',
        'date': '2025-12-01',
        'total': 20,
        'remaining': 20,
        'paidAmount': 0,
        'status': 'unpaid',
        'installments': <Map<String, Object?>>[],
      });
      final calls = <String>[];
      final api = MoneyCloseTransport(
        baseUrl: 'https://fixture.invalid',
        anonKey: 'x',
        accessToken: () async => 'x',
        httpClient: MockClient((request) async {
          final month = jsonDecode(request.body)['p_month'];
          calls.add(month);
          return http.Response(
            jsonEncode({
              'actor': 'test',
              'tenant': 'test',
              'allScope': true,
              'month': month,
              'version': 1,
              'clinics': {},
              for (final key in [
                'clinicCash',
                'clinicXfer',
                'prosCash',
                'prosXfer',
                'analCash',
                'analXfer',
                'expCash',
                'expXfer',
              ])
                key: 0,
            }),
            200,
          );
        }),
      );
      addTearDown(api.close);
      final c = ProviderContainer(
        overrides: [
          cloudConfigProvider.overrideWithValue(null),
          localDbProvider.overrideWithValue(f.db),
          reposProvider.overrideWithValue(f.repos),
          moneyCloseTransportProvider.overrideWithValue(api),
          unsentMoneyProvider.overrideWithValue(false),
          treasurySessionProvider.overrideWith(
            (ref, month) => TreasurySession('test'),
          ),
        ],
      );
      addTearDown(c.dispose);
      final changes = <String>[];
      for (final clinic in ['A', 'B']) {
        c.listen(
          clinicPageRowsProvider((clinic: clinic, offset: 0, limit: 20)),
          (_, _) => changes.add(clinic),
        );
        c.listen(
          clinicsPageRowsProvider((
            clinicsJoined: clinic,
            offset: 0,
            limit: 20,
          )),
          (_, _) => changes.add('desktop-$clinic'),
        );
      }
      for (final p in ['2025', '2026', '2027', '2026-01', '2026-02']) {
        c.listen(periodMoneyRevision(p), (_, _) => changes.add(p));
      }
      c.listen(
        apptFlaggedTablesProvider,
        (_, _) => changes.add('appointments'),
      );
      for (final m in ['2026-01', '2026-02']) {
        c.listen(treasuryMonthProvider(m), (_, _) {});
        await c.read(treasuryMonthProvider(m).future);
      }
      late WidgetRef view;
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: Consumer(
            builder: (_, r, _) {
              view = r;
              return const SizedBox();
            },
          ),
        ),
      );
      expect(calls, ['2026-01', '2026-02']);
      calls.clear();
      final paid = payDebtInstallment(
        f.repos,
        const {},
        f.repos.debts.getById('d')!,
        amount: 1.25,
        date: '2025-12-30',
        incomeDate: '2026-01-01',
        payment: 'كاش',
        requestId: 'one',
      );
      expect(paid.replayed, isFalse);
      publishPayment(view, (
        clinic: paid.clinic,
        date: '2025-12-30',
        incomeDate: '2026-01-01',
      ));
      await t.pump();
      await c.read(treasuryMonthProvider('2026-01').future);
      expect(
        changes,
        unorderedEquals(['A', 'desktop-A', '2025', '2026', '2026-01']),
      );
      expect(calls, ['2026-01']);
      changes.clear();
      c.read(financeRevProvider.notifier).state++;
      c.read(patientsRevProvider.notifier).state++;
      await t.pump();
      expect(
        changes,
        containsAll(['A', 'B', 'desktop-B', 'appointments', '2027', '2026-02']),
      );
      await t.pumpWidget(const SizedBox());
      await t.pump(Duration.zero); // flush the real HLC persistence callback
    },
  );

  testWidgets('a rejected amount keeps the draft visible for correction', (
    t,
  ) async {
    var saved = false;
    final ctl = TextEditingController(text: '١٫٠٠٥');
    addTearDown(ctl.dispose);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Column(
              children: [
                TextField(controller: ctl),
                TextButton(
                  onPressed: () {
                    saved = checkMoneyInput(context, [ctl.text]);
                  },
                  child: const Text('save'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('save'));
    await t.pumpAndSettle();
    expect(saved, isFalse);
    expect(find.text(moneyInputError), findsOneWidget);
    await t.tap(find.text('تصحيح'));
    await t.pumpAndSettle();
    expect(ctl.text, '١٫٠٠٥');
    await t.enterText(find.byType(TextField), '١٫٠١');
    await t.tap(find.text('save'));
    expect(saved, isTrue);
  });

  test('the time zone write stays bound to its original owner', () async {
    final api = MoneyCloseTransport(
      baseUrl: 'https://fixture.invalid',
      anonKey: 'x',
      accessToken: () async => 'x',
      httpClient: MockClient((r) async {
        expect(r.url.path, endsWith('/clinic_close_settings'));
        expect(jsonDecode(r.body), {
          'p_clinic_key': 'c:A',
          'p_zone': 'Asia/Tokyo',
          'p_expected_owner': 'owner',
        });
        return http.Response(
          '{"owner":"changed","options":[],"zones":{}}',
          200,
        );
      }),
    );
    addTearDown(api.close);
    await expectLater(
      api.clinicCloseSettings(
        clinicKey: 'c:A',
        zone: 'Asia/Tokyo',
        owner: 'owner',
      ),
      throwsA(isA<MoneyCloseException>()),
    );
  });
}
