import 'package:dental_clinic_flutter/data/db/active_patient_cache.dart';
import 'package:dental_clinic_flutter/data/sync/db_sync.dart';
import 'package:dental_clinic_flutter/data/sync/selective_cache_policy.dart';
import 'package:dental_clinic_flutter/data/sync/sparse_sync.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/synthetic_selective_cache_eviction.dart';

const clinic = 'qa-synthetic-clinic';
const patient = 'qa-patient-exact';
const name = 'Synthetic QA patient';

PullRow cacheRow(String id, int seq, {String entity = 'records'}) => PullRow(
  entity: entity, id: id, clinicId: clinic, txid: seq, serverSeq: seq,
  hlc: '1700000000000:$seq:qa', deleted: false,
  payload: {
    'id': id, 'patient_id': patient, 'patient_name': name, 'name': name,
    'clinic_id': clinic, 'clinic': clinic, 'date': '2026-12-01',
    'service': 'QA fixture',
    if (entity == 'records') 'amount': 0,
    if (entity == 'records') 'payment': '',
    if (entity == 'appointments') 'status': 'pending',
  },
);

void main() {
  late SyntheticScopedEviction qa;
  late SparseScope scope;
  late DateTime oldEnough;

  setUp(() async {
    qa = SyntheticScopedEviction();
    qa.seedRegistry(clinic, patient, name);
    scope = qa.scope(clinic, patient);
    qa.server.source.addAll([
      cacheRow('hydrated-1', 10),
      cacheRow('hydrated-2', 11, entity: 'appointments'),
    ]);
    final hydrated = await qa.hydrate(scope);
    expect(hydrated.complete, isTrue);
    expect(qa.db.query('SELECT row_id FROM active_patient_cache_provenance'),
        hasLength(2));
    oldEnough = DateTime.now().add(const Duration(days: 31));
  });
  tearDown(() => qa.close());

  Future<SyntheticEvictionResult> evict({
    Set<CacheProtection>? Function()? runtime,
    void Function()? failAfterFirst,
  }) => qa.evict(scope, now: oldEnough,
    runtimeProtections: runtime ?? () => const <CacheProtection>{},
    failAfterFirstDeleteForTest: failAfterFirst);

  void retained() {
    expect(qa.repos.records.getByIdIncludingDeleted('hydrated-1'), isNotNull);
    expect(qa.repos.appointments.getByIdIncludingDeleted('hydrated-2'), isNotNull);
    expect(qa.repos.patients.getById(patient), isNotNull);
    expect(qa.server.source, hasLength(2));
    expect(qa.server.mutationCalls, 0);
    expect(ActivePatientCache(qa.db).isActive(
        clinicId: clinic, patientId: patient), isTrue);
  }

  test('physically deletes only verified sparse rows and resets restoration scope', () async {
    // An unrelated canonical row is deliberately not a deletion candidate.
    qa.repos.records.upsert({
      'id': 'unrelated-canonical', 'patient_id': 'other-patient',
      'patient_name': 'Different synthetic patient', 'clinic_id': clinic,
      'amount': 50,
    });
    final oldCursor = getMetaValue(qa.db, scope.cursorKey);
    expect(oldCursor, '100');
    // Field-merge materialization records a recoverability witness even
    // when there was no competing local edit. These are not conflicts and
    // must remain preserved; only the proven cache rows are removable.
    final witnesses = qa.db.query('SELECT id,local_json FROM conflict_log ORDER BY id');
    expect(witnesses, hasLength(2));
    expect(witnesses.map((row) => row['local_json']), everyElement('null'));
    final result = await evict();
    expect(result, (status: SyntheticEvictionStatus.evicted, removed: 2),
        reason: qa.lastBlocker);
    expect(qa.db.query('SELECT id,local_json FROM conflict_log ORDER BY id'),
        witnesses);
    expect(qa.server.proofCalls, 1);
    expect(qa.server.mutationCalls, 0);
    expect(qa.server.source, hasLength(2));
    // Physical local removal, not a dirty tombstone or pending DELETE.
    expect(qa.repos.records.getByIdIncludingDeleted('hydrated-1'), isNull);
    expect(qa.repos.appointments.getByIdIncludingDeleted('hydrated-2'), isNull);
    expect(qa.repos.records.getById('unrelated-canonical'), isNotNull);
    expect(qa.repos.patients.getById(patient), isNotNull);
    expect(qa.db.query('SELECT * FROM sync_queue'), isEmpty);
    expect(getMetaValue(qa.db, scope.cursorKey), isNull);
    expect(getMetaValue(qa.db, scope.resumeKey), isNull);
    expect(getMetaValue(qa.db, 'shadow:records:hydrated-1'), isNull);
    final cache = ActivePatientCache(qa.db);
    expect(cache.isActive(clinicId: clinic, patientId: patient), isFalse);
    cache.recordView(clinicId: clinic, patientId: patient);
    expect(cache.isActive(clinicId: clinic, patientId: patient), isFalse);

    // Restoration is only after a new actual write: fresh generation starts
    // at zero, so the previously evicted rows cannot be skipped.
    qa.repos.records.upsertLocal({
      'id': 'new-pending', 'patient_id': patient, 'patient_name': name,
      'clinic_id': clinic, 'clinic': clinic, 'service': 'New QA review',
      'date': '2026-12-01', 'amount': 0,
    });
    final next = qa.scope(clinic, patient);
    expect(next.generation, isNot(scope.generation));
    expect(getMetaValue(qa.db, next.cursorKey), isNull);
    expect((await qa.hydrate(next)).complete, isTrue);
    expect(qa.server.lowers.last, 0);
    expect(qa.repos.records.getById('hydrated-1'), isNotNull);
    expect(qa.repos.appointments.getById('hydrated-2'), isNotNull);
    expect(qa.repos.records.getById('new-pending')?['_dirty'], 1);
    expect(qa.server.mutationCalls, 0);
  });

  test('a stale initial import witness cannot authorize eviction', () async {
    qa.db.execute("UPDATE conflict_log SET remote_json = "
        "json_set(remote_json, '\$.server_seq', 999) WHERE entity_id = ?",
        ['hydrated-1']);
    expect((await evict()).status, SyntheticEvictionStatus.blocked);
    expect(qa.lastBlocker, 'actual_or_unknown_conflict');
    expect(qa.server.proofCalls, 0);
    retained();
  });

  test('a competing local value is a real conflict even with exact remote revision', () async {
    qa.db.execute('UPDATE conflict_log SET local_json = ? WHERE entity_id = ?',
        ['{"service":"competing synthetic edit"}', 'hydrated-1']);
    expect((await evict()).status, SyntheticEvictionStatus.blocked);
    expect(qa.lastBlocker, 'actual_or_unknown_conflict');
    expect(qa.server.proofCalls, 0);
    retained();
  });

  test('failure after first physical delete rolls back source, cursor and provenance', () async {
    final result = await evict(failAfterFirst: () => throw StateError('injected failure'));
    expect(result, (status: SyntheticEvictionStatus.rolledBack, removed: 0),
        reason: qa.lastBlocker);
    retained();
    expect(getMetaValue(qa.db, scope.cursorKey), '100');
    expect(qa.db.query('SELECT row_id FROM active_patient_cache_provenance'),
        hasLength(2));
    expect((await evict()).status, SyntheticEvictionStatus.evicted);
  });

  test('missing or stale server revision cannot authorize deletion', () async {
    qa.server.source[0] = cacheRow('hydrated-1', 20);
    expect((await evict()).status, SyntheticEvictionStatus.unconfirmed);
    retained();
    qa.server.source.removeAt(0);
    expect((await evict()).status, SyntheticEvictionStatus.unconfirmed);
    expect(qa.repos.records.getById('hydrated-1'), isNotNull);
    expect(qa.server.mutationCalls, 0);
  });

  test('mutation during proof invalidates the inventory and retains new edit', () async {
    qa.server.duringProof = () async {
      qa.repos.records.updateLocal('hydrated-1', {'service': 'Modified'});
    };
    expect((await evict()).status, SyntheticEvictionStatus.changed);
    retained();
    expect(qa.repos.records.getById('hydrated-1')?['_dirty'], 1);
    expect(qa.repos.records.getById('hydrated-1')?['service'], 'Modified');
    expect(getMetaValue(qa.db, scope.cursorKey), '100');
  });

  test('opened or in-flight scope during proof blocks final transaction', () async {
    var open = false;
    qa.server.duringProof = () async { open = true; };
    final result = await evict(runtime: () =>
        open ? {CacheProtection.open} : const <CacheProtection>{});
    expect(result.status, SyntheticEvictionStatus.changed);
    retained();
    expect((await evict(runtime: () => {CacheProtection.inFlight})).status,
        SyntheticEvictionStatus.blocked);
    expect((await evict(runtime: () => null)).status,
        SyntheticEvictionStatus.blocked);
  });

  test('offline and recent mutations never request revision proof', () async {
    final recent = await qa.evict(scope, now: DateTime.now(),
        runtimeProtections: () => const <CacheProtection>{});
    expect(recent.status, SyntheticEvictionStatus.blocked);
    qa.online = false;
    expect((await evict()).status, SyntheticEvictionStatus.blocked);
    expect(qa.server.proofCalls, 0);
    retained();
  });

  final blockers = <String, void Function(SyntheticScopedEviction)>{
    'pending edit': (qa) => qa.repos.records.updateLocal(
      'hydrated-1', {'service': 'Pending'}),
    'canonical exact row': (qa) => qa.repos.records.upsert({
      'id': 'canonical', 'patient_id': patient, 'patient_name': name,
      'clinic_id': clinic, 'amount': 0,
    }),
    'legacy alias': (qa) => qa.repos.records.upsert({
      'id': 'alias', 'patient_id': 'unverified-alias', 'patient_name': name,
      'clinic_id': clinic, 'amount': 0,
    }),
    'shared clinic scope': (qa) => qa.repos.records.upsert({
      'id': 'cross-clinic', 'patient_id': patient, 'patient_name': name,
      'clinic_id': 'different-clinic', 'amount': 0,
    }),
    'dirty tombstone': (qa) => qa.repos.records.delete('hydrated-1'),
    'pending queue': (qa) => qa.db.execute(
      "INSERT INTO sync_queue(action,table_name,status) VALUES('update','records','pending')"),
    'pending attachment': (qa) => qa.db.execute(
      "INSERT INTO pending_uploads(id,file_key,status) VALUES('pending','fake','pending')"),
    'conflict': (qa) => qa.db.execute(
      "INSERT INTO conflict_log(entity,entity_id) VALUES('records','hydrated-1')"),
    'debt dependency': (qa) => qa.repos.debts.upsert({
      'id': 'debt', 'patient_id': patient, 'clinic_id': clinic, 'total_amount': 50,
    }),
    'attachment dependency': (qa) => qa.repos.xrays.upsert({
      'id': 'xray', 'patient_id': patient, 'clinic_id': clinic, 'file_key': 'fake',
    }),
    'global coverage': (qa) => setMetaValue(qa.db, 'sync.cursor.txid', '100'),
  };
  for (final entry in blockers.entries) {
    test('${entry.key} blocks before proof or any local deletion', () async {
      entry.value(qa);
      expect((await evict()).status, SyntheticEvictionStatus.blocked);
      expect(qa.server.proofCalls, 0);
      retained();
    });
  }

  test('incomplete scoped cursor is not a deletion certificate', () async {
    setMetaValue(qa.db, scope.resumeKey, '0|100|10|10');
    expect((await evict()).status, SyntheticEvictionStatus.blocked);
    expect(qa.server.proofCalls, 0);
    retained();
  });
}
