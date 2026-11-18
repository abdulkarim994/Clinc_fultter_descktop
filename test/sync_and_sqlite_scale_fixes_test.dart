/// ============================================================================
///  Regression suite for SQLite/SQLCipher scale fixes, AppLifecycleHub,
///  Worker Isolate DB helper, and Sync Engine correctness fixes.
/// ============================================================================
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/core/lifecycle/app_lifecycle_hub.dart';
import 'package:dental_clinic_flutter/core/utils/ar_normalize.dart';
import 'package:dental_clinic_flutter/data/db/bootstrap.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/db/migrations.dart';
import 'package:dental_clinic_flutter/data/db/patient_activity_sql.dart';
import 'package:dental_clinic_flutter/data/db/schema_sql.dart';
import 'package:dental_clinic_flutter/data/db/worker_db_isolate.dart';
import 'package:dental_clinic_flutter/data/net/network_status.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/db_sync.dart';
import 'package:dental_clinic_flutter/data/sync/engine.dart';
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart';
import 'package:dental_clinic_flutter/data/sync/merge/compaction.dart';
import 'package:dental_clinic_flutter/data/sync/merge/merge_engine.dart';
import 'package:dental_clinic_flutter/data/sync/merge/tombstones.dart';
import 'package:dental_clinic_flutter/data/sync/push.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sq;

import 'm164_sync_device.dart' show FakeServerBundle;
import 'perf/m222_counting_db.dart';

class _SpyMigrationDb implements MigrationDb {
  _SpyMigrationDb(this._inner);

  final SqliteMigrationShim _inner;
  final List<String> executedSql = <String>[];

  @override
  void exec(String sql) {
    executedSql.add(sql);
    _inner.exec(sql);
  }

  @override
  bool flagExists(String key) => _inner.flagExists(key);

  @override
  void setFlag(String key) => _inner.setFlag(key);

  @override
  int countUpTo(String table, int cap) => _inner.countUpTo(table, cap);

  @override
  int getUserVersion() => _inner.getUserVersion();

  @override
  bool triggerExists(String name) => _inner.triggerExists(name);
}

class _SlowTransport implements SyncTransport {
  _SlowTransport({required this.gate});

  final Completer<void> gate;
  bool pullCompleted = false;

  @override
  Future<List<ApplyAck>> applyChanges(List<WireOp> ops) async => const [];

  @override
  Future<PullPage> pullChanges({
    required int lower,
    int? pageTxid,
    required int pageSeq,
    int? upto,
    required int limit,
  }) async {
    await gate.future;
    pullCompleted = true;
    return PullPage(rows: const [], safe: lower + 1);
  }
}

class _FailingPushTransport implements SyncTransport {
  _FailingPushTransport(this.errorFactory);

  final Object Function() errorFactory;
  final List<List<WireOp>> batches = <List<WireOp>>[];

  @override
  Future<List<ApplyAck>> applyChanges(List<WireOp> ops) async {
    batches.add(ops);
    throw errorFactory();
  }

  @override
  Future<PullPage> pullChanges({
    required int lower,
    int? pageTxid,
    required int pageSeq,
    int? upto,
    required int limit,
  }) async =>
      PullPage(rows: const [], safe: lower);
}

class _CapturingPushTransport implements SyncTransport {
  final List<List<WireOp>> batches = <List<WireOp>>[];

  @override
  Future<List<ApplyAck>> applyChanges(List<WireOp> ops) async {
    batches.add(ops);
    return [
      for (final op in ops)
        ApplyAck(
          opId: op.opId,
          id: '${op.row['id']}',
          applied: true,
          appliedHlc: op.pushedHlc,
          serverSeq: 1,
        ),
    ];
  }

  @override
  Future<PullPage> pullChanges({
    required int lower,
    int? pageTxid,
    required int pageSeq,
    int? upto,
    required int limit,
  }) async =>
      PullPage(rows: const [], safe: lower);
}

void main() {
  test('1) patients_fts and patients_tri survive INSERT/UPDATE/DELETE and VACUUM',
      () {
    final tmp = Directory.systemTemp.createTempSync('scale_fts_vac_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final db = LocalDb.open(p.join(tmp.path, 'clinic.db'));
    addTearDown(db.close);

    // Insert decoy gaps + two real patients so VACUUM shifts SQLite rowids.
    for (var i = 0; i < 15; i++) {
      db.execute(
        'INSERT INTO patients (id, name, phone, _deleted) VALUES (?, ?, ?, 0)',
        ['gap_$i', 'مريض عابر $i', '09000000$i'],
      );
    }
    db.execute(
      'INSERT INTO patients (id, name, phone, _deleted) VALUES (?, ?, ?, 0)',
      ['pat_keep', 'سالم المنصور', '0911111111'],
    );
    db.execute(
      'INSERT INTO patients (id, name, phone, _deleted) VALUES (?, ?, ?, 0)',
      ['pat_edit', 'فاطمة الزهراء', '0922222222'],
    );

    // Verify phone-only update does NOT re-run FTS AU trigger (WHEN guard).
    final beforeFtsRid = db.queryFirst(
        "SELECT rowid AS rid FROM patients_fts WHERE pid = 'pat_keep'")!['rid'];
    db.execute(
      "UPDATE patients SET phone = '0933333333', file_code = 'F-42' "
      "WHERE id = 'pat_keep'",
    );
    final afterPhoneFtsRid = db.queryFirst(
        "SELECT rowid AS rid FROM patients_fts WHERE pid = 'pat_keep'")!['rid'];
    expect(afterPhoneFtsRid, beforeFtsRid);

    // Delete gap rows and run VACUUM to compact patients.rowid values.
    db.execute("DELETE FROM patients WHERE id LIKE 'gap_%'");
    db.execute('VACUUM');

    // Update & delete AFTER VACUUM must still cleanly update/remove FTS/tri by pid.
    db.execute(
      "UPDATE patients SET name = 'خالد الهادي' WHERE id = 'pat_edit'",
    );
    db.execute("DELETE FROM patients WHERE id = 'pat_keep'");

    final ftsKhaled = db.query(
      'SELECT pid FROM patients_fts WHERE norm MATCH ?',
      ['${arNorm('خالد')}*'],
    ).map((r) => '${r['pid']}');
    final ftsOldFatima = db.query(
      'SELECT pid FROM patients_fts WHERE norm MATCH ?',
      ['${arNorm('فاطمة')}*'],
    ).map((r) => '${r['pid']}');
    final ftsDeletedSalem = db.query(
      'SELECT pid FROM patients_fts WHERE norm MATCH ?',
      ['${arNorm('سالم')}*'],
    ).map((r) => '${r['pid']}');

    final triKhaled = db.query(
      'SELECT pid FROM patients_tri WHERE norm MATCH ?',
      ['"${arNorm('خالد')}"'],
    ).map((r) => '${r['pid']}');
    final triDeletedSalem = db.query(
      'SELECT pid FROM patients_tri WHERE norm MATCH ?',
      ['"${arNorm('سالم')}"'],
    ).map((r) => '${r['pid']}');

    expect(ftsKhaled, contains('pat_edit'));
    expect(ftsOldFatima, isEmpty);
    expect(ftsDeletedSalem, isEmpty);
    expect(triKhaled, contains('pat_edit'));
    expect(triDeletedSalem, isEmpty);
  });

  test('2) XraysRepository addXray/markUploaded/setName tick _hlc and sync across devices',
      () async {
    final bundle = FakeServerBundle();
    addTearDown(bundle.dispose);

    final a = bundle.a;
    final b = bundle.b;

    a.repos.xrays.addXray(
      'سالم',
      'xray_1',
      clinic: 'ع1',
      phone: '0911111111',
      name: 'صورة أولية',
    );
    final row1 = a.db.queryFirst('SELECT * FROM xrays WHERE id = ?', ['xray_1'])!;
    final hlc1 = '${row1['_hlc'] ?? ''}';
    expect(row1['_dirty'], 1);
    expect(hlc1, isNotEmpty);

    // Push initial xray, then markUploaded + setName must tick HLC forward so
    // server applies both changes and Device B receives them.
    await a.engine.runCycle('push1');
    final rowClean =
        a.db.queryFirst('SELECT * FROM xrays WHERE id = ?', ['xray_1'])!;
    expect(rowClean['_dirty'], 0);

    a.repos.xrays.markUploaded('xray_1', checksum: 'sha256-ok', bytes: 2048);
    final row2 = a.db.queryFirst('SELECT * FROM xrays WHERE id = ?', ['xray_1'])!;
    final hlc2 = '${row2['_hlc'] ?? ''}';
    expect(row2['_dirty'], 1);
    expect(defaultIsNewer(hlc2, hlc1), isTrue);

    a.repos.xrays.setName('xray_1', 'الأشعة النهائية');
    final row3 = a.db.queryFirst('SELECT * FROM xrays WHERE id = ?', ['xray_1'])!;
    final hlc3 = '${row3['_hlc'] ?? ''}';
    expect(row3['_dirty'], 1);
    expect(defaultIsNewer(hlc3, hlc2), isTrue);

    final pushRes = await a.engine.runCycle('push2');
    expect(pushRes.pushed, greaterThanOrEqualTo(1));

    await b.engine.runCycle('pull');
    final onB = b.repos.xrays.getById('xray_1')!;
    expect(onB['upload_status'], 'uploaded');
    expect(onB['checksum'], 'sha256-ok');
    expect(onB['name'], 'الأشعة النهائية');
    expect(onB['bytes'], 2048);
  });

  test('3) engine.dart preserves bootstrap merged count when pullOnce merges 0, and stopEngine awaits in-flight cycle',
      () async {
    final bundle = FakeServerBundle();
    addTearDown(bundle.dispose);

    // Seed data on Device A and push to server.
    final now = DateTime.now();
    final curDate =
        '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-01';
    bundle.a.repos.patients.upsertLocal({'id': 'p1', 'name': 'ليلى'});
    bundle.a.repos.records.upsertLocal({
      'id': 'r1',
      'name': 'ليلى',
      'date': curDate,
      'clinic': 'ع1',
      'payment': 'كاش',
      'amount': 50,
    });
    await bundle.a.engine.runCycle('seed');

    syncFlags.fastFirstSync = true;
    final projEvents = <ProjectionInfo>[];
    bundle.b.engine.projectionListeners.add(projEvents.add);

    final res = await bundle.b.engine.runCycle('boot');
    expect(res.ok, isTrue);
    expect(res.merged, greaterThan(0),
        reason: 'pullOnce merged=0 must not clobber bootstrap merged count');
    expect(projEvents.any((e) => e.merged > 0), isTrue);

    // In-flight cycle serialization on stopEngine() + pause/resume lifecycle hooks.
    final tmpStop = Directory.systemTemp.createTempSync('eng_stop_');
    addTearDown(() => tmpStop.deleteSync(recursive: true));
    final dbStop = LocalDb.open(p.join(tmpStop.path, 'stop.db'));
    addTearDown(dbStop.close);
    final gate = Completer<void>();
    final slow = _SlowTransport(gate: gate);
    final stopEng = SyncEngine(
      SyncContext(db: dbStop, repos: Repositories(dbStop), transport: slow),
    );
    stopEng.startEngine();
    stopEng.pauseByLifecycle();
    expect(stopEng.isPausedByLifecycle, isTrue);
    final cycle = stopEng.runCycle('manual');
    var stopped = false;
    final stopFuture = stopEng.stopEngine().then((_) => stopped = true);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(stopped, isFalse, reason: 'stopEngine waits for in-flight cycle');
    gate.complete();
    await stopFuture;
    await cycle;
    expect(stopped, isTrue);
    expect(slow.pullCompleted, isTrue);
  });

  test('4) SettingsRepository cache stays warm across patient/record writes and invalidates on settings writes',
      () {
    final tmp = Directory.systemTemp.createTempSync('settings_cache_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final raw = LocalDb.open(p.join(tmp.path, 'clinic.db'));
    addTearDown(raw.close);
    final counting = CountingDb(raw);
    final repos = Repositories(counting);

    repos.settings.set('cfg:s:clinicName', {'v': 'عيادة النور'});
    final first = repos.settings.assembledConfig();
    expect(first['clinicName'], 'عيادة النور');
    final stampAfterFirst = raw.cfgStamp;

    counting.reset();
    final second = repos.settings.assembledConfig();
    expect(second['clinicName'], 'عيادة النور');
    expect(counting.queries, 0,
        reason: 'Targeted table stamp needs zero SQL queries on cache hit');

    // Unrelated patient & record writes must NOT invalidate settings cache.
    repos.patients.upsertLocal({'id': 'p_new', 'name': 'سمير'});
    repos.records.upsertLocal({
      'id': 'rec_new',
      'name': 'سمير',
      'date': '2026-11-10',
      'clinic': 'ع1',
      'amount': 120,
    });
    counting.execute(
      "INSERT INTO patients (id, name, _deleted) VALUES ('p_raw', 'هند', 0)",
    );

    counting.reset();
    final third = repos.settings.assembledConfig();
    expect(third['clinicName'], 'عيادة النور');
    expect(raw.cfgStamp, stampAfterFirst);
    expect(counting.queries, 0);

    // Settings write via repository invalidates cache immediately.
    repos.settings.set('cfg:s:clinicName', {'v': 'عيادة الأمل'});
    expect(repos.settings.assembledConfig()['clinicName'], 'عيادة الأمل');
    expect(raw.cfgStamp, isNot(stampAfterFirst));

    // Raw SQL settings mutation (sync merge / wipe simulation) also invalidates.
    counting.execute(
      'UPDATE settings SET value = ? WHERE id = ?',
      [jsonEncode({'v': 'عيادة السلام'}), 'cfg:s:clinicName'],
    );
    expect(repos.settings.assembledConfig()['clinicName'], 'عيادة السلام');
  });

  test('5) worker_db_isolate executes concurrent encrypted WAL reads and activity rebuild',
      () async {
    final tmp = Directory.systemTemp.createTempSync('worker_iso_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final path = p.join(tmp.path, 'enc_wal.db');
    const key =
        '00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff';

    final mainDb = openBootstrappedDb(path, encryptionKey: key);
    addTearDown(mainDb.close);

    // Seed sample patient records while mainDb stays open.
    mainDb.execute(
      'INSERT INTO records (id, patient_name, date, amount, clinic, _deleted, data) '
      "VALUES ('w1', 'طارق', '2026-11-01', 150, 'ع1', 0, ?)",
      [jsonEncode({'name': 'طارق', 'clinic': 'ع1', 'amount': 150})],
    );
    mainDb.execute(
      'INSERT INTO records (id, patient_name, date, amount, clinic, _deleted, data) '
      "VALUES ('w2', 'طارق', '2026-11-02', 250, 'ع1', 0, ?)",
      [jsonEncode({'name': 'طارق', 'clinic': 'ع1', 'amount': 250})],
    );

    final agg = await runWithWorkerDb(path, key, (db) {
      final row = db.select(
        'SELECT COUNT(*) AS cnt, COALESCE(SUM(amount), 0) AS total '
        'FROM records WHERE _deleted = 0',
      ).first;
      return (cnt: row['cnt'] as int, total: (row['total'] as num).toDouble());
    });
    expect(agg.cnt, 2);
    expect(agg.total, 400.0);

    final rebuilt = await rebuildPatientActivityInWorker(path, key);
    expect(rebuilt, isTrue);

    // Main connection reads the worker-rebuilt patient_activity concurrently.
    final pa = mainDb.select(
      "SELECT creators FROM patient_activity WHERE clinic = 'ع1' AND name = 'طارق'",
    );
    expect(pa, isNotEmpty);
    expect(pa.first['creators'], 2);

    // Non-file paths must fail fast without spawning an isolate.
    expect(
      () => runWithWorkerDb(':memory:', null, (db) => 1),
      throwsArgumentError,
    );
    expect(await rebuildPatientActivityInWorker(':memory:', null), isFalse);
  });

  test('6) PRAGMA user_version >= 101 skips trigger drop/create on second boot',
      () {
    final tmp = Directory.systemTemp.createTempSync('user_ver_skip_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final path = p.join(tmp.path, 'boot.db');

    final rawDb = openBootstrappedDb(path);
    expect(rawDb.select('PRAGMA user_version').first.values.first,
        kLatestSchemaVersion);
    expect(dbVersion, kLatestSchemaVersion);
    rawDb.close();

    // Reopen and run runMigrations via spy shim on second boot.
    final reopened = sq.sqlite3.open(path);
    addTearDown(reopened.close);
    final spy = _SpyMigrationDb(SqliteMigrationShim(reopened));
    expect(spy.getUserVersion(), kLatestSchemaVersion);

    runMigrations(spy);

    final ddlOrTriggerOps = spy.executedSql.where((sql) {
      final up = sql.toUpperCase();
      return up.contains('DROP TRIGGER') ||
          up.contains('CREATE TRIGGER') ||
          up.contains('ALTER TABLE');
    }).toList();
    expect(ddlOrTriggerOps, isEmpty,
        reason: 'Boot with user_version >= 101 must skip DDL/trigger recreate');
  });

  test('7) AppLifecycleHub pauses NetworkStatus timers in background and resumes cleanly',
      () {
    fakeAsync((async) {
      final hub = AppLifecycleHub.forTest();
      final link = StreamController<bool>(sync: true);
      addTearDown(link.close);

      var probes = 0;
      final net = NetworkStatus(
        linkStream: link.stream,
        probe: () async {
          probes++;
          return true;
        },
        pingInterval: const Duration(seconds: 15),
        offlinePingInterval: const Duration(seconds: 5),
        lifecycle: hub,
      );
      addTearDown(net.dispose);

      net.start();
      async.elapse(const Duration(milliseconds: 10));
      expect(probes, 1, reason: 'Initial check runs in foreground');

      async.elapse(const Duration(seconds: 15));
      expect(probes, 2);

      var bgCallbacks = 0;
      var resumeCallbacks = 0;
      hub.addOnBackground(() => bgCallbacks++);
      hub.addOnResume(() => resumeCallbacks++);

      // Backgrounding pauses periodic pings completely.
      hub.handleLifecycleState(AppLifecycleState.paused);
      expect(hub.isForeground.value, isFalse);
      expect(bgCallbacks, 1);

      async.elapse(const Duration(minutes: 2));
      expect(probes, 2, reason: 'No probes scheduled while app is backgrounded');

      // Resuming triggers an immediate check and restarts periodic timer.
      hub.handleLifecycleState(AppLifecycleState.resumed);
      async.elapse(const Duration(milliseconds: 10));
      expect(hub.isForeground.value, isTrue);
      expect(resumeCallbacks, 1);
      expect(probes, 3, reason: 'Immediate check fires upon resume');

      async.elapse(const Duration(seconds: 15));
      expect(probes, 4, reason: 'Periodic timer resumed');
    });
  });

  test('8) Push transient 429 + 512KB byte budget, seq_horizon compaction, scalar _fmeta, and patient_activity TRIM',
      () async {
    final tmp = Directory.systemTemp.createTempSync('scale_sync_units_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final db = LocalDb.open(p.join(tmp.path, 'clinic.db'));
    addTearDown(db.close);
    final repos = Repositories(db);

    // (a) HTTP 429 is treated as transient — does not quarantine after 8 attempts.
    repos.patients.upsertLocal({'id': 'p429', 'name': 'نورة'});
    final failTransport =
        _FailingPushTransport(() => Exception('HTTP 429 Too Many Requests'));
    final failCtx = SyncContext(db: db, repos: repos, transport: failTransport);

    for (var i = 0; i < maxAttempts + 2; i++) {
      await expectLater(() => pushOnce(failCtx), throwsException);
    }
    expect(getMetaJson<List>(db, quarantineKey, const []), isEmpty);
    expect(getMetaJson<Map>(db, attemptsKey, const {}), isEmpty);

    // Clear dirty patient row before testing byte budget.
    db.execute("DELETE FROM patients WHERE id = 'p429'");

    // (b) 512 KB UTF-8 batch budget splits multi-op push cleanly.
    final bigNotes = 'ملاحظة_' * 45000; // multi-byte UTF-8 (~360KB per row)
    repos.patients.upsertLocal({'id': 'big1', 'name': 'م1', 'notes': bigNotes});
    repos.patients.upsertLocal({'id': 'big2', 'name': 'م2', 'notes': bigNotes});
    final capTransport = _CapturingPushTransport();
    final capCtx = SyncContext(db: db, repos: repos, transport: capTransport);
    final p1 = await pushOnce(capCtx);
    expect(p1.pushed, 1);
    expect(p1.hasMore, isTrue);
    final p2 = await pushOnce(capCtx);
    expect(p2.pushed, 1);
    expect(capTransport.batches.length, 2);

    // (c) Compaction horizon prefers sync.compaction.seq_horizon, ignoring cursor_txid horizon.
    setMetaValue(db, compactionHorizonKey, '999999');
    expect(getCompactionHorizon(capCtx), 0);
    setMetaValue(db, compactionSeqHorizonKey, '120');
    expect(getCompactionHorizon(capCtx), 120);
    // Explicit horizon override stays intact.
    final cr = runCompaction(capCtx, horizon: 500);
    expect(cr.horizon, 500);

    // (d) mergeNode scalar honors leafDecision (_fmeta) over row HLC.
    final mergedScalar = mergeNode(
      const MergeStrategy(kind: 'scalar'),
      'old',
      'localVal',
      'remoteVal',
      MergeCtx(
        localHlc: '100:0:A',
        remoteHlc: '900:0:B', // newer row HLC on remote
        isNewer: defaultIsNewer,
        localMeta: const {'notes': '950:0:A'}, // newer scalar _fmeta on local
        remoteMeta: const {'notes': '500:0:B'},
        path: const ['notes'],
      ),
    );
    expect(mergedScalar, 'localVal');

    // (e) patient_activity refreshStaleSql uses TRIM matching insert/rebuild grouping.
    expect(refreshStaleSql().first, contains('TRIM('));
  });
}
