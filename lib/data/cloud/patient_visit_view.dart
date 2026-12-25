import 'dart:async';

import '../sync/transport.dart';

const patientViewRequestTimeout = Duration(seconds: 15);
const patientViewMaxAutomaticRetries = 2;

class PatientViewTransientException implements Exception {
  const PatientViewTransientException();
}

/// An exact-ID server page is not a complete patient archive. In particular,
/// identity resolution for historical unlinked records remains unverified.
class PatientVisitViewCursor {
  const PatientVisitViewCursor(this.txid, this.id);
  final int txid;
  final String id;
}

class PatientVisitViewRow {
  const PatientVisitViewRow({
    required this.id,
    required this.txid,
    required this.deleted,
    required this.payload,
  });
  final String id;
  final int txid;
  final bool deleted;
  final JsonMap payload;
}

class PatientVisitViewPage {
  PatientVisitViewPage({
    required List<PatientVisitViewRow> rows,
    required this.next,
    required this.hasUnlinkedNameMatches,
  }) : rows = List.unmodifiable(rows);

  final List<PatientVisitViewRow> rows;
  final PatientVisitViewCursor? next;
  final bool hasUnlinkedNameMatches;
  bool get legacyIdentityVerified => false;

  // Tombstones affect cursor position but are never displayed as visits.
  Iterable<PatientVisitViewRow> get visibleRows =>
      rows.where((row) => !row.deleted);

  static PatientVisitViewPage decode(
    Object? data, {
    required String patientId,
    required String tenantId,
    required String? clinicId,
    required int limit,
    PatientVisitViewCursor? after,
  }) {
    Never malformed() => throw const FormatException('Invalid visit view page');
    if (data is! Map ||
        data['identity_scope'] != 'exact_registry_id' ||
        data['legacy_resolution'] != 'unverified' ||
        data['has_unlinked_name_matches'] is! bool ||
        data['has_more'] is! bool ||
        data['rows'] is! List) {
      malformed();
    }
    final raw = data['rows'] as List;
    if (raw.length > limit) malformed();
    final rows = <PatientVisitViewRow>[];
    final ids = <String>{};
    for (final value in raw) {
      if (value is! Map ||
          value['entity'] != 'records' ||
          value['user_id'] != tenantId ||
          (clinicId != null && value['clinic_id'] != clinicId) ||
          value['id'] is! String ||
          value['txid'] is! int ||
          value['_deleted'] is! bool ||
          value['payload'] is! Map) {
        malformed();
      }
      final id = value['id'] as String;
      final txid = value['txid'] as int;
      final payload = Map<String, Object?>.from(value['payload'] as Map);
      if (id.isEmpty ||
          payload['patient_id'] is! String ||
          (payload['patient_id'] as String).trim() != patientId ||
          !ids.add(id) ||
          (after != null && (txid < after.txid ||
              (txid == after.txid && id == after.id))) ||
          (rows.isNotEmpty && txid < rows.last.txid)) {
        malformed();
      }
      rows.add(PatientVisitViewRow(
        id: id,
        txid: txid,
        deleted: value['_deleted'] as bool,
        payload: Map.unmodifiable(payload),
      ));
    }
    PatientVisitViewCursor? next;
    final rawNext = data['next'];
    if (data['has_more'] == true) {
      if (rows.length != limit || rows.isEmpty || rawNext is! Map ||
          rawNext['txid'] != rows.last.txid ||
          rawNext['id'] != rows.last.id) {
        malformed();
      }
      next = PatientVisitViewCursor(rows.last.txid, rows.last.id);
    } else if (rawNext != null) {
      malformed();
    }
    return PatientVisitViewPage(
      rows: rows,
      next: next,
      hasUnlinkedNameMatches: data['has_unlinked_name_matches'] as bool,
    );
  }
}

abstract interface class PatientVisitViewTransport {
  Future<PatientVisitViewPage> fetchPatientVisitView({
    required String patientId,
    required String tenantId,
    String? clinicId,
    PatientVisitViewCursor? after,
    int limit = 20,
    required PatientSearchCancellation cancellation,
  });
}

/// View-only session: at most one bounded page retained in memory. It never
/// receives repositories, a SyncEngine, or SQLite; explicit edit hydration is
/// a different workflow. Create a new session after a scope or auth change.
/// Account/clinic lifecycle owners should call close() immediately when the
/// view becomes hidden or the scope changes, and observe isScopeCurrent.
class PatientVisitViewSession {
  PatientVisitViewSession({
    required this.transport,
    required this.patientId,
    required this.tenantId,
    this.clinicId,
    required this.isScopeCurrent,
    this.onChanged,
    this.retryBaseDelay = const Duration(milliseconds: 250),
  });

  final PatientVisitViewTransport transport;
  final String patientId;
  final String tenantId;
  final String? clinicId;
  final bool Function() isScopeCurrent;
  final void Function()? onChanged;
  final Duration retryBaseDelay;
  PatientVisitViewPage? _page;
  PatientVisitViewCursor? _requestedAfter;
  PatientSearchCancellation? _active;
  PatientSearchCancellation? _activeRequest;
  Future<void>? _running;
  bool _failed = false;
  bool _closed = false;

  bool get _valid => !_closed && isScopeCurrent();
  PatientVisitViewPage? get page => _valid ? _page : null;
  bool get isLoading => _valid && _active != null;
  bool get hasError => _valid && _failed;

  Future<void> open() => _load(null);
  Future<void> next() {
    final cursor = page?.next;
    return cursor == null ? Future<void>.value() : _load(cursor);
  }
  Future<void> retry() =>
      hasError ? _load(_requestedAfter) : Future<void>.value();

  Future<void> _load(PatientVisitViewCursor? after) {
    if (!_valid) {
      close();
      return Future<void>.value();
    }
    final running = _running;
    if (running != null) return running;
    final cancellation = PatientSearchCancellation();
    _active = cancellation;
    _requestedAfter = after;
    _failed = false;
    final completer = Completer<void>();
    _running = completer.future;
    onChanged?.call();
    // The result is memory-only and cancellation wins even if the transport
    // does not support an actual HTTP abort. Observe the work's errors.
    unawaited(_perform(after, cancellation).whenComplete(() {
      if (!completer.isCompleted) completer.complete();
    }));
    return completer.future;
  }

  Future<void> _perform(
    PatientVisitViewCursor? after,
    PatientSearchCancellation cancellation,
  ) async {
    try {
      if (!_valid || cancellation.isCancelled) return;
      for (var attempt = 0; ; attempt++) {
        if (!_valid || cancellation.isCancelled) return;
        final requestCancellation = PatientSearchCancellation();
        _activeRequest = requestCancellation;
        // Do not cancel the shared HTTP/token client or another view.
        final cancellationRelay = cancellation.whenCancelled.then((_) {
          requestCancellation.cancel();
        });
        try {
          final result = await Future.any<PatientVisitViewPage?>([
            transport.fetchPatientVisitView(
              patientId: patientId,
              tenantId: tenantId,
              clinicId: clinicId,
              after: after,
              cancellation: requestCancellation,
            ),
            cancellationRelay.then<PatientVisitViewPage?>((_) => null),
          ]).timeout(patientViewRequestTimeout, onTimeout: () {
            requestCancellation.cancel();
            throw TimeoutException('Patient view timed out');
          });
          if (!_valid || cancellation.isCancelled || result == null) return;
          _page = result;
          return;
        } catch (error) {
          if (!_valid || cancellation.isCancelled) return;
          if ((error is! PatientViewTransientException &&
              error is! TimeoutException) ||
              attempt >= patientViewMaxAutomaticRetries) {
            rethrow;
          }
          await _waitBackoff(cancellation, attempt);
        } finally {
          requestCancellation.cancel();
          if (identical(_activeRequest, requestCancellation)) {
            _activeRequest = null;
          }
        }
      }
    } catch (_) {
      if (_valid && !cancellation.isCancelled) _failed = true;
    } finally {
      if (identical(_active, cancellation)) {
        cancellation.cancel();
        _active = null;
        _running = null;
        if (!_valid) {
          close();
        } else {
          onChanged?.call();
        }
      }
    }
  }

  Future<void> _waitBackoff(
    PatientSearchCancellation cancellation,
    int attempt,
  ) async {
    final pause = Completer<void>();
    final timer = Timer(retryBaseDelay * (1 << attempt), pause.complete);
    try {
      await Future.any<void>([pause.future, cancellation.whenCancelled]);
    } finally {
      timer.cancel();
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _active?.cancel();
    _activeRequest?.cancel();
    _active = null;
    _activeRequest = null;
    _running = null;
    _page = null;
    _requestedAfter = null;
    _failed = false;
  }
}
