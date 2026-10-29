/// م178 — الأرباح لسطح المكتب: تخطيط مخصص عريض (لا استعارة مكبرة لواجهة
/// الهاتف — قرار المالك):
///
/// • ترويسة واحدة: شرائح الأقسام الثلاثة (الشهرية/السنوية/كشف الحساب)
///   بنمط شرائح المالية المكتبية + منتقيا السنة والشهر في الطرف المقابل.
/// • الشهرية: جدول أرباح العيادات وجدول الإجمالي العام **جنباً إلى جنب**.
/// • السنوية: شريط مؤشرات أفقي (إيراد/صافي/طبيب/عيادة/مصروفات/هامش مع
///   YoY) ثم جدول الأرباح والخسائر الشهري بعرضٍ مريح وبجواره عمود:
///   جدول العيادات سنوياً + مخطط الأشهر + قنوات القبض.
/// • كشف الحساب: القسم بكامل العرض (فلاتره ورأسه كما هما — st-*).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';

import '../../../app/providers.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/utils/js_compat.dart';
import '../../finance/finance_screen.dart' show financeSectionAllowed;
import '../../finance/profits_logic.dart';
import '../../finance/profits_section.dart'
    show frozenClinicProfitRows, ProfitsStatusBadge;
import '../../finance/profits_source.dart'
    show monthReportHybrid, yearReportHybrid, profitYearsHybrid, HybridStatus;
import '../../finance/profits_tables.dart';
import '../../finance/statement_section.dart' show StatementSection;
import '../../print/treatment_tables.dart' show formatNumber;
import '../../finance/money_tables.dart'
    show
        MoneyRange,
        monthMoneyTablesProvider,
        profitYearsProvider,
        rangeMoneyTablesProvider,
        yearsRange;
import '../../finance/coverage_banner.dart'
    show IncompleteTotal, coverageBannerFor, kickFinancialFetch;
import '../../finance/total_guard.dart';
import '../../../data/sync/feature_flags.dart' show rollupsEnabled;

typedef _JMap = Map<String, Object?>;

/// القسم النشط في أرباح سطح المكتب (monthly/yearly/statement).
final desktopProfitsViewProvider =
    StateProvider<String>((ref) => 'monthly');

class DesktopProfitsScreen extends ConsumerStatefulWidget {
  const DesktopProfitsScreen({super.key});

  @override
  ConsumerState<DesktopProfitsScreen> createState() =>
      _DesktopProfitsScreenState();
}

class _DesktopProfitsScreenState
    extends ConsumerState<DesktopProfitsScreen> {
  String selectedYear = '${DateTime.now().year}';
  int monthIdx = DateTime.now().month - 1;

  @override
  Widget build(BuildContext context) {
    // م229 — الجداولُ الثلاثةُ من **نفسِ المزوّد المذكّر** الذي بناه م225
    // للوحة المكتب: مصدرٌ واحدٌ وذاكرةٌ واحدةٌ لا نسختان. وهو يراقب نبضتي
    // البيانات وحدَهما (وفيهما `financeRevProvider` — فلم يُفقَد شيء).
    //
    // الجذرُ المقيس: هذه الشاشةُ تُعيد ثلاثةَ مسوحٍ كاملةٍ عند **كلِّ** إعادةِ
    // بناء — تبديلُ العرض (شهري/سنوي/كشف) · منتقي الشهر · منتقي السنة ·
    // تغيّرُ العملة · مفتاحُ النسب. ولا واحدةٌ منها تُغيّر صفاً في القاعدة.
    // وقِيس أن القراءةَ ‎~70% من زمن الأرباح السنوية (190 م.ث من 271).
    //
    // م281/ي-1 — والمصدرُ صار **مقصوراً على ما يعرضه القسمُ المختار** خلف
    // مفتاحٍ مطفأ، **في نفس الميلستون مع توأمِه `profits_section.dart`**
    // (§17-٣): الشهريةُ شهرٌ واحد · والسنويةُ السنةُ المختارةُ والسابقةُ
    // معاً (مقارنةُ العام بالعام) · وقائمةُ السنوات `DISTINCT` في القاعدة.
    // والمفتاحُ مطفأٌ ⇒ يُعاد الكائنُ الكاملُ حرفياً فلا يتغيّر شيء.
    final cfg = ref.watch(appConfigProvider);
    final cur = ref.watch(currencyProvider);
    final clinics = ref.watch(clinicsProvider);
    // م180 — ميزة النسب: مطفأة ⇒ نسبة الطبيب الحية صفر (السجلات القديمة
    // بلقطاتها المجمّدة لا تتأثر) وتختفي أعمدة الحصص من كل الجداول.
    final ratesOn = ref.watch(ratesEnabledProvider);
    final doctorPct =
        ratesOn ? jsNumOr0(jsOr(cfg['doctorPct'], 50)) : 0;
    // م485 — السنواتُ الهجينةُ: سنواتُ اللقطاتِ **مع** المحلية، فلا تسقط سنةٌ
    // أُخليت صفوفُها من المنتقي (والتراجعُ: إطفاءُ rollupsEnabled).
    final localYears = ref.watch(profitYearsProvider);
    final years = rollupsEnabled(cfg)
        ? profitYearsHybrid(ref.read(reposProvider).db, localYears: localYears)
        : localYears;
    if (!years.contains(selectedYear)) selectedYear = years.first;

    final canProfits = financeSectionAllowed('profits');
    final canStatement = financeSectionAllowed('statement');
    final sections = [
      if (canProfits)
        (id: 'monthly', label: 'الأرباح الشهرية', icon: Icons.table_chart_rounded),
      if (canProfits)
        (id: 'yearly', label: 'الأرباح السنوية', icon: Icons.insights_rounded),
      if (canStatement)
        (
          id: 'statement',
          label: 'كشف الحساب',
          icon: Icons.receipt_long_rounded
        ),
    ];
    if (sections.isEmpty) {
      return Center(
        child: Text('لا صلاحية لعرض الأقسام المالية',
            style: TextStyle(color: BrandColors.mut)),
      );
    }
    var view = ref.watch(desktopProfitsViewProvider);
    if (!sections.any((s) => s.id == view)) view = sections.first.id;

    // م480 — حارسُ التغطيةِ للمدى المعروض (شهرٌ أو سنة). الكشفُ له حارسُه.
    final monthYm =
        '$selectedYear-${'${monthIdx + 1}'.padLeft(2, '0')}';
    final coverageBanner = view == 'statement'
        ? null
        : coverageBannerFor(
            ref,
            view == 'monthly' ? monthYm : '$selectedYear-01',
            view == 'monthly' ? monthYm : '$selectedYear-12',
            () => kickFinancialFetch(
              ref,
              view == 'monthly' ? monthYm : '$selectedYear-01',
              view == 'monthly' ? monthYm : '$selectedYear-12',
            ),
          );

    return Column(children: [
      if (coverageBanner != null) coverageBanner,
      Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
        child: Row(children: [
          for (final s in sections)
            Padding(
              padding: const EdgeInsetsDirectional.only(end: 8),
              child: ChoiceChip(
                key: Key('desk-prof-${s.id}'),
                avatar: Icon(
                  s.icon,
                  size: 16,
                  color:
                      view == s.id ? Colors.white : BrandColors.brandIcon,
                ),
                label: Text(s.label),
                labelStyle: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: view == s.id ? Colors.white : BrandColors.ink,
                ),
                selected: view == s.id,
                selectedColor: BrandColors.brand600,
                backgroundColor: BrandColors.surface,
                showCheckmark: false,
                onSelected: (_) => ref
                    .read(desktopProfitsViewProvider.notifier)
                    .state = s.id,
              ),
            ),
          const Spacer(),
          if (view == 'monthly') ...[
            _pickerChip(
              icon: Icons.event_rounded,
              child: DropdownButton<int>(
                key: const Key('desk-prof-month'),
                value: monthIdx,
                underline: const SizedBox.shrink(),
                isDense: true,
                borderRadius: BorderRadius.circular(12),
                style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                    color: BrandColors.goldText),
                icon: const Icon(Icons.keyboard_arrow_down_rounded,
                    size: 18, color: BrandColors.goldDark),
                items: [
                  for (var i = 0; i < 12; i++)
                    DropdownMenuItem(value: i, child: Text(arMonths[i])),
                ],
                onChanged: (v) =>
                    setState(() => monthIdx = v ?? monthIdx),
              ),
            ),
            const SizedBox(width: 8),
          ],
          if (view != 'statement')
            _pickerChip(
              icon: Icons.calendar_month_rounded,
              child: DropdownButton<String>(
                key: const Key('desk-prof-year'),
                value: selectedYear,
                underline: const SizedBox.shrink(),
                isDense: true,
                borderRadius: BorderRadius.circular(12),
                style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                    color: BrandColors.goldText),
                icon: const Icon(Icons.keyboard_arrow_down_rounded,
                    size: 18, color: BrandColors.goldDark),
                items: [
                  for (final y in years)
                    DropdownMenuItem(value: y, child: Text(y)),
                ],
                onChanged: (v) =>
                    setState(() => selectedYear = v ?? selectedYear),
              ),
            ),
        ]),
      ),
      Expanded(
        child: switch (view) {
          'statement' => const StatementSection(),
          'yearly' => () {
              final prev = '${(int.tryParse(selectedYear) ?? 0) - 1}';
              // م297 — المدى يُحسب مرّةً ويُمرَّر مع الصفوف (توأمُ الهاتف).
              final range = yearsRange([prev, selectedYear]);
              final tb = ref.watch(rangeMoneyTablesProvider(range));
              return _yearlyBody(tb.records, tb.prosthetics, tb.debts, cfg,
                  cur, clinics, doctorPct, ratesOn, years, range);
            }(),
          _ => () {
              final month =
                  '$selectedYear-${'${monthIdx + 1}'.padLeft(2, '0')}';
              final tb = ref.watch(monthMoneyTablesProvider(month));
              return _monthlyBody(tb.records, tb.prosthetics, tb.debts, cfg,
                  cur, clinics, doctorPct, ratesOn);
            }(),
        },
      ),
    ]);
  }

  // ───────────── الشهرية: جدولان جنباً إلى جنب ─────────────

  Widget _monthlyBody(
    List<_JMap> records,
    List<_JMap> prosthetics,
    List<_JMap> debts,
    _JMap cfg,
    String cur,
    List<String> clinics,
    num doctorPct,
    bool ratesOn,
  ) {
    final repos = ref.read(reposProvider);
    final month = '$selectedYear-${'${monthIdx + 1}'.padLeft(2, '0')}';
    final frozen = frozenClinicProfitRows(cfg, month);
    final rollupsOn = rollupsEnabled(cfg);
    final guard = assessMoneyRange(
      repos.db,
      month,
      month,
      sealedRollupCoversGaps: rollupsOn,
    );
    // م485 — المصدرُ الهجينُ: الشهورُ الباردةُ من اللقطاتِ المختومةِ.
    final hybrid = monthReportHybrid(
      repos.db,
      month,
      liveComputer: () =>
          getMonthlyReport(records, prosthetics, debts, month, doctorPct),
      rollupsEnabled: rollupsOn,
    );
    final rows = [
      ...(hybrid.clinicRows ??
          monthlyClinicRows(
            month,
            records: records,
            prosthetics: prosthetics,
            debts: debts,
            clinics: clinics,
            doctorPct: doctorPct,
          )),
      ...frozen,
    ];
    final grand = hybrid.report ??
        getMonthlyReport(records, prosthetics, debts, month, doctorPct);
    num fRev = 0, fDoc = 0, fClin = 0;
    for (final f in frozen) {
      fRev += f.revenue;
      fDoc += f.doctor;
      fClin += f.clinicShare;
    }
    final ex = repos.expenses.monthExpenseTotals(month);

    return ListView(
      key: const Key('desk-prof-monthly-body'),
      padding: const EdgeInsets.fromLTRB(14, 4, 14, 24),
      children: [
        // م485 — شارةُ حالةِ البياناتِ (مختومٌ/جارٍ التحديثُ).
        if (hybrid.status != HybridStatus.live)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: ProfitsStatusBadge(status: hybrid.status),
            ),
          ),
        if (!guard.isFinal)
          IncompleteTotal(
            assessment: guard,
            onFetch: () => kickFinancialFetch(ref, month, month),
          )
        else
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            flex: 3,
            child: ProfitsClinicsTable(
              title:
                  'أرباح العيادات — ${arMonths[monthIdx]} $selectedYear',
              rows: rows,
              showDoctor: ratesOn,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            flex: 2,
            child: ProfitsGrandTable(
              revenue: grand.grandTotal + fRev,
              doctor: grand.doctorTotal + fDoc,
              clinic: grand.clinicTotal + fClin,
              expenses: ex.total,
              // م187 — صفّا المختبرات (توأم نسخة الهاتف حرفياً).
              lab: grand.prosLabCost,
              // م188 — صفّ إيراد التحاليل (توأم نسخة الهاتف حرفياً).
              analyses: analysesRevenue(records, period: month),
              showDoctor: ratesOn,
            ),
          ),
        ]),
      ],
    );
  }

  // ───────────── السنوية: مؤشرات + جدولان وعمود جانبي ─────────────

  Widget _yearlyBody(
    List<_JMap> records,
    List<_JMap> prosthetics,
    List<_JMap> debts,
    _JMap cfg,
    String cur,
    List<String> clinics,
    num doctorPct,
    bool ratesOn,
    // م220 — `years` تأتي محسوبةً من `build` بدل إعادةِ حسابها هنا: كانت
    // دالةُ استخراجِ السنوات تُنادى مرتين في كلِّ إعادةِ بناءٍ للعرض
    // السنوي، وكلُّ نداءٍ مرورٌ كاملٌ على الجدولين. نفسُ القائمة.
    List<String> years,
    // م297 — المدى الذي قرأ صفوفَ هذا التقرير، فيُرفع علَمُ النقص إن ضاق.
    MoneyRange sourceRange,
  ) {
    final repos = ref.read(reposProvider);
    final n = formatNumber;
    num expensesOf(String m) => repos.expenses.monthExpenseTotals(m).total;
    List<ClinicProfitRow> frozenOf(String m) =>
        frozenClinicProfitRows(cfg, m);

    // م485 — التقريرُ السنويُّ الهجينُ: الشهورُ الباردةُ من اللقطاتِ.
    MonthlyReport liveMonth(String m) =>
        getMonthlyReport(records, prosthetics, debts, m, doctorPct);
    num analysesOf(String m) => analysesRevenue(records, period: m);
    final rollupsOn = rollupsEnabled(cfg);

    YearReport? reportOf(String y) {
      final hy = yearReportHybrid(
        repos.db,
        y,
        liveComputer: liveMonth,
        expensesOf: expensesOf,
        analysesOf: analysesOf,
        rollupsEnabled: rollupsOn,
      );
      return hy.report ??
          yearReport(
            y,
            records: records,
            prosthetics: prosthetics,
            debts: debts,
            doctorPct: doctorPct,
            expensesOf: expensesOf,
            frozenRowsOf: frozenOf,
            // م297 — المدى الذي جاءت منه الصفوف فعلاً، فيُرفع علَمُ النقص إن ضاق.
            sourceFrom: sourceRange.from,
            sourceToExcl: sourceRange.toExcl,
          );
    }

    final hyCur = yearReportHybrid(
      repos.db,
      selectedYear,
      liveComputer: liveMonth,
      expensesOf: expensesOf,
      analysesOf: analysesOf,
      rollupsEnabled: rollupsOn,
    );
    final usedSealed = hyCur.status == HybridStatus.sealed;
    final yearUpdating = hyCur.status == HybridStatus.updating;
    final rep = hyCur.report ??
        yearReport(
          selectedYear,
          records: records,
          prosthetics: prosthetics,
          debts: debts,
          doctorPct: doctorPct,
          expensesOf: expensesOf,
          frozenRowsOf: frozenOf,
          sourceFrom: sourceRange.from,
          sourceToExcl: sourceRange.toExcl,
        );
    final prevYear = '${int.parse(selectedYear) - 1}';
    final yearGuard = assessMoneyRange(
      repos.db,
      '$selectedYear-01',
      '$selectedYear-12',
      sealedRollupCoversGaps: rollupsOn,
    );
    if (!yearGuard.isFinal) {
      return ListView(
        key: const Key('desk-prof-yearly-body'),
        padding: const EdgeInsets.fromLTRB(14, 4, 14, 24),
        children: [
          IncompleteTotal(
            assessment: yearGuard,
            onFetch: () => kickFinancialFetch(
              ref,
              '$selectedYear-01',
              '$selectedYear-12',
            ),
          ),
        ],
      );
    }
    final prevGuard = assessMoneyRange(
      repos.db,
      '$prevYear-01',
      '$prevYear-12',
      sealedRollupCoversGaps: rollupsOn,
    );
    final prev =
        years.contains(prevYear) && prevGuard.isFinal ? reportOf(prevYear) : null;
    final clinicRows = yearlyClinicRows(
      selectedYear,
      records: records,
      prosthetics: prosthetics,
      debts: debts,
      clinics: clinics,
      doctorPct: doctorPct,
      frozenRowsOf: frozenOf,
    );

    return ListView(
      key: const Key('desk-prof-yearly-body'),
      padding: const EdgeInsets.fromLTRB(14, 4, 14, 24),
      children: [
        // م485 — شارةُ حالةِ البياناتِ: «محفوظ» للقطاتِ و«جارٍ التحديثُ» للباطلِ.
        if (usedSealed || yearUpdating)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: ProfitsStatusBadge(
                status:
                    yearUpdating ? HybridStatus.updating : HybridStatus.sealed,
              ),
            ),
          ),
        // ── 🔴 م297 — تنبيهُ «السنةُ غيرُ مكتملة» — توأمُ الهاتف (§17-٣) ──
        if (!rep.complete && !usedSealed)
          Container(
            key: const Key('desk-prof-year-incomplete'),
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: BrandColors.red.withValues(alpha: .07),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: BrandColors.red.withValues(alpha: .35)),
            ),
            child: Row(children: [
              Icon(Icons.warning_amber_rounded,
                  size: 18, color: BrandColors.red),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'بياناتُ هذه السنة غيرُ مكتملة على هذا الجهاز — '
                  'الأرقامُ أدناه قد تكون أقلَّ من الحقيقة.',
                  style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: BrandColors.red),
                ),
              ),
            ]),
          ),
        // ── شريط المؤشرات الأفقي ──
        YearKpiCards(wide: true, items: [
          // م180 — الميزة مطفأة: الصافي = الإيراد − المصروفات (كله
          // للعيادة) وتغيب بطاقتا الطبيب/العيادة كلياً.
          YearKpi('إجمالي الإيراد', '${n(rep.revenue)} $cur',
              BrandColors.goldDark,
              keyId: 'prof-year-grand',
              yoy: prev == null ? null : yoyPct(rep.revenue, prev.revenue)),
          YearKpi(
              ratesOn ? 'صافي ربح العيادة' : 'صافي العيادة',
              '${n(ratesOn ? rep.net : rep.netOff)} $cur',
              BrandColors.brand900,
              keyId: 'prof-year-net',
              yoy: prev == null
                  ? null
                  : yoyPct(
                      // م188 — تعبيرٌ واحد (netOff) للمؤشر والجدول معاً:
                      // كان المؤشر يُغفل المعمل فيخالف سطر السنة.
                      ratesOn ? rep.net : rep.netOff,
                      ratesOn ? prev.net : prev.netOff)),
          // م190 — مؤشّرٌ يوحّد قراءة المؤشرات مع الجدول الجديد: الإيراد
          // أعلاه إجماليٌّ، وهذا صافيه بعد كلفة المعمل — وهو الرقم الذي
          // تُقسَم عليه النِّسَب فعلاً (طلب المالك).
          if (rep.lab > 0)
            YearKpi('صافي بعد المختبرات', '${n(rep.afterLab)} $cur',
                BrandColors.brand900,
                keyId: 'prof-year-after-lab',
                yoy: prev == null
                    ? null
                    : yoyPct(rep.afterLab, prev.afterLab)),
          if (ratesOn)
            YearKpi('ربح الطبيب', '${n(rep.doctor)} $cur',
                BrandColors.green,
                keyId: 'prof-year-doctor'),
          if (ratesOn)
            YearKpi('ربح العيادة', '${n(rep.clinic)} $cur',
                BrandColors.brand600,
                keyId: 'prof-year-clinic'),
          YearKpi('المصروفات', '${n(rep.expenses)} $cur', BrandColors.red,
              keyId: 'prof-year-exp'),
          YearKpi(
              'هامش الصافي',
              '${(ratesOn ? rep.marginPct : (rep.revenue == 0 ? 0 : rep.netOff / rep.revenue * 100)).toStringAsFixed(1)}٪',
              BrandColors.goldDark,
              keyId: 'prof-year-margin'),
        ]),
        const SizedBox(height: 10),
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          // جدول الأرباح والخسائر — عمود الصدارة بعرض مريح.
          // م190 — نصيبه من العرض ازداد (6:3 بدل 5:4) لأن أعمدته صارت
          // تسعة: أعمدةٌ مريحة **بلا تمريرٍ أفقي** (اختيار المالك).
          Expanded(
              flex: 6,
              child: YearPnlTable(report: rep, showDoctor: ratesOn)),
          const SizedBox(width: 10),
          // العمود الجانبي: العيادات سنوياً + مخطط الأشهر.
          Expanded(
            flex: 3,
            child: Column(children: [
              ProfitsClinicsTable(
                title: 'أرباح العيادات — سنة $selectedYear',
                rows: clinicRows,
                dense: true,
                showDoctor: ratesOn,
              ),
              const SizedBox(height: 4),
              _yearChart(rep, n),
              // م179 — بطاقة «قنوات القبض» أُلغيت بالكامل (قرار المالك).
            ]),
          ),
        ]),
      ],
    );
  }

  /// مخطط أشهر السنة — من صفوف التقرير نفسها فلا انحراف.
  Widget _yearChart(YearReport rep, String Function(num) n) {
    final now = DateTime.now();
    final nowM = '${now.year}-${'${now.month}'.padLeft(2, '0')}';
    final maxBar = rep.months
        .fold<num>(1, (mx, m) => m.revenue > mx ? m.revenue : mx);
    String kFmt(num v) => v >= 1000
        ? '${(v / 1000).toStringAsFixed(v >= 10000 ? 0 : 1)}k'
        : n(v);
    return Card(
      color: Colors.white,
      surfaceTintColor: Colors.transparent,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 12, 10, 10),
        child: Column(children: [
          Text('إيراد أشهر سنة ${rep.year}',
              style: TextStyle(fontSize: 11, color: BrandColors.mut)),
          const SizedBox(height: 8),
          SizedBox(
            height: 118,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (final m in rep.months)
                  Expanded(
                    child: Padding(
                      padding:
                          const EdgeInsets.symmetric(horizontal: 1.5),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          if (m.revenue >= maxBar && m.revenue > 0)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 2),
                              child: Text(kFmt(m.revenue),
                                  style: const TextStyle(
                                      fontSize: 8.5,
                                      fontWeight: FontWeight.w800,
                                      color: BrandColors.goldDark)),
                            ),
                          Container(
                            height: m.revenue <= 0
                                ? 3.0
                                : 74 * (m.revenue / maxBar) + 6,
                            decoration: BoxDecoration(
                              color: m.revenue <= 0
                                  ? BrandColors.line
                                  : m.month == nowM
                                      ? BrandColors.gold
                                      : BrandColors.brand600
                                          .withValues(alpha: .35),
                              borderRadius: const BorderRadius.vertical(
                                  top: Radius.circular(4)),
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(arMonths[m.idx].substring(0, 3),
                              style: TextStyle(
                                  fontSize: 8.5,
                                  color: BrandColors.mut)),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ]),
      ),
    );
  }

  Widget _pickerChip({required IconData icon, required Widget child}) =>
      Container(
        padding: const EdgeInsetsDirectional.only(start: 10, end: 6),
        decoration: BoxDecoration(
          color: BrandColors.surface,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: BrandColors.gold, width: 1.2),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 14, color: BrandColors.goldDark),
          const SizedBox(width: 4),
          child,
        ]),
      );
}
