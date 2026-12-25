/// Bounded, local-only eviction of exact sparse appointment materializations.
/// Disabled by default. A host must establish that all appointment consumers
/// tolerate incomplete local coverage, AND retain an exclusive idle fence
/// through the final synchronous transaction. Existing global/canonical
/// readers are not such a host. This is not general clinical/cache cleanup.
library;

import 'review_note_protection.dart' show hasUnresolvedReviewNotes;
import 'dart:async';
import 'dart:convert';

import '../db/active_patient_cache.dart';
import '../db/local_db.dart';
import 'account_epoch.dart';
import 'context.dart';
import 'entities.dart';
import 'selective_cache_dry_run.dart' show CacheProofReader;
import 'selective_cache_policy.dart';
import 'selective_cache_proof.dart';
import 'sparse_sync.dart';

enum SelectiveEvictionStatus { evicted, blocked, changed, unconfirmed, rolledBack }
typedef SelectiveEvictionResult = ({SelectiveEvictionStatus status, int removed});
typedef _Captured = ({
  PatientCacheSnapshot snapshot, int cursor, int registrySeq, String registryHlc,
});

class SelectiveAppointmentEviction {
  SelectiveAppointmentEviction({
    required this.context,
    required this.readProof,
    required this.isIdle,
    required this.isDrained,
    this.coverageCertified = _notCertified,
    this.idleAge = selectiveCacheIdleAge,
    this.proofTimeout = const Duration(seconds: 15),
  }) {
    if (idleAge < selectiveCacheIdleAge || proofTimeout <= Duration.zero ||
        proofTimeout > const Duration(seconds: 15)) {
      throw ArgumentError('Invalid selective eviction policy');
    }
  }

  final SyncContext context;
  final CacheProofReader readProof;
  final bool Function() isIdle;
  /// Must verify the current generation's full pinned-window drain, not
  /// merely the presence of a persisted cursor.
  final bool Function(SparseScope) isDrained;
  /// Host-wide certification of sparse-compatible consumers and idle fence.
  /// False by default; in the current app its legacy consumers require false.
  final bool Function() coverageCertified;
  final Duration idleAge, proofTimeout;
  static bool _notCertified() => false;
  LocalDb get db => context.db;
  bool _evicting = false;
  String? lastBlocker;

  _Captured? _block(String reason) {
    lastBlocker = reason;
    return null;
  }

  bool _current(SparseScope scope) => !context.isStaleEpoch &&
      context.sparseReplication && db.getOwnerUid() == scope.ownerUid &&
      scope.ownerUid.isNotEmpty && !scope.isControl &&
      ActivePatientCache(db).activity(
        clinicId: scope.clinicId!, patientId: scope.patientId!,
      )?['generation'] == scope.generation;

  bool _exists(String sql, [List<Object?> values = const []]) =>
      db.queryFirst(sql, values) != null;

  _Captured? _capture(
    SparseScope scope, DateTime now,
    Set<CacheProtection>? Function() runtimeProtections,
  ) {
    if (!_current(scope) || !context.isOnline() || !isIdle() ||
        !coverageCertified() || !isDrained(scope)) {
      return _block('scope_or_window_not_drained');
    }
    // Unknown runtime visibility/lock state is not permission to delete.
    if (hasUnresolvedReviewNotes(db)) return _block('review_note_pending');
    final runtime = runtimeProtections();
    if (runtime == null || runtime.isNotEmpty) {
      return _block('runtime_protected_or_unknown');
    }
    final cursor = int.tryParse('${db.queryFirst(
      'SELECT value FROM sync_meta WHERE key = ?', [scope.cursorKey])?['value'] ?? ''}');
    if (cursor == null || cursor <= 0 ||
        _exists('SELECT 1 FROM sync_meta WHERE key = ?', [scope.resumeKey])) {
      return _block('cursor_not_pinned_and_drained');
    }
    // This device DB must never carry whole-account/legacy coverage,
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
    // Conservatively, on this shared device database, any pending change or unresolved
    // dependency anywhere protects the candidate, including unknown ownership.
    if (_exists("SELECT 1 FROM sync_queue WHERE IFNULL(status,'pending') <> 'done' LIMIT 1") ||
        _exists('SELECT 1 FROM pending_uploads LIMIT 1') ||
        _exists('SELECT 1 FROM audit_events WHERE IFNULL(pushed,0) <> 1 LIMIT 1')) {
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
    if (_exists('SELECT 1 FROM active_patient_appointment_snapshot WHERE owner_uid=? AND clinic_id=? AND patient_id=? LIMIT 1',
          [scope.ownerUid,clinic,patient]) ||
        _exists('SELECT 1 FROM active_patient_appointment_suppressed WHERE owner_uid=? AND clinic_id=? AND patient_id=? LIMIT 1',
          [scope.ownerUid,clinic,patient])) {
      return _block('independent_namespace_owned');
    }
    final registry = db.queryFirst('''
      SELECT id,name,owner_uid,clinic_id,patient_id,_dirty,_deleted,server_seq,_hlc
      FROM patients WHERE id = ? LIMIT 1
    ''', [patient]);
    if (registry == null || registry['owner_uid'] != scope.ownerUid ||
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
    // Until all clinical/financial consumers support sparse coverage, this
    // deliberately excludes any generation containing records or prosthetics.
    for (final table in const ['records', 'prosthetics']) {
      if (_exists('SELECT 1 FROM $table WHERE patient_id=? OR patient_name=? LIMIT 1', [patient, name])) {
        return _block('unsupported_clinical_dependency');
      }
    }
    for (final table in const ['appointments']) {
      // Appointment extras may encode recurrence groups or dependencies.
      // They are not supported by this closed subset.
      // Alias matches are considered blockers only, never attributed to
      // this patient. The hard row limit also rejects a partial inventory.
      final candidates = db.query('''
        SELECT id,owner_uid,clinic_id,patient_id,_dirty,_deleted,
          server_seq,_hlc,data
        FROM $table WHERE patient_id = ? OR patient_name = ? LIMIT ?
      ''', [patient, name, selectiveCacheProofMaxRows + 1 - rows.length]);
      for (final row in candidates) {
        if (row['owner_uid'] != scope.ownerUid || row['clinic_id'] != clinic ||
            row['patient_id'] != patient || row['_dirty'] != 0 ||
            row['_deleted'] != 0 ||
            row['server_seq'] is! int || (row['server_seq'] as int) <= 0 ||
            row['_hlc'] is! String || (row['_hlc'] as String).isEmpty ||
            row['id'] is! String || (row['id'] as String).isEmpty) {
          return _block('child_scope_or_revision');
        }
        // Closed appointment payload contract. Any unfamiliar extra fields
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
          owner: scope.ownerUid, clinic: clinic, entity: table,
          id: row['id'] as String, serverSeq: row['server_seq'] as int,
          hlc: row['_hlc'] as String, deleted: false,
        );
        final provenance = db.queryFirst('''
          SELECT 1 FROM active_patient_cache_provenance
          WHERE entity=? AND row_id=? AND +owner_uid=? AND clinic_id=?
            AND patient_id=? AND generation=? AND server_seq=? AND hlc=?
        ''', [table, revision.id, scope.ownerUid, clinic, patient,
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
      WHERE +owner_uid=? AND clinic_id=? AND patient_id=? AND generation=?
    ''', [scope.ownerUid, clinic, patient, scope.generation])?['n'];
    if (rows.isEmpty || count != rows.length) {
      return _block('incomplete_provenance_inventory');
    }
    if (!_onlyExactInitialImportWitnesses(rows, scope)) {
      return _block('actual_or_unknown_conflict');
    }
    final snapshot = PatientCacheSnapshot(
      owner: scope.ownerUid, clinic: clinic, patientId: patient,
      accountEpoch: currentAccountEpoch, generation: scope.generation!,
      lastMutation: DateTime.fromMillisecondsSinceEpoch(mutationMs),
      inventoryComplete: true, protections: const {}, rows: rows,
    );
    if (evaluateCacheCandidate(snapshot, owner: scope.ownerUid,
        clinic: clinic, accountEpoch: currentAccountEpoch, now: now,
        online: context.isOnline(), idle: isIdle(), idleAge: idleAge) != CacheEligibility.candidate) {
      return _block('retention_or_snapshot_protected');
    }
    return (snapshot: snapshot, cursor: cursor, registrySeq: registry['server_seq'] as int,
      registryHlc: registry['_hlc'] as String);
  }

  /// Initial inserts in the field merge path also create a conflict_log
  /// recoverability witness, with no competing local value (JSON null).
  /// Permit only this exact initial import witness matching the candidate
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
  /// local transaction. Only a capability-certified host may call this; no remote write exists.
  Future<SelectiveEvictionResult> evict(
    SparseScope scope, {
    required DateTime now,
    required Set<CacheProtection>? Function() runtimeProtections,
  }) async {
    if (_evicting || db.isInTransaction) {
      return (status: SelectiveEvictionStatus.blocked, removed: 0);
    }
    _evicting = true;
    try {
      lastBlocker = null;
      final before = db.transaction(() => _capture(scope, now, runtimeProtections));
      if (before == null) return (status: SelectiveEvictionStatus.blocked, removed: 0);
      List<CacheRowRevision>? proof;
      try {
        proof = await readProof(
          owner: scope.ownerUid, clinic: scope.clinicId!,
          rows: before.snapshot.rows,
        ).timeout(proofTimeout);
      } catch (_) {
        return (status: SelectiveEvictionStatus.unconfirmed, removed: 0);
      }
      if (db.isInTransaction) {
        return (status: SelectiveEvictionStatus.changed, removed: 0);
      }
      final result = db.transaction(() {
        final after = _capture(scope, now, runtimeProtections);
        if (after == null || after.cursor != before.cursor ||
            after.registrySeq != before.registrySeq ||
            after.registryHlc != before.registryHlc) {
          return (status: SelectiveEvictionStatus.changed, removed: 0);
        }
        final verdict = verifyCacheCandidate(
          before: before.snapshot, current: after.snapshot,
          exactServerRows: proof, owner: scope.ownerUid, clinic: scope.clinicId,
          accountEpoch: currentAccountEpoch, now: now, online: context.isOnline(), idle: isIdle(),
          idleAge: idleAge,
        );
        if (verdict != CacheEligibility.candidate) {
          return (status: verdict == CacheEligibility.unconfirmedRemotely
              ? SelectiveEvictionStatus.unconfirmed : SelectiveEvictionStatus.changed,
            removed: 0);
        }
        var removed = 0;
        for (final row in after.snapshot.rows) {
          if (row.entity != 'appointments') {
            throw StateError('Unsupported deletion entity');
          }
          db.execute('''
            DELETE FROM appointments WHERE id=? AND +owner_uid=? AND clinic_id=?
             AND patient_id=? AND _dirty=0 AND _deleted=0 AND server_seq=? AND _hlc=?
             AND EXISTS (SELECT 1 FROM active_patient_cache_provenance
               WHERE entity=? AND row_id=? AND +owner_uid=? AND clinic_id=?
                AND patient_id=? AND generation=? AND server_seq=? AND hlc=?)
          ''', [row.id, row.owner, row.clinic, scope.patientId,
            row.serverSeq, row.hlc, row.entity, row.id, row.owner, row.clinic,
            scope.patientId, scope.generation, row.serverSeq, row.hlc]);
          if (db.queryFirst('SELECT changes() AS n')?['n'] != 1) {
            throw StateError('Revision changed at deletion');
          }
          db.execute('DELETE FROM sync_meta WHERE key=?',
            ['shadow:${row.entity}:${row.id}']);
          removed++;
        }
        // No old watermark may survive eviction. Removing the marker makes
        // later view-only opening cold; the next actual edit gets a new
        // generation and starts restoration from cursor zero.
        db.execute('DELETE FROM sync_meta WHERE key IN (?,?)',
            [scope.cursorKey, scope.resumeKey]);
        db.execute('''
          DELETE FROM active_patient_cache_activity
          WHERE +owner_uid=? AND clinic_id=? AND patient_id=? AND generation=?
        ''', [scope.ownerUid, scope.clinicId, scope.patientId, scope.generation]);
        if (db.queryFirst('SELECT changes() AS n')?['n'] != 1) {
          throw StateError('Generation changed at deletion');
        }
        return (status: SelectiveEvictionStatus.evicted, removed: removed);
      });
      return result;
    } catch (_) {
      return (status: SelectiveEvictionStatus.rolledBack, removed: 0);
    } finally {
      _evicting = false;
    }
  }
}
