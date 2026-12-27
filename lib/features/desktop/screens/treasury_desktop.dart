/// م154 — الخزينة المكتبية الجديدة (قرار المالك): جداول منظمة بنمط
/// جدول المختبرات الذي اختاره.
///
/// وضعان يبدّل بينهما زرٌّ صغير أعلى الشاشة (توأم مبدّل الحجوزات):
/// • «التفصيل»: يمينٌ بصفوفٍ بسيطة — كل عيادة باسمها وجنبه إجماليها
///   الشهري، وصفّان مستقلان: «إيراد التحاليل الثلاثية» و«المصروفات».
///   الضغط يفتح يساراً جدولاً منظماً (التاريخ/الاسم/الدفع/القيمة) فوقه
///   بحثٌ وفلترة كاش/تحويل وطباعةٌ حسب الظاهر؛ وتفصيل العيادة فيه تبويب
///   «تركيبات» بجدولٍ منظم بنفس معلومات البطاقات السابقة.
/// • «الإجمالي»: جدولٌ واحد — العيادات/التحاليل/المصروفات × (كاش/تحويل/
///   إجمالي) + صف الصافي بعد الخصم.
///
/// كل القيم بنطاق شهر المبدّل القائم فتصفر تلقائياً مطلع كل شهر —
/// والتحاليل ضمنها الآن (أرشيفها الدائم انتقل إلى «السجلات»). المنطق
/// المالي كله من treasury_logic النقية بلا أي تعديل.
library;

import '../../finance/financial_changes.dart';
import '../../finance/treasury_overview.dart';
import '../../finance/treasury_read.dart';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/providers.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/utils/js_compat.dart';
import '../../expenses/expenses_report.dart'
    show expenseCategoryLabel, expenseIsCash;
import '../../finance/analyses_filter.dart'
    show monthAnalysesRows, monthAnalysesTotals;
// م-مرحلة5 — لافتةُ تغطية البيانات («جارٍ الجلب…»/«غير مكتملة»).
import '../../finance/money_tables.dart'
    show MoneyTables;
import '../../finance/scoped_money_reads.dart' show prosCaseLinkTables;
import '../../finance/treasury_logic.dart';
// م168 — رؤية الشهر المركزية للتحاليل (اختفاء شامل بعد تاريخ الإيقاف).
import '../../settings/analyses3.dart' show triVisibleInMonth;
// م170 — العيادات المؤرشفة (عرض تاريخي) واللقطات المجمدة للمحذوفة.
import '../../settings/clinic_admin.dart'
    show FrozenRow, archivedClinicsOf, frozenRowsForMonth, frozenTotalsForMonth;
import '../../finance/treasury_tables.dart';
import '../../print/treatment_tables.dart' show formatNumber;
import '../../staff/staff_gate.dart' show staffAllowed;
import '../desktop_prefs.dart' show desktopPrefsProvider, saveDesktopPref;
import '../widgets/split_view.dart' show DesktopSplitView;

typedef _JMap = Map<String, Object?>;

/// مفتاح حفظ وضع العرض (تفصيل/إجمالي) — محلي للجهاز.
const _kViewKey = 'treasury.view.totals';

class DesktopTreasuryScreen extends ConsumerStatefulWidget {
  const DesktopTreasuryScreen({super.key});

  @override
  ConsumerState<DesktopTreasuryScreen> createState() =>
      _DesktopTreasuryScreenState();
}

class _DesktopTreasuryScreenState
    extends ConsumerState<DesktopTreasuryScreen> {
  /// الاختيار في وضع التفصيل: null | 'anal' | 'exp' | عيادة بسابقة c:.
  String? _sel;
  String? _visibleMonth;

  /// م470 — روابطُ جدول التركيبات مذكَّرةً **بهويةِ جداول الشهر** (توأمُ
  /// الهاتف): تتغيّر الهويةُ مع كلِّ نبضةِ بيانات أو قلبِ مفتاحَي التقصير
  /// فقط، فإعاداتُ البناء الأخرى (اختيارٌ · تبويب) بلا استعلام.
  MoneyTables? _linksSrc;
  ({List<_JMap> debts, List<_JMap> prosthetics})? _links;
  ({List<_JMap> debts, List<_JMap> prosthetics}) _prosLinks(MoneyTables tb) {
    if (!identical(tb, _linksSrc) || _links == null) {
      _links = prosCaseLinkTables(ref.read(reposProvider), tb,
          scopedMonth: true, scopedDebts: true);
      _linksSrc = tb;
    }
    return _links!;
  }

  /// تبويب تفصيل العيادة: false = الحركات، true = التركيبات.
  bool _prosTab = false;

  /// تجاوز محلي لوضع العرض — null = اتبع المحفوظ (الافتراضي: التفصيل).
  bool? _totalsView;

  /// م260/ب-1 — المصدرُ المذكَّر بدل ستِّ قراءاتٍ كاملةٍ لكلِّ إعادةِ رسم.
  ///
  /// كان هذا الملفُّ يقرأ الجداولَ كاملةً **ستَّ مرات** في كلِّ بناء (ثلاثٌ
  /// هنا، وواحدةٌ في `build`، واثنتان في جدول التركيبات) — بينما توأمُه
  /// `treasury_section.dart` (الهاتف) يقرأ من `moneyTablesProvider`
  /// المذكَّر منذ م231. **نقضٌ صريحٌ لقاعدة النظير (§17-٣)** نجا لأن
  /// حارسَ م231 البنيويَّ لم يُدرج نسخةَ المكتب في قائمته.
  ///
  /// والمزوّدُ يراقب النبضاتِ الثلاث (`patientsRev` · `financeRev` ·
  /// `apptRev`) — أي **تغطيةٌ أوسعُ** من `financeRev` وحدَه الذي كان هنا،
  /// فلا نفقد إبطالاً بل نكسبه.
  /// م280/ي-1 — والمصدرُ صار **مقصوراً على الشهر المعروض** خلف مفتاحٍ مطفأ،
  /// **في نفس الميلستون مع توأمِه `treasury_section.dart`** (§17-٣). وهذا
  /// الملفُّ بالذات وقع فيه نقضُ قاعدة النظير مرّتين (م225 ثم م260)، فلا
  /// يُترك لجولةٍ لاحقة.
  @override
  Widget build(BuildContext context) {
    final month = ref.watch(selectedMonthProvider);
    if (_visibleMonth != month) {
      _visibleMonth = month;
      _sel = null;
      _prosTab = false;
      _links = null;
      _linksSrc = null;
    }
    final overview = treasuryOverview(ref, month);
    if (overview != null && (overview.isLoading || overview.hasError)) {
      return treasuryPending(ref, month, overview);
    }
    final cloud = overview?.value;
    final local = cloud == null ? ref.watch(treasuryLocalTablesProvider(month)) : null;
    late final tb = local!;
    late final s = TreasurySlice(
      month,
      records: tb.records,
      prosthetics: tb.prosthetics,
      debts: tb.debts,
    );
    late final records = tb.records;
    // المصاريفُ جدولٌ خارجَ جداول المال الثلاثة، وقراءتُه مفهرسةٌ بالشهر
    // (`monthExpenseTotals`) لا مسحاً كاملاً — فتبقى كما هي.
    final repos = ref.watch(reposProvider);
    final cur = ref.watch(currencyProvider);
    final clinics = ref.watch(clinicsProvider);
    final n = formatNumber;
    final det = staffAllowed('treasury.details');
    late final anal = monthAnalysesTotals(records, month: month);
    late final ex = repos.expenses.monthExpenseTotals(month);
    late final t = treasuryTotals(s);
    // م168 — رؤية التحاليل لهذا الشهر: الأشهر التاريخية (حتى شهر
    // الإيقاف) تبقى ببندها وقيمها، والتالية تختفي كلياً بلا فراغ —
    // ولو كان بند التحاليل محدداً في شهرٍ مخفي يُعامل كلا تحديد.
    final cfg170 = ref.watch(appConfigProvider);
    final triSee = triVisibleInMonth(cfg170, month);
    // م170 — المؤرشفة ذات النشاط + لقطات المحذوفة المجمدة (عرضٌ فقط).
    final archivedActive = [
      for (final a in archivedClinicsOf(cfg170))
        if ((cloud?.clinic(a) ?? (clinicCash(s, a) + clinicXfer(s, a) + clinicProsTotalPaid(s, a))) !=
            0)
          a,
    ];
    final frozenRows = frozenRowsForMonth(cfg170, month);
    final frozenTot = frozenTotalsForMonth(cfg170, month);
    final effSel = (_sel == 'anal' && !triSee) ? null : _sel;

    final saved = ref.watch(desktopPrefsProvider)[_kViewKey];
    final totalsView = _totalsView ?? (saved is bool ? saved : false);

    // ── الرأس: العنوان + مبدّل التفصيل/الإجمالي ──────────────────────────
    final headerRow = Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
      child: Row(children: [
        Icon(Icons.account_balance_rounded,
            size: 18, color: BrandColors.goldDark),
        const SizedBox(width: 8),
        Expanded(
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text('خزينة $month',
              style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w900,
                  color: BrandColors.brandText)),
            ),
          ),
        ),
        TreasuryViewSwitcher(
          totals: totalsView,
          onChanged: (v) {
            setState(() => _totalsView = v);
            saveDesktopPref(ref, _kViewKey, v);
          },
        ),
      ]),
    );
    // م-مرحلة5 — تحت الرأس في الوضعين: إن لم تكن بياناتُ الشهر مكتملةً
    // محلياً تُجلب من السحابة، والأرقامُ تُوسَم «غير مكتملة» حتى تكتمل.
    final header = headerRow;
    if (totalsView) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          header,
          FinancialSourceNote(server: cloud != null),
          Expanded(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: ListView.builder(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                  itemCount: 1,
                  itemBuilder: (context, _) => TreasuryTotalsTable(
                    month: month,
                    // م170 — مجاميع الشهر تشمل لقطات المحذوفة المجمدة.
                    clinicsCash: (cloud?.amount('clinicCash') ?? t.cash) + frozenTot.cash,
                    clinicsXfer: (cloud?.amount('clinicXfer') ?? t.xfer) + frozenTot.xfer,
                    // م156 — التركيبات المدفوعة كاش/تحويل بصفٍّ مستقل.
                    prosCash: (cloud?.amount('prosCash') ?? prosPaidByMethod(s.pros, s.pdPays).cash) +
                        frozenTot.prosCash,
                    prosXfer: (cloud?.amount('prosXfer') ?? prosPaidByMethod(s.pros, s.pdPays).xfer) +
                        frozenTot.prosXfer,
                    analCash: (cloud?.amount('analCash') ?? anal.cash) + frozenTot.analCash,
                    analXfer: (cloud?.amount('analXfer') ?? anal.transfer) + frozenTot.analXfer,
                    expCash: (cloud?.amount('expCash') ?? ex.cash),
                    expXfer: (cloud?.amount('expXfer') ?? ex.xfer),
                    expTotal: (cloud?.expenses ?? ex.total),
                    det: det,
                    // م168 — إخفاء صف التحاليل للأشهر التالية للإيقاف.
                    showAnal: triSee,
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    }

    // ── وضع «التفصيل»: Master/Detail بنمط جدول المختبرات ─────────────────
    final masterEntries = <_MasterEntry>[
      for (final cli in clinics) _ClinicEntry(cli, archived: false),
      for (final cli in archivedActive) _ClinicEntry(cli, archived: true),
      for (final f in frozenRows) _FrozenEntry(f),
      const _DividerEntry(),
      if (triSee) const _AnalEntry(),
      const _ExpEntry(),
    ];
    final master = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        header,
        FinancialSourceNote(server: cloud != null),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.fromLTRB(12, 2, 12, 12),
            itemCount: masterEntries.length,
            itemBuilder: (context, index) => switch (masterEntries[index]) {
              _ClinicEntry(:final name, :final archived) => Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: TreasuryMasterRow(
                  key: Key('tr2-row-$name'),
                  icon: archived
                      ? Icons.history_rounded
                      : Icons.apartment_rounded,
                  label: archived ? '$name (مؤرشفة)' : name,
                  value: det
                      ? '${n((cloud?.clinic(name) ?? (clinicCash(s, name) + clinicXfer(s, name) + clinicProsTotalPaid(s, name))))} $cur'
                      : '—',
                  selected: _sel == 'c:$name',
                  onTap: () => setState(() {
                    _sel = 'c:$name';
                    _prosTab = false;
                  }),
                ),
              ),
              _FrozenEntry(:final row) => Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: TreasuryMasterRow(
                  key: Key('tr2-row-frozen-${row.clinic}'),
                  icon: Icons.lock_outline_rounded,
                  label: '${row.clinic} 🔒 (محذوفة)',
                  value: det
                      ? '${n(jsNumOr0(row.fields['cash']) + jsNumOr0(row.fields['xfer']) + jsNumOr0(row.fields['prosCash']) + jsNumOr0(row.fields['prosXfer']))} $cur'
                      : '—',
                  onTap: () => _showFrozenDetail(row, cur),
                ),
              ),
              _DividerEntry() => Divider(height: 18, color: BrandColors.line),
              _AnalEntry() => Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: TreasuryMasterRow(
                  key: const Key('tr2-row-anal'),
                  icon: Icons.biotech_rounded,
                  label: 'إيراد التحاليل الثلاثية',
                  value: det ? '${n(cloud?.analyses ?? (anal.cash + anal.transfer))} $cur' : '—',
                  color: BrandColors.green,
                  selected: effSel == 'anal',
                  onTap: () => setState(() => _sel = 'anal'),
                ),
              ),
              _ExpEntry() => TreasuryMasterRow(
                key: const Key('tr2-row-exp'),
                icon: Icons.receipt_long_rounded,
                label: 'المصروفات',
                value: det ? '${n((cloud?.expenses ?? ex.total))} $cur' : '—',
                color: BrandColors.redText,
                selected: _sel == 'exp',
                onTap: () => setState(() => _sel = 'exp'),
              ),
            },
          ),
        ),
      ],
    );

    Widget? detail;
    if (effSel != null) {
      if (cloud == null) {
        detail = _detail(s, tb, cur, effSel);
      } else {
        final key = (month: month, section: effSel);
        final request = treasuryDetail(ref, key);
        if (request.isLoading || request.hasError) {
          detail = treasuryDetailPending(ref, key, request.hasError);
        } else {
          final remote = request.requireValue;
          final data = remote.tables;
          final slice = TreasurySlice(month, records: data.records,
              prosthetics: data.prosthetics, debts: data.debts);
          detail = _detail(slice, data, cur, effSel, remote: remote);
        }
      }
    }
    return DesktopSplitView(
      id: 'treasury',
      emptyIcon: Icons.account_balance_rounded,
      emptyTitle: 'اختر بنداً لعرض جدوله',
      emptyHint: 'اضغط عيادةً أو التحاليل أو المصروفات من القائمة',
      masterWidth: 380,
      minMasterWidth: 320,
      maxMasterWidth: 520,
      master: master,
      // م168 — عبر effSel: تحديد «التحاليل» في شهرٍ مخفي = لا تفصيل.
      detail: detail == null
          ? null
          : KeyedSubtree(
              key: ValueKey('tr2-detail-$effSel-$_prosTab'),
              child: detail,
            ),
    );
  }

  /// م170 — تفاصيل لقطةٍ مجمدة لعيادةٍ محذوفة: أرقام الشهر للعرض فقط.
  void _showFrozenDetail(FrozenRow f, String cur) {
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

  // ── لوح التفصيل ───────────────────────────────────────────────────────

  // م168 — البند المعروض يُمرَّر صراحةً (effSel) بدل قراءة _sel مباشرة.
  Widget _detail(TreasurySlice s, MoneyTables tb, String cur, String sel, {TreasuryDetail? remote}) {
    final records = tb.records;
    final isClinic = sel.startsWith('c:');
    final clinic = isClinic ? sel.substring(2) : '';
    final title = isClinic
        ? clinic
        : sel == 'anal'
            ? 'إيراد التحاليل الثلاثية'
            : 'المصروفات';

    final rows = isClinic
        ? clinicMonthMoves(s, clinic)
        : sel == 'anal'
            ? monthAnalysesRows(records, month: s.month)
            : <_JMap>[
                for (final e
                    in remote?.expenses ?? ref.watch(reposProvider).expenses.getByMonth(s.month))
                  {
                    'date': e['date'],
                    'name': ('${e['title'] ?? ''}'.trim().isNotEmpty)
                        ? e['title']
                        : expenseCategoryLabel(e['category']),
                    // م-مرحلة5 — المصنِّف الموحّد للمصروفات (نظيرُ
                    // `monthExpenseTotals`): كان «أيُّ شيءٍ غيرُ تحويل» كاشاً
                    // هنا بينما المجموعُ أعلاه يعدّه تحويلاً.
                    '_pay': expenseIsCash(e['payment']) ? 'كاش' : 'تحويل',
                    'amount': e['amount'],
                  },
              ];

    final doctorPct =
        jsNumOr0(jsOr(ref.watch(appConfigProvider)['doctorPct'], 50));

    return ListView.builder(
      key: const Key('tr2-detail-pane'),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
      itemCount: 2,
      itemBuilder: (context, index) {
        if (index == 0) {
          return Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(children: [
              Icon(
                  isClinic
                      ? Icons.apartment_rounded
                      : sel == 'anal'
                          ? Icons.biotech_rounded
                          : Icons.receipt_long_rounded,
                  size: 18,
                  color: sel == 'exp'
                      ? BrandColors.redText
                      : BrandColors.goldText),
              const SizedBox(width: 8),
              Expanded(
                child: Text(title,
                    key: const Key('tr2-detail-title'),
                    style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w900,
                        color: BrandColors.brandText)),
              ),
              // تبويبا تفصيل العيادة: الحركات | التركيبات.
              if (isClinic)
                SegmentedButton<bool>(
                  key: const Key('tr2-clinic-tab'),
                  showSelectedIcon: false,
                  style: SegmentedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    backgroundColor: BrandColors.surface2,
                    foregroundColor: BrandColors.mut,
                    selectedBackgroundColor: BrandColors.goldDark,
                    selectedForegroundColor: Colors.white,
                    side: BorderSide(
                        color: BrandColors.gold.withValues(alpha: .4)),
                  ),
                  segments: const [
                    ButtonSegment(
                        value: false,
                        label: Text('الحركات',
                            style: TextStyle(
                                fontSize: 11.5, fontWeight: FontWeight.w700))),
                    ButtonSegment(
                        value: true,
                        label: Text('التركيبات',
                            style: TextStyle(
                                fontSize: 11.5, fontWeight: FontWeight.w700))),
                  ],
                  selected: {_prosTab},
                  onSelectionChanged: (v) => setState(() => _prosTab = v.first),
                ),
              IconButton(
                key: const Key('tr2-detail-close'),
                icon: const Icon(Icons.close_rounded, size: 18),
                color: BrandColors.mut,
                tooltip: 'إغلاق',
                onPressed: () => setState(() => _sel = null),
              ),
            ]),
          );
        }
        if (isClinic && _prosTab) {
          return TreasuryProsTable(
            monthTables: remote?.tables,
            groups: prosGrouped(s, clinic, doctorPct),
            // م157 — صفوف الجدول الجديد: حالات الشهر + دفعات ديون
            // الشهور السابقة صفوفاً مستقلة موسومة.
            cases: prosCaseRows(
              s,
              clinic,
              // م260/ب-1 — من المصدر المذكَّر لا قراءتين كاملتين.
              // م470 — وبالروابط لا بالتاريخ كلِّه: توأمُ الهاتف حرفياً
              // (§17-٣)، والبرهانُ عند [prosCaseLinkTables].
              allDebts: remote?.tables.debts ?? _prosLinks(tb).debts,
              allPros: remote?.origins ?? _prosLinks(tb).prosthetics,
              doctorPct: doctorPct,
            ),
            doctorPct: doctorPct,
            month: s.month,
            clinic: clinic,
          );
        }
        return TreasuryMovesTable(
          title: sel == 'exp' ? 'مصروفات الشهر' : 'حركات $title',
          subtitle: s.month,
          rows: rows,
          showService: isClinic,
          originalPrint: isClinic,
          doctorPct: doctorPct,
        );
      },
    );
  }
}

sealed class _MasterEntry {
  const _MasterEntry();
}

final class _ClinicEntry extends _MasterEntry {
  const _ClinicEntry(this.name, {required this.archived});
  final String name;
  final bool archived;
}

final class _FrozenEntry extends _MasterEntry {
  const _FrozenEntry(this.row);
  final FrozenRow row;
}

final class _DividerEntry extends _MasterEntry {
  const _DividerEntry();
}

final class _AnalEntry extends _MasterEntry {
  const _AnalEntry();
}

final class _ExpEntry extends _MasterEntry {
  const _ExpEntry();
}
