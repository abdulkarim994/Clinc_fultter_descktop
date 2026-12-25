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
import '../db/local_db.dart';
import 'pull.dart' show PullResume, kSyncMergeBatchSize, mergePage, reconstruct;
import 'conflict.dart' show mergeRemoteRow;
import 'sparse_cache_provenance.dart';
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
      '$_prefix${jsonEncode([ownerUid, clinicId, patientId, generation])}.cursor';
  String get resumeKey => '$cursorKey.resume';

  bool accepts(PullRow row) {
    if (isControl) return row.entity == 'settings' || row.entity == 'employees';
    if (row.entity == 'patients') return row.id == patientId;
    return _childEntities.contains(row.entity) &&
        '${row.payload['patient_id'] ?? ''}'.trim() == patientId &&
        '${row.clinicId ?? ''}' == clinicId;
  }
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
    pages++;
    if (page.rows.length < pageSize) {
      ctx.db.transaction(() {
        write(scope.cursorKey, '$upto');
        ctx.db.execute('DELETE FROM sync_meta WHERE key = ?', [scope.resumeKey]);
      });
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

/// Startup has no patient scope and performs no historical fallback. Settings
/// and employee configuration are the only rows this contract certifies;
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
  db.transaction(() {
    db.execute("DELETE FROM sync_meta WHERE key LIKE ?", ['$_prefix%']);
  });
}
