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
    String? Function()? clinicFilter,
    this.debounce = const Duration(milliseconds: 300),
    this.pageSize = 20,
    this.onCancelInFlight,
  })  : _transport = transport,
        _isOnline = isOnline,
        _serverEnabled = serverEnabled ?? (() => true),
        _clinicFilter = clinicFilter ?? (() => null);

  final UnifiedPatientSearchTransport? Function() _transport;
  final bool Function() _isOnline;
  final bool Function() _serverEnabled;
  final String? Function() _clinicFilter;
  final LocalPatientSearch? localSearch;
  final Duration debounce;
  final int pageSize;

  /// Optional cancellation hook invoked whenever an in-flight server search
  /// is superseded by a newer query or when the session is disposed.
  final VoidCallback? onCancelInFlight;

  String _query = '';
  int _token = 0;
  Timer? _timer;
  bool _disposed = false;

  List<PatientSearchHit> _local = const [];
  final List<PatientSearchHit> _server = [];
  final Set<String> _serverIds = {};
  PatientSearchCursor? _cursor;
  bool _hasMore = false;
  bool _firstPageDone = false;
  bool _inFlight = false;
  bool _loadingMore = false;
  bool _serverActive = false;
  PatientSearchFailure? _failure;

  // ── القراءة ──────────────────────────────────────────────────────────────

  String get query => _query;

  /// رمزُ الاستعلام الجاري (للاختبار: يثبت إسقاطَ المتقادم).
  int get token => _token;

  /// هل يُسأل الخادمُ لهذا الاستعلام؟ (علمٌ + قناةٌ + طولٌ كافٍ)
  bool get serverActive => _serverActive;

  bool get hasMore => _hasMore;
  bool get loadingMore => _loadingMore;
  PatientSearchFailure? get failure => _failure;

  /// العيادةُ التي تُقصَر عليها النتائجُ (null = كلُّ العيادات).
  String? get clinicFilter {
    final c = _clinicFilter()?.trim();
    return (c == null || c.isEmpty) ? null : c;
  }

  /// القائمةُ الموحّدة: صفوفُ الخادم بترتيبه (bucket, sort_key, id) ثم ما
  /// بقي من المحليّ بلا نظيرٍ خادميّ — مقصورةً على [clinicFilter] إن وُجد.
  List<PatientSearchHit> get hits {
    final merged = <PatientSearchHit>[
      ..._server,
      for (final h in _local)
        if (!_serverIds.contains(h.id)) h,
    ];
    final c = clinicFilter;
    if (c == null) return merged;
    return [
      for (final h in merged)
        if (h.clinicId.trim() == c) h,
    ];
  }

  /// صفوفُ الخادم وحدَها (بعد تصفية العيادة) — ما لا يعرفه المحليُّ عادةً.
  List<PatientSearchHit> get serverHits => [
        for (final h in hits)
          if (!h.isLocal) h,
      ];

  PatientSearchStatus get status {
    if (_query.isEmpty) return PatientSearchStatus.idle;
    final visible = hits;
    if (_serverActive && !_firstPageDone) {
      return visible.isEmpty
          ? PatientSearchStatus.loading
          : PatientSearchStatus.results;
    }
    if (visible.isNotEmpty) return PatientSearchStatus.results;
    if (_failure != null) return PatientSearchStatus.error;
    return PatientSearchStatus.noResults;
  }

  /// هل الصفحةُ الأولى من الخادم قيد الانتظار؟
  bool get loadingFirstPage => _serverActive && !_firstPageDone;

  // ── الكتابة ──────────────────────────────────────────────────────────────

  /// تغيّرُ نصِّ البحث (كلُّ ضغطة): المحليُّ فوراً، والخادمُ بعد [debounce].
  void setQuery(String raw) {
    if (_disposed) return;
    final q = raw.trim();
    if (q == _query) return; // لا جديد ⇒ لا نداءَ ولا وميض.
    _begin(q);
    if (_serverActive) {
      final t = _token;
      _timer = Timer(debounce, () => unawaited(_fetch(t, first: true)));
    }
    _notify();
  }

  /// نفسُ [setQuery] بلا مهلة — يعيد مستقبلاً يكتمل بعد الصفحة الأولى.
  /// (للاختبارات وللبذر الخارجيّ حين يُعرف النصُّ كاملاً.)
  Future<void> runNow(String raw) async {
    if (_disposed) return;
    final q = raw.trim();
    _begin(q);
    _notify();
    if (_serverActive) await _fetch(_token, first: true);
  }

  /// «عرض المزيد»: الصفحةُ التالية بالـkeyset. لا شيءَ إن لم يبقَ مزيد.
  Future<void> loadMore() async {
    if (_disposed || !_hasMore || _loadingMore || _inFlight) return;
    _loadingMore = true;
    _notify();
    await _fetch(_token, first: false);
  }

  /// إعادةُ المحاولة بعد تعذّر الاتصال (نفسُ الاستعلام من أوّله).
  Future<void> retry() => runNow(_query);

  void _begin(String q) {
    _timer?.cancel();
    _timer = null;
    if (_inFlight) {
      _cancelInFlight();
    }
    _token++;
    _query = q;
    _server.clear();
    _serverIds.clear();
    _cursor = null;
    _hasMore = false;
    _firstPageDone = false;
    _inFlight = false;
    _loadingMore = false;
    _failure = null;
    _local = const [];
    if (q.isEmpty) {
      _serverActive = false;
      return;
    }
    final ls = localSearch;
    if (ls != null) {
      try {
        _local = [
          for (final h in ls(q))
            PatientSearchHit(
              id: h.id,
              name: h.name,
              fileCode: h.fileCode,
              clinicId: h.clinicId,
              bucket: h.bucket,
              sortKey: h.sortKey,
              isLocal: true,
            ),
        ];
      } catch (_) {
        _local = const []; // المحليُّ أفضلُ جهد — لا يُسقط الجلسة.
      }
    }
    var enabled = false;
    try {
      enabled = _serverEnabled() &&
          q.runes.length >= kMinServerQueryLength &&
          _transport() != null;
    } catch (_) {
      enabled = false;
    }
    _serverActive = enabled;
  }

  Future<void> _fetch(int token, {required bool first}) async {
    if (_disposed || token != _token) return;
    UnifiedPatientSearchTransport? t;
    try {
      t = _transport();
    } catch (_) {
      _finishFailure(token, PatientSearchFailure.unreachable);
      return;
    }
    if (t == null) {
      _finishFailure(token, PatientSearchFailure.unreachable);
      return;
    }
    var online = true;
    try {
      online = _isOnline();
    } catch (_) {
      online = false;
    }
    if (!online) {
      _finishFailure(token, PatientSearchFailure.offline);
      return;
    }
    _inFlight = true;
    PatientSearchResult res;
    try {
      res = await t.searchPatientsV2(
        query: _query,
        after: first ? null : _cursor,
        limit: pageSize + 1,
      );
    } catch (e) {
      // النقلُ عقدُه ألّا يرمي — وإن رمى فهو «تعذّر» لا «لا نتائج».
      res = PatientSearchResult.failed(
        PatientSearchFailure.unreachable,
        detail: '$e',
      );
    }
    // 🔴 حارسُ التقادم: استعلامٌ أحدثُ بدأ أثناء الانتظار ⇒ يُسقَط هذا الردّ.
    //  (الشاهدُ السالب في الاختبار: حذفُ هذا السطر يُظهر نتائجَ «أح» فوق
    //  نتائج «أحمد» فيسقط اختبارُ «الردّ المتقادم يُسقَط».)
    if (_disposed || token != _token) return;
    _inFlight = false;
    _loadingMore = false;
    _firstPageDone = true;
    if (!res.ok) {
      _failure = res.failure;
      _hasMore = false;
      _notify();
      return;
    }
    _failure = null;
    final rows = res.rows;
    _hasMore = rows.length > pageSize;
    final page = _hasMore ? rows.sublist(0, pageSize) : rows;
    for (final r in page) {
      // لا تكرارَ عبر الصفحات: معرّفٌ رأته الجلسة لا يُضاف ثانيةً.
      if (_serverIds.add(r.id)) _server.add(PatientSearchHit.fromRow(r));
    }
    if (page.isNotEmpty) {
      final last = page.last;
      _cursor = PatientSearchCursor(
        bucket: last.bucket,
        sortKey: last.sortKey,
        id: last.id,
      );
    }
    _notify();
  }

  void _finishFailure(int token, PatientSearchFailure f) {
    if (_disposed || token != _token) return;
    _inFlight = false;
    _loadingMore = false;
    _firstPageDone = true;
    _hasMore = false;
    _failure = f;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void _cancelInFlight() {
    final cb = onCancelInFlight;
    if (cb == null) return;
    try {
      cb();
    } catch (_) {}
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    if (_inFlight) {
      _inFlight = false;
      _cancelInFlight();
    }
    _token++; // أيُّ ردٍّ عالقٍ يُسقَط.
    super.dispose();
  }
}
