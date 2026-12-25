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

import '../sync/archive/cold_archive.dart' show ArchiveTransport;
import '../sync/audit_push.dart' show AuditTransport;
import '../sync/error_push.dart' show ErrorTransport;
import '../sync/retention.dart' show TombstonePurge;
import '../sync/selective_cache_policy.dart' show CacheRowRevision;
import '../sync/selective_cache_proof.dart' show requestSelectiveCacheProof;
import '../sync/transport.dart';
import '../sync/appointment_note_cas_queue.dart';
import 'patient_visit_view.dart';
import 'patient_appointment_preflight.dart';
import 'exact_clinical_notes.dart';
import 'exact_review_note.dart';
import 'patient_appointment_edit_preflight.dart';
import '../sync/sparse_sync.dart' show SparseSyncTransport, SparseControlUnsupportedException;
import '../sync/selective_sync_admission.dart';
import 'membership_transport.dart'
    show MembershipRevokedException, isMembershipRevokedPayload;

class TransportException implements Exception {
  TransportException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => 'TransportException($statusCode): $message';
}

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
        SparseSyncTransport,
        SelectiveSyncCapabilityTransport,
        BootstrapWindowTransport,
        AnalysisIncomeFetchTransport,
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
        MonthFetchTransport,
        TailFetchTransport,
        ColdPatientReadTransport,
        ActivePatientsTransport,
        PagedPatientSearchTransport,
        UnifiedPatientSearchTransport,
        CancellablePatientSearchTransport,
        PatientVisitViewTransport,
        PatientExactSummaryTransport,
        PatientAppointmentPreflightTransport,
        PatientAppointmentEditTransport,
        AppointmentNoteCasTransport,
        ExactClinicalNoteTransport,
        ExactReviewNoteTransport,
        PatientSectionViewTransport,
        ScopedPatientSearchTransport,
        ExactDebtPatientDirectoryTransport,
        OwnerClinicPatientDirectoryTransport,
        ThinPatientDirectoryTransport {
  SupabaseTransport({
    required this.baseUrl,
    required this.anonKey,
    required this.accessToken,
    this.onUnauthorized,
    http.Client? httpClient,
    this.timeout = const Duration(seconds: 30),
    this.useV2 = true,
  }) : _http = httpClient ?? http.Client();

  /// S1 — جرّب دوال v2 (`pull_changes_v2`, `fetch_patient_history_v2`) أولاً.
  /// false = القديمة فقط (مفتاحُ طوارئ).
  final bool useV2;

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
      try {
        final b = jsonDecode(body);
        // م-عزل — خطأٌ خادميٌّ يحمل رمز «العضوية موقوفة» (استثناءُ
        // apply_changes مثلاً) يُرمى استثناءً مطبوعاً لا «فشل شبكة» عامّاً.
        if (isMembershipRevokedPayload(b)) {
          throw const MembershipRevokedException();
        }
        if (b is Map) msg = '${b['message'] ?? b['error'] ?? body}';
      } on MembershipRevokedException {
        rethrow;
      } catch (_) {}
      throw TransportException(msg, statusCode: res.statusCode);
    }
    return body.isEmpty ? null : jsonDecode(body);
  }

  /// Read-only proof of exact materialized row revisions. No cache eviction
  /// caller is wired until complete local inventory/restoration is proven.
  Future<List<CacheRowRevision>?> fetchSelectiveCacheRevisionProof({
    required String owner,
    required String clinic,
    required List<CacheRowRevision> rows,
  }) =>
      requestSelectiveCacheProof(
        owner: owner,
        clinic: clinic,
        rows: rows,
        rpc: _rpc,
      );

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
    final results = data is Map
        ? (data['results'] as List? ?? const [])
        : const [];
    return [
      for (final r in results.whereType<Map>())
        ApplyAck(
          opId: '${r['op_id']}',
          id: '${r['id']}',
          serverSeq: (r['server_seq'] as num?)?.toInt(),
          rejected: r['rejected'] == null ? null : '${r['rejected']}',
          // م215 — العلمان كانا يُرسَلان من `apply_changes` ويُطرحان هنا
          // طرحاً كاملاً: `applied` (أطُبّقت كتابتُنا أم غلبَتها ساعةُ
          // الخادم) و`skipped` (عمليةٌ رُئيت سابقاً في `applied_ops`).
          // كلاهما يعني «لم نكتب الآن»، فيُجمعان في علمٍ واحد يقرؤه الدفع.
          applied: r['applied'] == null && r['skipped'] == null
              ? null // خادمٌ أقدم لا يُرسل شيئاً ⇒ السلوكُ القديم
              : r['applied'] == true,
          appliedHlc: r['applied_hlc'] == null ? null : '${r['applied_hlc']}',
        ),
    ];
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
    final map = data is Map ? data : const {};
    final rows = (map['rows'] as List? ?? const []).whereType<Map>();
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

  /// Scope exact effective-income rows for the bootstrap's hot month.
  @override
  Future<List<PullRow>> fetchAnalysisIncomeMonth(
    String month, {
    String? afterId,
    int limit = 200,
  }) async {
    final data = await _rpc('fetch_money_analysis_income_month', {
      'p_month': month,
      'p_after_id': afterId,
      'p_limit': limit,
    });
    if (data is! List || data.any((row)=>row is! Map)) {
      throw TransportException('invalid_analysis_income_page');
    }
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
  Future<List<PullRow>> pullTail({int count = 1500}) async {
    try {
      final data = await _rpc('pull_tail', {'p_count': count});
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
    required String query,
    PatientSearchCursor? after,
    int limit = 21,
    required PatientSearchCancellation cancellation,
  }) => _searchPatientsRanked(
    query: query,
    after: after,
    limit: limit,
    cancellation: cancellation,
  );

  @override
  Future<PatientSearchResult> searchPatientsScopedV3({
    required String query,
    required String? clinic,
    required Set<String>? allowedClinics,
    required PatientSearchCursor? after,
    required int limit,
    required PatientSearchCancellation cancellation,
  }) => _searchPatientsRanked(
    query: query,
    after: after,
    limit: limit,
    cancellation: cancellation,
    scope: {
      'p_clinic': clinic,
      'p_allowed_clinics': allowedClinics?.toList(),
    },
  );

  Future<PatientSearchResult> _searchPatientsRanked({
    required String query,
    required PatientSearchCursor? after,
    required int limit,
    required PatientSearchCancellation cancellation,
    Map<String, Object?>? scope,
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
        ...?scope,
      }, cancellation, rpcName: scope == null
          ? 'search_patients_v2'
          : 'search_patients_scoped_v3');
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

  @override
  Future<PatientSearchResult> listThinPatients({
    required String? clinic,
    required Set<String>? allowedClinics,
    required PatientSearchCursor? after,
    required int limit,
    required PatientSearchCancellation cancellation,
  }) => _listPatientDirectory(
    clinic: clinic, allowedClinics: allowedClinics, after: after, limit: limit,
    cancellation: cancellation, rpcName: 'list_thin_patients_v1',
  );

  @override
  Future<PatientSearchResult> listExactDebtPatients({
    required String? clinic,
    required Set<String>? allowedClinics,
    required PatientSearchCursor? after,
    required int limit,
    required PatientSearchCancellation cancellation,
  }) => _listPatientDirectory(
    clinic: clinic, allowedClinics: allowedClinics, after: after, limit: limit,
    cancellation: cancellation, rpcName: 'list_patients_exact_debt_v1',
  );

  @override
  Future<PatientSearchResult> listOwnerClinicPatients({
    required String clinic,
    required PatientSearchCursor? after,
    required int limit,
    required PatientSearchCancellation cancellation,
  }) => _listPatientDirectory(
    clinic: clinic, allowedClinics: null, after: after, limit: limit,
    cancellation: cancellation, rpcName: 'list_thin_patients_owner_clinic_v2',
    includeAllowedClinics: false,
  );

  Future<PatientSearchResult> _listPatientDirectory({
    required String? clinic,
    required Set<String>? allowedClinics,
    required PatientSearchCursor? after,
    required int limit,
    required PatientSearchCancellation cancellation,
    required String rpcName,
    bool includeAllowedClinics = true,
  }) async {
    try {
      _checkSearchActive(cancellation);
      if (limit < 1 || limit > 20 ||
          (after != null && (after.bucket != 0 || after.id.isEmpty))) {
        throw const FormatException();
      }
      final data = await _searchRpc({
        'p_clinic': clinic,
        if (includeAllowedClinics) 'p_allowed_clinics': allowedClinics?.toList(),
        'p_after_name': after?.sortKey,
        'p_after_id': after?.id,
        'p_limit': limit,
      }, cancellation, rpcName: rpcName);
      _checkSearchActive(cancellation);
      if (data is! List || data.length > limit) throw const FormatException();
      final rows = <PatientSearchRow>[];
      for (final row in data) {
        if (row is! Map ||
            row['id'] is! String || (row['id'] as String).isEmpty ||
            row['name'] is! String || row['file_code'] is! String ||
            row['clinic_id'] is! String || row['sort_key'] is! String) {
          throw const FormatException();
        }
        rows.add(PatientSearchRow(
          id: row['id'] as String,
          name: row['name'] as String,
          fileCode: row['file_code'] as String,
          clinicId: row['clinic_id'] as String,
          bucket: 0,
          sortKey: row['sort_key'] as String,
        ));
      }
      return PatientSearchResult.ok(rows);
    } catch (_) {
      return const PatientSearchResult.failed(PatientSearchFailure.unreachable);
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

  /// View-only reads use request-scoped abort. Sync RPCs retain their established
  /// behavior. HTTP abort is best effort on supporting clients, not SQL cancel.
  Future<Object?> _searchRpc(
    Map<String, Object?> params,
    PatientSearchCancellation cancellation, {
    String rpcName = 'search_patients_v2',
    Duration? requestTimeout,
    Uri? readOnlyViewUri,
  }) async {
    final deadline = requestTimeout ?? timeout;
    Future<http.Response> call(String? token) async {
      _checkSearchActive(cancellation);
      final timedOut = Completer<void>();
      final request =
          http.AbortableRequest(
              readOnlyViewUri == null ? 'POST' : 'GET',
              readOnlyViewUri ?? Uri.parse('$baseUrl/rest/v1/rpc/$rpcName'),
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
            });
      if (readOnlyViewUri == null) request.body = jsonEncode(params);
      final response = () async {
        final stream = await _http.send(request);
        // Keep consuming the stream so timeout covers both headers and body.
        final result = await http.Response.fromStream(stream);
        _checkSearchActive(cancellation);
        return result;
      }();
      final result = await _awaitSearch(response, cancellation).timeout(
        deadline,
        onTimeout: () {
          timedOut.complete();
          throw TimeoutException('patient read request timed out', deadline);
        },
      );
      _checkSearchActive(cancellation);
      return result;
    }

    _checkSearchActive(cancellation);
    final token = await _awaitSearch(accessToken(), cancellation);
    _checkSearchActive(cancellation);
    var res = await call(token);
    _checkSearchActive(cancellation);
    if (res.statusCode == 401 && onUnauthorized != null) {
      _checkSearchActive(cancellation);
      final fresh = await _awaitSearch(onUnauthorized!(), cancellation);
      _checkSearchActive(cancellation);
      if (fresh != null && fresh.isNotEmpty) {
        _checkSearchActive(cancellation);
        res = await call(fresh);
      }
    }
    _checkSearchActive(cancellation);
    if (res.statusCode >= 400) {
      throw TransportException(
        'patient search request failed',
        statusCode: res.statusCode,
      );
    }
    return jsonDecode(utf8.decode(res.bodyBytes));
  }

  /// No fallback to the legacy full-history endpoint and no local merge.
  @override
  Future<PatientVisitViewPage> fetchPatientVisitView({
    required String patientId,
    required String tenantId,
    String? clinicId,
    PatientVisitViewCursor? after,
    int limit = 20,
    required PatientSearchCancellation cancellation,
  }) async {
    if (patientId.trim().isEmpty || tenantId.trim().isEmpty ||
        limit < 1 || limit > 100 ||
        (after != null && after.id.isEmpty)) {
      throw const FormatException('Invalid visit view request');
    }
    try {
      final data = await _searchRpc({
        'p_patient_id': patientId,
        'p_clinic_id': clinicId,
        'p_after_txid': after?.txid,
        'p_after_id': after?.id,
        'p_limit': limit,
      }, cancellation, rpcName: 'fetch_patient_visit_sync_page',
          requestTimeout: patientViewRequestTimeout);
      _checkSearchActive(cancellation);
      return PatientVisitViewPage.decode(data, patientId: patientId,
          tenantId: tenantId, clinicId: clinicId, limit: limit, after: after);
    } on http.RequestAbortedException {
      rethrow;
    } on http.ClientException {
      throw const PatientViewTransientException();
    } on TransportException catch (error) {
      if (const {408, 429, 500, 502, 503, 504}.contains(error.statusCode)) {
        throw const PatientViewTransientException();
      }
      rethrow;
    }
  }

  @override
  Future<PatientVisitViewPage> fetchPatientSectionView({
    required PatientViewSection section,
    required String patientId,
    required String tenantId,
    String? clinicId,
    PatientVisitViewCursor? after,
    int limit = 20,
    required PatientSearchCancellation cancellation,
  }) async {
    if (patientId.trim().isEmpty || tenantId.trim().isEmpty ||
        limit < 1 || limit > 100 ||
        (after != null && after.id.isEmpty)) {
      throw const FormatException('Invalid patient section request');
    }
    try {
      final data = await _searchRpc({
        'p_patient_id': patientId,
        'p_entity': section.name,
        'p_clinic_id': clinicId,
        'p_after_txid': after?.txid,
        'p_after_id': after?.id,
        'p_limit': limit,
      }, cancellation, rpcName: 'fetch_patient_section_page',
          requestTimeout: patientViewRequestTimeout);
      _checkSearchActive(cancellation);
      return PatientVisitViewPage.decode(data, patientId: patientId,
          tenantId: tenantId, clinicId: clinicId, limit: limit, after: after,
          entity: section.name, requireSection: true);
    } on http.RequestAbortedException {
      rethrow;
    } on http.ClientException {
      throw const PatientViewTransientException();
    } on TransportException catch (error) {
      if (const {408, 429, 500, 502, 503, 504}.contains(error.statusCode)) {
        throw const PatientViewTransientException();
      }
      rethrow;
    }
  }

  @override
  Future<PatientExactSummary> fetchPatientExactSummary({
    required String actorId,
    required String tenantId,
    required String patientId,
    required String clinicId,
    required PatientSearchCancellation cancellation,
  }) async {
    if ([actorId, tenantId, patientId, clinicId].any((id) => id.trim().isEmpty)) {
      throw const FormatException('Invalid patient summary request');
    }
    try {
      final data = await _searchRpc({
        'p_patient_id': patientId,
        'p_clinic_id': clinicId,
      }, cancellation, rpcName: 'fetch_patient_exact_view_summary',
          requestTimeout: patientViewRequestTimeout);
      _checkSearchActive(cancellation);
      return PatientExactSummary.decode(data, actorId: actorId,
          tenantId: tenantId, patientId: patientId);
    } on http.RequestAbortedException {
      rethrow;
    } on http.ClientException {
      throw const PatientViewTransientException();
    } on TransportException catch (error) {
      if (const {408, 429, 500, 502, 503, 504}.contains(error.statusCode)) {
        throw const PatientViewTransientException();
      }
      rethrow;
    }
  }

  @override
  Future<PatientAppointmentRegistryProof> fetchPatientAppointmentRegistry({
    required String actorId,
    required String patientId,
    required String clinicId,
    required PatientSearchCancellation cancellation,
  }) async {
    if ([actorId, patientId, clinicId].any((id) => id.trim().isEmpty)) {
      throw const FormatException('Invalid appointment registry request');
    }
    try {
      final data = await _searchRpc({
        'p_patient_id': patientId,
        'p_clinic_id': clinicId,
      }, cancellation, rpcName: 'fetch_patient_appointment_registry',
          requestTimeout: patientViewRequestTimeout);
      _checkSearchActive(cancellation);
      return PatientAppointmentRegistryProof.decode(data, actorId: actorId,
          patientId: patientId, clinicId: clinicId);
    } on http.RequestAbortedException {
      rethrow;
    } on http.ClientException {
      throw const PatientViewTransientException();
    } on TransportException catch (error) {
      if (const {408, 429, 500, 502, 503, 504}.contains(error.statusCode)) {
        throw const PatientViewTransientException();
      }
      rethrow;
    }
  }

  @override
  Future<PatientAppointmentEditProof> fetchExactAppointmentForNotes({
    required String actorId,
    required String patientId,
    required String clinicId,
    required String appointmentId,
    required PatientSearchCancellation cancellation,
  }) async {
    if ([actorId, patientId, clinicId, appointmentId]
        .any((id) => id.isEmpty || id != id.trim() || id.length > 256)) {
      throw const FormatException('Invalid exact appointment query');
    }
    // PostgREST reserved filter characters must be quoted before Uri encodes
    // the query. The fixed equality operators and keys are never user input.
    String eq(String value) =>
        'eq."${value.replaceAll(r'\', r'\\').replaceAll('"', r'\"')}"';
    final uri = Uri.parse('$baseUrl/rest/v1/member_sync_rows').replace(
      queryParameters: {
        'select': 'user_id,entity,id,clinic_id,payload,_hlc,_deleted,_origin,server_seq,txid',
        'user_id': eq(actorId),
        'entity': 'eq.appointments',
        'id': eq(appointmentId),
        'clinic_id': eq(clinicId),
        'payload->>patient_id': eq(patientId),
        '_deleted': 'eq.false',
        'limit': '2',
      },
    );
    try {
      final data = await _searchRpc(const {}, cancellation,
          requestTimeout: patientViewRequestTimeout, readOnlyViewUri: uri);
      _checkSearchActive(cancellation);
      return PatientAppointmentEditProof.decode(data, actorId: actorId,
          patientId: patientId, clinicId: clinicId, appointmentId: appointmentId);
    } on http.RequestAbortedException {
      rethrow;
    } on http.ClientException {
      throw const PatientViewTransientException();
    } on TransportException catch (error) {
      if (const {408, 429, 500, 502, 503, 504}.contains(error.statusCode)) {
        throw const PatientViewTransientException();
      }
      rethrow;
    }
  }

  @override
  Future<bool> verifyAppointmentNoteCasProtocol(
      String actorId, PatientSearchCancellation cancellation) async {
    final data = await _searchRpc(const {}, cancellation,
        rpcName: 'qa_appointment_note_cas_capability_v1',
        requestTimeout: patientViewRequestTimeout);
    _checkSearchActive(cancellation);
    return data is Map && data['protocol']==1 && data['actor']==actorId &&
        data['mutation']=='exact_appointment_note_cas';
  }

  @override
  Future<AppointmentNoteCasAck> applyAppointmentNoteCas(
      AppointmentNoteCasIntent request) async {
    final data = await _rpc('qa_patch_appointment_note_v1', request.rpcParameters());
    return AppointmentNoteCasAck.decode(data, request);
  }

  @override
  Future<bool> verifyExactClinicalNoteCapability(String actorId,
      PatientSearchCancellation cancellation) async {
    try {
      final data=await _searchRpc({'p_actor_id':actorId},cancellation,
        rpcName:'qa_exact_clinical_note_capability_v1',
        requestTimeout:patientViewRequestTimeout);
      _checkSearchActive(cancellation);
      return data is Map && data['protocol']==1 && data['actor']==actorId &&
          data['create_only']==true && data['enabled']==true;
    } on http.RequestAbortedException {
      rethrow;
    } on http.ClientException {
      throw const PatientViewTransientException();
    } on TransportException catch(error) {
      if(const {408,429,500,502,503,504}.contains(error.statusCode)){
        throw const PatientViewTransientException();
      }
      rethrow;
    }
  }

  @override
  Future<ExactClinicalNoteAck> applyExactClinicalNote(ExactClinicalNoteIntent intent) async {
    final data=await _rpc('qa_append_exact_clinical_note_v1',intent.rpcParameters());
    return ExactClinicalNoteAck.decode(data,intent);
  }

  @override
  Future<ExactClinicalNotePage> fetchExactClinicalNotes({
    required String actorId,required String patientId,required String clinicId,
    ExactClinicalNoteCursor? after,required PatientSearchCancellation cancellation,
  }) async {
    try {
      final data=await _searchRpc({
        'p_actor_id':actorId,'p_patient_id':patientId,'p_clinic_id':clinicId,
        'p_before_created':after?.createdAt,'p_before_id':after?.id,'p_limit':20,
      },cancellation,rpcName:'fetch_exact_clinical_notes_v1',
          requestTimeout:patientViewRequestTimeout);
      _checkSearchActive(cancellation);
      return ExactClinicalNotePage.decode(data,actorId:actorId,
          patientId:patientId,clinicId:clinicId,after:after);
    } on http.RequestAbortedException {
      rethrow;
    } on http.ClientException {
      throw const PatientViewTransientException();
    } on TransportException catch(error) {
      if(const {408,429,500,502,503,504}.contains(error.statusCode)){
        throw const PatientViewTransientException();
      }
      rethrow;
    }
  }

  @override
  Future<ExactReviewNoteProof> fetchExactReviewNote({
    required String actor,required String patient,required String clinic,
    required String record,required PatientSearchCancellation cancellation,
  })async{
    try{
      final data=await _searchRpc({'p_actor_id':actor,'p_patient_id':patient,
        'p_clinic_id':clinic,'p_record_id':record},cancellation,
        rpcName:'qa_fetch_exact_review_note_v1',requestTimeout:patientViewRequestTimeout);
      _checkSearchActive(cancellation);
      return ExactReviewNoteProof.decode(data,actor:actor,patient:patient,clinic:clinic,recordId:record);
    }on http.RequestAbortedException{rethrow;}
    on http.ClientException{throw const PatientViewTransientException();}
    on TransportException catch(error){
      if(const {408,429,500,502,503,504}.contains(error.statusCode)){
        throw const PatientViewTransientException();
      }
      rethrow;
    }
  }

  @override
  Future<ExactReviewNoteAck> patchExactReviewNote(ExactReviewNoteIntent intent)async{
    final data=await _rpc('qa_patch_exact_review_note_v1',intent.rpcParameters());
    return ExactReviewNoteAck.decode(data,intent);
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
    if (useV2 && !_missingFns.contains('fetch_patient_history_v2')) {
      try {
        return await _patientHistoryV2(key ?? '', name ?? '');
      } on TransportException catch (e) {
        if (!isMissingRpcFunction(e)) rethrow;
        _missingFns.add('fetch_patient_history_v2');
      }
    }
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
    return _toPullRows(data);
  }

  /// أقصى صفحاتٍ لملفّ مريضٍ واحد (200 × 1000). تجاوزُه ⇒ فشلٌ (لا اقتطاعٌ صامت).
  static const int _historyMaxPages = 200;

  Future<List<PullRow>> _patientHistoryV2(String key, String name) async {
    final out = <PullRow>[];
    final seenCursors = <String>{};
    Map? cursor;
    for (var i = 0; i < _historyMaxPages; i++) {
      final data = await _rpc('fetch_patient_history_v2', {
        'p_key': key,
        'p_name': name,
        'p_after_txid': cursor?['txid'],
        'p_after_entity': cursor?['entity'],
        'p_after_id': cursor?['id'],
        'p_limit': 1000,
      });
      if (isMembershipRevokedPayload(data)) {
        throw const MembershipRevokedException();
      }
      if (data is! Map || data['has_more'] is! bool || data['rows'] is! List) {
        throw TransportException('history v2: malformed page');
      }
      final rows = data['rows'] as List;
      if (rows.any((row) => row is! Map)) {
        throw TransportException('history v2: malformed rows');
      }
      out.addAll(_toPullRows(rows));
      if (data['has_more'] == false) return out;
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
      cursor = next;
    }
    throw TransportException('history v2: page cap exceeded');
  }

  @override
  Future<SelectiveServerCapability> selectiveSyncCapability(String ownerUid) async {
    final Object? data;
    try {
      data = await _rpc('selective_sync_capability_v1', const {});
    } on TransportException catch (error) {
      // Only a definitive missing RPC means an older compatible server.
      // Network/auth errors and malformed replies must not choose full sync.
      if (!isMissingRpcFunction(error)) rethrow;
      return SelectiveServerCapability(ownerUid: ownerUid, supported: false,serverVerified:false);
    }
    if (data is! Map || data['protocol'] != 1 ||
        data['actor'] != ownerUid || data['supported'] is! bool) {
      throw const FormatException('Invalid selective capability reply');
    }
    final supported = data['supported'] == true;
    if (supported && data['contract'] != selectiveOwnerPreviewContract) {
      throw const FormatException('Unknown selective capability contract');
    }
    return SelectiveServerCapability(ownerUid: ownerUid, supported: supported);
  }

  /// Opt-in exact scoped pull. Missing RPC is an error, never a legacy
  /// full-account fallback.
  @override
  Future<PullPage> pullSparseScope({
    required int lower,
    required int? pageTxid,
    required int pageSeq,
    required int? upto,
    required int limit,
    String? patientId,
    String? clinicId,
  }) async {
    final data = await _rpc('pull_sparse_scope_v1', {
      'p_lower': lower,
      'p_page_txid': pageTxid,
      'p_page_seq': pageSeq,
      'p_upto': upto,
      'p_limit': limit,
      'p_patient_id': patientId,
      'p_clinic_id': clinicId,
    });
    if (isMembershipRevokedPayload(data)) {
      throw const MembershipRevokedException();
    }
    if (patientId == null && (data is! Map ||
        data['error'] == 'sparse_control_unsupported' ||
        data['control_contract'] != 2)) {
      throw const SparseControlUnsupportedException();
    }
    if (data is! Map || data['rows'] is! List || data['safe'] is! num ||
        (data['rows'] as List).any((row) => row is! Map ||
            row['id'] is! String || row['entity'] is! String ||
            row['payload'] is! Map || row['txid'] is! num ||
            row['server_seq'] is! num)) {
      throw const FormatException('Invalid sparse pull response');
    }
    return PullPage(rows: _toPullRows(data['rows']),
        safe: (data['safe'] as num).toInt());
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
  }) async {
    if (_missingFns.contains('bootstrap_window')) {
      throw const BootstrapWindowUnavailable('cached: function missing');
    }
    final Object? data;
    try {
      data = await _rpc('bootstrap_window', {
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
    final map = data is Map ? data : const {};
    final n = map['next'];
    return BootstrapWindowPage(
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
