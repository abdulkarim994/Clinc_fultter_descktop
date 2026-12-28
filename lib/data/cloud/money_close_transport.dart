/// Server-side monthly close (migration 0149): closed-month reads, reopen with
/// audit. Mirrors the auth/refresh behaviour of the booking-alerts transport.
library;

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

class MoneyCloseException implements Exception {
  const MoneyCloseException(this.code, {this.statusCode});
  final String code;
  final int? statusCode;
  bool get transient => code == 'statement timeout' ||
      code == 'offline' || const {408, 429, 502, 503, 504}.contains(statusCode);
  bool get forbidden => statusCode == 403 || code.startsWith('forbidden');
  @override
  String toString() => forbidden
      ? 'لا تملك صلاحية «إعادة فتح الشهر»'
      : code == 'offline'
      ? 'تعذر الاتصال — حاول لاحقاً'
      : 'تعذر تنفيذ العملية: $code';
}

class ClosedMonthRow {
  const ClosedMonthRow({
    required this.month,
    required this.clinicKey,
    required this.source,
    required this.revision,
    required this.pendingReclose,
    required this.fields,
    this.doctorPct,
    this.closedAt,
  });
  factory ClosedMonthRow.fromJson(Map<dynamic, dynamic> j) => ClosedMonthRow(
    month: '${j['month']}',
    clinicKey: '${j['clinic_key'] ?? ''}',
    source: '${j['source'] ?? ''}',
    revision: (j['revision'] as num?)?.toInt() ?? 0,
    pendingReclose: j['pending_reclose'] == true,
    fields: j['fields'] is Map
        ? Map<String, Object?>.from(j['fields'] as Map)
        : const {},
    doctorPct: j['doctor_pct'] is num
        ? j['doctor_pct'] as num
        : num.tryParse('${j['doctor_pct']}'),
    closedAt: j['closed_at'] == null ? null : DateTime.tryParse('${j['closed_at']}'),
  );
  Map<String, Object?> toJson() => {
    'month': month,
    'clinic_key': clinicKey,
    'source': source,
    'revision': revision,
    'pending_reclose': pendingReclose,
    'fields': fields,
    'doctor_pct': doctorPct,
    'closed_at': closedAt?.toIso8601String(),
  };

  final String month;
  final String clinicKey;
  final String source; // closed | live | unclosed | empty
  final int revision;
  final bool pendingReclose;
  final Map<String, Object?> fields;
  final num? doctorPct;
  final DateTime? closedAt;
}

class MoneyAuditRow {
  const MoneyAuditRow({
    required this.at,
    required this.month,
    required this.action,
    required this.actor,
    this.entity = '',
    this.rowId = '',
    this.reopenId = '',
  });
  factory MoneyAuditRow.fromJson(Map<dynamic, dynamic> j) => MoneyAuditRow(
    at: DateTime.tryParse('${j['at']}') ?? DateTime.fromMillisecondsSinceEpoch(0),
    month: '${j['month'] ?? ''}',
    action: '${j['action'] ?? ''}',
    actor: '${j['actor'] ?? ''}',
    entity: '${j['entity'] ?? ''}',
    rowId: '${j['row_id'] ?? ''}',
    reopenId: '${j['reopen_id'] ?? ''}',
  );
  final DateTime at;
  final String month;
  final String action;
  final String actor;
  final String entity;
  final String rowId;
  final String reopenId;
}

class MoneyCloseTransport {
  MoneyCloseTransport({
    required this.baseUrl,
    required this.anonKey,
    required this.accessToken,
    this.onUnauthorized,
    http.Client? httpClient,
  }) : _http = httpClient ?? http.Client();

  final String baseUrl;
  final String anonKey;
  final Future<String?> Function() accessToken;
  final Future<String?> Function()? onUnauthorized;
  final http.Client _http;

  final _reads = <String, Future<Object?>>{};
  bool _closed = false;

  void close() {
    _closed = true;
    _reads.clear();
    _http.close();
  }

  // Only idempotent reads share a request. In particular never replay a
  // reopen/finish/close command after losing the HTTP response.
  Future<Object?> _read(String fn, Map<String, Object?> body) {
    final key = jsonEncode([fn, body]);
    return _reads.putIfAbsent(key, () => _readOnce(fn, body).whenComplete(() {
      _reads.remove(key);
    }));
  }

  Future<Object?> _readOnce(String fn, Map<String, Object?> body) async {
    try {
      return await _rpc(fn, body, read: true);
    } on MoneyCloseException catch (e) {
      if (!e.transient || _closed || fn == 'read_profit_month' ||
          e.code == 'statement timeout') {
        rethrow;
      }
      await Future<void>.delayed(const Duration(milliseconds: 350));
      if (_closed) rethrow;
      return _rpc(fn, body, read: true);
    }
  }

  Future<Object?> _rpc(String fn, Map<String, Object?> body, {bool read = false}) async {
    Future<http.Response> call(String? token) {
      if (token == null || token.isEmpty) {
        throw const MoneyCloseException('unauthorized', statusCode: 401);
      }
      final url = Uri.parse('${baseUrl.replaceFirst(RegExp(r'/$'), '')}/rest/v1/rpc/$fn');
      final headers = {
        'apikey': anonKey,
        'Authorization': 'Bearer $token',
        'Content-Type': 'application/json',
      };
      if (!read) {
        return _http.post(url, headers: headers, body: jsonEncode(body))
            .timeout(const Duration(seconds: 60));
      }
      // Abort the underlying read as well. Future.timeout by itself leaves
      // the old socket consuming a pool slot while the user retries.
      final abort = Completer<void>();
      final request = http.AbortableRequest('POST', url, abortTrigger: abort.future)
        ..headers.addAll(headers)
        ..body = jsonEncode(body);
      return _http.send(request).then(http.Response.fromStream)
          .timeout(const Duration(seconds: 12), onTimeout: () {
        abort.complete();
        throw const MoneyCloseException('read timeout');
      });
    }
    http.Response r;
    try {
      r = await call(await accessToken());
      if (r.statusCode == 401 && onUnauthorized != null) {
        r = await call(await onUnauthorized!());
      }
    } on TimeoutException {
      throw const MoneyCloseException('offline');
    } on http.ClientException {
      throw const MoneyCloseException('offline');
    }
    Object? decoded;
    if (r.bodyBytes.isNotEmpty) {
      try {
        decoded = jsonDecode(utf8.decode(r.bodyBytes));
      } on FormatException {
        // Gateway errors may be HTML. Preserve the status for retry policy.
        if (r.statusCode < 400) rethrow;
      }
    }
    if (r.statusCode >= 400) {
      final m = decoded is Map ? decoded : const {};
      throw MoneyCloseException(
        m['code'] == '57014' ? 'statement timeout' : 'rpc_error',
        statusCode: r.statusCode,
      );
    }
    return decoded;
  }

  List<T> _rows<T>(Object? d, T Function(Map) f) =>
      [for (final e in (d as List? ?? const [])) if (e is Map) f(e)];

  /// Owner-only time zones. Send the expected owner on every write.
  Future<({String owner, List<String> options, Map<String, String> zones})>
      clinicCloseSettings({String? clinicKey, String? zone, String? owner}) async {
    final raw = await _rpc('clinic_close_settings', {
      if (clinicKey != null) ...{
        'p_clinic_key': clinicKey, 'p_zone': zone, 'p_expected_owner': owner,
      },
    }, read: clinicKey == null);
    if (raw is! Map || raw['owner'] is! String ||
        (owner != null && raw['owner'] != owner)) {
      throw const MoneyCloseException('invalid_scope');
    }
    return (owner: raw['owner'] as String,
      options: List<String>.from(raw['options'] as List),
      zones: Map<String, String>.from(raw['zones'] as Map));
  }

  Future<List<ClosedMonthRow>> getYear(String year) async {
    try {
      return _rows(await _read('get_money_year', {'p_year': year}),
          ClosedMonthRow.fromJson);
    } on MoneyCloseException catch (e) {
      if (e.code != 'statement timeout' || _closed) rethrow;
      // Reduce statement work on an overloaded server. Only return a full year.
      final keys = [for (var m = 1; m <= 12; m++)
        '$year-${m.toString().padLeft(2, '0')}'];
      final first = await getMonths(keys.sublist(0, 6));
      if (_closed) rethrow;
      return [...first, ...await getMonths(keys.sublist(6))];
    }
  }

  Future<Map<String,int>> versions(List<String> months) async {
    final data = await _read('clinic_period_versions', {'p_months': months});
    final result = {
      for (final row in data as List)
        row['period'] as String: row['version_no'] as int,
    };
    if (result.length != months.length || !months.every(result.containsKey)) {
      throw const FormatException('Invalid period versions');
    }
    return result;
  }

  Future<Object?> treasuryPage(String month, String section,
      String? afterEntity, String? afterId, int limit) =>
      _read('treasury_detail_page', {
        'p_month': month, 'p_section': section,
        'p_after_entity': afterEntity, 'p_after_id': afterId, 'p_limit': limit,
      });

  Future<Object?> treasury(String month) =>
      _rpc('treasury_month_summary', {'p_month': month}, read: true);

  Future<List<ClosedMonthRow>> readMonth(String month) async {
    try {
      return _rows(await _read('read_profit_month', {'p_month': month}),
          ClosedMonthRow.fromJson);
    } on MoneyCloseException catch (e) {
      // Older deployments and large cold months use the asynchronous queue.
      if (_closed || (e.statusCode != 404 && !e.transient)) {
        rethrow;
      }
      return getMonths([month]);
    }
  }

  Future<List<ClosedMonthRow>> getMonths(List<String> months) async => _rows(
    await _read('get_money_months', {'p_months': months}),
    ClosedMonthRow.fromJson,
  );

  /// يطلب إقفال أشهرٍ ماضيةٍ غير مقفلة (طابور الإقفال على الخادم؛ لا يعدّل بيانات).
  Future<int> requestClose(List<String> months) async {
    final d = await _rpc('request_money_close', {'p_months': months});
    return d is num ? d.toInt() : 0;
  }

  Future<void> reopen(String month, String reason, {int hours = 24}) async =>
      _ok(await _rpc('reopen_money_month', {
        'p_month': month,
        'p_reason': reason,
        'p_hours': hours,
      }));

  Future<void> finishReopen(String reopenId) async =>
      _ok(await _rpc('finish_reopen_money_month', {'p_reopen_id': reopenId}));

  void _ok(Object? d) {
    if (d is Map && d['error'] != null) {
      throw MoneyCloseException('${d['error']}');
    }
  }

  Future<List<MoneyAuditRow>> audit({String? month, int limit = 100}) async =>
      _rows(
        await _rpc('get_money_audit', {'p_month': month, 'p_limit': limit}),
        MoneyAuditRow.fromJson,
      );
}
