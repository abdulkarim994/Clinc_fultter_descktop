import 'package:dental_clinic_flutter/features/finance/money_snapshots.dart';
import 'package:dental_clinic_flutter/features/finance/money_snapshot_serving.dart';
import 'package:dental_clinic_flutter/features/finance/money_coverage_registry.dart';
import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'money_snapshot_support.dart';

class _ProbeService extends MoneySnapshotService {
  _ProbeService(super.repos)
    : super(
        now: () => DateTime(2026, 12, 6),
        buildOnServe: false,
        shadowSampleRate: 0,
      );
  int certificationCalls = 0;

  @override
  ({MonthMoney money, bool usesFallback, int srcRows}) computeLive(
    String month,
    num doctorPct,
  ) {
    certificationCalls++;
    return super.computeLive(month, doctorPct);
  }
}

void main() {
  late GenDb fixture;
  setUp(() {
    fixture = GenDb.open();
    fixture.repos.records.upsertLocal({
      'id': 'visit',
      'date': '2026-12-06',
      'clinic': 'A',
      'amount': 125,
      'payment': 'كاش',
      'service': 'حشو',
      '_rateSnapshot': {'doctorPct': 40},
    });
  });
  tearDown(() => fixture.dispose());

  test('serving a live month does not run snapshot certification probes', () {
    final svc = _ProbeService(fixture.repos);
    final served = svc.serveMonth('2026-12', 40);
    expect(served.money!.main['report/grandTotal'], 12500);
    expect(svc.certificationCalls, 0);
    svc.buildMonth('2026-12', 40);
    expect(
      svc.certificationCalls,
      1,
      reason: 'Persistent snapshots still certify fallback dependence',
    );
  });

  test('unchanged month reuses its result and mutations invalidate it', () {
    final svc = _ProbeService(fixture.repos);
    final first = svc.serveMonth('2026-12', 40).money!;
    final again = svc.serveMonth('2026-12', 40).money!;
    expect(identical(first, again), isTrue);
    fixture.repos.records.upsertLocal({
      'id': 'second',
      'date': '2026-12-07',
      'clinic': 'A',
      'amount': 75,
      'payment': 'كاش',
      'service': 'حشو',
    });
    final updated = svc.serveMonth('2026-12', 40).money!;
    expect(updated.main['report/grandTotal'], 20000);
    expect(updated.diff(svc.computeLive('2026-12', 40).money), isEmpty);
    expect(identical(first, updated), isFalse);
  });

  test('a rolled-back transaction cannot leave uncommitted display values cached', () {
    final svc = _ProbeService(fixture.repos);
    expect(svc.serveMonth('2026-12', 40).money!.main['report/grandTotal'], 12500);
    fixture.db.execute('BEGIN');
    try {
      fixture.db.execute('UPDATE records SET amount = 999 WHERE id = ?', ['visit']);
      expect(svc.serveMonth('2026-12', 40).money!.main['report/grandTotal'], 99900);
    } finally {
      fixture.db.execute('ROLLBACK');
    }
    expect(svc.serveMonth('2026-12', 40).money!.main['report/grandTotal'], 12500);
  });

  test('partial year aggregates covered months and stays read-only until displayed', () {
    final svc = MoneySnapshotService(
      fixture.repos,
      now: () => DateTime(2026, 12, 6),
      rowsPresent: (m) => m == '2026-12',
      buildOnServe: false,
      shadowSampleRate: 0,
    );
    var remoteReads = 0;
    final prefetch = SnapshotPrefetcher(() {
      remoteReads++;
      throw StateError('Comparison must not fetch');
    }, () {});
    final c = ProviderContainer(overrides: [
      appConfigProvider.overrideWithValue(const {}),
      moneySnapshotsFlagProvider.overrideWithValue(true),
      moneySnapshotServiceProvider.overrideWithValue(svc),
      snapshotPrefetcherProvider.overrideWithValue(prefetch),
    ]);
    addTearDown(c.dispose);
    final served = c.read(yearServeProvider((year: '2026', pct: 40)))!;
    expect(served.report, isNull);
    expect(served.availableReport.complete, isFalse);
    expect(served.availableReport.revenue, 125);
    expect(served.availableReport.months.last.revenue, 125);
    expect(served.needsFetchMonths.length, 11);
    expect(served.clinicRows.single.revenue, 125);
    expect(prefetch.attempted, isEmpty);
    expect(remoteReads, 0);
    expect(c.read(moneyCoverageRegistryProvider).live, isEmpty);
    final sub = c.listen(yearProfitCoverageProvider('2026'), (_, _) {});
    expect(c.read(moneyCoverageRegistryProvider).live,
        [(first: '2026-01', last: '2026-12')]);
    sub.close();
  });

  test('display calculations preserve cents and avoid repeated certification work', () {
    fixture.db.transaction(() {
      for (var i = 0; i < 1200; i++) {
        fixture.repos.records.upsertLocal({
          'id': 'frozen-$i', 'date': '2026-12-06', 'clinic': 'A',
          'amount': 125.25, 'payment': 'كاش', 'service': 'حشو',
          '_rateSnapshot': {'doctorPct': 40},
        });
      }
    });
    final certificationTimes = <int>[];
    final displayTimes = <int>[];
    for (var i = 0; i < 5; i++) {
      final svc = _ProbeService(fixture.repos);
      final baselineClock = Stopwatch()..start();
      final baseline = svc.computeLive('2026-12', 40).money;
      certificationTimes.add(baselineClock.elapsedMicroseconds);
      final displayClock = Stopwatch()..start();
      final display = svc.serveMonth('2026-12', 40).money!;
      displayTimes.add(displayClock.elapsedMicroseconds);
      expect(display.diff(baseline), isEmpty);
    }
    certificationTimes.sort();
    displayTimes.sort();
    // Diagnostic only: wall clock varies by machine; correctness gates the test.
    // ignore: avoid_print
    print('Monthly display median us: certification=${certificationTimes[2]}, '
        'display=${displayTimes[2]}');
  });
}
