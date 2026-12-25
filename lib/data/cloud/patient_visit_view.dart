import 'dart:async';
import 'dart:convert';

import '../sync/transport.dart';

const patientViewRequestTimeout = Duration(seconds: 15);
const patientViewMaxAutomaticRetries = 2;

class PatientViewTransientException implements Exception {
  const PatientViewTransientException();
}

/// PostgreSQL uses explicit C collation for row IDs, i.e. UTF-8 order.
int _compareViewIds(String left, String right) {
  final a = utf8.encode(left);
  final b = utf8.encode(right);
  final n = a.length < b.length ? a.length : b.length;
  for (var i = 0; i < n; i++) {
    final cmp = a[i].compareTo(b[i]);
    if (cmp != 0) return cmp;
  }
  return a.length.compareTo(b.length);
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
    String entity = 'records',
    bool requireSection = false,
  }) {
    Never malformed() => throw const FormatException('Invalid visit view page');
    if (data is! Map ||
        (requireSection && data['section'] != entity) ||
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
          value['entity'] != entity ||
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
              (txid == after.txid && _compareViewIds(id, after.id) <= 0))) ||
          (rows.isNotEmpty && (txid < rows.last.txid ||
              (txid == rows.last.txid && _compareViewIds(id, rows.last.id) <= 0)))) {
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

/// Exact-ID non-visit sections share the same bounded memory-only lifecycle.
enum PatientViewSection {
  prosthetics, debts, appointments, xrays,
}

abstract interface class PatientSectionViewTransport {
  Future<PatientVisitViewPage> fetchPatientSectionView({
    required PatientViewSection section,
    required String patientId,
    required String tenantId,
    String? clinicId,
    PatientVisitViewCursor? after,
    int limit = 20,
    required PatientSearchCancellation cancellation,
  });
}

/// Reuse the tested request fence/retry session without any repository writes.
class PatientSectionViewAdapter implements PatientVisitViewTransport {
  const PatientSectionViewAdapter(this.transport, this.section);
  final PatientSectionViewTransport transport;
  final PatientViewSection section;

  @override
  Future<PatientVisitViewPage> fetchPatientVisitView({
    required String patientId,
    required String tenantId,
    String? clinicId,
    PatientVisitViewCursor? after,
    int limit = 20,
    required PatientSearchCancellation cancellation,
  }) => transport.fetchPatientSectionView(
    section: section, patientId: patientId, tenantId: tenantId,
    clinicId: clinicId, after: after, limit: limit, cancellation: cancellation,
  );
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

/// Basic identity and known exact-linked cents, not a complete historical
/// balance. A null money object means unauthorized or not safely computable.
class PatientExactSummary {
  const PatientExactSummary({
    required this.id,
    required this.name,
    required this.phone,
    required this.fileCode,
    required this.exactVisibleVisitCount,
    this.exactVisibleRecordCount,
    required this.hasUnlinkedNameMatches,
    required this.grossCents,
    required this.paidCents,
    required this.remainingCents,
  });

  final String id;
  final String name;
  final String phone;
  final String fileCode;
  final int exactVisibleVisitCount;
  final int? exactVisibleRecordCount;
  final bool hasUnlinkedNameMatches;
  final int? grossCents;
  final int? paidCents;
  final int? remainingCents;

  static PatientExactSummary decode(
    Object? value, {
    required String actorId,
    required String tenantId,
    required String patientId,
  }) {
    Never malformed() =>
        throw const FormatException('Invalid exact patient summary');
    if (value is! Map ||
        value['version'] != 1 ||
        value['actor'] != actorId ||
        value['tenant'] != tenantId ||
        value['identity_scope'] != 'exact_registry_id' ||
        value['legacy_resolution'] != 'unverified' ||
        value['financial_is_final'] != false ||
        value['has_unlinked_name_matches'] is! bool ||
        value['exact_visible_visit_count'] is! int ||
        value['basic'] is! Map) {
      malformed();
    }
    final basic = value['basic'] as Map;
    final count = value['exact_visible_visit_count'] as int;
    final recordCount = value['exact_visible_record_count'];
    if (basic['id'] != patientId || count < 0 ||
        (recordCount != null && (recordCount is! int || recordCount < 0))) {
      malformed();
    }
    String text(String key) {
      final field = basic[key];
      if (field == null) return '';
      if (field is! String) malformed();
      return field;
    }

    final money = value['known_financial_cents'];
    int? cents(String key) {
      if (money == null) return null;
      if (money is! Map) malformed();
      final field = money[key];
      // Dart web loses precision beyond the safe integer range. Never
      // silently round a financial response.
      if (field is! num ||
          !field.isFinite ||
          field.abs() > 9007199254740991 ||
          field != field.toInt()) {
        malformed();
      }
      return field.toInt();
    }

    return PatientExactSummary(
      id: patientId,
      name: text('name'),
      phone: text('phone'),
      fileCode: text('file_code'),
      exactVisibleVisitCount: count,
      exactVisibleRecordCount: recordCount as int?,
      hasUnlinkedNameMatches: value['has_unlinked_name_matches'] as bool,
      grossCents: cents('gross'),
      paidCents: cents('paid'),
      remainingCents: cents('remaining'),
    );
  }
}

abstract interface class PatientExactSummaryTransport {
  Future<PatientExactSummary> fetchPatientExactSummary({
    required String actorId,
    required String tenantId,
    required String patientId,
    required String clinicId,
    required PatientSearchCancellation cancellation,
  });
}

/// Memory-only read with bounded retry shared by scalar view operations.
/// A cancellation signal wins even if a transport does not support abort.
Future<T?> fetchPatientViewWithRetry<T>({
  required PatientSearchCancellation cancellation,
  required Future<T> Function(PatientSearchCancellation) fetch,
  bool Function()? isCurrent,
  Duration retryBaseDelay = const Duration(milliseconds: 250),
}) async {
  bool active() =>
      !cancellation.isCancelled && (isCurrent?.call() ?? true);
  for (var attempt = 0; ; attempt++) {
    if (!active()) return null;
    final request = PatientSearchCancellation();
    final cancel = cancellation.whenCancelled.then((_) => request.cancel());
    try {
      final result = await Future.any<T?>([
        fetch(request),
        cancel.then<T?>((_) => null),
      ]).timeout(patientViewRequestTimeout, onTimeout: () {
        request.cancel();
        throw TimeoutException('Patient view timed out');
      });
      return active() ? result : null;
    } catch (error) {
      if (!active()) return null;
      if ((error is! PatientViewTransientException &&
              error is! TimeoutException) ||
          attempt >= patientViewMaxAutomaticRetries) {
        rethrow;
      }
      final wait = Completer<void>();
      final timer = Timer(retryBaseDelay * (1 << attempt), wait.complete);
      try {
        await Future.any<void>([wait.future, cancellation.whenCancelled]);
      } finally {
        timer.cancel();
      }
    } finally {
      request.cancel();
    }
  }
}
