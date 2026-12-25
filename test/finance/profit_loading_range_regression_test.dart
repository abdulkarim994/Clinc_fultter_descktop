import 'dart:async';

import 'package:dental_clinic_flutter/data/sync/db_sync.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/money_coverage.dart';
import 'package:dental_clinic_flutter/data/sync/pull.dart';
import 'package:dental_clinic_flutter/data/sync/range_fetch.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:dental_clinic_flutter/features/finance/profits_logic.dart';
import 'package:flutter_test/flutter_test.dart';

import '../m164_sync_device.dart';

class _Pages implements EntityRangeFetchTransport {
  _Pages(this.rows, {this.onFirstFetch});
  final List<PullRow> rows;
  final void Function()? onFirstFetch;
  var calls = 0;

  @override
  Future<List<PullRow>> fetchEntityRange(
    String entity,
    String from,
    String to, {
    String? afterDate,
    String? afterId,
    int limit = 1000,
  }) async {
    calls++;
    if (calls == 1) onFirstFetch?.call();
    return rows
        .where((r) => afterId == null || r.id.compareTo(afterId) > 0)
        .take(limit)
        .toList();
  }
}

class _PullServer extends FakeSyncServer {
  _PullServer(this.pageRows, {this.beforeResponse});
  final List<PullRow> pageRows;
  final void Function()? beforeResponse;

  @override
  Future<PullPage> pullChanges({
    required int lower,
    int? pageTxid,
    required int pageSeq,
    int? upto,
    required int limit,
  }) async {
    beforeResponse?.call();
    return PullPage(
      rows: pageRows.where((r) => r.serverSeq > pageSeq).take(limit).toList(),
      safe: 10000,
    );
  }
}

List<PullRow> _rows(int count) => [
  for (var i = 0; i < count; i++)
    PullRow(
      entity: 'records',
      id: i.toString().padLeft(6, '0'),
      payload: const {'date': '2025-01-05', 'amount': 10},
      hlc: '${1700000000000 + i}:0:S',
      origin: 'S',
      serverSeq: i + 1,
      txid: i + 1,
      deleted: false,
    ),
];

void main() {
  test('ordinary pull yields to input before a full page has merged', () async {
    final b = FakeServerBundle();
    addTearDown(b.dispose);
    final observed = Completer<int>();
    final server = _PullServer(
      _rows(350),
      beforeResponse: () {
        Timer.run(() => observed.complete(b.b.repos.records.getAll().length));
      },
    );
    final ctx = SyncContext(db: b.b.db, repos: b.b.repos, transport: server);
    final r = await pullOnce(ctx);
    expect(await observed.future, lessThan(350));
    expect(r.merged, 350);
    expect(getMetaValue(ctx.db, cursorKey), '10000');
  });

  test(
    'logout between merge batches leaves no cursor or resume certification',
    () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      late SyncContext ctx;
      final interrupted = Completer<void>();
      final server = _PullServer(
        _rows(350),
        beforeResponse: () {
          Timer.run(
            () => Timer.run(() {
              ctx.invalidate();
              interrupted.complete();
            }),
          );
        },
      );
      ctx = SyncContext(db: b.b.db, repos: b.b.repos, transport: server);
      await pullOnce(ctx);
      await interrupted.future;
      final local = b.b.repos.records.getAll().length;
      expect(local, greaterThan(0));
      expect(local, lessThan(350));
      expect(getMetaValue(ctx.db, cursorKey), isNull);
      expect(getMetaValue(ctx.db, pullResumeKey), isNull);
    },
  );

  test(
    'a rejected merge batch salvages later rows without certifying the page',
    () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      b.b.db.execute('''
      CREATE TEMP TRIGGER reject_middle BEFORE INSERT ON records
      WHEN NEW.id = '000030'
      BEGIN SELECT RAISE(ABORT, 'synthetic rejection'); END
    ''');
      final server = _PullServer(_rows(70));
      final ctx = SyncContext(db: b.b.db, repos: b.b.repos, transport: server);
      await expectLater(
        pullOnce(ctx),
        throwsA(
          isA<IncompleteMergePageException>().having(
            (e) => e.merged,
            'all good rows salvaged',
            69,
          ),
        ),
      );
      expect(b.b.repos.records.getAll(), hasLength(69));
      expect(b.b.repos.records.getById('000069'), isNotNull);
      expect(getMetaValue(ctx.db, cursorKey), isNull);
      expect(getMetaValue(ctx.db, pullResumeKey), isNull);
    },
  );

  test('a capped full page is incomplete, never loaded', () async {
    final b = FakeServerBundle();
    addTearDown(b.dispose);
    final f = _Pages(_rows(3));
    final r = await loadEntityRange(
      b.b.ctx,
      f,
      entity: 'records',
      from: '2025-01-01',
      to: '2025-01-31',
      pageLimit: 2,
      maxPages: 1,
    );
    expect(r.result, RangeLoadResult.failed);
    expect(r.fetched, 2);
    expect(
      b.b.repos.records.getAll(),
      hasLength(2),
      reason: 'partial work is retained for an idempotent retry',
    );
  });

  test(
    'event-loop work runs before a large fetched page finishes merging',
    () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      final observed = Completer<int>();
      final f = _Pages(
        _rows(350),
        onFirstFetch: () {
          Timer.run(() => observed.complete(b.b.repos.records.getAll().length));
        },
      );
      final r = await loadEntityRange(
        b.b.ctx,
        f,
        entity: 'records',
        from: '2025-01-01',
        to: '2025-01-31',
      );
      final during = await observed.future;
      expect(r.result, RangeLoadResult.loaded);
      expect(
        during,
        lessThan(350),
        reason: 'navigation/input events must not wait for the whole page',
      );
      expect(b.b.repos.records.getAll(), hasLength(350));
    },
  );

  test('covered gaps between missing months are not fetched again', () async {
    final b = FakeServerBundle();
    addTearDown(b.dispose);
    final f = FakeEntityRangeFetch(b.server);
    const all = ['2025-01', '2025-02', '2025-03'];
    for (final e in kMoneyEntities) {
      markMoneyMonthsFetched(b.b.ctx, e, e == 'records' ? [all[1]] : all);
    }
    final r = await ensureMoneyMonthsLoaded(b.b.ctx, f, (
      first: all.first,
      last: all.last,
    ));
    expect(r, RangeLoadResult.loaded);
    expect(f.calls.map((c) => (c.entity, c.from, c.to)).toList(), [
      ('records', '2025-01-01', '2025-01-31'),
      ('records', '2025-03-01', '2025-03-31'),
    ]);
  });

  test(
    'fast-window cursor does not certify missing historical debt refs',
    () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      final f = FakeEntityRangeFetch(b.server);
      setMetaValue(b.b.db, cursorKey, 100);
      setMetaValue(b.b.db, 'sync.window.floor.v1', '2025-07');
      b.b.repos.records.upsertLocal({
        'id': 'payment',
        'date': '2025-08-05',
        'amount': 100,
        'isDebtPayment': 1,
        'debtId': 'older-prosthetic-debt',
      });
      const mo = (first: '2025-08', last: '2025-08');
      final before = moneyCoverage(b.b.ctx, f, mo);
      expect(before.debtRefsMissing, isTrue);
      expect(before.covered, isFalse);
      expect(
        await ensureMoneyMonthsLoaded(b.b.ctx, f, mo),
        RangeLoadResult.loaded,
      );
      expect(f.calls, isEmpty);
      expect(f.debtReferenceCalls.single.debtIds, ['older-prosthetic-debt']);
      expect(
        moneyCoverage(b.b.ctx, f, mo).covered,
        isTrue,
        reason: 'a reference absent from the server must not loop forever',
      );
    },
  );

  test(
    'a new missing reference is not hidden by a prior absence proof',
    () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      final f = FakeEntityRangeFetch(b.server);
      setMetaValue(b.b.db, cursorKey, 100);
      setMetaValue(b.b.db, 'sync.window.floor.v1', '2025-07');
      const mo = (first: '2025-08', last: '2025-08');
      void payment(String id, String debt) {
        b.b.repos.records.upsertLocal({
          'id': id,
          'date': '2025-08-05',
          'amount': 100,
          'isDebtPayment': 1,
          'debtId': debt,
        });
      }

      payment('p1', 'missing-1');
      expect(
        await ensureMoneyMonthsLoaded(b.b.ctx, f, mo),
        RangeLoadResult.loaded,
      );
      expect(moneyCoverage(b.b.ctx, f, mo).covered, isTrue);
      payment('p2', 'missing-2');
      expect(moneyCoverage(b.b.ctx, f, mo).covered, isFalse);
      f.failNextDebtReference = true;
      expect(
        await ensureMoneyMonthsLoaded(b.b.ctx, f, mo),
        RangeLoadResult.failed,
      );
      expect(moneyCoverage(b.b.ctx, f, mo).covered, isFalse);
      expect(
        await ensureMoneyMonthsLoaded(b.b.ctx, f, mo),
        RangeLoadResult.loaded,
      );
      expect(moneyCoverage(b.b.ctx, f, mo).covered, isTrue);
      expect(f.calls, isEmpty);
      expect(f.debtReferenceCalls.map((x) => x.debtIds), [
        ['missing-1'],
        ['missing-2'],
        ['missing-2'],
      ]);
    },
  );

  test(
    'monthly shares stay fixed after yearly history loads an older paid debt',
    () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      final f = FakeEntityRangeFetch(b.server);
      const payment = <String, Object?>{
        'id': 'payment',
        'date': '2025-08-05',
        'payment': 'كاش',
        'amount': 100,
        '_fullAmount': 100,
        '_docAmount': 20,
        '_labAmount': 60,
        'isDebtPayment': 1,
        'debtId': 'older-paid-prosthetic-debt',
      };
      b.a.repos.records.upsertLocal(payment);
      b.a.repos.debts.upsertLocal({
        'id': 'older-paid-prosthetic-debt',
        'date': '2024-01-15',
        'type': 'prosthetic',
        'total': 100,
        'paidAmount': 100,
        'remaining': 0,
        'status': 'paid',
        'installments': [
          {'id': 'p', 'date': '2025-08-05', 'amount': 100},
        ],
      });
      await b.a.sync();
      // The bootstrap copied the current payment, but not the old paid debt.
      b.b.repos.records.upsertLocal(payment);
      setMetaValue(b.b.db, cursorKey, 100);
      setMetaValue(b.b.db, 'sync.window.floor.v1', '2025-07');
      MonthlyReport report(SyncDevice d) => getMonthlyReport(
        d.repos.records.getAll(),
        d.repos.prosthetics.getAll(),
        d.repos.debts.getAll(),
        '2025-08',
        50,
      );
      expect(
        report(b.b).doctorTotal,
        isNot(report(b.a).doctorTotal),
        reason: 'the fixture exposes the incorrect debt classification',
      );
      await ensureMoneyMonthsLoaded(b.b.ctx, f, (
        first: '2025-08',
        last: '2025-08',
      ));
      final monthly = report(b.b);
      expect(monthly.doctorTotal, 20);
      expect(monthly.clinicTotal, 20);
      expect(monthly.prosLabCost, 60);
      expect(monthly.grandTotal, report(b.a).grandTotal);
      await ensureMoneyMonthsLoaded(b.b.ctx, f, (
        first: '2024-01',
        last: '2024-12',
      ));
      final afterYear = report(b.b);
      expect(afterYear.doctorTotal, monthly.doctorTotal);
      expect(afterYear.clinicTotal, monthly.clinicTotal);
      expect(afterYear.prosLabCost, monthly.prosLabCost);
      expect(afterYear.grandTotal, monthly.grandTotal);
    },
  );
}
