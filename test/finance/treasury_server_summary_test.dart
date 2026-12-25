import 'dart:async';
import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/cloud/treasury_summary_transport.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:dental_clinic_flutter/features/finance/treasury_logic.dart';
import 'package:dental_clinic_flutter/features/appointments/appointments_range.dart'
    show apptRangeFetcherProvider;
import 'package:dental_clinic_flutter/features/finance/money_coverage_registry.dart';
import 'package:dental_clinic_flutter/features/finance/money_tables.dart';
import 'package:dental_clinic_flutter/features/finance/treasury_section.dart';
import 'package:dental_clinic_flutter/features/desktop/screens/treasury_desktop.dart';
import 'package:dental_clinic_flutter/features/desktop/desktop_prefs.dart';
import 'package:flutter/material.dart';
import 'package:dental_clinic_flutter/features/finance/treasury_month_summary.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'money_snapshot_support.dart';
import '../staff_test_session.dart' show staffAdminSession;

const owner = 'owner-a';
const month = '2027-01';
const jan = '2027-01-01';
const dec = '2026-12-30';

Map<String, Object?> serverPayload() => {
  'month': month,
  'version': 1,
  'actor': owner,
  'tenant': owner,
  'allScope': true,
  'clinicCash': 11025,
  'clinicXfer': 3550,
  'prosCash': 10015,
  'prosXfer': 20025,
  'analCash': 2729,
  'analXfer': 1271,
  'expCash': 725,
  'expXfer': 514,
  'clinics': {'A': 43615, 'B': 1000},
};

class _Transport implements TreasurySummaryFetchTransport, SyncTransport {
  int calls = 0;
  final result = Completer<Object?>();
  @override
  Future<Object?> fetchTreasuryMonthSummary(String m) {
    calls++;
    expect(m, month);
    return result.future;
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  test('SQL witness cent-for-cent parity with Dart gross treasury rules', () {
    final records = <JMap>[
      {
        'id': 'visit',
        'date': jan,
        'clinic': 'A',
        'payment': ' نقد ',
        'amount': 100.25,
      },
      {
        'id': 'visit-xfer',
        'date': jan,
        'clinic': 'A',
        'payment': 'تحويل',
        'amount': 20.50,
      },
      {
        'id': 'review',
        'date': jan,
        'clinic': 'A',
        'service': ' مراجعة ',
        'payment': 'كاش',
        'amount': 999,
      },
      {
        'id': 'new-debt',
        'date': jan,
        'clinic': 'A',
        'isDebt': true,
        'payment': 'دين',
        'amount': 1000,
      },
      {
        'id': 'old-pd',
        'date': jan,
        'clinic': 'A',
        'isDebtPayment': true,
        'debtId': 'old-pros',
        'payment': 'كاش',
        'amount': 25,
        '_docAmount': 25,
        '_fullAmount': 100.15,
      },
      {
        'id': 'old-reg',
        'date': jan,
        'clinic': 'A',
        'isDebtPayment': true,
        'debtId': 'old-normal',
        'payment': 'تحويل',
        'amount': 15,
      },
      {
        'id': 'anal-old',
        'date': dec,
        'incomeDate': jan,
        'clinic': 'A',
        'isAnalysis': true,
        'payment': 'كاش',
        'amount': 17.29,
      },
      {
        'id': 'anal-same',
        'date': jan,
        'incomeDate': jan,
        'clinic': 'A',
        'isAnalysis': 'true',
        'payment': 'تحويل',
        'amount': 12.71,
      },
      {
        'id': 'anal-no-income',
        'date': jan,
        'clinic': 'A',
        'isAnalysis': 1,
        'payment': 'نقدي',
        'amount': 10,
      },
      {
        'id': 'anal-later',
        'date': jan,
        'incomeDate': '2027-02-01',
        'clinic': 'A',
        'isAnalysis': true,
        'payment': 'كاش',
        'amount': 500,
      },
      {
        'id': 'other-clinic',
        'date': jan,
        'clinic': 'B',
        'payment': 'كاش',
        'amount': 10,
      },
    ];
    final prosthetics = <JMap>[
      {
        'id': 'new-paid',
        'date': jan,
        'clinic': 'A',
        'payment': 'تحويل',
        'total': 200.25,
        'doctorShare': 40,
      },
      {
        'id': 'new-unpaid',
        'date': jan,
        'clinic': 'A',
        'payment': 'دين',
        'total': 500,
        'isDebt': true,
      },
    ];
    final debts = <JMap>[
      {'id': 'old-pros', 'date': dec, 'clinic': 'A', 'type': 'prosthetic'},
      {'id': 'old-normal', 'date': dec, 'clinic': 'A', 'type': 'normal'},
    ];
    final local = TreasuryMonthTotals.local(
      slice: TreasurySlice(
        month,
        records: records,
        prosthetics: prosthetics,
        debts: debts,
      ),
      records: records,
      expenseCash: 7.25,
      expenseXfer: 5.14,
    );
    final remote = TreasuryMonthTotals.parse(
      serverPayload(),
      month: month,
      owner: owner,
    )!;
    expect(remote.cents, local.cents);
    expect(remote.clinicCents, local.clinicCents);
    expect(remote.clinicTotal('A'), 436.15);
    expect(remote.expenseTotal, 12.39);
  });

  test(
    'missing cents, fractional values, mismatched scope and owner fail closed',
    () {
      TreasuryMonthTotals? parse(Map<String, Object?> data) =>
          TreasuryMonthTotals.parse(data, month: month, owner: owner);
      for (final broken in [
        {...serverPayload()}..remove('prosCash'),
        {...serverPayload(), 'clinicCash': 1.5},
        {...serverPayload(), 'month': '2027-02'},
        {...serverPayload(), 'actor': 'another-owner'},
        {...serverPayload(), 'tenant': 'another-tenant'},
        {...serverPayload(), 'allScope': false},
        {...serverPayload(), 'version': 2},
        {
          ...serverPayload(),
          'clinics': {'A': '100'},
        },
      ]) {
        expect(parse(broken), isNull);
      }
    },
  );

  test(
    'dirty financial rows, queued tombstones and missing migration proof block server',
    () {
      final g = GenDb.open();
      addTearDown(g.dispose);
      expect(treasuryPendingWrites(g.db), isFalse);
      g.db.execute(
        "INSERT INTO sync_queue(action,table_name,record_id,status) VALUES('delete','debts','old-debt','pending')",
      );
      expect(treasuryPendingWrites(g.db), isTrue);
      g.db.execute("UPDATE sync_queue SET status='done'");
      expect(treasuryPendingWrites(g.db), isFalse);
      // A server-origin upsert is deliberately clean. Exercise the actual
      // local writing path, which stamps _dirty and preserves the outbox.
      g.repos.records.upsertLocal({
        'id': 'dirty',
        'date': dec,
        'clinic': 'A',
        'amount': 10,
      });
      expect(
        g.db.queryFirst("SELECT _dirty FROM records WHERE id='dirty'")?['_dirty'],
        1,
      );
      expect(treasuryPendingWrites(g.db), isTrue);
      // Simulate acknowledgement of the locally written record.
      g.db.execute("UPDATE records SET _dirty=0");
      g.db.execute("UPDATE sync_queue SET status='done'");
      expect(treasuryPendingWrites(g.db), isFalse);
      g.db.execute(
        "DELETE FROM metadata WHERE key='phase1b_rest_dirty_backfilled'",
      );
      expect(treasuryPendingWrites(g.db), isTrue);
    },
  );

  test(
    'one in-flight summary per watched month; reject pending edit during await',
    () async {
      final g = GenDb.open();
      g.db.setOwnerUid(owner);
      final tr = _Transport();
      final ctx = SyncContext(db: g.db, repos: g.repos, transport: tr);
      final c = ProviderContainer(
        overrides: [
          syncContextProvider.overrideWithValue(ctx),
          treasuryServerRequestProvider(
            month,
          ).overrideWithValue((transport: tr, owner: owner, db: g.db)),
        ],
      );
      addTearDown(() {
        c.dispose();
        g.dispose();
      });
      final p = treasuryServerMonthProvider(month);
      final sub = c.listen(p, (_, _) {});
      addTearDown(sub.close);
      final first = c.read(p.future);
      final second = c.read(p.future);
      expect(tr.calls, 1);
      g.db.execute(
        "INSERT INTO sync_queue(action,table_name,record_id,status) VALUES('delete','debts','old-debt','pending')",
      );
      tr.result.complete(serverPayload());
      expect(await first, isNull);
      expect(await second, isNull);
      expect(tr.calls, 1);
    },
  );
  for (final desktop in [false, true]) {
    testWidgets(
      '${desktop ? 'desktop' : 'phone'} server master does not load raw rows until detail',
      (tester) async {
        tester.view.physicalSize = desktop
            ? const Size(1600, 1000)
            : const Size(440, 850);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);
        final g = GenDb.open();
        g.db.setOwnerUid(owner);
        final tr = _Transport();
        final ctx = SyncContext(db: g.db, repos: g.repos, transport: tr);
        var rawReads = 0;
        final c = ProviderContainer(
          overrides: [
            staffAdminSession(),
            localDbProvider.overrideWithValue(g.db),
            reposProvider.overrideWithValue(g.repos),
            appConfigProvider.overrideWithValue(const {
              'clinics': ['A'],
            }),
            clinicsProvider.overrideWithValue(const ['A']),
            currencyProvider.overrideWithValue('د.ل'),
            selectedMonthProvider.overrideWith((ref) => month),
            desktopPrefsProvider.overrideWithValue(const {}),
            apptRangeFetcherProvider.overrideWithValue(null),
            syncContextProvider.overrideWithValue(ctx),
            treasuryServerRequestProvider(
              month,
            ).overrideWithValue((transport: tr, owner: owner, db: g.db)),
            monthMoneyTablesProvider(month).overrideWith((ref) {
              rawReads++;
              return (
                records: <JMap>[],
                prosthetics: <JMap>[],
                debts: <JMap>[],
              );
            }),
          ],
        );
        addTearDown(() {
          c.dispose();
          g.dispose();
        });
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: c,
            child: MaterialApp(
              home: Scaffold(
                body: desktop
                    ? const DesktopTreasuryScreen()
                    : const TreasurySection(),
              ),
            ),
          ),
        );
        expect(find.byType(TreasurySummarySkeleton), findsOneWidget);
        expect(rawReads, 0);
        tr.result.complete(serverPayload());
        await tester.pump();
        await tester.pump();
        expect(find.byKey(const Key('tr2-row-A')), findsOneWidget);
        expect(rawReads, 0);
        expect(
          c.read(moneyCoverageRegistryProvider).requiresRawMonth(month),
          isFalse,
        );
        expect(tr.calls, 1);
        await tester.tap(find.byKey(const Key('tr2-row-A')));
        await tester.pumpAndSettle();
        expect(rawReads, 1);
        expect(
          c.read(moneyCoverageRegistryProvider).requiresRawMonth(month),
          isTrue,
        );
        await tester.pumpWidget(const SizedBox.shrink());
        expect(tester.takeException(), isNull);
      },
    );
  }
}
