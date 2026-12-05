import 'dart:convert';

import 'package:flutter/foundation.dart' show ChangeNotifier;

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
  bool _disposed = false;
  int _generation = 0;
  Object? _pageError;
  Object? _contextError;
  Future<void>? _initialFlight;
  Future<void>? _moreFlight;

  PatientReadScope get scope => _scope;
  List<Row> get items => List<Row>.unmodifiable(_items);
  Map<PatientVisitKey, PatientVisitContext> get contexts =>
      Map<PatientVisitKey, PatientVisitContext>.unmodifiable(_contexts);
  bool get hasMore => _hasMore;
  bool get isLoading => _isLoading;
  bool get isLoadingMore => _isLoadingMore;
  Object? get pageError => _pageError;
  Object? get contextError => _contextError;

  /// Loads only the first bounded visit page. No network/history future is
  /// started or awaited here.
  Future<void> loadInitial() {
    if (_disposed) return Future<void>.value();
    final running = _initialFlight;
    if (running != null) return running;
    _items.clear();
    _contexts.clear();
    _cursor = null;
    _hasMore = false;
    _pageError = null;
    _contextError = null;
    _isLoading = true;
    _notify();
    final flight = _loadPage(_scope, _generation, null);
    _initialFlight = flight;
    return flight.whenComplete(() {
      if (identical(_initialFlight, flight)) _initialFlight = null;
    });
  }

  /// Loads one bounded continuation; a failed request keeps rows and cursor
  /// intact so the same action can safely retry.
  Future<void> loadMore() {
    if (_disposed || !_hasMore || _isLoading) return Future<void>.value();
    final running = _moreFlight;
    if (running != null) return running;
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

  /// A changed profile scope discards old cursors and rows before the next
  /// first-page read. Page reads are never widened to compensate for changes.
  void replaceScope(PatientReadScope scope) {
    if (_disposed || _sameScope(_scope, scope)) return;
    _generation++;
    _scope = scope;
    _items.clear();
    _contexts.clear();
    _cursor = null;
    _hasMore = false;
    _pageError = null;
    _contextError = null;
    _isLoading = false;
    _isLoadingMore = false;
    _initialFlight = null;
    _moreFlight = null;
    _notify();
  }

  Future<void> _loadPage(
    PatientReadScope scopeAtStart,
    int generationAtStart,
    PatientVisitCursor? cursor,
  ) async {
    try {
      final page = await _readPage(scopeAtStart, cursor);
      if (!_accept(scopeAtStart, generationAtStart)) return;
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
        try {
          final pageContexts = await _readContexts(scopeAtStart, keys);
          if (!_accept(scopeAtStart, generationAtStart)) return;
          _contexts.addAll(pageContexts);
          _contextError = null;
        } catch (error) {
          if (_accept(scopeAtStart, generationAtStart)) {
            _contextError = error;
          }
        }
      }
    } catch (error) {
      if (_accept(scopeAtStart, generationAtStart)) _pageError = error;
    } finally {
      if (_accept(scopeAtStart, generationAtStart)) {
        _isLoading = false;
        _isLoadingMore = false;
        _notify();
      }
    }
  }

  bool _accept(PatientReadScope scope, int generation) =>
      !_disposed && generation == _generation && _sameScope(_scope, scope);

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
    _items.clear();
    _contexts.clear();
    _cursor = null;
    _hasMore = false;
    _isLoading = false;
    _isLoadingMore = false;
    _pageError = null;
    _contextError = null;
    _initialFlight = null;
    _moreFlight = null;
    super.dispose();
  }
}

List<TreatmentCardRec> _readTreatmentDetails(
  Repositories repos,
  PatientReadScope scope,
  PatientTreatmentSummary group,
) {
  final summary = repos.patientReads.readProfileSummary(scope);
  final matches = summary.treatments.where(
    (candidate) =>
        candidate.service == group.service && candidate.isPros == group.isPros,
  );
  if (matches.length != 1 || !_sameTreatmentSummary(matches.single, group)) {
    throw StateError('Treatment summary is stale or outside this profile');
  }

  final allowed = _assertScope(repos, scope);
  final tables = _readProfileTables(repos, scope);
  final patientRow = repos.patients.getById(scope.patientId);
  if (patientRow == null) throw StateError('Patient no longer exists');
  final patientName = '${patientRow['name'] ?? scope.name}';
  final resolver = _identityResolver(repos, allowed);
  final identity = _effectiveIdentity(summary.effectiveIdentity, [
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
  if (detail.length != 1 || detail.single.records.length != group.count) {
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
