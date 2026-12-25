/// بوابة ما بعد تسجيل الدخول — التوأم الحرفي لـ PostLoginGate.vue **بهويته
/// البصرية الكاملة** (login-bg + login-header-pattern + glass + pg-spinner
/// + wm-lines المتدرّجة من main.css):
///   • loading  : «يرجى الانتظار قليلاً...» (سحب الخادم قبل الحكم).
///   • setup    : إعداد أول مرة **إجباري** (اسم المركز/الطبيب + عيادة+).
///   • preparing: «يتم تجهيز حسابك لأول مرة».
///   • welcome  : ترحيب فاخر بأسطر متدرّجة الظهور (0/140/300/460ms).
///
/// القاعدة الإجبارية (onboarding_service): الرئيسية لا تفتح إلا بإعداد
/// مكتمل — بيانات صحيحة + علم دائم per-uid يصمد عبر إغلاق التطبيق والخروج.
///
/// م32 — نبضات إعادة القراءة عند فتح البوابة: بعد مسح تبديل الحساب كانت
/// ذاكرة الإعدادات المؤقتة (appConfigProvider وأخواتها) تبقى على بيانات
/// الحساب القديم فترحّب البوابة **بالاسم القديم** وتختم علم الإكمال للحساب
/// الجديد خطأً. الحل: قفز كل عدّادات النسخ عند أول إطار فتُقرأ القاعدة
/// النظيفة قبل أي حكم.
library;

import '../../core/theme/phone_glass_theme.dart';

import 'dart:async'
    show Completer, StreamSubscription, Timer, scheduleMicrotask, unawaited;
import 'dart:convert' show base64Decode, jsonEncode;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/widgets/logo_source_picker.dart'
    show chooseLogoImage, logoDataUrlFromPick;
import '../../core/utils/uid.dart' show genId;
import '../../core/utils/js_compat.dart' show getCurrentDate;
import '../../data/rates/rate_snapshot.dart'
    show clinicRatePeriodsKey, resolveDoctorPct;
import '../../data/rates/rate_period_actions.dart'
    show applyRateRulesToSavedRows, ratePeriodYmd, replaceRatePeriodRule;
import '../records/record_saver.dart' show isProsthetic;
import '../../data/sync/transport.dart' show AccountProbeTransport;
import '../../data/sync/account_epoch.dart' show currentAccountEpoch;
import '../../data/sync/recovery_reset.dart' show resetSyncReadPositions;
import '../../data/sync/sparse_sync.dart' show resetSparseReadPositions;
import '../../data/sync/selective_sync_admission.dart';
import '../../data/sync/multiclinic_startup_diagnostic.dart';
import 'account_cleaner.dart' show countAccountPending;
import '../../data/sync/engine.dart' show SyncEngine, EngineStatus, CycleResult;
import '../../data/sync/db_sync.dart' show getMetaValue;
import '../../data/sync/pull.dart' show cursorKey, pullResumeKey;
import '../../core/error_log.dart' show recordError;
import '../../data/license/clinic_access.dart';
import '../../data/license/license_state.dart'
    show
        currentLicenseProvider,
        kLicenseRecheckEvery,
        licensePokeSourceProvider;
import '../xrays/storage_meter.dart' show humanBytesAr;
import '../../core/locked_services.dart'
    show
        kLockedServices,
        kVariablePriceLabel,
        kVariablePriceServices,
        kZeroPriceLabel;
import 'boot_spinner.dart' show BootPhase, BootSpinner, bootPhaseFraction;
import 'license_service.dart'
    show
        LicenseGateResult,
        LicenseSnapshot,
        LicenseException,
        StorageOverLimitException;
import 'idle_lock.dart' show IdleLockScope, lockedProvider, hasLockVerifier;
import 'membership_lock.dart' show MembershipLockGate;
import 'lock_prefs.dart' show biometricEnabled, lockOnStartEnabled;
import '../../core/device/hardware_id.dart' show HardwareId;
import '../../data/db/local_db.dart' show LocalDb;
import '../appointments/appointments_tab.dart'
    show apptRevProvider, followUpDraftProvider;
import '../finance/finance_screen.dart'
    show financeRevProvider, financeSectionProvider;
import '../patients/patients_tab.dart'
    show
        addVisitDraftProvider,
        openClinicProvider,
        patientSearchProvider,
        patientsRevProvider;
import '../queue/queue_screen.dart' show queueRevProvider;
import '../notifications/notification_center.dart'
    show showPendingNotifications;
import '../shell/app_shell.dart';
import 'onboarding_service.dart';
import '../../core/widgets/app_toast.dart' show showAppToast;
import 'package:url_launcher/url_launcher.dart'
    show LaunchMode, launchUrl; // م273/و-3 — رابطُ التحديث الإلزامي
import '../../core/app_version.dart'
    show appVersion, blockedByMinVersion; // م273/و-3
import '../../data/sync/transport.dart' show NotificationsTransport;
import '../../core/theme/app_theme.dart' show BrandColors;

// ثوابت توقيت الترحيب — حرفياً من الأصل (تنسيق الحركة فقط؛ التحميل حقيقي).
const _fadeInDelay = Duration(milliseconds: 300); // FADE_IN_DELAY_MS
const _fadeOut = Duration(milliseconds: 500); // FADE_OUT_MS

// ── لوحة الهوية (main.css :root) ────────────────────────────────────────────
// م476 — ثوابت الهوية صارت متكيّفة: الأصل الفاتح محفوظ في *Light،
// وتُستعمل صيغٌ فاتحة في الوضع الداكن لتفادي السقوط تحت حدّ 4.5:1.
const _goldLLight = Color(0xFFE4CA85); // --gold-l
const _gold = Color(0xFFC9A24B); // --gold
const _goldDLight = Color(0xFF9C7A2E); // --gold-d
const _brand700Light = Color(0xFF114A38); // --brand-700
const _brandLight = Color(0xFF1B5E47); // --brand
const _inkLight = Color(0xFF0F2A20); // --ink
const _softRedLight = Color(0xFFF87171); // pg-del

Color get _goldL => BrandColors.darkMode ? const Color(0xFFE8C77A) : _goldLLight;
Color get _goldD => BrandColors.darkMode ? const Color(0xFFE8C77A) : _goldDLight;
Color get _brand700 => BrandColors.darkMode ? const Color(0xFF7FC8A9) : _brand700Light;
Color get _brand => BrandColors.darkMode ? const Color(0xFF7FC8A9) : _brandLight;
Color get _ink => BrandColors.darkMode ? const Color(0xFFEAF3EE) : _inkLight;
Color get _softRed => BrandColors.darkMode ? const Color(0xFFFF8A80) : _softRedLight;

typedef _SetupRateWindow = ({String from, String through});

// عمل الإقلاع ملكٌ لمحاولة واحدة، لا لمستقبل coreReady الدائم للمحرك.
class _StartupAttempt {
  _StartupAttempt(this.uid, this.db, this.engine, this.epoch,
      {this.userRetry = false});
  final String uid;
  final LocalDb db;
  final SyncEngine engine;
  final int epoch;
  final bool userRetry;
  _StartupLoad? load;
  Future<bool>? versionDecision;
  bool enteredShell = false;
}

class _StartupLoad {
  final ready = Completer<bool>();
  late final Future<CycleResult> work;
  CycleResult? result;
  void Function()? detach;
  Timer? deadline;

  void finish(bool value) {
    deadline?.cancel();
    deadline = null;
    // قد ينادينا المحرك أثناء اجتياز قائمة مستمعيه؛ الإزالة بعد الاجتياز.
    final remove = detach;
    detach = null;
    if (remove != null) scheduleMicrotask(remove);
    if (!ready.isCompleted) ready.complete(value);
  }
}

// م135 — activation: حالةٌ سادسة قبل setup — شاشة تفعيل الاشتراك حين يمنع
// الترخيصُ الدخول (منتهٍ/محظور/مجمَّد/بلا اشتراك) والإجبارُ مفعَّل.
enum _GateState {
  loading,
  // م199 — تعذّر التحقق من تهيئة الحساب (أوفلاين أو سحبٌ لم يكتمل).
  // شاشةٌ صريحة بإعادة محاولة — **لا معالجُ إعداد**: «لا أعرف» ليست «جديد»،
  // وإظهارُ المعالج على حسابٍ مهيَّأ يجعل المستخدم يكتب عياداته من جديد
  // فتُستبدَل قائمةُ الحساب الحقيقية بما كتبه (بلاغ المالك).
  verifying,
  selectiveDiagnostic,
  activation,
  clinicsPick, // م192/ب — اختيار العيادات النشطة إلزامياً بعد تخفيض الخطة
  // م273/و-3 — نسخةٌ أقدمُ من الحدِّ الأدنى المُلزَم: **حجبٌ لا تنبيه**.
  // (لا مخرجَ منها إلا التحديث — وهي حالةٌ لا تُبلَغ إلا بردٍّ صريحٍ من
  // الخادم؛ أيُّ فشلٍ في الجلب يمرّ ولا يحجب. انظر `blockedByMinVersion`.)
  mustUpdate,
  setup,
  preparing,
  welcome,
  done,
}

class PostLoginGate extends ConsumerStatefulWidget {
  const PostLoginGate({super.key});

  @override
  ConsumerState<PostLoginGate> createState() => _PostLoginGateState();
}

class _PostLoginGateState extends ConsumerState<PostLoginGate>
    with WidgetsBindingObserver {
  _GateState _state = _GateState.loading;
  bool _welcomeOut = false;
  int _welcomeRevision = 0;
  _StartupAttempt? _startup;
  int _decisionRevision = 0;
  void Function()? _sparseSecurityDetach;
  // إعدادات وصلت أثناء الاستعادة ليست دليلاً محلياً سابقاً عند إعادة المحاولة.
  ({String uid, LocalDb db, int epoch, bool complete})? _localSetupEvidence;

  bool _isCurrent(_StartupAttempt attempt) =>
      mounted &&
      identical(_startup, attempt) &&
      _r.uid == attempt.uid &&
      identical(_r.db, attempt.db) &&
      currentAccountEpoch == attempt.epoch &&
      identical(ref.read(syncEngineProvider), attempt.engine) &&
      !attempt.engine.ctx.isStaleEpoch;

  void _cancelStartup() {
    _decisionRevision++;
    _startup?.load?.finish(false);
    _sparseSecurityDetach?.call();
    _sparseSecurityDetach = null;
    _startup = null;
  }

  void _promoteLocalSetupEvidence(_StartupAttempt attempt) {
    if (!_isCurrent(attempt) ||
        !isSetupComplete(attempt.db, attempt.uid, _configFresh())) {
      return;
    }
    _localSetupEvidence = (
      uid: attempt.uid, db: attempt.db, epoch: attempt.epoch, complete: true,
    );
  }

  _StartupLoad _startStartupLoad(_StartupAttempt attempt) {
    final existing = attempt.load;
    if (existing != null) return existing;
    final load = _StartupLoad();
    attempt.load = load;
    // لا نرقّي الإعدادات إلا بشاهد نواة حالي أو سحب كامل ناجح.
    unawaited(
      load.ready.future.then((ready) {
        if (ready && !attempt.engine.ctx.sparseReplication) {
          _promoteLocalSetupEvidence(attempt);
        }
      }),
    );
    final engine = attempt.engine;
    void progress(EngineStatus status) {
      if (!_isCurrent(attempt)) {
        load.finish(false);
      } else if (engine.ctx.sparseReplication
          ? status.sparseControlReady
          : status.boot?.coreReady == true) {
        load.finish(true);
      }
    }
    // الاشتراك يسبق بدء العمل أو الانضمام إليه؛ لا نقرأ تقدماً مخبأً قديماً.
    engine.statusListeners.add(progress);
    load.detach = () => engine.statusListeners.remove(progress);
    // الإقلاع ينضم للدورة الجارية؛ زر المزامنة اليدوي يبقى قسرياً كما كان.
    load.work = () async {
      final result = await engine.syncNow(force: false);
      // Only a deliberate retry bypasses the backoff. A running cycle is
      // shared; startup never creates a second pull solely because the UI
      // was waiting for the first one.
      if (attempt.userRetry &&
          result.status == 'backoff' &&
          _isCurrent(attempt)) {
        return engine.syncNow(force: true);
      }
      return result;
    }();
    unawaited(
      load.work.then((result) {
        load.result = result;
        final completePull = _isCurrent(attempt) &&
            result.ok &&
            (engine.ctx.sparseReplication
                ? result.sparseControlReady
                : getMetaValue(attempt.db, cursorKey) != null &&
                    '${getMetaValue(attempt.db, pullResumeKey) ?? ''}'.isEmpty);
        load.finish(completePull);
      }, onError: (Object _, StackTrace _) {
        load.result = const CycleResult(
            ok: false, status: 'error', pushed: 0, merged: 0);
        load.finish(false);
      }),
    );
    return load;
  }

  /// م472-إقلاع — آخرُ مرحلةٍ **تحقّقت فعلاً** (تُغذّي النسبةَ في الدائرة)،
  /// وعددُ السجلات المُدمَجة المقيس (يُعرض تحت الدائرة أثناء التحميل).
  BootPhase _bootPhase = BootPhase.start;
  int _bootRows = 0;

  /// م318/ب — أثناء تنفيذ «إصلاح واستعادة».
  bool _repairing = false;
  // المرحلة هـ — لقطةٌ واحدةٌ لتسلسل إشعارات فتح التطبيق: تشتعل مرةً فقط
  // عند أول عبورٍ لحالة `done` في عمر هذه البوابة (لا تتكرر مع إعادة البناء).
  bool _notifShown = false;
  bool _fileCodeSweepQueued = false;
  // ظهور الأسطر الأربعة المتدرّج (wm-line 1..4).
  final List<bool> _lineIn = [false, false, false, false];
  String _centerName = '';
  String _greetName = ''; // م88 — اسم Google لسطر الترحيب.
  String _formError = '';
  bool _saving = false;

  // م135 — حالة شاشة التفعيل.
  LicenseSnapshot? _license;

  // م192/ب — حالة نافذة اختيار العيادات النشطة الإلزامية.
  final Set<String> _pickedClinics = {};
  bool _savingClinicsPick = false;
  String _clinicsPickError = '';
  final _codeCtl = TextEditingController();
  bool _activating = false;
  String _activationError = '';

  // م199 — حالة شاشة «التحقق/الاستعادة».
  String _verifyError = '';
  MultiClinicStartupDiagnosticResult? _multiClinicDiagnostic;
  // A failed or incomplete restore is not evidence of readiness. Show a
  // real retry instead of restarting security probes and pulling three
  // consecutive budgets without any user action.
  bool _verifiedExistingAccount = false;
  String _verifyCenter = '';
  int _verifyClinics = 0;
  int _verifyAttempt = 0;

  final _centerCtl = TextEditingController();
  final _currencyCtl = TextEditingController(text: 'د.ل');
  final List<TextEditingController> _clinicCtls = [TextEditingController()];

  // ═══ م180/ج — معالج الإعداد (قرار المالك) ═══
  // 0 المركز والعيادات · 1 المعالجات · 2 تفعيل النسب الاختياري ·
  // 3 المختبرات · 4 الشعار · 5 العملة. الختم بعد آخر اختيار فقط.
  int _step = 0;
  String _setupLogoDataUrl = '';
  bool _saveSetupLogo = false;

  /// معالجات الخطوة ٢: (الاسم، السعر) — مبذورة بالافتراضية القائمة.
  /// م181 — «تركيبات» لم تعد صفاً حراً هنا: معالجة نظامية مثبتة تُعرض
  /// صفاً مقفلاً (بلا اسم يحرَّر ولا سعر ولا حذف) وتُكتب دائماً عند
  /// الحفظ — سعرها متغيّر بطبيعته (وحدات × سعر نوع المختبر لكل حالة).
  final List<(TextEditingController, TextEditingController)> _svcCtls = [
    (TextEditingController(text: 'حشو عصب أمامي'), TextEditingController()),
    (TextEditingController(text: 'حشو عصب خلفي'), TextEditingController()),
  ];

  /// مختبرات الخطوة ٣: لكل مختبر اسمٌ وقائمة أنواع (اسم، سعر).
  /// م191/ز — تبدأ بمختبرٍ واحدٍ فارغ لا بقائمةٍ خالية (توأم `_clinicCtls`):
  /// الخطوة صارت إلزامية، وبطاقةٌ خاليةُ الصفوف كانت تُوحي بأنها تُتخطّى.
  final List<
    ({
      TextEditingController name,
      List<(TextEditingController, TextEditingController)> types,
    })
  >
  _labCtls = [
    (
      name: TextEditingController(),
      types: <(TextEditingController, TextEditingController)>[
        (TextEditingController(), TextEditingController()),
      ],
    ),
  ];

  @override
  void initState() {
    super.initState();
    // م54 — البوابة حية طوال الجلسة الموقّعة: مراقبة دورة الحياة منها
    // تجعل العودة من الخلفية تركل مزامنة فورية (انظر أدناه).
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _decide();
      if (!ref.read(multiClinicStartupDiagnosticProvider)) _attachLicenseWatch();
    });
  }

  /// م54 — استئناف التطبيق = لحظة نظر المستخدم: دورة مزامنة فورية تلتقط
  /// ما أضافه الجهاز الآخر (معالجة/سعر/مريض) بدل انتظار نبضة الاستطلاع —
  /// مؤقتات Dart قد تتجمد في الخلفية على أندرويد فيطول الانتظار أكثر.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      if (ref.read(multiClinicStartupDiagnosticProvider)) return;
      kickPresenceSync(ref);
      // م135 — إعادة التحقق من الترخيص عند العودة: حظرٌ/تجميدٌ من اللوحة
      // أو انتهاءُ صلاحيةٍ يُغلق الوصول عند «التحقق التالي» (مطلب المالك).
      // م347 — وصار الفحصُ نفسُه يُفرض فوراً أيضاً بنبضة realtime.
      _recheckLicense();
    }
  }

  // ═══ م347 — القناةُ الفورية: تغييرٌ من اللوحة يُرى في اللحظة نفسِها ═══
  //
  // بلاغُ المالك: «بتطلع شاشة إجبارية بنفس اللحظة … مو لحتى يسجّل خروج أو
  // يغلق التطبيق». الخادمُ (0090) ينشر صفَّ الاشتراك والحصة، وهنا نستمع
  // ونعيد **التقييمَ الرسميَّ كاملاً** (لا نثق بمحتوى الحدث). والفحصُ الدوريُّ
  // احتياطٌ حين تسقط القناة (شبكةٌ متقطّعة، مكتبٌ نائم).
  StreamSubscription<void>? _pokeSub;
  Timer? _pokeDebounce;
  Timer? _periodicRecheck;

  void _attachLicenseWatch() {
    if (!mounted) return;
    final src = ref.read(licensePokeSourceProvider);
    final uid = ref.read(localDbProvider).getOwnerUid();
    if (src != null && uid != null && uid.isNotEmpty) {
      _pokeSub = src
          .pokes(uid)
          .listen(
            (_) => _onLicensePoke(),
            onError: (Object _) {
              /* القناةُ سقطت — الفحصُ الدوريُّ يغطّي */
            },
          );
    }
    _periodicRecheck = Timer.periodic(kLicenseRecheckEvery, (_) {
      if (_state == _GateState.done) _recheckLicense();
    });
  }

  /// نبضاتُ realtime قد تتوالى (تحديثُ صفَّين متتاليَين) ⇒ تجميعٌ قصير.
  void _onLicensePoke() {
    _pokeDebounce?.cancel();
    _pokeDebounce = Timer(const Duration(milliseconds: 400), () {
      if (mounted) _recheckLicense();
    });
  }

  /// إعادةُ تقييم الرخصة أثناء الجلسة (عودةٌ من الخلفية · نبضةٌ · دوريّ)
  /// وتطبيقُ نتيجتها **فوراً**: خروجٌ عند الإبطال، شاشةُ التفعيل عند المنع،
  /// نافذةُ اختيار العيادات الإلزامية عند تخفيض/تغيير الخطة، والعودةُ إلى
  /// الصدفة حين يزول السبب (تجديدٌ من اللوحة وهو على شاشة التفعيل).
  Future<void> _recheckLicense() async {
    if (!mounted) return;
    // لا نقاطع الإعدادَ الأوّل ولا الترحيبَ ولا شاشةَ التحديث الإلزامي.
    const live = {
      _GateState.done,
      _GateState.clinicsPick,
      _GateState.activation,
    };
    if (!live.contains(_state)) return;
    final attempt = _startup;
    // كل نبضة حية تنضم لقرار النسخة نفسه قبل أي أثر لتقييم الترخيص.
    if (attempt == null || !await _checkMinVersion() ||
        !_isCurrent(attempt) || !live.contains(_state)) {
      return;
    }
    final snap = await ref.read(licenseServiceProvider).evaluate();
    if (!_isCurrent(attempt) ||
        _state == _GateState.mustUpdate) {
      return;
    }
    _license = snap;
    ref.read(currentLicenseProvider.notifier).state = snap;
    // 🔴 م372 — **نبضةُ إعادة الحسم بعد كلِّ تقييمٍ ناجح.**
    //
    // عطبٌ كامنٌ **سابقٌ** لهذه الدفعة كشفه اختبارُ م347/§ج: هذا المسارُ لم
    // يرفع `clinicAccessRevProvider` قطّ، وهو المزوّدُ الذي يُعيد حسابَ
    // `clinicAccessProvider` (ومنه `readonlyClinicsProvider` و
    // `subscriptionReadOnlyProvider`). فكانت الواجهةُ تقرأ لقطةً **قديمة**
    // بعد كلِّ نبضة، وستره أنّ هذا المسارَ يقرأ `clinicAccessOf(db)` **قراءةً
    // مباشرة** لحساب `needsPick` فلا يمرّ بالمزوّد.
    //
    // وأثرُه على م372 صريح: مشتركٌ يجدّد من اللوحة **يبقى بوضع القراءة حتى
    // يُعيد تشغيلَ التطبيق** — وهو بعينه العطبُ الذي وُجد هذا الاختبارُ
    // لحراسته («كان يلزمه إعادةُ تشغيل»). وأثرُه القديمُ نفسُ الشيء لحدود
    // العيادات: ترقيةٌ من اللوحة لا تُلوَّن في الواجهة حتى إعادةِ تشغيل.
    ref.read(clinicAccessRevProvider.notifier).state++;
    // م194 — إبطالٌ إداريّ اكتُشف أثناء الاستعمال ⇒ خروجٌ فوري.
    if (snap.result == LicenseGateResult.sessionRevoked) {
      _welcomeRevision++;
      await ref.read(authProvider.notifier).logout();
      return;
    }
    // م372 — والتقييمُ الحيُّ يتبع القاعدةَ نفسَها: انتهاءُ الاشتراك أثناء
    // العمل **لا يرمي الموظفةَ خارجَ الشاشة** وهي تُسجّل مريضاً — يتحوّل
    // التطبيقُ إلى وضع القراءة والشريطُ الأحمرُ يشرح (م371). أمّا الحظرُ
    // والتجميدُ فيبقيان جداراً فورياً كما كانا.
    if (!snap.allowed && !snap.readOnlyEntry) {
      // المنع يُبطل استمرار الترحيب، لا حمله المشترك ولا دليل النواة الصحيح.
      _welcomeRevision++;
      if (_state != _GateState.activation) {
        setState(() {
          _activationError = '';
          _state = _GateState.activation;
        });
      }
      return;
    }
    if (_state == _GateState.activation) {
      // كان ممنوعاً وصار مسموحاً (تجديدٌ أو رفعُ تجميدٍ من اللوحة) ⇒ المسارُ
      // الكاملُ من أوّله كي لا نتخطّى فحوصَ الإعداد والعيادات.
      await _decide();
      return;
    }
    final access = clinicAccessOf(ref.read(localDbProvider));
    if (access.needsPick) {
      // تخفيضٌ/تغييرٌ يوجب الاختيار ⇒ النافذةُ الإلزامية الآن. وإن كانت
      // مفتوحةً أصلاً فلا نُصفّر اختيارَ المستخدم الجاري.
      if (_state != _GateState.clinicsPick) _checkClinicsWithinPlan();
      return;
    }
    if (_state == _GateState.clinicsPick) {
      // عودة الجلسة المفتوحة فورية؛ منتقي الإقلاع لا يثبت جاهزية النواة.
      if (attempt.enteredShell) {
        _goHome();
      } else {
        await _runWelcome(
          localReady: _localSetupEvidence?.complete == true &&
              isSetupComplete(attempt.db, attempt.uid, _configFresh()),
        );
      }
    }
  }

  @override
  void dispose() {
    _cancelStartup();
    WidgetsBinding.instance.removeObserver(this);
    _pokeSub?.cancel();
    _pokeDebounce?.cancel();
    _periodicRecheck?.cancel();
    _centerCtl.dispose();
    _currencyCtl.dispose();
    // م180/ج — متحكمات خطوتَي المعالجات والمختبرات.
    for (final (a, b) in _svcCtls) {
      a.dispose();
      b.dispose();
    }
    for (final l in _labCtls) {
      l.name.dispose();
      for (final (a, b) in l.types) {
        a.dispose();
        b.dispose();
      }
    }
    _codeCtl.dispose();
    for (final c in _clinicCtls) {
      c.dispose();
    }
    super.dispose();
  }

  ({LocalDb db, String uid}) get _r => (
    db: ref.read(localDbProvider),
    uid: ref.read(authProvider) is SignedIn
        ? (ref.read(authProvider) as SignedIn).user.uid
        : '',
  );

  Map<String, Object?> _config() => ref.read(appConfigProvider);

  /// م199 — قراءةُ الإعدادات **طازجةً من القاعدة**، لا من المخبأ.
  ///
  ///  العلّة: `appConfigProvider` مذكَّرٌ (memoized) ولا يُبطَل إلا برفع
  ///  `configRevProvider`، والمزامنة لا ترفعه إلا عند دورةٍ **ناجحة
  ///  تماماً** (`engine.dart` → `providers.dart`). و`_refreshAllCaches()`
  ///  في أول `_decide()` يثبّت اللقطة **الفارغة** قبل السحب. فحتى لو نزلت
  ///  صفوفُ الحساب إلى SQLite (والدمج يُثبَّت لكل صفحةٍ على حدة)، يعيد
  ///  المخبأُ الخريطةَ الفارغة نفسها ⇒ يُحكَم «جديد» على حسابٍ مهيَّأ.
  ///  الحكمُ على وجود بياناتٍ لا يجوز أن يمرّ بمخبأ.
  Map<String, Object?> _configFresh() {
    final v = ref.read(reposProvider).settings.get('app.config');
    return v is Map ? Map<String, Object?>.from(v) : <String, Object?>{};
  }

  /// م32 — قفز كل عدّادات النسخ: يجبر كل المزوّدات المؤقتة على إعادة
  /// القراءة من القاعدة (النظيفة بعد مسح تبديل الحساب) قبل أي حكم/عرض.
  void _refreshAllCaches() {
    ref.read(configRevProvider.notifier).state++;
    ref.read(patientsRevProvider.notifier).state++;
    ref.read(financeRevProvider.notifier).state++;
    ref.read(queueRevProvider.notifier).state++;
    ref.read(apptRevProvider.notifier).state++;
    ref.read(xrayVersionProvider.notifier).state++;
  }

  /// م36 — تصفير حالة الواجهة عند **كل** عبور للبوابة (دخول أو فتح):
  /// حالة الجلسة السابقة (تبويب نشط، عيادة مفتوحة داخل السجلات، نص بحث،
  /// مسودات) كانت تعيش في الذاكرة عبر الخروج/الدخول فظهرت شاشة عيادة
  /// الحساب القديم تحت الحساب الجديد. القاعدة: البداية دائماً من
  /// «الرئيسية» بواجهة نظيفة بلا أي أثر من جلسة/حساب سابق.
  void _resetUiState() {
    ref.read(activeTabProvider.notifier).state = 'home';
    ref.read(openClinicProvider.notifier).state = null;
    ref.read(patientSearchProvider.notifier).state = '';
    ref.read(addVisitDraftProvider.notifier).state = null;
    ref.read(followUpDraftProvider.notifier).state = null;
    ref.read(financeSectionProvider.notifier).state = 'menu';
  }

  /// استئناف سريع لحسابٍ مكتمل على هذا الجهاز: نحسم من التخبئة المحلية
  /// (بما فيها فترة السماح/انتهاء التخبئة/تلاعب الساعة) ونرسم الصدفة أولاً؛
  /// التحقق الحي من الترخيص والنسخة يعملان بعد أول إطار. الحظر الصريح أو
  /// غياب إعداد محلي مكتمل يبقيان على البوابة الصارمة المعتادة.
  bool _resumeConfiguredSessionFromCache() {
    final r = _r;
    if (_localSetupEvidence?.complete != true ||
        ref.read(authProvider.notifier).justLoggedIn ||
        !isSetupComplete(r.db, r.uid, _configFresh())) {
      return false;
    }
    final license = ref.read(licenseServiceProvider);
    // حسابٌ سحابي بلا تخبئةٍ محلية بعد ما زال يحتاج الحسم الصريح قبل الدخول.
    if (license.hasCloudTransport && !license.hasCachedSnapshot) return false;
    final snap = license.evaluateCached();
    if (!snap.allowed && !snap.readOnlyEntry) return false;
    _license = snap;
    ref.read(currentLicenseProvider.notifier).state = snap;
    ref.read(clinicAccessRevProvider.notifier).state++;
    final clinicsOkay = _checkClinicsWithinPlan();
    if (clinicsOkay) {
      if ((hasLockVerifier(r.db) || biometricEnabled(r.db)) &&
          lockOnStartEnabled(r.db)) {
        ref.read(lockedProvider.notifier).state = true;
      }
      _goHome();
    }
    // لا نحجب أول إطار بانتظار الشبكة. القيود الصريحة عند وصولها ما زالت
    // تغيّر الحالة إلى شاشة التحديث/التفعيل أو تُسقط الجلسة الملغاة.
    unawaited(ref.read(storageMeterProvider).refreshFromServer());
    unawaited(_refreshCachedSecurity(_startup!));
    return true;
  }

  Future<void> _refreshCachedSecurity(_StartupAttempt attempt) async {
    if (!await _checkMinVersion() || !_isCurrent(attempt)) return;
    await _recheckLicense();
  }

  /// م472-إقلاع — يُسجّل مرحلةَ الإقلاع (للدائرة) مرّةً واحدةً لكلِّ انتقال،
  /// فلا setState عبثيّ. ولا ينزل للخلف أبداً (رتيب).
  void _setBoot(BootPhase p) {
    if (!mounted || p.index <= _bootPhase.index) return;
    setState(() => _bootPhase = p);
  }

  /// م472-إقلاع — **نبدأ مسبارَ الحساب توازياً** مع فحصَي النسخة والترخيص
  /// (نداءُ قراءةٍ بلا أثر). كان يُنتظر تسلسلياً **بعد** الفحصين فيُضاف زمنُه
  /// إلى زمن الإقلاع؛ والآن يجري أثناءهما فيقصر الانتظارُ الظاهر. يعيد
  /// `null` في الوضع المحليّ (لا مسبارَ أصلاً)، ولا يرمي أبداً (يُبتلع الفشل
  /// داخلياً كما في مسار `_resolveNewAccount`).
  Future<Map<String, Object?>?>? _startAccountProbe() {
    final t = ref.read(transportProvider);
    if (t is! AccountProbeTransport) return null;
    final probe = t as AccountProbeTransport;
    return Future<Map<String, Object?>?>(() async {
      try {
        return await probe.accountConfigProbe();
      } catch (_) {
        return null;
      }
    });
  }

  /// القرار على الإقلاع — توأم onMounted في الأصل.
  Future<void> _decide({bool userRetry = false}) async {
    if (!mounted) return;
    _cancelStartup();
    _verifiedExistingAccount = false;
    _verifyCenter = '';
    _verifyClinics = 0;
    _verifyError = '';
    _verifyAttempt = 0;
    final initial = _r;
    final revision = _decisionRevision;
    final epoch = currentAccountEpoch;
    if (ref.read(multiClinicStartupDiagnosticProvider)) {
      bool current()=>mounted && revision==_decisionRevision &&
          currentAccountEpoch==epoch && _r.uid==initial.uid &&
          identical(_r.db,initial.db) && initial.db.getOwnerUid()==initial.uid &&
          ref.read(multiClinicStartupDiagnosticProvider);
      setState(() {
        _state=_GateState.selectiveDiagnostic;
        _multiClinicDiagnostic=null;
      });
      // Run only the dedicated read-only probe. No _StartupAttempt, engine,
      // account admission marker, setup mutation or global fallback.
      final result=await runMultiClinicStartupDiagnostic(ownerUid:initial.uid,
          transport:ref.read(transportProvider),
          membership:ref.read(membershipTransportProvider),isCurrent:current);
      if(current())setState(()=>_multiClinicDiagnostic=result);
      return;
    }
    final mode = ref.read(selectiveSyncModeProvider);
    final negotiatedSparse = mode == SelectiveSyncMode.sparse &&
        ref.read(selectiveSessionAdmissionProvider)?.mode == SelectiveSyncMode.sparse;
    if (mode == SelectiveSyncMode.undecided ||
        mode == SelectiveSyncMode.blocked ||
        (userRetry && negotiatedSparse)) {
      bool current() => mounted && revision == _decisionRevision &&
          currentAccountEpoch == epoch && _r.uid == initial.uid &&
          identical(_r.db, initial.db);
      final t = ref.read(transportProvider);
      final selective = t is SelectiveSyncCapabilityTransport
          ? await negotiateSelectiveSync(
              db: initial.db,
              ownerUid: initial.uid,
              transport: t as SelectiveSyncCapabilityTransport,
              isCurrent: current,
              pendingClean: () => countAccountPending(initial.db).isClean,
              clientReady: ref.read(selectiveProfileReadyProvider),
            )
          : SelectiveSyncMode.blocked;
      if (!current()) return;
      ref.read(selectiveSessionAdmissionProvider.notifier).state =
          SelectiveSessionAdmission(ownerUid: initial.uid, epoch: epoch,
              mode: selective);
      if (selective == SelectiveSyncMode.blocked) {
        setState(() {
          _state = _GateState.verifying;
          _verifyError = 'تعذّر التحقق من وضع المزامنة الانتقائية. '
              'لم تُمسح أي تغييرات ولم يبدأ تنزيل كامل. أعد المحاولة.';
        });
        return;
      }
    }
    final evidence = _localSetupEvidence;
    if (evidence == null || evidence.uid != initial.uid ||
        !identical(evidence.db, initial.db) ||
        evidence.epoch != currentAccountEpoch) {
      // الرصد الأول فقط محلي؛ تبديل الهوية يسقط الثقة حتى شاهد نواة جديد.
      // ختم الترحيل يبقى بعد حسم الفحوص الأمنية.
      final config = _configFresh();
      _localSetupEvidence = (uid: initial.uid, db: initial.db,
          epoch: currentAccountEpoch,
          complete: evidence == null && isAccountConfigured(config) &&
              (isSetupFlagSet(initial.db, initial.uid) ||
                  !setupInProgress(config)));
    }
    final attempt = _StartupAttempt(initial.uid, initial.db,
        ref.read(syncEngineProvider), currentAccountEpoch,
        userRetry: userRetry);
    _startup = attempt;
    if (attempt.engine.ctx.sparseReplication) {
      void monitor(EngineStatus status) {
        if (!_isCurrent(attempt) || !status.sparseControlBlocked ||
            _state == _GateState.activation || _state == _GateState.mustUpdate) {
          return;
        }
        // A newly configured staff gate or unsupported control shape must
        // close a previously opened sparse shell, not silently grant access.
        _welcomeRevision++;
        attempt.load?.finish(false);
        setState(() {
          _state = _GateState.verifying;
          _verifyError = 'الإقلاع الانتقائي لا يدعم إعدادات هذا الحساب بعد. '
              'لم تُحمّل بيانات المرضى أو تُحذف بياناتك.';
        });
      }
      attempt.engine.statusListeners.add(monitor);
      _sparseSecurityDetach = () => attempt.engine.statusListeners.remove(monitor);
    }
    _refreshAllCaches();
    _resetUiState();
    if (!attempt.engine.ctx.sparseReplication &&
        _resumeConfiguredSessionFromCache()) {
      return;
    }
    // إصلاح تبديل الحساب (حرج): بذر حصة/استهلاك الحساب الحالي من الخادم فور
    // العبور. خريطة الأحجام المحلية فارغةٌ لحسابٍ جديد على الجهاز نفسه، فلولا
    // هذا البذر لظهر حسابٌ ممتلئ على الخادم فارغاً محلياً وسُمح له بالرفع.
    // أفضل جهد ولا يعطّل البوابة (يبتلع الفشل داخلياً).
    unawaited(ref.read(storageMeterProvider).refreshFromServer());
    // م472-إقلاع — المسبارُ يُبدأ الآن فيجري بالتوازي مع فحصَي النسخة/الترخيص
    // أدناه (كان يُنتظر تسلسلياً بعدَهما). لا أثرَ له ولا يُعطّل شيئاً.
    final probeFut = _localSetupEvidence!.complete && !attempt.engine.ctx.sparseReplication
        ? null : _startAccountProbe();
    // م135 — حارس الترخيص أولاً: قبل أي ترحيبٍ أو إعداد.
    // المنتهي/المحظور/المجمَّد/بلا اشتراك ⇒ شاشةُ التفعيل.
    //
    // ⚠️ م323 — **تصحيحُ توثيقٍ لا تغييرُ سلوك**: كان هنا «بينما الإجبار
    // مطفأ (gate.enforce=false) … فلا تتغيّر التجربة». وهذا **لم يعد
    // يصف الإنتاج**: أعلامُ البوابة على المشروع الحيّ اليومَ
    // `{enforce, enforce_clinics, enforce_devices, enforce_storage}` =
    // **كلُّها true**. فكلُّ حجّةِ سلامةٍ مبنيةٍ على «الحارسُ نائمٌ فالسلوكُ
    // مطابقٌ لما قبله» **باطلة**، وهذا المسارُ يحجب فعلاً.
    //
    // 🔴 وحالةُ الأعلامِ تُقرأ من الخادم لا من هذا التعليق — فلا تبنِ على
    // نصٍّ مكتوبٍ حكماً على وضعِ الإنتاج (وهي قاعدةُ «القيودُ الموثَّقةُ
    // تُعامَل كادّعاءاتٍ تُختبر»).
    // م273/و-3 — الحدُّ الأدنى للنسخة **قبل** كلِّ شيء: نسخةٌ قديمةٌ قد
    // تكتب بصيغةٍ لم تعد مفهومةً على الخادم، فلا تُترك تعمل ثم تُصلَح.
    if (!await _checkMinVersion()) return;
    if (!_isCurrent(attempt)) return;
    _setBoot(BootPhase.version);
    if (!await _checkLicense() || !_isCurrent(attempt)) return;
    _setBoot(BootPhase.license);
    if (attempt.engine.ctx.sparseReplication) {
      await _resolveSparseAccount(attempt, probeFut);
      return;
    }
    // م192/ب — بوابة العيادات: خُفِّضت الخطة وعددُ العيادات فوق الحد ولا
    // قائمة نشطة صالحة ⇒ نافذةٌ إلزامية لا تُتجاوز حتى يختار المستخدم
    // عياداته النشطة (الباقي قراءةً فقط — لا حذف ولا فقدان بيانات).
    if (!_checkClinicsWithinPlan()) return;
    _setBoot(BootPhase.clinics);
    // م384 — الترقيمُ التلقائيّ: كلُّ ملفٍّ بلا رقمٍ يُمنح رقمَه هنا.
    //
    //  **ولماذا في هذا الموضع بعينه** — ثلاثةُ أسبابٍ مقيسةٍ لا تفضيلُ ذوق:
    //   ① `PostLoginGate` **المدخلُ الوحيدُ للمنصّتين** (`main.dart:205`)،
    //      و`DesktopShell` تُبنى **داخلَه** ⇒ توأمٌ مشتركٌ بسطرٍ واحد،
    //      ولا نسختان تفترقان (م240).
    //   ② **بعد** بوابة الترخيص والعيادات: فلا نكتب صفّاً قبل أن نعرف أنّ
    //      الحسابَ مأذونٌ له بالكتابة أصلاً.
    //   ③ **خارج معاملة المال** تماماً: `record_saver` يولّد المريضَ داخل
    //      معاملةٍ تُكتب فيها مبالغ، وهذا يجري بعدها بجلسةٍ كاملة.
    final r = _r;
    // ١) مكتمل محلياً (قديم/نفس الجهاز) ⇒ ترحيب (إن كان دخولاً صريحاً)
    //    أو الرئيسية مباشرة عند استعادة الجلسة.
    if (_localSetupEvidence!.complete &&
        isSetupComplete(r.db, r.uid, _configFresh())) {
      final fresh = ref.read(authProvider.notifier).justLoggedIn;
      if (fresh) {
        await _runWelcome(localReady: true);
      } else {
        // م86 — إقلاعٌ على جلسة مستعادة (لا دخولٌ صريح): إن وُجد مُتحقِّق
        // قفلٍ محلي فابدأ **مقفلاً**. قفلُ الخمول كان حالةَ ذاكرةٍ فقط
        // (`lockedProvider`), فإغلاقُ التطبيق وإعادةُ فتحه يُصفّرها ويدخل
        // بلا كلمة مرور — أي أن «الإغلاق» كان يتخطّى القفل كلّه. الآن كلُّ
        // إقلاعٍ بارد على جلسةٍ محفوظة يطلب كلمة المرور نفسها (أو الخروج)،
        // وهو سلوك المنتجات الطبية القياسي. والتحقّق محليٌّ فيعمل بلا شبكة.
        //
        // م87 — يحترم مفتاح الإعدادات: للمالك أن يعطّل قفل الإقلاع على جهازٍ
        // موثوق (تفضيلٌ محليٌّ لكل جهاز، لا مُزامَن). الافتراض مُفعَّل.
        //
        // م91 — البصمة وسيلةُ فتحٍ كاملة بذاتها: مفعِّلُها بلا مُتحقِّقٍ
        // (داخلُ Google قبل تعيين رمزٍ) كان إقلاعُه يتخطى القفل **صامتاً**
        // رغم أن مفتاح الإعدادات يوحي بعكس ذلك. الشرط الآن: توجد وسيلةُ
        // فتحٍ أيّاً كانت (مُتحقِّق أو بصمة) والمفتاح مفعَّل ⇒ ابدأ مقفلاً.
        // وبلا أي وسيلة يبقى الإقلاع مفتوحاً كما كان — قفلٌ لا فتحَ له
        // فخٌّ لا حماية، وتنبيهُ الإعدادات (م91/٥) يصارح المالك بذلك.
        if ((hasLockVerifier(r.db) || biometricEnabled(r.db)) &&
            lockOnStartEnabled(r.db)) {
          ref.read(lockedProvider.notifier).state = true;
        }
        _goHome();
      }
      return;
    }
    // ٢) لا دليل محلي ⇒ قد يكون حساباً مهيَّأً على جهازٍ جديد. **نسأل
    //    الخادم** قبل أي حكم (م199): الحكمُ المحلي وحده لا يميّز «جديد» من
    //    «لم يصل بعد»، وكِلاهما يظهر فارغاً على جهازٍ نظيف.
    if (!mounted) return;
    if (!await _resolveNewAccount(probe: probeFut) || !_isCurrent(attempt)) {
      return; // تولّت هي الحكم والعرض
    }
    // ٣) جديد فعلاً ⇒ نموذج الإعداد الإجباري.
    // م191/ز — أو معالجٌ انقطع: نستأنفه من خطوته بحقولٍ معبّأة مما كُتب،
    // فالمنعُ من الدخول بحسابٍ ناقص لا يجوز أن يعني إعادة كل شيءٍ يدوياً.
    _resumeSetupFromConfig();
    setState(() => _state = _GateState.setup);
  }

  /// QA-only sparse mode must prove the *current* split control config
  /// before entering the shell, even on an already configured device. A
  /// server which only has a legacy app.config or staff records cannot be
  /// represented by this restricted transport and must remain gated.
  Future<void> _resolveSparseAccount(
    _StartupAttempt attempt,
    Future<Map<String, Object?>?>? probe,
  ) async {
    if (!_isCurrent(attempt)) return;
    setState(() => _state = _GateState.verifying);
    void unsupported() {
      if (!_isCurrent(attempt) || _state == _GateState.activation ||
          _state == _GateState.mustUpdate) {
        return;
      }
      setState(() {
        _state = _GateState.verifying;
        _verifyError = 'الإقلاع الانتقائي لا يدعم إعدادات هذا الحساب بعد. '
            'لم تُحمّل بيانات المرضى أو تُحذف بياناتك.';
      });
    }

    final remote = await (probe ?? _startAccountProbe() ??
        Future<Map<String, Object?>?>.value(null));
    if (!_isCurrent(attempt)) return;
    if (remote == null || remote['configured'] != true ||
        remote['clinics'] is! List) {
      unsupported();
      return;
    }
    _verifiedExistingAccount = true;
    _verifyCenter = '${remote['center_name'] ?? ''}';
    _verifyClinics = _asInt(remote['clinic_count']);
    final ready = await _startStartupLoad(attempt).ready.future;
    if (!_isCurrent(attempt)) return;
    if (!ready || _verifyError.isNotEmpty) {
      unsupported();
      return;
    }

    final settings = ref.read(reposProvider).settings;
    final center = settings.get('cfg:s:centerName');
    final step = settings.get('cfg:s:setupStep');
    final splitClinics = <String>{
      for (final row in settings.rowsWithPrefix('cfg:l:clinics:').values)
        if (!row.deleted && row.value is Map &&
            (row.value as Map)['v'] is String)
          ((row.value as Map)['v'] as String).trim(),
    }..remove('');
    final expectedClinics = <String>{
      for (final clinic in remote['clinics'] as List)
        if (clinic is String && clinic.trim().isNotEmpty) clinic.trim(),
    };
    final config = _configFresh();
    final rawClinics = config['clinics'];
    if (rawClinics is! List) {
      unsupported();
      return;
    }
    final assembledClinics = <String>{
      for (final clinic in rawClinics)
        if (clinic is String && clinic.trim().isNotEmpty) clinic.trim(),
    };
    bool sameSet(Set<String> a, Set<String> b) =>
        a.length == b.length && a.containsAll(b);
    if (center is! Map || center['v'] != _verifyCenter ||
        step is! Map || step['v'] != 3 ||
        expectedClinics.isEmpty || !sameSet(splitClinics, expectedClinics) ||
        !sameSet(assembledClinics, expectedClinics) ||
        config['centerName'] != _verifyCenter || setupInProgress(config) ||
        !isSetupComplete(attempt.db, attempt.uid, config)) {
      unsupported();
      return;
    }

    ref.read(configRevProvider.notifier).state++;
    if (!_checkClinicsWithinPlan()) return;
    _setBoot(BootPhase.clinics);
    if (!ref.read(authProvider.notifier).justLoggedIn &&
        (hasLockVerifier(attempt.db) || biometricEnabled(attempt.db)) &&
        lockOnStartEnabled(attempt.db)) {
      ref.read(lockedProvider.notifier).state = true;
    }
    await _runWelcome();
  }

  /// م199 — حرسٌ أخير قبل أي كتابةٍ من المعالج: إن وصلت إعدادات الحساب
  /// أثناء فتح المعالج (أوفلاين ثم أونلاين، أو سحبٌ تأخّر) فالكتابة تستبدل
  /// قوائم الحساب الحقيقية بما كتبه المستخدم وتُدفَع للخادم — فتُمحى من
  /// أجهزته الأخرى. نتخلّى عن المعالج بصمتٍ ونُكمل للرئيسية بالإعدادات
  /// الحقيقية. يعيد true إن أُلغيت الكتابة.
  bool _abortIfConfigured() {
    final r = _r;
    if (!isSetupComplete(r.db, r.uid, _configFresh())) return false;
    ref.read(configRevProvider.notifier).state++;
    unawaited(_runWelcome());
    return true;
  }

  /// م199 — يحسم: هل هذا حسابٌ جديد فعلاً، أم مهيَّأٌ ولم يصل بعد؟
  ///
  ///  يعيد `true` **فقط** إذا ثبت أنه جديد ⇒ للمنادي أن يعرض المعالج.
  ///  وفي كل ما عدا ذلك يتولّى العرضَ بنفسه (دخولٌ أو شاشةُ استعادة) ويعيد
  ///  `false` — فلا يوجد مسارٌ يُظهر المعالج على حسابٍ قائم.
  ///
  ///  البلاغ الذي وُلد منه: حسابٌ مهيَّأ على الهاتف (مركزٌ و5 عيادات
  ///  ومعالجاتٌ ونسبٌ ومخابر) يطلب إعداداً من الصفر عند أول دخولٍ من
  ///  الكمبيوتر، ثم تختلف إعدادات الجهازين. والأخطر: ما يكتبه المستخدم في
  ///  المعالج يستبدل قوائم الحساب الحقيقية (العيادات والمعالجات والمخابر)
  ///  ويُدفَع للخادم — فتُمحى من الهاتف أيضاً.
  ///
  ///  الترتيب مقصود: **السؤال قبل السحب**. سؤالٌ واحد رخيص يحسم الحكم في
  ///  جزء من الثانية، بينما السحب الكامل لحسابٍ حقيقي قد لا يكتمل في ميزانية
  ///  الدورة. فإن قال الخادم «مهيَّأ» صرنا نعرف أن الانتظار واجب، وإن قال
  ///  «جديد» دخل المعالج فوراً بلا انتظار سحبٍ لا طائل منه.
  Future<bool> _resolveNewAccount({
    Future<Map<String, Object?>?>? probe,
  }) async {
    final attempt = _startup;
    if (attempt == null || !_isCurrent(attempt)) return false;
    final r = _r;
    final t = ref.read(transportProvider);
    final probe0 = t is AccountProbeTransport
        ? t as AccountProbeTransport
        : null;

    // بلا مسبار نجرب سحبة واحدة؛ فراغ جهاز سحابي ليس دليلاً على حساب جديد.
    if (probe0 == null) {
      setState(() => _state = _GateState.loading);
      try {
        await _startStartupLoad(attempt).work;
      } catch (_) {
        /* أوفلاين */
      }
      if (!_isCurrent(attempt)) return false;
      if (isSetupComplete(r.db, r.uid, _configFresh())) {
        await _runWelcome();
        return false;
      }
      if (!ref.read(licenseServiceProvider).hasCloudTransport &&
          ref.read(cloudConfigProvider) == null) {
        return true;
      }
      setState(() {
        _state = _GateState.verifying;
        _verifyError = 'تعذّر التحقق من حسابك — تحقق من الإنترنت.';
      });
      return false;
    }

    setState(() => _state = _GateState.verifying);
    Map<String, Object?> res;
    try {
      // م472-إقلاع — المسبارُ قد يكون جرى توازياً مع فحصَي النسخة/الترخيص
      // (انظر `_startAccountProbe`)؛ وإن غاب نطلبه الآن. ونتيجةُ null تعني
      // فشلاً ⇒ نُعالجها كما نُعالج الاستثناء أدناه (بلا إعادة نداء).
      if (probe != null) {
        final pre = await probe;
        if (pre == null) throw StateError('account-probe-failed');
        res = pre;
      } else {
        res = await probe0.accountConfigProbe();
      }
    } catch (_) {
      // تعذّر السؤال (أوفلاين/خادمٌ أقدم/خطأ). قد يكون الحساب مهيَّأً
      // ولا نعلم ⇒ **لا معالج**. إن وُجد دليلٌ محليٌّ كافٍ ندخل، وإلا
      // شاشةُ استعادةٍ بإعادة محاولة.
      if (!_isCurrent(attempt)) return false;
      if (isSetupComplete(r.db, r.uid, _configFresh())) {
        await _runWelcome();
        return false;
      }
      setState(() {
        _state = _GateState.verifying;
        _verifyError = 'تعذّر التحقق من حسابك — تحقق من الإنترنت.';
      });
      return false;
    }
    if (!_isCurrent(attempt)) return false;

    if (res['configured'] == false) {
      // جديدٌ فعلاً (أو معالجٌ انقطع فيُستأنف) — وهذا الحكم من الخادم لا
      // من فراغٍ محلي. للمنادي أن يعرض المعالج.
      return true;
    }
    if (res['configured'] != true) {
      setState(() {
        _state = _GateState.verifying;
        _verifyError = 'تعذّر التحقق من حسابك — تحقق من الإنترنت.';
      });
      return false;
    }

    // مهيَّأٌ على الخادم ⇒ يجب أن ننتظر وصولَ إعداداته، لا أن نسأل المستخدم
    // عنها. نسحب ونُعيد القراءة **طازجةً** بعد كل محاولة.
    _verifiedExistingAccount = true;
    _verifyCenter = '${res['center_name'] ?? ''}';
    _verifyClinics = _asInt(res['clinic_count']);
    if (!mounted) return false;
    setState(() {
      _state = _GateState.verifying;
      _verifyError = '';
      _verifyAttempt = 0;
      // م472-إقلاع — نعرف الآن أنّ الحسابَ قائمٌ ونحضر إعداداته (المرحلة).
      _bootPhase = BootPhase.settings;
    });
    // 🔴 م472/P0 — **لا تنتظر دورةَ مزامنةٍ كاملة**.
    //
    // كان: `await syncNow()` — ودورةُ السحب سقفُها 20 ث، فتُدمج الصفحاتُ كلُّها
    // (الإعداداتُ أوّلُها) **ثم** تعود البوابةُ لتفحص ⇒ فحسابٌ بمليون سجلٍّ
    // ينتظر ~20 ث قبل أن يفتح رغم أنّ إعداداته وصلت في الثانية الأولى.
    //
    // الآن: نراقب الإعدادات كل 250 مث، ثم يستهلك الترحيب العمل نفسه وينتظر
    // جاهزية النواة الحالية (أو سحباً كاملاً ناجحاً)، لا الإعدادات وحدها.
    final startupLoad = _startStartupLoad(attempt);
    // م472/ب — عدّادُ الثواني **حقيقيٌّ** (وقتٌ منقضٍ على ساعة الجدار) لا
    // ضربَ نبضات: كلُّ 250 مث نبضةُ فحص، وكان `ticks ~/ 4` يفترض انتظامَها
    // فينحرف الرقمُ عن الزمن الفعلي إن تجمّد مؤقّتٌ أو تعطّل إطارٌ تحت الحمل.
    // نأخذ الفرق من نقطة البداية نفسِها التي منها انطلقت المهلة.
    final startedAt = DateTime.now();
    var expired = false;
    final timeout = Timer(const Duration(seconds: 90), () {
      expired = true;
      attempt.load?.finish(false);
    });
    var shownSecs = 0;
    var shownRows = -1;
    var prevCfg = _configFresh();
    var prevStamp = r.db.cfgStamp;
    try {
      while (_isCurrent(attempt) && !expired) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
        if (!_isCurrent(attempt)) return false;
        final freshCfg = _configFresh();
        final freshStamp = r.db.cfgStamp;
        if (freshStamp != prevStamp || !_configDeepEqual(prevCfg, freshCfg)) {
          prevCfg = freshCfg;
          prevStamp = freshStamp;
          // نبضةٌ للمخبأ فقط عند تغيّر الإعدادات فعلاً.
          ref.read(configRevProvider.notifier).state++;
        }
        if (isSetupComplete(r.db, r.uid, freshCfg)) {
          if (!_checkClinicsWithinPlan()) return false;
          await _runWelcome();
          return false;
        }
        // No request is still running after a terminal cycle failure. Do
        // not show a spinner for the remaining 90-second budget.
        if (startupLoad.result?.ok == false) break;
        // رقمٌ متزايدٌ = «التطبيقُ يعمل» لا انتظارُ صمّاء. نُحدِّث الإطار عند
        // تغيّر الثانية فقط (لا كلَّ نبضة) فلا نُثقله setState عبثاً.
        final secs = DateTime.now().difference(startedAt).inSeconds;
        // م472-إقلاع — عددُ السجلات المُدمَجة **المقيس** (يُعرض تحت الدائرة):
        // دليلٌ حيّ أنّ التحميلَ يتقدّم. نُحدِّث عند تغيّر الرقم فقط.
        final rows = ref.read(syncActivityProvider).rows;
        if (secs != shownSecs || rows != shownRows) {
          shownSecs = secs;
          shownRows = rows;
          setState(() {
            _verifyAttempt = secs;
            _bootRows = rows;
          });
        }
      }
      if (!_isCurrent(attempt)) return false;
      // انتهت المهلة ولم تصل: نصارح المستخدم ونتيح إعادة المحاولة. ولا معالجَ
      // إعدادٍ بحالٍ — حسابُه موجودٌ ومعروفٌ اسمُه وعددُ عياداته.
      setState(() {
        _state = _GateState.verifying;
        _verifyError = 'حسابك موجود وإعداداته لم تُكتمل تحميلاً بعد.';
      });
      return false;
    } finally {
      final load = attempt.load;
      if (_isCurrent(attempt) && _state == _GateState.clinicsPick &&
          load != null && !load.ready.isCompleted) {
        // يبقى شاهد النواة حياً خلف المنتقي، لكن بمهلة الاستعادة نفسها.
        load.deadline = timeout;
      } else {
        timeout.cancel();
        load?.finish(false);
      }
    }
  }

  static int _asInt(Object? v) =>
      v is int ? v : (v is num ? v.toInt() : int.tryParse('$v') ?? 0);

  static bool _configDeepEqual(Object? a, Object? b) {
    if (identical(a, b)) return true;
    if (a is Map && b is Map) {
      if (a.length != b.length) return false;
      for (final e in a.entries) {
        if (!b.containsKey(e.key) || !_configDeepEqual(e.value, b[e.key])) {
          return false;
        }
      }
      return true;
    }
    if (a is List && b is List) {
      if (a.length != b.length) return false;
      for (var i = 0; i < a.length; i++) {
        if (!_configDeepEqual(a[i], b[i])) return false;
      }
      return true;
    }
    return a == b;
  }

  /// م191/ز — استئناف معالجٍ منقطع: الخطوة من `setupStep`، والحقول مما
  /// كُتب في `app.config`. حسابٌ جديد (بلا المفتاح) لا يتأثر إطلاقاً.
  void _resumeSetupFromConfig() {
    final cfg = _config();
    final storedStep = setupResumeStep(cfg);
    final ratesPending = cfg[kSetupRateChoicePendingKey] == true;
    final labsPending = cfg[kSetupLabsPendingKey] == true;
    final logoPending = cfg[kSetupLogoPendingKey] == true;
    final currencyPending = cfg[kSetupCurrencyPendingKey] == true;
    final step = currencyPending
        ? 5
        : logoPending
        ? 4
        : labsPending
        ? 3
        : ratesPending
        ? 2
        : storedStep;
    if (step <= 0) return;
    _step = step;

    final name = '${cfg['centerName'] ?? ''}'.trim();
    if (name.isNotEmpty) _centerCtl.text = name;
    final currency = '${cfg['currency'] ?? ''}'.trim();
    if (currency.isNotEmpty) _currencyCtl.text = currency;

    final clinics = <String>[
      for (final c in (cfg['clinics'] as List? ?? const []))
        if ('$c'.trim().isNotEmpty) '$c'.trim(),
    ];
    if (clinics.isNotEmpty) {
      for (final c in _clinicCtls) {
        c.dispose();
      }
      _clinicCtls
        ..clear()
        ..addAll([for (final c in clinics) TextEditingController(text: c)]);
    }

    // المعالجات: المقفلة تُلحق آلياً عند الحفظ فلا تُعرض صفوفاً حرة.
    final prices = cfg['servicePrices'];
    final priceOf = prices is Map ? Map<String, Object?>.from(prices) : null;
    final services = <String>[
      for (final s in (cfg['services'] as List? ?? const []))
        if ('$s'.trim().isNotEmpty && !kLockedServices.contains('$s'.trim()))
          '$s'.trim(),
    ];
    if (services.isNotEmpty) {
      for (final (a, b) in _svcCtls) {
        a.dispose();
        b.dispose();
      }
      _svcCtls
        ..clear()
        ..addAll([
          for (final s in services)
            (
              TextEditingController(text: s),
              TextEditingController(text: _priceText(priceOf?[s])),
            ),
        ]);
    }
  }

  /// سعرٌ محفوظ نصاً للحقل — الغائب والصفر يظهران فارغين لا «0» ولا «null».
  static String _priceText(Object? v) {
    final n = v is num ? v : num.tryParse('${v ?? ''}');
    return (n == null || n == 0) ? '' : '$n';
  }

  /// م135 — يقيّم الترخيص. يعيد true للمتابعة، أو يعرض شاشة التفعيل ويعيد
  /// false. يُبقي حالة التحميل أثناء نداء الخادم.
  /// م273/و-3 — يُرجع `true` **للمرور**. والفشلُ يمرّ دائماً (يفتح لا يُغلق):
  /// عيادةٌ لا تفتح تطبيقَها لا تعمل، فحجبٌ بالخطأ أسوأُ من نسخةٍ قديمة.
  String _updateUrl = '';
  String _minVersion = '';

  Future<bool> _checkMinVersion() {
    final attempt = _startup;
    if (attempt == null || !_isCurrent(attempt)) return Future.value(false);
    return attempt.versionDecision ??= _resolveMinVersion(attempt).then(
      (allowed) => _isCurrent(attempt) && allowed,
    );
  }

  Future<bool> _resolveMinVersion(_StartupAttempt attempt) async {
    final t = ref.read(transportProvider);
    if (t is! NotificationsTransport) return true; // وضعٌ محليٌّ: لا حدَّ
    Map<String, Object?> update = const {};
    try {
      update = await (t as NotificationsTransport).getAppUpdate();
    } catch (_) {
      // فشل النقل يمر؛ القرار المشترك أعلاه يحجب المحاولة المتقادمة.
      return true;
    }
    if (!_isCurrent(attempt)) return false;
    if (!blockedByMinVersion(update: update, current: appVersion)) return true;
    setState(() {
      _minVersion = '${update['min_version'] ?? ''}'.trim();
      _updateUrl = '${update['url'] ?? ''}'.trim();
      _state = _GateState.mustUpdate;
    });
    return false;
  }

  /// م384 — يمنح كلَّ ملفٍّ بلا رقمٍ رقمَه، مرّةً في كلِّ جلسة.
  ///
  /// **صامتٌ عمداً**: هذا ليس عملاً طلبه المستخدمُ الآن، بل تهيئةُ بياناتٍ
  /// خلفية. فنجاحُه لا يُخبر عنه (شريطٌ يقول «مُنح 40 رقماً» عند كلِّ إقلاعٍ
  /// ضجيجٌ لا معلومة)، وفشلُه لا يُوقف الدخول — الملفُّ يُفتح بالاسم كما كان
  /// دائماً، والرقمُ راحةٌ إضافيةٌ لا شرطُ عمل.
  ///
  /// 🔴 **ولا استثناءَ يصعد من هنا**: هذه دالّةٌ في مسار الإقلاع، واستثناءٌ
  /// غيرُ ملتقَطٍ فيها **يمنع الدخولَ إلى التطبيق كلِّه** — أي «حجبٌ بلا
  /// مخرج» بسبب ميزةِ راحة. فكلُّ شيءٍ داخلَ `try`.
  void _sweepFileCodes() {
    try {
      ref
          .read(reposProvider)
          .patients
          .assignMissingFileCodes(
            // بصمةُ **الجهاز** لا الحساب: المطلوبُ أن يفترق جهازان، وهي نفسُ
            // البصمة التي يستعملها المنحُ اليدويّ ⇒ لاحقةٌ واحدةٌ للجهاز مهما
            // كان مصدرُ المنح، فلا يحمل جهازٌ لاحقتين.
            fingerprint: HardwareId.raw ?? '',
          );
    } catch (_) {
      /* تهيئةٌ خلفيةٌ — لا تُعطّل دخولاً */
    }
  }

  Future<bool> _checkLicense() async {
    if (!mounted) return false;
    setState(() => _state = _GateState.loading);
    final attempt = _startup;
    final snap = await ref.read(licenseServiceProvider).evaluate();
    if (!mounted || (attempt != null && !_isCurrent(attempt))) return false;
    // نُبقي اللقطة دائماً (حتى عند السماح) كي تقرأ شاشة الإعداد حدّ العيادات.
    _license = snap;
    // م348 — وتُنشر للواجهات (تبويبُ الأشعة وشريطُ التخزين يتبعان الخطة).
    ref.read(currentLicenseProvider.notifier).state = snap;
    // م372 — ونبضةُ إعادة الحسم هنا أيضاً (انظر التفصيل في `_recheckLicense`):
    // تقييمٌ ناجحٌ يعني لقطةً جديدةً، فلا تبقى الواجهةُ على القديمة.
    ref.read(clinicAccessRevProvider.notifier).state++;
    // م194 — أبطلت الإدارة الجلسات: **خروجٌ فعلي** (إسقاط الجلسة المحلية)
    // لا مجرد شاشة — فلا يبقى رمز وصولٍ صالحاً يعمل حتى انتهائه. البيانات
    // المحلية لا تُمسّ (خروجٌ عادي لا مسحٌ مصنعي).
    if (snap.result == LicenseGateResult.sessionRevoked) {
      await ref.read(authProvider.notifier).logout();
      return false;
    }
    // م372 — 🔴 **المنتهي يدخل في وضع القراءة، لا يُحجز على جدار التفعيل.**
    //
    // كان الشرطُ `snap.allowed` وحدَه ⇒ من انتهى اشتراكُه **لا يرى سجلاتِ
    // مرضاه إطلاقاً** ولا يُصدّرها. وذلك يخالف ثلاثةَ أمورٍ معاً: قرارَ
    // المالك («يبقى العرضُ والتصديرُ وحفظُ الصور») · و**رسالةَ الخادم
    // نفسِها** التي تَعِد حرفياً `renew to sync (read/export remain
    // available)` · وأنّ منعَ طبيبٍ من قراءة سجلاتِ مرضاه أثقلُ من أن يكون
    // أداةَ تحصيل.
    //
    // والكتابةُ **مصدودةٌ بالكامل** لا بإخفاء أزرار: `clinicAccessOf` تُرجع
    // كلَّ العيادات قراءةً فقط، وحارسٌ على مستوى الحساب في منفذ الكتابة
    // يصدّ حتى `settings` والصفوفَ التي لا عيادةَ لها. فلا كتابةٌ تنجح
    // محلياً ثمّ يرفضها الخادمُ (وهو التباينُ الصامتُ الذي نتجنّبه).
    //
    // والحظرُ والتجميدُ وتلاعبُ الساعة وحدُّ الأجهزة **تبقى جُدُراً** كما
    // كانت — انظر `LicenseSnapshot.readOnlyEntry`.
    if (snap.allowed || snap.readOnlyEntry) return true;
    setState(() {
      _activationError = '';
      _state = _GateState.activation;
    });
    return false;
  }

  /// حد العيادات الفعّال (0 = بلا حدّ) — من لقطة الترخيص أو التخبئة المتزامنة.
  int get _maxClinics {
    final m = _license?.maxClinics ?? 0;
    return m > 0 ? m : ref.read(licenseServiceProvider).cachedMaxClinics();
  }

  /// م192/ب — هل عيادات الحساب ضمن خطة الاشتراك؟ true = تابع؛ false =
  /// عُرضت نافذة الاختيار الإلزامية. تعمل من التخبئة المحلية (بلا شبكة).
  bool _checkClinicsWithinPlan() {
    final access = clinicAccessOf(ref.read(localDbProvider));
    if (!access.needsPick) return true;
    // م194 — نبذر بالنشطة **الفعلية** لا المخزَّنة: بعد ترقيةٍ (1←3) تكون
    // الفعلية هي المؤشَّرة مسبقاً، فيرى المستخدم خاناتِه الحرّة فوراً.
    _pickedClinics
      ..clear()
      ..addAll(access.effectiveActive.where(access.allClinics.contains));
    setState(() {
      _clinicsPickError = '';
      _savingClinicsPick = false;
      _state = _GateState.clinicsPick;
    });
    return false;
  }

  /// م194 — إنشاء عيادةٍ جديدة من داخل نافذة الاختيار وتفعيلها فوراً.
  /// تُكتب في app.config (تُزامَن كبقية العيادات) وتُضاف للمختارة — ما دامت
  /// هناك خانةٌ حرّة ضمن حدّ الخطة. يغطي «عيادتان وخطة 3» و«صفر عيادات».
  Future<void> _addClinicFromPick() async {
    final access = clinicAccessOf(ref.read(localDbProvider));
    final max = access.maxClinics;
    if (max > 0 && _pickedClinics.length >= max) {
      setState(
        () => _clinicsPickError = 'لا توجد خانةٌ حرّة — خطتك تسمح بـ$max.',
      );
      return;
    }
    final ctl = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (dctx) => AlertDialog(
        title: const Text('عيادة جديدة', style: TextStyle(fontSize: 16)),
        content: TextField(
          key: const Key('new-clinic-name'),
          controller: ctl,
          autofocus: true,
          textInputAction: TextInputAction.done,
          decoration: const InputDecoration(
            labelText: 'اسم العيادة',
            border: OutlineInputBorder(),
            isDense: true,
          ),
          onSubmitted: (v) => Navigator.pop(dctx, v.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dctx),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            key: const Key('new-clinic-save'),
            onPressed: () => Navigator.pop(dctx, ctl.text.trim()),
            child: const Text('إضافة'),
          ),
        ],
      ),
    );
    if (name == null || name.isEmpty || !mounted) return;
    if (access.allClinics.contains(name)) {
      setState(() => _clinicsPickError = 'توجد عيادةٌ بهذا الاسم.');
      return;
    }
    final repos = ref.read(reposProvider);
    final cur = repos.settings.get('app.config');
    final cfg = cur is Map
        ? Map<String, Object?>.from(cur)
        : <String, Object?>{};
    final list = [...access.allClinics, name];
    cfg['clinics'] = list;
    repos.settings.set('app.config', cfg);
    ref.read(configRevProvider.notifier).state++;
    setState(() {
      _pickedClinics.add(name);
      _clinicsPickError = '';
    });
  }

  /// م192/ب — حفظ الاختيار على الخادم ثم استئناف الحسم من أوله.
  Future<void> _saveClinicsPick() async {
    final max = _maxClinics;
    if (_pickedClinics.isEmpty || (max > 0 && _pickedClinics.length > max)) {
      return;
    }
    setState(() {
      _savingClinicsPick = true;
      _clinicsPickError = '';
    });
    try {
      await ref
          .read(licenseServiceProvider)
          .setActiveClinics(_pickedClinics.toList());
      if (!mounted) return;
      // نبضة إعادة حسمٍ لوصول العيادات في كل الواجهات (هاتف + سطح مكتب).
      ref.read(clinicAccessRevProvider.notifier).state++;
      await _decide();
    } on LicenseException catch (e) {
      if (!mounted) return;
      setState(() {
        _savingClinicsPick = false;
        _clinicsPickError = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _savingClinicsPick = false;
        _clinicsPickError =
            'تعذّر الاتصال بالخادم — تحقق من الإنترنت ثم أعد المحاولة.';
      });
    }
  }

  /// تفعيل بالكود المُدخَل — عند النجاح يُعاد الحسم من أول البوابة.
  Future<void> _activate() async {
    final code = _codeCtl.text.trim();
    if (code.isEmpty) {
      setState(() => _activationError = 'أدخل كود التفعيل.');
      return;
    }
    setState(() {
      _activating = true;
      _activationError = '';
    });
    try {
      final snap = await ref.read(licenseServiceProvider).activate(code);
      if (!mounted) return;
      if (snap.allowed) {
        _codeCtl.clear();
        setState(() => _activating = false);
        // م195 — تحذير المساحة بعد تفعيلٍ **ناجح**: نافذة الخيارين تُعرض
        // ثم يتابع الدخول طبيعياً (كان الحارس يرفض التفعيل نفسه فيحبس
        // المستخدم بلا مخرج — بلاغ المالك «الأكواد ما عم تتطبق»).
        final over = snap.storageOverAfter;
        if (over != null && mounted) {
          int n(Object? v) => int.tryParse('$v') ?? 0;
          await _showStorageOverLimitDialog(
            StorageOverLimitException(
              usedBytes: n(over['used']),
              quotaBytes: n(over['quota']),
              overBytes: n(over['over']),
            ),
            activated: true,
          );
        }
        if (!mounted) return;
        await _decide(); // اشتراكٌ فعّالٌ الآن ⇒ ترحيب/إعداد/رئيسية
      } else {
        setState(() {
          _activating = false;
          _license = snap;
          _activationError = 'فُعّل الكود لكن الاشتراك ما زال غير فعّال.';
        });
      }
    } on StorageOverLimitException catch (e) {
      // م192/ج — تخفيضٌ اصطدم بالمساحة: نافذة الخيارين الإلزامية بالأرقام.
      if (!mounted) return;
      setState(() {
        _activating = false;
        _activationError = '';
      });
      await _showStorageOverLimitDialog(e);
    } on LicenseException catch (e) {
      if (!mounted) return;
      setState(() {
        _activating = false;
        _activationError = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _activating = false;
        _activationError = 'تعذّر التفعيل: $e';
      });
    }
  }

  /// م192/ج — نافذة «المساحة أكبر من الخطة الجديدة»: توضح المستخدم/الحصة
  /// الجديدة/الزائد، وتعرض الخيارين — تحرير مساحة (حذف صورٍ يدوي ثم إعادة
  /// إدخال الكود نفسه) أو مساحة إضافية من مزوّد الخدمة. لا حذف تلقائي.
  Future<void> _showStorageOverLimitDialog(
    StorageOverLimitException e, {
    bool activated = false,
  }) {
    Widget row(String label, String value, {Color? color}) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: const TextStyle(fontSize: 12.5)),
          Text(
            value,
            textDirection: TextDirection.ltr,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w800,
              color: color,
            ),
          ),
        ],
      ),
    );
    return showDialog<void>(
      context: context,
      builder: (dctx) => AlertDialog(
        key: const Key('storage-over-limit-dialog'),
        title: Row(
          children: [
            Icon(
              Icons.sd_storage_rounded,
              color: activated
                  ? (GlassColors.active(dctx)
                        ? GlassColors.of(dctx).gold
                        : _gold)
                  : (GlassColors.active(dctx)
                        ? GlassColors.of(dctx).red
                        : _softRed),
              size: 22,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                activated
                    ? 'فُعّل الاشتراك — لكن المساحة ممتلئة'
                    : 'المساحة أكبر من الخطة الجديدة',
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              activated
                  ? 'تم تفعيل اشتراكك بنجاح وحدودُ خطتك الجديدة سارية. '
                        'لكن مساحتك المستخدمة تتجاوز حصة الخطة، فرفعُ صورٍ '
                        'جديدة سيبقى متوقفاً حتى تحرّر مساحة. بياناتك كلها '
                        'سليمة ولن يُحذف منها شيء تلقائياً.'
                  : 'لم يُفعَّل الكود ولم يتغيّر اشتراكك — بياناتك كلها '
                        'سليمة ولن يُحذف منها شيء تلقائياً.',
              style: const TextStyle(fontSize: 12.5, height: 1.7),
            ),
            const SizedBox(height: 10),
            row('المساحة المستخدمة', humanBytesAr(e.usedBytes)),
            row('حصة الخطة الجديدة', humanBytesAr(e.quotaBytes)),
            row(
              'الزائد عن الحصة',
              humanBytesAr(e.overBytes),
              color: (GlassColors.active(dctx)
                  ? GlassColors.of(dctx).red
                  : _softRed),
            ),
            const SizedBox(height: 10),
            Text(
              activated
                  ? 'أمامك خياران:\n'
                        '١) حرّر مساحة: احذف صوراً لا تحتاجها فيعود الرفع '
                        'تلقائياً.\n'
                        '٢) مساحة إضافية: راجع مزوّد الخدمة لإضافة مساحةٍ '
                        'فوق حصة خطتك.'
                  : 'أمامك خياران:\n'
                        '١) حرّر مساحة: احذف صوراً لا تحتاجها من التطبيق حتى '
                        'يصير استهلاكك ضمن الحصة الجديدة، ثم أدخل الكود نفسه '
                        'مجدداً (ما زال صالحاً).\n'
                        '٢) مساحة إضافية: راجع مزوّد الخدمة لإضافة مساحةٍ فوق '
                        'الخطة، ثم أعد المحاولة.',
              style: const TextStyle(fontSize: 12.5, height: 1.8),
            ),
          ],
        ),
        actions: [
          TextButton(
            key: const Key('storage-over-close'),
            onPressed: () => Navigator.pop(dctx),
            child: const Text('حسناً'),
          ),
        ],
      ),
    );
  }

  Future<void> _logoutFromActivation() async {
    await ref.read(authProvider.notifier).logout();
  }

  /// يبدأ التحميل قبل الحركة؛ 300 مث للدخول و500 للخروج بلا انتظار مصطنع.
  Future<void> _runWelcome({bool localReady = false}) async {
    final attempt = _startup;
    if (attempt == null || !_isCurrent(attempt)) return;
    if (!_checkClinicsWithinPlan()) return;
    final revision = ++_welcomeRevision;
    bool currentWelcome() => _isCurrent(attempt) &&
        revision == _welcomeRevision && _state == _GateState.welcome;
    final load = _startStartupLoad(attempt);
    setState(() {
      _centerName = ref.read(centerNameProvider);
      // م88 — اسم حساب Google (إن وُجد) لترحيبٍ شخصيّ: «أهلاً بك مجدداً، د. أحمد».
      final a = ref.read(authProvider);
      _greetName = a is SignedIn ? (a.user.displayName ?? '') : '';
      _state = _GateState.welcome;
      _welcomeOut = false;
      for (var i = 0; i < 4; i++) {
        _lineIn[i] = false;
      }
    });
    await Future<void>.delayed(_fadeInDelay);
    if (!currentWelcome()) return;
    // تدرّج ظهور الأسطر — transition-delay: 0/140/300/460ms.
    const delays = [0, 140, 300, 460];
    for (var i = 0; i < 4; i++) {
      Future<void>.delayed(Duration(milliseconds: delays[i]), () {
        if (currentWelcome()) {
          setState(() => _lineIn[i] = true);
        }
      });
    }
    if (!localReady && !await load.ready.future) {
      if (currentWelcome()) {
        setState(() {
          _state = _GateState.verifying;
          _verifyError = 'حسابك موجود وإعداداته لم تُكتمل تحميلاً بعد.';
        });
      }
      return;
    }
    if (!currentWelcome()) return;
    if (!localReady) _promoteLocalSetupEvidence(attempt);
    if (!_checkClinicsWithinPlan()) return;
    setState(() => _welcomeOut = true);
    await Future<void>.delayed(_fadeOut);
    if (!currentWelcome() || !_checkClinicsWithinPlan()) return;
    load.finish(false);
    _goHome();
  }

  void _goHome() {
    if (!mounted) return;
    final attempt = _startup;
    if (attempt != null && _isCurrent(attempt)) attempt.enteredShell = true;
    // نفرغ إعادة حساب الإعدادات قبل بناء الصدفة ومستمعيها المتفرعين.
    _config();
    setState(() {
      _state = _GateState.done;
      _bootPhase = BootPhase.ready;
    });
    // المرحلة هـ — إشعارات فتح التطبيق: بعد أول إطارٍ داخل الصدفة، ومرةً
    // واحدةً فقط في عمر البوابة (حارس `_notifShown`). أفضلُ جهدٍ بالكامل —
    // الوضع المحلي لا يفعل شيئاً، وفشلُ الشبكة لا يُعطّل فتح التطبيق.
    if (!_notifShown) {
      _notifShown = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) showPendingNotifications(context, ref);
      });
    }
    if (!_fileCodeSweepQueued && !ref.read(syncEngineProvider).ctx.sparseReplication) {
      _fileCodeSweepQueued = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _sweepFileCodes();
      });
    }
    // م96 — أُزيل اقتراحُ «رمز قفل التطبيق» عند أول دخول (قرار المالك):
    // لا نطلب من داخل Google شيئاً عند دخوله. لا قفلَ يشتعل بلا وسيلة فتح
    // (idle_lock/م96)، فلا فخّ ولا رسالة. ومن أراد قفلاً يعيّن الرمز متى
    // شاء من «إعدادات الحساب» (م93)، وتفعيلُ «القفل عند فتح التطبيق»
    // يقوده لتعيينه أولاً (settings/م96).
  }

  void _addClinic() {
    // المرحلة ب — حد العيادات: منع تجاوز max_clinics في الواجهة (والخادم
    // يفرضه أيضاً خلف مفتاحه). 0 = بلا حدّ.
    final max = _maxClinics;
    if (max > 0 && _clinicCtls.length >= max) {
      showAppToast(
        context,
        'خطتك تسمح بـ$max ${max == 1 ? 'عيادة واحدة' : 'عيادات'} فقط. '
        'للمزيد رقِّ خطتك من لوحة الاشتراك.',
      );
      return;
    }
    setState(() => _clinicCtls.add(TextEditingController()));
  }

  void _removeClinic(int i) {
    if (_clinicCtls.length == 1) return;
    setState(() => _clinicCtls.removeAt(i).dispose());
  }

  /// م143 — قائمة «غائبة أو فارغة»؟ حارسُ البذر الحتمي: لا تُبذَر
  /// الافتراضات إلا حين لا وجود لقيمةٍ سابقة (idempotent).
  static bool _listIsEmpty(Object? v) =>
      v is! List || v.where((e) => '$e'.trim().isNotEmpty).isEmpty;

  /// م88/ج — مخرجُ مَن دخل بالحساب الخطأ: شاشة الإعداد إجبارية بالتصميم،
  /// وبلا هذا الرابط تصير **فخاً** لمن سجّل بحساب Google غير المقصود — لا
  /// طريق له إلا إكمال إعدادٍ لحسابٍ لا يريده. الخروج يعيده لشاشة الدخول،
  /// وعودتُه بنفس الحساب تعيده إلى الإعداد الإجباري نفسه (لم يكتمل بعد).
  void _goBackSetup() {
    if (_saving || _step <= 0) return;
    setState(() {
      _step--;
      _formError = '';
    });
  }

  void _restoreSetupEditors(Map<String, Object?> config) {
    _centerCtl.text = '${config['centerName'] ?? ''}';
    _currencyCtl.text = '${config['currency'] ?? 'د.ل'}';
    _setupLogoDataUrl = '';
    _saveSetupLogo = false;
    for (final controller in _clinicCtls) {
      controller.dispose();
    }
    final clinics = [
      for (final clinic in config['clinics'] as List? ?? const []) '$clinic',
    ];
    _clinicCtls
      ..clear()
      ..addAll([
        for (final clinic in clinics) TextEditingController(text: clinic),
      ]);
    if (_clinicCtls.isEmpty) _clinicCtls.add(TextEditingController());

    final rawPrices = config['servicePrices'];
    final prices = rawPrices is Map
        ? Map<String, Object?>.from(rawPrices)
        : const <String, Object?>{};
    for (final (name, price) in _svcCtls) {
      name.dispose();
      price.dispose();
    }
    final services = [
      for (final raw in config['services'] as List? ?? const [])
        if ('$raw'.trim().isNotEmpty &&
            !kLockedServices.contains('$raw'.trim()))
          '$raw'.trim(),
    ];
    final serviceNames = services.isEmpty
        ? const ['حشو عصب أمامي', 'حشو عصب خلفي']
        : services;
    _svcCtls
      ..clear()
      ..addAll([
        for (final service in serviceNames)
          (
            TextEditingController(text: service),
            TextEditingController(text: _priceText(prices[service])),
          ),
      ]);

    for (final lab in _labCtls) {
      lab.name.dispose();
      for (final (name, price) in lab.types) {
        name.dispose();
        price.dispose();
      }
    }
    _labCtls.clear();
    final labNames = [
      for (final raw in config['labs'] as List? ?? const [])
        if ('$raw'.trim().isNotEmpty) '$raw'.trim(),
    ];
    final rawTypesByLab = config['labTypesByLab'];
    final typesByLab = rawTypesByLab is Map
        ? Map<String, Object?>.from(rawTypesByLab)
        : const <String, Object?>{};
    final names = labNames.isEmpty ? const [''] : labNames;
    for (final labName in names) {
      final rawTypes = typesByLab[labName];
      final types = <(TextEditingController, TextEditingController)>[];
      if (rawTypes is List) {
        for (final rawType in rawTypes) {
          if (rawType is! Map) continue;
          types.add((
            TextEditingController(text: '${rawType['name'] ?? ''}'),
            TextEditingController(text: _priceText(rawType['defaultPrice'])),
          ));
        }
      }
      if (types.isEmpty) {
        types.add((TextEditingController(), TextEditingController()));
      }
      _labCtls.add((name: TextEditingController(text: labName), types: types));
    }
    _setupLogoDataUrl = '';
    _step = 0;
  }

  Future<void> _logoutFromSetup() async {
    if (_saving) return;
    final auth = ref.read(authProvider);
    if (auth is! SignedIn) return;
    setState(() => _saving = true);
    final repos = ref.read(reposProvider);
    final current = Map<String, Object?>.from(_configFresh());

    // إن أكمل جهازٌ آخر الحساب أثناء فتح المعالج، لا نُرجِع إعداده الحقيقي.
    final setupIncomplete = !isSetupComplete(repos.db, auth.user.uid, current);
    if (setupIncomplete) {
      final next = Map<String, Object?>.from(current);
      restoreSetupRollback(next);
      try {
        repos.db.transaction(() {
          repos.settings.set('app.config', next, configBase: current);
          clearSetupComplete(repos.db, auth.user.uid);
        });
        ref.read(configRevProvider.notifier).state++;
      } catch (_) {
        if (mounted) {
          setState(() {
            _saving = false;
            _formError = 'تعذّر إلغاء الإعداد الجزئي — لم يتم تسجيل الخروج.';
          });
        }
        return;
      }

      // إذا كان الحساب سحابياً، لا نُخرج المستخدم قبل مزامنة إلغاء الإعداد؛
      // وإلا فقد يبقى الإعداد الجزئي على الخادم أو على جهازٍ آخر.
      if (ref.read(cloudConfigProvider) != null) {
        final result = await ref.read(syncEngineProvider).syncNow(force: true);
        if (!mounted) return;
        if (!result.ok) {
          _restoreSetupEditors(next);
          setState(() {
            _saving = false;
            _state = _GateState.setup;
            _formError =
                'أُعيد الإعداد محلياً لكن تعذرت مزامنته؛ اتصل بالإنترنت ثم أعد تسجيل الخروج.';
          });
          return;
        }
      }
    }
    await ref.read(authProvider.notifier).logout();
    // لا setState: تغيّر حالة المصادقة يعيد بناء الجذر إلى شاشة الدخول.
  }

  /// م180/ج — الخطوة ١: المركز والعيادات ⇒ **حفظ ومتابعة** (تُكتب في
  /// app.config فوراً، ولا يُختم علم الإكمال قبل الخطوة الأخيرة).
  Future<void> _submitSetup() async {
    final name = _centerCtl.text.trim();
    final clinics = [
      for (final c in _clinicCtls)
        if (c.text.trim().isNotEmpty) c.text.trim(),
    ];
    if (name.isEmpty) {
      setState(() => _formError = 'يرجى إدخال اسم المركز أو الطبيب');
      return;
    }
    if (clinics.isEmpty) {
      setState(() => _formError = 'أضف عيادة واحدة على الأقل');
      return;
    }
    // المرحلة ب — سقف العيادات: لا يُكمَل الإعداد بأكثر مما تسمح به الخطة.
    final max = _maxClinics;
    if (max > 0 && clinics.length > max) {
      setState(
        () => _formError =
            'خطتك تسمح بـ$max ${max == 1 ? 'عيادة واحدة' : 'عيادات'} فقط '
            '(أدخلت ${clinics.length}). احذف الزائدة أو رقِّ خطتك.',
      );
      return;
    }
    setState(() {
      _saving = true;
      _formError = '';
      _state = _GateState.preparing;
    });
    // م199 — حرسٌ أخير: وصلت الإعدادات أثناء فتح المعالج؟ لا نكتب فوقها.
    if (_abortIfConfigured()) return;
    // حفظ الإعداد في app.config (يُزامَن)، ثم ضبط علم الإكمال الدائم.
    final repos = ref.read(reposProvider);
    final cur = repos.settings.get('app.config');
    final cfg = cur is Map
        ? Map<String, Object?>.from(cur)
        : <String, Object?>{};
    if (cfg[kSetupRollbackKey] is! Map) {
      cfg[kSetupRollbackKey] = setupStepOf(cfg) <= 0
          ? captureSetupRollback(cfg)
          : {'present': <String>[], 'values': <String, Object?>{}};
    }
    cfg['centerName'] = name;
    cfg['clinics'] = clinics;
    // م143 — بذر افتراضيّ لطرق الدفع والمعالجات: يُكتب **فقط** حين تكون
    // القائمة غائبة/فارغة (لا يدهس بيانات مستخدمٍ قائمة ولا يصارع شواهد
    // القبور لكل صف). طرق الدفع كاش/تحويل مقفولتان لاحقاً في الإعدادات؛
    // «تركيبات» من المعالجات مقفولة الحذف — والبذر هنا يضمن وجودها لأول مرة.
    if (_listIsEmpty(cfg['payments'])) {
      cfg['payments'] = <String>['كاش', 'تحويل'];
    }
    // م191/ز — وسمُ «معالجٌ جارٍ» مع أول كتابة. من هنا فصاعداً لا يُعدّ
    // الحساب مكتملاً حتى تُختم الخطوة الأخيرة — فالاسمُ والعيادةُ وحدهما
    // كانا يكفيان [isAccountConfigured] فيُرحَّل الحسابُ الناقص ويدخل.
    cfg[kSetupStepKey] = 1;
    repos.settings.set('app.config', cfg);
    ref.read(configRevProvider.notifier).state++;
    // م180/ج — لا ختم هنا: ننتقل للخطوة ٢ (المعالجات وأسعارها).
    setState(() {
      _saving = false;
      _formError = '';
      _state = _GateState.setup;
      _step = 1;
    });
  }

  /// م180/ج — الخطوة ٢: المعالجات وأسعارها (واحدة على الأقل — إلزامية).
  /// تُكتب `services` و`servicePrices` معاً ثم ننتقل للمختبرات.
  /// م181 — «تركيبات» تُلحق دائماً في ذيل القائمة (مثبتة، بلا سعر)؛
  /// وكتابتها يدوياً كصفٍّ حر مرفوضة كي لا تتكرر أو تحمل سعراً.
  void _submitServices() {
    final names = <String>[];
    final prices = <String, Object?>{};
    for (final (n, p) in _svcCtls) {
      final nm = n.text.trim();
      if (nm.isEmpty) continue;
      if (kLockedServices.contains(nm)) {
        setState(() => _formError = '«$nm» مثبتة تلقائياً — لا حاجة لإدخالها');
        return;
      }
      if (names.contains(nm)) {
        setState(() => _formError = 'المعالجة «$nm» مكررة');
        return;
      }
      names.add(nm);
      final v = num.tryParse(p.text.trim()) ?? 0;
      if (v > 0) prices[nm] = v;
    }
    if (names.isEmpty) {
      setState(() => _formError = 'أضِف معالجة واحدة على الأقل');
      return;
    }
    names.addAll(kLockedServices);
    if (_abortIfConfigured()) return; // م199
    final repos = ref.read(reposProvider);
    final cur = repos.settings.get('app.config');
    final cfg = cur is Map
        ? Map<String, Object?>.from(cur)
        : <String, Object?>{};
    cfg['services'] = names;
    // القائمة والأسعار جزءٌ واحد من هذه الخطوة؛ استبدال الخريطة يمنع بقاء
    // سعرٍ يتيم لمعالجة غُيّر اسمها بعد الرجوع إلى هذه الشاشة.
    cfg['servicePrices'] = Map<String, Object?>.from(prices);
    cfg[kSetupStepKey] = 2; // م191/ز — المعالج ما زال جارياً.
    cfg[kSetupRateChoicePendingKey] = true;
    cfg[kSetupLabsPendingKey] = false;
    cfg[kSetupLogoPendingKey] = false;
    cfg[kSetupCurrencyPendingKey] = false;
    repos.settings.set('app.config', cfg);
    ref.read(configRevProvider.notifier).state++;
    setState(() {
      _formError = '';
      _step = 2;
    });
  }

  Future<_SetupRateWindow?> _chooseInitialRatesWindow() async {
    final today = DateTime.tryParse(getCurrentDate()) ?? DateTime.now();
    final startToday = DateTime(today.year, today.month, today.day);
    var mode = 'month';
    var customFrom = startToday;
    var customThrough = startToday;
    String ymd(DateTime value) => ratePeriodYmd(value);
    return showDialog<_SetupRateWindow>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) {
          Widget option(String value, String label) => RadioListTile<String>(
            key: Key('gate-rates-window-$value'),
            value: value,
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(label, style: const TextStyle(fontSize: 12.5)),
          );
          final invalid =
              mode == 'custom' && customThrough.isBefore(customFrom);
          return AlertDialog(
            title: const Text('متى تسري النسب؟'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  RadioGroup<String>(
                    groupValue: mode,
                    onChanged: (value) =>
                        setDialogState(() => mode = value ?? mode),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        option('month', 'من بداية هذا الشهر'),
                        option('today', 'من بداية هذا اليوم'),
                        option('next', 'من بداية الشهر القادم'),
                        option('custom', 'من تاريخ إلى تاريخ'),
                      ],
                    ),
                  ),
                  if (mode == 'custom')
                    Row(
                      children: [
                        Expanded(
                          child: TextButton(
                            key: const Key('gate-rates-window-from'),
                            onPressed: () async {
                              final picked = await showDatePicker(
                                context: dialogContext,
                                initialDate: customFrom,
                                firstDate: DateTime(2000),
                                lastDate: DateTime(2100),
                              );
                              if (picked != null) {
                                setDialogState(
                                  () => customFrom = DateTime(
                                    picked.year,
                                    picked.month,
                                    picked.day,
                                  ),
                                );
                              }
                            },
                            child: Text('من ${ymd(customFrom)}'),
                          ),
                        ),
                        Expanded(
                          child: TextButton(
                            key: const Key('gate-rates-window-to'),
                            onPressed: () async {
                              final picked = await showDatePicker(
                                context: dialogContext,
                                initialDate: customThrough,
                                firstDate: DateTime(2000),
                                lastDate: DateTime(2100),
                              );
                              if (picked != null) {
                                setDialogState(
                                  () => customThrough = DateTime(
                                    picked.year,
                                    picked.month,
                                    picked.day,
                                  ),
                                );
                              }
                            },
                            child: Text('إلى ${ymd(customThrough)}'),
                          ),
                        ),
                      ],
                    ),
                  if (invalid)
                    const Text(
                      'تاريخ النهاية يجب أن يساوي البداية أو يأتي بعدها.',
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('إلغاء'),
              ),
              FilledButton(
                key: const Key('gate-rates-window-confirm'),
                onPressed: invalid
                    ? null
                    : () {
                        late DateTime from;
                        var through = '';
                        switch (mode) {
                          case 'today':
                            from = startToday;
                            break;
                          case 'next':
                            from = DateTime(today.year, today.month + 1, 1);
                            break;
                          case 'custom':
                            from = customFrom;
                            through = ymd(customThrough);
                            break;
                          default:
                            from = DateTime(today.year, today.month, 1);
                        }
                        Navigator.pop(dialogContext, (
                          from: ymd(from),
                          through: through,
                        ));
                      },
                child: const Text('متابعة'),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<List<Map<String, Object?>>?> _chooseInitialRateRules(
    _SetupRateWindow window,
    Map<String, Object?> current,
  ) async {
    final clinics = [
      for (final raw in current['clinics'] as List? ?? const []) '$raw',
    ];
    final treatments = [
      for (final raw in current['services'] as List? ?? const [])
        if (!isProsthetic('$raw')) '$raw',
      '__prosthetics__',
    ];
    final active = {...current, 'ratesEnabled': true};
    String key(String clinic, String treatment) =>
        jsonEncode([clinic, treatment]);
    final selected = <String, bool>{};
    final values = <String, TextEditingController>{};
    for (final clinic in clinics) {
      for (final treatment in treatments) {
        final id = key(clinic, treatment);
        selected[id] = false;
        final isPros = treatment == '__prosthetics__';
        values[id] = TextEditingController(
          text: resolveDoctorPct(
            active,
            clinic: clinic,
            service: isPros ? null : treatment,
            isPros: isPros,
            effectiveDate: window.from,
          ).toString(),
        );
      }
    }
    var applyAll = false;
    var error = '';
    try {
      return await showDialog<List<Map<String, Object?>>>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (dialogContext, setDialogState) {
            final selectedCount = selected.values.where((v) => v).length;
            void selectClinic(String clinic, bool value) {
              for (final treatment in treatments) {
                selected[key(clinic, treatment)] = value;
              }
            }

            return AlertDialog(
              title: const Text('اختر العيادات والمعالجات ونسبة الطبيب'),
              content: SizedBox(
                width: double.maxFinite,
                height: MediaQuery.sizeOf(dialogContext).height * .58,
                child: Column(
                  children: [
                    CheckboxListTile(
                      key: const Key('gate-rates-apply-all'),
                      contentPadding: EdgeInsets.zero,
                      value: applyAll,
                      title: const Text(
                        'تطبيق الفترة والنسب المختارة على كل العيادات والمعالجات',
                        style: TextStyle(fontSize: 12.5),
                      ),
                      onChanged: (value) => setDialogState(() {
                        applyAll = value ?? false;
                        for (final clinic in clinics) {
                          selectClinic(clinic, applyAll);
                        }
                        error = '';
                      }),
                    ),
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: Text(
                        'السريان: ${window.from}${window.through.isEmpty ? ' فصاعداً' : ' إلى ${window.through}'}',
                        key: const Key('gate-rates-window-summary'),
                        style: TextStyle(
                          fontSize: 11,
                          color: GlassColors.of(context).mut,
                        ),
                      ),
                    ),
                    if (error.isNotEmpty)
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: Padding(
                          padding: const EdgeInsets.only(top: 5),
                          child: Text(
                            error,
                            key: const Key('gate-rates-selection-error'),
                            style: TextStyle(
                              color: GlassColors.of(context).red,
                              fontSize: 11,
                            ),
                          ),
                        ),
                      ),
                    const SizedBox(height: 5),
                    Expanded(
                      child: ListView(
                        children: [
                          for (final clinic in clinics)
                            Card(
                              margin: const EdgeInsets.symmetric(vertical: 3),
                              child: ExpansionTile(
                                key: Key('gate-rates-clinic-group-$clinic'),
                                initiallyExpanded: clinics.length == 1,
                                title: Text(
                                  clinic,
                                  style: const TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                                leading: Checkbox(
                                  key: Key('gate-rates-clinic-$clinic'),
                                  value: treatments.every(
                                    (t) => selected[key(clinic, t)] == true,
                                  ),
                                  onChanged: (value) => setDialogState(() {
                                    selectClinic(clinic, value ?? false);
                                    applyAll = clinics.every(
                                      (c) => treatments.every(
                                        (t) => selected[key(c, t)] == true,
                                      ),
                                    );
                                    error = '';
                                  }),
                                ),
                                children: [
                                  for (final treatment in treatments)
                                    Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                        12,
                                        0,
                                        12,
                                        6,
                                      ),
                                      child: Row(
                                        children: [
                                          Checkbox(
                                            key: Key(
                                              'gate-rates-item-${key(clinic, treatment)}',
                                            ),
                                            value:
                                                selected[key(
                                                  clinic,
                                                  treatment,
                                                )] ??
                                                false,
                                            onChanged: (value) =>
                                                setDialogState(() {
                                                  selected[key(
                                                        clinic,
                                                        treatment,
                                                      )] =
                                                      value ?? false;
                                                  applyAll = selected.values
                                                      .every((v) => v);
                                                  error = '';
                                                }),
                                          ),
                                          Expanded(
                                            child: Text(
                                              treatment == '__prosthetics__'
                                                  ? 'التركيبات'
                                                  : treatment,
                                              style: const TextStyle(
                                                fontSize: 11.5,
                                              ),
                                            ),
                                          ),
                                          SizedBox(
                                            width: 92,
                                            child: TextField(
                                              key: Key(
                                                'gate-rates-value-${key(clinic, treatment)}',
                                              ),
                                              controller:
                                                  values[key(
                                                    clinic,
                                                    treatment,
                                                  )],
                                              enabled:
                                                  selected[key(
                                                    clinic,
                                                    treatment,
                                                  )] ==
                                                  true,
                                              keyboardType:
                                                  const TextInputType.numberWithOptions(
                                                    decimal: true,
                                                  ),
                                              decoration: const InputDecoration(
                                                labelText: 'نسبة %',
                                                isDense: true,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ),
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: Text(
                        'المحدد: $selectedCount',
                        style: TextStyle(
                          fontSize: 10.5,
                          color: GlassColors.of(context).mut,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: const Text('إلغاء'),
                ),
                FilledButton(
                  key: const Key('gate-rates-selection-save'),
                  onPressed: selectedCount == 0
                      ? null
                      : () {
                          final rules = <Map<String, Object?>>[];
                          for (final clinic in clinics) {
                            for (final treatment in treatments) {
                              final id = key(clinic, treatment);
                              if (selected[id] != true) continue;
                              final pct = num.tryParse(values[id]!.text.trim());
                              if (pct == null || pct < 0 || pct > 100) {
                                setDialogState(
                                  () => error =
                                      'أدخل نسبة صحيحة بين 0 و100 لكل اختيار.',
                                );
                                return;
                              }
                              final isPros = treatment == '__prosthetics__';
                              rules.add({
                                'id': genId(),
                                'clinic': clinic,
                                'treatmentId': treatment,
                                'isPros': isPros,
                                'doctorPct': pct,
                                'from': window.from,
                                'through': window.through,
                              });
                            }
                          }
                          Navigator.pop(dialogContext, rules);
                        },
                  child: const Text('حفظ النسب ومتابعة'),
                ),
              ],
            );
          },
        ),
      );
    } finally {
      // TextField يبقى مربوطاً بمتحكمه حتى تنتهي حركة إغلاق AlertDialog.
      await Future<void>.delayed(const Duration(milliseconds: 220));
      for (final controller in values.values) {
        controller.dispose();
      }
    }
  }

  Future<void> _enableInitialRates() async {
    if (_abortIfConfigured()) return;
    final window = await _chooseInitialRatesWindow();
    if (window == null || !mounted) return;
    final current = Map<String, Object?>.from(_configFresh());
    final rules = await _chooseInitialRateRules(window, current);
    if (rules == null || rules.isEmpty || !mounted) return;
    var periods = [
      for (final raw in current[clinicRatePeriodsKey] as List? ?? const [])
        if (raw is Map) Map<String, Object?>.from(raw),
    ];
    for (final rule in rules) {
      periods = replaceRatePeriodRule(periods, rule);
    }
    final next = <String, Object?>{
      ...current,
      'ratesEnabled': true,
      clinicRatePeriodsKey: periods,
      kSetupStepKey: 2,
      kSetupRateChoicePendingKey: false,
      kSetupLabsPendingKey: true,
      kSetupLogoPendingKey: false,
      kSetupCurrencyPendingKey: false,
    };
    final repos = ref.read(reposProvider);
    repos.db.transaction(() {
      applyRateRulesToSavedRows(repos, rules);
      repos.settings.set('app.config', next, configBase: current);
    });
    ref.read(configRevProvider.notifier).state++;
    ref.read(financeRevProvider.notifier).state++;
    setState(() {
      _formError = '';
      _saving = false;
      _step = 3;
    });
  }

  /// الاختيارُ الاختياري بعد المعالجات: تفعيل النسب أو تخطيها.
  void _submitRatesChoice(bool enabled) {
    if (_abortIfConfigured()) return;
    final repos = ref.read(reposProvider);
    final current = _config();
    final cfg = Map<String, Object?>.from(current);
    cfg['ratesEnabled'] = enabled;
    cfg[kSetupStepKey] = 2;
    cfg[kSetupRateChoicePendingKey] = false;
    cfg[kSetupLabsPendingKey] = true;
    cfg[kSetupLogoPendingKey] = false;
    cfg[kSetupCurrencyPendingKey] = false;
    repos.settings.set('app.config', cfg);
    ref.read(configRevProvider.notifier).state++;
    setState(() {
      _formError = '';
      _step = 3;
    });
  }

  /// م180/ج — المختبرات إلزامية؛ حفظها ينقل إلى خطوة الشعار الاختيارية.
  ///
  /// م191/ز — الخطوة صارت **إلزامية** (قرار المالك): مختبرٌ واحد على
  /// الأقل، ولكلِّ مختبرٍ **تركيبةٌ واحدة على الأقل خاصةٌ به**. وكان
  /// الاسمُ الفارغ يُتخطّى صامتاً والمختبرُ بلا تركيبةٍ يُقبل — فالآن
  /// كلاهما رسالةُ خطأٍ تسمّي المختبر بعينه لا رفضاً مبهماً.
  void _submitLabs() {
    final labs = <String>[];
    final byLab = <String, Object?>{};
    for (var i = 0; i < _labCtls.length; i++) {
      final l = _labCtls[i];
      final nm = l.name.text.trim();
      if (nm.isEmpty) {
        setState(
          () => _formError = 'اكتب اسم المختبر رقم ${i + 1} أو احذف بطاقته',
        );
        return;
      }
      if (labs.contains(nm)) {
        setState(() => _formError = 'المختبر «$nm» مكرر');
        return;
      }
      final types = <Map<String, Object?>>[];
      final seen = <String>{};
      for (final (tn, tp) in l.types) {
        final t = tn.text.trim();
        if (t.isEmpty) continue;
        if (!seen.add(t)) {
          setState(() => _formError = 'التركيبة «$t» مكررة في المختبر «$nm»');
          return;
        }
        types.add({
          'name': t,
          'defaultPrice': num.tryParse(tp.text.trim()) ?? 0,
        });
      }
      if (types.isEmpty) {
        setState(
          () => _formError = 'أضِف تركيبةً واحدة على الأقل للمختبر «$nm»',
        );
        return;
      }
      labs.add(nm);
      byLab[nm] = types;
    }
    if (labs.isEmpty) {
      setState(() => _formError = 'أضِف مختبراً واحداً على الأقل');
      return;
    }
    if (_abortIfConfigured()) return; // م199
    final repos = ref.read(reposProvider);
    final cur = repos.settings.get('app.config');
    final cfg = cur is Map
        ? Map<String, Object?>.from(cur)
        : <String, Object?>{};
    cfg['labs'] = labs;
    cfg['labTypesByLab'] = byLab;
    // المختبرات حُفظت؛ تبقى خطوة الشعار الاختيارية قبل الختم النهائي.
    cfg[kSetupStepKey] = 3;
    cfg[kSetupLabsPendingKey] = false;
    cfg[kSetupLogoPendingKey] = true;
    cfg[kSetupCurrencyPendingKey] = false;
    repos.settings.set('app.config', cfg);
    ref.read(configRevProvider.notifier).state++;
    setState(() {
      _saving = false;
      _state = _GateState.setup;
      _step = 4;
    });
  }

  // ── م180/ج — مقابض صفوف الخطوتين ──
  Future<void> _pickLogoForSetup() async {
    final picked = await chooseLogoImage(context, ref);
    if (picked == null || !mounted) return;
    final dataUrl = logoDataUrlFromPick(picked);
    if (dataUrl == null) {
      setState(() => _formError = 'اختر صورة PNG أو JPG صالحة');
      return;
    }
    setState(() {
      _setupLogoDataUrl = dataUrl;
      _formError = '';
    });
  }

  void _submitLogoStep({required bool saveLogo}) {
    if (_saving || _abortIfConfigured()) return;
    final repos = ref.read(reposProvider);
    final current = _config();
    final cfg = Map<String, Object?>.from(current)
      ..[kSetupStepKey] = 3
      ..[kSetupLogoPendingKey] = false
      ..[kSetupCurrencyPendingKey] = true;
    repos.settings.set('app.config', cfg, configBase: current);
    ref.read(configRevProvider.notifier).state++;
    setState(() {
      _saveSetupLogo = saveLogo;
      _formError = '';
      _step = 5;
    });
  }

  void _chooseCurrency({required bool keepDefault}) {
    final value = keepDefault
        ? ref.read(currencyProvider).trim()
        : _currencyCtl.text.trim();
    if (value.isEmpty) {
      setState(() => _formError = 'اكتب العملة أو اختر إبقاء الافتراضية');
      return;
    }
    _finishSetup(currency: value);
  }

  Future<void> _finishSetup({required String currency}) async {
    if (_saving || _abortIfConfigured()) return;
    setState(() {
      _saving = true;
      _state = _GateState.preparing;
      _formError = '';
    });
    final repos = ref.read(reposProvider);
    final current = _config();
    final cfg = Map<String, Object?>.from(current)
      ..[kSetupStepKey] = 3
      ..[kSetupRollbackKey] = false
      ..[kSetupRateChoicePendingKey] = false
      ..[kSetupLabsPendingKey] = false
      ..[kSetupLogoPendingKey] = false
      ..[kSetupCurrencyPendingKey] = false
      ..['currency'] = currency.trim().isEmpty ? 'د.ل' : currency.trim();
    if (_saveSetupLogo && _setupLogoDataUrl.isNotEmpty) {
      cfg['logo'] = _setupLogoDataUrl;
    }
    repos.settings.set('app.config', cfg, configBase: current);
    ref.read(configRevProvider.notifier).state++;
    final r = _r;
    markSetupComplete(r.db, r.uid);
    await Future<void>.delayed(const Duration(milliseconds: 400));
    if (mounted) _goHome();
  }

  void _addService() => setState(
    () => _svcCtls.add((TextEditingController(), TextEditingController())),
  );

  void _removeService(int i) {
    if (_svcCtls.length == 1) return;
    setState(() {
      final (a, b) = _svcCtls.removeAt(i);
      a.dispose();
      b.dispose();
    });
  }

  void _addLab() => setState(
    () => _labCtls.add((
      name: TextEditingController(),
      types: <(TextEditingController, TextEditingController)>[
        (TextEditingController(), TextEditingController()),
      ],
    )),
  );

  void _removeLab(int i) {
    // م191/ز — أرضيةُ صفٍّ واحد كالعيادات والمعالجات: الخطوة إلزامية
    // فلا يجوز أن تفرغ القائمة من تحت المستخدم.
    if (_labCtls.length == 1) return;
    setState(() {
      final l = _labCtls.removeAt(i);
      l.name.dispose();
      for (final (a, b) in l.types) {
        a.dispose();
        b.dispose();
      }
    });
  }

  void _addLabType(int li) => setState(
    () => _labCtls[li].types.add((
      TextEditingController(),
      TextEditingController(),
    )),
  );

  void _removeLabType(int li, int ti) {
    if (_labCtls[li].types.length == 1) return;
    setState(() {
      final (a, b) = _labCtls[li].types.removeAt(ti);
      a.dispose();
      b.dispose();
    });
  }

  @override
  Widget build(BuildContext context) {
    // م79 — قفل الخمول يلفّ الصدفة: الشجرة تحت الغطاء تبقى حيّة
    // فلا يُفقد عمل غير محفوظ عند القفل.
    final diagnostic=ref.watch(multiClinicStartupDiagnosticProvider);
    if (_state == _GateState.done && !diagnostic) {
      // م-عزل — قفلُ حساب العيادة (انتهاء العقد/الإيقاف) داخل قفل الخمول:
      // يحجب الصدفة ويُبقي حالتها حيّة، هاتفاً وسطح مكتب.
      return const IdleLockScope(
        child: MembershipLockGate(child: AppShellScreen()),
      );
    }
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        body: Stack(
          children: [
            // ── login-bg: التدرج 160° بثلاث محطات — حرفياً ──
            Positioned.fill(
              child: GlassBackdrop(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: GlassColors.active(context)
                        ? null
                        : const LinearGradient(
                            begin: Alignment(-0.34, -0.94),
                            end: Alignment(0.34, 0.94),
                            stops: [0.0, 0.6, 1.0],
                            colors: [
                              Color(0xFF15604A),
                              Color(0xFF0A3024),
                              Color(0xFF071E16),
                            ],
                          ),
                  ),
                ),
              ),
            ),
            // ── login-header-pattern: النقش الهندسي الذهبي (شفافية 7%) ──
            Positioned.fill(
              child: IgnorePointer(
                // م472-إقلاع — 🔴 في `RepaintBoundary` خاصٍّ به: نقشُ الذهب
                // ملءَ الشاشة (حلقتان متداخلتان لكل مربّع 60px) كان يُعاد رسمُه
                // مع **كلِّ إطار** من دوران الحلقة ⇒ لاغٌ مرئيّ. صار طبقةً
                // مستقلّةً تُرسم مرّةً واحدةً ولا تُمسّ أثناء الدوران.
                child: RepaintBoundary(
                  child: CustomPaint(
                    painter: GlassColors.active(context)
                        ? null
                        : _GoldPatternPainter(),
                  ),
                ),
              ),
            ),
            // المحتوى — بطاقة متوسطة (padding: 24px 16px كالأصل).
            Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(
                  vertical: 24,
                  horizontal: 16,
                ),
                child: diagnostic ? _multiClinicDiagnosticCard() : switch (_state) {
                  _GateState.mustUpdate => _mustUpdateCard(),
                  _GateState.activation => _activationCard(),
                  _GateState.clinicsPick => _clinicsPickCard(),
                  _GateState.setup => switch (_step) {
                    1 => _servicesCard(),
                    2 => _ratesChoiceCard(),
                    3 => _labsCard(),
                    4 => _logoCard(),
                    5 => _currencyCard(),
                    _ => _setupCard(),
                  },
                  _GateState.verifying => _verifyCard(),
                  _GateState.selectiveDiagnostic => _spinnerCard('يرجى الانتظار قليلاً...'),
                  _GateState.welcome => _welcomeCard(),
                  _GateState.preparing => _spinnerCard(
                    'يرجى الانتظار قليلاً...',
                    sub: 'يتم تجهيز حسابك لأول مرة.',
                  ),
                  _ => _spinnerCard('يرجى الانتظار قليلاً...'),
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ── .glass: أبيض، زوايا 22، حد rgba(20,80,59,.12)، ظل sh-1 ────────────────
  Widget _glass({
    required Widget child,
    double maxWidth = 360,
    EdgeInsets padding = const EdgeInsets.fromLTRB(28, 40, 28, 40),
  }) => ConstrainedBox(
    constraints: BoxConstraints(maxWidth: maxWidth),
    child: GlassPanel(
      borderRadius: BorderRadius.circular(22),
      child: Container(
        width: double.infinity,
        padding: padding,
        decoration: GlassColors.active(context)
            ? null
            : BoxDecoration(
                // م476 — البطاقة تتبع الثيم (بيضاء فاتحاً، داكنة في الداكن).
                color: BrandColors.darkMode
                    ? BrandColors.surfaceDark
                    : Colors.white,
                borderRadius: BorderRadius.circular(22),
                border: Border.all(
                  color: BrandColors.darkMode
                      ? const Color.fromRGBO(255, 255, 255, .08)
                      : const Color.fromRGBO(20, 80, 59, .12),
                ),
                boxShadow: const [
                  BoxShadow(
                    color: Color.fromRGBO(10, 48, 36, .06),
                    blurRadius: 8,
                    offset: Offset(0, 2),
                  ),
                ],
              ),
        child: child,
      ),
    ),
  );

  // ── .pg-spinner: حلقة 44px بسماكة 3 — مسار ذهبي 22% ورأس ذهبي ─────────────
  // م472-إقلاع — صارت **محدَّدةً بمرحلة الإقلاع الحقيقية** (ونسبةً في وسطها)،
  // وفي `RepaintBoundary` فلا يُعاد رسمُ نقش الذهب مع كلّ إطارٍ من دورانها.
  Widget _pgSpinner() {
    final gold = GlassColors.active(context)
        ? GlassColors.of(context).gold
        : _gold;
    return BootSpinner(
      value: bootPhaseFraction(_bootPhase),
      color: gold,
      backgroundColor: gold.withValues(alpha: .22),
    );
  }

  // ── م135 — شاشة تفعيل الاشتراك ──────────────────────────────────────────
  //  رسالةٌ حسب سبب الحجب + حقل كود + زر تفعيل + رابط خروج صغير (كالإعداد).
  //  بهوية البوابة نفسها (زجاجٌ فوق تدرّج العلامة).
  ({String title, String body, IconData icon, Color tint}) _activationCopy() {
    switch (_license?.result) {
      case LicenseGateResult.banned:
        return (
          title: 'الحساب محظور',
          body:
              'أُوقف هذا الحساب من الإدارة. للتواصل أو رفع الحظر راجع مزوّد '
              'الخدمة — لا يمكن استخدام التطبيق حتى فكّ الحظر.',
          icon: Icons.block_rounded,
          tint: (GlassColors.active(context)
              ? GlassColors.of(context).red
              : _softRed),
        );
      case LicenseGateResult.frozen:
        return (
          title: 'الاشتراك مجمَّد',
          body:
              'جُمّد اشتراكك مؤقتاً من الإدارة. إلغاء التجميد يعيد الوصول '
              'فوراً — أو فعّل بكودٍ جديد.',
          icon: Icons.ac_unit_rounded,
          tint: (GlassColors.active(context)
              ? GlassColors.of(context).gold
              : _gold),
        );
      case LicenseGateResult.offlineExpired:
        return (
          title: 'يلزم التحقق من الاشتراك',
          body:
              'مضت فترة السماح دون اتصال بالخادم. اتصل بالإنترنت مرةً '
              'ليتحقق التطبيق من اشتراكك، أو أدخل كود تفعيل.',
          icon: Icons.wifi_off_rounded,
          tint: (GlassColors.active(context)
              ? GlassColors.of(context).gold
              : _gold),
        );
      case LicenseGateResult.clockTampered:
        return (
          title: 'تعذّر التحقق من التاريخ',
          body:
              'ساعة الجهاز أقدم مما ينبغي. اضبط تاريخ الجهاز ووقته على '
              'الصحيح ثم أعد المحاولة، أو اتصل بالإنترنت للتحقق.',
          icon: Icons.schedule_rounded,
          tint: (GlassColors.active(context)
              ? GlassColors.of(context).red
              : _softRed),
        );
      case LicenseGateResult.sessionRevoked:
        return (
          title: 'انتهت الجلسة',
          body:
              'أنهت الإدارة جلسات هذا الحساب على كل الأجهزة. بياناتك محفوظة '
              'كما هي — سجّل الدخول من جديد للمتابعة.',
          icon: Icons.logout_rounded,
          tint: (GlassColors.active(context)
              ? GlassColors.of(context).red
              : _softRed),
        );
      case LicenseGateResult.deviceLimit:
        return (
          title: 'تجاوزت حدّ الأجهزة',
          // م346 — لا «إزالةَ جهازٍ» من داخل التطبيق: المقاعدُ تُحرَّر من
          // الإدارة وحدها (قرارُ المالك)، فالنصُّ يقول ما يستطيعه المستخدم فعلاً.
          body:
              'خطتك تسمح بعددٍ محدود من الأجهزة، وهذا جهازٌ إضافي. اطلب من '
              'الإدارة إعادة تعيين أجهزتك أو رفع الحد، ثم أعد المحاولة. '
              'أجهزتك المسجَّلة تبقى كما هي مهما أعدتَ التثبيت أو الدخول.',
          icon: Icons.devices_other_rounded,
          tint: (GlassColors.active(context)
              ? GlassColors.of(context).red
              : _softRed),
        );
      default: // needsActivation / none / expired
        return (
          title: 'تفعيل الاشتراك',
          body:
              'أدخل كود التفعيل لبدء استخدام التطبيق. إن انتهى اشتراكك '
              'فأدخل كوداً جديداً لتجديده.',
          icon: Icons.vpn_key_rounded,
          tint: (GlassColors.active(context)
              ? GlassColors.of(context).gold
              : _gold),
        );
    }
  }

  /// م273/و-3 — جدارُ التحديث: لا زرَّ إغلاقٍ ولا تجاوز. الطريقُ الوحيد
  /// تحديثُ التطبيق ثم إعادةُ المحاولة.
  Widget _mustUpdateCard() {
    return _glass(
      child: Column(
        key: const Key('must-update-card'),
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Icon(
            Icons.system_update_rounded,
            size: 42,
            color: (GlassColors.active(context)
                ? GlassColors.of(context).brandIcon
                : GlassColors.of(context).brand700),
          ),
          const SizedBox(height: 12),
          const Text(
            'تحديثٌ مطلوب للمتابعة',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 8),
          Text(
            'هذه النسخة لم تعد مدعومة. حدِّث التطبيق للاستمرار — '
            'بياناتُك كلُّها محفوظةٌ على جهازك ولن يضيع منها شيء.',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12.5,
              color: GlassColors.of(context).mut,
            ),
          ),
          if (_minVersion.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              'أدنى نسخة مدعومة: $_minVersion · نسختك: $appVersion',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 11.5,
                color: GlassColors.of(context).mut2,
              ),
            ),
          ],
          const SizedBox(height: 14),
          if (_updateUrl.isNotEmpty)
            FilledButton.icon(
              key: const Key('must-update-download'),
              onPressed: () => unawaited(
                launchUrl(
                  Uri.parse(_updateUrl),
                  mode: LaunchMode.externalApplication,
                ),
              ),
              icon: const Icon(Icons.download_rounded, size: 18),
              label: const Text('تحميل التحديث'),
            ),
          const SizedBox(height: 8),
          OutlinedButton(
            key: const Key('must-update-retry'),
            onPressed: () => unawaited(_decide()),
            child: const Text('حدّثتُ التطبيق — أعد المحاولة'),
          ),
        ],
      ),
    );
  }

  Widget _activationCard() {
    final c = _activationCopy();
    return _glass(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 56,
            height: 56,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: c.tint.withValues(alpha: .14),
            ),
            child: Icon(c.icon, size: 28, color: c.tint),
          ),
          const SizedBox(height: 14),
          Text(
            c.title,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w800,
              color: (GlassColors.active(context)
                  ? GlassColors.of(context).brandText
                  : _brand700),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            c.body,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12.5,
              height: 1.6,
              color:
                  (GlassColors.active(context)
                          ? GlassColors.of(context).ink
                          : _ink)
                      .withValues(alpha: .8),
            ),
          ),
          const SizedBox(height: 18),
          TextField(
            key: const Key('activation-code'),
            controller: _codeCtl,
            textAlign: TextAlign.center,
            textDirection: TextDirection.ltr,
            textCapitalization: TextCapitalization.characters,
            enabled: !_activating,
            decoration: InputDecoration(
              hintText: 'DENT-XXXX-XXXX-XXXX',
              hintStyle: TextStyle(
                color:
                    (GlassColors.active(context)
                            ? GlassColors.of(context).ink
                            : _ink)
                        .withValues(alpha: .35),
                letterSpacing: 1.5,
                fontFamily: 'monospace',
              ),
              filled: true,
              fillColor: (GlassColors.active(context)
                  ? GlassColors.of(context).surface
                  : Colors.white),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 14,
                vertical: 14,
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: GlassColors.of(context).line),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: GlassColors.of(context).line),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(
                  color: (GlassColors.active(context)
                      ? GlassColors.of(context).brand600
                      : _brand),
                  width: 1.6,
                ),
              ),
            ),
            style: const TextStyle(
              fontFamily: 'monospace',
              fontSize: 15,
              fontWeight: FontWeight.w700,
              letterSpacing: 1.2,
            ),
            onSubmitted: (_) => _activating ? null : _activate(),
          ),
          if (_activationError.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(
              _activationError,
              key: const Key('activation-error'),
              textAlign: TextAlign.center,
              style: TextStyle(
                color: (GlassColors.active(context)
                    ? GlassColors.of(context).red
                    : _softRed),
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
          const SizedBox(height: 16),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              key: const Key('activation-submit'),
              style: FilledButton.styleFrom(
                backgroundColor: (GlassColors.active(context)
                    ? GlassColors.of(context).brand600
                    : _brand),
                foregroundColor: Colors.white,
                minimumSize: const Size.fromHeight(48),
              ),
              onPressed: _activating ? null : _activate,
              child: _activating
                  ? const SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.4,
                        color: Colors.white,
                      ),
                    )
                  : const Text(
                      'تفعيل',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
            ),
          ),
          const SizedBox(height: 12),
          TextButton(
            key: const Key('activation-logout'),
            onPressed: _activating ? null : _logoutFromActivation,
            child: Text(
              'تسجيل الخروج',
              style: TextStyle(
                color:
                    (GlassColors.active(context)
                            ? GlassColors.of(context).ink
                            : _ink)
                        .withValues(alpha: .6),
                fontSize: 12.5,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ── حالة التحميل/التجهيز: سبنر + نص ذهبي فاتح عريض (كالأصل) ───────────────
  /// م192/ب — بطاقة اختيار العيادات النشطة الإلزامية (لا مخرج منها إلا
  /// الاختيار أو تسجيل الخروج): تخفيضُ الخطة جعل عدد العيادات فوق الحد.
  /// غير المختار يتحول قراءةً فقط — بياناته محفوظة للعرض والبحث، بلا حذف.
  Widget _clinicsPickCard() {
    final access = clinicAccessOf(ref.read(localDbProvider));
    final all = access.allClinics;
    final max = access.maxClinics;
    final remaining = max - _pickedClinics.length;
    final canSave =
        _pickedClinics.isNotEmpty && remaining >= 0 && !_savingClinicsPick;
    return _glass(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color:
                    (GlassColors.active(context)
                            ? GlassColors.of(context).gold
                            : _gold)
                        .withValues(alpha: .16),
              ),
              child: Icon(
                Icons.storefront_rounded,
                size: 28,
                color: (GlassColors.active(context)
                    ? GlassColors.of(context).gold
                    : _gold),
              ),
            ),
          ),
          const SizedBox(height: 14),
          Text(
            'اختر عياداتك النشطة',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w800,
              color: (GlassColors.active(context)
                  ? GlassColors.of(context).brandText
                  : _brand700),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            all.length > max
                ? 'خطتك الحالية تسمح بـ$max '
                      '${max == 1 ? 'عيادة نشطة' : 'عيادات نشطة'} '
                      'ولديك ${all.length}. اختر ما يبقى نشطاً للكتابة؛ '
                      'العيادات الأخرى تتحول للقراءة فقط: بياناتها القديمة '
                      'محفوظة ومتاحة للعرض والبحث، ولا يمكن إضافة بيانات '
                      'جديدة فيها. لا يُحذف أي شيء.'
                // م194 — الحدّ اتّسع (ترقية): لا زائد هنا، بل خاناتٌ حرّة.
                : 'خطتك الحالية تسمح بـ$max '
                      '${max == 1 ? 'عيادة نشطة' : 'عيادات نشطة'} '
                      'ولديك ${all.length}. فعّل ما تشاء منها ضمن الحدّ — '
                      'ويمكنك إضافة عياداتٍ جديدة ما دامت هناك خانةٌ حرّة.',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12.5,
              height: 1.7,
              color:
                  (GlassColors.active(context)
                          ? GlassColors.of(context).ink
                          : _ink)
                      .withValues(alpha: .8),
            ),
          ),
          const SizedBox(height: 14),
          for (final c in all)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              // م347 — Material شفّافٌ حول البند: بطاقةُ الزجاج فوقه ملوّنةٌ
              // (DecoratedBox) فيُطلق Flutter تحذيرَ «حبرُ ListTile قد لا
              // يُرى» — كان صامتاً في الإصدار وظهر أوّلَ ما رُسمت النافذةُ
              // في اختبارٍ. لا تغييرَ بصرياً.
              child: Material(
                type: MaterialType.transparency,
                child: CheckboxListTile(
                  key: Key('clinics-pick-$c'),
                  dense: true,
                  controlAffinity: ListTileControlAffinity.leading,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                    side: BorderSide(
                      color: _pickedClinics.contains(c)
                          ? (GlassColors.active(context)
                                ? GlassColors.of(context).gold
                                : _gold)
                          : (GlassColors.active(context)
                                    ? GlassColors.of(context).ink
                                    : _ink)
                                .withValues(alpha: .15),
                    ),
                  ),
                  title: Text(
                    c,
                    style: const TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  value: _pickedClinics.contains(c),
                  onChanged: _savingClinicsPick
                      ? null
                      : (v) => setState(() {
                          if (v == true) {
                            if (max > 0 && _pickedClinics.length >= max) {
                              _clinicsPickError =
                                  'خطتك تسمح باختيار $max فقط — أزل اختياراً '
                                  'أولاً.';
                              return;
                            }
                            _pickedClinics.add(c);
                          } else {
                            _pickedClinics.remove(c);
                          }
                          _clinicsPickError = '';
                        }),
                ),
              ),
            ),
          // م194 — سطر الخانات: «متبقٍ س من ص» صريحٌ دائماً (طلب المالك).
          const SizedBox(height: 4),
          Text(
            'متبقٍ ${remaining < 0 ? 0 : remaining} من $max',
            key: const Key('clinics-pick-remaining'),
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w800,
              color: remaining > 0
                  ? (GlassColors.active(context)
                        ? GlassColors.of(context).brandText
                        : _brand700)
                  : (GlassColors.active(context)
                            ? GlassColors.of(context).ink
                            : _ink)
                        .withValues(alpha: .65),
            ),
          ),
          // م194 — إضافة عيادةٍ جديدة ما دامت هناك خانةٌ حرّة: يغطي
          // «عيادتان وخطة 3» و«صفر عيادات وخطة 5». تُنشأ وتُفعَّل معاً.
          if (remaining > 0) ...[
            const SizedBox(height: 8),
            OutlinedButton.icon(
              key: const Key('clinics-pick-add'),
              onPressed: _savingClinicsPick ? null : _addClinicFromPick,
              icon: const Icon(Icons.add_rounded, size: 18),
              label: const Text('إضافة عيادة جديدة'),
              style: OutlinedButton.styleFrom(
                foregroundColor: (GlassColors.active(context)
                    ? GlassColors.of(context).brandText
                    : _brand700),
                side: BorderSide(
                  color:
                      (GlassColors.active(context)
                              ? GlassColors.of(context).gold
                              : _gold)
                          .withValues(alpha: .6),
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
            ),
          ],
          const SizedBox(height: 6),
          Text(
            'لو أردت تغيير العيادة النشطة لاحقاً راجع مزوّد الخدمة لديك.',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 11.5,
              height: 1.6,
              color:
                  (GlassColors.active(context)
                          ? GlassColors.of(context).ink
                          : _ink)
                      .withValues(alpha: .6),
            ),
          ),
          if (_clinicsPickError.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              _clinicsPickError,
              key: const Key('clinics-pick-error'),
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12,
                color: (GlassColors.active(context)
                    ? GlassColors.of(context).red
                    : _softRed),
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
          const SizedBox(height: 14),
          SizedBox(
            height: 46,
            child: FilledButton(
              key: const Key('clinics-pick-save'),
              style: FilledButton.styleFrom(
                backgroundColor: (GlassColors.active(context)
                    ? GlassColors.of(context).brand600
                    : _brand700),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              onPressed: canSave ? _saveClinicsPick : null,
              child: _savingClinicsPick
                  ? const SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.4,
                        color: Colors.white,
                      ),
                    )
                  : Text(
                      'تفعيل ${_pickedClinics.length} من $max',
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
            ),
          ),
          const SizedBox(height: 10),
          Center(
            child: TextButton(
              key: const Key('clinics-pick-logout'),
              onPressed: _savingClinicsPick ? null : _logoutFromActivation,
              child: Text(
                'تسجيل الخروج',
                style: TextStyle(
                  color:
                      (GlassColors.active(context)
                              ? GlassColors.of(context).ink
                              : _ink)
                          .withValues(alpha: .6),
                  fontSize: 12.5,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// م199 — بطاقةُ التحقق/الاستعادة: تُعرض حين يقول الخادم إن الحساب
  /// **مهيَّأ** ولم تصل إعداداته بعد، أو حين يتعذّر السؤال أصلاً.
  ///
  ///  هذه البطاقة هي الفرق كلُّه: قبلها كان الطريقُ الوحيد في هذه الحالة
  ///  معالجَ الإعداد — فيُطلب من صاحب حسابٍ فيه خمسُ عيادات أن يكتبها من
  ///  جديد، وما يكتبه يستبدل الحقيقة ويُدفع للخادم فتُمحى من هاتفه أيضاً.
  ///  الصوابُ أن نصارحه: حسابُك موجود، وهذا اسمُه وعددُ عياداته، وننتظر.

  /// ══ م318/ب — 🔴 مخرجٌ من «إعداداتك لم تُكتمل تحميلاً» ══
  ///
  /// **بلاغُ المالك**: بعد الخروج والدخول تظهر هذه الشاشةُ أحياناً،
  /// و«إعادة المحاولة» لا تُخرج منها — **ولم يَحُلَّها إلا مسحُ بيانات
  /// التطبيق**.
  ///
  /// كان الحذف يطال metadata بينما المواضع الفعلية في sync_meta.
  /// نتقاعد بالسياق أولاً، ثم نصفر المواضع ذرّياً ونطلب إعادة السحب الساخن.
  /// لا نحذف تعديلاً محلياً ولا أدلة نقص التغطية؛ الأرشيف البارد مستقل.
  Future<void> _repairAndRefetch() async {
    if (_repairing) return;
    _cancelStartup();
    final r = _r;
    final epoch = currentAccountEpoch;
    // الإصلاح يحتفظ بالإعدادات، لكنه يسقط الثقة حتى شاهد استعادة جديد.
    _localSetupEvidence = (uid: r.uid, db: r.db, epoch: epoch, complete: false);
    final oldContext = ref.read(syncContextProvider);
    final oldEngine = ref.read(syncEngineProvider);
    bool unchangedAccount() => mounted &&
        r.uid.isNotEmpty &&
        _r.uid == r.uid &&
        identical(_r.db, r.db) &&
        currentAccountEpoch == epoch;
    setState(() {
      _verifyError = '';
      _verifyAttempt = 0;
      _repairing = true;
      _bootPhase = BootPhase.start;
      _bootRows = 0;
    });
    try {
      // المهلة لا تلغي الطلب الأصلي؛ التقاعد يسبق انتظار إيقاف المحرك.
      oldContext.invalidate();
      await oldEngine.stopEngine();
      if (!unchangedAccount()) return;
      try {
        if (oldContext.sparseReplication ||
            hasPriorSelectiveAdmission(r.db, r.uid)) {
          resetSparseReadPositions(r.db);
        } else if (oldContext.replicationAdmitted) {
          resetSyncReadPositions(r.db);
        }
        // No read position exists for an unresolved admission. Retry the
        // capability rather than creating global hot-replay intent.
      } finally {
        // حتى عند فشل المعاملة لا نعيد استعمال السياق المتقاعد أو جاهزيته.
        if (unchangedAccount()) {
          ref.invalidate(syncContextProvider);
          ref.read(syncContextProvider);
        }
      }
      if (!unchangedAccount()) return;
      await _decide();
    } catch (error, stack) {
      recordError(error, stack, context: 'sync:recovery-reset');
      if (unchangedAccount()) {
        setState(() {
          _state = _GateState.verifying;
          _verifyError = 'تعذّر إصلاح موضع القراءة. لم تُحذف بياناتك؛ أعد المحاولة.';
        });
      }
    } finally {
      if (mounted) setState(() => _repairing = false);
    }
  }

  /// سطرُ التشخيص — حقائقُ لا تخميناتٌ، ولا اسمَ مريضٍ فيه ولا سرّ.
  String _verifyDiagnostics() {
    final r = _r;
    final cfg = _configFresh();
    final clinics = (cfg['clinics'] as List? ?? const []).length;
    final center = '${cfg['centerName'] ?? ''}'.trim();
    final step = setupStepOf(cfg);
    return 'الحالة: إعدادات ${cfg.isEmpty ? 'لم تصل' : 'وصلت'}'
        ' · مركز ${center.isEmpty ? '—' : '✓'}'
        ' · عيادات $clinics'
        ' · علم ${isSetupFlagSet(r.db, r.uid) ? '✓' : '—'}'
        ' · خطوة $step';
  }

  Widget _multiClinicDiagnosticCard() {
    final result=_multiClinicDiagnostic;
    final description=switch(result?.status) {
      null=>'جارٍ فحص إعدادات الحساب المحدودة فقط…',
      MultiClinicStartupDiagnosticStatus.verifiedControlPolicyDenied=>
          'تطابقت إعدادات التحكم للعيادات المتعددة. عقد المزامنة الحالي لا يسمح بهذا الحساب؛ لم يُفتح التطبيق.',
      MultiClinicStartupDiagnosticStatus.unexpectedPolicySupport=>
          'ردّ قبول غير متوقع لعقد العيادة الواحدة. لم يُفتح التطبيق.',
      MultiClinicStartupDiagnosticStatus.notMultiClinic=>'الحساب ليس متعدد العيادات.',
      MultiClinicStartupDiagnosticStatus.ownerPermissionDenied=>'لم تُثبت صلاحية مالك الحساب الحالية.',
      MultiClinicStartupDiagnosticStatus.capabilityUnavailable=>'عقد الخادم غير متاح أو لم يُتحقق من هويته.',
      MultiClinicStartupDiagnosticStatus.configurationIncomplete=>'لم تتطابق تهيئة الحساب مع شروط الاختبار.',
      MultiClinicStartupDiagnosticStatus.controlUnsupported=>'الخادم لا يدعم إعدادات التحكم لهذا الحساب.',
      MultiClinicStartupDiagnosticStatus.incompleteControl=>'تعذر إثبات اكتمال إعدادات التحكم في الحد المحدود.',
      MultiClinicStartupDiagnosticStatus.invalidResponse=>'رد غير مطابق لعقد التشخيص.',
      MultiClinicStartupDiagnosticStatus.interrupted=>'انتهت صلاحية جلسة الفحص.',
      MultiClinicStartupDiagnosticStatus.requestFailed=>'تعذر إكمال طلب القراءة المحدود.',
    };
    return _glass(child:Column(mainAxisSize:MainAxisSize.min,children:[
      const Text('تشخيص إقلاع متعدد العيادات — قراءة فقط',key:Key('gate-multiclinic-diagnostic'),
          textAlign:TextAlign.center,style:TextStyle(fontWeight:FontWeight.bold)),
      const SizedBox(height:12),
      if(result==null)_pgSpinner(),
      Text(description,key:const Key('gate-multiclinic-result'),textAlign:TextAlign.center),
      if(result!=null)...[
        const SizedBox(height:8),
        Text('الإصدار ${result.version} · الطلبات ${result.requests} · العيادات ${result.clinicCount} '
            '· صفوف التحكم ${result.controlRows} · ${result.elapsedMs} ms',
            key:const Key('gate-multiclinic-counts'),textAlign:TextAlign.center),
        FilledButton(key:const Key('gate-multiclinic-retry'),
            onPressed:()=>unawaited(_decide(userRetry:true)),child:const Text('إعادة الفحص المحدود')),
      ],
      const Text('لم تُدمج أو تُدفع سجلات؛ لا يوجد تنزيل عام أو إذن دخول للمزامنة الانتقائية.',
          textAlign:TextAlign.center),
      TextButton(onPressed:_logoutFromActivation,child:const Text('تسجيل الخروج')),
    ]));
  }

  Widget _verifyCard() {
    final known = _verifiedExistingAccount;
    final retrying = _verifyError.isEmpty;
    return _glass(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (retrying)
            _pgSpinner()
          else
            Icon(
              Icons.cloud_off_rounded,
              size: 40,
              color: (GlassColors.active(context)
                  ? GlassColors.of(context).goldLight
                  : _goldL),
            ),
          const SizedBox(height: 18),
          Text(
            retrying
                ? (known ? 'جارٍ تحميل إعدادات حسابك' : 'جارٍ التحقق من حسابك')
                : 'تعذّر إكمال التحقق من الحساب',
            key: const Key('gate-verify-title'),
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.bold,
              color: (GlassColors.active(context)
                  ? GlassColors.of(context).goldLight
                  : _goldL),
            ),
          ),
          if (known && _verifyCenter.trim().isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              '$_verifyCenter — $_verifyClinics '
              '${_verifyClinics == 1 ? 'عيادة' : 'عيادات'}',
              key: const Key('gate-verify-account'),
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800),
            ),
          ],
          const SizedBox(height: 8),
          Text(
            _verifyError.isNotEmpty
                ? '$_verifyError لن نطلب منك إعداد الحساب من جديد — '
                      'إعداداتك محفوظة على الخادم وتصل عند أول اتصالٍ ناجح.'
                : known
                    ? 'حسابك مُهيَّأ مسبقاً، ونحضر إعداداته الآن. '
                          'لن يُطلب منك إدخالها من جديد.'
                    : 'نتحقق من حالة الحساب قبل تحميل الإعدادات.',
            key: const Key('gate-verify-msg'),
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12,
              height: 1.7,
              color:
                  (GlassColors.active(context)
                          ? GlassColors.of(context).ink
                          : _ink)
                      .withValues(alpha: .75),
            ),
          ),
          if (_verifyAttempt > 0 && retrying) ...[
            const SizedBox(height: 6),
            Text(
              'جارٍ التحميل… منذ $_verifyAttempt ث',
              style: TextStyle(
                fontSize: 11,
                color:
                    (GlassColors.active(context)
                            ? GlassColors.of(context).ink
                            : _ink)
                        .withValues(alpha: .6),
              ),
            ),
          ],
          // م472-إقلاع — عددُ السجلات المُدمَجة **المقيس** (دليلُ تقدّمٍ حيّ):
          // يرى المستخدمُ أنّ العملَ يتقدّم فعلاً لا أنّ الشاشةَ تجمّدت.
          if (_bootRows > 0 && retrying) ...[
            const SizedBox(height: 2),
            Text(
              'تم تحميل $_bootRows سجل',
              key: const Key('gate-verify-rows'),
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color:
                    (GlassColors.active(context)
                            ? GlassColors.of(context).ink
                            : _ink)
                        .withValues(alpha: .62),
              ),
            ),
          ],
          if (!retrying) ...[
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                key: const Key('gate-verify-retry'),
                onPressed: _repairing
                    ? null
                    : () {
                        setState(() {
                          _verifyError = '';
                          _verifyAttempt = 0;
                        });
                        unawaited(_decide(userRetry: true));
                      },
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('إعادة المحاولة'),
              ),
            ),
            // م318/ب — المخرجُ حين لا تنفع الإعادة: قراءةٌ كاملةٌ من أوّلها.
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                key: const Key('gate-verify-repair'),
                onPressed: _repairing
                    ? null
                    : () => unawaited(_repairAndRefetch()),
                icon: const Icon(Icons.cloud_download_rounded, size: 18),
                label: Text(
                  _repairing ? 'جارٍ الإصلاح...' : 'إصلاح وإعادة القراءة من الخادم',
                ),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'يعيد قراءة البيانات المتاحة على الخادم مع الحفاظ على بيانات '
              'جهازك وتعديلاتك التي لم تُرفع. لا يستعيد كل الأرشيف البارد.',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 10.5,
                height: 1.6,
                color:
                    (GlassColors.active(context)
                            ? GlassColors.of(context).ink
                            : _ink)
                        .withValues(alpha: .6),
              ),
            ),
            const SizedBox(height: 10),
            SelectableText(
              _verifyDiagnostics(),
              key: const Key('gate-verify-diag'),
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 10.5,
                color:
                    (GlassColors.active(context)
                            ? GlassColors.of(context).ink
                            : _ink)
                        .withValues(alpha: .55),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _spinnerCard(String msg, {String? sub}) => _glass(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _pgSpinner(),
        const SizedBox(height: 20),
        Text(
          msg,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.bold,
            color: (GlassColors.active(context)
                ? GlassColors.of(context).goldLight
                : _goldL),
          ),
        ),
        if (sub != null) ...[
          const SizedBox(height: 6),
          Text(
            sub,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12,
              color:
                  (GlassColors.active(context)
                          ? GlassColors.of(context).ink
                          : _ink)
                      .withValues(alpha: .75),
            ),
          ),
        ],
        // م472-إقلاع — عددُ السجلات المُدمَجة المقيس (تقدّمٌ حقيقيّ مرئيّ).
        if (_bootRows > 0) ...[
          const SizedBox(height: 4),
          Text(
            'تم تحميل $_bootRows سجل',
            key: const Key('gate-spinner-rows'),
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color:
                  (GlassColors.active(context)
                          ? GlassColors.of(context).ink
                          : _ink)
                      .withValues(alpha: .6),
            ),
          ),
        ],
      ],
    ),
  );

  // ── سطر ترحيب متدرّج (wm-line): تلاشٍ + انزلاق 12px بمنحنى الأصل ──────────
  Widget _wmLine(int i, Widget child, {double targetOpacity = 1}) {
    const curve = Cubic(0.22, 1, 0.36, 1);
    const dur = Duration(milliseconds: 600);
    return AnimatedSlide(
      offset: _lineIn[i] ? Offset.zero : const Offset(0, 0.18),
      duration: dur,
      curve: curve,
      child: AnimatedOpacity(
        opacity: _lineIn[i] ? targetOpacity : 0,
        duration: dur,
        curve: curve,
        child: child,
      ),
    );
  }

  // ── شاشة الترحيب (wm-card): 4 أسطر متدرجة + خروج بتلاشٍ وانزياح ───────────
  Widget _welcomeCard() => AnimatedScale(
    scale: _welcomeOut ? 0.99 : 1,
    duration: _fadeOut,
    child: AnimatedSlide(
      offset: _welcomeOut ? const Offset(0, -0.01) : Offset.zero,
      duration: _fadeOut,
      child: AnimatedOpacity(
        opacity: _welcomeOut ? 0 : 1,
        duration: _fadeOut,
        child: _glass(
          padding: const EdgeInsets.fromLTRB(28, 48, 28, 48),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _wmLine(
                0,
                Text(
                  _greetName.isEmpty
                      ? 'أهلاً بك مجدداً'
                      : 'أهلاً بك مجدداً، $_greetName',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 14,
                    color:
                        (GlassColors.active(context)
                                ? GlassColors.of(context).goldLight
                                : _goldL)
                            .withValues(alpha: .9),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              _wmLine(
                1,
                Text(
                  _centerName,
                  key: const Key('gate-welcome-name'),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 24,
                    height: 1.25,
                    fontWeight: FontWeight.w900,
                    color: (GlassColors.active(context)
                        ? GlassColors.of(context).goldLight
                        : _goldL),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              _wmLine(
                2,
                Text(
                  'يتم الآن تجهيز الإعدادات والبيانات...',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12,
                    color:
                        (GlassColors.active(context)
                                ? GlassColors.of(context).ink
                                : _ink)
                            .withValues(alpha: .7),
                  ),
                ),
                targetOpacity: 0.7,
              ),
              const SizedBox(height: 20),
              _wmLine(3, _pgSpinner()),
            ],
          ),
        ),
      ),
    ),
  );

  // ── .sec-h: شريط ذهبي يمين 3px + نص أخضر داكن عريض ────────────────────────
  Widget _secH(String s) => Row(
    children: [
      Container(
        width: 3,
        height: 16,
        color: (GlassColors.active(context)
            ? GlassColors.of(context).gold
            : _gold),
      ),
      const SizedBox(width: 10),
      Flexible(
        child: Text(
          s,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w800,
            color: (GlassColors.active(context)
                ? GlassColors.of(context).brandText
                : _brand700),
            letterSpacing: .3,
          ),
        ),
      ),
    ],
  );

  // ── .inp: حقل أبيض بحد أخضر شفاف وزوايا 12 وتركيز بحد أخضر ────────────────
  Widget _inp(
    TextEditingController ctl,
    String hint, {
    Key? key,
    void Function(String)? onSubmitted,
  }) => TextField(
    key: key,
    controller: ctl,
    textAlign: TextAlign.right,
    onSubmitted: onSubmitted,
    style: TextStyle(
      fontSize: 15,
      color: (GlassColors.active(context) ? GlassColors.of(context).ink : _ink),
    ),
    decoration: InputDecoration(
      hintText: hint,
      hintStyle: TextStyle(
        fontSize: 15,
        color:
            (GlassColors.active(context) ? GlassColors.of(context).ink : _ink)
                .withValues(alpha: BrandColors.darkMode ? .62 : .5),
      ),
      filled: true,
      fillColor: (GlassColors.active(context)
          ? GlassColors.of(context).surface
          : Colors.white),
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(
          color: (GlassColors.active(context)
              ? GlassColors.of(context).line
              : const Color.fromRGBO(20, 80, 59, .14)),
        ),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(
          color: (GlassColors.active(context)
              ? GlassColors.of(context).brand600
              : _brand),
          width: 1.4,
        ),
      ),
    ),
  );

  // ── .pg-del: زر حذف عيادة 38×38 أحمر ناعم ─────────────────────────────────
  Widget _pgDel({required bool enabled, required VoidCallback onTap}) =>
      Opacity(
        opacity: enabled ? 1 : .4,
        child: InkWell(
          onTap: enabled ? onTap : null,
          borderRadius: BorderRadius.circular(12),
          child: Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: (GlassColors.active(context)
                    ? GlassColors.of(context).red.withValues(alpha: .35)
                    : const Color.fromRGBO(248, 113, 113, .35)),
              ),
              color: (GlassColors.active(context)
                  ? GlassColors.of(context).red.withValues(alpha: .08)
                  : const Color.fromRGBO(248, 113, 113, .08)),
            ),
            child: Icon(
              Icons.delete_outline_rounded,
              size: 17,
              color: (GlassColors.active(context)
                  ? GlassColors.of(context).red
                  : _softRed),
            ),
          ),
        ),
      );

  // ═══ م180/ج — عناصر معالج الإعداد المشتركة (هوية البطاقة نفسها) ═══

  /// مؤشر التقدم: ست حبّات ذهبية — المكتملة والحالية ممتلئتان.
  Widget _stepDots() => Row(
    mainAxisAlignment: MainAxisAlignment.center,
    children: [
      for (var i = 0; i < 6; i++) ...[
        if (i > 0)
          Container(
            width: 22,
            height: 2,
            color: i <= _step
                ? (GlassColors.active(context)
                      ? GlassColors.of(context).gold.withValues(alpha: .7)
                      : const Color.fromRGBO(201, 162, 75, .7))
                : (GlassColors.active(context)
                      ? GlassColors.of(context).line
                      : const Color.fromRGBO(20, 80, 59, .14)),
          ),
        Container(
          key: Key('gate-step-dot-$i'),
          width: 9,
          height: 9,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: i <= _step
                ? (GlassColors.active(context)
                      ? GlassColors.of(context).goldDark
                      : _goldD)
                : (GlassColors.active(context)
                      ? GlassColors.of(context).line
                      : const Color.fromRGBO(20, 80, 59, .16)),
          ),
        ),
      ],
    ],
  );

  /// زر الرجوع: أيقونة فقط في أعلى يمين البطاقة (RTL).
  Widget _setupBackButton() => Align(
    alignment: AlignmentDirectional.centerStart,
    child: Tooltip(
      message: _step <= 0
          ? 'هذه أول خطوة في الإعداد'
          : 'العودة إلى الخطوة السابقة',
      child: IconButton(
        key: const Key('gate-setup-back'),
        style: IconButton.styleFrom(
          fixedSize: const Size.square(46),
          padding: const EdgeInsets.all(10),
          backgroundColor: GlassColors.of(context).gold.withValues(alpha: .12),
          disabledBackgroundColor: GlassColors.of(
            context,
          ).gold.withValues(alpha: .08),
          foregroundColor: GlassColors.of(context).brandText,
          disabledForegroundColor: GlassColors.of(
            context,
          ).brand600.withValues(alpha: .55),
          shape: const CircleBorder(),
          side: BorderSide(
            color: GlassColors.of(context).gold.withValues(alpha: .42),
          ),
        ),
        onPressed: _saving || _step <= 0 ? null : _goBackSetup,
        icon: const Icon(Icons.arrow_back_rounded, size: 22),
      ),
    ),
  );

  /// ترويسة خطوة: زر رجوع أعلى اليمين، عنوان ذهبي + شرح + مؤشر التقدم.
  Widget _stepHead(String title, String sub) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _setupBackButton(),
      Text(
        title,
        textAlign: TextAlign.center,
        style: TextStyle(
          fontSize: 22,
          height: 1.25,
          fontWeight: FontWeight.w900,
          color: (GlassColors.active(context)
              ? GlassColors.of(context).goldLight
              : _goldL),
        ),
      ),
      const SizedBox(height: 6),
      Text(
        sub,
        textAlign: TextAlign.center,
        style: TextStyle(
          fontSize: 12,
          color:
              (GlassColors.active(context) ? GlassColors.of(context).ink : _ink)
                  .withValues(alpha: .75),
        ),
      ),
      const SizedBox(height: 12),
      _stepDots(),
      const SizedBox(height: 18),
    ],
  );

  /// الزر الأخضر الرئيسي (نفس كبسولة «بدء تجهيز الحساب» حرفياً).
  Widget _primaryBtn(String label, VoidCallback? onTap, {required Key key}) =>
      Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(50),
        child: InkWell(
          key: key,
          onTap: onTap,
          borderRadius: BorderRadius.circular(50),
          child: Ink(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(50),
              gradient: LinearGradient(
                begin: Alignment(-0.34, -0.94),
                end: Alignment(0.34, 0.94),
                colors: [
                  (GlassColors.active(context)
                      ? GlassColors.of(context).brand600
                      : const Color(0xFF15604A)),
                  (GlassColors.active(context)
                      ? GlassColors.of(context).brand900
                      : const Color(0xFF0A3024)),
                ],
              ),
              boxShadow: [
                BoxShadow(
                  color: (GlassColors.active(context)
                      ? GlassColors.of(context).brand900.withValues(alpha: .25)
                      : const Color.fromRGBO(10, 48, 36, .25)),
                  blurRadius: 12,
                  offset: Offset(0, 4),
                ),
              ],
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 14),
              child: Text(
                label,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w900,
                  letterSpacing: .5,
                  color: Colors.white,
                ),
              ),
            ),
          ),
        ),
      );

  Widget _setupNavigationFooter() => Center(
        child: TextButton.icon(
          key: const Key('gate-logout'),
          style: TextButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
            foregroundColor: GlassColors.of(context).brandText,
            textStyle: const TextStyle(
              fontFamily: 'Qomra',
              fontFamilyFallback: ['Cairo'],
              fontSize: 13,
              fontWeight: FontWeight.w700,
            ),
          ),
          onPressed: _saving ? null : _logoutFromSetup,
          icon: const Icon(Icons.logout_rounded, size: 16),
          label: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('تسجيل الخروج'),
              const SizedBox(height: 3),
              Container(
                key: const Key('gate-logout-underline'),
                width: 54,
                height: 1.5,
                decoration: BoxDecoration(
                  color: GlassColors.of(context).gold.withValues(alpha: .72),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ],
          ),
        ),
  );

  /// كبسولة «إضافة …» بحد ذهبي (توأم «إضافة عيادة»).
  Widget _addBtn(String label, VoidCallback onTap, {required Key key}) =>
      Material(
        color: (GlassColors.active(context)
            ? GlassColors.of(context).gold.withValues(alpha: .08)
            : const Color.fromRGBO(201, 162, 75, .08)),
        borderRadius: BorderRadius.circular(50),
        child: InkWell(
          key: key,
          onTap: onTap,
          borderRadius: BorderRadius.circular(50),
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(50),
              border: Border.all(
                color: (GlassColors.active(context)
                    ? GlassColors.of(context).gold.withValues(alpha: .3)
                    : const Color.fromRGBO(201, 162, 75, .3)),
              ),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  Icons.add_rounded,
                  size: 15,
                  color: (GlassColors.active(context)
                      ? GlassColors.of(context).goldDark
                      : _goldD),
                ),
                const SizedBox(width: 5),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    color: (GlassColors.active(context)
                        ? GlassColors.of(context).goldDark
                        : _goldD),
                  ),
                ),
              ],
            ),
          ),
        ),
      );

  Widget _errorLine() => _formError.isEmpty
      ? const SizedBox.shrink()
      : Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Text(
            _formError,
            key: const Key('gate-error'),
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12,
              color: (GlassColors.active(context)
                  ? GlassColors.of(context).red
                  : const Color(0xFFEF4444)),
            ),
          ),
        );

  /// م180/ج — الخطوة ٢: المعالجات وأسعارها.
  Widget _servicesCard() => _glass(
    maxWidth: 400,
    padding: const EdgeInsets.fromLTRB(26, 32, 26, 26),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _stepHead(
          'المعالجات وأسعارها',
          'أضِف معالجات عيادتك وسعر كلٍّ منها — يملأ السعر قيمة '
              'السجل تلقائياً عند اختيار المعالجة.',
        ),
        _secH('المعالجات'),
        const SizedBox(height: 8),
        for (var i = 0; i < _svcCtls.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(
              children: [
                Expanded(
                  flex: 3,
                  child: _inp(
                    _svcCtls[i].$1,
                    'اسم المعالجة',
                    key: Key('gate-svc-name-$i'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  flex: 2,
                  child: _inp(
                    _svcCtls[i].$2,
                    'السعر',
                    key: Key('gate-svc-price-$i'),
                  ),
                ),
                const SizedBox(width: 8),
                _pgDel(
                  enabled: _svcCtls.length > 1,
                  onTap: () => _removeService(i),
                ),
              ],
            ),
          ),
        // م181 — صف «تركيبات» المثبت: معالجة نظامية تُكتب دائماً،
        // بلا اسم يحرَّر ولا حقل سعر ولا حذف — سعرها متغيّر بطبيعته
        // (وحدات × سعر نوع المختبر) فيُدخل مع كل حالة لا هنا.
        for (final locked in kLockedServices)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Container(
              key: Key('gate-svc-locked-$locked'),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
              decoration: BoxDecoration(
                color: GlassColors.of(context).gold.withValues(alpha: .06),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: GlassColors.of(context).gold.withValues(alpha: .30),
                  width: .8,
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.lock_rounded,
                    size: 14,
                    color: GlassColors.of(context).goldDark,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      locked,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: GlassColors.of(context).brandText,
                      ),
                    ),
                  ),
                  Text(
                    // م253 — «تركيبات» سعرٌ متغيّر · «مراجعة» صفرٌ دائم.
                    kVariablePriceServices.contains(locked)
                        ? kVariablePriceLabel
                        : kZeroPriceLabel,
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                      color: GlassColors.of(context).goldDark,
                    ),
                  ),
                ],
              ),
            ),
          ),
        _addBtn(
          'إضافة معالجة',
          _addService,
          key: const Key('gate-add-service'),
        ),
        _errorLine(),
        const SizedBox(height: 18),
        _primaryBtn(
          'حفظ ومتابعة',
          _saving ? null : _submitServices,
          key: const Key('gate-services-next'),
        ),
        const SizedBox(height: 8),
        _setupNavigationFooter(),
      ],
    ),
  );

  /// م180/ج — الخطوة ٣: المختبرات وأنواعها (اختيارية) ⇒ حفظ وإنهاء.
  Widget _labsCard() => _glass(
    maxWidth: 400,
    padding: const EdgeInsets.fromLTRB(26, 32, 26, 26),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // م191/ز — النص يصارح بالإلزام بدل أن يدعو للتخطي.
        _stepHead(
          'المختبرات التي تتعامل معها',
          'أضِف كل مختبر وأنواع التركيبات وأسعارها لديه — مختبرٌ '
              'واحد على الأقل، ولكلِّ مختبرٍ تركيبةٌ واحدة على الأقل. '
              'وتستطيع إضافة المزيد لاحقاً من الإعدادات.',
        ),
        for (var li = 0; li < _labCtls.length; li++)
          Container(
            key: Key('gate-lab-$li'),
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: (GlassColors.active(context)
                  ? GlassColors.of(context).surface2.withValues(alpha: .6)
                  : const Color.fromRGBO(20, 80, 59, .03)),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: (GlassColors.active(context)
                    ? GlassColors.of(context).line
                    : const Color.fromRGBO(20, 80, 59, .12)),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: _inp(
                        _labCtls[li].name,
                        'اسم المختبر',
                        key: Key('gate-lab-name-$li'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    _pgDel(enabled: true, onTap: () => _removeLab(li)),
                  ],
                ),
                const SizedBox(height: 10),
                for (var ti = 0; ti < _labCtls[li].types.length; ti++)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Row(
                      children: [
                        Expanded(
                          flex: 3,
                          child: _inp(
                            _labCtls[li].types[ti].$1,
                            'نوع التركيبة',
                            key: Key('gate-labtype-$li-$ti'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          flex: 2,
                          child: _inp(
                            _labCtls[li].types[ti].$2,
                            'السعر',
                            key: Key('gate-labprice-$li-$ti'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        _pgDel(
                          enabled: _labCtls[li].types.length > 1,
                          onTap: () => _removeLabType(li, ti),
                        ),
                      ],
                    ),
                  ),
                _addBtn(
                  'إضافة نوع',
                  () => _addLabType(li),
                  key: Key('gate-add-labtype-$li'),
                ),
              ],
            ),
          ),
        _addBtn('إضافة مختبر', _addLab, key: const Key('gate-add-lab')),
        _errorLine(),
        const SizedBox(height: 18),
        _primaryBtn(
          'حفظ ومتابعة',
          _saving ? null : _submitLabs,
          key: const Key('gate-labs-finish'),
        ),
        const SizedBox(height: 8),
        _setupNavigationFooter(),
      ],
    ),
  );

  Widget _ratesChoiceCard() => _glass(
    maxWidth: 400,
    padding: const EdgeInsets.fromLTRB(26, 32, 26, 26),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _stepHead(
          'نِسَب الأطباء',
          'هل تريد تفعيل تقسيم دخل المعالجات بين الطبيب والعيادة؟ '
              'يمكنك ضبط نسبة كل معالجة لكل عيادة لاحقاً من الإعدادات.',
        ),
        const Icon(Icons.percent_rounded, size: 40),
        const SizedBox(height: 14),
        _primaryBtn(
          'نعم، فعّل النسب',
          _saving ? null : _enableInitialRates,
          key: const Key('gate-rates-enable'),
        ),
        const SizedBox(height: 8),
        OutlinedButton(
          key: const Key('gate-rates-skip'),
          onPressed: _saving ? null : () => _submitRatesChoice(false),
          child: const Text('لا، تخطَّ هذه الخطوة'),
        ),
        const SizedBox(height: 8),
        _setupNavigationFooter(),
      ],
    ),
  );

  Widget _logoCard() {
    final savedLogo = ref.watch(clinicLogoProvider);
    final logo = _setupLogoDataUrl.isNotEmpty ? _setupLogoDataUrl : savedLogo;
    Widget preview;
    try {
      final i = logo.indexOf('base64,');
      preview = i < 0
          ? const Icon(Icons.add_photo_alternate_outlined, size: 42)
          : Image.memory(
              base64Decode(logo.substring(i + 7)),
              height: 72,
              fit: BoxFit.contain,
              errorBuilder: (_, _, _) =>
                  const Icon(Icons.broken_image_outlined, size: 42),
            );
    } catch (_) {
      preview = const Icon(Icons.broken_image_outlined, size: 42);
    }
    return _glass(
      maxWidth: 400,
      padding: const EdgeInsets.fromLTRB(26, 32, 26, 26),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _stepHead(
            'شعار العيادة',
            'أضف شعاراً ليظهر بجانب اسم المركز في ملف المريض المطبوع. '
                'هذه الخطوة اختيارية ويمكن تخطيها.',
          ),
          Center(
            child: Container(
              key: const Key('gate-logo-preview'),
              width: 104,
              height: 88,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: GlassColors.of(context).line),
                color: GlassColors.of(context).surface2,
              ),
              child: preview,
            ),
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            key: const Key('gate-logo-pick'),
            onPressed: _saving ? null : _pickLogoForSetup,
            icon: const Icon(Icons.upload_rounded),
            label: const Text('اختيار شعار'),
          ),
          _errorLine(),
          const SizedBox(height: 12),
          _primaryBtn(
            'حفظ الشعار ومتابعة',
            _saving || !logo.startsWith('data:')
                ? null
                : () => _submitLogoStep(saveLogo: true),
            key: const Key('gate-logo-finish'),
          ),
          TextButton(
            key: const Key('gate-logo-skip'),
            onPressed: _saving ? null : () => _submitLogoStep(saveLogo: false),
            child: const Text('تخطي الشعار'),
          ),
          const SizedBox(height: 4),
          _setupNavigationFooter(),
        ],
      ),
    );
  }

  Widget _currencyCard() => _glass(
    maxWidth: 400,
    padding: const EdgeInsets.fromLTRB(26, 32, 26, 26),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _stepHead(
          'عملة الدفع',
          'يمكنك تغيير العملة الآن أو الإبقاء على العملة الافتراضية '
              '${ref.watch(currencyProvider)}؛ ويمكن تعديلها لاحقاً من الإعدادات.',
        ),
        _secH('العملة المستخدمة في الحساب'),
        const SizedBox(height: 8),
        _inp(
          _currencyCtl,
          'مثال: د.ل',
          key: const Key('gate-currency-input'),
          onSubmitted: (_) => _chooseCurrency(keepDefault: false),
        ),
        _errorLine(),
        const SizedBox(height: 16),
        _primaryBtn(
          'حفظ العملة وإنهاء الإعداد',
          _saving ? null : () => _chooseCurrency(keepDefault: false),
          key: const Key('gate-currency-save'),
        ),
        const SizedBox(height: 8),
        OutlinedButton(
          key: const Key('gate-currency-default'),
          onPressed: _saving ? null : () => _chooseCurrency(keepDefault: true),
          child: Text(
            'الإبقاء على الافتراضية (${ref.watch(currencyProvider)})',
          ),
        ),
        const SizedBox(height: 4),
        _setupNavigationFooter(),
      ],
    ),
  );

  // ── شاشة الإعداد الإجباري (setup) — توأم القالب حرفياً ─────────────────────
  Widget _setupCard() => _glass(
    maxWidth: 400,
    padding: const EdgeInsets.fromLTRB(26, 32, 26, 26),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _setupBackButton(),
        // العنوان: مرحباً بك + لنبدأ بإعداد حسابك.
        Text(
          'مرحباً بك',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 24,
            height: 1.25,
            fontWeight: FontWeight.w900,
            color: (GlassColors.active(context)
                ? GlassColors.of(context).goldLight
                : _goldL),
          ),
        ),
        const SizedBox(height: 6),
        Text(
          'لنبدأ بإعداد حسابك.',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 12,
            color:
                (GlassColors.active(context)
                        ? GlassColors.of(context).ink
                        : _ink)
                    .withValues(alpha: .75),
          ),
        ),
        const SizedBox(height: 12),
        // م180/ج — مؤشر خطوات المعالج (١ المركز · ٢ المعالجات · ٣ المختبرات).
        _stepDots(),
        const SizedBox(height: 18),

        // اسم المركز أو الطبيب (إجباري).
        _secH('اسم المركز أو الطبيب'),
        const SizedBox(height: 8),
        _inp(
          _centerCtl,
          'اسم المركز أو الطبيب',
          key: const Key('gate-center-name'),
        ),
        const SizedBox(height: 16),

        // قائمة العيادات (واحدة أو أكثر).
        _secH('العيادات'),
        const SizedBox(height: 8),
        for (var i = 0; i < _clinicCtls.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(
              children: [
                Expanded(
                  child: _inp(
                    _clinicCtls[i],
                    'العيادة ${i + 1}',
                    key: Key('gate-clinic-$i'),
                    onSubmitted: (_) => _addClinic(),
                  ),
                ),
                const SizedBox(width: 8),
                _pgDel(
                  enabled: _clinicCtls.length > 1,
                  onTap: () => _removeClinic(i),
                ),
              ],
            ),
          ),
        // .btn-o: إضافة عيادة — كبسولة بحد ذهبي وخلفية ذهبية 8%.
        Material(
          color: (GlassColors.active(context)
              ? GlassColors.of(context).gold.withValues(alpha: .08)
              : const Color.fromRGBO(201, 162, 75, .08)),
          borderRadius: BorderRadius.circular(50),
          child: InkWell(
            key: const Key('gate-add-clinic'),
            onTap: _addClinic,
            borderRadius: BorderRadius.circular(50),
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 10),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(50),
                border: Border.all(
                  color: (GlassColors.active(context)
                      ? GlassColors.of(context).gold.withValues(alpha: .3)
                      : const Color.fromRGBO(201, 162, 75, .3)),
                ),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    Icons.add_rounded,
                    size: 15,
                    color: (GlassColors.active(context)
                        ? GlassColors.of(context).goldDark
                        : _goldD),
                  ),
                  SizedBox(width: 5),
                  Text(
                    'إضافة عيادة',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                      color: (GlassColors.active(context)
                          ? GlassColors.of(context).goldDark
                          : _goldD),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),

        if (_formError.isNotEmpty) ...[
          const SizedBox(height: 10),
          Text(
            _formError,
            key: const Key('gate-error'),
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12,
              color: (GlassColors.active(context)
                  ? GlassColors.of(context).red
                  : const Color(0xFFEF4444)),
            ),
          ),
        ],
        const SizedBox(height: 18),

        // .btn-g: بدء تجهيز الحساب — كبسولة بتدرج أخضر ونص أبيض عريض.
        Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(50),
          child: InkWell(
            key: const Key('gate-submit'),
            onTap: _saving ? null : _submitSetup,
            borderRadius: BorderRadius.circular(50),
            child: Ink(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(50),
                gradient: LinearGradient(
                  begin: Alignment(-0.34, -0.94),
                  end: Alignment(0.34, 0.94),
                  colors: [
                    (GlassColors.active(context)
                        ? GlassColors.of(context).brand600
                        : const Color(0xFF15604A)),
                    (GlassColors.active(context)
                        ? GlassColors.of(context).brand900
                        : const Color(0xFF0A3024)),
                  ],
                ),
                boxShadow: [
                  BoxShadow(
                    color: (GlassColors.active(context)
                        ? GlassColors.of(
                            context,
                          ).brand900.withValues(alpha: .25)
                        : const Color.fromRGBO(10, 48, 36, .25)),
                    blurRadius: 12,
                    offset: Offset(0, 4),
                  ),
                ],
              ),
              child: const Padding(
                padding: EdgeInsets.symmetric(vertical: 14),
                child: Text(
                  'حفظ ومتابعة',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w900,
                    letterSpacing: .5,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
          ),
        ),

        const SizedBox(height: 10),
        _setupNavigationFooter(),
      ],
    ),
  );
}

/// النقش الهندسي الذهبي — login-header-pattern حرفياً: بلاطة 60×60 فيها
/// معيّن خارجي (حد 0.5) ومعيّن داخلي (0.3) ودائرة نصف قطرها 8 (0.3)،
/// كلها بذهبي ‎#C9A24B وشفافية 7%.
class _GoldPatternPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    const tile = 60.0;
    final gold = _gold.withValues(alpha: .07);
    final outer = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = .5
      ..color = gold;
    final inner = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = .3
      ..color = gold;
    for (var x = 0.0; x < size.width; x += tile) {
      for (var y = 0.0; y < size.height; y += tile) {
        // المعيّن الخارجي: 30,0 → 60,30 → 30,60 → 0,30.
        final o = Path()
          ..moveTo(x + 30, y)
          ..lineTo(x + 60, y + 30)
          ..lineTo(x + 30, y + 60)
          ..lineTo(x, y + 30)
          ..close();
        canvas.drawPath(o, outer);
        // المعيّن الداخلي: 30,10 → 50,30 → 30,50 → 10,30.
        final i = Path()
          ..moveTo(x + 30, y + 10)
          ..lineTo(x + 50, y + 30)
          ..lineTo(x + 30, y + 50)
          ..lineTo(x + 10, y + 30)
          ..close();
        canvas.drawPath(i, inner);
        // الدائرة المركزية r=8.
        canvas.drawCircle(Offset(x + 30, y + 30), 8, inner);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _GoldPatternPainter old) => false;
}
