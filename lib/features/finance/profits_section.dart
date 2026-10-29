/// م178 — قسم الأرباح المعاد بناؤه (قرار المالك):
///
/// • ثلاثة أقسام علوية بدل قسمين: **الشهرية / السنوية / كشف الحساب**
///   (كشف الحساب انتقل من قسمٍ مالي مستقل إلى الحبة الثالثة هنا؛ روابط
///   م108 القديمة statement تفتح هذا القسم على حبته مباشرة).
/// • الشهرية: نفس المنطق حرفياً لكن العرض **جداول منظمة** بهوية جداول
///   الخزينة (م154) بدل البطاقات — جدول أرباح العيادات + جدول الإجمالي
///   العام وفيه صف المصروفات تحت عمود ربح العيادة ثم الصافي (طرح عمودي).
/// • السنوية: تقرير أرباح وخسائر جديد كلياً فوق yearReport (م178):
///   مؤشرات السنة مع YoY، جدول 12 شهراً، جدول العيادات سنوياً، مخطط
///   الأشهر، وتفصيل كاش/تحويل/تركيبات.
/// • **الأرشيف أُلغي بالكامل** (بطاقته وقفزات الصفوف الشهرية إليه).
///
/// هذه نسخة الهاتف؛ الكمبيوتر له تخطيطه المخصص في profits_desktop.dart.
library;

import 'dart:async' show unawaited;

import '../../core/theme/phone_glass_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/utils/js_compat.dart';
import '../../data/finance/rollups_service.dart' show sealMonthsNow;
import '../print/treatment_tables.dart' show formatNumber;
import 'finance_screen.dart' show financeSectionAllowed;
import 'profits_logic.dart';
import 'profits_tables.dart';
import 'statement_section.dart';
// م170 — اللقطات المالية المجمدة للعيادات المحذوفة (تبقى بالسجل المالي).
import '../settings/clinic_admin.dart' show frozenRowsForMonth;
import 'coverage_banner.dart' show coverageBannerFor, kickFinancialFetch, IncompleteTotal;
import 'total_guard.dart';
import 'profits_source.dart'
    show
        monthReportHybrid,
        yearReportHybrid,
        profitYearsHybrid,
        HybridStatus;
import '../../data/sync/feature_flags.dart' show rollupsEnabled;
import 'money_tables.dart'
    show
        MoneyRange,
        monthMoneyTablesProvider,
        profitYearsProvider,
        rangeMoneyTablesProvider,
        yearsRange;

/// م178 — صفوف اللقطات المجمدة لشهرٍ كصفوف أرباح (🔒 كما السابق).
List<ClinicProfitRow> frozenClinicProfitRows(JMap cfg, String month) => [
      for (final f in frozenRowsForMonth(cfg, month))
        ClinicProfitRow(
          '${f.clinic} 🔒',
          jsNumOr0(f.fields['revenue']),
          jsNumOr0(f.fields['doctor']),
          jsNumOr0(f.fields['clinicShare']),
        ),
    ];

class ProfitsSection extends ConsumerStatefulWidget {
  const ProfitsSection({super.key, this.initialView = 'monthly'});

  /// monthly | yearly | statement — روابط م108 تفتح الكشف مباشرة.
  final String initialView;

  @override
  ConsumerState<ProfitsSection> createState() => _ProfitsSectionState();
}

class _ProfitsSectionState extends ConsumerState<ProfitsSection> {
  late String view = widget.initialView;
  String selectedYear = '${DateTime.now().year}';
  int monthIdx = DateTime.now().month - 1;

  /// م494 — أشهرٌ جُدول ختمُها في هذه الجلسة (فلا تكرارَ لنبضةِ الختم).
  final Set<String> _sealKicked = {};

  /// م494 — **الختمُ الفوريُّ**: يُغلق «جاري التحديث» في الجلسةِ نفسِها.
  ///
  /// شهرٌ على الخادمِ فقط ⇒ يُجلَب مؤقتاً ويُختم (م484)؛ شهرٌ فارغٌ مؤكَّدٌ ⇒
  /// لقطةٌ صفريةٌ فلا تعلق سنةٌ كاملة. وبعد نجاحِ الختمِ يُعاد البناءُ فتقرأ
  /// المصادرُ الهجينةُ اللقطاتِ الجديدة.
  void _kickSealing(Iterable<String> months) {
    if (!rollupsEnabled(ref.read(appConfigProvider))) return;
    final fresh = <String>[
      for (final m in months)
        if (m.length == 7 && _sealKicked.add(m)) m,
    ];
    if (fresh.isEmpty) return;
    final ctx = ref.read(syncContextProvider);
    unawaited(() async {
      final sealed = await sealMonthsNow(ctx, months: fresh);
      if (sealed > 0 && mounted) setState(() {});
    }());
  }

  @override
  Widget build(BuildContext context) {
    // م230 — الجداولُ من **المصدرِ المذكّرِ المشترك** (`moneyTablesProvider`)
    // بدل قراءةٍ كاملةٍ في كلِّ إعادةِ بناء. وهو يراقب نبضتي البيانات
    // وحدَهما — وفيهما `financeRevProvider` — فلا يُفقَد تحديثٌ ولا يتأخّر
    // رقمٌ لحظة. وسبقَ أن أُصلحت نظائرُ هذه الشاشات في نسخة المكتب (م225
    // و م229)، وبقيت نسخةُ الهاتف على العيب — وهذا ما سأل عنه المالك.
    //
    // م281/ي-1 — والمصدرُ صار **مقصوراً على ما تعرضه الحبّةُ المختارة**
    // خلف مفتاحٍ مطفأ:
    //   • الشهرية ⇒ شهرٌ واحد.
    //   • السنوية ⇒ السنةُ المختارة **والسابقة** معاً (مقارنةُ العام
    //     بالعام تقرأ السنتين، فمدىً واحدٌ لا استعلامان).
    //   • كشفُ الحساب ⇒ شاشةٌ مستقلّةٌ بمصدرها.
    // وقائمةُ السنوات صارت `DISTINCT` في القاعدة بدل مسحِ كلِّ الصفوف.
    // والمفتاحُ مطفأٌ ⇒ يُعاد الكائنُ الكاملُ حرفياً فلا يتغيّر شيء.
    final cfg = ref.watch(appConfigProvider);
    final localYears = ref.watch(profitYearsProvider);
    // م485 — السنواتُ الهجينةُ: سنواتُ اللقطاتِ **مع** المحلية، فلا تسقط سنةٌ
    // أُخليت صفوفُها من المنتقي (والتراجعُ: إطفاءُ rollupsEnabled).
    final years = rollupsEnabled(cfg)
        ? profitYearsHybrid(ref.read(reposProvider).db, localYears: localYears)
        : localYears;
    final cur = ref.watch(currencyProvider);
    final clinics = ref.watch(clinicsProvider);
    // م180 — ميزة النسب: مطفأة ⇒ نسبة الطبيب الحية صفر (السجلات القديمة
    // بلقطاتها المجمّدة لا تتأثر) وتختفي أعمدة الحصص من كل الجداول.
    final ratesOn = ref.watch(ratesEnabledProvider);
    final doctorPct =
        ratesOn ? jsNumOr0(jsOr(cfg['doctorPct'], 50)) : 0;
    if (!years.contains(selectedYear)) selectedYear = years.first;

    // م119/م178 — الحبب بصلاحيات أقسامها: الأرباح لحبتَي الشهرية/السنوية
    // وكشف الحساب لحبته — فمَن يملك إحداهما فقط يرى قسمه وحده.
    final canProfits = financeSectionAllowed('profits');
    final canStatement = financeSectionAllowed('statement');
    final pills = [
      if (canProfits) ('monthly', 'الشهرية'),
      if (canProfits) ('yearly', 'السنوية'),
      if (canStatement) ('statement', 'كشف الحساب'),
    ];
    if (pills.isNotEmpty && !pills.any((p) => p.$1 == view)) {
      view = pills.first.$1;
    }

    // م480 — حارسُ التغطيةِ للمدى المعروضِ.
    final coverageBanner = view == 'statement'
        ? null // الكشفُ له حارسُه الخاصُّ.
        : coverageBannerFor(
            ref,
            view == 'monthly'
                ? '$selectedYear-${(monthIdx + 1).toString().padLeft(2, '0')}'
                : '$selectedYear-01',
            view == 'monthly'
                ? '$selectedYear-${(monthIdx + 1).toString().padLeft(2, '0')}'
                : '$selectedYear-12',
            () => kickFinancialFetch(
              ref,
              view == 'monthly'
                  ? '$selectedYear-${(monthIdx + 1).toString().padLeft(2, '0')}'
                  : '$selectedYear-01',
              view == 'monthly'
                  ? '$selectedYear-${(monthIdx + 1).toString().padLeft(2, '0')}'
                  : '$selectedYear-12',
            ),
          );

    return Column(children: [
      // م480 — شريطُ التغطيةِ إن وُجد.
      if (coverageBanner != null) coverageBanner,
      Padding(
        padding: const EdgeInsets.fromLTRB(14, 8, 14, 0),
        child: Column(children: [
          if (view != 'statement')
            Row(children: [
               Expanded(
                child: Text('أرباح الطبيب',
                    style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 14,
                        color: (GlassColors.active(context) ? GlassColors.of(context).brandText : GlassColors.of(context).brand900))),
              ),
              // v53 — منتقي السنة: رقاقة أنيقة بحد ذهبي وأيقونة تقويم.
              _pickerChip(
                icon: Icons.calendar_month_rounded,
                child: DropdownButton<String>(
                  key: const Key('prof-year'),
                  value: selectedYear,
                  underline: const SizedBox.shrink(),
                  isDense: true,
                  borderRadius: BorderRadius.circular(12),
                  style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w800,
                      color: GlassColors.of(context).goldDark),
                  icon: Icon(Icons.keyboard_arrow_down_rounded,
                      size: 18, color: GlassColors.of(context).goldDark),
                  items: [
                    for (final y in years)
                      DropdownMenuItem(value: y, child: Text(y)),
                  ],
                  onChanged: (v) =>
                      setState(() => selectedYear = v ?? selectedYear),
                ),
              ),
            ]),
          if (view != 'statement') const SizedBox(height: 8),
          // م178 — ثلاث حبوب (كانت اثنتين): الشهرية/السنوية/كشف الحساب.
          Container(
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(
              color: GlassColors.of(context).surface2,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Row(children: [
              for (final p in pills) _viewPill(p.$1, p.$2),
            ]),
          ),
        ]),
      ),
      const SizedBox(height: 6),
      Expanded(
        child: switch (view) {
          'statement' => const StatementSection(),
          'yearly' => () {
              // السنويةُ تقرأ السنةَ المختارة **والسابقة** (مقارنةُ العام
              // بالعام) — فمدىً واحدٌ يغطّيهما.
              final prev = '${(int.tryParse(selectedYear) ?? 0) - 1}';
              // م297 — المدى يُحسب مرّةً ويُمرَّر مع الصفوف، فيستحيل أن
              // يُقاس تقريرٌ بمدىً غيرِ الذي قرأ صفوفَه.
              final range = yearsRange([prev, selectedYear]);
              final tb = ref.watch(rangeMoneyTablesProvider(range));
              return _yearlyBody(tb.records, tb.prosthetics, tb.debts, cfg,
                  cur, clinics, doctorPct, ratesOn, range);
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

  // ───────────────────────── الشهرية — جداول ─────────────────────────

  Widget _monthlyBody(
    List<JMap> records,
    List<JMap> prosthetics,
    List<JMap> debts,
    JMap cfg,
    String cur,
    List<String> clinics,
    num doctorPct,
    bool ratesOn,
  ) {
    final repos = ref.read(reposProvider);
    final month = '$selectedYear-${'${monthIdx + 1}'.padLeft(2, '0')}';
    // م170 — صفوف العيادات المحذوفة من لقطاتها المجمدة.
    final frozen = frozenClinicProfitRows(cfg, month);
    final rollupsOn = rollupsEnabled(cfg);
    final guard = assessMoneyRange(
      repos.db,
      month,
      month,
      sealedRollupCoversGaps: rollupsOn,
    );
    // م489 — المصدرُ الهجينُ: الشهورُ الباردةُ من اللقطاتِ المختومةِ.
    final hybrid = monthReportHybrid(
      repos.db,
      month,
      liveComputer: () => getMonthlyReport(records, prosthetics, debts, month, doctorPct),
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
    final isSealed = hybrid.status == HybridStatus.sealed;
    final isUpdating = hybrid.status == HybridStatus.updating;
    // م494 — باردٌ بلا لقطة ⇒ ختمٌ فوريٌّ (لا «جاري التحديث» أبديّ).
    if (isUpdating) _kickSealing([month]);
    num fRev = 0, fDoc = 0, fClin = 0;
    for (final f in frozen) {
      fRev += f.revenue;
      fDoc += f.doctor;
      fClin += f.clinicShare;
    }
    final ex = repos.expenses.monthExpenseTotals(month);

    return ListView(
      key: const Key('profits-section'),
      padding: const EdgeInsets.fromLTRB(14, 0, 14, 90),
      children: [
        Row(children: [
          const Expanded(
            child: Text('أرباح شهر',
                style:
                    TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
          ),
          // v53 — منتقي الشهر بنفس رقاقة السنة الذهبية.
          _pickerChip(
            icon: Icons.event_rounded,
            child: DropdownButton<int>(
              key: const Key('prof-month'),
              value: monthIdx,
              underline: const SizedBox.shrink(),
              isDense: true,
              borderRadius: BorderRadius.circular(12),
              style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w800,
                  color: GlassColors.of(context).goldDark),
              icon: Icon(Icons.keyboard_arrow_down_rounded,
                  size: 18, color: GlassColors.of(context).goldDark),
              items: [
                for (var i = 0; i < 12; i++)
                  DropdownMenuItem(value: i, child: Text(arMonths[i])),
              ],
              onChanged: (v) => setState(() => monthIdx = v ?? monthIdx),
            ),
          ),
        ]),
        // م485 — شارةُ حالةِ البياناتِ (مختومٌ/جارٍ التحديثُ).
        if (isSealed || isUpdating)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: ProfitsStatusBadge(status: hybrid.status),
            ),
          ),
        const SizedBox(height: 6),
        if (!guard.isFinal)
          IncompleteTotal(
            assessment: guard,
            onFetch: () => kickFinancialFetch(ref, month, month),
          )
        else ...[
          // م178 — جدول أرباح العيادات المنظم (كان بطاقات).
          ProfitsClinicsTable(
            title: 'أرباح العيادات — ${arMonths[monthIdx]} $selectedYear',
            rows: rows,
            showDoctor: ratesOn,
          ),
          const SizedBox(height: 4),
          // م178 — جدول الإجمالي العام: المصروفات تحت عمود ربح العيادة.
          ProfitsGrandTable(
            revenue: grand.grandTotal + fRev,
            doctor: grand.doctorTotal + fDoc,
            clinic: grand.clinicTotal + fClin,
            expenses: ex.total,
            // م187 — قيمة المختبرات: صفّها + صفّ «صافي بعد المختبرات» يفسّران
            // فرقَ (الإيراد − الحصتين) الذي كان بلا تفسير (بلاغ المالك).
            lab: grand.prosLabCost,
            // م188 — إيراد التحاليل الثلاثية: صفٌّ تحت المصروفات يُضاف
            // لصافي العيادة وحدها (إيرادٌ خاصٌّ بها — قرار المالك).
            analyses: analysesRevenue(records, period: month),
            showDoctor: ratesOn,
          ),
        ],
      ],
    );
  }

  // ──────────────── السنوية — تقرير أرباح وخسائر م178 ────────────────

  Widget _yearlyBody(
    List<JMap> records,
    List<JMap> prosthetics,
    List<JMap> debts,
    JMap cfg,
    String cur,
    List<String> clinics,
    num doctorPct,
    bool ratesOn,
    MoneyRange sourceRange,
  ) {
    final repos = ref.read(reposProvider);
    final n = formatNumber;
    num expensesOf(String m) => repos.expenses.monthExpenseTotals(m).total;
    List<ClinicProfitRow> frozenOf(String m) =>
        frozenClinicProfitRows(cfg, m);

    // م485 — التقريرُ السنويُّ الهجينُ: الشهورُ الباردةُ من اللقطاتِ.
    // liveComputer يحسب الشهرَ الحيَّ من الصفوفِ المحليةِ.
    MonthlyReport liveMonth(String m) =>
        getMonthlyReport(records, prosthetics, debts, m, doctorPct);
    num analysesOf(String m) => analysesRevenue(records, period: m);
    final rollupsOn = rollupsEnabled(cfg);

    // تقريرُ سنةٍ هجينٌ: اللقطةُ حيث أمكن، والحسابُ الحيُّ احتياطاً.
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
    // م489 — هل استُخدمت اللقطاتُ المختومةُ؟ (للشارةِ الخضراءِ بدلَ تحذيرِ م297)
    final usedSealed = hyCur.status == HybridStatus.sealed;
    // م485 — شهرٌ باردٌ بلا لقطةٍ صالحةٍ ⇒ «جارٍ التحديثُ» مع الحسابِ الحي.
    final yearUpdating = hyCur.status == HybridStatus.updating;
    // م494 — نبضةُ ختمٍ واحدةٌ لكلِّ الأشهرِ الباردةِ الناقصةِ في السنة.
    if (yearUpdating) _kickSealing(hyCur.missingMonths);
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
    // YoY: مقارنة بالسنة السابقة إن كانت ضمن سنوات البيانات.
    //
    // م281/ي-1 — قائمةُ السنوات من المزوّد لا من مسحِ القوائم: القوائمُ
    // هنا **مقصورةٌ على سنتين**، فحسابُ السنوات منها كان سيُخفي سنواتٍ
    // أقدمَ ⇒ تختفي المقارنةُ خطأً. والمزوّدُ يسأل القاعدةَ عن كلِّ السنوات.
    final prevYear = '${int.parse(selectedYear) - 1}';
    final localYears = ref.watch(profitYearsProvider);
    final years = rollupsOn
        ? profitYearsHybrid(repos.db, localYears: localYears)
        : localYears;
    final yearGuard = assessMoneyRange(
      repos.db,
      '$selectedYear-01',
      '$selectedYear-12',
      sealedRollupCoversGaps: rollupsOn,
    );
    if (!yearGuard.isFinal) {
      return ListView(
        key: const Key('profits-year-section'),
        padding: const EdgeInsets.fromLTRB(14, 0, 14, 90),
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
    final prev = years.contains(prevYear) && prevGuard.isFinal
        ? reportOf(prevYear)
        : null;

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
      key: const Key('profits-year-section'),
      padding: const EdgeInsets.fromLTRB(14, 0, 14, 90),
      children: [
        // م489 — شارةُ اللقطاتِ المختومةِ (خضراءُ) بدلَ تحذيرِ م297 (أحمرُ)
        // عندَ استخدامِ البياناتِ المحفوظةِ.
        if (usedSealed)
          Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: Colors.green.withValues(alpha: .07),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: Colors.green.withValues(alpha: .35)),
            ),
            child: Row(children: [
              Icon(Icons.lock_rounded, size: 18, color: Colors.green[700]),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'تشمل هذه السنةُ أشهراً محفوظةً من لقطاتٍ مختومة — '
                  'الأرقامُ دقيقةٌ ومطابقةٌ لما كان عليها.',
                  style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: Colors.green[700]),
                ),
              ),
            ]),
          ),
        // م485 — «جارٍ التحديثُ»: شهرٌ باردٌ بلا لقطةٍ صالحةٍ بعد (والرقمُ
        // المعروضُ حيٌّ مؤقتاً) — الشارةُ صغيرةٌ وواضحةٌ بلا رموزٍ تعبيرية.
        if (yearUpdating)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: ProfitsStatusBadge(status: HybridStatus.updating),
            ),
          ),
        // ── 🔴 م297 — تنبيهُ «السنةُ غيرُ مكتملة» قبل أيِّ رقم ──────────
        //
        // لا يُعرض إلا حين يضيق مدى القراءة عن السنة (اليوم: مستحيلٌ لأن
        // المدى يُحسب من السنة نفسِها — فالبانرُ **حارسُ مستقبلٍ** يشتغل
        // يومَ تُضيَّق النافذة في ي-9). والغرضُ ألّا يُقرأ رقمٌ ناقصٌ
        // حقيقةً مطلقة.
        if (!rep.complete && !usedSealed)
          Container(
            key: const Key('prof-year-incomplete'),
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: GlassColors.of(context).red.withValues(alpha: .07),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: GlassColors.of(context).red.withValues(alpha: .35)),
            ),
            child: Row(children: [
              Icon(Icons.warning_amber_rounded,
                  size: 18, color: GlassColors.of(context).red),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'بياناتُ هذه السنة غيرُ مكتملة على هذا الجهاز — '
                  'الأرقامُ أدناه قد تكون أقلَّ من الحقيقة.',
                  style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: GlassColors.of(context).red),
                ),
              ),
            ]),
          ),
        // ── مؤشرات السنة (شبكة عمودين) ──
        YearKpiCards(items: [
          // م180 — الميزة مطفأة: الصافي = الإيراد − المصروفات (كله
          // للعيادة) وتغيب بطاقتا الطبيب/العيادة كلياً.
          YearKpi('إجمالي الإيراد', '${n(rep.revenue)} $cur',
              GlassColors.of(context).goldDark,
              keyId: 'prof-year-grand',
              yoy: prev == null ? null : yoyPct(rep.revenue, prev.revenue)),
          YearKpi(
              ratesOn ? 'صافي ربح العيادة' : 'صافي العيادة',
              '${n(ratesOn ? rep.net : rep.netOff)} $cur',
              GlassColors.of(context).brand900,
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
                GlassColors.of(context).brand900,
                keyId: 'prof-year-after-lab',
                yoy: prev == null
                    ? null
                    : yoyPct(rep.afterLab, prev.afterLab)),
          if (ratesOn)
            YearKpi('ربح الطبيب', '${n(rep.doctor)} $cur',
                GlassColors.of(context).green,
                keyId: 'prof-year-doctor'),
          if (ratesOn)
            YearKpi('ربح العيادة', '${n(rep.clinic)} $cur',
                GlassColors.of(context).brand600,
                keyId: 'prof-year-clinic'),
          YearKpi('المصروفات', '${n(rep.expenses)} $cur', GlassColors.of(context).red,
              keyId: 'prof-year-exp'),
          YearKpi(
              'هامش الصافي',
              '${(ratesOn ? rep.marginPct : (rep.revenue == 0 ? 0 : rep.netOff / rep.revenue * 100)).toStringAsFixed(1)}٪',
              GlassColors.of(context).goldDark,
              keyId: 'prof-year-margin'),
        ]),
        const SizedBox(height: 8),
        // ── جدول الأرباح والخسائر الشهري (قلب التقرير السنوي) ──
        // م190 — الهاتف: جدولٌ **مختصر** (بلا عمود مصروفات، والإيراد بعد
        // المختبرات، والصافي شامل) + أيقونة تكبيرٍ تفتح الجدول الكامل
        // بأعمدة الكمبيوتر مع تمريرٍ أفقي — طلب المالك.
        Align(
          alignment: AlignmentDirectional.topStart,
          child: IconButton(
            key: const Key('prof-pnl-expand'),
            tooltip: 'تكبير الجدول (كل الأعمدة)',
            visualDensity: VisualDensity.compact,
            icon: Icon(Icons.open_in_full_rounded,
                size: 18, color: (GlassColors.active(context) ? GlassColors.of(context).brandIcon : GlassColors.of(context).brand600)),
            onPressed: () => showYearPnlFullSheet(context,
                report: rep, showDoctor: ratesOn),
          ),
        ),
        YearPnlTable(
            report: rep, dense: true, showDoctor: ratesOn, full: false),
        const SizedBox(height: 4),
        // ── جدول العيادات سنوياً ──
        ProfitsClinicsTable(
          title: 'أرباح العيادات — سنة $selectedYear',
          rows: clinicRows,
          dense: true,
          showDoctor: ratesOn,
        ),
        const SizedBox(height: 4),
        _yearChart(rep, n),
        // م179 — بطاقة «قنوات القبض» (كاش/تحويل/تركيبات) أُلغيت بالكامل
        // من المنصتين (قرار المالك). التفصيل نفسه متاح في الخزينة.
      ],
    );
  }

  /// مخطط أشهر السنة (12 عموداً) — من صفوف التقرير نفسها فلا انحراف.
  Widget _yearChart(YearReport rep, String Function(num) n) {
    final now = DateTime.now();
    final nowM = '${now.year}-${'${now.month}'.padLeft(2, '0')}';
    final maxBar = rep.months
        .fold<num>(1, (mx, m) => m.revenue > mx ? m.revenue : mx);
    String kFmt(num v) => v >= 1000
        ? '${(v / 1000).toStringAsFixed(v >= 10000 ? 0 : 1)}k'
        : n(v);
    return Card(
      color: (GlassColors.active(context) ? GlassColors.of(context).surface.withValues(alpha: .90) : Colors.white),
      surfaceTintColor: Colors.transparent,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 12, 10, 10),
        child: Column(children: [
          Text('إيراد أشهر سنة ${rep.year}',
              style: TextStyle(fontSize: 11, color: GlassColors.of(context).mut)),
          const SizedBox(height: 8),
          SizedBox(
            height: 106,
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
                                  style: TextStyle(
                                      fontSize: 8.5,
                                      fontWeight: FontWeight.w800,
                                      color: GlassColors.of(context).goldDark)),
                            ),
                          Container(
                            height: m.revenue <= 0
                                ? 3.0
                                : 64 * (m.revenue / maxBar) + 6,
                            decoration: BoxDecoration(
                              color: m.revenue <= 0
                                  ? GlassColors.of(context).line
                                  : m.month == nowM
                                      ? GlassColors.of(context).gold
                                      : GlassColors.of(context).brand600
                                          .withValues(alpha: .35),
                              borderRadius: const BorderRadius.vertical(
                                  top: Radius.circular(4)),
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(arMonths[m.idx].substring(0, 3),
                              style: TextStyle(
                                  fontSize: 8.5, color: GlassColors.of(context).mut)),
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

  /// v53 — حبة مبدّل العرض بهوية أزرار أقسام المالية (صارت ثلاثاً).
  Widget _viewPill(String id, String label) {
    final on = view == id;
    return Expanded(
      child: InkWell(
        key: Key('prof-view-$id'),
        borderRadius: BorderRadius.circular(12),
        onTap: () => setState(() => view = id),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 8),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: on ? GlassColors.of(context).brand600 : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Text(label,
              style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: on ? Colors.white : GlassColors.of(context).strong)),
        ),
      ),
    );
  }

  /// v53 — رقاقة منتقٍ أنيقة: حد ذهبي + أيقونة، تحتضن DropdownButton.
  Widget _pickerChip({required IconData icon, required Widget child}) =>
      Container(
        padding: const EdgeInsetsDirectional.only(start: 10, end: 6),
        decoration: BoxDecoration(
          color: GlassColors.of(context).surface,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: GlassColors.of(context).gold, width: 1.2),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 14, color: GlassColors.of(context).goldDark),
          const SizedBox(width: 4),
          child,
        ]),
      );
}

/// م485 — شارةُ حالةِ بياناتِ الأرباحِ (Material، بلا رموزٍ تعبيرية):
/// «محفوظ» من لقطةٍ مختومةٍ، و«جارٍ التحديث» للشهرِ الباطلِ أو الغائبِ.
///
/// تُستعمل في نسختَي الهاتفِ والمكتبِ معاً (يستوردها `profits_desktop.dart`)
/// فلا يتباعد نصُّ الحالةِ بين المنصّتين.
///
/// 🔴 **تُعرَّف في نهايةِ الملفِ عن قصدٍ**: حارسُ م230 (`m230_both_platforms_test`)
/// يقرأ **أولَ** `Widget build(BuildContext context)` في الملفِ ليتحقّق أنّ
/// الشاشةَ تقرأ من مصدرٍ مذكَّرٍ مشتركٍ لا جدولاً في البناء. فلو سبقت هذه
/// الشارةُ الشاشةَ لالتقط الحارسُ بناءَها (بلا أيِّ مصدرٍ) فسقط زوراً.
class ProfitsStatusBadge extends StatelessWidget {
  const ProfitsStatusBadge({super.key, required this.status});

  final HybridStatus status;

  @override
  Widget build(BuildContext context) {
    final sealed = status == HybridStatus.sealed;
    final color = sealed ? const Color(0xFF2E7D32) : const Color(0xFFEF6C00);
    return Chip(
      key: Key('prof-badge-${sealed ? 'sealed' : 'updating'}'),
      avatar: Icon(sealed ? Icons.lock_rounded : Icons.sync_rounded,
          size: 14, color: color),
      label: Text(
        sealed ? 'محفوظ' : 'جارٍ التحديث',
        style: TextStyle(
            fontSize: 11, fontWeight: FontWeight.w700, color: color),
      ),
      visualDensity: VisualDensity.compact,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      backgroundColor: color.withValues(alpha: .08),
      side: BorderSide(color: color.withValues(alpha: .35)),
      padding: EdgeInsets.zero,
      labelPadding: const EdgeInsets.symmetric(horizontal: 2),
    );
  }
}
