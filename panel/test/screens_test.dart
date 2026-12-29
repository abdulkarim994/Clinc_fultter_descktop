/// اختبارات شاشات اللوحة — بخادم مزيّف (نفس فلسفة «الوضع المحلي» في تطبيق
/// العيادة): كل حالات الواجهة تُختبر بلا شبكة ولا سوبابيس.
library;

import 'package:control_panel/admin_api.dart';
import 'package:control_panel/brand.dart';
import 'package:control_panel/dashboard_screen.dart';
import 'package:control_panel/login_screen.dart';
import 'package:control_panel/user_models.dart';
import 'package:control_panel/stats_models.dart';
import 'package:control_panel/storage_models.dart';
import 'package:control_panel/audit_models.dart';
import 'package:control_panel/code_models.dart';
import 'package:control_panel/config_models.dart';
import 'package:control_panel/plan_models.dart';
import 'package:control_panel/security_models.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// خادم مزيّف قابل للبرمجة لكل سيناريو.
class FakeApi implements AdminApi {
  FakeApi({
    this.admin = true,
    this.schemaMissing = false,
    this.failLogin = false,
  });

  bool admin;
  bool schemaMissing;
  bool failLogin;
  bool signedIn = false;
  String lastEmail = '';

  @override
  bool get hasSession => signedIn;

  @override
  String get sessionEmail => lastEmail.isEmpty ? 'admin@test.ly' : lastEmail;

  @override
  Future<void> signIn(String email, String password) async {
    if (failLogin) throw const AdminApiException('بيانات الدخول غير صحيحة.');
    signedIn = true;
    lastEmail = email;
  }

  @override
  Future<void> signOut() async => signedIn = false;

  @override
  Future<bool> isAdmin() async {
    if (schemaMissing) {
      throw const AdminApiException('المخطط غير مطبق', schemaMissing: true);
    }
    return admin;
  }

  @override
  Future<DashboardData> loadDashboard() async => DashboardData(
    snap: MonitorSnapshot.fromJson({
      'users': {
        'total': 4,
        'active_now': 2,
        'new_today': 1,
        'new_week': 4,
        'new_month': 4,
        'banned': 0,
        'frozen': 0,
        'expiring_soon': 0,
      },
      'subscriptions': {'active': 4, 'trial': 0, 'expired': 0},
      'db': {'size_bytes': 28314771, 'limit_bytes': 524288000},
      'supabase_storage': {
        'used_bytes': 0,
        'objects': 0,
        'limit_bytes': 5368709120,
      },
      'storage_totals': {'used_bytes': 1048576, 'file_count': 55},
      // بلا قسم r2 — حالة «غير مربوط» الافتراضية في الاختبارات.
    }),
    loadedAt: DateTime(2026, 8, 5, 12),
  );

  // ── واجهة المرحلة ٢ — سجلّ نداءات للفحص + بيانات مزيفة ──
  final calls = <String>[];

  /// م350 — ما يعيده الخادمُ المزيّف لـ`userRow` بعد عملية (null ⇒ الصفُّ
  /// الافتراضي). يُثبت الفحصُ أن الورقةَ تقرأ **الخادمَ** بعد النجاح.
  UserRow? refreshed;
  bool failUserRow = false;

  @override
  Future<UserRow> userRow(String userId) async {
    calls.add('userRow:$userId');
    if (failUserRow) throw const AdminApiException('تعذّر الجلب');
    return refreshed ?? fakeUser(id: userId);
  }

  UserRow fakeUser({String id = 'u1', String status = 'active'}) =>
      UserRow.fromJson({
        'user_id': id,
        'email': '$id@clinic.ly',
        'full_name': 'مستخدم $id',
        'created_at': '2026-07-31T10:00:00Z',
        'presence': {
          'last_login': '2026-08-05T08:00:00Z',
          'last_seen': '2026-08-05T09:00:00Z',
          'last_ip': '10.0.0.1',
          'app_version': '1.0.133',
          'platform': 'android',
        },
        'subscription': {
          'status': status,
          'plan_code': 'basic',
          'expires_at': '2099-12-31T00:00:00Z',
          'trial': false,
          'features': {
            'max_clinics': 1,
            'max_devices': 2,
            'storage_mb': 1024,
            'allow_xray': true,
          },
          'session_epoch': 0,
        },
        'storage': {
          'used_bytes': 1048576,
          'quota_bytes': null,
          'file_count': 5,
        },
        'device_count': 1,
        'counts': {'clinics': 2, 'patients': 40, 'xrays': 5},
      });

  // ── المرحلة ٤: الأكواد ──
  final List<CodeRow> codesStore = [
    CodeRow.fromJson({
      'id': 'c1',
      'code_prefix': 'DENT-AAAA',
      'status': 'unused',
      'plan_code': 'basic',
      'duration_days': 365,
      'features': {},
      'note': 'دفعة تجربة',
      'created_at': '2026-08-05T10:00:00Z',
    }),
    CodeRow.fromJson({
      'id': 'c2',
      'code_prefix': 'DENT-BBBB',
      'status': 'used',
      'plan_code': 'pro',
      'duration_days': 30,
      'features': {},
      'bound_email': 'user@clinic.ly',
      'used_at': '2026-08-04T09:00:00Z',
      'created_at': '2026-08-03T10:00:00Z',
    }),
  ];

  // ── المرحلة ٦: الإعدادات (حالة قابلة للتغيير للفحص) ──
  Map<String, dynamic> configJson = {
    'gate': {'enforce': false},
    'trial': {'enabled': true, 'days': 14},
    'license': {'grace_days': 7},
    'r2': {'account_id': 'acc', 'api_token': 'tok'},
    'app_update': {
      'enabled': false,
      'version': '1.0.0',
      'url': 'https://x/apk',
      'notes': 'أول إصدار',
    },
  };

  // ── المرحلة ١٠: التقرير الأمني — قابل للبرمجة (كل الفحوص خضراء افتراضاً) ──
  bool secEnforce = true;
  int secGated = 2;

  @override
  Future<SecurityReport> securityAudit() async {
    calls.add('securityAudit');
    return SecurityReport.fromJson({
      'checks': const [
        {'key': 'rls_all_tables', 'ok': true, 'detail': '0 جدول بلا RLS'},
        {'key': 'definer_search_path', 'ok': true, 'detail': '0 دالة'},
        {'key': 'audit_append_only', 'ok': true, 'detail': 'إلحاق فقط'},
        {'key': 'codes_hashed', 'ok': true, 'detail': 'SHA-256'},
        {'key': 'activate_rate_limited', 'ok': true, 'detail': '٨/ساعة'},
        {'key': 'admins_present', 'ok': true, 'detail': '3 حساب'},
        {'key': 'offline_grace', 'ok': true, 'detail': '1 يوم'},
      ],
      'posture': {
        'enforce': secEnforce,
        'trial_enabled': false,
        'grace_days': 1,
        'admins': 3,
        'gated_users': secGated,
        'rate_limit_rows': 3,
        // المرحلة «و»: أعلام فرعية + أعداد المتأثّرين.
        'enforce_storage': false,
        'enforce_clinics': false,
        'enforce_devices': false,
        'storage_over_users': 0,
        'clinics_over_users': 1,
        'devices_over_users': 4,
      },
    });
  }

  @override
  Future<SystemConfig> getConfig() async {
    calls.add('getConfig');
    return SystemConfig.fromJson(configJson);
  }

  @override
  Future<SystemConfig> setConfig(String key, Map<String, Object?> patch) async {
    calls.add(
      'setConfig:$key:${patch.entries.map((e) => "${e.key}=${e.value}").join(",")}',
    );
    // دمج تصحيحي كالخادم.
    final cur = (configJson[key] as Map?)?.cast<String, dynamic>() ?? {};
    configJson[key] = {...cur, ...patch};
    return SystemConfig.fromJson(configJson);
  }

  @override
  Future<CodesPage> listCodes({String? status, int limit = 200}) async {
    calls.add('listCodes:${status ?? 'all'}');
    final rows = status == null
        ? codesStore
        : [
            for (final c in codesStore)
              if (c.status == status) c,
          ];
    return CodesPage(total: rows.length, rows: rows);
  }

  @override
  Future<List<String>> generateCodes(GenerateCodesRequest req) async {
    calls.add('generateCodes:${req.count}:${req.planCode}:${req.durationDays}');
    return [for (var i = 0; i < req.count; i++) 'DENT-GEN$i-XXXX-YYYY'];
  }

  @override
  Future<void> revokeCode(String codeId) async {
    calls.add('revokeCode:$codeId');
  }

  @override
  Future<List<StorageRow>> listStorage() async {
    calls.add('listStorage');
    return [
      StorageRow.fromJson({
        'user_id': 'u1',
        'email': 'u1@clinic.ly',
        'full_name': 'مستخدم u1',
        'plan_code': 'pro',
        'quota_bytes': 10737418240,
        'used_bytes': 9932111020, // ~92.5٪ — مستوى تحذير أحمر
        'file_count': 300,
        'measured_at': '2026-08-05T10:00:00Z',
        'daily_rate': 104857600, // 100 م.ب/يوم
        'days_to_full': 7,
        'history': [
          {'day': '2026-08-01', 'used': 9500000000},
          {'day': '2026-08-05', 'used': 9932111020},
        ],
      }),
      StorageRow.fromJson({
        'user_id': 'u2',
        'email': 'u2@clinic.ly',
        'full_name': 'مستخدم u2',
        'plan_code': 'basic',
        'quota_bytes': 1073741824,
        'used_bytes': 5733053,
        'file_count': 37,
        'measured_at': null, // لم يبلّغ بعد
        'daily_rate': 0,
        'days_to_full': null,
        'history': [],
      }),
    ];
  }

  @override
  Future<UsersPage> listUsers({int limit = 100, int offset = 0}) async {
    calls.add('listUsers');
    return UsersPage(
      total: 2,
      limit: limit,
      offset: offset,
      rows: [
        fakeUser(id: 'u1'),
        fakeUser(id: 'u2', status: 'frozen'),
      ],
    );
  }

  @override
  Future<List<PlanRow>> listPlans() async {
    calls.add('listPlans');
    return [
      PlanRow.fromJson({
        'code': 'basic',
        'name': 'Basic',
        'description': '',
        'features': {'max_clinics': 1, 'max_devices': 2, 'storage_mb': 1024},
      }),
      PlanRow.fromJson({
        'code': 'pro',
        'name': 'Pro',
        'description': '',
        'features': {'max_clinics': 5, 'max_devices': 5, 'storage_mb': 10240},
      }),
    ];
  }

  // ── المرحلة ٧: مخزن خطط قابل للتعديل يحاكي سلوك 0054 ──
  /// p1 «trial»: محمية ومستعملة · p2 «basic»: مستعملة ونشطة ·
  /// p3 «old»: حرة ومعطَّلة — الوحيدة القابلة للحذف.
  List<Map<String, dynamic>> planStore = [
    {
      'id': 'p1',
      'code': 'trial',
      'name': 'Trial',
      'description': 'تجريبية',
      'features': {
        'storage_mb': 200,
        'max_clinics': 1,
        'max_devices': 1,
        'allow_xray': true,
      },
      'is_active': true,
      'sort': 0,
      'subscribers': 3,
      'active_subscribers': 1,
      'codes': 2,
      'unused_codes': 1,
    },
    {
      'id': 'p2',
      'code': 'basic',
      'name': 'Basic',
      'description': '',
      'features': {
        'storage_mb': 1024,
        'max_clinics': 1,
        'max_devices': 2,
        'reports': true,
        'lab_module': true,
      },
      'is_active': true,
      'sort': 1,
      'subscribers': 2,
      'active_subscribers': 2,
      'codes': 1,
      'unused_codes': 0,
    },
    {
      'id': 'p3',
      'code': 'old',
      'name': 'خطة قديمة',
      'description': '',
      'features': {'storage_mb': 100},
      'is_active': false,
      'sort': 2,
      'subscribers': 0,
      'active_subscribers': 0,
      'codes': 0,
      'unused_codes': 0,
    },
  ];

  @override
  Future<List<PlanDetail>> plansPage() async {
    calls.add('plansPage');
    return [for (final m in planStore) PlanDetail.fromJson(m)];
  }

  @override
  Future<void> upsertPlan({
    String? id,
    required String code,
    required String name,
    String description = '',
    Map<String, dynamic> features = const {},
    bool isActive = true,
  }) async {
    calls.add('upsertPlan:${id ?? 'new'}:$code:active=$isActive');
    if (id == null) {
      planStore.add({
        'id': 'p${planStore.length + 1}',
        'code': code,
        'name': name,
        'description': description,
        'features': features,
        'is_active': isActive,
        'sort': planStore.length,
        'subscribers': 0,
        'active_subscribers': 0,
        'codes': 0,
        'unused_codes': 0,
      });
    } else {
      final m = planStore.firstWhere((m) => m['id'] == id);
      m['code'] = code;
      m['name'] = name;
      m['description'] = description;
      m['features'] = features;
      m['is_active'] = isActive;
    }
  }

  @override
  Future<PlanDetail> copyPlan(String id, {String? code, String? name}) async {
    calls.add('copyPlan:$id:${code ?? '-'}');
    final src = planStore.firstWhere((m) => m['id'] == id);
    final copy = {
      ...src,
      'id': '${id}_copy',
      'code': code ?? '${src['code']}_copy',
      'name': name ?? '${src['name']} (نسخة)',
      'is_active': false,
      'subscribers': 0,
      'active_subscribers': 0,
      'codes': 0,
      'unused_codes': 0,
    };
    planStore.add(copy);
    return PlanDetail.fromJson(copy);
  }

  @override
  Future<void> deletePlan(String id) async {
    calls.add('deletePlan:$id');
    planStore.removeWhere((m) => m['id'] == id);
  }

  // ── المرحلة ٩: سجل العمليات — مخزن مزيّف مرشَّح ومرقَّم ──
  /// 50 عملية اصطناعية بفئات متنوعة، أحدثها id=50. بعضها بصورة قبل/بعد.
  late final List<AuditEntry> auditStore = [
    for (var i = 50; i >= 1; i--)
      AuditEntry.fromJson({
        'id': i,
        'at': '2026-08-05T${(i % 24).toString().padLeft(2, '0')}:00:00Z',
        'actor_email': i.isEven ? 'admin1@dent.ly' : 'admin2@dent.ly',
        'action': const [
          'set_plan',
          'set_status',
          'set_features',
          'codes_generated',
          'renew',
          'send_notification',
          'delete_account',
        ][i % 7],
        'target_email': 'user$i@clinic.ly',
        'detail': (i % 7) == 4
            ? {
                'days': 90,
                'before': {'status': 'expired'},
                'after': {'status': 'active'},
              }
            : {'note': 'عملية رقم $i'},
      }),
  ];

  @override
  Future<AuditPage> auditPage({
    String? action,
    String? search,
    int limit = 50,
    int offset = 0,
  }) async {
    calls.add('auditPage:${action ?? '-'}:${search ?? '-'}:$limit:$offset');
    var rows = auditStore;
    if (action != null) {
      rows = [
        for (final e in rows)
          if (e.action == action) e,
      ];
    }
    if (search != null && search.isNotEmpty) {
      rows = [
        for (final e in rows)
          if (e.actorEmail.contains(search) || e.targetEmail.contains(search))
            e,
      ];
    }
    final total = rows.length;
    final slice = rows.skip(offset).take(limit).toList();
    return AuditPage(total: total, rows: slice);
  }

  // ── المرحلة ٨: التجديد الذرّي — نتيجة حتمية للاختبارات ──
  @override
  Future<RenewResult> renewSubscription(
    String userId, {
    required int days,
    String? plan,
    bool fromNow = false,
  }) async {
    calls.add('renew:$userId:$days:${plan ?? '-'}:fromNow=$fromNow');
    return RenewResult(
      status: 'active',
      planCode: plan ?? 'basic',
      expiresAt: DateTime.utc(2026, 9, 1).add(Duration(days: days)),
    );
  }

  @override
  Future<List<DeviceRow>> userDevices(String userId) async {
    calls.add('userDevices:$userId');
    return [
      DeviceRow.fromJson({
        'id': 'd1',
        'device_id': 'dev-1',
        'platform': 'android',
        'model': 'Redmi Note 12',
        'brand': 'Xiaomi',
        'os_version': 'Android 14',
        'app_version': '1.0.138',
        'last_seen': '2026-08-05T09:00:00Z',
        'last_sync': '2026-08-05T09:00:00Z',
        'revoked': false,
      }),
      DeviceRow.fromJson({
        'id': 'd2',
        'device_id': 'dev-2',
        'platform': 'android',
        'model': 'Galaxy A54',
        'brand': 'Samsung',
        'os_version': 'Android 13',
        'app_version': '1.0.137',
        'revoked': true,
      }),
    ];
  }

  // م192/د — عيادات المستخدم النشطة والمساحة الإضافية.
  UserClinics clinicsResult = const UserClinics(
    clinics: ['عيادة أ', 'عيادة ب', 'عيادة ج'],
    active: ['عيادة أ'],
    maxClinics: 1,
    extraStorageMb: 0,
    readonly: ['عيادة ب', 'عيادة ج'],
  );
  final activeClinicsCalls = <List<String>>[];
  final extraStorageCalls = <int>[];

  // م194 — حالة الجلسة.
  SessionState sessionStateResult = SessionState(
    epoch: 2,
    bumpedAt: DateTime(2026, 8, 24, 19),
    devices: const [
      SessionDevice(
        deviceId: 'dev-caught',
        platform: 'android',
        lastSeen: null,
        caughtUp: true,
      ),
      SessionDevice(
        deviceId: 'dev-pending',
        platform: 'windows',
        lastSeen: null,
        caughtUp: false,
      ),
    ],
  );

  @override
  Future<SessionState> sessionState(String userId) async => sessionStateResult;

  // م197 — حقيقة المساحة.
  StorageTruth storageTruthResult = const StorageTruth(
    reportedBytes: 724780,
    reportedFiles: 4,
    realBytes: 17786880,
    realFiles: 81,
    exactFiles: 0,
    estimatedFiles: 81,
    quotaBytes: 1048576,
    rowsBytes: 17786880,
    deviceBytes: 724780,
  );
  int recountCalls = 0;

  @override
  Future<StorageTruth> storageTruth(String userId) async => storageTruthResult;

  // م203 — حسابات الموظفين وإعادة تعيين السرّ.
  List<StaffAccount> staffList = const [
    StaffAccount(
      id: 'staff-admin-1',
      username: 'admin',
      name: 'المدير',
      role: 'admin',
      active: true,
      hasRecovery: false,
    ),
    StaffAccount(
      id: 'staff-2',
      username: 'othman',
      name: 'عثمان',
      role: 'staff',
      active: true,
      hasRecovery: false,
    ),
  ];
  final staffResetCalls = <Map<String, Object?>>[];

  @override
  Future<List<StaffAccount>> listStaff(String userId) async => staffList;

  @override
  Future<Map<String, Object?>> resetStaffSecret(
    String userId,
    String staffId, {
    String? passwordHash,
    String? recoveryHash,
  }) async {
    staffResetCalls.add({
      'userId': userId,
      'staffId': staffId,
      'passwordHash': passwordHash,
      'recoveryHash': recoveryHash,
    });
    return {'ok': true, 'staff_id': staffId};
  }

  @override
  Future<StorageTruth> storageRecount(String userId) async {
    recountCalls++;
    storageTruthResult = StorageTruth(
      reportedBytes: storageTruthResult.realBytes,
      reportedFiles: storageTruthResult.realFiles,
      realBytes: storageTruthResult.realBytes,
      realFiles: storageTruthResult.realFiles,
      exactFiles: storageTruthResult.exactFiles,
      estimatedFiles: storageTruthResult.estimatedFiles,
      quotaBytes: storageTruthResult.quotaBytes,
      rowsBytes: storageTruthResult.rowsBytes,
      deviceBytes: storageTruthResult.realBytes,
    );
    return storageTruthResult;
  }

  @override
  Future<UserClinics> getClinics(String userId) async => clinicsResult;

  @override
  Future<void> setActiveClinics(String userId, List<String> clinics) async {
    activeClinicsCalls.add(clinics);
  }

  @override
  Future<void> setExtraStorage(String userId, int extraMb) async {
    extraStorageCalls.add(extraMb);
  }

  @override
  Future<int> resetDevices(String userId) async {
    calls.add('resetDevices:$userId');
    return 1;
  }

  @override
  Future<List<LogRow>> userAudit(String userId) async {
    calls.add('userAudit:$userId');
    return const [];
  }

  @override
  Future<List<LogRow>> userActivity(String userId) async {
    calls.add('userActivity:$userId');
    return const [];
  }

  @override
  Future<void> setStatus(String userId, String status) async {
    calls.add('setStatus:$userId:$status');
  }

  @override
  Future<void> setExpiry(String userId, DateTime expiresAt) async {
    calls.add('setExpiry:$userId');
  }

  @override
  Future<void> setPlan(String userId, String planCode) async {
    calls.add('setPlan:$userId:$planCode');
  }

  @override
  Future<void> setFeatures(String userId, Map<String, dynamic> features) async {
    calls.add('setFeatures:$userId:${features['max_clinics']}');
  }

  @override
  Future<void> setStorageQuota(String userId, int? bytes) async {
    calls.add('setStorageQuota:$userId:$bytes');
  }

  @override
  Future<void> resetLicense(String userId) async {
    calls.add('resetLicense:$userId');
  }

  @override
  Future<void> transferLicense(String fromUser, String toUser) async {
    calls.add('transferLicense:$fromUser:$toUser');
  }

  @override
  Future<void> revokeDevice(String deviceRowId) async {
    calls.add('revokeDevice:$deviceRowId');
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
  }) async {
    final hasImg = imageUrl != null && imageUrl.isNotEmpty;
    final hasLabel = actionLabel != null && actionLabel.isNotEmpty;
    final hasLink = actionUrl != null && actionUrl.isNotEmpty;
    // نسجّل السطر الأساس (كما قبل المرحلة هـ) + سطراً غنياً بأعلام الحقول
    // الاختيارية — الأول يُبقي الاختبارات القديمة خضراء والثاني يفحص الإغناء.
    calls.add('sendNotification:$userId:$kind');
    calls.add(
      'sendNotificationRich:$userId:$kind:img=$hasImg:label=$hasLabel:link=$hasLink',
    );
  }

  @override
  Future<int> broadcastNotification(
    String title,
    String body,
    String kind, {
    String? imageUrl,
    String? actionLabel,
    String? actionUrl,
  }) async {
    final hasImg = imageUrl != null && imageUrl.isNotEmpty;
    calls.add('broadcastNotification:$kind:img=$hasImg');
    return 4;
  }

  @override
  Future<void> hardLogout(String userId) async {
    calls.add('hardLogout:$userId');
  }

  @override
  Future<void> deleteAccount(String userId) async {
    calls.add('deleteAccount:$userId');
  }
}

Widget _app(Widget home) => MaterialApp(
  theme: Brand.theme(),
  builder: (context, child) => Directionality(
    textDirection: TextDirection.rtl,
    child: child ?? const SizedBox.shrink(),
  ),
  home: home,
);

void main() {
  group('شاشة الدخول', () {
    testWidgets('تُبنى RTL وتتحقق من صحة الإدخال قبل النداء', (tester) async {
      final api = FakeApi();
      await tester.pumpWidget(_app(LoginScreen(api: api)));
      expect(find.text('لوحة التحكم'), findsOneWidget);
      expect(
        Directionality.of(tester.element(find.byKey(const Key('login-email')))),
        TextDirection.rtl,
      );

      // بريد ناقص ⇒ رسالة تحقق محلية، ولا نداء للخادم.
      await tester.enterText(find.byKey(const Key('login-email')), 'x');
      await tester.enterText(
        find.byKey(const Key('login-password')),
        'secret12',
      );
      await tester.tap(find.byKey(const Key('login-submit')));
      await tester.pump();
      expect(find.byKey(const Key('login-error')), findsOneWidget);
      expect(api.signedIn, isFalse);
    });

    testWidgets('فشل الدخول يعرض رسالة الخادم العربية', (tester) async {
      final api = FakeApi(failLogin: true);
      await tester.pumpWidget(_app(LoginScreen(api: api)));
      await tester.enterText(find.byKey(const Key('login-email')), 'a@b.ly');
      await tester.enterText(
        find.byKey(const Key('login-password')),
        'secret12',
      );
      await tester.tap(find.byKey(const Key('login-submit')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('بيانات الدخول غير صحيحة.'), findsOneWidget);
    });

    testWidgets('نجاح الدخول ينتقل إلى اللوحة ويحمّل العدّادات', (
      tester,
    ) async {
      final api = FakeApi();
      await tester.pumpWidget(_app(LoginScreen(api: api)));
      await tester.enterText(
        find.byKey(const Key('login-email')),
        'admin@test.ly',
      );
      await tester.enterText(
        find.byKey(const Key('login-password')),
        'secret12',
      );
      await tester.tap(find.byKey(const Key('login-submit')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const Key('dash-list')), findsOneWidget);
      expect(find.byKey(const Key('nav-users')), findsOneWidget);
    });
  });

  group('لوحة المعلومات', () {
    testWidgets('تعرض العدّادات الاثني عشر وشريط حصة القاعدة', (tester) async {
      await tester.pumpWidget(_app(DashboardScreen(api: FakeApi())));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      // بطاقات النظرة العامة والاشتراكات.
      for (final label in [
        'المستخدمون',
        'نشطون الآن',
        'جدد اليوم',
        'جدد (٧ أيام)',
        'جدد (٣٠ يوماً)',
        'نشطة',
        'تجريبية',
        'منتهية',
        'تنتهي قريباً',
        'مجمَّدون',
        'محظورون',
      ]) {
        expect(find.text(label), findsOneWidget, reason: label);
      }
      // الأقسام السفلية خارج نافذة العرض — ListView كسول فلا يبنيها حتى
      // تُمرَّر إليها (نفس ما يفعله المستخدم).
      final list = find.byKey(const Key('dash-list'));
      Future<void> reveal(Key k) =>
          tester.dragUntilVisible(find.byKey(k), list, const Offset(0, -260));

      await reveal(const Key('r2-pending'));
      expect(find.byKey(const Key('r2-pending')), findsOneWidget);
      // شريط القاعدة: 27MB من 500MB ≈ 5.4٪.
      await reveal(const Key('db-usage'));
      expect(find.byKey(const Key('db-usage')), findsOneWidget);
      expect(find.textContaining('27.0 م.ب'), findsOneWidget);
      await reveal(const Key('sbstorage-usage'));
      expect(find.byKey(const Key('sbstorage-usage')), findsOneWidget);
      await reveal(const Key('dash-updated-at'));
      expect(find.byKey(const Key('dash-updated-at')), findsOneWidget);
    });

    testWidgets('حساب غير إداري ⇒ رسالة صريحة لا لوحة', (tester) async {
      await tester.pumpWidget(
        _app(DashboardScreen(api: FakeApi(admin: false))),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byKey(const Key('dash-not-admin')), findsOneWidget);
      expect(find.byKey(const Key('dash-list')), findsNothing);
    });

    testWidgets('مخطط غير مطبَّق ⇒ حالة «بانتظار التطبيق» لا انهيار', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(DashboardScreen(api: FakeApi(schemaMissing: true))),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byKey(const Key('dash-schema-missing')), findsOneWidget);
    });

    testWidgets('الخروج يعيد لشاشة الدخول', (tester) async {
      final api = FakeApi()..signedIn = true;
      await tester.pumpWidget(_app(DashboardScreen(api: api)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.byKey(const Key('dash-logout')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const Key('login-submit')), findsOneWidget);
      expect(api.signedIn, isFalse);
    });
  });
}
