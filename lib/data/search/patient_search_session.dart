// ignore_for_file: prefer_initializing_formals
/// ============================================================================
///  البحث الموحّد — **جلسةُ بحثٍ واحدة** لكلِّ أسطح البحث (هاتف + مكتب)
/// ============================================================================
///
///  قرار المالك (2026-10-22): قائمةُ نتائجٍ **واحدة**، تامّ > بادئة > احتواء >
///  مشابه، 20 ثم «عرض المزيد» 20 بلا تكرار، مهلةٌ ~300مث، إسقاطُ الردود
///  المتقادمة، وتمييزُ «لا نتائج» من «تعذّر الاتصال بالخادم».
///
///  ## ما تفعله الجلسة — وما لا تفعله
///   • **المحليُّ فوريّ**: [localSearch] (المسارُ المحليُّ القائم: FTS/trigram)
///     يُنادى عند كلِّ تغييرٍ بلا مهلة، وصفوفُه موسومةٌ `isLocal`.
///   • **الخادمُ بعد المهلة**: `search_patients_v2` عبر
///     [UnifiedPatientSearchTransport] — صفوفٌ نحيفةٌ للعرض فقط، **لا دمجَ في
///     القاعدة ولا ملفَّ كاملاً** (فتحُ النتيجة هو ما يجلب الملفّ).
///   • **رمزُ تسلسل**: كلُّ استعلامٍ جديدٍ يرفع [_token]؛ أيُّ ردٍّ يعود برمزٍ
///     أقدمَ يُسقَط بلا أثر — فلا تظهر نتائجُ «أح» فوق نتائج «أحمد».
///   • **الدمجُ بالمعرّف**: صفُّ الخادم يحلّ محلَّ المحليِّ بالمعرّف نفسِه،
///     وصفحاتُ «المزيد» لا تُضيف معرّفاً رأته الجلسة.
///   • **الحالات**: idle · loading · results · noResults · error(offline/
///     unreachable) + [hasMore].
///   • **تصفيةُ العيادة** ([clinicFilter]) على العميل: مربعُ بحثِ العيادة يرى
///     نتائجَ عيادته فقط (والواجهةُ تقول ذلك صراحةً).
///
///  مستقلّةٌ عن Riverpod والودجات عمداً — تُختبر بـ`FakeSyncServer` مباشرةً.
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show ChangeNotifier, VoidCallback;

import '../../core/search/normalize.dart' show kMinServerQueryLength;
import '../sync/transport.dart'
    show
        PatientSearchCursor,
        PatientSearchFailure,
        PatientSearchResult,
        PatientSearchRow,
        PatientSearchCancellation,
        CancellablePatientSearchTransport,
        UnifiedPatientSearchTransport;

enum PatientSearchStatus { idle, loading, results, noResults, error }

/// نتيجةٌ واحدةٌ في القائمة الموحّدة.
class PatientSearchHit {
  const PatientSearchHit({
    required this.id,
    required this.name,
    this.fileCode = '',
    this.clinicId = '',
    this.bucket = 3,
    this.sortKey = '',
    this.isLocal = false,
  });

  factory PatientSearchHit.fromRow(PatientSearchRow r) => PatientSearchHit(
    id: r.id,
    name: r.name,
    fileCode: r.fileCode,
    clinicId: r.clinicId,
    bucket: r.bucket,
    sortKey: r.sortKey,
  );

  final String id;
  final String name;
  final String fileCode;
  final String clinicId;
  final int bucket;
  final String sortKey;

  /// من المسار المحليّ (لم يُرَ على الخادم في هذه الجلسة بعد).
  final bool isLocal;
}

/// المسارُ المحليُّ الفوريّ — يُنادى متزامناً بلا مهلة. لا يرمي (يُلتقط).
typedef LocalPatientSearch = List<PatientSearchHit> Function(String query);

/// Thin local keyset page. Uses the same raw page + one lookahead contract.
typedef LocalPatientSearchPage =
    PatientSearchResult Function(
      String query,
      PatientSearchCursor? after,
      int limit,
    );

/// اسمُ العيادة للعرض من `clinic_id` (= TRIM(اسم العيادة) — `clinicKeyFor`):
/// الاسمُ المضبوطُ في الإعدادات إن طابق، وإلا المعرّفُ نفسُه (لا نُخفيه).
String clinicDisplayName(String clinicId, List<String> clinics) {
  final id = clinicId.trim();
  if (id.isEmpty) return '';
  for (final c in clinics) {
    if (c.trim() == id) return c;
  }
  return id;
}

class PatientSearchSession extends ChangeNotifier {
  PatientSearchSession({
    required UnifiedPatientSearchTransport? Function() transport,
    required bool Function() isOnline,
    bool Function()? serverEnabled,
    this.localSearch,
    this.localPageSearch,
    this.remoteRowProjection,
    Object? Function()? scopeKey,
    bool Function()? scopeValid,
    this.onDispose,
    String? Function()? clinicFilter,
    this.debounce = const Duration(milliseconds: 300),
    this.pageSize = 20,
    this.onCancelInFlight,
    this.directoryEnabled,
    this.remoteDirectoryPage,
    this.remoteScopedPage,
  }) : _transport = transport,
       _isOnline = isOnline,
       _serverEnabled = serverEnabled ?? (() => true),
       _clinicFilter = clinicFilter ?? (() => null),
       _scopeKey = scopeKey ?? (() => null),
       _scopeValid = scopeValid ?? (() => true) {
    if (pageSize < 1 || pageSize > 49) {
      throw ArgumentError.value(pageSize, 'pageSize', 'must be 1..49');
    }
    _scope = _readScope();
  }

  final UnifiedPatientSearchTransport? Function() _transport;
  final bool Function() _isOnline;
  final bool Function() _serverEnabled;
  final String? Function() _clinicFilter;
  final LocalPatientSearch? localSearch;
  final LocalPatientSearchPage? localPageSearch;

  /// Applied after raw-page progress/lookahead accounting, never by transport
  /// prefiltering. Null excludes; exceptions fail the page and remain retryable.
  /// A projection may change presentation clinic only, not identity/raw fields
  /// or opaque rank keys. The source must retain its raw keyset ordering.
  final PatientSearchRow? Function(PatientSearchRow)? remoteRowProjection;
  final Object? Function() _scopeKey;
  final bool Function() _scopeValid;
  final VoidCallback? onDispose;
  final Duration debounce;
  final int pageSize;
  final bool Function()? directoryEnabled;
  final Future<PatientSearchResult> Function(
    PatientSearchCursor?, int, PatientSearchCancellation,
  )? remoteDirectoryPage;
  /// Returns null only for a mode that explicitly retains the v2 transport.
  /// Sparse callers must return a failure, not silently fall back to v2.
  final Future<PatientSearchResult>? Function(
    String, PatientSearchCursor?, int, PatientSearchCancellation,
  )? remoteScopedPage;

  bool get directoryActive => _query.isEmpty &&
      (directoryEnabled?.call() ?? false) && remoteDirectoryPage != null;


  /// Optional cancellation hook invoked whenever an in-flight server search
  /// is superseded by a newer query or when the session is disposed.
  final VoidCallback? onCancelInFlight;

  String _query = '';
  int _token = 0;
  Timer? _timer;
  bool _disposed = false;
  bool _notifierDisposed = false;
  int _notificationDepth = 0;
  bool _busy = false;
  bool _loadingMore = false;
  bool _nearEndConsumed = false;
  bool _firstPageDone = false;
  bool _serverActive = false;
  int _budget = 20;
  int _initialPages = 0;
  late (Object?, bool) _scope;
  _SearchSource _local = _SearchSource();
  _SearchSource _remote = _SearchSource();
  final Map<(String, String), PatientSearchHit> _visible = {};
  PatientSearchCancellation? _request;

  (Object?, bool) _readScope() {
    try {
      return ((_scopeKey(), clinicFilter), _scopeValid());
    } catch (_) {
      return (null, false);
    }
  }

  /// Scope keys must be stable values. Getters clear stale rows synchronously,
  /// but defer notification/dispatch so a widget build never notifies itself.
  void refreshScope() => _refreshScope();

  bool _refreshScope() {
    if (_disposed) return false;
    final current = _readScope();
    if (current == _scope) return false;
    final t = _begin(_query, scope: current);
    scheduleMicrotask(() {
      if (_disposed || t != _token) return;
      _notify();
      if (!_firstPageDone) {
        unawaited(_drive(t, usedPages: _initialPages));
      }
    });
    return true;
  }

  bool _current(int t) {
    if (_disposed || t != _token) return false;
    _refreshScope();
    return !_disposed && t == _token && _scope.$2;
  }

  String get query => _query;
  int get token {
    _refreshScope();
    return _token;
  }

  bool get serverActive {
    _refreshScope();
    return _serverActive;
  }

  bool get hasMore {
    _refreshScope();
    return !_disposed && (_local.remaining || _remote.remaining);
  }

  bool get loadingMore {
    _refreshScope();
    return _loadingMore;
  }

  PatientSearchFailure? get failure {
    _refreshScope();
    return _local.failure ?? _remote.failure;
  }

  String? get clinicFilter {
    final c = _clinicFilter()?.trim();
    return c == null || c.isEmpty ? null : c;
  }

  List<PatientSearchHit> get hits {
    _refreshScope();
    if (_disposed || !_scope.$2) return const [];
    return _visible.values.toList()..sort(_compareHits);
  }

  List<PatientSearchHit> get serverHits =>
      hits.where((h) => !h.isLocal).toList();

  PatientSearchStatus get status {
    final visible = hits;
    if (_query.isEmpty && !directoryActive) return PatientSearchStatus.idle;
    if (visible.isNotEmpty) return PatientSearchStatus.results;
    if (failure != null) return PatientSearchStatus.error;
    if (loadingFirstPage || hasMore) return PatientSearchStatus.loading;
    return PatientSearchStatus.noResults;
  }

  bool get loadingFirstPage {
    _refreshScope();
    return _serverActive && !_firstPageDone;
  }

  void setQuery(String raw) {
    if (_disposed) return;
    final q = raw.trim();
    if (q == _query && !(directoryActive && !_serverActive)) {
      _refreshScope(); // Same text can still have a different scope.
      return;
    }
    final t = _begin(q);
    if (!_current(t)) {
      _notify();
      return;
    }
    _timer = Timer(
      _serverActive && !directoryActive ? debounce : Duration.zero,
      () => unawaited(_drive(t, usedPages: _initialPages)),
    );
    _notify();
  }

  Future<void> runNow(String raw) async {
    if (_disposed) return;
    final t = _begin(raw.trim());
    _notify();
    await _drive(t, usedPages: _initialPages);
  }

  /// Screen scroll listeners share the same guarded continuation as the
  /// manual button. The initial debounce cannot widen the budget; a failed
  /// source must not block a healthy local/remote source from continuing.
  void loadMoreNearEnd(double extentAfter) {
    if (_disposed) return;
    // Flutter can notify the old near-end scroll position repeatedly while
    // a newly loaded page is being laid out. In particular, a local request
    // can finish synchronously and release _busy before the next notification
    // from that same scroll action. Spend only one continuation per approach.
    // Scrolling away rearms it; the explicit "more" button remains available.
    if (extentAfter > 240) {
      _nearEndConsumed = false;
      return;
    }
    if (_nearEndConsumed ||
        (_query.isEmpty && !directoryActive) ||
        loadingFirstPage ||
        _busy ||
        !hasMore) {
      return;
    }
    _nearEndConsumed = true;
    unawaited(loadMore());
  }

  Future<void> loadMore() async {
    if (_refreshScope()) {
      await _drive(_token, usedPages: _initialPages);
      return; // A new scope starts at the initial budget, never an old cursor.
    }
    if (_disposed || _busy || !hasMore) return;
    _timer?.cancel();
    _timer = null;
    _budget += pageSize;
    _loadingMore = true;
    await _drive(_token, usedPages: _firstPageDone ? 0 : _initialPages);
  }

  Future<void> retry() async {
    if (_refreshScope()) {
      await _drive(_token, usedPages: _initialPages);
      return;
    }
    if (_disposed || _busy) return;
    if (failure == null) {
      await runNow(_query);
      return;
    }
    _local.failure = null;
    _remote.failure = null;
    _loadingMore = _firstPageDone;
    await _drive(_token, usedPages: _firstPageDone ? 0 : _initialPages);
  }

  int _begin(String q, {(Object?, bool)? scope}) {
    final oldRequest = _request;
    _request = null;
    final t = ++_token; // Invalidate BEFORE any user cancellation callback.
    _timer?.cancel();
    _timer = null;
    _query = q;
    _scope = scope ?? _readScope();
    _visible.clear();
    _local = _SearchSource();
    _remote = _SearchSource();
    _budget = pageSize;
    _initialPages = 0;
    _busy = false;
    _loadingMore = false;
    _nearEndConsumed = false;
    _firstPageDone = false;
    _serverActive = false;
    oldRequest?.cancel();
    if (oldRequest != null) _call(onCancelInFlight);
    if (!_current(t) || (q.isEmpty && !directoryActive)) return t;
    if (directoryActive) {
      _serverActive = true;
      _remote.more = true;
      return t;
    }
    _local.more = localPageSearch != null || localSearch != null;
    var enabled = false;
    try {
      enabled =
          _serverEnabled() &&
          q.runes.length >= kMinServerQueryLength &&
          _transport() != null;
    } catch (_) {
      if (_current(t)) _remote.failure = PatientSearchFailure.unreachable;
    }
    if (!_current(t)) return t;
    _serverActive = enabled;
    _remote.more = _serverActive;
    if (_local.more) {
      _readLocal(t);
      if (_current(t)) {
        _initialPages = 1;
        _mergeAvailable(provisional: true);
      }
    }
    return t;
  }

  /// Each action consumes <=4 bounded raw pages TOTAL across both sources.
  /// Unselected source heads are one page at most; no history or result cache.
  Future<void> _drive(int t, {int usedPages = 0}) async {
    if (!_current(t) || _busy || (_query.isEmpty && !directoryActive)) return;
    _timer?.cancel();
    _timer = null;
    _busy = true;
    _notify();
    final maxPages = directoryActive ? 1 : 4;
    while (_current(t)) {
      // Establish all missing frontiers BEFORE promoting another source's
      // speculative heads. Otherwise a skewed merge can overfill the hidden
      // buffer when those speculative rows are subsequently displaced.
      if (usedPages < maxPages && _needsPage(_remote)) {
        usedPages++;
        await _readRemote(t);
      } else if (usedPages < maxPages && _needsPage(_local)) {
        usedPages++;
        _readLocal(t);
      } else if (!_mergeAvailable()) {
        break;
      }
    }
    if (!_current(t)) return;
    _mergeAvailable();
    _busy = false;
    _loadingMore = false;
    _firstPageDone = true;
    _notify();
  }

  bool _needsPage(_SearchSource source) {
    if (!source.more || source.failure != null || source.heads.isNotEmpty) {
      return false;
    }
    if (_visible.length < _budget || source.cursor == null) return true;
    // UI frontier scheduling only, NOT a server cursor validity/SQL proof.
    final c = source.cursor!;
    return _compareTuple(c.bucket, c.sortKey, c.id, _worst()) < 0;
  }

  void _readLocal(int t) {
    final source = _local;
    PatientSearchResult result;
    try {
      final paged = localPageSearch;
      if (paged != null) {
        result = paged(_query, source.cursor, pageSize + 1);
      } else {
        // Compatibility callback may still produce suggestions. Do not retain
        // its whole output as a hidden cache; new production callers use pages.
        final rows = localSearch!(_query);
        result = PatientSearchResult.ok([
          for (final h in rows.skip(source.legacyOffset).take(pageSize + 1))
            PatientSearchRow(
              id: h.id,
              name: h.name,
              fileCode: h.fileCode,
              clinicId: h.clinicId,
              bucket: h.bucket,
              sortKey: h.sortKey,
            ),
        ]);
      }
    } catch (_) {
      result = const PatientSearchResult.failed(
        PatientSearchFailure.unreachable,
      );
    }
    if (_current(t)) _accept(source, result, local: true);
  }

  Future<void> _readRemote(int t) async {
    final source = _remote;
    PatientSearchResult result;
    final signal = PatientSearchCancellation();
    try {
      if (!_isOnline()) {
        source.failure = PatientSearchFailure.offline;
        return;
      }
      final transport = _transport();
      if (!_current(t)) return;
      if (transport == null) {
        source.failure = PatientSearchFailure.unreachable;
        return;
      }
      _request = signal;
      final scoped = directoryActive ? null :
          remoteScopedPage?.call(_query, source.cursor, pageSize + 1, signal);
      result = directoryActive
          ? await remoteDirectoryPage!(source.cursor, pageSize, signal)
          : scoped != null
          ? await scoped
          : await (transport is CancellablePatientSearchTransport
          ? (transport as CancellablePatientSearchTransport)
                .searchPatientsV2Cancellable(
                  query: _query,
                  after: source.cursor,
                  limit: pageSize + 1,
                  cancellation: signal,
                )
          : transport.searchPatientsV2(
              query: _query,
              after: source.cursor,
              limit: pageSize + 1,
            ));
    } catch (_) {
      result = const PatientSearchResult.failed(
        PatientSearchFailure.unreachable,
      );
    }
    if (!_current(t)) return;
    if (identical(_request, signal)) _request = null;
    _accept(source, result, local: false);
  }

  void _accept(
    _SearchSource source,
    PatientSearchResult result, {
    required bool local,
  }) {
    if (!result.ok) {
      source.failure = result.failure;
      return;
    }
    final raw = result.rows;
    if (raw.length > (directoryActive && !local ? pageSize : pageSize + 1)) {
      // A custom page seam must obey the same limit as the real transport.
      // Reject before changing progress/heads, retaining the attempted cursor.
      source.failure = PatientSearchFailure.unreachable;
      return;
    }
    final rawHasMore = directoryActive && !local
        ? raw.length == pageSize
        : raw.length > pageSize;
    final page = raw.take(pageSize).toList();
    final next = page.isEmpty ? null : _cursorFor(page.last);
    // Opaque tuple equality only. Do not pretend Dart UTF-16 ordering verifies
    // PostgreSQL C collation. A repeated endpoint/replayed consumed boundary
    // is a protocol failure, not successful exhaustion or zero-added progress.
    if (next != null &&
        (source.recent.any((c) => _sameCursor(c, next)) ||
            (source.cycleCheckpoint != null &&
                _sameCursor(source.cycleCheckpoint!, next)) ||
            (source.cursor != null &&
                page
                    .skip(1)
                    .any((r) => _sameCursor(source.cursor!, _cursorFor(r)))))) {
      source.failure = PatientSearchFailure.unreachable;
      return;
    }
    // Stage eligible heads after accounting for the UNPROJECTED raw page.
    // Commit progress only if projection succeeds, so a callback exception
    // retries the same attempted raw page rather than silently skipping it.
    final staged = <PatientSearchHit>[];
    try {
      final clinic = clinicFilter;
      for (final rawRow in page) {
        final project = remoteRowProjection;
        final r = !local && project != null ? project(rawRow) : rawRow;
        if (r == null) continue;
        if (r.id != rawRow.id ||
            r.name != rawRow.name ||
            r.fileCode != rawRow.fileCode ||
            r.bucket != rawRow.bucket ||
            r.sortKey != rawRow.sortKey) {
          throw StateError('Remote projection changed canonical fields/rank');
        }
        if (clinic != null && r.clinicId.trim() != clinic) continue;
        final hit = PatientSearchHit(
          id: r.id,
          name: r.name,
          fileCode: r.fileCode,
          clinicId: r.clinicId,
          bucket: r.bucket,
          sortKey: r.sortKey,
          isLocal: local,
        );
        if (staged.any((h) => _identity(h) == _identity(hit))) continue;
        staged.add(hit);
      }
    } catch (_) {
      source.failure = PatientSearchFailure.unreachable;
      return;
    }
    source.failure = null;
    source.more = rawHasMore;
    source.legacyOffset += page.length;
    if (next != null) {
      source.cursor = next;
      source.recent.add(next);
      if (source.recent.length > 4) source.recent.removeAt(0);
      // Constant-space cycle detection also catches cycles longer than the
      // small immediate replay window (e.g. fully excluded sparse pages).
      source.cycleSpan++;
      if (source.cycleCheckpoint == null ||
          source.cycleSpan == source.cyclePower) {
        source.cycleCheckpoint = next;
        source.cyclePower *= 2;
        source.cycleSpan = 0;
      }
    }
    source.heads.addAll(staged);
  }

  bool _mergeAvailable({bool provisional = false}) {
    var changed = false;
    final headsBefore = _local.heads.length + _remote.heads.length;
    // Server canonical representation wins even if its local twin ranked
    // earlier; clinic is presentation identity, never authorization.
    for (final hit in _remote.heads.toList()) {
      final key = _identity(hit);
      if (_visible.containsKey(key)) {
        _visible[key] = hit;
        _remote.heads.remove(hit);
        changed = true;
      }
      _local.heads.removeWhere((h) => _identity(h) == key);
    }
    for (final source in [_local, _remote]) {
      source.heads.removeWhere((h) => _visible.containsKey(_identity(h)));
    }
    while (_local.heads.isNotEmpty || _remote.heads.isNotEmpty) {
      final source = _local.heads.isEmpty
          ? _remote
          : _remote.heads.isEmpty ||
                _compareHits(_local.heads.first, _remote.heads.first) <= 0
          ? _local
          : _remote;
      final hit = source.heads.first;
      if (_visible.length >= _budget) {
        final worst = _worst();
        if (_compareHits(hit, worst) >= 0) break;
      }
      if (!provisional &&
          [_local, _remote].any(
            (s) =>
                s.heads.isEmpty &&
                s.more &&
                s.failure == null &&
                (s.cursor == null ||
                    _compareTuple(
                          s.cursor!.bucket,
                          s.cursor!.sortKey,
                          s.cursor!.id,
                          hit,
                        ) <
                        0),
          )) {
        // An unseen source head can still precede this candidate. Yield to a
        // bounded fetch, or leave an explicit continuation when drain4 is used.
        break;
      }
      if (_visible.length >= _budget) {
        final worst = _worst();
        _visible.remove(_identity(worst));
        final displaced = worst.isLocal ? _local : _remote;
        displaced.heads.add(worst);
        displaced.heads.sort(_compareHits);
      }
      source.heads.remove(hit);
      _visible[_identity(hit)] = hit;
      changed = true;
    }
    assert(
      _local.heads.length <= pageSize && _remote.heads.length <= pageSize,
      'At most one hidden page per source',
    );
    return changed || _local.heads.length + _remote.heads.length < headsBefore;
  }

  PatientSearchHit _worst() =>
      _visible.values.reduce((a, b) => _compareHits(a, b) > 0 ? a : b);

  void _notify() => notifyListeners();

  @override
  void notifyListeners() {
    if (_disposed) return;
    _notificationDepth++;
    try {
      super.notifyListeners();
    } finally {
      _notificationDepth--;
      // Flutter cannot clear its listener array during a notification. Track
      // inherited/manual dispatch as well as session updates, and finalize
      // through the actual dispose override only when every dispatch unwinds.
      if (_disposed && _notificationDepth == 0) dispose();
    }
  }

  static void _call(VoidCallback? callback) {
    try {
      callback?.call();
    } catch (_) {
      // A synchronous lifecycle hook cannot prevent invalidation/disposal.
    }
  }

  @override
  void dispose() {
    if (!_disposed) {
      _disposed = true;
      ++_token;
      _timer?.cancel();
      _timer = null;
      final request = _request;
      _request = null;
      _visible.clear();
      _local = _SearchSource();
      _remote = _SearchSource();
      _busy = false;
      _loadingMore = false;
      _serverActive = false;
      request?.cancel();
      if (request != null) _call(onCancelInFlight);
      _call(onDispose);
    }
    if (_notificationDepth == 0 && !_notifierDisposed) {
      _notifierDisposed = true;
      super.dispose();
    }
  }
}

class _SearchSource {
  final List<PatientSearchHit> heads = [];
  final List<PatientSearchCursor> recent = [];
  PatientSearchCursor? cursor;
  PatientSearchCursor? cycleCheckpoint;
  int cycleSpan = 0;
  int cyclePower = 1;
  PatientSearchFailure? failure;
  int legacyOffset = 0;
  bool more = false;
  bool get remaining => heads.isNotEmpty || (more && failure == null);
}

(String, String) _identity(PatientSearchHit h) => (h.id, h.clinicId.trim());
PatientSearchCursor _cursorFor(PatientSearchRow r) =>
    PatientSearchCursor(bucket: r.bucket, sortKey: r.sortKey, id: r.id);
bool _sameCursor(PatientSearchCursor a, PatientSearchCursor b) =>
    a.bucket == b.bucket && a.sortKey == b.sortKey && a.id == b.id;

int _compareHits(PatientSearchHit a, PatientSearchHit b) =>
    _compareTuple(a.bucket, a.sortKey, a.id, b);

int _compareTuple(int bucket, String key, String id, PatientSearchHit b) {
  final rank = bucket.compareTo(b.bucket);
  if (rank != 0) return rank;
  final name = _scalarCompare(key, b.sortKey);
  return name != 0 ? name : _scalarCompare(id, b.id);
}

// Presentation merge only: scalar ordering avoids UTF-16 surrogate ordering.
// Server keys remain opaque and these comparisons never validate raw cursors.
int _scalarCompare(String a, String b) {
  final left = a.runes.iterator;
  final right = b.runes.iterator;
  while (true) {
    final l = left.moveNext();
    final r = right.moveNext();
    if (!l || !r) {
      return l == r
          ? 0
          : l
          ? 1
          : -1;
    }
    final c = left.current.compareTo(right.current);
    if (c != 0) return c;
  }
}
