/// م154 — خزينة الهاتف الجديدة (قرار المالك): بروح تصميم الديون الذي
/// اختاره — صفوفٌ أنيقة بسيطة وجداول مضغوطة منظمة.
///
/// وضعان يبدّل بينهما زرٌّ صغير أعلى الشاشة (توأم مبدّل الحجوزات):
/// • «التفصيل»: صفٌّ بسيط لكل عيادة (اسمها + إجماليها الشهري) وصفّان
///   مستقلان: «إيراد التحاليل الثلاثية» و«المصروفات». الضغط يفتح شاشةً
///   بجدولٍ مضغوط (التاريخ/الاسم/الدفع/القيمة) فوقه بحثٌ وفلترة كاش/
///   تحويل وطباعةٌ حسب الظاهر — وتفصيل العيادة فيه تبويب «تركيبات»
///   بجدولٍ منظم بنفس معلومات البطاقات السابقة.
/// • «الإجمالي»: جدولٌ واحد — العيادات/التحاليل/المصروفات × (كاش/تحويل/
///   إجمالي) + صف الصافي بعد الخصم.
///
/// كل القيم بنطاق شهر المبدّل القائم فتصفر تلقائياً مطلع كل شهر —
/// والتحاليل ضمنها الآن (أرشيفها الدائم في «السجلات»). المنطق المالي
/// كله من treasury_logic النقية بلا أي تعديل.
library;

import '../../core/theme/phone_glass_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/utils/js_compat.dart';
import '../expenses/expenses_report.dart' show expenseCategoryLabel;
import '../print/treatment_tables.dart' show formatNumber;
import '../staff/staff_gate.dart' show staffAllowed;
import 'analyses_filter.dart' show monthAnalysesRows, monthAnalysesTotals;
// م168 — رؤية الشهر المركزية للتحاليل (اختفاء شامل بعد تاريخ الإيقاف).
import '../settings/analyses3.dart' show triVisibleInMonth;
// م170 — العيادات المؤرشفة (عرض تاريخي) واللقطات المجمدة للمحذوفة.
import '../settings/clinic_admin.dart'
    show FrozenRow, archivedClinicsOf, frozenRowsForMonth, frozenTotalsForMonth;
import 'money_tables.dart'
    show
        MoneyTables,
        monthMoneyTablesProvider,
        scopedDebtReadsProvider,
        scopedMonthReadsProvider;
import 'scoped_money_reads.dart' show prosCaseLinkTables;
import 'coverage_banner.dart'
    show IncompleteTotal, coverageBannerFor, kickFinancialFetch;
import 'total_guard.dart';
import 'treasury_logic.dart';
import 'treasury_tables.dart';

typedef _JMap = Map<String, Object?>;

class TreasurySection extends ConsumerStatefulWidget {
  const TreasurySection({super.key});

  @override
  ConsumerState<TreasurySection> createState() => _TreasurySectionState();
}

class _TreasurySectionState extends ConsumerState<TreasurySection> {
  /// وضع «الإجمالي» — الافتراضي «التفصيل».
  bool _totalsView = false;

  TreasurySlice _slice() {
    // م231 — المصدرُ المذكّر: صفرُ قراءةٍ عند تبديل «الإجمالي/التفصيل»
    // ومنتقي الشهر والعملة. (`financeRevProvider` يراقبه المزوّدُ نفسُه.)
    //
    // م280/ي-1 — والمصدرُ صار **مقصوراً على الشهر المعروض** خلف مفتاحٍ
    // مطفأ. وهذه الشاشةُ مؤهَّلةٌ لأن **كلَّ** ما تعرضه محسوبٌ على شهرٍ
    // واحدٍ بالضبط: الشريحةُ نفسُها، و`monthAnalysesTotals(month:)`،
    // و`monthExpenseTotals` (مفهرسةٌ بالشهر أصلاً). والمفتاحُ مطفأٌ ⇒
    // يُعاد الكائنُ الكاملُ حرفياً فلا يتغيّر شيء.
    return TreasurySlice(
      _month,
      records: _tables.records,
      prosthetics: _tables.prosthetics,
      debts: _tables.debts,
    );
  }

  String get _month => ref.watch(selectedMonthProvider);
  MoneyTables get _tables => ref.watch(monthMoneyTablesProvider(_month));

  @override
  Widget build(BuildContext context) {
    final s = _slice();
    final repos = ref.watch(reposProvider);
    // نفسُ المصدر المقصور — و`monthAnalysesTotals` تُصفّي بالشهر نفسِه.
    final records = _tables.records;
    final cur = ref.watch(currencyProvider);
    final clinics = ref.watch(clinicsProvider);
    final n = formatNumber;
    final det = staffAllowed('treasury.details');
    final anal = monthAnalysesTotals(records, month: s.month);
    final ex = repos.expenses.monthExpenseTotals(s.month);
    final t = treasuryTotals(s);
    // م168 — رؤية التحاليل لهذا الشهر: الأشهر التاريخية (حتى شهر
    // الإيقاف) تبقى ببطاقتها وقيمها، والتالية تختفي كلياً بلا فراغ.
    final cfg170 = ref.watch(appConfigProvider);
    final triSee = triVisibleInMonth(cfg170, s.month);
    // م170 — العيادات المؤرشفة ذات نشاطٍ بالشهر (صفوفها التاريخية باقية)
    // + صفوف العيادات المحذوفة من لقطاتها المجمدة (عرضٌ فقط).
    final archivedActive = [
      for (final a in archivedClinicsOf(cfg170))
        if (clinicCash(s, a) + clinicXfer(s, a) + clinicProsTotalPaid(s, a) !=
            0)
          a,
    ];
    final frozenRows = frozenRowsForMonth(cfg170, s.month);
    final frozenTot = frozenTotalsForMonth(cfg170, s.month);

    // م480 — حارسُ التغطيةِ للشهرِ المعروضِ.
    final guard = assessMoneyRange(repos.db, s.month, s.month);
    final coverageBanner = coverageBannerFor(
      ref,
      s.month,
      s.month,
      () => kickFinancialFetch(ref, s.month, s.month),
    );
    String shown(num v) => moneyTotalText(guard, '${n(v)} $cur');

    return ListView(
      key: const Key('treasury-main'),
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 90),
      children: [
        // ── الرأس: العنوان + مبدّل التفصيل/الإجمالي ─────────────────────
        Row(children: [
          Icon(Icons.account_balance_rounded,
              size: 17, color: GlassColors.of(context).goldDark),
          const SizedBox(width: 7),
          Expanded(
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text('خزينة ${s.month}',
                    style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w900,
                        color: GlassColors.of(context).brandText)),
              ),
            ),
          ),
          TreasuryViewSwitcher(
            totals: _totalsView,
            onChanged: (v) => setState(() => _totalsView = v),
          ),
        ]),
        // م480 — شريطُ التغطيةِ إن وُجد.
        if (coverageBanner != null) coverageBanner,
        const SizedBox(height: 12),

        if (!guard.isFinal)
          IncompleteTotal(
            assessment: guard,
            onFetch: () => kickFinancialFetch(ref, s.month, s.month),
          )
        else if (_totalsView)
          // ── وضع «الإجمالي»: الجدول الواحد ────────────────────────────
          TreasuryTotalsTable(
            month: s.month,
            // م170 — مجاميع الشهر تشمل لقطات العيادات المحذوفة المجمدة
            // (السجل المالي التاريخي يبقى بأرقامه حرفياً — قرار المالك).
            clinicsCash: t.cash + frozenTot.cash,
            clinicsXfer: t.xfer + frozenTot.xfer,
            // م156 — التركيبات المدفوعة موزعة كاش/تحويل بصفٍّ مستقل.
            prosCash: prosPaidByMethod(s.pros, s.pdPays).cash + frozenTot.prosCash,
            prosXfer: prosPaidByMethod(s.pros, s.pdPays).xfer + frozenTot.prosXfer,
            analCash: anal.cash + frozenTot.analCash,
            analXfer: anal.transfer + frozenTot.analXfer,
            expCash: ex.cash,
            expXfer: ex.xfer,
            expTotal: ex.total,
            det: det,
            dense: true,
            // م168 — إخفاء صف التحاليل للأشهر التالية للإيقاف.
            showAnal: triSee,
          )
        else ...[
          // ── وضع «التفصيل»: صفوف بسيطة بروح الديون ────────────────────
          for (final cli in clinics) ...[
            TreasuryMasterRow(
              key: Key('tr2-row-$cli'),
              icon: Icons.apartment_rounded,
              label: cli,
              value: det
                  ? shown(clinicCash(s, cli) +
                      clinicXfer(s, cli) +
                      clinicProsTotalPaid(s, cli))
                  : '—',
              onTap: () => _openDetail(context, s, 'c:$cli'),
            ),
            const SizedBox(height: 8),
          ],
          // م170 — العيادات المؤرشفة (اسمٌ قديم بعد تعديلٍ «للجديد فقط»):
          // صفوفها التاريخية باقية فتعرض كأي عيادة — عرضٌ تاريخي.
          for (final cli in archivedActive) ...[
            TreasuryMasterRow(
              key: Key('tr2-row-$cli'),
              icon: Icons.history_rounded,
              label: '$cli (مؤرشفة)',
              value: det
                  ? shown(clinicCash(s, cli) +
                      clinicXfer(s, cli) +
                      clinicProsTotalPaid(s, cli))
                  : '—',
              onTap: () => _openDetail(context, s, 'c:$cli'),
            ),
            const SizedBox(height: 8),
          ],
          // م170 — العيادات المحذوفة: قيم اللقطة المجمدة (عرضٌ فقط —
          // البيانات نفسها حُذفت فعلياً، والمال التاريخي محفوظ).
          for (final f in frozenRows) ...[
            TreasuryMasterRow(
              key: Key('tr2-row-frozen-${f.clinic}'),
              icon: Icons.lock_outline_rounded,
              label: '${f.clinic} 🔒 (محذوفة)',
              value: det
                  ? shown(jsNumOr0(f.fields['cash']) +
                      jsNumOr0(f.fields['xfer']) +
                      jsNumOr0(f.fields['prosCash']) +
                      jsNumOr0(f.fields['prosXfer']))
                  : '—',
              onTap: () => _showFrozenDetail(context, f, cur),
            ),
            const SizedBox(height: 8),
          ],
          Divider(height: 18, color: GlassColors.of(context).line),
          // م168 — بطاقة التحاليل وفاصلها السفلي يختفيان معاً بعد الإيقاف.
          if (triSee) ...[
            TreasuryMasterRow(
              key: const Key('tr2-row-anal'),
              icon: Icons.biotech_rounded,
              label: 'إيراد التحاليل الثلاثية',
              value: det ? shown(anal.cash + anal.transfer) : '—',
              color: GlassColors.of(context).green,
              onTap: () => _openDetail(context, s, 'anal'),
            ),
            const SizedBox(height: 8),
          ],
          TreasuryMasterRow(
            key: const Key('tr2-row-exp'),
            icon: Icons.receipt_long_rounded,
            label: 'المصروفات',
            value: det
                ? moneyTotalText(
                    assessExpenseMonth(repos.db, s.month), '${n(ex.total)} $cur')
                : '—',
            color: GlassColors.of(context).red,
            onTap: () => _openDetail(context, s, 'exp'),
          ),
        ],
      ],
    );
  }

  /// م170 — تفاصيل لقطةٍ مجمدة لعيادةٍ محذوفة: أرقام الشهر للعرض فقط.
  void _showFrozenDetail(BuildContext context, FrozenRow f, String cur) {
    final n = formatNumber;
    num v(String k) => jsNumOr0(f.fields[k]);
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${f.clinic} — سجل مالي مجمد',
            style: const TextStyle(fontSize: 14)),
        content: Text(
          'عيادة محذوفة — بياناتها زالت نهائياً وسجلها المالي محفوظ:\n\n'
          '• إيراد كاش: ${n(v('cash'))} $cur\n'
          '• إيراد تحويل: ${n(v('xfer'))} $cur\n'
          '• تركيبات (كاش/تحويل): ${n(v('prosCash'))} / ${n(v('prosXfer'))} $cur\n'
          '• تحاليل ثلاثية (كاش/تحويل): ${n(v('analCash'))} / ${n(v('analXfer'))} $cur\n'
          '• أرباح: الإيراد ${n(v('revenue'))} — الطبيب ${n(v('doctor'))} — '
          'العيادة ${n(v('clinicShare'))} $cur',
          style: const TextStyle(fontSize: 12.5),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('إغلاق')),
        ],
      ),
    );
  }

  void _openDetail(BuildContext context, TreasurySlice s, String sel) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => _TreasuryDetailScreen(sel: sel, month: s.month),
      ),
    );
  }
}

/// شاشة تفصيل بندٍ (عيادة/تحاليل/مصروفات) — جدول مضغوط بفلاتره وطباعته،
/// وتفصيل العيادة فيه تبويب «تركيبات».
class _TreasuryDetailScreen extends ConsumerStatefulWidget {
  const _TreasuryDetailScreen({required this.sel, required this.month});

  final String sel;
  final String month;

  @override
  ConsumerState<_TreasuryDetailScreen> createState() =>
      _TreasuryDetailScreenState();
}

class _TreasuryDetailScreenState
    extends ConsumerState<_TreasuryDetailScreen> {
  bool _prosTab = false;

  // م493 — الجلبُ الفوريُّ لشهرِ الخزينة: شهرٌ فارغٌ محلياً (مُخلىً أو لم
  // يُسحب) يُجرَّب له الخادمُ مرةً واحدةً — بلا حجبٍ وبلا رمي.
  bool _cloudBusy = false;
  String? _cloudTried;

  Future<void> _fetchTreasuryMonth() async {
    if (_cloudBusy) return;
    final key = widget.month;
    if (_cloudTried == key) return;
    setState(() {
      _cloudBusy = true;
      _cloudTried = key;
    });
    final engine = ref.read(syncEngineProvider);
    for (final e in const ['records', 'prosthetics', 'expenses']) {
      await engine.fetchMonthNow(entity: e, month: widget.month);
    }
    if (!mounted) return;
    setState(() => _cloudBusy = false);
  }

  /// م173 — مقبض رجوع جدول التركيبات (يغلق تفاصيل الحالة المفتوحة).
  final _prosBack = ProsTableBackHandle();

  /// م470 — روابطُ جدول التركيبات مذكَّرةً **بهويةِ جداول الشهر**: المزوّدُ
  /// يُعيد بناءَها مع كلِّ نبضةِ بيانات (ومع قلبِ مفتاحَي التقصير)، فهويتُها
  /// تتغيّر حين يلزم الإبطالُ وحده — وإعاداتُ البناء الأخرى بلا استعلام.
  MoneyTables? _linksSrc;
  ({List<_JMap> debts, List<_JMap> prosthetics})? _links;
  ({List<_JMap> debts, List<_JMap> prosthetics}) _prosLinks(MoneyTables tb) {
    if (!identical(tb, _linksSrc) || _links == null) {
      _links = prosCaseLinkTables(ref.read(reposProvider), tb,
          scopedMonth: ref.read(scopedMonthReadsProvider),
          scopedDebts: ref.read(scopedDebtReadsProvider));
      _linksSrc = tb;
    }
    return _links!;
  }

  /// م293 — 🔴 **شاشةُ التفصيل فاتت م280، وحارسُها لم يمسكها.**
  ///
  /// كشفه تدقيقُ م292: شاشةُ الملخّص (`_TreasurySectionState`) انتقلت إلى
  /// المصدر المقصور في م280، **وهذه الشاشةُ لا**. ونظيرُها المكتبيُّ
  /// (`treasury_desktop.dart`) مقصورٌ منذ م280 ⇒ **خرقُ قاعدة النظير
  /// (§17-٣) في الاتجاه المعاكس**: الهاتفُ أثقلُ من المكتب لا العكس.
  ///
  /// ⚠️ **ولماذا لم يمسكها حارسُ م280/٤**: يفحص أنّ **الملفَّ** يحتوي
  /// `monthMoneyTablesProvider(` — وشاشةُ الملخّص في الملفِّ نفسِه تُشبعه.
  /// فصنفٌ ثانٍ في ملفٍ «أخضر» بقي كاملَ القراءة **سنةً بلا أن يُلاحظ**.
  /// وهذا نمطُ «حارسٌ يُطمئن ولا يحرس» (§17-٤) — والحارسُ شُدِّد في م293
  /// ليفحص **الصنفَ** لا الملف.
  ///
  /// والتقصيرُ هنا سليمٌ دلالياً: `TreasurySlice` تأخذ الشهرَ نفسَه
  /// (`widget.month`) وتحسب عليه، فقراءةُ شهرِه وحدَه **لا تُسقط رقماً** —
  /// وهو ما أثبتته م280 حقلاً بحقل للملخّص. والديونُ تبقى كاملةً في
  /// المصدر المقصور نفسِه (قاعدةُ المالك: لا تُبرَّد أبداً).
  @override
  Widget build(BuildContext context) {
    final tb = ref.watch(monthMoneyTablesProvider(widget.month));
    final repos = ref.watch(reposProvider);
    final s = TreasurySlice(
      widget.month,
      records: tb.records,
      prosthetics: tb.prosthetics,
      debts: tb.debts,
    );
    final records = tb.records;
    // م493 — شهرٌ فارغٌ محلياً في كلِّ جداوله: جرّبِ السحابةَ مرةً واحدةً
    // لكلِّ شهر (بلا حجب — العرضُ يُبنى فوراً والجلبُ يلحق في الإطار التالي).
    if (!_cloudBusy &&
        _cloudTried != widget.month &&
        tb.records.isEmpty &&
        tb.prosthetics.isEmpty &&
        repos.expenses.getByMonth(widget.month).isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _fetchTreasuryMonth();
      });
    }
    final isClinic = widget.sel.startsWith('c:');
    final clinic = isClinic ? widget.sel.substring(2) : '';
    final title = isClinic
        ? clinic
        : widget.sel == 'anal'
            ? 'إيراد التحاليل الثلاثية'
            : 'المصروفات';

    final rows = isClinic
        ? clinicMonthMoves(s, clinic)
        : widget.sel == 'anal'
            ? monthAnalysesRows(records, month: widget.month)
            : <_JMap>[
                for (final e in repos.expenses.getByMonth(widget.month))
                  {
                    'date': e['date'],
                    'name': ('${e['title'] ?? ''}'.trim().isNotEmpty)
                        ? e['title']
                        : expenseCategoryLabel(e['category']),
                    '_pay': ('${e['payment'] ?? ''}'.trim() == 'تحويل')
                        ? 'تحويل'
                        : 'كاش',
                    'amount': e['amount'],
                  },
              ];

    final doctorPct =
        jsNumOr0(jsOr(ref.watch(appConfigProvider)['doctorPct'], 50));

    // م173 — زر رجوع النظام تسلسلاً (قرار المالك): تفاصيل حالة تركيبٍ
    // مفتوحة تُغلق أولاً، ثم تبويب «التركيبات» يعود إلى «الحركات»، ثم
    // رجوعٌ آخر يغادر لشاشة الخزينة.
    return PopScope(
      canPop: !_prosTab,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_prosBack.handleBack()) return; // أُغلقت تفاصيل الحالة.
        setState(() => _prosTab = false); // التركيبات ⇒ الحركات.
      },
      child: Scaffold(
      appBar: AppBar(
        centerTitle: true,
        title: Text('$title — ${widget.month}',
            style:
                const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w800)),
        actions: [
          if (isClinic)
            Padding(
              padding: const EdgeInsetsDirectional.only(end: 8),
              child: Center(
                child: SegmentedButton<bool>(
                  key: const Key('tr2-clinic-tab'),
                  showSelectedIcon: false,
                  style: SegmentedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    backgroundColor: GlassColors.of(context).surface2,
                    foregroundColor: GlassColors.of(context).mut,
                    selectedBackgroundColor: (GlassColors.active(context) ? GlassColors.of(context).brand600 : GlassColors.of(context).goldDark),
                    selectedForegroundColor: Colors.white,
                    side: BorderSide(
                        color: GlassColors.of(context).gold.withValues(alpha: .4)),
                  ),
                  segments: const [
                    ButtonSegment(
                        value: false,
                        label: Text('الحركات',
                            style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700))),
                    ButtonSegment(
                        value: true,
                        label: Text('التركيبات',
                            style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700))),
                  ],
                  selected: {_prosTab},
                  onSelectionChanged: (v) =>
                      setState(() => _prosTab = v.first),
                ),
              ),
            ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 24),
        children: [
          if (isClinic && _prosTab)
            TreasuryProsTable(
              groups: prosGrouped(s, clinic, doctorPct),
              // م157 — صفوف الجدول الجديد: حالات الشهر + دفعات ديون
              // الشهور السابقة صفوفاً مستقلة موسومة.
              cases: prosCaseRows(
                s,
                clinic,
                // 🔴 م293 — **هذان يبقيان كاملَين، وإلا اختفى مال.**
                //
                // `prosCaseRows` تُخرج «حالاتِ الشهر + دفعاتِ ديونِ الشهور
                // **السابقة**» صفوفاً مستقلّة (م157). فدفعةُ اليومَ على
                // تركيبةٍ من شهرٍ ماضٍ تحتاج **التركيبةَ الأمَّ** ودَينَها —
                // وكلاهما خارجَ نافذةِ الشهر المعروض.
                //
                // ولو أُخذا من `tb` المقصور (كما كانا قبل م293 حين كان
                // المصدرُ كاملاً أصلاً) لسقطت تلك الصفوفُ **صامتةً**: رقمٌ
                // أصغرُ صحيحُ الشكل. وهو نفسُ ما فعله المكتبُ في م260/ب-1،
                // فالتوأمان الآن متطابقان في الأمرين معاً: مقصورٌ للشريحة ·
                // كاملٌ حيث تلزم المراجعةُ العابرةُ للشهور.
                //
                // والقراءةُ الكاملةُ هنا **داخلَ فرعِ تبويبِ التركيبات
                // وحدَه** — فلا تُدفع عند فتح التفصيل العاديّ.
                //
                // م470 — **والكمالُ المطلوبُ كمالُ الروابط لا كمالُ الجدول**:
                // `prosCaseRows` لا تلمسهما إلا ببحوثٍ بمعرّفاتٍ من صفوف
                // الشهر نفسِها (دَينُ التركيبة · دَينُ الدفعة · تركيبتُه الأمّ)
                // ⇒ تُجلب بالمعرّف **من أيِّ شهر** — فالدفعةُ العابرةُ باقية
                // (برهانُه عند [prosCaseLinkTables]). ومذكَّرةٌ بهويةِ `tb`.
                allDebts: _prosLinks(tb).debts,
                allPros: _prosLinks(tb).prosthetics,
                doctorPct: doctorPct,
              ),
              doctorPct: doctorPct,
              month: widget.month,
              clinic: clinic,
              dense: true,
              backHandle: _prosBack,
            )
          else
            TreasuryMovesTable(
              title: widget.sel == 'exp' ? 'مصروفات الشهر' : 'حركات $title',
              subtitle: widget.month,
              rows: rows,
              dense: true,
              showService: isClinic,
              originalPrint: isClinic,
              doctorPct: doctorPct,
            ),
        ],
      ),
      ),
    );
  }
}
