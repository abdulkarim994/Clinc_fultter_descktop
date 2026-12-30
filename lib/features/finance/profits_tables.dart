/// م178 — جداول الأرباح المشتركة بين المنصتين (بهوية جداول الخزينة م154):
///
/// • [ProfitsClinicsTable] — جدول أرباح العيادات المنظم (العيادة/الإيراد/
///   ربح الطبيب/ربح العيادة) بدل البطاقات — شهرياً أو سنوياً.
/// • [ProfitsGrandTable] — جدول «الإجمالي العام»: صف الإجمالي، ثم صف
///   «المصروفات» بقيمته **تحت عمود ربح العيادة** فيقرأ الطرح عمودياً،
///   ثم صف «صافي ربح العيادة» المميز (طلب المالك — سهولة الحساب).
/// • [YearPnlTable] — جدول الأرباح والخسائر السنوي: 12 شهراً + صف السنة.
///   م190: نموذجان — **الكامل** (الإيراد/المختبرات/بعد المختبرات/الطبيب/
///   العيادة/المصروفات/التحاليل/**صافي العيادة** المظلَّل) و**المختصر**
///   للهاتف (إيرادٌ بعد المختبرات، بلا مصروفات، وصافٍ شامل بعلامة شرح)،
///   و[showYearPnlFullSheet] تفتح الكامل بتمريرٍ أفقي من الهاتف.
/// • [YearKpiCards] — مؤشرات السنة (إيراد/طبيب/عيادة/مصروفات/صافي/هامش)
///   مع نسبة التغير عن السنة السابقة (YoY) — شبكة هاتفياً وشريط كمبيوترياً.
///
/// كل الخلايا الرقمية بأرقام جدولية (tabularFigures) وداخل FittedBox
/// انكماشي — فلا فيضان مع خط Ahem العريض في الاختبارات (درس القسم 11).
library;

import '../../core/theme/phone_glass_theme.dart';
import '../../core/widgets/full_text_toast.dart';
import '../../widgets/app_skeleton.dart'
    show
        AppSkeleton,
        AppSkeletonGate,
        AppSkeletonScope,
        AppSkeletonVariant,
        kDefaultSkeletonDelay;
import 'package:flutter/material.dart';

import '../print/treatment_tables.dart' show formatNumber;
import 'profits_logic.dart';
import '../../core/theme/app_theme.dart' show BrandColors;

/// رؤوس زرقاء — m477
TextStyle _headStyleBlue(BuildContext context) => const TextStyle(
    fontSize: 11, fontWeight: FontWeight.w800, color: BrandColors.tableHeadFg);

/// خلية رقمية: أرقام جدولية داخل FittedBox انكماشي (أمان Ahem).
Widget _numCell(String txt,
        {Color? color, bool bold = false, double fs = 12.5, Key? key}) =>
    Expanded(
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(txt,
            key: key,
            textAlign: TextAlign.center,
            style: TextStyle(
                fontSize: fs,
                fontWeight: bold ? FontWeight.w800 : FontWeight.w700,
                color: color,
                fontFeatures: const [FontFeature.tabularFigures()])),
      ),
    );

Widget _headCellBlue(BuildContext context, String txt) => Expanded(
    child: Text(txt, textAlign: TextAlign.center, style: _headStyleBlue(context)));

/// م178 — جدول أرباح العيادات (شهرياً أو سنوياً حسب [title]).
class ProfitsClinicsTable extends StatelessWidget {
  const ProfitsClinicsTable({
    super.key,
    required this.title,
    required this.rows,
    this.dense = false,
    this.showDoctor = true,
  });

  final String title;
  final List<ClinicProfitRow> rows;
  final bool dense;

  /// م180 — ميزة النسب مطفأة ⇒ يبقى عمود الإيراد وحده (كله للعيادة):
  /// عمودا «ربح الطبيب/ربح العيادة» يختفيان تماماً.
  final bool showDoctor;

  @override
  Widget build(BuildContext context) {
    final n = formatNumber;
    final fs = dense ? 12.0 : 12.5;
    // م187 — هل لأي عيادة قيمةُ مختبرات؟ (يقرّر ظهور العمود).
    final anyLab = rows.any((r) => r.lab > 0);
    return Card(
      color: (GlassColors.active(context) ? GlassColors.of(context).surface.withValues(alpha: .90) : BrandColors.surface),
      surfaceTintColor: Colors.transparent,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Text(title,
                  style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w900,
                      color: GlassColors.of(context).brandText)),
            ),
            const SizedBox(height: 10),
            Container(
              decoration: BoxDecoration(
                color: const Color(0xFF175B50),
                borderRadius: BorderRadius.circular(8),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              child: Row(children: [
                Expanded(
                    flex: 2,
                    child: Text('العيادة', style: _headStyleBlue(context))),
                _headCellBlue(context, 'الإيراد'),
                if (anyLab) _headCellBlue(context, 'المختبرات'),
                if (showDoctor) _headCellBlue(context, 'ربح الطبيب'),
                if (showDoctor) _headCellBlue(context, 'ربح العيادة'),
              ]),
            ),
            const SizedBox(height: 6),
            if (rows.isEmpty)
              Padding(
                padding: const EdgeInsets.all(18),
                child: Center(
                  child: Text('لا توجد بيانات',
                      style:
                          TextStyle(fontSize: 12, color: GlassColors.of(context).mut2)),
                ),
              )
            else
              for (var i = 0; i < rows.length; i++) ...[
                if (i > 0) Divider(height: 1, color: GlassColors.of(context).line),
                Container(
                  key: Key('prof-clinic-row-${rows[i].name}'),
                  padding: const EdgeInsets.symmetric(
                      horizontal: 10, vertical: 10),
                  color: i.isOdd
                      ? GlassColors.of(context).surface2
                      : null,
                  child: Row(children: [
                    Expanded(
                      flex: 2,
                      // م444/ب — الاسم المقصوص يُكشف بالضغط (توأم الدفتر).
                      child: Text(rows[i].name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: fs - .5,
                              fontWeight: FontWeight.w800,
                              color: BrandColors.tableText)
                      ).withFullTextOnTap(context, rows[i].name),
                    ),
                    _numCell(n(rows[i].revenue),
                        color: (GlassColors.active(context) ? GlassColors.of(context).goldDark : BrandColors.goldText), fs: fs),
                    if (anyLab)
                      _numCell(
                          rows[i].lab > 0 ? n(rows[i].lab) : '—',
                          color: rows[i].lab > 0
                              ? (GlassColors.active(context) ? GlassColors.of(context).red : BrandColors.redText)
                              : GlassColors.of(context).mut2,
                          fs: fs),
                    if (showDoctor)
                      _numCell(n(rows[i].doctor),
                          color: (GlassColors.active(context) ? GlassColors.of(context).green : BrandColors.greenText), fs: fs),
                    if (showDoctor)
                      _numCell(n(rows[i].clinicShare),
                          color: (GlassColors.active(context) ? GlassColors.of(context).brandText : (GlassColors.active(context) ? GlassColors.of(context).brand600 : BrandColors.brandText)), fs: fs),
                  ]),
                ),
              ],
          ],
        ),
      ),
    );
  }
}

/// م178 — جدول الإجمالي العام: المصروفات تحت عمود ربح العيادة والصافي
/// تحتها مباشرة — طرحٌ عمودي مقروء (نفس أرقام البطاقة السابقة حرفياً).
class ProfitsGrandTable extends StatelessWidget {
  const ProfitsGrandTable({
    super.key,
    required this.revenue,
    required this.doctor,
    required this.clinic,
    required this.expenses,
    this.lab = 0,
    this.analyses = 0,
    this.title = 'الإجمالي العام لجميع العيادات',
    this.dense = false,
    this.showDoctor = true,
  });

  /// م180 — الميزة مطفأة ⇒ الإجمالي كله للعيادة: عمود قيمة واحد
  /// (الإجمالي/المصروفات/الصافي) بلا أعمدة طبيب/عيادة.
  final bool showDoctor;

  final num revenue;
  final num doctor;
  final num clinic;
  final num expenses;

  /// م187 — قيمة المختبرات (بلاغ المالك: «الإجمالي بعد تحديد النسبة يبقى
  /// فرق قيمة المعمل»). سببه أن المعمل يُخصم **قبل** تقسيم النِّسَب، فالإيراد
  /// يحويه والحصتان لا — فبقي الفرق بلا صفٍّ يفسّره. صفّاه أدناه («قيمة
  /// المختبرات» ثم «صافي بعد المختبرات») يجعلان الجدول متحقِّقاً من نفسه:
  /// صافي بعد المختبرات = ربح الطبيب + ربح العيادة **حتماً**.
  final num lab;

  /// م188 — إيراد التحاليل الثلاثية: **إيرادٌ خاصٌّ بالعيادة** (قرار
  /// المالك) — يُضاف صفّاً تحت المصروفات ولا يدخل عمود «الإيراد» ولا
  /// «ربح الطبيب»، ثم يُعاد جمع صافي ربح العيادة.
  final num analyses;
  final String title;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final n = formatNumber;
    final fs = dense ? 12.0 : 12.5;

    Widget row(String label, Widget c1, Widget c2, Widget c3,
        {Key? key, bool emphasize = false}) {
      return Container(
        key: key,
        padding:
            const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
        decoration: emphasize
            ? BoxDecoration(
                color: (GlassColors.active(context) ? GlassColors.of(context).brandIcon.withValues(alpha: .08) : const Color.fromRGBO(46, 125, 90, .08)),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                    color: (GlassColors.active(context) ? GlassColors.of(context).brandIcon.withValues(alpha: .25) : const Color.fromRGBO(46, 125, 90, .25))),
              )
            : null,
        child: Row(children: [
          Expanded(
            flex: 2,
            child: Text(label,
                style: TextStyle(
                    fontSize: fs - .5,
                    fontWeight: FontWeight.w800,
                    color: BrandColors.tableText)),
          ),
          c1,
          c2,
          c3,
        ]),
      );
    }

    final dash = _numCell('—', color: GlassColors.of(context).mut2, fs: fs);
    Widget spacer() => const Expanded(child: SizedBox());

    return Card(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: GlassColors.of(context).line),
      ),
      color: (GlassColors.active(context) ? GlassColors.of(context).surface.withValues(alpha: .90) : BrandColors.surface),
      surfaceTintColor: Colors.transparent,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Text(title,
                  style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w900,
                      color: (GlassColors.active(context) ? GlassColors.of(context).goldDark : BrandColors.goldText))),
            ),
            const SizedBox(height: 10),
            if (showDoctor) ...[
              Container(
                decoration: BoxDecoration(
                  color: const Color(0xFF175B50),
                  borderRadius: BorderRadius.circular(8),
                ),
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                child: Row(children: [
                  const Expanded(flex: 2, child: SizedBox()),
                  _headCellBlue(context, 'الإيراد'),
                  _headCellBlue(context, 'ربح الطبيب'),
                  _headCellBlue(context, 'ربح العيادة'),
                ]),
              ),
              const SizedBox(height: 6),
              row(
                'الإجمالي',
                _numCell(n(revenue),
                    color: (GlassColors.active(context) ? GlassColors.of(context).goldDark : BrandColors.goldText),
                    bold: true,
                    fs: fs,
                    key: const Key('prof-grand-revenue')),
                _numCell(n(doctor),
                    color: (GlassColors.active(context) ? GlassColors.of(context).green : BrandColors.greenText),
                    bold: true,
                    fs: fs,
                    key: const Key('prof-grand-doctor')),
                _numCell(n(clinic),
                    color: (GlassColors.active(context) ? GlassColors.of(context).brandText : (GlassColors.active(context) ? GlassColors.of(context).brand600 : BrandColors.brandText)),
                    bold: true,
                    fs: fs,
                    key: const Key('prof-grand-clinic')),
              ),
              Divider(height: 1, color: GlassColors.of(context).line),
              // م187 — صفّ المختبرات: قيمته تحت عمود **الإيراد** لأنها
              // تُخصم منه (كما وُضعت المصروفات تحت عمود ربح العيادة).
              if (lab > 0)
                row(
                  'قيمة المختبرات (−)',
                  _numCell(n(lab),
                      color: (GlassColors.active(context) ? GlassColors.of(context).red : BrandColors.redText),
                      bold: true,
                      fs: fs,
                      key: const Key('prof-grand-lab')),
                  dash,
                  dash,
                  key: const Key('prof-grand-lab-row'),
                ),
              if (lab > 0)
                row(
                  'صافي بعد المختبرات',
                  _numCell(n(revenue - lab),
                      color: (GlassColors.active(context) ? GlassColors.of(context).brandText : (GlassColors.active(context) ? GlassColors.of(context).brand900 : BrandColors.brandText)),
                      bold: true,
                      fs: fs,
                      key: const Key('prof-grand-after-lab')),
                  _numCell(n(doctor), color: (GlassColors.active(context) ? GlassColors.of(context).green : BrandColors.greenText), fs: fs),
                  _numCell(n(clinic), color: (GlassColors.active(context) ? GlassColors.of(context).brandText : (GlassColors.active(context) ? GlassColors.of(context).brand600 : BrandColors.brandText)), fs: fs),
                  key: const Key('prof-grand-after-lab-row'),
                ),
              if (lab > 0) Divider(height: 1, color: GlassColors.of(context).line),
              // صف المصروفات: قيمته تحت عمود ربح العيادة (طلب المالك).
              row(
                'المصروفات (−)',
                spacer(),
                dash,
                _numCell(n(expenses),
                    color: (GlassColors.active(context) ? GlassColors.of(context).red : BrandColors.redText),
                    bold: true,
                    fs: fs,
                    key: const Key('prof-grand-exp')),
                key: const Key('prof-grand-exp-row'),
              ),
              // م188 — إيراد التحاليل: قيمته تحت عمود **ربح العيادة**
              // (كالمصروفات) لأنه يُضاف إليه وحده — وعمود الطبيب شرطة
              // إذ لا حصة له فيه.
              if (analyses > 0)
                row(
                  'إيرادات إضافية (+)',
                  spacer(),
                  dash,
                  _numCell(n(analyses),
                      color: (GlassColors.active(context) ? GlassColors.of(context).green : BrandColors.greenText),
                      bold: true,
                      fs: fs,
                      key: const Key('prof-grand-analyses')),
                  key: const Key('prof-grand-analyses-row'),
                ),
              const SizedBox(height: 8),
              row(
                'صافي ربح العيادة',
                spacer(),
                dash,
                _numCell(n(clinicProfitNet(clinic:clinic,revenue:revenue,lab:lab,expenses:expenses,extras:analyses,ratesOn:showDoctor)),
                    color: (GlassColors.active(context) ? GlassColors.of(context).brandText : (GlassColors.active(context) ? GlassColors.of(context).brand900 : BrandColors.brandText)),
                    bold: true,
                    fs: fs,
                    key: const Key('prof-grand-clinic-net')),
                emphasize: true,
              ),
            ] else ...[
              // م180 — الميزة مطفأة: الإجمالي كله للعيادة — عمود قيمة
              // واحد، والصافي = الإيراد − المصروفات (لا حصص إطلاقاً).
              Divider(height: 1, color: GlassColors.of(context).line),
              row(
                'الإجمالي',
                spacer(),
                spacer(),
                _numCell(n(revenue),
                    color: (GlassColors.active(context) ? GlassColors.of(context).goldDark : BrandColors.goldText),
                    bold: true,
                    fs: fs,
                    key: const Key('prof-grand-revenue')),
              ),
              Divider(height: 1, color: GlassColors.of(context).line),
              // م187 — المختبرات تُخصم من الإجمالي في هذا الفرع أيضاً:
              // النِّسَب مطفأة ⇒ كل الصافي للعيادة، لكن المعمل كلفةٌ فعلية.
              if (lab > 0)
                row(
                  'قيمة المختبرات (−)',
                  spacer(),
                  spacer(),
                  _numCell(n(lab),
                      color: (GlassColors.active(context) ? GlassColors.of(context).red : BrandColors.redText),
                      bold: true,
                      fs: fs,
                      key: const Key('prof-grand-lab')),
                  key: const Key('prof-grand-lab-row'),
                ),
              if (lab > 0)
                row(
                  'صافي بعد المختبرات',
                  spacer(),
                  spacer(),
                  _numCell(n(revenue - lab),
                      color: (GlassColors.active(context) ? GlassColors.of(context).brandText : (GlassColors.active(context) ? GlassColors.of(context).brand900 : BrandColors.brandText)),
                      bold: true,
                      fs: fs,
                      key: const Key('prof-grand-after-lab')),
                  key: const Key('prof-grand-after-lab-row'),
                ),
              if (lab > 0) Divider(height: 1, color: GlassColors.of(context).line),
              row(
                'المصروفات (−)',
                spacer(),
                spacer(),
                _numCell(n(expenses),
                    color: (GlassColors.active(context) ? GlassColors.of(context).red : BrandColors.redText),
                    bold: true,
                    fs: fs,
                    key: const Key('prof-grand-exp')),
                key: const Key('prof-grand-exp-row'),
              ),
              // م188 — الفرع المطفأ النِّسَب: عمودُ قيمةٍ واحد، فالتحاليل
              // تُضاف فيه هي أيضاً — وإلا غاب إيرادها عن هذه الحالة.
              if (analyses > 0)
                row(
                  'إيرادات إضافية (+)',
                  spacer(),
                  spacer(),
                  _numCell(n(analyses),
                      color: (GlassColors.active(context) ? GlassColors.of(context).green : BrandColors.greenText),
                      bold: true,
                      fs: fs,
                      key: const Key('prof-grand-analyses')),
                  key: const Key('prof-grand-analyses-row'),
                ),
              const SizedBox(height: 8),
              row(
                'صافي العيادة',
                spacer(),
                spacer(),
                _numCell(n(clinicProfitNet(clinic:clinic,revenue:revenue,lab:lab,expenses:expenses,extras:analyses,ratesOn:showDoctor)),
                    color: (GlassColors.active(context) ? GlassColors.of(context).brandText : (GlassColors.active(context) ? GlassColors.of(context).brand900 : BrandColors.brandText)),
                    bold: true,
                    fs: fs,
                    key: const Key('prof-grand-clinic-net')),
                emphasize: true,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// م178 — جدول الأرباح والخسائر السنوي: صفٌّ لكل شهر + إجمالي السنة.
/// الشهر الحالي مميز بخلفية ذهبية خفيفة، والأشهر الفارغة باهتة.
///
/// م190 — إعادة تصميمٍ بطلب المالك: الجدول صار **قصةً تُقرأ بنظرة** من
/// اليمين لليسار: الإيراد ← ما يُخصم منه (المختبرات) ← صافيه ← الحصتان ←
/// المصروفات ← ما يُضاف (التحاليل) ← **صافي إيراد العيادة** مظلَّلاً آخِراً.
/// فما كان أسطراً تحت الجدول (المختبرات/صافيها/التحاليل) صار أعمدةً في
/// موضعه من المعادلة — وحُذفت الأسطر.
///
/// نموذجان من مصدرٍ واحد ([full]):
///  • **الكامل** (الكمبيوتر، والهاتف عند التكبير): كل الأعمدة.
///  • **المختصر** (الهاتف افتراضاً): الشهر/الإيراد **بعد المختبرات**/
///    الطبيب/العيادة/الصافي — بلا عمود مصروفات (مطويٌّ داخل الصافي)،
///    وعلامةُ توضيحٍ بجوار «الصافي» تفتح معادلته **بأرقام الصفّ نفسه**.
///
/// عمودا المختبرات والتحاليل يظهران في الكامل **فقط حين لهما قيمة** في
/// السنة — فلا يُزحم الجدول بعمودَي أصفار.
class YearPnlTable extends StatelessWidget {
  const YearPnlTable({
    super.key,
    required this.report,
    this.dense = false,
    this.showDoctor = true,
    this.full = true,
    this.showTitle = true,
    this.pendingMonths = const <String>{},
  });

  /// R3 — أشهرٌ لم تصل بياناتها بعد: تُعرض «…» (لا «—» التي تُقرأ صفراً).
  final Set<String> pendingMonths;

  final YearReport report;
  final bool dense;

  /// م190 — عنوان البطاقة: يُخفى داخل ورقة التكبير (لها عنوانها الخاص،
  /// وعنوانُ جدولٍ أعرضَ من الورقة يبدو مقصوصاً).
  final bool showTitle;

  /// م180 — الميزة مطفأة ⇒ تختفي أعمدة الحصص (الإجمالي كله للعيادة).
  final bool showDoctor;

  /// م190 — النموذج الكامل (كل الأعمدة) أم المختصر (الهاتف).
  final bool full;

  @override
  Widget build(BuildContext context) {
    final n = formatNumber;
    final fs = dense ? 11.0 : 12.0;
    final now = DateTime.now();
    final nowM = '${now.year}-${'${now.month}'.padLeft(2, '0')}';
    final showLab = full && report.lab > 0;
    final showAnal = full && report.analyses > 0;
    final wMonth = dense ? 46.0 : 60.0;

    // خلفية عمود الصافي الأخير — تظليلٌ خفيف بلون صف السنة (طلب المالك)
    // يجعل عمود النتيجة مقروءاً بلا بحثٍ عنه.
    final netTint = (GlassColors.active(context) ? GlassColors.of(context).brandIcon.withValues(alpha: .07) : (GlassColors.active(context) ? GlassColors.of(context).brandIcon.withValues(alpha: .07) : Color.fromRGBO(46, 125, 90, .07)));

    /// خلية رقمية داخل عمود الصافي المظلَّل (الخلفية تملأ ارتفاع الصف).
    /// [onTap] يجعلها قابلةً للضغط لشرح المعادلة — ويبقى الغلاف Expanded
    /// دائماً فلا ينكسر التخطيط داخل صفٍّ غير محدود العرض.
    Widget netCell(String txt,
            {bool bold = true, Color? color, Key? key, VoidCallback? onTap}) =>
        Expanded(
          child: GestureDetector(
            key: key,
            onTap: onTap,
            behavior: HitTestBehavior.opaque,
            child: Container(
              color: netTint,
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(txt,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        fontSize: fs,
                        fontWeight: bold ? FontWeight.w900 : FontWeight.w700,
                        color: color ?? (GlassColors.active(context) ? GlassColors.of(context).brandText : (GlassColors.active(context) ? GlassColors.of(context).brand900 : BrandColors.brandText)),
                        fontFeatures: const [FontFeature.tabularFigures()])),
              ),
            ),
          ),
        );

    /// نافذة «من أين جاء الصافي؟» — معادلةٌ بأرقام الصفّ المضغوط عليه.
    void explainNet(BuildContext ctx, String label, num revenue, num lab,
        num doctor, num clinic, num expenses, num analyses, num net) {
      Widget line(String t, String v, Color col, {bool bold = false}) =>
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(children: [
              Expanded(
                child: Text(t,
                    style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: bold ? FontWeight.w900 : FontWeight.w700,
                        color: bold ? GlassColors.of(context).brandText : GlassColors.of(context).mut)),
              ),
              Text(n(v),
                  style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w900,
                      color: col,
                      fontFeatures: const [FontFeature.tabularFigures()])),
            ]),
          );
      showDialog<void>(
        context: ctx,
        builder: (_) => AlertDialog(
          key: const Key('prof-pnl-net-help'),
          title: Text('صافي $label — من أين جاء؟',
              style: const TextStyle(
                  fontSize: 14.5, fontWeight: FontWeight.w900)),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            line('الإيراد المقبوض', '$revenue', (GlassColors.active(context) ? GlassColors.of(context).goldDark : BrandColors.goldText)),
            if (lab > 0) line('− قيمة المختبرات', '$lab', (GlassColors.active(context) ? GlassColors.of(context).red : BrandColors.redText)),
            if (lab > 0)
              line('= صافي بعد المختبرات', '${revenue - lab}',
                  (GlassColors.active(context) ? GlassColors.of(context).brand900 : BrandColors.brandText)),
            if (showDoctor) line('− حصة الطبيب', '$doctor', (GlassColors.active(context) ? GlassColors.of(context).green : BrandColors.greenText)),
            if (showDoctor)
              line('= حصة العيادة', '$clinic', (GlassColors.active(context) ? GlassColors.of(context).brand600 : BrandColors.brandText)),
            line('− المصروفات', '$expenses', (GlassColors.active(context) ? GlassColors.of(context).red : BrandColors.redText)),
            if (analyses > 0)
              line('+ إيرادات إضافية (للعيادة)', '$analyses',
                  (GlassColors.active(context) ? GlassColors.of(context).green : BrandColors.greenText)),
            const Divider(height: 14),
            line('صافي إيراد العيادة', '$net', (GlassColors.active(context) ? GlassColors.of(context).brand900 : BrandColors.brandText),
                bold: true),
          ]),
          actions: [
            TextButton(
              key: const Key('prof-pnl-net-help-ok'),
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('حسناً'),
            ),
          ],
        ),
      );
    }

    Widget row(MonthProfitRow m) {
      final pend = pendingMonths.contains(m.month);
      final muted = m.isEmpty || pend;
      final cur = m.month == nowM;
      Color? c(Color base) => muted ? GlassColors.of(context).mut2 : base;
      final net = showDoctor ? m.net : m.netOff;
      if (pend) {
        final metricCols = 1 +
            (showLab ? 2 : 0) +
            (showDoctor ? 2 : 0) +
            (full ? 1 : 0) +
            (showAnal ? 1 : 0);
        return Container(
          key: Key('prof-pnl-${m.month}'),
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: cur
              ? BoxDecoration(
                  color: GlassColors.of(context).gold.withValues(alpha: .10),
                  borderRadius: BorderRadius.circular(8),
                )
              : null,
          child: Row(children: [
            SizedBox(
              width: wMonth,
              child: Text(
                  dense ? arMonths[m.idx].substring(0, 4) : arMonths[m.idx],
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: fs - .5,
                      fontWeight: cur ? FontWeight.w900 : FontWeight.w800,
                      color: GlassColors.of(context).mut2)),
            ),
            Expanded(
              flex: metricCols,
              child: Semantics(
                label: '…',
                child: AppSkeletonGate(
                  isLoading: true,
                  hasData: false,
                  delay: kDefaultSkeletonDelay,
                  placeholderHeight: 28,
                  silentPlaceholder: Row(
                    children: [
                      for (var k = 0; k < metricCols; k++)
                        _numCell('…', color: GlassColors.of(context).mut2, fs: fs),
                    ],
                  ),
                  skeletonBuilder: (_) => const AppSkeleton(
                    variant: AppSkeletonVariant.tableRow,
                    height: 28,
                  ),
                  builder: (_) => const SizedBox.shrink(),
                ),
              ),
            ),
            Expanded(
              child: GestureDetector(
                key: Key('prof-pnl-net-${m.month}'),
                onTap: null,
                behavior: HitTestBehavior.opaque,
                child: Container(
                  color: netTint,
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Semantics(
                    label: '…',
                    child: AppSkeletonGate(
                      isLoading: true,
                      hasData: false,
                      delay: kDefaultSkeletonDelay,
                      placeholderHeight: 16,
                      silentPlaceholder: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          '…',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: fs,
                            fontWeight: FontWeight.w900,
                            color: GlassColors.of(context).mut2,
                          ),
                        ),
                      ),
                      skeletonBuilder: (_) => const Padding(
                        padding: EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        child: AppSkeleton(
                          variant: AppSkeletonVariant.textLine,
                          height: 11,
                        ),
                      ),
                      builder: (_) => const SizedBox.shrink(),
                    ),
                  ),
                ),
              ),
            ),
          ]),
        );
      }
      const dash = '—';
      return Container(
        key: Key('prof-pnl-${m.month}'),
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: cur
            ? BoxDecoration(
                color: GlassColors.of(context).gold.withValues(alpha: .10),
                borderRadius: BorderRadius.circular(8),
              )
            : null,
        child: Row(children: [
          SizedBox(
            width: wMonth,
            child: Text(
                dense ? arMonths[m.idx].substring(0, 4) : arMonths[m.idx],
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: fs - .5,
                    fontWeight: cur ? FontWeight.w900 : FontWeight.w800,
                    color:
                        muted ? GlassColors.of(context).mut2 : GlassColors.of(context).brandText)),
          ),
          // م190 — المختصر يعرض الإيراد **بعد المختبرات** تحت نفس الاسم
          // (طلب المالك): فالرقم الذي يراه الطبيب هو ما تقسّمه النِّسَب.
          _numCell(muted ? dash : n(full ? m.revenue : m.afterLab),
              color: c((GlassColors.active(context) ? GlassColors.of(context).goldDark : BrandColors.goldText)), fs: fs),
          if (showLab)
            _numCell(muted || m.lab == 0 ? dash : n(m.lab),
                color: c((GlassColors.active(context) ? GlassColors.of(context).red : BrandColors.redText)), fs: fs),
          if (showLab)
            _numCell(muted ? dash : n(m.afterLab),
                color: c((GlassColors.active(context) ? GlassColors.of(context).brandText : (GlassColors.active(context) ? GlassColors.of(context).brand900 : BrandColors.brandText))), fs: fs),
          if (showDoctor)
            _numCell(muted ? dash : n(m.doctor),
                color: c((GlassColors.active(context) ? GlassColors.of(context).green : BrandColors.greenText)), fs: fs),
          if (showDoctor)
            _numCell(muted ? dash : n(m.clinic),
                color: c((GlassColors.active(context) ? GlassColors.of(context).brandText : (GlassColors.active(context) ? GlassColors.of(context).brand600 : BrandColors.brandText))), fs: fs),
          // المصروفات: عمودٌ في الكامل، ومطويٌّ في المختصر داخل الصافي.
          if (full)
            _numCell(muted ? dash : n(m.expenses),
                color: c((GlassColors.active(context) ? GlassColors.of(context).red : BrandColors.redText)), fs: fs),
          if (showAnal)
            _numCell(muted || m.analyses == 0 ? dash : n(m.analyses),
                color: c((GlassColors.active(context) ? GlassColors.of(context).green : BrandColors.greenText)), fs: fs),
          // الصافي: مظلَّلٌ دائماً، وبالضغط تُشرح معادلته بأرقام الشهر.
          netCell(muted ? dash : n(net),
              key: Key('prof-pnl-net-${m.month}'),
              color: muted ? GlassColors.of(context).mut2 : null,
              onTap: muted
                  ? null
                  : () => explainNet(context, arMonths[m.idx], m.revenue,
                      m.lab, m.doctor, m.clinic, m.expenses, m.analyses, net)),
        ]),
      );
    }

    Widget headCellBlue(String t) => Expanded(
        child: Text(t,
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: _headStyleBlue(context)));

    final tableCard = Card(
      key: const Key('prof-pnl-table'),
      color: (GlassColors.active(context) ? GlassColors.of(context).surface.withValues(alpha: .90) : BrandColors.surface),
      surfaceTintColor: Colors.transparent,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 12, 10, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (showTitle) ...[
              Row(
                children: [
                  if (!full)
                    IconButton.filledTonal(
                      key: const Key('prof-pnl-expand'),
                      tooltip: 'عرض كل أعمدة الجدول',
                      icon: const Icon(Icons.open_in_full_rounded, size: 18),
                      style: IconButton.styleFrom(
                        foregroundColor: GlassColors.of(context).brandIcon,
                        backgroundColor: GlassColors.of(context).brandIcon.withValues(alpha: .09),
                        minimumSize: const Size.square(36),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      onPressed: () => showYearPnlFullSheet(context,
                          report: report, showDoctor: showDoctor),
                    ),
                  Expanded(
                    child: Text('الأرباح والخسائر — سنة ${report.year}',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w900,
                            color: GlassColors.of(context).brandText)),
                  ),
                  if (!full) const SizedBox(width: 36),
                ],
              ),
              const SizedBox(height: 6),
            ],
            Container(
              decoration: BoxDecoration(
                color: const Color(0xFF175B50),
                borderRadius: BorderRadius.circular(8),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
              child: Row(children: [
                SizedBox(
                    width: wMonth,
                    child: Text('الشهر', style: _headStyleBlue(context))),
                headCellBlue('الإيراد'),
                if (showLab) headCellBlue('المختبرات'),
                if (showLab) headCellBlue('بعد المختبرات'),
                if (showDoctor) headCellBlue('الطبيب'),
                if (showDoctor) headCellBlue('العيادة'),
                if (full) headCellBlue('المصروفات'),
                if (showAnal) headCellBlue('إضافية'),
                Expanded(
                  child: Container(
                    color: const Color(0xFF175B50).withValues(alpha: .65),
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Flexible(
                            child: Text(full ? 'صافي العيادة' : 'الصافي',
                                textAlign: TextAlign.center,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: _headStyleBlue(context)),
                          ),
                          // م190 — علامة التوضيح (طلب المالك): تشرح
                          // المعادلة بأرقام **السنة** هنا، وبأرقام الشهر
                          // عند الضغط على خليته.
                          InkWell(
                            key: const Key('prof-pnl-net-info'),
                            onTap: () => explainNet(
                                context,
                                'سنة ${report.year}',
                                report.revenue,
                                report.lab,
                                report.doctor,
                                report.clinic,
                                report.expenses,
                                report.analyses,
                                showDoctor ? report.net : report.netOff),
                            child: Padding(
                              padding: const EdgeInsets.only(right: 2),
                              child: Icon(Icons.info_outline_rounded,
                                  size: 13, color: Colors.white),
                            ),
                          ),
                        ]),
                  ),
                ),
              ]),
            ),
            const SizedBox(height: 6),
            for (var i = 0; i < report.months.length; i++) ...[
              if (i > 0) Divider(height: 1, color: GlassColors.of(context).line),
              row(report.months[i]),
            ],
            const SizedBox(height: 8),
            // صف إجمالي السنة — مميز كصف صافي الخزينة.
            Container(
              key: const Key('prof-pnl-total'),
              padding: const EdgeInsets.symmetric(horizontal: 8),
              decoration: BoxDecoration(
                color: (GlassColors.active(context) ? GlassColors.of(context).brandIcon.withValues(alpha: .08) : const Color.fromRGBO(46, 125, 90, .08)),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                    color: (GlassColors.active(context) ? GlassColors.of(context).brandIcon.withValues(alpha: .25) : const Color.fromRGBO(46, 125, 90, .25))),
              ),
              child: Row(children: [
                SizedBox(
                  width: wMonth,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Text('السنة',
                        style: TextStyle(
                            fontSize: fs - .5,
                            fontWeight: FontWeight.w900,
                            color: GlassColors.of(context).brandText)),
                  ),
                ),
                _numCell(n(full ? report.revenue : report.afterLab),
                    color: (GlassColors.active(context) ? GlassColors.of(context).goldDark : BrandColors.goldText), bold: true, fs: fs),
                if (showLab)
                  _numCell(n(report.lab),
                      color: (GlassColors.active(context) ? GlassColors.of(context).red : BrandColors.redText),
                      bold: true,
                      fs: fs,
                      key: const Key('prof-pnl-lab')),
                if (showLab)
                  _numCell(n(report.afterLab),
                      color: (GlassColors.active(context) ? GlassColors.of(context).brandText : (GlassColors.active(context) ? GlassColors.of(context).brand900 : BrandColors.brandText)),
                      bold: true,
                      fs: fs,
                      key: const Key('prof-pnl-after-lab')),
                if (showDoctor)
                  _numCell(n(report.doctor),
                      color: (GlassColors.active(context) ? GlassColors.of(context).green : BrandColors.greenText), bold: true, fs: fs),
                if (showDoctor)
                  _numCell(n(report.clinic),
                      color: (GlassColors.active(context) ? GlassColors.of(context).brandText : (GlassColors.active(context) ? GlassColors.of(context).brand600 : BrandColors.brandText)), bold: true, fs: fs),
                if (full)
                  _numCell(n(report.expenses),
                      color: (GlassColors.active(context) ? GlassColors.of(context).red : BrandColors.redText), bold: true, fs: fs),
                if (showAnal)
                  _numCell(n(report.analyses),
                      color: (GlassColors.active(context) ? GlassColors.of(context).green : BrandColors.greenText),
                      bold: true,
                      fs: fs,
                      key: const Key('prof-pnl-analyses')),
                netCell(n(showDoctor ? report.net : report.netOff)),
              ]),
            ),
          ],
        ),
      ),
    );
    return pendingMonths.isEmpty
        ? tableCard
        : AppSkeletonScope(child: tableCard);
  }
}

/// م190 — الجدول الكامل في ورقةٍ ملء الشاشة (الهاتف): كل أعمدة الكمبيوتر
/// بعرضٍ مريح ثابت مع **تمريرٍ أفقي** عادي — فالمعلومة كاملةٌ متى أرادها،
/// والأساس يبقى الجدول المختصر (طلب المالك).
Future<void> showYearPnlFullSheet(
  BuildContext context, {
  required YearReport report,
  required bool showDoctor,
}) {
  // عرضٌ ثابتٌ يتّسع لكل الأعمدة: الشهر + ثمانية أعمدة رقمية بحدٍّ مريح.
  final cols = 1 +
      (report.lab > 0 ? 2 : 0) +
      (showDoctor ? 2 : 0) +
      1 +
      (report.analyses > 0 ? 1 : 0) +
      1;
  final width = 60.0 + cols * 96.0;
  return showDialog<void>(
    context: context,
    builder: (ctx) => Dialog(
      key: const Key('prof-pnl-full-sheet'),
      insetPadding: const EdgeInsets.all(10),
      backgroundColor: GlassColors.of(context).surface,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 6, 0),
          child: Row(children: [
            Expanded(
              child: Text('الجدول الكامل — سنة ${report.year}',
                  style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w900,
                      color: GlassColors.of(context).brandText)),
            ),
            IconButton(
              key: const Key('prof-pnl-full-close'),
              icon: const Icon(Icons.close_rounded, size: 20),
              onPressed: () => Navigator.of(ctx).pop(),
            ),
          ]),
        ),
        Flexible(
          child: SingleChildScrollView(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: SizedBox(
                width: width,
                child: YearPnlTable(
                    report: report,
                    dense: true,
                    showDoctor: showDoctor,
                    showTitle: false),
              ),
            ),
          ),
        ),
      ]),
    ),
  );
}

/// م178 — بيانات مؤشر سنوي واحد.
class YearKpi {
  const YearKpi(this.label, this.value, this.color, {this.keyId, this.yoy});

  final String label;
  final String value;
  final Color color;
  final String? keyId;

  /// نسبة التغير عن السنة السابقة (null = لا أساس).
  final num? yoy;
}

/// م178 — بطاقات مؤشرات السنة: شبكة عمودين هاتفياً وشريط أفقي كمبيوترياً.
class YearKpiCards extends StatelessWidget {
  const YearKpiCards({super.key, required this.items, this.wide = false});

  final List<YearKpi> items;
  final bool wide;

  @override
  Widget build(BuildContext context) {
    Widget card(YearKpi k) => Container(
          padding:
              const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: (GlassColors.active(context) ? GlassColors.of(context).surface.withValues(alpha: .90) : BrandColors.surface),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: GlassColors.of(context).line),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(k.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style:
                          TextStyle(fontSize: 10.5, color: GlassColors.of(context).mut2))
                  .withFullTextOnTap(context, k.label),
              const SizedBox(height: 3),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(k.value,
                    key: k.keyId == null ? null : Key(k.keyId!),
                    style: TextStyle(
                        fontSize: wide ? 17 : 15,
                        fontWeight: FontWeight.w900,
                        color: k.color,
                        fontFeatures: const [
                          FontFeature.tabularFigures()
                        ])),
              ),
              if (k.yoy != null) ...[
                const SizedBox(height: 3),
                Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(
                      k.yoy! >= 0
                          ? Icons.trending_up_rounded
                          : Icons.trending_down_rounded,
                      size: 12,
                      color: k.yoy! >= 0
                          ? (GlassColors.active(context) ? GlassColors.of(context).green : BrandColors.greenText)
                          : (GlassColors.active(context) ? GlassColors.of(context).red : BrandColors.redText)),
                  const SizedBox(width: 3),
                  Text(
                      '${k.yoy! >= 0 ? '+' : ''}${k.yoy!.toStringAsFixed(1)}٪ عن السابقة',
                      style: TextStyle(
                          fontSize: 9.5,
                          fontWeight: FontWeight.w700,
                          color: k.yoy! >= 0
                              ? (GlassColors.active(context) ? GlassColors.of(context).green : BrandColors.greenText)
                              : (GlassColors.active(context) ? GlassColors.of(context).red : BrandColors.redText))),
                ]),
              ],
            ],
          ),
        );

    if (wide) {
      return Row(children: [
        for (var i = 0; i < items.length; i++) ...[
          if (i > 0) const SizedBox(width: 8),
          Expanded(child: card(items[i])),
        ],
      ]);
    }
    // هاتف: شبكة عمودين متساوية الارتفاع لكل صف (IntrinsicHeight تمنح
    // الصف ارتفاعاً محدوداً كي يعمل stretch داخل عمود غير محدود).
    return Column(children: [
      for (var i = 0; i < items.length; i += 2) ...[
        if (i > 0) const SizedBox(height: 8),
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: card(items[i])),
              if (i + 1 < items.length)...[
                const SizedBox(width: 8),
                Expanded(child: card(items[i + 1])),
              ],
            ],
          ),
        ),
      ],
    ]);
  }
}
