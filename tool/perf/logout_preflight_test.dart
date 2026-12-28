// Run with flutter test --no-pub -r expanded tool/perf/logout_preflight_test.dart.
// Measure preflight independently from complete local account logout.
import 'dart:io';
import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/sync/db_sync.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:dental_clinic_flutter/data/sync/pull.dart' show cursorKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class CountedServer extends FakeSyncServer {
  int pulls = 0, pushes = 0;
  @override
  Future<List<ApplyAck>> applyChanges(List<WireOp> ops) {
    pushes++;
    return super.applyChanges(ops);
  }

  @override
  Future<PullPage> pullChanges({
    required int lower,
    int? pageTxid,
    required int pageSeq,
    int? upto,
    required int limit,
  }) {
    pulls++;
    return super.pullChanges(
      lower: lower,
      pageTxid: pageTxid,
      pageSeq: pageSeq,
      upto: upto,
      limit: limit,
    );
  }
}

void main() {
  test('clean sign-out preflight benchmark', () async {
    final dir = Directory.systemTemp.createTempSync('clean_signout_');
    final db = LocalDb.open(':memory:');
    final server = CountedServer();
    final c = ProviderContainer(
      overrides: [
        dbDirProvider.overrideWithValue(dir.path),
        localDbProvider.overrideWithValue(db),
        accountPendingGateProvider.overrideWithValue(true),
        transportProvider.overrideWithValue(server),
      ],
    );
    addTearDown(() async {
      await c.read(syncEngineProvider).stopEngine();
      c.dispose();
      db.close();
      dir.deleteSync(recursive: true);
    });
    const email = 'bench@example.invalid';
    await c.read(authServiceProvider).register(email, 'synthetic12');
    final auth = c.read(authProvider.notifier);
    await auth.login(email, 'synthetic12', true);
    db.execute(
      """WITH RECURSIVE ids(x) AS (VALUES(1) UNION ALL SELECT x+1 FROM ids WHERE x<5000)
      INSERT INTO patients(id,name,file_code,data,owner_uid,_dirty)
      SELECT 'p'||x,'مريض '||x,'code'||x,'{}',?,0 FROM ids""",
      [db.getOwnerUid()],
    );
    db.execute(
      """WITH RECURSIVE ids(x) AS (VALUES(1) UNION ALL SELECT x+1 FROM ids WHERE x<30000)
      INSERT INTO records(id,patient_name,date,amount,data,owner_uid,_dirty)
      SELECT 'r'||x,'مريض '||((x%5000)+1),'2026-01-10',250,'{}',?,0 FROM ids""",
      [db.getOwnerUid()],
    );
    setMetaValue(db, cursorKey, '1');
    for (var i = 0; i < 3; i++) {
      expect((await auth.syncThenCountPending()).isClean, true);
    }
    server.pulls = 0;
    server.pushes = 0;
    final us = <int>[];
    for (var i = 0; i < 30; i++) {
      final watch = Stopwatch()..start();
      final result = await auth.syncThenCountPending();
      us.add(watch.elapsedMicroseconds);
      expect(result.isClean, true);
    }
    us.sort();
    stdout.writeln(
      'PREFLIGHT median_us=${(us[14] + us[15]) / 2} p95_us=${us[28]} n=${us.length} pulls=${server.pulls} pushes=${server.pushes}',
    );
    expect(db.queryFirst('SELECT count(*) n FROM records')!['n'], 30000);
    expect(db.queryFirst('SELECT count(*) n FROM patients')!['n'], 5000);
    c.read(onlineProvider.notifier).state = false;
    db.execute("UPDATE records SET _dirty=1 WHERE id='r1'");
    final blocked = <int>[];
    for (var i = 0; i < 30; i++) {
      final sw = Stopwatch()..start();
      final pending = await auth.syncThenCountPending();
      final gate = await auth.logoutAndWipe();
      blocked.add(sw.elapsedMicroseconds);
      expect(pending.isClean, isFalse);
      expect(gate.isClean, isFalse);
      expect(c.read(authProvider), isA<SignedIn>());
      expect(
        db.queryFirst("SELECT _dirty FROM records WHERE id='r1'")!['_dirty'],
        1,
      );
    }
    blocked.sort();
    stdout.writeln(
      'BLOCKED median_us=${(blocked[14] + blocked[15]) / 2} p95_us=${blocked[28]} n=30',
    );
  });

  test('complete sign-out with a clean queue on a temporary device', () async {
    final times = <int>[];
    for (int i = 0; i < 30; i++) {
      final dir = Directory.systemTemp.createTempSync('phase4_clean_device_');
      final c = ProviderContainer(
        overrides: [
          dbDirProvider.overrideWithValue(dir.path),
          accountPendingGateProvider.overrideWithValue(true),
        ],
      );
      try {
        const email = 'clean@example.invalid';
        await c.read(authServiceProvider).register(email, 'synthetic12');
        final auth = c.read(authProvider.notifier);
        await auth.login(email, 'synthetic12', true);
        final db = c.read(localDbProvider);
        db.execute(
          '''WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<5000)
          INSERT INTO patients(id,name,file_code,data,owner_uid,_dirty)
          SELECT 'p'||i,'مريض '||i,'code'||i,'{}',?,0 FROM n''',
          [db.getOwnerUid()],
        );
        final sw = Stopwatch()..start();
        final queue = await auth.syncThenCountPending();
        final gate = await auth.logoutAndWipe();
        times.add(sw.elapsedMicroseconds);
        expect(queue.isClean && gate.isClean, true);
        expect(c.read(authProvider), isA<SignedOut>());
        expect(db.queryFirst('SELECT count(*) n FROM patients')!['n'], 0);
      } finally {
        c.dispose();
        dir.deleteSync(recursive: true);
      }
    }
    times.sort();
    stdout.writeln(
      'CLEAN median_us=${(times[14] + times[15]) / 2} p95_us=${times[28]} n=30',
    );
  }, timeout: const Timeout(Duration(minutes: 8)));
}
