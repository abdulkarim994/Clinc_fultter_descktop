/// طبقة النداءات — كل اتصال اللوحة بسوبابيس يمرّ من هنا.
///
/// العقيدة: **لا مفتاح خدمة في هذا التطبيق أبداً.** اللوحة تدخل بحساب
/// Supabase عادي، والصلاحية تُحسم على الخادم بدالة `is_admin` وحارس
/// `_admin_guard` داخل كل RPC — ففكُّ حزمة APK لا يمنح شيئاً غير مفتاح
/// anon العمومي بطبعه.
///
/// المسارات:
///  • اللقطة: دالة الحافة `admin-monitor` (لقطة SQL + قسم R2) بسقوط رشيق
///    إلى RPC `admin_monitor_snapshot` (كل الأرقام عدا R2).
///  • قائمة المستخدمين وعملياتها: RPC مباشرة (الحارس داخل كل دالة).
///  • حذف الحساب والخروج الإجباري: دالة الحافة `admin-user-op` — وحدها
///    تملك صلاحية Auth admin API عبر مفتاح الخدمة **على الخادم**.
///
/// الطبقة مبنية على واجهة مجردة كي تُختبر الشاشات بخادمٍ مزيّف (نفس نمط
/// «الوضع المحلي» في تطبيق العيادة).
library;

import 'package:supabase_flutter/supabase_flutter.dart';

import 'audit_models.dart';
import 'code_models.dart';
import 'config_models.dart';
import 'plan_models.dart';
import 'security_models.dart';
import 'stats_models.dart';
import 'storage_models.dart';
import 'user_models.dart';

/// نتيجة تحميل اللوحة.
class DashboardData {
  const DashboardData({required this.snap, required this.loadedAt});
  final MonitorSnapshot snap;
  final DateTime loadedAt;
}

/// أخطاء مفهومة للواجهة — رسالة عربية جاهزة للعرض.
class AdminApiException implements Exception {
  const AdminApiException(this.message, {this.schemaMissing = false});
  final String message;
  final bool schemaMissing;
  @override
  String toString() => message;
}

abstract class AdminApi {
  Future<void> signIn(String email, String password);
  Future<void> signOut();
  bool get hasSession;
  String get sessionEmail;

  /// هل المستخدم الحالي عضو إدارة؟ (is_admin على الخادم)
  Future<bool> isAdmin();

  /// تحميل لقطة المراقبة الكاملة.
  Future<DashboardData> loadDashboard();

  // ── المرحلة ٢: إدارة المستخدمين ────────────────────────────────────────
  Future<UsersPage> listUsers({int limit = 100, int offset = 0});

  /// م350 — صفُّ مستخدمٍ واحدٍ **من الخادم** بشكل صفوف [listUsers] نفسِه
  /// (`admin_user_row`). تُنعش به الورقةُ رأسَها وقيمَ حواراتها بعد كلِّ
  /// عمليةٍ — لا من قيمٍ محليةٍ مؤقّتة.
  Future<UserRow> userRow(String userId);
  Future<List<PlanRow>> listPlans();

  /// المرحلة ٣: قائمة التخزين لكل مستخدم (حصص/استهلاك/نمو/توقّع).
  Future<List<StorageRow>> listStorage();

  /// المرحلة ٤: أكواد التفعيل.
  Future<CodesPage> listCodes({String? status, int limit = 200});

  /// توليد أكواد — يعيد النصوص الظاهرة مرةً واحدة (لا تُخزَّن نصّاً).
  Future<List<String>> generateCodes(GenerateCodesRequest req);
  Future<void> revokeCode(String codeId);

  /// المرحلة ٧: إدارة الخطط — القائمة الكاملة (نشطة ومعطلة) بعدّادات
  /// الاستخدام، والإنشاء/التعديل/النسخ/الحذف الآمن.
  Future<List<PlanDetail>> plansPage();

  /// إنشاء (id فارغ) أو تعديل خطة. المزايا كائن JSON كامل يحل محل السابق.
  Future<void> upsertPlan({
    String? id,
    required String code,
    required String name,
    String description = '',
    Map<String, dynamic> features = const {},
    bool isActive = true,
  });

  /// نسخ خطة — النسخة تبدأ معطَّلة. رمز/اسم فارغان = توليد تلقائي.
  Future<PlanDetail> copyPlan(String id, {String? code, String? name});

  /// حذف آمن — الخادم يرفض المحمية والمستخدَمة.
  Future<void> deletePlan(String id);

  /// المرحلة ٨: التجديد الذرّي — تمديد من max(الآن، الانتهاء) أو من اليوم،
  /// مع تغيير خطة اختياري في العملية نفسها. الحالة تصير active
  /// (المحظور/المجمَّد يُرفضان على الخادم صراحةً).
  Future<RenewResult> renewSubscription(
    String userId, {
    required int days,
    String? plan,
    bool fromNow = false,
  });

  /// المرحلة ٩: سجل العمليات الشامل — مرشَّح بفعل و/أو بحث بريد، مرقَّم.
  Future<AuditPage> auditPage({
    String? action,
    String? search,
    int limit = 50,
    int offset = 0,
  });

  /// المرحلة ١٠: تدقيق أمني ذاتي — فحوص الوضع + posture.
  Future<SecurityReport> securityAudit();

  /// المرحلة ٦: إعدادات النظام (التجريبية/الإجبار/السماح).
  Future<SystemConfig> getConfig();

  /// تعديل مفتاحٍ واحد (دمج تصحيحي على الخادم) ويعيد الإعداد المحدَّث.
  Future<SystemConfig> setConfig(String key, Map<String, Object?> patch);
  Future<List<DeviceRow>> userDevices(String userId);
  Future<List<LogRow>> userAudit(String userId);
  Future<List<LogRow>> userActivity(String userId);

  Future<void> setStatus(String userId, String status);
  Future<void> setExpiry(String userId, DateTime expiresAt);
  Future<void> setPlan(String userId, String planCode);
  Future<void> setFeatures(String userId, Map<String, dynamic> features);
  Future<void> setStorageQuota(String userId, int? bytes);
  Future<void> resetLicense(String userId);
  Future<void> transferLicense(String fromUser, String toUser);
  Future<void> revokeDevice(String deviceRowId);

  /// المرحلة ج: إعادة تعيين كل أجهزة المستخدم (إبطالها) — يعيد العدد المُبطَل.
  Future<int> resetDevices(String userId);

  /// م192/د — عيادات المستخدم للحوار: {clinics, active_clinics, max_clinics,
  /// extra_storage_mb, readonly} من admin_get_clinics (قراءة خالصة).
  Future<UserClinics> getClinics(String userId);

  /// م192/د — تغيير العيادات النشطة (الباقي قراءةً فقط في التطبيق — لا حذف).
  /// قائمة فارغة تمسح الاختيار. تُدقَّق في admin_audit باسم active_clinics_set.
  Future<void> setActiveClinics(String userId, List<String> clinics);

  /// م192/د — المساحة الإضافية فوق الخطة (بالميغابايت). صفر يزيلها.
  /// تعيش في limits_override فتنجو من كل تغيير خطة.
  Future<void> setExtraStorage(String userId, int extraMb);

  /// م194 — حالة الجلسة: الحقبة الحالية ووقت آخر إبطال وقائمة الأجهزة مع
  /// علامة «التقط الإبطال» لكلٍّ منها (شارة اللوحة).
  Future<SessionState> sessionState(String userId);

  /// م197 — قراءة حقيقة المساحة (المبلَّغ مقابل إعادة عدّ الصفوف).
  Future<StorageTruth> storageTruth(String userId);

  /// م203 — حسابات نظام الموظفين لحسابٍ ما (بلا أي سرّ).
  Future<List<StaffAccount>> listStaff(String userId);

  /// م203 — إعادةُ تعيين سرِّ حسابِ موظف. **البصمةُ تُحسب في اللوحة**
  /// ويستلمها الخادم جاهزةً — فلا كلمةَ مرورٍ صريحة تسافر ولا تُخزَّن.
  /// أحدهما على الأقل مطلوب.
  Future<Map<String, Object?>> resetStaffSecret(
    String userId,
    String staffId, {
    String? passwordHash,
    String? recoveryHash,
  });

  /// م197 — إعادة حساب مساحة الحساب من صفوفه وتثبيتها. لا تلمس أي ملف
  /// ولا صورة — عدٌّ فقط.
  Future<StorageTruth> storageRecount(String userId);

  /// المرحلة هـ: إشعار غني لمستخدمٍ واحد — العنوان/النص/النوع + حقول اختيارية
  /// (صورة، زر إجراء بعنوان ورابط) تُحزَّم في p_data على الخادم.
  Future<void> sendNotification(
    String userId,
    String title,
    String body,
    String kind, {
    String? imageUrl,
    String? actionLabel,
    String? actionUrl,
  });

  /// المرحلة هـ: بثٌّ جماعي لكل المستخدمين — يعيد عدد المستلمين.
  Future<int> broadcastNotification(
    String title,
    String body,
    String kind, {
    String? imageUrl,
    String? actionLabel,
    String? actionUrl,
  });

  /// عمليتا مفتاح الخدمة — عبر دالة الحافة admin-user-op حصراً.
  Future<void> hardLogout(String userId);
  Future<void> deleteAccount(String userId);
}

/// A directory page does not wait for a scan of the clinic archive.
abstract interface class DirectoryApi {
  Future<UsersPage> directory({required int limit, required int offset});
}

/// التنفيذ الحقيقي فوق supabase_flutter.
class SupabaseAdminApi implements AdminApi, DirectoryApi {
  SupabaseAdminApi(this._client);
  final SupabaseClient _client;

  Stream<String?> get sessionActors => _client.auth.onAuthStateChange
      .map((change) => change.session?.user.id)
      .distinct();
  String? get actor => _client.auth.currentUser?.id;

  // Only repeat a read, and only for the same user. GoTrue coalesces
  // concurrent refreshes. A change of role never authorizes another attempt.
  Future<T> _read<T>(Future<T> Function() call) => _guard(() async {
    final before = _client.auth.currentSession;
    if (before == null) {
      throw const AdminApiException('انتهت الجلسة. سجّل الدخول مجددًا.');
    }
    late T value;
    try {
      value = await call();
    } on PostgrestException catch (e) {
      final denied =
          e.code == '42501' &&
          e.message.contains('permission denied for function');
      if (!denied && e.code != 'PGRST301' && e.code != 'PGRST303') rethrow;
      if (_client.auth.currentSession?.accessToken == before.accessToken) {
        await _client.auth.refreshSession();
      }
      if (_client.auth.currentUser?.id != before.user.id) {
        throw const AdminApiException(
          'تغيّرت جلسة الإدارة. سجّل الدخول مجددًا.',
        );
      }
      value = await call();
    }
    if (_client.auth.currentUser?.id != before.user.id) {
      throw const AdminApiException('تغيّرت جلسة الإدارة.');
    }
    return value;
  });

  @override
  bool get hasSession => _client.auth.currentSession != null;

  @override
  String get sessionEmail => _client.auth.currentUser?.email ?? '';

  @override
  Future<void> signIn(String email, String password) async {
    try {
      await _client.auth.signInWithPassword(email: email, password: password);
    } on AuthException catch (e) {
      // رسائل GoTrue إنجليزية تقنية — تُترجم لأشهر حالتين.
      final msg = switch (e.code) {
        'invalid_credentials' => 'بيانات الدخول غير صحيحة.',
        'email_not_confirmed' => 'البريد لم يُؤكَّد بعد.',
        _ => 'تعذّر الدخول: ${e.message}',
      };
      throw AdminApiException(msg);
    }
  }

  @override
  Future<void> signOut() => _client.auth.signOut();

  @override
  Future<bool> isAdmin() async {
    final res = await _read(() => _client.rpc<Object?>('is_admin'));
    return res == true;
  }

  @override
  Future<DashboardData> loadDashboard() async {
    // ١) المسار الكامل: دالة الحافة (لقطة SQL + قسم R2).
    try {
      final res = await _client.functions.invoke(
        'admin-monitor',
        method: HttpMethod.get,
      );
      final data = res.data;
      if (data is Map) {
        return DashboardData(
          snap: MonitorSnapshot.fromJson(data.cast<String, dynamic>()),
          loadedAt: DateTime.now(),
        );
      }
      throw AdminApiException('ردّ غير متوقع من admin-monitor: $data');
    } on FunctionException catch (e) {
      if (e.status == 403) {
        throw const AdminApiException('هذا الحساب ليس عضو إدارة (admins).');
      }
      // تعذّر الحافة لأي سبب آخر ⇒ السقوط الرشيق إلى RPC مباشرة.
    } on AdminApiException {
      rethrow;
    } catch (_) {
      // انقطاع/مهلة — نجرّب المسار الاحتياطي قبل إعلان الفشل.
    }

    // ٢) الاحتياطي: RPC مباشرة — كل الأرقام عدا قسم R2 الخارجي.
    final res = await _read(
      () => _client.rpc<Object?>('admin_monitor_snapshot'),
    );
    return DashboardData(
      snap: MonitorSnapshot.fromJson(
        (res as Map).cast<String, dynamic>(),
        fromFallback: true,
      ),
      loadedAt: DateTime.now(),
    );
  }

  // ── المرحلة ٢ ────────────────────────────────────────────────────────────

  @override
  Future<UsersPage> directory({required int limit, required int offset}) async {
    final res = await _read(
      () => _client.rpc<Object?>(
        'admin_panel_directory',
        params: {'p_limit': limit, 'p_offset': offset},
      ),
    );
    return UsersPage.fromJson((res as Map).cast<String, dynamic>());
  }

  @override
  Future<UsersPage> listUsers({int limit = 100, int offset = 0}) async {
    final res = await _read(
      () => _client.rpc<Object?>(
        'admin_users_page',
        params: {'p_limit': limit, 'p_offset': offset},
      ),
    );
    return UsersPage.fromJson((res as Map).cast<String, dynamic>());
  }

  @override
  Future<List<PlanRow>> listPlans() async {
    final res = await _read(() => _client.rpc<Object?>('admin_list_plans'));
    return [
      for (final p in (res as List? ?? const []))
        if (p is Map) PlanRow.fromJson(p.cast<String, dynamic>()),
    ];
  }

  @override
  Future<List<StorageRow>> listStorage() async {
    final res = await _guard(
      () => _client.rpc<Object?>(
        'admin_storage_page',
        params: {'p_limit': 500, 'p_offset': 0},
      ),
    );
    final rows = (res as Map)['rows'] as List? ?? const [];
    return [
      for (final r in rows)
        if (r is Map) StorageRow.fromJson(r.cast<String, dynamic>()),
    ];
  }

  @override
  Future<UserRow> userRow(String userId) async {
    final res = await _guard(
      () => _client.rpc<Object?>('admin_user_row', params: {'p_user': userId}),
    );
    return UserRow.fromJson((res as Map).cast<String, dynamic>());
  }

  @override
  Future<CodesPage> listCodes({String? status, int limit = 200}) async {
    final res = await _guard(
      () => _client.rpc<Object?>(
        'admin_codes_page',
        params: {'p_limit': limit, 'p_offset': 0, 'p_status': status},
      ),
    );
    return CodesPage.fromJson((res as Map).cast<String, dynamic>());
  }

  @override
  Future<List<String>> generateCodes(GenerateCodesRequest req) async {
    // admin_generate_codes يعيد SETOF text — قائمة النصوص الظاهرة مرة واحدة.
    final res = await _guard(
      () => _client.rpc<Object?>(
        'admin_generate_codes',
        params: {
          'p_count': req.count,
          'p_plan': req.planCode,
          'p_features': req.features,
          'p_duration_days': req.durationDays,
          'p_starts_at': null,
          'p_expires_at': null,
          'p_note': req.note,
        },
      ),
    );
    return [for (final c in (res as List? ?? const [])) '$c'];
  }

  @override
  Future<void> revokeCode(String codeId) => _guard(
    () => _client.rpc<Object?>(
      'admin_revoke_code',
      params: {'p_code_id': codeId},
    ),
  );

  // ── المرحلة ٧: إدارة الخطط ───────────────────────────────────────────────

  @override
  Future<List<PlanDetail>> plansPage() async {
    final res = await _guard(() => _client.rpc<Object?>('admin_plans_page'));
    return [
      for (final p in (res as List? ?? const []))
        if (p is Map) PlanDetail.fromJson(p.cast<String, dynamic>()),
    ];
  }

  @override
  Future<void> upsertPlan({
    String? id,
    required String code,
    required String name,
    String description = '',
    Map<String, dynamic> features = const {},
    bool isActive = true,
  }) => _guard(
    () => _client.rpc<Object?>(
      'admin_upsert_plan',
      params: {
        'p_id': id,
        'p_code': code,
        'p_name': name,
        'p_description': description,
        'p_features': features,
        'p_is_active': isActive,
      },
    ),
  );

  @override
  Future<PlanDetail> copyPlan(String id, {String? code, String? name}) async {
    final res = await _guard(
      () => _client.rpc<Object?>(
        'admin_copy_plan',
        params: {'p_id': id, 'p_code': code, 'p_name': name},
      ),
    );
    return PlanDetail.fromJson((res as Map).cast<String, dynamic>());
  }

  @override
  Future<void> deletePlan(String id) => _guard(
    () => _client.rpc<Object?>('admin_delete_plan', params: {'p_id': id}),
  );

  @override
  Future<RenewResult> renewSubscription(
    String userId, {
    required int days,
    String? plan,
    bool fromNow = false,
  }) async {
    final res = await _guard(
      () => _client.rpc<Object?>(
        // م195 — الغلاف المطهِّر: يجدّد ثم يعيد الحدود من الخطة (فلا يبقى
        // حدٌّ إداريٌّ عالق يُفشِل أثر التجديد — بلاغ المالك).
        'admin_renew_and_reset',
        params: {
          'p_user': userId,
          'p_days': days,
          'p_plan': plan,
          'p_from_now': fromNow,
        },
      ),
    );
    return RenewResult.fromJson((res as Map).cast<String, dynamic>());
  }

  @override
  Future<AuditPage> auditPage({
    String? action,
    String? search,
    int limit = 50,
    int offset = 0,
  }) async {
    final res = await _guard(
      () => _client.rpc<Object?>(
        'admin_audit_page',
        params: {
          'p_action': action,
          'p_search': search,
          'p_limit': limit,
          'p_offset': offset,
        },
      ),
    );
    return AuditPage.fromJson((res as Map).cast<String, dynamic>());
  }

  @override
  Future<SecurityReport> securityAudit() async {
    final res = await _read(() => _client.rpc<Object?>('admin_security_audit'));
    return SecurityReport.fromJson((res as Map).cast<String, dynamic>());
  }

  @override
  Future<SystemConfig> getConfig() async {
    final res = await _read(() => _client.rpc<Object?>('admin_panel_settings'));
    if (res is! Map || res['gate'] is! Map || res['license'] is! Map) {
      throw const AdminApiException(
        'إعدادات الخادم غير مكتملة. أعد تحميلها قبل التعديل.',
      );
    }
    return SystemConfig.fromJson(res.cast<String, dynamic>());
  }

  @override
  Future<SystemConfig> setConfig(String key, Map<String, Object?> patch) async {
    final actor = _client.auth.currentUser?.id;
    if (actor == null) throw const AdminApiException('سجّل الدخول مجددًا.');
    // Never retry a mutation on a lost response.
    await _guard(
      () => _client.rpc<Object?>(
        'admin_set_config',
        params: {'p_key': key, 'p_value': patch},
      ),
    );
    if (_client.auth.currentUser?.id != actor) {
      throw const AdminApiException('تغيّرت جلسة الإدارة. تحقّق من الإعدادات.');
    }
    final saved = await getConfig();
    if ((key == 'license' &&
            patch.containsKey('grace_days') &&
            saved.graceDays != patch['grace_days']) ||
        (key == 'gate' &&
            patch.containsKey('grace_write_days') &&
            saved.writeGraceDays != patch['grace_write_days'])) {
      throw const AdminApiException(
        'المدة المحفوظة مختلفة. حدّث الإعدادات وتحقّق منها.',
      );
    }
    return saved;
  }

  @override
  Future<List<DeviceRow>> userDevices(String userId) async {
    final res = await _guard(
      () => _client.rpc<Object?>(
        'admin_user_devices',
        params: {'p_user': userId},
      ),
    );
    return [
      for (final d in (res as List? ?? const []))
        if (d is Map) DeviceRow.fromJson(d.cast<String, dynamic>()),
    ];
  }

  @override
  Future<List<LogRow>> userAudit(String userId) async {
    final res = await _guard(
      () => _client.rpc<Object?>(
        'admin_user_audit',
        params: {'p_user': userId, 'p_limit': 50},
      ),
    );
    return [
      for (final r in (res as List? ?? const []))
        if (r is Map) LogRow.fromAudit(r.cast<String, dynamic>()),
    ];
  }

  @override
  Future<List<LogRow>> userActivity(String userId) async {
    final res = await _guard(
      () => _client.rpc<Object?>(
        'admin_user_activity',
        params: {'p_user': userId, 'p_limit': 50},
      ),
    );
    return [
      for (final r in (res as List? ?? const []))
        if (r is Map) LogRow.fromActivity(r.cast<String, dynamic>()),
    ];
  }

  @override
  Future<void> setStatus(String userId, String status) => _guard(
    () => _client.rpc<Object?>(
      'admin_set_status',
      params: {'p_user': userId, 'p_status': status},
    ),
  );

  @override
  Future<void> setExpiry(String userId, DateTime expiresAt) => _guard(
    () => _client.rpc<Object?>(
      'admin_set_expiry',
      params: {
        'p_user': userId,
        'p_expires_at': expiresAt.toUtc().toIso8601String(),
      },
    ),
  );

  @override
  Future<void> setPlan(String userId, String planCode) => _guard(
    () => _client.rpc<Object?>(
      'admin_set_plan',
      params: {'p_user': userId, 'p_plan': planCode},
    ),
  );

  @override
  Future<void> setFeatures(String userId, Map<String, dynamic> features) =>
      _guard(
        () => _client.rpc<Object?>(
          'admin_set_features',
          params: {'p_user': userId, 'p_features': features},
        ),
      );

  @override
  Future<void> setStorageQuota(String userId, int? bytes) => _guard(
    () => _client.rpc<Object?>(
      'admin_set_storage_quota',
      params: {'p_user': userId, 'p_bytes': bytes},
    ),
  );

  @override
  Future<void> resetLicense(String userId) => _guard(
    () =>
        _client.rpc<Object?>('admin_reset_license', params: {'p_user': userId}),
  );

  @override
  Future<void> transferLicense(String fromUser, String toUser) => _guard(
    () => _client.rpc<Object?>(
      'admin_transfer_license',
      params: {'p_from_user': fromUser, 'p_to_user': toUser},
    ),
  );

  @override
  Future<void> revokeDevice(String deviceRowId) => _guard(
    () => _client.rpc<Object?>(
      'admin_revoke_device',
      params: {'p_device_id': deviceRowId},
    ),
  );

  @override
  Future<int> resetDevices(String userId) async {
    final res = await _guard(
      () => _client.rpc<Object?>(
        'admin_reset_devices',
        params: {'p_user': userId},
      ),
    );
    return int.tryParse('$res') ?? 0;
  }

  @override
  Future<UserClinics> getClinics(String userId) async {
    final res = await _guard(
      () =>
          _client.rpc<Object?>('admin_get_clinics', params: {'p_user': userId}),
    );
    return UserClinics.fromJson(res is Map ? res : const {});
  }

  @override
  Future<void> setActiveClinics(String userId, List<String> clinics) => _guard(
    () => _client.rpc<Object?>(
      'admin_set_active_clinics',
      params: {'p_user': userId, 'p_clinics': clinics},
    ),
  );

  @override
  Future<void> setExtraStorage(String userId, int extraMb) => _guard(
    () => _client.rpc<Object?>(
      'admin_set_extra_storage',
      params: {'p_user': userId, 'p_extra_mb': extraMb},
    ),
  );

  @override
  Future<SessionState> sessionState(String userId) async {
    final res = await _guard(
      () => _client.rpc<Object?>(
        'admin_session_state',
        params: {'p_user': userId},
      ),
    );
    return SessionState.fromJson(res is Map ? res : const {});
  }

  @override
  Future<StorageTruth> storageTruth(String userId) async {
    final res = await _guard(
      () => _client.rpc<Object?>(
        'admin_storage_truth',
        params: {'p_user': userId},
      ),
    );
    return StorageTruth.fromJson(res is Map ? res : const {});
  }

  @override
  Future<StorageTruth> storageRecount(String userId) async {
    await _guard(
      () => _client.rpc<Object?>(
        'admin_storage_recount',
        params: {'p_user': userId},
      ),
    );
    // نعيد القراءة بعد التثبيت فتُظهر البطاقة الرقمين متطابقين.
    return storageTruth(userId);
  }

  @override
  Future<List<StaffAccount>> listStaff(String userId) async {
    final res = await _guard(
      () =>
          _client.rpc<Object?>('admin_list_staff', params: {'p_user': userId}),
    );
    if (res is! List) return const [];
    return [
      for (final e in res)
        if (e is Map) StaffAccount.fromJson(e),
    ];
  }

  @override
  Future<Map<String, Object?>> resetStaffSecret(
    String userId,
    String staffId, {
    String? passwordHash,
    String? recoveryHash,
  }) async {
    final res = await _guard(
      () => _client.rpc<Object?>(
        'admin_reset_staff_secret',
        params: {
          'p_user': userId,
          'p_staff_id': staffId,
          'p_hash': passwordHash,
          'p_recovery': recoveryHash,
        },
      ),
    );
    return res is Map ? res.cast<String, Object?>() : const {};
  }

  /// يبني كائن p_data من الحقول الاختيارية غير الفارغة فقط (يُهمل الفارغ).
  Map<String, Object?> _notifyData({
    String? imageUrl,
    String? actionLabel,
    String? actionUrl,
  }) {
    final data = <String, Object?>{};
    if (imageUrl != null && imageUrl.trim().isNotEmpty) {
      data['image_url'] = imageUrl.trim();
    }
    if (actionLabel != null && actionLabel.trim().isNotEmpty) {
      data['action_label'] = actionLabel.trim();
    }
    if (actionUrl != null && actionUrl.trim().isNotEmpty) {
      data['action_url'] = actionUrl.trim();
    }
    return data;
  }

  @override
  Future<void> sendNotification(
    String userId,
    String title,
    String body,
    String kind, {
    String? imageUrl,
    String? actionLabel,
    String? actionUrl,
  }) => _guard(
    () => _client.rpc<Object?>(
      'admin_send_notification',
      params: {
        'p_user': userId,
        'p_title': title,
        'p_body': body,
        'p_kind': kind,
        'p_data': _notifyData(
          imageUrl: imageUrl,
          actionLabel: actionLabel,
          actionUrl: actionUrl,
        ),
      },
    ),
  );

  @override
  Future<int> broadcastNotification(
    String title,
    String body,
    String kind, {
    String? imageUrl,
    String? actionLabel,
    String? actionUrl,
  }) async {
    final res = await _guard(
      () => _client.rpc<Object?>(
        'admin_broadcast_notification',
        params: {
          'p_title': title,
          'p_body': body,
          'p_kind': kind,
          'p_data': _notifyData(
            imageUrl: imageUrl,
            actionLabel: actionLabel,
            actionUrl: actionUrl,
          ),
        },
      ),
    );
    return int.tryParse('$res') ?? 0;
  }

  @override
  Future<void> hardLogout(String userId) async {
    // م195 — **الترتيب انقلب عن قصد.** كان: دالة الحافة أولاً ثم رفع
    // الحقبة — ودالة الحافة معطوبة على الإنتاج (`invalid JWT: token is
    // malformed`، لقطة المالك) فيقتل استثناؤها السطر التالي، فلا يحدث
    // شيء أصلاً. الآن:
    //   ١) SQL خالص (admin_force_logout): يرفع حقبة الجلسة ويُبطل كل
    //      صفوف الأجهزة. **هذا هو المسار الفعّال** — يعمل بلا دالة حافة،
    //      وكل جهاز يخرج عند أول verify_license ولو كان أوفلاين الآن.
    //   ٢) دالة الحافة بعده **كأفضل جهد** لإبطال رموز التحديث فوراً؛
    //      فشلُها لا يُسقط العملية ولا يخفي نجاح الخطوة الأولى.
    await _guard(
      () => _client.rpc<Object?>(
        'admin_force_logout',
        params: {'p_user': userId},
      ),
    );
    try {
      await _userOp('hard_logout', userId);
    } catch (_) {
      // دالة الحافة معطوبة/غير مهيأة — الإبطال سرى بالحقبة على أي حال.
    }
  }

  @override
  Future<void> deleteAccount(String userId) =>
      _userOp('delete_account', userId);

  /// نداء admin-user-op — العمليتان اللتان تحتاجان Auth admin API.
  Future<void> _userOp(String op, String userId) async {
    try {
      final res = await _client.functions.invoke(
        'admin-user-op',
        body: {'op': op, 'user_id': userId},
      );
      final data = res.data;
      if (data is Map && data['ok'] == true) return;
      throw AdminApiException('فشل $op: $data');
    } on FunctionException catch (e) {
      final msg = e.details is Map ? (e.details as Map)['error'] : e.details;
      throw AdminApiException('فشل $op: ${msg ?? e.status}');
    }
  }

  /// تغليف موحد: يترجم أخطاء PostgREST الشائعة لرسائل عربية مفهومة.
  Future<T> _guard<T>(Future<T> Function() call) async {
    final token = _client.auth.currentSession?.accessToken;
    try {
      return await call();
    } on PostgrestException catch (e) {
      if (e.code == 'PT401' && e.message == 'session_expired') {
        // A delayed denial must not clear a newer login, even for the same user.
        if (token != null && _client.auth.currentSession?.accessToken == token) {
          try {
            await _client.auth.signOut(scope: SignOutScope.local);
          } on AuthException {
            // The server has already closed this session.
          }
        }
        throw const AdminApiException('انتهت جلسة الإدارة. سجّل الدخول مجددًا.');
      }
      if (e.code == '42501' &&
              e.message.contains('permission denied for function') ||
          e.code == 'PGRST301' ||
          e.code == 'PGRST303') {
        throw const AdminApiException(
          'تعذّر تأكيد جلسة الإدارة. سجّل الدخول مجددًا.',
        );
      }
      if (e.code == '57014') {
        throw const AdminApiException(
          'استغرق الطلب وقتًا طويلًا. أعد المحاولة.',
        );
      }
      if (e.code == 'PGRST202' ||
          e.message.contains('Could not find the function')) {
        throw const AdminApiException(
          'دوال نظام التراخيص غير موجودة على الخادم — راجع حالة الهجرات.',
          schemaMissing: true,
        );
      }
      if (e.message.contains('admin privilege')) {
        throw const AdminApiException('هذا الحساب ليس عضو إدارة (admins).');
      }
      // رموز أخطاء الخطط المتفق عليها مع 0054 — رسائل عربية جاهزة.
      const planErrors = {
        'plan_bad_code':
            'رمز الخطة: حروف إنجليزية صغيرة وأرقام و«_» فقط '
            '(من حرفين إلى 32).',
        'plan_bad_name': 'اسم الخطة مطلوب (حتى 60 حرفاً).',
        'plan_bad_features': 'المزايا يجب أن تكون كائن JSON.',
        'plan_bad_limit': 'حدود التخزين/العيادات/الأجهزة أرقام غير سالبة فقط.',
        'plan_not_found': 'الخطة غير موجودة — حدّث القائمة.',
        'plan_code_exists': 'رمز الخطة مستخدم من قبل — اختر رمزاً آخر.',
        'plan_protected':
            'خطة «trial» محمية: لا حذف ولا تغيير رمزها '
            '(يمكن تعديل مزاياها أو ضبط التجريبية من الإعدادات).',
        'plan_in_use':
            'لا يمكن الحذف: على الخطة مشتركون أو أكواد — '
            'عطّلها بدلاً من الحذف.',
        'plan_inactive': 'الخطة معطَّلة — فعّلها من تبويب الخطط أولاً.',
        // المرحلة ٨ — رموز التجديد الذرّي (0055).
        'renew_bad_days': 'مدة التجديد بين يوم واحد و3650 يوماً.',
        'renew_nothing': 'لا شيء للتنفيذ: حدد مدةً أو خطةً جديدة.',
        'renew_user_not_found': 'المستخدم غير موجود — حدّث القائمة.',
        // م350 — admin_user_row.
        'user_not_found': 'المستخدم غير موجود — حدّث القائمة.',
        'renew_banned':
            'الحساب محظور — فُكّ الحظر من قسم الحالة أولاً '
            'ثم جدّد.',
        'renew_frozen':
            'الحساب مجمَّد — ألغِ التجميد من قسم الحالة أولاً '
            'ثم جدّد.',
      };
      for (final pe in planErrors.entries) {
        if (e.message.contains(pe.key)) throw AdminApiException(pe.value);
      }
      throw AdminApiException('خطأ من الخادم: ${e.message}');
    } on AuthException {
      throw const AdminApiException('تعذّر تجديد الجلسة. أعد تسجيل الدخول.');
    } on AdminApiException {
      rethrow;
    } catch (_) {
      throw const AdminApiException(
        'تعذّر إتمام الطلب. تحقّق من الاتصال وحدّث البيانات.',
      );
    }
  }
}
