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
import '../expenses/expenses_report.dart'
    show expenseCategoryLabel, expenseIsCash;
import '../print/treatment_tables.dart' show formatNumber;
import '../staff/staff_gate.dart' show staffAllowed;
import 'analyses_filter.dart' show monthAnalysesRows;
// م168 — رؤية الشهر المركزية للتحاليل (اختفاء شامل بعد تاريخ الإيقاف).
import '../settings/analyses3.dart' show triVisibleInMonth;
// م170 — العيادات المؤرشفة (عرض تاريخي) واللقطات المجمدة للمحذوفة.
import '../settings/clinic_admin.dart'
    show FrozenRow, archivedClinicsOf, frozenRowsForMonth, frozenTotalsForMonth;
import 'money_coverage_registry.dart' show rawMoneyMonthRequiredProvider;
import 'money_coverage_banner.dart' show MoneyCoverageBanner;
import 'money_tables.dart'
    show
        MoneyTables,
        monthMoneyTablesProvider,
        scopedDebtReadsProvider,
        scopedMonthReadsProvider;
import 'scoped_money_reads.dart' show prosCaseLinkTables;
import 'treasury_logic.dart';
import 'treasury_month_summary.dart';
import 'treasury_scoped_summary.dart';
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
  String? _legacyMonth;
  ScopedTreasuryRequest? _legacyRequest;

  @override
  Widget build(BuildContext context) {
    final month = ref.watch(selectedMonthProvider);
    final restricted=ref.watch(treasuryClinicScopedModeProvider);
    final sparse = ref.watch(treasurySparseModeProvider);
    final scopedRequest=restricted?ref.watch(scopedTreasuryRequestProvider(month)):null;
    final scopedRemote=scopedRequest==null?null:ref.watch(scopedTreasuryMonthProvider(month));
    final legacyScope=restricted?ref.watch(scopedTreasuryLegacyClinicsProvider):null;
    final legacyChosen= _legacyMonth==month && _legacyRequest==scopedRequest;
    final scopedVerified=scopedRemote?.asData?.value!=null && scopedRemote?.isLoading!=true;
    if(restricted && (legacyScope==null || (!legacyChosen &&
        (scopedRemote?.isLoading==true || scopedVerified)))) {
      return ScopedTreasurySummaryView(
        month:month,
        onLegacyDetails:legacyScope==null?null:()=>setState((){
          _legacyMonth=month;
          _legacyRequest=scopedRequest;
          _totalsView=false;
        }),
      );
    }
    final request = restricted?null:ref.watch(treasuryServerRequestProvider(month));
    final remote = request == null
        ? null
        : ref.watch(treasuryServerMonthProvider(month));
    if (remote?.isLoading == true) return const TreasurySummarySkeleton();
    var totals = remote?.asData?.value;
    if (totals == null && sparse) return SparseTreasuryUnavailable(month:month);
    if (totals == null) {
      // Current month, pending local writes, scoped member, network failure,
      // or invalid response: retain the existing explicit raw-coverage path.
      ref.watch(rawMoneyMonthRequiredProvider(month));
      final raw = ref.watch(monthMoneyTablesProvider(month));
      final tb=legacyScope==null?raw:treasuryTablesInClinics(raw,legacyScope,db:ref.watch(reposProvider).db);
      final s = TreasurySlice(
        month,
        records: tb.records,
        prosthetics: tb.prosthetics,
        debts: tb.debts,
      );
      final ex = ref.watch(reposProvider).expenses.monthExpenseTotals(month,clinics:legacyScope);
      totals = TreasuryMonthTotals.local(
        slice: s,
        records: tb.records,
        expenseCash: ex.cash,
        expenseXfer: ex.xfer,
      );
    }
    final summary = totals;
    final cur = ref.watch(currencyProvider);
    final List<String> clinics = restricted
        ? (legacyScope?.toList() ?? const <String>[])
        : ref.watch(clinicsProvider);
    final n = formatNumber;
    final det = staffAllowed('treasury.details');
    // م168 — رؤية التحاليل لهذا الشهر: الأشهر التاريخية (حتى شهر
    // الإيقاف) تبقى ببطاقتها وقيمها، والتالية تختفي كلياً بلا فراغ.
    final cfg170 = ref.watch(appConfigProvider);
    final triSee = restricted || triVisibleInMonth(cfg170, month);
    // م170 — العيادات المؤرشفة ذات نشاطٍ بالشهر (صفوفها التاريخية باقية)
    // + صفوف العيادات المحذوفة من لقطاتها المجمدة (عرضٌ فقط).
    final archivedActive = [
      for (final a in restricted?const <String>[]:archivedClinicsOf(cfg170))
        if (summary.clinicTotal(a) != 0) a,
    ];
    final frozenRows = restricted?const <FrozenRow>[]:frozenRowsForMonth(cfg170, month);
    final frozenTot = restricted?(cash:0,xfer:0,prosCash:0,prosXfer:0,analCash:0,analXfer:0):frozenTotalsForMonth(cfg170, month);

    return ListView(
      key: const Key('treasury-main'),
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 90),
      children: [
        // ── الرأس: العنوان + مبدّل التفصيل/الإجمالي ─────────────────────
        Row(
          children: [
            Icon(
              Icons.account_balance_rounded,
              size: 17,
              color: GlassColors.of(context).goldDark,
            ),
            const SizedBox(width: 7),
            Expanded(
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    'خزينة $month',
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w900,
                      color: GlassColors.of(context).brandText,
                    ),
                  ),
                ),
              ),
            ),
            if (!sparse) TreasuryViewSwitcher(
              totals: _totalsView,
              onChanged: (v) => setState(() => _totalsView = v),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if(restricted) ScopedTreasuryLegacyNotice(onVerified:scopedVerified?()=>setState((){
          _legacyMonth=null;
          _legacyRequest=null;
        }):null),

        if (_totalsView || sparse)
          // ── وضع «الإجمالي»: الجدول الواحد ────────────────────────────
          TreasuryTotalsTable(
            month: month,
            // م170 — مجاميع الشهر تشمل لقطات العيادات المحذوفة المجمدة
            // (السجل المالي التاريخي يبقى بأرقامه حرفياً — قرار المالك).
            clinicsCash: summary.amount('clinicCash') + frozenTot.cash,
            clinicsXfer: summary.amount('clinicXfer') + frozenTot.xfer,
            // م156 — التركيبات المدفوعة موزعة كاش/تحويل بصفٍّ مستقل.
            prosCash: summary.amount('prosCash') + frozenTot.prosCash,
            prosXfer: summary.amount('prosXfer') + frozenTot.prosXfer,
            analCash: summary.amount('analCash') + frozenTot.analCash,
            analXfer: summary.amount('analXfer') + frozenTot.analXfer,
            expCash: summary.amount('expCash'),
            expXfer: summary.amount('expXfer'),
            expTotal: summary.expenseTotal,
            det: det,
            dense: true,
            // م168 — إخفاء صف التحاليل للأشهر التالية للإيقاف.
            showAnal: triSee,
            scopedClinic:legacyScope?.join("، "),
          )
        else ...[
          // ── وضع «التفصيل»: صفوف بسيطة بروح الديون ────────────────────
          for (final cli in clinics) ...[
            TreasuryMasterRow(
              key: Key('tr2-row-$cli'),
              icon: Icons.apartment_rounded,
              label: cli,
              value: det ? '${n(summary.clinicTotal(cli))} $cur' : '—',
              onTap: () => _openDetail(context, month, 'c:$cli'),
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
              value: det ? '${n(summary.clinicTotal(cli))} $cur' : '—',
              onTap: () => _openDetail(context, month, 'c:$cli'),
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
                  ? '${n(jsNumOr0(f.fields['cash']) + jsNumOr0(f.fields['xfer']) + jsNumOr0(f.fields['prosCash']) + jsNumOr0(f.fields['prosXfer']))} $cur'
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
              value: det
                  ? '${n(summary.amount('analCash') + summary.amount('analXfer'))} $cur'
                  : '—',
              color: GlassColors.of(context).green,
              onTap: () => _openDetail(context, month, 'anal'),
            ),
            const SizedBox(height: 8),
          ],
          TreasuryMasterRow(
            key: const Key('tr2-row-exp'),
            icon: Icons.receipt_long_rounded,
            label: 'المصروفات',
            value: det ? '${n(summary.expenseTotal)} $cur' : '—',
            color: GlassColors.of(context).red,
            onTap: () => _openDetail(context, month, 'exp'),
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
        title: Text(
          '${f.clinic} — سجل مالي مجمد',
          style: const TextStyle(fontSize: 14),
        ),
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
            child: const Text('إغلاق'),
          ),
        ],
      ),
    );
  }

  void _openDetail(BuildContext context, String month, String sel) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => _TreasuryDetailScreen(sel: sel, month: month),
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

class _TreasuryDetailScreenState extends ConsumerState<_TreasuryDetailScreen> {
  bool _prosTab = false;

  /// م173 — مقبض رجوع جدول التركيبات (يغلق تفاصيل الحالة المفتوحة).
  final _prosBack = ProsTableBackHandle();

  /// م470 — روابطُ جدول التركيبات مذكَّرةً **بهويةِ جداول الشهر**: المزوّدُ
  /// يُعيد بناءَها مع كلِّ نبضةِ بيانات (ومع قلبِ مفتاحَي التقصير)، فهويتُها
  /// تتغيّر حين يلزم الإبطالُ وحده — وإعاداتُ البناء الأخرى بلا استعلام.
  MoneyTables? _linksSrc;
  ({List<_JMap> debts, List<_JMap> prosthetics})? _links;
  ({List<_JMap> debts, List<_JMap> prosthetics}) _prosLinks(MoneyTables tb) {
    if (!identical(tb, _linksSrc) || _links == null) {
      _links = prosCaseLinkTables(
        ref.read(reposProvider),
        tb,
        scopedMonth: ref.read(scopedMonthReadsProvider),
        scopedDebts: ref.read(scopedDebtReadsProvider),
      );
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
    final restricted=ref.watch(treasuryClinicScopedModeProvider);
    final legacyScope=restricted?ref.watch(scopedTreasuryLegacyClinicsProvider):null;
    if(restricted && (legacyScope==null || (widget.sel.startsWith('c:') &&
        !legacyScope.contains(widget.sel.substring(2))))) {
      return Scaffold(appBar:AppBar(),body:ScopedTreasurySummaryView(month:widget.month));
    }
    if (ref.watch(treasurySparseModeProvider)) {
      return Scaffold(appBar:AppBar(),body:SparseTreasuryUnavailable(month:widget.month));
    }
    ref.watch(rawMoneyMonthRequiredProvider(widget.month));
    final raw = ref.watch(monthMoneyTablesProvider(widget.month));
    final tb=legacyScope==null?raw:treasuryTablesInClinics(raw,legacyScope,db:ref.watch(reposProvider).db);
    final repos = ref.watch(reposProvider);
    final s = TreasurySlice(
      widget.month,
      records: tb.records,
      prosthetics: tb.prosthetics,
      debts: tb.debts,
    );
    final records = tb.records;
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
            for (final e in repos.expenses.getByMonth(widget.month,clinics:legacyScope))
              {
                'date': e['date'],
                'name': ('${e['title'] ?? ''}'.trim().isNotEmpty)
                    ? e['title']
                    : expenseCategoryLabel(e['category']),
                '_pay': expenseIsCash(e['payment']) ? 'كاش' : 'تحويل',
                'amount': e['amount'],
              },
          ];

    final doctorPct = jsNumOr0(
      jsOr(ref.watch(appConfigProvider)['doctorPct'], 50),
    );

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
          title: Text(
            '$title — ${widget.month}',
            style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w800),
          ),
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
                      selectedBackgroundColor: (GlassColors.active(context)
                          ? GlassColors.of(context).brand600
                          : GlassColors.of(context).goldDark),
                      selectedForegroundColor: Colors.white,
                      side: BorderSide(
                        color: GlassColors.of(
                          context,
                        ).gold.withValues(alpha: .4),
                      ),
                    ),
                    segments: const [
                      ButtonSegment(
                        value: false,
                        label: Text(
                          'الحركات',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      ButtonSegment(
                        value: true,
                        label: Text(
                          'التركيبات',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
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
            const MoneyCoverageBanner(),
            if(restricted) const ScopedTreasuryLegacyNotice(),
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
                  allDebts: treasuryStoredScopeRows(ref.read(reposProvider).db,'debts',_prosLinks(tb).debts,legacyScope),
                  allPros: treasuryStoredScopeRows(ref.read(reposProvider).db,'prosthetics',_prosLinks(tb).prosthetics,legacyScope),
                  doctorPct: doctorPct,
                ),
                doctorPct: doctorPct,
                month: widget.month,
                clinic: clinic,
                dense: true,
                backHandle: _prosBack,
                allowedClinics:legacyScope,
              )
            else
              TreasuryMovesTable(
                title: widget.sel == 'exp' ? 'مصروفات الشهر' : 'حركات $title',
                subtitle: widget.month,
                rows: rows,
                dense: true,
                showService: isClinic,
                originalPrint: isClinic && !restricted,
                allowPrint:!restricted,
                doctorPct: doctorPct,
              ),
          ],
        ),
      ),
    );
  }
}
