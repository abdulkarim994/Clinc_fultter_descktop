import 'dart:convert';

import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/db_sync.dart'
    show getMetaValue, setMetaValue;
import 'package:dental_clinic_flutter/data/sync/fake_money_compute.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:dental_clinic_flutter/features/finance/money_snapshot_sync.dart';
import 'package:dental_clinic_flutter/features/finance/money_snapshots.dart';
import 'package:flutter_test/flutter_test.dart';

import 'money_snapshot_support.dart';

void main() {
  test('integrity boundary is3 in the app and current fake fixture', () {
    expect(kMoneySnapshotCalcVersion, 3);
    expect(kFakeComputeCalcVersion, kMoneySnapshotCalcVersion);
  });

  for (final version in [1, 2]) {
    test(
      'legacy$version snapshots and verdicts are rejected without relabelling',
      () {
        final g = GenDb.open();
        addTearDown(g.dispose);
        final service = MoneySnapshotService(
          g.repos,
          now: () => kTestNow,
          shadowSampleRate: 0,
        );
        const month = '2024-01';
        final live = service.computeLive(month, 0);
        service.storeSnapshot(
          month,
          live.money,
          usesFallback: live.usesFallback,
          doctorPct: 0,
        );
        g.db.execute('update money_snapshots set calc_version=?', [version]);
        final before = g.db.query('select * from money_snapshots');
        expect(service.readValid(month, 0), isNull);
        expect(service.localRowsForUpload(month, 0), isNull);
        final rows = [
          ServerSnapshotRow(
            clinicKey: '*',
            month: month,
            calcVersion: version,
            fields: live.money.main,
            usesFallback: live.usesFallback,
            doctorPct: 0,
          ),
        ];
        expect(serverRowsToMoney(rows, month), isNull);
        expect(service.acceptServerRows(month, rows, 0), false);
        expect(g.db.query('select * from money_snapshots'), before);

        final ctx = SyncContext(
          db: g.db,
          repos: g.repos,
          transport: FakeSyncServer(),
        );
        final verdict = jsonEncode({'calcVersion': version, 'trusted': true});
        setMetaValue(g.db, kServerCalcMetaKey, verdict);
        expect(serverCalcTrusted(ctx), false);
        expect(readServerCalcState(ctx)!.calcVersion, version);
        expect(getMetaValue(g.db, kServerCalcMetaKey), verdict);

        service.storeSnapshot(
          month,
          live.money,
          usesFallback: live.usesFallback,
          doctorPct: 0,
        );
        expect(service.readValid(month, 0), isNotNull);
        expect(
          service.localRowsForUpload(month, 0)!.single.calcVersion,
          kMoneySnapshotCalcVersion,
        );
        setMetaValue(
          g.db,
          kServerCalcMetaKey,
          jsonEncode({
            'calcVersion': kMoneySnapshotCalcVersion,
            'trusted': true,
            'owner': g.db.getOwnerUid() ?? '',
          }),
        );
        expect(serverCalcTrusted(ctx), true);
      },
    );
  }
}
