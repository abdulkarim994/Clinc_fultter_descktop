/// Synthetic QA ONLY. No application import/call site exists. The capability
/// owns its private in-memory database and fake server; it cannot accept a
/// device database or a real transport. Shared canonical production storage
/// still lacks an independently complete inventory/restore contract.
library;

import 'dart:async';
import 'dart:convert';

import 'package:dental_clinic_flutter/data/db/active_patient_cache.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/account_epoch.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/entities.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/selective_cache_policy.dart';
import 'package:dental_clinic_flutter/data/sync/selective_cache_proof.dart';
import 'package:dental_clinic_flutter/data/sync/sparse_cache_provenance.dart';
import 'package:dental_clinic_flutter/data/sync/sparse_sync.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';

const qaEvictionOwner = 'qa-eviction-synthetic-owner';

enum SyntheticEvictionStatus { evicted, blocked, changed, unconfirmed, rolledBack }

typedef SyntheticEvictionResult = ({
  SyntheticEvictionStatus status, int removed,
});

class SyntheticEvictionServer extends FakeSyncServer
    implements SparseSyncTransport {
  final source = <PullRow>[];
  int safe = 100;
  int proofCalls = 0;
  int mutationCalls = 0;
  final lowers = <int>[];
  Future<void> Function()? duringProof;

  @override
  Future<List<ApplyAck>> applyChanges(List<WireOp> ops) async {
    mutationCalls++;
    throw StateError('Eviction QA must never mutate server rows');
  }

  @override
  Future<PullPage> pullSparseScope({
    required int lower, required int? pageTxid, required int pageSeq,
    required int? upto, required int limit, String? patientId, String? clinicId,
  }) async {
    lowers.add(lower);
    final ordered = source.where((r) =>
        r.payload['patient_id'] == patientId && r.clinicId == clinicId &&
        r.txid >= lower && r.txid < (upto ?? safe) &&
        (pageTxid == null || r.txid > pageTxid ||
            (r.txid == pageTxid && r.serverSeq > pageSeq))).toList()
      ..sort((a, b) => a.txid == b.txid
          ? a.serverSeq.compareTo(b.serverSeq) : a.txid.compareTo(b.txid));
    return PullPage(rows: ordered.take(limit).toList(), safe: upto ?? safe);
  }

  // Uses the actual production proof decoder, with a synthetic RPC response.
  Future<Object?> revisionProof(String fn, Map<String, Object?> args) async {
    if (fn != selectiveCacheProofRpc || args['p_owner'] != qaEvictionOwner) {
      throw StateError('Only bounded synthetic revision proof is supported');
    }
    proofCalls++;
    await duringProof?.call();
    final requested = args['p_rows'] as List;
    return [
      for (final request in requested)
        for (final row in source)
          if (row.entity == request['entity'] && row.id == request['id'] &&
              row.clinicId == args['p_clinic'] && !row.deleted)
            {
              'owner_uid': qaEvictionOwner, 'clinic_id': row.clinicId,
              'entity': row.entity, 'id': row.id, 'server_seq': row.serverSeq,
              '_hlc': row.hlc, '_deleted': false,
            },
    ];
  }
}

typedef _Captured = ({
  PatientCacheSnapshot snapshot, int cursor, int registrySeq, String registryHlc,
});

class SyntheticScopedEviction {
  SyntheticScopedEviction() : db = LocalDb.open(':memory:'),
      server = SyntheticEvictionServer() {
    db.setOwnerUid(qaEvictionOwner);
    repos = Repositories(db);
    context = SyncContext(db: db, repos: repos, transport: server,
      sparseReplication: true, isOnline: () => online);
  }

  final LocalDb db;
  final SyntheticEvictionServer server;
  late final Repositories repos;
  late final SyncContext context;
  bool online = true;
  bool idle = true;
  final Set<String> _hydrating = {};
  final Set<String> _drained = {};
  bool _evicting = false;
  String? lastBlocker;

  _Captured? _block(String reason) {
    lastBlocker = reason;
    return null;
  }

  void close() {
    context.invalidate();
    db.close();
  }

  SparseScope scope(String clinic, String patient) => SparseScope.patient(
    ownerUid: qaEvictionOwner, clinicId: clinic, patientId: patient,
    generation: ActivePatientCache(db).activity(
      clinicId: clinic, patientId: patient,
    )!['generation'] as String,
  );

  /// Actual local registry edit activates the fixture. Simulate only its
  /// acknowledged registry revision; the registry itself is never evicted.
  void seedRegistry(String clinic, String patient, String name) {
    repos.patients.upsertLocal({
      'id': patient, 'patient_id': patient, 'name': name, 'clinic_id': clinic,
    });
    db.execute('UPDATE patients SET _dirty=0,server_seq=1,_hlc=? WHERE id=?',
      ['1700000000000:1:qa', patient]);
  }

  bool _current(SparseScope scope) => !context.isStaleEpoch &&
      context.sparseReplication && db.getOwnerUid() == qaEvictionOwner &&
      scope.ownerUid == qaEvictionOwner && !scope.isControl &&
      ActivePatientCache(db).activity(
        clinicId: scope.clinicId!, patientId: scope.patientId!,
      )?['generation'] == scope.generation;

  Future<SparsePullResult> hydrate(SparseScope scope, {
    int maxPages = 8, int pageSize = 50,
  }) async {
    if (_evicting || !_hydrating.add(scope.cursorKey)) {
      throw StateError('Synthetic scope already busy');
    }
    try {
      final result = await pullSparseScope(context, scope,
        isScopeCurrent: () => _current(scope),
        maxPages: maxPages, pageSize: pageSize);
      if (result.complete && _current(scope)) _drained.add(scope.cursorKey);
      return result;
    } finally {
      _hydrating.remove(scope.cursorKey);
    }
  }

  bool _exists(String sql, [List<Object?> values = const []]) =>
      db.queryFirst(sql, values) != null;

  _Captured? _capture(
    SparseScope scope, DateTime now,
    Set<CacheProtection>? Function() runtimeProtections,
  ) {
    if (!_current(scope) || !online || !idle ||
        _hydrating.isNotEmpty || !_drained.contains(scope.cursorKey)) {
      return _block('scope_or_window_not_drained');
    }
    // Unknown runtime visibility/lock state is not permission to delete.
    final runtime = runtimeProtections();
    if (runtime == null || runtime.isNotEmpty) {
      return _block('runtime_protected_or_unknown');
    }
    final cursor = int.tryParse('${db.queryFirst(
      'SELECT value FROM sync_meta WHERE key = ?', [scope.cursorKey])?['value'] ?? ''}');
    if (cursor == null || cursor <= 0 || cursor != server.safe ||
        _exists('SELECT 1 FROM sync_meta WHERE key = ?', [scope.resumeKey])) {
      return _block('cursor_not_pinned_and_drained');
    }
    // This test-only DB must never carry whole-account/legacy coverage,
    // range hydration, archive state, or unknown cursor/repair metadata.
    if (_exists("""SELECT 1 FROM sync_meta
      WHERE key NOT LIKE 'sync.sparse.v1.%'
        AND key NOT LIKE 'sync.sparse.v2.control.%'
        AND key NOT LIKE 'shadow:%' LIMIT 1""")) {
      return _block('global_or_unknown_sync_metadata');
    }
    if (_exists("""SELECT 1 FROM metadata WHERE key LIKE 'sync.%'
      OR key LIKE 'range.%' OR key LIKE 'window.%'
      OR key LIKE 'clinical.evicted.%' LIMIT 1""")) {
      return _block('global_or_legacy_metadata');
    }
    // In this deliberately isolated fixture any pending change or unresolved
    // dependency anywhere protects the candidate, including unknown ownership.
    if (_exists("SELECT 1 FROM sync_queue WHERE IFNULL(status,'pending') <> 'done' LIMIT 1") ||
        _exists('SELECT 1 FROM pending_uploads LIMIT 1') ||
        _exists('SELECT 1 FROM audit_events WHERE pushed <> 1 LIMIT 1')) {
      return _block('pending_queue_upload_or_audit');
    }
    for (final table in syncEntities) {
      if (_exists('SELECT 1 FROM $table WHERE IFNULL(_dirty,1) <> 0 LIMIT 1')) {
        return _block('dirty_or_unknown_row');
      }
    }
    for (final untracked in ['debts', 'xrays', 'queue_patients']) {
      if (_exists('SELECT 1 FROM $untracked LIMIT 1')) {
        return _block('untracked_dependency');
      }
    }
    final clinic = scope.clinicId!;
    final patient = scope.patientId!;
    final registry = db.queryFirst('''
      SELECT id,name,owner_uid,clinic_id,patient_id,_dirty,_deleted,server_seq,_hlc
      FROM patients WHERE id = ? LIMIT 1
    ''', [patient]);
    if (registry == null || registry['owner_uid'] != qaEvictionOwner ||
        registry['clinic_id'] != clinic || registry['patient_id'] != patient ||
        registry['_dirty'] != 0 || registry['_deleted'] != 0 ||
        registry['name'] is! String || (registry['name'] as String).trim().isEmpty ||
        registry['name'] == patient ||
        registry['server_seq'] is! int || (registry['server_seq'] as int) <= 0 ||
        registry['_hlc'] is! String || (registry['_hlc'] as String).isEmpty) {
      return _block('registry_revision_or_scope');
    }
    final name = registry['name'] as String;
    // Do not infer aliases. Possible shared/name-only associations block.
    if (_exists('SELECT 1 FROM patients WHERE name = ? AND id <> ? LIMIT 1',
        [name, patient])) {
      return _block('registry_alias');
    }

    final marker = ActivePatientCache(db).activity(clinicId: clinic, patientId: patient);
    final mutationMs = marker?['last_mutation_ms'];
    if (mutationMs is! int || mutationMs <= 0) {
      return _block('unknown_mutation');
    }
    final rows = <CacheRowRevision>[];
    for (final table in sparseProvenanceEntities) {
      final financial = table == 'records'
          ? """IFNULL(amount,0) <> 0 OR IFNULL(payment,'') <> ''
               OR IFNULL(isDebt,0) <> 0 OR IFNULL(isDebtPayment,0) <> 0
               OR IFNULL(debtId,'') <> '' OR IFNULL(isPros,0) <> 0"""
          : table == 'prosthetics' ? 'IFNULL(amount,0) <> 0' : '0';
      // Alias matches are considered blockers only, never attributed to
      // this patient. The hard row limit also rejects a partial inventory.
      final candidates = db.query('''
        SELECT id,owner_uid,clinic_id,patient_id,_dirty,_deleted,
          server_seq,_hlc,data,($financial) AS money_link
        FROM $table WHERE patient_id = ? OR patient_name = ? LIMIT ?
      ''', [patient, name, selectiveCacheProofMaxRows + 1 - rows.length]);
      for (final row in candidates) {
        if (row['owner_uid'] != qaEvictionOwner || row['clinic_id'] != clinic ||
            row['patient_id'] != patient || row['_dirty'] != 0 ||
            row['_deleted'] != 0 || row['money_link'] != 0 ||
            row['server_seq'] is! int || (row['server_seq'] as int) <= 0 ||
            row['_hlc'] is! String || (row['_hlc'] as String).isEmpty ||
            row['id'] is! String || (row['id'] as String).isEmpty) {
          return _block('child_scope_revision_or_financial_link');
        }
        // Synthetic closed payload contract. Any unfamiliar extra fields
        // could hide links/attachments and prevent eviction.
        if (row['data'] != null) {
          final data = jsonDecode(row['data'] as String);
          if (data is! Map ||
              data.keys.any((key) => key != 'name') ||
              (data.containsKey('name') && data['name'] != name)) {
            return _block('unknown_payload_fields');
          }
        }
        final revision = (
          owner: qaEvictionOwner, clinic: clinic, entity: table,
          id: row['id'] as String, serverSeq: row['server_seq'] as int,
          hlc: row['_hlc'] as String, deleted: false,
        );
        final provenance = db.queryFirst('''
          SELECT 1 FROM active_patient_cache_provenance
          WHERE entity=? AND row_id=? AND owner_uid=? AND clinic_id=?
            AND patient_id=? AND generation=? AND server_seq=? AND hlc=?
        ''', [table, revision.id, qaEvictionOwner, clinic, patient,
          scope.generation, revision.serverSeq, revision.hlc]);
        if (provenance == null) {
          return _block('missing_exact_provenance');
        }
        rows.add(revision);
        if (rows.length > selectiveCacheProofMaxRows) {
          return _block('inventory_budget');
        }
      }
    }
    // A stale extra provenance marker is equally unsafe. Compare inventory
    // cardinality against the exact generation, never trust a subset.
    final count = db.queryFirst('''
      SELECT COUNT(*) AS n FROM active_patient_cache_provenance
      WHERE owner_uid=? AND clinic_id=? AND patient_id=? AND generation=?
    ''', [qaEvictionOwner, clinic, patient, scope.generation])?['n'];
    if (rows.isEmpty || count != rows.length) {
      return _block('incomplete_provenance_inventory');
    }
    if (!_onlyExactInitialImportWitnesses(rows, scope)) {
      return _block('actual_or_unknown_conflict');
    }
    final snapshot = PatientCacheSnapshot(
      owner: qaEvictionOwner, clinic: clinic, patientId: patient,
      accountEpoch: currentAccountEpoch, generation: scope.generation!,
      lastMutation: DateTime.fromMillisecondsSinceEpoch(mutationMs),
      inventoryComplete: true, protections: const {}, rows: rows,
    );
    if (evaluateCacheCandidate(snapshot, owner: qaEvictionOwner,
        clinic: clinic, accountEpoch: currentAccountEpoch, now: now,
        online: online, idle: idle) != CacheEligibility.candidate) {
      return _block('retention_or_snapshot_protected');
    }
    return (snapshot: snapshot, cursor: cursor, registrySeq: registry['server_seq'] as int,
      registryHlc: registry['_hlc'] as String);
  }

  /// Initial inserts in the field merge path also create a conflict_log
  /// recoverability witness, with no competing local value (JSON null).
  /// Permit only this exact synthetic import witness matching the candidate
  /// revision. A genuine, duplicate, stale, SQL-null or unknown conflict is
  /// still a blocker. These audit rows are retained, never deleted.
  bool _onlyExactInitialImportWitnesses(
    List<CacheRowRevision> rows, SparseScope scope,
  ) {
    final witnesses = db.query('''
      SELECT entity,entity_id,local_json,remote_json,resolved_to
      FROM conflict_log LIMIT ?
    ''', [selectiveCacheProofMaxRows + 1]);
    if (witnesses.length > rows.length) {
      return false;
    }
    final expected = <(Object?, Object?), CacheRowRevision>{
      for (final row in rows) (row.entity, row.id): row,
    };
    for (final witness in witnesses) {
      if (witness['local_json'] != 'null' ||
          witness['resolved_to'] != 'remote' ||
          witness['remote_json'] is! String) {
        return false;
      }
      final row = expected.remove((witness['entity'], witness['entity_id']));
      if (row == null) {
        return false;
      }
      Object? remote;
      try {
        remote = jsonDecode(witness['remote_json'] as String);
      } catch (_) {
        return false;
      }
      if (remote is! Map ||
          remote['id'] != row.id ||
          remote['_entity'] != row.entity ||
          remote['clinic_id'] != scope.clinicId ||
          remote['patient_id'] != scope.patientId ||
          remote['_deleted'] != 0 ||
          remote['server_seq'] != row.serverSeq ||
          remote['_hlc'] != row.hlc ||
          (remote['owner_uid'] != null &&
              remote['owner_uid'] != row.owner)) {
        return false;
      }
    }
    return true;
  }

  /// Physically remove only verified sparse materializations, in a single
  /// local transaction. No app scheduler, account DB, or remote write exists.
  Future<SyntheticEvictionResult> evict(
    SparseScope scope, {
    required DateTime now,
    required Set<CacheProtection>? Function() runtimeProtections,
    void Function()? failAfterFirstDeleteForTest,
  }) async {
    if (_evicting) return (status: SyntheticEvictionStatus.blocked, removed: 0);
    _evicting = true;
    try {
      lastBlocker = null;
      final before = db.transaction(() => _capture(scope, now, runtimeProtections));
      if (before == null) return (status: SyntheticEvictionStatus.blocked, removed: 0);
      List<CacheRowRevision>? proof;
      try {
        proof = await requestSelectiveCacheProof(
          owner: qaEvictionOwner, clinic: scope.clinicId!,
          rows: before.snapshot.rows, rpc: server.revisionProof,
        ).timeout(const Duration(seconds: 15));
      } catch (_) {
        return (status: SyntheticEvictionStatus.unconfirmed, removed: 0);
      }
      final result = db.transaction(() {
        final after = _capture(scope, now, runtimeProtections);
        if (after == null || after.cursor != before.cursor ||
            after.registrySeq != before.registrySeq ||
            after.registryHlc != before.registryHlc) {
          return (status: SyntheticEvictionStatus.changed, removed: 0);
        }
        final verdict = verifyCacheCandidate(
          before: before.snapshot, current: after.snapshot,
          exactServerRows: proof, owner: qaEvictionOwner, clinic: scope.clinicId,
          accountEpoch: currentAccountEpoch, now: now, online: online, idle: idle,
        );
        if (verdict != CacheEligibility.candidate) {
          return (status: verdict == CacheEligibility.unconfirmedRemotely
              ? SyntheticEvictionStatus.unconfirmed : SyntheticEvictionStatus.changed,
            removed: 0);
        }
        var removed = 0;
        for (final row in after.snapshot.rows) {
          if (!sparseProvenanceEntities.contains(row.entity)) {
            throw StateError('Synthetic deletion entity invalid');
          }
          db.execute('''
            DELETE FROM ${row.entity} WHERE id=? AND owner_uid=? AND clinic_id=?
             AND patient_id=? AND _dirty=0 AND _deleted=0 AND server_seq=? AND _hlc=?
             AND EXISTS (SELECT 1 FROM active_patient_cache_provenance
               WHERE entity=? AND row_id=? AND owner_uid=? AND clinic_id=?
                AND patient_id=? AND generation=? AND server_seq=? AND hlc=?)
          ''', [row.id, row.owner, row.clinic, scope.patientId,
            row.serverSeq, row.hlc, row.entity, row.id, row.owner, row.clinic,
            scope.patientId, scope.generation, row.serverSeq, row.hlc]);
          if (db.queryFirst('SELECT changes() AS n')?['n'] != 1) {
            throw StateError('Synthetic revision changed at deletion');
          }
          db.execute('DELETE FROM sync_meta WHERE key=?',
            ['shadow:${row.entity}:${row.id}']);
          removed++;
          if (removed == 1) failAfterFirstDeleteForTest?.call();
        }
        // No old watermark may survive eviction. Removing the marker makes
        // later view-only opening cold; the next actual edit gets a new
        // generation and starts restoration from cursor zero.
        db.execute('DELETE FROM sync_meta WHERE key IN (?,?)',
            [scope.cursorKey, scope.resumeKey]);
        db.execute('''
          DELETE FROM active_patient_cache_activity
          WHERE owner_uid=? AND clinic_id=? AND patient_id=? AND generation=?
        ''', [qaEvictionOwner, scope.clinicId, scope.patientId, scope.generation]);
        if (db.queryFirst('SELECT changes() AS n')?['n'] != 1) {
          throw StateError('Synthetic generation changed at deletion');
        }
        return (status: SyntheticEvictionStatus.evicted, removed: removed);
      });
      if (result.status == SyntheticEvictionStatus.evicted) {
        _drained.remove(scope.cursorKey);
      }
      return result;
    } catch (_) {
      return (status: SyntheticEvictionStatus.rolledBack, removed: 0);
    } finally {
      _evicting = false;
    }
  }
}
