/// م154 — ودجات الخزينة الجديدة المشتركة بين المنصتين (قرار المالك):
///
/// • [TreasuryMasterRow] — صفٌّ بسيط أنيق (اسمٌ + إجمالي شهري) لقائمة
///   العيادات/التحاليل/المصروفات — بنمط صفوف جدول المختبرات.
/// • [TreasuryMovesTable] — جدول حركاتٍ منظم (التاريخ/الاسم/الدفع/القيمة)
///   فوقه بحثٌ وفلترة (الكل/كاش/تحويل) وطباعةٌ حسب الفلترة الظاهرة.
/// • [TreasuryProsTable] — جدول التركيبات المنظم (المريض/الإجمالي/الطبيب/
///   العيادة/المخبر) بنفس معلومات البطاقات السابقة.
/// • [TreasuryTotalsTable] — جدول «الإجمالي»: العيادات/التحاليل/المصروفات
///   × (كاش/تحويل/إجمالي) + صف الصافي بعد الخصم — بنطاق الشهر المختار.
/// • [TreasuryViewSwitcher] — مبدّل «تفصيل/إجمالي» بنمط مبدّل الحجوزات.
///
/// كل القيم شهرية (مبدّل الشهر القائم) فتصفر تلقائياً مطلع كل شهر.
/// العزل المالي محفوظ: التحاليل صفٌّ مستقل لا يُجمع مع إيراد العيادات
/// إلا في صف الصافي التجميعي الصريح.
library;

import '../../core/theme/phone_glass_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../patients/open_patient_profile.dart' show openPatientProfileByName;
import '../../app/providers.dart';
import '../../core/finance/cash_payment.dart' show isCashPayment;
import '../../core/utils/js_compat.dart';
import '../print/print_service.dart' show loadPdfBrand, printOrSharePdf;
import '../staff/staff_gate.dart' show staffAllowed;
import '../print/reports.dart' show simpleTablePdf, treatmentTablesPdf;
import '../print/treatment_tables.dart' show buildTreatmentTables;
import '../print/treatment_tables.dart' show formatNumber;
import 'reports_bridge.dart';
import 'treasury_scope_rows.dart';
import 'money_tables.dart' show scopedMonthReadsProvider;
import 'scoped_money_reads.dart'
    show prosCaseDetailTablesFor, prosCaseDetailTablesProvider, prosCaseKeyOf;
import 'treasury_logic.dart'
    show
        ProsCaseRow,
        ProsGroup,
        TreasurySlice,
        detailItems,
        prosCaseDetailRows,
        prosPayClin,
        prosPayDoc,
        prosPayLab;
import '../../core/widgets/app_toast.dart' show showAppToast;
import '../../core/widgets/full_text_toast.dart';
import '../../core/theme/app_theme.dart' show BrandColors;

typedef _JMap = Map<String, Object?>;

/// حركات عيادةٍ في شهر الشريحة: كاش + تحويل معاً، كل صفٍّ موسومٌ بطريقته
/// (نقي — للجدول الموحد وفلترته).
List<Map<String, Object?>> clinicMonthMoves(TreasurySlice s, String clinic) {
  final out = <Map<String, Object?>>[
    for (final r in detailItems(s, 'cash', clinic)) {...r, '_pay': 'كاش'},
    for (final r in detailItems(s, 'xfer', clinic)) {...r, '_pay': 'تحويل'},
  ];
  out.sort((a, b) => '${b['date'] ?? ''}'.compareTo('${a['date'] ?? ''}'));
  return out;
}

/// مبدّل «التفصيل/الإجمالي» — توأم مبدّل أسبوع/قائمة في الحجوزات.
class TreasuryViewSwitcher extends StatelessWidget {
  const TreasuryViewSwitcher({
    super.key,
    required this.totals,
    required this.onChanged,
  });

  /// true = وضع «الإجمالي»، false = وضع «التفصيل».
  final bool totals;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    const segTxt = TextStyle(fontSize: 12, fontWeight: FontWeight.w800);
    return SegmentedButton<bool>(
      key: const Key('tr2-view-switcher'),
      showSelectedIcon: false,
      style: ButtonStyle(
        visualDensity: VisualDensity.compact,
        backgroundColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return GlassColors.of(context).gold;
          }
          return GlassColors.of(context).surface2;
        }),
        foregroundColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return GlassColors.of(context).brand900;
          }
          return GlassColors.of(context).ink;
        }),
      ),
      segments: const [
        ButtonSegment(
          value: false,
          icon: Icon(Icons.table_rows_rounded, size: 16),
          label: Text('التفصيل', style: segTxt),
        ),
        ButtonSegment(
          value: true,
          icon: Icon(Icons.summarize_rounded, size: 16),
          label: Text('الإجمالي', style: segTxt),
        ),
      ],
      selected: {totals},
      onSelectionChanged: (s) => onChanged(s.first),
    );
  }
}

/// صفٌّ بسيط في القائمة الرئيسية: أيقونة + اسم + إجمالي شهري + سهم.
class TreasuryMasterRow extends StatelessWidget {
  const TreasuryMasterRow({
    super.key,
    required this.icon,
    required this.label,
    required this.value,
    required this.onTap,
    this.color,
    this.selected = false,
  });

  final IconData icon;
  final String label;
  final String value;
  final VoidCallback onTap;
  final Color? color;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final c = color ?? (GlassColors.active(context) ? GlassColors.of(context).goldDark : BrandColors.goldText);
    return Material(
      color: selected
          ? c.withValues(alpha: .10)
          : GlassColors.of(context).surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: selected
              ? c.withValues(alpha: .55)
              : GlassColors.of(context).line,
          width: selected ? 1.2 : .8,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
          child: Row(
            children: [
              Icon(icon, size: 17, color: c),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                    color: GlassColors.of(context).brandText,
                  ),
                ),
              ),
              Text(
                value,
                textDirection: TextDirection.ltr,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w900,
                  color: c,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(width: 4),
              Icon(
                Icons.chevron_right_rounded,
                size: 17,
                color: GlassColors.of(context).mut,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// جدول الحركات المنظم — بحث + فلترة (الكل/كاش/تحويل) + طباعة حسب الظاهر.
/// [rows]: صفوفٌ تحمل date/name(أو patient_name)/amount وطريقةً في '_pay'
/// أو 'payment'. [dense] للهاتف (خطوط أصغر وحشوة أضيق).
class TreasuryMovesTable extends ConsumerStatefulWidget {
  const TreasuryMovesTable({
    super.key,
    required this.title,
    required this.subtitle,
    required this.rows,
    this.dense = false,
    this.showService = false,
    this.originalPrint = false,
    this.doctorPct = 50,
    this.allowPrint=true,
  });

  /// م154/د — عمود «نوع العلاج» بعد الاسم (حركات العيادات).
  final bool showService;

  /// م154/د — الطباعة بالتصميم الأصلي القديم (جداول المعالجات المجمعة
  /// بنسبتي الطبيب/العيادة) حسب الفلترة الظاهرة — لحركات العيادات.
  final bool originalPrint;
  final num doctorPct;
  final bool allowPrint;

  final String title;

  /// عنوان فرعي للطباعة (الشهر عادةً).
  final String subtitle;
  final List<Map<String, Object?>> rows;
  final bool dense;

  @override
  ConsumerState<TreasuryMovesTable> createState() => _TreasuryMovesTableState();
}

class _TreasuryMovesTableState extends ConsumerState<TreasuryMovesTable> {
  final _searchCtl = TextEditingController();
  String _pay = 'all';

  /// م154/د — الفرز: 'date' (الأحدث أولاً — الافتراضي) أو 'name'.
  String _sort = 'date';

  // ── م156 — أعمدة قابلة لتغيير العرض (سطح المكتب غير المكثف):
  // مقابض سحبٍ عمودية في الرأس تعدّل هذه القيم بحدود آمنة.
  double _wDate = 96;
  double _wPay = 58;
  double _wVal = 96;

  /// مقبض سحب بين عمودين — يظهر شرطة رفيعة ويغيّر العرض بالسحب.
  /// [apply] تستقبل إزاحة السحب الأفقية (dx) وتعدّل عرض عمودها.
  Widget _grip(void Function(double dx) apply, {required Key key}) {
    return MouseRegion(
      cursor: SystemMouseCursors.resizeColumn,
      child: GestureDetector(
        key: key,
        behavior: HitTestBehavior.translucent,
        onHorizontalDragUpdate: (d) => setState(() => apply(d.delta.dx)),
        child: SizedBox(
          width: 10,
          height: 20,
          child: Center(
            child: Container(
              width: 2.5,
              height: 14,
              decoration: BoxDecoration(
                color: GlassColors.of(context).line,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// فاصل الأعمدة: مقبض سحب على سطح المكتب، وفجوة ثابتة في المكثف.
  Widget _colGap(void Function(double dx)? apply, {Key? key}) =>
      (!widget.dense && apply != null)
      ? _grip(apply, key: key!)
      : const SizedBox(width: 8);

  @override
  void dispose() {
    _searchCtl.dispose();
    super.dispose();
  }

  // م-مرحلة5 — المصنِّف الموحّد: «نقد»/«نقدي» تُعرض وتُفلتر كاشاً.
  String _payOf(_JMap r) =>
      isCashPayment(r['_pay'] ?? r['payment']) ? 'كاش' : 'تحويل';

  List<_JMap> get _visible {
    final q = _searchCtl.text.trim();
    return [
      for (final r in widget.rows)
        if ((_pay == 'all' ||
                (_pay == 'cash' ? _payOf(r) == 'كاش' : _payOf(r) != 'كاش')) &&
            (q.isEmpty ||
                '${r['name'] ?? r['patient_name'] ?? r['title'] ?? ''}'
                    .contains(q)))
          r,
    ]..sort(
      (a, b) => _sort == 'name'
          ? '${a['name'] ?? a['patient_name'] ?? ''}'.compareTo(
              '${b['name'] ?? b['patient_name'] ?? ''}',
            )
          : '${b['date'] ?? ''}'.compareTo('${a['date'] ?? ''}'),
    );
  }

  num get _visibleTotal {
    num s = 0;
    for (final r in _visible) {
      s += jsNumOr0(r['amount']);
    }
    return s;
  }

  Future<void> _print() async {
    if(!widget.allowPrint) return;
    final n = formatNumber;
    final cur = ref.read(currencyProvider);
    final fonts = await loadPdfBrand(ref);
    final rows = _visible;
    if (widget.originalPrint) {
      // م154/د — التقرير الأصلي القديم حرفياً (جداول المعالجات المجمعة
      // بنسبتي الطبيب/العيادة) على الصفوف الظاهرة حسب الفلترة.
      final bytes = await treatmentTablesPdf(
        fonts,
        title:
            widget.title +
            (_pay == 'all'
                ? ''
                : _pay == 'cash'
                ? ' — كاش'
                : ' — تحويل'),
        subtitle: widget.subtitle,
        currency: cur,
        tables: buildTreatmentTables(rows, fallbackPct: widget.doctorPct),
        // م180 — الميزة مطفأة ⇒ الطباعة بلا أعمدة حصص إطلاقاً.
        showRates: ref.read(ratesEnabledProvider),
      );
      if (!mounted) return;
      final msg = await printOrSharePdf(
        ref.read(dbDirProvider),
        bytes,
        'treasury_moves.pdf',
        context: context,
      );
      if (mounted) {
        showAppToast(context, msg);
      }
      return;
    }
    final bytes = await simpleTablePdf(
      fonts,
      title:
          widget.title +
          (_pay == 'all'
              ? ''
              : _pay == 'cash'
              ? ' — كاش'
              : ' — تحويل'),
      subtitle: widget.subtitle,
      headers: const ['التاريخ', 'الاسم', 'الدفع', 'القيمة'],
      rows: [
        for (final r in rows)
          [
            '${r['date'] ?? ''}',
            '${r['name'] ?? r['patient_name'] ?? r['title'] ?? ''}',
            _payOf(r),
            '${n(jsNumOr0(r['amount']))} $cur',
          ],
      ],
      totRow: ['المجموع', '', '', '${n(_visibleTotal)} $cur'],
    );
    if (!mounted) return;
    final msg = await printOrSharePdf(
      ref.read(dbDirProvider),
      bytes,
      'treasury_moves.pdf',
      context: context,
    );
    if (mounted) {
      showAppToast(context, msg);
    }
  }

  @override
  Widget build(BuildContext context) {
    final n = formatNumber;
    final cur = ref.watch(currencyProvider);
    final visible = _visible;
    final fs = widget.dense ? 11.5 : 12.5;
    const segTxt = TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700);

    final table = Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: (GlassColors.active(context)
            ? GlassColors.of(context).surface.withValues(alpha: .90)
            : BrandColors.surface),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: BrandColors.tableLineBlue, width: .8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // ── شريط الأدوات: بحث + فلترة الدفع + طباعة ──────────────────────
          Row(
            children: [
              Expanded(
                child: SizedBox(
                  height: 36,
                  child: TextField(
                    key: const Key('tr2-search'),
                    controller: _searchCtl,
                    style: const TextStyle(fontSize: 12),
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: 'بحث بالاسم…',
                      prefixIcon: const Icon(Icons.search_rounded, size: 16),
                      prefixIconConstraints: const BoxConstraints(
                        minWidth: 30,
                        minHeight: 30,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 10,
                      ),
                    ),
                    onChanged: (_) => setState(() {}),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Material(
                color: GlassColors.of(context).gold.withValues(alpha: .08),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                  side: BorderSide(
                    color: GlassColors.of(context).gold.withValues(alpha: .3),
                  ),
                ),
                child: PopupMenuButton<String>(
                  key: const Key('tr2-sort'),
                  tooltip: 'فرز',
                  onSelected: (v) => setState(() => _sort = v),
                  itemBuilder: (context) => [
                    CheckedPopupMenuItem(
                      value: 'date',
                      checked: _sort == 'date',
                      child: const Text(
                        'التاريخ الأحدث أولاً',
                        style: TextStyle(fontSize: 12.5),
                      ),
                    ),
                    CheckedPopupMenuItem(
                      value: 'name',
                      checked: _sort == 'name',
                      child: const Text(
                        'حسب الاسم',
                        style: TextStyle(fontSize: 12.5),
                      ),
                    ),
                  ],
                  child: SizedBox(
                    width: 38,
                    height: 36,
                    child: Icon(
                      Icons.filter_alt_outlined,
                      size: 16,
                      color: (GlassColors.active(context) ? GlassColors.of(context).goldDark : BrandColors.goldText),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              IconButton(
                key: const Key('tr2-print'),
                visualDensity: VisualDensity.compact,
                tooltip: 'طباعة حسب الفلترة الظاهرة',
                icon: Icon(
                  Icons.print_rounded,
                  size: 18,
                  color: GlassColors.of(context).brandIcon,
                ),
                onPressed: !widget.allowPrint || visible.isEmpty ? null : _print,
              ),
            ],
          ),
          const SizedBox(height: 6),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: SegmentedButton<String>(
              key: const Key('tr2-pay-filter'),
              showSelectedIcon: false,
              style: SegmentedButton.styleFrom(
                visualDensity: VisualDensity.compact,
                backgroundColor: GlassColors.of(context).surface2,
                foregroundColor: GlassColors.of(context).mut,
                selectedBackgroundColor: (GlassColors.active(context)
                    ? (GlassColors.active(context) ? GlassColors.of(context).brand600 : BrandColors.brandText)
                    : (GlassColors.active(context) ? GlassColors.of(context).green : BrandColors.greenText)),
                selectedForegroundColor: Colors.white,
                side: BorderSide(
                  color: (GlassColors.active(context) ? GlassColors.of(context).green : BrandColors.greenText).withValues(alpha: .40),
                ),
              ),
              segments: const [
                ButtonSegment(
                  value: 'all',
                  label: Text('الكل', style: segTxt),
                ),
                ButtonSegment(
                  value: 'cash',
                  label: Text('كاش', style: segTxt),
                ),
                ButtonSegment(
                  value: 'transfer',
                  label: Text('تحويل', style: segTxt),
                ),
              ],
              selected: {_pay},
              onSelectionChanged: (s) => setState(() => _pay = s.first),
            ),
          ),
          const SizedBox(height: 8),
          // ── رأس الجدول — م156: فواصل واضحة بين الأعمدة، ومقابض سحبٍ
          // على سطح المكتب تغيّر عرض التاريخ/الدفع/القيمة بحدود آمنة. ──
          Container(
            decoration: BoxDecoration(
              color: BrandColors.tableHead,
              borderRadius: BorderRadius.circular(8),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
            child: Row(
              children: [
                SizedBox(
                  width: widget.dense ? 74 : _wDate,
                  child: Text('التاريخ', style: _headBlue()),
                ),
                _colGap(
                  (dx) => _wDate = (_wDate - dx).clamp(70, 170),
                  key: const Key('tr2-grip-date'),
                ),
                Expanded(child: Text('الاسم', style: _headBlue())),
                if (widget.showService)
                  Expanded(child: Text('نوع العلاج', style: _headBlue())),
                _colGap(
                  (dx) => _wPay = (_wPay - dx).clamp(46, 110),
                  key: const Key('tr2-grip-pay'),
                ),
                SizedBox(
                  width: widget.dense ? 58 : _wPay,
                  child: Text(
                    'الدفع',
                    style: _headBlue(),
                    textAlign: TextAlign.center,
                  ),
                ),
                _colGap(
                  (dx) => _wVal = (_wVal - dx).clamp(70, 180),
                  key: const Key('tr2-grip-val'),
                ),
                SizedBox(
                  width: widget.dense ? 76 : _wVal,
                  child: Text(
                    'القيمة',
                    style: _headBlue(),
                    textAlign: TextAlign.center,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          if (visible.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 18),
              child: Center(
                child: Text(
                  'لا حركات مطابقة',
                  key: const Key('tr2-empty'),
                  style: TextStyle(
                    fontSize: 12,
                    color: GlassColors.of(context).mut,
                  ),
                ),
              ),
            )
          else
            for (final r in visible) ...[
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                child: Row(
                  children: [
                    SizedBox(
                      width: widget.dense ? 74 : _wDate,
                      child: Text(
                        '${r['date'] ?? ''}',
                        style: TextStyle(
                          fontSize: fs - 1,
                          fontWeight: FontWeight.w700,
                          color: GlassColors.of(context).ink,
                        ),
                      ),
                    ),
                    // م156 — فاصل بين التاريخ والاسم (كانا ملتصقين) —
                    // بعرض مقبض الرأس نفسه كي تتحاذى الأعمدة.
                    SizedBox(width: widget.dense ? 8 : 10),
                    Expanded(
                      // م444/ب — الاسم المقصوص يُكشف بالضغط (توأم م444):
                      // إشعار داكن صغير لا توسيع صف. (بطاقة الحالة لا تُلفّ —
                      // صفّها InkWell يفتح التفاصيل: م173).
                      child: Text(
                        '${r['name'] ?? r['patient_name'] ?? r['title'] ?? ''}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: fs,
                          fontWeight: FontWeight.w700,
                        ),
                      ).withFullTextOnTap(
                        context,
                        '${r['name'] ?? r['patient_name'] ?? r['title'] ?? ''}',
                      ),
                    ),
                    if (widget.showService)
                      Expanded(
                        child: Text(
                          '${r['service'] ?? '—'}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: fs - .5,
                            fontWeight: FontWeight.w700,
                            color: GlassColors.of(context).strong,
                          ),
                        ).withFullTextOnTap(context, '${r['service'] ?? ''}'),
                      ),
                    SizedBox(width: widget.dense ? 8 : 10),
                    SizedBox(
                      width: widget.dense ? 58 : _wPay,
                      child: Center(child: _chip(_payOf(r))),
                    ),
                    SizedBox(width: widget.dense ? 8 : 10),
                    SizedBox(
                      width: widget.dense ? 76 : _wVal,
                      child: Text(
                        n(jsNumOr0(r['amount'])),
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: fs,
                          fontWeight: FontWeight.w800,
                          color: (GlassColors.active(context) ? GlassColors.of(context).green : BrandColors.greenText),
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Divider(height: 1, color: BrandColors.tableLineBlue),
            ],
          const SizedBox(height: 8),
          // ── التذييل: مجموع الظاهر حسب الفلترة ────────────────────────────
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: (GlassColors.active(context)
                  ? GlassColors.of(context).brandIcon.withValues(alpha: .08)
                  : const Color.fromRGBO(46, 125, 90, .08)),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: (GlassColors.active(context)
                    ? GlassColors.of(context).brandIcon.withValues(alpha: .25)
                    : const Color.fromRGBO(46, 125, 90, .25)),
              ),
            ),
            child: Row(
              children: [
                SizedBox(
                  width: widget.dense ? 74 : 90,
                  child: Text(
                    _pay == 'all'
                        ? 'المجموع'
                        : _pay == 'cash'
                        ? 'مجموع الكاش'
                        : 'مجموع التحويل',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w900,
                      color: GlassColors.of(context).strong,
                    ),
                  ),
                ),
                const Expanded(child: SizedBox()),
                if (widget.showService) const Expanded(child: SizedBox()),
                SizedBox(
                  width: 58,
                  child: Center(
                    child: Text(
                      cur,
                      style: TextStyle(
                        fontSize: 9.5,
                        color: GlassColors.of(context).strong,
                      ),
                    ),
                  ),
                ),
                SizedBox(
                  width: widget.dense ? 76 : 96,
                  child: Text(
                    n(_visibleTotal),
                    key: const Key('tr2-visible-total'),
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w900,
                      color: (GlassColors.active(context) ? GlassColors.of(context).green : BrandColors.greenText),
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
    // م154/هـ — الكمبيوتر: أعمدة متقاربة والجدول يعانق اليمين، والمساحة
    // الفارغة تُترك يساراً (قرار المالك)؛ الهاتف بعرضه الكامل.
    return widget.dense
        ? table
        : Align(
            alignment: AlignmentDirectional.topStart,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: widget.showService ? 700 : 620,
              ),
              child: table,
            ),
          );
  }

  TextStyle _headBlue() => const TextStyle(
    fontSize: 11,
    fontWeight: FontWeight.w800,
    color: BrandColors.tableHeadFg,
  );

  Widget _chip(String pay) {
    final isCash = pay == 'كاش';
    final color = isCash
        ? (GlassColors.active(context) ? GlassColors.of(context).green : BrandColors.greenText)
        : (GlassColors.active(context)
              ? GlassColors.of(context).orange
              : const Color(0xFF8A6D1B));
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: .10),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        pay,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w800,
          color: color,
        ),
      ),
    );
  }
}

/// م154/ب — دفعات مجموعة تركيبات كصفوف موحدة (نقية): التركيبة غير الدين
/// دفعةٌ كاملة بحصصها المجمدة، ودفعة الدين بحصصها الثلاث المحسوبة —
/// نفس منطق prosGrouped وحساباته حرفياً، عرضاً فقط.
List<Map<String, Object?>> prosGroupPayments(ProsGroup g, num doctorPct) => [
  for (final it in g.items)
    if (it['_t'] == 'p' && !jsTruthy(it['isDebt']))
      {
        'date': it['date'],
        'amount': it['total'],
        'payment': it['payment'],
        'lab': it['labValue'],
        'doc': it['doctorShare'],
        'clin': it['clinicShare'],
      }
    else if (it['_t'] != 'p')
      {
        'date': it['date'],
        'amount': it['amount'],
        'payment': it['payment'],
        'lab': prosPayLab(it, doctorPct),
        'doc': prosPayDoc(it, doctorPct),
        'clin': prosPayClin(it, doctorPct),
      },
];

/// م157/ب — اسم المعمل مختصراً للعرض: تُحذف كلمة «معمل» الاستهلالية
/// («معمل النور» ⇒ «النور») — عرضٌ فقط، البيانات المخزنة كما هي.
String shortLabName(String v) =>
    v.replaceFirst(RegExp(r'^\s*معمل\s+'), '').trim();

/// نوع تركيب المجموعة — أول نوعٍ غير فارغ من صفوف التركيبات.
String prosGroupType(ProsGroup g) {
  for (final it in g.items) {
    if (it['_t'] == 'p') {
      final t = '${it['prosType'] ?? ''}'.trim();
      if (t.isNotEmpty && t != 'null') return t;
    }
  }
  return 'تركيبات';
}

/// م154/ب — التركيبات من مستويين (قرار المالك):
/// المستوى الأول قائمة مرضى التركيبات (بحث + فرز): الاسم ونوع التركيب
/// وإجمالي القيمة والمدفوع الإجمالي. الدخول لاسمٍ يفتح جدول دفعاته
/// الدقيق: التاريخ/الدفعة/الدفع/المعمل/الطبيب/العيادة + صف إجمالي مميز
/// يجمع كل عمود — بنفس منطق prosGrouped وحساباته حرفياً. فلترة كاش/
/// تحويل داخل الاسم + طباعة كامل التركيبات بالتقرير القديم نفسه.
/// م173 — مقبض رجوع جدول التركيبات: يتيح لزر رجوع النظام إغلاق تفاصيل
/// الحالة المفتوحة (المستوى الثاني) بدل مغادرة الشاشة — تسلسلٌ هرمي.
class ProsTableBackHandle {
  bool Function()? _handler;

  /// true = عولج الرجوع داخلياً (أُغلقت التفاصيل)، false = لا شيء مفتوح.
  bool handleBack() => _handler?.call() ?? false;
}

class TreasuryProsTable extends ConsumerStatefulWidget {
  const TreasuryProsTable({
    super.key,
    required this.groups,
    required this.cases,
    required this.doctorPct,
    required this.month,
    required this.clinic,
    this.dense = false,
    this.backHandle,
    this.allowedClinics,
  });

  /// م173 — مقبض رجوعٍ اختياري تربطه شاشة التفصيل بزر رجوع النظام.
  final ProsTableBackHandle? backHandle;
  final Set<String>? allowedClinics;

  final List<ProsGroup> groups;

  /// م157 — صفوف الجدول الجديد (حالات الشهر + دفعات ديون الشهور
  /// السابقة صفوفاً مستقلة) من prosCaseRows النقية.
  final List<ProsCaseRow> cases;
  final num doctorPct;
  final String month;
  final String clinic;
  final bool dense;

  @override
  ConsumerState<TreasuryProsTable> createState() => _TreasuryProsTableState();
}

class _TreasuryProsTableState extends ConsumerState<TreasuryProsTable> {
  final _searchCtl = TextEditingController();
  String _sort = 'recent';

  /// م158 — الحالة المفتوحة تفاصيلُها (كل صفٍّ معالجة مستقلة).
  ProsCaseRow? _openCase;
  String _pay = 'all';

  @override
  void initState() {
    super.initState();
    // م173 — ربط مقبض الرجوع: حالةٌ مفتوحة تُغلق بزر رجوع النظام.
    widget.backHandle?._handler = () {
      if (_openCase == null) return false;
      setState(() => _openCase = null);
      return true;
    };
  }

  // م157 — أعرُض أعمدة الجدول القابلة للسحب (سطح المكتب غير المكثف).
  double _cwDate = 84;
  double _cwLab = 76;
  double _cwWork = 76;
  double _cwMoney = 70;

  @override
  void dispose() {
    widget.backHandle?._handler = null; // م173 — فك مقبض الرجوع.
    _searchCtl.dispose();
    super.dispose();
  }

  Future<void> _printAll() async {
    if(widget.allowedClinics!=null) return;
    final fonts = await loadPdfBrand(ref);
    // م159 — الطباعة مرآة الجدول حرفياً: نفس الصفوف الظاهرة (بفلترة
    // البحث القائمة) ونفس تفاصيل كل حالة من الدوال النقية نفسها —
    // فتتطابق القيم مع الشاشة دائماً بالبناء (بلاغ اختلاف القيم).
    final q = _searchCtl.text.trim();
    final cases = [
      for (final k in widget.cases)
        if (q.isEmpty || k.name.contains(q)) k,
    ];
    // م470 — روابطُ الحالاتِ المطبوعة وحدَها (سجلُّ الدفعة · دفعاتُ الدَّين
    // من كلِّ الشهور · التركيبة) بدل الجدولين كاملين — برهانُه عند
    // [prosCaseDetailTables]. وطازجةٌ عند الطلب كما كانت (لا ذاكرة)،
    // ومخرجُ الطوارئ: المفتاحُ مطفأٌ ⇒ القراءتان الكاملتان حرفياً.
    final linked = prosCaseDetailTablesFor(
        ref.read(reposProvider), [for (final k in cases) prosCaseKeyOf(k)],
        scoped: ref.read(scopedMonthReadsProvider));
    final allRecords = linked.records;
    final allPros = linked.prosthetics;
    final bytes = await prosCasesReportPdf(
      fonts,
      title: 'تركيبات ${widget.clinic}',
      subtitle: widget.month,
      currency: ref.read(currencyProvider),
      cases: cases,
      caseDetails: [
        for (final k in cases)
          prosCaseDetailRows(
            k,
            allRecords: allRecords,
            allPros: allPros,
            doctorPct: widget.doctorPct,
          ),
      ],
      // م180 — الميزة مطفأة ⇒ بلا عمود طبيب ولا نِسَب في العناوين.
      showRates: ref.read(ratesEnabledProvider),
    );
    if (!mounted) return;
    final msg = await printOrSharePdf(
      ref.read(dbDirProvider),
      bytes,
      'treasury_pros.pdf',
      context: context,
    );
    if (mounted) {
      showAppToast(context, msg);
    }
  }

  @override
  Widget build(BuildContext context) {
    final n = formatNumber;
    final cur = ref.watch(currencyProvider);
    final fs = widget.dense ? 11.5 : 12.5;
    // م180 — ميزة النسب مطفأة ⇒ عمود «الطبيب» يختفي من جدول الدفعات
    // والعيادة تعرض الصافي كاملاً (الدفعة − المعمل).
    final ratesOn = ref.watch(ratesEnabledProvider);

    // ── المستوى الثاني (م158): تفاصيل الحالة الواحدة المفتوحة ──────────
    if (_openCase != null) {
      final oc = _openCase!;
      // م470 — كان هنا مسحان كاملان **في كلِّ بناء** (خطُّ م300 الأساس)،
      // وكلُّ نقرةِ فلترِ كاش/تحويل تُعيدهما. والحالةُ الواحدةُ لا تحتاج إلا
      // روابطَها بالمفتاح ⇒ مزوّدٌ مذكَّرٌ لكلِّ نبضة، والدالّةُ النقيةُ نفسُها.
      final linked = ref.watch(prosCaseDetailTablesProvider(prosCaseKeyOf(oc)));
      final all = prosCaseDetailRows(
        oc,
        allRecords: treasuryStoredScopeRows(ref.read(reposProvider).db,'records',linked.records,widget.allowedClinics),
        allPros: treasuryStoredScopeRows(ref.read(reposProvider).db,'prosthetics',linked.prosthetics,widget.allowedClinics),
        doctorPct: widget.doctorPct,
      );
      final rows = [
        for (final r in all)
          if (_pay == 'all' ||
              (_pay == 'cash'
                  ? isCashPayment(r['payment'])
                  : !isCashPayment(r['payment'])))
            r,
      ];
      num tAmt = 0, tLab = 0, tDoc = 0, tClin = 0;
      for (final r in rows) {
        tAmt += jsNumOr0(r['amount']);
        tLab += jsNumOr0(r['lab']);
        tDoc += jsNumOr0(r['doc']);
        tClin += jsNumOr0(r['clin']);
      }
      TextStyle head() => TextStyle(
        fontSize: 10.5,
        fontWeight: FontWeight.w800,
        color: GlassColors.of(context).strong,
      );
      Widget num6(String v, {Color? color, bool bold = false}) => Expanded(
        child: Text(
          v,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: fs - .5,
            fontWeight: bold ? FontWeight.w900 : FontWeight.w600,
            color: color,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      );
      const segTxt = TextStyle(fontSize: 11, fontWeight: FontWeight.w700);

      return Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: (GlassColors.active(context)
              ? GlassColors.of(context).surface.withValues(alpha: .90)
              : BrandColors.surface),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: BrandColors.tableLineBlue, width: .8),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                IconButton(
                  key: const Key('tr2-pros-back'),
                  visualDensity: VisualDensity.compact,
                  tooltip: 'رجوع للقائمة',
                  icon: Icon(
                    Icons.arrow_back_rounded,
                    size: 18,
                    color: GlassColors.of(context).brandIcon,
                  ),
                  onPressed: () => setState(() => _openCase = null),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        oc.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: fs + 1.5,
                          fontWeight: FontWeight.w900,
                          color: GlassColors.of(context).brandText,
                        ),
                      ),
                      // م158 — تمييز الحالة: نوع العمل وتاريخ الإنشاء
                      // (+ وسم دفعة الدين) — كل صفٍّ معالجة مستقلة.
                      Text(
                        '${oc.work} · ${oc.date}'
                        '${oc.isDebtPay ? ' · دفعة دين' : ''}',
                        key: const Key('tr2-pros-case-sub'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: fs - 2,
                          fontWeight: FontWeight.w700,
                          color: GlassColors.of(context).mut,
                        ),
                      ),
                    ],
                  ),
                ),
                SegmentedButton<String>(
                  key: const Key('tr2-pros-pay'),
                  showSelectedIcon: false,
                  style: SegmentedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    backgroundColor: GlassColors.of(context).surface2,
                    foregroundColor: GlassColors.of(context).mut,
                    selectedBackgroundColor: (GlassColors.active(context)
                        ? (GlassColors.active(context) ? GlassColors.of(context).brand600 : BrandColors.brandText)
                        : (GlassColors.active(context) ? GlassColors.of(context).goldDark : BrandColors.goldText)),
                    selectedForegroundColor: Colors.white,
                    side: BorderSide(
                      color: GlassColors.of(context).gold.withValues(alpha: .4),
                    ),
                  ),
                  segments: const [
                    ButtonSegment(
                      value: 'all',
                      label: Text('الكل', style: segTxt),
                    ),
                    ButtonSegment(
                      value: 'cash',
                      label: Text('كاش', style: segTxt),
                    ),
                    ButtonSegment(
                      value: 'transfer',
                      label: Text('تحويل', style: segTxt),
                    ),
                  ],
                  selected: {_pay},
                  onSelectionChanged: (v) => setState(() => _pay = v.first),
                ),
                IconButton(
                  key: const Key('tr2-pros-print'),
                  visualDensity: VisualDensity.compact,
                  tooltip: 'طباعة كامل التركيبات',
                  icon: Icon(
                    Icons.print_rounded,
                    size: 18,
                    color: GlassColors.of(context).brandIcon,
                  ),
                  onPressed: widget.allowedClinics==null?_printAll:null,
                ),
              ],
            ),
            const SizedBox(height: 8),
            // رأس الجدول — ستة أعمدة بتوسيط دقيق (التاريخ من اليمين).
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: Row(
                children: [
                  SizedBox(
                    width: widget.dense ? 70 : 92,
                    child: Text(
                      'التاريخ',
                      textAlign: TextAlign.start,
                      style: head(),
                    ),
                  ),
                  num6('الدفعة', bold: true),
                  SizedBox(
                    width: 54,
                    child: Text(
                      'الدفع',
                      textAlign: TextAlign.center,
                      style: head(),
                    ),
                  ),
                  num6('المعمل', bold: true),
                  // م180 — الميزة مطفأة ⇒ عمود «الطبيب» يختفي والعيادة
                  // تُعرض بكامل الصافي (الدفعة − المعمل).
                  if (ratesOn) num6('الطبيب', bold: true),
                  num6('العيادة', bold: true),
                ],
              ),
            ),
            Divider(height: 1, color: BrandColors.tableLineBlue),
            if (rows.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 18),
                child: Center(
                  child: Text(
                    'لا دفعات مطابقة',
                    style: TextStyle(
                      fontSize: 12,
                      color: GlassColors.of(context).mut,
                    ),
                  ),
                ),
              )
            else
              for (final r in rows) ...[
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 5,
                  ),
                  child: Row(
                    children: [
                      SizedBox(
                        width: widget.dense ? 70 : 92,
                        child: Text(
                          '${r['date'] ?? ''}',
                          textAlign: TextAlign.start,
                          style: TextStyle(
                            fontSize: fs - 1.5,
                            fontWeight: FontWeight.w700,
                            color: GlassColors.of(context).ink,
                          ),
                        ),
                      ),
                      num6(
                        n(jsNumOr0(r['amount'])),
                        color: (GlassColors.active(context) ? GlassColors.of(context).green : BrandColors.greenText),
                      ),
                      SizedBox(
                        width: 54,
                        child: Center(
                          child: Text(
                            '${r['payment'] ?? ''}',
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w800,
                              color: isCashPayment(r['payment'])
                                  ? (GlassColors.active(context) ? GlassColors.of(context).green : BrandColors.greenText)
                                  : (GlassColors.active(context)
                                        ? GlassColors.of(context).orange
                                        : const Color(0xFF8A6D1B)),
                            ),
                          ),
                        ),
                      ),
                      num6(
                        n(jsNumOr0(r['lab'])),
                        color: GlassColors.of(context).ink,
                      ),
                      if (ratesOn)
                        num6(
                          n(jsNumOr0(r['doc'])),
                          color: (GlassColors.active(context) ? GlassColors.of(context).goldDark : BrandColors.goldText),
                        ),
                      num6(
                        n(
                          ratesOn
                              ? jsNumOr0(r['clin'])
                              : jsNumOr0(r['clin']) + jsNumOr0(r['doc']),
                        ),
                        color: (GlassColors.active(context)
                            ? GlassColors.of(context).brandText
                            : (GlassColors.active(context) ? GlassColors.of(context).brand700 : BrandColors.brandText)),
                      ),
                    ],
                  ),
                ),
                Divider(height: 1, color: BrandColors.tableLineBlue),
              ],
            // ── صف الإجمالي المميز: مجموع نهائي تحت كل عمود ─────────────────
            Container(
              key: const Key('tr2-pros-footer'),
              margin: const EdgeInsets.only(top: 8),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 9),
              decoration: BoxDecoration(
                color: (GlassColors.active(context)
                    ? GlassColors.of(context).gold.withValues(alpha: .10)
                    : const Color.fromRGBO(201, 162, 75, .10)),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: (GlassColors.active(context)
                      ? GlassColors.of(context).gold.withValues(alpha: .30)
                      : const Color.fromRGBO(201, 162, 75, .30)),
                ),
              ),
              child: Row(
                children: [
                  SizedBox(
                    width: widget.dense ? 70 : 92,
                    child: Text(
                      'الإجمالي',
                      style: TextStyle(
                        fontSize: fs - 1,
                        fontWeight: FontWeight.w900,
                        color: GlassColors.of(context).strong,
                      ),
                    ),
                  ),
                  num6(
                    n(tAmt),
                    color: (GlassColors.active(context) ? GlassColors.of(context).green : BrandColors.greenText),
                    bold: true,
                  ),
                  SizedBox(
                    width: 54,
                    child: Center(
                      child: Text(
                        cur,
                        style: TextStyle(
                          fontSize: 9.5,
                          color: GlassColors.of(context).mut2,
                        ),
                      ),
                    ),
                  ),
                  num6(n(tLab), color: GlassColors.of(context).ink, bold: true),
                  if (ratesOn)
                    num6(
                      n(tDoc),
                      color: (GlassColors.active(context) ? GlassColors.of(context).goldDark : BrandColors.goldText),
                      bold: true,
                    ),
                  num6(
                    n(ratesOn ? tClin : tClin + tDoc),
                    color: (GlassColors.active(context)
                        ? GlassColors.of(context).brandText
                        : (GlassColors.active(context) ? GlassColors.of(context).brand700 : BrandColors.brandText)),
                    bold: true,
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    // ── المستوى الأول (م157): جدول الحالات الثمانيّ الأعمدة ─────────────
    final q = _searchCtl.text.trim();
    final list = [
      for (final c in widget.cases)
        if (q.isEmpty || c.name.contains(q)) c,
    ];
    if (_sort == 'name') list.sort((a, b) => a.name.compareTo(b.name));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: SizedBox(
                height: 36,
                child: TextField(
                  key: const Key('tr2-pros-search'),
                  controller: _searchCtl,
                  style: const TextStyle(fontSize: 12),
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: 'بحث بالاسم…',
                    prefixIcon: const Icon(Icons.search_rounded, size: 16),
                    prefixIconConstraints: const BoxConstraints(
                      minWidth: 30,
                      minHeight: 30,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 10),
                  ),
                  onChanged: (_) => setState(() {}),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Material(
              color: GlassColors.of(context).gold.withValues(alpha: .08),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
                side: BorderSide(
                  color: GlassColors.of(context).gold.withValues(alpha: .3),
                ),
              ),
              child: PopupMenuButton<String>(
                key: const Key('tr2-pros-sort'),
                tooltip: 'فرز',
                onSelected: (v) => setState(() => _sort = v),
                itemBuilder: (context) => [
                  CheckedPopupMenuItem(
                    value: 'recent',
                    checked: _sort == 'recent',
                    child: const Text(
                      'الأحدث أولاً',
                      style: TextStyle(fontSize: 12.5),
                    ),
                  ),
                  CheckedPopupMenuItem(
                    value: 'name',
                    checked: _sort == 'name',
                    child: const Text(
                      'بالاسم',
                      style: TextStyle(fontSize: 12.5),
                    ),
                  ),
                ],
                child: SizedBox(
                  width: 38,
                  height: 36,
                  child: Icon(
                    Icons.filter_alt_outlined,
                    size: 16,
                    color: (GlassColors.active(context) ? GlassColors.of(context).goldDark : BrandColors.goldText),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 6),
            IconButton(
              key: const Key('tr2-pros-print-all'),
              visualDensity: VisualDensity.compact,
              tooltip: 'طباعة كامل التركيبات',
              icon: Icon(
                Icons.print_rounded,
                size: 18,
                color: GlassColors.of(context).brandIcon,
              ),
              onPressed: widget.allowedClinics!=null || widget.groups.isEmpty ? null : _printAll,
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (list.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 18),
            child: Center(
              child: Text(
                'لا تركيبات هذا الشهر',
                style: TextStyle(
                  fontSize: 12,
                  color: GlassColors.of(context).mut,
                ),
              ),
            ),
          )
        else
          _casesTable(list, cur, n, fs),
      ],
    );
  }

  // ── م157 — جدول الحالات: 8 أعمدة + صف إجمالي شامل ─────────────────────

  /// مقبض سحبٍ لتغيير عرض عمود (سطح المكتب) — توأم مقبض جدول الحركات.
  Widget _pGrip(void Function(double dx) apply, {required Key key}) {
    return MouseRegion(
      cursor: SystemMouseCursors.resizeColumn,
      child: GestureDetector(
        key: key,
        behavior: HitTestBehavior.translucent,
        onHorizontalDragUpdate: (d) => setState(() => apply(d.delta.dx)),
        child: SizedBox(
          width: 10,
          height: 20,
          child: Center(
            child: Container(
              width: 2.5,
              height: 14,
              decoration: BoxDecoration(
                color: GlassColors.of(context).line,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _pGap(void Function(double dx)? apply, {Key? key}) =>
      (!widget.dense && apply != null)
      ? _pGrip(apply, key: key!)
      : SizedBox(width: widget.dense ? 3 : 8);

  /// حوار تواريخ الدفعات خارج الشهر (للمس حيث لا تحويم بالفأرة).
  void _showOtherPays(ProsCaseRow c) {
    final n = formatNumber;
    showDialog<void>(
      context: context,
      builder: (dctx) => AlertDialog(
        title: Text(
          'دفعات خارج شهر ${widget.month} — ${c.name}',
          style: const TextStyle(fontSize: 13.5),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final p in c.otherMonthPays)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(
                  children: [
                    Icon(
                      Icons.event_rounded,
                      size: 14,
                      color: GlassColors.of(context).mut,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      p.date,
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const Spacer(),
                    Text(
                      n(p.amount),
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w800,
                        color: (GlassColors.active(context) ? GlassColors.of(context).green : BrandColors.greenText),
                      ),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 6),
            Text(
              'كل دفعة تُحتسب في خزينة شهر دفعها.',
              style: TextStyle(
                fontSize: 10.5,
                color: GlassColors.of(context).mut2,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dctx),
            child: const Text('إغلاق'),
          ),
        ],
      ),
    );
  }

  Widget _casesTable(
    List<ProsCaseRow> list,
    String cur,
    String Function(Object?) n,
    double fs,
  ) {
    final dense = widget.dense;
    final double wDate = dense ? 54 : _cwDate;
    final double wLab = dense ? 42 : _cwLab;
    final double wWork = dense ? 42 : _cwWork;
    final double wUnits = dense ? 27 : 44;
    final double wMoney = dense ? 45 : _cwMoney;

    TextStyle head() => TextStyle(
      fontSize: dense ? 9.5 : 10.5,
      fontWeight: FontWeight.w800,
      color: GlassColors.of(context).mut2,
    );

    Widget numCell(
      num v,
      double w, {
      Color? color,
      bool bold = false,
      Widget? trailing,
    }) => SizedBox(
      width: w,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Flexible(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                n(v),
                style: TextStyle(
                  fontSize: dense ? fs - 1.5 : fs - .5,
                  fontWeight: bold ? FontWeight.w900 : FontWeight.w700,
                  color: color,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ),
          ?trailing,
        ],
      ),
    );

    Widget txtCell(String v, double w, {bool center = true}) => SizedBox(
      width: w,
      child: Text(
        v.isEmpty ? '—' : v,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        textAlign: center ? TextAlign.center : TextAlign.start,
        style: TextStyle(
          fontSize: dense ? fs - 2 : fs - 1,
          fontWeight: FontWeight.w700,
          color: GlassColors.of(context).strong,
        ),
      ),
    );

    // مجاميع صف الإجمالي.
    num tUnits = 0, tTotal = 0, tPaid = 0, tRem = 0, tLab = 0;
    for (final c in list) {
      tUnits += c.units;
      tTotal += c.total;
      tPaid += c.paid;
      tRem += c.remaining;
      tLab += c.labShare;
    }

    // مفاتيح الصفوف: أول صفٍّ لكل اسمٍ يحمل مفتاح tr2-pros-g-<الاسم>
    // (توافق الاختبارات والسلوك المعتاد)، والبقية بمفاتيح فهرسية.
    final seen = <String>{};

    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: (GlassColors.active(context)
            ? GlassColors.of(context).surface.withValues(alpha: .90)
            : BrandColors.surface),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: BrandColors.tableLineBlue, width: .8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // ── رأس الجدول ─────────────────────────────────────────────────
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
            child: Row(
              children: [
                SizedBox(
                  width: wDate,
                  child: Text('التاريخ', style: head()),
                ),
                _pGap(
                  (dx) => _cwDate = (_cwDate - dx).clamp(62, 150),
                  key: const Key('tr2-pros-grip-date'),
                ),
                Expanded(child: Text('الاسم', style: head())),
                _pGap(
                  (dx) => _cwLab = (_cwLab - dx).clamp(46, 150),
                  key: const Key('tr2-pros-grip-lab'),
                ),
                SizedBox(
                  width: wLab,
                  child: Text(
                    'المعمل',
                    style: head(),
                    textAlign: TextAlign.center,
                  ),
                ),
                _pGap(
                  (dx) => _cwWork = (_cwWork - dx).clamp(46, 150),
                  key: const Key('tr2-pros-grip-work'),
                ),
                SizedBox(
                  width: wWork,
                  child: Text(
                    'نوع العمل',
                    style: head(),
                    textAlign: TextAlign.center,
                  ),
                ),
                _pGap(null),
                SizedBox(
                  width: wUnits,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text('وحدات', maxLines: 1, style: head()),
                  ),
                ),
                _pGap(
                  (dx) => _cwMoney = (_cwMoney - dx).clamp(50, 120),
                  key: const Key('tr2-pros-grip-money'),
                ),
                SizedBox(
                  width: wMoney,
                  child: Text(
                    'الإجمالي',
                    style: head(),
                    textAlign: TextAlign.center,
                  ),
                ),
                _pGap(null),
                SizedBox(
                  width: wMoney,
                  child: Text(
                    'المدفوع',
                    style: head(),
                    textAlign: TextAlign.center,
                  ),
                ),
                _pGap(null),
                SizedBox(
                  width: wMoney,
                  child: Text(
                    'المتبقي',
                    style: head(),
                    textAlign: TextAlign.center,
                  ),
                ),
              ],
            ),
          ),
          Divider(height: 1, color: BrandColors.tableLineBlue),
          // ── الصفوف ─────────────────────────────────────────────────────
          for (var i = 0; i < list.length; i++) ...[
            Builder(
              builder: (context) {
                final c = list[i];
                final firstOfName = seen.add(c.name);
                return InkWell(
                  key: firstOfName
                      ? Key('tr2-pros-g-${c.name}')
                      : Key('tr2-pros-row-$i'),
                  onTap: () => setState(() {
                    _openCase = c;
                    _pay = 'all';
                  }),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 4,
                      vertical: 6,
                    ),
                    child: Row(
                      children: [
                        SizedBox(
                          width: wDate,
                          // م158 — سنة-شهر-يوم كاملاً على سطرٍ واحد دائماً.
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: AlignmentDirectional.centerStart,
                            child: Text(
                              c.date,
                              maxLines: 1,
                              style: TextStyle(
                                fontSize: dense ? fs - 2 : fs - 1.5,
                                fontWeight: FontWeight.w700,
                                color: GlassColors.of(context).ink,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ),
                        ),
                        SizedBox(width: dense ? 3 : 10),
                        Expanded(
                          // م158 — الاسم لا يختفي أبداً: Wrap يضع الشارة
                          // بجانب الاسم حين يتسع العرض وتحته حين يضيق.
                          child: Wrap(
                            spacing: 4,
                            runSpacing: 1,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              // م379 — 🔴 **الاسمُ يفتح ملفَّ المريض** (طلبُ
                              //   المالك). ونقرةُ الصفِّ تبقى كما هي (تفتح
                              //   تفاصيلَ المعالجة): الاسمُ نقرةٌ **داخلية**
                              //   تسبق نقرةَ الصفِّ المحيطة، فلا يُكسر سلوكٌ
                              //   قائمٌ ولا تُضاف نقرةٌ ثالثة.
                              //
                              //   وعيادةُ الصفِّ تُمرَّر صريحةً — حكمةُ م89: بلا
                              //   تمريرها يخطف سميٌّ في عيادةٍ أخرى الوجهةَ.
                              InkWell(
                                key: Key('tr2-pros-name-$i'),
                                onTap: () => openPatientProfileByName(
                                  context,
                                  ref,
                                  c.name,
                                  patientId: c.patientId,
                                  clinic: c.clinic,
                                ),
                                child: Text(
                                  c.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: dense ? fs - 1 : fs,
                                    fontWeight: FontWeight.w800,
                                    // خطٌّ سفليٌّ خفيف: العلامةُ الوحيدةُ
                                    // التي تقول «هذا يُنقر» بلا ضجيج.
                                    decoration: TextDecoration.underline,
                                    decorationColor: GlassColors.of(context).brandText.withValues(alpha: .35),
                                    color: GlassColors.of(context).brandText,
                                  ),
                                ),
                              ),
                              if (c.isDebtPay)
                                Container(
                                  key: Key('tr2-pros-debtpay-$i'),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 5,
                                    vertical: 1,
                                  ),
                                  decoration: BoxDecoration(
                                    color: (GlassColors.active(context) ? GlassColors.of(context).goldDark : BrandColors.goldText).withValues(alpha: .12),
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Text(
                                    'دفعة دين',
                                    style: TextStyle(
                                      fontSize: dense ? 8.5 : 9.5,
                                      fontWeight: FontWeight.w800,
                                      color: (GlassColors.active(context) ? GlassColors.of(context).goldDark : BrandColors.goldText),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        SizedBox(width: dense ? 3 : 10),
                        // المعمل مختصراً بلا كلمة «معمل» (قرار المالك).
                        txtCell(shortLabName(c.lab), wLab),
                        SizedBox(width: dense ? 3 : 10),
                        txtCell(c.work, wWork),
                        SizedBox(width: dense ? 3 : 10),
                        txtCell(
                          c.units > 0 ? formatNumber(c.units) : '—',
                          wUnits,
                        ),
                        SizedBox(width: dense ? 3 : 10),
                        numCell(
                          c.total,
                          wMoney,
                          color: GlassColors.of(context).ink,
                        ),
                        SizedBox(width: dense ? 3 : 10),
                        numCell(
                          c.paid,
                          wMoney,
                          color: (GlassColors.active(context) ? GlassColors.of(context).green : BrandColors.greenText),
                        ),
                        SizedBox(width: dense ? 3 : 10),
                        // م158/ب — لا متبقيَ وفيه دفعات خارج الشهر:
                        // إشارة التعجب تحل مكان الصفر نفسه (قرار المالك).
                        if (c.remaining == 0 && c.otherMonthPays.isNotEmpty)
                          SizedBox(
                            width: wMoney,
                            child: Center(
                              child: Tooltip(
                                richMessage: TextSpan(
                                  text: [
                                    'دفعات خارج هذا الشهر:',
                                    for (final p0 in c.otherMonthPays)
                                      '${p0.date} — ${n(p0.amount)}',
                                  ].join('\n'),
                                  style: const TextStyle(fontSize: 11.5),
                                ),
                                child: InkWell(
                                  key: Key('tr2-pros-otherpays-$i'),
                                  onTap: () => _showOtherPays(c),
                                  child: Icon(
                                    Icons.error_outline_rounded,
                                    size: dense ? 13 : 15,
                                    color: (GlassColors.active(context) ? GlassColors.of(context).goldDark : BrandColors.goldText),
                                  ),
                                ),
                              ),
                            ),
                          )
                        else
                          numCell(
                            c.remaining,
                            wMoney,
                            color: c.remaining > 0
                                ? (GlassColors.active(context) ? GlassColors.of(context).red : BrandColors.redText)
                                : GlassColors.of(context).mut2,
                            // إشارة التعجب: دفعات خارج هذا الشهر — تلميح
                            // بالفأرة وحوار باللمس بتواريخ وقيم كل دفعة.
                            trailing: c.otherMonthPays.isEmpty
                                ? null
                                : Tooltip(
                                    richMessage: TextSpan(
                                      text: [
                                        'دفعات خارج هذا الشهر:',
                                        for (final p in c.otherMonthPays)
                                          '${p.date} — ${n(p.amount)}',
                                      ].join('\n'),
                                      style: const TextStyle(fontSize: 11.5),
                                    ),
                                    child: InkWell(
                                      key: Key('tr2-pros-otherpays-$i'),
                                      onTap: () => _showOtherPays(c),
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 2,
                                        ),
                                        child: Icon(
                                          Icons.error_outline_rounded,
                                          size: dense ? 12 : 14,
                                          color: (GlassColors.active(context) ? GlassColors.of(context).goldDark : BrandColors.goldText),
                                        ),
                                      ),
                                    ),
                                  ),
                          ),
                      ],
                    ),
                  ),
                );
              },
            ),
            Divider(height: 1, color: BrandColors.tableLineBlue),
          ],
          // ── صف الإجمالي الشامل (م157) ──────────────────────────────────
          Container(
            key: const Key('tr2-pros-grand'),
            margin: const EdgeInsets.only(top: 8),
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
            decoration: BoxDecoration(
              color: (GlassColors.active(context)
                  ? GlassColors.of(context).gold.withValues(alpha: .10)
                  : const Color.fromRGBO(201, 162, 75, .10)),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: (GlassColors.active(context)
                    ? GlassColors.of(context).gold.withValues(alpha: .30)
                    : const Color.fromRGBO(201, 162, 75, .30)),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    SizedBox(
                      width: wDate,
                      child: Text(
                        'الإجمالي',
                        style: TextStyle(
                          fontSize: dense ? fs - 1.5 : fs - 1,
                          fontWeight: FontWeight.w900,
                          color: GlassColors.of(context).strong,
                        ),
                      ),
                    ),
                    SizedBox(width: dense ? 3 : 10),
                    const Expanded(child: SizedBox.shrink()),
                    SizedBox(width: dense ? 3 : 10),
                    SizedBox(width: wLab),
                    SizedBox(width: dense ? 3 : 10),
                    SizedBox(width: wWork),
                    SizedBox(width: dense ? 3 : 10),
                    txtCell(tUnits > 0 ? formatNumber(tUnits) : '—', wUnits),
                    SizedBox(width: dense ? 3 : 10),
                    numCell(
                      tTotal,
                      wMoney,
                      color: GlassColors.of(context).ink,
                      bold: true,
                    ),
                    SizedBox(width: dense ? 3 : 10),
                    numCell(
                      tPaid,
                      wMoney,
                      color: (GlassColors.active(context) ? GlassColors.of(context).green : BrandColors.greenText),
                      bold: true,
                    ),
                    SizedBox(width: dense ? 3 : 10),
                    numCell(
                      tRem,
                      wMoney,
                      color: tRem > 0
                          ? (GlassColors.active(context) ? GlassColors.of(context).red : BrandColors.redText)
                          : GlassColors.of(context).mut2,
                      bold: true,
                    ),
                  ],
                ),
                // م158 — «قيم المعامل» سطرٌ ثانٍ كامل بخط الإجمالي نفسه
                // (تكبيرٌ وموضعٌ متناسق بقرار المالك).
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Row(
                    key: const Key('tr2-pros-grand-lab'),
                    children: [
                      Text(
                        'قيم المعامل:',
                        style: TextStyle(
                          fontSize: dense ? fs - 1 : fs - .5,
                          fontWeight: FontWeight.w900,
                          color: GlassColors.of(context).strong,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        '${n(tLab)} $cur',
                        maxLines: 1,
                        style: TextStyle(
                          fontSize: dense ? fs - 1 : fs - .5,
                          fontWeight: FontWeight.w900,
                          color: (GlassColors.active(context) ? GlassColors.of(context).goldDark : BrandColors.goldText),
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// جدول «الإجمالي» — العيادات/التحاليل/المصروفات × (كاش/تحويل/إجمالي)
/// + صف الصافي بعد خصم المصروفات (قرار المالك) — كله بنطاق الشهر المختار.
class TreasuryTotalsTable extends ConsumerWidget {
  const TreasuryTotalsTable({
    super.key,
    required this.month,
    required this.clinicsCash,
    required this.clinicsXfer,
    required this.prosCash,
    required this.prosXfer,
    required this.analCash,
    required this.analXfer,
    required this.expCash,
    required this.expXfer,
    required this.expTotal,
    this.det = true,
    this.dense = false,
    this.showAnal = true,
    this.scopedClinic,
    this.scopedActor,
    this.scopedTenant,
    this.scopedPermissionEpoch,
  });

  final String month;
  final num clinicsCash;
  final num clinicsXfer;

  /// م156 — «المدفوع للتركيبات» موزعاً كاش/تحويل في صفٍّ مستقل (قرار
  /// المالك): كان مدموجاً في عمود إجمالي العيادات وحده فلا يطابق
  /// العمودان أمامه (بلاغ 90,715 ≠ 23,200 + 40,215) — الآن كل صفٍّ
  /// يجمع عمودَيه حرفياً، وقيمة الصافي الكلية كما هي (م111 محفوظ).
  final num prosCash;
  final num prosXfer;
  final num analCash;
  final num analXfer;
  final num expCash;
  final num expXfer;
  final num expTotal;
  final bool det;
  final bool dense;

  /// م168 — إظهار صف «إيراد التحاليل الثلاثية»: يخفيه المنادي كلياً
  /// (بفاصله — بلا فراغ) للأشهر التالية لإيقاف الميزة. القيم الممرَّرة
  /// لا تتغير فحساب الصافي كما هو حرفياً (لا مساس بالمنطق المالي).
  final bool showAnal;

  /// Restricted member report excludes unallocated shared expenses and net.
  final String? scopedClinic;
  final String? scopedActor;
  final String? scopedTenant;
  final int? scopedPermissionEpoch;

  /// م200 — تقريرُ الإجمالي: الصفوفُ نفسها المعروضة حرفاً بحرف (كاش/تحويل/
  /// إجمالي + الصافي) فلا يفترق المطبوعُ عن المرئي. يمرّ بالبوابة المركزية
  /// فيرث المعاينةَ على الكمبيوتر وتسجيلَ التدقيق معاً.
  bool _scopedPrintAllowed(WidgetRef ref) {
    if (scopedClinic == null) return true;
    try {
      final state=ref.read(membershipProvider);
      final m=state.membership;
      final auth=ref.read(authProvider);
      return auth is SignedIn && auth.user.uid==scopedActor &&
          m?.tenantId==scopedTenant && m?.permissionEpoch==scopedPermissionEpoch &&
          det && staffAllowed('treasury.details') &&
          m!=null && m.isClinicScoped && m.active &&
          !state.locked && !state.permissionLeaseExpired && m.permissions.finance &&
          m.clinics.length==1 && m.clinics.single==scopedClinic &&
          ref.read(clinicsProvider).length==1 &&
          ref.read(clinicsProvider).single==scopedClinic;
    } catch (_) {
      return false;
    }
  }

  Future<void> _printTotals(BuildContext context, WidgetRef ref) async {
    if (!_scopedPrintAllowed(ref)) return;
    final n = formatNumber;
    final cur = ref.read(currencyProvider);
    final fonts = await loadPdfBrand(ref);
    if (!context.mounted || !_scopedPrintAllowed(ref)) return;
    List<String> r(String label, num cash, num xfer, num total) => [
      label,
      n(cash),
      n(xfer),
      n(total),
    ];
    final rows = <List<String>>[
      r(scopedClinic == null ? 'إيراد العيادات' : 'إيراد العيادة', clinicsCash, clinicsXfer, clinicsCash + clinicsXfer),
      r('التركيبات (المدفوع)', prosCash, prosXfer, prosCash + prosXfer),
      if (showAnal)
        r('إيراد التحاليل الثلاثية', analCash, analXfer, analCash + analXfer),
      r(scopedClinic == null ? 'المصروفات' : 'المصروفات المسندة', expCash, expXfer, expTotal),
    ];
    final netCash = clinicsCash + prosCash + analCash - expCash;
    final netXfer = clinicsXfer + prosXfer + analXfer - expXfer;
    final bytes = await simpleTablePdf(
      fonts,
      title: scopedClinic == null ? 'إجمالي الخزينة' : 'مقبوضات $scopedClinic',
      subtitle: scopedClinic == null ? '$month — $cur' : '$month — $cur — المصروفات المسندة فقط، دون صافي الربح أو الرصيد',
      headers: const ['البند', 'كاش', 'تحويل', 'الإجمالي'],
      rows: rows,
      totRow: scopedClinic == null
          ? r('صافي الخزينة (بعد الخصم)', netCash, netXfer, netCash + netXfer)
          : r('إجمالي المقبوضات', clinicsCash + prosCash + analCash,
              clinicsXfer + prosXfer + analXfer,
              clinicsCash + clinicsXfer + prosCash + prosXfer + analCash + analXfer),

    );
    if (!context.mounted || !_scopedPrintAllowed(ref)) return;
    final msg = await printOrSharePdf(
      ref.read(dbDirProvider),
      bytes,
      'treasury_totals_$month.pdf',
      context: context,
    );
    if (!context.mounted) return;
    showAppToast(context, msg);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final n = formatNumber;
    final fs = dense ? 12.0 : 13.0;

    String v(num x) => det ? n(x) : '—';

    Widget cell(
      String txt, {
      Color? color,
      bool bold = false,
      bool head = false,
    }) => Expanded(
      child: Text(
        txt,
        textAlign: TextAlign.center,
        style: TextStyle(
          fontSize: head ? 11 : fs,
          fontWeight: bold || head ? FontWeight.w800 : FontWeight.w700,
          color: color ?? (head ? GlassColors.of(context).mut2 : null),
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );

    Widget row(
      String label,
      num cash,
      num xfer,
      num total, {
      Color? color,
      Key? key,
      bool emphasize = false,
    }) {
      return Container(
        key: key,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
        decoration: emphasize
            ? BoxDecoration(
                color: (GlassColors.active(context)
                    ? GlassColors.of(context).brandIcon.withValues(alpha: .08)
                    : const Color.fromRGBO(46, 125, 90, .08)),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: (GlassColors.active(context)
                      ? GlassColors.of(context).brandIcon.withValues(alpha: .25)
                      : const Color.fromRGBO(46, 125, 90, .25)),
                ),
              )
            : null,
        child: Row(
          children: [
            Expanded(
              flex: 2,
              child: Text(
                label,
                style: TextStyle(
                  fontSize: fs - .5,
                  fontWeight: FontWeight.w800,
                  color: GlassColors.of(context).brandText,
                ),
              ),
            ),
            cell(v(cash), color: color),
            cell(v(xfer), color: color),
            cell(v(total), color: color, bold: true),
          ],
        ),
      );
    }

    return Card(
      key: const Key('tr2-totals-table'),
      color: (GlassColors.active(context)
          ? GlassColors.of(context).surface.withValues(alpha: .90)
          : BrandColors.surface),
      surfaceTintColor: Colors.transparent,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // م200 — طباعةُ وضع «الإجمالي». كان هذا الفرعُ الوحيد من الخزينة
            // بلا طباعةٍ على **المنصّتين** (جدولا الحركات والتركيبات لهما
            // أزرارُهما، والكمبيوتر يعيد استخدامهما فيرثها). والمالك طلب
            // «الخزينة بجميع فروعها» — فالفرعُ يُستكمل لا يُستثنى.
            Row(
              children: [
                const Expanded(child: SizedBox()),
                Expanded(
                  flex: 6,
                  child: Text(
                    scopedClinic == null ? 'إجمالي الخزينة — $month' : 'مقبوضات $scopedClinic — $month',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w900,
                      color: GlassColors.of(context).brandText,
                    ),
                  ),
                ),
                Expanded(
                  child: Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: IconButton(
                      key: const Key('tr2-tot-print'),
                      tooltip: 'طباعة الإجمالي',
                      visualDensity: VisualDensity.compact,
                      icon: Icon(
                        Icons.print_rounded,
                        size: 18,
                        color: (GlassColors.active(context)
                            ? GlassColors.of(context).brandIcon
                            : (GlassColors.active(context) ? GlassColors.of(context).brand700 : BrandColors.brandText)),
                      ),
                      onPressed: staffAllowed('print') && _scopedPrintAllowed(ref)
                          ? () => _printTotals(context, ref)
                          : null,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Row(
                children: [
                  const Expanded(flex: 2, child: SizedBox()),
                  cell('كاش', head: true),
                  cell('تحويل', head: true),
                  cell('الإجمالي', head: true),
                ],
              ),
            ),
            const SizedBox(height: 4),
            Divider(height: 1, color: BrandColors.tableLineBlue),
            // م156 — صف العيادات للحركات وحدها: كاش + تحويل = الإجمالي.
            row(
              scopedClinic == null ? 'إيراد العيادات' : 'إيراد العيادة',
              clinicsCash,
              clinicsXfer,
              clinicsCash + clinicsXfer,
              color: (GlassColors.active(context)
                  ? GlassColors.of(context).brandText
                  : (GlassColors.active(context) ? GlassColors.of(context).brand700 : BrandColors.brandText)),
              key: const Key('tr2-tot-clinics'),
            ),
            Divider(height: 1, color: BrandColors.tableLineBlue),
            // م156 — التركيبات المدفوعة صفٌّ مستقل موزعاً كاش/تحويل.
            row(
              'التركيبات (المدفوع)',
              prosCash,
              prosXfer,
              prosCash + prosXfer,
              color: (GlassColors.active(context) ? GlassColors.of(context).goldDark : BrandColors.goldText),
              key: const Key('tr2-tot-pros'),
            ),
            // م168 — الصف وفاصله يختفيان معاً عند إخفاء الميزة للشهر.
            if (showAnal) ...[
              Divider(height: 1, color: BrandColors.tableLineBlue),
              row(
                'إيراد التحاليل الثلاثية',
                analCash,
                analXfer,
                analCash + analXfer,
                color: (GlassColors.active(context) ? GlassColors.of(context).green : BrandColors.greenText),
                key: const Key('tr2-tot-anal'),
              ),
            ],
            Divider(height: 1, color: BrandColors.tableLineBlue),
            row(
              scopedClinic == null ? 'المصروفات' : 'المصروفات المسندة',
              expCash,
              expXfer,
              expTotal,
              color: (GlassColors.active(context) ? GlassColors.of(context).red : BrandColors.redText),
              key: const Key('tr2-tot-exp'),
            ),
            const SizedBox(height: 10),
            // م156 — الصافي متسق عمودياً: كل عمود يجمع أعمدته فوقه،
            // وقيمته الإجمالية = العيادات + التركيبات + التحاليل −
            // المصروفات (نفس قيمة م111 السابقة حرفياً).
            if (scopedClinic != null)
              row(
                'إجمالي المقبوضات',
                clinicsCash + prosCash + analCash,
                clinicsXfer + prosXfer + analXfer,
                clinicsCash + clinicsXfer + prosCash + prosXfer + analCash + analXfer,
                key: const Key('tr2-tot-scoped-gross'),
                emphasize: true,
              )
            else row(
              'صافي الخزينة (بعد الخصم)',
              clinicsCash + prosCash + analCash - expCash,
              clinicsXfer + prosXfer + analXfer - expXfer,
              (clinicsCash + prosCash + analCash - expCash) +
                  (clinicsXfer + prosXfer + analXfer - expXfer),
              color: (GlassColors.active(context)
                  ? GlassColors.of(context).brandText
                  : (GlassColors.active(context) ? GlassColors.of(context).brand900 : BrandColors.brandText)),
              key: const Key('tr2-tot-net'),
              emphasize: true,
            ),
          ],
        ),
      ),
    );
  }
}
