/// م-عزل — عميلُ دالة الحافة `clinic-accounts` (إدارة حسابات العيادات).
///
/// نداءٌ واحد: `POST ${baseUrl}/functions/v1/clinic-accounts` بجسم
/// `{action, ...}` ورمز وصول **المالك** (Bearer). الدالةُ هي من يحمل مفتاح
/// service-role؛ التطبيقُ لا يراه أبداً. الأخطاء `{ok:false,error,message}`
/// برموزٍ ثابتة ورسائل عربية ([ClinicAccountsException]).
library;

import 'dart:convert';

import 'package:http/http.dart' as http;

import 'clinic_permissions.dart';

/// حساب عيادة (عضو) كما تعيده الدالة.
class ClinicAccount {
  const ClinicAccount({
    required this.userId,
    required this.email,
    required this.label,
    required this.role,
    required this.active,
    required this.clinics,
    this.permissions = const ClinicPermissions(),
    this.revokedAt,
    this.lastRenewedAt,
  });

  final String userId;
  final String email;
  final String label;

  /// 'admin' | 'clinic'.
  final String role;
  final bool active;
  final List<String> clinics;
  final ClinicPermissions permissions;
  final DateTime? revokedAt;
  final DateTime? lastRenewedAt;

  static ClinicAccount fromJson(Map<dynamic, dynamic> j) {
    final cl = j['clinics'];
    final rev = j['revoked_at'];
    final last = j['last_renewed_at'];
    return ClinicAccount(
      userId: '${j['user_id'] ?? ''}',
      email: '${j['email'] ?? ''}',
      label: '${j['label'] ?? ''}',
      role: '${j['role'] ?? 'clinic'}',
      active: j['active'] != false && rev == null,
      clinics: cl is List ? [for (final c in cl) '$c'] : const <String>[],
      permissions: ClinicPermissions.fromJson(
        j['permissions'] is Map ? j['permissions'] as Map : null,
      ),
      revokedAt: rev is String ? DateTime.tryParse(rev) : null,
      lastRenewedAt: last is String ? DateTime.tryParse(last) : null,
    );
  }
}

class ClinicAccountsException implements Exception {
  const ClinicAccountsException(this.code, this.message, {this.statusCode});

  final String code;
  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}

/// رسائلُ عربيةٌ احتياطية لرموز الدالة (إن لم تُرسل الدالةُ رسالتها).
String clinicAccountsErrorAr(String code) {
  switch (code) {
    case 'unauthorized':
      return 'انتهت الجلسة — سجّل الدخول من جديد';
    case 'forbidden_not_owner':
      return 'هذه الصفحة للمالك فقط';
    case 'invalid_clinics':
      return 'إحدى العيادات المختارة غير موجودة في إعدادات الحساب';
    case 'clinics_required':
      return 'اختر عيادةً واحدةً على الأقل';
    case 'email_exists':
      return 'هذا البريد مسجَّل من قبل';
    case 'weak_password':
      return 'كلمة المرور قصيرة (8 أحرف على الأقل)';
    case 'invalid_email':
      return 'البريد الإلكتروني غير صالح';
    case 'not_found':
      return 'الحساب غير موجود ضمن حسابات عياداتك';
    case 'xrays_unavailable':
      return 'الأشعة غير متاحة حتى تأمين خدمة الصور';
    case 'bad_request':
      return 'بيانات الطلب غير مكتملة';
    default:
      return 'تعذّر تنفيذ العملية — حاول مجدداً';
  }
}

abstract interface class ClinicAccountsApi {
  Future<List<ClinicAccount>> list();
  Future<ClinicAccount?> create({
    required String email,
    required String password,
    required String label,
    required String role,
    required List<String> clinics,
  });
  Future<void> updateClinics(String userId, List<String> clinics);
  Future<void> updatePermissions(String userId, ClinicPermissions permissions);
  Future<void> revoke(String userId);
  Future<void> reactivate(String userId);
  Future<void> resetPassword(String userId, String password);
}

class ClinicAccountsClient implements ClinicAccountsApi {
  ClinicAccountsClient({
    required this.baseUrl,
    required this.anonKey,
    required this.accessToken,
    http.Client? httpClient,
    this.timeout = const Duration(seconds: 30),
  }) : _http = httpClient ?? http.Client();

  final String baseUrl;
  final String anonKey;
  final Future<String?> Function() accessToken;
  final http.Client _http;
  final Duration timeout;

  Uri get endpoint => Uri.parse('$baseUrl/functions/v1/clinic-accounts');

  Future<Map<String, Object?>> _call(Map<String, Object?> body) async {
    final token = await accessToken();
    if (token == null || token.isEmpty) {
      throw ClinicAccountsException(
        'unauthorized',
        clinicAccountsErrorAr('unauthorized'),
      );
    }
    http.Response res;
    try {
      res = await _http
          .post(
            endpoint,
            headers: {
              'apikey': anonKey,
              'Content-Type': 'application/json',
              'Authorization': 'Bearer $token',
            },
            body: jsonEncode(body),
          )
          .timeout(timeout);
    } catch (_) {
      throw const ClinicAccountsException(
        'network',
        'تعذّر الاتصال بالخادم — تحقق من الإنترنت وحاول مجدداً',
      );
    }
    Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(res.bodyBytes, allowMalformed: true));
    } catch (_) {
      decoded = null;
    }
    final map = decoded is Map
        ? Map<String, Object?>.from(decoded)
        : <String, Object?>{};
    if (res.statusCode >= 400 || map['ok'] == false) {
      final code =
          '${map['error'] ?? (res.statusCode == 404 ? 'not_deployed' : 'server_error')}';
      final raw = map['message'];
      final msg = raw is String && raw.isNotEmpty
          ? raw
          : code == 'not_deployed'
          ? 'دالة إدارة الحسابات غير منشورة على الخادم بعد'
          : clinicAccountsErrorAr(code);
      throw ClinicAccountsException(code, msg, statusCode: res.statusCode);
    }
    return map;
  }

  @override
  Future<List<ClinicAccount>> list() async {
    final r = await _call({'action': 'list'});
    final m = r['members'];
    return [
      if (m is List)
        for (final e in m)
          if (e is Map) ClinicAccount.fromJson(e),
    ];
  }

  @override
  Future<ClinicAccount?> create({
    required String email,
    required String password,
    required String label,
    required String role,
    required List<String> clinics,
  }) async {
    final r = await _call({
      'action': 'create',
      'email': email.trim(),
      'password': password,
      'label': label.trim(),
      'role': role,
      'clinics': clinics,
    });
    final m = r['member'];
    return m is Map ? ClinicAccount.fromJson(m) : null;
  }

  @override
  Future<void> updateClinics(String userId, List<String> clinics) async {
    await _call({
      'action': 'update_clinics',
      'user_id': userId,
      'clinics': clinics,
    });
  }

  @override
  Future<void> updatePermissions(
    String userId,
    ClinicPermissions permissions,
  ) async {
    await _call({
      'action': 'update_permissions',
      'user_id': userId,
      'permissions': permissions.toJson(),
    });
  }

  @override
  Future<void> revoke(String userId) async {
    await _call({'action': 'revoke', 'user_id': userId});
  }

  @override
  Future<void> reactivate(String userId) async {
    await _call({'action': 'reactivate', 'user_id': userId});
  }

  @override
  Future<void> resetPassword(String userId, String password) async {
    await _call({
      'action': 'reset_password',
      'user_id': userId,
      'password': password,
    });
  }
}
