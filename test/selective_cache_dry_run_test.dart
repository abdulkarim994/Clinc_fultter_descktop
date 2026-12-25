import 'dart:io';

import 'package:dental_clinic_flutter/data/db/active_patient_cache.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/sync/selective_cache_dry_run.dart';
import 'package:dental_clinic_flutter/data/sync/selective_cache_policy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tmp;
  late LocalDb db;
  late ActivePatientCache cache;
  late SelectiveCacheDryRun diagnostic;
  late ActiveCacheScope scope;
  late int calls;
  late CacheProofReader proof;
  late Set<CacheProtection>? runtime;
  final now = DateTime.utc(2026, 12, 25);
  final old = now.subtract(const Duration(days: 31)).millisecondsSinceEpoch;

  void activate({String clinic = 'A', String patient = 'p', int? atMs}) {
    db.transaction(() => cache.recordMutation(
      clinicId: clinic, patientId: patient, atMs: atMs ?? old,
    ));
  }

  void record({
    String id = 'r',
    String? clinic = 'A',
    String? owner = 'owner',
    int dirty = 0,
    int seq = 2,
    String data = '{}',
  }) => db.execute('''
    INSERT INTO records(id,patient_id,clinic_id,owner_uid,_dirty,_deleted,
      server_seq,_hlc,data)
    VALUES (?,'p',?,?,?,0,?,'h2',?)
  ''', [id,clinic,owner,dirty,seq,data]);

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('dry_run_test');
    db = LocalDb.open(p.join(tmp.path,'clinic.db'))..setOwnerUid('owner');
    cache = ActivePatientCache(db);
    db.execute('''
      INSERT INTO patients(id,name,patient_id,owner_uid,clinic_id,_dirty,
        _deleted,server_seq,_hlc,data)
      VALUES ('p','اختبار','p','owner','A',0,0,1,'h1','{}')
    ''');
    record();
    activate();
    runtime = {};
    calls = 0;
    proof = ({required owner, required clinic, required rows}) async => rows;
    diagnostic = SelectiveCacheDryRun(db,
      readProof: ({required owner, required clinic, required rows}) {
        calls++;
        return proof(owner: owner, clinic: clinic, rows: rows);
      },
      isOnline: () => true,
      isIdle: () => true,
      runtimeProtections: (_) => runtime,
    );
    scope = diagnostic.dueScopes(now).single;
  });

  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
  });

  test('old mutation due despite recent view; proof is never deletion permission', () async {
    cache.recordView(clinicId: 'A', patientId: 'p', atMs: now.millisecondsSinceEpoch);
    expect(diagnostic.dueScopes(now), [scope]);
    final report = await diagnostic.inspect(scope, now: now);
    expect(report.status, CacheDryRunStatus.exactRevisionsButIncompleteInventory);
    expect(report.rowCount, 2);
    expect(report.payloadBytes, 4);
    expect(report.protections, contains(CacheProtection.incompleteInventory));
    expect(report.mayEvict, isFalse);
    expect(calls, 1);
    expect(db.query('SELECT id FROM records'), hasLength(1));
    expect(cache.activity(clinicId: 'A', patientId: 'p')?['generation'],
        scope.generation);
  });

  test('configured retention, cadence and target override defaults', () {
    final custom = SelectiveCacheDryRun(db,
      readProof: proof,
      isOnline: () => true,
      isIdle: () => true,
      runtimeProtections: (_) => {},
      idleAge: const Duration(days: 60),
      checkInterval: const Duration(hours: 48),
      targetBytes: 100,
    );
    expect(custom.dueScopes(now), isEmpty);
    expect(custom.isDue(now, now.subtract(const Duration(hours: 24))), isFalse);
    expect(custom.isDue(now, now.subtract(const Duration(hours: 48))), isTrue);
    expect(custom.overTarget(150), 50);
  });

  test('young/view-only/other owner markers cannot enter dry run', () {
    activate(patient: 'new', atMs: now.millisecondsSinceEpoch);
    cache.recordView(clinicId: 'A', patientId: 'viewed');
    expect(diagnostic.dueScopes(now), [scope]);
    db.setOwnerUid('other');
    expect(diagnostic.dueScopes(now), isEmpty);
  });

  test('open, pinned, in-flight or unknown host state blocks proofs', () async {
    for (final state in <Set<CacheProtection>?>[
      null, {CacheProtection.open}, {CacheProtection.pinned},
      {CacheProtection.inFlight},
    ]) {
      runtime = state;
      final report = await diagnostic.inspect(scope, now: now);
      expect(report.status, CacheDryRunStatus.blocked);
      expect(report.mayEvict, isFalse);
    }
    expect(calls, 0);
  });

  test('dirty or unstamped local rows cannot get server proof', () async {
    record(id: 'dirty', dirty: 1);
    final dirty = await diagnostic.inspect(scope, now: now);
    expect(dirty.protections, contains(CacheProtection.dirty));
    db.execute("UPDATE records SET _dirty=0, owner_uid=NULL WHERE id='dirty'");
    final unknown = await diagnostic.inspect(scope, now: now);
    expect(unknown.status, CacheDryRunStatus.blocked);
    expect(calls, 0);
    expect(db.query('SELECT id FROM records'), hasLength(2));
  });

  test('pending legacy queue, attachment and linked debt block proofs', () async {
    db.execute("INSERT INTO sync_queue(action,table_name) VALUES ('upsert','records')");
    db.execute("INSERT INTO pending_uploads(id,file_key) VALUES ('u','key')");
    db.execute("INSERT INTO xrays(id,patient_id,owner_uid) VALUES ('x','p','owner')");
    db.execute("INSERT INTO debts(id,patient_id,owner_uid) VALUES ('d','p','owner')");
    db.execute("INSERT INTO conflict_log(entity,entity_id) VALUES ('records','r')");
    final report = await diagnostic.inspect(scope, now: now);
    expect(report.protections, containsAll({
      CacheProtection.pendingWrite, CacheProtection.pendingUpload,
      CacheProtection.attachment, CacheProtection.linkedFinancialData,
      CacheProtection.conflict,
    }));
    expect(report.mayEvict, isFalse);
    expect(calls, 0);
  });

  test('server mismatch or missing response never certifies a proof', () async {
    proof = ({required owner, required clinic, required rows}) async => [];
    expect((await diagnostic.inspect(scope, now: now)).status,
        CacheDryRunStatus.proofUnavailable);
    expect(db.query('SELECT id FROM records'), hasLength(1));
  });

  test('local marker, row revision or runtime changes during proof are caught', () async {
    proof = ({required owner, required clinic, required rows}) async {
      db.execute("UPDATE records SET server_seq=3 WHERE id='r'");
      return rows;
    };
    expect((await diagnostic.inspect(scope, now: now)).status,
        CacheDryRunStatus.changedDuringProof);
    proof = ({required owner, required clinic, required rows}) async {
      runtime = {CacheProtection.open};
      return rows;
    };
    expect((await diagnostic.inspect(scope, now: now)).status,
        CacheDryRunStatus.changedDuringProof);
    runtime = {};
    proof = ({required owner, required clinic, required rows}) async {
      db.execute("UPDATE active_patient_cache_activity SET generation='new'");
      return rows;
    };
    expect((await diagnostic.inspect(scope, now: now)).status,
        CacheDryRunStatus.changedDuringProof);
    expect(db.query('SELECT id FROM records'), hasLength(1));
  });
}
