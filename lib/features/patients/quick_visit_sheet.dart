/// نافذة «الزيارة السريعة» (م58) — اقتراح المالك: دائرة عائمة خاصة بكل
/// مريض تفتح ورقة سفلية مختزلة بدل التحويل للشاشة الرئيسية.
///
/// المحتوى: المعالجة (سعرها يُملأ تلقائياً من الإعدادات — سلوك م55
/// نفسه ويبقى حراً للتعديل)، القيمة، التاريخ (اليوم افتراضاً)، طريقة
/// الدفع، ومفتاح «دين» مضغوط يُظهر الدفعة الأولى. المحذوف عمداً: الاسم
/// والهاتف والمعلومات الطبية والأسنان والمخبر — تُثبَّت هوية المريض
/// وعيادته من السياق، ورابط «الخيارات الكاملة» يفتح مسار الرئيسية
/// القديم (المسودة + القفزة) للحالات الأوسع (متابعة/ملاحظات/أسنان).
/// م59 — التركيبات مدعومة داخل النافذة بقسم مضغوط: النوع يملأ سعر
/// الوحدة، وقيمة المخبر تُحسب تلقائياً (وحدات × سعر) وتبقى حرة.
///
/// الحفظ بمسار saveNewRecord الموحد نفسه — فتعمل تلقائياً: خصم مرحلة
/// خطة العلاج، إنشاء الدين وقيود الخزينة، ولقطة النسب، والمزامنة
/// الفورية (upsertLocal يختم dirty ويركل المحرك).
library;

import '../../core/widgets/money_input.dart';
import '../../core/money.dart' show formatEditableAmount;
import '../../core/theme/phone_glass_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/locked_services.dart'
    show
        isDocumentationOnly,
        kVariablePriceServices,
        visibleServices;
import '../../core/utils/js_compat.dart';
import '../desktop/desktop_gate.dart' show isDesktopUi;
import '../desktop/widgets/desktop_dialogs.dart' show showDesktopDialog;
import '../finance/finance_screen.dart' show financeRevProvider;
import '../records/add_record_screen.dart'
    show labTypesFor, labsList, teethCount, visitSelectionRow;
import '../records/day_close_store.dart' show confirmClosedDayWrite;
import '../records/income_day_dialog.dart' show askIncomeDay;
import '../records/mini_calculator.dart' show showMiniCalculator;
import '../records/analysis_actions.dart' show passTriGate, triRepeatCheck;
import '../records/record_saver.dart'
    show SaveRecordInput, SaveRecordResult, isProsthetic, saveNewRecord, triAnalysisFor;
import '../records/tooth_report_dialog.dart' show showToothReportDialog;
import '../settings/analyses3.dart' show triAnalysesEnabled, triAnalysesPrice;
import 'patients_tab.dart' show patientsRevProvider;
import '../staff/staff_session.dart' show currentStaffProvider;
import '../staff/staff_gate.dart' show gateStaff;
import '../../core/widgets/app_toast.dart' show showAppToast;
import '../../core/device/hardware_id.dart' show HardwareId;
import 'file_code_field.dart'
    show FileCodeBox, applyFileCodeAfterSave, suggestedFileCode, nextFreeFileCode;
import '../../core/widgets/locked_field.dart' show LockedField;

/// يفتح ورقة الزيارة السريعة لمريض معلوم الهوية والعيادة.
/// [onFullOptions] — مسار «الخيارات الكاملة»: يُستدعى بعد إغلاق الورقة
/// (المسودة + القفزة للرئيسية كما كان).
Future<void> showQuickVisitSheet(
  BuildContext context, {
  required String name,
  required String clinic,
  String phone = '',
  String patientId = '',
  required VoidCallback onFullOptions,
  // م356 — تاريخُ الإدخال الافتراضي (اليومُ المفتوحُ في دفتر اليوم)؛ null = اليوم.
  String? initialDate,
}) {
  // نسخة الكمبيوتر: نفس ورقة الزيارة السريعة داخل حوار مركزي بدل
  // الورقة السفلية — مسار الهاتف أدناه لا يتغير بحرف.
  if (isDesktopUi(context)) {
    return showDesktopDialog<void>(
      context,
      title: 'زيارة سريعة — $name',
      width: 520,
      builder: (_) => SingleChildScrollView(
        child: _QuickVisitSheet(
          name: name,
          clinic: clinic,
          phone: phone,
          patientId: patientId,
          onFullOptions: onFullOptions,
          initialDate: initialDate,
        ),
      ),
    );
  }
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => Padding(
      // رفع الورقة فوق لوحة المفاتيح.
      padding:
          EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
      child: _QuickVisitSheet(
        name: name,
        clinic: clinic,
        phone: phone,
        patientId: patientId,
        onFullOptions: onFullOptions,
        initialDate: initialDate,
      ),
    ),
  );
}

class _QuickVisitSheet extends ConsumerStatefulWidget {
  const _QuickVisitSheet({
    required this.name,
    required this.clinic,
    required this.phone,
    required this.patientId,
    required this.onFullOptions,
    this.initialDate,
  });

  final String name;
  final String clinic;
  final String phone;
  final String patientId;
  final VoidCallback onFullOptions;
  final String? initialDate;

  @override
  ConsumerState<_QuickVisitSheet> createState() =>
      _QuickVisitSheetState();
}

class _QuickVisitSheetState extends ConsumerState<_QuickVisitSheet> {
  String service = '';
  String payment = '';
  // م356 — اليومُ المفتوحُ في دفتر اليوم إن مُرِّر، وإلا اليومُ الحقيقي.
  late String date = widget.initialDate ?? getCurrentDate();
  bool isDebt = false;
  final amountCtl = TextEditingController();
  final firstPayCtl = TextEditingController();

  // ── م390 — رقمُ الملفّ يُرى ويُعدَّل قبل الحفظ (نفسُ وحدةِ نموذج الإضافة
  //  حرفياً، فلا يفترق سلوكُ المسلكين بعد أوّلِ تعديل) ──
  final fileCodeCtl = TextEditingController();
  bool fileCodeEdited = false;
  String selectedPatientId = '';
  String _originalFileCode = '';
  String? _identityError;

  // ── نظام «التحاليل الثلاثية» — تحليلٌ واحدٌ ثابتُ الاسم والسعر (معزول مالياً) ──
  bool hasAnalysis = false;
  String analysisPay = 'كاش';

  // معلومات مختصرة (قرار المالك): ملاحظة تلتصق بصف هذه الزيارة/الدفعة
  // حصراً (record.notes) — معزولة عن أي مريض أو عيادة أخرى بنيوياً.
  final quickNoteCtl = TextEditingController();

  // م59 — التركيبات داخل النافذة (كانت محوّلة للخيارات الكاملة):
  // النوع يملأ سعر الوحدة، وقيمة المخبر = وحدات × سعر (توأم
  // onProsTypeChange/onUnitsOrPriceChange في الرئيسية حرفياً).
  String prosType = '';
  String labName = '';
  final prosUnitsCtl = TextEditingController(text: '1');
  final prosUnitPriceCtl = TextEditingController();
  final labValueCtl = TextEditingController();

  // م60 — تحديد الأسنان: يفتح محدد الأسنان الموجود ويحفظ في report.
  List<Map<String, Object?>> reportEntries = [];
  Map<String, Object?> reportMeta = {};

  // م237 — رسالةُ الحجب القاطع لقاعدة تكرار التحليل، أو null للمسموح
  // وللتحذير. تُحسب **مرةً واحدةً عند الفتح** لا في `build`:
  //   • هويةُ المريض ثابتةٌ طولَ عمر الورقة، ولا مسارَ داخلها يُضيف له
  //     تحليلاً، فلا شيءَ يُبطلها قبل الإغلاق.
  //   • و`triRepeatGateFor` تُنادي `getAll()` — فوضعُها في `build` مسحٌ
  //     كاملٌ لكلِّ إعادةِ بناء، ونقضٌ صريحٌ لقاعدة الأداء الأولى (§17-١).
  //     مسحةٌ واحدةٌ عند الفتح هي نفسُ ما يفعله مسارُ الحفظ أصلاً.
  String? triBlockedMsg;

  @override
  void initState() {
    super.initState();
    final db = ref.read(localDbProvider);
    final owner = db.getOwnerUid();
    final epoch = ref.read(accountEpochProvider);
    final staff = ref.read(currentStaffProvider);
    _active = () => mounted &&
        epoch == ref.read(accountEpochProvider) &&
        identical(db, ref.read(localDbProvider)) &&
        owner == db.getOwnerUid() &&
        identical(staff, ref.read(currentStaffProvider));
    // م390 — المرشَّحُ أو رقمُه القائم، بعد أوّل إطار (يحتاج ref).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_active()) return;
      try {
        final repos = ref.read(reposProvider);
        final row = visitSelectionRow(repos,
            name: widget.name, phone: widget.phone, originalId: widget.patientId);
        selectedPatientId = '${row?['id'] ?? ''}';
        _originalFileCode = '${row?['file_code'] ?? ''}'.trim();
        setState(() {
          if (!fileCodeEdited) {
            fileCodeCtl.text = _originalFileCode.isNotEmpty
                ? _originalFileCode
                : nextFreeFileCode(repos, fingerprint: HardwareId.raw ?? '');
          }
        });
      } on ArgumentError catch (e) {
        _identityError = '${e.message}';
        _snack(_identityError!);
      }
    });
    final cfg = ref.read(appConfigProvider);
    // م236 — الافتراضُ من القائمة الفعّالة (المرتدَّة عند الفراغ)، فلا
    // يبقى `payment` نصاً فارغاً حين تخلو الإعدادات.
    payment = _payments(cfg).first;
    // م237 — لا تُحسب البوّابةُ إلا حين تكون الميزةُ فعّالةً بسعرٍ موجب
    // (نفسُ شرطِ الكتابة في `_save`) — وإلا فالعلامةُ لا تظهر أصلاً.
    if (triAnalysesEnabled(cfg) && triAnalysesPrice(cfg) > 0) {
      triBlockedMsg = triRepeatCheck(
        ref,
        patientName: widget.name,
        clinic: widget.clinic,
        phone: widget.phone,
      );
    }
  }

  @override
  void dispose() {
    fileCodeCtl.dispose();
    amountCtl.dispose();
    firstPayCtl.dispose();
    quickNoteCtl.dispose();
    prosUnitsCtl.dispose();
    prosUnitPriceCtl.dispose();
    labValueCtl.dispose();
    super.dispose();
  }

  /// قيمة المخبر = وحدات × سعر الوحدة (وحدات 0 تُعامل 1 — سلوك الأصل).
  void _recomputeLabValue() {
    final units = jsNumOr0(prosUnitsCtl.text);
    final price = jsNumOr0(prosUnitPriceCtl.text);
    labValueCtl.text =
        formatEditableAmount((units == 0 ? 1 : units) * price);
    setState(() {});
  }

  /// م60 — فتح محدّد الأسنان الموجود (وضع teethOnly) وحفظ نتيجته.
  Future<void> _openTeeth() async {
    final result = await showToothReportDialog(
      context,
      entries: reportEntries,
      meta: reportMeta,
      teethOnly: true,
      patientName: widget.name,
      patientPhone: widget.phone,
      notation: ref.read(notationSystemProvider),
    );
    if (!mounted) return;
    setState(() {
      if (result == null) {
        reportEntries = [];
        reportMeta = {};
      } else {
        reportEntries = result.entries;
        reportMeta = result.meta;
      }
    });
  }

  /// م60 — آلة حاسبة صغيرة: الناتج يُدرج في حقل القيمة (د.ل).
  Future<void> _openCalculator() async {
    final result = await showMiniCalculator(context);
    if (result != null && mounted) {
      setState(() => amountCtl.text = result == result.roundToDouble()
          ? result.toStringAsFixed(0)
          : '$result');
    }
  }

  List<String> _list(Map<String, Object?> cfg, String key) =>
      cfg[key] is List
          ? [for (final e in cfg[key] as List) '$e']
          : const [];

  // م236 — طرقُ الدفع الفعّالة: ارتدادٌ افتراضيٌّ حين تكون القائمةُ غائبةً
  // أو فارغة — **توأمُ الشاشة الكاملة حرفياً** (add_record_screen: نفسُ
  // الثابتِ ونفسُ الترتيب). كانت الورقةُ السريعةُ **تُخفي الحقلَ** بدلَ
  // الارتداد فيُحفظ السجلُّ بلا طريقةِ دفعٍ أصلاً — بلاغ المالك
  // 2026-08-28. ولا يُصلَح بالبذر في الإعدادات: الحسابُ القائم قد لا
  // يمرّ بمعالجِ التهيئة (م143) مرةً أخرى أبداً.
  static const List<String> _payFallback = <String>['كاش', 'تحويل'];

  List<String> _payments(Map<String, Object?> cfg) {
    final fromCfg = _list(cfg, 'payments');
    return fromCfg.isEmpty ? _payFallback : fromCfg;
  }

  void _snack(String msg) =>
      showAppToast(context, msg, duration: const Duration(milliseconds: 1600));

  late final bool Function() _active;
  bool _saving = false, _committed = false;

  Future<void> _save() async {
    if (_saving || _committed || !_active()) return;
    setState(() => _saving = true);
    try {
      await _submit();
    } finally {
      if (mounted && !_committed) setState(() => _saving = false);
    }
  }

  Future<void> _submit() async {
    // م127 — بوابة دفاعية مركزية (كل المنادين محكومون أصلاً).
    if (!gateStaff(context, 'records.add')) return;
    if (!checkMoneyInput(context, [
      amountCtl.text,
      if (isDebt) firstPayCtl.text,
      if (isProsthetic(service)) ...[labValueCtl.text, prosUnitPriceCtl.text],
    ])) {
      return;
    }
    final amount = jsNumOr0(amountCtl.text);
    if (service.isEmpty) {
      _snack('اختر المعالجة');
      return;
    }
    // م254 — «مراجعة» قيمتُها صفرٌ بالتصميم فتُستثنى من هذا الحارس،
    // وإلا تعذّر حفظُها إطلاقاً (العِلَّةُ القاطعةُ في م253).
    if (amount <= 0 && !isDocumentationOnly(service)) {
      _snack('أدخل قيمة الزيارة');
      return;
    }
    final firstPay = jsNumOr0(firstPayCtl.text);
    if (isDebt && firstPay > amount) {
      _snack('الدفعة الأولى أكبر من القيمة');
      return;
    }
    // م152 — قاعدة تكرار التحليل: علامة «التحاليل الثلاثية» مؤشرة والمريض
    // محجوب (لم تمضِ المدة منذ آخر تحليل) ⇒ يتوقف الحفظ **كله** برسالة
    // الخطأ حتى تُزال العلامة — توأم بوابة «زيارة جديدة» حرفياً (كانت
    // الورقة السريعة بلا بوابةٍ أصلاً — بلاغ المالك 2026-08-10).
    {
      final cfg = ref.read(appConfigProvider);
      final wouldWriteAnalysis = hasAnalysis &&
          triAnalysesEnabled(cfg) &&
          triAnalysesPrice(cfg) > 0;
      if (wouldWriteAnalysis) {
        // م187 — البوابة بدرجتيها (حجب للهوية المؤكَّدة، وتحذير قابل
        // للتجاوز للاسم المجرَّد) بنطاق المركز كله.
        if (!await passTriGate(
          context,
          ref,
          patientName: widget.name,
          clinic: widget.clinic,
          phone: widget.phone,
        )) {
          return;
        }
      }
    }
    if (!mounted || !_active()) return;
    // م101 — تاريخ غير اليوم: أين يُحسب الإيراد؟ (الإلغاء = لا حفظ).
    final incomeDay = await askIncomeDay(context, date);
    if (incomeDay == null || !mounted || !_active()) return;
    // م104 — يوم الاحتساب مقفول؟ تنبيه ومتابعة بالتأكيد فقط.
    if (!await confirmClosedDayWrite(
        context, ref.read(reposProvider).settings, incomeDay)) {
      return;
    }
    if (!mounted || !_active()) return;
    if (ref.read(initialDataPendingProvider) ||
        !gateStaff(context, 'records.add') ||
        ModalRoute.of(context)?.isCurrent == false) {
      return;
    }
    final ip = isProsthetic(service);
    late SaveRecordResult result;
    try {
      final repos = ref.read(reposProvider);
      final cfg = ref.read(appConfigProvider);
      if (_identityError != null) throw ArgumentError(_identityError);
      if (selectedPatientId.isEmpty) {
        final row = visitSelectionRow(repos, name: widget.name,
            phone: widget.phone, originalId: widget.patientId);
        selectedPatientId = '${row?['id'] ?? ''}';
      }
      // Fixed identity: retain its opening code as evidence, not a fresh
      // candidate. Only an initially uncoded identity needs a final refresh.
      if (!fileCodeEdited && _originalFileCode.isEmpty) {
        fileCodeCtl.text = selectedPatientId.isNotEmpty
            ? nextFreeFileCode(repos, fingerprint: HardwareId.raw ?? '')
            : suggestedFileCode(repos,
                name: widget.name,
                phone: widget.phone,
                fingerprint: HardwareId.raw ?? '');
      }
      result = saveNewRecord(
        repos,
        cfg,
        SaveRecordInput(
          selectedPatientId: selectedPatientId,
          expectedFileCode: fileCodeCtl.text,
          fileCodeEdited: fileCodeEdited,
          name: widget.name,
          date: date,
          incomeDate: incomeDay,
          amount: amount.toDouble(),
          clinic: widget.clinic,
          service: service,
          payment: payment,
          isDebt: isDebt,
          firstPay: isDebt ? firstPay.toDouble() : 0,
          phone: widget.phone,
          // معلومات مختصرة — تُحفظ على صف السجل (وتظهر بعمود المكتب).
          notes: quickNoteCtl.text.trim(),
          // م59 — حقول التركيبة (فرع ip الحرفي في saveNewRecord).
          labValue: ip ? jsNumOr0(labValueCtl.text) : 0,
          prosType: ip ? prosType : '',
          prosUnits: ip
              ? (jsNumOr0(prosUnitsCtl.text) == 0
                  ? 1
                  : jsNumOr0(prosUnitsCtl.text).toInt())
              : 1,
          prosUnitPrice: ip ? jsNumOr0(prosUnitPriceCtl.text) : 0,
          labName: ip ? labName : '',
          // م60 — تقرير الأسنان (نفس شكل add_record).
          report: reportEntries.isNotEmpty
              ? {'entries': reportEntries, 'meta': reportMeta}
              : null,
          // نظام «التحاليل الثلاثية» — الورقة السريعة إنشاءٌ صرف دائماً.
          analysis: triAnalysisFor(
            creating: true,
            checked: hasAnalysis,
            cfg: cfg,
            payment: analysisPay,
          ),
        ),
      );
    } catch (e) {
      _snack(e is ArgumentError ? '${e.message}' : 'تعذّر الحفظ');
      return;
    }
    // The visit is durable even if the optional file code fails.
    _committed = true;
    var message = result.followUpWarning;
    try {
      final codeOut = applyFileCodeAfterSave(
        ref.read(reposProvider),
        name: widget.name,
        phone: widget.phone,
        patientId: result.patientId,
        typed: fileCodeCtl.text,
        edited: fileCodeEdited,
        fingerprint: HardwareId.raw ?? '',
      );
      if (codeOut.message.isNotEmpty) message = codeOut.message;
    } catch (_) {
      message = 'تم حفظ الزيارة. راجع رقم الملف قبل إضافة زيارة أخرى.';
    }
    // نبضات الإسقاط: الملف والقوائم والمالية تتحدث فوراً.
    ref.read(patientsRevProvider.notifier).state++;
    ref.read(financeRevProvider.notifier).state++;
    Navigator.of(context).pop();
    final base = isDebt ? 'أُضيفت الزيارة وسُجل الدين' : 'تمت إضافة الزيارة';
    // لا تُغيَّر الرسالةُ حين لا شيءَ يُقال (انظر التعليقَ في نموذج الإضافة).
    _snack(message.isNotEmpty ? message : base);
  }

  /// حقل التاريخ (منتقٍ) — مشترك بين التخطيطات.
  Widget _dateField() => InkWell(
        key: const Key('qv-date'),
        borderRadius: BorderRadius.circular(12),
        onTap: () async {
          final picked = await showDatePicker(
            context: context,
            initialDate: DateTime.parse(date),
            firstDate: DateTime(2020),
            lastDate: DateTime.now().add(const Duration(days: 365)),
          );
          if (picked != null) {
            setState(() => date =
                '${picked.year.toString().padLeft(4, '0')}-'
                '${picked.month.toString().padLeft(2, '0')}-'
                '${picked.day.toString().padLeft(2, '0')}');
          }
        },
        child: InputDecorator(
          decoration:
              const InputDecoration(labelText: 'التاريخ', isDense: true),
          child: Row(children: [
            Icon(Icons.event_rounded,
                size: 14, color: GlassColors.of(context).brandIcon),
            const SizedBox(width: 6),
            Flexible(
              child: Text(date,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12)),
            ),
          ]),
        ),
      );

  /// طريقة الدفع كقائمة منسدلة (تتسع لصف مشترك مع القيمة).
  Widget _payDropdown(List<String> payments) =>
      DropdownButtonFormField<String>(
        isDense: !GlassColors.active(context),
        key: const Key('qv-pay'),
        isExpanded: true,
        initialValue:
            payments.contains(payment) ? payment : null,
        decoration:
            const InputDecoration(labelText: 'طريقة الدفع', isDense: true),
        items: [
          for (final p in payments)
            DropdownMenuItem(
                value: p,
                child: Text(p, style: const TextStyle(fontSize: 12.5))),
        ],
        onChanged: (v) => setState(() => payment = v ?? ''),
      );

  /// زر تحديد الأسنان — يعرض العدد المحدد ويفتح المحدّد (م60).
  Widget _teethButton() {
    final count = teethCount(reportEntries);
    return InkWell(
      key: const Key('qv-teeth'),
      borderRadius: BorderRadius.circular(12),
      onTap: _openTeeth,
      child: InputDecorator(
        decoration:
            const InputDecoration(labelText: 'تحديد الأسنان', isDense: true),
        child: Row(children: [
          Icon(Icons.grid_view_rounded,
              size: 14, color: GlassColors.of(context).brandIcon),
          const SizedBox(width: 6),
          Text(count > 0 ? '$count سن' : 'اختيار',
              style: TextStyle(
                  fontSize: 12.5,
                  fontWeight:
                      count > 0 ? FontWeight.w700 : FontWeight.w400,
                  color: count > 0
                      ? GlassColors.of(context).brandText
                      : GlassColors.of(context).mut2)),
        ]),
      ),
    );
  }

  /// نظام «التحاليل الثلاثية» — منطقة مبسّطة: قائمة طريقة الدفع فقط.
  /// الاسم والسعر ثابتان من الإعدادات — لا قائمة أسماء ولا حقل سعر.
  Widget _analysisSection() {
    return Container(
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: GlassColors.of(context).surface2,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: (GlassColors.active(context) ? GlassColors.of(context).brandIcon : GlassColors.of(context).green).withValues(alpha: .35)),
      ),
      child: DropdownButtonFormField<String>(
        isDense: !GlassColors.active(context),
        isExpanded: true,
        key: const Key('qv-analysis-pay'),
        initialValue: analysisPay,
        decoration: const InputDecoration(
            labelText: 'طريقة دفع التحاليل الثلاثية', isDense: true),
        items: const [
          DropdownMenuItem(value: 'كاش', child: Text('كاش')),
          DropdownMenuItem(value: 'تحويل', child: Text('تحويل')),
        ],
        onChanged: (v) => setState(() => analysisPay = v ?? 'كاش'),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cfg = ref.watch(appConfigProvider);
    // م59 — كل المعالجات بما فيها التركيبات (قسمها المضغوط أدناه).
    // م253 — بلا المخفيّة: الإخفاءُ يمسّ **قائمةَ الاختيار** وحدَها،
    // والسجلاتُ القديمةُ تبقى ظاهرةً بمسمّاها في كلِّ مكان.
    final services = visibleServices(cfg);
    final payments = _payments(cfg); // م236 — مرتدَّةٌ لا تفرغ أبداً
    // م253 — سجلُّ توثيقٍ («مراجعة»): صفرٌ دائمٌ ⇒ لا قيمةَ تُحرَّر ولا
    // طريقةَ دفعٍ ولا دَينَ ولا دفعةً أولى. وتحديدُ الأسنان **يبقى**
    // (قرارُ المالك: مفيدٌ لتوثيق ما رُوجع).
    final isDoc = isDocumentationOnly(service);
    final cur = '${jsOr(cfg['currency'], 'د.ل')}';
    final prices = cfg['servicePrices'];
    // م162 — أنواع المختبر المختار وحده (لكل معمل تركيباته وأسعاره).
    final labTypes = labTypesFor(cfg, labName);
    final labs = labsList(cfg);
    final showPros = isProsthetic(service);

    // Material جذراً (لا Container): ListTile يرسم حبره على أقرب
    // Material — صندوق ملون بينهما يخفيه ويرمي تأكيداً في الاختبارات.
    return Material(
      color: GlassColors.of(context).surface,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius:
            const BorderRadius.vertical(top: Radius.circular(22)),
        side: BorderSide(color: (GlassColors.active(context) ? GlassColors.of(context).gold.withValues(alpha: .25) : const Color.fromRGBO(201, 162, 75, .25))),
      ),
      child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // مقبض الورقة.
            Center(
              child: Container(
                width: 38,
                height: 4,
                margin: const EdgeInsets.only(bottom: 10),
                decoration: BoxDecoration(
                  color: GlassColors.of(context).line,
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
            ),
            // العنوان: هوية المريض تُعرض ولا تُحرر — والحاسبة في الزاوية
            // اليسرى (م60).
            Row(children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'زيارة جديدة — ${widget.name}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                        color: GlassColors.of(context).brandText,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(widget.clinic,
                        style: TextStyle(
                            fontSize: 10.5, color: GlassColors.of(context).mut2)),
                  ],
                ),
              ),
              // م392 — رقمُ الملفّ في **الترويسة** كما في نموذج الإضافة
              //  تماماً (طلبُ المالك)، بلا سطرِ الشرح، وبهامشٍ من الطرفين.
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: FileCodeBox(
                  controller: fileCodeCtl,
                  fieldKey: const Key('qv-file-code'),
                  compact: true,
                  onChanged: (_) => fileCodeEdited = true,
                ),
              ),
              // أيقونة الآلة الحاسبة (الزاوية اليسرى).
              Material(
                color: const Color.fromRGBO(201, 162, 75, .1),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: BorderSide(
                      color: (GlassColors.active(context) ? GlassColors.of(context).gold.withValues(alpha: .3) : const Color.fromRGBO(201, 162, 75, .3))),
                ),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  key: const Key('qv-calc'),
                  onTap: _openCalculator,
                  child: SizedBox(
                    width: 40,
                    height: 40,
                    child: Icon(Icons.calculate_rounded,
                        size: 20, color: GlassColors.of(context).goldDark),
                  ),
                ),
              ),
            ]),
            const SizedBox(height: 14),

            // ── صف 1: المعالجة | التاريخ ──
            Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
              Expanded(
                child: DropdownButtonFormField<String>(
                  isDense: !GlassColors.active(context),
                  key: const Key('qv-service'),
                  isExpanded: true,
                  initialValue: service.isEmpty ? null : service,
                  decoration: const InputDecoration(
                    labelText: 'المعالجة',
                    isDense: true,
                  ),
                  items: [
                    for (final s in services)
                      DropdownMenuItem(
                          value: s,
                          child: Text(s,
                              style: const TextStyle(fontSize: 12.5))),
                  ],
                  onChanged: (v) => setState(() {
                    service = v ?? '';
                    // م253 — معالجةُ التوثيق («مراجعة»): صفرٌ مقفولٌ فوراً.
                    //
                    // 🔴 والتصفيرُ لا يُختصر بإخفاء الحقول: لو كان المستخدمُ
                    // فعّل «تسجيل كدين» ثم بدّل النوعَ إلى مراجعة، فإخفاءُ
                    // الحقلِ **لا يمسح قيمتَه** ⇒ يُنشأ **دَينٌ بصفر** في
                    // الخزينة. فتُصفَّر الحالةُ صراحةً هنا.
                    if (isDocumentationOnly(service)) {
                      amountCtl.text = '0';
                      isDebt = false;
                      firstPayCtl.text = '';
                      return;
                    }
                    // م181 — تركيبات سعرها متغيّر: لا ملء تلقائي.
                    final p0 = kVariablePriceServices.contains(service)
                        ? null
                        : (prices is Map ? prices[service] : null);
                    if (jsNumOr0(p0) > 0) {
                      amountCtl.text = formatEditableAmount(jsNumOr0(p0));
                    }
                  }),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(child: _dateField()),
            ]),
            const SizedBox(height: 10),

            // ── م59: قسم التركيبة (صفان يظهران لمعالجات التركيبات) ──
            if (showPros) ...[
              // صف 2: المخبر | نوع التركيبة
              Row(children: [
                Expanded(
                  child: labs.isEmpty
                      ? const SizedBox.shrink()
                      : DropdownButtonFormField<String>(
                        isDense: !GlassColors.active(context),
                          key: const Key('qv-lab'),
                          isExpanded: true,
                          initialValue:
                              labName.isEmpty ? null : labName,
                          decoration: const InputDecoration(
                            labelText: 'المخبر (اختياري)',
                            isDense: true,
                          ),
                          items: [
                            for (final l in labs)
                              DropdownMenuItem(
                                  value: l,
                                  child: Text(l,
                                      style: const TextStyle(
                                          fontSize: 12.5))),
                          ],
                          onChanged: (v) =>
                              setState(() {
                            labName = v ?? '';
                            // م162 — النوع ليس من أنواع المختبر الجديد
                            // ⇒ يُفرَّغ ليُختار من قائمته.
                            final ts = labTypesFor(
                                ref.read(appConfigProvider), labName);
                            if (prosType.isNotEmpty &&
                                !ts.any((t) => '${t['name']}' == prosType)) {
                              prosType = '';
                            }
                          }),
                        ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: DropdownButtonFormField<String>(
                    isDense: !GlassColors.active(context),
                    key: const Key('qv-prostype'),
                    isExpanded: true,
                    initialValue: prosType.isEmpty ? null : prosType,
                    decoration: const InputDecoration(
                      labelText: 'نوع التركيبة',
                      isDense: true,
                    ),
                    items: [
                      for (final t in labTypes)
                        DropdownMenuItem(
                            value: '${t['name']}',
                            child: Text('${t['name']}',
                                style: const TextStyle(fontSize: 12.5))),
                    ],
                    onChanged: (v) {
                      prosType = v ?? '';
                      for (final t in labTypes) {
                        if ('${t['name']}' == prosType &&
                            jsTruthy(t['defaultPrice'])) {
                          prosUnitPriceCtl.text = formatEditableAmount(jsNumOr0(t['defaultPrice']));
                          break;
                        }
                      }
                      _recomputeLabValue();
                    },
                  ),
                ),
              ]),
              const SizedBox(height: 10),
              // صف 3 (م61): **العدد** أولاً ثم السعر ثم إجمالي المخبر.
              Row(children: [
                Expanded(
                  child: TextField(
                    key: const Key('qv-units'),
                    controller: prosUnitsCtl,
                    keyboardType: TextInputType.number,
                    style: const TextStyle(fontSize: 12.5),
                    decoration: const InputDecoration(
                        labelText: 'العدد', isDense: true),
                    onChanged: (_) => _recomputeLabValue(),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: TextField(
                    key: const Key('qv-unitprice'),
                    controller: prosUnitPriceCtl,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    style: const TextStyle(fontSize: 12.5),
                    decoration: const InputDecoration(
                        labelText: 'السعر', isDense: true),
                    onChanged: (_) => _recomputeLabValue(),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: TextField(
                    key: const Key('qv-labvalue'),
                    controller: labValueCtl,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    style: const TextStyle(
                        fontSize: 12.5, fontWeight: FontWeight.w700),
                    decoration: const InputDecoration(
                        labelText: 'إجمالي المخبر', isDense: true),
                  ),
                ),
              ]),
              const SizedBox(height: 10),
            ],

            // ── صف 4: القيمة (د.ل) | طريقة الدفع ──
            Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
              Expanded(
                // م254 — سجلُّ التوثيق: القيمةُ **رماديةٌ ظاهرةٌ** لا مخفيةٌ
                // ولا حقلٌ معطَّلٌ صامت — ولمسُها تشرح السبب.
                child: isDoc
                    ? LockedField(
                        key: const Key('qv-amount-locked'),
                        label: 'القيمة ($cur)',
                        value: '0',
                      )
                    : TextField(
                        key: const Key('qv-amount'),
                        controller: amountCtl,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        style: const TextStyle(
                            fontSize: 13, fontWeight: FontWeight.w700),
                        decoration: InputDecoration(
                          labelText: 'القيمة ($cur)',
                          isDense: true,
                        ),
                      ),
              ),
              const SizedBox(width: 10),
              // م236 — القائمةُ تظهر دائماً: `payments` مرتدَّةٌ فلا تفرغ.
              // م253 — إلا لسجلِّ التوثيق: لا دفعَ أصلاً، فشارةٌ مكانها.
              Expanded(
                child: isDoc
                    ? const LockedField(
                        key: Key('qv-pay-locked'),
                        label: 'طريقة الدفع',
                        value: 'لا دفع — مراجعة',
                      )
                    : _payDropdown(payments),
              ),
            ]),
            const SizedBox(height: 10),

            // ── صف 5 (م61): تحديد الأسنان | تسجيل كدين — بمستوى واحد:
            // ارتفاع جوهري موحد + مفتاح مقيد الارتفاع (كان المفتاح ينفخ
            // حقله فيهبط عن مستوى حقل الأسنان).
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: _teethButton()),
                  // م253 — تحديدُ الأسنان يبقى وحدَه بكامل العرض في سجلِّ
                  // التوثيق: لا دَينَ على قيمةٍ صفر.
                  if (!isDoc) const SizedBox(width: 10),
                  if (!isDoc)
                  Expanded(
                    child: InkWell(
                      key: const Key('qv-debt'),
                      borderRadius: BorderRadius.circular(12),
                      onTap: () => setState(() => isDebt = !isDebt),
                      child: InputDecorator(
                        decoration: const InputDecoration(
                            labelText: 'تسجيل كدين', isDense: true),
                        child: Row(children: [
                          Text(isDebt ? 'نعم' : 'لا',
                              style: const TextStyle(fontSize: 12.5)),
                          const Spacer(),
                          // م63 — المفتاح بحجمه الكامل **بلا نفخ للحقل**:
                          // صندوق بارتفاع نصّي (20) يحتضن OverflowBox
                          // فيُرسم المفتاح كاملاً ممركزاً متجاوزاً السطر
                          // بتناظر — وارتفاعا الحقلين يتطابقان فيتوازى
                          // الخطان السفليان.
                          SizedBox(
                            height: 20,
                            width: 52,
                            child: OverflowBox(
                              maxHeight: 48,
                              maxWidth: 60,
                              alignment: Alignment.center,
                              child: Switch(
                                value: isDebt,
                                materialTapTargetSize:
                                    MaterialTapTargetSize.shrinkWrap,
                                activeThumbColor: GlassColors.of(context).gold,
                                onChanged: (v) =>
                                    setState(() => isDebt = v),
                              ),
                            ),
                          ),
                        ]),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            // الدفعة الأولى تظهر أسفل صف الدين عند تفعيله.
            if (isDebt) ...[
              const SizedBox(height: 10),
              TextField(
                key: const Key('qv-firstpay'),
                controller: firstPayCtl,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                style: const TextStyle(fontSize: 12.5),
                decoration: const InputDecoration(
                  labelText: 'الدفعة الأولى',
                  isDense: true,
                ),
              ),
            ],
            const SizedBox(height: 10),

            // ── نظام «التحاليل الثلاثية» ──
            // م237 — يظهر الصحُّ حين تكون الميزةُ مفعّلةً **والمريضُ غيرَ
            // محجوب**. كانت العلامةُ تظهر دائماً والبوّابةُ تعمل عند الحفظ
            // وحدَه، فيؤشّر المستخدمُ ويملأ النموذجَ كلَّه ثم يُصَدّ —
            // بلاغ المالك 2026-08-28. الحجبُ وحدَه يُخفي؛ أمّا التحذير
            // (تطابقُ اسمٍ بلا هوية) فيبقى قراراً للطبيب عند الحفظ كما هو.
            if (triAnalysesEnabled(cfg) && triBlockedMsg != null)
              Padding(
                key: const Key('qv-analysis-blocked'),
                padding: const EdgeInsets.only(bottom: 2),
                child: Text(
                  triBlockedMsg!,
                  style: TextStyle(fontSize: 11.5, color: GlassColors.of(context).mut),
                ),
              ),
            if (triAnalysesEnabled(cfg) && triBlockedMsg == null) ...[
              Row(children: [
                SizedBox(
                  width: 22,
                  height: 22,
                  child: Checkbox(
                    key: const Key('qv-analysis-toggle'),
                    value: hasAnalysis,
                    activeColor: (GlassColors.active(context) ? GlassColors.of(context).brand600 : GlassColors.of(context).green),
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    onChanged: (v) => setState(() {
                      hasAnalysis = v ?? false;
                      if (hasAnalysis) {
                        analysisPay =
                            (payment == 'كاش' || payment == 'تحويل')
                                ? payment
                                : 'كاش';
                      }
                    }),
                  ),
                ),
                const SizedBox(width: 6),
                Text('التحاليل الثلاثية',
                    style: TextStyle(fontSize: 12.5, color: GlassColors.of(context).mut)),
              ]),
              if (hasAnalysis) ...[
                const SizedBox(height: 8),
                _analysisSection(),
              ],
            ],
            const SizedBox(height: 10),

            // ── معلومات مختصرة (اختياري) ──
            TextField(
              key: const Key('qv-note'),
              controller: quickNoteCtl,
              maxLines: 2,
              minLines: 1,
              style: const TextStyle(fontSize: 12.5),
              decoration: const InputDecoration(
                labelText: 'معلومات مختصرة (اختياري)',
                isDense: true,
              ),
            ),
            const SizedBox(height: 14),

            // ── الحفظ + الخيارات الكاملة ──
            FilledButton.icon(
              key: const Key('qv-save'),
              style: FilledButton.styleFrom(
                backgroundColor: GlassColors.of(context).brand600,
                padding: const EdgeInsets.symmetric(vertical: 13),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(26)),
              ),
              onPressed: _saving ? null : _save,
              icon: const Icon(Icons.check_rounded, size: 19),
              label: const Text('حفظ الزيارة',
                  style: TextStyle(
                      fontSize: 13, fontWeight: FontWeight.w800)),
            ),
            const SizedBox(height: 4),
            TextButton.icon(
              key: const Key('qv-full-options'),
              onPressed: _saving ? null : () {
                if (!_active()) return;
                Navigator.of(context).pop();
                widget.onFullOptions();
              },
              icon: Icon(Icons.tune_rounded,
                  size: 15, color: GlassColors.of(context).goldDark),
              label: Text(
                'الخيارات الكاملة (متابعة/ملاحظات/أسنان...)',
                style: TextStyle(
                    fontSize: 11.5, color: GlassColors.of(context).goldDark),
              ),
            ),
          ],
        ),
      ),
      ),
    );
  }
}
