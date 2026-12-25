/// ============================================================================
///  صدفة سطح المكتب — DesktopShell: الهيدر + الشريط الجانبي + مساحة العمل
/// ============================================================================
///
///  تُعرض بدل تخطيط الهاتف حين [isDesktopUi] (البوابة داخل AppShellScreen
///  بعد بوابة الدخول وكل مستمعي الإقلاع — فسلوكيات التشغيل واحدة للنسختين
///  حرفياً: الهجرات، المزامنة التلقائية، تذكير المواعيد، نبضة «زيارة جديدة»).
///
///  الشريط الجانبي (قرار المالك):
///  - ثابت على اليمين (أول أبناء Row في RTL)، ظاهر دائماً.
///  - Collapse/Expand بزرٍّ يُحفظ محلياً.
///  - أيقونات مع أسماء + اختصارات لوحة المفاتيح Ctrl+1..8.
///  - الترتيب الجديد: الرئيسية، السجلات، المالية، الخزينة، الديون،
///    المصروفات، إضافي، الحجوزات — الخزينة والديون رُفعتا من داخل
///    «المالية» والمصروفات من «إضافي» إلى تبويبات مباشرة بنفس صلاحيات
///    الموظفين المفصلة (financeSectionAllowed توأمها هنا).
///
///  لا Navigation دولاب هنا: تبديل التبويب يبدّل المحتوى فقط
///  (desktopTabProvider) — لا صفحات تُفتح ولا حالة تُفقد.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';

import '../../app/providers.dart';
import '../shell/sync_name_swap.dart' show SyncNameSwap;
import '../../core/theme/app_theme.dart';
import '../../core/display_prefs.dart' show applyDisplayPrefs;
import '../../core/utils/js_compat.dart' show getCurrentDate;
import '../records/add_record_screen.dart' show openAddRecordSheet;
import '../records/ledger_day.dart'
    show ledgerDayProvider, ledgerOpenDayOrNull, viewDayProvider, ymdOf;
import 'desktop_prefs.dart' show desktopPrefsProvider, saveDesktopPref;
import 'widgets/add_record_dock.dart'
    show
        AddRecordDockRequest,
        AddRecordSidePanel,
        addRecordDockPosProvider,
        addRecordDockProvider,
        addRecordPanelWidth;
import '../settings/settings_screen.dart';
import '../settings/account_section.dart' show ClinicMemberAccountScreen;
import '../settings/settings_access.dart'
    show SettingsDestination, resolveSettingsDestination;
import '../shell/app_shell.dart' show LocalModeBanner;
import '../shell/bootstrap_banner.dart' show BootstrapBanner;
import '../shell/subscription_banner.dart' show SubscriptionBanner;
import '../staff/staff_account_screen.dart' show StaffAccountScreen;
import '../staff/staff_gate.dart' show gateStaff;
import '../staff/staff_session.dart'
    show currentStaffProvider, staffCan, staffIsAdmin;
import '../xrays/pending_uploads_dialog.dart';
import '../../data/license/license_state.dart' show xrayAllowedProvider;
import 'desktop_prefs.dart';
import 'security/temp_cleaner.dart' show sweepEphemeral;
import 'widgets/desktop_dialogs.dart';
import 'screens/additional_desktop.dart';
import 'screens/appointments_desktop.dart';
import 'screens/debts_desktop.dart';
import 'screens/expenses_desktop.dart';
import 'screens/finance_desktop.dart';
import 'screens/home_desktop.dart';
import 'screens/queue_desktop.dart';
import '../queue/queue_screen.dart' show queueViewProvider;
import '../notifications/booking_alerts_route.dart' show BookingAlertsRoute;
import '../notifications/clinic_delivery_acker.dart' show clinicDeliveryAckerProvider;
import 'screens/records_desktop.dart';
import 'screens/treasury_desktop.dart';
import '../shell/net_chip.dart' show NetChip, syncNowWithProbe;

/// م340 — مفتاحا رسمٍ لقراءة موضع اللوح الفعليِّ داخل مساحة العمل عند أوّل
/// سحبٍ من الموضع الافتراضيّ (المُرسى بـ`bottom` لا بـ`top`).
final GlobalKey _workspaceKey = GlobalKey(debugLabel: 'desk-workspace');
final GlobalKey _dockPanelKey = GlobalKey(debugLabel: 'desk-dock-panel');

/// الزاويةُ العليا اليسرى لصندوق [child] بإحداثيات [ancestor] — أو null إن
/// لم يُرسم أحدُهما بعد (فيسقط المستدعي إلى تقديرٍ محافظ).
Offset? _boxTopLeftIn(GlobalKey child, GlobalKey ancestor) {
  final c = child.currentContext?.findRenderObject();
  final a = ancestor.currentContext?.findRenderObject();
  if (c is! RenderBox || a is! RenderBox || !c.hasSize || !a.hasSize) {
    return null;
  }
  return c.localToGlobal(Offset.zero, ancestor: a);
}

// ── التبويبات ───────────────────────────────────────────────────────────────

class DesktopTab {
  const DesktopTab(this.id, this.label, this.icon);
  final String id;
  final String label;
  final IconData icon;
}

/// الترتيب الجديد المعتمد (قرار المالك).
const desktopTabs = <DesktopTab>[
  DesktopTab('home', 'الرئيسية', Icons.space_dashboard_rounded),
  DesktopTab('clinics', 'السجلات', Icons.folder_shared_rounded),
  DesktopTab('finance', 'المالية', Icons.account_balance_wallet_rounded),
  DesktopTab('treasury', 'الخزينة', Icons.account_balance_rounded),
  DesktopTab('debts', 'الديون', Icons.request_quote_rounded),
  DesktopTab('expenses', 'المصروفات', Icons.receipt_long_rounded),
  DesktopTab('extra', 'إضافي', Icons.widgets_rounded),
  DesktopTab('calendar', 'الحجوزات', Icons.event_note_rounded),
];

/// التبويب النشط في نسخة الكمبيوتر — مستقل عن تبويب الهاتف كي لا تتسرب
/// معرفات لا يعرفها الهاتف (treasury/debts/expenses) إلى حالته.
final desktopTabProvider = StateProvider<String>((ref) => 'home');

/// أهلية تبويبات سطح المكتب — توأم shellTabAllowed للهاتف مع تفصيل
/// financeSectionAllowed للأقسام المرفوعة (الإرث القديم «عرض المالية»
/// يفتح الخزينة والديون كما يفعل داخل تبويب المالية في الهاتف).
bool desktopTabAllowed(Map<String, Object?>? u, String id) {
  if (u == null || staffIsAdmin(u)) return true;
  final legacy = staffCan(u, 'finance.view');
  return switch (id) {
    'clinics' => staffCan(u, 'patients.view'),
    'finance' =>
      staffCan(u, 'profits.view') || staffCan(u, 'statement.view') || legacy,
    'treasury' => staffCan(u, 'treasury.view') || legacy,
    'debts' =>
      staffCan(u, 'debts.pay') || staffCan(u, 'debts.manage') || legacy,
    'expenses' => staffCan(u, 'expenses.add') || staffCan(u, 'expenses.delete'),
    'extra' =>
      staffCan(u, 'labs.view') ||
          staffCan(u, 'expenses.add') ||
          staffCan(u, 'expenses.delete'),
    _ => true,
  };
}

// ── الصدفة ──────────────────────────────────────────────────────────────────

class DesktopShell extends ConsumerWidget {
  const DesktopShell({super.key});

  Future<void> _pickMonth(BuildContext context, WidgetRef ref) async {
    final current = ref.read(selectedMonthProvider);
    final parts = current.split('-');
    final initial = DateTime(int.parse(parts[0]), int.parse(parts[1]), 1);
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(2020),
      lastDate: DateTime(2035),
      helpText: 'اختر الشهر',
    );
    if (picked != null) {
      // م432 — يكتب يومَ العرض الموحّد (viewDayProvider) لا الشهرَ وحدَه —
      // فيتبعه الدفترُ والماليةُ والمصروفاتُ والمختبراتُ معاً.
      ref.read(viewDayProvider.notifier).state = ymdOf(picked);
      // بند 5 — توأمُ الهاتف: دفترُ اليومِ (زياراتُه وزرُّ +) يتبع يومَ
      // الهيدرِ المختارَ أيضاً.
      ref.read(ledgerDayProvider.notifier).state = ymdOf(picked);
    }
  }

  void _newVisit(BuildContext context, WidgetRef ref) {
    if (!ref.read(clinicMutationAllowedProvider)) return;
    // م356 — زرُّ +/Ctrl+N يفتح بتاريخ اليوم المفتوح في دفتر اليوم.
    openAddRecordSheet(
      context,
      initialDate: ledgerOpenDayOrNull(ref.read(ledgerDayProvider)),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final staffU = ref.watch(currentStaffProvider);
    var active = ref.watch(desktopTabProvider);
    if (!desktopTabAllowed(staffU, active) ||
        !ref.watch(clinicDestinationAllowedProvider(active))) {
      active = ref.watch(membershipProvider).membership?.isClinicScoped == true
          ? 'calendar'
          : 'home';
    }
    final cfg = ref.watch(appConfigProvider);
    // م461 — منسقات الوقت/الأرقام المركزية تُضبط في سطح المكتب كما الهاتف.
    applyDisplayPrefs(cfg);
    // لوح «زيارة جديدة» الجانبي (م146) — null = مغلق. حين يُفتح يطفو فوق
    // مساحة العمل من حافة البداية (يمين RTL) بظلٍّ بلا حاجزٍ معتم.
    final dock = ref.watch(addRecordDockProvider);

    final body = switch (active) {
      'home' => const DesktopHomeScreen(),
      'clinics' => const DesktopRecordsScreen(),
      'finance' => const DesktopFinanceScreen(),
      'treasury' => const DesktopTreasuryScreen(),
      'debts' => const DesktopDebtsScreen(),
      'expenses' => const DesktopExpensesScreen(),
      'extra' => const DesktopAdditionalScreen(),
      _ =>
        cfg['bookingSystem'] == 'queue'
            ? const DesktopQueueScreen()
            : const DesktopAppointmentsScreen(),
    };

    final visibleTabs = [
      for (final t in desktopTabs)
        if (desktopTabAllowed(staffU, t.id) &&
            ref.watch(clinicDestinationAllowedProvider(t.id)))
          t,
    ];
    final canScan = visibleTabs.any((t) => t.id == 'clinics');
    void selectDesktopTab(String id) {
      ref.read(membershipProvider.notifier).recompute();
      if (!ref.read(clinicDestinationAllowedProvider(id))) return;
      if (ref.read(desktopTabProvider) == 'calendar' && id != 'calendar') {
        ref.read(queueViewProvider.notifier).setDate(getCurrentDate());
      }
      ref.read(desktopTabProvider.notifier).state = id;
    }

    void prepareBarcodeScan() {
      if (!canScan) return;
      selectDesktopTab('clinics');
      ref.read(desktopBarcodeFocusRequestProvider.notifier).state++;
    }

    const digitKeys = [
      LogicalKeyboardKey.digit1,
      LogicalKeyboardKey.digit2,
      LogicalKeyboardKey.digit3,
      LogicalKeyboardKey.digit4,
      LogicalKeyboardKey.digit5,
      LogicalKeyboardKey.digit6,
      LogicalKeyboardKey.digit7,
      LogicalKeyboardKey.digit8,
      LogicalKeyboardKey.digit9,
    ];
    return CallbackShortcuts(
      bindings: {
        // Ctrl+1..8 — التنقل بين التبويبات الظاهرة بترتيبها.
        for (var i = 0; i < visibleTabs.length && i < digitKeys.length; i++)
          SingleActivator(digitKeys[i], control: true): () =>
              selectDesktopTab(visibleTabs[i].id),
        // Ctrl+Shift+B — تحضير قارئ USB-HID في حقل السجلات فقط.
        if (canScan)
          const SingleActivator(
            LogicalKeyboardKey.keyB,
            control: true,
            shift: true,
          ): prepareBarcodeScan,
        // Ctrl+N — زيارة جديدة.
        const SingleActivator(LogicalKeyboardKey.keyN, control: true): () =>
            _newVisit(context, ref),
        // Esc — إغلاق لوح «زيارة جديدة» المرسى حين يكون مفتوحاً.
        if (dock != null)
          const SingleActivator(LogicalKeyboardKey.escape): () =>
              ref.read(addRecordDockProvider.notifier).state = null,
      },
      child: FocusScope(
        autofocus: true,
        child: Scaffold(
          body: Column(
            children: [
              // كنّاس دورة الحياة — ينظّف المؤقتات/الصادرات عند إغلاق
              // النافذة (قرار المالك §خامساً «تنظيف الموارد عند الإغلاق»).
              const _LifecycleSweeper(),
              _DesktopHeader(onPickMonth: () => _pickMonth(context, ref)),
              const LocalModeBanner(),
              // م371 — نفسُ شريط الاشتراك بعينه (ودجةٌ واحدةٌ للمنصّتين).
              const SubscriptionBanner(),
              const BootstrapBanner(),
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // ── الشريط الجانبي — أول أبناء Row = يمين RTL ──
                    _DesktopSidebar(
                      tabs: visibleTabs,
                      active: active,
                      onSelectTab: selectDesktopTab,
                      onBarcodeScan: prepareBarcodeScan,
                      onNewVisit:
                          (staffU == null || staffCan(staffU, 'records.add'))
                          ? () => _newVisit(context, ref)
                          : null,
                    ),
                    Container(
                      width: 1,
                      color: const Color.fromRGBO(20, 80, 59, .08),
                    ),
                    // ── مساحة العمل — كامل العرض المتبقي ──
                    // م146: لوح «زيارة جديدة» الجانبي يطفو فوقها (Stack)
                    // بظلٍّ بلا حاجز — الجدول يبقى مرئياً، واللوح يرسو على
                    // حافة البداية (يمين RTL) ملاصقاً للشريط الجانبي
                    // بارتفاع مساحة العمل كاملاً.
                    Expanded(
                      // م167/ج — اللوح قابل للسحب من رأسه: موضعه الحر في
                      // مزوّدٍ (يُحفظ في تفضيلات الجهاز) بقصٍّ ذكي يمنع
                      // خروجه؛ null = المرسى الافتراضي (بداية RTL).
                      child: LayoutBuilder(
                        builder: (ctx, cons) {
                          final panelW = addRecordPanelWidth(
                            MediaQuery.sizeOf(ctx),
                          ).clamp(0.0, (cons.maxWidth - 24).clamp(0.0, double.infinity));
                          // الموضع المحفوظ من جلسات سابقة (dock.pos = "x,y").
                          Offset? savedPos() {
                            final raw =
                                '${ref.read(desktopPrefsProvider)['dock.pos'] ?? ''}';
                            final parts = raw.split(',');
                            if (parts.length != 2) return null;
                            final x = double.tryParse(parts[0]);
                            final y = double.tryParse(parts[1]);
                            return (x == null || y == null)
                                ? null
                                : Offset(x, y);
                          }

                          // م340 — 🔴 الموضعُ الافتراضيُّ **أسفلَ الوسط** لا أعلى الحافّة.
                          //
                          // كان المرساةُ `Offset(maxWidth - panelW - 10, 10)`: أعلى
                          // طرفِ المساحة — فيغطّي رأسَ دفتر اليوم حيث تظهر
                          // الزياراتُ الأحدث، وهي بالضبط ما يريد المالكُ قراءتَه
                          // أثناء الإدخال («بحيث عند الإضافة يستطيع قراءة الأسماء
                          // المضافة حديثاً»).
                          //
                          // وارتفاعُ اللوح متغيّرٌ (AnimatedSize يعانق المحتوى)،
                          // فلا يُحسب `top` مسبقاً: بلا موضعٍ حيٍّ ولا محفوظٍ يُرسى
                          // بـ`bottom` مباشرةً، وعند أوّل سحبٍ يُقرأ موضعُه الفعليُّ
                          // من صندوق الرسم فيتحوّل إلى إحداثياتٍ مطلقة — فيبقى
                          // السحبُ والحفظُ كما كانا حرفاً.
                          Offset clampPos(Offset p) => Offset(
                            p.dx.clamp(
                              80.0 - panelW,
                              (cons.maxWidth - 80).clamp(0.0, 1e6),
                            ),
                            p.dy.clamp(
                              0.0,
                              (cons.maxHeight - 60).clamp(0.0, 1e6),
                            ),
                          );
                          final live = ref.watch(addRecordDockPosProvider);
                          final pos = live ?? savedPos();
                          final clamped = pos == null ? null : clampPos(pos);
                          final centeredLeft = ((cons.maxWidth - panelW) / 2)
                              .clamp(0.0, 1e6);

                          Widget panelOf(
                            AddRecordDockRequest req, {
                            required bool fromBottom,
                          }) => ConstrainedBox(
                            // Use the actual workspace below app banners.
                            constraints: BoxConstraints(
                              maxWidth: panelW,
                              maxHeight: (cons.maxHeight - 24).clamp(
                                0.0,
                                double.infinity,
                              ),
                            ),
                            child: AddRecordSidePanel(
                              key: _dockPanelKey,
                              request: req,
                              growFromBottom: fromBottom,
                              onDrag: (delta) {
                                final cur =
                                    ref.read(addRecordDockPosProvider) ??
                                    clamped ??
                                    _boxTopLeftIn(
                                      _dockPanelKey,
                                      _workspaceKey,
                                    ) ??
                                    Offset(centeredLeft, cons.maxHeight - 60);
                                ref
                                    .read(addRecordDockPosProvider.notifier)
                                    .state = clampPos(
                                  cur + delta,
                                );
                              },
                              onDragEnd: () {
                                final p = ref.read(addRecordDockPosProvider);
                                if (p == null) {
                                  return; // لم يُسحب — يبقى افتراضياً
                                }
                                saveDesktopPref(
                                  ref,
                                  'dock.pos',
                                  '${p.dx.round()},${p.dy.round()}',
                                  immediate: true,
                                );
                              },
                            ),
                          );

                          return Stack(
                            key: _workspaceKey,
                            children: [
                              Positioned.fill(
                                child: Container(
                                  key: const Key('desk-workspace'),
                                  color: BrandColors.paper,
                                  child: body,
                                ),
                              ),
                              if (dock != null && clamped == null)
                                Positioned(
                                  left: centeredLeft,
                                  bottom: 12,
                                  child: panelOf(dock, fromBottom: true),
                                ),
                              if (dock != null && clamped != null)
                                Positioned(
                                  left: clamped.dx,
                                  top: clamped.dy,
                                  child: panelOf(dock, fromBottom: false),
                                ),
                            ],
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ── الهيدر المكتبي — توأم هيدر العلامة بارتفاع مضغوط ───────────────────────

/// كنّاس المؤقتات عند إغلاق النافذة — ودجةٌ عديمة الأثر البصري تراقب دورة
/// حياة التطبيق: عند `detached`/`hidden` (إغلاق نافذة سطح المكتب برشاقة)
/// تكنس المؤقتات والصادرات. أفضل جهد؛ كنسُ الإقلاع يغطي الإغلاق المفاجئ.
class _LifecycleSweeper extends ConsumerStatefulWidget {
  const _LifecycleSweeper();

  @override
  ConsumerState<_LifecycleSweeper> createState() => _LifecycleSweeperState();
}

class _LifecycleSweeperState extends ConsumerState<_LifecycleSweeper>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.detached ||
        state == AppLifecycleState.hidden) {
      final dir = ref.read(dbDirProvider);
      // م200 — **تصغيرُ النافذة على ويندوز يُطلق `hidden`** لا الإغلاق.
      // فكنسُ `exports` هنا كان يمحو أي PDF حُفظ قبل قليل بلا أن يفهم
      // المستخدم لماذا اختفى — وهو أحدُ أوجه «الطباعة لا تعمل». الصادرات
      // تُكنس عند الإغلاق الفعلي (`detached`) وفي الإقلاع، لا عند التصغير؛
      // والمؤقتات الأخرى تُكنس كما كانت.
      final closing = state == AppLifecycleState.detached;
      // لا ننتظر (النافذة تُغلق) — أفضل جهد صامت.
      sweepEphemeral(dir, removeExports: closing).catchError((_) => 0);
    } else if (state == AppLifecycleState.resumed) {
      // م-إصلاح (فورية المزامنة) — عودة تركيز النافذة تركل دورة سحب فورية
      // فيرى الطبيب تعديلات الهاتف حال التفاته للكمبيوتر بلا انتظار سحب
      // الخمول. kickPresenceSync تحترم شروط الدخول/السحابة/التلقائية
      // بنفسها فلا تعمل في الوضع المحلي.
      kickPresenceSync(ref);
    }
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

class _DesktopHeader extends ConsumerWidget {
  const _DesktopHeader({required this.onPickMonth});
  final VoidCallback onPickMonth;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final staffU = ref.watch(currentStaffProvider);
    final settingsAuth = ref.watch(authProvider);
    final settingsDestination = resolveSettingsDestination(
      cloudConfigured: ref.watch(cloudConfigProvider) != null,
      signedIn: settingsAuth is SignedIn,
      membership: ref.watch(membershipProvider).membership,
      staffSession: staffU != null,
      staffAdmin: staffIsAdmin(staffU),
    );
    final centerName = ref.watch(centerNameProvider);
    final month = ref.watch(selectedMonthProvider);
    final syncUi = ref.watch(syncUiProvider);
    final phase = ref.watch(netPhaseProvider); // م208 — الطورُ الثلاثي
    // م352 — تختفي شارةُ الرفع المعلّق كلياً حين تُوقَف الأشعةُ للحساب.
    final pendingX = ref.watch(xrayAllowedProvider)
        ? ref.watch(pendingXrayUploadsProvider)
        : 0;
    final isClinicAccount =
        ref.watch(membershipProvider).membership?.isClinicScoped == true;
    ref.watch(clinicDeliveryAckerProvider);
    final bookingAlertsRepository = ref.watch(bookingAlertsRepositoryProvider);
    final bookingAuth = ref.watch(authProvider);
    final bookingUserId = bookingAuth is SignedIn ? bookingAuth.user.uid : null;
    final bookingEpoch = ref.watch(membershipProvider).membership?.epoch;

    return Container(
      decoration: const BoxDecoration(gradient: BrandColors.brandGradient),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          // Keep progress in the existing name slot, as on the phone. A
          // detached overlay under the sync button escaped the header's text
          // style and bounds; long center names also need a finite width.
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                SyncNameSwap(
                  name: centerName,
                  style: const TextStyle(
                    color: BrandColors.goldLight,
                    fontWeight: FontWeight.w800,
                    fontSize: 15,
                  ),
                ),
                const SizedBox(height: 2),
                NetChip(phase: phase, fontSize: 10),
              ],
            ),
          ),
          const Spacer(),
          if (isClinicAccount && bookingAlertsRepository != null)
            IconButton(
              tooltip: 'تنبيهات الحجوزات',
              icon: const Icon(
                Icons.notifications_active_outlined,
                color: Color(0xFFFBBF24),
              ),
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => BookingAlertsRoute(
                    repository: bookingAlertsRepository,
                    userId: bookingUserId,
                    epoch: bookingEpoch,
                  ),
                ),
              ),
            ),
          if (pendingX > 0) ...[
            IconButton(
              key: const Key('desk-pending-uploads'),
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
            ),
            const SizedBox(width: 4),
          ],
          _HdrBtn(
            tooltip: 'مزامنة',
            icon: Icons.sync_rounded,
            spinning: syncUi.syncing,
            onTap: syncUi.syncing ? null : () => syncNowWithProbe(context, ref),
          ),
          const SizedBox(width: 6),
          // شريحة الشهر.
          InkWell(
            key: const Key('desk-month-chip'),
            onTap: () {
              if (!gateStaff(context, 'months.nav')) return;
              onPickMonth();
            },
            borderRadius: BorderRadius.circular(14),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: .10),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: const Color.fromRGBO(201, 162, 75, .28),
                ),
              ),
              child: Row(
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
          const SizedBox(width: 6),
          // شريحة الحساب/الإعدادات.
          InkWell(
            key: const Key('desk-account-chip'),
            borderRadius: BorderRadius.circular(12),
            onTap: () {
              showDesktopPanel<void>(
                context,
                title: switch (settingsDestination) {
                  SettingsDestination.owner => 'الإعدادات',
                  SettingsDestination.account => 'إعدادات الحساب',
                  SettingsDestination.staffAccount => 'حساب الموظف',
                },
                builder: (_) => ClipRect(
                  child: Navigator(
                    onGenerateRoute: (s) => MaterialPageRoute(
                      settings: s,
                      builder: (_) => switch (settingsDestination) {
                        SettingsDestination.owner => const SettingsScreen(),
                        SettingsDestination.account =>
                          const ClinicMemberAccountScreen(),
                        SettingsDestination.staffAccount =>
                          const StaffAccountScreen(),
                      },
                    ),
                  ),
                ),
              );
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: .10),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: const Color.fromRGBO(201, 162, 75, .28),
                ),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.settings_rounded,
                    size: 18,
                    color: BrandColors.goldLight,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    switch (settingsDestination) {
                      SettingsDestination.owner => 'الإعدادات',
                      SettingsDestination.account => 'إعدادات الحساب',
                      SettingsDestination.staffAccount =>
                        '${staffU?['displayName'] ?? staffU?['username'] ?? 'حساب'}',
                    },
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: BrandColors.goldLight,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _HdrBtn extends StatelessWidget {
  const _HdrBtn({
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
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.white.withValues(alpha: .08),
        shape: const CircleBorder(
          side: BorderSide(color: Color.fromRGBO(201, 162, 75, .2)),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: SizedBox(
            width: 36,
            height: 36,
            child: spinning
                ? const Center(
                    child: SizedBox(
                      width: 15,
                      height: 15,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: BrandColors.goldLight,
                      ),
                    ),
                  )
                : Icon(icon, size: 18, color: BrandColors.goldLight),
          ),
        ),
      ),
    );
  }
}

// ── الشريط الجانبي ──────────────────────────────────────────────────────────

class _DesktopSidebar extends ConsumerWidget {
  const _DesktopSidebar({
    required this.tabs,
    required this.active,
    required this.onSelectTab,
    required this.onBarcodeScan,
    this.onNewVisit,
  });

  final List<DesktopTab> tabs;
  final String active;
  final ValueChanged<String> onSelectTab;
  final VoidCallback onBarcodeScan;
  final VoidCallback? onNewVisit;

  static const _gold = Color(0xFFC9A24B);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final prefs = ref.watch(desktopPrefsProvider);
    final target = prefs['sidebarCollapsed'] == true;
    final w = target ? 64.0 : 212.0;

    return AnimatedContainer(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      width: w,
      color: BrandColors.surface,
      // قرار «مطوي/ممدود» من العرض **اللحظي** أثناء الحركة لا من الهدف —
      // فلا تظهر التسميات قبل اتساع المساحة (كانت تفيض أثناء التمدد).
      child: LayoutBuilder(
        builder: (context, box) => _sidebarBody(
          context,
          ref,
          collapsed: box.maxWidth < 120,
          maxWidth: box.maxWidth,
        ),
      ),
    );
  }

  Widget _sidebarBody(
    BuildContext context,
    WidgetRef ref, {
    required bool collapsed,
    required double maxWidth,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // زر «زيارة جديدة» الأول — CTA زمردي فاخر بحد ذهبي وشارة «+».
        if (onNewVisit != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 12, 10, 6),
            child: Tooltip(
              message: 'زيارة جديدة (Ctrl+N)',
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(14),
                  boxShadow: const [
                    BoxShadow(
                      color: Color.fromRGBO(14, 77, 56, .24),
                      blurRadius: 12,
                      offset: Offset(0, 4),
                    ),
                  ],
                ),
                child: Material(
                  borderRadius: BorderRadius.circular(14),
                  clipBehavior: Clip.antiAlias,
                  color: Colors.transparent,
                  child: Ink(
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                        colors: [Color(0xFF15694E), Color(0xFF0E4D38)],
                        begin: Alignment.topRight,
                        end: Alignment.bottomLeft,
                      ),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: const Color.fromRGBO(201, 162, 75, .55),
                        width: 1.1,
                      ),
                    ),
                    child: InkWell(
                      key: const Key('desk-new-visit'),
                      onTap: onNewVisit,
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: collapsed ? 0 : 10,
                          vertical: 10,
                        ),
                        child: Row(
                          mainAxisSize: collapsed
                              ? MainAxisSize.min
                              : MainAxisSize.max,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Container(
                              width: 24,
                              height: 24,
                              decoration: BoxDecoration(
                                color: const Color.fromRGBO(217, 180, 92, .22),
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: const Color.fromRGBO(
                                    217,
                                    180,
                                    92,
                                    .45,
                                  ),
                                  width: .8,
                                ),
                              ),
                              child: const Icon(
                                Icons.add_rounded,
                                size: 17,
                                color: BrandColors.goldLight,
                              ),
                            ),
                            if (!collapsed) ...[
                              const SizedBox(width: 7),
                              Expanded(
                                child: Align(
                                  alignment: AlignmentDirectional.centerStart,
                                  child: FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: const Text(
                                      'زيارة جديدة',
                                      maxLines: 1,
                                      softWrap: false,
                                      style: TextStyle(
                                        color: Colors.white,
                                        fontSize: 13,
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              if (maxWidth >= 185) ...[
                                const SizedBox(width: 4),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 5,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.white.withValues(alpha: .12),
                                    borderRadius: BorderRadius.circular(6),
                                    border: Border.all(
                                      color: const Color.fromRGBO(
                                        217,
                                        180,
                                        92,
                                        .30,
                                      ),
                                      width: .7,
                                    ),
                                  ),
                                  child: Text(
                                    'Ctrl+N',
                                    style: TextStyle(
                                      color: Colors.white.withValues(
                                        alpha: .78,
                                      ),
                                      fontSize: 9.5,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        const SizedBox(height: 4),
        // التبويبات.
        Expanded(
          child: ListView(
            padding: const EdgeInsets.symmetric(vertical: 4),
            children: [
              for (var i = 0; i < tabs.length; i++) ...[
                _SidebarItem(
                  tab: tabs[i],
                  active: active == tabs[i].id,
                  collapsed: collapsed,
                  shortcutHint: i < 9 ? 'Ctrl+${i + 1}' : null,
                  onTap: () => onSelectTab(tabs[i].id),
                ),
                // USB-HID يكتب الرمز في حقل السجلات ويرسل Enter؛ لا
                // مستمع لوحة مفاتيح عام قد يلوّث نموذجاً مالياً مفتوحاً.
                if (tabs[i].id == 'clinics')
                  _SidebarItem(
                    tab: const DesktopTab(
                      'scan-usb',
                      'قارئ الباركود',
                      Icons.qr_code_scanner_rounded,
                    ),
                    active: false,
                    collapsed: collapsed,
                    shortcutHint: 'Ctrl+Shift+B',
                    onTap: onBarcodeScan,
                  ),
              ],
            ],
          ),
        ),
        Divider(height: 1, color: BrandColors.line),
        // زر الطي.
        InkWell(
          key: const Key('desk-sidebar-collapse'),
          onTap: () => saveDesktopPref(
            ref,
            'sidebarCollapsed',
            ref.read(desktopPrefsProvider)['sidebarCollapsed'] != true,
            immediate: true,
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  collapsed
                      ? Icons.keyboard_double_arrow_right_rounded
                      : Icons.keyboard_double_arrow_left_rounded,
                  size: 18,
                  color: BrandColors.mut2,
                ),
                if (!collapsed) ...[
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      'طي الشريط',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11.5, color: BrandColors.mut2),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _SidebarItem extends StatefulWidget {
  const _SidebarItem({
    required this.tab,
    required this.active,
    required this.collapsed,
    required this.onTap,
    this.shortcutHint,
  });

  final DesktopTab tab;
  final bool active;
  final bool collapsed;
  final VoidCallback onTap;
  final String? shortcutHint;

  @override
  State<_SidebarItem> createState() => _SidebarItemState();
}

class _SidebarItemState extends State<_SidebarItem> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final active = widget.active;
    final item = MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: InkWell(
        key: Key('desk-tab-${widget.tab.id}'),
        onTap: widget.onTap,
        child: Container(
          height: 44,
          margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          padding: EdgeInsets.symmetric(horizontal: widget.collapsed ? 0 : 10),
          decoration: BoxDecoration(
            color: active
                ? BrandColors.brand.withValues(alpha: .08)
                : _hover
                ? BrandColors.brand.withValues(alpha: .04)
                : null,
            borderRadius: BorderRadius.circular(10),
            border: active
                ? Border(
                    right: BorderSide(color: _DesktopSidebar._gold, width: 3),
                  )
                : null,
          ),
          child: Row(
            mainAxisAlignment: widget.collapsed
                ? MainAxisAlignment.center
                : MainAxisAlignment.start,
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
                child: Icon(
                  widget.tab.icon,
                  size: 21,
                  color: active ? _DesktopSidebar._gold : BrandColors.mut,
                ),
              ),
              if (!widget.collapsed) ...[
                const SizedBox(width: 9),
                Expanded(
                  child: Text(
                    widget.tab.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: active ? FontWeight.w800 : FontWeight.w600,
                      color: active ? BrandColors.brandText : BrandColors.mut,
                    ),
                  ),
                ),
                if (_hover && widget.shortcutHint != null)
                  Text(
                    widget.shortcutHint!,
                    textDirection: TextDirection.ltr,
                    style: TextStyle(fontSize: 9.5, color: BrandColors.faint),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
    return widget.collapsed
        ? Tooltip(
            message:
                '${widget.tab.label}${widget.shortcutHint == null ? '' : '  (${widget.shortcutHint})'}',
            child: item,
          )
        : item;
  }
}
