/// Bounded, opt-in active-patient hydration. The host owns polling/lifecycle
/// and must only run this when using sparse replication. It never bootstraps
/// a whole account, advances the legacy cursor, creates an activity marker,
/// removes data, or certifies inventory completeness.
library;

import 'dart:async';

import '../cloud/membership_transport.dart' show MembershipRevokedException;
import '../db/active_patient_cache.dart';
import 'context.dart';
import 'sparse_sync.dart';

class ActivePatientHydrationResult {
  const ActivePatientHydrationResult({
    this.merged = 0,
    this.attemptedScopes = 0,
    this.incompleteScopes = 0,
    this.failedScopes = 0,
    this.hasMoreCandidates = false,
    this.completedScopes = const [],
  });

  final int merged;
  final int attemptedScopes;
  final int incompleteScopes;
  final int failedScopes;

  /// More markers remain in this sweep, not proof of replication backlog.
  final bool hasMoreCandidates;

  /// Exact generations whose pinned window finished. Recheck the marker and
  /// lifecycle before using these as a same-round push precondition.
  final List<SparseScope> completedScopes;
}

/// One round is limited in both local candidate selection and remote pages.
/// The host schedules future rounds after startup/user writes/reconnects; a
/// long or broken scope does not prevent later scopes being tried next round.
/// The cursor here is a local *scheduler* position, never a sync watermark.
class ActivePatientHydrator {
  ActivePatientHydrator(this.ctx, {
    this.requestTimeout = const Duration(seconds: 20),
  });

  final SyncContext ctx;
  final Duration requestTimeout;
  Future<ActivePatientHydrationResult>? _flight;
  String? _sweepOwner;
  (String, String)? _after;

  /// A single shared round. [isCurrent] must fence the host's current
  /// sparse-mode generation and lifecycle; the per-scope callback also
  /// rechecks account and active-marker generation before every merge.
  Future<ActivePatientHydrationResult> run({
    required bool Function() isCurrent,
    int maxScopes = 2,
    int pagesPerScope = 1,
    int pageSize = 50,
  }) {
    if (maxScopes < 1 || maxScopes > 8 ||
        pagesPerScope < 1 || pagesPerScope > 4 ||
        pageSize < 1 || pageSize > 100 ||
        requestTimeout <= Duration.zero) {
      throw ArgumentError('Invalid bounded hydration budget');
    }
    final existing = _flight;
    if (existing != null) return existing;
    final completer = Completer<ActivePatientHydrationResult>();
    _flight = completer.future;
    unawaited(() async {
      try {
        completer.complete(await _run(
          isCurrent: isCurrent,
          maxScopes: maxScopes,
          pagesPerScope: pagesPerScope,
          pageSize: pageSize,
        ));
      } catch (error, stack) {
        completer.completeError(error, stack);
      } finally {
        _flight = null;
      }
    }());
    return completer.future;
  }

  Future<ActivePatientHydrationResult> _run({
    required bool Function() isCurrent,
    required int maxScopes,
    required int pagesPerScope,
    required int pageSize,
  }) async {
    final owner = ctx.db.getOwnerUid();
    bool current() => !ctx.isStaleEpoch &&
        owner != null && owner.isNotEmpty &&
        ctx.db.getOwnerUid() == owner &&
        isCurrent() && ctx.isOnline();
    if (!current() || ctx.transport is! SparseSyncTransport) {
      return const ActivePatientHydrationResult();
    }
    if (_sweepOwner != owner) {
      _sweepOwner = owner;
      _after = null;
    }

    // Only exact existing registry IDs for this owner. A child with a legacy
    // alias, an absent registry row, a tombstone, or unknown clinic remains
    // unhydrated until an explicit identity resolution has made it safe.
    // No patient name, notes, history or other payload is read by the scheduler.
    final after = _after;
    final cache = ActivePatientCache(ctx.db);
    final candidates = ctx.db.query('''
      SELECT a.clinic_id, a.patient_id, a.generation
      FROM active_patient_cache_activity a
      WHERE a.owner_uid = ?
        AND a.clinic_id <> '' AND a.patient_id <> '' AND a.generation <> ''
        AND EXISTS (
          SELECT 1 FROM patients p
          WHERE p.id = a.patient_id AND p.owner_uid = a.owner_uid
            AND p._deleted = 0
        )
        ${after == null ? '' : 'AND (a.clinic_id, a.patient_id) > (?, ?)'}
      ORDER BY a.clinic_id, a.patient_id LIMIT ?
    ''', [
      owner,
      if (after != null) ...[after.$1, after.$2],
      maxScopes + 1,
    ]);
    final more = candidates.length > maxScopes;
    var attempted = 0;
    var merged = 0;
    var incomplete = 0;
    var failed = 0;
    final completed = <SparseScope>[];

    for (final candidate in candidates.take(maxScopes)) {
      // Host UI has priority; yield before starting another request.
      await Future<void>.delayed(Duration.zero);
      if (!current()) break;
      final clinic = candidate['clinic_id'] as String;
      final pid = candidate['patient_id'] as String;
      final generation = candidate['generation'] as String;
      _after = (clinic, pid);
      var accepting = true;
      bool currentScope() {
        if (!accepting || !current()) return false;
        final marker = cache.activity(clinicId: clinic, patientId: pid);
        if (marker?['generation'] != generation) return false;
        // The exact registry row may be removed or invalidated while a
        // request was in flight. Do not refill it with a delayed page.
        return ctx.db.queryFirst('''
          SELECT 1 AS present FROM patients
          WHERE id = ? AND owner_uid = ? AND _deleted = 0
        ''', [pid, owner]) != null;
      }

      if (!currentScope()) continue;
      attempted++;
      try {
        final scope = SparseScope.patient(
          ownerUid: owner!,
          clinicId: clinic,
          patientId: pid,
          generation: generation,
        );
        final result = await pullSparseScope(
          ctx, scope,
          isScopeCurrent: currentScope,
          maxPages: pagesPerScope,
          pageSize: pageSize,
        ).timeout(requestTimeout, onTimeout: () {
          // timeout() does not itself cancel a Future. Fence delayed merges
          // and cursor writes explicitly, even after this round completes.
          accepting = false;
          throw TimeoutException('Active patient hydration timed out');
        });
        merged += result.merged;
        if (!result.complete) {
          incomplete++;
        } else if (currentScope()) {
          completed.add(scope);
        }
      } on MembershipRevokedException {
        // Let the engine apply its authoritative revocation handling.
        rethrow;
      } catch (_) {
        // Keep failure counts only; do not log patient IDs or payloads.
        failed++;
      } finally {
        accepting = false;
      }
    }

    // A complete sweep wraps next round. If canceled before finishing all
    // candidates preserve the last attempted key so re-entry remains fair.
    if (current() && !more) _after = null;
    return ActivePatientHydrationResult(
      merged: merged,
      attemptedScopes: attempted,
      incompleteScopes: incomplete,
      failedScopes: failed,
      hasMoreCandidates: more,
      completedScopes: List.unmodifiable(completed),
    );
  }
}
