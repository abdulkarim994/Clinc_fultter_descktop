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
    closedAt: j['closed_at'] == null
        ? null
        : DateTime.tryParse('${j['closed_at']}'),
  );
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
    at:
        DateTime.tryParse('${j['at']}') ??
        DateTime.fromMillisecondsSinceEpoch(0),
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
    this.expectedUserId,
    http.Client? httpClient,
  }) : _http = httpClient ?? http.Client();

  final String baseUrl;
  final String anonKey;
  final Future<String?> Function() accessToken;
  final Future<String?> Function()? onUnauthorized;
  final String? expectedUserId;
  final http.Client _http;

  void close() => _http.close();

  // A transport is bound to the session it was created for. A refresh after
  // logout/account switch must never send the new account's token.
  void _validateSessionToken(String? token) {
    if (token == null || token.isEmpty) {
      throw const MoneyCloseException('unauthorized', statusCode: 401);
    }
    if (expectedUserId == null) return;
    try {
      final parts = token.split('.');
      if (parts.length != 3 ||
          (jsonDecode(
                    utf8.decode(
                      base64Url.decode(base64Url.normalize(parts[1])),
                    ),
                  )
                  as Map)['sub'] !=
              expectedUserId) {
        throw const MoneyCloseException('unauthorized', statusCode: 401);
      }
    } on FormatException {
      throw const MoneyCloseException('unauthorized', statusCode: 401);
    } on TypeError {
      throw const MoneyCloseException('unauthorized', statusCode: 401);
    }
  }

  Future<Object?> _rpc(String fn, Map<String, Object?> body) async {
    Future<http.Response> call(String? token) {
      _validateSessionToken(token);
      return _http
          .post(
            Uri.parse(
              '${baseUrl.replaceFirst(RegExp(r'/$'), '')}/rest/v1/rpc/$fn',
            ),
            headers: {
              'apikey': anonKey,
              'Authorization': 'Bearer $token',
              'Content-Type': 'application/json',
            },
            body: jsonEncode(body),
          )
          .timeout(const Duration(seconds: 60));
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
    final decoded = r.body.isEmpty
        ? null
        : jsonDecode(utf8.decode(r.bodyBytes));
    if (r.statusCode >= 400) {
      final m = decoded is Map ? decoded : const {};
      throw MoneyCloseException(
        '${m['message'] ?? m['code'] ?? 'rpc_error'}',
        statusCode: r.statusCode,
      );
    }
    return decoded;
  }

  List<T> _rows<T>(Object? d, T Function(Map) f) => [
    for (final e in (d as List? ?? const []))
      if (e is Map) f(e),
  ];

  /// Closed months come from the server index; only the current month is live.
  Future<List<ClosedMonthRow>> getYear(String year) async => _rows(
    await _rpc('get_money_year', {'p_year': year}),
    ClosedMonthRow.fromJson,
  );

  Future<List<ClosedMonthRow>> getMonths(List<String> months) async => _rows(
    await _rpc('get_money_months', {'p_months': months}),
    ClosedMonthRow.fromJson,
  );

  /// يطلب إقفال أشهرٍ ماضيةٍ غير مقفلة (طابور الإقفال على الخادم؛ لا يعدّل بيانات).
  Future<int> requestClose(List<String> months) async {
    final d = await _rpc('request_money_close', {'p_months': months});
    return d is num ? d.toInt() : 0;
  }

  Future<void> reopen(String month, String reason, {int hours = 24}) async =>
      _ok(
        await _rpc('reopen_money_month', {
          'p_month': month,
          'p_reason': reason,
          'p_hours': hours,
        }),
      );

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
