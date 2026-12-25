import 'dart:io';

import 'package:dental_clinic_flutter/data/db/active_patient_cache.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/db_sync.dart';
import 'package:dental_clinic_flutter/data/sync/selective_appointment_eviction.dart';
import 'package:dental_clinic_flutter/data/sync/selective_cache_policy.dart';
import 'package:dental_clinic_flutter/data/sync/selective_cache_proof.dart';
import 'package:dental_clinic_flutter/data/sync/sparse_sync.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'support/synthetic_selective_cache_eviction.dart';

const clinic = 'qa-synthetic-clinic';
const patient = 'qa-patient-exact';
const name = 'Synthetic QA patient';

PullRow appointment(String id, int seq) => PullRow(
  entity: 'appointments', id: id, clinicId: clinic, txid: seq, serverSeq: seq,
  hlc: '1700000000000:$seq:qa', deleted: false,
  payload: {
    'id': id, 'patient_id': patient, 'patient_name': name, 'name': name,
    'clinic_id': clinic, 'clinic': clinic, 'date': '2026-12-01',
    'service': 'QA fixture', 'status': 'pending',
  },
);

void main() {
  late Directory dir;
  late LocalDb db;
  late Repositories repos;
  late SyncContext context;
  late SyntheticEvictionServer server;
  late SparseScope scope;
  late DateTime now;
  late SelectiveAppointmentEviction eviction;
  late bool online, idle, drained, certified;
  late Set<CacheProtection>? protections;

  SparseScope currentScope() => SparseScope.patient(
    ownerUid: qaEvictionOwner, clinicId: clinic, patientId: patient,
    generation: ActivePatientCache(db).activity(
      clinicId: clinic, patientId: patient,
    )!['generation'] as String,
  );

  SelectiveAppointmentEviction make({bool optIn = true}) =>
      SelectiveAppointmentEviction(
        context: context,
        readProof: ({required owner, required clinic, required rows}) =>
            requestSelectiveCacheProof(owner: owner, clinic: clinic,
              rows: rows, rpc: server.revisionProof),
        isIdle: () => idle,
        isDrained: (s) => drained && s.cursorKey == scope.cursorKey,
        coverageCertified: optIn ? () => certified : () => false,
      );

  Future<SelectiveEvictionResult> run() => eviction.evict(scope,
      now: now, runtimeProtections: () => protections);

  void retained() {
    expect(repos.appointments.getById('a'), isNotNull);
    expect(repos.appointments.getById('b'), isNotNull);
    expect(repos.patients.getById(patient), isNotNull);
    expect(server.mutationCalls, 0);
    expect(getMetaValue(db, scope.cursorKey), '100');
  }

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('qa_bounded_eviction_');
    db = LocalDb.open(p.join(dir.path, 'synthetic.db'), encryptionKey: 'c' * 64)
      ..setOwnerUid(qaEvictionOwner);
    repos = Repositories(db);
    server = SyntheticEvictionServer();
    online = idle = certified = true;
    drained = false;
    protections = {};
    context = SyncContext(db: db, repos: repos, transport: server,
      sparseReplication: true, isOnline: () => online);
    repos.patients.upsertLocal({
      'id': patient, 'patient_id': patient, 'name': name, 'clinic_id': clinic,
    });
    db.execute('UPDATE patients SET _dirty=0,server_seq=1,_hlc=? WHERE id=?',
      ['1700000000000:1:qa', patient]);
    scope = currentScope();
    server.source.addAll([appointment('a', 10), appointment('b', 11)]);
    final hydrated = await pullSparseScope(context, scope,
      isScopeCurrent: () => true, maxPages: 8, pageSize: 50);
    drained = hydrated.complete;
    expect(drained, isTrue);
    expect(db.query('SELECT row_id FROM active_patient_cache_provenance'), hasLength(2));
    now = DateTime.now().add(const Duration(days: 31));
    eviction = make();
  });

  tearDown(() {
    context.invalidate();
    db.close();
    dir.deleteSync(recursive: true);
  });

  test('default/uncertified, open, offline, and undrained hosts cannot delete', () async {
    eviction = make(optIn: false);
    expect((await run()).status, SelectiveEvictionStatus.blocked);
    eviction = make();
    protections = {CacheProtection.open};
    expect((await run()).status, SelectiveEvictionStatus.blocked);
    protections = null;
    expect((await run()).status, SelectiveEvictionStatus.blocked);
    protections = {};
    online = false;
    expect((await run()).status, SelectiveEvictionStatus.blocked);
    online = true;
    drained = false;
    expect((await run()).status, SelectiveEvictionStatus.blocked);
    expect(server.proofCalls, 0);
    retained();
  });

  test('exact encrypted local appointment subset deletes and restores from zero', () async {
    repos.appointments.upsert({
      'id': 'unrelated', 'patient_id': 'different', 'patient_name': 'Different QA',
      'clinic_id': clinic, 'service': 'QA fixture',
    });
    final audits = db.query('SELECT id,local_json FROM conflict_log ORDER BY id');
    final result = await run();
    expect(result, (status: SelectiveEvictionStatus.evicted, removed: 2),
        reason: eviction.lastBlocker);
    expect(repos.appointments.getByIdIncludingDeleted('a'), isNull);
    expect(repos.appointments.getByIdIncludingDeleted('b'), isNull);
    expect(repos.appointments.getById('unrelated'), isNotNull);
    expect(repos.patients.getById(patient), isNotNull);
    expect(db.query('SELECT id,local_json FROM conflict_log ORDER BY id'), audits);
    expect(db.query('SELECT * FROM sync_queue'), isEmpty);
    expect(getMetaValue(db, scope.cursorKey), isNull);
    expect(getMetaValue(db, scope.resumeKey), isNull);
    final cache = ActivePatientCache(db);
    expect(cache.isActive(clinicId: clinic, patientId: patient), isFalse);
    cache.recordView(clinicId: clinic, patientId: patient);
    expect(cache.isActive(clinicId: clinic, patientId: patient), isFalse);
    repos.appointments.upsertLocal({
      'id': 'new-pending', 'patient_id': patient, 'patient_name': name,
      'clinic_id': clinic, 'date': '2026-12-01',
    });
    final next = currentScope();
    expect(next.generation, isNot(scope.generation));
    expect(getMetaValue(db, next.cursorKey), isNull);
    expect((await pullSparseScope(context, next, isScopeCurrent: () => true,
      maxPages: 8, pageSize: 50)).complete, isTrue);
    expect(server.lowers.last, 0);
    expect(repos.appointments.getById('a'), isNotNull);
    expect(repos.appointments.getById('b'), isNotNull);
    expect(repos.appointments.getById('new-pending')?['_dirty'], 1);
    expect(server.mutationCalls, 0);
  });

  test('dirty/pending mutation, attachment and actual conflicts fail closed', () async {
    db.execute("UPDATE conflict_log SET local_json='{}' WHERE entity_id='a'");
    expect((await run()).status, SelectiveEvictionStatus.blocked);
    db.execute("UPDATE conflict_log SET local_json='null' WHERE entity_id='a'");
    repos.xrays.upsert({'id': 'unrelated-attachment', 'patient_id': 'different'});
    expect((await run()).status, SelectiveEvictionStatus.blocked);
    db.execute("DELETE FROM xrays WHERE id='unrelated-attachment'");
    db.execute("INSERT INTO pending_uploads(id,file_key) VALUES ('qa-upload','qa-key')");
    expect((await run()).status, SelectiveEvictionStatus.blocked);
    db.execute("DELETE FROM pending_uploads WHERE id='qa-upload'");
    repos.appointments.upsertLocal({
      'id': 'new-pending', 'patient_id': patient, 'patient_name': name,
      'clinic_id': clinic, 'date': '2026-12-01',
    });
    expect((await run()).status, SelectiveEvictionStatus.blocked);
    expect(server.proofCalls, 0);
    retained();
  });

  test('local change during remote proof retains the old rows and new edit', () async {
    server.duringProof = () async {
      repos.appointments.upsertLocal({
        'id': 'new-pending', 'patient_id': patient, 'patient_name': name,
        'clinic_id': clinic, 'date': '2026-12-01',
      });
    };
    expect((await run()).status, SelectiveEvictionStatus.changed);
    expect(repos.appointments.getById('new-pending')?['_dirty'], 1);
    retained();
  });

  test('missing server proof and coverage revoked during proof are safe', () async {
    server.source.removeLast();
    expect((await run()).status, SelectiveEvictionStatus.unconfirmed);
    server.source.add(appointment('b', 11));
    server.duringProof = () async { certified = false; };
    expect((await run()).status, SelectiveEvictionStatus.changed);
    retained();
  });

  test('retired owner context during proof never deletes', () async {
    server.duringProof = () async { context.invalidate(); };
    expect((await run()).status, SelectiveEvictionStatus.changed);
    retained();
  });

  test('unproven canonical patient row is not deleted, even if acknowledged', () async {
    repos.appointments.upsert({
      'id': 'canonical', 'patient_id': patient, 'patient_name': name,
      'clinic_id': clinic, 'service': 'QA fixture',
    });
    db.execute("UPDATE appointments SET _dirty=0,server_seq=20,_hlc='1700000000000:20:qa' WHERE id='canonical'");
    expect((await run()).status, SelectiveEvictionStatus.blocked);
    expect(repos.appointments.getById('canonical'), isNotNull);
    expect(server.proofCalls, 0);
    retained();
  });

  test('physical SQLite abort rolls back all rows, provenance and generation', () async {
    db.execute("""CREATE TRIGGER qa_abort_delete BEFORE DELETE ON appointments
      WHEN OLD.id='b' BEGIN SELECT RAISE(ABORT,'synthetic fail'); END""");
    expect((await run()).status, SelectiveEvictionStatus.rolledBack);
    retained();
    expect(db.query('SELECT row_id FROM active_patient_cache_provenance'), hasLength(2));
    expect(ActivePatientCache(db).isActive(clinicId: clinic, patientId: patient), isTrue);
  });
}
