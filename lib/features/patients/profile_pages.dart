import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import '../../data/cloud/supabase_transport.dart';
import '../../data/sync/engine.dart';
import '../../data/sync/transport.dart';

class ProfileSection {
  PatientSearchCancellation? _signal;
  Future<void>? _flight;
  Map<String, dynamic>? _next;
  final _seen = <String>{};
  final _printKeys = <(String, String)>{};
  bool started = false;
  bool failed = false;
  int? count;
  bool get busy => _flight != null;
  bool get more => !started || _next != null;
}

/// Scoped to a single route. Only explicit printing can drain more than one
/// page. Requests from a retired scope cannot populate SQLite.
class ProfilePages extends ChangeNotifier {
  ProfilePages({
    required this.engine,
    required this.transport,
    required this.actor,
    required this.id,
    required this.owner,
    this.tenant,
    required this.clinic,
    required this.current,
  });
  final SyncEngine engine;
  final SupabaseTransport transport;
  final String actor, id, owner, clinic;
  final String? tenant;
  final bool Function() current;
  bool _disposed = false;
  int mergedRevision = 0;
  final _sections = <String, ProfileSection>{};
  ProfileSection section(String key) =>
      _sections.putIfAbsent(key, ProfileSection.new);
  bool get valid =>
      !_disposed &&
      !engine.ctx.isStaleEpoch &&
      actor == owner &&
      engine.ctx.db.getOwnerUid() == owner &&
      current();

  Map<String, dynamic>? totals;
  PatientSearchCancellation? _summary;
  Future<void> readSummary() async {
    if (!valid || _summary != null || !engine.ctx.isOnline()) return;
    final signal = _summary = PatientSearchCancellation();
    try {
      final data = await transport.patientView(
        id: id,
        clinic: clinic,
        cancel: signal,
      );
      if (!valid ||
          signal.isCancelled ||
          data['actor'] != actor ||
          data['tenant'] != (tenant ?? owner) ||
          data['version'] != 1 ||
          data['basic']?['id'] != id ||
          data['has_unlinked_name_matches'] != false) {
        return;
      }
      final money = data['known_financial_cents'];
      if (money is Map<String, dynamic> &&
          ['gross', 'paid', 'remaining'].every((k) => money[k] is int)) {
        totals = money;
        notifyListeners();
      }
    } catch (_) {
      // The local summary stays available independently of the visits.
    } finally {
      if (identical(_summary, signal)) _summary = null;
    }
  }

  Future<void> next(String key) {
    final state = section(key);
    if (!valid || !state.more) return Future.value();
    if (state._flight != null) return state._flight!;
    final signal = state._signal = PatientSearchCancellation();
    state.failed = false;
    final future = state._flight = Future.microtask(() async {
      bool accept() =>
          !signal.isCancelled && valid && identical(state._signal, signal);
      try {
        if (!accept()) return;
        if (!engine.ctx.isOnline()) throw StateError('Offline');
        final response = await transport.profilePage(
          id: id,
          clinic: clinic,
          owner: tenant ?? owner,
          actor: actor,
          section: key,
          cancel: signal,
          after: state._next,
        );
        if (!accept()) return;
        final cursor = jsonEncode(response.next);
        if (response.next != null && state._seen.contains(cursor)) {
          throw const FormatException('Profile cursor repeated');
        }
        // A concurrent change can move a row across a cursor. Never certify
        // an incomplete or duplicated print as the whole patient file.
        if (key == 'print') {
          final expected = state.count ?? response.count!;
          for (final row in response.rows) {
            if (!state._printKeys.add((row.entity, row.id))) {
              throw const FormatException('Print page overlap');
            }
          }
          if (state._printKeys.length > expected ||
              (response.next == null) !=
                  (state._printKeys.length == expected)) {
            throw const FormatException('Print source changed');
          }
        }
        if (engine.mergeProfileRows(response.rows, accept) > 0) {
          mergedRevision++;
        }
        if (!accept()) return;
        state.count ??= response.count;
        state.started = true;
        state._next = response.next;
        state._seen.add(cursor);
      } catch (_) {
        if (accept()) state.failed = true;
      } finally {
        if (identical(state._signal, signal)) {
          state._flight = null;
          state._signal = null;
          if (valid) notifyListeners();
        }
      }
    });
    notifyListeners();
    return future;
  }

  Future<bool>? _printing;
  Future<bool> preparePrint() =>
      _printing ??= _preparePrint().whenComplete(() => _printing = null);

  Future<bool> _preparePrint() async {
    final page = _sections['print'] = ProfileSection();
    try {
      while (valid && page.more) {
        await next('print');
        if (page.failed || !page.started) return false;
      }
      return valid && !page.more;
    } finally {
      page._printKeys.clear();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _summary?.cancel();
    for (final state in _sections.values) {
      state._signal?.cancel();
    }
    super.dispose();
  }
}
