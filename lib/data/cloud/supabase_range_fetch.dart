/// م-مرحلة6 — محوّلُ `fetch_entity_range` فوق [SupabaseTransport].
///
/// ## لماذا محوّلٌ منفصلٌ لا دالةٌ داخل `SupabaseTransport`
/// مرحلةٌ أخرى تعدّل `supabase_transport.dart` الآن؛ فلتجنّب التعارض لا
/// يُلمس ذلك الملف إطلاقاً. المحوّل يقرأ حقولَه **العامّة** نفسها (العنوان
/// والمفتاح ورمز الوصول وتجديده عند 401 والمهلة) ويطابق `_rpc` سلوكاً:
/// ترويستا apikey + Bearer، وإعادةُ نداءٍ واحدةٌ بعد تجديد الجلسة عند 401،
/// وفكُّ UTF-8 صريح.
///
/// 🔴 **يرمي عند التعذّر** (لا `catch` صامت): «لم أستطع السؤال» غير «لا
/// مواعيد» — انظر رأس `data/sync/range_fetch.dart`.
///
/// متى صار مناسباً دمجُه في `SupabaseTransport` (بعد استقرار المرحلة
/// الأخرى) يكفي نقلُ [fetchEntityRange] إليه وإضافةُ الواجهة لقائمة
/// `implements` — والمزوّد في `appointments_range.dart` يلتقطه تلقائياً.
library;

import 'dart:convert';

import 'package:http/http.dart' as http;

import '../sync/range_fetch.dart'
    show
        EntityRangeFetchTransport,
        DebtReferenceFetchTransport,
        AnalysisIncomeFetchTransport;
import '../sync/transport.dart' show PullRow;
import 'treasury_summary_transport.dart';
import 'scoped_calendar_page.dart';
import 'scoped_day_activity.dart';
import 'supabase_transport.dart'
    show SupabaseTransport, TransportException, isMissingRpcFunction;

class SupabaseEntityRangeFetch
    implements
        EntityRangeFetchTransport,
        DebtReferenceFetchTransport,
        AnalysisIncomeFetchTransport,
        TreasurySummaryFetchTransport,
        ScopedTreasurySummaryFetchTransport,
        ScopedCalendarTransport,
        ScopedDayActivityTransport,
        ScopedDayFinanceSubsetTransport {
  SupabaseEntityRangeFetch(this.transport, {http.Client? httpClient})
    : _http = httpClient ?? http.Client();

  final SupabaseTransport transport;
  final http.Client _http;

  void close() => _http.close();

  /// S1 — `fetch_entity_range_v2` غائبةٌ على الخادم في هذه الجلسة ⇒ القديمة.
  bool _v2Missing = false;

  /// `p_to` في v2 **حصريّ** والقديمةُ شاملة: التاريخُ `YYYY-MM-DD` يُزاد يوماً.
  /// صيغةٌ أخرى ⇒ null ⇒ تُستعمل القديمة (دلالتُها محفوظة حرفياً).
  static String? _exclusiveTo(String to) {
    final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(to);
    if (m == null) return null;
    final d = DateTime.utc(
      int.parse(m[1]!),
      int.parse(m[2]!),
      int.parse(m[3]!),
    );
    final n = d.add(const Duration(days: 1));
    String two(int v) => v.toString().padLeft(2, '0');
    return '${n.year.toString().padLeft(4, '0')}-${two(n.month)}-${two(n.day)}';
  }

  Future<Object?> _rpc(String fn, Map<String, Object?> params) async {
    final t = transport;
    Future<http.Response> call(String? token) => _http
        .post(
          Uri.parse('${t.baseUrl}/rest/v1/rpc/$fn'),
          headers: {
            'apikey': t.anonKey,
            'Content-Type': 'application/json',
            if (token != null && token.isNotEmpty)
              'Authorization': 'Bearer $token',
          },
          body: jsonEncode(params),
        )
        .timeout(t.timeout);

    var res = await call(await t.accessToken());
    if (res.statusCode == 401 && t.onUnauthorized != null) {
      final fresh = await t.onUnauthorized!();
      if (fresh != null && fresh.isNotEmpty) res = await call(fresh);
    }
    final body = utf8.decode(res.bodyBytes, allowMalformed: true);
    if (res.statusCode >= 400) {
      String msg = body;
      try {
        final b = jsonDecode(body);
        if (b is Map) msg = '${b['message'] ?? b['error'] ?? body}';
      } catch (_) {}
      throw TransportException(msg, statusCode: res.statusCode);
    }
    return body.isEmpty ? null : jsonDecode(body);
  }

  @override
  Future<ScopedDayActivity> fetchScopedDayActivity(ScopedDayActivityRequest request) async =>
      ScopedDayActivity.decode(await _rpc(scopedDayActivityRpc, request.parameters), request);

  @override
  Future<ScopedDayFinanceSubset> fetchScopedDayFinanceSubset(ScopedDayActivityRequest request) async =>
      ScopedDayFinanceSubset.decode(await _rpc(scopedDayFinanceSubsetRpc, request.parameters), request);

  @override
  Future<ScopedCalendarPage> fetchScopedCalendarPage(ScopedCalendarRequest request) async =>
      ScopedCalendarPage.decode(await _rpc(scopedCalendarRpc, request.parameters), request);

  @override
  Future<Object?> fetchTreasuryMonthSummary(String month) =>
      _rpc('treasury_month_summary', {'p_month': month});

  @override
  Future<Object?> fetchScopedTreasuryMonthSummary(String month, String clinic) =>
      _rpc('treasury_single_clinic_summary', {
        'p_month': month,
        'p_clinic': clinic,
      });

  @override
  Future<List<PullRow>> fetchEntityRange(
    String entity,
    String from,
    String to, {
    String? afterDate,
    String? afterId,
    int limit = 1000,
  }) async {
    Object? data;
    final exTo = _exclusiveTo(to);
    if (!_v2Missing && transport.useV2 && exTo != null) {
      try {
        final v2 = await _rpc('fetch_entity_range_v2', {
          'p_entity': entity,
          'p_from': from,
          'p_to': exTo,
          'p_after_date': afterDate,
          'p_after_id': afterId,
          'p_limit': limit,
          'p_include_deleted': true, // تكافؤ القديمة: الشواهد مشمولة
        });
        data = v2 is Map ? v2['rows'] : v2;
        // عضوٌ مسحوب: الجسمُ {error} بلا rows — نرمي كي لا يُقرأ «فارغاً».
        if (v2 is Map && v2['error'] != null) {
          throw TransportException('${v2['error']}', statusCode: 200);
        }
      } on TransportException catch (e) {
        if (!isMissingRpcFunction(e)) rethrow;
        _v2Missing = true;
      }
    }
    data ??= await _rpc('fetch_entity_range', {
      'p_entity': entity,
      'p_from': from,
      'p_to': to,
      'p_after_date': afterDate,
      'p_after_id': afterId,
      'p_limit': limit,
    });
    return _pullRows(data);
  }

  @override
  Future<List<PullRow>> fetchDebtReferences({
    required List<String> debtIds,
    required List<String> prostheticIds,
    String? afterId,
    int limit = 200,
  }) async {
    final data = await _rpc('fetch_money_debt_references', {
      'p_debt_ids': debtIds,
      'p_prosthetic_ids': prostheticIds,
      'p_after_id': afterId,
      'p_limit': limit,
    });
    // Null or malformed envelopes are not a certified empty lookup.
    if (data is! List || data.any((row) => row is! Map)) {
      throw TransportException('invalid_debt_reference_page');
    }
    return _pullRows(data);
  }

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
    if (data is! List || data.any((row) => row is! Map)) {
      throw TransportException('invalid_analysis_income_page');
    }
    return _pullRows(data);
  }

  List<PullRow> _pullRows(Object? data) {
    // نفسُ تطبيع `SupabaseTransport._toPullRows` (شكلُ `SETOF sync_rows`).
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
}
