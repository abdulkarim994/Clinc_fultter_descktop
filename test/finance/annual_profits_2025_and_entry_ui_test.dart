/// Regression coverage for:
///   1) Restoring 2025 annual profits visibility after fast window bootstrap
///      (year discovery via debts/snapshots/remote probe, <=2-month snapshot
///      download chunks, and MoneyCoverageBanner skipping raw fetches for
///      months already satisfied by valid snapshots).
///   2) Redesigned New Entry (`+`) button & panel/bottom-sheet across Phone and
///      Desktop viewports without layout/overflow errors.
library;

import 'dart:convert' show jsonEncode;
import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/db/schema_sql.dart'
    show kMoneySnapshotCalcVersion;
import 'package:dental_clinic_flutter/data/sync/context.dart' show SyncContext;
import 'package:dental_clinic_flutter/data/sync/db_sync.dart'
    show getMetaValue, setMetaValue;
import 'package:dental_clinic_flutter/data/sync/engine.dart'
    show SyncEngine, PatientHistoryOutcome;
import 'package:dental_clinic_flutter/data/sync/pull.dart' show cursorKey;
import 'package:dental_clinic_flutter/data/sync/range_fetch.dart'
    show EntityRangeFetchTransport;
import 'package:dental_clinic_flutter/data/sync/space_maintenance.dart'
    show evictedIndexKey;
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:dental_clinic_flutter/data/sync/window_bootstrap.dart'
    show windowFloorKey;
import 'package:dental_clinic_flutter/features/appointments/appointments_range.dart'
    show apptRangeFetcherProvider;
import 'package:dental_clinic_flutter/features/desktop/desktop_gate.dart'
    show debugForceDesktopUi;
import 'package:dental_clinic_flutter/features/desktop/screens/finance_desktop.dart'
    show DesktopFinanceScreen;
import 'package:dental_clinic_flutter/features/desktop/widgets/add_record_dock.dart'
    show AddRecordSidePanel;
import 'package:dental_clinic_flutter/features/finance/money_snapshot_serving.dart'
    show moneySnapshotServiceProvider;
import 'package:dental_clinic_flutter/features/finance/money_snapshots.dart'
    show MoneySnapshotService;
import 'package:dental_clinic_flutter/features/finance/money_snapshot_sync.dart'
    show
        discoverRemoteMoneyYears,
        downloadMoneySnapshots,
        kRemoteMoneyYearsKey,
        kServerCalcMetaKey,
        kSnapshotDownloadChunk,
        readRemoteMoneyYears;
import 'package:dental_clinic_flutter/features/finance/money_tables.dart'
    show profitYearsProvider;
import 'package:dental_clinic_flutter/features/finance/profits_logic.dart'
    show profitYears;
import 'package:dental_clinic_flutter/features/records/add_record_screen.dart'
    show AddRecordScreen;
import 'package:dental_clinic_flutter/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import '../staff_test_session.dart' show staffAdminSession;
import 'money_snapshot_support.dart' show GenDb;

class _FakeMoneyAndRangeTransport
    implements SyncTransport, MoneySnapshotTransport, EntityRangeFetchTransport {
  final List<List<String>> snapshotBatches = [];
  final List<List<String>> fpBatches = [];
  final List<String> rangeCalls = [];
  final Map<String, List<ServerSnapshotRow>> snapshotsByMonth = {};
  final Map<String, ServerMonthFp> fpByMonth = {};

  @override
  Future<List<ServerMonthFp>?> moneyMonthFingerprints(List<String> months) async {
    fpBatches.add(List.of(months));
    return [
      for (final m in months)
        fpByMonth[m] ??
            ServerMonthFp(month: m, fp: 'fp:$m', liveCount: 0, maxTxid: 0),
    ];
  }

  @override
  Future<List<ServerSnapshotRow>?> getMoneySnapshots(List<String> months) async {
    snapshotBatches.add(List.of(months));
    return [
      for (final m in months) ...?snapshotsByMonth[m],
    ];
  }

  @override
  Future<bool?> upsertMoneySnapshots({
    required String expectedFp,
    required String month,
    required List<ServerSnapshotRow> rows,
  }) async => true;

  @override
  Future<List<PullRow>> fetchEntityRange(
    String entity,
    String from,
    String to, {
    String? afterDate,
    String? afterId,
    int limit = 1000,
  }) async {
    rangeCalls.add('$entity|$from|$to');
    return const [];
  }

  @override
  Future<List<ApplyAck>> applyChanges(List<WireOp> ops) async => const [];

  @override
  Future<PullPage> pullChanges({
    required int lower,
    int? pageTxid,
    required int pageSeq,
    int? upto,
    required int limit,
  }) async =>
      const PullPage(rows: [], safe: 0);
}

class _NoopEngine implements SyncEngine {
  @override
  Future<PatientHistoryOutcome> fetchPatientHistoryOutcome({
    String? key,
    String? name,
  }) async =>
      const PatientHistoryOutcome(merged: 0, ok: true, capped: false);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

List<ServerSnapshotRow> _snapshotFor(
  String month, {
  int grandCents = 100000,
  int docCents = 50000,
  int clinCents = 50000,
}) {
  return [
    ServerSnapshotRow(
      clinicKey: '*',
      month: month,
      calcVersion: kMoneySnapshotCalcVersion,
      usesFallback: false,
      doctorPct: 0.0,
      fields: {
        'report/recCount': 1,
        'report/recCash': grandCents,
        'report/recXfer': 0,
        'report/recTotal': grandCents,
        'report/recDoctor': docCents,
        'report/recClinic': clinCents,
        'report/prosCount': 0,
        'report/prosRevenue': 0,
        'report/prosLabCost': 0,
        'report/prosProfit': 0,
        'report/prosDoctor': 0,
        'report/prosClinic': 0,
        'report/doctorTotal': docCents,
        'report/clinicTotal': clinCents,
        'report/grandTotal': grandCents,
        'treasury/cash': grandCents,
        'treasury/xfer': 0,
        'treasury/prosDoc': 0,
        'treasury/prosPaid': 0,
        'treasury/grand': grandCents,
        'analyses/total': 0,
        'analyses/cash': 0,
        'analyses/transfer': 0,
        'archive/cash': grandCents,
        'archive/xfer': 0,
        'archive/prosDoc': 0,
        'archive/prosTotal': 0,
        'archive/total': grandCents,
        'archive/inMem': 1,
        'yt/cash': grandCents,
        'yt/xfer': 0,
        'yt/prosDoc': 0,
        'yt/prosCash': 0,
        'yt/prosXfer': 0,
        'yr/analyses': 0,
        'exp/total': 0,
      },
    ),
    ServerSnapshotRow(
      clinicKey: 'c:ع1',
      month: month,
      calcVersion: kMoneySnapshotCalcVersion,
      usesFallback: false,
      doctorPct: 0.0,
      fields: {
        'revenue': grandCents,
        'doctor': docCents,
        'clinicShare': clinCents,
        'lab': 0,
        'ord': 0,
      },
    ),
  ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Annual profits 2025 restoration', () {
    late Directory tmp;

    setUp(() => tmp = Directory.systemTemp.createTempSync('ap2025_'));
    tearDown(() {
      debugForceDesktopUi = null;
      tmp.deleteSync(recursive: true);
    });

    List<Override> ov(_FakeMoneyAndRangeTransport tr) => [
          staffAdminSession(),
          dbDirProvider.overrideWithValue(tmp.path),
          transportProvider.overrideWithValue(tr),
          apptRangeFetcherProvider.overrideWithValue(tr),
          syncEngineProvider.overrideWithValue(_NoopEngine()),
        ];

    test(
      'profitYears & profitYearsProvider include prior year from unlinked open debts and local/remote snapshot metadata',
      () async {
        final nowYear = DateTime.now().year;
        final prevYear = '${nowYear - 1}';
        final tr = _FakeMoneyAndRangeTransport();

        // 1) Pure helper preserves backward compatibility and includes debts/expenses/extraYears.
        final pure = profitYears(
          [
            {'date': '$nowYear-11-01'},
          ],
          const [],
          debts: [
            {'id': 'd1', 'date': '$prevYear-06-15'},
          ],
          extraYears: ['2024'],
        );
        expect(pure, containsAll(['$nowYear', prevYear, '2024']));

        // 2) Scoped DB provider: no records/prosthetics in prevYear, only open unlinked debt.
        final c = ProviderContainer(overrides: ov(tr));
        addTearDown(c.dispose);
        final auth = c.read(authServiceProvider);
        await auth.register('doc@clinic.ly', 'secret12');
        await auth.login('doc@clinic.ly', 'secret12', remember: true);
        final repos = c.read(reposProvider);
        repos.records.upsertLocal({
          'id': 'r-cur',
          'date': '$nowYear-11-18',
          'clinic': 'ع1',
          'name': 'مريض',
          'amount': 100,
          'payment': 'كاش',
          'service': 'حشو',
        });
        repos.debts.upsertLocal({
          'id': 'd-prev',
          'name': 'دين قديم',
          'date': '$prevYear-06-10',
          'clinic': 'ع1',
          'type': 'regular',
          'total': 500,
          'totalAmount': 500,
          'remaining': 500,
          'status': 'unpaid',
          'installments': <Object?>[],
        });

        final yearsFromDebt = c.read(profitYearsProvider);
        expect(yearsFromDebt, containsAll(['$nowYear', prevYear]));

        // 3) Even without local debts/records, discoverRemoteMoneyYears probes & caches prior year.
        final c2Dir = Directory.systemTemp.createTempSync('ap2025_probe_');
        addTearDown(() => c2Dir.deleteSync(recursive: true));
        final tr2 = _FakeMoneyAndRangeTransport()
          ..fpByMonth['${nowYear - 2}-12'] = ServerMonthFp(
            month: '${nowYear - 2}-12',
            fp: 'fp-old',
            liveCount: 42,
            maxTxid: 99,
          );
        final c2 = ProviderContainer(
          overrides: [
            staffAdminSession(),
            dbDirProvider.overrideWithValue(c2Dir.path),
            transportProvider.overrideWithValue(tr2),
            apptRangeFetcherProvider.overrideWithValue(tr2),
          ],
        );
        addTearDown(c2.dispose);
        final auth2 = c2.read(authServiceProvider);
        await auth2.register('doc@clinic.ly', 'secret12');
        await auth2.login('doc@clinic.ly', 'secret12', remember: true);
        final db2 = c2.read(reposProvider).db;
        setMetaValue(db2, windowFloorKey, '$nowYear-11');

        final found = await discoverRemoteMoneyYears(c2.read(syncContextProvider));
        expect(found, isTrue);
        for (final b in tr2.fpBatches) {
          expect(b.length, lessThanOrEqualTo(kSnapshotDownloadChunk));
        }
        expect(readRemoteMoneyYears(db2), contains('${nowYear - 2}'));
        expect(getMetaValue(db2, kRemoteMoneyYearsKey), isNotNull);
        expect(c2.read(profitYearsProvider), contains('${nowYear - 2}'));
      },
    );

    test(
      'downloadMoneySnapshots chunks get_money_snapshots in batches <= kSnapshotDownloadChunk (2)',
      () async {
        final fx = GenDb.open();
        addTearDown(fx.dispose);
        const prevYear = '2025';
        final tr = _FakeMoneyAndRangeTransport();
        final months = [
          for (var m = 1; m <= 12; m++)
            '$prevYear-${m.toString().padLeft(2, '0')}',
        ];
        for (final m in months) {
          tr.snapshotsByMonth[m] = _snapshotFor(m);
        }
        final ctx = SyncContext(
          db: fx.db,
          repos: fx.repos,
          transport: tr,
          isOnline: () => true,
        );
        final svc = MoneySnapshotService(
          fx.repos,
          now: () => DateTime(2026, 11, 18),
          rowsPresent: (_) => false,
        );
        // Transport/UI fixture only: explicitly supply a current owner-bound
        // verdict. Real parity and trust rejection are tested separately.
        setMetaValue(fx.db, kServerCalcMetaKey, jsonEncode({
          'calcVersion': kMoneySnapshotCalcVersion, 'trusted': true,
          'owner': fx.db.getOwnerUid() ?? '',
        }));
        final got = await downloadMoneySnapshots(ctx, svc, months, 50);
        expect(got.length, 12);
        expect(kSnapshotDownloadChunk, 2);
        expect(tr.snapshotBatches, hasLength(6));
        for (final batch in tr.snapshotBatches) {
          expect(batch.length, lessThanOrEqualTo(2));
        }
      },
    );

    testWidgets(
      'MoneyCoverageBanner skips fetch_entity_range for snapshot-backed months and shows complete prior-year totals',
      (t) async {
        final now = DateTime.now();
        final nowYm = '${now.year}-${now.month.toString().padLeft(2, '0')}';
        final prevYear = '${now.month > 6 ? now.year - 1 : now.year - 2}';
        final tr = _FakeMoneyAndRangeTransport();
        for (var m = 6; m <= 12; m++) {
          final ym = '$prevYear-${m.toString().padLeft(2, '0')}';
          tr.snapshotsByMonth[ym] = _snapshotFor(ym, grandCents: 100000);
        }

        final c = ProviderContainer(overrides: ov(tr));
        addTearDown(c.dispose);
        await t.runAsync(() async {
          final auth = c.read(authServiceProvider);
          await auth.register('doc@clinic.ly', 'secret12');
          await auth.login('doc@clinic.ly', 'secret12', remember: true);
          // Initialize the real restored session and account ownership before
          // seeding its rows, cursor, evictions and owner-bound parity verdict.
          // A late AuthController restore can otherwise heal ownership and
          // erase the deliberately seeded bootstrap metadata.
          final signedIn = c.read(authProvider);
          expect(signedIn, isA<SignedIn>());
          expect(c.read(localDbProvider).getOwnerUid(), (signedIn as SignedIn).user.uid);
          final repos = c.read(reposProvider);
          repos.settings.set('app.config', {
            'centerName': 'مركز الاختبار',
            'clinics': ['ع1'],
            'services': ['حشو'],
            'payments': ['كاش', 'تحويل'],
            'doctorPct': 50,
          });
          // Fast bootstrap state: current month live, prior year evicted, 1 unlinked open debt in prevYear.
          repos.records.upsertLocal({
            'id': 'r-cur',
            'date': '$nowYm-01',
            'clinic': 'ع1',
            'name': 'مريض اليوم',
            'amount': 50,
            'payment': 'كاش',
            'service': 'حشو',
          });
          repos.debts.upsertLocal({
            'id': 'd-prev',
            'name': 'دين سابق',
            'date': '$prevYear-06-15',
            'clinic': 'ع1',
            'type': 'regular',
            'total': 500,
            'totalAmount': 500,
            'remaining': 500,
            'status': 'unpaid',
            'installments': <Object?>[],
          });
          setMetaValue(repos.db, cursorKey, '10');
          setMetaValue(repos.db, windowFloorKey, nowYm);
          // This UI test assumes an already verified owner-bound v3 verdict.
          setMetaValue(repos.db, kServerCalcMetaKey, jsonEncode({
            'calcVersion': kMoneySnapshotCalcVersion, 'trusted': true,
            'owner': repos.db.getOwnerUid() ?? '',
          }));
          setMetaValue(
            repos.db,
            evictedIndexKey,
            jsonEncode([
              for (final ent in const ['records', 'prosthetics', 'debts', 'expenses'])
                for (var m = 1; m <= 12; m++)
                  '$ent|$prevYear-${m.toString().padLeft(2, '0')}',
            ]),
          );
        });

        t.view.physicalSize = const Size(1440, 1000);
        t.view.devicePixelRatio = 1.0;
        addTearDown(t.view.reset);

        await t.pumpWidget(
          UncontrolledProviderScope(
            container: c,
            child: const MaterialApp(
              home: Directionality(
                textDirection: TextDirection.rtl,
                child: Scaffold(body: DesktopFinanceScreen()),
              ),
            ),
          ),
        );
        await t.pumpAndSettle();

        // Switch to Yearly view, then select prevYear.
        await t.tap(find.byKey(const Key('desk-prof-yearly')));
        await t.pumpAndSettle();
        await t.tap(find.byKey(const Key('desk-prof-year')));
        await t.pumpAndSettle();
        await t.tap(find.text(prevYear).last);
        await t.pumpAndSettle();
        await t.pump(const Duration(milliseconds: 200));
        await t.pumpAndSettle();

        // Snapshot months (06..12) were NEVER fetched as raw entity rows!
        for (var m = 6; m <= 12; m++) {
          final ym = '$prevYear-${m.toString().padLeft(2, '0')}';
          expect(
            tr.rangeCalls.where((call) => call.contains(ym)),
            isEmpty,
            reason: 'Month $ym already has valid snapshot; must not download raw rows. Snapshot batches: ${tr.snapshotBatches}; fingerprint batches: ${tr.fpBatches}',
          );
        }
        // Only empty months 01..05 were checked via fetchEntityRange.
        expect(
          tr.rangeCalls.any((call) => call.contains('$prevYear-01')),
          isTrue,
        );
        // Server snapshots were cached and displayed: 7 months * 1,000 = 7,000.
        expect(
          c.read(moneySnapshotServiceProvider).readValid('$prevYear-06', 50),
          isNotNull,
        );
        expect(find.byKey(const Key('desk-prof-year-incomplete')), findsNothing);
        expect(find.byKey(const Key('money-coverage-fetching')), findsNothing);
        expect(find.byKey(const Key('money-coverage-failed')), findsNothing);
        expect(find.byKey(const Key('prof-year-grand')), findsOneWidget);
        expect(find.textContaining('7,000'), findsWidgets);
        expect(t.takeException(), isNull);
      },
    );
  });

  group('New Entry (+) UI Redesign (Phone & Desktop)', () {
    late Directory tmp;

    setUp(() => tmp = Directory.systemTemp.createTempSync('entry_ui_'));
    tearDown(() {
      debugForceDesktopUi = null;
      tmp.deleteSync(recursive: true);
    });

    Future<ProviderContainer> bootApp(
      WidgetTester t, {
      required bool desktop,
      required Size size,
    }) async {
      debugForceDesktopUi = desktop;
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1.0;
      addTearDown(t.view.reset);
      final ov = <Override>[
        staffAdminSession(),
        dbDirProvider.overrideWithValue(tmp.path),
      ];
      final c0 = ProviderContainer(overrides: ov);
      final auth = c0.read(authServiceProvider);
      await auth.register('doc@clinic.ly', 'secret12');
      await auth.login('doc@clinic.ly', 'secret12', remember: true);
      c0.read(reposProvider).settings.set('app.config', {
        'centerName': 'مركز الاختبار',
        'clinics': ['ع1', 'ع2'],
        'services': ['حشو', 'قلع', 'تركيبات'],
        'payments': ['كاش', 'تحويل'],
      });
      c0.dispose();
      final probe = ProviderContainer(overrides: ov);
      addTearDown(probe.dispose);
      await t.pumpWidget(ProviderScope(overrides: ov, child: const DentalApp()));
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      return probe;
    }

    testWidgets('Phone FAB + opens redesigned sheet cleanly and saves visit',
        (t) async {
      final probe = await bootApp(t, desktop: false, size: const Size(420, 900));
      final before = probe.read(reposProvider).records.count();

      await t.tap(find.byKey(const Key('fab-add')));
      await t.pumpAndSettle();
      expect(find.byType(AddRecordScreen), findsOneWidget);
      expect(t.takeException(), isNull);

      await t.enterText(find.byKey(const Key('rec-name')), 'مريض التصميم الجديد');
      await t.enterText(find.byKey(const Key('rec-amount')), '200');
      await t.pumpAndSettle();

      await t.ensureVisible(find.byKey(const Key('rec-save')));
      await t.tap(find.byKey(const Key('rec-save')));
      await t.pumpAndSettle();

      expect(probe.read(reposProvider).records.count(), before + 1);
      expect(find.byType(AddRecordScreen), findsNothing);
      expect(t.takeException(), isNull);
    });

    testWidgets(
      'Desktop sidebar CTA + opens redesigned panel on 1366x768 and 1600x1000 with zero overflow',
      (t) async {
        final probe =
            await bootApp(t, desktop: true, size: const Size(1366, 768));
        final before = probe.read(reposProvider).records.count();

        await t.tap(find.byKey(const Key('desk-new-visit')));
        await t.pumpAndSettle();
        expect(find.byType(AddRecordSidePanel), findsOneWidget);
        expect(t.takeException(), isNull);

        // Toggle debt & expand prosthetics on 1366x768 to verify zero overflow.
        await t.tap(find.byKey(const Key('rec-debt-toggle')));
        await t.pumpAndSettle();
        expect(find.byKey(const Key('rec-firstpay')), findsOneWidget);
        expect(t.takeException(), isNull);

        await t.tap(find.byKey(const Key('rec-debt-toggle')));
        await t.pumpAndSettle();

        // Enter patient + amount & save.
        await t.enterText(find.byKey(const Key('rec-name')), 'مريض المكتب');
        await t.enterText(find.byKey(const Key('rec-amount')), '350');
        await t.pumpAndSettle();
        await t.tap(find.byKey(const Key('rec-save')));
        await t.pumpAndSettle();

        expect(probe.read(reposProvider).records.count(), before + 1);
        expect(find.byType(AddRecordSidePanel), findsNothing);
        expect(t.takeException(), isNull);

        // Also verify 1600x1000 viewport opens and renders panel with zero overflow.
        t.view.physicalSize = const Size(1600, 1000);
        await t.pumpAndSettle();
        await t.tap(find.byKey(const Key('desk-new-visit')));
        await t.pumpAndSettle();
        expect(find.byType(AddRecordSidePanel), findsOneWidget);
        expect(t.takeException(), isNull);
      },
    );
  });
}
