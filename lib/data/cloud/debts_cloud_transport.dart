/// ف4/الديون — **بحثُ الديون السحابيّ للعرض فقط** (`search_debts`، هجرة 0112).
///
/// ## العقد
///
///  * صفوفٌ **للعرض وحدَه**: لا `mergePage` ولا كتابةَ في القاعدة المحلية.
///    فالبحثُ لا يغيّر عددَ مرضى الجهاز ولا ديونَه، ولا يلد بطاقةً.
///  * **يرمي** عند تعذُّر الشبكة/الخادم — عمداً (درسُ م384): المستدعي يفرّق
///    بين «لم أستطع السؤال» و«لا نتائج». `catch` صامتٌ هنا يجعل الفشلَ
///    يبدو جواباً فارغاً، وهو بعينه ما نبّه إليه المالك.
///  * الترتيب: **التاريخُ تنازلاً ثم المعرّفُ تصاعداً** (keyset بالزوج)،
///    فالأحدثُ أولاً كما في شاشتي الديون، والمعرّفُ فاكُّ تعادلٍ حتميّ.
///
/// ## لماذا ملفٌّ مستقلّ لا دالّةٌ في `SupabaseTransport`
///
/// مرحلةٌ أخرى تعدّل `supabase_transport.dart`؛ ونداءُ `_rpc` خاصٌّ بمكتبته.
/// فهذا الملفُّ يبني ناقلاً صغيراً **من الحقول العامّة نفسِها** للناقل
/// (`baseUrl`/`anonKey`/`accessToken`/`onUnauthorized`/`timeout`) — نفسُ
/// الترويسات ونفسُ إعادةِ المحاولة مرّةً عند 401 ونفسُ فكِّ UTF-8.
library;

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../sync/transport.dart' show PatientSearchCancellation;
import 'supabase_transport.dart' show SupabaseTransport, TransportException;

/// حالاتُ الدَّين كما يكتبها التطبيق (`debt_actions.recomputeDebts`):
/// `unpaid` · `partial` · `paid`. و`open` مرشِّحٌ فقط = «ليس مسدَّداً»
/// (`status != 'paid'` — قاعدةُ القائمة النشطة في الشاشتين).
const kDebtStatuses = ['unpaid', 'partial', 'paid'];
const kDebtStatusOpen = 'open';

/// حدُّ الصفحة — 20 ثم «المزيد» 20 (قرارُ المالك للبحث).
const kDebtsCloudPageSize = 20;

/// استعلامُ صفحةٍ واحدة. [afterDate]/[afterId] زوجُ الـkeyset (آخرُ صفٍّ رُئي).
class DebtsCloudQuery {
  const DebtsCloudQuery({
    this.q,
    this.from,
    this.to,
    this.status,
    this.clinic,
    this.afterDate,
    this.afterId,
    this.limit = kDebtsCloudPageSize,
  });

  final String? q;

  /// `YYYY-MM-DD` شاملان.
  final String? from;
  final String? to;
  final String? status;
  final String? clinic;
  final String? afterDate;
  final String? afterId;
  final int limit;

  Map<String, Object?> toRpcParams() => {
    'p_q': _nz(q),
    'p_from': _nz(from),
    'p_to': _nz(to),
    'p_status': _nz(status),
    'p_clinic': _nz(clinic),
    'p_after_date': afterId == null ? null : (afterDate ?? ''),
    'p_after_id': _nz(afterId),
    'p_limit': limit,
  };

  static String? _nz(String? s) {
    final t = (s ?? '').trim();
    return t.isEmpty ? null : t;
  }
}

/// صفُّ دَينٍ سحابيٌّ للعرض — **ليس صفَّ قاعدة**.
class DebtCloudRow {
  const DebtCloudRow({
    required this.id,
    required this.patientName,
    required this.patientId,
    required this.fileCode,
    required this.clinic,
    required this.date,
    required this.total,
    required this.paid,
    required this.remaining,
    required this.status,
    required this.type,
  });

  final String id;
  final String patientName;
  final String patientId;
  final String? fileCode;
  final String clinic;
  final String date;
  final num total;
  final num paid;
  final num remaining;
  final String status;
  final String type;

  static String _s(Object? v) => v == null ? '' : '$v';

  factory DebtCloudRow.fromJson(Map<String, Object?> j) {
    final id = j['id'];
    if (id is! String || id.trim().isEmpty) {
      throw const FormatException('Invalid debt row identity');
    }
    // Legacy patient IDs may be absent/blank. Do not discard those debt rows,
    // stringify structured values, or change the established numeric decoder.
    for (final key in const [
      'patient_name',
      'patient_id',
      'file_code',
      'clinic_id',
      'date',
      'status',
      'type',
    ]) {
      final value = j[key];
      if (value != null && value is! String) {
        throw const FormatException('Invalid debt row text field');
      }
    }
    final fc = _s(j['file_code']).trim();
    return DebtCloudRow(
      id: id,
      patientName: _s(j['patient_name']),
      patientId: _s(j['patient_id']),
      fileCode: fc.isEmpty ? null : fc,
      clinic: _s(j['clinic_id']),
      date: _s(j['date']),
      total: safeDebtNum(j['total_amount']),
      paid: safeDebtNum(j['paid_amount']),
      remaining: safeDebtNum(j['remaining']),
      status: _s(j['status']),
      type: _s(j['type']),
    );
  }
}

/// توأمُ `debt_safe_num` الخادميّ: رقمٌ أو **صفر** (لا رمي) — يقبل
/// الأرقامَ العربيةَ الهنديةَ والفارسيةَ وفاصلَ الكسر العربيّ `٫`،
/// ويُسقط فواصلَ الآلاف (`٬` و`,`).
num safeDebtNum(Object? v) {
  if (v is num) return v.isFinite ? v : 0;
  if (v == null) return 0;
  var s = '$v'.trim();
  if (s.isEmpty) return 0;
  const ar = '٠١٢٣٤٥٦٧٨٩';
  const fa = '۰۱۲۳۴۵۶۷۸۹';
  final b = StringBuffer();
  for (final ch in s.split('')) {
    final i = ar.indexOf(ch);
    final k = fa.indexOf(ch);
    if (i >= 0) {
      b.write(i);
    } else if (k >= 0) {
      b.write(k);
    } else if (ch == '٫') {
      b.write('.');
    } else if (ch == '٬' || ch == ',' || ch == ' ') {
      // فاصلُ آلاف (والفراغ — توأم `replace(..., ' ', '')` في debt_safe_num) ⇒ يُسقط
    } else {
      b.write(ch);
    }
  }
  s = b.toString();
  if (!RegExp(r'^-?[0-9]+(\.[0-9]+)?$').hasMatch(s)) return 0;
  return num.tryParse(s) ?? 0;
}

/// الحالةُ الفعلية للعرض/الترشيح: المكتوبةُ إن كانت إحدى الثلاث، وإلا
/// تُشتقّ بقاعدة `recomputeDebts` (متبقٍّ ≤ 0.01 مع إجماليٍّ موجب ⇒ مسدَّد،
/// مدفوعٌ > 0.01 ⇒ جزئيّ، وإلا غيرُ مسدَّد). توأمُ الخادم.
String effectiveDebtStatus({
  required Object? status,
  required num total,
  required num paid,
  required num remaining,
}) {
  final st = '${status ?? ''}'.trim();
  if (kDebtStatuses.contains(st)) return st;
  if (total > 0 && remaining <= 0.01) return 'paid';
  if (paid > 0.01) return 'partial';
  return 'unpaid';
}

/// العقدُ الذي تنفّذه الشاشتان — حقيقيٌّ أو مزيَّف.
abstract interface class DebtsCloudSearchTransport {
  /// صفحةٌ واحدة. **يرمي** عند التعذُّر (انظر أعلى الملف).
  Future<List<DebtCloudRow>> searchDebts(DebtsCloudQuery query);
}

/// Optional capability: cancellation belongs to this search, not its client.
abstract interface class CancellableDebtsCloudSearchTransport {
  Future<List<DebtCloudRow>> searchDebtsCancellable(
    DebtsCloudQuery query,
    PatientSearchCancellation cancellation,
  );
}

/// ناقلُ `search_debts` الحقيقيّ.
class SupabaseDebtsCloudSearch
    implements DebtsCloudSearchTransport, CancellableDebtsCloudSearchTransport {
  SupabaseDebtsCloudSearch({
    required this.baseUrl,
    required this.anonKey,
    required this.accessToken,
    this.onUnauthorized,
    http.Client? httpClient,
    this.timeout = const Duration(seconds: 30),
  }) : _http = httpClient ?? http.Client();

  /// من الحقول العامّة للناقل القائم (بلا تعديله).
  factory SupabaseDebtsCloudSearch.fromTransport(SupabaseTransport t) =>
      SupabaseDebtsCloudSearch(
        baseUrl: t.baseUrl,
        anonKey: t.anonKey,
        httpClient: t.rpcClient,
        accessToken: t.accessToken,
        onUnauthorized: t.onUnauthorized,
        timeout: t.timeout,
      );

  final String baseUrl;
  final String anonKey;
  final Future<String?> Function() accessToken;
  final Future<String?> Function()? onUnauthorized;
  final http.Client _http;
  final Duration timeout;

  /// نسخةٌ من `SupabaseTransport._rpc` سلوكاً (الترويسات · 401 مرّةً · UTF-8).
  Future<Object?> _rpc(
    String fn,
    Map<String, Object?> params, {
    PatientSearchCancellation? cancellation,
  }) async {
    final uri = Uri.parse('$baseUrl/rest/v1/rpc/$fn');
    void checkActive() {
      if (cancellation?.isCancelled ?? false) {
        throw http.RequestAbortedException(uri);
      }
    }

    Future<T> whileActive<T>(Future<T> work) async {
      if (cancellation == null) return work;
      final result = await Future.any<T>([
        work,
        cancellation.whenCancelled.then<T>((_) {
          throw http.RequestAbortedException(uri);
        }),
      ]);
      checkActive();
      return result;
    }

    Future<http.Response> call(String? token) async {
      checkActive();
      // Every HTTP attempt owns its deadline signal, including legacy callers.
      // A timeout must not cancel a caller's token or any concurrent request.
      final timedOut = Completer<void>();
      final abortTrigger = cancellation == null
          ? timedOut.future
          : Future.any<void>([timedOut.future, cancellation.whenCancelled]);
      final request =
          http.AbortableRequest('POST', uri, abortTrigger: abortTrigger)
            ..headers.addAll({
              'apikey': anonKey,
              'Content-Type': 'application/json',
              if (token != null && token.isNotEmpty)
                'Authorization': 'Bearer $token',
            })
            ..bodyBytes = utf8.encode(jsonEncode(params));
      Future<http.Response> send() async =>
          http.Response.fromStream(await _http.send(request));
      return whileActive(
        send().timeout(
          timeout,
          onTimeout: () {
            timedOut.complete();
            throw TimeoutException('Debt search request timed out', timeout);
          },
        ),
      );
    }

    checkActive();
    final token = await whileActive(accessToken());
    var res = await call(token);
    checkActive();
    if (res.statusCode == 401 && onUnauthorized != null) {
      final fresh = await whileActive(onUnauthorized!());
      checkActive();
      if (fresh != null && fresh.isNotEmpty) res = await call(fresh);
    }
    checkActive();
    final body = utf8.decode(res.bodyBytes);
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
  Future<List<DebtCloudRow>> searchDebts(DebtsCloudQuery query) =>
      _search(query);

  @override
  Future<List<DebtCloudRow>> searchDebtsCancellable(
    DebtsCloudQuery query,
    PatientSearchCancellation cancellation,
  ) => _search(query, cancellation: cancellation);

  Future<List<DebtCloudRow>> _search(
    DebtsCloudQuery query, {
    PatientSearchCancellation? cancellation,
  }) async {
    final data = await _rpc(
      'search_debts',
      query.toRpcParams(),
      cancellation: cancellation,
    );
    if (data is! List) {
      throw const FormatException('Expected a debt search row list');
    }
    final rows = <DebtCloudRow>[];
    for (final value in data) {
      if (value is! Map<String, Object?>) {
        throw const FormatException('Expected a debt search row object');
      }
      rows.add(DebtCloudRow.fromJson(value));
    }
    return rows;
  }
}

/// ناقلٌ واحدٌ لكلِّ `SupabaseTransport` (لا عميلَ HTTP جديدٌ لكلِّ بحث).
final Expando<SupabaseDebtsCloudSearch> _adapters = Expando(
  'ف4/ناقل-بحث-الديون',
);

/// يحلّ ناقلَ البحث من ناقل المزامنة: المزيَّفُ الذي ينفّذ العقدَ بنفسه، أو
/// محوِّلٌ فوق `SupabaseTransport`. `null` = لا قناةَ سحابية (أوفلاين/اختبار).
DebtsCloudSearchTransport? debtsCloudSearchFor(Object? transport) {
  if (transport is DebtsCloudSearchTransport) return transport;
  if (transport is SupabaseTransport) {
    return _adapters[transport] ??= SupabaseDebtsCloudSearch.fromTransport(
      transport,
    );
  }
  return null;
}
