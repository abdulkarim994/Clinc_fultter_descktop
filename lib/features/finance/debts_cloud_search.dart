/// ف4/الديون — **جلسةُ البحث السحابيّ في الديون** (منطقٌ بلا واجهة).
///
/// تشترك فيها شاشتا الديون (الهاتف `debts_section` والمكتب `debts_desktop`)
/// عبر لوحةٍ واحدة (`debts_cloud_search_panel.dart`) — قاعدةُ المنصّتين.
///
/// ## ما تضمنه
///
///  * **عرضٌ فقط**: الصفوفُ في الذاكرة ([rows]) ولا تُدمَج في القاعدة
///    المحلية (لا `mergePage`) ⇒ لا يتغيّر عددُ المرضى ولا الديون محلياً.
///  * **20 ثم «المزيد» 20** بـkeyset (التاريخ تنازلاً + المعرّف)، و**بلا
///    تكرار**: معرّفٌ رُئي لا يُضاف ثانيةً حتى لو أعاده الخادم.
///  * **الردودُ القديمة تُسقط**: كلُّ بحثٍ جديدٍ يرفع رقمَ الجيل، وردٌّ يحمل
///    جيلاً أقدمَ يُهمل (كتابةٌ سريعةٌ لا تُظهر نتائجَ حرفٍ سابق).
///  * **«تعذّر الوصول» ≠ «لا نتائج»**: [error] للأولى و[noResults] للثانية،
///    ولا تجتمعان.
library;

import '../../data/cloud/debts_cloud_transport.dart';
import '../../data/sync/transport.dart' show PatientSearchCancellation;

/// معاييرُ البحث الحاليّة (اسمٌ و/أو مدى تاريخ + حالةٌ + عيادة).
class DebtsCloudCriteria {
  const DebtsCloudCriteria({
    this.q = '',
    this.from,
    this.to,
    this.status,
    this.clinic,
  });

  final String q;
  final String? from;
  final String? to;
  final String? status;
  final String? clinic;

  /// لا يُسأل الخادم إلا باسمٍ من حرفين فأكثر **أو** بمدى تاريخٍ مكتمل.
  bool get isRunnable =>
      q.trim().length >= 2 ||
      ((from ?? '').isNotEmpty && (to ?? '').isNotEmpty);
}

class DebtsCloudSearchSession {
  DebtsCloudSearchSession(
    this._transport, {
    this.pageSize = kDebtsCloudPageSize,
    DebtsCloudSearchTransport? Function()? transport,
    Object? Function()? scopeKey,
    bool Function()? scopeValid,
  }) : _resolveTransport = transport,
       _scopeKey = scopeKey,
       _scopeValid = scopeValid {
    if (pageSize < 1 || pageSize > 49) {
      throw ArgumentError.value(
        pageSize,
        'pageSize',
        'must be between 1 and 49',
      );
    }
  }

  /// `null` = لا قناةَ سحابية ⇒ كلُّ بحثٍ يُنتج [error] (لا «لا نتائج»).
  final DebtsCloudSearchTransport? _transport;
  final DebtsCloudSearchTransport? Function()? _resolveTransport;
  final Object? Function()? _scopeKey;
  final bool Function()? _scopeValid;
  final int pageSize;

  final List<DebtCloudRow> _rows = [];
  final Set<String> _seen = {};
  DebtsCloudCriteria _criteria = const DebtsCloudCriteria();
  int _gen = 0;
  bool _disposed = false;
  bool _hasScope = false;
  Object? _scope;
  DebtsCloudQuery? _failedQuery;
  DebtCloudRow? _cursor;
  PatientSearchCancellation? _cancellation;
  DebtsCloudSearchTransport? _boundTransport;

  /// Retained rows are fenced too: a context loss needs no new query to clear.
  List<DebtCloudRow> get rows {
    refreshScope();
    return List.unmodifiable(_rows);
  }

  int get token => _gen;

  bool loading = false;
  bool hasMore = false;
  bool error = false;
  bool searched = false;

  /// «لا نتائج» صادقة: سؤالٌ نجح وعاد فارغاً.
  bool get noResults {
    refreshScope();
    return searched && !error && !loading && _rows.isEmpty;
  }

  DebtsCloudCriteria get criteria => _criteria;

  DebtsCloudSearchTransport? _liveTransport() =>
      _resolveTransport == null ? _transport : _resolveTransport();

  /// Clears the old intent synchronously, before a replacement debounce starts.
  void invalidate() {
    ++_gen;
    final cancellation = _cancellation;
    _cancellation = null;
    _rows.clear();
    _seen.clear();
    _cursor = null;
    _failedQuery = null;
    _boundTransport = null;
    loading = hasMore = error = searched = false;
    cancellation?.cancel();
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    invalidate();
  }

  /// Returns whether the provenance changed. Never carries a cursor into it.
  bool refreshScope() {
    if (_disposed) return false;
    final key = _scopeKey?.call();
    final valid = _scopeValid?.call() ?? true;
    final changed =
        _hasScope &&
        (key != _scope ||
            !valid ||
            (_boundTransport != null &&
                !identical(_boundTransport, _liveTransport())));
    if (changed) invalidate();
    _scope = key;
    _hasScope = true;
    return changed;
  }

  bool _current(int gen) {
    if (_disposed || gen != _gen) return false;
    refreshScope();
    return gen == _gen && (_scopeValid?.call() ?? true);
  }

  /// بحثٌ جديدٌ من الصفحة الأولى. يُلغي ما قبله (الجيل).
  Future<void> search(DebtsCloudCriteria c) async {
    if (_disposed) return;
    invalidate();
    refreshScope();
    _criteria = c;
    if (!c.isRunnable || !(_scopeValid?.call() ?? true)) return;
    await _fetch(_gen, _query());
  }

  /// الصفحةُ التالية (20 أخرى) للمعايير نفسِها.
  Future<void> more() async {
    refreshScope();
    if (_disposed || loading || error || !hasMore || _cursor == null) return;
    await _fetch(_gen, _query(after: _cursor));
  }

  /// A failed continuation is retried at its *attempted raw* cursor, not page 1.
  Future<void> retry() async {
    refreshScope();
    if (_disposed || loading || !(_scopeValid?.call() ?? true)) return;
    final failed = _failedQuery;
    if (failed == null) {
      await search(_criteria);
    } else {
      await _fetch(_gen, failed);
    }
  }

  DebtsCloudQuery _query({DebtCloudRow? after}) => DebtsCloudQuery(
    q: _criteria.q,
    from: _criteria.from,
    to: _criteria.to,
    status: _criteria.status,
    clinic: _criteria.clinic,
    afterDate: after?.date,
    afterId: after?.id,
    limit: pageSize + 1,
  );

  // date DESC, debt ID ASC; use consumed raw rows, never visible/deduped rows.
  static bool _after(DebtCloudRow row, String date, String id) =>
      row.date.compareTo(date) < 0 ||
      (row.date == date && row.id.compareTo(id) > 0);

  Future<void> _fetch(int gen, DebtsCloudQuery query) async {
    if (!_current(gen) || loading) return;
    final cancellation = PatientSearchCancellation();
    _cancellation = cancellation;
    loading = true;
    error = false;
    try {
      final t = _liveTransport();
      if (t == null) throw StateError('لا قناةَ سحابية');
      _boundTransport = t;
      final fetched = t is CancellableDebtsCloudSearchTransport
          ? await (t as CancellableDebtsCloudSearchTransport)
                .searchDebtsCancellable(query, cancellation)
          : await t.searchDebts(query);
      if (!_current(gen)) return;
      if (fetched.length > query.limit) {
        throw StateError('Debt search returned more than the requested limit');
      }
      String? date = query.afterDate, id = query.afterId;
      for (final row in fetched) {
        if (row.id.isEmpty || (id != null && !_after(row, date ?? '', id))) {
          throw StateError('Debt search page did not advance its raw cursor');
        }
        date = row.date;
        id = row.id;
      }
      hasMore = fetched.length > pageSize;
      final page = hasMore ? fetched.sublist(0, pageSize) : fetched;
      for (final r in page) {
        if (_seen.add(r.id)) _rows.add(r);
      }
      if (page.isNotEmpty) _cursor = page.last;
      _failedQuery = null;
      error = false;
    } catch (_) {
      if (!_current(gen)) return;
      _failedQuery = query;
      error = true;
      hasMore = false;
    } finally {
      if (_current(gen)) {
        _cancellation = null;
        loading = false;
        searched = true;
      }
    }
  }
}
