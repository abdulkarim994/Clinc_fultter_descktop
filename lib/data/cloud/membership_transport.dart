/// م-عزل (المرحلة 10) — عضوية «حساب العيادة» من جهة العميل.
///
/// الخادم (هجرات 0120–0124، من ملفات وكيلٍ آخر) يعرّف:
///   • `my_membership()`   → jsonb {tenant_id, role, clinics[], active,
///                           lease_days, last_renewed_at, epoch, is_owner}
///   • `renew_membership()`→ jsonb بالشكل نفسه (يحدّث last_renewed_at لعضوٍ
///                           فعّال؛ المالك يعود بـ is_owner:true)
///   • `pull_changes` يعيد `{"error":"membership_revoked"}` لعضوٍ موقوف.
///
/// هذا الملف **بلا اعتماد على أي ملف آخر في المشروع** (لا مزامنة ولا
/// Riverpod) كي يستورده النقل والمحرّك والواجهة دون دورات استيراد، ويُختبر
/// مباشرةً. النقل الحقيقي يتبع أسلوب `SupabaseTransport._rpc` حرفياً
/// (apikey + Bearer، إجبار تحديث الجلسة عند 401 مرة واحدة، فك UTF-8 صريح).
library;

import 'dart:convert';

import 'package:http/http.dart' as http;

import 'clinic_permissions.dart';

/// رمز الخادم الحرفي لعضوٍ أُوقف حسابه.
const String kMembershipRevokedCode = 'membership_revoked';

/// يُرمى حين يعيد الخادم أن هذا الحساب (العضو) أُوقف. المحرّك يلتقطه فيوقف
/// المزامنة ويُظهر شاشة «تم إيقاف حساب هذه العيادة». **لا مسح** بسببه.
class MembershipRevokedException implements Exception {
  const MembershipRevokedException([this.detail]);

  final String? detail;

  @override
  String toString() =>
      'MembershipRevokedException($kMembershipRevokedCode'
      '${detail == null ? '' : ': $detail'})';
}

/// فشلُ نداء عضوية (شبكة/HTTP) — غير «الإيقاف».
class MembershipRpcException implements Exception {
  const MembershipRpcException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  /// الدالة غير موجودة على الخادم (هجرة 0120 لم تُطبَّق بعد) ⇒ الميزة غير
  /// مفعّلة: المنادي يتجاهل بصمت ولا يقفل شيئاً.
  bool get isMissingFunction =>
      statusCode == 404 || message.contains('PGRST202');

  @override
  String toString() => 'MembershipRpcException($statusCode): $message';
}

/// Raised by local write boundaries when a clinic account has no current
/// server-backed permission for the target section.  The server remains the
/// authority; this guard prevents forbidden edits from entering the outbox
/// while offline.
class ClinicPermissionDeniedException implements Exception {
  const ClinicPermissionDeniedException(this.reason);
  final String reason;
  @override
  String toString() => 'ClinicPermissionDeniedException($reason)';
}

/// هل هذا الردّ المفكوك هو ردّ «العضوية موقوفة»؟ يغطّي الشكلين:
/// جسمُ 200 `{"error":"membership_revoked"}` (pull_changes) وجسمُ خطأ HTTP
/// تحمل رسالتُه الرمز (استثناءٌ من `apply_changes` مثلاً).
bool isMembershipRevokedPayload(Object? decoded) {
  if (decoded is Map) {
    for (final k in const ['error', 'message', 'code', 'hint']) {
      final v = decoded[k];
      if (v is String && v.contains(kMembershipRevokedCode)) return true;
    }
  }
  return false;
}

/// دور العضو: admin = كل عيادات المالك · clinic = عياداته فقط.
/// المالك: [isOwner] true (دوره 'owner' محلياً لأن الخادم لا يعطيه صفاً).
class Membership {
  const Membership({
    required this.tenantId,
    required this.role,
    required this.clinics,
    required this.active,
    required this.leaseDays,
    required this.lastRenewedAt,
    required this.epoch,
    required this.isOwner,
    this.permissions = const ClinicPermissions(),
    int? permissionEpoch,
  }) : permissionEpoch = permissionEpoch ?? epoch;

  final String tenantId;

  /// 'owner' | 'admin' | 'clinic'.
  final String role;
  final List<String> clinics;
  final bool active;
  final int leaseDays;
  final DateTime? lastRenewedAt;
  final int epoch;
  final bool isOwner;
  final ClinicPermissions permissions;
  final int permissionEpoch;

  bool get isMember => !isOwner;

  /// A legacy cache with no binding is usable only with the original
  /// owner contract. A clinic employee needs a renewal on this device.
  bool permitsPatientActor(String actor, Object? cached) {
    final bound = cached is Map ? cached['local_actor_uid'] : null;
    if (bound != null && bound != actor) return false;
    if (isOwner) return tenantId.isEmpty || tenantId == actor;
    if (bound == null) return tenantId == actor;
    if (cached is! Map ||
        cached['tenant_id'] != tenantId ||
        cached['role'] != role ||
        cached['epoch'] != epoch ||
        cached['permission_epoch'] != permissionEpoch) {
      return false;
    }
    return role == 'admin' || (isClinicScoped && permissions.patientsRecords);
  }

  /// عضوٌ مقيَّد بعياداتٍ بعينها (دور clinic). أما admin فيرى كل العيادات.
  bool get isClinicScoped => isMember && role == 'clinic';

  /// شكل الخادم الحرفي — يُخزَّن كما هو في sync_meta ويُقرأ بـ[parse].
  Map<String, Object?> toJson() => {
    'tenant_id': tenantId,
    'role': role,
    'clinics': clinics,
    'active': active,
    'lease_days': leaseDays,
    'last_renewed_at': lastRenewedAt?.toUtc().toIso8601String(),
    'epoch': epoch,
    'is_owner': isOwner,
    'permissions': permissions.toJson(),
    'permission_epoch': permissionEpoch,
  };

  /// يفكّ ردّ `my_membership`/`renew_membership`.
  ///   • `{"error":"membership_revoked"}` ⇒ [MembershipRevokedException].
  ///   • غير خريطة أو بلا tenant_id (للعضو) ⇒ [FormatException] — لا ندّعي
  ///     عضويةً لم تصل.
  static Membership parse(Object? data) {
    if (isMembershipRevokedPayload(data)) {
      throw const MembershipRevokedException();
    }
    if (data is! Map) {
      throw const FormatException('membership payload is not an object');
    }
    final isOwner = data['is_owner'] == true;
    final tenant = '${data['tenant_id'] ?? ''}';
    if (!isOwner && tenant.isEmpty) {
      throw const FormatException('membership payload has no tenant_id');
    }
    final role = isOwner ? 'owner' : data['role'] ?? 'clinic';
    if (role != 'admin' && role != 'clinic' && !isOwner) {
      throw const FormatException('Unknown membership role');
    }
    if (data.containsKey('active') && data['active'] is! bool) {
      throw const FormatException('Invalid membership state');
    }
    final rawClinics = data['clinics'] ?? data['clinic_ids'];
    final lease = data['lease_days'];
    final epoch = data['epoch'];
    final last = data['last_renewed_at'];
    return Membership(
      tenantId: tenant,
      role: role as String,
      clinics: rawClinics is List
          ? [
              for (final c in rawClinics)
                if ('$c'.trim().isNotEmpty) '$c'.trim(),
            ]
          : const <String>[],
      // الغياب = فعّال (خادمٌ أقدم)؛ الإيقاف يجب أن يُعلَن صراحةً false.
      active: data['active'] != false,
      leaseDays: lease is num && lease > 0 ? lease.toInt() : 7,
      lastRenewedAt: last is String ? DateTime.tryParse(last) : null,
      epoch: epoch is num ? epoch.toInt() : 0,
      isOwner: isOwner,
      permissions: ClinicPermissions.fromJson(data['permissions'] as Map?),
      permissionEpoch: (data['permission_epoch'] as num?)?.toInt(),
    );
  }
}

/// Guard all local writes before they are stamped dirty. Appointments and
/// queue remain writable for assigned clinics. Read flags never grant writes.
void guardClinicWrite(
  Membership m,
  String table,
  Map<String, Object?>? row, {
  bool revoked = false,
}) {
  if (revoked || !m.active) {
    throw const ClinicPermissionDeniedException('membership_revoked');
  }
  if (m.isOwner || m.role == 'admin') return;
  if (!m.isClinicScoped) {
    throw const ClinicPermissionDeniedException('invalid_role');
  }
  if (table != 'appointments' && table != 'queue_patients') {
    throw ClinicPermissionDeniedException('read_only:$table');
  }
  if (row?['_deleted'] == true || '${row?['_deleted'] ?? 0}' == '1') {
    throw const ClinicPermissionDeniedException('booking_delete_forbidden');
  }
  final clinic = '${row?['clinic'] ?? row?['clinic_id'] ?? ''}'.trim();
  if (clinic.isEmpty || !m.clinics.any((c) => c.trim() == clinic)) {
    throw const ClinicPermissionDeniedException('clinic_not_assigned');
  }
}

/// هل انتهى «عقد إيجار» جهاز العضو؟ دالةٌ نقيّة بساعةٍ حقنية (اختبارٌ بلا
/// ساعة حائط).
///
/// [lastRenewed] = آخر تجديدٍ **ناجح** على هذا الجهاز (من sync_meta)؛ وإن لم
/// يوجد فآخرُ ما قاله الخادم ([Membership.lastRenewedAt]). لا أثر لأيٍّ منهما
/// ⇒ لا نقفل (لا دليل على انتهاء شيء).
/// الحدّ: `الآن − آخر تجديد > lease_days` بالتمام — اليوم الأخير ما زال مسموحاً.
bool membershipLeaseExpired({
  required Membership membership,
  required DateTime? lastRenewed,
  required DateTime now,
}) {
  if (!membership.isMember) return false;
  final last = lastRenewed ?? membership.lastRenewedAt;
  if (last == null) return false;
  return now.difference(last) > Duration(days: membership.leaseDays);
}

/// ترشيحُ قوائم اختيار العيادات: حسابُ عيادةٍ ([Membership.isClinicScoped])
/// يرى عياداتِه وحدها — وقائمةٌ فارغة تعني «لا شيء» (فشلٌ مغلق). المالك،
/// عضوُ admin، وغيرُ المعروف ⇒ القائمة كاملةً كما هي (السلوك القديم).
/// المقارنة بعد تشذيب المسافات.
List<String> filterClinicsForMembership(
  List<String> all,
  Membership? membership,
) {
  if (membership == null || !membership.isClinicScoped) return all;
  final allowed = {for (final c in membership.clinics) c.trim()};
  return [
    for (final c in all)
      if (allowed.contains(c.trim())) c,
  ];
}

/// قناة العضوية — منفصلةٌ عن SyncTransport (نمط القنوات في transport.dart):
/// الخوادم المزيّفة والوضع المحلي بلا تنفيذٍ لها ⇒ لا عضوية ⇒ سلوكٌ قديم.
abstract interface class MembershipTransport {
  Future<Membership> myMembership();
  Future<Membership> renewMembership();
}

/// النقل الحقيقي (RPC عبر PostgREST بأسلوب `SupabaseTransport._rpc`).
class SupabaseMembershipTransport implements MembershipTransport {
  SupabaseMembershipTransport({
    required this.baseUrl,
    required this.anonKey,
    required this.accessToken,
    this.onUnauthorized,
    http.Client? httpClient,
    this.timeout = const Duration(seconds: 20),
  }) : _http = httpClient ?? http.Client();

  final String baseUrl;
  final String anonKey;
  final Future<String?> Function() accessToken;
  final Future<String?> Function()? onUnauthorized;
  final http.Client _http;
  final Duration timeout;

  Future<Object?> _rpc(String fn) async {
    Future<http.Response> call(String? token) => _http
        .post(
          Uri.parse('$baseUrl/rest/v1/rpc/$fn'),
          headers: {
            'apikey': anonKey,
            'Content-Type': 'application/json',
            if (token != null && token.isNotEmpty)
              'Authorization': 'Bearer $token',
          },
          body: '{}',
        )
        .timeout(timeout);

    var res = await call(await accessToken());
    if (res.statusCode == 401 && onUnauthorized != null) {
      final fresh = await onUnauthorized!();
      if (fresh != null && fresh.isNotEmpty) res = await call(fresh);
    }
    final body = utf8.decode(res.bodyBytes, allowMalformed: true);
    Object? decoded;
    try {
      decoded = body.isEmpty ? null : jsonDecode(body);
    } catch (_) {
      decoded = null;
    }
    if (isMembershipRevokedPayload(decoded)) {
      throw const MembershipRevokedException();
    }
    if (res.statusCode >= 400) {
      var msg = body;
      if (decoded is Map) {
        msg = '${decoded['message'] ?? decoded['error'] ?? body}';
      }
      throw MembershipRpcException(msg, statusCode: res.statusCode);
    }
    return decoded;
  }

  @override
  Future<Membership> myMembership() async =>
      Membership.parse(await _rpc('my_membership'));

  @override
  Future<Membership> renewMembership() async =>
      Membership.parse(await _rpc('renew_membership'));
}

/// مزيّفٌ للاختبارات. يتحكّم فيه الاختبار بالحالة؛ و[revoked] يحاكي الإيقاف
/// (نفس ما يفعله `FakeSyncServer.membershipRevoked` لـ pull_changes).
class FakeMembershipTransport implements MembershipTransport {
  FakeMembershipTransport(this.current);

  Membership current;

  /// أيُّ نداءٍ يرمي [MembershipRevokedException].
  bool revoked = false;

  /// أيُّ نداءٍ يفشل كأنه بلا إنترنت.
  bool offline = false;

  int myCalls = 0;
  int renewCalls = 0;

  /// الساعة التي يختم بها الخادمُ المزيّف last_renewed_at عند التجديد.
  DateTime Function() clock = DateTime.now;

  void _gate() {
    if (offline) throw const MembershipRpcException('offline');
    if (revoked) throw const MembershipRevokedException();
  }

  @override
  Future<Membership> myMembership() async {
    myCalls++;
    _gate();
    return current;
  }

  @override
  Future<Membership> renewMembership() async {
    renewCalls++;
    _gate();
    final c = current;
    current = Membership(
      tenantId: c.tenantId,
      role: c.role,
      clinics: c.clinics,
      active: c.active,
      leaseDays: c.leaseDays,
      lastRenewedAt: c.isOwner ? c.lastRenewedAt : clock().toUtc(),
      epoch: c.epoch,
      isOwner: c.isOwner,
      permissions: c.permissions,
      permissionEpoch: c.permissionEpoch,
    );
    return current;
  }
}
