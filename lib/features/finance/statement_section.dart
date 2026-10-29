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

import '../../core/theme/phone_glass_theme.dart';
import '../../core/money.dart' show toCents, fromCents;
import '../../core/widgets/full_text_toast.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/utils/js_compat.dart';
import '../../data/sync/feature_flags.dart' show statementPagedEnabled;
import 'coverage_banner.dart' show IncompleteTotal, coverageBannerFor;
import 'total_guard.dart';
import '../desktop/desktop_gate.dart' show isDesktopUi;
import '../desktop/widgets/desktop_dialogs.dart' show showDesktopDialog;
import '../print/print_service.dart' show loadPdfBrand, printOrSharePdf;
import '../print/reports.dart' show simpleTablePdf, statementSummaryPdf;
import '../print/treatment_tables.dart' show formatNumber;
import '../records/home_logic.dart' show kNoClinic;
import 'money_tables.dart'
    show scopedDebtReadsProvider, scopedMonthReadsProvider;
import 'scoped_money_reads.dart'
    show
        kStatementDetailCap,
        statementCount,
        statementMonthlyTotals,
        statementMonthsInRange,
        statementPdfShouldSummarize,
        statementTables,
        statementTablesProvider,
        statementTotalsSql;
import 'statement_logic.dart';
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

class StatementSection extends ConsumerStatefulWidget {
  const StatementSection({super.key});

  @override
  ConsumerState<StatementSection> createState() => _StatementSectionState();
}

class _StatementSectionState extends ConsumerState<StatementSection> {
  final _nameCtl = TextEditingController();
  late String _from;
  late String _to;
  // م479 — عددُ صفوفِ المدى (للقرارِ فوقَ السقفِ)، يُحسب عند تغيّرِ المدى فقط.
  int? _rangeCount;
  String? _rangeCountKey;
  // م493 — جلبُ النطاقِ من السحابة: محاولةٌ تلقائيةٌ واحدةٌ لكلِّ مفتاحِ مدى
  // (بلا حلقةٍ)، و«جلبُ» شريطِ التغطيةِ يعيد المحاولةَ يدوياً.
  bool _cloudBusy = false;
  String? _cloudTriedKey;
  String? _cloudKey;
  int _cloudRows = 0;
  // م498 (r4-2) — «جلب المزيد»: موضعُ استئنافٍ لكلِّ جدولٍ من جدولَي الكشف.
  bool _cloudMore = false;
  String? _cloudRecDate;
  String? _cloudRecId;
  String? _cloudProDate;
  String? _cloudProId;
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
    _searchDebounce?.cancel();
    _nameCtl.dispose();
    super.dispose();
  }

  /// م262/ب-4 — مهلةُ بحثٍ بنفس نمط م261 حرفياً (الحلُّ يُنسخ لا يُعاد
  /// اكتشافُه): `setState` لكلِّ حرفٍ كان يُعيد بناءَ جدول الكشف كاملاً.
  Timer? _searchDebounce;

  /// نصُّ البحث **المُطبَّق** بعد المهلة — لا محتوى الحقل لحظةَ الكتابة.
  String _nameQuery = '';

  static const _searchDebounceMs = 280;

  void _onSearchChanged(String _) {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(
      const Duration(milliseconds: _searchDebounceMs),
      () {
        if (!mounted) return;
        setState(() => _nameQuery = _nameCtl.text);
      },
    );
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

  /// م493 — جلبُ نطاقِ الكشفِ من السحابةِ عند فراغِه محلياً (أو بزرِّ
  /// شريطِ التغطيةِ يدوياً): `records` و`prosthetics` (جدولا الكشف) تُدمَجان
  /// بالمسار نفسه، ثم يُبطَل عدّادُ المدى فتُعاد القراءةُ. **لا يحجبُ
  /// شيئاً ولا يرمي** — الشاشةُ معروضةٌ فوراً والبياناتُ تلحق.
  Future<void> _fetchStatementRange({
    bool manual = false,
    bool more = false,
  }) async {
    if (_cloudBusy) return;
    final key = '$_from|$_to';
    if (more && !_cloudMore) return;
    if (!more && !manual && _cloudTriedKey == key) return;
    setState(() {
      _cloudBusy = true;
      if (!more) _cloudTriedKey = key;
    });
    final engine = ref.read(syncEngineProvider);
    var n = 0;
    var recMore = false;
    var proMore = false;
    String? recDate;
    String? recId;
    String? proDate;
    String? proId;
    try {
      if (more) {
        if (_cloudRecId != null) {
          final r = await engine.fetchRangePage(
            entity: 'records',
            from: _from,
            to: _to,
            afterDate: _cloudRecDate,
            afterId: _cloudRecId,
          );
          n += r.merged;
          recMore = r.hasMore;
          recDate = r.afterDate;
          recId = r.afterId;
        }
        if (_cloudProId != null) {
          final r = await engine.fetchRangePage(
            entity: 'prosthetics',
            from: _from,
            to: _to,
            afterDate: _cloudProDate,
            afterId: _cloudProId,
          );
          n += r.merged;
          proMore = r.hasMore;
          proDate = r.afterDate;
          proId = r.afterId;
        }
      } else {
        final r = await engine.fetchRangePage(
            entity: 'records', from: _from, to: _to);
        final p = await engine.fetchRangePage(
            entity: 'prosthetics', from: _from, to: _to);
        n = r.merged + p.merged;
        recMore = r.hasMore;
        proMore = p.hasMore;
        recDate = r.afterDate;
        recId = r.afterId;
        proDate = p.afterDate;
        proId = p.afterId;
      }
    } catch (_) {/* أفضلُ جهدٍ — الجلبُ لا يُسقطُ الكشف */}
    if (!mounted) return;
    setState(() {
      _cloudBusy = false;
      _cloudRows = more ? _cloudRows + n : n;
      _cloudKey = key;
      _cloudMore = recMore || proMore;
      _cloudRecDate = recDate;
      _cloudRecId = recId;
      _cloudProDate = proDate;
      _cloudProId = proId;
      _rangeCount = null;
      _rangeCountKey = null;
    });
  }

  Future<void> _print() async {
    if (_printing) return;
    final guard = assessMoneyRange(
      ref.read(reposProvider).db,
      _from.length >= 7 ? _from.substring(0, 7) : _from,
      _to.length >= 7 ? _to.substring(0, 7) : _to,
    );
    if (!guard.isFinal) {
      _snack('لا يُطبع إجمالي غير مكتمل — اجلب الفترة أولاً');
      return;
    }
    setState(() => _printing = true);
    try {
      final repos = ref.read(reposProvider);
      final cur = ref.read(currencyProvider);
      final n = formatNumber;
      final cfg = ref.read(appConfigProvider);
      final filters = <String>[
        if (_clinics.isNotEmpty) 'العيادات: ${_clinics.join('، ')}',
        if (_cats.isNotEmpty) 'الفئات: ${_cats.join('، ')}',
        if (_nameQuery.trim().isNotEmpty) 'بحث: ${_nameQuery.trim()}',
      ];

      // م479 — فوقَ سقفِ الـ PDF: «ملخّصٌ شهريٌّ» من SQL — **بلا تحميل
      // صفوفٍ** ولا PDF تفصيليٍّ مقطوعٍ أبداً (1-د). عددُ العمليات
      // والمجاميعُ من استعلاماتِ SQL المستقلّةِ، لا من صفوفٍ محمَّلة.
      if (statementPagedEnabled(cfg)) {
        final count = statementCount(repos, from: _from, to: _to);
        if (statementPdfShouldSummarize(count)) {
          final fonts = await loadPdfBrand(ref);
          final tot = statementTotalsSql(
            repos,
            from: _from,
            to: _to,
            clinics: _clinics.isEmpty ? null : _clinics,
            categories: _cats.isEmpty ? null : _cats,
            nameQuery: _nameQuery,
          );
          final monthly = statementMonthlyTotals(
            repos,
            from: _from,
            to: _to,
            clinics: _clinics.isEmpty ? null : _clinics,
            categories: _cats.isEmpty ? null : _cats,
            nameQuery: _nameQuery,
          );
          final bytes = await statementSummaryPdf(
            fonts,
            title: 'ملخص كشف مالي من $_from إلى $_to',
            subtitle: filters.isEmpty
                ? 'ملخص شهري — كل العيادات والأنواع وطرق الدفع'
                : 'ملخص شهري  •  ${filters.join('  •  ')}',
            operationCountLine: 'عدد العمليات: ${n(count)}',
            totalsHeaders: ['البند', 'المبلغ $cur'],
            totalsRows: [
              ['الإجمالي', n(fromCents(tot.grandC))],
              ['كاش', n(fromCents(tot.cashC))],
              ['تحويل', n(fromCents(tot.xferC))],
              ['منها تحاليل', n(fromCents(tot.analysesC))],
            ],
            monthHeaders: const ['الشهر', 'الإجمالي'],
            monthRows: [
              for (final m in monthly) [m.ym, n(fromCents(m.grandC))],
            ],
          );
          if (!mounted) return;
          final msg = await printOrSharePdf(
            ref.read(dbDirProvider),
            bytes,
            'statement_summary_${_from}_$_to.pdf',
            auditDb: ref.read(localDbProvider),
            auditEntity: 'statement',
            auditId: '${_from}_$_to',
            context: context);
          if (mounted) _snack(msg);
          return;
        }
      }

      // م470 — صفوفُ المدى وديونُ مفاتيحِها (برهانُه عند [statementTables])،
      // طازجةً عند الطلب كما كانت. ومخرجُ الطوارئ: المفتاحُ مطفأٌ ⇒ القراءاتُ
      // الكاملةُ الثلاثُ حرفياً.
      final src = ref.read(scopedMonthReadsProvider)
          ? statementTables(repos,
              from: _from,
              to: _to,
              scopedDebts: ref.read(scopedDebtReadsProvider))
          : (
              records: repos.records.getAll(),
              prosthetics: repos.prosthetics.getAll(),
              debts: repos.debts.getAll(),
            );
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
      final breakdown = 'كاش ${n(tot.cash)} • تحويل ${n(tot.xfer)}'
          '${tot.analyses > 0 ? ' • منها تحاليل ${n(tot.analyses)}' : ''}';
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

  /// م479 — واجهةُ «فوقَ السقفِ»: المجاميعُ الكاملةُ (SQL) + تجميعٌ شهريٌّ.
  ///
  /// لا تُحمَّل أيُّ صفوفِ تفاصيلَ. النقرُ على شهرٍ يضيّق المدى إليه
  /// (فيُعرض تفصيلُه إن كان تحتَ السقفِ). المجاميعُ لا تتأثّر بالسقفِ أبداً.
  Widget _buildOverCap(BuildContext context, WidgetRef ref) {
    final repos = ref.watch(reposProvider);
    final cur = ref.watch(currencyProvider);
    final n = formatNumber;
    final guard = assessMoneyRange(
      repos.db,
      _from.length >= 7 ? _from.substring(0, 7) : _from,
      _to.length >= 7 ? _to.substring(0, 7) : _to,
    );
    final tot = statementTotalsSql(
      repos,
      from: _from,
      to: _to,
      clinics: _clinics.isEmpty ? null : _clinics,
      categories: _cats.isEmpty ? null : _cats,
      nameQuery: _nameQuery,
    );
    final count = _rangeCount ?? 0;

    // أشهرُ المدى للتجميعِ (منفصلةٌ في `scoped_money_reads` لتُعاد في الـ PDF).
    final months = statementMonthsInRange(_from, _to);

    return Column(
      children: [
        // شريطُ التنبيهِ الصريحِ.
        Container(
          key: const Key('st-over-cap-note'),
          margin: const EdgeInsets.all(12),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: Colors.amber.withValues(alpha: 0.15),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: Colors.amber),
          ),
          child: Text(
            guard.isFinal
                ? 'هذا المدى يحوي $count عملية — فوق حد العرض ($kStatementDetailCap). '
                    'تُعرض المجاميع الكاملة أدناه، والتفاصيل لكل شهر على حدة.'
                : 'هذا المدى يحوي $count عملية — فوق حد العرض ($kStatementDetailCap). '
                    'تغطية الفترة غير مكتملة، فالإجمالي ليس نهائياً.',
            style: const TextStyle(fontSize: 13),
          ),
        ),
        // المجاميعُ — تُحجب حين التغطيةُ ليست نهائية.
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: guard.isFinal
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text('الإجمالي: ${n(fromCents(tot.grandC))} $cur',
                        style: const TextStyle(
                            fontSize: 18, fontWeight: FontWeight.bold)),
                    const SizedBox(height: 4),
                    Text('كاش: ${n(fromCents(tot.cashC))} $cur'),
                    Text('تحويل: ${n(fromCents(tot.xferC))} $cur'),
                    Text('منها تحاليل: ${n(fromCents(tot.analysesC))} $cur'),
                  ],
                )
              : IncompleteTotal(
                  assessment: guard,
                  onFetch: () => _fetchStatementRange(manual: true),
                ),
        ),
        const Divider(),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: Text('التجميع الشهري — انقر شهراً لعرض تفصيله:',
              style: TextStyle(fontWeight: FontWeight.bold)),
        ),
        // التجميعُ الشهريُّ.
        Expanded(
          child: ListView.builder(
            key: const Key('st-monthly-list'),
            itemCount: months.length,
            itemBuilder: (ctx, i) {
              final month = months[i];
              final mTot = statementTotalsSql(
                repos,
                from: '$month-01',
                to: '$month-31',
                clinics: _clinics.isEmpty ? null : _clinics,
                categories: _cats.isEmpty ? null : _cats,
                nameQuery: _nameQuery,
              );
              return ListTile(
                key: Key('st-month-$month'),
                title: Text(month),
                trailing: Text(
                  moneyTotalText(
                    assessMoneyRange(repos.db, month, month),
                    '${n(fromCents(mTot.grandC))} $cur',
                  ),
                ),
                onTap: () {
                  // تضييقُ المدى إلى الشهرِ — فيُعرض تفصيلُه.
                  setState(() {
                    _from = '$month-01';
                    _to = '$month-31';
                    _rangeCountKey = null; // إعادةُ حسابِ العددِ
                  });
                },
              );
            },
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    // م479 — الكشفُ المحصورُ: إن كان العلَمُ مفعّلاً والمدى فوقَ السقفِ،
    // لا تُحمَّل الصفوفُ أبداً — تُعرض المجاميعُ (SQL) والتجميعُ الشهريُّ.
    // (العلَمُ مطفأٌ افتراضياً ⇒ المسارُ الحاليُّ حرفياً.)
    final cfg = ref.watch(appConfigProvider);
    final pagedOn = statementPagedEnabled(cfg);
    if (pagedOn) {
      final key = '$_from|$_to';
      if (_rangeCountKey != key) {
        final repos = ref.watch(reposProvider);
        _rangeCount = statementCount(repos, from: _from, to: _to);
        _rangeCountKey = key;
      }
      if ((_rangeCount ?? 0) > kStatementDetailCap) {
        return _buildOverCap(context, ref);
      }
      // م493 — المدى فارغٌ محلياً: جرّبِ السحابةَ مرةً واحدةً لكلِّ مدى
      // (بلا حجب — الشاشةُ تُبنى فوراً والجلبُ يلحق في الإطار التالي).
      if ((_rangeCount ?? 0) == 0 && !_cloudBusy && _cloudTriedKey != key) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _fetchStatementRange();
        });
      }
    }

    // م480 — حارسُ التغطيةِ: إن كان جزءٌ من المدى مُخلىً (على السحابةِ)،
    // يُعرض الشريطُ الصريحُ بدلَ الإجماليِّ — لا رقمَ ناقصَ بصمتٍ.
    // (يُفحص دائماً، لا خلفَ علَمٍ — الحارسُ أمانٌ لا ميزةٌ.)
    final rangeFromYm = _from.length >= 7 ? _from.substring(0, 7) : _from;
    final rangeToYm = _to.length >= 7 ? _to.substring(0, 7) : _to;
    final guard =
        assessMoneyRange(ref.watch(reposProvider).db, rangeFromYm, rangeToYm);
    final coverageBanner = coverageBannerFor(
      ref,
      rangeFromYm,
      rangeToYm,
      // م493 — زرُّ «جلب» صار ينفّذ الجلبَ الفعليَّ (كان وعداً في م480).
      () => _fetchStatementRange(manual: true),
    );

    // م230 — من المصدر المذكّر المشترك بدل قراءتين كاملتين في كلِّ إعادةِ
    // بناء. وكشفُ الحساب **يُعاد بناؤه مع كلِّ حرفٍ في حقل الاسم** ومع كلِّ
    // تغييرِ مدّةٍ أو عيادةٍ أو فئة — ولا واحدةٌ منها تُغيّر صفاً.
    // وهذه الشاشةُ مشتركةٌ بين النسختين، فالمكسبُ للاثنين.
    // م470 — والمذكَّرُ صار **مقصوراً على المدى المعروض** بدل التاريخِ كلِّه:
    // `financialStatement` يرشّح `from <= date <= to` أوّلاً، والديونُ لا
    // تُلمس إلا بمفاتيحِ صفوفِ المدى. والمفتاحُ لا يتغيّر مع البحث والفلاتر.
    final src = ref.watch(statementTablesProvider((from: _from, to: _to)));
    final cur = ref.watch(currencyProvider);
    final n = formatNumber;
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
        : fromCents((toCents(selectedTotal) * pct / 100).round());

    return Column(
      children: [
        // م480 — شريطُ التغطيةِ (إن وُجد) فوقَ كلِّ شيءٍ.
        if (coverageBanner != null) coverageBanner,
        // م493 — مؤشرُ الجلبِ وشهادتُه (لا يحجبان العرض — سطرٌ رفيعٌ فقط).
        if (_cloudBusy)
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            child: LinearProgressIndicator(
                key: Key('st-cloud-busy'), minHeight: 2),
          ),
        if (!_cloudBusy &&
            _cloudRows > 0 &&
            _cloudKey == '$_from|$_to')
          Container(
            key: const Key('st-cloud-badge'),
            margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: Colors.green.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(children: [
              const Icon(Icons.cloud_done_outlined,
                  size: 16, color: Colors.green),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'جُلبت من السحابة لنطاق $_from → $_to: $_cloudRows حركة',
                  style: const TextStyle(fontSize: 12),
                ),
              ),
              if (_cloudMore)
                TextButton(
                  key: const Key('st-cloud-more'),
                  onPressed: () =>
                      _fetchStatementRange(manual: true, more: true),
                  style: TextButton.styleFrom(
                    minimumSize: const Size(0, 26),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text('المزيد', style: TextStyle(fontSize: 11)),
                ),
            ]),
          ),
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
                onTap: _printing ? null : _print,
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
              // م479 — الجدولُ نفسه صار المساحةَ القابلةَ للتمرير، وصفوفُه
              // تُبنى بالتحميلِ الكسول (`SliverList`) بدل `Column` + `for`:
              // لا يُبنى إلا ما يُرى — نفسُ نمطِ `_buildOverCap`.
              : _resultsTable(
                  rows,
                  cur,
                  n,
                  selectedIds: _selectedRowIds,
                  onToggle: _toggleSelection,
                  guard: guard,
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
                  if (groups.isNotEmpty && guard.isFinal)
                    Text(
                      'كاش ${n(tot.cash)} • تحويل ${n(tot.xfer)}'
                      '${tot.analyses > 0 ? ' • منها تحاليل ${n(tot.analyses)}' : ''}',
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
            if (guard.isFinal)
              Text('${n(grand)} $cur',
                  key: const Key('st-total'),
                  style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w900,
                      color: GlassColors.of(context).goldDark))
            else
              IncompleteTotal(
                assessment: guard,
                compact: true,
                onFetch: () => _fetchStatementRange(manual: true),
              ),
          ]),
        ),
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
    required MoneyRangeAssessment guard,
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

    // م479 — رأسُ الأعمدة (يبقى فوقَ الصفوفِ، خارجَ التمريرِ الكسول).
    final headerRow = Padding(
      padding: EdgeInsets.symmetric(horizontal: wide ? 8 : 2, vertical: 4),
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
    );

    // م445 — ضغط مطوّل يسلّح التحديد، والنقرة البسيطة بعده تضيف أو
    // تزيل صفاً. لا تكتب شيئاً في البيانات — لون عرض محلي فقط.
    Widget rowWidget(_StRow r) => GestureDetector(
          key: Key('st-row-${r.id}'),
          behavior: HitTestBehavior.opaque,
          onLongPress: () => onToggle(r),
          onTap: selectedIds.isEmpty ? null : () => onToggle(r),
          child: Container(
            color: selectedIds.contains(r.id)
                ? GlassColors.of(context).brand600.withValues(alpha: .10)
                : Colors.transparent,
            child: Padding(
              padding:
                  EdgeInsets.symmetric(horizontal: wide ? 8 : 2, vertical: 6),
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
                Expanded(flex: 3, child: cell(r.name, size: fs)),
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
                    width: wPay, child: Center(child: _payChip(r.payment))),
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
                            ])),
                  ),
                ),
              ]),
            ),
          ),
        );

    // ── تذييل المجموع (نمط الخزينة: صندوق أخضر خفيف) — آخرُ عنصرٍ في
    //    التمرير، ويُبنى مرةً واحدةً بلا صفوف. ──
    final totalBox = Container(
      padding: EdgeInsets.symmetric(horizontal: wide ? 10 : 4, vertical: 8),
      decoration: BoxDecoration(
        color: (GlassColors.active(context)
            ? GlassColors.of(context).brandIcon.withValues(alpha: .08)
            : const Color.fromRGBO(46, 125, 90, .08)),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
            color: (GlassColors.active(context)
                ? GlassColors.of(context).brandIcon.withValues(alpha: .25)
                : const Color.fromRGBO(46, 125, 90, .25))),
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
                guard.isFinal
                    ? n(rows.fold<num>(0, (s, r) => s + r.amount))
                    : withheldTotalLabel(guard.kind),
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
    );

    // م479 — التمريرُ الكسولُ: الرأسُ أولاً، ثم الصفوفُ بـ`SliverList.builder`
    // (لا يُبنى إلا المرئيُّ — نفسُ نمط `_buildOverCap`)، ثم التذييلُ.
    final table = Container(
      padding: EdgeInsets.all(wide ? 10 : 6),
      decoration: BoxDecoration(
        color: (GlassColors.active(context)
            ? GlassColors.of(context).surface.withValues(alpha: .90)
            : Colors.white),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: GlassColors.of(context).line, width: .8),
      ),
      child: CustomScrollView(
        key: const Key('st-list'),
        slivers: [
          SliverToBoxAdapter(child: headerRow),
          SliverToBoxAdapter(
            child: Divider(height: 1, color: GlassColors.of(context).line),
          ),
          SliverList.builder(
            itemCount: rows.length,
            itemBuilder: (ctx, i) => Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                rowWidget(rows[i]),
                Divider(height: 1, color: GlassColors.of(context).line),
              ],
            ),
          ),
          const SliverToBoxAdapter(child: SizedBox(height: 8)),
          SliverToBoxAdapter(child: totalBox),
          // م178/ج — أثرُ الهامش السفليّ (90) الذي كان على `ListView`.
          const SliverToBoxAdapter(child: SizedBox(height: 90)),
        ],
      ),
    );

    // م178/ج — هوامش الشاشة أخفّ (كانت 14): العرض المستعاد يذهب كله
    // فواصلَ بين الأعمدة (طلب المالك).
    final padded = Padding(
      padding: EdgeInsets.fromLTRB(wide ? 14 : 6, 0, wide ? 14 : 6, 0),
      child: table,
    );

    // م154/هـ — الكمبيوتر: الجدول يعانق اليمين بعرضٍ محدود والفراغ
    // يُترك يساراً (قرار المالك)؛ الهاتف بعرضه الكامل.
    return wide
        ? Align(
            alignment: AlignmentDirectional.topStart,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 900),
              child: padded,
            ),
          )
        : padded;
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
