import 'dart:async';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/db_sync.dart';
import 'package:dental_clinic_flutter/data/sync/engine.dart';
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart';
import 'package:dental_clinic_flutter/data/sync/money_coverage.dart';
import 'package:dental_clinic_flutter/data/sync/push.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/pull.dart' show cursorKey;
import 'package:dental_clinic_flutter/data/sync/sparse_sync.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:flutter_test/flutter_test.dart';

const _owner = 'synthetic-tenant';
const _clinic = 'clinic-one';
const _patient = 'patient-one';

PullRow row(int txid, String entity, String id, {
  bool deleted = false, String? patientId, String? clinicId,
}) => PullRow(
  entity: entity, id: id, txid: txid, serverSeq: txid,
  clinicId: clinicId,
  hlc: '1700000000000:$txid:server',
  deleted: deleted,
  payload: {
    'id': id,
    if (entity == 'settings') 'value': {'v': 'Synthetic clinic'},
    if (entity != 'settings') 'name': 'اسم اختباري',
    'patient_id': ?patientId,
    'clinic_id': ?clinicId,
    if (entity == 'records') 'date': '2026-12-01',
  },
);

class _Server extends FakeSyncServer implements SparseSyncTransport {
  final data = <PullRow>[];
  final requests = <(String?, String?, int, int?, int?)>[];
  int safe = 100;
  bool malformed = false;
  bool blockControl = false;
  Completer<void>? hold;
  int fullPulls = 0;

  @override
  Future<PullPage> pullChanges({
    required int lower, int? pageTxid, required int pageSeq,
    int? upto, required int limit,
  }) async {
    fullPulls++;
    throw StateError('Unexpected whole-account pull');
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
    requests.add((patientId, clinicId, lower, pageTxid, upto));
    if (blockControl && patientId == null) {
      throw const SparseControlUnsupportedException();
    }
    await hold?.future;
    final scope = patientId == null ? const SparseScope.control(ownerUid: _owner) :
        SparseScope.patient(ownerUid: _owner, patientId: patientId,
            clinicId: clinicId!, generation: 'server-filter');
    return PullPage(
      rows: data.where((r) =>
          (malformed || scope.accepts(r)) &&
          r.txid >= lower && r.txid < (upto ?? safe) &&
          (pageTxid == null || r.txid > pageTxid ||
              (r.txid == pageTxid && r.serverSeq > pageSeq)))
          .take(limit).toList(),
      safe: upto ?? safe,
    );
  }
}

void main() {
  late LocalDb db;
  late _Server server;
  late SyncContext ctx;
  setUp(() {
    db = LocalDb.open(':memory:');
    db.setOwnerUid(_owner);
    server = _Server();
    ctx = SyncContext(db: db, repos: Repositories(db), transport: server);
  });
  tearDown(() => db.close());

  SparseScope patientScope(String generation) => SparseScope.patient(
      ownerUid: _owner, clinicId: _clinic, patientId: _patient,
      generation: generation);

  test('startup drains control rows, no registry/history or global cursor', () async {
    server.data.addAll([
      row(1, 'settings', 'cfg:s:centerName'),
      row(2, 'patients', _patient),
      row(3, 'records', 'r1', patientId: _patient, clinicId: _clinic),
      row(4, 'debts', 'd1', patientId: _patient, clinicId: _clinic),
      row(5, 'xrays', 'x1', patientId: _patient, clinicId: _clinic),
    ]);
    final result = await pullSparseStartup(ctx,
        ownerUid: _owner, isScopeCurrent: () => true);
    expect(result.complete, isTrue);
    expect(result.merged, 1);
    expect(server.requests.single.$1, isNull);
    expect(server.fullPulls, 0);
    expect(ctx.repos.patients.count(), 0);
    expect(ctx.repos.records.count(), 0);
    expect(ctx.repos.debts.count(), 0);
    expect(ctx.repos.xrays.count(), 0);
    expect(getMetaValue(db, cursorKey), isNull);
    expect(getMetaValue(db,
        const SparseScope.control(ownerUid: _owner).cursorKey), '100');
  });

  test('control allowlist rejects legacy aggregates, medical maps, plans and credentials',
      () async {
    final scope = const SparseScope.control(ownerUid: _owner);
    expect(scope.accepts(row(1, 'settings', 'cfg:s:centerName')), isTrue);
    for (final id in [
      'app.config', 'cfg:s:patientMedical.p1', 'cfg:l:treatmentPlans.p1:item',
      'tp:p1', 'cfg:s:logo', 'staff:admin', 'stafflock:admin',
    ]) {
      expect(scope.accepts(row(1, 'settings', id)), isFalse);
    }
    expect(scope.accepts(row(1, 'employees', 'employee')), isFalse);
    expect(sparseControlSettingAllowed('cfg:s:centerName',
        {'value': {'v': {'patientMedical': 'private'}}}, false), isFalse);
    expect(sparseControlSettingAllowed('cfg:s:centerName',
        {'value': {'v': List.filled(5000, 'x').join()}}, false), isFalse);
    expect(sparseControlSettingAllowed('cfg:l:clinics:clinic-a',
        {'value': {'v': 'clinic-a', 'o': 0}}, false), isTrue);
    expect(sparseControlSettingAllowed('cfg:l:clinics:clinic-b',
        {'value': {'v': 'clinic-a', 'o': 0}}, false), isFalse);

    // A misbehaving older endpoint cannot overwrite canonical local config.
    ctx.repos.settings.setBaseline('app.config', {'centerName': 'Local clinic',
      'clinics': [_clinic], 'patientMedical': {'local': 'retain'}});
    final canonical = getRowRaw(db, 'settings', 'app.config');
    expect(canonical, isNotNull);
    server.malformed = true;
    server.data.add(row(1, 'settings', 'app.config'));
    await expectLater(pullSparseScope(ctx, scope, isScopeCurrent: () => true),
        throwsFormatException);
    expect(getRowRaw(db, 'settings', 'app.config')?['value'], canonical?['value']);
    expect(getMetaValue(db, scope.cursorKey), isNull);
  });

  test('unsupported control is a blocking engine event and never pulls or pushes',
      () async {
    final sparse = SyncContext(db: db, repos: ctx.repos, transport: server,
        sparseReplication: true);
    final engine = SyncEngine(sparse);
    final events = <EngineStatus>[];
    engine.statusListeners.add(events.add);
    sparse.repos.settings.set('cfg:s:bookingSystem', {'v': 'queue'});
    server.blockControl = true;
    try {
      final result = await engine.syncNow();
      expect(result.ok, isFalse);
      expect(result.sparseControlReady, isFalse);
      expect(events.last.sparseControlBlocked, isTrue);
      expect(server.fullPulls, 0);
      expect(getPendingCount(sparse), 1);
    } finally {
      await engine.stopEngine();
    }
  });

  test('per-generation patient scope is exact, incremental and merges tombstones',
      () async {
    server.data.addAll([
      row(1, 'patients', _patient),
      row(2, 'records', 'r1', patientId: _patient, clinicId: _clinic),
      row(3, 'records', 'other', patientId: 'patient-two', clinicId: _clinic),
      row(4, 'records', 'cross', patientId: _patient, clinicId: 'clinic-two'),
    ]);
    final scope = patientScope('first');
    final first = await pullSparseScope(ctx, scope, isScopeCurrent: () => true,
        pageSize: 1, maxPages: 1);
    expect(first.complete, isFalse);
    expect(getMetaValue(db, scope.cursorKey), isNull);
    expect(getMetaValue(db, scope.resumeKey), isNotNull);
    final remaining = await pullSparseScope(ctx, scope, isScopeCurrent: () => true,
        pageSize: 1);
    expect(remaining.complete, isTrue);
    expect(ctx.repos.records.getById('r1'), isNotNull);
    expect(ctx.repos.records.getById('other'), isNull);
    expect(ctx.repos.records.getById('cross'), isNull);
    server.data
      ..removeWhere((r) => r.id == 'r1')
      ..add(row(120, 'records', 'r1', deleted: true,
          patientId: _patient, clinicId: _clinic));
    server.safe = 150;
    final next = await pullSparseScope(ctx, scope, isScopeCurrent: () => true);
    expect(next.complete, isTrue);
    expect(next.merged, 1);
    expect(getRowRaw(db, 'records', 'r1')?['_deleted'], 1);
    expect(server.requests.last.$3, 100);
    expect(getMetaValue(db, cursorKey), isNull);

    final newScope = patientScope('second');
    expect(getMetaValue(db, newScope.cursorKey), isNull,
        reason: 'eviction/re-activation never inherits an older generation');
  });

  test('a malformed cross-scope response cannot write rows or a cursor', () async {
    server.malformed = true;
    server.data.add(row(1, 'patients', 'other'));
    final scope = patientScope('first');
    await expectLater(pullSparseScope(ctx, scope, isScopeCurrent: () => true),
        throwsFormatException);
    expect(ctx.repos.patients.count(), 0);
    expect(getMetaValue(db, scope.cursorKey), isNull);
    expect(getMetaValue(db, cursorKey), isNull);
  });

  test('eviction during network wait prevents stale cache refill', () async {
    server.hold = Completer<void>();
    server.data.add(row(1, 'patients', _patient));
    final scope = patientScope('first');
    var active = true;
    final load = pullSparseScope(ctx, scope, isScopeCurrent: () => active);
    active = false;
    server.hold!.complete();
    expect((await load).complete, isFalse);
    expect(ctx.repos.patients.count(), 0);
    expect(getMetaValue(db, scope.cursorKey), isNull);
  });

  test('simultaneous exact scope readers share one flight', () async {
    server.hold = Completer<void>();
    final scope = patientScope('first');
    final first = pullSparseScope(ctx, scope, isScopeCurrent: () => true);
    final second = pullSparseScope(ctx, scope, isScopeCurrent: () => true);
    expect(identical(first, second), isTrue);
    server.hold!.complete();
    expect((await first).complete, isTrue);
    expect((await second).complete, isTrue);
    expect(server.requests, hasLength(1));
  });

  test('experimental engine startup never pulls histories; later exact active scope only',
      () async {
    syncFlags.fastFirstSync = true;
    syncFlags.tailBoot = true;
    final sparse = SyncContext(db: db, repos: ctx.repos,
        transport: server, sparseReplication: true);
    final engine = SyncEngine(sparse);
    try {
      sparse.repos.patients.upsert({
        'id': _patient, 'name': 'اختبار', 'clinic_id': _clinic,
      });
      sparse.repos.records.upsertLocal({
        'id': 'dirty-active', 'patient_id': _patient,
        'patient_name': 'اختبار', 'clinic_id': _clinic,
        'clinic': _clinic, 'date': '2026-12-01', 'amount': 25,
      });
      sparse.repos.records.upsertLocal({
        'id': 'dirty-unresolved', 'patient_id': 'unknown',
        'patient_name': 'اختبار آخر', 'clinic_id': _clinic,
        'clinic': _clinic, 'date': '2026-12-01', 'amount': 25,
      });
      server.data.addAll([
        row(1, 'settings', 'cfg:s:centerName'),
        row(2, 'records', 'history-active', patientId: _patient, clinicId: _clinic),
        row(3, 'records', 'history-other', patientId: 'unknown', clinicId: _clinic),
      ]);
      final first = await engine.syncNow();
      expect(first.ok, isTrue);
      expect(first.sparseControlReady, isTrue);
      expect(first.pushed, 0);
      expect(server.requests.single.$1, isNull);
      expect(server.fullPulls, 0);
      expect(getPendingCount(sparse), 2);
      expect(sparse.repos.records.getById('history-active'), isNull);
      expect(getMetaValue(db, cursorKey), isNull);

      final next = await engine.syncNow();
      expect(next.ok, isTrue);
      expect(next.pushed, 1);
      expect(server.requests.where((r) => r.$1 != null).map((r) => r.$1),
          [_patient]);
      expect(sparse.repos.records.getById('history-active'), isNotNull);
      expect(sparse.repos.records.getById('history-other'), isNull);
      expect(getPendingCount(sparse), 1);
      expect(getRowRaw(db, 'records', 'dirty-unresolved')?['_dirty'], 1);
      expect(getMetaValue(db, cursorKey), isNull);
    } finally {
      await engine.stopEngine();
      syncFlags.resetForTest();
    }
  });

  test('unresolved active write reports partial, not complete synchronization', () async {
    final sparse = SyncContext(db:db,repos:ctx.repos,transport:server,
        sparseReplication:true);
    final engine = SyncEngine(sparse);
    try {
      sparse.repos.patients.upsert({'id':_patient,'name':'Synthetic','clinic_id':_clinic});
      sparse.repos.records.upsertLocal({
        'id':'dirty-active','patient_id':_patient,'patient_name':'Synthetic',
        'clinic_id':_clinic,'clinic':_clinic,'date':'2026-12-01',
        'amount':25,'server_seq':1,
      });
      server.data.add(row(2,'records','dirty-active',patientId:_patient,clinicId:_clinic));
      expect((await engine.syncNow()).sparseControlReady,isTrue);
      final result=await engine.syncNow();
      expect(result.sparseControlReady,isTrue);
      expect(result.status,'partial');
      expect(result.ok,isFalse);
      expect(result.pushed,0);
      expect(engine.getEngineStatus().quarantined,1);
      expect(getRowRaw(db,'records','dirty-active')?['amount'],25);
      expect(getRowRaw(db,'records','dirty-active')?['_dirty'],1);
    } finally { await engine.stopEngine(); }
  });

  test('failure of scoped transport does not fall back to legacy replication',
      () async {
    final sparse = SyncContext(db: db, repos: ctx.repos,
        transport: server, sparseReplication: true);
    final engine = SyncEngine(sparse);
    server.malformed = true;
    server.data.add(row(1, 'patients', 'out-of-scope'));
    try {
      final result = await engine.syncNow();
      expect(result.ok, isFalse);
      expect(result.sparseControlReady, isFalse);
      expect(server.fullPulls, 0);
      expect(getMetaValue(db, cursorKey), isNull);
    } finally {
      await engine.stopEngine();
    }
  });

  test('scoped repair and coverage never certify or delete legacy dirty rows',
      () async {
    final sparse = SyncContext(db: db, repos: ctx.repos,
        transport: server, sparseReplication: true);
    sparse.repos.patients.upsertLocal({'id': _patient, 'name': 'اختبار'});
    setMetaValue(db, cursorKey, '42');
    final scope = patientScope('generation-a');
    setMetaValue(db, scope.cursorKey, '100');
    setMetaValue(db, scope.resumeKey, '100|150|120|1');
    expect(hasFullHistory(sparse), isFalse);
    expect(moneyCoverage(sparse, null, (first: '2026-12', last: '2026-12')).covered,
        isFalse);
    resetSparseReadPositions(db);
    expect(getMetaValue(db, cursorKey), '42');
    expect(getMetaValue(db, scope.cursorKey), isNull);
    expect(getMetaValue(db, scope.resumeKey), isNull);
    expect(getPendingCount(sparse), 1);
  });

  test('missing scoped capability fails closed without full pull', () async {
    final old = SyncContext(db: db, repos: ctx.repos, transport: FakeSyncServer());
    await expectLater(pullSparseStartup(old,
        ownerUid: _owner, isScopeCurrent: () => true), throwsUnsupportedError);
    expect(getMetaValue(db, cursorKey), isNull);
  });
}
