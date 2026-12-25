/// ============================================================================
///  شاشة السجلات — نسخة سطح المكتب: Master/Detail
/// ============================================================================
///
///  (قرار المالك): تخطيط منقسم دائم — القائمة على اليمين (RTL) دائمة
///  الظهور مع بحث وفلتر عيادة، والتفاصيل على اليسار تعرض ملف المريض
///  الكامل عند الاختيار دون فتح صفحة جديدة. يستهلك DesktopSplitView
///  وDetailHost من split_view.dart لتوحيد النمط مع بقية الشاشات.
///
///  م(تكافؤ الهاتف): هذه الشاشة توأمُ ثلاثية الهاتف (بوابة العيادات +
///  مرضى العيادة في patients_tab.dart): بطاقات عيادات مكتبية أنيقة
///  بإحصاءات الشهر المختار، ومسار البحث/الفرز/الفلاتر الموحد عبر دوال
///  patients_logic.dart حرفياً (filterClinicPatients + clinicPatients)،
///  وبطاقات مرضى بهوية الهاتف (اسم/زيارات/تاريخ/مبلغ، مع وسم المؤرشف)،
///  وقائمة سياق كاملة بصلاحيات الهاتف نفسها وتحديد جماعي بشريط أرشفة.
///  المسح بالباركود يفتح ملفاً دقيق الهوية في اللوح الأيسر لا صفحة جديدة.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show Clipboard, ClipboardData, LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';

import '../../../app/providers.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/search/normalize.dart' show isPhoneLikeQuery;
import '../../patients/archive_store.dart' show PatientArchiveStore;
import '../../patients/clinic_scope.dart' show medicalScopedKey;
import '../../patients/file_code_scan.dart'
    show handleFileCodeSubmit, kFileCodeSearchHint;
import '../../patients/patient_profile_target.dart'
    show
        PatientProfileTarget,
        resolvePatientProfileTarget,
        patientProfileForTarget;
import '../../finance/money_tables.dart' show patientsPageEnabledProvider;
import '../../patients/patients_logic.dart'
    show
        ClinicCard,
        ClinicPatientRow,
        PatientAgg,
        clinicSortLabels,
        CascadeResult,
        editPatientCascadeDetailed,
        filterClinicPatients,
        IdentityIndex,
        rowMatchesIdentity;
import '../../patients/patients_tab.dart'
    show
        addVisitDraftProvider,
        clinicCardsKeyOf,
        clinicCardsProvider,
        clinicQueryTopRowsProvider,
        clinicRowsProvider,
        clinicsPageKeyOf,
        clinicsPageRowsProvider,
        homeJumpProvider,
        kClinicPageSize,
        patientsRevProvider,
        patientRenameSource,
        triHistoryCandidates;
import '../../patients/patient_scope_rows.dart' show patientScopedRows;
import '../../patients/scoped_list_rows.dart' show useScopedClinicQuery;
import '../../../data/search/patient_search_session.dart'
    show PatientSearchSession;
import '../../patients/unified_search_section.dart'
    show UnifiedSearchServerSection, createAppPatientSearchSession, thinDirectoryAvailable, explicitOwnerClinicDirectoryMode, explicitOwnerDirectoryClinics;
import '../../appointments/owner_clinic_read_preview.dart';
import '../../patients/patient_search_scope.dart'
    show PatientSearchScopeSnapshot, readPatientSearchScope;
import '../../staff/staff_session.dart' show currentStaffProvider;
import '../../staff/staff_clinics.dart' show staffClinicsOf;
import '../../appointments/appointments_tab.dart' show apptBookDraftProvider;
import '../../appointments/appt_lifecycle.dart' show kNoClinic;
import '../../patients/quick_visit_sheet.dart' show showQuickVisitSheet;
import '../../finance/analyses_registry.dart' show AnalysesRegistryCard;
import '../../print/treatment_tables.dart' show formatNumber;
// م168 — مدخل السجل يظهر بالتفعيل أو بوجود تاريخٍ ظاهر (قبل الإيقاف).
import '../../settings/analyses3.dart' show triHasVisibleHistory;
// م170 — بطاقات العيادات المؤرشفة (عرض تاريخي).
import '../../staff/staff_gate.dart' show gateStaff, staffAllowed;
import '../desktop_prefs.dart' show desktopPrefsProvider, saveDesktopPref;
import '../desktop_shell.dart' show desktopTabProvider;
import '../widgets/context_menu.dart' show CtxItem, ContextMenuRegion;
import '../widgets/split_view.dart' show DesktopSplitView, DetailHost;
import '../widgets/scanner_diagnostic_dialog.dart'
    show showDesktopScannerDiagnostic;
import '../../../core/widgets/app_toast.dart' show showAppToast;
import '../../../widgets/app_skeleton.dart'
    show AppSkeleton, AppSkeletonGate, AppSkeletonVariant;

// ── ثوابت الحجم ─────────────────────────────────────────────────────────────

/// ارتفاع بطاقة المريض المكتبية — ثابت لأداء ListView.builder ويوازي
/// بطاقة الهاتف: أفاتار واسم وزيارات/تاريخ ومبلغ بوضوح داخل حد مستدير.
const _kItemHeight = 88.0;

/// زر قارئ USB في الشريط الجانبي يطلب تركيز حقل الرقم فقط؛ لا يعترض
/// لوحة المفاتيح من نوافذ أخرى ولا يفتح صفحة إضافية.
final desktopBarcodeFocusRequestProvider = StateProvider<int>((ref) => 0);

/// طلبٌ مؤقت لفتح ملفٍ دقيق الهوية في اللوح اليساري من قائمة سياق موعد.
final desktopPatientOpenRequestProvider = StateProvider<Map<String, Object?>?>(
  (ref) => null,
);

/// مفتاح حفظ حالة طيّ شريط العيادات (توأم `split.<id>` — محلي للجهاز).
const _kClinicStripExpandedKey = 'records.clinicStrip.expanded';

// ============================================================================
//  الشاشة الرئيسية
// ============================================================================

class DesktopRecordsScreen extends ConsumerStatefulWidget {
  const DesktopRecordsScreen({super.key});

  @override
  ConsumerState<DesktopRecordsScreen> createState() =>
      _DesktopRecordsScreenState();
}

class _DesktopRecordsScreenState extends ConsumerState<DesktopRecordsScreen> {
  // ── حالة البحث والفلاتر ──────────────────────────────────────────────────

  /// نص البحث الفوري (اسم أو هاتف).
  final _searchCtl = TextEditingController();

  /// م263/ج-3 — مهلةُ بحثٍ في **توأم المكتب** (§17-٣: الحلُّ يُنسخ لا
  /// يُعاد اكتشافُه — نفسُ نمط م261/م262).
  ///
  /// بعد تذكير الصفوف (ج-1) لم تعد الضغطةُ تبني الصفوف، لكنها ما زالت
  /// تُعيد الفلترةَ والفرزَ وبناءَ الجدول. والمهلةُ تجمع الحروفَ في عملٍ
  /// واحد.
  Timer? _searchDebounce;

  /// نصُّ البحث **المُطبَّق** بعد المهلة — لا محتوى الحقل لحظةَ الكتابة.
  String _query = '';

  static const _searchDebounceMs = 280;

  /// البحث الموحّد — **توأمُ الهاتف حرفياً** (الجلسةُ نفسُها والودجةُ نفسُها):
  /// نتائجُ الخادم تُلحَق بذيل القائمة الواحدة، مقصورةً على العيادة المفتوحة
  /// إن وُجدت. حلّت محلَّ البحث الباردِ القديم (م474) الذي لا يُسأل إلا عند
  /// الغياب المحليّ التامّ ويبتلع الأخطاء.
  late final PatientSearchSession _session;

  // Thin identity search cannot certify activity, archive or financial facts.
  // Those explicitly selected tools retain the existing local rich-card path.
  bool get _richLocalOnly =>
      (_phoneMode && !isPhoneLikeQuery(_searchCtl.text)) ||
      _debtOnly ||
      _showArchived ||
      _sortBy != 'activity';

  bool get _sparseMode => ref.read(syncContextProvider).sparseReplication || ref.read(multiClinicOwnerReadOnlyPreviewProvider);
  bool get _exactDebtBrowse => ref.read(syncContextProvider).sparseReplication && _debtOnly &&
      _searchCtl.text.trim().isEmpty && !_showArchived && !_selectMode &&
      _sortBy == 'activity' && thinDirectoryAvailable(ref);
  bool get _unsupportedSparseFilter => _sparseMode && !_exactDebtBrowse &&
      (_richLocalOnly || _selectMode);

  bool get _thinDirectory => _searchCtl.text.trim().isEmpty &&
      (!explicitOwnerClinicDirectoryMode(ref) ||
        explicitOwnerDirectoryClinics(ref).contains(_clinicFilter)) &&
      (!_richLocalOnly || _exactDebtBrowse) && !_selectMode && thinDirectoryAvailable(ref);

  bool get _canonicalSearch => _thinDirectory ||
      _searchCtl.text.trim().isNotEmpty && !_richLocalOnly;

  Object get _searchFilterKey =>
      (_clinicFilter, _phoneMode, _sortBy, _debtOnly, _showArchived);

  PatientSearchScopeSnapshot _liveScope() {
    final repos = ref.read(reposProvider);
    final ctx = ref.read(syncContextProvider);
    final membership = ref.read(membershipProvider);
    return readPatientSearchScope(
      repos,
      contextIdentity: ctx,
      accountEpoch: ref.read(accountEpochProvider),
      contextValid:
          !ctx.isStaleEpoch &&
          identical(ctx.repos, repos) &&
          identical(ctx.db, repos.db),
      membership: membership.membership,
      membershipRevoked: membership.revoked,
      lastRenewedAt: membership.lastRenewedAt,
      staffClinics: staffClinicsOf(ref.read(currentStaffProvider)),
      now: ref.read(membershipClockProvider)(),
    );
  }

  void _changeSearchView(VoidCallback change) {
    setState(() {
      change();
      _keyboardIndex = null;
      _resetPage();
    });
    _session.refreshScope();
  }

  void _onSearchChanged() {
    // Immediately retire legacy keyboard indices, even before the rich-query
    // debounce. Refining the master never clears an already opened detail.
    setState(() => _keyboardIndex = null);
    _session.setQuery(_searchCtl.text);
    _searchDebounce?.cancel();
    _searchDebounce = Timer(
      const Duration(milliseconds: _searchDebounceMs),
      () {
        if (!mounted) return;
        setState(() {
          _query = _searchCtl.text;
          _keyboardIndex = null;
        });
      },
    );
  }

  /// نتيجةٌ خادميةٌ جُلب ملفُّها: تُختار في اللوح الأيسر بالهوية الدقيقة
  /// (نفسُ مسار الباركود) — لا صفحةٌ جديدة.
  void _openServerHit(String id, String name, String clinic) {
    final scope = _liveScope();
    if (!scope.isValid) return;
    var clinicalClinic = _clinicFilter ?? clinic;
    if (clinicalClinic.isEmpty || !scope.permitsClinic(clinicalClinic)) {
      // A shared registry row may have an out-of-permit home clinic. Resolve
      // its linked clinical context instead of rejecting its metadata by home.
      try {
        clinicalClinic =
            ref
                .read(reposProvider)
                .patientReads
                .firstProfileClinic(patientId: id, rawAlias: id) ??
            '';
      } on StateError {
        return;
      }
    }
    if (clinicalClinic.isEmpty || !scope.permitsClinic(clinicalClinic)) return;
    _selectScannedPatient(<String, Object?>{
      'id': id,
      'name': name,
      'clinic': clinicalClinic,
    }, const <ClinicPatientRow>[]);
  }

  /// Select a proven server identity without requiring a local registry row.
  /// The profile host verifies the exact ID before displaying remote details.
  void _openThinTarget(PatientProfileTarget target) {
    final scope = _liveScope();
    if (!scope.isValid || !scope.permitsClinic(target.clinic) ||
        (_clinicFilter != null && _clinicFilter != target.clinic) ||
        target.patientId.trim().isEmpty) {
      return;
    }
    setState(() {
      _selectedAgg = PatientAgg(target.name, target.clinic, '', '');
      _thinSelectionScope = scope;
      _selectedTarget = target;
      _selectedPatientId = target.patientId;
      _selectedAutoPrint = false;
      _analysesOpen = false;
      _keyboardIndex = null;
    });
    // Keep the master result page and scroll position. Viewing a hit should
    // neither hydrate storage nor trigger another directory/search request.
  }

  final _searchFocus = FocusNode();
  int _lastBarcodeFocusRequest = 0;
  Map<String, Object?>? _lastPatientOpenRequest;

  /// العيادة المختارة للفلترة — null = بوابة العيادات أو بحث عام.
  String? _clinicFilter;

  /// بوابة السجلات تبدأ ببطاقات العيادات كما على الهاتف. «كل المرضى»
  /// يعيد القائمة العامة لمن يحتاجها، دون حذف أي مسار سابق.
  bool _showAllPatients = false;

  /// وضع بحث الهاتف بالأرقام (مبدّل — توأم phoneMode في الهاتف).
  bool _phoneMode = false;

  /// نمط الفرز — أحد مفاتيح clinicSortLabels (الافتراضي الأحدث نشاطاً).
  String _sortBy = 'activity';

  /// م64 — فلتر «عليه دين/متبقٍ فقط».
  bool _debtOnly = false;

  /// م75 — إظهار المؤرشفين في القائمة والبحث (مخفيون افتراضياً).
  bool _showArchived = false;

  // ── حالة التحديد الجماعي (م75) ────────────────────────────────────────────

  /// وضع التحديد المتعدد.
  bool _selectMode = false;

  /// مفاتيح (اسم|عيادة) المحدَّدين.
  final Set<String> _selected = {};

  // ── حالة الاختيار (Master/Detail) ────────────────────────────────────────

  /// المريض المختار حالياً (null = لم يختر بعد).
  PatientAgg? _selectedAgg;
  PatientProfileTarget? _selectedTarget;
  PatientSearchScopeSnapshot? _thinSelectionScope;

  /// م410 — معرّف صف المريض الدقيق الذي أنتج اختيار القائمة.
  String _selectedPatientId = '';

  /// م155 — سجل التحاليل الثلاثية مفتوحاً في اللوح التفصيلي (يستبعد
  /// اختيار مريض والعكس — لوحٌ واحد لعرضٍ واحد).
  bool _analysesOpen = false;

  /// م(طباعة) — عند فتح الملف من فعل «طباعة ملف المريض» نُمرر autoPrint.
  bool _selectedAutoPrint = false;

  // ── حالة لوحة المفاتيح لأسهم التنقل ─────────────────────────────────────

  /// فهرس البند المحدد لوحياً (عبر أسهم ↑/↓) — null = لا تحديد لوحي.
  int? _keyboardIndex;
  PatientSearchScopeSnapshot? _lastViewScope;

  // ── م317/ي-8ج — نموُّ الصفحة بالتمرير على المكتب ─────────────────────────
  //
  // نفسُ سلوكِ الهاتف (م315): الحدُّ يكبر ولا يصغر ما دامت الشاشةُ مفتوحةً،
  // فما ظهر لا يختفي تحت مؤشّرِ المالك.

  final _listCtl = ScrollController();

  /// سقفُ **الأسماء** المطلوبةُ الآن (لا البطاقات — م298).
  int _pageOffset = 0;

  /// أسماءُ النطاقِ كلِّه — للعرض ولمعرفةِ متى نقف. `null` خارجَ الترقيم.
  int? _totalNames;

  /// هل بقيت صفحاتٌ؟ يُحدَّث في البناء ويقرؤه مستمعُ التمرير.
  bool _hasMore = false;

  void _onListScroll() {
    if (!_listCtl.hasClients) return;
    final pos = _listCtl.position;
    if (_canonicalSearch) {
      _session.loadMoreNearEnd(pos.extentAfter);
      return;
    }
    if (!_hasMore || pos.pixels < pos.maxScrollExtent - 600) return;
    setState(() => _pageOffset += kClinicPageSize);
  }

  /// تبديلُ الفلاتر أو العيادةِ يعيد الصفحةَ إلى أوّلها — وإلا حُمل نطاقٌ
  /// جديدٌ بحدٍّ ورثَه عن نطاقٍ آخر.
  void _resetPage() => _pageOffset = 0;

  /// تجاوزٌ محليٌّ لحالة طيّ شريط العيادات — null = اتبع المحفوظ (توأم نمط
  /// split_view: التجاوز المحلي يتقدّم على القرص كي يبين الأثر فوراً بلا
  /// وميض، والافتراضي المطويّ حين لا محفوظ ولا تجاوز).
  bool? _clinicStripExpanded;

  @override
  void initState() {
    super.initState();
    _session = createAppPatientSearchSession(
      ref,
      clinicFilter: () => _clinicFilter,
      directoryEnabled: () => (!_richLocalOnly || _exactDebtBrowse) && !_selectMode,
      exactDebtDirectory: () => _exactDebtBrowse,
      suppressLocalSearch: () => _unsupportedSparseFilter,
      localOnly: () => (_richLocalOnly && !_exactDebtBrowse) || _unsupportedSparseFilter,
      filterKey: () => _searchFilterKey,
    );
    _listCtl.addListener(_onListScroll);
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _session.dispose();
    _listCtl.dispose();
    _searchCtl.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  // ── مخزن الأرشفة ──────────────────────────────────────────────────────────

  PatientArchiveStore get _archive =>
      PatientArchiveStore(ref.read(reposProvider).settings);

  /// مفتاح المريض المعزول بالعيادة (م35) — نفس مفتاح بقية بياناته.
  /// م189 — مفتاح الصفّ **بالهوية** (اسم|عيادة|هاتف): كان بلا هاتف فكان
  /// النقر على أحد السميَّين يحدّد الآخر معه ويؤرشفهما معاً (بلاغ المالك).
  String _pkey(ClinicPatientRow p) =>
      medicalScopedKey(p.agg.name, p.agg.clinic, p.agg.phone);

  // ── بناء قائمة المرضى المفلترة ───────────────────────────────────────────

  /// يبني صفوف المرضى بعد تطبيق فلتر العيادة والبحث والفرز والفلاتر —
  /// عبر مسار الهاتف نفسه (clinicPatients + filterClinicPatients) حرفياً،
  /// موحّداً فرعَ العيادة الواحدة وفرعَ «كل العيادات» بالدالة ذاتها.
  List<ClinicPatientRow> _buildRows(WidgetRef ref) {
    final clinics = ref.watch(clinicsProvider);
    final permits = _liveScope();
    if (_lastViewScope != permits) {
      _lastViewScope = permits;
      _keyboardIndex = null;
    }
    if (!permits.isValid) return const [];

    // م35 — العيادات المشمولة: المختارة وحدها أو كلها عند «كل العيادات».
    // م263/ج-1 — من المصدر المذكَّر نفسِه الذي يستعمله الهاتف (§17-٣):
    // صفرُ بناءٍ لكلِّ إعادةِ رسم. والعائلةُ بمفتاح العيادة، فتُذكَّر كلُّ
    // عيادةٍ على حدة ولا يُعاد بناءُ الجميع عند تبديل الفلتر.
    final scope = [
      for (final c in _clinicFilter != null ? [_clinicFilter!] : clinics)
        if (permits.permitsClinic(c)) c,
    ];

    // م317/ي-8ج — **والمكتبُ يُرقَّم أيضاً** (قاعدةُ المنصّتين).
    //
    // وبنفسِ شروطِ الهاتف حرفياً — وهي شرطُ تكافؤٍ لا تحفّظ: الفرزُ
    // الافتراضيُّ وحدَه (بقيةُ المفاتيح غيرُ مفتاحِ الصفحة، و«الإجمالي»
    // **مالٌ** فلا يُرقَّم أبداً) · وبلا بحثٍ (البحثُ يمشي على القائمة
    // فيختفي مطابقٌ صامتاً) · وبلا فلترِ دَينٍ ولا مؤرشفين (كلاهما يقع
    // **بعد** البناء فيُنقص مرضى).
    //
    // 🔴 والاختيارُ **هنا في الشاشة** لا في مزوّدٍ وسيطٍ يمرّر — درسُ م303.
    final canPage =
        ref.watch(patientsPageEnabledProvider) &&
        _sortBy == 'activity' &&
        _query.trim().isEmpty &&
        !_phoneMode &&
        !_debtOnly &&
        !_showArchived;

    final List<ClinicPatientRow> rows;
    if (canPage) {
      // م447 — صفحات مستقلة متذكرة: 20→40 يحسب صفحة 20 فقط، لا يعيد
      // دمج/تجميع أول 40 في إطار واحد.
      final pages = <({List<ClinicPatientRow> rows, int totalNames})>[
        for (var offset = 0; offset <= _pageOffset; offset += kClinicPageSize)
          ref.watch(
            clinicsPageRowsProvider((
              clinicsJoined: clinicsPageKeyOf(scope),
              offset: offset,
              limit: kClinicPageSize,
            )),
          ),
      ];
      rows = [for (final p in pages) ...p.rows];
      _totalNames = pages.isEmpty ? 0 : pages.last.totalNames;
      _hasMore = _pageOffset + kClinicPageSize < (_totalNames ?? 0);
    } else {
      // م472/P1-القائمة — البحثُ المقصورُ لكلِّ عيادةٍ في النطاق (انظر
      // clinicQueryRowsProvider)؛ والباقي كما كان حرفياً.
      final scopedQuery = useScopedClinicQuery(
        query: _query,
        phoneMode: _phoneMode,
        flagEnabled: ref.watch(patientsPageEnabledProvider),
      );
      rows = <ClinicPatientRow>[
        for (final c in scope)
          if (scopedQuery)
            ...ref.watch(
              clinicQueryTopRowsProvider((
                clinic: c,
                query: _query,
                debtOnly: _debtOnly,
                showArchived: _showArchived,
              )),
            )
          else
            ...ref.watch(clinicRowsProvider(c)),
      ];
      _totalNames = null;
      _hasMore = false;
    }

    // نفس دالة الهاتف: بحث ضبابي/هاتف أولاً، وإلا الفرز المختار، مع
    // فلتري الدين والمؤرشفين. عند «كل العيادات» نحافظ على ترتيب الدمج
    // ثم نُعيد الفرز الموحد فوق المجموع (فالنتيجة مرتبة كصفٍّ واحد).
    return filterClinicPatients(
      rows,
      query: _query,
      phoneMode: _phoneMode,
      sortBy: _sortBy,
      debtOnly: _debtOnly, // م64
      showArchived: _showArchived, // م75
    );
  }

  // ── الاختيار ─────────────────────────────────────────────────────────────

  /// يختار مريضاً ويعرض ملفه في القسم الأيسر دون فتح صفحة.
  /// [autoPrint] — يفتح الطباعة مباشرة في اللوح التفصيلي (فعل «طباعة الملف»).
  void _select(PatientAgg agg, {bool autoPrint = false}) {
    if (!_liveScope().permitsClinic(agg.clinic)) return;
    final target = resolvePatientProfileTarget(
      ref.read(reposProvider),
      name: agg.name,
      phone: agg.phone,
      clinic: agg.clinic,
      identity: agg.identity,
      autoPrint: autoPrint,
    );
    if (target == null) {
      _snack('تعذّر تحديد الملف بدقة — استخدم البحث بالهاتف أو رقم الملف');
      return;
    }
    if (!_liveScope().permitsClinic(target.clinic)) return;
    setState(() {
      _selectedAgg = agg;
      _thinSelectionScope = null;
      _selectedTarget = target;
      _selectedPatientId = target.patientId;
      _selectedAutoPrint = autoPrint;
      _analysesOpen = false; // م155 — اختيار مريض يغلق سجل التحاليل.
      _keyboardIndex = null; // إعادة تعيين التحديد اللوحي
    });
  }

  /// الباركود/قائمة الموعد يمران بهوية صف المرضى الدقيقة؛ لا نختار ملفاً
  /// بالاسم وحده، ونعرض النتيجة في اللوحة اليسرى بدلاً من دفع صفحة جديدة.
  void _selectScannedPatient(
    Map<String, Object?> row,
    List<ClinicPatientRow> visible,
  ) {
    final name = '${row['name'] ?? ''}'.trim();
    if (name.isEmpty) return;
    final phone = '${row['phone'] ?? ''}'.trim();
    final clinic = '${row['clinic'] ?? row['clinic_id'] ?? ''}'.trim();
    final identity = '${row['identity'] ?? ''}'.trim();
    final target = resolvePatientProfileTarget(
      ref.read(reposProvider),
      name: name,
      patientId: '${row['id'] ?? row['patient_id'] ?? ''}'.trim(),
      phone: phone,
      clinic: clinic,
      identity: identity,
    );
    if (target == null) {
      showAppToast(
        context,
        'لم أستطع تحديد ملف «$name» بهوية فريدة — ابحث بالاسم أو الهاتف',
      );
      return;
    }
    if (!_liveScope().permitsClinic(target.clinic)) return;
    final resolvedPhone = target.phone;
    final resolvedIdentity = target.identity;
    final matching = [
      for (final p in visible)
        if (p.agg.name == name &&
            (target.clinic.isEmpty || p.agg.clinic == target.clinic) &&
            (resolvedPhone.isEmpty || p.agg.phone == resolvedPhone))
          p,
    ];
    final agg = matching.length == 1
        ? matching.single.agg
        : (PatientAgg(name, target.clinic, resolvedIdentity, resolvedPhone)
            ..noteRawPhone(resolvedPhone));
    final clinics = ref.read(clinicsProvider);
    setState(() {
      _selectedAgg = agg;
      _thinSelectionScope = null;
      _selectedTarget = target;
      _selectedPatientId = target.patientId;
      _selectedAutoPrint = false;
      _analysesOpen = false;
      _selectMode = false;
      _selected.clear();
      _keyboardIndex = null;
      if (clinic.isNotEmpty && clinics.contains(clinic)) {
        _clinicFilter = clinic;
        _showAllPatients = false;
      }
      _searchCtl.clear();
      _query = '';
    });
    _searchDebounce?.cancel();
    _session.setQuery('');
    _session.refreshScope();
  }

  /// م155 — فتح سجل التحاليل الثلاثية في اللوح التفصيلي.
  void _openAnalyses() {
    setState(() {
      _analysesOpen = true;
      _thinSelectionScope = null;
      _selectedAgg = null;
      _selectedTarget = null;
      _selectedPatientId = '';
      _keyboardIndex = null;
    });
  }

  // ── التحديد الجماعي (م75) ────────────────────────────────────────────────

  void _exitSelect() => setState(() {
    _selectMode = false;
    _selected.clear();
  });

  void _toggleSelect(ClinicPatientRow p) => setState(() {
    final k = _pkey(p);
    if (!_selected.remove(k)) _selected.add(k);
    if (_selected.isEmpty) _selectMode = false;
  });

  void _enterSelect(ClinicPatientRow p) => setState(() {
    _selectMode = true;
    _selected
      ..clear()
      ..add(_pkey(p));
  });

  void _snack(String msg) => showAppToast(context, msg);

  // ── أفعال الصف (توأم لوحة إجراءات الهاتف) ─────────────────────────────────

  /// زيارة سريعة جديدة — ورقة الزيارة السريعة نفسها (م58 حرفياً).
  void _addVisit(ClinicPatientRow p) {
    // م119 — إضافة الزيارات صلاحية مستقلة.
    if (!gateStaff(context, 'records.add')) return;
    final phones = p.phones.split(' ');
    final phone = phones.isNotEmpty ? phones.first : '';
    showQuickVisitSheet(
      context,
      name: p.agg.name,
      clinic: p.agg.clinic,
      phone: phone,
      onFullOptions: () => _addVisitFull(p),
    );
  }

  /// المسار القديم — توأم router.push home {patient, clinic}.
  void _addVisitFull(ClinicPatientRow p) {
    final phones = p.phones.split(' ');
    ref.read(addVisitDraftProvider.notifier).state = {
      'name': p.agg.name,
      'clinic': p.agg.clinic,
      'phone': phones.isNotEmpty ? phones.first : '',
    };
    ref.read(homeJumpProvider.notifier).state++;
  }

  /// تعديل بيانات المريض — الاسم والهاتفان باكتساح الجداول الأربعة عبر
  /// editPatientCascade نفسها (منطق الهاتف حرفياً؛ الحوار المكتبي غلاف).
  Future<void> _editPatient(ClinicPatientRow p) async {
    // م191/ب-٢ — توأم الهاتف: مفتاحٌ مستقل لتعديل الهوية (كان إخفاءً فقط
    // هنا، وبلا شيءٍ إطلاقاً في الهاتف — وهذا هو التفاوت الذي أُغلق).
    if (!gateStaff(context, 'patients.edit')) return;
    final repos = ref.read(reposProvider);
    // م-عزل الهوية — التعبئة من صفوف هذه الهوية وحدها (لا هاتف السميّ).
    // م181 — بالحلّال الموروث (دفعة/دين بلا هاتف يتبعان أصلهما).
    // S2-B — صفوفُ هذا المريض وروابطُها فقط (لا ستُّ قراءاتٍ كاملة).
    final scope = patientScopedRows(repos, name: p.agg.name);
    final idIdx = IdentityIndex(scope.records, scope.prosthetics, scope.debts);
    final all =
        [...scope.records, ...scope.prosthetics, ...scope.debts]
            .where(
              (r) =>
                  r['name'] == p.agg.name &&
                  rowMatchesIdentity(r, p.agg.identity, idIdx),
            )
            .toList()
          ..sort(
            (a, b) => '${b['date'] ?? ''}'.compareTo('${a['date'] ?? ''}'),
          );
    String firstWith(String key) {
      for (final r in all) {
        final v = r[key];
        if (v != null && '$v'.trim().isNotEmpty) return '$v';
      }
      return '';
    }

    final source = patientRenameSource(
      repos,
      name: p.agg.name,
      phone: p.agg.phone,
      identity: p.agg.identity,
    );
    final sourcePatientId = source.patientId;
    final originalSourcePhone = source.phone;
    if (sourcePatientId == null) {
      _snack('تعذّر تحديد الملف بدقة — استخدم البحث بالهاتف أو رقم الملف');
      return;
    }
    final nameCtl = TextEditingController(text: p.agg.name);
    final phoneCtl = TextEditingController(
      text: originalSourcePhone ?? firstWith('phone'),
    );
    final phone2Ctl = TextEditingController(
      text: source.phone2 ?? firstWith('phone2'),
    );

    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('تعديل بيانات المريض'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              key: const Key('dr-edit-pat-name'),
              controller: nameCtl,
              decoration: const InputDecoration(
                isDense: true,
                labelText: 'الاسم',
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              key: const Key('dr-edit-pat-phone'),
              controller: phoneCtl,
              keyboardType: TextInputType.phone,
              decoration: const InputDecoration(
                isDense: true,
                labelText: 'رقم الهاتف',
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              key: const Key('dr-edit-pat-phone2'),
              controller: phone2Ctl,
              keyboardType: TextInputType.phone,
              decoration: const InputDecoration(
                isDense: true,
                labelText: 'رقم ثانٍ',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            key: const Key('dr-edit-pat-save'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('حفظ'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final freshSource = patientRenameSource(
      repos,
      name: p.agg.name,
      patientId: sourcePatientId,
      phone: originalSourcePhone ?? '',
      identity: p.agg.identity,
    );
    if (freshSource.patientId != sourcePatientId ||
        freshSource.phone != originalSourcePhone ||
        freshSource.phone2 != source.phone2) {
      _snack(
        'تغيّرت بيانات الملف أثناء فتح النافذة — لم نكتب فوق التغيير الأحدث. '
        'أعد فتح الملف ثم راجع البيانات',
      );
      return;
    }
    late final CascadeResult res;
    try {
      res = editPatientCascadeDetailed(
        repos,
        sourcePatientId: sourcePatientId,
        sourcePhone: originalSourcePhone,
        sourcePhone2: source.phone2,
        origName: p.agg.name,
        newName: nameCtl.text,
        phone: phoneCtl.text.trim(),
        phone2: phone2Ctl.text.trim(),
        clinic: p.agg.clinic, // م35 — محصور بعيادة الصف.
        identity: p.agg.identity, // م-عزل الهوية — لا يمسّ السميّ.
      );
    } catch (_) {
      _snack('تعذّر تحديث بيانات المريض — لم تُحفظ التغييرات. أعد المحاولة');
      return;
    }
    if (res.blocked) {
      _snack('لم تُحفظ التغييرات: ${res.message}');
      return;
    }
    ref.read(patientsRevProvider.notifier).state++;
    ref.read(configRevProvider.notifier).state++;
    _snack('تم تحديث بيانات المريض (${res.rows} صفاً)');
  }

  /// حوار تأكيد الأرشفة — يوضّح صراحةً أن المال والمعالجات لا تتأثر
  /// (توأم _confirmArchive في الهاتف حرفياً في النص والسلوك).
  Future<void> _confirmArchive(List<ClinicPatientRow> pts) async {
    if (pts.isEmpty) return;
    if (!gateStaff(context, 'patients.archive')) return; // م191/ب-٢
    final count = pts.length;
    final title = count == 1
        ? 'أرشفة «${pts.first.agg.name}»؟'
        : 'أرشفة $count مرضى؟';
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          title,
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
        ),
        content: const Text(
          'سيختفون من القائمة والبحث، ويمكن إظهارهم في أي وقت من '
          '«إظهار المؤرشفين». معالجاتهم وأموالهم لا تتأثر إطلاقاً، '
          'ويعودون تلقائياً عند أول زيارة جديدة.',
          style: TextStyle(fontSize: 13, height: 1.6),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            key: const Key('dr-archive-confirm'),
            style: FilledButton.styleFrom(backgroundColor: BrandColors.red),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('أرشفة'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;

    final targets = [
      for (final p in pts)
        (name: p.agg.name, clinic: p.agg.clinic, phone: p.agg.phone),
    ];
    _archive.archiveAll(targets);
    _exitSelect();
    ref.read(patientsRevProvider.notifier).state++;

    // تراجع فوري — الأرشفة قرار سريع، ورجعتها يجب أن تكون أسرع.
    // م239 — فوقَ النوافذ، والإزاحةُ مدمجةٌ في المساعد.
    showAppToast(
      context,
      count == 1 ? 'أُرشف مريض' : 'أُرشف $count مرضى',
      actionLabel: 'تراجع',
      onAction: () {
        _archive.unarchiveAll(targets);
        ref.read(patientsRevProvider.notifier).state++;
      },
    );
  }

  void _unarchiveOne(ClinicPatientRow p) {
    if (!gateStaff(context, 'patients.archive')) return; // م191/ب-٢
    _archive.unarchive(p.agg.name, p.agg.clinic, p.agg.phone);
    ref.read(patientsRevProvider.notifier).state++;
    _snack('أُلغيت أرشفة «${p.agg.name}»');
  }

  /// أفعال الشريط الجماعي على المحدَّدين حسب حالتهم.
  void _archiveSelected(List<ClinicPatientRow> visible) {
    final pts = [
      for (final p in visible)
        if (_selected.contains(_pkey(p))) p,
    ];
    _confirmArchive([
      for (final p in pts)
        if (!p.archived) p,
    ]);
  }

  void _unarchiveSelected(List<ClinicPatientRow> visible) {
    if (!gateStaff(context, 'patients.archive')) return; // م191/ب-٢
    final pts = [
      for (final p in visible)
        if (_selected.contains(_pkey(p)) && p.archived) p,
    ];
    _archive.unarchiveAll([
      for (final p in pts)
        (name: p.agg.name, clinic: p.agg.clinic, phone: p.agg.phone),
    ]);
    final c = pts.length;
    _exitSelect();
    ref.read(patientsRevProvider.notifier).state++;
    _snack(c == 1 ? 'أُلغيت أرشفة مريض' : 'أُلغيت أرشفة $c مرضى');
  }

  // ── قائمة سياق البند ─────────────────────────────────────────────────────

  /// يبني عناصر قائمة السياق للبند المختار — بصلاحيات الهاتف نفسها.
  List<CtxItem> _itemMenu(ClinicPatientRow p) {
    final agg = p.agg;
    return [
      CtxItem(
        'فتح الملف',
        icon: Icons.person_rounded,
        keyId: 'records-open-profile',
        onTap: () => _select(agg),
      ),
      // زيارة سريعة جديدة — بصلاحية records.add كالهاتف.
      if (staffAllowed('records.add'))
        CtxItem(
          'زيارة سريعة جديدة',
          icon: Icons.add_circle_rounded,
          keyId: 'records-quick-visit',
          onTap: () => _addVisit(p),
        ),
      // م171 — «حجز موعد» من الثلاث نقاط (طلب المالك): مسودة {اسم/هاتف/
      // عيادة} ثم تبويب المواعيد يفتح نموذجه معبأً.
      if (staffAllowed('records.add'))
        CtxItem(
          'حجز موعد',
          icon: Icons.event_available_rounded,
          keyId: 'records-book-appt',
          onTap: () {
            ref.read(apptBookDraftProvider.notifier).state = {
              'name': agg.name,
              'phone': agg.phone,
              'clinic': agg.clinic == kNoClinic ? '' : agg.clinic,
            };
            ref.read(desktopTabProvider.notifier).state = 'calendar';
          },
        ),
      // تعديل البيانات — اكتساح الاسم/الهاتفين (editPatientCascade).
      if (staffAllowed('records.edit'))
        CtxItem(
          'تعديل البيانات',
          icon: Icons.edit_rounded,
          keyId: 'records-edit-patient',
          onTap: () => _editPatient(p),
        ),
      // طباعة ملف المريض — يفتح الملف في اللوح مع autoPrint=true (توأم
      // الهاتف: PatientProfileScreen(autoPrint: true)).
      CtxItem(
        'طباعة ملف المريض',
        icon: Icons.print_rounded,
        keyId: 'records-print-profile',
        onTap: () => _select(agg, autoPrint: true),
      ),
      CtxItem(
        'نسخ الاسم',
        icon: Icons.copy_rounded,
        keyId: 'records-copy-name',
        onTap: () {
          Clipboard.setData(ClipboardData(text: agg.name));
          showAppToast(
            context,
            'نُسخ الاسم: ${agg.name}',
            duration: const Duration(milliseconds: 1400),
          );
        },
      ),
      CtxItem.divider,
      // أرشفة/إلغاء أرشفة المريض الواحد (بتأكيد) — توأم الهاتف.
      if (p.archived)
        CtxItem(
          'إلغاء الأرشفة',
          icon: Icons.unarchive_rounded,
          keyId: 'records-unarchive',
          onTap: () => _unarchiveOne(p),
        )
      else
        CtxItem(
          'أرشفة المريض',
          icon: Icons.archive_rounded,
          destructive: true,
          keyId: 'records-archive',
          onTap: () => _confirmArchive([p]),
        ),
    ];
  }

  // ── البناء ───────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    // الاستماع لنبضات تحديث المرضى لإعادة البناء تلقائياً.
    ref.watch(patientsRevProvider);
    final scanRequest = ref.watch(desktopBarcodeFocusRequestProvider);
    if (scanRequest == 0) _lastBarcodeFocusRequest = 0;
    if (scanRequest > 0 && scanRequest != _lastBarcodeFocusRequest) {
      _lastBarcodeFocusRequest = scanRequest;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _searchCtl.clear();
        setState(() => _query = '');
        _session.setQuery('');
        _searchFocus.requestFocus(); // قارئ USB يكتب في الحقل وحده.
        // استهلاك الطلب: العودة لتبويب السجلات لاحقاً لا تسرق التركيز.
        ref.read(desktopBarcodeFocusRequestProvider.notifier).state = 0;
      });
    }

    final clinics = ref.watch(clinicsProvider);
    // Revalidate the selected *clinical* context against live membership/staff
    // permits, not the registry patient's possibly unrelated home clinic.
    ref.watch(membershipProvider);
    ref.watch(currentStaffProvider);
    ref.watch(syncContextProvider);
    ref.watch(onlineProvider);
    ref.watch(cloudConfigProvider);
    ref.watch(multiClinicOwnerReadOnlyPreviewProvider);
    final explicitReader = explicitOwnerClinicDirectoryMode(ref);
    final exactClinics = explicitOwnerDirectoryClinics(ref);
    final permits = _liveScope();
    if (_clinicFilter != null && (!permits.permitsClinic(_clinicFilter!) ||
        (explicitReader && !exactClinics.contains(_clinicFilter)))) {
      _clinicFilter = null;
      _keyboardIndex = null;
      _resetPage();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _session.refreshScope();
      });
    }
    if (_selectedTarget != null &&
        (!permits.permitsClinic(_selectedTarget!.clinic) ||
            (_thinSelectionScope != null && _thinSelectionScope != permits))) {
      _thinSelectionScope = null;
      _selectedTarget = null;
      _selectedAgg = null;
      _selectedPatientId = '';
    }
    final month = ref.watch(selectedMonthProvider);
    final cur = ref.watch(currencyProvider);
    final unsupportedSparse = _unsupportedSparseFilter;
    final chooseClinic = explicitReader && _clinicFilter == null &&
        _searchCtl.text.trim().isEmpty && !unsupportedSparse;
    final unavailableDirectory = explicitReader && _clinicFilter != null &&
        _searchCtl.text.trim().isEmpty && !_thinDirectory && !unsupportedSparse;
    final canonicalSearch = _canonicalSearch || unsupportedSparse || chooseClinic || unavailableDirectory;
    // Do not even read the legacy aggregate providers behind the thin list.
    // Apart from cost, their row indices are not canonical patient identities.
    final rows = canonicalSearch ? const <ClinicPatientRow>[] : _buildRows(ref);
    if (canonicalSearch) {
      _totalNames = null;
      _hasMore = false;
    }
    final openRequest = ref.watch(desktopPatientOpenRequestProvider);
    if (openRequest != null &&
        !identical(openRequest, _lastPatientOpenRequest)) {
      _lastPatientOpenRequest = openRequest;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _selectScannedPatient(openRequest, const <ClinicPatientRow>[]);
        ref.read(desktopPatientOpenRequestProvider.notifier).state = null;
      });
    } else if (openRequest == null) {
      _lastPatientOpenRequest = null;
    }

    // بطاقات العيادات — تُبنى من الدالة الجاهزة clinicCards (تتفاعل مع
    // selectedMonthProvider تلقائياً بحكم ref.watch أعلاه).
    // م170 — بطاقات المؤرشفة التاريخية تبقى في السجلات (عرضٌ وتصفح).
    // م470 — المزوّدُ المشترك مع الهاتف: شهرٌ واحدٌ لا التاريخُ كلُّه، ويُبنى
    // من المصادر نفسِها (`clinicsProvider`/`selectedMonthProvider`/المؤرشفة).
    final cards = explicitReader || (canonicalSearch && (!_thinDirectory || _exactDebtBrowse))
        ? const <ClinicCard>[]
        : ref.watch(
            clinicCardsProvider(
              clinicCardsKeyOf(
                month,
                clinics,
                ref.watch(archivedClinicsShownProvider),
              ),
            ),
          );

    // حالة طيّ شريط العيادات: التجاوز المحلي أولاً، ثم المحفوظ، ثم المطويّ
    // افتراضاً (الوضع المضغوط هو السلوك المطلوب عند أول فتح).
    final savedExpanded = ref.watch(
      desktopPrefsProvider,
    )[_kClinicStripExpandedKey];
    final clinicStripExpanded =
        _clinicStripExpanded ?? (savedExpanded is bool ? savedExpanded : false);
    final showingClinicGateway =
        !explicitReader && !unsupportedSparse && !_thinDirectory &&
        _clinicFilter == null &&
        !_showAllPatients &&
        !_selectMode &&
        _searchCtl.text.trim().isEmpty &&
        !_debtOnly &&
        !_showArchived;

    // منطقة الاختصارات اللوحية: Ctrl+F للبحث وأسهم التنقل.
    return CallbackShortcuts(
      bindings: {
        // Ctrl+F — تركيز حقل البحث.
        const SingleActivator(LogicalKeyboardKey.keyF, control: true): () {
          _searchFocus.requestFocus();
        },
        // السهم للأعلى — تنقل لأعلى في القائمة.
        if (!canonicalSearch)
          const SingleActivator(LogicalKeyboardKey.arrowUp): () {
            if (rows.isEmpty) return;
            final cur = _keyboardIndex ?? 0;
            final next = (cur - 1).clamp(0, rows.length - 1);
            setState(() => _keyboardIndex = next);
          },
        // السهم للأسفل — تنقل لأسفل في القائمة.
        if (!canonicalSearch)
          const SingleActivator(LogicalKeyboardKey.arrowDown): () {
            if (rows.isEmpty) return;
            final cur = _keyboardIndex ?? -1;
            final next = (cur + 1).clamp(0, rows.length - 1);
            setState(() => _keyboardIndex = next);
          },
        // Enter — فتح المريض المحدد لوحياً.
        if (!canonicalSearch)
          const SingleActivator(LogicalKeyboardKey.enter): () {
            final idx = _keyboardIndex;
            if (idx != null && idx < rows.length) {
              _select(rows[idx].agg);
            }
          },
      },
      child: Focus(
        autofocus: true,
        child: DesktopSplitView(
          id: 'patients',
          masterWidth: 440,
          minMasterWidth: 360,
          maxMasterWidth: 540,
          emptyIcon: showingClinicGateway
              ? Icons.home_work_outlined
              : Icons.person_search_rounded,
          emptyTitle: showingClinicGateway
              ? 'اختر عيادة لعرض المرضى'
              : 'اختر مريضاً لعرض التفاصيل',
          emptyHint: showingClinicGateway
              ? 'انقر على عيادة من اليمين أو امسح باركود الملف'
              : 'انقر على مريض من القائمة على اليمين',
          master: _MasterPanel(
            searchCtl: _searchCtl,
            searchFocus: _searchFocus,
            clinics: explicitReader ? exactClinics : clinics,
            clinicCards: cards,
            currency: cur,
            clinicFilter: _clinicFilter,
            showAllPatients: _showAllPatients,
            onShowAllPatients: () =>
                _changeSearchView(() => _showAllPatients = true),
            // م205 — عيادات القراءة-فقط: المصدرُ نفسه الذي تلوّن به بوابة
            // الهاتف بطاقاتها. كانت شجرةُ الكمبيوتر كلُّها لا تقرؤه —
            // فالمنطق يعمل (الكتابة تُرفض في الطبقة الدنيا) والدلالةُ
            // البصرية غائبة: عيادةٌ محمية تبدو عاديةً تماماً.
            readonlyClinics: ref.watch(readonlyClinicsProvider),
            // م319 — الأسماءُ المؤرشفةُ تُوسم «مؤرشفة» بدل أن تبدو نشطة.
            archivedClinics: explicitReader ? const <String>{} : ref
                .watch(archivedClinicsShownProvider)
                .map((e) => e.trim())
                .toSet(),
            // م155 — مدخل التحاليل الثلاثية الثابت (خلف علم الميزة).
            // م168 — أو بوجود تاريخٍ ظاهر قبل الإيقاف (عرضٌ تاريخي فقط).
            // م470 — صفوفٌ كسولةٌ مقصورة (توأمُ الهاتف) لا الجدولُ كلُّه.
            showAnalysesEntry:
                !canonicalSearch &&
                triHasVisibleHistory(
                  ref.watch(appConfigProvider),
                  triHistoryCandidates(
                    ref.watch(reposProvider),
                    ref.watch(appConfigProvider),
                  ),
                ),
            analysesSelected: _analysesOpen,
            onOpenAnalyses: _openAnalyses,
            clinicStripExpanded: clinicStripExpanded,
            phoneMode: _phoneMode,
            sortBy: _sortBy,
            debtOnly: _debtOnly,
            showArchived: _showArchived,
            rows: rows,
            session: _session,
            canonicalSearch: canonicalSearch,
            explicitClinicReader: explicitReader,
            chooseExplicitClinic: chooseClinic,
            // البحث الموحّد: ذيلُ القائمة أثناء البحث وحدَه.
            serverSection: chooseClinic
                ? Column(children: [
                    const Padding(
                      padding: EdgeInsets.all(12),
                      child: Text('اختر عيادة لعرض قائمة مرضاها المؤكدة',
                        key: Key('owner-directory-choose-clinic')),
                    ),
                    for (final clinic in exactClinics)
                      Card(child: ListTile(
                        key: ValueKey(('owner-directory-clinic', clinic)),
                        title: Text(clinic),
                        trailing: const Icon(Icons.chevron_left),
                        onTap: () => _changeSearchView(() {
                          _clinicFilter = clinic;
                          _showAllPatients = false;
                        }),
                      )),
                  ])
                : unavailableDirectory
                ? const Center(child: Text('قائمة العيادة المؤكدة غير متاحة؛ تحقق من الاتصال',
                    key: Key('owner-directory-scope-unavailable')))
                : unsupportedSparse
                ? Center(child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      const Text('هذا الفلتر غير متاح في التخزين الانتقائي. ألغِ الفلتر أو البحث المركب لعرض نتائج موثوقة.',
                        key: Key('sparse-patient-filter-unavailable')),
                      TextButton(
                        onPressed: () => _changeSearchView(() {
                          _debtOnly = false;
                          _showArchived = false;
                          _sortBy = 'activity';
                          _phoneMode = false;
                          _selectMode = false;
                          _selected.clear();
                        }),
                        child: const Text('إلغاء الفلاتر المتقدمة'),
                      ),
                    ]),
                  ))
                : !canonicalSearch ? null
                : UnifiedSearchServerSection(
                    // Filter/clinic intent is scoped separately from text;
                    // shared UI also fences the awaited opener by session token.
                    key: ValueKey(('desktop-search', _searchFilterKey)),
                    session: _session,
                    showAllHits: true,
                    legacyCardKeyPrefix: 'dr-patient-card-',
                    emptyText: _exactDebtBrowse ? 'لا توجد ديون موجبة مرتبطة ومتحققة' :
                        _thinDirectory ? 'لا يوجد مرضى' : 'لا نتائج مطابقة',
                    onOpenSelected: (h, clinicName) =>
                        _openServerHit(h.id, h.name, clinicName),
                    onOpenThinTarget: _openThinTarget,
                  ),
            listController: _listCtl,
            moreToLoad: _hasMore,
            totalNames: _totalNames,
            selectedAgg: _selectedAgg,
            keyboardIndex: _keyboardIndex,
            selectMode: _selectMode && !unsupportedSparse,
            selectedKeys: unsupportedSparse ? const <String>{} : _selected,
            onClinicChanged: (c) => _changeSearchView(() {
              _clinicFilter = c;
              _showAllPatients = false;
            }),
            onToggleClinicStrip: () {
              final next = !clinicStripExpanded;
              setState(() => _clinicStripExpanded = next);
              saveDesktopPref(ref, _kClinicStripExpandedKey, next);
            },
            onSearch: _onSearchChanged,
            onPhoneMode: (v) => _changeSearchView(() {
              _phoneMode = v;
            }),
            onSortBy: (v) => _changeSearchView(() {
              _sortBy = v;
            }),
            onDebtOnly: (v) => _changeSearchView(() {
              _debtOnly = v;
            }),
            onShowArchived: (v) => _changeSearchView(() {
              _showArchived = v;
            }),
            richLocalOnlyLabel: _exactDebtBrowse
                ? 'ديون موجبة مسجلة ومتحققة، مرتبة بالاسم؛ لا تشمل الديون التاريخية غير المؤكدة أو غير المتسقة'
                : unsupportedSparse ? null : _richLocalOnly
                ? 'نتائج محلية فقط — الفلاتر المتقدمة تُتحقق على هذا الجهاز'
                : null,
            identityKeyOf: (p) {
              final target = resolvePatientProfileTarget(
                ref.read(reposProvider),
                name: p.agg.name,
                phone: p.agg.phone,
                identity: p.agg.identity,
                clinic: p.agg.clinic,
              );
              return (
                target?.patientId,
                p.agg.clinic,
                p.agg.name,
                p.agg.identity,
                p.agg.phone,
              );
            },
            fileCodeOf: (p) {
              final repos = ref.read(reposProvider);
              final target = resolvePatientProfileTarget(
                repos,
                name: p.agg.name,
                phone: p.agg.phone,
                identity: p.agg.identity,
                clinic: p.agg.clinic,
              );
              if (target == null) return '';
              return '${repos.patients.getById(target.patientId)?['file_code'] ?? ''}'
                  .trim();
            },
            onSelect: (p) => _select(p.agg),
            onBarcodeMatch: (row) => _selectScannedPatient(row, rows),
            onToggleSelect: _toggleSelect,
            onEnterSelect: _enterSelect,
            onExitSelect: _exitSelect,
            onArchiveSelected: () => _archiveSelected(rows),
            onUnarchiveSelected: () => _unarchiveSelected(rows),
            pkeyOf: _pkey,
            itemMenuBuilder: _itemMenu,
          ),
          detail: _analysesOpen
              // م155 — سجل التحاليل الثلاثية جدولاً منظماً في اللوح
              // التفصيلي: رقم/تاريخ/اسم/طريقة/قيمة + تعديل وحذف + إجمالي.
              ? DetailHost(
                  hostKey: 'analyses-registry',
                  child: ListView(
                    key: const Key('dr-analyses-pane'),
                    padding: const EdgeInsets.fromLTRB(14, 12, 14, 24),
                    children: const [
                      AnalysesRegistryCard(
                        showIndex: true,
                        showDate: true,
                        inlineTotal: true,
                      ),
                    ],
                  ),
                )
              : _selectedAgg == null
              ? null
              : DetailHost(
                  // مفتاح فريد لكل مريض/حالة طباعة كي يُعاد بناء الملاح
                  // عند التبديل أو عند طلب طباعة نفس المريض من جديد.
                  hostKey:
                      '${_selectedAgg!.name}|${_selectedAgg!.clinic}|${_selectedAgg!.identity}|$_selectedPatientId|$_selectedAutoPrint',
                  child: patientProfileForTarget(_selectedTarget!),
                ),
        ),
      ),
    );
  }
}

// ============================================================================
//  القسم الأيمن — قائمة المرضى (Master Panel)
// ============================================================================

class _MasterPanel extends StatelessWidget {
  const _MasterPanel({
    required this.searchCtl,
    required this.searchFocus,
    required this.clinics,
    required this.clinicCards,
    required this.currency,
    required this.clinicFilter,
    required this.showAllPatients,
    required this.onShowAllPatients,
    required this.readonlyClinics,
    required this.archivedClinics,
    this.serverSection,
    required this.showAnalysesEntry,
    required this.analysesSelected,
    required this.onOpenAnalyses,
    required this.clinicStripExpanded,
    required this.phoneMode,
    required this.sortBy,
    required this.debtOnly,
    required this.showArchived,
    required this.rows,
    required this.session,
    required this.canonicalSearch,
    required this.explicitClinicReader,
    required this.chooseExplicitClinic,
    required this.richLocalOnlyLabel,
    required this.identityKeyOf,
    required this.fileCodeOf,
    required this.listController,
    required this.moreToLoad,
    required this.totalNames,
    required this.selectedAgg,
    required this.keyboardIndex,
    required this.selectMode,
    required this.selectedKeys,
    required this.onClinicChanged,
    required this.onToggleClinicStrip,
    required this.onSearch,
    required this.onPhoneMode,
    required this.onSortBy,
    required this.onDebtOnly,
    required this.onShowArchived,
    required this.onSelect,
    required this.onBarcodeMatch,
    required this.onToggleSelect,
    required this.onEnterSelect,
    required this.onExitSelect,
    required this.onArchiveSelected,
    required this.onUnarchiveSelected,
    required this.pkeyOf,
    required this.itemMenuBuilder,
  });

  final TextEditingController searchCtl;
  final FocusNode searchFocus;
  final List<String> clinics;
  final List<ClinicCard> clinicCards;
  final String currency;
  final String? clinicFilter;
  final bool showAllPatients;
  final VoidCallback onShowAllPatients;

  /// م205 — أسماء عيادات القراءة-فقط (من [readonlyClinicsProvider]).
  final Set<String> readonlyClinics;

  /// م319 — أسماءٌ قديمةٌ مؤرشفة (م170) — عرضٌ تاريخيٌّ لا عيادةٌ نشطة.
  final Set<String> archivedClinics;

  /// البحث الموحّد — ذيلُ نتائج الخادم (null خارج البحث).
  final Widget? serverSection;
  final bool showAnalysesEntry;
  final bool analysesSelected;
  final VoidCallback onOpenAnalyses;
  final bool clinicStripExpanded;
  final bool phoneMode;
  final String sortBy;
  final bool debtOnly;
  final bool showArchived;
  final List<ClinicPatientRow> rows;
  final PatientSearchSession session;
  final bool canonicalSearch;
  final bool explicitClinicReader, chooseExplicitClinic;
  final String? richLocalOnlyLabel;
  final Object Function(ClinicPatientRow) identityKeyOf;
  final String Function(ClinicPatientRow) fileCodeOf;

  /// م317 — مُتحكِّمُ القائمة: الشاشةُ تسمعه فتوسّع الصفحةَ عند القاع.
  final ScrollController listController;

  /// هل بقيت صفحاتٌ (فيُرسم سطرُ الانتظارِ ويُعرض العدُّ الكامل)؟
  final bool moreToLoad;

  /// أسماءُ النطاقِ كلِّه — `null` خارجَ الترقيم.
  final int? totalNames;

  final PatientAgg? selectedAgg;
  final int? keyboardIndex;
  final bool selectMode;
  final Set<String> selectedKeys;
  final ValueChanged<String?> onClinicChanged;
  final VoidCallback onToggleClinicStrip;
  final VoidCallback onSearch;
  final ValueChanged<bool> onPhoneMode;
  final ValueChanged<String> onSortBy;
  final ValueChanged<bool> onDebtOnly;
  final ValueChanged<bool> onShowArchived;
  final ValueChanged<ClinicPatientRow> onSelect;
  final void Function(Map<String, Object?> row) onBarcodeMatch;
  final ValueChanged<ClinicPatientRow> onToggleSelect;
  final ValueChanged<ClinicPatientRow> onEnterSelect;
  final VoidCallback onExitSelect;
  final VoidCallback onArchiveSelected;
  final VoidCallback onUnarchiveSelected;
  final String Function(ClinicPatientRow) pkeyOf;
  final List<CtxItem> Function(ClinicPatientRow) itemMenuBuilder;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session,
    builder: (context, _) => _buildPanel(context),
  );

  Widget _buildPanel(BuildContext context) {
    final patientCount = canonicalSearch ? session.hits.length : rows.length;
    final gateway =
        !canonicalSearch &&
        clinicFilter == null &&
        !showAllPatients &&
        !selectMode &&
        searchCtl.text.trim().isEmpty &&
        !debtOnly &&
        !showArchived;
    Widget tileAt(BuildContext ctx, int i) {
      if (i >= rows.length) {
        return SizedBox(
          key: const Key('dr-patients-more'),
          height: _kItemHeight,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: AppSkeletonGate(
              isLoading: true,
              hasData: false,
              delay: const Duration(milliseconds: 180),
              placeholderHeight: _kItemHeight - 12,
              skeletonBuilder: (_) => const AppSkeleton(
                variant: AppSkeletonVariant.patientCard,
                height: _kItemHeight - 12,
                itemCount: 1,
              ),
              builder: (_) => const SizedBox(height: _kItemHeight - 12),
            ),
          ),
        );
      }
      final p = rows[i];
      final agg = p.agg;
      final isSelected =
          selectedAgg?.name == agg.name &&
          selectedAgg?.clinic == agg.clinic &&
          selectedAgg?.identity == agg.identity;
      final isKeyboard = keyboardIndex == i;
      final isChecked = selectedKeys.contains(pkeyOf(p));
      return ContextMenuRegion(
        key: ValueKey(identityKeyOf(p)),
        // في وضع التحديد نُعطّل قائمة السياق (الأفعال جماعية).
        enabled: !selectMode,
        itemsBuilder: () => itemMenuBuilder(p),
        child: _PatientTile(
          row: p,
          fileCode: fileCodeOf(p),
          currency: currency,
          isSelected: isSelected,
          isKeyboardFocused: isKeyboard,
          selectMode: selectMode,
          isChecked: isChecked,
          onTap: () => selectMode ? onToggleSelect(p) : onSelect(p),
          onLongPress: selectMode ? null : () => onEnterSelect(p),
        ),
      );
    }

    return Container(
      decoration: BoxDecoration(
        color: BrandColors.surface,
        border: Border(
          // فاصل بصري خفي بين القسمين (الفاصل الرئيسي في split_view).
          left: BorderSide(color: BrandColors.line),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // ── رأس القسم: عنوان + عداد (يُخفى حين عيادةٌ مفتوحة — م155/ب:
          // اسم الدكتور يحل محله تحت البحث كسلوك الهاتف). ──
          if (clinicFilter == null) ...[
            _PanelHeader(
              count: chooseExplicitClinic ? clinics.length : gateway ? clinicCards.length : patientCount,
              title: chooseExplicitClinic ? 'اختر عيادة' : gateway ? 'العيادات' : 'المرضى',
            ),
            const Divider(height: 1),
          ],
          // ── حقل البحث الفوري + قمع الأدوات ──────────────────────────────
          _SearchField(
            controller: searchCtl,
            focusNode: searchFocus,
            phoneMode: phoneMode,
            sortBy: sortBy,
            debtOnly: debtOnly,
            showArchived: showArchived,
            onChanged: onSearch,
            onBarcodeMatch: onBarcodeMatch,
            onPhoneMode: onPhoneMode,
            onSortBy: onSortBy,
            onDebtOnly: onDebtOnly,
            onShowArchived: onShowArchived,
          ),
          // ── م155/ب: عيادة مفتوحة — رأس باسم الدكتور وعدّاد مرضاه
          // (كفتح العيادة في الهاتف)، مع زر عودة لكل العيادات؛ وتُخفى
          // بوابة العيادات والتحاليل كلياً فتملأ الأسماء اللوح. ──
          if (clinicFilter != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
              child: Material(
                color: BrandColors.brand600.withValues(alpha: .06),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: BorderSide(
                    color: BrandColors.brand600.withValues(alpha: .45),
                    width: 1,
                  ),
                ),
                clipBehavior: Clip.antiAlias,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 26,
                        height: 26,
                        decoration: BoxDecoration(
                          color: const Color.fromRGBO(27, 94, 71, .1),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: const Icon(
                          Icons.home_work_outlined,
                          size: 14,
                          color: BrandColors.brand,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              clinicFilter!,
                              key: const Key('dr-clinic-open-name'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w800,
                                color: BrandColors.brandText,
                              ),
                            ),
                            const SizedBox(height: 1),
                            // م317 — «٢٠ من ٥٥» ما بقيت صفحاتٌ: العددُ المعروضُ
                            // وحدَه يقول للمالك إنّ نطاقَه أصغرُ ممّا هو.
                            Text(
                              moreToLoad
                                  ? '${rows.length} من ${totalNames ?? rows.length} مريض'
                                  : explicitClinicReader ? '$patientCount معروض' : '$patientCount مريض',
                              style: TextStyle(
                                fontSize: 10,
                                height: 1.1,
                                color: BrandColors.ink.withValues(alpha: .65),
                              ),
                            ),
                          ],
                        ),
                      ),
                      // زر العودة — يعيد الفلتر إلى «كل العيادات».
                      TextButton.icon(
                        key: const Key('dr-clinic-open-back'),
                        onPressed: () => onClinicChanged(null),
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          foregroundColor: BrandColors.brand600,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                        ),
                        icon: const Icon(Icons.grid_view_rounded, size: 13),
                        label: const Text(
                          'كل العيادات',
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          // ── م155: مدخل التحاليل الثلاثية — ثابت أولاً (توأم بوابة
          // الهاتف)، يفتح السجل جدولاً في اللوح التفصيلي — يظهر في
          // البوابة فقط (لا عيادة مفتوحة). ──
          if (clinicFilter == null && showAnalysesEntry)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 6, 10, 0),
              child: Material(
                color: analysesSelected
                    ? BrandColors.green.withValues(alpha: .08)
                    : BrandColors.surface,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: BorderSide(
                    color: BrandColors.green.withValues(
                      alpha: analysesSelected ? .55 : .35,
                    ),
                    width: analysesSelected ? 1.2 : .8,
                  ),
                ),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  key: const Key('dr-anal-registry-entry'),
                  onTap: onOpenAnalyses,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 9,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.biotech_rounded,
                          size: 17,
                          color: BrandColors.green,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'إيراد التحاليل الثلاثية',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w800,
                              color: BrandColors.brandText,
                            ),
                          ),
                        ),
                        Text(
                          'السجل الكامل',
                          style: TextStyle(
                            fontSize: 10.5,
                            color: BrandColors.mut2,
                          ),
                        ),
                        const SizedBox(width: 4),
                        Icon(
                          Icons.chevron_right_rounded,
                          size: 17,
                          color: BrandColors.mut,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          // ── شريط العيادات القابل للطي (رقائق أفقية مطويّة / بطاقات
          // موسّعة) — في البوابة فقط؛ يختفي كلياً حين عيادةٌ مفتوحة. ──
          // البحث الموحّد (قرار المالك 2026-10-22): العياداتُ تختفي أثناء
          // البحث — قائمةٌ واحدةٌ لا تنافسها البطاقات.
          if (!gateway &&
              clinicFilter == null &&
              clinicCards.isNotEmpty &&
              searchCtl.text.trim().isEmpty)
            _ClinicStrip(
              cards: clinicCards,
              currency: currency,
              selected: clinicFilter,
              readonly: readonlyClinics,
              archived: archivedClinics,
              expanded: clinicStripExpanded,
              onChanged: onClinicChanged,
              onToggleExpand: onToggleClinicStrip,
            ),
          const Divider(height: 1),
          if (richLocalOnlyLabel != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: Text(
                richLocalOnlyLabel!,
                key: const Key('dr-search-local-only'),
                style: TextStyle(fontSize: 11, color: BrandColors.mut2),
              ),
            ),
          // ── شريط التحديد الجماعي (م75 — في وضع التحديد فقط) ─────────────
          if (selectMode)
            _SelectionBar(
              rows: rows,
              selectedKeys: selectedKeys,
              pkeyOf: pkeyOf,
              onExit: onExitSelect,
              onArchive: onArchiveSelected,
              onUnarchive: onUnarchiveSelected,
            ),
          // ── قائمة المرضى ────────────────────────────────────────────────
          Expanded(
            child: gateway
                ? _ClinicsGateway(
                    cards: clinicCards,
                    currency: currency,
                    readonly: readonlyClinics,
                    archived: archivedClinics,
                    onOpenClinic: (name) => onClinicChanged(name),
                    onShowAllPatients: onShowAllPatients,
                  )
                // البحث الموحّد: أثناء البحث قائمةٌ **واحدة** — صفوفُ ثابتة
                // الارتفاع ثم ذيلُ الخادم («عرض المزيد»/«تعذّر الاتصال»).
                : serverSection != null
                ? CustomScrollView(
                    controller: listController,
                    slivers: [
                      if (!canonicalSearch && rows.isNotEmpty)
                        SliverFixedExtentList(
                          itemExtent: _kItemHeight,
                          delegate: SliverChildBuilderDelegate(
                            tileAt,
                            childCount: rows.length + (moreToLoad ? 1 : 0),
                          ),
                        ),
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          child: serverSection,
                        ),
                      ),
                    ],
                  )
                : rows.isEmpty
                ? _EmptyList(hasQuery: searchCtl.text.isNotEmpty)
                : ListView.builder(
                    controller: listController,
                    // أداء مضمون: الارتفاع ثابت لكل بند.
                    itemExtent: _kItemHeight,
                    // م317 — سطرٌ أخيرٌ يدور ما بقيت صفحات.
                    itemCount: rows.length + (moreToLoad ? 1 : 0),
                    itemBuilder: tileAt,
                  ),
          ),
        ],
      ),
    );
  }
}

/// بوابة العيادات في السجلات المكتبية — بطاقة لكل عيادة كما في الهاتف؛
/// القائمة العامة تبقى متاحة بالبحث أو زر «كل المرضى»، لا تظهر تلقائياً
/// تحت البطاقات فتعود الشاشة مزدحمة كما كانت.
class _ClinicsGateway extends StatelessWidget {
  const _ClinicsGateway({
    required this.cards,
    required this.currency,
    required this.readonly,
    required this.archived,
    required this.onOpenClinic,
    required this.onShowAllPatients,
  });

  final List<ClinicCard> cards;
  final String currency;
  final Set<String> readonly;
  final Set<String> archived;
  final ValueChanged<String> onOpenClinic;
  final VoidCallback onShowAllPatients;

  @override
  Widget build(BuildContext context) {
    return ListView.builder(
      key: const Key('dr-clinics-gateway'),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 16),
      itemCount: cards.length + 1,
      itemBuilder: (context, i) {
        if (i == cards.length) {
          return Padding(
            padding: const EdgeInsets.only(top: 6),
            child: TextButton.icon(
              key: const Key('dr-show-all-patients'),
              onPressed: onShowAllPatients,
              icon: const Icon(Icons.people_outline_rounded, size: 17),
              label: const Text('عرض كل المرضى'),
            ),
          );
        }
        final card = cards[i];
        return Padding(
          padding: const EdgeInsets.only(bottom: 9),
          child: _ClinicCard(
            card: card,
            currency: currency,
            selected: false,
            readonly: readonly.contains(card.name.trim()),
            archived: archived.contains(card.name.trim()),
            onTap: () => onOpenClinic(card.name),
          ),
        );
      },
    );
  }
}

// ── رأس القسم ────────────────────────────────────────────────────────────────

class _PanelHeader extends StatelessWidget {
  const _PanelHeader({required this.count, this.title = 'المرضى'});
  final int count;
  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
      child: Row(
        children: [
          Icon(Icons.folder_shared_rounded, size: 18, color: BrandColors.brand),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              title,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w800,
                color: BrandColors.brandText,
              ),
            ),
          ),
          // عداد نتائج: يميز بين «كل المرضى» والنتائج المفلترة.
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(
              color: BrandColors.brand.withValues(alpha: .1),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              '$count',
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w800,
                color: BrandColors.brandText,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ── حقل البحث الفوري + قمع الأدوات ────────────────────────────────────────────

/// م384 — 🔴 صار `ConsumerWidget` لسببٍ واحدٍ: استقبالُ رقمِ الملفّ.
///
///  البديلُ كان تمريرَ `onSubmitted` من الأب — ورُفض لأنّ الأبَ يمرّر
///  اثنَي عشرَ وسيطاً سلفاً، وإضافةُ ثالثَ عشرَ لمجرّد الوصول إلى `ref`
///  تُبعد الربطَ عن الحقل الذي يستقبل المسحَ فعلاً. والحقلُ هو صاحبُ
///  السلوك ⇒ فالربطُ فيه.
class _SearchField extends ConsumerWidget {
  const _SearchField({
    required this.controller,
    required this.focusNode,
    required this.phoneMode,
    required this.sortBy,
    required this.debtOnly,
    required this.showArchived,
    required this.onChanged,
    required this.onBarcodeMatch,
    required this.onPhoneMode,
    required this.onSortBy,
    required this.onDebtOnly,
    required this.onShowArchived,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final bool phoneMode;
  final String sortBy;
  final bool debtOnly;
  final bool showArchived;
  final VoidCallback onChanged;
  final void Function(Map<String, Object?> row) onBarcodeMatch;
  final ValueChanged<bool> onPhoneMode;
  final ValueChanged<String> onSortBy;
  final ValueChanged<bool> onDebtOnly;
  final ValueChanged<bool> onShowArchived;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 6),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              key: const Key('dr-patient-search'),
              controller: controller,
              focusNode: focusNode,
              onChanged: (_) => onChanged(),
              // م384 — مسحةُ قارئ USB تنتهي بـEnter، فهي **نفسُ** حدثِ
              //  الإرسال الذي تنتجه لوحةُ المفاتيح ⇒ مسلكٌ واحدٌ للاثنين،
              //  وهو ما يجعل «الإدخالَ اليدويَّ بديلاً» مجّانياً لا ميزةً
              //  ثانيةً تُبنى. والتركيزُ يُعاد للحقل بعده فتصحّ المسحةُ
              //  التالية بلا نقرة.
              textInputAction: TextInputAction.search,
              onSubmitted: (v) => handleFileCodeSubmit(
                context,
                ref,
                v,
                onOpenRow: onBarcodeMatch,
                onConsumed: () {
                  controller.clear();
                  onChanged();
                  focusNode.requestFocus();
                },
              ),
              keyboardType: phoneMode
                  ? TextInputType.phone
                  : TextInputType.text,
              textDirection: TextDirection.rtl,
              decoration: InputDecoration(
                hintText: phoneMode ? 'بحث برقم الهاتف…' : kFileCodeSearchHint,
                hintStyle: TextStyle(fontSize: 12.5, color: BrandColors.faint),
                prefixIcon: Icon(
                  Icons.search_rounded,
                  size: 18,
                  color: BrandColors.mut,
                ),
                suffixIcon: controller.text.isNotEmpty
                    ? IconButton(
                        icon: Icon(
                          Icons.clear_rounded,
                          size: 16,
                          color: BrandColors.mut,
                        ),
                        onPressed: () {
                          controller.clear();
                          onChanged();
                        },
                      )
                    : null,
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 9,
                ),
                filled: true,
                fillColor: BrandColors.surface2,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide(color: BrandColors.line),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide(color: BrandColors.line),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide(color: BrandColors.brand, width: 1.5),
                ),
              ),
              style: const TextStyle(fontSize: 13),
            ),
          ),
          const SizedBox(width: 6),
          Tooltip(
            message: 'اختبار قارئ USB-HID (لا يفتح ملفاً)',
            child: IconButton(
              key: const Key('dr-scanner-test'),
              icon: const Icon(Icons.usb_rounded, size: 19),
              onPressed: () => showDesktopScannerDiagnostic(context),
            ),
          ),
          const SizedBox(width: 4),
          // ── قمع الأدوات الواحد (توأم قمع الهاتف cp-tools): نمط البحث +
          // الفرز الخمسة + فلتر الدين + إظهار المؤرشفين. يتلوّن بالأحمر عند
          // تفعيل فلتر الدين كالهاتف. ──
          _ToolsMenu(
            phoneMode: phoneMode,
            sortBy: sortBy,
            debtOnly: debtOnly,
            showArchived: showArchived,
            onPhoneMode: onPhoneMode,
            onSortBy: onSortBy,
            onDebtOnly: onDebtOnly,
            onShowArchived: onShowArchived,
          ),
        ],
      ),
    );
  }
}

// ── قمع أدوات البحث والفرز والفلاتر ───────────────────────────────────────────

class _ToolsMenu extends StatelessWidget {
  const _ToolsMenu({
    required this.phoneMode,
    required this.sortBy,
    required this.debtOnly,
    required this.showArchived,
    required this.onPhoneMode,
    required this.onSortBy,
    required this.onDebtOnly,
    required this.onShowArchived,
  });

  final bool phoneMode;
  final String sortBy;
  final bool debtOnly;
  final bool showArchived;
  final ValueChanged<bool> onPhoneMode;
  final ValueChanged<String> onSortBy;
  final ValueChanged<bool> onDebtOnly;
  final ValueChanged<bool> onShowArchived;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: debtOnly
          ? BrandColors.red.withValues(alpha: .12)
          : BrandColors.gold.withValues(alpha: .08),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(
          color: debtOnly
              ? BrandColors.red.withValues(alpha: .4)
              : BrandColors.gold.withValues(alpha: .3),
        ),
      ),
      child: PopupMenuButton<String>(
        key: const Key('dr-tools'),
        tooltip: 'أدوات البحث والفرز',
        onSelected: (v) {
          if (v == 'mode:name') onPhoneMode(false);
          if (v == 'mode:phone') onPhoneMode(true);
          if (v.startsWith('sort:')) onSortBy(v.substring(5));
          if (v == 'debt') onDebtOnly(!debtOnly);
          if (v == 'archived') onShowArchived(!showArchived);
        },
        itemBuilder: (context) => [
          CheckedPopupMenuItem(
            key: const Key('dr-mode-name'),
            value: 'mode:name',
            checked: !phoneMode,
            child: const Text('بحث بالاسم', style: TextStyle(fontSize: 12.5)),
          ),
          CheckedPopupMenuItem(
            key: const Key('dr-mode-phone'),
            value: 'mode:phone',
            checked: phoneMode,
            child: const Text(
              'بحث برقم الهاتف',
              style: TextStyle(fontSize: 12.5),
            ),
          ),
          const PopupMenuDivider(height: 6),
          // الأنماط الخمسة من clinicSortLabels حرفياً.
          for (final e in clinicSortLabels.entries)
            CheckedPopupMenuItem(
              key: Key('dr-sort-${e.key}'),
              value: 'sort:${e.key}',
              checked: sortBy == e.key,
              child: Text(e.value, style: const TextStyle(fontSize: 12.5)),
            ),
          const PopupMenuDivider(height: 6),
          CheckedPopupMenuItem(
            key: const Key('dr-filter-debt'),
            value: 'debt',
            checked: debtOnly,
            child: const Text(
              'عليه دين/متبقٍ فقط',
              style: TextStyle(fontSize: 12.5),
            ),
          ),
          CheckedPopupMenuItem(
            key: const Key('dr-filter-archived'),
            value: 'archived',
            checked: showArchived,
            child: const Text(
              'إظهار المؤرشفين',
              style: TextStyle(fontSize: 12.5),
            ),
          ),
        ],
        child: SizedBox(
          width: 40,
          height: 40,
          child: Icon(
            debtOnly ? Icons.filter_alt_rounded : Icons.filter_alt_outlined,
            size: 17,
            color: debtOnly ? BrandColors.redText : BrandColors.goldText,
          ),
        ),
      ),
    );
  }
}

// ── شريط العيادات القابل للطي ────────────────────────────────────────────────
//
//  المشكلة القديمة: بطاقات عمودية بارتفاع 132px تبتلع ثلث اللوح. الحل: وضعان
//  يبدّلهما زرٌّ صغير مع حفظ الحالة محلياً:
//    • مطويّ (افتراضي، ~40px): شريط رقائق أفقي [كل العيادات][اسم · ن مريض]…
//      النقر يبدّل الفلتر بنفس منطق onChanged حرفياً؛ الرقاقة المختارة brand600.
//    • موسّع (~120px): بطاقات العيادات الحالية بالدخل (خلف clinics.sums)
//      والزيارات — سلوكها في التصفية كما هو.
//  البيانات في الوضعين من clinicCards() نفسها.

class _ClinicStrip extends StatelessWidget {
  const _ClinicStrip({
    required this.cards,
    required this.currency,
    required this.selected,
    required this.readonly,
    required this.archived,
    required this.expanded,
    required this.onChanged,
    required this.onToggleExpand,
  });

  final List<ClinicCard> cards;
  final String currency;
  final String? selected;

  /// م205 — أسماء القراءة-فقط: تصل الرقائقَ والبطاقات معاً.
  final Set<String> readonly;

  /// م319 — أسماءٌ مؤرشفة (م170).
  final Set<String> archived;
  final bool expanded;
  final ValueChanged<String?> onChanged;
  final VoidCallback onToggleExpand;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // ── الجسم: رقائق مطويّة أو بطاقات موسّعة (مبدّل سلس) ──
        AnimatedSize(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOut,
          alignment: Alignment.topCenter,
          child: expanded
              ? _ExpandedCards(
                  cards: cards,
                  currency: currency,
                  selected: selected,
                  readonly: readonly,
                  archived: archived,
                  onChanged: onChanged,
                )
              : _CollapsedChips(
                  cards: cards,
                  selected: selected,
                  readonly: readonly,
                  archived: archived,
                  onChanged: onChanged,
                ),
        ),
        // ── زرّ التوسيع/الطي الصغير ──
        InkWell(
          key: const Key('dr-clinic-strip-toggle'),
          onTap: onToggleExpand,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  expanded
                      ? Icons.expand_less_rounded
                      : Icons.expand_more_rounded,
                  size: 15,
                  color: BrandColors.mut2,
                ),
                const SizedBox(width: 4),
                Text(
                  expanded ? 'طيّ العيادات' : 'تفاصيل العيادات',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                    color: BrandColors.mut2,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// الوضع المطويّ — شريط رقائق أفقي مضغوط (~40px): رقاقة «كل العيادات» ثم
/// رقاقة لكل عيادة باسمها وعدد مرضاها. النقر يبدّل الفلتر بنفس منطق onChanged.
class _CollapsedChips extends StatelessWidget {
  const _CollapsedChips({
    required this.cards,
    required this.selected,
    required this.readonly,
    required this.archived,
    required this.onChanged,
  });

  final List<ClinicCard> cards;
  final String? selected;
  final Set<String> readonly;

  /// م319 — أسماءٌ مؤرشفة (م170).
  final Set<String> archived;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context) {
    // م156 — Wrap ملتف بدل السكرول الأفقي (كان متوقفاً بلا وسيلة وصول
    // لبقية العيادات بالفأرة): كل الرقائق ظاهرة دفعةً واحدة، وتلتف
    // لأسطرٍ إضافية عند الكثرة بلا أي تمرير.
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 4, 10, 4),
      child: Wrap(
        spacing: 0,
        runSpacing: 4,
        children: [
          // رقاقة «كل العيادات» — تعيد الفلتر إلى null.
          _ClinicChip(
            keyId: 'dr-clinic-chip-all',
            icon: Icons.grid_view_rounded,
            label: 'كل العيادات',
            selected: selected == null,
            onTap: () => onChanged(null),
          ),
          for (final c in cards)
            _ClinicChip(
              keyId: 'dr-clinic-chip-${c.name}',
              label: c.name,
              // العدّاد المدمج «· ن» = عدد مرضى العيادة (بلا مبالغ فمرئي للكل).
              count: c.patientCount,
              selected: selected == c.name,
              // م205 — بنفس مطابقة الهاتف (بالتشذيب).
              readonly: readonly.contains(c.name.trim()),
              onTap: () => onChanged(selected == c.name ? null : c.name),
            ),
        ],
      ),
    );
  }
}

/// رقاقة عيادة واحدة في الوضع المطويّ — المختارة brand600 كما هو مطلوب.
class _ClinicChip extends StatelessWidget {
  const _ClinicChip({
    required this.keyId,
    required this.label,
    required this.selected,
    required this.onTap,
    this.icon,
    this.count,
    this.readonly = false,
  });

  final String keyId;
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final IconData? icon;
  final int? count;

  /// م205 — قراءة-فقط: نفسُ مفردة الهاتف (رمادي + قفل) — تبقى قابلةً
  /// للنقر للعرض والبحث، والتمايزُ بصريٌّ لا وظيفي (الصدُّ في طبقة
  /// الكتابة كما هو).
  final bool readonly;

  @override
  Widget build(BuildContext context) {
    final Color fg = selected
        ? Colors.white
        : readonly
        ? BrandColors.ink.withValues(alpha: .55)
        : BrandColors.brandText;
    return Padding(
      padding: const EdgeInsetsDirectional.only(end: 6),
      child: Material(
        color: selected
            ? BrandColors.brand600
            : readonly
            ? BrandColors.ink.withValues(alpha: .04)
            : BrandColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(
            color: selected ? BrandColors.brand600 : BrandColors.line,
            width: selected ? 1.2 : .8,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: Key(keyId),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (readonly) ...[
                  Icon(
                    Icons.lock_outline_rounded,
                    size: 12,
                    color: selected ? Colors.white : BrandColors.mut,
                  ),
                  const SizedBox(width: 4),
                ] else if (icon != null) ...[
                  Icon(icon, size: 13, color: fg),
                  const SizedBox(width: 5),
                ],
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    color: fg,
                  ),
                ),
                if (count != null) ...[
                  const SizedBox(width: 5),
                  Text(
                    '· $count',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: selected
                          ? Colors.white.withValues(alpha: .85)
                          : BrandColors.mut,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// الوضع الموسّع — بطاقات العيادات الحالية (~120px) بالدخل خلف clinics.sums
/// والزيارات. النقر على البطاقة يبدّل الفلتر تماماً كالوضع القديم.
class _ExpandedCards extends StatelessWidget {
  const _ExpandedCards({
    required this.cards,
    required this.currency,
    required this.selected,
    required this.readonly,
    required this.archived,
    required this.onChanged,
  });

  final List<ClinicCard> cards;
  final String currency;
  final String? selected;
  final Set<String> readonly;

  /// م319 — أسماءٌ مؤرشفة (م170).
  final Set<String> archived;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context) {
    // م155 — بطاقات صفّية عمودية بهوية الخزينة (م154) بدل الشريط الأفقي:
    // صفٌّ لكل عيادة بمعلوماتها، وسقفُ ارتفاعٍ يمرّر القائمة عند الكثرة.
    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 236),
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
        children: [
          // بطاقة «كل العيادات» تبقى خياراً (تعيد الفلتر إلى null).
          _AllClinicsCard(
            selected: selected == null,
            onTap: () => onChanged(null),
          ),
          for (final c in cards) ...[
            const SizedBox(height: 6),
            _ClinicCard(
              card: c,
              currency: currency,
              selected: selected == c.name,
              readonly: readonly.contains(c.name.trim()),
              archived: archived.contains(c.name.trim()),
              onTap: () => onChanged(selected == c.name ? null : c.name),
            ),
          ],
        ],
      ),
    );
  }
}

/// بطاقة «كل العيادات» — خيار العودة لعرض كل المرضى.
class _AllClinicsCard extends StatelessWidget {
  const _AllClinicsCard({required this.selected, required this.onTap});

  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    // م155 — صفٌّ بهوية الخزينة بدل البطاقة العمودية الصغيرة.
    final Color border = selected ? BrandColors.brand600 : BrandColors.line;
    return Material(
      color: selected
          ? BrandColors.brand600.withValues(alpha: .08)
          : BrandColors.surface,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: border, width: selected ? 1.2 : .8),
      ),
      child: InkWell(
        key: const Key('dr-clinic-card-all'),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            children: [
              Icon(
                Icons.grid_view_rounded,
                size: 16,
                color: selected ? BrandColors.brand600 : BrandColors.brand,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'كل العيادات',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    color: BrandColors.brandText,
                  ),
                ),
              ),
              Text(
                'عرض كل المرضى',
                style: TextStyle(fontSize: 10.5, color: BrandColors.mut2),
              ),
              if (selected) ...[
                const SizedBox(width: 6),
                Icon(
                  Icons.check_circle_rounded,
                  size: 15,
                  color: BrandColors.brand600,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// بطاقة عيادة مكتبية مضغوطة — توأم إحصاءات بطاقة الهاتف: عدد المرضى،
/// «X زيارة هذا الشهر»، والدخل خلف صلاحية clinics.sums (كالهاتف تماماً).
class _ClinicCard extends StatelessWidget {
  const _ClinicCard({
    required this.card,
    required this.currency,
    required this.selected,
    required this.onTap,
    this.archived = false,
    this.readonly = false,
  });

  final ClinicCard card;
  final String currency;
  final bool selected;
  final VoidCallback onTap;

  /// م205 — قراءة-فقط: مفردةُ الهاتف نفسها (رمادي + قفل + «قراءة فقط»).
  final bool readonly;

  /// م319 — اسمٌ قديمٌ مؤرشف (عرضٌ تاريخيٌّ — م170). كان يظهر بلا علامةٍ
  /// فيبدو عيادةً نشطة.
  final bool archived;

  @override
  Widget build(BuildContext context) {
    final n = formatNumber;
    // م155 — صفٌّ بهوية الخزينة (توأم بوابة الهاتف الجديدة): قرص أيقونة
    // + الاسم وسطر الإحصاء يميناً، والدخل بصلاحيته يساراً؛ يبرز بلون
    // العلامة عند الاختيار كفلترٍ قائم.
    final Color border = selected ? BrandColors.brand600 : BrandColors.line;
    return Material(
      color: selected
          ? BrandColors.brand600.withValues(alpha: .06)
          : readonly
          ? BrandColors.ink.withValues(alpha: .04)
          : BrandColors.surface,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: border, width: selected ? 1.2 : .8),
      ),
      child: InkWell(
        key: Key('dr-clinic-card-${card.name}'),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 18),
          child: Row(
            children: [
              // ① قرص الأيقونة — قفلٌ رمادي للقراءة-فقط (كالهاتف حرفياً).
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: readonly
                      ? BrandColors.ink.withValues(alpha: .08)
                      : const Color.fromRGBO(27, 94, 71, .1),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Icon(
                  readonly
                      ? Icons.lock_outline_rounded
                      : Icons.home_work_outlined,
                  size: 18,
                  color: readonly ? BrandColors.mut : BrandColors.brand,
                ),
              ),
              const SizedBox(width: 8),
              // ② الاسم + سطر الإحصاء الخفيف.
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            card.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w800,
                              color: readonly
                                  ? BrandColors.ink.withValues(alpha: .55)
                                  : BrandColors.brandText,
                            ),
                          ),
                        ),
                        if (archived) ...[
                          const SizedBox(width: 6),
                          Container(
                            key: Key('dr-clinic-arch-badge-${card.name}'),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: BrandColors.line.withValues(alpha: .6),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              'مؤرشفة',
                              style: TextStyle(
                                fontSize: 9,
                                fontWeight: FontWeight.w800,
                                color: BrandColors.mut,
                              ),
                            ),
                          ),
                        ],
                        if (readonly) ...[
                          const SizedBox(width: 6),
                          Container(
                            key: Key('dr-clinic-ro-badge-${card.name}'),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: BrandColors.ink.withValues(alpha: .07),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              'قراءة فقط',
                              style: TextStyle(
                                fontSize: 9,
                                fontWeight: FontWeight.w800,
                                color: BrandColors.ink.withValues(alpha: .6),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 1),
                    Text(
                      '${card.patientCount} مريض · '
                      '${card.visitCount} زيارة هذا الشهر',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        height: 1.2,
                        color: BrandColors.ink.withValues(alpha: .65),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              // ③ الدخل الشهري — خلف صلاحيته المستقلة (م125 كما كان).
              if (staffAllowed('clinics.sums'))
                Text(
                  '${n(card.income)} $currency',
                  textDirection: TextDirection.ltr,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w900,
                    color: BrandColors.goldText,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              const SizedBox(width: 6),
              Icon(
                selected
                    ? Icons.check_circle_rounded
                    : Icons.chevron_left_rounded,
                size: 17,
                color: selected ? BrandColors.brand600 : BrandColors.mut2,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ── شريط التحديد الجماعي (م75) ────────────────────────────────────────────────

class _SelectionBar extends StatelessWidget {
  const _SelectionBar({
    required this.rows,
    required this.selectedKeys,
    required this.pkeyOf,
    required this.onExit,
    required this.onArchive,
    required this.onUnarchive,
  });

  final List<ClinicPatientRow> rows;
  final Set<String> selectedKeys;
  final String Function(ClinicPatientRow) pkeyOf;
  final VoidCallback onExit;
  final VoidCallback onArchive;
  final VoidCallback onUnarchive;

  @override
  Widget build(BuildContext context) {
    final sel = [
      for (final p in rows)
        if (selectedKeys.contains(pkeyOf(p))) p,
    ];
    // يعرض «إلغاء الأرشفة» حين يكون كل المحدَّدين مؤرشفين، و«أرشفة» عداه.
    final allArchived = sel.isNotEmpty && sel.every((p) => p.archived);
    return Container(
      margin: const EdgeInsets.fromLTRB(10, 6, 10, 4),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      decoration: BoxDecoration(
        color: BrandColors.brand600.withValues(alpha: .1),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          IconButton(
            key: const Key('dr-sel-exit'),
            visualDensity: VisualDensity.compact,
            onPressed: onExit,
            icon: const Icon(Icons.close_rounded, size: 18),
          ),
          Expanded(
            child: Text(
              'محدَّد: ${sel.length}',
              style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          if (allArchived)
            FilledButton.icon(
              key: const Key('dr-sel-unarchive'),
              style: FilledButton.styleFrom(
                backgroundColor: BrandColors.brand600,
                visualDensity: VisualDensity.compact,
              ),
              onPressed: sel.isEmpty ? null : onUnarchive,
              icon: const Icon(Icons.unarchive_rounded, size: 15),
              label: const Text(
                'إلغاء الأرشفة',
                style: TextStyle(fontSize: 12),
              ),
            )
          else
            FilledButton.icon(
              key: const Key('dr-sel-archive'),
              style: FilledButton.styleFrom(
                backgroundColor: BrandColors.red,
                visualDensity: VisualDensity.compact,
              ),
              onPressed: sel.isEmpty ? null : onArchive,
              icon: const Icon(Icons.archive_rounded, size: 15),
              label: const Text('أرشفة', style: TextStyle(fontSize: 12)),
            ),
        ],
      ),
    );
  }
}

// ── حالة القائمة الفارغة ──────────────────────────────────────────────────────

class _EmptyList extends StatelessWidget {
  const _EmptyList({required this.hasQuery});
  final bool hasQuery;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            hasQuery ? Icons.search_off_rounded : Icons.people_outline_rounded,
            size: 40,
            color: BrandColors.faint,
          ),
          const SizedBox(height: 10),
          Text(
            hasQuery ? 'لا نتائج مطابقة' : 'لا مرضى مسجلين',
            style: TextStyle(fontSize: 13, color: BrandColors.mut),
          ),
          if (hasQuery) ...[
            const SizedBox(height: 4),
            Text(
              'جرّب تعديل البحث أو الفلتر',
              style: TextStyle(fontSize: 11.5, color: BrandColors.faint),
            ),
          ],
        ],
      ),
    );
  }
}

// ── بند مريض في القائمة ──────────────────────────────────────────────────────

class _PatientTile extends StatefulWidget {
  const _PatientTile({
    required this.row,
    required this.fileCode,
    required this.currency,
    required this.isSelected,
    required this.isKeyboardFocused,
    required this.selectMode,
    required this.isChecked,
    required this.onTap,
    required this.onLongPress,
  });

  final ClinicPatientRow row;
  final String fileCode;
  final String currency;
  final bool isSelected;
  final bool isKeyboardFocused;
  final bool selectMode;
  final bool isChecked;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  State<_PatientTile> createState() => _PatientTileState();
}

class _PatientTileState extends State<_PatientTile> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final p = widget.row;
    final agg = p.agg;
    final active = widget.isChecked || widget.isSelected;
    final bg = active
        ? BrandColors.brand600.withValues(alpha: .075)
        : _hovered
        ? BrandColors.brand600.withValues(alpha: .035)
        : BrandColors.surface;
    final border = widget.isChecked || widget.isSelected
        ? BrandColors.brand600.withValues(alpha: .55)
        : widget.isKeyboardFocused
        ? BrandColors.goldDark.withValues(alpha: .55)
        : BrandColors.line;
    final lastDate = agg.lastDate.isEmpty ? '—' : agg.lastDate;

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      cursor: SystemMouseCursors.click,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: Key('dr-patient-card-${agg.name}'),
          borderRadius: BorderRadius.circular(16),
          onTap: widget.onTap,
          onLongPress: widget.onLongPress,
          child: Container(
            margin: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: border, width: active ? 1.3 : .8),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: .035),
                  blurRadius: 4,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            child: Row(
              children: [
                // توأم بطاقة الهاتف: الأفاتار عند اليمين، وقيمة الزيارة
                // عند اليسار. في وضع التحديد تظهر الدائرة مكان الأفاتار.
                if (widget.selectMode)
                  Icon(
                    widget.isChecked
                        ? Icons.check_circle_rounded
                        : Icons.radio_button_unchecked_rounded,
                    size: 33,
                    color: widget.isChecked
                        ? BrandColors.brand600
                        : BrandColors.mut2,
                  )
                else
                  CircleAvatar(
                    radius: 17,
                    backgroundColor: BrandColors.brand600.withValues(
                      alpha: .10,
                    ),
                    child: Icon(
                      Icons.person_rounded,
                      size: 17,
                      color: BrandColors.brand600,
                    ),
                  ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              agg.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w800,
                                color: BrandColors.brandText,
                              ),
                            ),
                          ),
                          if (p.archived) ...[
                            const SizedBox(width: 5),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 5,
                                vertical: 1,
                              ),
                              decoration: BoxDecoration(
                                color: BrandColors.mut2.withValues(alpha: .13),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                'مؤرشف',
                                style: TextStyle(
                                  fontSize: 9,
                                  fontWeight: FontWeight.w600,
                                  color: BrandColors.mut2,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text(
                        '${widget.fileCode.isEmpty ? '' : 'ملف ${widget.fileCode} • '}${agg.visitCount} زيارة • آخر: $lastDate',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 10.5,
                          color: BrandColors.mut2,
                        ),
                      ),
                      if (agg.identity.isNotEmpty && agg.phone.isNotEmpty)
                        Text(
                          agg.phone,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textDirection: TextDirection.ltr,
                          style: TextStyle(
                            fontSize: 10,
                            color: BrandColors.mut2,
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 5),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      formatNumber(agg.total),
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                        color: BrandColors.goldDark,
                      ),
                    ),
                    Text(
                      widget.currency,
                      style: TextStyle(fontSize: 10.5, color: BrandColors.mut2),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
