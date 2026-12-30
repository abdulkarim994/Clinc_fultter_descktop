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

import 'month_reopen_screen.dart';
import 'money_server_close.dart';
import '../../core/theme/phone_glass_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/money.dart' show fromCents, toCents;
import '../../core/utils/js_compat.dart';
import '../appointments/appointments_tab.dart' show apptRevProvider;
import '../patients/patients_tab.dart' show patientsRevProvider;
import '../print/treatment_tables.dart' show formatNumber;
import 'finance_screen.dart' show financeRevProvider, financeSectionAllowed;
import 'profits_logic.dart';
import 'profits_tables.dart';
import 'statement_section.dart';
// م170 — اللقطات المالية المجمدة للعيادات المحذوفة (تبقى بالسجل المالي).
import '../settings/clinic_admin.dart' show frozenRowsForMonth;
import 'money_snapshots.dart'
    show MonthMoney, MoneySource, YearServe, moneyDoctorPctOf;
import 'money_snapshot_serving.dart'
    show
        moneySnapshotServiceProvider,
        moneySnapshotsFlagProvider,
        yearPendingMonthsProvider,
        yearProfitsProvider,
        yearServeProvider,
        yearProfitCoverageProvider,
        YearProfitView;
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
          0,fromCents(toCents(f.fields['analCash'])+toCents(f.fields['analXfer'])),
        ),
    ];

/// يبني التقرير السنوي وصفوف العيادات باستهلاك كل شهرٍ يملك لقطةً صالحةً
/// مباشرةً من [YearServe]، ولا يحسب من الصفوف الخام إلا الأشهر غير المغطاة باللقطات.
({YearReport report, List<ClinicProfitRow> clinicRows}) buildHybridYearView(
  String year, {
  required YearServe yearServe,
  required List<JMap> records,
  required List<JMap> prosthetics,
  required List<JMap> debts,
  required List<String> clinics,
  required num doctorPct,
  required num Function(String month) expensesOf,
  required List<ClinicProfitRow> Function(String month) frozenRowsOf,
  required String sourceFrom,
  required String sourceToExcl,
}) {
  final covers = rangeCoversYear(year, from: sourceFrom, toExcl: sourceToExcl);
  assert(
    covers,
    'م297 — مدى القراءة ($sourceFrom … $sourceToExcl) لا يغطّي السنة $year',
  );
  final months = <MonthProfitRow>[];
  var revC = 0, docC = 0, clinC = 0, expC = 0, labC = 0, anaC = 0;
  final acc = <String, List<int>>{};
  void addClinic(String name, num rev, num doc, num clin, [num lab = 0]) {
    final a = acc.putIfAbsent(name, () => [0, 0, 0, 0]);
    a[0] += toCents(rev);
    a[1] += toCents(doc);
    a[2] += toCents(clin);
    a[3] += toCents(lab);
  }

  for (var i = 0; i < 12; i++) {
    final m = '$year-${'${i + 1}'.padLeft(2, '0')}';
    final sm = i < yearServe.months.length ? yearServe.months[i] : null;
    final frozen = frozenRowsOf(m);
    late int mRevC, mDocC, mClinC, mExpC, mLabC, mAnaC;

    if (sm != null &&
        sm.source == MoneySource.snapshot &&
        sm.money != null) {
      final f = sm.money!.main;
      mRevC = f['report/grandTotal'] ?? 0;
      mDocC = f['report/doctorTotal'] ?? 0;
      mClinC = f['report/clinicTotal'] ?? 0;
      mLabC = f['report/prosLabCost'] ?? 0;
      mExpC = f['exp/total'] ?? toCents(expensesOf(m));
      mAnaC = f['yr/analyses'] ?? 0;
      for (final c in sm.money!.clinics) {
        final a = acc.putIfAbsent(c.name, () => [0, 0, 0, 0]);
        a[0] += c.revenue;
        a[1] += c.doctor;
        a[2] += c.clinicShare;
        a[3] += c.lab;
      }
    } else {
      final rep = getMonthlyReport(records, prosthetics, debts, m, doctorPct);
      mRevC = toCents(rep.grandTotal);
      mDocC = toCents(rep.doctorTotal);
      mClinC = toCents(rep.clinicTotal);
      mLabC = toCents(rep.prosLabCost);
      mExpC = toCents(expensesOf(m));
      mAnaC = toCents(analysesRevenue(records, period: m));
      for (final r in monthlyClinicRows(
        m,
        records: records,
        prosthetics: prosthetics,
        debts: debts,
        clinics: clinics,
        doctorPct: doctorPct,
      )) {
        addClinic(r.name, r.revenue, r.doctor, r.clinicShare, r.lab);
      }
    }

    for (final f in frozen) {
      final frRev = toCents(f.revenue);
      final frDoc = toCents(f.doctor);
      final frClin = toCents(f.clinicShare);
      mRevC += frRev;
      mDocC += frDoc;
      mClinC += frClin;
      addClinic(f.name, f.revenue, f.doctor, f.clinicShare, f.lab);
    }

    months.add(
      MonthProfitRow(
        month: m,
        idx: i,
        revenue: fromCents(mRevC),
        doctor: fromCents(mDocC),
        clinic: fromCents(mClinC),
        expenses: fromCents(mExpC),
        lab: fromCents(mLabC),
        analyses: fromCents(mAnaC),
      ),
    );
    revC += mRevC;
    docC += mDocC;
    clinC += mClinC;
    expC += mExpC;
    labC += mLabC;
    anaC += mAnaC;
  }

  final report = YearReport(
    year: year,
    revenue: fromCents(revC),
    doctor: fromCents(docC),
    clinic: fromCents(clinC),
    expenses: fromCents(expC),
    lab: fromCents(labC),
    analyses: fromCents(anaC),
    months: months,
    complete: covers,
  );
  final clinicRows = [
    for (final e in acc.entries)
      if (e.value.any((c) => c != 0))
        ClinicProfitRow(
          e.key,
          fromCents(e.value[0]),
          fromCents(e.value[1]),
          fromCents(e.value[2]),
          fromCents(e.value[3]),
        ),
  ]..sort((a, b) => b.revenue.compareTo(a.revenue));
  return (report: report, clinicRows: clinicRows);
}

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
    final cur = ref.watch(currencyProvider);
    final clinics = ref.watch(clinicsProvider);
    // م180 — ميزة النسب: مطفأة ⇒ نسبة الطبيب الحية صفر (السجلات القديمة
    // بلقطاتها المجمّدة لا تتأثر) وتختفي أعمدة الحصص من كل الجداول.
    final ratesOn = ref.watch(ratesEnabledProvider);
    final doctorPct = moneyDoctorPctOf(cfg, ratesOn);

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

    if (view != 'statement') {
      ref.listen(profitCalendarProvider,(last,now){
        if(last==null)return;
        if(last.year!=now.year)ref.invalidate(profitYearsProvider);
        if(selectedYear=='${last.year}' && monthIdx==last.month-1){
          setState((){
            selectedYear='${now.year}';
            monthIdx=now.month-1;
          });
        }
      });
    }
    final years = view == 'statement' ? const <String>[] : ref.watch(profitYearsProvider);
    if (years.isNotEmpty && !years.contains(selectedYear)) selectedYear = years.first;

    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(14, 8, 14, 0),
        child: Column(crossAxisAlignment:CrossAxisAlignment.stretch,children: [
          if (view != 'statement')
            Wrap(spacing:6,runSpacing:6,alignment:WrapAlignment.start,crossAxisAlignment:WrapCrossAlignment.center,children: [
              if(view=='monthly')
          _pickerChip(
            icon: Icons.event_rounded,
            child: DropdownButton<int>(
              key: const Key('prof-month'),
              value: monthIdx,
              underline: const SizedBox.shrink(),
              isDense: true,
              borderRadius: BorderRadius.circular(12),
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w800,
                  color: GlassColors.of(context).brandText),
              icon: Icon(Icons.keyboard_arrow_down_rounded,
                  size: 18, color: GlassColors.of(context).brandText),
              items: [
                for (var i = 0; i < 12; i++)
                  DropdownMenuItem(value: i, child: Text(arMonths[i])),
              ],
              onChanged: (v) => setState(() => monthIdx = v ?? monthIdx),
            ),
          ),

              _pickerChip(
                icon: Icons.calendar_month_rounded,
                child: DropdownButton<String>(
                  key: const Key('prof-year'),
                  value: selectedYear,
                  underline: const SizedBox.shrink(),
                  isDense: true,
                  borderRadius: BorderRadius.circular(12),
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w800,
                      color: GlassColors.of(context).brandText),
                  icon: Icon(Icons.keyboard_arrow_down_rounded,
                      size: 18, color: GlassColors.of(context).brandText),
                  items: [
                    for (final y in years)
                      DropdownMenuItem(value: y, child: Text(y)),
                  ],
                  onChanged: (v) =>
                      setState(() => selectedYear = v ?? selectedYear),
                ),
              ),

              if (ref.watch(canReopenMonthProvider) && ref.watch(moneyCloseTransportProvider)!=null)
                IconButton(
                  tooltip:'إعادة فتح شهر مقفل',key:const Key('open-month-reopen'),
                  icon:const Icon(Icons.lock_open_rounded,size:19),
                  onPressed:()=>Navigator.of(context).push(MaterialPageRoute<void>(
                    builder:(_)=>MonthReopenScreen(initialYear:selectedYear))),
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
              final remote = serverProfitBody(ref, selectedYear, doctorPct, (months) {
                final view = serverYearView(selectedYear, months,
                    frozenRowsOf: (m) => frozenClinicProfitRows(cfg, m),
                    lenient: true)!;
                final previous = '${int.parse(selectedYear)-1}';
                final prior = years.contains(previous)
                    ? ref.watch(profitPeriodProvider(previous)).asData?.value : null;
                final comparison = prior != null && prior.pending == 0 && !prior.stale &&
                    prior.months.values.every((m)=>m.acceptsRate(doctorPct))
                    ? serverYearView(previous, prior.months,
                        frozenRowsOf: (m) => frozenClinicProfitRows(cfg, m)) : null;
                return _yearlyRender(view.report, comparison?.report, view.clinicRows, cur, ratesOn);
              });
              if (remote != null) return remote;
              // السنويةُ تقرأ السنةَ المختارة **والسابقة** (مقارنةُ العام
              // بالعام) — فمدىً واحدٌ يغطّيهما.
              final prev = '${(int.tryParse(selectedYear) ?? 0) - 1}';
              // م297 — المدى يُحسب مرّةً ويُمرَّر مع الصفوف، فيستحيل أن
              // يُقاس تقريرٌ بمدىً غيرِ الذي قرأ صفوفَه.
              // F2 — لقطاتُ المال: أشهرُ السنة من اللقطات (والأحدثُ حيّةٌ)؛ شهرٌ
              // ناقصٌ محلياً ⇒ المسارُ القديمُ الكاملُ أدناه (يُعلن المدى فتجلبه
              // لافتةُ التغطية). المفتاحُ مطفأ ⇒ null ⇒ القديمُ حرفياً.
              final prevKey = (year: prev, pct: doctorPct);
              final curKey = (year: selectedYear, pct: doctorPct);
              final ys = ref.watch(yearServeProvider(curKey));
              final yv = ref.watch(yearProfitsProvider(curKey));
              YearProfitView? pv;
              if (years.contains(prev)) {
                pv = ref.watch(yearProfitsProvider(prevKey));
              }
              final pending = ref.watch(yearPendingMonthsProvider(curKey));
              if (yv != null) {
                return _yearlyRender(
                    yv.report, pv?.report, yv.clinicRows, cur, ratesOn);
              }
              if (ys != null) {
                ref.watch(yearProfitCoverageProvider(selectedYear));
                return _yearlyRender(
                  ys.availableReport, null, ys.clinicRows, cur, ratesOn,
                  pending: pending,
                );
              }
              final flagOn = ref.watch(moneySnapshotsFlagProvider);
              // المفتاحُ مطفأ ⇒ المسارُ القديمُ حرفياً. مشغَّلٌ ⇒ السنةُ
              // المختارةُ وحدَها تُسجَّل للجلب، والمقارنةُ من pv أو مخفية.
              final range =
                  yearsRange(flagOn ? [selectedYear] : [prev, selectedYear]);
              final tb = ref.watch(rangeMoneyTablesProvider(range));
              return _yearlyBody(tb.records, tb.prosthetics, tb.debts, cfg,
                  cur, clinics, doctorPct, ratesOn, range,
                  flagOn: flagOn,
                  yearServe: ys,
                  prevServed: pv?.report,
                  pending: pending);
            }(),
          _ => () {
              final month =
                  '$selectedYear-${'${monthIdx + 1}'.padLeft(2, '0')}';
              final remote = serverProfitBody(ref, month, doctorPct, (months) =>
                  _monthlyBodyFromSnapshot(month, months[month]!.money, cfg, cur, ratesOn));
              if (remote != null) return remote;
              if (ref.watch(moneySnapshotsFlagProvider)) {
                ref.watch(patientsRevProvider);
                ref.watch(financeRevProvider);
                ref.watch(apptRevProvider);
                final svc = ref.watch(moneySnapshotServiceProvider);
                if (svc.isOldMonth(month) &&
                    svc.readValid(month, doctorPct) != null) {
                  final served = svc.serveMonth(month, doctorPct);
                  if (served.source == MoneySource.snapshot &&
                      served.money != null) {
                    return _monthlyBodyFromSnapshot(
                      month,
                      served.money!,
                      cfg,
                      cur,
                      ratesOn,
                    );
                  }
                }
              }
              final tb = ref.watch(monthMoneyTablesProvider(month));
              return _monthlyBody(tb.records, tb.prosthetics, tb.debts, cfg,
                  cur, clinics, doctorPct, ratesOn);
            }(),
        },
      ),
    ]);
  }

  Widget _monthlyBodyFromSnapshot(
    String month,
    MonthMoney snap,
    JMap cfg,
    String cur,
    bool ratesOn,
  ) {
    final frozen = frozenClinicProfitRows(cfg, month);
    final rows = [
      for (final c in snap.clinics)
        ClinicProfitRow(
          c.name,
          fromCents(c.revenue),
          fromCents(c.doctor),
          fromCents(c.clinicShare),
          fromCents(c.lab),
        ),
      ...frozen,
    ];
    var fRevC = 0, fDocC = 0, fClinC = 0, fExtraC = 0;
    for (final f in frozen) {
      fRevC += toCents(f.revenue);
      fDocC += toCents(f.doctor);
      fClinC += toCents(f.clinicShare);
      fExtraC += toCents(f.frozenExtras);
    }
    final m = snap.main;
    final expTotal = m.containsKey('exp/total')
        ? fromCents(m['exp/total']!)
        : ref.read(reposProvider).expenses.monthExpenseTotals(month).total;
    return _monthlyLayout(
      rows: rows,
      revenue: fromCents((m['report/grandTotal'] ?? 0) + fRevC),
      doctor: fromCents((m['report/doctorTotal'] ?? 0) + fDocC),
      clinic: fromCents((m['report/clinicTotal'] ?? 0) + fClinC),
      expenses: expTotal,
      lab: fromCents(m['report/prosLabCost'] ?? 0),
      analyses: fromCents((m['yr/analyses'] ?? 0) + fExtraC),
      ratesOn: ratesOn,
    );
  }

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
    final rows = [
      ...monthlyClinicRows(
        month,
        records: records,
        prosthetics: prosthetics,
        debts: debts,
        clinics: clinics,
        doctorPct: doctorPct,
      ),
      ...frozen,
    ];
    final grand =
        getMonthlyReport(records, prosthetics, debts, month, doctorPct);
    var fRevC = 0, fDocC = 0, fClinC = 0, fExtraC = 0;
    for (final f in frozen) {
      fRevC += toCents(f.revenue);
      fDocC += toCents(f.doctor);
      fClinC += toCents(f.clinicShare);
      fExtraC += toCents(f.frozenExtras);
    }
    final ex = repos.expenses.monthExpenseTotals(month);

    return _monthlyLayout(
      rows: rows,
      revenue: fromCents(toCents(grand.grandTotal) + fRevC),
      doctor: fromCents(toCents(grand.doctorTotal) + fDocC),
      clinic: fromCents(toCents(grand.clinicTotal) + fClinC),
      expenses: ex.total,
      lab: grand.prosLabCost,
      analyses: fromCents(toCents(analysesRevenue(records, period: month)) + fExtraC),
      ratesOn: ratesOn,
    );
  }

  Widget _monthlyLayout({
    required List<ClinicProfitRow> rows,
    required num revenue,
    required num doctor,
    required num clinic,
    required num expenses,
    required num lab,
    required num analyses,
    required bool ratesOn,
  }) {
    return ListView(
      key: const Key('profits-section'),
      padding: const EdgeInsets.fromLTRB(14, 0, 14, 90),
      children: [
        _summaryCard(
          period:'${arMonths[monthIdx]} $selectedYear',
          net:clinicProfitNet(clinic:clinic,revenue:revenue,lab:lab,expenses:expenses,extras:analyses,ratesOn:ratesOn),
          extras:analyses,expenses:expenses,currency:ref.watch(currencyProvider)),
        ProfitsClinicsTable(
          title: 'أرباح العيادات — ${arMonths[monthIdx]} $selectedYear',
          rows: rows,
          showDoctor: ratesOn,
        ),
        const SizedBox(height: 4),
        // م178 — جدول الإجمالي العام: المصروفات تحت عمود ربح العيادة.
        ProfitsGrandTable(
          revenue: revenue,
          doctor: doctor,
          clinic: clinic,
          expenses: expenses,
          // م187 — قيمة المختبرات: صفّها + صفّ «صافي بعد المختبرات» يفسّران
          // فرقَ (الإيراد − الحصتين) الذي كان بلا تفسير (بلاغ المالك).
          lab: lab,
          // م188 — إيراد التحاليل الثلاثية: صفٌّ تحت المصروفات يُضاف
          // لصافي العيادة وحدها (إيرادٌ خاصٌّ بها — قرار المالك).
          analyses: analyses,
          showDoctor: ratesOn,
        ),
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
    MoneyRange sourceRange, {
    bool flagOn = false,
    YearServe? yearServe,
    YearReport? prevServed,
    Set<String> pending = const <String>{},
  }) {
    final repos = ref.read(reposProvider);
    num expensesOf(String m) => repos.expenses.monthExpenseTotals(m).total;
    List<ClinicProfitRow> frozenOf(String m) =>
        frozenClinicProfitRows(cfg, m);

    final hasSnap =
        flagOn &&
        yearServe != null &&
        yearServe.months.any(
          (m) => m.source == MoneySource.snapshot && m.money != null,
        );
    final YearReport rep;
    final List<ClinicProfitRow> clinicRows;
    if (hasSnap) {
      final hybrid = buildHybridYearView(
        selectedYear,
        yearServe: yearServe,
        records: records,
        prosthetics: prosthetics,
        debts: debts,
        clinics: clinics,
        doctorPct: doctorPct,
        expensesOf: expensesOf,
        frozenRowsOf: frozenOf,
        sourceFrom: sourceRange.from,
        sourceToExcl: sourceRange.toExcl,
      );
      rep = hybrid.report;
      clinicRows = hybrid.clinicRows;
    } else {
      rep = yearReport(
        selectedYear,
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
      clinicRows = yearlyClinicRows(
        selectedYear,
        records: records,
        prosthetics: prosthetics,
        debts: debts,
        clinics: clinics,
        doctorPct: doctorPct,
        frozenRowsOf: frozenOf,
      );
    }
    // YoY: مقارنة بالسنة السابقة إن كانت ضمن سنوات البيانات.
    //
    // م281/ي-1 — قائمةُ السنوات من المزوّد لا من مسحِ القوائم: القوائمُ
    // هنا **مقصورةٌ على سنتين**، فحسابُ السنوات منها كان سيُخفي سنواتٍ
    // أقدمَ ⇒ تختفي المقارنةُ خطأً. والمزوّدُ يسأل القاعدةَ عن كلِّ السنوات.
    final prevYear = '${int.parse(selectedYear) - 1}';
    final years = ref.watch(profitYearsProvider);
    final prev = !flagOn
        ? (years.contains(prevYear)
        ? yearReport(
            prevYear,
            records: records,
            prosthetics: prosthetics,
            debts: debts,
            doctorPct: doctorPct,
            expensesOf: expensesOf,
            frozenRowsOf: frozenOf,
            sourceFrom: sourceRange.from,
            sourceToExcl: sourceRange.toExcl,
          )
        : null)
        : (pending.isEmpty ? prevServed : null);

    return _yearlyRender(rep, prev, clinicRows, cur, ratesOn,
        pending: pending);
  }

  Widget _yearlyRender(YearReport rep, YearReport? prev,
      List<ClinicProfitRow> clinicRows, String cur, bool ratesOn,
      {Set<String> pending = const <String>{}}) {
    final n = formatNumber;
    return ListView(
      key: const Key('profits-year-section'),
      padding: const EdgeInsets.fromLTRB(14, 0, 14, 90),
      children: [
        // ── 🔴 م297 — تنبيهُ «السنةُ غيرُ مكتملة» قبل أيِّ رقم ──────────
        //
        // لا يُعرض إلا حين يضيق مدى القراءة عن السنة (اليوم: مستحيلٌ لأن
        // المدى يُحسب من السنة نفسِها — فالبانرُ **حارسُ مستقبلٍ** يشتغل
        // يومَ تُضيَّق النافذة في ي-9). والغرضُ ألّا يُقرأ رقمٌ ناقصٌ
        // حقيقةً مطلقة.
        if (!rep.complete)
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
        _summaryCard(period:selectedYear,net:ratesOn?rep.net:rep.netOff,extras:rep.analyses,
          expenses:rep.expenses,currency:cur,annual:true,
          yoy:prev==null||!rep.complete||!prev.complete?null:yoyPct(ratesOn?rep.net:rep.netOff,ratesOn?prev.net:prev.netOff)),
        YearKpiCards(items: [
          // م180 — الميزة مطفأة: الصافي = الإيراد − المصروفات (كله
          // للعيادة) وتغيب بطاقتا الطبيب/العيادة كلياً.
          YearKpi('إجمالي الإيراد', '${n(rep.totalReceipts)} $cur',
              GlassColors.of(context).goldDark,
              keyId: 'prof-year-grand',
              yoy: prev == null ? null : yoyPct(rep.totalReceipts, prev.totalReceipts)),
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
          YearKpi(
              'هامش الصافي',
              '${(ratesOn ? rep.marginPct : rep.marginOffPct).toStringAsFixed(1)}٪',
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
          child: TextButton.icon(
            label:const Text('عرض كل أعمدة الجدول'),
            key: const Key('prof-pnl-expand'),
            style:TextButton.styleFrom(visualDensity:VisualDensity.compact),
            icon: Icon(Icons.open_in_full_rounded,
                size: 18, color: (GlassColors.active(context) ? GlassColors.of(context).brandIcon : GlassColors.of(context).brand600)),
            onPressed: () => showYearPnlFullSheet(context,
                report: rep, showDoctor: ratesOn),
          ),
        ),
        YearPnlTable(
            pendingMonths: pending,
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
                                      color: GlassColors.of(context).brandText)),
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
  Widget _summaryCard({required String period,required num net,required num extras,
      required num expenses,required String currency,bool annual=false,num? yoy}) {
    Widget metric(String label,num value,{Key? key}) => Expanded(child:Column(
      crossAxisAlignment:CrossAxisAlignment.start,children:[
        Text(label,style:const TextStyle(color:Color(0xFFD4F0E6),fontSize:12)),
        FittedBox(fit:BoxFit.scaleDown,child:Text(formatNumber(value),key:key,style:const TextStyle(
          color:Colors.white,fontSize:16,fontWeight:FontWeight.w800,fontFeatures:[FontFeature.tabularFigures()]))),
      ]));
    return Container(
      margin:const EdgeInsets.only(bottom:14),
      padding:const EdgeInsets.symmetric(horizontal:18,vertical:15),
      decoration:BoxDecoration(
        gradient:const LinearGradient(begin:Alignment.topRight,end:Alignment.bottomLeft,
          colors:[Color(0xFF0D5649),Color(0xFF073A37)]),
        borderRadius:BorderRadius.circular(22),
        boxShadow:const [BoxShadow(color:Color(0x16063630),blurRadius:14,offset:Offset(0,5))]),
      child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
        Row(children:[
          const Icon(Icons.account_balance_wallet_outlined,color:Color(0xFFFFDE98),size:19),
          const SizedBox(width:7),
          const Expanded(child:Text('صافي ربح العيادة',style:TextStyle(color:Colors.white,fontSize:14,fontWeight:FontWeight.w700))),
          Text(period,style:const TextStyle(color:Color(0xFFD4F0E6),fontSize:12)),
        ]),
        const SizedBox(height:5),
        FittedBox(fit:BoxFit.scaleDown,child:Text('${formatNumber(net)} $currency',
          key:Key(annual?'prof-year-net':'prof-month-net'),
          style:const TextStyle(color:Colors.white,fontSize:28,fontWeight:FontWeight.w900,
            fontFeatures:[FontFeature.tabularFigures()]))),
        if(yoy!=null)Text('${yoy>=0?'+':''}${yoy.toStringAsFixed(1)}٪ عن السنة السابقة',
          style:const TextStyle(color:Color(0xFFFFDE98),fontSize:12)),
        const Divider(height:22,color:Color(0x33FFFFFF)),
        Row(children:[metric('إيرادات إضافية',extras),const SizedBox(width:12),metric('المصروفات',expenses,key:annual?const Key('prof-year-exp'):null)]),
      ]),
    );
  }

  Widget _viewPill(String id, String label) {
    final on = view == id;
    return Expanded(
      child: InkWell(
        key: Key('prof-view-$id'),
        borderRadius: BorderRadius.circular(12),
        onTap: () => setState(() => view = id),
        child: AnimatedContainer(
          duration:MediaQuery.disableAnimationsOf(context)?Duration.zero:const Duration(milliseconds:180),
          padding: const EdgeInsets.symmetric(vertical: 10),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: on ? GlassColors.of(context).brand600 : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Text(label,
              style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: on ? Colors.white : GlassColors.of(context).strong)),
        ),
      ),
    );
  }

  /// v53 — رقاقة منتقٍ أنيقة: حد ذهبي + أيقونة، تحتضن DropdownButton.
  Widget _pickerChip({required IconData icon, required Widget child}) =>
      Container(
        padding: const EdgeInsetsDirectional.only(start: 10, end: 6,top:8,bottom:8),
        decoration: BoxDecoration(
          color: GlassColors.of(context).surface,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: GlassColors.of(context).line, width: 1),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 14, color: GlassColors.of(context).brandText),
          const SizedBox(width: 4),
          child,
        ]),
      );
}
