import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/account_epoch.dart';
import 'package:dental_clinic_flutter/data/sync/active_bootstrap.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/db_sync.dart';
import 'package:dental_clinic_flutter/data/sync/engine.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart';
import 'package:dental_clinic_flutter/data/sync/local_window.dart';
import 'package:dental_clinic_flutter/data/sync/money_coverage.dart';
import 'package:dental_clinic_flutter/data/sync/pull.dart';
import 'package:dental_clinic_flutter/data/sync/range_fetch.dart';
import 'package:dental_clinic_flutter/data/sync/recent_bootstrap.dart';
import 'package:dental_clinic_flutter/data/sync/space_maintenance.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:dental_clinic_flutter/data/sync/window_bootstrap.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

const _month = '2025-02';
const MoneyMonths _months = (first: _month, last: _month);

PullRow _row(String id, int seq, {String entity = 'records'}) => PullRow(
  entity: entity,
  id: id,
  payload: {
    'id': id,
    'name': 'synthetic patient',
    'date': '$_month-10',
    'amount': 10,
  },
  hlc: '1700000000000:$seq:server',
  deleted: false,
  serverSeq: seq,
  txid: seq,
);

/// Only the transport is fake: all merge and metadata writes use real SQLite.
class _Server extends FakeSyncServer implements EntityRangeFetchTransport {
  List<PullRow> pageRows = [];
  List<PullRow> history = [];
  List<PullRow> active = [];
  void Function()? beforeResponse;
  void Function(int phase)? beforeWindowResponse;
  final pullPositions = <int?>[];

  @override
  Future<PullPage> pullChanges({
    required int lower,
    int? pageTxid,
    required int pageSeq,
    int? upto,
    required int limit,
  }) async {
    pullPositions.add(pageTxid);
    beforeResponse?.call();
    return PullPage(
      rows: pageRows.where((r) => r.serverSeq > pageSeq).take(limit).toList(),
      safe: upto ?? 10000,
    );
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
    beforeResponse?.call();
    return pageRows.where((r) => r.entity == entity).toList();
  }

  @override
  Future<List<PullRow>> listActivePatients({
    int months = 6,
    String? afterId,
    int limit = 200,
  }) async {
    beforeResponse?.call();
    return active;
  }

  @override
  Future<List<PullRow>> fetchPatientHistory({String? key, String? name}) async {
    beforeResponse?.call();
    return history;
  }

  @override
  Future<List<PullRow>> fetchEntityMonth(
    String entity,
    String month, {
    int limit = 5000,
  }) async {
    beforeResponse?.call();
    return pageRows.where((r) => r.entity == entity).toList();
  }

  @override
  Future<List<PullRow>> pullTail({int count = 1500}) async {
    beforeResponse?.call();
    return pageRows;
  }

  @override
  Future<BootstrapWindowPage> bootstrapWindow({
    required String since,
    BootstrapCursor? after,
    int? highWater,
    int limit = 1000,
    String? apptSince,
  }) async {
    final phase = after?.phase ?? 0;
    beforeWindowResponse?.call(phase);
    return BootstrapWindowPage(
      rows: phase == 3 ? pageRows : const [],
      next: null,
      highWater: highWater ?? 10000,
      maxFileSeq: 42,
    );
  }
}

void main() {
  late Directory tmp;
  late String path;
  late LocalDb db;
  late Repositories repos;
  late SyncContext ctx;
  late _Server server;

  void reopen() {
    db = LocalDb.open(path);
    db.setOwnerUid('synthetic-owner');
    repos = Repositories(db);
    ctx = SyncContext(db: db, repos: repos, transport: server);
  }

  void rejectMiddle() => db.execute('''
    CREATE TEMP TRIGGER reject_middle BEFORE INSERT ON records
    WHEN NEW.id = 'bad'
    BEGIN SELECT RAISE(ABORT, 'synthetic rejection'); END
  ''');

  List<PullRow> threeRows() => [
    _row('good-before', 1),
    _row('bad', 2),
    _row('good-after', 3),
  ];

  Set<String> recordIds() => {
    for (final r in db.query('SELECT id FROM records')) '${r['id']}',
  };

  void expectNoWindowCompletion() {
    for (final key in [cursorKey, windowFloorKey, fileCodeFloorKey]) {
      expect(getMetaValue(db, key), isNull, reason: key);
    }
    expect(evictedIndex(db), isEmpty);
  }

  setUp(() {
    syncFlags.resetForTest();
    syncFlags.fieldMergeRollout.clear();
    syncFlags.historyOnOpen = true;
    syncFlags.tailBoot = true;
    tmp = Directory.systemTemp.createTempSync('phase1_completeness_');
    path = p.join(tmp.path, 'replica.db');
    server = _Server();
    reopen();
  });

  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
  });

  test('a failed shadow cannot replace the row or advance its baseline', () {
    syncFlags.fieldMergeRollout.add('records');
    db.execute("""
      CREATE TEMP TRIGGER ignore_shadow BEFORE INSERT ON sync_meta
      WHEN NEW.key = 'shadow:records:bad' BEGIN SELECT RAISE(IGNORE); END
    """);
    expect(
      () => mergePage(ctx, threeRows()),
      throwsA(isA<IncompleteMergePageException>()),
    );
    expect(recordIds(), {'good-before', 'good-after'});
    db.execute('DROP TRIGGER ignore_shadow');
    rejectMiddle();
    expect(
      () => mergePage(ctx, threeRows()),
      throwsA(isA<IncompleteMergePageException>()),
    );
    expect(getMetaValue(db, 'shadow:records:bad'), isNull);
    db.execute('DROP TRIGGER reject_middle');
    mergePage(ctx, threeRows());
    expect(getMetaValue(db, 'shadow:records:bad'), isNotNull);
  });

  test('a damaged baseline never consumes an unsent edit', () {
    syncFlags.fieldMergeRollout.add('records');
    mergePage(ctx, [_row('pending', 1)]);
    repos.records.upsertLocal({
      ...repos.records.getById('pending')!,
      'amount': 22,
    });
    writeMetaValue(db, 'shadow:records:pending', '{');
    expect(
      () => mergePage(ctx, [_row('pending', 2)]),
      throwsA(isA<IncompleteMergePageException>()),
    );
    final local = getRowRaw(db, 'records', 'pending')!;
    expect(local['amount'], 22);
    expect(isDirty(local), isTrue);
    expect(getMetaValue(db, 'shadow:records:pending'), '{');
  });

  test('SQLite ignoring a settings write cannot certify a page', () {
    db.execute('''
      CREATE TEMP TRIGGER ignore_setting BEFORE INSERT ON settings
      WHEN NEW.id = 'ignored' BEGIN SELECT RAISE(IGNORE); END
    ''');
    expect(
      () => mergePage(ctx, [_row('ignored', 1, entity: 'settings')]),
      throwsA(isA<IncompleteMergePageException>()),
    );
    expect(getRowRaw(db, 'settings', 'ignored'), isNull);
  });

  test('an older history response cannot overwrite a newer server version', () {
    syncFlags.fieldMergeRollout.add('records');
    mergePage(ctx, [_row('seen', 4)]);
    final stale = PullRow(
      entity: 'records',
      id: 'seen',
      payload: const {'amount': 200},
      deleted: true,
      hlc: '1900000000000:0:skew',
      serverSeq: 3,
      txid: 3,
    );
    mergePage(ctx, [stale]);
    final row = getRowRaw(db, 'records', 'seen')!;
    expect(row['_deleted'], 0);
    expect(row['server_seq'], 4);
    expect(row['amount'], 10);
  });

  test(
    'SQLite rejection salvages both good rows but explicitly fails the page',
    () {
      rejectMiddle();
      expect(
        () => mergePage(ctx, threeRows()),
        throwsA(
          isA<IncompleteMergePageException>()
              .having((e) => e.merged, 'salvaged', 2)
              .having((e) => e.failedCount, 'failures', 1)
              .having((e) => e.failedKeys, 'safe coordinates', [
                'txid=2;seq=2',
              ]),
        ),
      );
      expect(recordIds(), {'good-before', 'good-after'});
      expect(getMetaJson<List>(db, unmergeableKey, const []), hasLength(1));
    },
  );

  for (final resumed in [false, true]) {
    test(
      'failed terminal pull preserves durable position (resume=$resumed)',
      () async {
        rejectMiddle();
        server.pageRows = threeRows();
        setMetaValue(db, cursorKey, '0');
        const resume = PullResume(
          lower: 0,
          upto: 10000,
          pageTxid: 0,
          pageSeq: 0,
        );
        if (resumed) setMetaValue(db, pullResumeKey, resume.encode());

        await expectLater(
          pullOnce(ctx),
          throwsA(isA<IncompleteMergePageException>()),
        );
        expect(recordIds(), {'good-before', 'good-after'});
        expect(getMetaValue(db, cursorKey), '0');
        expect(
          getMetaValue(db, pullResumeKey),
          resumed ? resume.encode() : isNull,
        );
        expect(moneyCoverage(ctx, server, _months).covered, isFalse);

        db.close();
        reopen(); // TEMP trigger disappears; durable resume must survive reopening.
        expect(
          getMetaValue(db, pullResumeKey),
          resumed ? resume.encode() : isNull,
        );
        final result = await pullOnce(ctx);
        expect(result.cursor, 10000);
        expect(server.pullPositions, [resumed ? 0 : null, resumed ? 0 : null]);
        expect(recordIds(), {'good-before', 'bad', 'good-after'});
        expect(db.query('SELECT id FROM records'), hasLength(3));
        expect(getMetaValue(db, cursorKey), '10000');
        expect(getMetaValue(db, pullResumeKey), '');
        expect(moneyCoverage(ctx, server, _months).covered, isTrue);
      },
    );
  }

  test(
    'failure on page two retries from last successful durable page',
    () async {
      rejectMiddle();
      server.pageRows = [
        for (var i = 1; i <= pageSize; i++) _row('first-$i', i),
        _row('second-good', 501),
        _row('bad', 502),
        _row('second-after', 503),
      ];
      await expectLater(
        pullOnce(ctx),
        throwsA(isA<IncompleteMergePageException>()),
      );
      final durable = PullResume.decode('${getMetaValue(db, pullResumeKey)}')!;
      expect(durable.pageSeq, pageSize);
      expect(getMetaValue(db, cursorKey), isNull);
      expect(recordIds(), hasLength(502));
      db.close();
      reopen();
      await pullOnce(ctx);
      expect(server.pullPositions, [null, 500, 500]);
      expect(recordIds(), hasLength(503));
      expect(getMetaValue(db, cursorKey), '10000');
    },
  );

  for (final entityMissing in [false, true]) {
    test(
      'missing ${entityMissing ? 'entity' : 'id'} is an incomplete page',
      () {
        expect(
          () => mergePage(ctx, [
            _row('good-before', 1),
            _row(
              entityMissing ? 'bad' : '',
              2,
              entity: entityMissing ? '' : 'records',
            ),
            _row('good-after', 3),
          ]),
          throwsA(
            isA<IncompleteMergePageException>()
                .having((e) => e.failedCount, 'failures', 1)
                .having((e) => e.merged, 'salvaged', 2),
          ),
        );
        expect(recordIds(), {'good-before', 'good-after'});
      },
    );
  }

  test(
    'successful and noop pages preserve dirty rows, HLC and txid position',
    () {
      expect(mergePage(ctx, threeRows()), 3);
      final before = db.query("SELECT * FROM records WHERE id = 'bad'").single;
      expect(mergePage(ctx, threeRows()), 3);
      expect(db.query("SELECT * FROM records WHERE id = 'bad'").single, before);
      repos.records.upsertLocal({'id': 'bad', 'amount': 99});
      final dirty = db.query("SELECT * FROM records WHERE id = 'bad'").single;
      expect(mergePage(ctx, [_row('bad', 2)]), 1);
      expect(db.query("SELECT * FROM records WHERE id = 'bad'").single, dirty);
      expect(dirty['_dirty'], 1);
      expect(mergePage(ctx, const []), 0);
      expect(getMetaJson<List>(db, unmergeableKey, const []), isEmpty);
    },
  );

  test('stale merge remains a zero-write noop', () {
    bumpAccountEpoch();
    expect(mergePage(ctx, threeRows()), 0);
    expect(recordIds(), isEmpty);
    expect(getMetaValue(db, unmergeableKey), isNull);
  });

  test('diagnostic cap is payload-free and never limits retry recovery', () {
    db.execute('''
      CREATE TEMP TRIGGER reject_private BEFORE INSERT ON records
      WHEN NEW.id LIKE 'private-%'
      BEGIN SELECT RAISE(ABORT, 'private SQL detail'); END
    ''');
    final rows = [for (var i = 1; i <= 205; i++) _row('private-$i', i)];
    expect(
      () => mergePage(ctx, rows),
      throwsA(
        isA<IncompleteMergePageException>()
            .having((e) => e.failedCount, 'all failures counted', 205)
            .having((e) => e.failedKeys, 'bounded keys', hasLength(200))
            .having((e) => '$e', 'no patient data', isNot(contains('private')))
            .having(
              (e) => '$e',
              'no payload',
              isNot(contains('synthetic patient')),
            ),
      ),
    );
    expect(getMetaJson<List>(db, unmergeableKey, const []), hasLength(200));
    db.execute('DROP TRIGGER reject_private');
    expect(mergePage(ctx, rows), 205);
    expect(recordIds(), hasLength(205));
  });

  test(
    'range and money coverage remain durably incomplete after rejected row',
    () async {
      rejectMiddle();
      server.pageRows = threeRows();
      setMetaValue(db, evictedIndexKey, '["records|$_month"]');
      final initialEviction = getMetaValue(db, evictedIndexKey);
      final range = await loadEntityRange(
        ctx,
        server,
        entity: 'records',
        from: '$_month-01',
        to: '$_month-28',
      );
      expect(range.result, RangeLoadResult.failed);
      expect(
        await ensureMoneyMonthsLoaded(ctx, server, _months),
        RangeLoadResult.failed,
      );
      expect(recordIds(), {'good-before', 'good-after'});
      expect(getMetaValue(db, kFetchedMoneyMonthsKey), isNull);
      expect(windowFetchedKeys(db), isEmpty);
      expect(getMetaValue(db, evictedIndexKey), initialEviction);
      expect(moneyCoverage(ctx, server, _months).covered, isFalse);

      db.close();
      reopen();
      expect(getMetaValue(db, kFetchedMoneyMonthsKey), isNull);
      expect(moneyCoverage(ctx, server, _months).covered, isFalse);
      expect(
        await ensureMoneyMonthsLoaded(ctx, server, _months),
        RangeLoadResult.loaded,
      );
      expect(recordIds(), {'good-before', 'bad', 'good-after'});
      expect(windowFetchedKeys(db), contains('records|$_month'));
      expect(evictedIndex(db), isEmpty);
      expect(moneyCoverage(ctx, server, _months).covered, isTrue);
    },
  );

  for (final empty in [false, true]) {
    test(
      'stale ${empty ? 'empty' : 'nonempty'} range is failed, not loaded',
      () async {
        server.pageRows = empty ? [] : threeRows();
        server.beforeResponse = bumpAccountEpoch;
        expect(
          await ensureMoneyMonthsLoaded(ctx, server, _months),
          RangeLoadResult.failed,
        );
        expect(getMetaValue(db, kFetchedMoneyMonthsKey), isNull);
        expect(windowFetchedKeys(db), isEmpty);
        expect(recordIds(), isEmpty);
      },
    );
  }

  test(
    'active bootstrap cannot certify after salvaging failed patient history',
    () async {
      rejectMiddle();
      server.active = [_row('patient', 10, entity: 'patients')];
      server.history = threeRows();
      expect(await runActiveBootstrap(ctx), greaterThan(0));
      expect(repos.patients.getById('patient'), isNotNull);
      expect(recordIds(), {'good-before', 'good-after'});
      expect(getMetaValue(db, activeBootKey), isNull);
      db.execute('DROP TRIGGER reject_middle');
      expect(await runActiveBootstrap(ctx), greaterThan(0));
      expect(getMetaValue(db, activeBootKey), '1');
      expect(recordIds(), hasLength(3));
    },
  );

  test(
    'active bootstrap does not certify after a late empty history response',
    () async {
      server.active = [_row('patient', 10, entity: 'patients')];
      var calls = 0;
      server.beforeResponse = () {
        if (++calls == 2) bumpAccountEpoch();
      };
      await runActiveBootstrap(ctx);
      expect(getMetaValue(db, activeBootKey), isNull);
    },
  );

  test(
    'window bootstrap with rejected middle row writes no completion markers',
    () async {
      syncFlags.fastFirstSync = true;
      rejectMiddle();
      server.pageRows = threeRows();
      expect(await runWindowBootstrap(ctx), isNull);
      expectNoWindowCompletion();
      expect(getMetaValue(db, fastBootFailKey), '1');
      expect(recordIds(), {'good-before', 'good-after'});
      db.execute('DROP TRIGGER reject_middle');
      expect(await runWindowBootstrap(ctx), isNotNull);
      expect(getMetaValue(db, cursorKey), '10000');
      expect(getMetaValue(db, fastBootFailKey), '0');
      expect(getMetaValue(db, fileCodeFloorKey), '42');
    },
  );

  for (final phase in [0, 9]) {
    for (final throwsResponse in [false, true]) {
      test(
        'late window phase $phase (throws=$throwsResponse) writes no metadata',
        () async {
          syncFlags.fastFirstSync = true;
          setMetaValue(db, fastBootFailKey, '1');
          server.pageRows = threeRows();
          server.beforeWindowResponse = (p) {
            if (p == phase) {
              bumpAccountEpoch();
              if (throwsResponse) throw StateError('synthetic network failure');
            }
          };
          final progress = <BootstrapProgress>[];
          expect(
            await runWindowBootstrap(ctx, onProgress: progress.add),
            isNull,
          );
          expectNoWindowCompletion();
          expect(getMetaValue(db, fastBootFailKey), '1');
          expect(progress.where((p) => p.done), isEmpty);
        },
      );
    }
  }

  test('window bootstrap guards epoch changes during progress/yield', () async {
    syncFlags.fastFirstSync = true;
    expect(
      await runWindowBootstrap(
        ctx,
        onProgress: (p) {
          if (p.coreReady) bumpAccountEpoch();
        },
      ),
      isNull,
    );
    expectNoWindowCompletion();
    expect(getMetaValue(db, fastBootFailKey), isNull);
  });

  test(
    'recent and tail bootstraps cannot certify salvaged incomplete pages',
    () async {
      rejectMiddle();
      server.pageRows = threeRows();
      await runRecentBootstrap(ctx, now: DateTime(2025, 2, 10));
      await runTailBootstrap(ctx);
      expect(recordIds(), {'good-before', 'good-after'});
      expect(getMetaValue(db, recentBootKey), isNull);
      expect(getMetaValue(db, tailBootKey), isNull);
    },
  );

  for (final tail in [false, true]) {
    for (final empty in [false, true]) {
      test(
        'late ${empty ? 'empty' : 'nonempty'} ${tail ? 'tail' : 'recent'} response cannot certify bootstrap',
        () async {
          server.pageRows = empty ? [] : threeRows();
          server.beforeResponse = bumpAccountEpoch;
          final result = tail
              ? await runTailBootstrap(ctx)
              : await runRecentBootstrap(ctx, now: DateTime(2025, 2, 10));
          expect(ctx.isStaleEpoch, isTrue);
          expect(result, 0);
          expect(recordIds(), isEmpty);
          expect(ctx.touchedEntities, isEmpty);
          expect(getMetaValue(db, recentBootKey), isNull);
          expect(getMetaValue(db, tailBootKey), isNull);
          expect(getMetaValue(db, cursorKey), isNull);
        },
      );
    }
  }

  for (final empty in [false, true]) {
    test(
      'late ${empty ? 'empty' : 'nonempty'} history cannot mark cold coverage',
      () async {
        server.history = empty ? [] : threeRows();
        server.beforeResponse = bumpAccountEpoch;
        final engine = SyncEngine(ctx);
        final result = await engine.fetchPatientHistoryOutcome(
          key: 'synthetic',
        );
        expect(result.ok, isFalse);
        expect(getMetaValue(db, '${coldHistMetaPrefix}synthetic'), isNull);
        expect(recordIds(), isEmpty);
      },
    );
  }

  test('failed history merge does not mark cold coverage', () async {
    rejectMiddle();
    server.history = threeRows();
    final result = await SyncEngine(
      ctx,
    ).fetchPatientHistoryOutcome(key: 'test');
    expect(result.ok, isFalse);
    expect(getMetaValue(db, '${coldHistMetaPrefix}test'), isNull);
    expect(recordIds(), {'good-before', 'good-after'});
  });

  test('empty current-epoch history still certifies successfully', () async {
    final result = await SyncEngine(
      ctx,
    ).fetchPatientHistoryOutcome(key: 'test');
    expect(result.ok, isTrue);
    expect(result.merged, 0);
    expect(getMetaValue(db, '${coldHistMetaPrefix}test'), isNotNull);
  });

  test(
    'restore retains eviction on failed merge and stale zero merge',
    () async {
      rejectMiddle();
      server.pageRows = threeRows();
      setMetaValue(db, evictedIndexKey, '["records|$_month"]');
      await restoreAllEvicted(ctx: ctx, transport: server);
      expect(evictedIndex(db), hasLength(1));
      db.execute('DROP TRIGGER reject_middle');
      server.beforeResponse = bumpAccountEpoch;
      await restoreAllEvicted(ctx: ctx, transport: server);
      expect(evictedIndex(db), hasLength(1));
      expect(recordIds(), {'good-before', 'good-after'});
    },
  );

  test(
    'restore does not clear eviction if progress callback ends epoch',
    () async {
      server.pageRows = threeRows();
      setMetaValue(db, evictedIndexKey, '["records|$_month"]');
      await restoreAllEvicted(
        ctx: ctx,
        transport: server,
        onProgress: (_, _) => bumpAccountEpoch(),
      );
      expect(evictedIndex(db), hasLength(1));
    },
  );
}
