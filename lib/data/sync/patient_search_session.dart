/// ============================================================================
///  م492 — **جلسةُ البحث الموحّدة** `PatientSearchSession`
/// ============================================================================
///
///  المسارُ الواحدُ الذي تُركّبه كلُّ مربّعات البحث (بوابة العيادات،
///  الأرشيف، قائمة العيادة، شاشة الديون) — فلا يتفرّق سلوكٌ بينها:
///
///  1. **محليٌّ فوراً** (فهرس م491): حتى [localLimit] نتيجةً بترتيب الأُلفة
///     — تظهر بلا انتظارِ شبكةٍ ولا تأخير.
///  2. **خادميٌّ تلقائياً** بعد [serverDelay] (~400مث) من توقُّفِ الكتابة،
///     **إن كان المحليُّ أقلَّ من [localLimit]** — bandُ «10 ثم المزيد».
///  3. **«عرض المزيد»** يمدُّ الجلسة بصفحةٍ تالية (keyset قائم في 0107)
///     بتراكمٍ بلا فجوةٍ ولا تكرار.
///  4. النتائجُ الخادميّةُ **بطاقاتٌ خفيفة**: لا تُكتب في `patients` أبداً —
///     الكتابةُ عندَ الضغطِ على البطاقة فقط (`openPatientProfileByName`).
///
///  ## قواعدُ الدمج
///  * المفتاحُ هو معرّفُ المريض (`patients.id`) لا الاسم — فالأسماءُ تتباين.
///  * المحليُّ أولاً ثم الخادميُّ بترتيب الخادم (id تصاعدياً) — والترتيبُ
///    محفوظٌ عبر الصفحات لأنّها keysetٌ على المعرّف نفسِه.
///  * كلُّ معرّفٍ يظهر **مرّةً واحدة**: ما ظهر محلياً يُستبعَد من الخادمي.
///
///  لا ترمي أبداً: أيُّ عطلٍ = بقاءُ ما سُلّم محلياً وتوقُّفٌ هادئ.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import 'context.dart';
import 'server_search.dart' show fetchServerSearchPage;
import 'transport.dart' show PullRow;

/// مصدرُ نتيجةٍ في الجلسة.
enum PatientHitSource { local, server }

/// بطاقةُ نتيجةٍ واحدة — محليّةٌ (من فهرس م491) أو خادميّةٌ خفيفة.
class PatientSearchHit {
  const PatientSearchHit({
    required this.id,
    required this.name,
    this.phone = '',
    this.fileCode = '',
    this.lastVisit,
    required this.source,
  });

  final String id;
  final String name;
  final String phone;
  final String fileCode;
  final String? lastVisit;
  final PatientHitSource source;

  bool get isServer => source == PatientHitSource.server;

  /// من صفِّ `patient_index`/`patients` محليّ.
  factory PatientSearchHit.fromLocal(Map<String, Object?> r) => PatientSearchHit(
        id: '${r['id'] ?? ''}',
        name: '${r['name'] ?? ''}',
        phone: '${r['phone'] ?? ''}',
        fileCode: '${r['file_code'] ?? ''}',
        lastVisit: '${r['last_visit'] ?? ''}'.trim().isEmpty
            ? null
            : '${r['last_visit']}',
        source: PatientHitSource.local,
      );

  /// من بطاقةٍ خادميّةٍ خفيفة ([PullRow] لمريضٍ) — بلا كتابةٍ محليّة.
  factory PatientSearchHit.fromServer(PullRow row) => PatientSearchHit(
        id: row.id,
        name: '${row.payload['name'] ?? ''}',
        phone: '${row.payload['phone'] ?? ''}',
        fileCode: '${row.payload['file_code'] ?? ''}',
        lastVisit: '${row.payload['last_visit'] ?? ''}'.trim().isEmpty
            ? null
            : '${row.payload['last_visit']}',
        source: PatientHitSource.server,
      );
}

/// جلسةُ بحثٍ واحدةٌ تُنشأ لكلِّ مربّع وتُطلَق معه ([dispose]).
class PatientSearchSession extends ChangeNotifier {
  PatientSearchSession({
    required this.ctx,
    this.serverDelay = const Duration(milliseconds: 400),
    this.localLimit = 10,
    this.pageSize = 10,
  });

  final SyncContext ctx;

  /// مهلةُ توقُّفِ الكتابة قبل الخادم (بند 2 في العقد).
  final Duration serverDelay;

  /// سقفُ النتائج المحليّة التي تكفي بلا سؤالِ خادم.
  final int localLimit;

  /// حجمُ صفحة الخادم («عرض المزيد» تمدُّ pageSize كلَّ مرة).
  final int pageSize;

  Timer? _timer;
  String _query = '';
  final List<PatientSearchHit> _hits = <PatientSearchHit>[];
  final Set<String> _seen = <String>{};
  bool _busy = false;
  bool _hasMore = false;
  bool _serverFinished = false;
  bool _disposed = false;
  String? _lastId;

  /// النصُّ الحاليُّ المطلوبُ بحثُه (كما كتبه المستخدم).
  String get query => _query;

  /// كلُّ النتائجِ — المحليّةُ أولاً ثم الخادميّة، بلا تكرار.
  List<PatientSearchHit> get hits => List.unmodifiable(_hits);

  /// عددُ النتائجِ المحليّة في هذه الجلسة.
  int get localCount => _hits.where((h) => !h.isServer).length;

  /// هل توجد صفحةٌ خادميّةٌ تالية؟ (زرُّ «عرض المزيد»).
  bool get serverHasMore => _hasMore;

  /// هل استعلامُ خادمٍ جارٍ الآن؟ (مؤشّرُ تحميلٍ رقيق).
  bool get serverBusy => _busy;

  /// هل توجد أيُّ بطاقةٍ خادميّةٍ في النتائج؟ (لإظهارِ فاصلِ «من السيرفر»).
  bool get hasServerHits => _hits.any((h) => h.isServer);

  /// هل انتهى مسارُ الخادم (أُجيبَ أو استُغني عنه)؟ — لإظهار «لا نتائجَ»
  /// قبل أن تكتمل أولُ صفحة → ظهورُ «لا نتائجَ» الكاذب.
  bool get serverFinished => _serverFinished;

  /// يُنادى مع كلِّ تغييرٍ في حقل البحث. يبحث محلياً فوراً، ويُجدوِل
  /// الخادمَ بعد [serverDelay] إن قصر المحليُّ عن [localLimit].
  void update(String raw) {
    if (_disposed) return;
    _query = raw;
    _timer?.cancel();
    _timer = null;
    _busy = false;
    _hasMore = false;
    _serverFinished = false;
    _lastId = null;
    _hits.clear();
    _seen.clear();

    final q = raw.trim();
    if (q.length < 2) {
      _serverFinished = true;
      notifyListeners();
      return;
    }
    try {
      final rows = ctx.repos.patients.searchIndexed(q, limit: localLimit);
      for (final r in rows) {
        final hit = PatientSearchHit.fromLocal(r);
        if (hit.id.isEmpty) continue;
        if (_seen.add(hit.id)) _hits.add(hit);
      }
    } catch (_) {/* سكوتٌ آمن — الخادمُ قد يكفي */}
    notifyListeners();

    if (localCount >= localLimit) {
      _serverFinished = true; // المحليُّ كفى — لا سؤالَ خادم
      return;
    }
    if (!ctx.isOnline()) {
      _serverFinished = true; // بلا شبكة — انتهى المسارُ الخادميُّ هادئاً
      return;
    }
    _timer = Timer(serverDelay, _reachServer);
  }

  /// يمدُّ الجلسة بصفحةٍ خادميّةٍ تالية («عرض المزيد»).
  Future<void> loadMore() => _reachServer();

  Future<void> _reachServer() async {
    if (_disposed || _busy) return;
    final q = _query.trim();
    if (q.length < 2) return;
    _busy = true;
    notifyListeners();
    try {
      final page = await fetchServerSearchPage(
        ctx,
        query: q,
        afterId: _lastId,
        limit: pageSize,
      );
      if (_disposed || q != _query.trim()) return;
      _hasMore = page.hasMore;
      _lastId = page.lastId;
      for (final row in page.rows) {
        if (row.deleted || row.id.isEmpty) continue;
        if (!_seen.add(row.id)) continue;
        _hits.add(PatientSearchHit.fromServer(row));
      }
    } catch (_) {/* سكوتٌ آمن كما في العقد */}
    finally {
      if (!_disposed) {
        _busy = false;
        _serverFinished = true;
        notifyListeners();
      }
    }
  }

  /// يُزيل بطاقةً بعينها — بعدَ جلبِها ودمجِها محلياً (الضغطُ على البطاقة).
  void removeHit(String id) {
    if (_disposed) return;
    final before = _hits.length;
    _hits.removeWhere((h) => h.id == id);
    if (_hits.length != before) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    super.dispose();
  }
}
