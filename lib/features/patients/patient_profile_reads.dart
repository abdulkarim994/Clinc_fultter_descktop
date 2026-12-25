import 'dart:async' show Completer, Timer;
import 'dart:convert';

import 'package:sqlite3/sqlite3.dart' show SqliteException;

import 'package:flutter/foundation.dart' show ChangeNotifier;

import '../../core/error_log.dart' show recordError;
import '../../core/utils/ar_normalize.dart' show normAr;
import '../../data/cloud/membership_transport.dart'
    show Membership, membershipLeaseExpired;
import '../../data/db/local_db.dart' show Row;
import '../../data/repositories/patient_read_repository.dart';
import '../../data/repositories/repositories.dart' show Repositories;
import '../finance/money_tables.dart' show MoneyTables;
import 'patients_logic.dart'
    show
        LazyIdentityResolver,
        PatientAgg,
        TreatmentCardRec,
        distinctIdentityPhones,
        patientForClinic,
        rowMatchesIdentity,
        treatmentCards;

/// Validates the live database, owner, registry, revision and membership without
/// materializing visit history. Revalidate after awaits and before publishing.
void assertPatientProfileReadScope(
  Repositories repos,
  PatientReadScope scope,
) => _assertFresh(repos, scope);

/// Explicitly loads all local rows required by profile actions. This must not
/// be called from a widget build or summary/header calculation.
MoneyTables readProfileActionTables(
  Repositories repos,
  PatientReadScope scope,
) => _readProfileTables(repos, scope);

/// Explicitly loads the full local profile needed by a print/export action.
/// The result describes local rows only; it is not evidence that cold history
/// has been completely synchronized.
MoneyTables readProfilePrintTables(
  Repositories repos,
  PatientReadScope scope,
) => _readProfileTables(repos, scope);

/// Determines identity from the complete permitted local action range, never
/// from a visit page or the aggregate candidate. Call only on explicit actions.
/// [tables], when supplied, must be the result of [readProfileActionTables] or
/// [readProfilePrintTables] for this same scope, not page rows.
String readProfileEffectiveIdentity(
  Repositories repos,
  PatientReadScope scope, {
  MoneyTables? tables,
}) {
  final allowed = _assertScope(repos, scope);
  final local = tables ?? _readProfileTables(repos, scope);
  final identity = _effectiveIdentity(scope.identity, [
    ...local.records,
    ...local.prosthetics,
    ...local.debts,
  ], _identityResolver(repos, allowed));
  assertPatientProfileReadScope(repos, scope);
  return identity;
}

/// Repository-bound feature reads. The scope intentionally contains an opaque
/// database identity, not a [Repositories] reference, so explicit treatment
/// detail reads are bound to this short-lived facade instead of a global map.
class PatientProfileReads {
  PatientProfileReads(this.repos);

  final Repositories repos;

  /// Expands one bounded treatment summary into explicitly requested rows.
  /// The summary itself never carries hidden detail records.
  List<TreatmentCardRec> readTreatmentDetails(
    PatientReadScope scope,
    PatientTreatmentSummary group,
  ) => _readTreatmentDetails(repos, scope, group);

  /// Reads one bounded page for the profile list without depending on the
  /// rejected aggregate summary candidate.
  PatientVisitPage readVisitPage(
    PatientReadScope scope, {
    PatientVisitCursor? cursor,
  }) => repos.patientReads.readVisitPage(scope, cursor: cursor);

  /// Resolves contexts only for the currently loaded page's stable keys.
  Map<PatientVisitKey, PatientVisitContext> readVisitContexts(
    PatientReadScope scope,
    List<PatientVisitKey> keys,
  ) => repos.patientReads.readVisitContexts(scope, keys);
}

typedef PatientProfileVisitPageLoader =
    Future<PatientVisitPage> Function(
      PatientReadScope scope,
      PatientVisitCursor? cursor,
    );
typedef PatientProfileVisitContextsLoader =
    Future<Map<PatientVisitKey, PatientVisitContext>> Function(
      PatientReadScope scope,
      List<PatientVisitKey> keys,
    );

/// Page-only profile state. Unlike [PatientProfileSession], it has no summary
/// dependency, so it can safely back the visible list while legacy summary
/// behavior remains unchanged.
class PatientVisitPageSession extends ChangeNotifier {
  PatientVisitPageSession(
    this.reads,
    PatientReadScope scope, {
    PatientProfileVisitPageLoader? readPage,
    PatientProfileVisitContextsLoader? readContexts,
  }) : _scope = scope,
       _readPage =
           readPage ??
           ((scope, cursor) async =>
               reads.readVisitPage(scope, cursor: cursor)),
       _readContexts =
           readContexts ??
           ((scope, keys) async => reads.readVisitContexts(scope, keys));

  final PatientProfileReads reads;
  final PatientProfileVisitPageLoader _readPage;
  final PatientProfileVisitContextsLoader _readContexts;
  PatientReadScope _scope;
  final List<Row> _items = [];
  final Map<PatientVisitKey, PatientVisitContext> _contexts = {};
  PatientVisitCursor? _cursor;
  bool _hasMore = false;
  bool _isLoading = false;
  bool _isLoadingMore = false;
  bool _isLoadingContexts = false;
  bool _disposed = false;
  int _generation = 0;
  Object? _pageError;
  Object? _contextError;
  bool _initialRetryNeeded = false;
  Timer? _retryTimer;
  Completer<void>? _retryWait;
  Future<void>? _initialFlight;
  Future<void>? _moreFlight;
  Future<void>? _contextFlight;

  PatientReadScope get scope => _scope;
  List<Row> get items => List<Row>.unmodifiable(_items);
  Map<PatientVisitKey, PatientVisitContext> get contexts =>
      Map<PatientVisitKey, PatientVisitContext>.unmodifiable(_contexts);
  bool get hasMore => _hasMore;
  bool get isLoading => _isLoading;
  bool get isLoadingMore => _isLoadingMore;
  bool get isLoadingContexts => _isLoadingContexts;
  Object? get pageError => _pageError;
  Object? get contextError => _contextError;

  /// Retry the same failed operation, not a later page.
  Future<void> retryPage() =>
      _initialRetryNeeded || _items.isEmpty ? loadInitial() : loadMore();

  /// Loads only the first bounded visit page. No network/history future is
  /// started or awaited here.
  Future<void> loadInitial() {
    if (_disposed) return Future<void>.value();
    if (!_accept(_scope, _generation)) return Future<void>.value();
    final running = _initialFlight;
    if (running != null) return running;
    final other = _moreFlight ?? _contextFlight;
    if (other != null) return other;
    // Do not erase a populated same-scope page just to refresh it: publish
    // the replacement only after the new first page succeeds.
    _pageError = null;
    _initialRetryNeeded = true;
    _isLoading = true;
    _notify();
    final flight = _loadPage(_scope, _generation, null, reset: true);
    _initialFlight = flight;
    return flight.whenComplete(() {
      if (identical(_initialFlight, flight)) _initialFlight = null;
    });
  }

  /// Loads one bounded continuation; a failed request keeps rows and cursor
  /// intact so the same action can safely retry.
  Future<void> loadMore() {
    if (_disposed || _isLoading) return Future<void>.value();
    if (!_accept(_scope, _generation)) return Future<void>.value();
    if (_initialRetryNeeded) return loadInitial();
    if (!_hasMore) return Future<void>.value();
    final running = _moreFlight;
    if (running != null) return running;
    final contextFlight = _contextFlight;
    if (contextFlight != null) return contextFlight;
    final cursor = _cursor;
    _isLoadingMore = true;
    _pageError = null;
    _notify();
    final flight = _loadPage(_scope, _generation, cursor);
    _moreFlight = flight;
    return flight.whenComplete(() {
      if (identical(_moreFlight, flight)) _moreFlight = null;
    });
  }

  /// Retries only missing contexts for stable loaded keys, in batches of at
  /// most 20. Does not reread pages or infer labels from partial history.
  Future<void> retryContexts() {
    if (_disposed) return Future<void>.value();
    final running = _contextFlight;
    if (running != null) return running;
    if (_isLoading || _isLoadingMore || !_accept(_scope, _generation)) {
      return Future<void>.value();
    }
    final keys = _missingContextKeys();
    if (keys.isEmpty) return Future<void>.value();
    final scope = _scope;
    final generation = _generation;
    _isLoadingContexts = true;
    _notify();
    final flight = _loadContexts(scope, generation, keys);
    _contextFlight = flight;
    return flight.whenComplete(() {
      if (identical(_contextFlight, flight)) _contextFlight = null;
      if (_accept(scope, generation)) {
        _isLoadingContexts = false;
        _notify();
      }
    });
  }

  /// A changed profile scope discards old cursors and rows before the next
  /// first-page read. Page reads are never widened to compensate for changes.
  void replaceScope(PatientReadScope scope) {
    if (_disposed || _sameScope(_scope, scope)) return;
    _generation++;
    _cancelRetryWait();
    _scope = scope;
    _initialRetryNeeded = false;
    _items.clear();
    _contexts.clear();
    _cursor = null;
    _hasMore = false;
    _pageError = null;
    _contextError = null;
    _isLoading = false;
    _isLoadingMore = false;
    _isLoadingContexts = false;
    _initialFlight = null;
    _moreFlight = null;
    _contextFlight = null;
    _notify();
  }

  Future<void> _loadPage(
    PatientReadScope scopeAtStart,
    int generationAtStart,
    PatientVisitCursor? cursor, {
    bool reset = false,
  }) async {
    try {
      if (!_accept(scopeAtStart, generationAtStart)) return;
      final page = await _retryBusyRead(
        scopeAtStart,
        generationAtStart,
        () => _readPage(scopeAtStart, cursor),
      );
      if (!_accept(scopeAtStart, generationAtStart)) return;
      if (reset) {
        _items.clear();
        _contexts.clear();
        _contextError = null;
        _initialRetryNeeded = false;
      }
      _items.addAll(page.items);
      _cursor = page.cursor;
      _hasMore = page.hasMore;
      _pageError = null;
      if (page.items.isNotEmpty) {
        final keys = [
          for (final item in page.items)
            PatientVisitKey(
              kind: '${item['_kind'] ?? ''}',
              id: '${item['id'] ?? ''}',
            ),
        ];
        _isLoadingContexts = true;
        // Page rows are usable now; linked details have their own loading
        // state. Never stall the visible records until details finish.
        _notify();
        await _loadContexts(scopeAtStart, generationAtStart, keys);
      }
    } catch (error) {
      if (_accept(scopeAtStart, generationAtStart)) {
        _pageError = error;
        // SqliteException.toString() can contain the full query and patient
        // parameters. Only a numeric error class reaches the local log.
        recordError(
          StateError(
            error is SqliteException
                ? 'profile_visit_page_sqlite_${error.resultCode}'
                : 'profile_visit_page_${error.runtimeType}',
          ),
          null,
        );
      }
    } finally {
      if (_accept(scopeAtStart, generationAtStart)) {
        _isLoading = false;
        _isLoadingMore = false;
        _isLoadingContexts = false;
        _notify();
      }
    }
  }

  Future<T> _retryBusyRead<T>(
    PatientReadScope scope,
    int generation,
    Future<T> Function() read,
  ) async {
    for (var attempt = 0; ; attempt++) {
      if (!_accept(scope, generation)) {
        throw StateError('Patient read scope expired');
      }
      try {
        return await read();
      } on SqliteException catch (error) {
        // SQLITE_BUSY / SQLITE_LOCKED only. SQL syntax, corrupt data and
        // authorization errors must remain visible instead of being retried.
        if ((error.resultCode != 5 && error.resultCode != 6) || attempt >= 2) {
          rethrow;
        }
        await _waitForRetry(Duration(milliseconds: 80 << attempt));
      }
    }
  }

  Future<void> _waitForRetry(Duration duration) {
    final wait = Completer<void>();
    _retryWait = wait;
    _retryTimer = Timer(duration, () {
      _retryWait = null;
      _retryTimer = null;
      wait.complete();
    });
    return wait.future;
  }

  void _cancelRetryWait() {
    _retryTimer?.cancel();
    _retryTimer = null;
    final wait = _retryWait;
    _retryWait = null;
    if (wait != null && !wait.isCompleted) wait.complete();
  }

  Future<void> _loadContexts(
    PatientReadScope scope,
    int generation,
    List<PatientVisitKey> keys,
  ) async {
    try {
      for (var start = 0; start < keys.length; start += 20) {
        if (!_accept(scope, generation)) return;
        final end = start + 20 < keys.length ? start + 20 : keys.length;
        final batch = List<PatientVisitKey>.unmodifiable(
          keys.sublist(start, end),
        );
        final loaded = await _retryBusyRead(
          scope,
          generation,
          () => _readContexts(scope, batch),
        );
        if (!_accept(scope, generation)) return;
        // Never publish unsolicited contexts, including from injected loaders.
        for (final key in batch) {
          final context = loaded[key];
          if (context != null) _contexts[key] = context;
        }
        if (batch.any((key) => !_contexts.containsKey(key))) {
          throw StateError('Visit context unavailable');
        }
      }
      if (_accept(scope, generation) && _missingContextKeys().isEmpty) {
        _contextError = null;
      }
    } catch (error) {
      if (_accept(scope, generation)) _contextError = error;
    }
  }

  List<PatientVisitKey> _missingContextKeys() => <PatientVisitKey>{
    for (final item in _items)
      PatientVisitKey(
        kind: '${item['_kind'] ?? ''}',
        id: '${item['id'] ?? ''}',
      ),
  }.where((key) => !_contexts.containsKey(key)).toList();

  bool _accept(PatientReadScope scope, int generation) {
    if (_disposed || generation != _generation || !_sameScope(_scope, scope)) {
      return false;
    }
    try {
      assertPatientProfileReadScope(reads.repos, scope);
      return true;
    } catch (error) {
      // The originating session may remain mounted (e.g. desktop embedding).
      // Clear sensitive rows and stop all spinners even without a rebuild.
      _generation++;
      _cancelRetryWait();
      _initialRetryNeeded = false;
      _items.clear();
      _contexts.clear();
      _cursor = null;
      _hasMore = false;
      _pageError = error;
      _contextError = null;
      _isLoading = false;
      _isLoadingMore = false;
      _isLoadingContexts = false;
      _initialFlight = null;
      _moreFlight = null;
      _contextFlight = null;
      _notify();
      return false;
    }
  }

  bool _sameScope(PatientReadScope a, PatientReadScope b) =>
      identical(a.databaseIdentity, b.databaseIdentity) &&
      a.ownerUid == b.ownerUid &&
      a.patientId == b.patientId &&
      a.name == b.name &&
      a.clinic == b.clinic &&
      a.identity == b.identity &&
      a.revision == b.revision;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _generation++;
    _cancelRetryWait();
    _items.clear();
    _contexts.clear();
    _cursor = null;
    _hasMore = false;
    _isLoading = false;
    _isLoadingMore = false;
    _isLoadingContexts = false;
    _pageError = null;
    _contextError = null;
    _initialFlight = null;
    _moreFlight = null;
    _contextFlight = null;
    super.dispose();
  }
}

List<TreatmentCardRec> _readTreatmentDetails(
  Repositories repos,
  PatientReadScope scope,
  PatientTreatmentSummary group,
) {
  final allowed = _assertScope(repos, scope);
  final tables = _readProfileTables(repos, scope);
  final patientRow = repos.patients.getById(scope.patientId);
  if (patientRow == null) throw StateError('Patient no longer exists');
  final patientName = '${patientRow['name'] ?? scope.name}';
  final resolver = _identityResolver(repos, allowed);
  final identity = _effectiveIdentity(scope.identity, [
    ...tables.records,
    ...tables.prosthetics,
    ...tables.debts,
  ], resolver);
  final records = [
    for (final row in tables.records)
      if (rowMatchesIdentity(row, identity, resolver)) row,
  ];
  final prosthetics = [
    for (final row in tables.prosthetics)
      if (rowMatchesIdentity(row, identity, resolver)) row,
  ];
  final debts = [
    for (final row in tables.debts)
      if (rowMatchesIdentity(row, identity, resolver)) row,
  ];
  final aggregate =
      patientForClinic(
        patientName,
        scope.clinic,
        records: records,
        prosthetics: prosthetics,
        debts: debts,
      ) ??
      PatientAgg(patientName);
  final cards = treatmentCards(
    patient: aggregate,
    patientName: patientName,
    clinic: scope.clinic,
    prosthetics: prosthetics,
    debts: debts,
    identity: identity,
    idx: resolver,
  );
  final detail = cards.where(
    (candidate) =>
        candidate.service == group.service && candidate.isPros == group.isPros,
  );
  if (detail.length != 1 ||
      !_sameTreatmentSummary(
        PatientTreatmentSummary(
          service: detail.single.service,
          isPros: detail.single.isPros,
          paidTotal: detail.single.paidTotal,
          grossTotal: detail.single.grossTotal,
          count: detail.single.records.length,
          colorIdx: detail.single.colorIdx,
        ),
        group,
      )) {
    throw StateError('Treatment details no longer match the profile summary');
  }
  _assertFresh(repos, scope);
  return List<TreatmentCardRec>.unmodifiable(detail.single.records);
}

MoneyTables _readProfileTables(Repositories repos, PatientReadScope scope) {
  final allowed = _assertScope(repos, scope);
  final records = _inScope(
    repos.records.getByExactPatientId(scope.patientId),
    scope,
    allowed,
  );
  final prosthetics = _inScope(
    repos.prosthetics.getByExactPatientId(scope.patientId),
    scope,
    allowed,
  );
  final debts = _profileDebts(repos, scope, allowed, records, prosthetics);
  _assertFresh(repos, scope);
  return (
    records: List<Row>.unmodifiable(records),
    prosthetics: List<Row>.unmodifiable(prosthetics),
    debts: List<Row>.unmodifiable(debts),
  );
}

List<Row> _profileDebts(
  Repositories repos,
  PatientReadScope scope,
  Set<String>? allowed,
  List<Row> records,
  List<Row> prosthetics,
) {
  final linked = <String>{
    for (final row in records)
      if (row['id'] != null) '${row['id']}',
    for (final row in prosthetics)
      if (row['id'] != null) '${row['id']}',
  };
  final candidates = <String>{
    for (final row in repos.debts.getByExactPatientId(scope.patientId))
      if (row['id'] != null) '${row['id']}',
    for (final row in repos.debts.getByJsonFieldIn('recordId', linked))
      if (row['id'] != null) '${row['id']}',
    for (final row in repos.debts.getByJsonFieldIn('prostheticId', linked))
      if (row['id'] != null) '${row['id']}',
  };
  return _inScope(repos.debts.getByIdsInTableOrder(candidates), scope, allowed);
}

List<Row> _inScope(
  List<Row> rows,
  PatientReadScope scope,
  Set<String>? allowed,
) => [
  for (final row in rows)
    if ((scope.clinic.isEmpty || row['clinic'] == scope.clinic) &&
        (allowed == null || allowed.contains('${row['clinic'] ?? ''}'.trim())))
      row,
];

Set<String>? _assertScope(Repositories repos, PatientReadScope scope) {
  final reader = repos.patientReads;
  if (!identical(scope.databaseIdentity, reader.databaseIdentity) ||
      scope.ownerUid.isEmpty ||
      scope.ownerUid != repos.db.getOwnerUid() ||
      scope.patientId.trim().isEmpty ||
      scope.revision != reader.revision) {
    throw StateError('Stale patient read scope');
  }
  final patient = repos.patients.getById(scope.patientId);
  if (patient == null) throw StateError('Patient no longer exists');
  final storedName = normAr('${patient['name'] ?? ''}').trim();
  final idName = scope.patientId.contains(':')
      ? scope.patientId.substring(scope.patientId.lastIndexOf(':') + 1)
      : scope.name;
  if (storedName != normAr(idName).trim() &&
      storedName != normAr(scope.name).trim()) {
    throw StateError('Patient identity no longer matches');
  }

  final metadata = {
    for (final row in repos.db.query(
      "SELECT key, value FROM sync_meta WHERE key IN "
      "('membership.cache', 'membership.revoked', 'membership.last_renewed_ms')",
    ))
      row['key']: row['value'],
  };
  if (metadata['membership.revoked'] == '1') {
    throw StateError('Membership revoked');
  }
  final rawMembership = metadata['membership.cache'];
  if (rawMembership == null || rawMembership == '') return null;
  final membership = Membership.parse(jsonDecode(rawMembership as String));
  final renewedAt = int.tryParse(
    '${metadata['membership.last_renewed_ms'] ?? ''}',
  );
  if (!membership.active ||
      membershipLeaseExpired(
        membership: membership,
        lastRenewed: renewedAt == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch(renewedAt),
        now: DateTime.now(),
      )) {
    throw StateError('Membership unavailable');
  }
  if (membership.isMember && membership.tenantId != scope.ownerUid) {
    throw StateError('Membership owner changed');
  }
  if (!membership.isClinicScoped) return null;
  final clinics = membership.clinics.toSet();
  if (scope.clinic.isNotEmpty && !clinics.contains(scope.clinic.trim())) {
    throw StateError('Patient clinic is not permitted');
  }
  return clinics;
}

void _assertFresh(Repositories repos, PatientReadScope scope) {
  if (!identical(scope.databaseIdentity, repos.patientReads.databaseIdentity) ||
      scope.ownerUid != repos.db.getOwnerUid() ||
      scope.revision != repos.patientReads.revision) {
    throw StateError('Patient scope changed during read');
  }
  // Re-check membership after the explicit full-range query. Revision protects
  // local membership changes; this also fails closed on malformed/revoked data.
  _assertScope(repos, scope);
}

String _effectiveIdentity(
  String requested,
  List<Row> rows,
  LazyIdentityResolver resolver,
) {
  if (requested.isEmpty) return '';
  return distinctIdentityPhones(rows, resolver).length >= 2 ? requested : '';
}

LazyIdentityResolver _identityResolver(
  Repositories repos,
  Set<String>? allowed,
) {
  Row? permitted(Row? row) {
    if (row == null) return null;
    if (allowed != null && !allowed.contains('${row['clinic'] ?? ''}'.trim())) {
      return null;
    }
    return row;
  }

  return LazyIdentityResolver(
    records: (id) => permitted(repos.records.getById(id)),
    prosthetics: (id) => permitted(repos.prosthetics.getById(id)),
    debts: (id) => permitted(repos.debts.getById(id)),
  );
}

bool _sameTreatmentSummary(
  PatientTreatmentSummary actual,
  PatientTreatmentSummary requested,
) =>
    actual.service == requested.service &&
    actual.isPros == requested.isPros &&
    actual.paidTotal == requested.paidTotal &&
    actual.grossTotal == requested.grossTotal &&
    actual.count == requested.count &&
    actual.colorIdx == requested.colorIdx;
