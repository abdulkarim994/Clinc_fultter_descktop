import 'dart:async';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/db_sync.dart';
import 'package:dental_clinic_flutter/data/sync/engine.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/pull.dart' show cursorKey;
import 'package:dental_clinic_flutter/data/sync/selective_sync_admission.dart';
import 'package:dental_clinic_flutter/data/sync/sparse_sync.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:flutter_test/flutter_test.dart';

const _owner = 'synthetic-owner';

class _Server extends FakeSyncServer
    implements SelectiveSyncCapabilityTransport, SparseSyncTransport {
  int capabilityCalls = 0;
  int globalPulls = 0;
  int scopedPulls = 0;
  int pushes = 0;
  bool supported = true;
  bool fail = false;
  String actor = _owner;
  Completer<void>? hold;

  @override
  Future<SelectiveServerCapability> selectiveSyncCapability(
      String ownerUid) async {
    capabilityCalls++;
    await hold?.future;
    if (fail) throw StateError('synthetic connection failure');
    return SelectiveServerCapability(ownerUid: actor, supported: supported);
  }

  @override
  Future<PullPage> pullSparseScope({
    required int lower,
    required int? pageTxid,
    required int pageSeq,
    required int? upto,
    required int limit,
    String? patientId,
    String? clinicId,
  }) async {
    scopedPulls++;
    return PullPage(rows: const [], safe: 100);
  }

  @override
  Future<PullPage> pullChanges({
    required int lower,
    int? pageTxid,
    required int pageSeq,
    int? upto,
    required int limit,
  }) async {
    globalPulls++;
    throw StateError('Unexpected global pull');
  }

  @override
  Future<List<ApplyAck>> applyChanges(List<WireOp> ops) async {
    pushes++;
    return super.applyChanges(ops);
  }
}

void main() {
  late LocalDb db;
  late _Server server;
  late Repositories repos;
  setUp(() {
    db = LocalDb.open(':memory:')..setOwnerUid(_owner);
    server = _Server();
    repos = Repositories(db);
  });
  tearDown(() => db.close());

  Future<SelectiveSyncMode> negotiate({
    bool Function()? current,
    bool Function()? pendingClean,
  }) => negotiateSelectiveSync(
    db: db, ownerUid: _owner, transport: server,
    isCurrent: current ?? () => true,
    pendingClean: pendingClean ?? () => true,
  );

  test('unadmitted engine never pulls or pushes; positively enrolled clean owner uses scoped startup',
      () async {
    final waiting = SyncEngine(SyncContext(
        db: db, repos: repos, transport: server, replicationAdmitted: false));
    expect((await waiting.syncNow()).status, 'admission-pending');
    expect(server.globalPulls, 0);
    expect(server.scopedPulls, 0);
    expect(server.pushes, 0);
    await waiting.stopEngine();

    expect(await negotiate(), SelectiveSyncMode.sparse);
    expect(hasPriorSelectiveAdmission(db, _owner), isTrue);
    final admitted = SyncEngine(SyncContext(
        db: db, repos: repos, transport: server, sparseReplication: true));
    try {
      final result = await admitted.syncNow();
      expect(result.sparseControlReady, isTrue);
      expect(server.scopedPulls, 1);
      expect(server.globalPulls, 0);
      expect(getMetaValue(db, cursorKey), isNull);
    } finally {
      await admitted.stopEngine();
    }
  });

  test('definitive unsupported fresh account uses established path; network unknown blocks',
      () async {
    server.supported = false;
    expect(await negotiate(), SelectiveSyncMode.legacy);
    expect(hasPriorSelectiveAdmission(db, _owner), isFalse);
    server.fail = true;
    expect(await negotiate(), SelectiveSyncMode.blocked);
    expect(hasPriorSelectiveAdmission(db, _owner), isFalse);
  });

  test('an existing replica or unsent work is never switched automatically', () async {
    setMetaValue(db, cursorKey, '55');
    expect(await negotiate(), SelectiveSyncMode.legacy);
    expect(server.capabilityCalls, 0);
    db.execute('DELETE FROM sync_meta WHERE key = ?', [cursorKey]);
    repos.xrays.upsertLocal({
      'id': 'pending-image', 'patient_name': 'Synthetic',
      'upload_status': 'pending',
    });
    expect(await negotiate(), SelectiveSyncMode.legacy);
    expect(server.capabilityCalls, 0);
    expect(repos.xrays.getById('pending-image')?['upload_status'], 'pending');
  });

  test('pending CAS intent prevents adoption and is never overwritten', () async {
    const marker = 'qa.appointment.note.cas.v1.synthetic';
    setMetaValue(db, marker, 'pending-note');
    expect(await negotiate(), SelectiveSyncMode.legacy);
    expect(server.capabilityCalls, 0);
    expect(getMetaValue(db, marker), 'pending-note');
  });

  test('a prior sparse device with a conflicting global cursor blocks', () async {
    expect(await negotiate(), SelectiveSyncMode.sparse);
    setMetaValue(db, cursorKey, '55');
    expect(await negotiate(), SelectiveSyncMode.blocked);
    expect(getMetaValue(db, cursorKey), '55');
    expect(hasPriorSelectiveAdmission(db, _owner), isTrue);
  });

  test('a prior sparse device with pending writes never silently returns to global replication',
      () async {
    expect(await negotiate(), SelectiveSyncMode.sparse);
    repos.patients.upsertLocal({'id': 'pending-patient', 'name': 'Synthetic'});
    expect(await negotiate(pendingClean: () => false), SelectiveSyncMode.sparse);
    server.supported = false;
    expect(await negotiate(), SelectiveSyncMode.blocked);
    expect(hasPriorSelectiveAdmission(db, _owner), isTrue);
    expect(repos.patients.getById('pending-patient'), isNotNull);
    expect(getMetaValue(db, cursorKey), isNull);
  });

  test('account switch and stale replies cannot publish admission', () async {
    server.hold = Completer<void>();
    final flight = negotiate();
    db.setOwnerUid('other-owner');
    server.hold!.complete();
    expect(await flight, SelectiveSyncMode.blocked);
    expect(hasPriorSelectiveAdmission(db, _owner), isFalse);
    expect(hasPriorSelectiveAdmission(db, 'other-owner'), isFalse);
  });

  test('local work arriving during capability check is retained on the legacy path',
      () async {
    server.hold = Completer<void>();
    final flight = negotiate();
    repos.patients.upsertLocal({'id': 'local-edit', 'name': 'Synthetic'});
    server.hold!.complete();
    expect(await flight, SelectiveSyncMode.legacy);
    expect(hasPriorSelectiveAdmission(db, _owner), isFalse);
    expect(repos.patients.getById('local-edit'), isNotNull);
  });
}
