import 'dart:async';
import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/db_sync.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/recent_bootstrap.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' show AllowedArgumentCount;

final _now = DateTime(2026, 12, 6);

PullRow _record(String id) => PullRow(
  entity: 'records',
  id: id,
  payload: {
    'id': id,
    'name': 'synthetic patient',
    'date': '2026-12-06',
    'amount': 10,
  },
  hlc: '1700000000000:1:server',
  deleted: false,
  serverSeq: 1,
  txid: 1,
);

class _ControlledServer extends FakeSyncServer {
  final requests = <(String, String)>[];
  final replies = <Completer<List<PullRow>>>[];
  int active = 0;
  int maxActive = 0;
  bool finishAutomatically = false;

  @override
  Future<List<PullRow>> fetchEntityMonth(
    String entity,
    String month, {
    int limit = 5000,
  }) async {
    requests.add((entity, month));
    final reply = Completer<List<PullRow>>();
    replies.add(reply);
    active++;
    if (active > maxActive) maxActive = active;
    if (finishAutomatically) reply.complete(const []);
    try {
      return await reply.future;
    } finally {
      active--;
    }
  }

  void finish() {
    finishAutomatically = true;
    for (final reply in replies) {
      if (!reply.isCompleted) reply.complete(const []);
    }
  }
}

Future<void> _eventTurn() => Future<void>.delayed(Duration.zero);

Future<void> _waitFor(bool Function() condition) async {
  for (var turn = 0; turn < 20 && !condition(); turn++) {
    await _eventTurn();
  }
  expect(condition(), isTrue);
}

void main() {
  late Directory tmp;
  late LocalDb db;
  late SyncContext ctx;
  late _ControlledServer server;
  late bool online;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('bootstrap_backpressure_');
    db = LocalDb.open(p.join(tmp.path, 'replica.db'));
    db.setOwnerUid('synthetic-owner');
    server = _ControlledServer();
    online = true;
    ctx = SyncContext(
      db: db,
      repos: Repositories(db),
      transport: server,
      isOnline: () => online,
    );
  });

  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
  });

  test('caps requests at two and merges before all months finish', () async {
    final boot = runRecentBootstrap(ctx, now: _now);
    try {
      await _eventTurn();
      expect(server.requests.length, 2);
      server.replies[0].complete([_record('first-page')]);
      await _waitFor(() => db.query('SELECT id FROM records').isNotEmpty);
      expect(db.query('SELECT id FROM records'), [
        {'id': 'first-page'},
      ]);
      expect(server.replies[1].isCompleted, isFalse);
      expect(server.requests.length, 3);
      expect(getMetaValue(db, recentBootKey), isNull);
    } finally {
      server.finish();
      await boot;
    }
    expect(server.requests, recentBootstrapPlan(now: _now));
    expect(server.maxActive, lessThanOrEqualTo(2));
    expect(getMetaValue(db, recentBootKey), '1');
  });

  test(
    'one failed request does not stop later months or certify completion',
    () async {
      final boot = runRecentBootstrap(ctx, now: _now);
      try {
        await _eventTurn();
        server.replies[0].completeError(StateError('synthetic timeout'));
        server.replies[1].complete([_record('after-failure')]);
      } finally {
        server.finish();
      }
      expect(await boot, 1);
      expect(server.requests, recentBootstrapPlan(now: _now));
      expect(server.maxActive, lessThanOrEqualTo(2));
      expect(db.query('SELECT id FROM records'), [
        {'id': 'after-failure'},
      ]);
      expect(getMetaValue(db, recentBootKey), isNull);
    },
  );

  test(
    'an out-of-order response waits for the earlier month to merge',
    () async {
      final boot = runRecentBootstrap(ctx, now: _now);
      try {
        await _eventTurn();
        server.replies[1].complete([_record('second-page')]);
        await _eventTurn();
        expect(db.query('SELECT id FROM records'), isEmpty);
        expect(server.requests.length, 2);
        server.replies[0].complete([_record('first-page')]);
        await _waitFor(() => db.query('SELECT id FROM records').length == 2);
      } finally {
        server.finish();
        await boot;
      }
      expect(getMetaValue(db, recentBootKey), '1');
    },
  );

  test(
    'account retirement stops queued requests and drops late data',
    () async {
      final boot = runRecentBootstrap(ctx, now: _now);
      await _eventTurn();
      ctx.invalidate();
      server.replies[0].complete([_record('late-page')]);
      server.finish();
      expect(await boot, 0);
      expect(server.requests.length, 2);
      expect(db.query('SELECT id FROM records'), isEmpty);
      expect(getMetaValue(db, recentBootKey), isNull);
    },
  );

  test(
    'going offline stops queued requests without certifying the plan',
    () async {
      final boot = runRecentBootstrap(ctx, now: _now);
      await _eventTurn();
      online = false;
      server.finish();
      await boot;
      expect(server.requests.length, 2);
      expect(getMetaValue(db, recentBootKey), isNull);
    },
  );

  test(
    'the overall budget releases stalled bootstrap and ignores late replies',
    () async {
      final watch = Stopwatch()..start();
      final boot = runRecentBootstrap(
        ctx,
        now: _now,
        timeBudget: const Duration(milliseconds: 50),
      );
      try {
        expect(await boot.timeout(const Duration(seconds: 1)), 0);
        expect(watch.elapsed, lessThan(const Duration(seconds: 1)));
        expect(server.requests.length, 2);
        expect(getMetaValue(db, recentBootKey), isNull);
        server.replies[0].complete([_record('after-deadline')]);
        server.replies[1].completeError(StateError('late synthetic timeout'));
        await _eventTurn();
        expect(db.query('SELECT id FROM records'), isEmpty);
        expect(server.requests.length, 2);
        expect(getMetaValue(db, recentBootKey), isNull);
      } finally {
        server.finish();
        await boot;
      }
    },
  );

  test('fast responses complete the plan inside the overall budget', () async {
    final boot = runRecentBootstrap(
      ctx,
      now: _now,
      timeBudget: const Duration(seconds: 2),
    );
    try {
      server.replies[0].complete([_record('within-budget')]);
      server.finish();
      expect(await boot, 1);
    } finally {
      server.finish();
      await boot;
    }
    expect(server.requests, recentBootstrapPlan(now: _now));
    expect(server.maxActive, lessThanOrEqualTo(2));
    expect(getMetaValue(db, recentBootKey), '1');
  });

  test(
    'time spent merging counts against the budget between SQLite batches',
    () async {
      var delayed = false;
      db.db.createFunction(
        functionName: 'synthetic_merge_delay',
        argumentCount: const AllowedArgumentCount(0),
        function: (_) {
          if (!delayed) {
            delayed = true;
            final delay = Stopwatch()..start();
            while (delay.elapsedMilliseconds < 60) {
              // Model one slow synchronous SQLite operation without network.
            }
          }
          return 0;
        },
      );
      db.execute('''
      CREATE TEMP TRIGGER synthetic_merge_delay BEFORE INSERT ON records
      BEGIN SELECT synthetic_merge_delay(); END
    ''');
      final boot = runRecentBootstrap(
        ctx,
        now: _now,
        timeBudget: const Duration(milliseconds: 40),
      );
      try {
        server.replies[0].complete([
          for (var i = 0; i < 75; i++) _record('slow-$i'),
        ]);
        server.finish();
        final merged = await boot;
        expect(merged, greaterThan(0));
        expect(merged, lessThan(75));
        expect(db.query('SELECT id FROM records').length, merged);
        expect(server.requests.length, 2);
        expect(getMetaValue(db, recentBootKey), isNull);
        await _eventTurn();
        expect(db.query('SELECT id FROM records').length, merged);
      } finally {
        server.finish();
        await boot;
      }
    },
  );
}
