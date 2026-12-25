import 'package:dental_clinic_flutter/data/db/active_patient_cache.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/conflict.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart';
import 'package:dental_clinic_flutter/data/sync/pull.dart' show reconstruct;
import 'package:dental_clinic_flutter/data/sync/sparse_cache_provenance.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:flutter_test/flutter_test.dart';

const owner = 'owner-a';
const clinic = 'clinic-a';
const patient = 'p:opaque-id';

void main() {
  late LocalDb db;
  late Repositories repos;
  late SyncContext ctx;
  late String generation;

  setUp(() {
    db = LocalDb.open(':memory:')..setOwnerUid(owner);
    repos = Repositories(db);
    ctx = SyncContext(db: db, repos: repos, transport: FakeSyncServer());
    repos.patients.upsert({
      'id': patient, 'patient_id': patient, 'name': 'اسم اختبار',
    });
    db.transaction(() => ActivePatientCache(db).recordMutation(
      clinicId: clinic, patientId: patient, atMs: 100,
    ));
    generation = ActivePatientCache(db)
        .activity(clinicId: clinic, patientId: patient)!['generation'] as String;
  });
  tearDown(() => db.close());

  PullRow row(String id, int seq, {
    String entity = 'records', String pid = patient, bool deleted = false,
  }) => PullRow(
    entity: entity, id: id, clinicId: clinic, txid: seq, serverSeq: seq,
    hlc: '1700000000000:$seq:server', deleted: deleted,
    payload: {'id': id, 'patient_id': pid, 'patient_name': 'اسم اختبار',
      'name': 'اسم اختبار', 'date': '2026-12-01', 'amount': 40 + seq,
      'clinic': clinic},
  );

  void hydrate(PullRow remote, {String? gen}) =>
      db.transaction(() => mergeWithSparseProvenance(
        db, owner: owner, clinic: clinic, patientId: patient,
        generation: gen ?? generation, remote: remote,
        merge: () => mergeRemoteRow(ctx, remote.entity, reconstruct(remote)),
      ));

  Row? proof(String id) => db.queryFirst('''
    SELECT * FROM active_patient_cache_provenance WHERE row_id = ?
  ''', [id]);

  test('only newly materialized exact rows receive generation and revision', () {
    hydrate(row('fresh', 1));
    final p = proof('fresh')!;
    expect(p['owner_uid'], owner);
    expect(p['patient_id'], patient);
    expect(p['clinic_id'], clinic);
    expect(p['generation'], generation);
    expect(p['server_seq'], 1);
    expect(p['hlc'], '1700000000000:1:server');
    // Exercise a definite verbatim remote update, independent of whether
    // the field-level planner elects to blend a particular fixture.
    final old = syncFlags.fieldMergeOverride['records'];
    syncFlags.fieldMergeOverride['records'] = false;
    addTearDown(() {
      if (old == null) {
        syncFlags.fieldMergeOverride.remove('records');
      } else {
        syncFlags.fieldMergeOverride['records'] = old;
      }
    });
    hydrate(row('fresh', 2));
    expect(proof('fresh')?['server_seq'], 2);
    hydrate(row('fresh', 3, deleted: true));
    expect(proof('fresh'), isNull);
    expect(repos.records.getById('fresh'), isNull);
  });

  test('preexisting clean, dirty and shared registry rows are never claimed', () {
    repos.records.upsert(reconstruct(row('legacy', 1)));
    hydrate(row('legacy', 2));
    expect(proof('legacy'), isNull);
    repos.records.upsertLocal({
      'id': 'dirty', 'patient_id': patient, 'clinic': clinic,
      'date': '2026-12-01', 'amount': 50,
    });
    hydrate(row('dirty', 2));
    expect(proof('dirty'), isNull);
    expect(repos.records.getById('dirty')?['_dirty'], 1);
    hydrate(row(patient, 2, entity: 'patients'));
    expect(proof(patient), isNull);
  });

  test('ordinary repository/direct SQL writes revoke and never reacquire evidence', () {
    hydrate(row('edited', 1));
    expect(proof('edited'), isNotNull);
    repos.records.updateLocal('edited', {'amount': 50});
    expect(proof('edited'), isNull);
    hydrate(row('edited', 3));
    expect(proof('edited'), isNull);
    hydrate(row('raw', 2));
    expect(proof('raw'), isNotNull);
    db.execute('UPDATE records SET amount = amount WHERE id = ?', ['raw']);
    expect(proof('raw'), isNull);
    hydrate(row('raw', 3));
    expect(proof('raw'), isNull);
  });

  test('shared registry writes and generation invalidation revoke child evidence', () {
    hydrate(row('first', 1));
    expect(proof('first'), isNotNull);
    repos.patients.upsert({
      'id': patient, 'name': 'اسم جديد', 'patient_id': patient,
    });
    expect(proof('first'), isNull);
    hydrate(row('second', 2));
    expect(proof('second'), isNotNull);
    db.execute('UPDATE active_patient_cache_activity SET generation = ?',
        ['replacement']);
    expect(proof('second'), isNull);
    hydrate(row('late', 3), gen: generation);
    expect(proof('late'), isNull);
  });

  test('merge and evidence roll back together; foreign rows not overwritten', () {
    expect(() => db.transaction(() {
      hydrate(row('rollback', 1));
      expect(proof('rollback'), isNotNull);
      throw StateError('cancel');
    }), throwsStateError);
    expect(proof('rollback'), isNull);
    expect(repos.records.getById('rollback'), isNull);
    repos.records.upsert({
      ...reconstruct(row('foreign', 1)), 'owner_uid': 'owner-b',
    });
    expect(() => hydrate(row('foreign', 2)), throwsStateError);
    expect(proof('foreign'), isNull);
    expect(db.queryFirst('SELECT owner_uid FROM records WHERE id = ?',
        ['foreign'])?['owner_uid'], 'owner-b');
  });

  test('nonexact patient alias cannot acquire evidence', () {
    hydrate(row('alias', 1, pid: ' $patient '));
    expect(proof('alias'), isNull);
  });
}
