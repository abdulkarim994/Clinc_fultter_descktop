/// ============================================================================
///  م99 — قسم «كشف مالي»: الكشف بمدى تاريخي وفلترة متعددة وطباعة/تصدير
/// ============================================================================
///
///  رابعُ أقسام المالية (بجانب الخزينة والديون والأرباح)، بطلب المالك:
///  كشفٌ إجمالي للعيادات بمدى «من/إلى»، وفلترةٍ **متعددة الاختيار**
///  بالعيادات والفئات (كاش/تحويل/تركيبات/دين + أي طريقة دفعٍ مُعرَّفة)،
///  وبحثٍ بالاسم، وإجماليٍ أسفل، وطباعةٍ/تصدير PDF — بنفس هوية تفصيل
///  الخزينة (الكاش والتحويل).
///
///  المنطق كلُّه في `statement_logic.financialStatement` (نقيٌّ ومختبَر)؛
///  هذا الملف واجهةٌ صرفة فوقه، والأحدثُ إضافةً أولاً.
///
///  م360 — «كشف الحساب = كلُّ ما يدخل الخزينة» (قرار المالك): التركيبات
///  بكامل قيمتها ودفعاتُ ديونها والتحاليل صارت في الكشف بقواعد الخزينة
///  نفسها، والفلاتر بُعدان (طريقة الدفع + النوع)، وسطرُ تفصيلٍ تحت
///  الإجمالي (كاش/تحويل/منها تحاليل). الأعمدةُ الستة كما هي.
library;

import 'financial_changes.dart';
import 'dart:convert';
import '../../core/theme/phone_glass_theme.dart';
import '../../core/money.dart' show toCents, fromCents, shareCents;
import '../../core/widgets/full_text_toast.dart';


import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/utils/js_compat.dart';
import '../desktop/desktop_gate.dart' show isDesktopUi;
import '../desktop/widgets/desktop_dialogs.dart' show showDesktopDialog;
import '../print/print_service.dart' show loadPdfBrand, printOrSharePdf;
import '../print/reports.dart' show simpleTablePdf;
import '../print/treatment_tables.dart' show formatNumber;
import '../records/home_logic.dart' show kNoClinic;
import 'money_tables.dart'
    show scopedDebtReadsProvider;
import 'scoped_money_reads.dart'
    show
        statementFetchRange,
        statementPatientExact,

        statementPatientScoped,
        statementTables;
import 'statement_logic.dart';
import '../../widgets/app_skeleton.dart';
import '../appointments/appointments_range.dart' show apptRangeFetcherProvider;
import '../../data/sync/money_coverage.dart' show loadStatementRange, moneyMonthsOfClosed, moneyCoverage;
import '../../data/sync/range_fetch.dart' show RangeLoadResult;
import 'finance_screen.dart' show financeRevProvider;
import '../appointments/appointments_tab.dart' show apptRevProvider;
import '../patients/patients_tab.dart' show patientsRevProvider;
import '../../core/widgets/app_toast.dart' show showAppToast;

/// صفُّ الجدول المسطّح (م178/ب) + النوع (م360).
typedef _StRow = ({
  String id,
  String clinic,
  String date,
  String name,
  String payment,
  String service,
  String kind,
  num amount,
});

// Selection and print state should not repeat date-range SQL or regroup
// historical payments. This provider never initiates a network operation.
typedef _Filters=({String from,String to,String name,String clinics,String categories});
final _statementGroups=Provider.autoDispose.family<List<StatementGroup>,_Filters>((ref,q){
  ref.watch(financeRevProvider);
  ref.watch(patientsRevProvider);
  ref.watch(apptRevProvider);
  ref.watch(accountEpochProvider);
  final clinics=(jsonDecode(q.clinics) as List).cast<String>().toSet();
  final categories=(jsonDecode(q.categories) as List).cast<String>().toSet();
  final src=statementTables(ref.watch(reposProvider),from:q.from,to:q.to,
      scopedDebts:ref.watch(scopedDebtReadsProvider),nameQuery:q.name,clinics:clinics);
  return financialStatement(src.records,src.prosthetics,src.debts,
      from:q.from,to:q.to,clinics:clinics,categories:categories,nameQuery:q.name,
      includeRefunds:true);
});

class StatementSection extends ConsumerStatefulWidget {
  const StatementSection({super.key});

  @override
  ConsumerState<StatementSection> createState() => _StatementSectionState();
}

class _StatementSectionState extends ConsumerState<StatementSection> {
  final _nameCtl = TextEditingController();
  late String _from;
  late String _to;
  final Set<String> _clinics = {}; // فارغ = الكل
  final Set<String> _cats = {}; // فارغ = الكل
  bool _printing = false;

  // م445 — وضع تحديد محلي للعرض فقط: لا يكتب على صفوف الكشف ولا يغير
  // فلاتره أو مجاميعه. المعرف من statement_logic ثابت لكل حركة.
  final Set<String> _selectedRowIds = <String>{};
  num? _selectedPercent;


  @override
  void initState() {
    super.initState();
    _from = getCurrentDate();
    _to = _from;
  }

  @override
  void dispose() {
    _request++;
    _nameCtl.dispose();
    super.dispose();
  }

  String _nameQuery = '';
  int _request = 0;
  bool _ready = false;
  bool _loading = false;
  String? _failure;

  void _resetResults() {
    _request++;
    _ready = _loading = false;
    _failure = null;
    _selectedRowIds.clear();
    _selectedPercent = null;
  }

  void _onSearchChanged(String text) {
    if (_ready || _loading || _failure != null) setState(_resetResults);
    _nameQuery = text.trim();
  }

  Future<void> _showStatement() async {
    if (_loading) return;
    final contextAtStart = ref.read(syncContextProvider);
    final fetcher = ref.read(apptRangeFetcherProvider);
    final months = moneyMonthsOfClosed(_from, _to);
    final name = _nameQuery;
    final repos = ref.read(reposProvider);
    setState(() {
      _resetResults();
      _loading = true;
    });
    final request = _request;
    bool current() => mounted && request == _request &&
        identical(ref.read(syncContextProvider), contextAtStart) &&
        !contextAtStart.isStaleEpoch;
    String? failure;
    try {
      if (months == null) throw const FormatException();
      if (fetcher != null && !moneyCoverage(contextAtStart, fetcher, months,
          statement: (from: _from, to: _to)).covered) {
        if (statementPatientScoped(name) && statementPatientExact(repos, name)) {
          final id = repos.patients.profileCandidates(name).single['id'] as String;
          final result = await ref.read(syncEngineProvider).fetchPatientHistoryOutcome(key: id);
          if (!result.ok || result.capped) failure = 'تعذّر تحميل كامل سجل المريض';
        } else if (statementFetchRange(_from, _to).capped) {
          failure = 'اختر فترة لا تتجاوز 12 شهراً';
        } else {
          final result = await loadStatementRange(contextAtStart, fetcher, _from, _to, current: current);
          if (result != RangeLoadResult.loaded) {
            failure = 'تعذّر استكمال بيانات الفترة';
          }
        }
        if (current()) ref.read(financeRevProvider.notifier).state++;
      }
    } catch (_) {
      failure = 'تعذّر تحميل الكشف. تحقق من الاتصال وأعد المحاولة';
    }
    if (!current()) return;
    setState(() {
      _loading = false;
      _failure = failure;
      _ready = failure == null;
    });
  }

  void _toggleSelection(_StRow row) {
    setState(() {
      if (!_selectedRowIds.add(row.id)) _selectedRowIds.remove(row.id);
      if (_selectedRowIds.isEmpty) _selectedPercent = null;
    });
  }

  void _clearSelection() => setState(() {
        _selectedRowIds.clear();
        _selectedPercent = null;
      });

  Future<void> _pickSelectedPercent(num selectedTotal) async {
    final ctl = TextEditingController(
        text: _selectedPercent == null ? '' : _selectedPercent!.toString());
    final result = await showDialog<num>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('حساب نسبة من المحدد'),
        content: TextField(
          key: const Key('st-selected-percent-input'),
          controller: ctl,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(
            labelText: 'النسبة المئوية',
            hintText: 'مثال: 40',
            suffixText: '%',
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('إلغاء')),
          FilledButton(
            key: const Key('st-selected-percent-confirm'),
            onPressed: () {
              final v = num.tryParse(ctl.text.trim().replaceAll(',', '.'));
              if (v == null || v < 0 || v > 100) return;
              Navigator.pop(ctx, v);
            },
            child: const Text('حساب'),
          ),
        ],
      ),
    );
    ctl.dispose();
    if (result != null && mounted) setState(() => _selectedPercent = result);
  }

  bool get _multiDay => _from != _to;

  String _fmt(DateTime d) => '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  /// م109 — منتقي مدى واحد بدل زرَّي «من/إلى» (تبسيط الرأس).
  Future<void> _pickRange() async {
    final picked = await showDateRangePicker(
      context: context,
      initialDateRange: DateTimeRange(
          start: DateTime.parse(_from), end: DateTime.parse(_to)),
      firstDate: DateTime(2020),
      lastDate: DateTime.now(),
      locale: const Locale('ar'),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _resetResults();
      _from = _fmt(picked.start);
      _to = _fmt(picked.end);
    });
  }

  /// م109 — عدد الفلاتر المفعلة (شارة زر الفلاتر).
  int get _activeFilters => _clinics.length + _cats.length;

  /// م109 — ورقة الفلاتر السفلية: رقائق العيادة والفئة متعددة الاختيار
  /// (كانت صفين دائمين في الرأس — طلب المالك تجميعها وتبسيطها).
  Future<void> _openFilters() async {
    // نسخة الكمبيوتر: الفلاتر نفسها في حوار مركزي بدل الورقة السفلية.
    if (isDesktopUi(context)) {
      await showDesktopDialog<void>(
        context,
        title: 'الفلاتر',
        width: 460,
        builder: _filtersBody,
      );
      if (mounted) setState(() {});
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: _filtersBody,
    );
    if (mounted) setState(() {});
  }

  Widget _filtersBody(BuildContext context) => StatefulBuilder(
        builder: (context, setSheet) => Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                Expanded(
                  child: Text('الفلاتر',
                      style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w800,
                          color: GlassColors.of(context).brandText)),
                ),
                if (_activeFilters > 0)
                  TextButton(
                    key: const Key('st-clear-filters'),
                    onPressed: () => setSheet(() => setState(() {
                          if (!_ready) _resetResults();
                          _selectedRowIds.clear();
                          _clinics.clear();
                          _cats.clear();
                        })),
                    child: const Text('مسح الكل',
                        style: TextStyle(fontSize: 12)),
                  ),
              ]),
              const SizedBox(height: 4),
              _chipRow('العيادة', _clinicOptions, _clinics, 'st-clinic',
                  refresh: () => setSheet(() {})),
              const SizedBox(height: 8),
              // م360 — بُعدان في مجموعةٍ واحدة (_cats): طريقةُ الدفع والنوع.
              _chipRow('طريقة الدفع', _payOptions, _cats, 'st-cat',
                  refresh: () => setSheet(() {})),
              const SizedBox(height: 8),
              _chipRow('النوع', kStatementKinds, _cats, 'st-cat',
                  refresh: () => setSheet(() {})),
              const SizedBox(height: 8),
            ],
          ),
        ),
      );

  List<String> get _clinicOptions {
    final cfg = ref.read(appConfigProvider);
    return [
      if (cfg['clinics'] is List)
        for (final c in cfg['clinics'] as List) '$c',
      kNoClinic,
    ];
  }

  /// طرقُ الدفع المُعرَّفة في الإعدادات (رقائق البُعد الأول).
  /// م360 — «تركيبات/دين» لم تعد هنا: النوعُ بُعدٌ مستقل ([kStatementKinds]).
  List<String> get _payOptions {
    final cfg = ref.read(appConfigProvider);
    return {
      if (cfg['payments'] is List)
        for (final p in cfg['payments'] as List) '$p',
    }.toList();
  }

  void _snack(String m) =>
      showAppToast(context, m);

  Future<void> _print() async {
    if (_printing) return;
    setState(() => _printing = true);
    try {
      final repos = ref.read(reposProvider);
      final cur = ref.read(currencyProvider);
      final n = formatNumber;
      final src = statementTables(repos, from:_from, to:_to,
          scopedDebts:ref.read(scopedDebtReadsProvider),nameQuery:_nameQuery,clinics:_clinics);
      final groups = financialStatement(
        src.records,
        src.prosthetics,
        src.debts,
        from: _from,
        to: _to,
        clinics: _clinics,
        categories: _cats,
        nameQuery: _nameQuery,
      );
      final tot = statementTotals(groups);
      final rows = <List<String>>[
        for (final g in groups)
          for (final p in g.patients)
            [
              p.date,
              p.name,
              g.clinic,
              p.kind,
              p.payment,
              '${n(p.amount)} $cur',
            ],
      ];
      final fonts = await loadPdfBrand(ref);
      final filters = <String>[
        if (_clinics.isNotEmpty) 'العيادات: ${_clinics.join('، ')}',
        if (_cats.isNotEmpty) 'الفئات: ${_cats.join('، ')}',
        if (_nameQuery.trim().isNotEmpty) 'بحث: ${_nameQuery.trim()}',
      ];
      final breakdown = 'كاش ${n(tot.cash)} • تحويل ${n(tot.xfer)}'
          '${tot.analyses != 0 ? ' • منها إيرادات إضافية ${n(tot.analyses)}' : ''}';
      final bytes = await simpleTablePdf(
        fonts,
        title: 'كشف مالي من $_from إلى $_to',
        subtitle: filters.isEmpty
            ? 'كل ما يدخل الخزينة — كل العيادات والأنواع وطرق الدفع'
            : filters.join('  •  '),
        headers: const [
          'التاريخ',
          'الاسم',
          'العيادة',
          'النوع',
          'طريقة الدفع',
          'المبلغ',
        ],
        rows: rows,
        totRow: ['الإجمالي', breakdown, '', '', '', '${n(tot.grand)} $cur'],
      );
      if (!mounted) return;
      final msg = await printOrSharePdf(
        ref.read(dbDirProvider),
        bytes,
        'statement_${_from}_$_to.pdf',
        auditDb: ref.read(localDbProvider),
        auditEntity: 'statement',
        auditId: '${_from}_$_to',
        context: context);
      if (mounted) _snack(msg);
    } catch (e) {
      if (mounted) {
        // م377 — بلا `$e` (قاعدةُ م94).
        _snack('تعذّرت الطباعة — تأكّد من وجود مساحةٍ كافيةٍ وأعد المحاولة.');
      }
    } finally {
      if (mounted) setState(() => _printing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(syncContextProvider, (previous, next) {
      if (!identical(previous, next)) setState(_resetResults);
    });
    final cur = ref.watch(currencyProvider);
    final n = formatNumber;
    final groups=_ready ? ref.watch(_statementGroups((
      from:_from,to:_to,name:_nameQuery,clinics:jsonEncode(_clinics.toList()..sort()),
      categories:jsonEncode(_cats.toList()..sort())
    ))) : const <StatementGroup>[];
    // م360 — المجاميع بالقروش الصحيحة مع توزيعها (كاش/تحويل/منها تحاليل).
    final tot = statementTotals(groups);
    final grand = tot.grand;
    // م178/ب — تسطيح المجموعات إلى صفوفٍ مفردة (العيادة عمود): ترتيب
    // المجموعات وصفوفها محفوظ كما يعيده financialStatement (الأحدث
    // إنشاءً أولاً) — العرضُ وحده تغيّر لا المنطق.
    final rows = <_StRow>[
      for (final g in groups)
        for (final p in g.patients)
          (
            id: p.id,
            clinic: g.clinic,
            date: p.date,
            name: p.name,
            payment: p.payment,
            service: p.service,
            kind: p.kind,
            amount: p.amount,
          ),
    ];

    // م445 — الحساب بالقروش الصحيحة دائماً: لا double/fold على المال.
    final selectedRows = [
      for (final r in rows)
        if (_selectedRowIds.contains(r.id)) r,
    ];
    final selectedTotal = fromCents(
      selectedRows.fold<int>(0, (sum, r) => sum + toCents(r.amount)),
    );
    final pct = _selectedPercent;
    final percentValue = pct == null
        ? null
        : fromCents(shareCents(toCents(selectedTotal), pct));

    return Column(
      children: [
        if (_ready) const FinancialSourceNote(server: false),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 4, 14, 0),
          // م109 — رأسٌ بصفٍّ واحد (كان أربعة): بحث + مدى واحد + فلاتر
          // بورقة سفلية بشارة عدّ + طباعة — كل الوظائف كما هي.
          child: Row(children: [
            Expanded(
              child: SizedBox(
                height: 38,
                child: TextField(
                  key: const Key('st-search'),
                  controller: _nameCtl,
                  onChanged: _onSearchChanged,
                  style: const TextStyle(fontSize: 12),
                  decoration: InputDecoration(
                    hintText: 'بحث بالاسم',
                    prefixIcon:
                        const Icon(Icons.search_rounded, size: 17),
                    isDense: true,
                    contentPadding:
                        const EdgeInsets.symmetric(horizontal: 10),
                    filled: true,
                    fillColor: GlassColors.of(context).surface2,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide(color: GlassColors.of(context).line),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 6),
            _headerBtn(
              key: const Key('st-range'),
              onTap: _pickRange,
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.calendar_month_rounded,
                    size: 15, color: GlassColors.of(context).brandIcon),
                const SizedBox(width: 4),
                Text(_rangeLabel,
                    textDirection: TextDirection.ltr,
                    style: const TextStyle(
                        fontSize: 10.5, fontWeight: FontWeight.w800)),
              ]),
            ),
            const SizedBox(width: 6),
            _headerBtn(
              key: const Key('st-filters'),
              onTap: _openFilters,
              child: Stack(clipBehavior: Clip.none, children: [
                Icon(Icons.tune_rounded,
                    size: 17, color: GlassColors.of(context).brandIcon),
                if (_activeFilters > 0)
                  PositionedDirectional(
                    top: -5,
                    end: -7,
                    child: Container(
                      width: 15,
                      height: 15,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                          color: (GlassColors.active(context) ? GlassColors.of(context).red : Color(0xFFEF4444)),
                          shape: BoxShape.circle),
                      child: Text('$_activeFilters',
                          key: const Key('st-filters-count'),
                          textHeightBehavior: const TextHeightBehavior(
                            applyHeightToFirstAscent: false,
                            applyHeightToLastDescent: false,
                          ),
                          style: TextStyle(
                              fontSize: 8.5,
                              height: 1.0,
                              fontWeight: FontWeight.w800,
                              color: GlassColors.active(context)
                                  ? GlassColors.of(context).inkInverse
                                  : Colors.white)),
                    ),
                  ),
              ]),
            ),
            const SizedBox(width: 6),
            Material(
              color: GlassColors.of(context).brand600.withValues(alpha: .08),
              borderRadius: BorderRadius.circular(10),
              child: InkWell(
                key: const Key('st-print'),
                borderRadius: BorderRadius.circular(10),
                onTap: !_ready || _printing ? null : _print,
                child: SizedBox(
                  width: 40,
                  height: 38,
                  child: _printing
                      ? const Padding(
                          padding: EdgeInsets.all(10),
                          child:
                              CircularProgressIndicator(strokeWidth: 2))
                      : Icon(Icons.print_rounded,
                          size: 18, color: GlassColors.of(context).brandIcon),
                ),
              ),
            ),
          ]),
        ),
        if (!_ready) ...[
          FilledButton.icon(
            key: const Key('st-show'),
            onPressed: _loading ? null : _showStatement,
            icon: const Icon(Icons.receipt_long_outlined),
            label: Text(_failure == null ? 'عرض الكشف' : 'إعادة المحاولة'),
          ),
          if (_failure != null) Text(_failure!, textAlign: TextAlign.center),
          if (_loading)
            const Expanded(child: SingleChildScrollView(
              child: AppSkeleton(variant: AppSkeletonVariant.tableRow, itemCount: 6),
            )),
        ] else ...[
        const Divider(height: 14),
        // م178/ب — النتائج **جدول أبيض واحد مسطّح بهوية جدول الخزينة
        // حرفياً** (قرار المالك): لا تجميع بالعيادة ولا مجاميع فرعية —
        // العيادة صارت عموداً، والمجموع العام وحده أسفل الجدول.
        // الأعمدة: التاريخ · الاسم · اسم العيادة · نوع العلاج ·
        // طريقة الدفع (رقاقة) · القيمة.
        Expanded(
          child: groups.isEmpty
              ? Center(
                  child: Text('لا حركات في المدى/الفلاتر المحددة',
                      key: const Key('st-empty'),
                      style: TextStyle(
                          fontSize: 12, color: GlassColors.of(context).mut2)))
              : ListView(
                  key: const Key('st-list'),
                  // م178/ج — هوامش الشاشة أخفّ (كانت 14): العرض المستعاد
                  // يذهب كله فواصلَ بين الأعمدة (طلب المالك).
                  padding: EdgeInsets.fromLTRB(
                      isDesktopUi(context) ? 14 : 6,
                      0,
                      isDesktopUi(context) ? 14 : 6,
                      90),
                  children: [
                    _resultsTable(
                      rows,
                      cur,
                      n,
                      selectedIds: _selectedRowIds,
                      onToggle: _toggleSelection,
                    ),
                  ],
                ),
        ),
        // م445 — شريط التحديد: يظهر فقط بعد ضغط مطوّل وتحديد صف/صفوف.
        // حسابه محلي بالقروش، ولا يكتب أي قيمة في كشف الحساب.
        if (selectedRows.isNotEmpty)
          _selectedSummaryBar(
            count: selectedRows.length,
            total: selectedTotal,
            percent: pct,
            percentValue: percentValue,
            cur: cur,
            n: n,
            onClear: _clearSelection,
            onPercent: () => _pickSelectedPercent(selectedTotal),
          ),
        // ── الإجمالي أسفل (يتبع كل الفلاتر) ──
        Container(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
          decoration: BoxDecoration(
            color: GlassColors.of(context).surface2,
            border: Border(top: BorderSide(color: GlassColors.of(context).line)),
          ),
          child: Row(children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('الإجمالي',
                      style: TextStyle(
                          fontSize: 13, fontWeight: FontWeight.w900)),
                  // م360 — تفصيلُ ما يدخل الخزينة (يتبع الفلاتر نفسها).
                  if (groups.isNotEmpty)
                    Text(
                      'كاش ${n(tot.cash)} • تحويل ${n(tot.xfer)}'
                      '${tot.analyses != 0 ? ' • منها إيرادات إضافية ${n(tot.analyses)}' : ''}',
                      key: const Key('st-breakdown'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w700,
                          color: GlassColors.of(context).mut2),
                    ),
                ],
              ),
            ),
            Text('${n(grand)} $cur',
                key: const Key('st-total'),
                style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w900,
                    color: GlassColors.of(context).goldDark)),
          ]),
        ),
        ],
      ],
    );
  }

  /// م178/ب — جدول النتائج: نسخةٌ حرفية من هوية [TreasuryMovesTable]
  /// (غلاف أبيض بزوايا 12 وحد .8 وحشوة 10، ترويسة `_thStyle`، صفوف
  /// بحشوة (8,5) وفواصل بينها، رقاقة دفعٍ ملوّنة، قيمة خضراء بأرقام
  /// جدولية، وتذييل مجموعٍ أخضر) — والكمبيوتر يعانق اليمين بعرضٍ محدود.
  Widget _selectedSummaryBar({
    required int count,
    required num total,
    required num? percent,
    required num? percentValue,
    required String cur,
    required String Function(num) n,
    required VoidCallback onClear,
    required VoidCallback onPercent,
  }) {
    return Container(
      key: const Key('st-selection-bar'),
      margin: const EdgeInsets.fromLTRB(14, 0, 14, 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: GlassColors.of(context).brand600.withValues(alpha: .08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: GlassColors.of(context).brand600.withValues(alpha: .35),
        ),
      ),
      child: Row(
        children: [
          IconButton(
            key: const Key('st-selection-clear'),
            tooltip: 'إلغاء التحديد',
            onPressed: onClear,
            icon: const Icon(Icons.close_rounded, size: 19),
            visualDensity: VisualDensity.compact,
          ),
          const SizedBox(width: 4),
          Expanded(
            child: Text(
              '$count صف · ${n(total)} $cur',
              key: const Key('st-selection-total'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w900,
                color: GlassColors.of(context).brandText,
              ),
            ),
          ),
          if (percentValue != null) ...[
            const SizedBox(width: 8),
            Text(
              '${n(percentValue)} $cur',
              key: const Key('st-selection-percent-value'),
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w900,
                color: GlassColors.of(context).green,
              ),
            ),
          ],
          const SizedBox(width: 6),
          OutlinedButton.icon(
            key: const Key('st-selection-percent'),
            onPressed: onPercent,
            icon: const Icon(Icons.percent_rounded, size: 17),
            label: Text(percent == null ? '%' : '${n(percent)}%'),
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
              minimumSize: const Size(0, 34),
              visualDensity: VisualDensity.compact,
            ),
          ),
        ],
      ),
    );
  }

  Widget _resultsTable(
    List<_StRow> rows,
    String cur,
    String Function(num) n, {
    required Set<String> selectedIds,
    required void Function(_StRow) onToggle,
  }) {
    final wide = isDesktopUi(context);
    // م178/ج — تنفّس الأعمدة (طلب المالك: «حس لاصقات ببعض»):
    //   • فاصل **بين كل عمودين** بلا استثناء (كان بين المجموعات فقط،
    //     فالتصقت «اسم العيادة» بـ«نوع العلاج»).
    //   • كل النصوص **متوسطة** في عمودها (كانت تبدأ من اليمين فتلامس
    //     العمود المجاور).
    //   • الأعمدة الثابتة أنحف على الهاتف والتاريخ بلا سنة — والعرض
    //     المستعاد يذهب فواصلَ.
    final fs = wide ? 12.5 : 11.5;
    final wDate = wide ? 86.0 : 44.0;
    final wPay = wide ? 70.0 : 50.0;
    final wVal = wide ? 92.0 : 58.0;
    final gap = wide ? 12.0 : 8.0;

    /// التاريخ: كامل على الكمبيوتر، ومختصر (MM-DD) على الهاتف.
    String dateOf(String d) =>
        wide || d.length < 10 ? d : d.substring(5);

    /// ترويسة عمود متوسطة النص داخل FittedBox انكماشي (سطر واحد، ونصُّها
    /// كما هو). بلا [width] تُرجع التسمية عارية ليلفّها المنادي بوزنه.
    Widget head(String txt, {double? width}) {
      final label = FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(txt,
            maxLines: 1, textAlign: TextAlign.center, style: _thStyle()),
      );
      return width == null ? label : SizedBox(width: width, child: label);
    }

    /// خلية نصية متوسطة في عمودها.
    // م444/ب — خلية كشف الحساب: النص المقصوص يُكشف كاملاً بالضغط (توأم
    // م444 في الدفتر): إشعار داكن صغير لا توسيع صف.
    Widget cell(String txt, {required double size, Color? color}) => Text(
          txt,
          maxLines: 1,
          textAlign: TextAlign.center,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
              fontSize: size, fontWeight: FontWeight.w700, color: color),
        ).withFullTextOnTap(context, txt);

    final table = Container(
      padding: EdgeInsets.all(wide ? 10 : 6),
      decoration: BoxDecoration(
        color: (GlassColors.active(context) ? GlassColors.of(context).surface.withValues(alpha: .90) : Colors.white),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: GlassColors.of(context).line, width: .8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // ── رأس الأعمدة: التاريخ · الاسم · اسم العيادة · نوع العلاج ·
          //    طريقة الدفع · القيمة — بفاصلٍ بين كل عمودين وتوسيطٍ تام ──
          Padding(
            padding: EdgeInsets.symmetric(
                horizontal: wide ? 8 : 2, vertical: 4),
            child: Row(children: [
              head('التاريخ', width: wDate),
              SizedBox(width: gap),
              Expanded(flex: 3, child: head('الاسم')),
              SizedBox(width: gap),
              Expanded(flex: 3, child: head('اسم العيادة')),
              SizedBox(width: gap),
              Expanded(flex: 3, child: head('نوع العلاج')),
              SizedBox(width: gap),
              head('طريقة الدفع', width: wPay),
              SizedBox(width: gap),
              head('القيمة', width: wVal),
            ]),
          ),
          Divider(height: 1, color: GlassColors.of(context).line),
          for (final r in rows) ...[
            // م445 — ضغط مطوّل يسلّح التحديد، والنقرة البسيطة بعده تضيف أو
            // تزيل صفاً. لا تكتب شيئاً في البيانات — لون عرض محلي فقط.
            GestureDetector(
              key: Key('st-row-${r.id}'),
              behavior: HitTestBehavior.opaque,
              onLongPress: () => onToggle(r),
              onTap: selectedIds.isEmpty ? null : () => onToggle(r),
              child: Container(
                color: selectedIds.contains(r.id)
                    ? GlassColors.of(context).brand600.withValues(alpha: .10)
                    : Colors.transparent,
                child: Padding(
                  padding: EdgeInsets.symmetric(
                      horizontal: wide ? 8 : 2, vertical: 6),
                  child: Row(children: [
                SizedBox(
                  width: wDate,
                  child: Text(dateOf(r.date),
                      textDirection: TextDirection.ltr,
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      style: TextStyle(
                          fontSize: fs - 1,
                          fontWeight: FontWeight.w700,
                          color: GlassColors.of(context).ink,
                          fontFeatures: const [
                            FontFeature.tabularFigures()
                          ])),
                ),
                SizedBox(width: gap),
                Expanded(
                    flex: 3, child: cell(r.name, size: fs)),
                SizedBox(width: gap),
                Expanded(
                  flex: 3,
                  child: cell(r.clinic,
                      size: fs - .5, color: GlassColors.of(context).brandText),
                ),
                SizedBox(width: gap),
                Expanded(
                  flex: 3,
                  // م360 — البيانُ يحمل النوعَ حين لا خدمة (تركيبات/تحاليل/…).
                  child: cell(r.service.isEmpty ? r.kind : r.service,
                      size: fs - .5, color: GlassColors.of(context).strong),
                ),
                SizedBox(width: gap),
                SizedBox(
                    width: wPay,
                    child: Center(child: _payChip(r.payment))),
                SizedBox(width: gap),
                SizedBox(
                  width: wVal,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(n(r.amount),
                        textAlign: TextAlign.center,
                        style: TextStyle(
                            fontSize: fs,
                            fontWeight: FontWeight.w800,
                            color: GlassColors.of(context).green,
                            fontFeatures: const [
                              FontFeature.tabularFigures()
                            ]),
                    ),
                  ),
                ),
              ]),
                ),
              ),
            ),
            Divider(height: 1, color: GlassColors.of(context).line),
          ],
          const SizedBox(height: 8),
          // ── تذييل المجموع (نمط الخزينة: صندوق أخضر خفيف) ──
          Container(
            padding: EdgeInsets.symmetric(
                horizontal: wide ? 10 : 4, vertical: 8),
            decoration: BoxDecoration(
              color: (GlassColors.active(context) ? GlassColors.of(context).brandIcon.withValues(alpha: .08) : const Color.fromRGBO(46, 125, 90, .08)),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                  color: (GlassColors.active(context) ? GlassColors.of(context).brandIcon.withValues(alpha: .25) : const Color.fromRGBO(46, 125, 90, .25))),
            ),
            child: Row(children: [
              SizedBox(
                width: wide ? 90 : 62,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: AlignmentDirectional.centerStart,
                  child: Text('المجموع',
                      maxLines: 1,
                      style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w900,
                          color: GlassColors.of(context).strong)),
                ),
              ),
              const Expanded(child: SizedBox()),
              SizedBox(
                  width: wPay,
                  child: Center(
                      child: Text(cur,
                          style: TextStyle(
                              fontSize: 9.5,
                              color: GlassColors.of(context).strong)))),
              SizedBox(width: gap),
              SizedBox(
                width: wVal,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                      n(fromCents(
                          rows.fold<int>(0, (s, r) => s + toCents(r.amount)))),
                      key: const Key('st-table-total'),
                      textAlign: TextAlign.center,
                      style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w900,
                          color: GlassColors.of(context).green,
                          fontFeatures: [FontFeature.tabularFigures()])),
                ),
              ),
            ]),
          ),
        ],
      ),
    );

    // م154/هـ — الكمبيوتر: الجدول يعانق اليمين بعرضٍ محدود والفراغ
    // يُترك يساراً (قرار المالك)؛ الهاتف بعرضه الكامل.
    return wide
        ? Align(
            alignment: AlignmentDirectional.topStart,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 900),
              child: table,
            ),
          )
        : table;
  }

  /// م178/ب — رقاقة طريقة الدفع بلوني الخزينة حرفياً: الكاش أخضر وغيره
  /// بنّي ذهبي، خلفية 10% وزوايا 8.
  Widget _payChip(String pay) {
    final isCash = pay == 'كاش' || pay == 'نقد' || pay == 'نقدي';
    final color = isCash ? GlassColors.of(context).green : (GlassColors.active(context) ? GlassColors.of(context).orange : const Color(0xFF8A6D1B));
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: .10),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(pay.isEmpty ? '—' : pay,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
              fontSize: 10, fontWeight: FontWeight.w800, color: color)),
    );
  }

  /// م178 — نص ترويسة عمودٍ في جدول النتائج (توأم ترويسات الخزينة).
  TextStyle _thStyle() => TextStyle(
      fontSize: 11, fontWeight: FontWeight.w800, color: GlassColors.of(context).strong);

  /// م109 — نص المدى المضغوط لزر الرأس: يوم واحد = تاريخه، وإلا مدى.
  String get _rangeLabel {
    String dm(String d) =>
        d.length >= 10 ? '${d.substring(8, 10)}/${d.substring(5, 7)}' : d;
    return _multiDay ? '${dm(_from)}–${dm(_to)}' : dm(_from);
  }

  /// م109 — زر رأسٍ موحد الهوية (مدى/فلاتر) بمقاس زر الطباعة نفسه.
  Widget _headerBtn({
    required Key key,
    required VoidCallback onTap,
    required Widget child,
  }) =>
      Material(
        color: GlassColors.of(context).surface2,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          key: key,
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: Container(
            height: 38,
            padding: const EdgeInsets.symmetric(horizontal: 9),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: GlassColors.of(context).line),
            ),
            alignment: Alignment.center,
            child: child,
          ),
        ),
      );

  /// صف رقائق فلترة متعددة الاختيار — «الكل» حين لا تحديد.
  Widget _chipRow(
      String label, List<String> options, Set<String> selected, String keyBase,
      {VoidCallback? refresh}) {
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: Wrap(
        spacing: 6,
        runSpacing: 4,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text('$label:',
                style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: GlassColors.of(context).mut2)),
          ),
          for (final o in options)
            FilterChip(
              key: Key('$keyBase-$o'),
              label: Text(o, style: const TextStyle(fontSize: 11)),
              selected: selected.contains(o),
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              selectedColor: GlassColors.of(context).brand600.withValues(alpha: .16),
              checkmarkColor: GlassColors.of(context).brandIcon,
              onSelected: (on) {
                setState(() {
                  if (!_ready) _resetResults();
                  _selectedRowIds.clear();
                  if (on) {
                    selected.add(o);
                  } else {
                    selected.remove(o);
                  }
                });
                // داخل الورقة السفلية: تحديث حالتها الحية أيضاً.
                refresh?.call();
              },
            ),
        ],
      ),
    );
  }
}
