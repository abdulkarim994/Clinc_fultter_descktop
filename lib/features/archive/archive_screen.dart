/// شاشة الأرشيف — نقل بنيوي لـ ArchiveTab.vue فوق month_stats المنقولة
/// حرفياً: قائمة الأشهر تنازلياً ببطاقات (كاش/تحويل/تركيبات + الإجمالي)،
/// وتفصيل الشهر ببطاقات الملخص وقائمة سجلاته مرتبة بالأحدث (byNewestFirst).
/// المصدر: القاعدة المحلية كاملة (أوفلاين أولاً) — التحديث السحابي الخلفي
/// يأتي مع نقل Supabase في م5، وكذلك طباعة الشهر.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/theme/phone_glass_theme.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/js_compat.dart';
import '../finance/finance_screen.dart' show financeRevProvider;
import '../finance/money_snapshot_serving.dart';
import '../patients/patients_tab.dart' show patientsRevProvider;
import '../print/print_service.dart';
import '../print/reports.dart';
import '../print/treatment_tables.dart';
import 'month_stats.dart';
import '../../core/widgets/app_toast.dart' show showAppToast;

/// م228 (مرحلة ثلاث/أ من خطة م223) — **مجاميعُ الأرشيف تُحسب مرةً لكلِّ
/// تغييرِ بيانات، لا مرةً لكلِّ فتحةِ شاشة.**
///
///  ## لماذا هذا هو الجواب، وقد قِيس
///
///  م226 و م227 حسّنا الجزءَ الحسابيَّ (تربيعيةٌ مقتولة · 16 مروراً ← واحد)،
///  لكن القياسَ قال بوضوح: **92% من زمن شاشة الأرشيف قراءةٌ خالصة** —
///  `getAll` وفكُّ ترميز مدوّنة JSON لثمانيةِ آلافٍ وخمسِ مئة صف (196 م.ث من
///  213). فلا تحسينٌ حسابيٌّ يمسّ ذلك.
///
///  والجوابُ إمّا **جدولُ مجاميعَ محفوظٌ** يُحدَّث مع كلِّ كتابة — وهو أخطرُ
///  تغييرٍ ممكنٍ في مسارِ مال (يلمس كلَّ كتابةٍ ويقبل الانحراف) — أو **ألا
///  نُعيد الحسابَ إذا لم تتغيّر البيانات**. والثانيةُ تعطي المكسبَ نفسَه في
///  الاستعمال الحقيقي بلا لمسِ سطرٍ في الكتابة وبلا احتمالِ انحرافٍ أصلاً:
///  المفتاحُ هو نبضةُ البيانات، فلا يمكن أن تُقرأ قيمةٌ بائدةٌ بنيوياً.
///
///  ## ما يتغيّر في الاستعمال
///
///  فتحُ الأرشيف ← الدخولُ إلى شهر ← الرجوع ← تبديلُ شهرٍ آخر: كان كلُّ
///  واحدةٍ من هذه **213 م.ث** (قراءةٌ كاملةٌ + حسابٌ لكلِّ الأشهر). صارت
///  الأولى وحدَها بكلفة، والبقيةُ **صفرُ قراءةٍ وصفرُ حساب**.
///
///  وكلُّ كتابةٍ حقيقية (`bumpDataRevision`) تُبطل الذاكرةَ فوراً — فالرقمُ
///  المعروضُ لا يتأخّر لحظةً عن الحقيقة.
///
///  ## والحسابُ نفسُه لم يُلمَس
///
///  `monthData` هي هي، والدلاءُ هي هي (م227). المتغيّرُ **متى** تُنادى لا
///  **كيف** تحسب — فلا رقمَ يمكن أن يتغيّر.
final archiveMonthsProvider = Provider<
    ({
      List<String> months,
      Map<String, MonthData> data,
      Map<String, List<Map<String, Object?>>> recsByMonth,
      Map<String, List<Map<String, Object?>>> prosByMonth,
      List<Map<String, Object?>> debts,
    })>((ref) {
  ref.watch(patientsRevProvider);
  ref.watch(financeRevProvider);
  final repos = ref.watch(reposProvider);
  // F2 — لقطاتُ المال: الأشهرُ من فهرسٍ (DISTINCT) والأرقامُ من اللقطات؛
  // المفتاحُ `moneySnapshots=false` ⇒ المسارُ القديمُ الكامل أدناه حرفياً.
  if (ref.watch(moneySnapshotsFlagProvider)) {
    final svc = ref.watch(moneySnapshotServiceProvider);
    final queue = ref.watch(snapshotBuildQueueProvider);
    final pct = moneyDoctorPct(ref);
    final all = archiveMonthIndex(repos.db, svc);
    final data = archiveDataFor(all, svc, queue, pct);
    return (
      months: [for (final m in all) if (data.containsKey(m)) m],
      data: data,
      recsByMonth: const <String, List<Map<String, Object?>>>{},
      prosByMonth: const <String, List<Map<String, Object?>>>{},
      debts: const <Map<String, Object?>>[],
    );
  }
  final records = repos.records.getAll();
  final prosthetics = repos.prosthetics.getAll();
  final debts = repos.debts.getAll();
  final rb = groupByMonth(records);
  final pb = groupByMonth(prosthetics);
  final months = monthsOf(records, prosthetics);
  const empty = <Map<String, Object?>>[];
  return (
    months: months,
    data: {
      for (final m in months)
        m: monthData(m,
            records: rb[m] ?? empty,
            prosthetics: pb[m] ?? empty,
            debts: debts),
    },
    recsByMonth: rb,
    prosByMonth: pb,
    debts: debts,
  );
});

class ArchiveScreen extends ConsumerStatefulWidget {
  const ArchiveScreen({super.key});

  @override
  ConsumerState<ArchiveScreen> createState() => _ArchiveScreenState();
}

class _ArchiveScreenState extends ConsumerState<ArchiveScreen> {
  String? detailMonth;

  @override
  Widget build(BuildContext context) {
    // م228 — كلُّ شيءٍ من مزوّدٍ مذكّرٍ يراقب نبضتي البيانات وحدَهما:
    // القراءةُ والتجميعُ وحسابُ كلِّ الأشهر يجري **مرةً لكلِّ تغييرِ بيانات**
    // لا مرةً لكلِّ فتحةِ شاشةٍ أو رجوعٍ من تفصيلِ شهر.
    //
    // (م227 داخل المزوّد: تجميعٌ واحدٌ بالشهر بدل 16 مروراً على القوائم
    //  الكاملة — والدلوُ يساوي ما كان `_inMonth` يختاره ببرهان.)
    final arch = ref.watch(archiveMonthsProvider);
    final recsByMonth = arch.recsByMonth;
    final prosByMonth = arch.prosByMonth;
    const empty = <Map<String, Object?>>[];

    // مجاميعُ الشهر من الذاكرة؛ والتراجعُ إلى الحساب لشهرٍ غيرِ مفهرسٍ
    // (لا يحدث في المسار العادي — الأشهرُ من نفس المصدر).
    MonthData dataOf(String m) =>
        arch.data[m] ??
        monthData(m,
            records: recsByMonth[m] ?? empty,
            prosthetics: prosByMonth[m] ?? empty,
            debts: arch.debts);

    if (detailMonth == null) {
      final months = arch.months;
      return Scaffold(
        appBar: AppBar(title: const Text('الأرشيف')),
        body: months.isEmpty
            ? Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.folder_outlined,
                        size: 52, color: GlassColors.of(context).goldDark),
                    SizedBox(height: 10),
                    Text('لا توجد بيانات مسجلة',
                        style: TextStyle(
                            fontWeight: FontWeight.w700, fontSize: 14)),
                  ],
                ),
              )
            : ListView(
                padding: const EdgeInsets.fromLTRB(14, 14, 14, 40),
                children: [
                  for (final m in months)
                    Builder(builder: (context) {
                      final d = dataOf(m);
                      return Card(
                        margin: const EdgeInsets.symmetric(vertical: 5),
                        child: InkWell(
                          key: Key('arch-month-$m'),
                          borderRadius: BorderRadius.circular(12),
                          onTap: () => setState(() => detailMonth = m),
                          child: Padding(
                            padding: const EdgeInsets.all(14),
                            child: Column(
                              children: [
                                Row(children: [
                                  Icon(Icons.calendar_month_rounded,
                                      size: 18,
                                      color: GlassColors.of(context).goldDark),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(m,
                                        style: TextStyle(
                                            fontWeight: FontWeight.w800,
                                            fontSize: 14,
                                            color: (GlassColors.active(context) ? GlassColors.of(context).brandText : BrandColors.brand700))),
                                  ),
                                  Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.end,
                                    children: [
                                      Text(d.total.toStringAsFixed(2),
                                          style: TextStyle(
                                              fontWeight: FontWeight.w900,
                                              fontSize: 15,
                                              color:
                                                  GlassColors.of(context).goldDark)),
                                      Text('إجمالي الدخل',
                                          style: TextStyle(
                                              fontSize: 11.5,
                                              color: GlassColors.of(context).mut2)),
                                    ],
                                  ),
                                ]),
                                const SizedBox(height: 10),
                                Row(children: [
                                  _MiniStat('كاش',
                                      d.cash.toStringAsFixed(2)),
                                  _MiniStat('تحويل',
                                      d.xfer.toStringAsFixed(2)),
                                  _MiniStat('تركيبات',
                                      d.prosTotal.toStringAsFixed(2)),
                                ]),
                              ],
                            ),
                          ),
                        ),
                      );
                    }),
                ],
              ),
      );
    }

    // ── تفصيل شهر ──
    final m = detailMonth!;
    final d = dataOf(m);
    // م227 — دلوُ هذا الشهر وحدَه؛ و`detailRecords` يُعيد التصفيةَ به.
    var mRecs = recsByMonth[m] ?? empty;
    var mPros = prosByMonth[m] ?? empty;
    var debts = arch.debts;
    if (!recsByMonth.containsKey(m) &&
        !prosByMonth.containsKey(m) &&
        ref.read(moneySnapshotsFlagProvider)) {
      // F2 — الأرشيفُ من اللقطات: التفصيلُ بالقراءة المقصورةِ على الشهر
      // (الديونُ كاملةً دائماً — لا تُبرَّد ولا تُقصَّر).
      final svc = ref.read(moneySnapshotServiceProvider);
      final rows = svc.readRows(m);
      mRecs = rows.records;
      mPros = rows.prosthetics;
      debts = archiveDetailDebts(svc, m, rows.debts);
    }
    final recs = detailRecords(m,
        records: mRecs, prosthetics: mPros, debts: debts);

    return Scaffold(
      appBar: AppBar(
        title: Text('الأرشيف — $m'),
        leading: IconButton(
          key: const Key('arch-back'),
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: () => setState(() => detailMonth = null),
        ),
        actions: [
          IconButton(
            key: const Key('arch-print'),
            tooltip: 'طباعة',
            icon: const Icon(Icons.print_rounded),
            onPressed: () async {
              // printMonth حرفياً: المعالجات = النقدية + دفعات الديون
              // العادية مرتبة بالتاريخ (بتطبيع الأرقام العربية للصفوف
              // القديمة)، والتركيبات كل صفوف الشهر، والديون المعلقة كلها.
              String norm(Object? s) => '$s'
                  .replaceAllMapped(RegExp('[٠-٩]'),
                      (m) => '${'٠١٢٣٤٥٦٧٨٩'.indexOf(m[0]!)}')
                  .replaceAll('/', '-');
              // م114 — الأحدث أولاً في طباعة الشهر.
              int byDate(Map a, Map b) =>
                  norm(b['date']).compareTo(norm(a['date']));
              final allRecs = [
                ...getMonthRecs(mRecs, debts, m),
                ...getMonthRegDebtPays(mRecs, debts, m),
              ]..sort(byDate);
              final mp = [...getMonthPros(mPros, m)]..sort(byDate);
              final cfg = ref.read(appConfigProvider);
              final tables = buildTreatmentTables(allRecs,
                  fallbackPct: jsNumber(jsOr(cfg['doctorPct'], 50)));
              final pending = [
                for (final dd in debts)
                  if (dd['status'] != 'paid') dd,
              ];
              final fonts = await loadPdfBrand(ref);
              final bytes = await monthlyReportPdf(
                fonts,
                month: m,
                centerName: '${jsOr(cfg['centerName'], '')}',
                currency: ref.read(currencyProvider),
                data: d,
                recTables: tables,
                prosRows: mp,
                pendingDebts: pending,
              );
              if (!context.mounted) return;
              final msg = await printOrSharePdf(
                  ref.read(dbDirProvider), bytes, 'report_$m.pdf',
                  context: context);
              if (context.mounted) {
                showAppToast(context, msg);
              }
            },
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 40),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                children: [
                  Row(children: [
                    _MiniStat('كاش', d.cash.toStringAsFixed(2)),
                    _MiniStat('تحويل', d.xfer.toStringAsFixed(2)),
                    _MiniStat('تركيبات', d.prosTotal.toStringAsFixed(2)),
                  ]),
                  const Divider(height: 20),
                  Text('الإجمالي الكلي',
                      style:
                          TextStyle(fontSize: 11.5, color: GlassColors.of(context).mut2)),
                  Text(d.total.toStringAsFixed(2),
                      key: const Key('arch-total'),
                      style: TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w900,
                          color: GlassColors.of(context).goldDark)),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Text('سجلات الشهر',
              style: TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 13.5,
                  color: (GlassColors.active(context) ? GlassColors.of(context).brandText : BrandColors.brand900))),
          const SizedBox(height: 4),
          if (recs.isEmpty)
            Card(
              child: Padding(
                padding: EdgeInsets.all(18),
                child: Text('لا توجد سجلات',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: GlassColors.of(context).mut2)),
              ),
            )
          else
            for (final r in recs)
              Card(
                margin: const EdgeInsets.symmetric(vertical: 3),
                child: ListTile(
                  dense: true,
                  title: Text('${r['name'] ?? ''}',
                      style: const TextStyle(
                          fontSize: 12.5, fontWeight: FontWeight.w700)),
                  subtitle: Text(
                      '${r['date'] ?? ''} | ${r['service'] ?? ''}',
                      style: const TextStyle(fontSize: 11)),
                  trailing: Text(
                    jsNumOr0(jsOr(r['amount'], r['doctorShare']))
                        .toStringAsFixed(2),
                    style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w800,
                        color: GlassColors.of(context).green),
                  ),
                ),
              ),
        ],
      ),
    );
  }
}

class _MiniStat extends StatelessWidget {
  const _MiniStat(this.label, this.value);

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Column(
        children: [
          Text(label,
              style: TextStyle(fontSize: 11.5, color: GlassColors.of(context).mut2)),
          const SizedBox(height: 2),
          Text(value,
              style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: (GlassColors.active(context) ? GlassColors.of(context).brandText : BrandColors.brand700))),
        ],
      ),
    );
  }
}
