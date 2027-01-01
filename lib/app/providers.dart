/// ============================================================================
///  التوصيلات المركزية (Riverpod) — قاعدة، مستودعات، محرك، مصادقة، إعدادات
/// ============================================================================
library;

import 'dart:async' show Timer, unawaited;
import 'dart:convert' show jsonDecode, jsonEncode, utf8;
import 'dart:io' show Directory, File, Platform;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart' show visibleForTesting, setEquals;
import 'package:flutter/widgets.dart'
    show AppLifecycleState, WidgetsBinding, WidgetsBindingObserver;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../core/auth/auth_contracts.dart'
    show RegisterOutcome, SdkSessionBridge;
import '../core/app_version.dart' show appVersion;
import '../core/error_log.dart' show errorLogFile, recordError;
import '../features/records/ledger_day.dart' show viewDayProvider;
import '../data/cloud/money_close_transport.dart';
import '../data/cloud/session_rpc_client.dart';
import '../data/cloud/cloud_config.dart';
import '../data/cloud/gotrue_client.dart';
import '../data/cloud/session_store.dart' show SessionStore;
import '../data/net/network_status.dart';
import '../data/rates/rate_snapshot.dart' show ratesFeatureEnabled;
import '../data/net/reconnect_kick.dart';
import '../features/auth/onboarding_service.dart';
import '../data/audit/recycle_bin.dart';
// م-خروج آمن — بوابة «لا خروج/تبديل مع تغييرات معلّقة» والمسح الكامل.
import '../features/auth/account_cleaner.dart'
    show
        signOutOwnerKey,parkSignedOutWork,resumeSignedOutWork,
        AccountSwitchBlocked,
        AccountWipeReport,
        PendingCounts,
        PendingScopeChange,
        clearAccountWipeMarker,
        countAccountPending,
        countForeignPending,
        hasPendingAccountWipe,
        resumePendingAccountWipe,
        wipeAccountLocalData,
        purgeClinicPermissionData;
import '../features/auth/oauth_signin.dart';
import '../features/auth/license_service.dart';
import '../data/cloud/r2_client.dart';
import '../data/cloud/membership_transport.dart';
import '../features/staff/staff_clinics.dart' show filterClinicsForSession;
import '../features/staff/staff_session.dart' show currentStaffProvider;
import '../data/cloud/clinic_accounts_client.dart';
import '../data/cloud/supabase_auth_service.dart';
import '../data/cloud/supabase_transport.dart';
import '../data/push/android_booking_push.dart';
import '../data/push/booking_push_ack.dart'
    show PublicBookingPushAcknowledger, bookingPushCapability;
import '../data/license/clinic_access.dart';
import '../data/license/license_state.dart' show currentLicenseProvider;
import '../data/db/blob_vault.dart' show closeVaultsIn;
import '../data/db/db_boot.dart' show dbFactoryResetInProgress, kDbFileName;
import '../data/db/db_key.dart' show DbKeyStore, MemoryDbKeyStore;
import '../data/db/local_db.dart';
import '../data/repositories/repositories.dart';
import '../data/sync/archive/cold_archive.dart';
import '../data/sync/account_epoch.dart'
    show bumpAccountEpoch, currentAccountEpoch;
import '../data/sync/audit_push.dart' show AuditPusher, AuditTransport;
import '../data/sync/db_sync.dart' show getMetaValue, setMetaValue, writeMetaValue;
// م331 — أخطاءُ العميل تصل إلى المالك بعد كلِّ مزامنةٍ ناجحة.
import '../data/sync/error_push.dart'
    show
        ErrorPusher,
        ErrorTransport,
        errorReportingEnabled,
        kErrorPushMarkerKey;
import '../data/sync/context.dart';
import '../data/sync/engine.dart';
import '../data/sync/local_window.dart' show LocalWindowEvictor;
import '../data/sync/patient_retention.dart' show retainedPreviousMonths;
import '../features/finance/money_snapshots.dart'
    show MoneySnapshotPortAdapter, moneyDoctorPctOf;
import '../data/sync/retention.dart';
import '../data/sync/fake_server.dart';
import '../data/sync/feature_flags.dart' show syncFlags;
import '../data/sync/transport.dart';
import '../data/sync/pull.dart' show cursorKey, pullResumeKey;
import '../data/sync/window_bootstrap.dart' show BootstrapProgress;
import '../features/appointments/appointments_tab.dart'
    show
        apptRevProvider,
        apptBookDraftProvider,
        apptClinicProvider,
        apptCopiedAppointmentProvider,
        apptGoDayProvider,
        apptGoFocusProvider,
        followUpDraftProvider;
// مراجعة wave A — مزوّداتُ نطاق المواعيد (المرحلة 6) تُبطَل صراحةً عند المسح.
import '../features/appointments/appointments_range.dart'
    show
        apptPhoneRangeRowsProvider,
        apptRangeFetcherProvider,
        apptUpcomingRowsProvider;
import '../features/auth/auth_service.dart';
import '../features/auth/idle_lock.dart'
    show storeLockVerifier, clearLockVerifier, lockedProvider;
import '../features/auth/pin_setup.dart' show hasPinVerifier;
import '../features/records/tooth_notation.dart'
    show NotationSystem, notationSystemFromConfig;
import '../features/auth/account_admin.dart';
import '../features/patients/audit_trail.dart' show AuditAction, recordAudit;
import '../features/finance/finance_screen.dart' show financeRevProvider;
// مراجعة wave B — فلترا المختبرات (الفترة/العيادة) حالةٌ تخصّ الحساب.
import '../features/labs/labs_scoped.dart'
    show labsClinicFilterProvider, labsPeriodYearProvider;
import '../core/device/hardware_id.dart' show HardwareId;
import '../features/patients/patients_tab.dart'
    show
        patientsRevProvider,
        addVisitDraftProvider,
        openClinicProvider,
        patientSearchProvider;
import '../features/queue/queue_screen.dart'
    show queueRevProvider, queueViewProvider;
// م326/م329 — عرضُ المؤرشفةِ ذاتِ التاريخ وحدَها، باستعلامِ وجود.
import '../features/settings/clinic_admin.dart' show archivedClinicsHavingRows;
import '../features/xrays/storage_meter.dart';
import '../features/xrays/xray_pipeline.dart';
import '../features/xrays/xray_rows_backfill.dart' show runXrayBackfillIfNeeded;
import '../features/xrays/xray_store.dart';
import 'data_pulses.dart';

/// مسار مجلد البيانات — يُحقن عند الإقلاع (التطبيق: مجلد الدعم؛ الاختبارات: مؤقت).
final dbDirProvider = Provider<String>(
  (ref) => throw UnimplementedError('dbDirProvider must be overridden'),
);

/// نبضة استبدال القاعدة (الترحيل): زيادتها تعيد فتح القاعدة وكل ما فوقها —
/// نمط النبضات المعتمد في المشروع بدل invalidate اليدوي (يتجنب إعادة الدخول
/// أثناء البناء).
final dbEpochProvider = StateProvider<int>((ref) => 0);

/// مفتاح تشفير القاعدة — يُحقن عند الإقلاع بعد حسمه من مخزن النظام.
///
/// `null` يعني «افتح بلا تشفير»، ولا يحدث إلا في الاختبارات أو مع علم
/// البناء `DB_PLAINTEXT` الصريح. الافتراض هنا `null` كي تبقى الاختبارات
/// القائمة كلها عاملةً بلا تعديل سطر — ومسارُ الإنتاج يتجاوزه في `main`.
final dbEncryptionKeyProvider = Provider<String?>((ref) => null);

/// مخزن مفتاح القاعدة في مخزن أسرار النظام (Keystore/DPAPI). الافتراض
/// [MemoryDbKeyStore] كي تبقى الاختبارات بلا منصّة عاملةً؛ ومسارُ الإنتاج
/// يتجاوزه بـ[SecureDbKeyStore] في الإقلاع. يُقرأ في مسار «الخروج المصنعي»
/// لسطح المكتب لحذف مفتاح القاعدة نهائياً — انظر `factory_reset.dart`.
final dbKeyStoreProvider = Provider<DbKeyStore>((ref) => MemoryDbKeyStore());

final localDbProvider = Provider<LocalDb>((ref) {
  ref.watch(dbEpochProvider);
  final dir = ref.watch(dbDirProvider);
  // م213 — أثناء الخروج المصنعي: أي بعثٍ لهذا المزوّد (إطارُ واجهةٍ
  // انقلبت حالتُها بالخروج، أو قراءةٌ متأخرة) يفتح قاعدةً **في الذاكرة**
  // — صفرُ ملفاتٍ على القرص، فلا تُخلق قاعدةٌ مشفرةٌ جديدة بمفتاحٍ
  // سيُحذف بعد لحظات (جذرُ شاشة «تعذّر فتح قاعدة البيانات» الذي نجا من
  // علاج م211 لأن البعث يقع أثناء awaits المسح لا بعدها فقط).
  if (dbFactoryResetInProgress) {
    final mem = LocalDb.open(
      ':memory:',
      phoneIdentityEnabled: syncFlags.phoneIdentity,
      encryptionKey: ref.watch(dbEncryptionKeyProvider),
    );
    ref.onDispose(mem.close);
    return mem;
  }
  // م18 — تمرير علم الهوية الهاتفية إلى هجرات الفتح: بناء الإنتاج يمرر
  // ‎--dart-define=PHONE_IDENTITY=1‎ (applyBuildTimeFlags قبل أي بناء)
  // وبياناته مكتوبة بمفاتيح p:هاتف:اسم — بدون التمرير لا تعمل هجرة
  // المرحلة A أبداً فتنفصم هوية المرضى عن الخلفية.
  final db = LocalDb.open(
    p.join(dir, kDbFileName),
    phoneIdentityEnabled: syncFlags.phoneIdentity,
    // م83 — التشفير عند السكون. المفتاح محسومٌ في الإقلاع قبل هذه النقطة،
    // و`PRAGMA key` يُصدَر أول أمر بعد الفتح داخل `openBootstrappedDb`.
    encryptionKey: ref.watch(dbEncryptionKeyProvider),
    // م192/أ — بذرة معرّف التنصيب من الملف الجانبي الناجي من المسح
    // المصنعي: قاعدةٌ جديدة تستأنف المعرّف القديم فلا يتضخّم عدّ الأجهزة.
    //
    // م219 — ⚠ **لا تُمزج البذرةُ بالحساب هنا.** جرّبتُه (`ref.watch(
    // authProvider)`) فسقط 478 اختباراً: `authProvider` يقرأ المستودعات
    // ⇒ دورةُ اعتمادٍ مع هذا المزوّد نفسِه، وهو ما تحذّر منه «قاعدةُ
    // البناء الصارمة» أعلى الملف حرفياً. فاصلُ تعادل HLC لحسابين على
    // تنصيبٍ مستنسخ يحتاج توصيلاً من مكانٍ يعرف الحسابَ **بعد** استقرار
    // المصادقة (لا داخل سلسلة القاعدة) — وذلك ميلستونٌ مستقل.
    // والدالةُ [deriveDeviceSeed] جاهزةٌ ومُختبَرة لذلك اليوم.
    deviceIdSeed: readDeviceIdSidecar(dir),
  );
  // اكتب/حدّث الملف الجانبي دائماً — فيكون موجوداً قبل أي مسحٍ لاحق.
  writeDeviceIdSidecar(dir, db.deviceId);
  ref.onDispose(db.close);
  return db;
});

/// م192/أ — الملف الجانبي لمعرّف التنصيب (غير حسّاس: قيمة عشوائية لا تخص
/// مريضاً ولا مستخدماً). يعيش بجوار القاعدة ولا يمسحه الخروج المصنعي عمداً،
/// فيبقى الجهاز الفيزيائي جهازاً واحداً في عدّ الخادم مهما تكرر الخروج.
const kDeviceIdSidecarFile = 'device_id';

String? readDeviceIdSidecar(String dir) {
  try {
    final f = File(p.join(dir, kDeviceIdSidecarFile));
    if (!f.existsSync()) return null;
    final v = f.readAsStringSync().trim();
    return v.isEmpty ? null : v;
  } catch (_) {
    return null;
  }
}

void writeDeviceIdSidecar(String dir, String deviceId) {
  try {
    final f = File(p.join(dir, kDeviceIdSidecarFile));
    if (f.existsSync() && f.readAsStringSync().trim() == deviceId) return;
    f.writeAsStringSync(deviceId, flush: true);
  } catch (_) {
    /* أفضل جهد — غيابه يعني معرّفاً جديداً لا عطلاً */
  }
}

/// م219 (Phase 4) — **بذرةُ جهازٍ لكل (تنصيبٍ × حساب).**
///
///  الجذرُ المقيس على الإنتاج: معرّفُ جهازٍ واحد (`dmssbulnb5fj34zvd`) على
///  11-12 حساباً، و12 معرّفاً مشتركاً إجمالاً. والمولّدُ سليمٌ (زمنٌ + 8
///  محارف عشوائية ⇒ ~2.8×10¹²)، فالسببُ **استنساخُ تنصيب** لا فشلُ
///  عشوائية: نسخةُ ويندوز تُنسخ بمجلد بياناتها ومعه الملفُّ الجانبي
///  الناجي عمداً من المسح المصنعي (م192/أ)، فترث كلُّ نسخةٍ المعرّفَ نفسَه.
///
///  والأثرُ ليس عدَّ مقاعدَ فحسب: معرّفُ الجهاز هو **فاصلُ التعادل** في
///  HLC وجزءٌ من `op_id`. فجهازان بالمعرّف نفسه وبنفس `ms:counter` ⇒
///  `isNewer` كاذبةٌ في الاتجاهين ⇒ كلٌّ يُبقي قيمتَه ويدفعها: تأرجحٌ لا
///  يتقارب (تدقيقُ م214).
///
///  العلاج: البذرةُ تُمزج بالحساب. نفسُ التنصيب مع حسابٍ آخر ⇒ معرّفٌ
///  آخر، ونفسُ (التنصيب + الحساب) ⇒ **المعرّفُ نفسُه دائماً** — فيُحفظ
///  غرضُ م192/أ حرفياً (المسحُ المصنعي لا يخلق مقعداً جديداً)، ولا تزيد
///  مقاعدُ أي حساب لأن `device_sync_state` مفتاحُه `(user_id, device_id)`
///  (قِيس على الإنتاج).
///
///  ⚠ ولا يُلمس معرّفٌ **قائم**: `_loadOrCreateDeviceId` يعيد ما في
///  `metadata` قبل النظر إلى البذرة. فالتصادماتُ الحالية تبقى حتى مسحٍ
///  مصنعيٍّ أو تنصيبٍ جديد — تجنّباً لخلق مقعدٍ جديد لجهازٍ عاملٍ الآن.
String? deriveDeviceSeed(String? sidecar, String uid) {
  final s = sidecar?.trim() ?? '';
  if (s.isEmpty) return null; // لا بذرةَ ⇒ توليدٌ عشوائيٌّ كما كان
  final u = uid.trim();
  if (u.isEmpty || u == 'anon') return s; // بلا حسابٍ: السلوكُ القديم
  // بصمةٌ قصيرةٌ حتمية: نفسُ (البذرة + الحساب) ⇒ نفسُ الناتج دائماً.
  final h = sha256.convert(utf8.encode('$s|$u')).toString();
  return 'd${h.substring(0, 16)}';
}

final reposProvider = Provider<Repositories>(
  (ref) => Repositories(ref.watch(localDbProvider)),
);

// ── الإعداد السحابي (م5) ────────────────────────────────────────────────────

/// نبضة إعادة قراءة للإعداد السحابي (تزيد بعد حفظه من الإعدادات).
final cloudConfigRevProvider = StateProvider<int>((ref) => 0);

/// إعداد Supabase/R2 — null = الوضع المحلي (الاختبارات كلها والافتراضي).
final cloudConfigProvider = Provider<CloudConfig?>((ref) {
  ref.watch(cloudConfigRevProvider);
  return loadCloudConfig(ref.watch(dbDirProvider));
});

final gotrueClientProvider = Provider<GotrueClient?>((ref) {
  final cfg = ref.watch(cloudConfigProvider);
  if (cfg == null) return null;
  return GotrueClient(baseUrl: cfg.supabaseUrl, anonKey: cfg.anonKey);
});

/// م88 — مخزن جلسة كلمة المرور. `null` = الافتراض التاريخي (ملف
/// `session.json`) وهو وضع الاختبارات كلها؛ والإقلاع السحابي الحقيقي
/// يتجاوزه بالمخزن الآمن المحمَّل مسبقاً (Keystore/DPAPI).
final sessionStoreProvider = Provider<SessionStore?>((ref) => null);

/// م88 — جسر جلسة الحزمة الرسمية (دخول Google). `null` = لا حزمة مهيأة
/// (الاختبارات والوضع المحلي)؛ يُتجاوز في الإقلاع السحابي بعد
/// `Supabase.initialize`، وبمزيّفٍ في اختبارات المسار.
final sdkSessionBridgeProvider = Provider<SdkSessionBridge?>((ref) => null);

/// خدمة مصادقة Supabase — تُبنى فقط في الوضع السحابي.
final supabaseAuthProvider = Provider<SupabaseAuthService?>((ref) {
  final client = ref.watch(gotrueClientProvider);
  if (client == null) return null;
  final svc = SupabaseAuthService(
    client: client,
    dbDir: ref.watch(dbDirProvider),
    store: ref.watch(sessionStoreProvider),
    sdk: ref.watch(sdkSessionBridgeProvider),
  );
  ref.onDispose(svc.dispose);
  return svc;
});

/// عميل عامل R2 — null عندما لا يوجد عنوان عامل.
/// عميل R2 — بواجهته المجردة XrayRemote كي تستطيع الاختبارات تبديله
/// بمزيّف (المسار الأونلاين لخط الأنابيب والمسترجِع).
final r2ClientProvider = Provider<XrayRemote?>((ref) {
  final cfg = ref.watch(cloudConfigProvider);
  final auth = ref.watch(supabaseAuthProvider);
  if (cfg == null || !cfg.hasImages || auth == null) return null;
  return R2Client(
    workerUrl: cfg.r2WorkerUrl,
    accessToken: auth.validAccessToken,
    // م-عزل — جهازُ **عضو**: بادئةُ المستأجر (tenant_id) لا uid العضو.
    // يُقرأ عند كل طلب (العضوية قد تصل بعد بناء العميل). المالك: null.
    memberTenantId: () {
      try {
        final m = ref.read(membershipProvider).membership;
        return (m != null && m.isMember && m.tenantId.isNotEmpty)
            ? r2KeyPrefix(authUid: '', memberTenantId: m.tenantId)
            : null;
      } catch (_) {
        return null;
      }
    },
    // م-عزل — 403 من العامل لعضو: تُرفَع علامةٌ تعرض الصدفةُ رسالتَها مرةً
    // («صور الأشعة غير متاحة لحساب العيادة بعد…») — بلا انهيار.
    onForbidden: (_) {
      try {
        if (ref.read(membershipProvider).isMember) {
          ref.read(xrayForbiddenProvider.notifier).state = true;
        }
      } catch (_) {
        /* أفضل جهد */
      }
    },
  );
});

/// م93 — مدير الحساب السحابي (كلمة المرور + حذف الحساب). `null` في الوضع
/// المحلي (بلا Supabase) فلا يظهر قسم «إعدادات الحساب» أصلاً.
final accountAdminProvider = Provider<AccountAdmin?>((ref) {
  final client = ref.watch(gotrueClientProvider);
  final auth = ref.watch(supabaseAuthProvider);
  if (client == null || auth == null) return null;
  final state = ref.watch(authProvider);
  final email = state is SignedIn ? state.user.email : '';
  return AccountAdmin(
    client: client,
    accessToken: auth.validAccessToken,
    email: email,
    // تطهير R2: تعداد كل مفاتيح صور الحساب وحذفها أفضلَ جهد.
    // م185 — وُسِّع المصدر: كان يقرأ جدول `xrays` وحده، فتبقى كائناتٌ
    // يتيمة في R2 لصورٍ في طابور الرفع (`pending_uploads`) أو محذوفةٍ
    // محلياً بشاهد قبر ولم يُصرّف حذفها بعد (`pending_deletes`).
    // «كل ما يحمل مفتاحاً» أدقّ من «كل ما يظهر في المعرض».
    purgeImages: () async {
      final remote = ref.read(r2ClientProvider);
      if (remote == null) return;
      final db = ref.read(localDbProvider);
      final keys = <String>{};
      for (final q in const [
        "SELECT DISTINCT file_key AS k FROM xrays "
            "WHERE file_key IS NOT NULL AND file_key != ''",
        "SELECT DISTINCT file_key AS k FROM pending_uploads "
            "WHERE file_key IS NOT NULL AND file_key != ''",
      ]) {
        try {
          for (final r in db.query(q, const [])) {
            final key = '${r['k'] ?? ''}';
            if (key.isNotEmpty) keys.add(key);
          }
        } catch (_) {
          /* جدولٌ غائب في نسخةٍ أقدم — نتخطاه */
        }
      }
      for (final key in keys) {
        try {
          await remote.delete(key); // 404/410 = نجاح («زال أصلاً»)
        } catch (_) {
          /* أفضل جهد — الحساب زال من المصدر */
        }
      }
    },
    // مسحٌ محليّ كامل + خروج: نفس مسار مسح تبديل الحساب حرفياً.
    wipeLocal: () => ref.read(authProvider.notifier).deleteLocalAndLogout(),
  );
});

http.Client _sessionRpcClient(Ref ref, SupabaseAuthService auth) {
  return SessionRpcClient(
    http.Client(),
    currentToken: () async => ref.mounted ? auth.validAccessToken() : null,
    onClosed: () {
      if (!ref.mounted || ref.read(authProvider) is! SignedIn) return;
      try {
        final service = ref.read(licenseServiceProvider);
        service.markSessionClosed();
        ref.read(currentLicenseProvider.notifier).state = service.evaluateCached();
      } finally {
        // The normal logout invalidates pending reads and preserves the outbox.
        unawaited(ref.read(authProvider.notifier).logout().catchError((Object _) {}));
      }
    },
  );
}

/// ناقل المزامنة — SupabaseTransport في الوضع السحابي، وإلا الخادم المحلي
/// المزيف (الذي أثبت العقد نفسه في اختبارات التقارب).
final transportProvider = Provider<SyncTransport>((ref) {
  final cfg = ref.watch(cloudConfigProvider);
  final auth = ref.watch(supabaseAuthProvider);
  if (cfg != null && auth != null) {
    final transport = SupabaseTransport(
      httpClient: _sessionRpcClient(ref, auth),
      rankedSearch: true,
      baseUrl: cfg.supabaseUrl,
      anonKey: cfg.anonKey,
      accessToken: auth.validAccessToken,
      onUnauthorized: auth.forceRefresh,
    );
    ref.onDispose(transport.close);
    return transport;
  }
  return FakeSyncServer();
});

/// Booking alert transport shared by the owner status indicators, clinic
/// inbox and Android push registration. It follows the same refreshed session
/// token as the sync transport and is unavailable in local/offline mode.
final bookingAlertsTransportProvider =
    Provider<SupabaseBookingAlertsTransport?>((ref) {
      // In-flight inbox requests belong to one membership/permission scope.
      ref.watch(membershipProvider.select((s) => (
        s.membership?.tenantId, s.membership?.epoch,
        s.membership?.permissionEpoch, s.membership?.clinics.join('|'),
        s.locked, s.permissionLeaseExpired,
      )));
      final cfg = ref.watch(cloudConfigProvider);
      final auth = ref.watch(supabaseAuthProvider);
      final session = ref.watch(authProvider);
      if (cfg == null || auth == null || session is! SignedIn) return null;
      final client = _sessionRpcClient(ref, auth);
      ref.onDispose(client.close);
      final background = PublicBookingPushAcknowledger.fromEnvironment();
      // Runtime-only cloud_config clients keep the legacy visible FCM format:
      // the closed-app isolate has no session or runtime configuration access.
      final dataAckReady = background.publishableKey.isNotEmpty &&
          background.baseUrl.startsWith('https://') &&
          background.baseUrl.replaceFirst(RegExp(r'/$'), '') ==
              cfg.supabaseUrl.replaceFirst(RegExp(r'/$'), '') &&
          background.publishableKey == cfg.anonKey;
      return SupabaseBookingAlertsTransport(
        pushCapabilities: dataAckReady ? const [bookingPushCapability] : const [],
        httpClient: client,
        baseUrl: cfg.supabaseUrl,
        anonKey: cfg.anonKey,
        accessToken: auth.validAccessToken,
        expectedUserId: session.user.uid,
        onUnauthorized: auth.forceRefresh,
      );
    });

final moneyCloseTransportProvider = Provider<MoneyCloseTransport?>((ref) {
  // Scope any shared in-flight summary reads to this permission lease.
  ref.watch(accountEpochProvider);
  ref.watch(membershipProvider.select((s) => (
    s.membership?.tenantId, s.membership?.permissionEpoch,
    s.membership?.epoch, s.locked, s.permissionLeaseExpired,
  )));
  final cfg = ref.watch(cloudConfigProvider);
  if (cfg == null) return null;
  final auth = ref.watch(supabaseAuthProvider);
  if (auth == null) return null;
  final session = ref.watch(authProvider);
  if (session is! SignedIn) return null;
  var active = true;
  Future<String?> checked(Future<String?> Function() obtain) async {
    if (!active) return null;
    final token = await obtain();
    if (!active || !identical(ref.read(authProvider), session)) return null;
    return token;
  }
  final client = MoneyCloseTransport(
    httpClient: _sessionRpcClient(ref, auth),
    baseUrl: cfg.supabaseUrl,
    anonKey: cfg.anonKey,
    accessToken: () => checked(auth.validAccessToken),
    onUnauthorized: () => checked(auth.forceRefresh),
  );
  ref.onDispose(() {
    active = false;
    client.close();
  });
  return client;
});

final bookingAlertsRepositoryProvider = Provider<BookingAlertsRepository?>(
  (ref) => ref.watch(bookingAlertsTransportProvider),
);

/// One push lifecycle owner for the authenticated app session.
final androidBookingPushManagerProvider = Provider<AndroidBookingPushManager>((
  ref,
) {
  final manager = AndroidBookingPushManager();
  ref.onDispose(() => unawaited(manager.dispose()));
  return manager;
});

/// Changes when a same-user sign-in replaces and then restores push ownership.
final bookingPushAuthRevisionProvider = StateProvider<int>((ref) => 0);

/// Recheck before asynchronous booking-detail, receipt and navigation steps.
bool bookingAlertsSessionAllowed(WidgetRef ref, String? userId, int? epoch) {
  if (!ref.context.mounted || ref.read(lockedProvider)) return false;
  final auth = ref.read(authProvider);
  final membership = ref.read(membershipProvider);
  return auth is SignedIn &&
      auth.user.uid == userId &&
      membership.membership?.isClinicScoped == true &&
      membership.membership?.active == true &&
      membership.membership?.epoch == epoch &&
      !membership.locked &&
      !membership.permissionLeaseExpired;
}

// ── م-عزل (المرحلة 10) — عضوية «حساب العيادة» ─────────────────────────────

/// ساعة العضوية (حقنية: اختبارُ انتهاء العقد بلا ساعة حائط).
final membershipClockProvider = Provider<DateTime Function()>(
  (ref) => DateTime.now,
);

final _membershipMonotonic = Stopwatch()..start();
final membershipMonotonicClockProvider = Provider<Duration Function()>(
  (ref) =>
      () => _membershipMonotonic.elapsed,
);

/// نقل العضوية — null في الوضع المحلي (لا عضوية ⇒ سلوكٌ قديم حرفياً).
final membershipTransportProvider = Provider<MembershipTransport?>((ref) {
  final cfg = ref.watch(cloudConfigProvider);
  final auth = ref.watch(supabaseAuthProvider);
  if (cfg == null || auth == null) return null;
  final client = _sessionRpcClient(ref, auth);
  ref.onDispose(client.close);
  return SupabaseMembershipTransport(
    httpClient: client,
    baseUrl: cfg.supabaseUrl,
    anonKey: cfg.anonKey,
    accessToken: auth.validAccessToken,
    onUnauthorized: auth.forceRefresh,
  );
});

/// مفاتيحُ sync_meta للعضوية (تُمسح مع بيانات الحساب عند التبديل/الخروج).
const String kMembershipCacheKey = 'membership.cache';
const String kMembershipRenewedKey = 'membership.last_renewed_ms';
const String kMembershipRevokedKey = 'membership.revoked';
const String kMembershipHoldKey = 'membership.scope_hold';

/// أدنى فاصلٍ بين تجديدين ناجحين (12 ساعة).
const Duration kMembershipRenewEvery = Duration(hours: 12);

/// أدنى فاصلٍ بين **محاولاتٍ** متتالية (ناجحةً أو فاشلة) بلا إجبار — كي لا
/// يُغرق خادمٌ بلا الدالة (هجرة 0120 غير مطبّقة) كلَّ دورة مزامنةٍ بنداءٍ فاشل.
const Duration kMembershipRetryEvery = Duration(minutes: 15);

class MembershipState {
  const MembershipState({
    this.membership,
    this.lastRenewedAt,
    this.revoked = false,
    this.leaseExpired = false,
    this.permissionLeaseExpired = false,
    this.permissionDeadline,
    this.scopeHeld = false,
  });

  /// null = غير معروفة (وضع محلي، أو لم يصل تجديدٌ بعد، أو خادمٌ بلا الدالة).
  final Membership? membership;

  /// آخر تجديدٍ **ناجح** على هذا الجهاز (ساعة الجهاز).
  final DateTime? lastRenewedAt;

  /// الخادم أعلن إيقاف الحساب.
  final bool revoked;

  /// عقد الإيجار انتهى (عضوٌ فقط).
  final bool leaseExpired;

  /// Sensitive clinic sections require a process-scoped monotonic 15-minute
  /// display lease. It is intentionally not persisted across restarts.
  final bool permissionLeaseExpired;

  /// Absolute reading of the process clock. Retained search results must
  /// expire even between membership polls, without consulting wall time.
  final Duration? permissionDeadline;
  final bool scopeHeld;

  bool get isMember => membership?.isMember ?? false;
  bool get isOwner => membership?.isOwner ?? false;

  /// أيُّ قفلٍ يحجب استعمال التطبيق (لا يمسح شيئاً أبداً).
  bool get locked => revoked || leaseExpired || scopeHeld || membership?.active == false;
}

class MembershipController extends Notifier<MembershipState> {
  Future<bool>? _renewing;
  int? _renewingEpoch;
  bool get renewing => _renewing != null && _renewingEpoch == currentAccountEpoch;
  int _generation = 0;
  DateTime? _lastAttemptAt;
  Duration? _permissionGrantedAt;
  bool _scopeHeld = false;
  bool _foreignCache = false;

  static const permissionLease = Duration(minutes: 15);

  DateTime _now() => ref.read(membershipClockProvider)();

  @override
  MembershipState build() {
    _generation++;
    _renewing = null;
    _lastAttemptAt = null;
    // A restart invalidates the monotonic lease. The persisted membership is
    // metadata only; sensitive sections stay closed until an online renewal.
    _scopeHeld = false;
    _foreignCache = false;
    _permissionGrantedAt = null;
    Membership? m;
    DateTime? last;
    var revoked = false;
    try {
      final db = ref.read(localDbProvider);
      final cached = {
        for (final r in db.query(
          'SELECT key,value FROM sync_meta WHERE key IN (?,?,?,?)',
          [kMembershipCacheKey, kMembershipRenewedKey, kMembershipRevokedKey, kMembershipHoldKey],
        )) r['key']: r['value'],
      };
      _scopeHeld = cached[kMembershipHoldKey] == '1';
      final raw = cached[kMembershipCacheKey];
      if (raw is String && raw.isNotEmpty) {
        final value = jsonDecode(raw);
        final candidate = Membership.parse(value);
        final actor = db.getOwnerUid();
        final bound = value['local_actor_uid'];
        _foreignCache = (bound != null && bound != actor) ||
            (actor != null && candidate.isOwner &&
              candidate.tenantId.isNotEmpty && actor != candidate.tenantId);
        if (_foreignCache) {
          _scopeHeld = true;
        } else if (actor != null && candidate.isMember && bound == null) {
          // Legacy member caches need an online renewal on this device.
          _scopeHeld = true;
        } else {
          m = candidate;
        }
      }
      final ms = int.tryParse(
        '${cached[kMembershipRenewedKey] ?? ''}',
      );
      if (ms != null) last = DateTime.fromMillisecondsSinceEpoch(ms);
      revoked = cached[kMembershipRevokedKey] == '1';
    } catch (_) {
      _scopeHeld = true;
    }
    return _compose(m, last, revoked);
  }

  MembershipState _compose(Membership? m, DateTime? last, bool revoked) {
    final mono = ref.read(membershipMonotonicClockProvider)();
    final deadline = m?.isClinicScoped == true && _permissionGrantedAt != null
        ? _permissionGrantedAt! + permissionLease
        : null;
    final permissionExpired =
        m?.isClinicScoped == true && (deadline == null || mono >= deadline);
    final db = ref.read(localDbProvider);
    final actor = db.getOwnerUid();
    db.guardMemberWrite = (table, row) {
      // An open editor may outlive the last periodic lease check.
      if (_scopeHeld || revoked ||
          (m != null && (actor != db.getOwnerUid() ||
              membershipLeaseExpired(membership: m, lastRenewed: last, now: _now())))) {
        throw const ClinicPermissionDeniedException('inactive_session');
      }
      if (ref.read(initialDataPendingProvider) &&
          const {'patients','records','prosthetics','debts','expenses','appointments','queue_patients','xrays'}.contains(table)) {
        throw StateError('انتظر اكتمال تحميل بيانات القسم قبل التعديل');
      }
      if (m != null) guardClinicWrite(m, table, row, revoked: revoked);
    };
    return MembershipState(
      membership: m,
      lastRenewedAt: last,
      revoked: revoked,
      leaseExpired:
          m != null &&
          membershipLeaseExpired(membership: m, lastRenewed: last, now: _now()),
      permissionLeaseExpired: permissionExpired,
      permissionDeadline: deadline,
      scopeHeld: _scopeHeld,
    );
  }

  /// يعيد حساب انتهاء العقد بالساعة الحالية (مؤقّتٌ دوري في الصدفة).
  void recompute() {
    state = _compose(state.membership, state.lastRenewedAt, state.revoked);
  }

  /// الخادم قال: أُوقف. يُحفظ ليبقى القفل بعد إعادة التشغيل دون اتصال.
  void markRevoked() {
    _generation++;
    _renewing = null;
    try {
      setMetaValue(ref.read(localDbProvider), kMembershipRevokedKey, '1');
    } catch (_) {
      /* أفضل جهد */
    }
    if (!state.revoked) {
      ref.read(accountEpochProvider.notifier).state = bumpAccountEpoch();
    }
    state = _compose(state.membership, state.lastRenewedAt, true);
  }

  /// تجديد العضوية: عند الدخول ([force]) وبعد كل مزامنةٍ ناجحة (بحدّ 12 ساعة).
  /// يعيد true عند تجديدٍ ناجح. **لا يرمي أبداً.**
  Future<bool> renewIfDue({bool force = false}) {
    // Authentication starts renewal before the login gate mounts. Join the
    // network request before consulting the attempt cooldown.
    final pending = _renewing;
    if (pending != null && _renewingEpoch == currentAccountEpoch) return pending;
    _renewingEpoch = currentAccountEpoch;
    final request = _renew(force, _generation);
    _renewing = request;
    return request.whenComplete(() {
      if (identical(_renewing, request)) _renewing = null;
    });
  }

  Future<bool> _renew(bool force, int generation) async {
    final t = ref.read(membershipTransportProvider);
    if (t == null) return false;
    if (!force && state.revoked) return false;
    final now = _now();
    if (!force) {
      final last = state.lastRenewedAt;
      final permissionDue =
          state.membership?.isClinicScoped == true &&
          (_permissionGrantedAt == null ||
              ref.read(membershipMonotonicClockProvider)() -
                      _permissionGrantedAt! >=
                  permissionLease);
      if (!permissionDue &&
          state.membership != null &&
          last != null &&
          now.difference(last) < kMembershipRenewEvery) {
        return false;
      }
      final at = _lastAttemptAt;
      if (at != null && now.difference(at) < kMembershipRetryEvery) {
        return false;
      }
    }
    _lastAttemptAt = now;
    final epoch = currentAccountEpoch;
    final db = ref.read(localDbProvider);
    final actorUid = db.getOwnerUid();
    Membership m;
    try {
      m = await t.renewMembership().timeout(const Duration(seconds: 10));
    } on MembershipRevokedException {
      if (!ref.mounted || generation != _generation || epoch != currentAccountEpoch) return false;
      markRevoked();
      return false;
    } catch (_) {
      // أوفلاين أو خادمٌ بلا الدالة: التخبئةُ تحكم، والعقدُ يُعاد حسابُه.
      if (!ref.mounted || generation != _generation || epoch != currentAccountEpoch) return false;
      recompute();
      return false;
    }
    // خروجٌ/تبديلُ حسابٍ أثناء الانتظار: لا نكتب فوق حسابٍ جديد.
    if (!ref.mounted || generation != _generation || epoch != currentAccountEpoch) return false;
    if (db.getOwnerUid() != actorUid) return false;
    if (!m.active) {
      markRevoked();
      return false;
    }
    final previous = state.membership;
    // Older owner responses omit tenant_id. Their center is the signed-in
    // actor. Never infer continuity from an unbound employee response.
    final tenant = m.isOwner && m.tenantId.isEmpty ? actorUid : m.tenantId;
    if (_foreignCache ||
        (m.isOwner && actorUid != null && tenant != actorUid) ||
        (previous != null && previous.tenantId.isNotEmpty &&
            tenant != null && previous.tenantId != tenant)) {
      // A different tenant requires a clean account transition, never a
      // renewal on top of existing rows, uploads or an old outbox.
      _holdScope(db);
      return false;
    }
    final wasLocked = state.locked;
    final changed =
        m.isClinicScoped &&
        (previous == null ||
            previous.permissionEpoch != m.permissionEpoch ||
            previous.epoch != m.epoch ||
            previous.tenantId != m.tenantId ||
            previous.role != m.role ||
            !setEquals(previous.clinics.toSet(), m.clinics.toSet()) ||
            jsonEncode(previous.permissions.toJson()) !=
                jsonEncode(m.permissions.toJson()));
    if (changed) {
      // Bump before deleting so outstanding range/history responses from the
      // old permission epoch cannot repopulate the cleared database.
      ref.read(accountEpochProvider.notifier).state = bumpAccountEpoch();
      try {
        // A crash or failed cleanup must not resurrect the old projection.
        writeMetaValue(db, kMembershipHoldKey, '1');
        purgeClinicPermissionData(
          db,
          dataDir: ref.read(dbDirProvider),
          membership: m,
        );
      } catch (e, st) {
        _holdScope(db, epochChanged: true);
        if (e is! PendingScopeChange) {
          recordError(e, st, context: 'clinic-permission-cleanup');
        }
        return false;
      }
      ref.invalidate(patientSearchProvider);
      ref.invalidate(openClinicProvider);
      ref.invalidate(addVisitDraftProvider);
      ref.invalidate(followUpDraftProvider);
      ref.invalidate(apptPhoneRangeRowsProvider);
      ref.invalidate(apptUpcomingRowsProvider);
      ref.invalidate(apptRangeFetcherProvider);
      ref.read(configRevProvider.notifier).state++;
      ref.read(patientsRevProvider.notifier).state++;
      ref.read(financeRevProvider.notifier).state++;
      ref.read(apptRevProvider.notifier).state++;
      ref.read(queueRevProvider.notifier).state++;
      ref.read(xrayVersionProvider.notifier).state++;
    }
    final renewed = _now();
    try {
      db.transaction(() {
        writeMetaValue(db, kMembershipCacheKey, jsonEncode({
          ...m.toJson(),
          if (actorUid != null && actorUid.isNotEmpty) 'local_actor_uid': actorUid,
        }));
        writeMetaValue(db, kMembershipRenewedKey, '${renewed.millisecondsSinceEpoch}');
        writeMetaValue(db, kMembershipRevokedKey, '');
        writeMetaValue(db, kMembershipHoldKey, '');
      });
    } catch (_) {
      _holdScope(db);
      return false;
    }
    _scopeHeld = false;
    _permissionGrantedAt = ref.read(membershipMonotonicClockProvider)();
    state = _compose(m, renewed, false);
    if (changed || wasLocked) db.kickSync();
    return true;
  }

  void _holdScope(LocalDb db, {bool epochChanged = false}) {
    if (!_scopeHeld && !epochChanged) {
      ref.read(accountEpochProvider.notifier).state = bumpAccountEpoch();
    }
    _scopeHeld = true;
    _permissionGrantedAt = null;
    setMetaValue(db, kMembershipHoldKey, '1');
    recompute();
  }

  Future<bool> retry() async {
    final wasRevoked = state.revoked;
    final ok = await renewIfDue(force: true);
    if (ok && wasRevoked) {
      try {
        // لا نُنشئ محرّكاً لم يُبنَ بعد (الصدفةُ تبنيه): الاستئنافُ لمن يعمل.
        if (ref.exists(syncEngineProvider)) {
          ref.read(syncEngineProvider).resumeAfterReactivation();
        }
      } catch (_) {
        /* محرّك غير جاهز */
      }
    }
    return ok && !state.locked;
  }

  /// End a suspended session without attempting to push through revocation.
  /// The original actor can resume after the owner restores access.
  Future<bool> logoutAfterRevocation() {
    final session = ref.read(authProvider);
    return ref.read(authProvider.notifier).signOutKeepingPending(session);
  }
}

/// عضوية حساب العيادة — حسابيةُ الحساب (تُبطَل مع بيانات الحساب).
final membershipProvider =
    NotifierProvider<MembershipController, MembershipState>(
      MembershipController.new,
    );

enum ClinicSection { patientsRecords, xrays, finance, inventory }

/// Local clinic read access. A flag in the persisted membership never restores
/// a process lease. Xrays stay closed until the external R2 gate is deployed.
final clinicSectionAllowedProvider = Provider.family<bool, ClinicSection>((
  ref,
  section,
) {
  final state = ref.watch(membershipProvider);
  if (state.locked) return false;
  final m = state.membership;
  if (m == null) return ref.watch(cloudConfigProvider) == null;
  if (!m.isClinicScoped) return !state.locked;
  if (state.locked || state.permissionLeaseExpired) return false;
  return switch (section) {
    ClinicSection.patientsRecords => m.permissions.patientsRecords,
    ClinicSection.finance => m.permissions.finance,
    // Inventory has no implementation in this release.
    ClinicSection.xrays || ClinicSection.inventory => false,
  };
});

/// Clinical, financial and configuration edits are owner/admin operations.
/// Booking editors use their assigned-clinic repository guard instead.
final initialDataPendingProvider = StateProvider<bool>((ref) {
  ref.watch(accountEpochProvider);
  return false;
});

final clinicMutationAllowedProvider = Provider<bool>((ref) {
  if (ref.watch(initialDataPendingProvider) || ref.watch(subscriptionReadOnlyProvider)) return false;
  final state = ref.watch(membershipProvider);
  if (state.locked) return false;
  if (state.membership == null) return ref.watch(cloudConfigProvider) == null;
  return state.membership?.isClinicScoped != true && !state.locked;
});

/// Shared phone/desktop destination contract. Daily income/home combines
/// clinical and money data, so clinic accounts start on their bookings.
final clinicDestinationAllowedProvider = Provider.family<bool, String>((
  ref,
  id,
) {
  final state = ref.watch(membershipProvider);
  if (state.locked) return false;
  final m = state.membership;
  if (m?.isClinicScoped != true) {
    return m != null ||
        ref.watch(cloudConfigProvider) == null ||
        id == 'calendar';
  }
  return switch (id) {
    'calendar' => true,
    'clinics' => ref.watch(
      clinicSectionAllowedProvider(ClinicSection.patientsRecords),
    ),
    'finance' || 'treasury' || 'debts' || 'expenses' => ref.watch(
      clinicSectionAllowedProvider(ClinicSection.finance),
    ),
    _ => false,
  };
});

/// م-عزل — هل يظهر قسم «حسابات العيادات»؟ للمالك المؤكَّد وحده (يُخفى عن كل
/// عضو، وعن الوضع المحلي، وعن من لم تُعرف عضويتُه بعد — فشلٌ آمن).
final clinicAccountsVisibleProvider = Provider<bool>((ref) {
  if (ref.watch(cloudConfigProvider) == null) return false;
  final state = ref.watch(membershipProvider);
  return state.isOwner && !state.locked;
});

/// م-عزل — عميلُ دالة الحافة (null في الوضع المحلي). تُبدَّل في الاختبارات.
final clinicAccountsApiProvider = Provider<ClinicAccountsApi?>((ref) {
  final cfg = ref.watch(cloudConfigProvider);
  final auth = ref.watch(supabaseAuthProvider);
  if (cfg == null || auth == null) return null;
  return ClinicAccountsClient(
    baseUrl: cfg.supabaseUrl,
    anonKey: cfg.anonKey,
    accessToken: auth.validAccessToken,
  );
});

/// م-عزل — رفض عامل R2 لرمز العضو (403): تعرض الصدفةُ رسالةً مرةً واحدة.
final xrayForbiddenProvider = StateProvider<bool>((ref) => false);

/// م134 — مقياس حصة التخزين (المرحلة ٣). يمرّر قناة الخادم إن كان النقل
/// يدعمها (SupabaseTransport)؛ وإلا فالمقياس يعمل محلياً بحصةٍ افتراضية.
final storageMeterProvider = Provider<StorageMeter>((ref) {
  final t = ref.watch(transportProvider);
  return StorageMeter(
    ref.watch(localDbProvider),
    cloud: t is StorageTransport ? t as StorageTransport : null,
  );
});

/// م135 — خدمة الترخيص (المرحلة ٥). بلا سحابة (وضع محلي) القناة null
/// فتُسمح كل الأحكام — سلوك الاختبارات والوضع المحلي بلا تغيير.
final licenseServiceProvider = Provider<LicenseService>((ref) {
  final t = ref.watch(transportProvider);
  return LicenseService(
    ref.watch(localDbProvider),
    cloud: t is LicenseTransport ? t as LicenseTransport : null,
    // م355/ج-2 — النسخةُ الحقيقيةُ المثبَّتة (كانت `kAppStage` المجمَّدة على
    // «v78» — فكلُّ أجهزة الخادم تقول v78 ولا يُعرف من حُدِّث). في الاختبارات
    // (بلا `initAppVersion`) تسقط إلى `kAppStage` كما كان حرفياً.
  )..appVersion = appVersion;
});

// ── الشبكة الموحدة (م25 — توأم network.service.js) ─────────────────────────

/// حالة الاتصال الحية — «متصل الآن/غير متصل» في الهيدر وبوابة المحرك.
/// تُغذّى من خدمة NetworkStatus (وصلة + تأكيد وصول) — لا تُكتب من غيرها.
final onlineProvider = StateProvider<bool>((ref) => true);

/// م208 — طورُ الاتصال للواجهة **ثلاثيّ**: قبل أول حسمٍ حقيقي لا نقول
/// «متصل» ولا «غير متصل» — نقول «يحاول الاتصال».
///
/// ولماذا مزوّدٌ ثانٍ بدل تغيير [onlineProvider]: ذاك بوابةُ محرك المزامنة
/// (`isOnline`) وعقدُها ثنائيٌّ في عشرات المواضع؛ فتغييرُ نوعه يمسّ منطق
/// المزامنة كلَّه من أجل عرضٍ في الشريط. فالبوابةُ كما هي، والواجهةُ تقرأ
/// طورَها من هنا.
enum NetPhase { checking, online, offline }

final netPhaseProvider = StateProvider<NetPhase>((ref) => NetPhase.checking);

/// خدمة الشبكة الموحدة: حالة الوصلة (connectivity_plus) + تأكيد وصول
/// حقيقي بطلب HEAD إلى Supabase (مهلة 5 ثوانٍ، دورية 15 ثانية) — لأن
/// حالة الوصلة تكذب على أندرويد (واي-فاي بلا إنترنت). في الوضع المحلي
/// بلا خلفية: الوصلة تكفي (سلوك الأصل عند غياب SUPABASE_URL).
final networkStatusProvider = Provider<NetworkStatus>((ref) {
  final cfg = ref.watch(cloudConfigProvider);
  Future<bool> probe() async {
    if (cfg == null) return true; // محلي: الوصلة وحدها تكفي
    try {
      await http
          .head(Uri.parse('${cfg.supabaseUrl}/rest/v1/'))
          .timeout(networkPingTimeout);
      return true; // أي ردّ HTTP (حتى 401) = الخادم بلغ
    } catch (_) {
      return false;
    }
  }

  final svc = NetworkStatus(
    linkStream: Connectivity().onConnectivityChanged.map(
      (results) => results.any((r) => r != ConnectivityResult.none),
    ),
    probe: probe,
  );
  svc.listeners.add((v) {
    ref.read(onlineProvider.notifier).state = v;
    // م208 — الطورُ يُحسم مع أول بلاغٍ حقيقي، فلا يبقى «يتحقّق» معلّقاً.
    ref.read(netPhaseProvider.notifier).state = v
        ? NetPhase.online
        : NetPhase.offline;
  });
  svc.start();
  ref.onDispose(svc.dispose);
  return svc;
});

/// م-خروج آمن — حقبةُ الحساب مزوّداً (مرآة `currentAccountEpoch`). مسحُ بيانات
/// الحساب يرفعها فيُعاد بناءُ سياق المزامنة (ومعه المحرّك والأرشفة
/// وكلّ ما يراقبهما): السياقُ القديم يصير «منتهياً» فتُسقَط ردودُه المتأخرة
/// (انظر `account_epoch.dart`)، والجديد يبدأ بالحقبة الحاضرة.
final accountEpochProvider = StateProvider<int>((ref) => currentAccountEpoch);

/// م-خروج آمن — هل بوابة «لا خروج ولا تبديل حساب مع تغييرات معلّقة» فعّالة؟
///
/// فعّالة في الوضع السحابي وحده: هناك فقط ل«المعلّق» معنى (خادمٌ يستطيع
/// أن يستلمه فتُفتح البوابة). في الوضع المحلي بلا سحابة كلّ صفٍّ «متسخ»
/// إلى الأبد — بوابةٌ هناك تحبس الخروج والتبديل نهائياً، فيبقى سلوكُه
/// القائم حرفياً (الهاتف لا يمسح عند الخروج، وسطح المكتب يطلب تأكيداً
/// مكتوباً «احذف نهائياً»). مزوّدٌ مستقلّ كي تفعّله الاختبارات بلا خادم.
final accountPendingGateProvider = Provider<bool>(
  (ref) => ref.watch(cloudConfigProvider) != null,
);

final recycleCloudProvider=Provider<RecycleCloud?>((ref){
  if(ref.watch(cloudConfigProvider)==null)return null;
  final member=ref.watch(membershipProvider);
  if(member.locked||member.membership?.isOwner!=true)return null;
  final ctx=ref.watch(syncContextProvider);
  final api=ctx.transport;
  if(api is! RecycleApi||ctx.db.getOwnerUid()==null)return null;
  return RecycleCloud(ctx,api as RecycleApi);
});

final syncContextProvider = Provider<SyncContext>((ref) {
  // م-خروج آمن — سياقٌ جديد لكلّ حقبة حساب (القديم تُسقَط ردودُه المتأخرة).
  ref.watch(accountEpochProvider);
  final locked = ref.watch(membershipProvider.select((s) => s.locked));
  final context = SyncContext(
    db: ref.watch(localDbProvider),
    repos: ref.watch(reposProvider),
    transport: ref.watch(transportProvider),
    // بوابة المحرك — توأم getIsOnline: دورة أوفلاين تعود 'offline'
    // بلا نداء شبكة، ويستأنفها محفز إعادة الاتصال فور العودة.
    isOnline: () => ref.mounted && !locked && ref.read(onlineProvider),
    // م65 — عامل R2 مضبوط ⇒ مصغّرات الأشعة تُستثنى من حمولة المزامنة
    // (العامل يخدمها بـ`?v=thumb`). تُقرأ حيّةً فتعطيلُ R2 يعيدها فوراً.
    hasCloudImages: () => ref.read(cloudConfigProvider)?.hasImages ?? false,
    clinicPermissions: () {
      final member = ref.read(membershipProvider).membership;
      return member?.isClinicScoped == true ? member!.permissions : null;
    },
  );
  // Direct push/pull calls can bypass the engine's network check. Retire a
  // locked context permanently, including responses that race a later retry.
  if (locked) context.invalidate();
  ref.onDispose(context.invalidate);
  return context;
});

/// م70 — الأرشفة الباردة: لا تُبنى إلا بوضع سحابي كامل (ناقل Supabase
/// الذي ينفذ ArchiveTransport + عامل R2 للحزم). الوضع المحلي والمزيّفات
/// ⇒ null فتتعطل الميزة تلقائياً بلا شرط إضافي في أي مكان آخر.
final coldArchiveProvider = Provider<ColdArchive?>((ref) {
  final remote = ref.watch(r2ClientProvider);
  final transport = ref.watch(transportProvider);
  if (remote == null || transport is! ArchiveTransport) return null;
  return ColdArchive(
    ctx: ref.watch(syncContextProvider),
    remote: remote,
    transport: transport as ArchiveTransport,
  );
});

/// مخزن الأشعة المحلي (كان في xray_section — انتقل هنا ليشاركه خط الأنابيب).
final xrayStoreProvider = Provider<XrayStore>((ref) {
  final auth = ref.watch(authProvider);
  // م83 — الصور تدخل خزنة SQLCipher بالمفتاح نفسه. بلا مفتاح (اختبارات،
  // أو علم DB_PLAINTEXT) يبقى السلوك ملفّات كما كان حرفياً.
  final store = XrayStore(
    encryptionKey: ref.watch(dbEncryptionKeyProvider),
    repos: ref.watch(reposProvider),
    baseDir: ref.watch(dbDirProvider),
    uid: auth is SignedIn ? auth.user.uid : 'anon',
  );
  // مقبض الخزنة المشفَّرة يبقى مفتوحاً بين العمليات — يُغلق مع المزوّد.
  ref.onDispose(store.close);
  return store;
});

/// Normalizes an X-ray filename identically to the R2 worker's `safeSegment`
/// sanitization so Arabic / special-character filenames match on adoption.
String normalizeR2FileSegment(String fileName) {
  final cleaned = fileName.trim().replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
  return cleaned.isEmpty ? 'xray.jpg' : cleaned;
}

class _ProviderLifecycleObserver with WidgetsBindingObserver {
  _ProviderLifecycleObserver(this.onChanged);
  final void Function(AppLifecycleState state) onChanged;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) => onChanged(state);
}

void _attachLifecycleObserver(WidgetsBindingObserver observer) {
  try {
    WidgetsBinding.instance.addObserver(observer);
  } catch (_) {
    // Pure-Dart unit tests without an initialized WidgetsBinding.
  }
}

void _detachLifecycleObserver(WidgetsBindingObserver observer) {
  try {
    WidgetsBinding.instance.removeObserver(observer);
  } catch (_) {
    // Pure-Dart unit tests without an initialized WidgetsBinding.
  }
}

/// خط أنابيب الأشعة السحابي — null بلا عامل R2 (الوضع المحلي).
final xrayPipelineProvider = Provider<XrayPipeline?>((ref) {
  final remote = ref.watch(r2ClientProvider);
  if (remote == null) return null;
  final epoch = ref.watch(accountEpochProvider);
  return XrayPipeline(
    sessionAllowsWrite: () => ref.mounted && epoch == currentAccountEpoch &&
        ref.read(clinicMutationAllowedProvider),
    db: ref.watch(localDbProvider),
    repos: ref.watch(reposProvider),
    store: ref.watch(xrayStoreProvider),
    remote: remote,
    meter: ref.watch(storageMeterProvider), // م134 — حارس ومحاسب الحصة
    // م355/ج — لا إعادةَ تخطيطٍ في الإعدادات بعدُ (المعرضُ في جدول xrays
    // والصفُّ الجديدُ يحمل المفتاحَ والاسم) — نبضةُ عرضٍ فقط.
    remapConfigKey: (tempKey, serverKey, patient) {
      ref.read(xrayVersionProvider.notifier).state++;
    },
    // م378 — تبنّي كائنٍ رُفع ولم يُسجَّل نجاحُه (استجابةٌ ضائعة أو عمليةٌ
    // قُتلت). التهشيرُ يقع داخل `R2Client.list` كما في `upload` — مصدرُ
    // حقيقةٍ واحدٌ للبصمة، فلا يتباعد مسارُ الرفع عن مسار البحث.
    // (المزوّدُ يُعلَن بنوع الواجهة `XrayRemote?` كي تزيّفه الاختباراتُ،
    // و`list` خارجَها بقصد — فالتبنّي يعمل حين يكون الطرفُ عميلاً حقيقياً
    // وحدَه، ويبقى `null` في الوضع المحليّ فلا كلفةَ ولا سلوكَ جديد.)
    findUploaded: remote is! R2Client
        ? null
        : (patient, fileName) async {
            if (fileName.trim().isEmpty) return null;
            final target = normalizeR2FileSegment(fileName);
            for (final it in await remote.list(patient)) {
              if ((it.name == target || it.name == fileName) &&
                  it.key.isNotEmpty) {
                return it.key;
              }
            }
            return null;
          },
  );
});

/// عدّاد نسخة الأشعة — نظير xrayVersion: يقفز عند اكتمال/فشل استرجاع
/// مصغرة فيعاد بناء الشبكة (سبينر ← صورة/بلاطة حمراء).
final xrayVersionProvider = StateProvider<int>((ref) => 0);

/// م24 — عدد الصور بانتظار الرفع (توأم pendingUploadCount التفاعلي):
/// يتحدث بنبضة xrayVersion بعد كل التقاط/تصريف/حذف — تعرضه لافتة
/// الرئيسية «N صور بانتظار الرفع».
final pendingXrayUploadsProvider = Provider<int>((ref) {
  ref.watch(xrayVersionProvider);
  return ref.watch(reposProvider).xrays.getPendingUploads().length;
});

/// م24 — طابور الرفع التلقائي (توأم startUploadQueueListener): وحدة
/// تصريف واحدة أحادية الرحلة (رفع + حذف معلق + نبضة واجهة) يتشاركها
/// المحفزون الأربعة: البدء بعد الدخول، مؤقت الثلاثين ثانية، حافة عودة
/// الاتصال، وزر المزامنة اليدوي. null في الوضع المحلي (بلا عامل R2).
final xrayUploadQueueProvider = Provider<XrayUploadQueue?>((ref) {
  final pipeline = ref.watch(xrayPipelineProvider);
  if (pipeline == null) return null;
  final q = XrayUploadQueue(
    drain: () async {
      await pipeline.drainUploads();
      await pipeline.drainDeletes();
      // نبضة الواجهة: تحدّث اللافتة وشارات «بانتظار الرفع» والمعارض.
      ref.read(xrayVersionProvider.notifier).state++;
    },
  );
  var disposed = false;
  var pausedInBg = false;
  final lifecycleObs = _ProviderLifecycleObserver((state) {
    if (disposed) return;
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      if (q.running) {
        pausedInBg = true;
        q.stop();
      }
    } else if (state == AppLifecycleState.resumed) {
      if (!pausedInBg) return;
      pausedInBg = false;
      try {
        final signedIn = ref.read(authProvider) is SignedIn;
        final cloud = ref.read(cloudConfigProvider) != null;
        if (signedIn && cloud) q.start();
      } catch (_) {}
    }
  });
  _attachLifecycleObserver(lifecycleObs);
  ref.onDispose(() {
    disposed = true;
    _detachLifecycleObserver(lifecycleObs);
    q.stop();
  });
  return q;
});

/// مسترجِع المصغرات عند الطلب — null بلا عامل R2 (الوضع المحلي:
/// الغياب يظهر بلاطة فاشلة مباشرة كما لو تعذّر الجلب).
final xrayThumbRestorerProvider = Provider<XrayThumbRestorer?>((ref) {
  final remote = ref.watch(r2ClientProvider);
  if (remote == null) return null;
  return XrayThumbRestorer(
    store: ref.watch(xrayStoreProvider),
    remote: remote,
    onChange: () => ref.read(xrayVersionProvider.notifier).state++,
  );
});

/// G3 — دامجُ نبضات المزامنة (يُفرَّغ فوراً في الاختبارات بـ`flush()`).
final syncPulseCoalescerProvider = Provider<PulseCoalescer>((ref) {
  final c = PulseCoalescer((entities) {
    applySyncPulse(entities, (p) => ref.read(p.notifier).state++);
  });
  ref.onDispose(c.dispose);
  return c;
});

final syncEngineProvider = Provider<SyncEngine>((ref) {
  // م54 — قاعدة الاستطلاع تعود لأصل المحرك (٣٠ ثانية نشاطاً): كانت
  // تُحقن بـ syncMin (٣٠ دقيقة افتراضاً، أرضية ٥) فصار «الإيقاع السريع»
  // دقائق طويلة — يضيف المستخدم معالجة على جهاز ويفتح الآخر فلا يجدها.
  // syncMin يبقى محترماً لكن بمعناه الصحيح: **سقف** تراخي الخمول
  // (كل: N دقيقة كحد أقصى بين سحبَي خمول)، يُقرأ حياً عند كل نبضة
  // فيسري تغييره من الإعدادات فوراً بلا إعادة تشغيل.
  final engine = SyncEngine(
    ref.watch(syncContextProvider),
    idleCapMs: () {
      final cfgV = ref.read(reposProvider).settings.get('app.config');
      final syncMin = cfgV is Map
          ? (num.tryParse('${cfgV['syncMin'] ?? ''}') ?? 30)
          : 30;
      return (syncMin < 5 ? 5 : syncMin).toInt() * 60 * 1000;
    },
  );
  // م474 — توصيلُ البحثِ الاسميِّ البارد (كان نظيرُه الهاتفيُّ ميّتاً: خطّافٌ
  // لا يُسنَد — انظر م384): صندوقُ البحثِ بعد المهلةِ يسأل الخادمَ عند
  // الغيابِ المحليِّ التامّ، والمدموجُ يُبلَّغ بالإسقاطِ فتُعاد القراءةُ
  // تلقائياً. بلا شبكةٍ/علمٍ/دالّةٍ يبقى السلوكُ محلياً بحتاً كما كان.
  final coldRepos = ref.read(reposProvider);
  coldRepos.patients.coldNameSearch = (q) => engine.searchColdPatientsNow(q);
  // بوابةُ الشبكةِ نفسُها التي يستعملها المحرّك (`onlineProvider` — توأم
  // `syncContextProvider` أعلاه)، لا قراءةٌ جديدةٌ تُنشئ عقداً ثانياً.
  coldRepos.patients.isOnline = () {
    try {
      return ref.read(onlineProvider);
    } catch (_) {
      return false;
    }
  };
  // توصيل الإسقاط التفاعلي — سحبٌ دمج صفوفاً يجب أن يحدّث الواجهة كلها
  // (كان مفقوداً: أول دخول سحابي يسحب إعدادات الحساب وبياناته إلى القاعدة
  // ولا يظهر منها شيء حتى إعادة التشغيل). نبضات النسخ تعيد بناء الإسقاطات:
  // الإعدادات (بيت الحقول والهيدر) والسجلات والمالية والحجوزات والدور
  // وصور الأشعة — توأم «التحميل بعد المزامنة» في الأصل.
  // م193 — الشفاء الذاتي من تخبئةٍ باردة: أول رفض clinic_readonly من
  // الخادم يعيد تحقق الترخيص فوراً فتصل القائمة النشطة وتتلوّن الواجهة
  // رمادياً في منتصف الجلسة، ويُعلَم المستخدم أن تعديلات العيادة المقروءة
  // حُفظت محلياً ولن تُرفع.
  // م195 — تحقُّقٌ دوريّ خفيف للترخيص أثناء التشغيل: تغييرُ الخطة من
  // اللوحة يصل الجهازَ المفتوح خلال دقائق بدل انتظار إعادة التشغيل. لا
  // كلفة تُذكر (نداءٌ واحد كل نصف ساعة)، ويستفيد منه أيضاً كشفُ إبطال
  // الجلسة (م194) وفترةُ السماح.
  // H5 — النافذةُ المحلية: بعد دورةٍ ناجحة، وبعد مهلةِ خمولٍ، يُخلي المُخلي
  // الأشهرَ القديمة (مفتاحُ `localWindow` يُقرأ قبل كل دفعة). لا يُنادى في
  // الإقلاع أبداً (minUptime) ولا يعمل بلا مزامنةٍ ناجحةٍ ودفعٍ فارغ.
  var inWindowCallback = false;
  final windowEvictor = LocalWindowEvictor(
    ref.read(reposProvider),
    windowMonths: retainedPreviousMonths,
    snapshots: MoneySnapshotPortAdapter.factoryFor(ref.read(reposProvider)),
    config: () => ref.read(reposProvider).settings.assembledConfig(),
    lastSyncOk: () => !engine.ctx.isStaleEpoch && engine.getEngineStatus().phase != 'error',
    pendingPush: () => engine.getEngineStatus().pending,
    fullHistory: () => (engine.getEngineStatus().cursor ?? 0) > 0,
    isIdle: () =>
        inWindowCallback || engine.getEngineStatus().phase != 'running',
    // نفسُ قاعدة الشاشات (النِّسب مطفأة ⇒ 0) — مصدرٌ واحد.
    doctorPct: () => moneyDoctorPctOf(
      ref.read(reposProvider).settings.assembledConfig(),
      ref.read(ratesEnabledProvider),
    ),
    // بلا قناةِ جلبٍ لا استرجاعَ ⇒ لا إخلاء.
    canRestore: () => ref.read(apptRangeFetcherProvider) != null,
    // نبضُ كلِّ المراجع لتتحدّث الشاشاتُ المفتوحة بعد كلِّ شهرٍ مُخلى.
    onMonthEvicted: (_) {
      // Eviction touches only records, prosthetics and expenses.
      for (final p in revsForSyncEntities({'records','prosthetics','expenses'})) {
        ref.read(p.notifier).state++;
      }
    },
  );
  // S5 — المُخلي بعد دورةٍ ناجحة، بحدٍّ أقصى مرةً كلَّ 10 دقائق. بلا مؤقّت
  // (لا مؤقّتَ عالقاً بعد التخلّص): شروطُه كلُّها داخله (مدةُ التشغيل ≥ 120 ث،
  // لا دفعَ معلّق، المحرّكُ خامل، مفتاحُ الإطفاء، قناةُ الجلب).
  var lastWindowRunMs = 0;
  var lastRecycle=0;
  engine.onCycleComplete = () async {
    final nowWin = DateTime.now().millisecondsSinceEpoch;
    if(!engine.ctx.isStaleEpoch && ref.mounted && (nowWin-lastRecycle>5*60*1000||hasPendingTrash(engine.ctx.db))){
      lastRecycle=nowWin;
      if(ref.read(cloudConfigProvider)==null){
        expireLocalTrash(engine.ctx.repos);
      }else{
        final bin=ref.read(recycleCloudProvider);
        if(bin!=null)unawaited(bin.sync().catchError((Object _){}));
      }
    }
    if (nowWin - lastWindowRunMs >= 10 * 60 * 1000) {
      // المحرّكُ ينتظر هذا الخطّاف ⇒ لا كتابةَ مزامنةٍ متزامنة مع الإخلاء
      // (معاملاتُه متزامنة)؛ فهو «خاملٌ» فعلياً طوال النداء.
      inWindowCallback = true;
      try {
        final report = await windowEvictor.onIdle();
        if (report.stopped != 'boot') lastWindowRunMs = nowWin;
      } catch (_) {
        /* أفضلُ جهد — لا حذفَ عند الشك */
      } finally {
        inWindowCallback = false;
      }
    }
    // R2 — لقطاتُ المال تُبنى على الخادم (pg_cron، هجرة 0134)؛ لم يعد العميلُ
    // يرفعها، فلا دورةَ فاشلةَ تُعاد في كل مزامنة.
    // م-عزل — تجديد العضوية بعد كل مزامنةٍ ناجحة (بحدّ 12 ساعة داخله).
    // لا يرمي ولا ينتظره أحد.
    unawaited(ref.read(membershipProvider.notifier).renewIfDue());
    final last = ref.read(_lastLicenseProbeProvider);
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - last < 30 * 60 * 1000) return;
    ref.read(_lastLicenseProbeProvider.notifier).state = now;
    try {
      final license = await ref.read(licenseServiceProvider).evaluate();
      if (!ref.mounted || engine.ctx.isStaleEpoch) return;
      ref.read(currentLicenseProvider.notifier).state = license;
      ref.read(clinicAccessRevProvider.notifier).state++;
      if (license.result == LicenseGateResult.sessionRevoked) {
        await ref.read(authProvider.notifier).logout();
      }
    } catch (_) {
      /* أوفلاين — التخبئة تحكم */
    }
  };
  // م-عزل — الخادم أوقف هذا الحساب: يُحفظ القفل (والمحرّك أوقف نفسه).
  engine.onMembershipRevoked = () async {
    ref.read(membershipProvider.notifier).markRevoked();
  };
  engine.onReadonlyRejected = (count) async {
    try {
      final license = await ref.read(licenseServiceProvider).evaluate();
      if (!ref.mounted || engine.ctx.isStaleEpoch) return;
      ref.read(currentLicenseProvider.notifier).state = license;
      if (license.result == LicenseGateResult.sessionRevoked) {
        await ref.read(authProvider.notifier).logout();
        return;
      }
    } catch (_) {
      /* أوفلاين — التخبئة القائمة تبقى */
    }
    ref.read(clinicAccessRevProvider.notifier).state++;
    ref.read(readonlyRejectedNoticeProvider.notifier).state = count;
  };
  // G3 — نبضاتٌ موجَّهةٌ بالكيان + مدموجةٌ (250ms): عدّةُ صفحاتٍ/دوراتٍ
  // متقاربةٌ ⇒ إعادةُ حسابٍ واحدة، وجدولٌ لا يخصّ الشاشةَ لا يُعيد رسمها.
  final pulses = ref.read(syncPulseCoalescerProvider);
  engine.ctx.onLedgerReceipt = (entities) {
    if (ref.mounted && !engine.ctx.isStaleEpoch) pulses.add(entities);
  };
  engine.projectionListeners.add((info) {
    if (isConfigClassPulse(info.entities)) {
      applyConfigPulse((p) => ref.read(p.notifier).state++);
    }
    pulses.add(info.entities);
    // A selected-file read must never start a whole-registry write.
    if (info.reason == 'cold-search' || info.reason == 'cold-history') return;
    // م56 — مصالحة ترقيم الدور بعد دورة دمجت صفوفاً (توأم initQueueSync
    // في الأصل): جهازان أضافا/رتّبا معاً يتقاربان على نفس الأرقام بلا
    // تأرجح. idempotent فلا كتابة بعد التقارب. أفضل جهد — لا يفشل الإسقاط.
    try {
      if (info.entities.isEmpty || info.entities.contains('queue_patients')) {
        (ref.read(queueViewProvider.notifier)).reconcileNumbers();
      }
    } catch (_) {
      /* لا لوحة مفتوحة أو خطأ عابر */
    }
    // ══════════════════════════════════════════════════════════════════
    //  م387 — 🔴 **الترقيمُ التلقائيُّ يجري هنا: بعد المزامنة لا قبلها**
    // ══════════════════════════════════════════════════════════════════
    //
    //  العطبُ المقيسُ: كان الاكتساحُ يُنادى في بوابة الدخول وحدَها
    //  (`post_login_gate`) — أي **قبل** أوّلِ مزامنة. فعلى تركيبٍ جديد:
    //    ① يدخل المستخدمُ ← جدولُ المرضى **فارغٌ تماماً**
    //    ② الاكتساحُ يمسح فيجد صفراً ⇒ **يمنح صفرَ رقم**
    //    ③ ثمّ تصل مئاتُ المرضى بالمزامنة — **كلُّهم بلا أرقام**
    //  ⇒ لا رقمَ يظهر إلا في الدخولِ التالي. وهو بلاغُ المالك حرفياً:
    //     «مافي تغيرات جديدة... توليدُ الكود مافي».
    //
    //  ولم يمسكه اختباري لأنّه كان يزرع المرضى **ثمّ** ينادي الدالّةَ
    //  مباشرةً — فلم يرَ الترتيبَ إطلاقاً. خطأُ منهجٍ لا سهو.
    //
    //  ⇒ والموضعُ الصحيحُ هذا: نبضةُ **ما بعد السحب** تجري بعد كلِّ دورةٍ
    //  دمجت صفوفاً — فمريضٌ وصل من جهازٍ آخرَ يُمنح رقمَه في اللحظة نفسِها،
    //  ولا ينتظر دخولاً جديداً. ونظيرُه `reconcileNumbers` أعلاه: مصالحةٌ
    //  متكرّرةُ الأمان بعد الدمج — النمطُ نفسُه حرفياً.
    //
    //  🔴 وهي **متكرّرةُ الأمان وصامتةٌ ولا تُسقط الإسقاط**: من له رقمٌ لا
    //  يظهر في استعلامها أصلاً، ووضعُ القراءة يوقفها بهدوء، وأيُّ استثناءٍ
    //  يُلتقط — فتهيئةُ بياناتٍ خلفيةٌ لا يجوز أن تُعطّل دورةَ مزامنة.
    //  🔴 و**مؤجَّلٌ خارجَ مرحلةِ البناء** (`Future.microtask`): نبضةُ ما
    //  بعد السحب قد تجري داخلَ بناءِ ودجةٍ، وكتابةُ صفوفٍ فيها تُنتج
    //  «setState() called during build» فتسقط الشاشة. قِيس ذلك فعلاً
    //  (اختبارُ م17 سقط) — وهو نفسُ درسِ المشروع في `dispose`: يُؤجَّل
    //  العملُ إلى ما بعد الإطار لا يُنفَّذ داخلَه.
    Future.microtask(() {
      try {
        if (engine.ctx.isStaleEpoch || ref.read(subscriptionReadOnlyProvider) ||
            ref.read(membershipProvider).membership?.isClinicScoped == true) {
          return;
        }
        ref.read(reposProvider).patients.assignMissingFileCodes(
            fingerprint: HardwareId.raw ?? '');
      } catch (_) {
        /* تهيئةٌ خلفية — لا تُعطّل المزامنة */
      }
    });
  });
  // م70 — الأرشفة الباردة التلقائية: بعد كل دورة مكتملة، مرة كل ٣٠ يوماً
  // كحد أقصى. القراءة كسولة عند كل نبضة (لا التقاط) فتغيير الإعداد أو
  // الحساب أو تعطيل R2 يسري فوراً؛ وnull (وضع محلي/بلا عامل) = لا عمل.
  final archiveScheduler = ArchiveScheduler(
    archiveOf: () => ref.read(coldArchiveProvider),
  );
  engine.statusListeners.add(archiveScheduler.onEngineStatus);
  // م71 — احتفاظ المواعيد: كنسة يومية (شطب الماضي الأقدم من أسبوع) وحذف
  // فعلي أسبوعي للشواهد القديمة. مستقلة عن R2 عمداً — تعمل بأي وضع سحابي
  // (المنفذ هو الناقل نفسه)، وبالوضع المحلي تصمت خطوة الحذف الخادمي فقط.
  final tp = ref.read(transportProvider);
  final retention = RetentionSweeper(
    ctx: ref.read(syncContextProvider),
    purge: tp is TombstonePurge ? tp as TombstonePurge : null,
  );
  engine.statusListeners.add(retention.onEngineStatus);
  // م79 — دافع سجلّ التدقيق: يلتصق بنبضة اكتمال الدورة كما تفعل الأرشفة
  // والاحتفاظ. القراءة كسولة عند كل نبضة، فالوضع المحلي (ناقل لا ينفّذ
  // AuditTransport) يعني تراكم القيود محلياً بلا دفع — وهو سلوك مقصود:
  // السجلّ يبقى كاملاً على الجهاز، وينقصه حارس الخادم فقط.
  final auditPusher = AuditPusher(
    db: ref.read(localDbProvider),
    transportOf: () {
      final t = ref.read(transportProvider);
      return t is AuditTransport ? t as AuditTransport : null;
    },
  );
  engine.statusListeners.add(auditPusher.onEngineStatus);

  // م331 — رفعُ الأخطاء: نفسُ نبضة `AuditPusher` ونفسُ فلسفته (أفضلُ جهد،
  // لا يعطّل مزامنةً). والملفُّ هو الطابور — انظر رأس `error_push.dart`.
  //
  // 🔴 `logText` تُقرأ **عند كلِّ دورة** لا مرّةً: الملفُّ ينمو ويُقصّ بين
  // الدورات، ونسخةٌ محفوظةٌ منه تُجمّد الأخطاءَ عند لحظةِ التركيب.
  final errorDb = ref.read(localDbProvider);
  final errorPusher = ErrorPusher(
    logText: () {
      final f = errorLogFile(ref.read(dbDirProvider));
      return (f != null && f.existsSync()) ? f.readAsStringSync() : '';
    },
    transportOf: () {
      final t = ref.read(transportProvider);
      return t is ErrorTransport ? t as ErrorTransport : null;
    },
    markerOf: () => '${getMetaValue(errorDb, kErrorPushMarkerKey) ?? ''}',
    saveMarker: (v) => setMetaValue(errorDb, kErrorPushMarkerKey, v),
    deviceId: errorDb.deviceId,
    version: appVersion,
    platform: Platform.operatingSystem,
    enabled: () => errorReportingEnabled(ref.read(appConfigProvider)),
  );
  engine.statusListeners.add(errorPusher.onEngineStatus);

  // م472/P0 — نشاطٌ حيّ للواجهة من نبضات المحرّك نفسِها (بلا استعلامٍ جديد):
  // active تصف العمل الجاري فقط؛ الاكتمال والفشل والإيقاف يعيدان اسم
  // المركز فوراً. الانتظار حتى إعادة المحاولة ليس تحميلاً، وrows تراكميّة.
  final syncAct = ref.read(syncActivityProvider.notifier);
  engine.statusListeners.add((s) {
    final cur = syncAct.state;
    var active = cur.active;
    // م-تبديل: مدمَجُ الدورةِ الأخيرةِ (لا التراكميَّ — فالتراكميُّ لا
    // يُصفَّر أبداً، وعتبةٌ عليه تُظهر المؤشّرَ في كلِّ دورةٍ تافهةٍ بعد
    // أوّلِ مزامنةٍ كبيرة). عند البدءِ يُحفَظ السابقُ (استمرارُ السلسلةِ
    // يُعرَض فوراً)، وعند الاكتمالِ يُحفَظ مدمَجُها.
    var merged = cur.merged;
    // R4 — الشريطُ يظهر **فقط** أثناء طور التمهيد؛ أيُّ طورٍ آخر (اكتمال،
    // خطأ، خمول، إيقاف) يُخفيه — فلا يعلق شريطٌ دوّارٌ على الشاشة.
    final b = s.phase == 'bootstrap' ? s.boot : null;
    if (!engine.ctx.isStaleEpoch && ref.read(initialDataPendingProvider) &&
        (b?.coreReady == true || (s.phase == 'complete' &&
         getMetaValue(engine.ctx.db, cursorKey) != null &&
         '${getMetaValue(engine.ctx.db, pullResumeKey) ?? ''}'.isEmpty))) {
      ref.read(initialDataPendingProvider.notifier).state = false;
    }
    final next = (b == null || b.done) ? null : b;
    if (ref.read(bootstrapProgressProvider) != next) {
      ref.read(bootstrapProgressProvider.notifier).state = next;
    }
    if (s.phase == 'start' || s.phase == 'bootstrap') {
      active = true;
    } else if (s.phase == 'complete' ||
        s.phase == 'error' ||
        s.phase == 'revoked' ||
        s.phase == 'stopped') {
      active = false;
      merged = s.merged ?? (s.phase == 'complete' ? 0 : merged);
    }
    syncAct.state = (
      rows: s.syncedTotal ?? cur.rows,
      active: active,
      merged: merged,
    );
  });

  var disposed = false;
  var pausedInBg = false;
  final lifecycleObs = _ProviderLifecycleObserver((state) {
    if (disposed) return;
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      try {
        final signedIn = ref.read(authProvider) is SignedIn;
        final cloud = ref.read(cloudConfigProvider) != null;
        final wantAuto = ref.read(appConfigProvider)['autoSync'] != false;
        if (signedIn && cloud && wantAuto && !engine.membershipRevoked) {
          pausedInBg = true;
          engine.stopEngine();
        }
      } catch (_) {}
    } else if (state == AppLifecycleState.resumed) {
      if (!pausedInBg) return;
      pausedInBg = false;
      try {
        final signedIn = ref.read(authProvider) is SignedIn;
        final cloud = ref.read(cloudConfigProvider) != null;
        final wantAuto = ref.read(appConfigProvider)['autoSync'] != false;
        if (signedIn && cloud && wantAuto && !engine.membershipRevoked) {
          engine.startEngine();
        }
      } catch (_) {}
    }
  });
  _attachLifecycleObserver(lifecycleObs);

  ref.onDispose(() {
    disposed = true;
    _detachLifecycleObserver(lifecycleObs);
    engine.stopEngine(emitStatus: false);
  });
  return engine;
});

/// محفّز إعادة الاتصال — توأم onNetworkChange في الأصل: عودة الشبكة تركل
/// دورة مزامنة (وتصريف صور أفضل-جهد) بعد توهين ثانيتين، بدل انتظار نبضة
/// الاستطلاع (٣٠ث حتى ٥ دقائق في الخمول). محفّز فقط — بوابة isOnline تبقى
/// متفائلة فلا يستطيع قارئ شبكة مخطئ منع المزامنة. لا يُبنى إلا في وضع
/// السحابة؛ تفعيله كسول من الصدفة بعد أول إطار.
final reconnectKickProvider = Provider<ReconnectKick?>((ref) {
  if (ref.watch(cloudConfigProvider) == null) return null;
  final engine = ref.watch(syncEngineProvider);
  final kick = ReconnectKick(() {
    if (engine.ctx.isStaleEpoch || ref.read(authProvider) is! SignedIn) return;
    engine.onReconnect();
    // تصريف صور الأشعة بعد عودة الاتصال — عبر الطابور أحادي الرحلة
    // (توأم مستمع online في الأصل: نفس التشغيلة يتشاركها الجميع).
    ref.read(xrayUploadQueueProvider)?.drainNow();
  });
  // م25 — مصدر واحد: يستهلك خدمة الشبكة الموحدة (وصلة + وصول مؤكد)
  // بدل اشتراك خاص بالوصلة الخام — توأم اشتراك onNetworkChange بالخدمة.
  final net = ref.watch(networkStatusProvider);
  var disconnected = !net.online;
  void onNet(bool online) {
    if (!online) disconnected = true;
    if (!disconnected) return;
    kick.onEvent(online);
    if (online) disconnected = false;
  }
  net.listeners.add(onNet);
  ref.onDispose(() {
    net.listeners.remove(onNet);
    kick.dispose();
  });
  return kick;
});

/// المزامنة التلقائية — توأم autoSync/syncMin: دالة صريحة **لا موفر
/// تفاعلي** (مراقبة configRev من الصدفة كانت تستأنف اشتراكاً موقوفاً وسط
/// انتقال المسارات فترمي تأكيد Riverpod). تُستدعى بعد الإطار من الصدفة
/// وبعد كل تغيير إعدادات — startEngine idempotent فالتكرار آمن.
void applyAutoSync(dynamic ref) {
  // تفعيل خدمة الشبكة الموحدة (هيدر «متصل الآن» وبوابة المحرك) كسولاً —
  // في كل الأوضاع؛ ومحفز إعادة الاتصال (وضع السحابة فقط).
  ref.read(networkStatusProvider);
  ref.read(reconnectKickProvider);
  final engine = ref.read(syncEngineProvider) as SyncEngine;
  final signedIn = ref.read(authProvider) is SignedIn;
  final cloud = ref.read(cloudConfigProvider) != null;
  final cfg = ref.read(appConfigProvider) as Map;
  final wantAuto = cfg['autoSync'] != false;
  // م24 — طابور رفع الصور يعمل مع الدخول في وضع السحابة (توأم استدعاء
  // startUploadQueueListener عند الإقلاع في الأصل): تصريف فوري + مؤقت
  // ثلاثين ثانية. يقف مع الخروج/فقد وضع السحابة.
  final queue = ref.read(xrayUploadQueueProvider) as XrayUploadQueue?;
  if (signedIn && cloud) {
    queue?.start();
  } else {
    queue?.stop();
  }
  // م355/أ — ردمُ جدول الأشعة من الإعدادات (اسمُ الصورة + الصفوفُ الغائبة)
  // مرةً لكل (حساب، بصمةِ الإعدادات) — في كل الأوضاع لا السحابيِّ وحدَه،
  // وبلا أن يُسقط الإقلاعَ إن رمى (أفضلُ جهد).
  if (signedIn) {
    try {
      final auth = ref.read(authProvider) as SignedIn;
      runXrayBackfillIfNeeded(
        db: ref.read(localDbProvider) as LocalDb,
        repos: ref.read(reposProvider) as Repositories,
        uid: auth.user.uid,
        meter: ref.read(storageMeterProvider) as StorageMeter,
      );
    } catch (_) {
      /* لا يمسّ الإقلاع */
    }
  }
  if (signedIn && cloud && wantAuto) {
    engine.startEngine();
  } else {
    engine.stopEngine();
  }
}

/// م54 — ركلة «لحظة حضور»: دورة مزامنة فورية عند استئناف التطبيق من
/// الخلفية وعند فتح شاشة الإعدادات. المؤقّت الدوري وحده كان يترك الجهاز
/// المستقبِل أعمى عن تغييرات الجهاز الآخر حتى نبضته التالية (دقائق) —
/// بينما المستخدم يفتح التطبيق الآن ليرى ما أضافه هناك. تحترم شروط
/// applyAutoSync نفسها (دخول + سحابة + مزامنة تلقائية مفعلة) فلا تعمل
/// في الوضع المحلي ولا لمن أوقف المزامنة التلقائية (له زر «مزامنة»).
void kickPresenceSync(dynamic ref) {
  final signedIn = ref.read(authProvider) is SignedIn;
  final cloud = ref.read(cloudConfigProvider) != null;
  final cfg = ref.read(appConfigProvider) as Map;
  final wantAuto = cfg['autoSync'] != false;
  if (!signedIn || !cloud || !wantAuto) return;
  (ref.read(syncEngineProvider) as SyncEngine).kickSync(0);
}

/// م472/P0 — نشاطُ المزامنة الحيّ للواجهة (تقدّمٌ رقميّ صادق).
///
/// `rows` تراكميّةٌ منذ بدء المحرّك (لا تُصفَّر إلا بإعادة تشغيله)، و`active`
/// تعني دورةً قيد التنفيذ (لا انتظارَ إعادة المحاولة). تُغذّى من نبضات المحرّك نفسِها
/// (لا استعلامَ إضافيّ ولا كلفة).
typedef SyncActivity = ({int rows, bool active, int merged});

/// R4 — تقدّمُ التمهيد الأول (null خارجه). يغذّي شريط «جارٍ تجهيز بياناتك».
final bootstrapProgressProvider = StateProvider<BootstrapProgress?>(
  (ref) => null,
);

final syncActivityProvider = StateProvider<SyncActivity>(
  (ref) => (rows: 0, active: false, merged: 0),
);

/// حالة مزامنة حية للواجهة (عداد المعلق + جارية الآن).
class SyncUiState {
  const SyncUiState({this.syncing = false, this.pending = 0, this.lastOk});

  final bool syncing;
  final int pending;
  final DateTime? lastOk;
}

class SyncUiController extends Notifier<SyncUiState> {
  @override
  SyncUiState build() {
    ref.watch(accountEpochProvider);
    ref.watch(syncEngineProvider);
    _flight = null;
    return const SyncUiState();
  }

  Future<void>? _flight;

  Future<void> manualSync() {
    final current = _flight;
    if (current != null) return current;
    final engine = ref.read(syncEngineProvider);
    late final Future<void> request;
    request = Future.microtask(() => _sync(engine)).whenComplete(() {
      if (identical(request, _flight)) _flight = null;
    });
    return _flight = request;
  }

  Future<void> _sync(SyncEngine engine) async {
    bool current() => ref.mounted && !engine.ctx.isStaleEpoch &&
        identical(engine, ref.read(syncEngineProvider));
    if (!current()) return;
    state = SyncUiState(syncing:true,pending:state.pending,lastOk:state.lastOk);
    var succeeded=false;
    try {
      final result=await engine.syncNow();
      if (!current()) return;
      succeeded=result.ok;
      if (result.ok) {
        try {
          await ref.read(xrayUploadQueueProvider)?.drainNow();
        } catch (_) { /* uploads have their own retry queue */ }
      }
    } finally {
      if(current()){
        final status=engine.getEngineStatus();
        state=SyncUiState(pending:status.pending,
          lastOk:succeeded && status.pending==0 && status.quarantined==0
              ? DateTime.now():state.lastOk);
      }
    }
  }
}

final syncUiProvider = NotifierProvider<SyncUiController, SyncUiState>(
  SyncUiController.new,
);

// ── المصادقة ────────────────────────────────────────────────────────────────

/// المصادقة: Supabase في الوضع السحابي وإلا المحلية — الواجهة واحدة.
final authServiceProvider = Provider<AuthService>((ref) {
  final supabase = ref.watch(supabaseAuthProvider);
  return supabase ?? LocalAuthService(ref.watch(localDbProvider));
});

sealed class AuthState {
  const AuthState();
}

class SignedOut extends AuthState {
  const SignedOut();
}

class SignedIn extends AuthState {
  const SignedIn(this.user);

  final AuthUser user;
}

class AuthController extends Notifier<AuthState> {
  /// م31 — هل هذا دخولٌ صريح للتو؟ (يقود شاشة الترحيب في البوابة). استعادة
  /// الجلسة عند فتح التطبيق = false فلا ترحيب متكرر؛ login/register = true.
  bool justLoggedIn = false;

  @override
  AuthState build() {
    final service = ref.watch(authServiceProvider);
    // م-خروج آمن — 🔴 مسحٌ انقطع (قتلُ العملية أو انقطاع الكهرباء أثناء
    // الخروج/التبديل) يُتَمّ **قبل** فتح أيّ بيانات حساب، ثم تُغلق الجلسة:
    // المستخدم قصد الخروج، والعلامة لا تُكتب إلا بعد بوابةٍ نظيفة.
    if (_resumeInterruptedWipe()) {
      _signOutServiceQuietly(service);
      justLoggedIn = false;
      return const SignedOut();
    }
    final restored = service.restoreSession();
    if (restored != null) {
      // عزل الحسابات: نفس ما يفعله setRepositoryOwner بعد استرجاع الجلسة.
      final db = ref.read(localDbProvider);
      if(ref.read(accountPendingGateProvider)&&((lastUid(db)!=null&&lastUid(db)!=restored.uid)||getMetaValue(db,signOutOwnerKey)!=null)){
        _signOutServiceQuietly(service);
        return const SignedOut();
      }
      db.setOwnerUid(restored.uid);
      if(ref.read(accountPendingGateProvider)){
        try {resumeSignedOutWork(db,restored.uid,ref.read(dbDirProvider));} catch(_){
          db.setOwnerUid(null);_signOutServiceQuietly(service);return const SignedOut();
        }
      }
      // م33 — تعافي الملكية: آخر حساب غير مسجل (جهاز من عهد ما قبل
      // التتبع) ⇒ ختم/تطهير الصفوف بلا مالك وصفوف الحسابات الأخرى
      // وتصفير المؤشر — فلا تظهر عيادات/سجلات حساب قديم بعد الفتح.
      if (lastUid(db) == null) {
        // م-خروج آمن — صفوفٌ متسخة **لحسابٍ آخر** (مالكٌ مختلف): لا تُحذف
        // (لا نسخة لها على الخادم) ولا تُدفع تحت هذا الحساب (الدفع
        // لا يصفّي بالمالك). فلا تُستعاد الجلسة؛ والدخول التالي يصطدم
        // بالبوابة نفسها في [_handleAccountSwitch] ويرى رسالتها.
        if (ref.read(accountPendingGateProvider) &&
            !countForeignPending(
              db,
              restored.uid,
              includeOwnerless: false,
            ).isClean) {
          db.setOwnerUid(null);
          _signOutServiceQuietly(service);
          justLoggedIn = false;
          return const SignedOut();
        }
        healOwnershipAtBoot(
          db,
          restored.uid,
          cloud: ref.read(cloudConfigProvider) != null,
        );
      }
      justLoggedIn = false;
      return SignedIn(restored);
    }
    return const SignedOut();
  }

  /// م-خروج آمن — إتمامُ مسحٍ انقطع (علامة `account.wipe_pending`). يعيد true
  /// إن كانت ثمّة علامة وجرى المسح (فتُغلق الجلسة). لا يرفع حقبةً هنا:
  /// نحن داخل بناء مزوّد (تعديل مزوّدٍ آخر ممنوع)، ولا طلب شبكةٍ معلّق
  /// عند الإقلاع أصلاً.
  bool _resumeInterruptedWipe() {
    try {
      final db = ref.read(localDbProvider);
      if (!hasPendingAccountWipe(db)) return false;
      final report = resumePendingAccountWipe(
        db,
        dataDir: ref.read(dbDirProvider),
      );
      if (report == null || report.blocked) return false;
      if (!report.clean) {
        recordError(
          StateError('account wipe resume incomplete: ${report.errors.length}'),
          StackTrace.current,
          context: 'account-wipe:resume',
        );
      }
      return true;
    } catch (e, st) {
      recordError(e, st, context: 'account-wipe:resume');
      return false;
    }
  }

  /// إغلاقُ جلسة المزوّد أفضلَ جهد — لا يرمي ولا يُنتظَر.
  void _signOutServiceQuietly(AuthService service) {
    try {
      unawaited(service.logout().catchError((Object _) {}));
    } catch (_) {
      /* أفضل جهد */
    }
  }

  /// كشف التبديل السلطوي + مسح بيانات الحساب السابق (دلالات clearLocalData):
  /// دخول uid يختلف عن آخر uid عرف الجهاز ⇒ مسح كامل قبل تثبيت الملكية،
  /// فلا تتسرب بيانات الحساب القديم إلى الجديد. نفس المستخدم ⇒ لا مسح
  /// (offline-first: بياناته تبقى). آخر حساب غير مسجل ⇒ تعافي الملكية م33.
  ///
  /// م-خروج آمن (قرار المالك) — في الوضع السحابي ([accountPendingGateProvider])
  /// 🔴 **لا مسح فوق تغييراتٍ لم تُرفع**: حسابٌ سابق لديه معلّق ⇒ يُرمى
  /// [AccountSwitchBlocked] **قبل** أي لمس للقاعدة، ويُطلب من المستخدم العودة
  /// للحساب السابق ليُكمل المزامنة. ونظيفٌ ⇒ مسحٌ كامل قابل للاستئناف
  /// ([wipeAccountLocalData]). الوضع المحلي يبقى على سلوكه القائم حرفياً.
  void _handleAccountSwitch(String uid) {
    final db = ref.read(localDbProvider);
    final prev = lastUid(db);
    final gate = ref.read(accountPendingGateProvider);
    if (prev == null || prev.isEmpty) {
      // م-خروج آمن — متسخةٌ مجهولة المصدر (بلا مالك أو لحسابٍ آخر) لا
      // تُحذف ولا تُنسب لهذا الحساب: يُمنع الدخول فوقها.
      if (gate) {
        final foreign = countForeignPending(db, uid);
        if (!foreign.isClean) throw AccountSwitchBlocked(foreign);
      }
      // دخول جديد بلا استمرارية جلسة ⇒ لا ادعاء للمتسخة (claimDirty=false).
      healOwnershipAtBoot(
        db,
        uid,
        cloud: ref.read(cloudConfigProvider) != null,
        claimDirty: false,
      );
      return; // healOwnershipAtBoot سجّل آخر حساب.
    }
    if (prev != uid) {
      if (gate) {
        if(state is SignedOut && getMetaValue(db,signOutOwnerKey)==prev && !countAccountPending(db).isClean){
          parkSignedOutWork(db,prev,ref.read(dbDirProvider));
        }
        final report = _wipeAccountForChange();
        if (report.blocked) throw AccountSwitchBlocked(report.pending);
        if (!report.clean) throw const AccountSwitchBlocked.incomplete();
        setLastUid(db, uid);
        // المسح اكتمل وسُجّل الحساب الجديد ⇒ لا معنى للعلامة بعده.
        clearAccountWipeMarker(db);
        return;
      }
      wipeAllAccountData(db);
      _wipeXrayImages();
    }
    setLastUid(db, uid);
  }

  /// م-خروج آمن — المسحُ الموحّد للخروج والتبديل (هاتف سحابي):
  ///   ① البوابة: أيّ معلّق ⇒ تقريرٌ «مرفوض» ولا يُلمس شيء.
  ///   ② إيقاف المحرّك وطابور رفع الصور (لا دورة جديدة تبدأ).
  ///   ③ حقبةٌ جديدة: كلّ ردٍّ شبكيٍّ متأخر للسياق القديم يُسقَط.
  ///   ④ المسح الكامل بالعلامة (تبقى حتى يُتمّ المستدعي ما بعده).
  ///   ⑤ إبطال حالة الحساب في الذاكرة ونبض الإسقاطات.
  /// متزامنٌ بلا `await` بين العدّ والمسح — فلا تتسلّل كتابةٌ بينهما.
  AccountWipeReport _wipeAccountForChange() {
    final db = ref.read(localDbProvider);
    final pending = countAccountPending(db);
    if (!pending.isClean) return AccountWipeReport(pending: pending);
    try {
      ref.read(xrayUploadQueueProvider)?.stop();
    } catch (_) {
      /* وضع محلي أو طابور غير مبني */
    }
    try {
      ref.read(syncEngineProvider).stopEngine();
    } catch (_) {
      /* محرّك غير جاهز */
    }
    ref.read(accountEpochProvider.notifier).state = bumpAccountEpoch();
    final report = wipeAccountLocalData(
      db,
      dataDir: ref.read(dbDirProvider),
      clearMarkerWhenDone: false,
    );
    if (report.blocked) return report;
    if (!report.clean) {
      recordError(
        StateError('account wipe incomplete: ${report.errors.length}'),
        StackTrace.current,
        context: 'account-wipe',
      );
    }
    _resetAccountScopedState();
    return report;
  }

  /// م-خروج آمن — حالةُ الحساب في الذاكرة: مزوّدات بلا اعتمادٍ على القاعدة
  /// (نصّ البحث، العيادة المفتوحة، المسوّدات، الموعد المنسوخ...) تُبطَل
  /// صراحةً، والمشتقّة من القاعدة تُنبَض بنبضات الإسقاط نفسها التي يستعملها
  /// المحرّك. ولا يُبطَل هنا ما يراقب [authProvider] (مثل `xrayStoreProvider`)
  /// — دورةُ اعتماد؛ تغيّرُ حالة المصادقة يُعيد بناءه وحده.
  void _resetAccountScopedState() {
    ref.invalidate(storageMeterProvider);
    ref.invalidate(licenseServiceProvider);
    ref.invalidate(currentLicenseProvider);
    ref.invalidate(clinicAccessProvider);
    ref.invalidate(patientSearchProvider);
    ref.invalidate(openClinicProvider);
    ref.invalidate(addVisitDraftProvider);
    ref.invalidate(followUpDraftProvider);
    ref.invalidate(apptGoDayProvider);
    ref.invalidate(apptGoFocusProvider);
    ref.invalidate(apptCopiedAppointmentProvider);
    ref.invalidate(apptBookDraftProvider);
    ref.invalidate(apptClinicProvider);
    // مراجعة wave A — المرحلة 6: نطاقُ قراءة الهاتف و«القادمة» وقناةُ جلب
    // الأسبوع البعيد (سجلُّ الأسابيع المجلوبة في sync_meta يُمسح مع الجداول).
    ref.invalidate(apptPhoneRangeRowsProvider);
    ref.invalidate(apptUpcomingRowsProvider);
    ref.invalidate(apptRangeFetcherProvider);
    // مراجعة wave B — المرحلة 8: فلترُ عيادةِ المختبرات يحمل اسمَ عيادةٍ من
    // الحساب السابق، وفلترُ السنة اختيارُ واجهة ⇒ يُصفَّران. (سجلُّ تغطية
    // المال p5 لا يحمل بيانات حساب — أمديةٌ معروضةٌ فقط — ويُعاد إعلانُها
    // بنبضات المراجعة أدناه؛ وسجلُّ الأشهر المجلوبة في sync_meta يُمسح.)
    ref.invalidate(labsPeriodYearProvider);
    ref.invalidate(labsClinicFilterProvider);
    ref.invalidate(readonlyRejectedNoticeProvider);
    ref.invalidate(_lastLicenseProbeProvider);
    // م-عزل — عضوية الحساب السابق (دورٌ/عياداتٌ/قفلٌ) لا تعيش في حسابٍ جديد.
    ref.invalidate(membershipProvider);
    ref.invalidate(xrayForbiddenProvider);
    ref.read(configRevProvider.notifier).state++;
    ref.read(clinicAccessRevProvider.notifier).state++;
    ref.read(patientsRevProvider.notifier).state++;
    ref.read(financeRevProvider.notifier).state++;
    ref.read(apptRevProvider.notifier).state++;
    ref.read(queueRevProvider.notifier).state++;
    ref.read(xrayVersionProvider.notifier).state++;
  }

  /// م77 — منفذ اختبار لمسار التبديل بلا تزييف خدمة مصادقة كاملة.
  /// المسار نفسه الذي يستدعيه [login] حرفياً — لا نسخة موازية منه.
  @visibleForTesting
  void handleAccountSwitchForTest(String uid) => _handleAccountSwitch(uid);

  /// م77 — حذف صور الأشعة عند تبديل الحساب.
  ///
  ///  العلة: [wipeAllAccountData] يمسح الجداول فقط، **وتوثيقه الذاتي يقرّ
  ///  بذلك حرفياً**: «لا يمسّ ملفات صور الأشعة — المستدعي يتولّاها». وهذا
  ///  هو المستدعي الوحيد، ولم يكن يتولّاها.
  ///
  ///  وما يضاعف الأثر أن مُنقّي أسماء الملفات في `xray_store.dart` يُبقي
  ///  نطاق الحروف العربية عمداً، فيبقى **اسم المريض في اسم الملف**. على
  ///  لوح عيادة مشترك، سرد المجلد وحده كشفٌ كامل لقائمة مرضى الحساب
  ///  السابق — بلا فتح صورة واحدة.
  ///
  ///  **النطاق: تبديل الحساب فقط** (قرار المالك). الخروج العادي لا يحذف:
  ///  بلا عامل R2 مضبوط تكون الصور محلية حصراً، وحذفها عند كل خروج فقدٌ
  ///  نهائي لا مجرّد إخلاء ذاكرة مؤقتة. وتبديل الحساب حالة مختلفة —
  ///  البيانات هناك تخصّ حساباً آخر أصلاً.
  void _wipeXrayImages() {
    // م83 — المجلد صار يضمّ `xray_vault.db` ومقبضُه يبقى مفتوحاً بين
    // العمليات. وويندوز لا يحذف ملفاً مفتوحاً: كان الحذف يُخفق ويُبتلع
    // صامتاً، فتبقى صور الحساب السابق — وهي تُفتح بمفتاح الجهاز نفسه —
    // متاحةً للحساب الجديد. أي انتكاسةٌ صامتة لذات الإصلاح الذي وُضعت
    // هذه الدالة لأجله. فيُغلق المقبض أولاً، ويُبطَل المزوّد كي لا يعيد
    // فتحه أثناء الحذف.
    final imagesPath = p.join(ref.read(dbDirProvider), 'xray_images');
    // الإغلاق بالمسار لا بإبطال المزوّد: `xrayStoreProvider` يراقب
    // `authProvider` فإبطاله من هنا دورةُ اعتماد يرفضها Riverpod.
    closeVaultsIn(imagesPath);
    try {
      final dir = Directory(imagesPath);
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    } catch (e, st) {
      // لم يعد يُبتلع: إخفاق المسح يعني بقاء بيانات حسابٍ آخر.
      recordError(e, st, context: 'wipe-xray-images');
    }
  }

  Future<void> login(String email, String password, bool remember) async {
    final pushPaused = await _pauseBookingPushBeforeAuthChange();
    late final AuthUser user;
    try {
      user = await ref
          .read(authServiceProvider)
          .login(email, password, remember: remember);
    } catch (_) {
      _refreshBookingPushAfterAuthChange(pushPaused);
      rethrow;
    }
    await _guardSignIn(() => _afterSignIn(user, password));
    _refreshBookingPushAfterAuthChange(pushPaused);
  }

  Future<bool> _pauseBookingPushBeforeAuthChange() async {
    // Never let an older logout clear the credentials of a new sign-in.
    final closing = _logoutFlight;
    if (closing != null) await closing;
    final wiping = _wipeFlight;
    if (wiping != null) {
      final pending = await wiping;
      if (!pending.isClean) throw AccountSwitchBlocked(pending);
    }
    // A previous logout may have closed its session but failed to finish
    // removing files. Retry before the next login can write credentials.
    if (ref.read(accountPendingGateProvider)) {
      final db = ref.read(localDbProvider);
      if (hasPendingAccountWipe(db)) {
        final report = resumePendingAccountWipe(db, dataDir: ref.read(dbDirProvider));
        if (report != null && !report.blocked && !report.clean) {
          throw const AccountSwitchBlocked.incomplete();
        }
      }
    }
    if (state is! SignedIn || !ref.exists(androidBookingPushManagerProvider)) {
      return false;
    }
    final manager = ref.read(androidBookingPushManagerProvider);
    if (!manager.isSupported) return false;
    try {
      // The current JWT belongs to this clinic account only until login swaps
      // the Supabase session. Remove its installation before that boundary.
      await manager.unregisterForCurrentSession();
    } catch (_) {
      // Best effort; all later event reads still enforce recipient membership.
    }
    return true;
  }

  void _refreshBookingPushAfterAuthChange(bool wasPaused) {
    if (!wasPaused) return;
    ref.read(bookingPushAuthRevisionProvider.notifier).state++;
  }

  /// م-خروج آمن — بوابةٌ منعت تبديل الحساب فتحت جلسةً للحساب الجديد عند
  /// المزوّد: تُغلق (بلا لمس أيّ بيانات) ثم تُعاد الرسالة لشاشة الدخول.
  Future<void> _guardSignIn(void Function() body) async {
    try {
      body();
    } on AccountSwitchBlocked {
      try {
        await ref.read(authServiceProvider).logout();
      } catch (_) {
        /* أفضل جهد — الحالة تبقى SignedOut */
      }
      rethrow;
    }
  }

  /// م242 — ما بعد الدخول: تبديلُ الحساب، ومالكُ القاعدة، ومُتحقِّق
  /// القفل، والتدقيق، والحالة.
  ///
  /// استُخرج من [login] حرفياً ليستعمله [confirmSignupAndSignIn] بلا نسخ.
  /// نسخُ هذه الكتلة هو بالضبط كيف يفترق التوأمان (§17-٣): لو سها أحدُ
  /// المسارين عن `_handleAccountSwitch` لبقيت بياناتُ حسابٍ سابقٍ ظاهرةً
  /// للحساب الجديد — وهي العلّةُ التي وُضعت هذه الكتلة أصلاً لمنعها.
  void _afterSignIn(AuthUser user, String password) {
    _handleAccountSwitch(user.uid);
    final db = ref.read(localDbProvider);
    db.setOwnerUid(user.uid);
    if(ref.read(accountPendingGateProvider))resumeSignedOutWork(db,user.uid,ref.read(dbDirProvider));
    ref.read(licenseServiceProvider).afterInteractiveLogin();
    // م79 — مُتحقِّق فتح القفل: مغلّف PBKDF2 بملح، لا كلمة المرور نفسها.
    // يُخزَّن هنا لأنها **اللحظة الوحيدة** التي تمرّ فيها الكلمة الصريحة
    // بالتطبيق، ووجوده يجعل فتح القفل ممكناً بلا إنترنت.
    //
    // م97 — **لا يدهس رمزَ قفلٍ معيَّناً**: الرمز صار مفتاحَ الشاشة
    // للجميع (يُعيَّن إجبارياً عند تفعيل القفل/البصمة)، ولو كتب كلُّ
    // دخولٍ فوقه لانهار النموذج عند أول إعادة دخول. بلا رمزٍ يبقى
    // السلوك التاريخي حرفياً (توافق التنصيبات القائمة).
    if (!hasPinVerifier(db)) storeLockVerifier(db, password);
    recordAudit(db, action: AuditAction.login);
    justLoggedIn = true;
    state = SignedIn(user);
    // م-عزل — عند الدخول: تجديدُ العضوية فوراً (قسرياً). لا ينتظره أحد ولا
    // يرمي؛ بلا سحابة/بلا الدالة على الخادم لا شيء يحدث.
    unawaited(ref.read(membershipProvider.notifier).renewIfDue(force: true));
  }

  Future<RegisterOutcome> register(String email, String password) =>
      ref.read(authServiceProvider).register(email, password);

  /// م242 — إتمامُ التسجيل بالرمز ثم **الدخولُ فوراً**: نفسُ ذيلِ [login]
  /// بلا استثناء، فلا يفوت المسارَ الجديدَ شيءٌ يفعله القديم.
  ///
  /// [password] هي التي كتبها المستخدمُ في نموذج التسجيل قبل لحظات —
  /// تلزم لمُتحقِّق فتح القفل (م79)، وهي اللحظةُ الوحيدةُ التي تمرّ فيها
  /// الكلمةُ الصريحة. ولولاها لدخل مستخدمُ التسجيل بلا مُتحقِّقٍ فتعذّر
  /// عليه فتحُ القفل بلا إنترنت — فرقٌ صامتٌ بينه وبين مستخدم الدخول.
  Future<void> confirmSignupAndSignIn({
    required String email,
    required String code,
    required String password,
    bool remember = true,
  }) async {
    final pushPaused = await _pauseBookingPushBeforeAuthChange();
    late final AuthUser user;
    try {
      user = await ref
          .read(authServiceProvider)
          .confirmSignup(email: email, code: code, remember: remember);
    } catch (_) {
      _refreshBookingPushAfterAuthChange(pushPaused);
      rethrow;
    }
    await _guardSignIn(() => _afterSignIn(user, password));
    _refreshBookingPushAfterAuthChange(pushPaused);
  }

  /// م243 — إعادةُ إرسال رمز التأكيد (المهلةُ مسؤوليةُ الواجهة).
  Future<void> resendSignupCode(String email) =>
      ref.read(authServiceProvider).resendSignupCode(email);

  /// م88 — دخول Google عبر مزوّد OAuth (PKCE فوق Supabase). يتدفّق في بوابة
  /// ما بعد الدخول نفسها: جديدٌ ⇒ إعداد إجباري، عائدٌ ⇒ ترحيبٌ باسمه.
  ///
  /// لا مُتحقِّق قفلٍ يُخزَّن هنا — لا كلمةَ مرور تمرّ بالتطبيق أصلاً
  /// (جوهر أمان OAuth). كان توثيق هذا السطر يَعِد بأن «مستخدم Google يفتح
  /// القفل بالبصمة»، بينما زرُّ البصمة نفسه كان مشروطاً بوجود المُتحقِّق —
  /// فخٌّ قفلُه بلا مفتاح: لا حقل ولا بصمة، خروجٌ فقط. م91 سدّه من طرفَي
  /// الوعد: البوابة تقترح «رمز قفل التطبيق» فور الدخول
  /// (post_login_gate/pin_setup)، والبصمة تعمل وحدها بلا مُتحقِّق
  /// (idle_lock). الرمز محليٌّ بنفس ضمانات المُتحقِّق حرفياً.
  Future<void> signInWithGoogle() async {
    final pushPaused = await _pauseBookingPushBeforeAuthChange();
    late final OAuthResult res;
    try {
      res = await ref.read(oauthSignInProvider).signInWithGoogle();
    } catch (_) {
      _refreshBookingPushAfterAuthChange(pushPaused);
      rethrow;
    }
    await _guardSignIn(() {
      _handleAccountSwitch(res.uid);
      final db = ref.read(localDbProvider);
      db.setOwnerUid(res.uid);
      if(ref.read(accountPendingGateProvider))resumeSignedOutWork(db,res.uid,ref.read(dbDirProvider));
      ref.read(licenseServiceProvider).afterInteractiveLogin();
      recordAudit(db, action: AuditAction.login);
      justLoggedIn = true;
      state = SignedIn(
        AuthUser(uid: res.uid, email: res.email, displayName: res.displayName),
      );
      unawaited(ref.read(membershipProvider.notifier).renewIfDue(force: true));
    });
    _refreshBookingPushAfterAuthChange(pushPaused);
  }

  Future<void>? _logoutFlight;
  Future<PendingCounts>? _wipeFlight;

  Future<void> logout() {
    final wiping = _wipeFlight;
    if (wiping != null) {
      return wiping.then<void>((pending) {
        if (!pending.isClean) throw AccountSwitchBlocked(pending);
      });
    }
    final flight = _logoutFlight;
    if (flight != null) return flight;
    return _logoutFlight = _endSession().whenComplete(() => _logoutFlight = null);
  }

  Future<void> _endSession() async {
    // م346 — 🔴 الخروجُ **لا يحرّر** مقعدَ الجهاز (كان م192/أ ينادي
    // `release_my_device` هنا). قرارُ المالك: مقاعدُ الاشتراك للأجهزة
    // الفيزيائية نفسِها مهما تكرّر الخروجُ والدخولُ وإعادةُ التثبيت، ولا
    // تتحرّر إلا من لوحة التحكم (إبطالُ جهازٍ أو إعادةُ تعيين). والخادمُ
    // (هجرة 0090) جعل `release_my_device` بلا أثرٍ للنسخ القديمة أيضاً.
    await _pauseLogoutPush();
    if (!ref.mounted) return;
    if (ref.exists(syncEngineProvider)) {
      final engine = ref.read(syncEngineProvider);
      engine.ctx.invalidate();
      unawaited(engine.stopEngine(emitStatus: false));
    }
    ref.read(accountEpochProvider.notifier).state = bumpAccountEpoch();
    await _clearSession();
  }

  Future<bool> _pauseLogoutPush() async {
    // Stop push before invalidating the membership/transport. Never start an
    // Android service on desktop just to log out.
    if (!ref.exists(androidBookingPushManagerProvider)) return false;
    final manager = ref.read(androidBookingPushManagerProvider);
    if (!manager.isSupported) return false;
    try {
      await manager.unregisterForCurrentSession().timeout(const Duration(seconds: 1));
    } catch (_) {
      // The manager invalidates callbacks before any network call.
    }
    return true;
  }

  Future<void> _clearSession() async {
    final service = ref.read(authServiceProvider);
    try {
      await service.logout();
    } finally {
      // Even a failed secure-storage deletion must dismiss private routes.
      // The pending wipe marker stays set until deletion succeeds.
      if (ref.mounted) {
        ref.read(localDbProvider).setOwnerUid(null);
        ref.invalidate(storageMeterProvider);
        ref.invalidate(licenseServiceProvider);
        ref.invalidate(currentLicenseProvider);
        ref.invalidate(clinicAccessProvider);
        justLoggedIn = false;
        state = const SignedOut();
      }
    }
  }

  /// Flush only unsent mutations. Never infer safety from a network status.
  /// The database is checked again immediately before clearing account data.
  Future<PendingCounts> syncThenCountPending({
    Duration timeout = const Duration(seconds: 50),
  }) async {
    final db = ref.read(localDbProvider);
    final before = countAccountPending(db);
    if (before.dirty == 0 || subscriptionReadOnly(db) ||
        !ref.read(accountPendingGateProvider) ||
        !ref.read(onlineProvider)) {
      return before;
    }
    final session = state;
    final epoch = currentAccountEpoch;
    try {
      await ref.read(syncEngineProvider).flushForLogout(timeout).timeout(timeout);
    } catch (_) {
      // A timeout cannot be interpreted as a server acknowledgement.
    }
    if (!ref.mounted || !identical(session, state) ||
        currentAccountEpoch != epoch || !identical(ref.read(localDbProvider), db)) {
      throw StateError('Session changed during logout');
    }
    return countAccountPending(db);
  }

  Future<bool> signOutKeepingPending(AuthState session)async{
    if(session is! SignedIn||!identical(session,state))return false;
    final db=ref.read(localDbProvider);
    final uid=session.user.uid;
    if(db.getOwnerUid()!=uid||lastUid(db)!=uid)return false;
    if(countAccountPending(db).isClean){
      final left=await logoutAndWipe();
      if(left.isClean)return true;
      if(!ref.mounted||!identical(session,state))return false;
    }
    writeMetaValue(db,signOutOwnerKey,uid,uid);
    if(ref.exists(xrayUploadQueueProvider))ref.read(xrayUploadQueueProvider)?.stop();
    await logout();
    return true;
  }

  Future<PendingCounts> logoutAndWipe() {
    final flight = _wipeFlight;
    if (flight != null) return flight;
    return _wipeFlight = _logoutCleanAccount().whenComplete(() => _wipeFlight = null);
  }

  Future<PendingCounts> _logoutCleanAccount() async {
    final db = ref.read(localDbProvider);
    if (_logoutFlight != null) {
      throw StateError('Session is already closing');
    }
    final pending = countAccountPending(db);
    if (!pending.isClean) return pending;
    final session = state;
    final epoch = currentAccountEpoch;
    final paused = await _pauseLogoutPush();
    if (!ref.mounted || !identical(state, session) ||
        !identical(db, ref.read(localDbProvider)) || epoch != currentAccountEpoch) {
      if (ref.mounted && identical(state, session)) {
        _refreshBookingPushAfterAuthChange(paused);
      }
      throw StateError('Session changed before logout');
    }
    // A booking can arrive while unregistering push. Recheck inside the
    // synchronous cleanup, with no await between the check and the wipe.
    final report = _wipeAccountForChange();
    if (report.blocked) {
      _refreshBookingPushAfterAuthChange(paused);
      return report.pending;
    }
    var serviceSignedOut = false;
    try {
      await _clearSession();
      serviceSignedOut = true;
    } catch (e, st) {
      // البيانات مُسحت أصلاً: أكمل الخروج محلياً، والعلامة الباقية تُغلق
      // جلسة المزوّد عند الإقلاع التالي.
      recordError(e, st, context: 'logout:service');
    }
    if (serviceSignedOut && report.clean) clearAccountWipeMarker(db);
    return const PendingCounts();
  }

  /// م93 — مسحٌ محليّ كامل بعد حذف الحساب من الخادم، ثم خروج. يُعيد
  /// استخدام مسار مسح تبديل الحساب حرفياً (الجداول + صور الأشعة +
  /// اعتمادات الدخول)، ويمحو مُتحقِّق القفل، فلا يبقى أثرٌ لحسابٍ زال
  /// من مصدره. يُستدعى من [AccountAdmin.deleteAccount] بعد نجاح الخادم.
  Future<void> deleteLocalAndLogout() async {
    final db = ref.read(localDbProvider);
    wipeAllAccountData(db);
    _wipeXrayImages();
    clearLockVerifier(db);
    await logout();
  }
}

final authProvider = NotifierProvider<AuthController, AuthState>(
  AuthController.new,
);

/// م88 — مزوّد دخول OAuth (Google). الافتراض «غير مُفعَّل» حتى تُضبَط
/// اعتمادات Google؛ يُتجاوَز بالتنفيذ الحقيقي (supabase_flutter) عند جهوزها،
/// وبمزيّفٍ في الاختبارات.
final oauthSignInProvider = Provider<OAuthSignIn>(
  (ref) => const OAuthNotConfigured(),
);

// ── الإعدادات المشتركة للواجهة ─────────────────────────────────────────────

/// app.config من جدول الإعدادات (نفس مفتاح Vue).
final appConfigProvider = Provider<Map<String, Object?>>((ref) {
  ref.watch(configRevProvider); // يعاد البناء عند أي كتابة إعدادات
  final v = ref.watch(reposProvider).settings.get('app.config');
  return v is Map ? Map<String, Object?>.from(v) : <String, Object?>{};
});

/// م264/د-8أ — الشعارُ مزوّدٌ **مستقلٌّ** عن الإعدادات.
///
/// خرج الشعارُ من `appConfigProvider` لأنه وحدَه بحجم ميغابايت (مقيسٌ على
/// الإنتاج: 1.9 م.ب في الأرشيف + 1.0 م.ب في ورقته) بينما بقيةُ الإعدادات
/// كيلوباياتٌ معدودة. فبقاؤه فيها كان يُثقل **كلَّ** قراءةِ إعداد: 152 مث
/// مقابل 31 مث. وهنا يُقرأ من يحتاجه وحدَه — ثلاثةُ مواضع.
///
/// ويُبطَل بنبضة الإعدادات نفسِها، فتبديلُ الشعار يظهر فوراً كما كان.
final clinicLogoProvider = Provider<String>((ref) {
  ref.watch(configRevProvider);
  return ref.watch(reposProvider).settings.logoDataUrl();
});

/// م180 — مفتاح ميزة «نسبة المعالجات» للواجهات (مطفأ افتراضياً):
/// عند الإطفاء تختفي حصة الطبيب من كل الشاشات والطباعة، والإجمالي كله
/// للعيادة. المصدر الواحد: ratesFeatureEnabled في rate_snapshot.
final ratesEnabledProvider = Provider<bool>(
  (ref) => ratesFeatureEnabled(ref.watch(appConfigProvider)),
);

/// نبضة إعادة قراءة للإعدادات (تزيد بعد كل كتابة).
final configRevProvider = StateProvider<int>((ref) => 0);

/// م326 — الأسماءُ المؤرشفةُ **المعروضة**: ذاتُ التاريخ وحدَها.
///
/// الاسمُ المؤرشفُ الفارغُ بطاقةٌ شبحيةٌ بلا معنى (بلاغُ المالك بلقطتين:
/// أربعُ بطاقاتٍ بـ٠ مريض · ٠ زيارة · ٠ د.ل). والحسمُ **بالقياس**:
/// يُعرض إن حمل صفّاً، ويختفي إن كان فارغاً. لا حذفَ ولا هجرة — القائمةُ
/// في `config` كما هي، والتغييرُ عرضٌ بحتٌ قابلٌ للرجوع.
///
/// 🔴 م329 — **استعلامُ وجودٍ لا قراءةٌ كاملة**: صيغةُ م326 قرأت ستّةَ جداولَ
/// كاملةً عند كلِّ نبضة (**11.4 ثانية** عند عشر سنوات — مقيس). وهذه تسأل
/// SQLite بـ`LIMIT 1` لكلِّ (اسم، كيان) فلا تنمو مع حجم القاعدة. ويبقى
/// مزوّداً مخبوءاً بالنبضات لا حساباً في `build` (قواعدُ الأداء §17).
final archivedClinicsShownProvider = Provider<List<String>>((ref) {
  if (ref.watch(membershipProvider.select((m) => m.locked))) return const [];
  ref.watch(patientsRevProvider);
  ref.watch(financeRevProvider);
  ref.watch(apptRevProvider);
  return archivedClinicsHavingRows(
    ref.watch(reposProvider).db,
    ref.watch(appConfigProvider),
  );
});

final clinicsProvider = Provider<List<String>>((ref) {
  if (ref.watch(membershipProvider.select((m) => m.locked))) return const [];
  final cfg = ref.watch(appConfigProvider);
  final membership = ref.watch(membershipProvider).membership;
  final c = membership?.isClinicScoped == true ? membership!.clinics : cfg['clinics'];
  final all = c is List ? c.map((e) => '$e').toList() : const <String>[];
  // م-عزل — حسابُ عيادةٍ (role=clinic) يرى عياداتِه وحدها في كل قوائم
  // الاختيار (هاتفاً وسطح مكتب). المالك/المدير/غير المعروف: القائمة كاملة.
  // م-عزل (ج) — ∩ عيادات الموظف المسجَّل محلياً (إن كان له عيادات).
  return filterClinicsForSession(
    all,
    membership: membership,
    staff: ref.watch(currentStaffProvider),
  );
});

/// م195 — ختمُ آخر تحقُّق ترخيصٍ دوريّ أثناء التشغيل (مللي).
final _lastLicenseProbeProvider = StateProvider<int>((ref) => 0);

/// م193 — عدد عمليات عيادة قراءة-فقط رفضها الخادم وحُجرت محلياً — تعرضه
/// الصدفة رسالةً واحدة ثم يصفَّر. 0 = لا شيء معلّق.
final readonlyRejectedNoticeProvider = StateProvider<int>((ref) => 0);

/// م192/ب — نبضة إعادة حسمٍ لوصول العيادات: تُرفع بعد كل تحقق ترخيصٍ ناجح
/// (البوابة، نافذة الاختيار، شاشة الاشتراك) فتعيد المزوّدات أدناه القراءة.
final clinicAccessRevProvider = StateProvider<int>((ref) => 0);

/// م192/ب — لقطة وصول العيادات (الحد/النشطة/القراءة-فقط) من التخبئة المحلية.
///
/// **قاعدة بناءٍ صارمة:** هذه السلسلة تراقب نبضتَي StateProvider فقط
/// (إشعارهما فوري لحظة البث، لا كسول) وتقرأ كل شيءٍ آخر قراءةً مباشرة.
/// مراقبةُ مزوّدٍ مشتق (appConfig/clinics) أو قراءتُه هنا تجعل اشتراكاً
/// كسولاً جديداً يُنشأ أثناء البناء يدفق إشعاراتِ مزوّدٍ قديمٍ (stale)
/// وسط البناء ⇒ «setState أثناء البناء» (قيست في m36/m4c/m6r).
final clinicAccessProvider = Provider<ClinicAccess>((ref) {
  ref.watch(configRevProvider); // كل كتابة إعدادات (قائمة العيادات)
  ref.watch(clinicAccessRevProvider); // كل تحقق ترخيص (الحد/النشطة)
  final access = clinicAccessOf(ref.read(localDbProvider));
  final remaining = access.untilExpiry;
  if (remaining != null && remaining > Duration.zero) {
    // This also updates screens that stay open offline, without polling.
    final timer = Timer(remaining + const Duration(milliseconds: 1), ref.invalidateSelf);
    ref.onDispose(timer.cancel);
  }
  return access;
});

/// م192/ب — العيادات القراءة-فقط (فارغة حين لا تخفيض) — للتلوين والتعطيل.
///
/// م372 — وحين ينتهي الاشتراكُ تُرجع **كلَّ** العيادات، فيعمل كلُّ فاحصٍ
/// استباقيٍّ في الواجهة (أربعةَ عشرَ موضعاً) بلا تعديلِ واحدٍ منها.
final readonlyClinicsProvider = Provider<Set<String>>(
  (ref) => ref.watch(clinicAccessProvider).readonlyClinics,
);

/// م372 — هل الحسابُ كلُّه بوضع القراءة لانتهاء الاشتراك؟
///
/// يفرّق **سببَ** الصدّ: عيادةٌ فوق حدِّ الخطة (مخرجُها «راجع مزوّد الخدمة»)
/// مقابل اشتراكٍ منتهٍ (مخرجُه **التجديدُ بكودٍ بيدك**) — فالإشعارُ الواحدُ
/// يقول الحقيقةَ الصحيحةَ لكلِّ حالة.
final subscriptionReadOnlyProvider = Provider<bool>(
  (ref) => ref.watch(clinicAccessProvider).subscriptionExpired,
);

/// م192/ب — العيادات القابلة للكتابة وحدها — خيارات الإضافة في زرَّي «+»
/// (الرئيسي وبطاقة المريض) هاتفاً وسطح مكتب. تقرأ القائمة الكاملة من
/// الإعدادات مباشرةً (لا عبر مزوّدٍ مشتق — انظر قاعدة البناء أعلاه).
final writableClinicsProvider = Provider<List<String>>((ref) {
  if (ref.watch(membershipProvider.select((m) => m.locked))) return const [];
  ref.watch(configRevProvider);
  final access = ref.watch(clinicAccessProvider);
  if (access.subscriptionExpired) return const [];
  final ro = access.readonlyClinics;
  final cfg = ref.read(reposProvider).settings.get('app.config');
  final membership = ref.watch(membershipProvider).membership;
  // Membership arrives before settings/bootstrap; it is authoritative for a
  // clinic account, including when the first sync is offline or has failed.
  final raw = membership?.isClinicScoped == true
      ? membership!.clinics
      : cfg is Map ? cfg['clinics'] : null;
  final allRaw = raw is List ? [for (final e in raw) '$e'] : const <String>[];
  // م-عزل — نفس ترشيح العضوية (المصدرُ الثاني المشترك لقوائم الاختيار).
  // م-عزل (ج) — ∩ عيادات الموظف المسجَّل محلياً (StateProvider ⇒ يلتزم قاعدة البناء).
  final all = filterClinicsForSession(
    allRaw,
    membership: ref.watch(membershipProvider).membership,
    staff: ref.watch(currentStaffProvider),
  );
  if (ro.isEmpty) return all;
  return [
    for (final c in all)
      if (!ro.contains(c.trim())) c,
  ];
});

/// العملة — توأم app.currency (config.currency الصادقة وإلا د.ل).
final currencyProvider = Provider<String>((ref) {
  final cfg = ref.watch(appConfigProvider);
  final c = cfg['currency'];
  return (c is String && c.trim().isNotEmpty) ? c.trim() : 'د.ل';
});

/// م100 — نظام ترقيم الأسنان المعروض (Palmer / FDI). **تفضيل عرضٍ
/// مُزامَن** في app.config (هويةُ عرضٍ للعيادة كلها بقرار المالك) — لا
/// يمسّ تخزين الأسنان المحايد `{q,n}` إطلاقاً. الغياب = Palmer.
final notationSystemProvider = Provider<NotationSystem>((ref) {
  final cfg = ref.watch(appConfigProvider);
  return notationSystemFromConfig(cfg['toothNotation']);
});

/// وضع الواجهة (فاتح/داكن) — محلي للجهاز في metadata: توأم dental_theme.
final themeModeProvider = StateProvider<String>((ref) {
  final db = ref.watch(localDbProvider);
  final row = db.queryFirst('SELECT value FROM metadata WHERE key = ?', const [
    'dental_theme',
  ]);
  final v = '${row?['value'] ?? ''}';
  return v == 'dark' ? 'dark' : 'light';
});

/// Optional local phone appearance, independent of dental_theme.
/// Only explicit opt-in values enable it; malformed/missing metadata stays classic.
final phoneGlassProvider = StateProvider<bool>((ref) {
  try {
    final db = ref.watch(localDbProvider);
    final row = db.queryFirst(
      'SELECT value FROM metadata WHERE key = ?',
      const ['dental_phone_glass'],
    );
    final value = row?['value'];
    return value == true || value == 'true' || value == 'glass';
  } catch (_) {
    return false;
  }
});

/// مقياس الخط (محلي للجهاز — metadata لا config المتزامن): توأم dental_font_size.
final fontScaleProvider = StateProvider<double>((ref) {
  final db = ref.watch(localDbProvider);
  final row = db.queryFirst('SELECT value FROM metadata WHERE key = ?', const [
    'dental_font_size',
  ]);
  return double.tryParse('${row?['value'] ?? ''}') ?? 1.0;
});

final centerNameProvider = Provider<String>((ref) {
  final membership = ref.watch(membershipProvider).membership;
  if (membership?.isClinicScoped == true) {
    final clinics = ref.watch(clinicsProvider);
    return clinics.isEmpty ? 'حساب العيادة' : clinics.join('، ');
  }
  final cfg = ref.watch(appConfigProvider);
  final n = cfg['centerName'];
  // م180/٦ — اسم العلامة الجديد بديلاً حين لا اسم مركز مضبوط.
  return (n is String && n.trim().isNotEmpty) ? n : kAppBrandName;
});

/// الشهر المحدد في الهيدر (yyyy-MM) — توأم appStore.selectedMonth.
/// م432 — 🔴 يشتق من يوم العرض الموحّد (viewDayProvider): المنتقي يختار
/// يوماً كاملاً فيتبعه الشهر — فالمالية والمصروفات والمختبرات تقرأ شهرَ
/// يومِ العرض. عدسةُ عرضٍ لا تسجيل — بلا تغييرِ رقمٍ ماليّ.
final selectedMonthProvider = StateProvider<String>((ref) {
  final day = ref.watch(viewDayProvider);
  return day.substring(0, 7);
});
