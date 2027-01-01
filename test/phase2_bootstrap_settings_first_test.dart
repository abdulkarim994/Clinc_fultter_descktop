import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/data/cloud/membership_transport.dart';
import 'package:dental_clinic_flutter/data/cloud/supabase_transport.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/db_sync.dart';
import 'package:dental_clinic_flutter/data/sync/engine.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart';
import 'package:dental_clinic_flutter/data/sync/pull.dart';
import 'package:dental_clinic_flutter/data/sync/space_maintenance.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:dental_clinic_flutter/data/sync/window_bootstrap.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

const _highWater = 10000;
const _settingsDelay = Duration(milliseconds: 15);
const _patientDelay = Duration(milliseconds: 150);
final _now = DateTime(2026, 12, 5);

PullRow _row(String entity, String id, int seq) => PullRow(
  entity: entity,
  id: id,
  payload: {
    'id': id,
    if (entity == 'settings')
      'value': {'v': id.endsWith('centerName') ? 'synthetic center' : 'LYD'}
    else
      'name': 'synthetic patient',
  },
  hlc: '1700000000000:$seq:server',
  deleted: false,
  serverSeq: seq,
  txid: seq,
);

typedef _Request = ({
  BootstrapCursor cursor,
  int? highWater,
  String since,
  String? apptSince,
  int limit,
});

class _Server extends FakeSyncServer {
  final requests = <_Request>[];
  bool blocked = false;
  bool unavailable = false;
  bool failSettings = false;
  int settingsCancellations = 0;
  final failures = <Object>[];
  bool revoked = false;
  bool floorOnPatient = false;
  int pulls = 0;
  final patientEntered = Completer<void>();
  final releasePatient = Completer<void>();
  final backgroundEntered = Completer<void>();
  final releaseBackground = Completer<void>();

  void release() {
    if (!releasePatient.isCompleted) releasePatient.complete();
    if (!releaseBackground.isCompleted) releaseBackground.complete();
  }

  @override
  Future<BootstrapWindowPage> bootstrapWindow({
    required String since,
    BootstrapCursor? after,
    int? highWater,
    int limit = 1000,
    String? apptSince,
  }) async {
    final cursor = after ?? const BootstrapCursor(phase: 0);
    final phase = cursor.phase;
    requests.add((
      cursor: cursor,
      highWater: highWater,
      since: since,
      apptSince: apptSince,
      limit: limit,
    ));
    if (revoked) throw const MembershipRevokedException();
    if (phase == 1 && cursor.a != null && failures.isNotEmpty) {
      throw failures.removeAt(0);
    }
    if (phase == 1 && cursor.a != null && settingsCancellations > 0) {
      settingsCancellations--;
      throw TransportException('statement timeout', statusCode: 500, code: '57014');
    }
    if (unavailable) {
      throw const BootstrapWindowUnavailable('synthetic missing');
    }
    if (phase == 1 && failSettings) {
      throw StateError('synthetic settings failure');
    }
    if (blocked && phase == 0) {
      if (!patientEntered.isCompleted) patientEntered.complete();
      await releasePatient.future;
      await Future<void>.delayed(_patientDelay);
    }
    if (blocked && phase == 1) {
      await Future<void>.delayed(_settingsDelay);
    }
    if (blocked && phase == 6) {
      backgroundEntered.complete();
      await releaseBackground.future;
    }
    final firstPage = cursor.a == null;
    final rows = switch (phase) {
      1 => [
        _row(
          'settings',
          firstPage ? 'cfg:s:centerName' : 'cfg:s:currency',
          firstPage ? 1 : 2,
        ),
      ],
      0 => [
        _row(
          'patients',
          firstPage ? 'patient-1' : 'patient-2',
          firstPage ? 3 : 4,
        ),
      ],
      _ => <PullRow>[],
    };
    final next = (phase == 0 || phase == 1) && firstPage
        ? BootstrapCursor(phase: phase, a: 'page-key', b: 'tie-breaker')
        : phase < 11
        ? BootstrapCursor(phase: phase + 1)
        : null;
    return BootstrapWindowPage(
      rows: rows,
      next: next,
      highWater: highWater == null ? _highWater : 99999,
      maxFileSeq: floorOnPatient
          ? (phase == 0 && firstPage ? 97 : null)
          : (highWater == null ? 97 : null),
    );
  }

  @override
  Future<PullPage> pullChanges({
    required int lower,
    int? pageTxid,
    required int pageSeq,
    int? upto,
    required int limit,
  }) async {
    pulls++;
    return PullPage(
      rows: lower == 0 ? [_row('patients', 'fallback-patient', 5)] : [],
      safe: _highWater,
    );
  }
}

void main() {
  late Directory tmp;
  late LocalDb db;
  late Repositories repos;
  late SyncContext ctx;
  late _Server server;

  bool settingsReady() {
    final config = repos.settings.get('app.config') as Map?;
    return config?['centerName'] == 'synthetic center' &&
        config?['currency'] == 'LYD';
  }

  void expectNoCompletion() {
    for (final key in [
      cursorKey,
      windowFloorKey,
      fileCodeFloorKey,
      pullResumeKey,
    ]) {
      expect(getMetaValue(db, key), isNull, reason: key);
    }
    expect(evictedIndex(db), isEmpty);
  }

  void reject(String table, String id) => db.execute('''
    CREATE TEMP TRIGGER reject_row BEFORE INSERT ON $table
    WHEN NEW.id = '$id'
    BEGIN SELECT RAISE(ABORT, 'synthetic rejection'); END
  ''');

  setUp(() {
    syncFlags.resetForTest();
    syncFlags.fastFirstSync = true;
    tmp = Directory(
      Platform.environment['TASK2_TEMP_ROOT'] ?? Directory.systemTemp.path,
    ).createTempSync('task2_');
    db = LocalDb.open(p.join(tmp.path, 'replica.db'));
    db.setOwnerUid('synthetic-owner');
    repos = Repositories(db);
    server = _Server();
    ctx = SyncContext(db: db, repos: repos, transport: server);
  });

  tearDown(() {
    server.release();
    db.close();
    tmp.deleteSync(recursive: true);
    syncFlags.resetForTest();
  });

  test('startup retries a cancelled page without moving the cursor', () async {
    setMetaValue(db, fastBootFailKey, '2');
    expect(await runWindowBootstrap(ctx), isNull);
    server.settingsCancellations = 2;
    final result = await SyncEngine(ctx).syncStartup(needsAccess: true);
    expect(result.ok, isTrue);
    final attempts = server.requests.where((r) => r.cursor.phase == 1).skip(1);
    expect(attempts.map((r) => r.limit), [2000, 1000, 500]);
    expect(attempts.map((r) => r.cursor.a), everyElement('page-key'));
    expect(attempts.map((r) => r.highWater), everyElement(_highWater));
    expect(settingsReady(), isTrue);
    expect(getMetaValue(db, fastBootFailKey), '0');
  });

  test('transient read retries one page at the same snapshot, never a full pull', () async {
    server.failures.add(TransportException('busy', statusCode: 503));
    expect(await runWindowBootstrap(ctx), 4);
    final retry = server.requests.take(3).skip(1);
    expect(retry.map((r) => r.highWater), [_highWater, _highWater]);
    expect(retry.map((r) => r.cursor.a), ['page-key', 'page-key']);
    expect(server.pulls, 0);
    expect(getMetaValue(db, cursorKey), '$_highWater');
  });

  for (final status in [401, 403, 503]) {
    test('HTTP $status stops fallback, interactive login bypasses background backoff', () async {
      final engine = SyncEngine(ctx);
      final tries = status == 503 ? 2 : 1;
      server.failures.addAll(List.filled(tries, TransportException('unavailable', statusCode: status)));
      expect((await engine.syncStartup(needsAccess: true)).ok, isFalse);
      expect(server.requests, hasLength(1 + tries));
      expect(server.pulls, 0);
      expect(getMetaValue(db, fastBootFailKey), isNull);
      expectNoCompletion();
      expect((await engine.syncStartup(needsAccess: true)).ok, isTrue);
      expect(getMetaValue(db, cursorKey), '$_highWater');
      expect(settingsReady(), isTrue);
    });
  }

  test('revoked access stops startup before any fallback pull', () async {
    server.revoked = true;
    final result = await SyncEngine(ctx).syncStartup(needsAccess: true);
    expect(result.status, 'revoked');
    expect(server.requests.length, 1);
    expect(server.pulls, 0);
    expectNoCompletion();
  });

  test('startup with an existing cursor confirms access before normal pull', () async {
    setMetaValue(db, cursorKey, '43');
    final engine = SyncEngine(ctx);
    var readyBeforePull = false;
    engine.statusListeners.add((status) {
      if (ctx.startupAccessReady && server.pulls == 0 && settingsReady()) {
        readyBeforePull = true;
      }
    });
    final cycle = await engine.syncStartup(needsAccess: true);
    expect(cycle.ok, isTrue);
    expect(readyBeforePull, isTrue);
    expect(server.requests.map((r) => r.cursor.phase), [1, 1, 2]);
    expect(server.pulls, greaterThan(0));
    await engine.syncNow();
    expect(server.requests, hasLength(3));
  });

  test('access recovery reads only settings and staff, preserving resume', () async {
    setMetaValue(db, cursorKey, '43');
    setMetaValue(db, pullResumeKey, 'pending');
    expect(await recoverStartupAccess(ctx), isTrue);
    expect(settingsReady(), isTrue);
    expect(server.requests.map((r) => r.cursor.phase), [1, 1, 2]);
    expect(getMetaValue(db, cursorKey), '43');
    expect(getMetaValue(db, pullResumeKey), 'pending');
    expect(getMetaValue(db, windowFloorKey), isNull);
  });

  test('failed access recovery cannot certify clinical coverage', () async {
    server.failSettings = true;
    expect(await recoverStartupAccess(ctx), isFalse);
    expectNoCompletion();
    expect(ctx.startupAccessReady, isFalse);
  });

  test(
    'settings merge before blocked multipage patients; completion waits for background',
    () async {
      server.blocked = true;
      final progress = <BootstrapProgress>[];
      final watch = Stopwatch()..start();
      int? settingsReadyMs;
      var finished = false;
      final pending =
          runWindowBootstrap(
            ctx,
            now: _now,
            onProgress: (event) {
              progress.add(event);
              if (settingsReady()) {
                settingsReadyMs ??= watch.elapsedMilliseconds;
              }
            },
          ).then((result) {
            finished = true;
            return result;
          });
      await server.patientEntered.future;
      expect(ctx.startupAccessReady, isTrue);
      final readyBeforePatients = settingsReady();
      final settingsRequestsBeforePatients = server.requests
          .where((r) => r.cursor.phase == 1)
          .length;
      expectNoCompletion();
      server.releasePatient.complete();
      await server.backgroundEntered.future;
      final backgroundPending = !finished;
      final cursorBeforeBackgroundCompletion = getMetaValue(db, cursorKey);
      expectNoCompletion();
      final coreProgress = progress.where((p) => p.coreReady).first;
      expect(coreProgress.stage, 1);
      expect(coreProgress.done, isFalse);
      expect(coreProgress.rows, 4);
      expect(coreProgress.pages, 10);
      expect(coreProgress.monthsDone, 2);
      expect(progress.where((p) => p.done), isEmpty);
      server.releaseBackground.complete();
      final result = await pending;
      watch.stop();

      // قياسٌ اصطناعي اختياري؛ لا سجلّ إنتاجي ولا وعدٌ بسرعة جهازٍ حقيقي.
      final timingPath = Platform.environment['TASK2_TIMING_LOG'];
      if (timingPath != null) {
        final timing = jsonEncode({
          'settings_page_delay_ms': _settingsDelay.inMilliseconds,
          'patient_page_delay_ms': _patientDelay.inMilliseconds,
          'settings_pages': 2,
          'patient_pages': 2,
          'settings_ready_ms': settingsReadyMs,
          'total_ms': watch.elapsedMilliseconds,
          'settings_ready_before_blocked_patients': readyBeforePatients,
          'settings_requests_before_patients': settingsRequestsBeforePatients,
          'background_pending_at_core': backgroundPending,
          'cursor_before_background_completion':
              cursorBeforeBackgroundCompletion,
          'phases': server.requests.map((r) => r.cursor.phase).toList(),
        });
        File(timingPath).writeAsStringSync('$timing\n', encoding: utf8);
      }

      expect(
        readyBeforePatients,
        isTrue,
        reason:
            'Settings must be merged while the first patient page is blocked',
      );
      expect(settingsRequestsBeforePatients, 2);
      expect(backgroundPending, isTrue);
      expect(result, 4);
      expect(server.requests.map((r) => r.cursor.phase), [
        1,
        1,
        2,
        0,
        0,
        3,
        4,
        5,
        7,
        8,
        6,
        9,
        10,
        11,
      ]);
      expect(server.requests.first.highWater, isNull);
      expect(
        server.requests.skip(1).map((r) => r.highWater),
        everyElement(_highWater),
      );
      for (final phase in [0, 1]) {
        final second = server.requests
            .where((r) => r.cursor.phase == phase)
            .last
            .cursor;
        expect(second.a, 'page-key');
        expect(second.b, 'tie-breaker');
      }
      expect(server.requests.map((r) => r.since), everyElement('2026-11-01'));
      expect(
        server.requests.map((r) => r.apptSince),
        everyElement('2026-11-01'),
      );
      for (final r in server.requests) {
        final background = r.cursor.phase == 6 || r.cursor.phase >= 9;
        expect(r.limit, background ? 400 : kBootstrapPageSize);
      }
      expect(getMetaValue(db, cursorKey), '$_highWater');
      expect(getMetaValue(db, fileCodeFloorKey), '97');
      expect(getMetaValue(db, windowFloorKey), '2026-11');
      expect(getMetaValue(db, fastBootFailKey), '0');
      expect(evictedIndex(db), isNotEmpty);
      expect(progress.last.done, isTrue);
      expect(progress.last.coreReady, isTrue);
      expect(
        progress.where((p) => p.stage == 2).every((p) => p.coreReady),
        isTrue,
      );
    },
  );

  for (final oldFloor in [null, '120']) {
    test(
      'patient-only file-floor metadata remains supported (old=$oldFloor)',
      () async {
        server.floorOnPatient = true;
        if (oldFloor != null) setMetaValue(db, fileCodeFloorKey, oldFloor);
        expect(await runWindowBootstrap(ctx, now: _now), 4);
        expect(getMetaValue(db, fileCodeFloorKey), oldFloor ?? '97');
        expect(getMetaValue(db, cursorKey), '$_highWater');
      },
    );
  }

  for (final mergeFailure in [false, true]) {
    test(
      'settings failure stops before patients (merge=$mergeFailure)',
      () async {
        if (mergeFailure) {
          reject('settings', 'cfg:s:currency');
        } else {
          server.failSettings = true;
        }
        final progress = <BootstrapProgress>[];
        expect(
          await runWindowBootstrap(ctx, now: _now, onProgress: progress.add),
          isNull,
        );
        expectNoCompletion();
        expect(getMetaValue(db, fastBootFailKey), '1');
        expect(
          server.requests.map((r) => r.cursor.phase),
          mergeFailure ? [1, 1] : [1],
        );
        expect(db.query('SELECT id FROM patients'), isEmpty);
        expect(progress.any((p) => p.coreReady || p.done), isFalse);
      },
    );
  }

  test(
    'patient merge failure retains settings and salvaged rows without certifying completion',
    () async {
      reject('patients', 'patient-2');
      final progress = <BootstrapProgress>[];
      expect(
        await runWindowBootstrap(ctx, now: _now, onProgress: progress.add),
        isNull,
      );
      expectNoCompletion();
      expect(getMetaValue(db, fastBootFailKey), '1');
      expect(settingsReady(), isTrue);
      expect(repos.patients.getById('patient-1'), isNotNull);
      expect(repos.patients.getById('patient-2'), isNull);
      expect(server.requests.map((r) => r.cursor.phase), [1, 1, 2, 0, 0]);
      expect(progress.any((p) => p.coreReady || p.done), isFalse);
      db.execute('DROP TRIGGER reject_row');
      expect(await runWindowBootstrap(ctx, now: _now), 4);
      expect(getMetaValue(db, cursorKey), '$_highWater');
      expect(getMetaValue(db, fileCodeFloorKey), '97');
      expect(getMetaValue(db, fastBootFailKey), '0');
    },
  );

  test(
    'unsupported settings-first RPC falls back to ordinary pull and is remembered',
    () async {
      server.unavailable = true;
      expect(await runWindowBootstrap(ctx, now: _now), isNull);
      expectNoCompletion();
      expect(getMetaValue(db, fastBootFailKey), isNull);
      final engine = SyncEngine(ctx);
      final cycle = await engine.runCycle('task2-fallback');
      expect(cycle.ok, isTrue);
      expect(server.requests.map((r) => r.cursor.phase), [1]);
      expect(server.pulls, greaterThan(0));
      expect(repos.patients.getById('fallback-patient'), isNotNull);
      expect(getMetaValue(db, cursorKey), '$_highWater');
      expect(getMetaValue(db, windowFloorKey), isNull);
      expect(getMetaValue(db, fileCodeFloorKey), isNull);
      expect(evictedIndex(db), isEmpty);
    },
  );
}
