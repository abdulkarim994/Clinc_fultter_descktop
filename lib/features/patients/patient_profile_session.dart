import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../data/cloud/membership_transport.dart'
    show Membership, membershipLeaseExpired;
import '../../data/db/local_db.dart' show Row;
import '../../data/repositories/patient_read_repository.dart';
import '../../data/sync/engine.dart' show PatientHistoryOutcome;

typedef PatientProfileSummaryLoader =
    Future<PatientProfileSummary> Function(PatientReadScope scope);
typedef PatientVisitPageLoader =
    Future<PatientVisitPage> Function(
      PatientReadScope scope,
      PatientVisitCursor? cursor,
    );
typedef PatientHistoryLoader = Future<PatientHistoryOutcome> Function();

/// A screen-local, disposable snapshot of a patient's bounded profile reads.
///
/// The repository reads remain synchronous SQL operations. The injectable
/// loaders are an async seam for tests and for fencing late completions; they
/// do not move or defer full history work into the session.
/// With [historyOnly], this owns source status only and never reads a summary
/// or visit page, including during revision recovery.
class PatientProfileSession extends ChangeNotifier {
  PatientProfileSession(
    this.repository,
    PatientReadScope scope, {
    required this.fetchHistory,
    this.historyOnly = false,
    PatientProfileSummaryLoader? readSummary,
    PatientVisitPageLoader? readPage,
  }) : _scope = scope,
       _readSummary =
           readSummary ??
           ((scope) => Future.sync(() => repository.readProfileSummary(scope))),
       _readPage =
           readPage ??
           ((scope, cursor) => Future.sync(
             () => repository.readVisitPage(scope, cursor: cursor),
           ));

  final PatientReadRepository repository;
  final PatientHistoryLoader fetchHistory;
  final bool historyOnly;
  final PatientProfileSummaryLoader _readSummary;
  final PatientVisitPageLoader _readPage;

  PatientReadScope _scope;
  PatientProfileSummary? _summary;
  final List<Row> _items = [];
  PatientVisitCursor? _cursor;
  bool _hasMore = false;
  bool _isLoading = false;
  bool _isLoadingMore = false;
  bool _historyStarted = false;
  bool _isHistoryLoading = false;
  bool _disposed = false;
  int _generation = 0;
  int _historyGeneration = 0;
  String? _historyMembership;
  int _loadedPages = 0;
  Object? _summaryError;
  Object? _pageError;
  Object? _historyError;
  PatientHistoryOutcome? _historyOutcome;
  Future<void>? _initialFlight;
  Future<void>? _moreFlight;

  PatientReadScope get scope => _scope;
  PatientProfileSummary? get summary => _summary;
  List<Row> get items => List<Row>.unmodifiable(_items);
  bool get hasMore => _hasMore;
  bool get isLoading => _isLoading;
  bool get isLoadingMore => _isLoadingMore;
  bool get loading => _isLoading || _isLoadingMore;
  Object? get summaryError => _summaryError;
  Object? get pageError => _pageError;
  Object? get error => _summaryError ?? _pageError;
  PatientHistoryOutcome? get historyOutcome => _historyOutcome;
  Object? get historyError => _historyError;
  bool get isHistoryLoading => _isHistoryLoading;
  bool get historyStarted => _historyStarted;
  bool get isDisposed => _disposed;

  /// Reads the summary and first bounded visit page. No history future is
  /// awaited or started here.
  Future<void> loadInitial() {
    if (_disposed || historyOnly) return Future<void>.value();
    final running = _initialFlight;
    if (running != null) return running;
    final flight = _loadSnapshot(_loadedPages == 0 ? 1 : _loadedPages);
    _initialFlight = flight;
    return flight.whenComplete(() {
      if (identical(_initialFlight, flight)) _initialFlight = null;
    });
  }

  /// Loads one more page. Concurrent calls share the in-flight request.
  /// Errors leave the current rows, cursor, and `hasMore` untouched so callers
  /// can safely retry.
  Future<void> loadMore() {
    if (_disposed || historyOnly || !_hasMore || _isLoading) {
      return Future<void>.value();
    }
    final running = _moreFlight;
    if (running != null) return running;
    final cursor = _cursor;
    final scopeAtStart = _scope;
    final generationAtStart = _generation;
    final wantedPages = _loadedPages + 1;
    _isLoadingMore = true;
    _pageError = null;
    _notify();
    final flight = _loadMore(
      scopeAtStart,
      cursor,
      generationAtStart,
      wantedPages,
    );
    _moreFlight = flight;
    return flight.whenComplete(() {
      if (identical(_moreFlight, flight)) _moreFlight = null;
    });
  }

  Future<void> _loadMore(
    PatientReadScope scopeAtStart,
    PatientVisitCursor? cursor,
    int generationAtStart,
    int wantedPages,
  ) async {
    try {
      final page = await _readPage(scopeAtStart, cursor);
      if (!_accept(scopeAtStart, generationAtStart)) {
        _recoverStaleSnapshot(scopeAtStart, generationAtStart, wantedPages);
        if (_acceptGeneration(generationAtStart)) {
          _pageError = StateError('Patient profile scope is stale');
        }
        return;
      }
      _items.addAll(page.items);
      _cursor = page.cursor;
      _hasMore = page.hasMore;
      _loadedPages++;
      _pageError = null;
    } catch (error) {
      if (_acceptGeneration(generationAtStart)) _pageError = error;
    } finally {
      if (_acceptGeneration(generationAtStart)) {
        _isLoadingMore = false;
        _notify();
      }
    }
  }

  /// Replace a changed target or revision. A target change drops its visible
  /// rows immediately. A revision change reloads the same number of bounded
  /// pages from the new snapshot; cursors are never carried over.
  void replaceScope(PatientReadScope scope) {
    if (_disposed || _sameScope(_scope, scope)) return;
    final sameTarget = _sameTarget(_scope, scope);
    final keepHistory =
        sameTarget &&
        (!_historyStarted || _acceptHistory(_scope, _historyGeneration));
    final wantedPages = sameTarget && _loadedPages > 0 ? _loadedPages : 1;
    _generation++;
    _scope = scope;
    _cursor = null;
    _hasMore = false;
    _loadedPages = 0;
    _summaryError = null;
    _pageError = null;
    if (!keepHistory) {
      _historyGeneration++;
      _historyOutcome = null;
      _historyError = null;
      _isHistoryLoading = false;
      if (!sameTarget) _historyStarted = false;
    }
    _summary = null;
    _items.clear();
    _isLoading = false;
    _isLoadingMore = false;
    _initialFlight = null;
    _moreFlight = null;
    _notify();
    _startSnapshot(wantedPages);
  }

  /// Starts the remote history fetch at most once per target. Local summary
  /// and visit-page loading are independent of this future. Its outcome is
  /// source status, not proof of archive completeness.
  void startHistoryAfterFirstFrame() {
    if (_disposed || _historyStarted) return;
    _historyStarted = true;
    _isHistoryLoading = true;
    final scopeAtStart = _scope;
    final generationAtStart = _historyGeneration;
    _notify();
    unawaited(_loadHistory(scopeAtStart, generationAtStart));
  }

  /// Retry a failed source read without restarting the screen or local
  /// snapshot. A successfully capped response needs pagination, not another
  /// identical request. Never launch a second in-flight source read.
  bool get canRetryHistory =>
      !_disposed &&
      !_isHistoryLoading &&
      (_historyError != null || _historyOutcome?.ok == false);

  void retryHistory() {
    if (!canRetryHistory) return;
    _historyStarted = false;
    _historyError = null;
    _historyOutcome = null;
    startHistoryAfterFirstFrame();
  }

  Future<void> _loadHistory(
    PatientReadScope scopeAtStart,
    int generationAtStart,
  ) async {
    try {
      _historyMembership = _readHistoryMembership(scopeAtStart);
      final outcome = await fetchHistory();
      if (!_acceptHistory(scopeAtStart, generationAtStart)) return;
      // History/audit writes are allowed to change the data revision. Retain
      // the completed source result before recovering only the local snapshot.
      _historyOutcome = outcome;
      _historyError = null;
      _recoverStaleSnapshot(
        _scope,
        _generation,
        _loadedPages == 0 ? 1 : _loadedPages,
      );
    } catch (error) {
      if (_acceptHistory(scopeAtStart, generationAtStart)) {
        _historyError = error;
        _recoverStaleSnapshot(
          _scope,
          _generation,
          _loadedPages == 0 ? 1 : _loadedPages,
        );
      }
    } finally {
      if (!_disposed && generationAtStart == _historyGeneration) {
        _isHistoryLoading = false;
        _notify();
      }
    }
  }

  Future<void> _loadSnapshot(int requestedPages) async {
    if (_disposed || historyOnly) return;
    final scopeAtStart = _scope;
    final generationAtStart = _generation;
    final wantedPages = requestedPages < 1 ? 1 : requestedPages;
    _isLoading = true;
    _summaryError = null;
    _pageError = null;
    _notify();

    PatientProfileSummary? nextSummary;
    Object? nextSummaryError;
    try {
      nextSummary = await _readSummary(scopeAtStart);
    } catch (error) {
      nextSummaryError = error;
    }
    if (!_accept(scopeAtStart, generationAtStart)) {
      _recoverStaleSnapshot(scopeAtStart, generationAtStart, wantedPages);
      if (_acceptGeneration(generationAtStart)) {
        _isLoading = false;
        _summaryError = StateError('Patient profile scope is stale');
        _notify();
      }
      return;
    }

    _summary = nextSummary;
    _summaryError = nextSummaryError;
    // The summary reports whether a requested split identity is still active.
    // Pages must use that exact effective identity, not an old selection.
    if (nextSummary != null &&
        nextSummary.effectiveIdentity != _scope.identity) {
      _scope = _copyScope(_scope, identity: nextSummary.effectiveIdentity);
    }
    final pageScope = _scope;
    _items.clear();
    _cursor = null;
    _hasMore = false;
    _loadedPages = 0;
    var failedPage = false;
    for (var i = 0; i < wantedPages; i++) {
      try {
        final page = await _readPage(pageScope, _cursor);
        if (!_accept(pageScope, generationAtStart)) {
          _recoverStaleSnapshot(pageScope, generationAtStart, wantedPages);
          if (_acceptGeneration(generationAtStart)) {
            _isLoading = false;
            _pageError = StateError('Patient profile scope is stale');
            _notify();
          }
          return;
        }
        _items.addAll(page.items);
        _cursor = page.cursor;
        _hasMore = page.hasMore;
        _loadedPages++;
        if (!page.hasMore) break;
      } catch (error) {
        if (_acceptGeneration(generationAtStart)) _pageError = error;
        failedPage = true;
        break;
      }
    }
    if (!failedPage && _loadedPages == 0) _hasMore = false;
    if (_acceptGeneration(generationAtStart)) {
      _isLoading = false;
      _notify();
    }
  }

  void _startSnapshot(int wantedPages) {
    if (historyOnly) return;
    final flight = _loadSnapshot(wantedPages);
    _initialFlight = flight;
    unawaited(
      flight.whenComplete(() {
        if (identical(_initialFlight, flight)) _initialFlight = null;
      }),
    );
  }

  bool _accept(PatientReadScope scope, int generation) {
    if (!_acceptGeneration(generation) || !_sameScope(_scope, scope)) {
      return false;
    }
    try {
      return identical(scope.databaseIdentity, repository.databaseIdentity) &&
          scope.ownerUid == repository.db.getOwnerUid() &&
          scope.revision == repository.revision;
    } catch (_) {
      return false;
    }
  }

  bool _acceptGeneration(int generation) =>
      !_disposed && generation == _generation;

  bool _acceptHistory(PatientReadScope expected, int generation) {
    if (_disposed ||
        generation != _historyGeneration ||
        !_sameTarget(_scope, expected)) {
      return false;
    }
    try {
      return _readHistoryMembership(expected) == _historyMembership;
    } catch (_) {
      return false;
    }
  }

  // Source status has no dependency on financial/history rows. Validate only
  // the live DB/owner/member/clinic boundary, including lease expiry without a
  // revision write, and retain the membership epoch across the async fetch.
  String? _readHistoryMembership(PatientReadScope scope) {
    if (!identical(scope.databaseIdentity, repository.databaseIdentity) ||
        scope.ownerUid != repository.db.getOwnerUid()) {
      throw StateError('Stale patient history scope');
    }
    final values = {
      for (final row in repository.db.query(
        "SELECT key, value FROM sync_meta WHERE key IN ('membership.cache', 'membership.revoked', 'membership.last_renewed_ms')",
      ))
        row['key']: row['value'],
    };
    if (values['membership.revoked'] == '1') {
      throw StateError('Membership revoked');
    }
    final raw = values['membership.cache'] as String?;
    if (raw == null || raw.isEmpty) return raw; // Existing local/owner mode.
    final membership = Membership.parse(jsonDecode(raw));
    final renewed = int.tryParse(
      '${values['membership.last_renewed_ms'] ?? ''}',
    );
    if (!membership.active ||
        membershipLeaseExpired(
          membership: membership,
          lastRenewed: renewed == null
              ? null
              : DateTime.fromMillisecondsSinceEpoch(renewed),
          now: DateTime.now(),
        ) ||
        (membership.isMember && membership.tenantId != scope.ownerUid) ||
        (membership.isClinicScoped &&
            scope.clinic.isNotEmpty &&
            !membership.clinics.contains(scope.clinic.trim()))) {
      throw StateError('Patient history membership unavailable');
    }
    // Renewal timestamps affect live lease validity, not authorization identity.
    // Refreshing the same lease must not erase an offline/capped result.
    return jsonEncode({
      ...membership.toJson(),
      'clinics': membership.clinics.toSet().toList()..sort(),
      'last_renewed_at': null,
    });
  }

  void _recoverStaleSnapshot(
    PatientReadScope expected,
    int generation,
    int wantedPages,
  ) {
    if (!_acceptGeneration(generation) || !_sameTarget(_scope, expected)) {
      return;
    }
    try {
      _readHistoryMembership(expected);
      final revision = repository.revision;
      if (revision == _scope.revision) return;
      _generation++;
      _scope = _copyScope(_scope, revision: revision);
      _summary = null;
      _items.clear();
      _cursor = null;
      _hasMore = false;
      _loadedPages = 0;
      _summaryError = null;
      _pageError = null;
      _isLoading = false;
      _isLoadingMore = false;
      _initialFlight = null;
      _moreFlight = null;
      _notify();
      _startSnapshot(wantedPages);
    } catch (_) {
      // A failed permission/revision read is deliberately not treated as a
      // valid empty profile. The next explicit load can report its error.
    }
  }

  bool _sameTarget(PatientReadScope a, PatientReadScope b) =>
      identical(a.databaseIdentity, b.databaseIdentity) &&
      a.ownerUid == b.ownerUid &&
      a.patientId == b.patientId &&
      a.name == b.name &&
      a.clinic == b.clinic &&
      a.identity == b.identity;

  bool _sameScope(PatientReadScope a, PatientReadScope b) =>
      _sameTarget(a, b) && a.revision == b.revision;

  PatientReadScope _copyScope(
    PatientReadScope source, {
    String? identity,
    Object? revision,
  }) => PatientReadScope(
    databaseIdentity: source.databaseIdentity,
    ownerUid: source.ownerUid,
    patientId: source.patientId,
    name: source.name,
    clinic: source.clinic,
    identity: identity ?? source.identity,
    revision: revision ?? source.revision,
  );

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _generation++;
    _historyGeneration++;
    _summary = null;
    _items.clear();
    _cursor = null;
    _hasMore = false;
    _summaryError = null;
    _pageError = null;
    _historyOutcome = null;
    _historyError = null;
    _isLoading = false;
    _isLoadingMore = false;
    _isHistoryLoading = false;
    _initialFlight = null;
    _moreFlight = null;
    super.dispose();
  }
}
