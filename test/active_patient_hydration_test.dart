import 'dart:async';

import 'package:dental_clinic_flutter/data/db/active_patient_cache.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/active_patient_hydration.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/db_sync.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/pull.dart' show cursorKey;
import 'package:dental_clinic_flutter/data/sync/sparse_sync.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:flutter_test/flutter_test.dart';

const _owner = 'synthetic-owner';
const _clinic = 'clinic-a';

class _Server extends FakeSyncServer implements SparseSyncTransport {
  final requests = <(String?, String?, int, int)>[];
  final serverRows = <PullRow>[];
  Completer<void>? hold;
  int safe = 100;
  int fullPulls = 0;

  @override
  Future<PullPage> pullChanges({
    required int lower, int? pageTxid, required int pageSeq,
    int? upto, required int limit,
  }) async {
    fullPulls++;
    throw StateError('No global pull allowed');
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
    requests.add((patientId, clinicId, lower, limit));
    await hold?.future;
    return PullPage(
      safe: upto ?? safe,
      rows: serverRows.where((row) =>
          row.payload['patient_id'] == patientId &&
          row.clinicId == clinicId &&
          row.txid >= lower && row.txid < (upto ?? safe) &&
          (pageTxid == null || row.txid > pageTxid ||
              (row.txid == pageTxid && row.serverSeq > pageSeq)))
          .take(limit).toList(),
    );
  }
}

PullRow _visit(String patient, String id, int version, {bool deleted = false}) =>
    PullRow(
      entity: 'records',
      id: id,
      clinicId: _clinic,
      payload: {'id': id, 'patient_id': patient, 'patient_name': 'اختبار',
        'clinic': _clinic, 'date': '2026-12-01', 'amount': 40},
      deleted: deleted,
      serverSeq: version,
      txid: version,
      hlc: '1700000000000:$version:server',
    );

void main() {
  late LocalDb db;
  late Repositories repos;
  late SyncContext ctx;
  late _Server server;
  late ActivePatientHydrator hydrator;

  setUp(() {
    db = LocalDb.open(':memory:')..setOwnerUid(_owner);
    repos = Repositories(db);
    server = _Server();
    ctx = SyncContext(db: db, repos: repos, transport: server);
    hydrator = ActivePatientHydrator(ctx);
  });
  tearDown(() => db.close());

  void register(String patient) => repos.patients.upsert({
    'id': patient, 'patient_id': patient, 'name': 'اختبار $patient',
  });

  void activate(String patient, {String clinic = _clinic}) {
    repos.records.upsertLocal({
      'id': 'dirty-$patient',
      'patient_id': patient,
      'patient_name': 'اختبار $patient',
      'clinic': clinic,
      'date': '2026-12-01',
      'amount': 25,
    });
  }

  test('view-only and unresolved markers send no hydration request', () async {
    register('viewed');
    ActivePatientCache(db).recordView(clinicId: _clinic, patientId: 'viewed');
    activate('absent-registry');
    register('no-clinic');
    activate('no-clinic', clinic: '');
    final result = await hydrator.run(isCurrent: () => true);
    expect(result.attemptedScopes, 0);
    expect(server.requests, isEmpty);
    expect(getMetaValue(db, cursorKey), isNull);
  });

  test('committed patient hydrates bounded exact pages then incrementally', () async {
    register('active');
    register('viewed');
    activate('active');
    server.serverRows.addAll([
      _visit('active', 'history-1', 10),
      _visit('active', 'history-2', 11),
      _visit('viewed', 'other', 12),
    ]);
    final first = await hydrator.run(isCurrent: () => true, pageSize: 1);
    expect(first.attemptedScopes, 1);
    expect(first.incompleteScopes, 1);
    expect(first.completedScopes, isEmpty);
    expect(first.merged, 1);
    final second = await hydrator.run(isCurrent: () => true);
    expect(second.completedScopes.single.patientId, 'active');
    expect(second.merged, 1);
    expect(repos.records.getById('history-1'), isNotNull);
    expect(repos.records.getById('history-2'), isNotNull);
    expect(repos.records.getById('other'), isNull);
    expect(repos.records.getById('dirty-active')?['_dirty'], 1);
    final provenance = db.query(
        'SELECT row_id FROM active_patient_cache_provenance ORDER BY row_id');
    expect(provenance.map((row) => row['row_id']), ['history-1', 'history-2']);
    server.safe = 200;
    server.serverRows
      ..removeWhere((r) => r.id == 'history-1')
      ..add(_visit('active', 'history-1', 110, deleted: true));
    final third = await hydrator.run(isCurrent: () => true);
    expect(third.merged, 1);
    expect(repos.records.getById('history-1'), isNull);
    expect(server.requests.last.$3, 100);
    expect(server.requests.every((r) => r.$1 == 'active'), isTrue);
    expect(server.fullPulls, 0);
    expect(getMetaValue(db, cursorKey), isNull);
    expect(ActivePatientCache(db).listActive(), hasLength(1));
  });

  test('bounded candidate sweeps are fair', () async {
    for (final patient in ['a', 'b', 'c']) {
      register(patient);
      activate(patient);
    }
    final first = await hydrator.run(isCurrent: () => true, maxScopes: 1);
    expect(first.hasMoreCandidates, isTrue);
    await hydrator.run(isCurrent: () => true, maxScopes: 1);
    final third = await hydrator.run(isCurrent: () => true, maxScopes: 1);
    expect(third.hasMoreCandidates, isFalse);
    await hydrator.run(isCurrent: () => true, maxScopes: 1);
    expect(server.requests.map((r) => r.$1), ['a', 'b', 'c', 'a']);
  });

  test('generation change during network wait rejects delayed rows', () async {
    register('active');
    activate('active');
    server.serverRows.add(_visit('active', 'late', 10));
    server.hold = Completer<void>();
    final load = hydrator.run(isCurrent: () => true);
    final duplicate = hydrator.run(isCurrent: () => true);
    expect(identical(load, duplicate), isTrue);
    while (server.requests.isEmpty) {
      await Future<void>.delayed(Duration.zero);
    }
    db.execute('DELETE FROM active_patient_cache_activity WHERE patient_id = ?',
        ['active']); // test-only simulated eviction marker
    db.transaction(() => ActivePatientCache(db).recordMutation(
      clinicId: _clinic, patientId: 'active', atMs: 500,
    ));
    server.hold!.complete();
    final result = await load;
    expect(result.merged, 0);
    expect(result.completedScopes, isEmpty);
    expect(repos.records.getById('late'), isNull);
    expect(db.query('SELECT row_id FROM active_patient_cache_provenance'),
        isEmpty);
    expect(repos.records.getById('dirty-active'), isNotNull);
    expect(server.requests, hasLength(1));
  });

  test('timeout fences a late response; host can continue', () async {
    register('active');
    activate('active');
    server.serverRows.add(_visit('active', 'late', 10));
    server.hold = Completer<void>();
    hydrator = ActivePatientHydrator(ctx,
        requestTimeout: const Duration(milliseconds: 100));
    final result = await hydrator.run(isCurrent: () => true);
    expect(result.failedScopes, 1);
    expect(result.completedScopes, isEmpty);
    server.hold!.complete();
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(repos.records.getById('late'), isNull);
  });
}
