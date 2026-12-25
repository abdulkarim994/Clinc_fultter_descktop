import 'package:dental_clinic_flutter/data/cloud/money_close_transport.dart';
import 'package:dental_clinic_flutter/features/finance/money_server_close.dart';
import 'package:dental_clinic_flutter/features/finance/money_snapshots.dart';
import 'package:flutter_test/flutter_test.dart';

const _mainKeys = [
  'report/recCount',
  'report/recCash',
  'report/recXfer',
  'report/recTotal',
  'report/recDoctor',
  'report/recClinic',
  'report/prosCount',
  'report/prosRevenue',
  'report/prosLabCost',
  'report/prosProfit',
  'report/prosDoctor',
  'report/prosClinic',
  'report/doctorTotal',
  'report/clinicTotal',
  'report/grandTotal',
  'treasury/cash',
  'treasury/xfer',
  'treasury/prosDoc',
  'treasury/prosPaid',
  'treasury/grand',
  'analyses/total',
  'analyses/cash',
  'analyses/transfer',
  'archive/cash',
  'archive/xfer',
  'archive/prosDoc',
  'archive/prosTotal',
  'archive/total',
  'archive/inMem',
  'yt/cash',
  'yt/xfer',
  'yt/prosDoc',
  'yt/prosCash',
  'yt/prosXfer',
  'yr/analyses',
  'exp/total',
];

Map<String, Object?> _main(int grand, int doc, int clin, int exp) => {
  for (final k in _mainKeys) k: 0,
  'report/grandTotal': grand,
  'report/doctorTotal': doc,
  'report/clinicTotal': clin,
  'exp/total': exp,
};

ClosedMonthRow _row(
  String m,
  String key,
  Map<String, Object?> f, {
  String source = 'closed',
  bool pending = false,
  num pct = 50,
}) => ClosedMonthRow(
  month: m,
  clinicKey: key,
  source: source,
  revision: 1,
  pendingReclose: pending,
  fields: f,
  doctorPct: pct,
);

List<ClosedMonthRow> _month(String m, int grand) => [
  _row(m, '*', _main(grand, grand ~/ 2, grand - grand ~/ 2, 100)),
  _row(m, 'c:A', {
    'revenue': grand,
    'doctor': grand ~/ 2,
    'clinicShare': grand - grand ~/ 2,
    'lab': 0,
    'ord': 0,
  }),
];

void main() {
  test('server month parses to identical cents (no drift)', () {
    final s = serverClosedMonthFromRows(_month('2026-11', 195000), '2026-11')!;
    final local = MonthMoney(
      {
        ..._main(
          195000,
          97500,
          97500,
          100,
        ).map((k, v) => MapEntry(k, v as int)),
      },
      [const ClinicCents('A', 195000, 97500, 97500, 0)],
    );
    expect(moneyParityDiff(s.money, local), isEmpty);
  });

  test('parity diff detects a one-cent drift', () {
    final s = serverClosedMonthFromRows(_month('2026-11', 195000), '2026-11')!;
    final local = MonthMoney(
      {
        ..._main(
          195001,
          97500,
          97500,
          100,
        ).map((k, v) => MapEntry(k, v as int)),
      },
      [const ClinicCents('A', 195000, 97500, 97500, 0)],
    );
    expect(moneyParityDiff(s.money, local).keys, contains('report/grandTotal'));
  });

  test('live / pending-reclose / incomplete months are never served', () {
    expect(
      serverClosedMonthFromRows([
        _row('2026-11', '*', _main(1, 0, 1, 0), source: 'live'),
      ], '2026-11'),
      isNull,
    );
    expect(
      serverClosedMonthFromRows([
        for (final r in _month('2026-11', 10))
          _row(r.month, r.clinicKey, r.fields, pending: true),
      ], '2026-11'),
      isNull,
    );
    expect(
      serverClosedMonthFromRows([
        _row('2026-11', '*', {'report/grandTotal': 5}),
      ], '2026-11'),
      isNull,
    );
  });

  test('year view = exact sum of 12 months; missing month falls back', () {
    final rows = <ClosedMonthRow>[];
    var total = 0;
    for (var i = 1; i <= 12; i++) {
      final m = '2026-${'$i'.padLeft(2, '0')}';
      rows.addAll(_month(m, i * 1000));
      total += i * 1000;
    }
    final closed = serverClosedMonthsOfYear(rows);
    final v = serverYearView('2026', closed)!;
    expect(v.report.revenue, total / 100);
    expect(v.report.expenses, 12 * 100 / 100);
    expect(v.clinicRows.single.revenue, total / 100);
    closed.remove('2026-05');
    expect(serverYearView('2026', closed), isNull);
  });

  test('kill switch', () {
    expect(moneyServerCloseEnabled({}), isTrue);
    expect(moneyServerCloseEnabled({'moneyServerClose': false}), isFalse);
    expect(moneyServerCloseEnabled({'moneyServerClose': 'x'}), isFalse);
  });

  test(
    'live current month accepted only with allowLive; unclosed never parsed',
    () {
      final live = _month('2026-12', 5000)
          .map((r) => _row(r.month, r.clinicKey, r.fields, source: 'live'))
          .toList();
      expect(serverClosedMonthFromRows(live, '2026-12'), isNull);
      expect(
        serverClosedMonthFromRows(live, '2026-12', allowLive: true),
        isNotNull,
      );
      final unclosed = [_row('2026-03', '', const {}, source: 'unclosed')];
      expect(
        serverClosedMonthFromRows(unclosed, '2026-03', allowLive: true),
        isNull,
      );
    },
  );

  test('explicit verified empty month = zero; missing stays null', () {
    final rows = <ClosedMonthRow>[];
    var total = 0;
    for (var i = 1; i <= 12; i++) {
      if (i == 9) continue;
      final m = '2026-${'$i'.padLeft(2, '0')}';
      rows.addAll(_month(m, i * 1000));
      total += i * 1000;
    }
    final closed = serverClosedMonthsOfYear(rows, allowLive: true);
    expect(serverYearView('2026', closed), isNull);
    final v = serverYearView('2026', closed, confirmedEmpty: {'2026-09'})!;
    expect(v.report.revenue, total / 100);
    expect(v.report.months.length, 12);
    expect(v.report.months[8].revenue, 0);
    closed.remove('2026-05');
    expect(
      serverYearView('2026', closed, confirmedEmpty: {'2026-09'}),
      isNull,
      reason: 'A malformed or pending month must never turn into silent zero',
    );
  });

  test('ServerYear waits for close only while unclosed months remain', () {
    const w = ServerYear(months: {}, unclosed: {'2026-01'});
    expect(w.waitingClose, isTrue);
    const g = ServerYear(months: {}, unclosed: {'2026-01'}, gaveUp: true);
    expect(g.waitingClose, isFalse);
    expect(ServerYear.none.waitingClose, isFalse);
  });
}
