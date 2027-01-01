/// الصدفة الرئيسية — نقل بنيوي لـ pages/AppShell.vue:
/// هيدر العلامة (اسم المركز + حالة الاتصال + الشهر + مزامنة + إعدادات)
/// وشريط التبويبات الخمسة: الرئيسية/السجلات/المالية/إضافي/الحجوزات.
/// «إضافي» (رمز زائد) قائمةٌ تفتح كل أداة كشاشة مستقلة — والمختبر أول
/// عناصرها بعد نقله من تبويب سفلي مستقل (انظر additional_tab.dart).
library;

import 'dart:async' show unawaited;
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';

import '../../app/providers.dart';
import 'sync_name_swap.dart' show SyncNameSwap;
import '../auth/clinic_pick_dialog.dart' show maybeShowClinicPick;
import '../auth/idle_lock.dart' show lockedProvider;
import '../../core/display_prefs.dart' show applyDisplayPrefs;
import '../../core/locked_services.dart'
    show ensuredPinnedServices, kLockedServices;
import '../../core/theme/app_theme.dart';
import '../../core/theme/phone_glass_theme.dart';
import '../desktop/desktop_gate.dart' show isDesktopUi;
import '../desktop/desktop_shell.dart' show DesktopShell, desktopTabProvider;
import '../finance/debts_section.dart' show debtsClinicFilterProvider;
import 'tab_icons.dart';
import '../finance/finance_screen.dart'
    show FinanceScreen, financeSectionProvider;
import '../additional/additional_tab.dart';
import '../patients/patients_tab.dart'
    show
        PatientsTab,
        homeJumpProvider,
        addVisitDraftProvider,
        openClinicProvider,
        patientSearchProvider;
import '../appointments/appointments_logic.dart' show to12h;
import '../appointments/appt_lifecycle.dart' show bookingSystemOf;
import '../appointments/appointments_tab.dart';
import '../../core/widgets/shiny_fab.dart' show ShinyFab;
import '../patients/clinic_scope.dart' show migrateMedicalKeys;
import '../records/add_record_screen.dart' show openAddRecordSheet;
import '../records/ledger_day.dart'
    show ledgerDayProvider, ledgerOpenDayOrNull, viewDayProvider, ymdOf;
import '../staff/staff_login_screen.dart' show StaffLoginScreen;
import '../staff/staff_account_screen.dart' show StaffAccountScreen;
import '../staff/staff_session.dart'
    show
        applyStaffSession,
        currentStaffProvider,
        kCurrentStaff,
        staffCan,
        staffIsAdmin;
import '../staff/staff_store.dart' show StaffStore;
import '../staff/staff_gate.dart' show gateStaff;
import '../records/daily_income_screen.dart';
import '../settings/settings_screen.dart';
import '../settings/account_section.dart' show ClinicMemberAccountScreen;
import '../settings/settings_access.dart'
    show SettingsDestination, resolveSettingsDestination;
import '../queue/queue_screen.dart';
import '../notifications/booking_alerts_route.dart' show BookingAlertsRoute;
import '../notifications/clinic_delivery_acker.dart' show clinicDeliveryAckerProvider,bookingOpenRequestProvider;
import '../notifications/owner_booking_alerts.dart' show newBookingBadgeProvider;
import '../../data/cloud/booking_alerts_transport.dart' show BookingAlertsRepository,BookingEventDetails;
import '../xrays/pending_uploads_dialog.dart';
import '../../data/license/license_state.dart' show xrayAllowedProvider;
import '../../core/utils/js_compat.dart';
import 'net_chip.dart' show NetChip, syncNowWithProbe;
import 'bootstrap_banner.dart' show BootstrapBanner, ClinicReadOnlyNotice;
import 'subscription_banner.dart' show SubscriptionBanner;
import '../../core/widgets/app_toast.dart' show showAppToast;

class ShellTab {
  const ShellTab(this.id, this.label, this.icon);

  final String id;
  final String label;
  final IconData icon;
}

const shellTabs = [
  ShellTab('home', 'الرئيسية', Icons.add_box_rounded),
  ShellTab('clinics', 'السجلات', Icons.folder_shared_rounded),
  ShellTab('finance', 'المالية', Icons.account_balance_wallet_rounded),
  ShellTab('extra', 'إضافي', Icons.add_circle_outline_rounded),
  ShellTab('calendar', 'الحجوزات', Icons.event_note_rounded),
];

/// م119 — أهلية التبويب لصلاحيات الجلسة الحالية (الإدارة ترى الكل):
/// «السجلات» تتطلب عرض ملفات المرضى، «المالية» أي صلاحية ماليةٍ أو
/// ديون، و«إضافي» المختبرَ أو المصروفات. الرئيسية والحجوزات للجميع.
bool shellTabAllowed(Map<String, Object?>? u, String id) {
  if (u == null || staffIsAdmin(u)) return true;
  return switch (id) {
    'clinics' => staffCan(u, 'patients.view'),
    // م122 — يكفي أي قسم مالي واحد لإظهار التبويب (كلٌّ بصلاحيته).
    'finance' =>
      staffCan(u, 'finance.view') ||
          staffCan(u, 'treasury.view') ||
          staffCan(u, 'profits.view') ||
          staffCan(u, 'statement.view') ||
          staffCan(u, 'debts.pay') ||
          staffCan(u, 'debts.manage'),
    'extra' =>
      staffCan(u, 'labs.view') ||
          staffCan(u, 'expenses.add') ||
          staffCan(u, 'expenses.delete'),
    _ => true,
  };
}

/// م36 — «الرئيسية» هي التبويب الافتراضي دائماً (فتح التطبيق وكل دخول)
/// — توأم بوابة Vue التي تنتهي إلى home (كان الافتراضي «السجلات» خطأً).
final activeTabProvider = StateProvider<String>((ref) => 'home');

/// م96 — هجرة مفاتيح المعلومات الطبية مرة لكل إقلاع (عديمة الأثر عند
/// اكتمالها): المدخل العاري بالاسم ← مفتاح عيادة أحدث نشاط لذلك الاسم،
/// و«اسم|عيادة» ← مفتاح هاتف صف المريض. التفاصيل في clinic_scope.dart —
/// عزل المالك: ممنوع تشارك المعلومات الطبية بين مشابهي الاسم.
bool _medicalMigrationRan = false;

/// م180 — ترحيل مفتاح ميزة النسب (مرة لكل إقلاع، عديم الأثر بعدها):
/// الميزة مطفأة افتراضياً للحسابات الجديدة، لكن حساباً قائماً ضبط نسباً
/// صراحةً (doctorPct أو clinicRates) يجب أن يبقى مفعّلاً بعد التحديث —
/// قرار المالك: «يبقى مفعلاً تلقائياً». الغائب كلياً يبقى غائباً (= مطفأ).
bool _ratesMigrationRan = false;

void _maybeMigrateRatesFlag(WidgetRef ref) {
  if (_ratesMigrationRan) return;
  _ratesMigrationRan = true;
  try {
    final cfg = ref.read(appConfigProvider);
    if (cfg.containsKey('ratesEnabled')) return; // مضبوط سلفاً — لا شيء.
    final legacyRates =
        cfg['doctorPct'] != null ||
        (cfg['clinicRates'] is Map &&
            ((cfg['clinicRates'] as Map)['clinics'] is Map) &&
            ((cfg['clinicRates'] as Map)['clinics'] as Map).isNotEmpty);
    if (!legacyRates) return; // حساب جديد/لم يستعمل النسب ⇒ مطفأة.
    final repos = ref.read(reposProvider);
    repos.settings.set('app.config', {
      ...cfg,
      'ratesEnabled': true,
    }, configBase: cfg);
    ref.read(configRevProvider.notifier).state++;
  } catch (_) {
    // ترحيل تحسيني — فشله لا يوقف الإقلاع ويعاد بالإقلاع التالي.
    _ratesMigrationRan = false;
  }
}

/// م181 — تطهير أسعار المعالجات المقفلة (مرة لكل إقلاع، عديم الأثر
/// بعدها): «تركيبات» سعرها متغيّر بطبيعته فلا يجوز بقاء رقمٍ مخزّن لها
/// من عهد ما قبل م181 يملأ حقل القيمة تلقائياً. الكتابة تمرّ بلقطة
/// الأساس (configBase) فيولّد مخزنُ الإعدادات صفَّ حذفٍ ورقيّاً
/// (cfg.leaf بشاهد قبر) للمفتاح الزائل — فلا يعيده الدمج من جهازٍ لم
/// يتحدّث بعد (خريطة `_tombs` غير مُدارة في نظام الصفوف — الفرق هو
/// المصدر).
bool _lockedPricesPurgeRan = false;

@visibleForTesting
void resetLockedPricesPurgeGuard() => _lockedPricesPurgeRan = false;

/// الحساب النقي للتطهير: يعيد الإعدادات الجديدة أو null إن كانت نظيفة.
/// (منفصل عن الكتابة ليُختبر مباشرة وليبقى القرار في مكان واحد.)
Map<String, Object?>? purgedLockedServicePrices(Map<String, Object?> cfg) {
  final prices = cfg['servicePrices'];
  if (prices is! Map) return null;
  final stale = [
    for (final s in kLockedServices)
      if (prices.containsKey(s)) s,
  ];
  if (stale.isEmpty) return null; // نظيف سلفاً — لا كتابة.
  final nextPrices = Map<String, Object?>.from(prices);
  for (final s in stale) {
    nextPrices.remove(s);
  }
  return {...cfg, 'servicePrices': nextPrices};
}

/// م253 — يُلحق المعالجاتَ المثبَّتةَ الغائبةَ للحسابات التي أُعدّت قبلها.
///
/// البذرُ الافتراضيُّ يعمل مرةً واحدةً عند الإعداد الأول بحارسٍ يمنع الدهس
/// (م143) ⇒ الحساباتُ القائمةُ **لن ترى «مراجعة» أبداً**. وقرارُ المالك:
/// تظهر لهم **فوراً وظاهرةً**. والكتابةُ تقع مرةً واحدةً لأن
/// [ensuredPinnedServices] تعيد `null` بعدها.
bool _pinnedServicesMigrationRan = false;

void _maybeEnsurePinnedServices(WidgetRef ref) {
  if (_pinnedServicesMigrationRan) return;
  _pinnedServicesMigrationRan = true;
  try {
    final cfg = ref.read(appConfigProvider);
    final next = ensuredPinnedServices(cfg);
    if (next == null) return;
    final repos = ref.read(reposProvider);
    repos.settings.set('app.config', next, configBase: cfg);
    ref.read(configRevProvider.notifier).state++;
  } catch (_) {
    // ترحيلٌ تحسينيّ — فشلُه لا يوقف الإقلاع ويعاد بالإقلاع التالي.
    _pinnedServicesMigrationRan = false;
  }
}

void _maybePurgeLockedServicePrices(WidgetRef ref) {
  if (_lockedPricesPurgeRan) return;
  _lockedPricesPurgeRan = true;
  try {
    final cfg = ref.read(appConfigProvider);
    final next = purgedLockedServicePrices(cfg);
    if (next == null) return;
    final repos = ref.read(reposProvider);
    repos.settings.set('app.config', next, configBase: cfg);
    ref.read(configRevProvider.notifier).state++;
  } catch (_) {
    // تطهير تحسيني — فشله لا يوقف الإقلاع ويعاد بالإقلاع التالي.
    _lockedPricesPurgeRan = false;
  }
}

void _maybeMigrateMedicalKeys(WidgetRef ref) {
  if (_medicalMigrationRan) return;
  _medicalMigrationRan = true;
  try {
    final repos = ref.read(reposProvider);
    final cfg = ref.read(appConfigProvider);
    final medical = cfg['patientMedical'];
    final plans = cfg['treatmentPlans'];
    // فحص رخيص: لا مسح للجداول إلا عند وجود مفاتيح بحاجة هجرة.
    final medNeeds =
        medical is Map && medical.keys.any((k) => '$k'.split('|').length <= 2);
    // م97 — كتلة الخطة القديمة: العاري بالاسم فقط (بلا ترقية هاتف للكتلة).
    final planNeeds =
        plans is Map && plans.keys.any((k) => !'$k'.contains('|'));
    if (!medNeeds && !planNeeds) return;

    // أحدث عيادة نشاط لكل اسم (سجلات + تركيبات + ديون).
    final latest = <String, (num, String)>{};
    void scan(List rows) {
      for (final r in rows.cast<Map<String, Object?>>()) {
        final nm = '${r['name'] ?? r['patient_name'] ?? ''}'.trim();
        final cl = '${r['clinic'] ?? ''}'.trim();
        if (nm.isEmpty || cl.isEmpty) continue;
        final t = jsNumOr0(
          jsOr(r['_activityAt'], jsOr(r['_mod'], r['createdAt'])),
        );
        final cur = latest[nm];
        if (cur == null || t >= cur.$1) latest[nm] = (t, cl);
      }
    }

    scan(repos.records.getAll());
    scan(repos.prosthetics.getAll());
    scan(repos.debts.getAll());

    String rowPhoneOf(String nm) {
      final p = '${repos.patients.getById(nm)?['phone'] ?? ''}';
      return p == 'null' ? '' : p;
    }

    String? latestClinicOf(String nm) => latest[nm]?.$2;

    final migratedMed = medNeeds
        ? migrateMedicalKeys(
            medical,
            latestClinicOf: latestClinicOf,
            rowPhoneOf: rowPhoneOf,
          )
        : null;
    // م97 — خطة العلاج: هجرة الكتلة بالعيادة فقط؛ ترقية الهاتف لصفوف
    // المخزن تجري عند القراءة في TreatmentPlanStore.
    final migratedPlans = planNeeds
        ? migrateMedicalKeys(
            plans,
            latestClinicOf: latestClinicOf,
            rowPhoneOf: rowPhoneOf,
            upgradePhones: false,
          )
        : null;
    if (migratedMed == null && migratedPlans == null) return;
    final cur = Map<String, Object?>.from(cfg);
    repos.settings.set('app.config', {
      ...cur,
      'patientMedical': ?migratedMed,
      'treatmentPlans': ?migratedPlans,
    });
    ref.read(configRevProvider.notifier).state++;
  } catch (_) {
    // الهجرة تحسينية — فشلها لا يوقف الإقلاع وتُعاد بالإقلاع التالي.
    _medicalMigrationRan = false;
  }
}

class AppShellScreen extends ConsumerStatefulWidget {
  const AppShellScreen({super.key});

  @override
  ConsumerState<AppShellScreen> createState() => _AppShellScreenState();
}

class _AppShellScreenState extends ConsumerState<AppShellScreen> {
  final _ledgerHidden = ValueNotifier(false);

  @override
  void dispose() {
    _ledgerHidden.dispose();
    super.dispose();
  }

  Widget _hideOnScroll(Widget child, {bool collapse = false}) =>
      ValueListenableBuilder<bool>(
        valueListenable: _ledgerHidden,
        child: RepaintBoundary(child: child),
        builder: (context, hidden, child) {
          final duration = MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 200);
          return IgnorePointer(
            ignoring: hidden,
            child: TweenAnimationBuilder<double>(
              tween: Tween(end: hidden ? 0 : 1),
              duration: duration,
              curve: Curves.easeOutCubic,
              child: child,
              builder: (context, p, child) {
                // Limit the filter to the controls, and to transition frames.
                final blur = 2 * (1 - p);
                return ClipRect(
                  child: Align(
                    widthFactor: 1,
                    heightFactor: collapse ? p : 1,
                    alignment: Alignment.topCenter,
                    child: Transform.translate(
                      offset: Offset(0, 22 * (1 - p)),
                      child: Opacity(
                        opacity: p,
                        child: ImageFiltered(
                          enabled: p > 0 && p < 1,
                          imageFilter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
                          child: child,
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          );
        },
      );

  int? _bootScheduledEpoch;
  String? _pushSessionKey;
  Object? _pushTransport;
  bool _pushInboxOpen = false;
  ({String userId, String eventId})? _pendingPush;

  void _scheduleBookingPush() {
    final auth = ref.watch(authProvider);
    final membership = ref.watch(membershipProvider);
    final transport = ref.watch(bookingAlertsTransportProvider);
    final locked = ref.watch(lockedProvider);
    final authRevision = ref.watch(bookingPushAuthRevisionProvider);
    final userId = auth is SignedIn ? auth.user.uid : null;
    final eligible =
        userId != null &&
        transport != null &&
        membership.membership?.isClinicScoped == true &&
        membership.membership?.active == true &&
        !membership.locked &&
        !membership.permissionLeaseExpired;
    if (_pendingPush?.userId != userId) _pendingPush = null;
    final pending = _pendingPush;
    if (eligible && !locked && pending != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _pendingPush == pending) {
          _openPushedBooking(pending.userId, pending.eventId);
        }
      });
    }
    // Do not tear down a registered device during a short permission
    // refresh. Continue to block opening it until verification succeeds.
    if (!eligible && membership.permissionLeaseExpired && !membership.locked &&
        userId != null && transport != null &&
        membership.membership?.isClinicScoped == true &&
        (_pushSessionKey == null || _pushSessionKey!.startsWith('$userId:'))) {
      return;
    }
    final key = eligible
        ? '$userId:${membership.membership?.permissionEpoch}:${membership.membership?.epoch}:$authRevision'
        : 'inactive';
    if (_pushSessionKey == key && identical(_pushTransport, transport)) return;
    _pushSessionKey = key;
    _pushTransport = transport;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _pushSessionKey != key ||
          !identical(_pushTransport, transport)) return;
      final manager = ref.read(androidBookingPushManagerProvider);
      if (!manager.isSupported) return;
      if (!eligible) {
        unawaited(manager.unregisterForCurrentSession());
        return;
      }
      unawaited(
        manager.registerForClinicAccount(
          userId: userId,
          transport: transport,
          onOpened: (eventId) => _openPushedBooking(userId, eventId),
        ),
      );
    });
  }

  void _openPushedBooking(String userId, String eventId) {
    if (!mounted) return;
    if (_pushInboxOpen) {
      _pendingPush = (userId: userId, eventId: eventId);
      return;
    }
    final auth = ref.read(authProvider);
    final membership = ref.read(membershipProvider);
    final repository = ref.read(bookingAlertsRepositoryProvider);
    if (auth is! SignedIn ||
        auth.user.uid != userId ||
        membership.membership?.isClinicScoped != true ||
        membership.locked ||
        membership.permissionLeaseExpired ||
        repository == null) {
      _pendingPush = null;
      return;
    }
    if (ref.read(lockedProvider)) {
      _pendingPush = (userId: userId, eventId: eventId);
      return;
    }
    _pendingPush = null;
    _pushInboxOpen = true;
    unawaited(
      _routeBooking(
        userId,
        eventId,
        membership.membership?.epoch,
        repository,
      ).whenComplete(() {
        _pushInboxOpen = false;
        if (!mounted || ref.read(lockedProvider)) return;
        final next = _pendingPush;
        if (next != null) _openPushedBooking(next.userId, next.eventId);
      }),
    );
  }

  Future<void> _routeBooking(
    String uid,
    String eventId,
    int? epoch,
    BookingAlertsRepository repository,
  ) async {
    if (ref.exists(syncEngineProvider))
      ref.read(syncEngineProvider).wakeForBookings();
    BookingEventDetails? details;
    try {
      details = await repository.getEventDetails(eventId);
    } catch (_) {
      // Offline: land on the locally cached calendar without claiming a read.
    }
    if (!mounted) return;
    if (ref.read(lockedProvider)) {
      _pendingPush = (userId: uid, eventId: eventId);
      return;
    }
    if (!bookingAlertsSessionAllowed(ref, uid, epoch)) return;
    final day =
        '${details?.booking['date'] ?? details?.booking['appointment_date'] ?? ''}';
    if (details != null && day.length < 10) {
      // Legacy events with no calendar anchor still have a guarded detail view.
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => BookingAlertsRoute(
            repository: repository,
            initialEventId: eventId,
            userId: uid,
            epoch: epoch,
          ),
        ),
      );
      return;
    }
    final event = details?.event;
    if (event != null &&
        !ref
            .read(membershipProvider)
            .membership!
            .clinics
            .contains(event.clinicId))
      return;
    Navigator.of(context).popUntil((r) => r.isFirst);
    if (event != null) {
      ref.read(newBookingBadgeProvider.notifier).state = {
        ...ref.read(newBookingBadgeProvider),
        event.bookingId,
      };
      if (event.entity == 'appointments') {
        ref.read(apptClinicProvider.notifier).state = event.clinicId;
        ref.read(apptGoFocusProvider.notifier).state = {
          'id': event.bookingId,
          'clinic': event.clinicId,
          'archive': const {
            'cancelled',
            'completed',
            'no_show',
          }.contains(details!.booking['status']),
        };
        ref.read(apptGoDayProvider.notifier).state = day.substring(0, 10);
      } else {
        ref.read(queueGoFocusIdProvider.notifier).state = event.bookingId;
        ref.read(queueViewProvider.notifier)
          ..openClinic(event.clinicId)
          ..setDate(day.substring(0, 10))
          ..setPeriod(
            details!.booking['period'] == 'evening' ? 'evening' : 'morning',
          );
      }
    }
    ref.read(activeTabProvider.notifier).state = 'calendar';
    if (isDesktopUi(context))
      ref.read(desktopTabProvider.notifier).state = 'calendar';
  }

  void _scheduleBootTasksOnce(int epoch) {
    if (_bootScheduledEpoch == epoch) return;
    _bootScheduledEpoch = epoch;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // تفعيل/إيقاف المزامنة التلقائية بعد الإطار (خارج البناء — آمن).
      applyAutoSync(ref);
      // م96 — هجرة مفاتيح المعلومات الطبية (مرة لكل إقلاع، خارج البناء).
      _maybeMigrateMedicalKeys(ref);
      // م180 — ترحيل مفتاح النسب (خارج البناء — كتابة إعدادات آمنة).
      _maybeMigrateRatesFlag(ref);
      // م181 — تطهير سعر «تركيبات» المخزّن (سعر متغيّر — لا رقم ثابتاً).
      _maybePurgeLockedServicePrices(ref);
      // م253 — إلحاقُ المعالجات المثبَّتة الغائبة («مراجعة») للحسابات القائمة.
      _maybeEnsurePinnedServices(ref);
      // تذكير مواعيد اليوم والغد عند فتح التطبيق — showApptNotification.
      _maybeShowApptNotif(context, ref);
    });
  }

  Future<void> _pickMonth(BuildContext context, WidgetRef ref) async {
    // م432 — 🔴 **يومٌ كاملٌ لا شهرٌ** (قرار المالك): المنتقي يختار يوماً
    // كاملاً (لا أولَ الشهر)، ويكتب **يومَ العرض الموحّد** (viewDayProvider)
    // فيتبعُه الدفترُ والماليةُ والمصروفاتُ والمختبراتُ والشهرُ معاً.
    // عدسةُ عرضٍ لا تسجيل — التسجيلُ يبقى بتاريخ اليوم الفعلي.
    final current = ref.read(viewDayProvider);
    final parts = current.split('-');
    final initial = DateTime(
      int.parse(parts[0]),
      int.parse(parts[1]),
      int.parse(parts[2]),
    );
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(2020),
      lastDate: DateTime.now(), // 🔴 لا يومَ مستقبليٌّ — العرضُ حتى اليوم.
      helpText: 'اختر اليوم',
    );
    if (picked != null) {
      ref.read(viewDayProvider.notifier).state = ymdOf(picked);
      // بند 5 — يومُ الهيدرِ يقود دفترَ اليومِ أيضاً: زياراتُ ذلك اليومِ
      // تظهر في «إدخال اليوم»، وزرُّ + يفتح به (كان الدفترُ على يومِه
      // الخاصِّ فلا يتأثّر بالهيدرِ إطلاقاً).
      ref.read(ledgerDayProvider.notifier).state = ymdOf(picked);
    }
  }

  @override
  Widget build(BuildContext context) {
    _scheduleBookingPush();
    ref.watch(clinicDeliveryAckerProvider);
    ref.listen(bookingOpenRequestProvider, (_, next) {
      if (next == null) return;
      ref.read(bookingOpenRequestProvider.notifier).state = null;
      _openPushedBooking(next.uid, next.id);
    });
    // م195 — حارسُ التغيّر البعيد: أيُّ تحديثٍ لوصول العيادات (تفعيلُ كود،
    // تحقُّق ترخيصٍ دوري، أو تغييرٌ أجرته اللوحة وسحبته المزامنة) يُعاد
    // فحصُه هنا فوراً — فإن أوجب الحدُّ الجديد اختياراً ظهرت الشاشة
    // الإلزامية **والتطبيق مفتوح**. بلاغ المالك: «مرات ما يسكر التطبيق
    // بسنة فتبقى كل العيادات مفعلة».
    ref.listen<int>(clinicAccessRevProvider, (prev, next) {
      if (prev == null || next <= prev) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted) maybeShowClinicPick(context, ref);
      });
    });
    // م193 — إشعارٌ واحد حين يرفض الخادم تعديلات عيادةٍ قراءة-فقط
    // (التقاطٌ بتخبئةٍ باردة): حُجرت محلياً — البيانات باقية ولن تُرفع.
    ref.listen<int>(readonlyRejectedNoticeProvider, (prev, next) {
      if (next <= 0) return;
      ref.read(readonlyRejectedNoticeProvider.notifier).state = 0;
      showAppToast(
        context,
        '$next ${next == 1 ? 'تعديل' : 'تعديلات'} لعيادة قراءة فقط '
        'لم يقبلها الخادم — حُفظت على جهازك ولن تُرفع. '
        'لتفعيل العيادة راجع مزوّد الخدمة.',
        duration: const Duration(seconds: 6),
      );
    });
    // ═══ بوابة الدخول — نظام الموظفين **اختياري** (قرار المالك) ═══
    // الوضع الفردي (طبيبٌ وحده): ما دام لا حساب موظفٍ واحد على الأقل،
    // لا شاشة دخول ولا كلمة مرور — يفتح التطبيق مباشرةً بصلاحياتٍ كاملة
    // (staffAllowed(null) ⇒ سماحٌ كامل). تفعيل النظام اختيارٌ من الإعدادات.
    // وحين يوجد حسابٌ فأكثر: تسجيل الدخول مطلوبٌ كالسابق تماماً.
    final staffStore = StaffStore(ref.watch(reposProvider).settings);
    final staffConfigured = staffStore.hasAnyUser;
    final session = ref.watch(currentStaffProvider);
    // م180 — حارس الجلسة العالقة (علة الكمبيوتر): النظام أُوقف من جهاز
    // آخر (المزامنة صفّرت المستخدمين) بينما جلسة الإدارة القديمة حيّة في
    // ذاكرة هذا الجهاز — كان يستمر عاملاً بالنظام حتى إعادة التشغيل.
    // التصفير هنا يعيد الجهاز للوضع الفردي لحظة وصول المزامنة.
    // قيدان يحصرانه في العلة الحقيقية:
    //  • جلسات الإدارة حصراً (جلسة موظفٍ مقيّدة تُبقي قيودها — الأشد
    //    أماناً وعقد اختبار فصل الأذونات).
    //  • تطابق المرآة العامة مع المزوّد (على الجهاز الحقيقي يضبطهما
    //    الدخول معاً) — فلا يمسح الحارس مرآةً مقيّدة زرعها اختبارٌ
    //    مع تجاوز مزوّدٍ إداري.
    if (!staffConfigured &&
        staffIsAdmin(session) &&
        identical(kCurrentStaff, session)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        applyStaffSession(null);
        ref.read(currentStaffProvider.notifier).state = null;
      });
    }
    // م180 — الحارس المقابل: النظام مفعّل وجلستي لمستخدمٍ حُذف أو عُطّل
    // من جهازٍ آخر ⇒ خروجٌ إجباري لشاشة الدخول (لا صلاحيات شبح).
    if (staffConfigured && session != null) {
      final id = '${session['id'] ?? ''}';
      final live = [
        for (final u in staffStore.listActive())
          if ('${u['id'] ?? ''}' == id) u,
      ];
      // م203 — وكذلك من **غُيِّرت كلمةُ مروره** من جهازٍ آخر أو من لوحة
      // التحكم: بصمةُ `pwdAt` في الصف الحيّ تخالف بصمةَ الجلسة ⇒ خروجٌ
      // إجباري. جلسةٌ فُتحت بالكلمة القديمة لا يجوز أن تنجو من تغييرها،
      // وإلا لبقي من نُسيت كلمتُه داخلاً بعد إعادة التعيين.
      final pwdChanged =
          live.isNotEmpty &&
          '${live.single['pwdAt'] ?? ''}' != '${session['pwdAt'] ?? ''}';
      if (live.isEmpty || pwdChanged) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          applyStaffSession(null);
          ref.read(currentStaffProvider.notifier).state = null;
        });
        return const StaffLoginScreen();
      }
    }
    if (staffConfigured && session == null) {
      return const StaffLoginScreen();
    }
    // نبضة «زيارة جديدة» من قائمة مرضى العيادة ⇒ الانتقال للرئيسية.
    ref.listen(homeJumpProvider, (prev, next) {
      // Consume on dispatch. A rejected navigation or an existing desktop
      // panel must never seed the next unrelated new visit.
      final patient = ref.read(addVisitDraftProvider);
      ref.read(addVisitDraftProvider.notifier).state = null;
      // مسار «إضافة زيارة» صار يفتح نموذج الإدخال كورقة سفلية بدل تبويب.
      if (!gateStaff(context, 'records.add')) return;
      openAddRecordSheet(
        context,
        initialPatient: patient,
        initialDate: ledgerOpenDayOrNull(ref.read(ledgerDayProvider)),
      );
    });
    final staffU = ref.watch(currentStaffProvider);
    final auth = ref.watch(authProvider);
    final settingsDestination = resolveSettingsDestination(
      cloudConfigured: ref.watch(cloudConfigProvider) != null,
      signedIn: auth is SignedIn,
      membership: ref.watch(membershipProvider).membership,
      staffSession: staffU != null,
      staffAdmin: staffIsAdmin(staffU),
    );
    var active = ref.watch(activeTabProvider);
    // م119 — تبويبٌ محجوب عن هذه الجلسة (بقي من جلسة إدارةٍ سابقة على
    // نفس الجهاز)؟ يُرجَع للرئيسية.
    if (!shellTabAllowed(staffU, active) ||
        !ref.watch(clinicDestinationAllowedProvider(active))) {
      active = ref.watch(membershipProvider).membership?.isClinicScoped == true
          ? 'calendar'
          : 'home';
    }
    final cfg = ref.watch(appConfigProvider);
    // م116 — تفضيلات العرض العامة (الأرقام/الوقت/فاصل الفترة) تُضبط
    // من الإعدادات لكل المنسقات المركزية.
    applyDisplayPrefs(cfg);
    // م179 (قرار المالك): شريط التبويبات **أسفل افتراضياً** — الغياب
    // يعني أسفل، ولا يصعد إلا باختيارٍ صريح 'top' من الإعدادات.
    final classicTabBottom = cfg['tabBarPosition'] != 'top';
    final epoch = ref.watch(accountEpochProvider);
    _scheduleBootTasksOnce(epoch);

    // ═══ بوابة نسخة الكمبيوتر (Desktop UI) ═══
    // بعد بوابة الدخول وكل مستمعي الإقلاع أعلاه (فهي مشتركة للنسختين
    // حرفياً: الهجرات، المزامنة، تذكير المواعيد، نبضة «زيارة جديدة»).
    // منصة سطح مكتب + عرض ≥ الحد ⇒ تخطيط DesktopShell؛ ودون الحد يستمر
    // تخطيط الهاتف أدناه **دون أي تغيير** — انظر desktop_gate.dart.
    if (isDesktopUi(context)) return const DesktopShell();

    // Read the route's inherited theme, never mutate the saved classic preference.
    final glass = GlassColors.active(context);
    final tabBottom = glass || classicTabBottom;
    final centerName = ref.watch(centerNameProvider);
    final month = ref.watch(selectedMonthProvider);

    final body = switch (active) {
      'home' => const DailyIncomeScreen(),
      'clinics' => const PatientsTab(),
      'finance' => const FinanceScreen(),
      'extra' => const AdditionalTab(),
      // بوابة الحجوزات — توأم BookingsTab: التبديل حيّ من الإعدادات
      // بلا إعادة تحميل، وكلا النظامين يحتفظ ببياناته.
      // م164 — bookingSystemOf: المصدرُ الوحيد لقراءة نوع الحجز.
      _ =>
        bookingSystemOf(cfg) == 'queue'
            ? const QueueScreen()
            : const AppointmentsTab(),
    };
    ref.listen(activeTabProvider,(prev,next){if(prev!=next)_ledgerHidden.value=false;});
    ref.listen(ledgerDayProvider,(prev,next){if(prev!=next)_ledgerHidden.value=false;});
    final tabsWidget = _ShellTabBar(bottom: tabBottom);
    // م398 — هذا هو الفرع الوحيد الذي يطفو: الهاتف الكلاسيكي الفاتح في
    // موضع الأسفل. لا نعطي Scaffold خانةً له كي تبقى خلفية التبويب (وقائمة
    // المرضى مثلاً) ممتدةً وقابلةً للمرور بصرياً تحت زجاج الشريط.
    final classicLightBottomOverlay =
        !glass && !BrandColors.darkMode && classicTabBottom;
    final tabBar = active=='home'&&tabBottom?_hideOnScroll(tabsWidget,collapse:!classicLightBottomOverlay):tabsWidget;

    // م173 — زر رجوع النظام (قرار المالك): تسلسلٌ هرمي متوقع —
    //   • داخل عيادةٍ في السجلات ⇒ رجوعٌ لبوابة العيادات أولاً.
    //   • أي تبويبٍ غير الرئيسية ⇒ رجوعٌ للرئيسية.
    //   • الرئيسية ⇒ خروجٌ طبيعي من التطبيق.
    // «داخل عيادة» تُراقب كي يعاد البناء فيتحدث canPop معها.
    final inClinic =
        active == 'clinics' && ref.watch(openClinicProvider) != null;
    return PopScope(
      canPop: active == 'home' && !inClinic,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (ref.read(activeTabProvider) == 'clinics' &&
            ref.read(openClinicProvider) != null) {
          ref.read(openClinicProvider.notifier).state = null;
          return;
        }
        ref.read(activeTabProvider.notifier).state = 'home';
      },
      child: Scaffold(
        backgroundColor: glass ? Colors.transparent : null,
        // A real layout slot (not an overlay) reserves the full adaptive nav height.
        bottomNavigationBar: glass
            ? SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 8, 14, 12),
                  child: tabBar,
                ),
              )
            : null,
        body: Stack(
          fit: StackFit.expand,
          children: [
            Column(
              children: [
                // ── هيدر العلامة — توأم .brand-header حرفياً: تدرج 160deg مع
                // نقش معيّنات ذهبي بشفافية 6% (brand-header-pattern)، أزرار
                // دائرية 44px بخلفية بيضاء 8% وحد ذهبي 20% وأيقونات ذهبية
                // فاتحة (brand-hdr-btn)، وشريحة شهر بنص ذهبي (brand-hdr-inp).
                if (glass)
                  _GlassShellHeader(
                    centerName: centerName,
                    month: month,
                    settingsTooltip: switch (settingsDestination) {
                      SettingsDestination.owner => 'الإعدادات',
                      SettingsDestination.account => 'إعدادات الحساب',
                      SettingsDestination.staffAccount => 'حساب الموظف',
                    },
                    onSettings: () => Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => switch (settingsDestination) {
                          SettingsDestination.owner => const SettingsScreen(),
                          SettingsDestination.account =>
                            const ClinicMemberAccountScreen(),
                          SettingsDestination.staffAccount =>
                            const StaffAccountScreen(),
                        },
                      ),
                    ),
                    onMonth: () {
                      if (!gateStaff(context, 'months.nav')) return;
                      _pickMonth(context, ref);
                    },
                  )
                else
                  Container(
                    clipBehavior:Clip.antiAlias,
                    decoration: const BoxDecoration(
                      borderRadius: BorderRadius.vertical(bottom:Radius.circular(24)),
                      gradient: LinearGradient(begin:Alignment.topRight,end:Alignment.bottomLeft,
                        colors:[Color(0xFF0D594C),Color(0xFF073B36)]),
                    ),
                    child: CustomPaint(
                      painter: const _HeaderPatternPainter(),
                      child: Padding(
                        padding: EdgeInsets.only(
                          top: MediaQuery.of(context).padding.top + 10,
                          bottom: 14,
                          left: 16,
                          right: 16,
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            _HdrCircleBtn(
                              tooltip: switch (settingsDestination) {
                                SettingsDestination.owner => 'الإعدادات',
                                SettingsDestination.account => 'إعدادات الحساب',
                                SettingsDestination.staffAccount =>
                                  'حساب الموظف',
                              },
                              icon: Icons.menu_rounded,
                              onTap: () => Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) => switch (settingsDestination) {
                                    SettingsDestination.owner =>
                                      const SettingsScreen(),
                                    SettingsDestination.account =>
                                      const ClinicMemberAccountScreen(),
                                    SettingsDestination.staffAccount =>
                                      const StaffAccountScreen(),
                                  },
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.center,
                                children: [
                                  Flexible(
                                    child: SyncNameSwap(
                                      name: centerName,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontWeight: FontWeight.w800,
                                        fontSize: 16,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  const _LiveNetChip(dotOnly: true),
                                ],
                              ),
                            ),
                            const _PendingXrayBadgeButton(glass: false),
                            const _SyncHeaderButton(),
                            const SizedBox(width: 8),
                            InkWell(
                              onTap: () {
                                if (!gateStaff(context, 'months.nav')) return;
                                _pickMonth(context, ref);
                              },
                              borderRadius: BorderRadius.circular(14),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 9,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.white.withValues(alpha: .10),
                                  borderRadius: BorderRadius.circular(14),
                                  border: Border.all(
                                    color: const Color.fromRGBO(
                                      201,
                                      162,
                                      75,
                                      .28,
                                    ),
                                  ),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Icon(
                                      Icons.calendar_month_rounded,
                                      size: 16,
                                      color: BrandColors.goldLight,
                                    ),
                                    const SizedBox(width: 6),
                                    Text(
                                      month,
                                      style: const TextStyle(
                                        color: BrandColors.goldLight,
                                        fontSize: 13,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),

                // م78 — شريط «الوضع المحلي». يظهر فقط حين لا يوجد إعداد سحابي.
                const LocalModeBanner(),

                // م371 — شريطُ قرب انتهاء الاشتراك. يظهر في السبعة أيامٍ الأخيرة
                // وبعد الانتهاء، ويغيب فيما عدا ذلك وفي الوضع المحليّ. جارُ الشريط
                // أعلاه ومثلُه: ودجةٌ واحدةٌ تخدم الهاتفَ والمكتبَ معاً (م240).
                const SubscriptionBanner(),
                const BootstrapBanner(),
              if (active != 'calendar' && ref.watch(membershipProvider).membership?.isClinicScoped == true)
                const ClinicReadOnlyNotice(),

                if (!tabBottom) tabBar,

                // ── محتوى التبويب — خلفية body الحرفية: paper + تدرجان
                // شعاعيان خافتان (أخضر 4% أعلى اليمين وذهبي 3% أسفل اليسار
                // في RTL) يعطيان عمق الأصل بدل اللون المسطح. ──
                Expanded(
                  child: Container(
                    color: glass ? Colors.transparent : BrandColors.paper,
                    child: CustomPaint(
                      painter: glass || BrandColors.darkMode
                          ? null
                          : const _PaperGlowPainter(),
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 640),
                          // The Scaffold already reserves the navigation slot.
                          // FAB clearance belongs to the tab's scrollable content,
                          // not a second fixed lane that also squeezes its summary.
                          child:active=='home'?NotificationListener<LedgerChrome>(onNotification:(e){
                            _ledgerHidden.value=e.hidden;return true;
                          },child:body):body,
                        ),
                      ),
                    ),
                  ),
                ),

                // الفرعان الداكن وموضع الأعلى يحافظان على التخطيط المحجوز
                // السابق؛ الكلاسيكي الفاتح السفلي يُرسم فوق المحتوى أدناه.
                if (tabBottom && !glass && !classicLightBottomOverlay)
                  SafeArea(top: false, child: tabBar),
              ],
            ),
            if (classicLightBottomOverlay)
              Align(
                alignment: AlignmentDirectional.bottomCenter,
                child: SafeArea(
                  top: false,
                  minimum: const EdgeInsets.only(bottom: 2),
                  child: tabBar,
                ),
              ),
          ],
        ),
        // الزر العائم — م107: دائرة ShinyFab الخضراء الموحدة، يساراً دائماً.
        // م172 (قرار المالك): سياقيٌّ بالتبويب — «+» في الرئيسية (إدخال
        // اليوم) فقط، «إضافة حجز» دائري في الحجوزات، ولا زر في البقية.
        // م179 — الزر العائم **ظاهر دائماً** (خيار fabVisible أُلغي): يبقى
        // حارس الصلاحية وحده (من لا يملك إضافة السجلات لا يراه).
        floatingActionButton:
            ref.watch(subscriptionReadOnlyProvider) ||
            (active == 'home' && ref.watch(membershipProvider).membership?.isClinicScoped == true) ||
            !(staffU == null || staffCan(staffU, 'records.add'))
            ? null
            : Builder(
                builder: (fabCtx) {
                  // م427 — 🔴 الزر كان ملاصقاً للشريط السفلي (bottom: 6).
                  // نرفعه فوق الشريط بارتفاعه الحقيقي (72) + الهامش السفلي
                  // للجهاز (SafeArea) + فجوة 12 — فلا يلتصق ولا يُغطّى.
                  final bottomGap = tabBottom
                      ? 72 + MediaQuery.of(fabCtx).padding.bottom + 12
                      : 12 + MediaQuery.of(fabCtx).padding.bottom;
                  final Widget? fab = switch (active) {
                    'home' => Padding(
                      padding: EdgeInsets.only(bottom: bottomGap),
                      child: ShinyFab(
                        key: const Key('fab-add'),
                        tooltip: 'زيارة جديدة',
                        // م356 — بتاريخ اليوم المفتوح في دفتر اليوم (إن لم يكن اليوم).
                        onTap: () => openAddRecordSheet(
                          context,
                          initialDate: ledgerOpenDayOrNull(
                            ref.read(ledgerDayProvider),
                          ),
                        ),
                      ),
                    ),
                    'calendar' =>
                      bookingSystemOf(cfg) == 'queue' ||
                              ref.watch(initialDataPendingProvider)
                          ? null
                          : Padding(
                              padding: EdgeInsets.only(bottom: bottomGap),
                              child: ShinyFab(
                                key: const Key('fab-book-appt'),
                                tooltip: 'إضافة حجز',
                                icon: Icons.event_available_rounded,
                                // زر الصدفة للحجز التقليدي فقط؛ نظام الدور
                                // يستخدم زر الإضافة داخل لوحة العيادة.
                                onTap: () {
                                  ref
                                          .read(apptBookDraftProvider.notifier)
                                          .state =
                                      <String, Object?>{};
                                },
                              ),
                            ),
                    _ => null,
                  };
                  if(active=='home'&&fab!=null)return _hideOnScroll(fab);
                  return fab ?? const SizedBox.shrink();
                },
              ),
        floatingActionButtonLocation: FloatingActionButtonLocation.endFloat,
      ),
    );
  }
}

/// Compact leaf Consumer widgets so sync/upload/network ticks never rebuild
/// the entire AppShellScreen tree.
class _LiveNetChip extends ConsumerWidget {
  const _LiveNetChip({this.dotOnly = false, this.fontSize});

  final bool dotOnly;
  final double? fontSize;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final phase = ref.watch(netPhaseProvider);
    return dotOnly
        ? NetChip(phase: phase, dotOnly: true)
        : NetChip(phase: phase, fontSize: fontSize ?? 10);
  }
}

class _PendingXrayBadgeButton extends ConsumerWidget {
  const _PendingXrayBadgeButton({required this.glass});

  final bool glass;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pendingX = ref.watch(xrayAllowedProvider)
        ? ref.watch(pendingXrayUploadsProvider)
        : 0;
    if (pendingX <= 0) return const SizedBox.shrink();
    if (glass) {
      final colors = GlassColors.of(context);
      return IconButton(
        key: const Key('pending-uploads-icon'),
        constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
        tooltip: '$pendingX صور بانتظار الرفع',
        onPressed: () => showPendingUploadsDialog(context),
        icon: Badge(
          label: Text('$pendingX'),
          child: Icon(Icons.cloud_upload_rounded, color: colors.ink, size: 20),
        ),
      );
    }
    return IconButton(
      key: const Key('pending-uploads-icon'),
      tooltip: '$pendingX صور بانتظار الرفع',
      onPressed: () => showPendingUploadsDialog(context),
      icon: Badge(
        label: Text('$pendingX', style: const TextStyle(fontSize: 11)),
        backgroundColor: const Color(0xFFD97706),
        child: const Icon(
          Icons.cloud_upload_rounded,
          color: Color(0xFFFBBF24),
          size: 20,
        ),
      ),
    );
  }
}

class _SyncHeaderButton extends ConsumerWidget {
  const _SyncHeaderButton();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final syncing = ref.watch(syncUiProvider.select((s) => s.syncing));
    return _HdrCircleBtn(
      tooltip: 'مزامنة',
      icon: Icons.sync_rounded,
      spinning: syncing,
      onTap: syncing ? null : () => syncNowWithProbe(context, ref),
    );
  }
}

/// Lets a clinic account open its booking inbox from the shared app header.
/// Phone glass chrome only. The center name/status and every existing header
/// action remain real, with a second wrapping line for the month at large text.
class _GlassShellHeader extends StatelessWidget {
  const _GlassShellHeader({
    required this.centerName,
    required this.month,
    required this.settingsTooltip,
    required this.onSettings,
    required this.onMonth,
  });

  final String centerName;
  final String month;
  final String settingsTooltip;
  final VoidCallback onSettings;
  final VoidCallback onMonth;

  @override
  Widget build(BuildContext context) {
    final colors = GlassColors.of(context);
    return Directionality(
      textDirection: TextDirection.rtl,
      child: SafeArea(
        bottom: false,
        child: GlassPanel(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: SyncNameSwap(
                      name: centerName,
                      maxLines: 2,
                      style: TextStyle(
                        color: colors.ink,
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  const _PendingXrayBadgeButton(glass: true),
                  const _SyncHeaderButton(),
                  const SizedBox(width: 6),
                  _HdrCircleBtn(
                    tooltip: settingsTooltip,
                    icon: Icons.menu_rounded,
                    onTap: onSettings,
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 12,
                children: [
                  const _LiveNetChip(fontSize: 10),
                  TextButton.icon(
                    onPressed: onMonth,
                    style: TextButton.styleFrom(
                      minimumSize: const Size(48, 36),
                      foregroundColor: colors.ink,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                    ),
                    icon: Icon(
                      Icons.calendar_month_rounded,
                      color: colors.brandIcon,
                      size: 18,
                    ),
                    label: Text(
                      month,
                      textDirection: TextDirection.ltr,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One horizontal capsule in its own Scaffold slot. Labels wrap inside their
/// equal-width touch tiles, never move destinations onto a second row or scale
/// down the user's text. The tested phone/text sizes need only 80–92px.
class _GlassTabBar extends StatefulWidget {
  const _GlassTabBar({
    required this.tabs,
    required this.active,
    required this.onSelect,
  });

  final List<ShellTab> tabs;
  final String active;
  final ValueChanged<ShellTab> onSelect;

  @override
  State<_GlassTabBar> createState() => _GlassTabBarState();
}

class _GlassTabBarState extends State<_GlassTabBar> {
  double? _cachedTileWidth;
  TextScaler? _cachedScaler;
  TextStyle? _cachedStyle;
  String? _cachedTabKey;
  double? _cachedLabelHeight;

  double _measureLabelHeight(
    double tileWidth,
    TextScaler scaler,
    TextStyle labelStyle,
  ) {
    final tabKey = widget.tabs.map((t) => '${t.id}:${t.label}').join('|');
    if (_cachedLabelHeight != null &&
        _cachedTileWidth == tileWidth &&
        _cachedScaler == scaler &&
        _cachedStyle == labelStyle &&
        _cachedTabKey == tabKey) {
      return _cachedLabelHeight!;
    }
    var labelHeight = 0.0;
    for (final tab in widget.tabs) {
      final painter = TextPainter(
        text: TextSpan(text: tab.label, style: labelStyle),
        textDirection: TextDirection.rtl,
        textScaler: scaler,
      )..layout(maxWidth: tileWidth - 4);
      if (painter.height > labelHeight) labelHeight = painter.height;
      painter.dispose();
    }
    _cachedTileWidth = tileWidth;
    _cachedScaler = scaler;
    _cachedStyle = labelStyle;
    _cachedTabKey = tabKey;
    _cachedLabelHeight = labelHeight;
    return labelHeight;
  }

  @override
  Widget build(BuildContext context) {
    final tabs = widget.tabs;
    final active = widget.active;
    final onSelect = widget.onSelect;
    final colors = GlassColors.of(context);
    final labelStyle =
        (Theme.of(context).textTheme.bodyMedium ?? const TextStyle()).copyWith(
          color: colors.ink,
          fontSize: 10.5,
          height: 1.15,
          fontWeight: FontWeight.w700,
        );
    final reduceMotion =
        MediaQuery.disableAnimationsOf(context) ||
        MediaQuery.accessibleNavigationOf(context);
    final opaque =
        MediaQuery.highContrastOf(context) ||
        MediaQuery.disableAnimationsOf(context);
    final radius = BorderRadius.circular(28);
    final scaler = MediaQuery.textScalerOf(context);
    final panel = DecoratedBox(
      decoration: BoxDecoration(
        // Only the root nav is more translucent; other GlassPanels stay intact.
        color: opaque ? colors.surface : colors.surface.withValues(alpha: .74),
        borderRadius: radius,
        border: Border.all(color: colors.mut.withValues(alpha: .17)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(6),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final tileWidth = constraints.maxWidth / tabs.length;
            final labelHeight = _measureLabelHeight(
              tileWidth,
              scaler,
              labelStyle,
            );
            // 40px circle + 3px gap + natural scaled label + 4px inner padding.
            // 68px tiles + the panel's 12px padding give an 80px capsule.
            // Let exceptionally large accessibility text grow, never clip it.
            final tileHeight = (47 + labelHeight).clamp(68.0, double.infinity);
            return SizedBox(
              height: tileHeight,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final tab in tabs)
                    Expanded(
                      child: Semantics(
                        button: true,
                        selected: active == tab.id,
                        label: tab.label,
                        onTap: () => onSelect(tab),
                        excludeSemantics: true,
                        child: Tooltip(
                          message: tab.label,
                          child: Material(
                            color: Colors.transparent,
                            child: InkWell(
                              borderRadius: BorderRadius.circular(24),
                              onTap: () => onSelect(tab),
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  minWidth: 48,
                                  minHeight: 48,
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.all(2),
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      AnimatedContainer(
                                        duration: reduceMotion
                                            ? Duration.zero
                                            : const Duration(milliseconds: 180),
                                        width: 40,
                                        height: 40,
                                        decoration: BoxDecoration(
                                          shape: BoxShape.circle,
                                          color: active == tab.id
                                              ? colors.brandIcon
                                              : Colors.transparent,
                                        ),
                                        child: Icon(
                                          tab.id == 'home'
                                              ? Icons.home_outlined
                                              : tab.icon,
                                          size: 23,
                                          color: active == tab.id
                                              ? colors.inkInverse
                                              : colors.ink,
                                        ),
                                      ),
                                      const SizedBox(height: 3),
                                      SizedBox(
                                        height: labelHeight,
                                        child: Text(
                                          tab.label,
                                          textAlign: TextAlign.center,
                                          softWrap: true,
                                          style: labelStyle,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            );
          },
        ),
      ),
    );
    return Directionality(
      textDirection: TextDirection.rtl,
      child: ClipRRect(
        borderRadius: radius,
        child: opaque
            ? panel
            : BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 8, sigmaY: 8),
                child: panel,
              ),
      ),
    );
  }
}

/// شريط التبويبات — التوأم الحرفي لـ nav-wrap/.tab-b في الأصل:
/// شريط **أبيض** بحد شعري أخضر شفاف، أيقونات مخططة (stroke 1.7) من
/// ملفات SVG الأصلية بشفافية 35% لغير النشط؛ والنشط: أيقونة **ذهبية**
/// متوهجة بتكبير 1.14 بحركة نابضة، نص أخضر عريض، و**نقطة ذهبية 4px**
/// أسفل التبويب (لا خط سفلي). شارة المالية 16px حمراء أعلى يمين الأيقونة.
class _ShellTabBar extends ConsumerWidget {
  const _ShellTabBar({this.bottom = false});

  /// وضع «أسفل» يضيف ظل الأصل العلوي (tabbar-bottom).
  final bool bottom;

  // م476 — يتكيّفان مع سطح الشريط: الداكن يستقبل حبراً فاتحاً.
  static Color get _ink72 => BrandColors.darkMode
      ? const Color(0xC9EAF3EE)
      : const Color.fromRGBO(15, 42, 32, .72); // .tab-b
  static Color get _brand => BrandColors.darkMode
      ? const Color(0xFF7FC8A9)
      : const Color(0xFF1B5E47); // .tab-b.on
  static const _gold = Color(0xFFC9A24B);

  static void _selectTab(WidgetRef ref, ShellTab tab) {
    ref.read(membershipProvider.notifier).recompute();
    if (!ref.read(clinicDestinationAllowedProvider(tab.id))) return;
    // م179 — مغادرة المالية تعيد قسمها للخزينة **دائماً**:
    // خيار keepTabState أُلغي نهائياً (قرار المالك)، والسلوك
    // مُثبَّت على ما كان سارياً افتراضياً (إعادة الضبط).
    final leavingFinance =
        ref.read(activeTabProvider) == 'finance' && tab.id != 'finance';
    if (leavingFinance) {
      ref.read(financeSectionProvider.notifier).state = 'menu';
      // توأم onDeactivated في DebtsTab: فلتر عيادة
      // الديون يُصفَّر أيضاً.
      ref.read(debtsClinicFilterProvider.notifier).state = '';
    }
    // ══════════════════════════════════════════════════
    //  م392 — **مغادرةُ السجلات تمسح البحث** (طلبُ المالك:
    //  «بمجرّد الخروج من التبويب يمسح البحث»).
    // ══════════════════════════════════════════════════
    //
    //  والسببُ العمليّ: نصُّ البحث في مزوّدٍ **عامّ** يبقى
    //  بعد مغادرة التبويب، فيعود المستخدمُ فيجد قائمةً
    //  مرشَّحةً برقمٍ نسيَه — ويظنّ أنّ مرضاه اختفوا.
    //  (توأمُ سلوكِ «مغادرةُ المالية تُصفّر قسمَها» أعلاه.)
    if (ref.read(activeTabProvider) == 'clinics' && tab.id != 'clinics') {
      ref.read(patientSearchProvider.notifier).state = '';
    }
    // م461 — تاريخ الدور مؤقتٌ عند تبديل التبويب؛ الرجوع يبدأ دائماً من اليوم.
    if (ref.read(activeTabProvider) == 'calendar' && tab.id != 'calendar') {
      ref.read(queueViewProvider.notifier).setDate(getCurrentDate());
    }
    ref.read(activeTabProvider.notifier).state = tab.id;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final active = ref.watch(activeTabProvider);
    if (GlassColors.active(context)) {
      final staff = ref.watch(currentStaffProvider);
      final tabs = shellTabs
          .where(
            (tab) =>
                shellTabAllowed(staff, tab.id) &&
                ref.watch(clinicDestinationAllowedProvider(tab.id)),
          )
          .toList();
      final selected =
          shellTabAllowed(staff, active) &&
              ref.watch(clinicDestinationAllowedProvider(active))
          ? active
          : 'calendar';
      return _GlassTabBar(
        tabs: tabs,
        active: selected,
        onSelect: (tab) => _selectTab(ref, tab),
      );
    }
    // م398 — الشريط الكلاسيكي الفاتح في الهاتف فقط: كبسولة عائمة ذات
    // مؤشر واحد يتحرك منطقياً مع اتجاه النص. لا يمس هذا فرع الزجاج أو
    // الكلاسيكي الداكن أو موضع «أعلى» الذي يبقى مطابقاً للتخطيط السابق.
    if (bottom && !BrandColors.darkMode) {
      final staff = ref.watch(currentStaffProvider);
      final tabs = shellTabs
          .where(
            (tab) =>
                shellTabAllowed(staff, tab.id) &&
                ref.watch(clinicDestinationAllowedProvider(tab.id)),
          )
          .toList();
      final selected =
          shellTabAllowed(staff, active) &&
              ref.watch(clinicDestinationAllowedProvider(active))
          ? active
          : 'calendar';
      return _ClassicSpringTabBar(
        tabs: tabs,
        active: selected,
        onSelect: (tab) => _selectTab(ref, tab),
      );
    }
    return Container(
      decoration: BoxDecoration(
        // م476 — سطحُ الشريط يتبع الثيم (داكنٌ في الوضع الداكن).
        color: BrandColors.darkMode ? BrandColors.surfaceDark : Colors.white,
        border: bottom
            ? Border(
                top: BorderSide(
                  color: BrandColors.darkMode
                      ? const Color.fromRGBO(255, 255, 255, .08)
                      : const Color.fromRGBO(27, 94, 71, .1),
                ),
              )
            : Border(
                bottom: BorderSide(
                  color: BrandColors.darkMode
                      ? const Color.fromRGBO(255, 255, 255, .08)
                      : const Color.fromRGBO(20, 80, 59, .08),
                ),
              ),
        boxShadow: bottom
            ? const [
                BoxShadow(
                  color: Color.fromRGBO(0, 0, 0, .22),
                  blurRadius: 24,
                  offset: Offset(0, -6),
                ),
              ]
            : null,
      ),
      child: Row(
        children: [
          for (final tab in shellTabs)
            if (shellTabAllowed(ref.watch(currentStaffProvider), tab.id) &&
                ref.watch(clinicDestinationAllowedProvider(tab.id)))
              Expanded(
                child: InkWell(
                  onTap: () => _selectTab(ref, tab),
                  child: _TabItem(tab: tab, active: active == tab.id),
                ),
              ),
        ],
      ),
    );
  }
}

/// م398 — نسخة الهاتف الفاتحة فقط. لا تستخدم هذا المكوّن للزجاج أو الداكن؛
/// لهذين الفرعين مظهرهما وسلوكهما المستقران في [_GlassTabBar] و[_TabItem].
class _ClassicSpringTabBar extends StatelessWidget {
  const _ClassicSpringTabBar({
    required this.tabs,
    required this.active,
    required this.onSelect,
  });

  final List<ShellTab> tabs;
  final String active;
  final ValueChanged<ShellTab> onSelect;

  static const _pillKey = Key('classic-spring-active-pill');
  static const _navKey = Key('classic-spring-nav');
  static const _glassPanelKey = Key('classic-spring-glass-panel');

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final duration = reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 450);
    final selectedIndex = tabs.indexWhere((tab) => tab.id == active);
    // A stale permission state is corrected by the shell; retaining a safe
    // visual fallback also avoids an invalid directional offset for one frame.
    final index = selectedIndex < 0 ? 0 : selectedIndex;
    final highContrast = MediaQuery.highContrastOf(context);
    final opaqueFallback = highContrast || reduceMotion;
    final radius = BorderRadius.circular(30);
    final panel = Container(
      key: _glassPanelKey,
      decoration: BoxDecoration(
        // This layer deliberately stays translucent over the tab page: an
        // opaque fallback is reserved for explicit accessibility requests.
        color: opaqueFallback
            ? Colors.white
            : Colors.white.withValues(alpha: .36),
        borderRadius: radius,
        border: Border.all(
          color: Colors.white.withValues(alpha: opaqueFallback ? .9 : .4),
        ),
        boxShadow: const [
          // Outer lift plus the soft inset-like highlight from the reference.
          BoxShadow(
            color: Color.fromRGBO(10, 48, 36, .14),
            blurRadius: 18,
            offset: Offset(0, 6),
          ),
          BoxShadow(
            color: Color.fromRGBO(255, 255, 255, .35),
            blurRadius: 8,
            offset: Offset(0, -2),
          ),
        ],
      ),
      child: SizedBox(
        height: 72,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final tabWidth = constraints.maxWidth / tabs.length;
            return Stack(
              fit: StackFit.expand,
              children: [
                // One moving active surface — using `start` keeps its target
                // correct for both RTL and LTR without mirroring arithmetic.
                AnimatedPositionedDirectional(
                  key: _pillKey,
                  duration: duration,
                  curve: Curves.easeOutBack,
                  start: tabWidth * index,
                  top: 5,
                  bottom: 5,
                  width: tabWidth,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: const LinearGradient(begin:Alignment.topCenter,end:Alignment.bottomCenter,
                          colors:[Color(0xFFE1F6ED),Color(0xFFCAE9DF)]),
                        borderRadius: BorderRadius.circular(25),
                        border: Border.all(
                          color: const Color(0x22127361),
                        ),
                      ),
                    ),
                  ),
                ),
                Row(
                  children: [
                    for (final tab in tabs)
                      Expanded(
                        child: Semantics(
                          button: true,
                          selected: active == tab.id,
                          label: tab.label,
                          child: InkWell(
                            key: Key('classic-spring-tab-${tab.id}'),
                            onTap: () => onSelect(tab),
                            borderRadius: BorderRadius.circular(25),
                            child: _ClassicSpringTabItem(
                              tab: tab,
                              active: active == tab.id,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            );
          },
        ),
      ),
    );
    return Container(
      key: _navKey,
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 10),
      constraints: const BoxConstraints(minHeight: 72),
      child: RepaintBoundary(
        child: ClipRRect(
          borderRadius: radius,
          child: opaqueFallback
              ? panel
              : BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: 8, sigmaY: 8),
                  child: panel,
                ),
        ),
      ),
    );
  }
}

class _ClassicSpringTabItem extends StatelessWidget {
  const _ClassicSpringTabItem({required this.tab, required this.active});

  final ShellTab tab;
  final bool active;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(minHeight: 48),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 8),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          TabIcon(
            tab.id,
            size: 25,
            color: active ? _ShellTabBar._brand : _ShellTabBar._ink72,
          ),
          const SizedBox(height: 3),
          Text(
            tab.label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12.5,
              height: 1.1,
              fontWeight: active ? FontWeight.w800 : FontWeight.w600,
              color: active ? _ShellTabBar._brand : _ShellTabBar._ink72,
            ),
          ),
        ],
      ),
    ),
  );
}

class _TabItem extends ConsumerWidget {
  const _TabItem({required this.tab, required this.active});

  final ShellTab tab;
  final bool active;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // .tab-b: padding 8px 2px 12px + min-height 72 (منطقة لمس أكبر).
    return Container(
      constraints: const BoxConstraints(minHeight: 72),
      padding: const EdgeInsets.fromLTRB(2, 8, 2, 12),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          // الأيقونة: شفافية .35 لغير النشط، ذهبية متوهجة ×1.14 للنشط
          // (منحنى نابض كالأصل cubic-bezier(0.34,1.56,0.64,1)).
          AnimatedScale(
            scale: active ? 1.14 : 1.0,
            duration: const Duration(milliseconds: 380),
            curve: const Cubic(0.34, 1.56, 0.64, 1),
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Container(
                  decoration: active
                      ? const BoxDecoration(
                          boxShadow: [
                            BoxShadow(
                              color: Color.fromRGBO(201, 162, 75, .4),
                              blurRadius: 8,
                            ),
                          ],
                        )
                      : null,
                  child: AnimatedOpacity(
                    opacity: active ? 1 : .35,
                    duration: const Duration(milliseconds: 220),
                    child: TabIcon(
                      tab.id,
                      size: 28,
                      color: active ? _ShellTabBar._gold : _ShellTabBar._ink72,
                    ),
                  ),
                ),
                // v52 — شارة عدد الديون على تبويب «المالية» أُزيلت
                // نهائياً بطلب المالك (بقيت شارة قسم الديون داخله).
              ],
            ),
          ),
          const SizedBox(height: 3),
          // النص: 14px، أخضر داكن 72% ← أخضر عريض للنشط.
          Text(
            tab.label,
            style: TextStyle(
              fontSize: 13,
              height: 1.1,
              fontWeight: active ? FontWeight.w800 : FontWeight.w600,
              color: active ? _ShellTabBar._brand : _ShellTabBar._ink72,
            ),
          ),
          // النقطة الذهبية 4px — .tab-b::after (بديل الخط السفلي).
          const SizedBox(height: 3),
          AnimatedScale(
            scale: active ? 1 : 0,
            duration: const Duration(milliseconds: 380),
            curve: const Cubic(0.34, 1.56, 0.64, 1),
            child: Container(
              key: active ? Key('tab-dot-${tab.id}') : null,
              width: 4,
              height: 4,
              decoration: const BoxDecoration(
                color: _ShellTabBar._gold,
                shape: BoxShape.circle,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// عُرض إشعار المواعيد لهذا التشغيل؟ (توأم ظهور الإشعار مرة عند الفتح).
bool _apptNotifShownThisRun = false;

@visibleForTesting
void resetApptNotifGuard() => _apptNotifShownThisRun = false;

Future<void> _maybeShowApptNotif(BuildContext context, WidgetRef ref) async {
  if (_apptNotifShownThisRun) return;
  _apptNotifShownThisRun = true;
  final cfg = ref.read(appConfigProvider);
  if (cfg['apptNotif'] == false) return;
  final today = getCurrentDate();
  final t = DateTime.now().add(const Duration(days: 1));
  final tmrw =
      '${t.year.toString().padLeft(4, '0')}-'
      '${t.month.toString().padLeft(2, '0')}-'
      '${t.day.toString().padLeft(2, '0')}';
  // م262/ب-3 — قراءةٌ **مفهرسةٌ بالنطاق** بدل مسحِ كلِّ المواعيد.
  //
  // كان هذا المسارُ يقرأ جدولَ المواعيد **كاملاً في كلِّ إقلاع** ليعرض
  // تذكيرَ اليوم والغد — أي مسحٌ ينمو بلا سقفٍ لأجل نافذةِ يومين.
  // و`getByDateRange` يستعمل الفهرسَ القائم على `date` فيقرأ اليومين
  // وحدَهما. والنطاقُ مغلقٌ من الطرفين ⇒ اليومُ والغدُ داخلَه.
  final appts = ref
      .read(reposProvider)
      .appointments
      .getByDateRange(today, tmrw)
      .cast<Map<String, Object?>>();
  List<Map<String, Object?>> forDay(String d) => [
    for (final a in appts)
      if (a['date'] == d && a['status'] != 'cancelled') a,
  ]..sort((a, b) => '${a['time'] ?? ''}'.compareTo('${b['time'] ?? ''}'));
  final todayAppts = forDay(today);
  final tmrwAppts = forDay(tmrw);
  if (todayAppts.isEmpty && tmrwAppts.isEmpty) return;
  if (!context.mounted) return;

  Widget section(String title, Color color, List<Map<String, Object?>> list) =>
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 8, bottom: 4),
            child: Text(
              '$title (${list.length})',
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w800,
                color: color,
              ),
            ),
          ),
          for (final a in list)
            Container(
              margin: const EdgeInsets.symmetric(vertical: 2),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: BrandColors.surface2,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: BrandColors.line),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${a['name'] ?? '—'}',
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        if ('${a['service'] ?? ''}'.isNotEmpty)
                          Text(
                            '${a['service']}',
                            style: TextStyle(
                              fontSize: 11,
                              color: BrandColors.mut2,
                            ),
                          ),
                      ],
                    ),
                  ),
                  Text(
                    jsTruthy(a['time']) ? to12h('${a['time']}') : '—',
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      color: BrandColors.goldDark,
                    ),
                  ),
                ],
              ),
            ),
        ],
      );

  await showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      key: const Key('appt-notif-dialog'),
      title: const Row(
        children: [
          Icon(
            Icons.notifications_rounded,
            size: 18,
            color: BrandColors.goldDark,
          ),
          SizedBox(width: 6),
          Text('المواعيد القادمة', style: TextStyle(fontSize: 15)),
        ],
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (todayAppts.isNotEmpty)
              section('مواعيد اليوم', const Color(0xFFF59E0B), todayAppts),
            if (tmrwAppts.isNotEmpty)
              section('مواعيد الغد', const Color(0xFF15604A), tmrwAppts),
          ],
        ),
      ),
      actions: [
        FilledButton(
          key: const Key('appt-notif-ok'),
          onPressed: () => Navigator.pop(context),
          child: const Text('حسناً'),
        ),
      ],
    ),
  );
}

/// زر الهيدر الدائري — التوأم الحرفي لـ .brand-hdr-btn: قرص 44×44
/// بخلفية بيضاء 8% وحد ذهبي 20% وأيقونة ذهبية فاتحة.
class _HdrCircleBtn extends StatelessWidget {
  const _HdrCircleBtn({
    required this.tooltip,
    required this.icon,
    required this.onTap,
    this.spinning = false,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback? onTap;
  final bool spinning;

  @override
  Widget build(BuildContext context) {
    final glass = GlassColors.active(context);
    final colors = GlassColors.of(context);
    final reduceMotion =
        glass &&
        (MediaQuery.disableAnimationsOf(context) ||
            MediaQuery.accessibleNavigationOf(context));
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.white.withValues(alpha: .08),
        shape: CircleBorder(
          side: BorderSide(
            color: glass ? colors.line : const Color.fromRGBO(201, 162, 75, .2),
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: SizedBox(
            // م431 — أصغر وأعصى (قرار المالك): 48/44 ← 40/38.
            width: glass ? 40 : 38,
            height: glass ? 40 : 38,
            child: spinning && !reduceMotion
                ? Center(
                    child: SizedBox(
                      width: 15,
                      height: 15,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: glass ? colors.ink : BrandColors.goldLight,
                      ),
                    ),
                  )
                : Icon(
                    icon,
                    size: 18,
                    color: glass ? colors.ink : BrandColors.goldLight,
                  ),
          ),
        ),
      ),
    );
  }
}

/// نقش الهيدر — التوأم الحرفي لـ .brand-header-pattern: بلاطات 60×60
/// من معيّنين متداخلين ودائرة بخطوط ذهبية رفيعة بشفافية 6%.
class _HeaderPatternPainter extends CustomPainter {
  const _HeaderPatternPainter();

  @override
  void paint(Canvas canvas, Size size) {
    const tile = 60.0;
    final gold = const Color(0xFFC9A24B).withValues(alpha: .06);
    final p1 = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = .5
      ..color = gold;
    final p2 = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = .3
      ..color = gold;
    for (var x = 0.0; x < size.width; x += tile) {
      for (var y = 0.0; y < size.height; y += tile) {
        final c = Offset(x + tile / 2, y + tile / 2);
        // معيّن خارجي 30-60-30 (M30 0L60 30L30 60L0 30Z).
        final outer = Path()
          ..moveTo(c.dx, y)
          ..lineTo(x + tile, c.dy)
          ..lineTo(c.dx, y + tile)
          ..lineTo(x, c.dy)
          ..close();
        canvas.drawPath(outer, p1);
        // معيّن داخلي (M30 10L50 30L30 50L10 30Z).
        final inner = Path()
          ..moveTo(c.dx, y + 10)
          ..lineTo(x + tile - 10, c.dy)
          ..lineTo(c.dx, y + tile - 10)
          ..lineTo(x + 10, c.dy)
          ..close();
        canvas.drawPath(inner, p2);
        // دائرة مركزية r=8.
        canvas.drawCircle(c, 8, p2);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _HeaderPatternPainter oldDelegate) => false;
}

/// توهج الورق — التوأم الحرفي لخلفية body: تدرجان شعاعيان خافتان
/// (أخضر العلامة 4% قرب أعلى البداية وذهبي 3% قرب أسفل النهاية).
class _PaperGlowPainter extends CustomPainter {
  const _PaperGlowPainter();

  @override
  void paint(Canvas canvas, Size size) {
    // ellipse 60% 40% at 15% 15% — rgba(27,94,71,.04)
    final r1 = Rect.fromCenter(
      center: Offset(size.width * .85, size.height * .15), // RTL: 15% من اليمين
      width: size.width * 1.2,
      height: size.height * .8,
    );
    canvas.drawOval(
      r1,
      Paint()
        ..shader = RadialGradient(
          colors: [
            const Color.fromRGBO(27, 94, 71, .04),
            const Color.fromRGBO(27, 94, 71, 0),
          ],
          stops: const [0, .7],
        ).createShader(r1),
    );
    // ellipse 50% 50% at 85% 85% — rgba(201,162,75,.03)
    final r2 = Rect.fromCenter(
      center: Offset(size.width * .15, size.height * .85),
      width: size.width,
      height: size.height,
    );
    canvas.drawOval(
      r2,
      Paint()
        ..shader = RadialGradient(
          colors: [
            const Color.fromRGBO(201, 162, 75, .03),
            const Color.fromRGBO(201, 162, 75, 0),
          ],
          stops: const [0, .7],
        ).createShader(r2),
    );
  }

  @override
  bool shouldRepaint(covariant _PaperGlowPainter oldDelegate) => false;
}

/// م78 — شريط «الوضع المحلي»: أخطر عطل صامت في التطبيق.
///
///  العلة
///  ─────
///  `transportProvider` يُرجع خادماً وهمياً في الذاكرة كلما كان
///  `cloudConfigProvider == null` — أي حين يُبنى التطبيق بلا أسرار سحابية
///  أو يُحذف ملف الإعداد. والتطبيق حينها **يعمل بلا خلل ظاهر**: تُحفظ
///  الزيارات، وتُطبع التقارير، ولا تظهر رسالة خطأ واحدة.
///
///  لكن **لا شيء يغادر الجهاز**. لا مزامنة مع جهاز آخر، ولا نسخة على
///  الخادم. وشاشة الحالة تقول «آخر مزامنة ناجحة: —» وهي عبارة لا يميّز
///  المستخدم فيها بين «لم تبدأ بعد» و«لا سحابة أصلاً».
///
///  فقد تعمل عيادة **شهوراً** ظانّةً أن بياناتها محفوظة، ثم يسقط اللوح
///  فتضيع سنوات من السجلات. وهذا أسوأ من عطل ظاهر بمراتب: العطل الظاهر
///  يُصلَح في يومه.
///
///  التصميم
///  ───────
///  شريط دائم — لا إشعار يُغلَق ولا حوار يُتجاوَز. الحالة **مستمرة** لا
///  حدث، فيجب أن يكون التذكير مستمراً مثلها. ويختفي وحده لحظة ضبط السحابة.
class LocalModeBanner extends ConsumerWidget {
  const LocalModeBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(cloudConfigProvider) != null) return const SizedBox.shrink();

    return Material(
      color: const Color(0xFF8A1C1C),
      child: InkWell(
        onTap: () => showDialog<void>(
          context: context,
          builder: (_) => AlertDialog(
            title: const Text('وضع محلي — لا مزامنة'),
            content: const Text(
              'هذا الجهاز لا يرسل بياناته إلى السحابة ولا يستقبل منها.\n\n'
              '• لا تظهر بياناته على أي جهاز آخر.\n'
              '• لا توجد نسخة خارج هذا الجهاز — فقدانه فقدانٌ لكل السجلات.\n\n'
              'اضبط الاتصال السحابي، أو خذ نسخة احتياطية يدوية بانتظام.',
              style: TextStyle(height: 1.6),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('فهمت'),
              ),
            ],
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(
                Icons.cloud_off_rounded,
                size: 15,
                color: Colors.white,
              ),
              const SizedBox(width: 7),
              const Flexible(
                child: Text(
                  'وضع محلي — لا مزامنة ولا نسخة خارج هذا الجهاز',
                  key: Key('local-mode-banner'),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              const Icon(
                Icons.info_outline_rounded,
                size: 13,
                color: Colors.white70,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
