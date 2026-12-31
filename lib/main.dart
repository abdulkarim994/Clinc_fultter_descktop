/// DENTSHINE — نسخة Flutter.
/// بوابة الدخول: جلسة محفوظة ⇒ الصدفة مباشرة، وإلا شاشة تسجيل الدخول
/// (توأم حارس المسارات في router/index.js).
library;

import 'dart:async' show Timer, runZonedGuarded, unawaited;
import 'dart:io' show Platform;
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show Priority, SchedulerBinding;
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import 'app/cloud_boot.dart';
import 'app/providers.dart';
import 'core/error_log.dart' show initErrorLog, recordError;
import 'core/lifecycle/app_lifecycle_hub.dart' show AppLifecycleHub;
import 'core/theme/font_calibration.dart';
import 'core/app_version.dart' show initAppVersion;
import 'core/device/hardware_id.dart' show HardwareId;
import 'core/theme/app_theme.dart';
import 'core/theme/phone_glass_theme.dart';
import 'data/cloud/cloud_config.dart' show applyBuildTimeFlags;
import 'data/db/db_boot.dart';
import 'data/push/android_booking_push.dart'
    show registerAndroidBookingPushBackgroundHandler;
import 'data/db/secure_key_store.dart';
import 'features/auth/post_login_gate.dart';
import 'features/desktop/desktop_gate.dart' show isDesktopPlatform;
import 'features/patients/patients_tab.dart' show patientsRevProvider;
import 'features/queue/queue_routes.dart' show QueueBoardRouteObserver;
import 'features/desktop/security/temp_cleaner.dart' show sweepEphemeral;
import 'features/login/login_screen.dart';

/// م44 — نمط شريط النظام الأصلي: شفاف ليكمل تدرج الهيدر الأخضر إلى أعلى
/// الشاشة، بأيقونات فاتحة فوق الخلفية الداكنة.
const kDentalSystemUiStyle = SystemUiOverlayStyle(
  statusBarColor: Colors.transparent,
  statusBarIconBrightness: Brightness.light,
  statusBarBrightness: Brightness.dark,
  systemNavigationBarColor: Color(0xFF0A3024),
  systemNavigationBarIconBrightness: Brightness.light,
);

/// شاشة الدور فقط: أيقونات ونص زيتي داكن على خلفيتها الفاتحة الحالية.
/// لا نغيّر statusBarColor أو أي حقل آخر، وتبقى بقية الشاشات كما كانت.
SystemUiOverlayStyle statusBarStyleForQueueBooking(
  SystemUiOverlayStyle base, {
  required bool isQueueBooking,
}) =>
    isQueueBooking
        ? base.copyWith(
            statusBarIconBrightness: Brightness.dark,
            statusBarBrightness: Brightness.light,
          )
        : base;

/// بعض الأنظمة تعيد ضبط نمط الشريط عند العودة من الخلفية — يعاد تأكيده
/// عند كل استئناف (سبب «تحول الخط من الأبيض للأسود عند التصغير»).
class _SystemUiGuard with WidgetsBindingObserver {
  SystemUiOverlayStyle _activeStyle = kDentalSystemUiStyle;

  void updateStyle(SystemUiOverlayStyle style) {
    _activeStyle = style;
    SystemChrome.setSystemUIOverlayStyle(style);
  }

  void attach() {
    // Stage 2: wire into AppLifecycleHub when coordinated across modules.
    WidgetsBinding.instance.addObserver(this);
    SystemChrome.setSystemUIOverlayStyle(_activeStyle);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      SystemChrome.setSystemUIOverlayStyle(_activeStyle);
    }
  }
}

final _systemUiGuard = _SystemUiGuard();

/// Caps decoded image cache on low-RAM Android devices (<= 4 GB RAM target).
@visibleForTesting
void configureImageCacheLimits() {
  PaintingBinding.instance.imageCache.maximumSize =
      Platform.isAndroid ? 80 : 160;
  PaintingBinding.instance.imageCache.maximumSizeBytes =
      Platform.isAndroid ? (32 << 20) : (64 << 20);
}

Future<void> main() async {
  // م77 — حدّ الأخطاء العام. كان غائباً تماماً: لا `FlutterError.onError`
  // ولا `runZonedGuarded`، فأي استثناء غير ملتقَط في مسار كتابة يختفي بلا
  // أثر — لا المستخدم يعلم ولا المطوّر. المنطقة تلتقط الأخطاء غير
  // المتزامنة، و`FlutterError.onError` يلتقط أخطاء شجرة الواجهة، ومعاً
  // يغطّيان ما كان يسقط صامتاً.
  //
  // التهيئة **داخل** المنطقة شرط لا تفصيل: رابط Flutter المُهيّأ خارجها
  // يبلّغ إلى المنطقة الجذر فلا يمرّ بالمعالج إطلاقاً.
  runZonedGuarded(() async {
    WidgetsFlutterBinding.ensureInitialized();
    registerAndroidBookingPushBackgroundHandler();
    AppLifecycleHub.instance.ensureAttached();
    configureImageCacheLimits();
    // م196 — النسخة الحقيقية المثبَّتة (تُعرض في «حول التطبيق» ويقارن بها
    // نظامُ إشعار التحديث). أفضل جهد: فشلُها يُبقي السقوط إلى kAppStage.
    final versionReady = initAppVersion();
    // م346 — بصمةُ الجهاز الفيزيائيّ لمقاعد الاشتراك (أندرويد ANDROID_ID ·
    // ويندوز MachineGuid). أفضل جهد بسقف ثانيتين: غيابُها لا يمنع الإقلاع.
    final platformReady = Future.wait([versionReady, HardwareId.resolve()]);

    final prev = FlutterError.onError;
    FlutterError.onError = (details) {
      recordError(details.exception, details.stack,
          context: 'flutter:${details.library ?? '-'}');
      prev?.call(details); // يبقى سلوك وضع التطوير (الشاشة الحمراء) كما هو
    };
    PlatformDispatcher.instance.onError = (err, st) {
      recordError(err, st, context: 'platform_dispatcher');
      return true;
    };

    // أعلام بيئة البناء (توأم VITE_* في .env.production) — قبل بناء أي شيء.
    applyBuildTimeFlags();
    _systemUiGuard.attach();
    final support = await getApplicationSupportDirectory();

    // م83 — تهيئة القاعدة المشفَّرة **قبل** أي فتح: نقل مسار ويندوز، ثم
    // حسم المفتاح من مخزن النظام، ثم ترحيل القاعدة السادة إن وُجدت.
    // المنطق كله في `prepareDatabase` كي يُختبر؛ وهنا التوصيل فقط.
    // حتى `prepareDatabase` نفسها قد ترمي على منصّة تُقفل الملفات (ويندوز
    // مع نسخة ثانية من التطبيق أو مضاد فيروسات ممسكٍ بملف). وبلا هذا
    // الالتقاط يهرب الاستثناء إلى المنطقة قبل تهيئة سجل الأعطال — فلا
    // شاشة ولا سطر تشخيص، شاشةٌ سوداء وحسب.
    late final DbBootResult boot;
    try {
      boot = await prepareDatabase(
        supportDir: support.path,
        keyStore: const SecureDbKeyStore(),
      );
    } catch (e, st) {
      initErrorLog(support.path);
      recordError(e, st, context: 'db-boot:threw');
      runApp(_DbBootFailureApp(
        result: DbBootResult(
          dataDir: support.path,
          status: DbBootStatus.migrationFailed,
          detail: 'أخفق تجهيز القاعدة قبل أي تعديل — ملفّك سليم كما كان: $e',
        ),
      ));
      return;
    }

    // وجهة السجلّ تُعرف الآن فقط — وبالمسار **بعد** النقل لا قبله.
    initErrorLog(boot.dataDir);

    if (!boot.canOpen) {
      // لا تُفتح قاعدة ولا تُنشأ بديلة: البيانات سليمة على القرص خلف مفتاح
      // مفقود، والشاشة تشرح ذلك بدل بياضٍ صامت أو قاعدةٍ فارغة مفزعة.
      recordError(StateError(boot.detail), StackTrace.current,
          context: 'db-boot:${boot.status.name}');
      runApp(_DbBootFailureApp(result: boot));
      return;
    }

    if (boot.status == DbBootStatus.migrated) {
      recordError(StateError(boot.detail), StackTrace.current,
          context: 'db-boot:migrated');
    }

    // م88 — الإقلاع السحابي: المخزن الآمن للجلسة + الحزمة الرسمية (PKCE)
    // وزرّ Google الحقيقي. كل خطوةٍ فيه تتدهور رشيقاً عند الفشل (يُسجَّل
    // ويُتجاوز) — فلا يؤخّر الأوفلاين ولا يمنع الإقلاع أبداً.
    await platformReady;
    final cloudOverrides = await buildCloudAuthOverrides(boot.dataDir);

    // نسخة الكمبيوتر (قرار المالك §خامساً): كنس المؤقتات والصادرات عند
    // الإقلاع — تنظيف ما خلّفته جلسةٌ أُغلقت فجأة. أفضل جهد، لا يعطّل
    // الإقلاع، ولا أثر على الهاتف (المسارات نفسها خاليةٌ هناك عادةً).
    if (isDesktopPlatform()) {
      unawaited(sweepEphemeral(boot.dataDir)
          .catchError((_) => 0));
    }

    runApp(
      ProviderScope(
        overrides: [
          dbDirProvider.overrideWithValue(boot.dataDir),
          dbEncryptionKeyProvider.overrideWithValue(boot.encryptionKey),
          // مخزن مفتاح القاعدة الحقيقي (DPAPI/Keystore) — يُقرأ في المسح
          // المصنعي لحذف المفتاح نهائياً. الاختبارات تُبقي الافتراض الذاكري.
          dbKeyStoreProvider.overrideWithValue(const SecureDbKeyStore()),
          ...cloudOverrides,
        ],
        child: const DentalApp(),
      ),
    );
  }, (error, stack) => recordError(error, stack, context: 'zone'));
}

class DentalApp extends ConsumerWidget {
  const DentalApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final auth = ref.watch(authProvider);
    // Dispose the previous Navigator, including overlays and routes which
    // do not belong to the new session (even on a quick same-user login).
    return _SessionApp(key: ObjectKey(auth), auth: auth);
  }
}

class _SessionApp extends ConsumerStatefulWidget {
  const _SessionApp({required super.key, required this.auth});
  final AuthState auth;

  @override
  ConsumerState<_SessionApp> createState() => _DentalAppState();
}

class _DentalAppState extends ConsumerState<_SessionApp> {
  bool _wasGlass = false;
  final _queueRouteObserver = QueueBoardRouteObserver();

  /// FX2 — مؤقّتُ البناء المؤجَّل؛ يُلغى في dispose (لا مؤقّتَ عالقاً).
  Timer? _paBuildTimer;
  bool _paBuildDisposed = false;

  @override
  void initState() {
    super.initState();
    _queueRouteObserver.queueBoardVisible.addListener(_onQueueRouteVisibility);
    // FX2 — بناءُ patient_activity المؤجَّل لقاعدةٍ كبيرة: بعد أول إطار
    // (القراءةُ تعمل بالمسح القديم حتى ذلك). لا مؤقّتَ إن كان مبنياً.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _paBuildDisposed) return;
      _scheduleDeferredPatientActivityBuild();
    });
  }

  void _scheduleDeferredPatientActivityBuild() {
    try {
      final repos = ref.read(reposProvider);
      if (repos.patients.patientActivityBuilt()) return;
      final rowCount =
          (repos.db.queryFirst('SELECT COUNT(*) AS n FROM records')?['n']
                  as num?)
              ?.toInt() ??
          0;
      final delay = rowCount >= 1000
          ? const Duration(seconds: 5)
          : const Duration(seconds: 2);
      _paBuildTimer = Timer(delay, () {
        if (!mounted || _paBuildDisposed) return;
        unawaited(
          SchedulerBinding.instance.scheduleTask(() {
            if (!mounted || _paBuildDisposed) return;
            try {
              if (repos.patients.ensurePatientActivityBuilt() && mounted) {
                ref.read(patientsRevProvider.notifier).state++;
              }
            } catch (_) {}
          }, Priority.idle).catchError((_) {}),
        );
      });
    } catch (_) {}
  }

  void _onQueueRouteVisibility() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _paBuildDisposed = true;
    _queueRouteObserver.queueBoardVisible.removeListener(_onQueueRouteVisibility);
    _queueRouteObserver.dispose();
    _paBuildTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final auth = widget.auth;
    // م192/ب — إحياء سلسلة وصول العيادات من الجذر: أول اشتراكٍ بمزوّدٍ
    // مشتق يجب ألا يقع وسط بناء شاشةٍ لاحقة (يدفق أسلافاً قديمة أثناء
    // البناء ⇒ «setState أثناء البناء»). إحياؤها هنا — قبل أي كتابة
    // إعدادات — يجعل تحديثاتها تجري في ممر المجدول الطبيعي دائماً.
    ref.watch(readonlyClinicsProvider);
    ref.watch(writableClinicsProvider);
    final fontScale = ref.watch(fontScaleProvider);
    // م40 — معايرة قاعدة الخط على الأصل: جسم Vue الأساس 18px ومكوناته
    // 14–16px بينما مقاسات Flutter المكتوبة أصغر — معامل 1.12 يجعل
    // «عادي» معادلاً لحجم Vue الفعلي وتتدرج البقية نسبياً كما في الأصل.
    final isDark = ref.watch(themeModeProvider) == 'dark';
    // الرموز المتكيفة تُقرأ أثناء بناء الشاشات — تُضبط قبل بناء النسق.
    BrandColors.darkMode = isDark;
    final glass = phoneGlassAllowed && ref.watch(phoneGlassProvider);
    final glassChanged = glass != _wasGlass;
    _wasGlass = glass;
    final classic = buildAppTheme(dark: isDark);
    final baseSystemStyle = glass ? GlassColors.systemUiStyle : kDentalSystemUiStyle;
    // م455/ج — شاشة الدور الفاتحة Route مستقلة فوق تبويب الحجوزات.
    // جذر MaterialApp وحده يغطي مساحة شريط النظام: نغيّر لون الأيقونات
    // حين QueueBoardScreen هي الـRoute الأعلى فقط، لا في شاشة العيادات
    // خلفها، ولا في الملف أو الإعدادات، ولا نغيّر خلفية الشريط الشفافة.
    final queueBookingVisible = auth is SignedIn &&
        !isDesktopPlatform() &&
        _queueRouteObserver.queueBoardVisible.value;
    final systemStyle = statusBarStyleForQueueBooking(
      baseSystemStyle,
      isQueueBooking: queueBookingVisible,
    );
    _systemUiGuard.updateStyle(systemStyle);
    return MaterialApp(
      // Avoid interpolating incompatible palettes; retain classic transitions.
      themeAnimationDuration: glassChanged || glass ||
              (MediaQuery.maybeOf(context)?.disableAnimations ?? false)
          ? Duration.zero
          : kThemeAnimationDuration,
      builder: (context, child) => AnnotatedRegion<SystemUiOverlayStyle>(
        key: const Key('app-system-ui-region'),
        // م43 — تثبيت النمط على مستوى الشجرة كلها (كل الشاشات والمسارات).
        value: systemStyle,
        child: MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler:
                TextScaler.linear(fontScale * kVueFontCalibration),
          ),
          // Kept mounted in both modes: Navigator and form state survive.
          child: GlassBackdrop(child: child ?? const SizedBox.shrink()),
        ),
      ),
      title: 'DENTSHINE',
      navigatorObservers: [_queueRouteObserver],
      debugShowCheckedModeBanner: false,
      locale: const Locale('ar'),
      supportedLocales: const [Locale('ar'), Locale('en')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      theme: glass ? GlassColors.theme(classic) : classic,
      home: switch (auth) {
        // م31 — البوابة الإجبارية: الرئيسية لا تفتح إلا عبرها (ترحيب
        // للقديم، وإعداد إلزامي للجديد يصمد عبر الإغلاق والخروج).
        SignedIn() => const PostLoginGate(),
        SignedOut() => const LoginScreen(),
      },
    );
  }
}

/// شاشة إخفاق إقلاع القاعدة — عربية صريحة تقول ما جرى وما العمل.
///
/// عمداً بلا `ProviderScope`: كل شيء فوق المزوّدات يفترض قاعدةً مفتوحة،
/// وهذه الحالة تعني أنها ليست كذلك.
class _DbBootFailureApp extends StatelessWidget {
  const _DbBootFailureApp({required this.result});

  final DbBootResult result;

  @override
  Widget build(BuildContext context) {
    final missing = result.status == DbBootStatus.keyMissing;
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      locale: const Locale('ar'),
      supportedLocales: const [Locale('ar')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: Scaffold(
          backgroundColor: const Color(0xFF0A3024),
          body: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(28),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.lock_outline, color: Colors.white, size: 56),
                  const SizedBox(height: 18),
                  Text(
                    missing
                        ? 'تعذّر فتح قاعدة البيانات'
                        : 'تعذّر تجهيز قاعدة البيانات',
                    style: const TextStyle(
                        color: Colors.white,
                        fontSize: 24,
                        fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    missing
                        ? 'القاعدة مشفَّرة ومفتاحها غير متاح على هذا الجهاز.\n\n'
                            'بياناتك **لم تُحذف** — هي سليمة على القرص، لكن '
                            'فتحها يحتاج المفتاح الأصلي.\n\n'
                            'ما العمل:\n'
                            '• إن كان هذا جهازاً جديداً، سجّل الدخول بحسابك '
                            'لاسترجاع بياناتك من السحابة.\n'
                            '• إن كان الجهاز نفسه بعد استعادة نسخة احتياطية، '
                            'أعد الاستعادة متضمّنةً بيانات التطبيق.\n'
                            '• لا تحذف التطبيق قبل ذلك.'
                        : 'لم يكتمل تجهيز القاعدة، ولم يُمسّ ملفك الأصلي — '
                            'هو سليم كما كان.\n\nأعد تشغيل التطبيق، وإن '
                            'تكرّر الأمر تواصل مع الدعم بالنص أدناه.',
                    style: const TextStyle(
                        color: Colors.white70, fontSize: 15, height: 1.7),
                  ),
                  const SizedBox(height: 22),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.black26,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: SelectableText(
                      result.detail,
                      textDirection: TextDirection.ltr,
                      style: const TextStyle(
                          color: Colors.white54,
                          fontSize: 12,
                          fontFamily: 'monospace'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
