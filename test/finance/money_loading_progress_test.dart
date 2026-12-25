import 'dart:async';
import 'dart:convert';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/db_sync.dart';
import 'package:dental_clinic_flutter/data/sync/range_fetch.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:dental_clinic_flutter/features/appointments/appointments_range.dart';
import 'package:dental_clinic_flutter/features/finance/money_coverage_banner.dart';
import 'package:dental_clinic_flutter/features/finance/money_coverage_registry.dart';
import 'package:dental_clinic_flutter/features/finance/money_snapshot_serving.dart';
import 'package:dental_clinic_flutter/features/finance/money_snapshot_sync.dart';
import 'package:dental_clinic_flutter/features/finance/money_snapshots.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'money_snapshot_support.dart';

class _SlowSnapshots
    implements
        SyncTransport,
        MoneySnapshotTransport,
        EntityRangeFetchTransport {
  final gate = Completer<void>();
  final ranges = <String>[];
  final snapshotRequests = <String>[];
  @override
  Future<List<ServerMonthFp>?> moneyMonthFingerprints(
    List<String> months,
  ) async => [
    for (final m in months)
      ServerMonthFp(month: m, fp: 'fp:$m', liveCount: 0, maxTxid: 0),
  ];
  @override
  Future<List<ServerSnapshotRow>?> getMoneySnapshots(
    List<String> months,
  ) async {
    snapshotRequests.addAll(months);
    await gate.future;
    return [];
  }

  @override
  Future<List<PullRow>> fetchEntityRange(
    String entity,
    String from,
    String to, {
    String? afterDate,
    String? afterId,
    int limit = 1000,
  }) async {
    ranges.add('$entity|$from');
    return [];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets(
    'recent month and input remain available while old snapshots wait',
    (t) async {
      final db = GenDb.open();
      final tr = _SlowSnapshots();
      final ctx = SyncContext(db: db.db, repos: db.repos, transport: tr);
      final svc = MoneySnapshotService(
        db.repos,
        now: () => DateTime(2026, 12, 6),
        rowsPresent: (_) => false,
        shadowSampleRate: 0,
      );
      setMetaValue(
        db.db,
        kServerCalcMetaKey,
        jsonEncode({
          'owner': '',
          'trusted': true,
          'calcVersion': kMoneySnapshotCalcVersion,
        }),
      );
      final c = ProviderContainer(
        overrides: [
          // Membership checks performed by the snapshot prefetcher must use
          // the same fixture database as its sync context and repositories.
          localDbProvider.overrideWithValue(db.db),
          reposProvider.overrideWithValue(db.repos),
          syncContextProvider.overrideWithValue(ctx),
          apptRangeFetcherProvider.overrideWithValue(tr),
          moneySnapshotServiceProvider.overrideWithValue(svc),
          appConfigProvider.overrideWithValue(const {}),
          ratesEnabledProvider.overrideWithValue(false),
        ],
      );
      var taps = 0;
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: MaterialApp(
            home: Scaffold(
              body: Column(
                children: [
                  const MoneyCoverageBanner(),
                  TextButton(
                    onPressed: () => taps++,
                    child: const Text('navigate'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      final reg = c.read(moneyCoverageRegistryProvider);
      const year = (first: '2026-01', last: '2026-12');
      reg.acquire(year);
      for (var i = 0; i < 25; i++) {
        await t.pump(const Duration(milliseconds: 20));
      }
      await t.tap(find.text('navigate'));
      expect(taps, 1);
      final recentLoaded = tr.ranges.any((r) => r.contains('2026-12'));
      final progressed = find.textContaining('7 من 12').evaluate().isNotEmpty;
      final waitingForMay = tr.snapshotRequests.contains('2026-05');
      // Leaving the view stops subsequent historical requests.
      reg.release(year);
      const previous = (first: '2025-01', last: '2025-12');
      reg.acquire(previous);
      for (var i = 0; i < 5; i++) {
        await t.pump(const Duration(milliseconds: 20));
      }
      final switchedProgress = find
          .textContaining('0 من 12')
          .evaluate()
          .isNotEmpty;
      reg.release(previous);
      await t.pump();
      tr.gate.complete();
      for (var i = 0; i < 5; i++) {
        await t.pump(const Duration(milliseconds: 50));
      }
      await t.pumpWidget(const SizedBox.shrink());
      c.dispose();
      db.dispose();
      expect(
        recentLoaded,
        isTrue,
        reason: 'Current month must not wait for every old snapshot',
      );
      expect(
        waitingForMay,
        isTrue,
        reason: 'The old snapshot request must genuinely be waiting',
      );
      expect(
        progressed,
        isTrue,
        reason:
            'Show completed recent months before historical download finishes',
      );
      expect(
        switchedProgress,
        isTrue,
        reason: 'Changing years must discard progress from the cancelled year',
      );
      expect(
        tr.ranges.any((r) => r.contains('2026-05')),
        isFalse,
        reason: 'Do not fetch history after leaving the report',
      );
      expect(t.takeException(), isNull);
    },
  );
}
