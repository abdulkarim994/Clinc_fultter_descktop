/// ناقل Supabase الحقيقي فوق واجهة SyncTransport — النداءان الحرفيان:
///   POST /rest/v1/rpc/apply_changes  { ops: [...] }
///   POST /rest/v1/rpc/pull_changes   { p_lower, p_page_txid, p_page_seq,
///                                      p_upto, p_limit }
/// بترويسات apikey + Authorization: Bearer (رمز الوصول). عند 401 يُجبَر تحديث
/// الجلسة مرة واحدة ثم يعاد النداء (سلوك supabase-js). المحرك لا يتغير بحرف:
/// الخادم المزيف في الاختبارات أثبت العقد نفسه (0010/0011) وهذا يطابقه.
library;

import 'dart:async';
// Booking alert RPCs share the same session/token transport contract. Re-export
// their typed repository so callers that already depend on this transport module
// do not accidentally construct a second auth/session client.
export 'booking_alerts_transport.dart';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../audit/recycle_bin.dart' show RecycleApi;
import '../sync/archive/cold_archive.dart' show ArchiveTransport;
import '../sync/audit_push.dart' show AuditTransport;
import '../sync/error_push.dart' show ErrorTransport;
import '../sync/retention.dart' show TombstonePurge;
import '../sync/transport.dart';
import 'membership_transport.dart'
    show MembershipRevokedException, isMembershipRevokedPayload;

class TransportException implements Exception {
  TransportException(this.message, {this.statusCode, this.code});

  final String? code;

  final String message;
  final int? statusCode;

  @override
  String toString() => 'TransportException($statusCode): $message';
}

/// Only completed transient reads can be replayed. The session client
/// already handles token renewal and reports a closed session separately.
bool retryableStartupRead(Object error) =>
    (error is http.ClientException && error.message != 'session_expired') ||
    (error is TransportException &&
        (error.code == '57014' ||
            const {408, 429, 500, 502, 503, 504}.contains(error.statusCode)));

bool interruptedStartupRead(Object error) =>
    error is TimeoutException || error is http.ClientException ||
    retryableStartupRead(error) ||
    (error is TransportException && const {401, 403}.contains(error.statusCode));

/// S1 — هل الخطأُ «الدالة غير موجودة على الخادم»؟ (PostgREST: 404/PGRST202
/// «Could not find the function …»؛ Postgres: 42883 «function … does not exist»).
/// يُستعمل للرجوع التلقائي من دوال v2 إلى القديمة. أيُّ خطأٍ آخر **لا** يُعدّ غياباً.
bool isMissingRpcFunction(Object e) {
  if (e is! TransportException) return false;
  final m = e.message.toLowerCase();
  return m.contains('could not find the function') ||
      m.contains('pgrst202') ||
      m.contains('42883') ||
      (m.contains('function') && m.contains('does not exist'));
}

class SupabaseTransport
    implements
        RecycleApi,
        StartupImageTransport,
        MoneySnapshotTransport,
        MoneyComputeTransport,
        SyncTransport,
        ArchiveTransport,
        TombstonePurge,
        AuditTransport,
        ErrorTransport,
        StorageTransport,
        LicenseTransport,
        NotificationsTransport,
        AccountProbeTransport,
        FileCodeSearchTransport,
        RevenueHistoryTransport,
        MonthFetchTransport,
        ColdPatientReadTransport,
        RegistryMatchTransport,
        BatchedHistoryTransport,
        ActivePatientsTransport,
        PagedPatientSearchTransport,
        UnifiedPatientSearchTransport,
        RegistrySearchTransport {
  SupabaseTransport({
    required this.baseUrl,
    required this.anonKey,
    required this.accessToken,
    this.onUnauthorized,
    http.Client? httpClient,
    this.timeout = const Duration(seconds: 30),
    this.useV2 = true,
    this.rankedSearch = false,
  }) : _http = httpClient ?? http.Client();

  /// S1 — جرّب دوال v2 (`pull_changes_v2`, `fetch_patient_history_v2`) أولاً.
  /// false = القديمة فقط (مفتاحُ طوارئ).
  final bool useV2;
  final bool rankedSearch;
  // Shared adapters borrow this client so session expiry is handled uniformly.
  http.Client get rpcClient => _http;
  void close() => _http.close();

  /// S1 — دوالُّ v2 التي ردّ الخادمُ بأنها غير موجودة: تُحفظ **للجلسة** (عمر هذا
  /// الكائن) فلا نُعيد المحاولة في كلّ نداء. لا يُحفظ أيُّ فشلٍ عابر.
  final Set<String> _missingFns = <String>{};

  /// للاختبار/التشخيص: دوالُّ v2 المعلَّمةُ غائبة في هذه الجلسة.
  Set<String> get missingServerFunctions => Set.unmodifiable(_missingFns);

  /// نداءُ [v2] أولاً ثم [legacy] عند غياب v2 (وتُعلَّم غائبةً للجلسة).
  Future<Object?> _rpcV2OrLegacy(
    String v2,
    String legacy,
    Map<String, Object?> v2Params,
    Map<String, Object?> legacyParams,
  ) async {
    if (useV2 && !_missingFns.contains(v2)) {
      try {
        return await _rpc(v2, v2Params);
      } on TransportException catch (e) {
        if (!isMissingRpcFunction(e)) rethrow;
        _missingFns.add(v2);
      }
    }
    return _rpc(legacy, legacyParams);
  }

  final String baseUrl;
  final String anonKey;

  /// رمز الوصول الحالي (يُحدَّث استباقياً في خدمة المصادقة).
  final Future<String?> Function() accessToken;

  /// إجبار تحديث الجلسة عند 401 — يعيد الرمز الجديد أو null.
  final Future<String?> Function()? onUnauthorized;

  final http.Client _http;
  final Duration timeout;

  @override Future<Object?> recycle(Map<String,Object?> request)=>_rpc('recycle_v7',{'request':request});

  Future<Map<String, Object?>> ownerHealth() async {
    final data = await _rpc('owner_health_v6', const {});
    return Map<String, Object?>.from(data as Map);
  }

  Future<bool> signOutSession(String target) async {
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(target)) {
      throw ArgumentError('Invalid session target');
    }
    final token = await accessToken();
    if (token == null || token.isEmpty) throw StateError('signed out');
    final result = await _http.post(
      Uri.parse('$baseUrl/rest/v1/rpc/end_other_session_v6'),
      headers: {
        'apikey': anonKey,
        'Authorization': 'Bearer $token',
        'Content-Type': 'application/json',
      },
      body: jsonEncode({'target': target}),
    ).timeout(timeout);
    if (result.statusCode != 200) throw StateError('session revocation failed');
    return jsonDecode(result.body) as bool;
  }

  /// Revoke only the other GoTrue sessions. Never refresh and replay this
  /// request after a change of account.
  Future<void> signOutOtherSessions() async {
    final token = await accessToken();
    if (token == null || token.isEmpty) throw StateError('signed out');
    final response = await _http.post(
      Uri.parse('$baseUrl/auth/v1/logout?scope=others'),
      headers: {'apikey': anonKey, 'Authorization': 'Bearer $token'},
    ).timeout(timeout);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw StateError('session revocation failed');
    }
  }

  Future<Object?> _rpc(String fn, Map<String, Object?> params) async {
    Future<http.Response> call(String? token) => _http
        .post(
          Uri.parse('$baseUrl/rest/v1/rpc/$fn'),
          headers: {
            'apikey': anonKey,
            'Content-Type': 'application/json',
            if (token != null && token.isNotEmpty)
              'Authorization': 'Bearer $token',
          },
          body: jsonEncode(params),
        )
        .timeout(timeout);

    var res = await call(await accessToken());
    if (res.statusCode == 401 && onUnauthorized != null) {
      final fresh = await onUnauthorized!();
      if (fresh != null && fresh.isNotEmpty) res = await call(fresh);
    }
    // فك UTF-8 صريح من البايتات — حمولات عربية لا تعتمد على ترويسة charset.
    final body = utf8.decode(res.bodyBytes, allowMalformed: true);
    if (res.statusCode >= 400) {
      String msg = body;
      String? code;
      try {
        final b = jsonDecode(body);
        // م-عزل — خطأٌ خادميٌّ يحمل رمز «العضوية موقوفة» (استثناءُ
        // apply_changes مثلاً) يُرمى استثناءً مطبوعاً لا «فشل شبكة» عامّاً.
        if (isMembershipRevokedPayload(b)) {
          throw const MembershipRevokedException();
        }
        if (b is Map) {
          code = b['code']?.toString();
          msg = '${b['message'] ?? b['error'] ?? body}';
        }
      } on MembershipRevokedException {
        rethrow;
      } catch (_) {}
      throw TransportException(msg, statusCode: res.statusCode, code: code);
    }
    return body.isEmpty ? null : jsonDecode(body);
  }

  /// م71 — الحذف الفعلي لشواهد القبور القديمة (RPC purge_expired القائم
  /// منذ زمن بلا مستدعٍ). يعيد {purged: n}.
  @override
  Future<int> purgeExpired({required int retainDays}) async {
    final data = await _rpc('purge_expired', {'p_retain_days': retainDays});
    if (data is Map) return (data['purged'] as num?)?.toInt() ?? 0;
    return 0;
  }

  /// م70 — نداء الأرشفة الباردة: يطلب حذف صفوف قديمة من النافذة الساخنة.
  /// الخادم يتحقق بنفسه من الملكية والكيانات وأرضية العمر (المهاجرة 0020)
  /// — القيم هنا مجرد طلب، والضمانة خادمية.
  @override
  Future<int> archiveRows(
    List<Map<String, String>> items, {
    required int minAgeDays,
    int? callerTxid,
  }) async {
    final data = await _rpc('archive_rows', {
      'p_items': items,
      'p_min_age_days': minAgeDays,
      // م133 — صيغة العنصر الواعي بالعدم (Dart 3.12) بطلب المحلل.
      'p_caller_txid': ?callerTxid,
    });
    return data is num ? data.toInt() : int.tryParse('$data') ?? 0;
  }

  @override
  Future<List<ApplyAck>> applyChanges(List<WireOp> ops) async {
    final data = await _rpc('apply_changes', {
      'ops': [for (final o in ops) o.toWire()],
    });
    if (isMembershipRevokedPayload(data)) {
      throw const MembershipRevokedException();
    }
    final results = data is Map ? data['results'] : null;
    if (results is! List || results.length != ops.length) {
      throw const IncompleteAcknowledgement();
    }
    final expected = {for (final op in ops) op.opId: op};
    final acks = <ApplyAck>[];
    for (final r in results) {
      if (r is! Map) throw const IncompleteAcknowledgement();
      final op = expected.remove(r['op_id']);
      final seq = r['server_seq'];
      final applied = r['applied'];
      final skipped = r['skipped'];
      final rejected = r['rejected'];
      if (op == null || r['id'] != op.row['id'] ||
          (r.containsKey('entity') && r['entity'] != op.entity) ||
          (seq != null && (seq is! int || seq <= 0)) ||
          (r.containsKey('applied') && applied is! bool) ||
          (r.containsKey('skipped') && skipped is! bool) ||
          (skipped == true && applied == true) ||
          (rejected != null && (rejected is! String || rejected.isEmpty ||
              applied == true || skipped == true))) {
        throw const IncompleteAcknowledgement();
      }
      acks.add(
        ApplyAck(
          opId: op.opId,
          id: r['id'] as String,
          serverSeq: seq as int?,
          rejected: rejected as String?,
          applied: skipped == true ? false : applied as bool?,
          ledgerUtc: r['ledgerUtc'] as String?,
          ledgerOffset: (r['ledgerOffset'] as num?)?.toInt(),
          appliedHlc: r['applied_hlc']?.toString(),
        ),
      );
    }
    return acks;
  }

  @override
  Future<PullPage> pullChanges({
    required int lower,
    int? pageTxid,
    required int pageSeq,
    int? upto,
    required int limit,
  }) async {
    final pullParams = <String, Object?>{
      'p_lower': lower,
      'p_page_txid': pageTxid,
      'p_page_seq': pageSeq,
      'p_upto': upto,
      'p_limit': limit,
    };
    // S1 — pull_changes_v2 (مقارنة صفٍّ keyset) إن وُجد، وإلا pull_changes
    // القديمة تلقائياً. العقدُ والمخرجاتُ نفسُها.
    final data = await _rpcV2OrLegacy(
      'pull_changes_v2',
      'pull_changes',
      pullParams,
      pullParams,
    );
    // م-عزل — الخادم يعيد 200 بجسم {"error":"membership_revoked"} لعضوٍ
    // أُوقف حسابُه. نرميه استثناءً مطبوعاً: المحرّك يوقف المزامنة ويقفل
    // الشاشة. 🔴 بلا هذا الفحص كان الجسمُ يُقرأ «صفحةً فارغة ناجحة» فيتقدّم
    // المؤشر ويبدو الجهازُ متزامناً وهو معزولٌ عن الخادم.
    if (isMembershipRevokedPayload(data)) {
      throw const MembershipRevokedException();
    }
    if (data is! Map || data['safe'] is! int || data['rows'] is! List) {
      throw const FormatException('Incomplete synchronization response');
    }
    final map = data;
    final rows = (map['rows'] as List).cast<Map>();
    for (final row in rows) {
      if (row['id'] is! String || row['entity'] is! String ||
          row['txid'] is! int || row['server_seq'] is! int ||
          (row['payload'] is! Map && !const [true,1,'t'].contains(row['_deleted']))) {
        throw const FormatException('Invalid synchronization row');
      }
    }
    return PullPage(
      rows: [
        for (final r in rows)
          PullRow(
            entity: '${r['entity']}',
            id: '${r['id']}',
            payload: r['payload'] is Map
                ? Map<String, Object?>.from(r['payload'] as Map)
                : const {},
            clinicId: r['clinic_id'],
            hlc: r['_hlc'] as String?,
            deleted:
                r['_deleted'] == true ||
                r['_deleted'] == 1 ||
                r['_deleted'] == 't',
            origin: r['_origin'] as String?,
            serverSeq: (r['server_seq'] as num?)?.toInt() ?? 0,
            txid: (r['txid'] as num?)?.toInt() ?? 0,
          ),
      ],
      safe: (map['safe'] as num?)?.toInt() ?? 0,
      // م65 — أفق الضغط: يحسبه الخادم كأدنى مؤشر مطبَّق بين أجهزة الحساب.
      // غيابه (خادم أقدم) يُبقيه null ⇒ يظل الضغط معطّلاً — فشل آمن مقصود.
      horizon: (map['horizon'] as num?)?.toInt(),
      seqHorizon: (map['seq_horizon'] as num?)?.toInt(),
      // م73 — أفق الأرشيف: أعلى txid حُذف بالأرشفة الباردة. غيابه (خادم
      // قبل المهاجرة 0022) يُبقيه null ⇒ لا كشف فجوة، والسلوك كما كان.
      archiveHorizon: (map['archive_horizon'] as num?)?.toInt(),
    );
  }

  /// م472/P0/P2 — جلبُ شهرٍ للجلب عند الطلب بعد إخلاءٍ محليّ.
  /// فارغةٌ عند نجاح الجلب بلا صفوف فقط. يلتقط المنادي أخطاء النقل كي لا
  /// يعتمد شهراً لم يكتمل جلبه، مع إبقاء مسارات الاسترجاع والتمهيد آمنة.
  @override
  Future<RevenuePage> revenuePage(String owner, Map<String,Object?>? after) async {
    final data = await _rpc('clinic_extra_revenues_v1',{'p_after':after});
    if (data is! Map || data['version'] != 1 || data['tenant'] != owner ||
        data['rows'] is! List || (data['rows'] as List).length>200) {
      throw const FormatException('Invalid revenue scope');
    }
    final raw = data['rows'] as List;
    final next = data['next'];
    if(raw.any((r)=>r is! Map || r['id'] is! String || r['txid'] is! int ||
      r['server_seq'] is! int || r['_deleted'] != false || r['payload'] is! Map) ||
      (next!=null && (next is! Map || raw.length!=200 || !next.containsKey('day') ||
       next['id'] != raw.last['id'] || next['day'] != raw.last['payload']['incomeDate']?.toString()))) {
      throw const FormatException('Invalid revenue cursor');
    }
    return (rows:_toPullRows(raw),next:next==null?null:Map<String,Object?>.from(next as Map));
  }

  @override
  Future<List<PullRow>> fetchEntityMonth(
    String entity,
    String month, {
    int limit = 5000,
  }) async {
    final data = await _rpc('fetch_entity_month', {
      'p_entity': entity,
      'p_month': month,
      'p_limit': limit,
    });
    return _toPullRows(data);
  }

  /// م474 — محلّلُ صفوفِ `SETOF sync_rows` المشترك (الذيلُ والقراءةُ
  /// الباردةُ والشهرُ — نفسُ الشكلِ سلكياً). مُستخرَجٌ من `fetchEntityMonth`
  /// حرفياً بلا تغييرِ سلوك: كلُّ التطبيعِ والقيمِ الافتراضيةِ كما كانت.
  static List<PullRow> _toPullRows(Object? data) {
    final found = (data as List? ?? const []).whereType<Map>();
    return [
      for (final r in found)
        PullRow(
          entity: '${r['entity']}',
          id: '${r['id']}',
          payload: r['payload'] is Map
              ? Map<String, Object?>.from(r['payload'] as Map)
              : const {},
          clinicId: r['clinic_id'],
          hlc: r['_hlc'] as String?,
          deleted:
              r['_deleted'] == true ||
              r['_deleted'] == 1 ||
              r['_deleted'] == 't',
          origin: r['_origin'] as String?,
          serverSeq: (r['server_seq'] as num?)?.toInt() ?? 0,
          txid: (r['txid'] as num?)?.toInt() ?? 0,
        ),
    ];
  }

  /// م474 — ذيلُ السحب (`pull_tail`): أحدثُ الصفوفِ حسب الإدخال. فارغٌ
  /// عند أيِّ فشل (خادمٌ أقدمُ بلا الدالّةِ أو أوفلاين) — لا استثناءَ يصعد.
  @override
  Future<List<PullRow>> pullTail({int count = 1500, String? knownLogoHlc}) async {
    try {
      final light = knownLogoHlc == null || knownLogoHlc.isEmpty
          ? null
          : await _optionalRpc('startup_tail_v11', {
              'p_count': count, 'p_logo_hlc': knownLogoHlc,
            });
      final data = light ?? await _rpc('pull_tail', {'p_count': count});
      return _toPullRows(data);
    } catch (_) {
      return const [];
    }
  }

  /// م475/ه-2 — بحثٌ خادميٌّ مقسَّمٌ بالاسم/الهاتف/رقم الملف (هجرة 0102).
  @override
  Future<List<PullRow>> searchPatientsPaged({
    required String kind,
    required String query,
    String? afterId,
    int limit = 25,
  }) async {
    try {
      final data = await _rpc('search_patients_paged', {
        'p_q': query,
        'p_kind': kind,
        'p_after_id': afterId,
        'p_limit': limit,
      });
      return _toPullRows(data);
    } catch (_) {
      return const [];
    }
  }

  /// البحث الموحّد — `search_patients_v2` (هجرة 0110).
  ///
  /// 🔴 **لا `catch` صامت هنا** (على عكس أخواتها الأقدم أعلاه): تعذُّرُ
  /// الشبكة أو الخادم يعود [PatientSearchResult.failed] فتقول الواجهةُ
  /// «تعذّر الاتصال بالخادم» لا «لا نتائج». والقائمةُ الفارغةُ تعني جواباً
  /// حقيقياً من الخادم: لا مطابق.
  @override
  Future<PatientSearchResult> searchPatientsV2({
    required String query,
    PatientSearchCursor? after,
    int limit = 21,
  }) => searchPatientsV2Cancellable(
    query: query,
    after: after,
    limit: limit,
    cancellation: PatientSearchCancellation(),
  );

  @override
  Future<PatientSearchResult> searchPatientsV2Cancellable({
    required String query, String? clinic, bool registeredOnly = false,
    PatientSearchCursor? after,
    int limit = 21,
    required PatientSearchCancellation cancellation,
  }) async {
    try {
      _checkSearchActive(cancellation);
      if (limit < 1 ||
          limit > 50 ||
          (after != null &&
              (after.bucket < 0 ||
                  after.bucket > 3 ||
                  after.id.trim().isEmpty))) {
        throw const FormatException('invalid patient search request');
      }
      final data = await _searchRpc({
        'p_q': query,
        'p_after_bucket': after?.bucket,
        'p_after_key': after?.sortKey,
        'p_after_id': after?.id,
        'p_limit': limit,
        if (registeredOnly) 'p_clinic': clinic,
      }, cancellation, clinic: clinic,
        endpoint: registeredOnly ? 'clinic_registry_search' : null);
      _checkSearchActive(cancellation);
      // Decode the entire raw page, including its lookahead row, atomically.
      // An invalid element must never shorten a page into false exhaustion.
      if (data is! List || data.length > limit) {
        throw const FormatException('invalid patient search page');
      }
      final rows = <PatientSearchRow>[];
      for (final value in data) {
        if (value is! Map) {
          throw const FormatException('invalid patient search row');
        }
        if (registeredOnly && value['registered'] != true) {
          throw const FormatException('Unexpected history result');
        }
        final id = value['id'];
        final bucket = value['bucket'];
        final key = value['sort_key'];
        if (id is! String ||
            id.trim().isEmpty ||
            bucket is! num ||
            bucket < 0 ||
            bucket > 3 ||
            bucket != bucket.toInt() ||
            key is! String) {
          throw const FormatException('invalid patient search identity/cursor');
        }
        String display(String field) {
          final text = value[field];
          if (text == null) return '';
          if (text is! String) {
            throw const FormatException('invalid patient search display field');
          }
          return text;
        }

        rows.add(
          PatientSearchRow(
            id: id,
            registered: (value['registered'] ?? true) as bool,
            lastActivity: display('last_activity'),
            name: display('name'),
            fileCode: display('file_code'),
            clinicId: display('clinic_id'),
            bucket: bucket.toInt(),
            // Opaque server key: empty and colon-bearing keys are both valid.
            sortKey: key,
          ),
        );
      }
      return PatientSearchResult.ok(rows);
    } on TransportException catch (e) {
      return PatientSearchResult.failed(
        PatientSearchFailure.unreachable,
        detail: 'http ${e.statusCode}: ${e.message}',
      );
    } on http.RequestAbortedException {
      return const PatientSearchResult.failed(
        PatientSearchFailure.unreachable,
        detail: 'patient search cancelled',
      );
    } on FormatException {
      return const PatientSearchResult.failed(
        PatientSearchFailure.unreachable,
        detail: 'invalid patient search response or request',
      );
    } catch (e) {
      // Do not put a patient payload or credentials in diagnostic details.
      return PatientSearchResult.failed(
        PatientSearchFailure.unreachable,
        detail: 'patient search failed: ${e.runtimeType}',
      );
    }
  }

  static void _checkSearchActive(PatientSearchCancellation cancellation) {
    if (cancellation.isCancelled) throw http.RequestAbortedException();
  }

  // Race only this operation's continuation; never cancel a shared token/refresh
  // Future. The source Future remains observed even if cancellation wins.
  static Future<T> _awaitSearch<T>(
    Future<T> work,
    PatientSearchCancellation cancellation,
  ) => Future.any<T>([
    work,
    cancellation.whenCancelled.then<T>(
      (_) => throw http.RequestAbortedException(),
    ),
  ]);

  /// Read-only profile reads share the request abort machinery with search.
  /// Each response belongs to one actor, tenant, clinic and registered patient.
  /// A partial or cross-scope response must never enter the local merge path.
  Future<ProfileSlice> profilePage({
    required String id,
    required String clinic,
    required String actor,
    required String owner,
    required String section,
    required PatientSearchCancellation cancel,
    Map<String, dynamic>? after,
  }) => _retryPatientRead(cancel, () async {
    const groups = {
      'visits': {'records', 'prosthetics'},
      'debts': {'debts'},
      'appts': {'appointments', 'queue_patients'},
      'xrays': {'xrays'},
      'print': {'records', 'prosthetics', 'debts'},
    };
    final allowed = groups[section];
    if (allowed == null ||
        id.isEmpty ||
        clinic.isEmpty ||
        actor.isEmpty ||
        owner.isEmpty) {
      throw const FormatException('Invalid profile scope');
    }
    final value = await _searchRpc(
      {
        'p_patient_id': id,
        'p_clinic_id': clinic,
        'p_section': section,
        'p_after': after,
      },
      cancel,
      endpoint: 'clinic_profile_page_v1',
    );
    bool same(Map v) =>
        v['patient'] == id && v['clinic'] == clinic && v['section'] == section;
    if (value is! Map ||
        value['version'] != 1 ||
        value['actor'] != actor ||
        value['tenant'] != owner ||
        !same(value) ||
        value['rows'] is! List) {
      throw const FormatException('Profile scope changed');
    }
    final raw = value['rows'] as List;
    final limit = section == 'print' ? 200 : 20;
    final count = value['count'];
    final next = value['next'];
    final seen = <(String, String)>{};
    if (raw.length > limit ||
        (after == null &&
            (count is! int ||
                count < raw.length ||
                (count > raw.length) != (next != null))) ||
        (next != null &&
            (next is! Map<String, dynamic> ||
                !same(next) ||
                raw.length != limit ||
                next['date'] is! String ||
                next['activity'] is! num ||
                next['entity'] != raw.last['entity'] ||
                next['id'] != raw.last['id'] ||
                (after != null &&
                    next['entity'] == after['entity'] &&
                    next['id'] == after['id'])))) {
      throw const FormatException('Invalid profile cursor');
    }
    for (final r in raw) {
      if (r is! Map ||
          !allowed.contains(r['entity']) ||
          r['user_id'] != owner ||
          r['clinic_id'] != clinic ||
          r['id'] is! String ||
          (r['id'] as String).isEmpty ||
          r['_deleted'] is! bool ||
          (section != 'print' && r['_deleted'] == true) ||
          r['server_seq'] is! int ||
          r['server_seq'] <= 0 ||
          r['payload'] is! Map ||
          r['payload']['patient_id']?.toString().trim() != id ||
          (r['payload']['id'] != null && r['payload']['id'] != r['id']) ||
          (r['payload']['clinic'] != null &&
              r['payload']['clinic'] != clinic) ||
          !seen.add((r['entity'] as String, r['id'] as String))) {
        throw const FormatException('Invalid patient page row');
      }
    }
    return ProfileSlice(
      _toPullRows(raw),
      next as Map<String, dynamic>?,
      count as int?,
    );
  });

  Future<Map<String,dynamic>> patientView({
    required String id, required String clinic, required PatientSearchCancellation cancel,
    String? section, int? txid, String? afterId,
  }) async {
    return _retryPatientRead(cancel, () async {
      final value = await _searchRpc({
        'p_patient_id': id,
        'p_clinic_id': clinic,
        if(section != null) ...{
          'p_entity': section,'p_limit':20,'p_after_txid':txid,'p_after_id':afterId,
        },
      },cancel, endpoint: section == null ? 'fetch_patient_exact_view_summary' : 'fetch_patient_section_page');
      if(value is! Map<String,dynamic> || value['identity_scope']!='exact_registry_id'){
        throw const FormatException('Unverified profile');
      }
      return value;
    });
  }

  Future<T> _retryPatientRead<T>(
    PatientSearchCancellation cancel,
    Future<T> Function() read,
  ) async {
    for (var attempt = 0; ; attempt++) {
      _checkSearchActive(cancel);
      try {
        return await read();
      } catch (e) {
        final temporary = e is TimeoutException ||
            e is http.ClientException ||
            (e is TransportException &&
                const {408, 429, 500, 502, 503, 504}.contains(e.statusCode));
        if (cancel.isCancelled || !temporary || attempt >= 2) rethrow;
        await _awaitSearch(
          Future<void>.delayed(Duration(milliseconds: 200 << attempt)),
          cancel,
        );
      }
    }
  }

  @override
  Future<List<PullRow>> registryMatch(String name, {
    String? id,
    required PatientSearchCancellation cancellation,
  }) async {
    final raw = await _searchRpc({
      'p_name': name.trim(), 'p_id': id,
    }, cancellation, endpoint: 'clinic_registry_match');
    if (raw is! List || raw.length > (id == null ? 50 : 1)) {
      throw const FormatException('Ambiguous registry result');
    }
    final rows = _toPullRows(raw);
    if (rows.length != raw.length || rows.any((r) =>
        r.entity != 'patients' || r.deleted || r.id.trim().isEmpty ||
        r.payload['name'] is! String || (id != null && r.id != id))) {
      throw const FormatException('Invalid registry result');
    }
    return rows;
  }

  /// Request-scoped abort. Other RPCs retain their established
  /// behavior. HTTP abort is best effort on supporting clients, not SQL cancel.
  /// The clinic directory is a read model. It never merges patient rows into
  /// SQLite. The pair (last_activity DESC, patient_key ASC) is the cursor.
  Future<List<PatientSearchRow>> clinicDirectoryPage(
    String clinic,
    PatientSearchRow? after,
    PatientSearchCancellation cancel,
  ) => _retryPatientRead(cancel, () async {
    if (clinic.trim().isEmpty || (after != null && after.clinicId != clinic)) {
      throw ArgumentError('Invalid directory scope');
    }
    final raw = await _searchRpc({
      'p_clinic': clinic,
      'p_after_activity': after?.lastActivity,
      'p_after_key': after?.id,
      'p_limit': 20,
    }, cancel, endpoint: 'list_patients_page');
    if (raw is! List || raw.length > 20) {
      throw const FormatException('Invalid directory response');
    }
    final keys = <String>{};
    final result = <PatientSearchRow>[];
    for (final row in raw) {
      if (row is! Map || row['patient_key'] is! String ||
          (row['patient_key'] as String).trim().isEmpty ||
          !keys.add(row['patient_key'] as String) ||
          row['name'] is! String || (row['name'] as String).trim().isEmpty ||
          row['registered'] is! bool || row['last_activity'] is! String ||
          row['clinic_ids'] is! List || !(row['clinic_ids'] as List).contains(clinic)) {
        throw const FormatException('Invalid clinic directory row');
      }
      result.add(PatientSearchRow(
        id: row['patient_key'] as String, name: row['name'] as String,
        clinicId: clinic, fileCode: (row['file_code'] as String?) ?? '',
        registered: row['registered'] as bool, lastActivity: row['last_activity'] as String,
        bucket: 0, sortKey: '',
      ));
    }
    return result;
  });

  Future<List<Map>> historyPage(String id, String clinic, Map? cursor,
      PatientSearchCancellation token, {bool activity = false, bool allClinics = false}) async {
    if (allClinics && !activity) throw ArgumentError('Activity endpoint required');
    return _retryPatientRead(token, () async {
      final page = await _searchRpc({
        'p_patient_id': id,
        'p_clinic_id': allClinics ? null : clinic,
        'p_after_txid': cursor?['change_id'],
        'p_after_id': cursor?['item_key'],
      }, token, endpoint: activity ? 'clinic_activity_page' : 'clinic_history_page');
      if (page is! List || page.length > 21) {
        throw const FormatException('Invalid history page');
      }
      final keys = <String>{};
      Map? previous = cursor;
      for (final row in page) {
        if (row is! Map || row['item_key'] is! String ||
            (row['item_key'] as String).isEmpty || row['change_id'] is! int ||
            !keys.add(row['item_key']) ||
            (activity && !allClinics && row['source_clinic'] != clinic) ||
            (previous != null &&
                ((row['change_id'] as int) > (previous['change_id'] as int) ||
                (row['change_id'] == previous['change_id'] &&
                 (row['item_key'] as String).compareTo(previous['item_key'] as String) >= 0)))) {
          throw const FormatException('Invalid history cursor');
        }
        previous = row;
      }
      return page.cast<Map>();
    });
  }

  Future<Object?> _searchRpc(
    Map<String, Object?> params,
    PatientSearchCancellation cancellation, {String? endpoint, String? clinic}
  ) async {
    const directory = 'clinic_directory_search';
    const ranked = 'search_patients_ranked_v4';
    var rpc = endpoint ?? (rankedSearch && !_missingFns.contains(directory) ? directory : rankedSearch && !_missingFns.contains(ranked)
        ? ranked : 'search_patients_v2');
    Future<http.Response> call(String? token) async {
      _checkSearchActive(cancellation);
      final timedOut = Completer<void>();
      final request =
          http.AbortableRequest(
              'POST',
              Uri.parse('$baseUrl/rest/v1/rpc/$rpc'),
              abortTrigger: Future.any<void>([
                cancellation.whenCancelled,
                timedOut.future,
              ]),
            )
            ..headers.addAll({
              'apikey': anonKey,
              'Content-Type': 'application/json; charset=utf-8',
              if (token != null && token.isNotEmpty)
                'Authorization': 'Bearer $token',
            })
            ..body = jsonEncode(rpc==directory && clinic!=null
              ? {...params,'p_clinic':clinic} : params);
      final response = () async {
        final stream = await _http.send(request);
        // Keep consuming the stream so timeout covers both headers and body.
        final result = await http.Response.fromStream(stream);
        _checkSearchActive(cancellation);
        return result;
      }();
      final result = await _awaitSearch(response, cancellation).timeout(
        timeout,
        onTimeout: () {
          timedOut.complete();
          throw TimeoutException('patient search request timed out', timeout);
        },
      );
      _checkSearchActive(cancellation);
      return result;
    }

    _checkSearchActive(cancellation);
    var token = await _awaitSearch(accessToken(), cancellation).timeout(timeout);
    _checkSearchActive(cancellation);
    var res = await call(token);
    _checkSearchActive(cancellation);
    if (res.statusCode == 401 && onUnauthorized != null) {
      _checkSearchActive(cancellation);
      final fresh = await _awaitSearch(onUnauthorized!(), cancellation).timeout(timeout);
      _checkSearchActive(cancellation);
      if (fresh != null && fresh.isNotEmpty) {
        _checkSearchActive(cancellation);
        token = fresh;
        res = await call(token);
      }
    }
    _checkSearchActive(cancellation);
    if (rpc == directory && res.statusCode == 404 &&
        res.body.contains('PGRST202') && params['p_after_id'] == null) {
      _missingFns.add(directory);
      rpc = ranked;
      res = await call(token);
    }
    if (rpc == ranked && res.statusCode == 404 &&
        res.body.contains('PGRST202') && params['p_after_id'] == null) {
      _missingFns.add(ranked);
      rpc = 'search_patients_v2';
      res = await call(token);
    }
    if (res.statusCode >= 400) {
      throw TransportException(
        'patient search request failed',
        statusCode: res.statusCode,
      );
    }
    return jsonDecode(utf8.decode(res.bodyBytes));
  }

  /// م475 — المرضى النشطون بصفحة (`list_active_patients`). فارغةٌ عند أيِّ فشل.
  @override
  Future<List<PullRow>> listActivePatients({
    int months = 6,
    String? afterId,
    int limit = 200,
  }) async {
    try {
      final data = await _rpc('list_active_patients', {
        'p_months': months,
        'p_after_id': afterId,
        'p_limit': limit,
      });
      return _toPullRows(data);
    } catch (_) {
      return const [];
    }
  }

  /// م474 — بحثٌ اسميٌّ بارد (`search_patients_by_name`). فارغٌ عند
  /// الغيابِ أو التعذُّر — لا استثناءَ يصعد.
  @override
  Future<List<PullRow>> searchPatientsByName(String query) async {
    try {
      final data = await _rpc('search_patients_by_name', {'p_q': query});
      return _toPullRows(data);
    } catch (_) {
      return const [];
    }
  }

  /// ملفُّ مريضٍ كاملٌ. الفراغُ يعني نجاحاً بلا صفوف فقط؛ أخطاءُ النقل
  /// والترقيم تصعد حتى لا يُعلّم المحرّك ملفاً ناقصاً بأنه مكتمل.
  @override
  Future<List<PullRow>> fetchPatientHistory({String? key, String? name}) async {
    final out = <PullRow>[];
    await readHistoryBatches(
      key: key,
      name: name,
      accept: (rows) async => out.addAll(rows),
      current: () => true,
    );
    return out;
  }

  @override
  Future<bool> readHistoryBatches({
    String? key,
    String? name,
    required Future<void> Function(List<PullRow>) accept,
    required bool Function() current,
  }) async {
    if (useV2 && !_missingFns.contains('fetch_patient_history_v2')) {
      var started = false;
      try {
        await _patientHistoryV2(key ?? '', name ?? '', (rows) async {
          started = true;
          await accept(rows);
        }, current);
        return true;
      } on TransportException catch (e) {
        if (started || !isMissingRpcFunction(e)) rethrow;
        _missingFns.add('fetch_patient_history_v2');
      }
    }
    if (!current()) throw StateError('Expired history read');
    final data = await _rpc('fetch_patient_history', {
      'p_key': key ?? '',
      'p_name': name ?? '',
    });
    if (isMembershipRevokedPayload(data)) {
      throw const MembershipRevokedException();
    }
    if (data is! List || data.any((row) => row is! Map)) {
      throw TransportException('history: malformed rows');
    }
    if (!current()) throw StateError('Expired history read');
    await accept(_toPullRows(data));
    return data.length < 2000;
  }

  /// أقصى صفحاتٍ لملفّ مريضٍ واحد (200 × 1000). تجاوزُه ⇒ فشلٌ (لا اقتطاعٌ صامت).
  static const int _historyMaxPages = 200;

  // Retry just the failed page, never replay earlier history pages.
  Future<Object?> _historyPage(
    Map<String, Object?> params,
    bool Function() current,
  ) async {
    for (var attempt = 0; ; attempt++) {
      if (!current()) throw StateError('Expired history read');
      try {
        return await _rpc('fetch_patient_history_v2', params);
      } catch (error) {
        // PostgreSQL cancels a timed out statement with 57014. Retry it
        // once, without restarting the history or retrying expired reads.
        final cancelled = error is TransportException && error.code == '57014';
        final retry = cancelled ||
            error is TimeoutException ||
            error is http.ClientException ||
            (error is TransportException &&
                const {408, 429, 502, 503, 504}.contains(error.statusCode));
        if (!retry || attempt >= (cancelled ? 1 : 2) || !current()) rethrow;
        await Future<void>.delayed(Duration(milliseconds: 250 << attempt));
      }
    }
  }

  Future<void> _patientHistoryV2(
    String key, String name,
    Future<void> Function(List<PullRow>) accept,
    bool Function() current,
  ) async {
    // Keep one page pending until the next response validates. A bad second
    // page cannot commit the first; longer failures never set freshness.
    List<PullRow>? pending;
    final seenCursors = <String>{};
    Map? cursor;
    for (var i = 0; i < _historyMaxPages; i++) {
      if (!current()) throw StateError('Expired history read');
      final data = await _historyPage({
        'p_key': key,
        'p_name': name,
        'p_after_txid': cursor?['txid'],
        'p_after_entity': cursor?['entity'],
        'p_after_id': cursor?['id'],
        'p_limit': 1000,
      }, current);
      if (isMembershipRevokedPayload(data)) {
        throw const MembershipRevokedException();
      }
      if (data is! Map || data['has_more'] is! bool || data['rows'] is! List) {
        throw TransportException('history v2: malformed page');
      }
      final rows = data['rows'] as List;
      if (rows.length > 1000 || rows.any((row) => row is! Map)) {
        throw TransportException('history v2: malformed rows');
      }
      if (!current()) throw StateError('Expired history read');
      final page = _toPullRows(rows);
      if (data['has_more'] == false) {
        if (pending != null) await accept(pending);
        if (!current()) throw StateError('Expired history read');
        await accept(page);
        return;
      }
      final next = data['next'];
      if (next is! Map ||
          next['txid'] is! int ||
          next['entity'] is! String ||
          (next['entity'] as String).isEmpty ||
          next['id'] is! String ||
          (next['id'] as String).isEmpty) {
        throw TransportException('history v2: malformed next cursor');
      }
      // String ordering belongs to PostgreSQL's collation. Detect repeated
      // cursors without assuming that Dart compares arbitrary IDs identically.
      final cursorKey = jsonEncode([next['txid'], next['entity'], next['id']]);
      if (!seenCursors.add(cursorKey) ||
          (cursor != null && (next['txid'] as int) < (cursor['txid'] as int))) {
        throw TransportException('history v2: cursor did not advance');
      }
      if (pending != null) await accept(pending);
      pending = page;
      cursor = next;
    }
    throw TransportException('history v2: page cap exceeded');
  }

  /// S6 — `bootstrap_window` (هجرة 0127). **يرمي**: [BootstrapWindowUnavailable]
  /// عند غياب الدالة (تُحفظ للجلسة)، وغيرُه عند أيّ تعذّر آخر.
  @override
  Future<BootstrapWindowPage> bootstrapWindow({
    required String since,
    BootstrapCursor? after,
    int? highWater,
    int limit = 1000,
    String? apptSince,
    bool deferLogo = false,
    bool logoOnly = false,
  }) async {
    if (_missingFns.contains('bootstrap_window')) {
      throw const BootstrapWindowUnavailable('cached: function missing');
    }
    final Object? data;
    try {
      final split = (deferLogo || logoOnly) && after?.phase == 1 &&
          after?.a == null && after?.b == null;
      final light = split ? await _optionalRpc('startup_settings_v11', {
        'p_since': since, 'p_hw': highWater, 'p_limit': limit, 'p_logo_only': logoOnly,
      }) : null;
      if (light is Map && light['error'] == null && light['deferred_logo'] is! bool) {
        throw const FormatException('Missing startup image flag');
      }
      data = light ?? await _rpc('bootstrap_window', {
        'p_since': since,
        'p_phase': after?.phase ?? 0,
        'p_after_a': after?.a,
        'p_after_b': after?.b,
        'p_hw': highWater,
        'p_limit': limit,
        'p_appt_since': apptSince,
      });
    } on TransportException catch (e) {
      if (isMissingRpcFunction(e)) {
        _missingFns.add('bootstrap_window');
        throw BootstrapWindowUnavailable(e.message);
      }
      rethrow;
    }
    if (isMembershipRevokedPayload(data)) {
      throw const MembershipRevokedException();
    }
    if (data is! Map || data['rows'] is! List ||
        data['high_water'] is! int || (data['high_water'] as int) <= 0 ||
        (highWater != null && data['high_water'] != highWater) ||
        data['error'] != null) {
      throw const FormatException('Incomplete startup response');
    }
    final map = data;
    for (final row in map['rows'] as List) {
      if (row is! Map || row['id'] is! String || row['entity'] is! String ||
          row['payload'] is! Map || row['server_seq'] is! int ||
          row['txid'] is! int) {
        throw const FormatException('Invalid startup row');
      }
    }
    final n = map['next'];
    final phase = after?.phase ?? 0;
    if ((map['has_more'] == true && n == null) ||
        (n != null && (n is! Map || n['phase'] is! int ||
            (n['phase'] != phase && n['phase'] != phase + 1) ||
            (n['phase'] == phase && n['a'] == after?.a && n['b'] == after?.b)))) {
      throw const FormatException('Invalid startup cursor');
    }
    return BootstrapWindowPage(
      deferredLogo: deferLogo && map['deferred_logo'] == true,
      rows: _toPullRows(map['rows']),
      next: n is Map
          ? BootstrapCursor(
              phase: (n['phase'] as num?)?.toInt() ?? 0,
              a: n['a'] as String?,
              b: n['b'] as String?,
            )
          : null,
      highWater: (map['high_water'] as num?)?.toInt() ?? 0,
      maxTxid: (map['max_txid'] as num?)?.toInt(),
      maxServerSeq: (map['max_server_seq'] as num?)?.toInt(),
      maxFileSeq: (map['max_file_seq'] as num?)?.toInt(),
    );
  }

  // ── R2 — لقطاتُ المال: الدالةُ الغائبةُ ⇒ null للجلسة ──────────────────

  Future<Object?> _optionalRpc(String fn, Map<String, Object?> params) async {
    if (_missingFns.contains(fn)) return null;
    try {
      return await _rpc(fn, params);
    } on TransportException catch (e) {
      if (isMissingRpcFunction(e)) {
        _missingFns.add(fn);
        return null;
      }
      rethrow;
    }
  }

  @override
  Future<List<ServerMonthFp>?> moneyMonthFingerprints(
    List<String> months,
  ) async {
    if (_missingFns.contains('money_month_fingerprints')) return null;
    final d = await _optionalRpc('money_month_fingerprints', {
      'p_months': months,
    });
    if (d == null && _missingFns.contains('money_month_fingerprints')) {
      return null;
    }
    return [
      for (final r in (d is List ? d : const []))
        if (r is Map)
          ServerMonthFp(
            month: '${r['month']}',
            fp: '${r['fp']}',
            liveCount: (r['live_count'] as num?)?.toInt() ?? 0,
            maxTxid: (r['max_txid'] as num?)?.toInt() ?? 0,
          ),
    ];
  }

  @override
  Future<List<ServerSnapshotRow>?> getMoneySnapshots(
    List<String> months,
  ) async {
    if (_missingFns.contains('get_money_snapshots')) return null;
    final d = await _optionalRpc('get_money_snapshots', {'p_months': months});
    if (d == null && _missingFns.contains('get_money_snapshots')) return null;
    final out = <ServerSnapshotRow>[];
    for (final r in (d is List ? d : const [])) {
      if (r is! Map) continue;
      final f = r['fields'];
      final fm = f is String ? jsonDecode(f) : f;
      if (fm is! Map) continue;
      out.add(
        ServerSnapshotRow(
          clinicKey: '${r['clinic_key']}',
          month: '${r['month']}',
          calcVersion: (r['calc_version'] as num?)?.toInt() ?? -1,
          fields: fm.cast<String, Object?>(),
          usesFallback: r['uses_fallback'] == true,
          doctorPct: r['doctor_pct'] is num
              ? r['doctor_pct'] as num
              : num.tryParse('${r['doctor_pct'] ?? ''}'),
        ),
      );
    }
    return out;
  }

  /// T4 — `compute_money_month`: الغائبةُ ⇒ null للجلسة.
  @override
  Future<List<ServerSnapshotRow>?> computeMoneyMonth(
    String month,
    num doctorPct,
  ) async {
    if (_missingFns.contains('compute_money_month')) return null;
    final d = await _optionalRpc('compute_money_month', {
      'p_month': month,
      'p_doctor_pct': doctorPct,
    });
    if (d == null && _missingFns.contains('compute_money_month')) return null;
    final out = <ServerSnapshotRow>[];
    for (final r in (d is List ? d : const [])) {
      if (r is! Map) continue;
      final f = r['fields'];
      final fm = f is String ? jsonDecode(f) : f;
      if (fm is! Map) continue;
      out.add(
        ServerSnapshotRow(
          clinicKey: '${r['clinic_key']}',
          month: '${r['month']}',
          calcVersion: (r['calc_version'] as num?)?.toInt() ?? -1,
          fields: fm.cast<String, Object?>(),
          usesFallback: r['uses_fallback'] == true,
          doctorPct: r['doctor_pct'] is num
              ? r['doctor_pct'] as num
              : num.tryParse('${r['doctor_pct'] ?? ''}'),
        ),
      );
    }
    return out;
  }

  @override
  Future<bool?> upsertMoneySnapshots({
    required String expectedFp,
    required String month,
    required List<ServerSnapshotRow> rows,
  }) async {
    if (_missingFns.contains('upsert_money_snapshots')) return null;
    final d = await _optionalRpc('upsert_money_snapshots', {
      'p_expected_fp': expectedFp,
      'p_month': month,
      'p_rows': [for (final r in rows) r.toJson()],
    });
    if (d == null && _missingFns.contains('upsert_money_snapshots')) {
      return null;
    }
    return d == true;
  }

  /// م73 — تبليغ حالة الجهاز (مرة يومياً): يخبر الخادم بمؤشر هذا الجهاز
  /// كي لا تحذف الأرشفة صفوفاً لم تصله بعد. أفضل جهد — فشله لا يعطّل شيئاً
  /// (الخادم عندئذٍ يرى الجهاز «قديم المؤشر» فيصبح أكثر تحفظاً لا أقل).
  @override
  Future<void> reportSyncState(String deviceId, int cursorTxid) async {
    await _rpc('report_sync_state', {
      'p_device_id': deviceId,
      'p_cursor_txid': cursorTxid,
    });
  }

  /// م79 — دفع قيود سجلّ التدقيق. أفضل جهد: فشله لا يعطّل مزامنة، والقيود
  /// تبقى محلياً بعلامة `pushed = 0` وتُعاد في الدورة التالية.
  @override
  Future<int> pushAudit(List<Map<String, Object?>> events) async {
    final data = await _rpc('push_audit', {'p_events': events});
    return (data is num) ? data.toInt() : 0;
  }

  /// م331 — دفعُ أخطاء العميل. أفضلُ جهدٍ كنظيره: فشلُه لا يعطّل مزامنةً،
  /// والعلامةُ لا تتقدّم إلا بعد النجاح فتُعاد المحاولةُ في الدورة التالية.
  @override
  Future<int> pushClientErrors(List<Map<String, Object?>> rows) async {
    final data = await _rpc('push_client_errors', {'p_rows': rows});
    return (data is num) ? data.toInt() : 0;
  }

  // ── م134 — حصة التخزين (المرحلة ٣) ────────────────────────────────────────
  //  قناتان مع النظام المعتمد على الخادم: قراءة الحصة، وتبليغ القياس. كلاهما
  //  محصورٌ بـauth.uid() داخل الدالة، فلا يقرأ جهازٌ حصة غيره ولا يبلّغ عنه.

  /// م199 — سؤالُ الخادم: هل هذا الحساب مهيَّأ؟ (قبل إظهار معالج الإعداد.)
  /// قراءةٌ واحدة رخيصة — لا تنتظر سحباً كاملاً كي تحكم.
  @override
  Future<Map<String, Object?>> accountConfigProbe() async {
    final data = await _rpc('account_config_probe', const {});
    return data is Map ? data.cast<String, Object?>() : const {};
  }

  /// حصة المستخدم واستهلاكه المبلَّغ: {used_bytes, file_count, quota_bytes}.
  @override
  Future<Map<String, Object?>> getMyStorage({String? deviceId}) async {
    // م198 — نمرّر معرّف الجهاز فيعيد الخادم مساهمتَنا مفصولةً عن المجموع.
    final data = await _rpc('get_my_storage', {'p_device_id': deviceId});
    return data is Map ? data.cast<String, Object?>() : const {};
  }

  // ── م135 — الترخيص (المرحلة ٥) ────────────────────────────────────────────

  @override
  Future<Map<String, Object?>> verifyLicense(
    Map<String, Object?> device,
  ) async {
    final data = await _rpc('verify_license', {'p_device': device});
    return data is Map ? data.cast<String, Object?>() : const {};
  }

  @override
  Future<Map<String, Object?>> activateCode(
    String code,
    Map<String, Object?> device,
  ) async {
    final data = await _rpc('activate_code', {
      'p_code': code,
      'p_device': device,
    });
    return data is Map ? data.cast<String, Object?>() : const {};
  }

  @override
  Future<Map<String, Object?>> setActiveClinics(List<String> clinics) async {
    // م192/ب — اختيار العيادات النشطة (الخادم يتحقق من الحد ويدقّق).
    final data = await _rpc('set_active_clinics', {'p_clinics': clinics});
    return data is Map ? data.cast<String, Object?>() : const {};
  }

  @override
  Future<bool> releaseDevice(String deviceId) async {
    // م192/أ — تحرير مقعد الجهاز عند الخروج. أفضل جهد عند المنادي.
    final data = await _rpc('release_my_device', {'p_device_id': deviceId});
    return data == true;
  }

  @override
  Future<Map<String, Object?>> getMySubscription() async {
    final data = await _rpc('get_my_subscription', const {});
    return data is Map ? data.cast<String, Object?>() : const {};
  }

  @override
  Future<List<Map<String, Object?>>> listPublicPlans() async {
    final data = await _rpc('list_public_plans', const {});
    if (data is List) {
      return [
        for (final e in data)
          if (e is Map) e.cast<String, Object?>(),
      ];
    }
    return const [];
  }

  /// تبليغ قياس الجهاز (self). يعيد الحالة المحدَّثة نفسها.
  @override
  Future<Map<String, Object?>> reportMyStorage(
    int usedBytes,
    int fileCount, {
    String? deviceId,
  }) async {
    final data = await _rpc('report_my_storage', {
      'p_used_bytes': usedBytes,
      'p_file_count': fileCount,
      // م198 — بلا هذا كانت كل الأجهزة تتقاسم صفَّ `legacy` الواحد.
      'p_device_id': deviceId,
    });
    return data is Map ? data.cast<String, Object?>() : const {};
  }

  // ── المرحلة هـ — الإشعارات داخل التطبيق ───────────────────────────────────

  /// إشعارات المستخدم غير المقروءة (الأقدم أولاً). تفكيكٌ دفاعيّ: كلّ عنصرٍ
  /// خريطةٌ أو يُتخطّى.
  @override
  Future<List<Map<String, Object?>>> getMyNotifications() async {
    final data = await _rpc('get_my_notifications', const {});
    if (data is List) {
      return [
        for (final e in data)
          if (e is Map) e.cast<String, Object?>(),
      ];
    }
    return const [];
  }

  @override
  Future<void> markNotificationRead(String id) async {
    await _rpc('mark_notification_read', {'p_id': id});
  }

  @override
  Future<Map<String, Object?>> getAppUpdate() async {
    final data = await _rpc('get_app_update', const {});
    return data is Map ? data.cast<String, Object?>() : const {};
  }

  /// م384 — `search_patients_by_file_code(p_code)` (هجرة 0097).
  ///
  /// 🔴 **لا تلتقط الاستثناءَ هنا**: تعذُّرُ الشبكة يجب أن يصل المستدعيَ كي
  /// يقول للمستخدم «لم أستطع السؤال» بدل «لا يوجد». والقاعدةُ المقيسةُ في
  /// هذا المشروع أنّ `catch` صامتاً في طبقة النقل يُحوّل الفشلَ إلى نتيجةٍ
  /// فارغةٍ تبدو جواباً — وهو بعينه ما نبّه إليه المالك.
  ///
  /// وتعيد `SETOF sync_rows` ⇒ لكلِّ عنصرٍ `payload` هي حمولةُ صفِّ المريض،
  /// وهي ما يعنينا (`name` و`file_code`). ويُترك التسويةُ إلى الطبقة الأعلى.
  @override
  Future<List<Map<String, Object?>>> searchPatientsByFileCode(
    String code,
  ) async {
    final data = await _rpc('search_patients_by_file_code', {'p_code': code});
    if (data is List) {
      return [
        for (final e in data)
          if (e is Map) e.cast<String, Object?>(),
      ];
    }
    return const [];
  }
}
