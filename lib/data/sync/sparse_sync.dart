/// Opt-in, scoped replication for a thin remote patient directory.
///
/// This is deliberately separate from the legacy global replication cursor:
/// neither a control scope nor an active-patient scope proves the local
/// financial/appointment/history replica is complete. Do not wire this into
/// normal startup until all such views use scoped reads and mutation activation
/// provides an exact patient/clinic generation. In particular do not report
/// these watermarks to the global compaction/archive tracker.
library;

import 'dart:async';
import 'dart:convert';

import 'context.dart';
import 'db_sync.dart' show getDirtyRows;
import '../db/local_db.dart';
import 'pull.dart' show PullResume, kSyncMergeBatchSize, mergePage, reconstruct;
import 'conflict.dart' show mergeRemoteRow;
import 'sparse_cache_provenance.dart';
import 'independent_appointment_snapshot.dart';
import 'independent_runtime_fence.dart';
import 'sparse_write_conflicts.dart';
import 'transport.dart';

/// A separate capability; unavailable RPCs must fail, not fall back to a full
/// account pull. The directory itself is obtained from its thin paged RPC.
abstract interface class SparseSyncTransport {
  Future<PullPage> pullSparseScope({
    required int lower,
    required int? pageTxid,
    required int pageSeq,
    required int? upto,
    required int limit,
    String? patientId,
    String? clinicId,
  });
}

const _prefix = 'sync.sparse.v1.';
const _controlPrefix = 'sync.sparse.v2.control.';
const kSparsePageSize = 500;
const _childEntities = {
  'records', 'prosthetics', 'debts', 'appointments', 'xrays', 'queue_patients',
};

/// Exact identity only; the caller must resolve clinic-less/name-only markers
/// safely before opening a patient scope. A new cache generation is a new
/// scope: an old cursor cannot certify a newly hydrated or evicted cache.
class SparseScope {
  const SparseScope.control({required this.ownerUid})
      : clinicId = null, patientId = null, generation = null;

  SparseScope.patient({
    required this.ownerUid,
    required String clinicId,
    required String patientId,
    required String generation,
  })  : clinicId = _requiredScopePart(clinicId),
        patientId = _requiredScopePart(patientId),
        generation = _requiredScopePart(generation);

  final String ownerUid;
  final String? clinicId;
  final String? patientId;
  final String? generation;

  bool get isControl => patientId == null;

  String get cursorKey =>
      '${isControl ? _controlPrefix : _prefix}${jsonEncode([ownerUid, clinicId, patientId, generation])}.cursor';
  String get resumeKey => '$cursorKey.resume';

  bool accepts(PullRow row) {
    if (isControl) {
      return row.entity == 'settings' &&
          sparseControlSettingAllowed(row.id, row.payload, row.deleted);
    }
    if (row.entity == 'patients') return row.id == patientId;
    return _childEntities.contains(row.entity) &&
        '${row.payload['patient_id'] ?? ''}'.trim() == patientId &&
        '${row.clinicId ?? ''}' == clinicId;
  }
}

/// The server deliberately refuses staff/membership/legacy-only setup rather
/// than treating absence of their rows as permission to enter the shell.
class SparseControlUnsupportedException implements Exception {
  const SparseControlUnsupportedException();
}

const _controlLeafIds = {
  'cfg:s:centerName', 'cfg:s:bookingSystem', 'cfg:s:setupStep',
  'cfg:s:setupRateChoicePending', 'cfg:s:setupLabsPending',
  'cfg:s:setupLogoPending', 'cfg:s:setupCurrencyPending',
  'cfg:s:currency', 'cfg:s:autoSync',
};

const _controlMetadata = {
  'id', 'value', 'clinic_id', '_hlc', '_origin', '_mod', '_deleted',
};

/// Same positive allowlist as app_private.sparse_control_setting_allowed.
/// Never project part of a canonical row and then merge it as a full value.
bool sparseControlSettingAllowed(String id, Map<String, Object?> payload,
    bool deleted) {
  if (utf8.encode(id).length > 768 ||
      payload.keys.any((key) => !_controlMetadata.contains(key)) ||
      (payload.containsKey('id') && payload['id'] != id)) {
    return false;
  }
  for (final e in payload.entries) {
    if (e.key != 'value' && e.value != null &&
        e.value is! String && e.value is! num && e.value is! bool) {
      return false;
    }
  }
  try {
    if (utf8.encode(jsonEncode(payload)).length > 4096) return false;
  } catch (_) { return false; }
  final v = payload['value'];
  const clinicPrefix = 'cfg:l:clinics:';
  if (id.startsWith(clinicPrefix)) {
    final slug = id.substring(clinicPrefix.length);
    if (slug.isEmpty || slug.contains(':') || slug.contains('.')) return false;
    if (deleted && v == null) return true;
    if (v is! Map || v.keys.any((k) => k != 'v' && k != 'o') ||
        !v.containsKey('v') || (v.containsKey('o') && v['o'] is! num)) {
      return false;
    }
    final x = v['v'];
    if (slug == '__empty__') return x == null;
    return x is String && x.trim().isNotEmpty &&
        utf8.encode(x).length <= 512 &&
        slug == x.replaceAll('~', '~0').replaceAll('.', '~1').replaceAll(':', '~2');
  }
  if (!_controlLeafIds.contains(id)) return false;
  if (deleted && v == null) return true;
  if (v is! Map || v.length != 1 || !v.containsKey('v')) return false;
  final x = v['v'];
  switch (id) {
    case 'cfg:s:centerName':
      return x is String && utf8.encode(x).length <= 512;
    case 'cfg:s:bookingSystem':
      return x == 'traditional' || x == 'queue';
    case 'cfg:s:setupStep':
      return x is int && x >= 0 && x <= 3;
    case 'cfg:s:currency':
      return x is String && utf8.encode(x).length <= 64;
    default:
      return x is bool;
  }
}

/// Use the same control boundary when pushing existing dirty settings. In
/// particular never push an app.config/clinical map which was not reconciled
/// by this scoped pull.
bool sparseControlDirtySettingAllowed(Row row) {
  final id = row['id'];
  if (id is! String) return false;
  Object? value = row['value'];
  if (value is String) {
    try { value = jsonDecode(value); } catch (_) { return false; }
  }
  return sparseControlSettingAllowed(id, {
    'id': id, 'value': value, 'clinic_id': row['clinic_id'],
    '_hlc': row['_hlc'], '_origin': row['_origin'],
  }, row['_deleted'] == 1 || row['_deleted'] == true);
}

String _requiredScopePart(String value) {
  if (value.isEmpty || value.trim() != value) {
    throw ArgumentError('Invalid sparse scope');
  }
  return value;
}

class SparsePullResult {
  const SparsePullResult({
    required this.merged,
    required this.pages,
    required this.complete,
  });
  final int merged;
  final int pages;
  final bool complete;
}

final _scopeFlights = Expando<Map<String, Future<SparsePullResult>>>(
    'sparseScopeFlights');

/// Single-flight within an account/context and exact cache generation.
Future<SparsePullResult> pullSparseScope(
  SyncContext ctx,
  SparseScope scope, {
  required bool Function() isScopeCurrent,
  int maxPages = 8,
  int pageSize = kSparsePageSize,
}) {
  final flights = _scopeFlights[ctx] ??= <String, Future<SparsePullResult>>{};
  final key = scope.cursorKey;
  final existing = flights[key];
  if (existing != null) return existing;
  final runtime=IndependentMaintenanceRuntime.of(ctx.db);
  final activity=runtime.beginActivity();
  runtime.beginScope(key);
  final completer = Completer<SparsePullResult>();
  flights[key] = completer.future;
  unawaited(() async {
    try {
      completer.complete(await _pullSparseScope(
        ctx, scope, isScopeCurrent: isScopeCurrent,
        maxPages: maxPages, pageSize: pageSize,
      ));
    } catch (error, stack) {
      completer.completeError(error, stack);
    } finally {
      flights.remove(key);
      activity.close();
    }
  }());
  return completer.future;
}

/// Drain only one identified scope for at most [maxPages] pages. The cursor
/// advances after a pinned window fully commits. Neither an error nor an
/// eviction may certify an incomplete scope. Even when the epoch is current,
/// [isScopeCurrent] must recheck the active cache generation before each batch
/// so an eviction while a network response is pending cannot refill it.
Future<SparsePullResult> _pullSparseScope(
  SyncContext ctx,
  SparseScope scope, {
  required bool Function() isScopeCurrent,
  required int maxPages,
  required int pageSize,
}) async {
  if (pageSize < 1 || pageSize > kSparsePageSize || maxPages < 1) {
    throw ArgumentError('Invalid sparse page budget');
  }
  final transport = ctx.transport;
  if (transport is! SparseSyncTransport) {
    throw UnsupportedError('Scoped sync unavailable; full pull not attempted');
  }
  bool current() => !ctx.isStaleEpoch &&
      scope.ownerUid.isNotEmpty &&
      ctx.db.getOwnerUid() == scope.ownerUid &&
      isScopeCurrent();

  var merged = 0;
  var pages = 0;
  SparsePullResult incomplete() =>
      SparsePullResult(merged: merged, pages: pages, complete: false);
  if (!current() || !ctx.isOnline()) return incomplete();

  String? read(String key) => ctx.db.queryFirst(
      'SELECT value FROM sync_meta WHERE key = ?', [key])?['value'] as String?;

  void write(String key, String value) => ctx.db.execute(
      'INSERT OR REPLACE INTO sync_meta(key,value,user_id,updated_at) '
      "VALUES (?,?,?,datetime('now'))", [key, value, scope.ownerUid]);

  final lower = int.tryParse(read(scope.cursorKey) ?? '0');
  if (lower == null || lower < 0) throw const FormatException('Invalid scoped cursor');
  final resume = PullResume.decode(read(scope.resumeKey));
  int? upto;
  int? pageTxid;
  var pageSeq = 0;
  if (resume != null && resume.lower == lower) {
    upto = resume.upto;
    pageTxid = resume.pageTxid;
    pageSeq = resume.pageSeq;
  }

  for (var p = 0; p < maxPages; p++) {
    if (!current()) return incomplete();
    final page = await (transport as SparseSyncTransport).pullSparseScope(
      lower: lower, pageTxid: pageTxid, pageSeq: pageSeq, upto: upto,
      limit: pageSize, patientId: scope.patientId, clinicId: scope.clinicId,
    );
    if (!current()) return incomplete();
    upto ??= page.safe;
    if (page.safe != upto || page.safe <= 0 || page.safe < lower ||
        page.rows.length > pageSize) {
      throw const FormatException('Invalid scoped window');
    }

    // Validate the *entire* returned page before any write. No broad or stale
    // response is a successful scoped response, even if the server misbehaves.
    var lastTxid = pageTxid;
    var lastSeq = pageSeq;
    for (final row in page.rows) {
      if (!scope.accepts(row) || row.id.isEmpty ||
          row.txid < lower || row.txid >= upto || row.serverSeq <= 0 ||
          (lastTxid != null && (row.txid < lastTxid ||
              (row.txid == lastTxid && row.serverSeq <= lastSeq)))) {
        throw const FormatException('Invalid row in scoped window');
      }
      lastTxid = row.txid;
      lastSeq = row.serverSeq;
    }

    for (var start = 0; start < page.rows.length; start += kSyncMergeBatchSize) {
      await Future<void>.delayed(Duration.zero);
      if (!current()) return incomplete();
      final end = start + kSyncMergeBatchSize;
      final batch = page.rows.sublist(
          start, end > page.rows.length ? page.rows.length : end);
      if (scope.isControl) {
        merged += mergePage(ctx, batch);
      } else {
        // A scoped patient's data and provenance are committed together.
        // No legacy nontransactional salvage fallback is allowed here.
        ctx.db.transaction(() {
          for (final row in batch) {
            if (ctx.sparseReplication && ctx.independentAppointmentCache &&
                consumeIndependentAppointment(ctx.db,
                  (owner:scope.ownerUid,clinic:scope.clinicId!,patient:scope.patientId!,
                    generation:scope.generation!),row)) {
              ctx.receive(row.hlc);
              continue;
            }
            mergeWithSparseProvenance(
              ctx.db, owner: scope.ownerUid, clinic: scope.clinicId!,
              patientId: scope.patientId!, generation: scope.generation!,
              remote: row,
              merge: () => mergeRemoteRow(ctx, row.entity, reconstruct(row)),
            );
          }
        });
        ctx.touchedEntities.addAll(batch.map((row) => row.entity));
        merged += batch.length;
      }
    }
    if (!current()) return incomplete();
    if (scope.isControl && ctx.sparseReplication) {
      // Even when the remote page was empty, dirty control settings lack
      // an atomic revision protocol and cannot be security/setup evidence.
      for (final setting in getDirtyRows(ctx.db,'settings')) {
        if (sparseControlDirtySettingAllowed(setting)) {
          recordSparseWriteBlock(ctx,'settings',setting,
              reason:'control_revision_protocol_required');
        }
      }
      if (sparseWriteBlockedKeys(ctx.db).any((key) => key.startsWith('settings:'))) {
        // Pending rows and durable markers have committed, cursor has not.
        throw const SparseControlUnsupportedException();
      }
    }
    pages++;
    if (page.rows.length < pageSize) {
      ctx.db.transaction(() {
        write(scope.cursorKey, '$upto');
        ctx.db.execute('DELETE FROM sync_meta WHERE key = ?', [scope.resumeKey]);
      });
      if(ctx.independentAppointmentCache && !scope.isControl && current()) {
        IndependentMaintenanceRuntime.of(ctx.db).recordDrained(owner:scope.ownerUid,
          clinic:scope.clinicId!,patient:scope.patientId!,generation:scope.generation!,
          cursor:scope.cursorKey,resume:scope.resumeKey,value:'$upto');
      }
      return SparsePullResult(merged: merged, pages: pages, complete: true);
    }
    // The keyset position is durable only after all rows have committed.
    pageTxid = lastTxid;
    pageSeq = lastSeq;
    write(scope.resumeKey, PullResume(
        lower: lower, upto: upto, pageTxid: pageTxid!, pageSeq: pageSeq).encode());
  }
  return incomplete();
}

/// Startup has no patient scope and performs no historical fallback. Bounded split settings
/// are the only rows this contract certifies;
/// license/entitlement checks and thin list retrieval remain independent.
Future<SparsePullResult> pullSparseStartup(
  SyncContext ctx, {
  required String ownerUid,
  required bool Function() isScopeCurrent,
}) => pullSparseScope(ctx, SparseScope.control(ownerUid: ownerUid),
    isScopeCurrent: isScopeCurrent);

/// Repair only the scoped read positions. Pending rows, cache generations,
/// the global cursor and all financial coverage metadata remain untouched.
void resetSparseReadPositions(LocalDb db) {
  IndependentMaintenanceRuntime.of(db).invalidate();
  db.transaction(() {
    db.execute('DELETE FROM sync_meta WHERE key LIKE ? OR key LIKE ?',
        ['$_prefix%', '$_controlPrefix%']);
  });
}
