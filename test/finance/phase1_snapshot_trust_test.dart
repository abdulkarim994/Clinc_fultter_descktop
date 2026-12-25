// Fake-transport trust/race tests, NOT PostgreSQL or production parity evidence.
import 'dart:async';
import 'dart:convert';

import 'package:dental_clinic_flutter/data/sync/account_epoch.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/db_sync.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/pull.dart' show cursorKey;
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:dental_clinic_flutter/features/finance/money_snapshot_sync.dart';
import 'package:dental_clinic_flutter/features/finance/money_snapshot_serving.dart' show SnapshotPrefetcher;
import 'package:dental_clinic_flutter/features/finance/money_snapshots.dart';
import 'package:flutter_test/flutter_test.dart';

import 'money_snapshot_support.dart';

const _target = '2024-01', _verify = '2024-02';

class _Transport extends FakeSyncServer {
  FutureOr<void> Function(String)? onCompute;
  FutureOr<void> Function()? onGet;
  List<ServerMonthFp>? Function(List<ServerMonthFp>, int)? editFp;
  int fingerprints = 0;

  @override
  Future<List<ServerMonthFp>?> moneyMonthFingerprints(
    List<String> months,
  ) async {
    final result = (await super.moneyMonthFingerprints(months))!;
    fingerprints++;
    return editFp == null ? result : editFp!(result, fingerprints);
  }

  @override
  Future<List<ServerSnapshotRow>?> computeMoneyMonth(String m, num pct) async {
    final result = await super.computeMoneyMonth(m, pct);
    await onCompute?.call(m);
    return result;
  }

  @override
  Future<List<ServerSnapshotRow>?> getMoneySnapshots(
    List<String> months,
  ) async {
    final result = await super.getMoneySnapshots(months);
    await onGet?.call();
    return result;
  }
}

class _Fixture {
  _Fixture() {
    g.db.setOwnerUid('synthetic-owner');
    for (final m in [_target, _verify, '2023-12']) {
      g.repos.records.upsert({
        'id': m,
        'date': '$m-05',
        'name': 'fixture',
        'clinic': 'fixture',
        'payment': 'كاش',
        'amount': 100,
        'service': 'حشو',
      });
    }
    g.repos.debts.upsert({
      'id': 'debt',
      'date': '2023-12-01',
      'type': 'regular',
      'total': 100,
      'remaining': 100,
    });
    for (final row in g.repos.records.getAll().cast<Map<String, Object?>>()) {
      tr.rows.putIfAbsent('records', () => {})['${row['id']}'] = SrvRow(
        payload: row,
        hlc: null,
        deleted: false,
        serverSeq: 1,
        txid: 1,
      );
    }
    ctx = SyncContext(db: g.db, repos: g.repos, transport: tr);
    svc = MoneySnapshotService(
      g.repos,
      now: () => kTestNow,
      buildOnServe: false,
      shadowSampleRate: 0,
      rowsPresent: (m) => m == _target
          ? targetLocal
          : complete && !incompleteMonths.contains(m),
    );
    setMetaValue(g.db, cursorKey, '100000');
  }
  final g = GenDb.open();
  final tr = _Transport();
  late final SyncContext ctx;
  late final MoneySnapshotService svc;
  bool complete = true;
  bool targetLocal = false;
  final incompleteMonths = <String>{};

  ServerCalcOptions options({bool enabled = true}) => ServerCalcOptions(
    isOwner: () => true,
    enabled: () => enabled,
    verifyMonths: () => [_verify],
  );

  void cache({int version = kMoneySnapshotCalcVersion, bool trusted = true}) =>
      setMetaValue(
        g.db,
        kServerCalcMetaKey,
        jsonEncode({
          'calcVersion': version,
          'trusted': trusted,
          'owner': g.db.getOwnerUid() ?? '',
        }),
      );

  Future<void> stored() async {
    final rows = (await tr.computeMoneyMonth(_target, 50))!;
    await tr.upsertMoneySnapshots(
      expectedFp: tr.monthFingerprint(_target).fp,
      month: _target,
      rows: rows,
    );
    tr.computeCalls = 0;
    tr.upsertCalls = 0;
  }

  Future<ServerCalcVerdict> parity() => verifyServerCalcParity(
    ctx,
    svc,
    [_verify],
    50,
    isOwner: true,
    force: true,
  );
}

ServerSnapshotRow _copy(
  ServerSnapshotRow r, {
  String? key,
  Map<String, Object?>? fields,
  bool? fallback,
  num? pct,
}) => ServerSnapshotRow(
  clinicKey: key ?? r.clinicKey,
  month: r.month,
  calcVersion: r.calcVersion,
  fields: fields ?? r.fields,
  usesFallback: fallback ?? r.usesFallback,
  doctorPct: pct ?? r.doctorPct,
);

void main() {
  late _Fixture f;
  setUp(() {
    f = _Fixture();
  });
  tearDown(() => f.g.dispose());

  test('current-looking download without a verdict stays needsFetch', () async {
    await f.stored();
    expect(await downloadMoneySnapshots(f.ctx, f.svc, [_target], 50), isEmpty);
    expect(f.svc.serveMonth(_target, 50).source, MoneySource.needsFetch);
    expect(f.tr.computeCalls, 0);
  });

  for (final version in [1, 2]) {
    test('legacy $version cached verdict cannot authorize download', () async {
      await f.stored();
      f.cache(version: version);
      expect(
        await downloadMoneySnapshots(f.ctx, f.svc, [_target], 50),
        isEmpty,
      );
      expect(f.svc.readValid(_target, 50), isNull);
    });
  }

  test(
    'current trusted verdict permits full stored download without compute',
    () async {
      await f.stored();
      f.cache();
      expect(await downloadMoneySnapshots(f.ctx, f.svc, [_target], 50), {
        _target,
      });
      expect(f.svc.readValid(_target, 50), isNotNull);
      expect(f.tr.computeCalls, 0);
    },
  );

  test('prefetch retries one stale evidence read before raw fallback', () async {
    await f.stored();
    f.cache();
    f.tr.onGet = () {
      f.tr.onGet = null;
      // Unrelated local mutation invalidates this in-flight evidence.
      f.svc.noteMutation();
    };
    var changes=0;
    final pf=SnapshotPrefetcher(() => (ctx:f.ctx,svc:f.svc),()=>changes++);
    pf.request([_target],50);
    await pf.settleMonths([_target]);
    expect(f.tr.getSnapshotCalls,2);
    expect(f.svc.readValid(_target,50),isNotNull);
    expect(changes,1);
  });

  test('prefetch retry still refuses a newly dirty target month', () async {
    await f.stored();
    f.cache();
    f.tr.onGet = () {
      f.tr.onGet = null;
      f.g.repos.records.upsertLocal({
        'id':'pending-target','date':'$_target-05','clinic':'fixture',
        'amount':20,'payment':'كاش',
      });
    };
    final pf=SnapshotPrefetcher(() => (ctx:f.ctx,svc:f.svc),(){});
    pf.request([_target],50);
    await pf.settleMonths([_target]);
    expect(f.svc.readValid(_target,50),isNull);
    expect(f.tr.getSnapshotCalls,1);
  });

  test(
    'one-cent mismatch rejects stored download and caches untrusted',
    () async {
      await f.stored();
      // Stable mismatch, not a race: use a different server value before verification.
      f.g.repos.records.upsert({
        ...f.tr.rows['records']![_verify]!.payload,
        'amount': 100.01,
      });
      expect(
        await downloadMoneySnapshots(
          f.ctx,
          f.svc,
          [_target],
          50,
          serverCalc: f.options(),
        ),
        isEmpty,
      );
      expect(readServerCalcState(f.ctx)!.trusted, isFalse);
      expect(readServerCalcState(f.ctx)!.diff, isNotEmpty);
    },
  );

  test('disabled verification does not secretly compute', () async {
    await f.stored();
    expect(
      await downloadMoneySnapshots(
        f.ctx,
        f.svc,
        [_target],
        50,
        serverCalc: f.options(enabled: false),
      ),
      isEmpty,
    );
    expect(f.tr.computeCalls, 0);
    expect(readServerCalcState(f.ctx), isNull);
  });

  for (final unavailable in [true, false]) {
    test(
      'no comparison (${unavailable ? 'unavailable' : 'no eligible month'}) rejects downloads',
      () async {
        await f.stored();
        f.tr.computeMissing = unavailable;
        f.complete = unavailable;
        expect(
          await downloadMoneySnapshots(
            f.ctx,
            f.svc,
            [_target],
            50,
            serverCalc: f.options(),
          ),
          isEmpty,
        );
        expect(readServerCalcState(f.ctx), isNull);
      },
    );
  }

  final malformed =
      <String, List<ServerSnapshotRow> Function(List<ServerSnapshotRow>)>{
        'missing main field': (rs) => [
          _copy(rs.first, fields: {...rs.first.fields}..remove('exp/total')),
          ...rs.skip(1),
        ],
        'duplicate main': (rs) => [...rs, rs.first],
        'duplicate clinic': (rs) => [...rs, rs.last],
        'missing main': (rs) => rs.skip(1).toList(),
        'unknown clinic key': (rs) => [rs.first, _copy(rs.last, key: 'bad')],
        'fractional main': (rs) => [
          _copy(rs.first, fields: {...rs.first.fields, 'exp/total': 0.5}),
          ...rs.skip(1),
        ],
        'infinite main': (rs) => [
          _copy(
            rs.first,
            fields: {...rs.first.fields, 'exp/total': double.infinity},
          ),
          ...rs.skip(1),
        ],
        'nan clinic': (rs) => [
          rs.first,
          _copy(rs.last, fields: {...rs.last.fields, 'lab': double.nan}),
        ],
        'missing clinic field': (rs) => [
          rs.first,
          _copy(rs.last, fields: {...rs.last.fields}..remove('lab')),
        ],
        'negative order': (rs) => [
          rs.first,
          _copy(rs.last, fields: {...rs.last.fields, 'ord': -1}),
        ],
        'gapped order': (rs) => [
          rs.first,
          _copy(rs.last, fields: {...rs.last.fields, 'ord': 2}),
        ],
        'duplicate order': (rs) => [...rs, _copy(rs.last, key: 'c:other')],
        'mixed fallback': (rs) => [
          rs.first,
          _copy(rs.last, fallback: !rs.first.usesFallback),
        ],
        'mixed pct': (rs) => [rs.first, _copy(rs.last, pct: 40)],
      };
  for (final entry in malformed.entries) {
    test(
      'shape ${entry.key} returns false and preserves previous month',
      () async {
        f.svc.buildMonth(_target, 50);
        final before = f.g.db.query('SELECT * FROM money_snapshots');
        final rows = f.svc.localRowsForUpload(_target, 50)!;
        final bad = entry.value(rows);
        expect(serverRowsToMoney(bad, _target), isNull);
        expect(f.svc.acceptServerRows(_target, bad, 50), isFalse);
        expect(f.g.db.query('SELECT * FROM money_snapshots'), before);
      },
    );
  }

  for (final boundary in ['parity', 'get', 'compute']) {
    for (final change in [
      'owner',
      'epoch',
      'clean edit',
      'dirty',
      'revision',
      'cursor',
      'completeness',
    ]) {
      test(
        '$boundary rejects $change during response without new-account writes',
        () async {
          await f.stored();
          if (boundary != 'parity') f.cache();
          void mutate() {
            switch (change) {
              case 'owner':
                f.g.db.setOwnerUid('other-synthetic-owner');
              case 'epoch':
                bumpAccountEpoch();
              case 'clean edit':
                f.g.repos.records.upsert({
                  ...f.tr.rows['records']![_verify]!.payload,
                  'amount': 101,
                });
              case 'dirty':
                f.g.db.execute('UPDATE records SET _dirty=1 WHERE id=?', [
                  _verify,
                ]);
              case 'revision':
                f.svc.noteMutation();
              case 'cursor':
                setMetaValue(f.g.db, cursorKey, '0');
              case 'completeness':
                f.complete = false;
                f.targetLocal = true;
            }
          }

          if (boundary == 'get') {
            f.tr.onGet = mutate;
          } else {
            f.tr.onCompute = (_) => mutate();
          }
          if (boundary == 'parity') {
            expect(await f.parity(), isNot(ServerCalcVerdict.trusted));
            expect(readServerCalcState(f.ctx), isNull);
          } else {
            final got = boundary == 'get'
                ? await downloadMoneySnapshots(f.ctx, f.svc, [_target], 50)
                : await fetchServerCalcMonths(
                    f.ctx,
                    f.svc,
                    [_target],
                    50,
                    f.options(),
                  );
            expect(got, isEmpty);
            expect(f.g.db.query('SELECT * FROM money_snapshots'), isEmpty);
          }
          expect(f.tr.upsertCalls, 0);
        },
      );
    }
  }

  for (final boundary in ['parity', 'get', 'compute']) {
    for (final defect in [
      'fp',
      'maxTxid',
      'liveCount',
      'missing',
      'duplicate',
    ]) {
      test(
        '$boundary rejects $defect fingerprint evidence before acceptance',
        () async {
          await f.stored();
          if (boundary != 'parity') f.cache();
          f.tr.editFp = (rs, call) {
            if (call == 1) return rs;
            if (defect == 'missing') return [];
            if (defect == 'duplicate') return [...rs, rs.first];
            return [
              for (final r in rs)
                ServerMonthFp(
                  month: r.month,
                  fp: defect == 'fp' ? '${r.fp}-edited' : r.fp,
                  maxTxid: r.maxTxid + (defect == 'maxTxid' ? 1 : 0),
                  liveCount: r.liveCount + (defect == 'liveCount' ? 1 : 0),
                ),
            ];
          };
          if (boundary == 'parity') {
            expect(await f.parity(), isNot(ServerCalcVerdict.trusted));
            expect(readServerCalcState(f.ctx), isNull);
          } else {
            final got = boundary == 'get'
                ? await downloadMoneySnapshots(f.ctx, f.svc, [_target], 50)
                : await fetchServerCalcMonths(
                    f.ctx,
                    f.svc,
                    [_target],
                    50,
                    f.options(),
                  );
            expect(got, isEmpty);
            expect(f.svc.readValid(_target, 50), isNull);
          }
        },
      );
    }
  }

  test('cached trust is owner-bound and stale epoch is never trusted', () {
    f.cache();
    expect(serverCalcTrusted(f.ctx), isTrue);
    f.g.db.setOwnerUid('other-synthetic-owner');
    expect(serverCalcTrusted(f.ctx), isFalse);
    f.cache();
    bumpAccountEpoch();
    expect(serverCalcTrusted(f.ctx), isFalse);
  });

  for (final compute in [false, true]) {
    test(
      '${compute ? 'compute' : 'download'} guards the cached-trust await too',
      () async {
        await f.stored();
        f.cache();
        final pending = compute
            ? fetchServerCalcMonths(f.ctx, f.svc, [_target], 50, f.options())
            : downloadMoneySnapshots(f.ctx, f.svc, [_target], 50);
        f.svc.noteMutation();
        expect(await pending, isEmpty);
        expect(f.svc.readValid(_target, 50), isNull);
      },
    );
  }

  test('fractional cached calculation version is not current trust', () {
    setMetaValue(
      f.g.db,
      kServerCalcMetaKey,
      jsonEncode({
        'calcVersion': kMoneySnapshotCalcVersion + 0.5,
        'trusted': true,
        'owner': f.g.db.getOwnerUid(),
      }),
    );
    expect(serverCalcTrusted(f.ctx), isFalse);
  });

  test(
    'enabled callback switched off during eligibility prevents compute',
    () async {
      await f.stored();
      var enabled = true;
      f.tr.editFp = (rs, _) {
        enabled = false;
        return rs;
      };
      final opt = ServerCalcOptions(
        isOwner: () => true,
        enabled: () => enabled,
        verifyMonths: () => [_verify],
      );
      expect(
        await downloadMoneySnapshots(
          f.ctx,
          f.svc,
          [_target],
          50,
          serverCalc: opt,
        ),
        isEmpty,
      );
      expect(f.tr.computeCalls, 0);
      expect(readServerCalcState(f.ctx), isNull);
    },
  );

  test(
    'owner permission callback lost during parity prevents caching',
    () async {
      await f.stored();
      var owner = true;
      f.tr.onCompute = (_) {
        owner = false;
      };
      final opt = ServerCalcOptions(
        isOwner: () => owner,
        enabled: () => true,
        verifyMonths: () => [_verify],
      );
      expect(
        await downloadMoneySnapshots(
          f.ctx,
          f.svc,
          [_target],
          50,
          serverCalc: opt,
        ),
        isEmpty,
      );
      expect(readServerCalcState(f.ctx), isNull);
    },
  );

  test(
    'owner permission callback lost during get prevents acceptance',
    () async {
      await f.stored();
      f.cache();
      var owner = true;
      f.tr.onGet = () {
        owner = false;
      };
      final opt = ServerCalcOptions(isOwner: () => owner, enabled: () => false);
      expect(
        await downloadMoneySnapshots(
          f.ctx,
          f.svc,
          [_target],
          50,
          serverCalc: opt,
        ),
        isEmpty,
      );
      expect(f.svc.readValid(_target, 50), isNull);
      expect(f.tr.computeCalls, 0);
    },
  );

  for (final boundary in ['parity', 'get', 'compute']) {
    for (final initial in [true, false]) {
      test(
        '$boundary rejects duplicate ${initial ? 'pre' : 'post'} fingerprints',
        () async {
          await f.stored();
          if (boundary != 'parity') f.cache();
          f.tr.editFp = (rs, call) =>
              call == (initial ? 1 : 2) ? [...rs, rs.first] : rs;
          if (boundary == 'parity') {
            expect(await f.parity(), isNot(ServerCalcVerdict.trusted));
            expect(readServerCalcState(f.ctx), isNull);
          } else {
            final got = boundary == 'get'
                ? await downloadMoneySnapshots(f.ctx, f.svc, [_target], 50)
                : await fetchServerCalcMonths(
                    f.ctx,
                    f.svc,
                    [_target],
                    50,
                    f.options(),
                  );
            expect(got, isEmpty);
            expect(f.svc.readValid(_target, 50), isNull);
          }
        },
      );
    }
  }

  for (final queued in [true, false]) {
    for (final during in [true, false]) {
      test(
        '${queued ? 'queued' : 'dirty'} referenced debt ${during ? 'during parity' : 'before eligibility'} forbids verdict',
        () async {
          f.g.repos.records.upsert({
            ...f.tr.rows['records']![_verify]!.payload,
            'debtId': 'debt',
            'isDebtPayment': 1,
          });
          void mutate() {
            if (queued) {
              f.g.db.execute(
                "INSERT INTO sync_queue(action,table_name,record_id,status) VALUES('upsert','debts','debt','pending')",
              );
            } else {
              f.g.db.execute("UPDATE debts SET _dirty=1 WHERE id='debt'");
            }
          }

          if (during) {
            f.tr.onCompute = (_) => mutate();
          } else {
            mutate();
          }
          expect(await f.parity(), isNot(ServerCalcVerdict.trusted));
          expect(readServerCalcState(f.ctx), isNull);
          if (queued) {
            expect(
              f.g.db.query(
                "SELECT * FROM sync_queue WHERE table_name='debts' AND status <> 'done'",
              ),
              isNotEmpty,
            );
          }
        },
      );
    }
  }

  for (final dirty in [true, false]) {
    test(
      'incomeDate dependency ${dirty ? 'dirty' : 'incomplete'} month cannot prove parity',
      () async {
        f.g.repos.records.upsert({
          ...f.tr.rows['records']!['2023-12']!.payload,
          'isAnalysis': 1,
          'incomeDate': '$_verify-02',
        });
        if (dirty) {
          f.g.db.execute('UPDATE records SET _dirty=1 WHERE id=?', ['2023-12']);
        } else {
          setMetaValue(f.g.db, 'window.evicted.v1', '["2023-12"]');
        }
        expect(await f.parity(), ServerCalcVerdict.noEligibleMonths);
        expect(readServerCalcState(f.ctx), isNull);
      },
    );
  }

  test('mutation at final comparison yield cannot cache a verdict', () async {
    f.tr.editFp = (rs, call) {
      if (call == 2) {
        unawaited(Future<void>.delayed(Duration.zero, f.svc.noteMutation));
      }
      return rs;
    };
    expect(await f.parity(), isNot(ServerCalcVerdict.trusted));
    expect(readServerCalcState(f.ctx), isNull);
  });

  test('recent incomeDate dependency must also be locally complete', () async {
    const recent = '2030-12';
    expect(f.svc.isOldMonth(recent), isFalse);
    f.g.repos.records.upsert({
      ...f.tr.rows['records']!['2023-12']!.payload,
      'id': 'recent-analysis',
      'date': '$recent-01',
      'isAnalysis': 1,
      'incomeDate': '$_verify-02',
    });
    f.incompleteMonths.add(recent);
    expect(await f.parity(), ServerCalcVerdict.noEligibleMonths);
    expect(readServerCalcState(f.ctx), isNull);
  });

  test(
    'late compute response cannot erase an intervening good snapshot',
    () async {
      f.cache();
      f.tr.onCompute = (_) {
        f.svc.buildMonth(_target, 50);
      };
      expect(
        await fetchServerCalcMonths(f.ctx, f.svc, [_target], 50, f.options()),
        isEmpty,
      );
      expect(
        f.svc
            .readValid(_target, 50)!
            .diff(f.svc.computeLive(_target, 50).money),
        isEmpty,
      );
      expect(f.tr.upsertCalls, 0);
    },
  );

  test(
    'insertion failure rolls back the previous stale month transactionally',
    () async {
      f.svc.buildMonth(_target, 50);
      final rows = f.svc.localRowsForUpload(_target, 50)!;
      f.svc.markStale(month: _target);
      final before = f.g.db.query('SELECT * FROM money_snapshots');
      f.g.db.execute(
        "CREATE TRIGGER synthetic_reject BEFORE INSERT ON money_snapshots BEGIN SELECT RAISE(ABORT, 'synthetic insertion failure'); END",
      );
      expect(f.svc.acceptServerRows(_target, rows, 50), isFalse);
      expect(f.g.db.query('SELECT * FROM money_snapshots'), before);
    },
  );
}
