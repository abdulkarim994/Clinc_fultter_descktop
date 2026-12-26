import 'dart:async';
import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/auth/auth_contracts.dart';
import 'package:dental_clinic_flutter/core/theme/app_theme.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/account_epoch.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/db_sync.dart';
import 'package:dental_clinic_flutter/data/sync/engine.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart';
import 'package:dental_clinic_flutter/data/sync/money_coverage.dart';
import 'package:dental_clinic_flutter/data/sync/pull.dart';
import 'package:dental_clinic_flutter/data/sync/recovery_reset.dart';
import 'package:dental_clinic_flutter/data/sync/range_fetch.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:dental_clinic_flutter/data/sync/window_bootstrap.dart';
import 'package:dental_clinic_flutter/features/auth/post_login_gate.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

PullRow _row(int i) => PullRow(
  entity: 'records',
  id: 'row-$i',
  payload: {
    'id': 'row-$i',
    'name': 'synthetic',
    'date': '2020-01-10',
    'amount': 10,
  },
  hlc: '1700000000000:$i:server',
  deleted: false,
  serverSeq: i,
  txid: i,
);

class _Server extends FakeSyncServer implements EntityRangeFetchTransport {
  final entered = Completer<void>();
  Completer<void>? gate;
  bool fail = false;
  List<PullRow> pageRows = [_row(1)];
  int windows = 0;
  final positions = <({int lower, int? pageTxid, int pageSeq, int? upto})>[];

  @override
  Future<List<PullRow>> fetchEntityRange(
    String entity,
    String from,
    String to, {
    String? afterDate,
    String? afterId,
    int limit = 1000,
  }) async => [];

  @override
  Future<PullPage> pullChanges({
    required int lower,
    int? pageTxid,
    required int pageSeq,
    int? upto,
    required int limit,
  }) async {
    positions.add((
      lower: lower,
      pageTxid: pageTxid,
      pageSeq: pageSeq,
      upto: upto,
    ));
    if (!entered.isCompleted) entered.complete();
    await gate?.future;
    if (fail) throw StateError('synthetic transport failure');
    return PullPage(
      rows: pageRows.where((r) => r.serverSeq > pageSeq).take(limit).toList(),
      safe: upto ?? 10000,
      horizon: 7,
      archiveHorizon: 8,
      seqHorizon: 9,
    );
  }

  @override
  Future<BootstrapWindowPage> bootstrapWindow({
    required String since,
    BootstrapCursor? after,
    int? highWater,
    int limit = 1000,
    String? apptSince,
  }) async {
    windows++;
    if (!entered.isCompleted) entered.complete();
    await gate?.future;
    if (fail) throw StateError('synthetic bootstrap failure');
    return BootstrapWindowPage(
      rows: pageRows,
      next: null,
      highWater: 10000,
      maxFileSeq: 777,
    );
  }
}

class _ProbeFailure extends _Server implements AccountProbeTransport {
  Completer<Map<String, Object?>>? response;

  @override
  Future<Map<String, Object?>> accountConfigProbe() async {
    final pending = response;
    if (pending != null) return pending.future;
    throw StateError('synthetic offline probe');
  }
}

class _Auth extends AuthController {
  @override
  AuthState build() =>
      const SignedIn(AuthUser(uid: 'account-A', email: 'synthetic.invalid'));
  void selectOther() => state = const SignedIn(
    AuthUser(uid: 'account-B', email: 'synthetic.invalid'),
  );
}

class _StoppingEngine extends SyncEngine {
  _StoppingEngine(super.ctx);
  late final stopping = Completer<void>();
  late final stopped = Completer<void>();
  int stopCalls = 0;
  @override
  Future<void> stopEngine({bool emitStatus = true}) async {
    stopCalls++;
    if (!stopping.isCompleted) stopping.complete();
    await stopped.future;
  }
}

void main() {
  late LocalDb db;
  late _Server server;
  late SyncContext ctx;
  SyncContext fresh() =>
      SyncContext(db: db, repos: Repositories(db), transport: server);
  List<Map<String, Object?>> meta() =>
      db.query('SELECT * FROM sync_meta ORDER BY key');

  setUp(() {
    syncFlags.resetForTest();
    syncFlags.fastFirstSync = true;
    db = LocalDb.open(':memory:');
    server = _Server();
    ctx = fresh();
  });
  tearDown(() {
    db.close();
    syncFlags.resetForTest();
  });

  test(
    'next pull starts at zero without old page key or pinned upper bound',
    () async {
      setMetaValue(db, cursorKey, '42');
      setMetaValue(db, pullResumeKey, '42|100|70|9');
      resetSyncReadPositions(db);
      await pullOnce(fresh());
      expect(server.positions.first, (
        lower: 0,
        pageTxid: null,
        pageSeq: 0,
        upto: null,
      ));
    },
  );

  test('local retirement is permanent, independent of the account epoch', () {
    final epoch = currentAccountEpoch;
    ctx.invalidate();
    ctx.invalidate();
    expect(ctx.isStaleEpoch, isTrue);
    expect(currentAccountEpoch, epoch);
    expect(fresh().isStaleEpoch, isFalse);
    bumpAccountEpoch();
    expect(ctx.isStaleEpoch, isTrue);
  });

  for (final bootstrap in [false, true]) {
    for (final failure in [false, true]) {
      test(
        'late ${bootstrap ? 'bootstrap' : 'pull'} ${failure ? 'error' : 'response'} after timeout/reset writes nothing',
        () async {
          server.gate = Completer<void>();
          server.fail = failure;
          final Future<Object?> old = bootstrap
              ? runWindowBootstrap(ctx)
              : pullOnce(ctx);
          await server.entered.future;
          // انتهاء المهلة لا يلغي الرد الأصلي المتأخر.
          await expectLater(
            old.timeout(Duration.zero),
            throwsA(isA<TimeoutException>()),
          );
          ctx.invalidate();
          await SyncEngine(ctx).stopEngine();
          resetSyncReadPositions(db);
          final before = meta();
          server.gate!.complete();
          if (failure && !bootstrap) {
            await expectLater(old, throwsStateError);
          } else {
            await old;
          }
          expect(db.query('SELECT * FROM records'), isEmpty);
          expect(
            meta(),
            before,
            reason:
                'No old horizon, cursor, resume, floor, failure counter or marker writes',
          );
        },
      );
    }
  }

  test(
    'retired engine rejects new forced cycles without network or bookkeeping',
    () async {
      final engine = SyncEngine(ctx);
      ctx.invalidate();
      final before = meta();
      final result = await engine.syncNow();
      await engine.stopEngine();
      expect(result.status, 'stopped');
      expect(server.positions, isEmpty);
      expect(server.windows, 0);
      expect(meta(), before);
    },
  );

  test(
    'queued forced cycle cannot restart retired context after stop',
    () async {
      setMetaValue(db, cursorKey, '42');
      server.gate = Completer<void>();
      final engine = SyncEngine(ctx);
      final running = engine.syncNow();
      await server.entered.future;
      final queued = engine.syncNow();
      ctx.invalidate();
      final stopping = engine.stopEngine();
      server.gate!.complete();
      await stopping;
      await running;
      final result = await queued;
      expect(result.status, 'stopped');
      expect(server.positions, hasLength(1));
      expect(getMetaValue(db, lastSyncKey), isNull);
      expect(db.query('SELECT * FROM records'), isEmpty);
    },
  );

  test(
    'queued forced caller checks local retirement even without a generation change',
    () async {
      setMetaValue(db, cursorKey, '42');
      server.gate = Completer<void>();
      final engine = SyncEngine(ctx);
      final running = engine.syncNow();
      await server.entered.future;
      final queued = engine.syncNow();
      ctx.invalidate();
      server.gate!.complete();
      await running;
      expect((await queued).status, 'stopped');
      expect(server.positions, hasLength(1));
      expect(getMetaValue(db, lastSyncKey), isNull);
      await engine.stopEngine();
    },
  );

  testWidgets(
    'engine timeout releases stop but late underlying response cannot undo reset',
    (tester) async {
      final delayed = _Server()..gate = Completer<void>();
      final retired = SyncContext(
        db: db,
        repos: Repositories(db),
        transport: delayed,
      );
      setMetaValue(db, cursorKey, '42');
      final engine = SyncEngine(retired);
      final running = engine.syncNow();
      await tester.pump();
      expect(delayed.entered.isCompleted, isTrue);
      final queued = engine.syncNow();
      retired.invalidate();
      final stopping = engine.stopEngine();
      await tester.pump(const Duration(milliseconds: cycleTimeoutMs + 1));
      await stopping;
      expect((await running).status, 'stopped');
      expect((await queued).status, 'stopped');
      resetSyncReadPositions(db);
      final before = meta();
      delayed.gate!.complete();
      await tester.pump();
      expect(meta(), before);
      expect(db.query('SELECT * FROM records'), isEmpty);
      expect(delayed.positions, hasLength(1));
    },
  );

  test(
    'fastFirstSync explicitly enabled: replay bypasses window and completes hot data only',
    () async {
      setMetaValue(db, windowFloorKey, '2026-12');
      setMetaValue(db, fileCodeFloorKey, '888');
      setMetaValue(db, 'clinical.evicted.v1', '["records|2020-01"]');
      resetSyncReadPositions(db);
      final engine = SyncEngine(fresh());
      final result = await engine.syncNow();
      await engine.stopEngine();
      expect(result.ok, isTrue);
      expect(server.windows, 0);
      expect(server.positions.first.lower, 0);
      expect(db.query('SELECT * FROM records'), hasLength(1));
      expect(isHotReplayPending(db), isFalse);
      expect(getMetaValue(db, hotReplayKey), isNull);
      expect(getMetaValue(db, cursorKey), '10000');
      expect(getMetaValue(db, pullResumeKey), '');
      expect(getMetaValue(db, windowFloorKey), '2026-12');
      expect(getMetaValue(db, fileCodeFloorKey), '888');
      expect(getMetaValue(db, 'clinical.evicted.v1'), '["records|2020-01"]');
      expect(
        moneyCoverage(fresh(), server, (
          first: '2020-01',
          last: '2020-01',
        )).covered,
        isFalse,
      );
    },
  );

  test('replay intent survives offline and transport failure', () async {
    resetSyncReadPositions(db);
    ctx.isOnline = () => false;
    final engine = SyncEngine(ctx);
    expect((await engine.syncNow()).status, 'offline');
    expect(isHotReplayPending(db), isTrue);
    ctx.isOnline = () => true;
    server.fail = true;
    expect((await engine.syncNow()).status, 'error');
    await engine.stopEngine();
    expect(server.windows, 0);
    expect(isHotReplayPending(db), isTrue);
  });

  test('replay budget yield retains intent until all pages merged', () async {
    resetSyncReadPositions(db);
    server.pageRows = List.generate(pageSize + 1, (i) => _row(i + 1));
    final partial = await pullOnce(fresh(), maxPages: 1);
    expect(partial.hasMore, isTrue);
    expect(isHotReplayPending(db), isTrue);
    expect(getMetaValue(db, cursorKey), isNull);
    await pullOnce(fresh());
    expect(isHotReplayPending(db), isFalse);
    expect(getMetaValue(db, cursorKey), '10000');
    expect(db.query('SELECT id FROM records'), hasLength(pageSize + 1));
  });

  test(
    'rejected merge salvages good rows but retains replay and durable positions',
    () async {
      resetSyncReadPositions(db);
      db.execute(
        '''CREATE TEMP TRIGGER reject_row BEFORE INSERT ON records
      WHEN NEW.id = 'row-2' BEGIN SELECT RAISE(ABORT, 'synthetic rejection'); END''',
      );
      server.pageRows = [_row(1), _row(2), _row(3)];
      await expectLater(
        pullOnce(fresh()),
        throwsA(isA<IncompleteMergePageException>()),
      );
      expect(db.query('SELECT id FROM records'), hasLength(2));
      expect(isHotReplayPending(db), isTrue);
      expect(getMetaValue(db, cursorKey), isNull);
      expect(getMetaValue(db, pullResumeKey), isNull);
    },
  );

  for (final rejectedKey in [cursorKey, pullResumeKey, hotReplayKey]) {
    test(
      'terminal completion rejects $rejectedKey atomically, preserving replay',
      () async {
        resetSyncReadPositions(db);
        server.pageRows = [];
        final event = rejectedKey == hotReplayKey ? 'DELETE' : 'INSERT';
        final ref = event == 'DELETE' ? 'OLD' : 'NEW';
        db.execute(
          '''CREATE TEMP TRIGGER reject_completion BEFORE $event ON sync_meta
        WHEN $ref.key = '$rejectedKey'
        BEGIN SELECT RAISE(ABORT, 'synthetic completion rejection'); END''',
        );
        await expectLater(pullOnce(fresh()), throwsA(isA<Exception>()));
        expect(isHotReplayPending(db), isTrue);
        expect(getMetaValue(db, cursorKey), isNull);
        expect(getMetaValue(db, pullResumeKey), isNull);
      },
    );
  }

  group('repair button with real providers and SQLite', () {
    late Directory dir;
    late ProviderContainer container;
    late _StoppingEngine oldEngine;
    late SyncContext oldContext;
    late _ProbeFailure probe;
    final engines = <_StoppingEngine>[];

    setUp(() {
      engines.clear();
      dir = Directory.systemTemp.createTempSync('phase2_gate_recovery_');
      probe = _ProbeFailure();
      container = ProviderContainer(
        overrides: [
          dbDirProvider.overrideWithValue(dir.path),
          localDbProvider.overrideWithValue(db),
          authProvider.overrideWith(_Auth.new),
          transportProvider.overrideWithValue(probe),
          syncEngineProvider.overrideWith((ref) {
            final engine = _StoppingEngine(ref.watch(syncContextProvider));
            engines.add(engine);
            return engine;
          }),
        ],
      );
      oldContext = container.read(syncContextProvider);
      oldEngine = container.read(syncEngineProvider) as _StoppingEngine;
      setMetaValue(db, cursorKey, '42');
      setMetaValue(db, pullResumeKey, '42|100|70|9');
    });
    tearDown(() {
      for (final engine in engines) {
        if (!engine.stopped.isCompleted) engine.stopped.complete();
      }
      container.dispose();
      dir.deleteSync(recursive: true);
    });

    Future<void> mount(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1100, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildAppTheme(),
            home: const PostLoginGate(),
          ),
        ),
      );
      for (var i = 0; i < 15; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.byKey(const Key('gate-verify-repair')), findsOneWidget);
    }

    testWidgets('repair continues after a retired network request times out',
        (tester) async {
      await mount(tester);
      probe.response = Completer<Map<String, Object?>>();
      await tester.tap(find.byKey(const Key('gate-verify-repair')));
      await tester.pump();
      expect(oldContext.isStaleEpoch, isTrue);
      await tester.pump(const Duration(seconds: 11));
      await tester.pump();
      expect(getMetaValue(db, cursorKey), isNull);
      expect(isHotReplayPending(db), isTrue);
      expect(container.read(syncContextProvider), isNot(same(oldContext)));
      expect(oldEngine.stopped.isCompleted, isFalse);
      oldEngine.stopped.complete();
      probe.response!.complete({'configured': false});
      await tester.pump();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets(
      'repair retires before stop; replaces only after reset and keeps preparation busy',
      (tester) async {
        await mount(tester);
        expect(container.read(authProvider), isA<SignedIn>());
        final epoch = currentAccountEpoch;
        probe.response = Completer<Map<String, Object?>>();
        final repairAgain = tester
            .widget<OutlinedButton>(find.byKey(const Key('gate-verify-repair')))
            .onPressed!;
        await tester.tap(find.byKey(const Key('gate-verify-repair')));
        await tester.pump();
        expect(oldContext.isStaleEpoch, isTrue);
        expect(oldEngine.stopping.isCompleted, isTrue);
        expect(
          getMetaValue(db, cursorKey),
          '42',
          reason: 'Still awaiting stop',
        );
        expect(
          identical(container.read(syncContextProvider), oldContext),
          isTrue,
        );
        oldEngine.stopped.complete();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(
          (container.read(authProvider) as SignedIn).user.uid,
          'account-A',
        );
        expect(identical(container.read(localDbProvider), db), isTrue);
        expect(currentAccountEpoch, epoch);
        expect(getMetaValue(db, cursorKey), isNull);
        expect(isHotReplayPending(db), isTrue);
        expect(
          identical(container.read(syncContextProvider), oldContext),
          isFalse,
        );
        expect(container.read(syncContextProvider).isStaleEpoch, isFalse);
        final replacement = container.read(syncEngineProvider);
        expect(identical(replacement, oldEngine), isFalse);
        expect(identical(replacement.coreReady, oldEngine.coreReady), isFalse);
        expect(
          identical(replacement.ctx, container.read(syncContextProvider)),
          isTrue,
        );
        repairAgain();
        await tester.pump();
        expect(
          replacement.ctx.isStaleEpoch,
          isFalse,
          reason: 'Repair remains busy throughout the awaited preparation',
        );
        expect((replacement as _StoppingEngine).stopCalls, 0);
        probe.response!.complete({'configured': false});
        await tester.pump();
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'repair button replays server settings through replacement engine from zero',
      (tester) async {
        await mount(tester);
        probe.response = Completer<Map<String, Object?>>();
        probe.pageRows = [
          for (final (i, id, value) in <(int, String, Object)>[
            (1, 'cfg:s:centerName', 'synthetic center'),
            (2, 'cfg:l:clinics:synthetic', 'synthetic clinic'),
          ])
            PullRow(
              entity: 'settings',
              id: id,
              payload: {
                'id': id,
                'value': {'v': value},
              },
              hlc: '1700000000000:$i:server',
              deleted: false,
              serverSeq: i,
              txid: i,
            ),
        ];
        await tester.tap(find.byKey(const Key('gate-verify-repair')));
        await tester.pump();
        oldEngine.stopped.complete();
        await tester.pump();
        expect(isHotReplayPending(db), isTrue);
        probe.response!.complete({
          'configured': true,
          'center_name': 'synthetic center',
          'clinic_count': 1,
        });
        await tester.pump(const Duration(milliseconds: 100));
        expect(probe.windows, 0);
        expect(probe.positions, isNotEmpty);
        expect(probe.positions.first, (
          lower: 0,
          pageTxid: null,
          pageSeq: 0,
          upto: null,
        ));
        expect(getMetaValue(db, cursorKey), '10000');
        expect(isHotReplayPending(db), isFalse);
        expect(db.query('SELECT id FROM settings'), hasLength(2));
        expect(
          container
              .read(reposProvider)
              .settings
              .assembledConfig()['centerName'],
          'synthetic center',
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        // The shell started the real connectivity timer in this externally
        // owned container. Dispose it while the test clock is still alive.
        container.invalidate(networkStatusProvider);
        await tester.pump(const Duration(milliseconds: 250));
      },
    );

    for (final changed in ['uid', 'epoch', 'db']) {
      testWidgets(
        'account/identity change ($changed) during stop never resets selected account',
        (tester) async {
          await mount(tester);
          await tester.tap(find.byKey(const Key('gate-verify-repair')));
          await tester.pump();
          expect(oldEngine.stopping.isCompleted, isTrue);
          final otherDb = LocalDb.open(':memory:');
          addTearDown(otherDb.close);
          setMetaValue(otherDb, cursorKey, '999');
          if (changed == 'uid') {
            (container.read(authProvider.notifier) as _Auth).selectOther();
          } else if (changed == 'epoch') {
            bumpAccountEpoch();
          } else {
            container.updateOverrides([
              dbDirProvider.overrideWithValue(dir.path),
              localDbProvider.overrideWithValue(otherDb),
              authProvider.overrideWith(_Auth.new),
              transportProvider.overrideWithValue(probe),
              syncEngineProvider.overrideWith((ref) {
                final engine = _StoppingEngine(ref.watch(syncContextProvider));
                engines.add(engine);
                return engine;
              }),
            ]);
          }
          oldEngine.stopped.complete();
          await tester.pump();
          expect(getMetaValue(db, cursorKey), '42');
          expect(getMetaValue(otherDb, cursorKey), '999');
          expect(getMetaValue(db, hotReplayKey), isNull);
          expect(getMetaValue(otherDb, hotReplayKey), isNull);
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox());
        },
      );
    }

    testWidgets(
      'reset failure is visible, positions survive, same account gets fresh context',
      (tester) async {
        db.execute(
          '''CREATE TEMP TRIGGER reject_gate_reset BEFORE DELETE ON sync_meta
        WHEN OLD.key = '$pullResumeKey'
        BEGIN SELECT RAISE(ABORT, 'synthetic gate reset rejection'); END''',
        );
        await mount(tester);
        await tester.tap(find.byKey(const Key('gate-verify-repair')));
        await tester.pump();
        oldEngine.stopped.complete();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(getMetaValue(db, cursorKey), '42');
        expect(getMetaValue(db, pullResumeKey), '42|100|70|9');
        expect(getMetaValue(db, hotReplayKey), isNull);
        expect(oldContext.isStaleEpoch, isTrue);
        expect(
          identical(container.read(syncContextProvider), oldContext),
          isFalse,
        );
        expect(container.read(syncContextProvider).isStaleEpoch, isFalse);
        expect(find.textContaining('تعذّر إصلاح موضع القراءة'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );
  });
}
