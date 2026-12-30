/// شاشة الإضافة (تبويب الرئيسية) — نسخة 1:1 من AddRecord.vue:
/// شريط ملخص اليوم (مريض/دخل/دين بالمنطق المالي الحرفي) بنقرات تفتح
/// لوحات تفصيل حسب العيادة، ثم بطاقة «إدخال جديد» بترتيب الأصل: زر اليوم،
/// التاريخ+العيادة، الهاتف أولاً (+رقم ثانٍ) والاسم مع لوحة اقتراحات
/// المرضى (عزل عيادة صارم + ربط صريح يملأ الهاتفين)، المعالجة+الدفع
/// (سعر المعالجة يملأ القيمة)، القيمة+خيارات (دين + موعد متابعة)، قسم
/// التركيبات بمعاينته المالية الحية (صافي/طبيب/عيادة بلقطة النسبة الحية)،
/// صف تبديلَي تحديد الأسنان والمعلومات الطبية، قسم الدين (دفعة أولى
/// بحدّ القيمة + ملاحظات)، وزر الحفظ الذهبي — والحفظ عبر saveNewRecord
/// المنقول حرفياً (لقطات النِّسَب المجمدة واشتقاق الدين).
library;

import 'dart:async' show Timer, unawaited;
import 'dart:convert' show jsonEncode;
import 'visit_draft.dart';
import 'entry_workspace.dart';
import 'visit_edit.dart';
import '../staff/staff_session.dart' show currentStaffProvider;
import '../../core/widgets/money_input.dart';
import '../../core/money.dart' show formatEditableAmount;
import '../../core/theme/phone_glass_theme.dart';
// م432 — يوم العرض الموحّد: زر «اليوم» يكتبه فيتبعه الجميع.
import 'entry_patient_picker.dart';
import '../../data/search/patient_search_session.dart' show PatientSearchHit;
import 'ledger_day.dart' show ledgerDayProvider, viewDayProvider;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;

import '../desktop/desktop_gate.dart' show isDesktopUi;
import '../../core/device/hardware_id.dart' show HardwareId;
import '../patients/file_code_field.dart'
    show
        FileCodeBox,
        applyFileCodeAfterSave,
        nextFreeFileCode,
        suggestedFileCode;
import '../desktop/widgets/add_record_dock.dart'
    show addRecordDockProvider, AddRecordDockRequest;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/error_log.dart' show recordError;
import '../../core/widgets/locked_field.dart' show kReviewLockedMsg;
import '../../core/widgets/fast_pick_sheet.dart' show showFastPickSheet;
import '../../core/widgets/desktop_choice_picker.dart';
import '../../core/widgets/mobile_choice_picker.dart';
import 'record_entry_pins.dart';
import '../../core/locked_services.dart'
    show isDocumentationOnly, kVariablePriceServices, visibleServices;
import '../../core/utils/js_compat.dart';
import '../../data/rates/rate_snapshot.dart';
import '../../core/utils/ar_normalize.dart' show arNorm, normPhone;
import '../../data/repositories/repositories.dart' show Repositories;
import '../finance/money_tables.dart'
    show
        dayTablesFromFull,
        dayTablesProvider,
        moneyTablesProvider,
        scopedDayReadsProvider;
import '../patients/patients_logic.dart'
    show IdentityIndex, distinctIdentityPhones;
import '../patients/patient_identity_guard.dart' show identityLinkTargets;
import '../../data/db/local_db.dart' show parseRowDataInPlace;
import '../patients/patients_tab.dart'
    show patientsRevProvider;
import '../print/treatment_tables.dart' show formatNumber;
import '../../data/audit/audit_trail.dart' show recordAudit;
import '../../data/sync/feature_flags.dart'
    show isColdNameSearchEnabled, syncFlags;
import '../../data/sync/pull.dart' show mergePage, reconstruct;
import '../../data/sync/transport.dart'
    show
        ColdPatientReadTransport,
        RegistryMatchTransport,
        PatientSearchCancellation;
import '../finance/finance_screen.dart' show financeRevProvider;
import '../patients/clinic_scope.dart'
    show medicalScopedRead, medicalScopedWrite;
import '../patients/profile_actions.dart' show deleteEntryCascade;
import '../patients/server_patient_precheck.dart'
    show consultServerForNewPatient, localPatientNameExists;
import 'day_close_store.dart' show confirmClosedDayWrite;
import 'default_treatment.dart';
import 'home_logic.dart' hide JMap;
import 'income_day_dialog.dart' show askIncomeDay;
import 'medical_info_dialog.dart';
import 'medical_conditions.dart';
import 'mini_calculator.dart' show showMiniCalculator;
import 'record_saver.dart';
import 'tooth_report_dialog.dart' show showToothReportDialog, teethKeysOf;
import '../settings/analyses3.dart' show triAnalysesEnabled, triAnalysesPrice;
import 'analysis_actions.dart' show passTriGate;
import '../staff/staff_gate.dart' show gateStaff;
import '../../core/widgets/app_toast.dart' show showAppToast;

part 'mobile_visit_form.dart';

/// m399: adapt a name/phone UI selection to an exact registry id. Suggestions
/// from old financial rows have no id: never turn their first name match into
/// a registry selection. Used by the full form and fixed-identity quick sheet.
Map<String, Object?>? visitSelectionRow(
  Repositories repos, {
  required String name,
  required String phone,
  String originalId = '',
  bool explicitSelection = false,
}) {
  bool matches(Map<String, Object?> row) =>
      !jsTruthy(row['_deleted']) &&
      arNorm('${row['name'] ?? ''}') == arNorm(name) &&
      normPhone(row['phone']) == normPhone(phone);
  if (originalId.isNotEmpty) {
    final row = repos.patients.getById(originalId);
    if (row != null && matches(row)) return Map<String, Object?>.from(row);
    throw ArgumentError(
      'تغيّر الملف المختار أو اسمه أو هاتفه — أعد اختيار المريض قبل حفظ الزيارة',
    );
  }
  if (name.trim().isEmpty) return null;
  final all = repos.patients.registryByNormName(name);
  if (!explicitSelection &&
      normPhone(phone).isEmpty &&
      all.any(
        (row) =>
            !jsTruthy(row['_deleted']) &&
            arNorm('${row['name'] ?? ''}') == arNorm(name) &&
            normPhone(row['phone']).isNotEmpty,
      )) {
    throw ArgumentError(
      'الهاتف فارغ ويوجد ملف بهذا الاسم وله هاتف — اختر المريض صراحة وأكّد هاتفه قبل حفظ الزيارة',
    );
  }
  final rows = all.where(matches).toList();
  if (rows.length > 1) {
    throw ArgumentError(
      'يوجد أكثر من ملف بهذا الاسم والهاتف — تعذّر تحديد الملف. راجع هوية المريض قبل الحفظ',
    );
  }
  return rows.isEmpty ? null : Map<String, Object?>.from(rows.single);
}

// ── م470 — قراءاتٌ مقصورةٌ لشاشة الإدخال بدل `moneyTablesProvider` ────────
//
//  كلُّ دالّةٍ هنا تُرجع **مجموعةً أعمَّ مضمونة** من الصفوف التي يقبلها شرطُ
//  المستهلك الأصليّ، وبعضويةِ `getAll()` نفسِها (`_deleted = 0` + الحساب)
//  وبترتيبها الفعليّ (rowid) — ثم يبقى الحكمُ لمنطق Dart الأصليّ بلا تعديل.
//  و`date`/`patient_name` عمودان معروفان للسجلات والتركيبات ⇒ يضعهما
//  `prepareForStorage` في العمود ولا يدخلان الكتلة (قاعدةُ م279 نفسُها).

/// صفوفٌ حيّةٌ بشرطٍ مفهرس، **بترتيب rowid** (ترتيبُ `getAll()` — مسحُ
/// الجدول). والترتيبُ شرطُ تكافؤ: التجميعُ بأول ظهور، و`sort` غيرُ مستقرّ.
List<JMap> entryLiveRows(
  Repositories repos,
  String table,
  String where,
  List<Object?> params,
) {
  final db = repos.db;
  final oc = db.ownerClause();
  final rows = db.query(
    'SELECT * FROM $table WHERE _deleted = 0 AND ($where)${oc.sql} '
    'ORDER BY rowid',
    [...params, ...oc.params],
  );
  return [for (final r in rows) parseRowDataInPlace(r)];
}

/// اليومُ التالي لـ`YYYY-MM-DD` (حدٌّ أعلى غيرُ شامل)، أو null لغير ذلك.
/// ويُشترط أن يكون **أكبرَ معجمياً** من [day] — وإلا فليس حدّاً أعمّ.
String? entryNextDay(String day) {
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(day);
  if (m == null) return null;
  final d = DateTime.utc(
    int.parse(m[1]!),
    int.parse(m[2]!),
    int.parse(m[3]!) + 1,
  );
  final out =
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';
  return out.compareTo(day) > 0 ? out : null;
}

/// «كشف الحساب» `[from..to]` — شرطُ الأصل (`incomeByClinicRange`) على
/// `date` وحدَه: `from <= date <= to` ⊂ `from <= date < اليومِ التالي`.
({List<JMap> records, List<JMap> prosthetics}) entryIncomeRangeTables(
  Repositories repos,
  String from,
  String to,
) {
  final toExcl = entryNextDay(to);
  if (from.isEmpty || toExcl == null) {
    // مدىً لا نفهمه ⇒ السلوكُ القديم حرفياً (الجدولان كاملين).
    return (
      records: repos.records.getAll().cast<JMap>(),
      prosthetics: repos.prosthetics.getAll().cast<JMap>(),
    );
  }
  const w = 'date >= ? AND date < ?';
  return (
    records: entryLiveRows(
      repos,
      'records',
      "$w OR (json_extract(data, '\$.incomeDate') >= ? AND "
      "json_extract(data, '\$.incomeDate') < ? AND json_extract(data, '\$.isAnalysis') IS NOT NULL)",
      [from, toExcl, from, toExcl],
    ),
    prosthetics: entryLiveRows(repos, 'prosthetics', w, [from, toExcl]),
  );
}

/// م470 — تركيباتُ «حارس السميّين»: شرطُ الأصل
/// `'${p['patient_name'] ?? p['name'] ?? ''}' == nm` ⇒ إمّا العمودُ يساوي
/// [nm] أو الاسمُ في الكتلة نصُّه [nm] — والأخيرُ قد يكون عدداً/منطقياً
/// نصُّه في Dart [nm] فتُضاف صيغتُه في SQL. وكلاهما مفهرس.
List<JMap> twinProstheticsSuperset(Repositories repos, String nm) {
  final vals = <Object?>[
    nm,
    if (num.tryParse(nm) case final num n) n,
    if (nm == 'true') 1,
    if (nm == 'false') 0,
  ];
  final marks = List.filled(vals.length, '?').join(',');
  return entryLiveRows(
    repos,
    'prosthetics',
    "patient_name = ? OR json_extract(data, '\$.name') IN ($marks)",
    [nm, ...vals],
  );
}

/// م470 — [IdentityIndex] نفسُه على **إغلاقِ الروابط** بدل الجداول كاملةً.
///
/// `phoneOf` لا يلمس الجداول إلا بالبحث بالمعرّف على [IdentityIndex.linkKeys]
/// ⇒ كلُّ صفٍّ يمكن أن يُسأل عنه = سلسلةُ روابطٍ تبدأ من [rows]. فنجلبها
/// بالمعرّف (`getByIds`: عضويةُ getAll نفسُها) حتى الإغلاق. وتركيباتُ
/// [pros] تدخل الفهرسَ **بكائناتها نفسِها** كما كانت (صفوفُ الحارس منها)،
/// فيبقى فحصُ `identical` كما كان؛ والسجلاتُ والديونُ كائناتٌ مستقلة عن
/// صفوف [rows] — كما كانت أيضاً (تلك من `getByPatient`).
IdentityIndex twinIdentityIndex(
  Repositories repos,
  List<JMap> rows,
  List<JMap> pros,
) {
  final byTable = <String, Map<String, JMap>>{
    'records': {},
    'prosthetics': {for (final p in pros) '${p['id']}': p},
    'debts': {},
  };
  final probed = <String, Set<String>>{
    for (final e in byTable.entries) e.key: {...e.value.keys},
  };
  var frontier = <JMap>[...rows, ...pros];
  while (frontier.isNotEmpty) {
    final want = <String, Set<String>>{
      for (final t in byTable.keys) t: <String>{},
    };
    for (final r in frontier) {
      for (final k in IdentityIndex.linkKeys) {
        final id = '${r[k] ?? ''}';
        if (id.isEmpty || id == 'null') continue;
        final t = identityLinkTargets[k]!;
        if (probed[t]!.add(id)) want[t]!.add(id);
      }
    }
    frontier = [];
    for (final e in want.entries) {
      if (e.value.isEmpty) continue;
      final repo = switch (e.key) {
        'records' => repos.records,
        'prosthetics' => repos.prosthetics,
        _ => repos.debts,
      };
      for (final row in repo.getByIds(e.value).cast<JMap>()) {
        final id = '${row['id']}';
        if (byTable[e.key]!.containsKey(id)) continue;
        byTable[e.key]![id] = row;
        frontier.add(row);
      }
    }
  }
  return IdentityIndex(
    byTable['records']!.values.toList(),
    byTable['prosthetics']!.values.toList(),
    byTable['debts']!.values.toList(),
  );
}

/// config.labs — كما في labsList computed.
List<String> labsList(JMap config) => config['labs'] is List
    ? [for (final l in config['labs'] as List) '$l']
    : const [];

/// config.labTypes — عناصر {name, defaultPrice}.
List<JMap> labTypesList(JMap config) => config['labTypes'] is List
    ? [
        for (final t in config['labTypes'] as List)
          if (t is Map) Map<String, Object?>.from(t),
      ]
    : const [];

/// م162 — أنواع تركيبات مختبرٍ بعينه: من config.labTypesByLab[lab]
/// (لكل مختبر تركيباته وأسعاره — قرار المالك)، وإن لم تكن للمختبر
/// قائمة خاصة نعود للقائمة العامة القديمة تلقائياً (توافقٌ خلفي كامل:
/// لا جهاز ينكسر ولا بيانات تُفقد، والمزامنة عبر app.config كما هي).
List<JMap> labTypesFor(JMap config, String lab) {
  final byLab = config['labTypesByLab'];
  if (lab.isNotEmpty && byLab is Map) {
    final own = byLab[lab];
    if (own is List && own.isNotEmpty) {
      return [
        for (final t in own)
          if (t is Map) Map<String, Object?>.from(t),
      ];
    }
  }
  return labTypesList(config);
}

/// عدد الأسنان الفريدة في معالجات التقرير.
int teethCount(List<JMap> entries) => teethKeysOf(entries).length;

/// عرض التاريخ بأرقام هندية شرقية بصيغة السنة/الشهر/اليوم (توأم عرض
/// input[type=date] في الأصل) — التخزين يبقى ISO لاتينياً.
/// م167/ب — التاريخ بالأرقام اللاتينية (عرضاً فقط؛ التخزين YYYY-MM-DD).
String _enDate(String iso) => iso.replaceAll('-', '/');

/// يفتح نموذج الإدخال الكامل كورقة سفلية (بديل تبويب الرئيسية القديم بكل
/// خياراته). يُستدعى من زر «+» في الصدفة ومن مسارات «إضافة زيارة».
///
/// الهاتف: غلاف ثابت داخل المنطقة الآمنة؛ تتقلص مساحة المحتوى وحدها
/// عند ظهور الكيبورد، مع ترويسة وذيل حفظ خارج التمرير.
Future<void> openAddRecordSheet(
  BuildContext context, {
  Map<String, String>? initialPatient,
  Map<String, Object?>? editEntry,
  String editKind = 'r',
  Map<String, Object?>? editDebt,
  // م356 — تاريخُ الإدخال الافتراضي (اليومُ المفتوحُ في دفتر اليوم)؛ null = اليوم.
  String? initialDate,
}) {
  // م119 — حارس دفاعي مركزي: الإضافة تتطلب صلاحيتها، والتعديل صلاحيته
  // (كل المسارات — الزر العائم، الزيارة السريعة، قوائم الصفوف — تمر هنا).
  if (!gateStaff(context, editEntry == null ? 'records.add' : 'records.edit')) {
    return Future.value();
  }
  // يستضيف سطح المكتب النموذج في مساحة العمل ويُبقي الشريط الجانبي متاحاً.
  if (isDesktopUi(context)) {
    ProviderScope.containerOf(
      context,
      listen: false,
    ).read(addRecordDockProvider.notifier).state = AddRecordDockRequest(
      initialPatient: initialPatient,
      editEntry: editEntry,
      editKind: editKind,
      editDebt: editDebt,
      initialDate: initialDate,
    );
    return Future.value();
  }
  return showModalBottomSheet<void>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    sheetAnimationStyle: const AnimationStyle(
      duration: Duration(milliseconds: 180),
      reverseDuration: Duration(milliseconds: 150),
    ),
    builder: (sheetCtx) => SizedBox(
      // A stable shell: the keyboard resizes the Scaffold body, never its top.
      height: MediaQuery.sizeOf(sheetCtx).height * .96,
      child: Material(
        key: const Key('mobile-visit-sheet'),
        color: GlassColors.of(sheetCtx).surface,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          side: BorderSide(color: GlassColors.of(sheetCtx).line, width: .8),
        ),
        child: Scaffold(
          backgroundColor: Colors.transparent,
          resizeToAvoidBottomInset: true,
          body: Builder(builder: (_) {
            final switchable = initialPatient == null && editEntry == null;
            void close() => Navigator.of(sheetCtx).pop();
            final visit = AddRecordScreen(
              compact: true,
              workspaceHeader: switchable,
              initialPatient: initialPatient,
              editEntry: editEntry,
              editKind: editKind,
              editDebt: editDebt,
              initialDate: initialDate,
              onSaved: close,
            );
            return switchable
                ? EntryWorkspace(visit: visit, onClose: close, initialDate: initialDate)
                : visit;
          }),
        ),
      ),
    ),
  );
}

class AddRecordScreen extends ConsumerStatefulWidget {
  const AddRecordScreen({
    super.key,
    this.onSaved,
    this.scrollController,
    this.compact = false,
    this.workspaceHeader = false,
    this.horizontal = false,
    this.onExpandedContent,
    this.initialPatient,
    this.editEntry,
    this.editKind = 'r',
    this.editDebt,
    this.initialDate,
  });

  /// م356 — تاريخُ الإدخال الافتراضي (اليومُ المفتوحُ في دفتر اليوم). null =
  /// اليومُ الحقيقي كما كان. وضعُ التعديل يتجاهله (تاريخُ السجل الأصلي).
  final String? initialDate;

  /// يُستدعى بعد حفظٍ ناجح — تمرّره الورقة السفلية لإغلاقها؛ null = لا شيء.
  final VoidCallback? onSaved;

  /// وحدة تمرير خارجية (لورقة الإدخال السفلية القابلة للسحب).
  final ScrollController? scrollController;

  /// وضع مضغوط داخل الورقة: يُخفي شريط ملخص اليوم ويقلّل الحشوة.
  final bool compact;

  /// تخطيطٌ أفقي متعدد الأعمدة (لوح الكمبيوتر المرسى فقط): يوزّع مجموعات
  /// الحقول على أعمدةٍ بـ Row من Expanded بدل القائمة العمودية — كل الحقول
  /// والمفاتيح والمنطق والحفظ تبقى حرفياً، فقط توزيع build يختلف. الهاتف
  /// (false الافتراضي) لا يتأثر إطلاقاً.
  final bool workspaceHeader;
  final bool horizontal;

  /// إشعارٌ بصري بحت (اللوح المرسى فقط): يُبلّغ الغلاف بأن للمحتوى أقساماً
  /// مفتوحة (دين/تركيبات) فيتوسّع تلقائياً. لا يمسّ أي حقل/منطق/حفظ.
  final void Function(bool needsRoom)? onExpandedContent;

  /// م100 — وضع التعديل: السجل/التركيبة الأصلية تُعبّأ في النموذج،
  /// والحفظ يستبدلها (إنشاء بالمدخلات الجديدة ثم حذفٌ متسلسل للأصل —
  /// بنفس مساري الحفظ والحذف المجرَّبين، لا مسار تعديل هشّ).
  final Map<String, Object?>? editEntry;
  final Map<String, String>? initialPatient;

  /// نوع الأصل: r سجل، p تركيبة.
  final String editKind;

  /// دين الأصل المرتبط إن وُجد (لتعبئة طريقة الدفع والدفعة الأولى).
  final Map<String, Object?>? editDebt;

  @override
  ConsumerState<AddRecordScreen> createState() => _AddRecordScreenState();
}

class _AddRecordScreenState extends ConsumerState<AddRecordScreen>
    with WidgetsBindingObserver {
  VisitDraft? _draft;
  VisitEdit? _edit;
  String? _editBaseline;
  late final String _openingStaff;
  late final int _openingEpoch;
  Timer? _draftTimer;
  bool _draftStarted = false,
      _draftDirty = false,
      _draftEnabled = false,
      _draftFault = false;
  int? _draftEpoch;
  String? _draftStaff;
  String _draftSource = '';

  Map<String, TextEditingController> get _draftFields => {
    'name': nameCtl,
    'phone': phoneCtl,
    'phone2': phone2Ctl,
    'amount': amountCtl,
    'first': firstPayCtl,
    'lab': labValueCtl,
    'notes': notesCtl,
    'units': prosUnitsCtl,
    'price': prosUnitPriceCtl,
    'code': fileCodeCtl,
  };

  String _staffKey() {
    final staff = ref.read(currentStaffProvider);
    return '${staff?['id'] ?? ''}/${staff?['username'] ?? ''}';
  }

  bool get _draftCurrent =>
      mounted &&
      _draftEpoch == ref.read(accountEpochProvider) &&
      _draftStaff == _staffKey() &&
      identical(_draft?.db, ref.read(localDbProvider));

  void _queueDraft() {
    if (!_draftEnabled || _saving || !_draftCurrent) return;
    _draftStarted = true;
    _draftDirty = true;
    _draftTimer?.cancel();
    _draftTimer = Timer(const Duration(milliseconds: 240), _flushDraft);
  }

  JMap _draftSnapshot() => {
    for (final entry in _draftFields.entries) entry.key: entry.value.text,
    if (_edit != null) 'original': _edit!.version,
    'clinic': clinic,
    'date': date,
    'service': service,
    'payment': payment,
    'patient': selectedPatientId,
    'isDebt': isDebt,
    'analysis': hasAnalysis,
    'analysisPay': analysisPay,
    'labName': labName,
    'prosType': prosType,
    'report': reportEntries,
    'reportMeta': reportMeta,
    'customCode': fileCodeEdited,
  };

  void _flushDraft() {
    _draftTimer?.cancel();
    if (!_draftDirty || !_draftEnabled || !_draftCurrent) return;
    try {
      if (!ref.read(writableClinicsProvider).contains(clinic)) return;
      final fields = _draftSnapshot();
      final unchanged = _edit != null && jsonEncode(fields) == _editBaseline;
      if (unchanged || (_edit == null && [
            'name', 'phone', 'phone2', 'amount', 'first', 'lab', 'notes', 'price',
          ].every((k) => (fields[k] as String).trim().isEmpty) &&
          reportEntries.isEmpty)) {
        _draft!.clearIfUnchanged();
        _resetDraft();
      } else {
        _draft!.write(fields);
      }
      _draftDirty = false;
    } catch (_) {
      if (!_draftFault && mounted) {
        _draftFault = true;
        _snack('تعذّر حفظ المسودة تلقائيًا. احفظ الزيارة قبل المغادرة.');
      }
    }
  }

  void _resetDraft() {
    _draftTimer?.cancel();
    _draftDirty = false;
    _draftStarted = false;
    final previous = _draft;
    if (previous != null) _draft = previous.fresh();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _flushDraft();
  }

  Future<void> _startDraft({String sourcePatient = ''}) async {
    if (!mounted || ref.read(subscriptionReadOnlyProvider)) {
      return;
    }
    final db = ref.read(localDbProvider);
    final auth = ref.read(authProvider);
    if (auth is! SignedIn && ref.read(cloudConfigProvider) != null) return;
    if (ref.read(dbEncryptionKeyProvider) == null &&
        db.db.select('pragma database_list').first['file'] != '') {
      return;
    }
    _draftSource = sourcePatient;
    _draftStaff = _staffKey();
    _draftEpoch = ref.read(accountEpochProvider);
    final login = auth is SignedIn ? auth.user.uid : 'local';
    final edit = _edit;
    if (edit != null) {
      if (edit.id.isEmpty ||
          !ref.read(writableClinicsProvider).contains(edit.clinic)) {
        return;
      }
      _editBaseline = jsonEncode(_draftSnapshot());
    }
    final store = _draft = edit == null
        ? VisitDraft(db, login, _draftStaff!, sourcePatient: sourcePatient)
        : VisitDraft.edit(db, login, _draftStaff!, edit.kind, edit.id);
    try {
      final previous = store.load();
      if (previous != null) {
        if (!ref.read(writableClinicsProvider).contains(previous['clinic'])) {
          return;
        }
        final stale = edit != null && previous['original'] != edit.version;
        final resume = await showDialog<bool>(
          context: context,
          barrierDismissible: false,
          builder: (ctx) => AlertDialog(
            title: Text(edit == null ? 'مسودة زيارة غير محفوظة' : 'مسودة تعديل الزيارة'),
            content: Text(stale
                ? 'تغيّرت الزيارة أو دفعاتها. لن نطبّق المسودة فوق التغييرات الأحدث.'
                : 'يمكنك استكمال الإدخال السابق ومراجعته قبل الحفظ.'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('حذف المسودة'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, stale ? null : true),
                child: Text(stale ? 'الاحتفاظ بالمسودة' : 'استكمال المسودة'),
              ),
            ],
          ),
        );
        if (!_draftCurrent ||
            resume == null ||
            !ref.read(writableClinicsProvider).contains(previous['clinic'])) {
          return;
        }
        if (!resume) {
          store.clearIfUnchanged();
          _resetDraft();
        } else {
          _draftStarted = true;
          String field(String key) =>
              previous[key] is String ? previous[key] as String : '';
          final config = ref.read(appConfigProvider);
          setState(() {
            // The resumed form may have had its original patient cleared.
            // Restore only the identity saved in this version of the draft.
            _clearVisitSelection();
            selectedPatient = '';
            for (final entry in _draftFields.entries) {
              entry.value.text = field(entry.key);
            }
            clinic = field('clinic');
            date = field('date');
            if (visibleServices(config).contains(field('service'))) {
              service = field('service');
            }
            final payments = config['payments'];
            if ((payments is List ? payments : const ['كاش', 'تحويل']).contains(
              field('payment'),
            )) {
              payment = field('payment');
            }
            hasAnalysis = previous['analysis'] == true;
            analysisPay = field('analysisPay');
            isDebt = previous['isDebt'] == true;
            labName = field('labName');
            prosType = field('prosType');
            showPhone2 = phone2Ctl.text.isNotEmpty;
            fileCodeEdited = previous['customCode'] == true;
            reportEntries = (previous['report'] as List)
                .whereType<JMap>()
                .toList();
            reportMeta = Map<String, Object?>.from(
              previous['reportMeta'] as Map,
            );
            hasReport = reportEntries.isNotEmpty;
            if (field('patient').isNotEmpty) {
              selectedPatient = nameCtl.text.trim();
              _captureVisitSelection(originalId: field('patient'));
            }
            _refreshFileCode(deep: true);
          });
        }
      }
      _draftEnabled = true;
      for (final c in _draftFields.values) {
        c.addListener(_queueDraft);
      }
      WidgetsBinding.instance.addObserver(this);
    } catch (_) {
      if (_draftCurrent) _snack('تعذّر فتح المسودة المحلية');
    }
  }

  int _savedInSession = 0;
  final _entryScroll = ScrollController();
  bool _saving = false;
  PatientSearchCancellation? _checkingRegistry;

  bool get _saveDisabled =>
      _saving ||
      ref.watch(initialDataPendingProvider) ||
      ref.watch(subscriptionReadOnlyProvider);

  void _updatePhone(VoidCallback change) => setState(change);
  @override
  void initState() {
    super.initState();
    // م390 — المرشَّحُ يظهر فورَ فتحِ النموذج (بعد أوّل إطار: يحتاج ref).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (widget.editEntry != null) {
        _captureVisitSelection(
          originalId: '${widget.editEntry!['patient_id'] ?? ''}',
        );
        // Preserve the original evidence; editing never generates a new code.
        _originalFileCode = '${_selectedRow?['file_code'] ?? ''}'.trim();
        if (widget.compact && !widget.horizontal) {
          setState(() {}); // The phone shows the captured code read-only.
        }
      } else {
        // بند 4 — بلا setState: المتحكّمُ يُحدّث حقلَ الرقمِ ذاتياً،
        // وغلافُ setState هنا كان يفرض إعادةَ بناءٍ كاملةً ثانيةً لحظةَ
        // الفتح (سببٌ مباشرٌ من بطءِ زرّ + المحسوس).
        _refreshFileCode(deep: true);
      }
    });
    // م100 — وضع التعديل: تعبئة النموذج من السجل الأصلي فوراً.
    _openingStaff = _staffKey();
    _openingEpoch = ref.read(accountEpochProvider);
    final e = widget.editEntry;
    if (e != null) {
      _edit = VisitEdit(widget.editKind, e, widget.editDebt);
      _prefillFromEntry(e, widget.editDebt);
    }
    // مسودة «زيارة جديدة» من قائمة مرضى العيادة — توأم query
    // {patient, clinic}: اسم مربوط + هاتف + عيادة مسبقة.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (widget.editEntry != null) {
        unawaited(_startDraft());
        return;
      }
      final draft = widget.initialPatient;
      if (widget.horizontal && draft == null) {
        nameFocus.requestFocus();
      }
      if (draft == null) {
        unawaited(_startDraft());
        return;
      }
      setState(() {
        nameCtl.text = draft['name'] ?? '';
        selectedPatient = nameCtl.text.trim();
        if (jsTruthy(draft['phone'])) {
          phoneCtl.text = '${draft['phone']}';
        }
        if (jsTruthy(draft['clinic'])) {
          clinic = '${draft['clinic']}';
        }
        _captureVisitSelection(originalId: draft['patient_id'] ?? '');
        _refreshFileCode(deep: true);
      });
      if (selectedPatientId.isNotEmpty) {
        unawaited(_startDraft(sourcePatient: selectedPatientId));
      }
      if (widget.horizontal) {
        if (!_isDoc && selectedPatientId.isNotEmpty) {
          _desktopAmountFocus.requestFocus();
        } else {
          nameFocus.requestFocus();
        }
      }
    });
  }

  /// م100 — رقم للنص (بلا كسور عبثية؛ الصفر = حقل فارغ).
  static String _numText(Object? v) {
    final n = jsNumOr0(v);
    if (n == 0) return '';
    return n == n.roundToDouble() ? n.toStringAsFixed(0) : '$n';
  }

  /// م100 — تعبئة كل حقول النموذج من سجل/تركيبة قائمة (+دينها إن وُجد).
  void _prefillFromEntry(JMap e, JMap? d) {
    String s(Object? v) {
      final t = '${v ?? ''}';
      return t == 'null' ? '' : t;
    }

    nameCtl.text = s(jsOr(e['name'], e['patient_name']));
    selectedPatient = nameCtl.text.trim();
    phoneCtl.text = s(e['phone']);
    phone2Ctl.text = s(e['phone2']);
    showPhone2 = phone2Ctl.text.trim().isNotEmpty;
    if (s(e['date']).isNotEmpty) date = s(e['date']);
    clinic = s(e['clinic']);
    notesCtl.text = s(jsOr(e['notes'], d?['notes']));
    isDebt = e['payment'] == 'دين' || jsTruthy(e['isDebt']);
    // طريقة الدفع الحقيقية: للدين من صف الدين، وإلا من السجل نفسه.
    final pay = isDebt ? s(d?['payment']) : s(e['payment']);
    payment = pay == 'دين' ? '' : pay;
    if (widget.editKind == 'p') {
      service = s(e['service']).isNotEmpty ? s(e['service']) : 'تركيبات';
      amountCtl.text = _numText(jsOr(e['total'], e['amount']));
      labName = s(e['labName']);
      prosType = s(e['prosType']);
      final u = jsNumOr0(e['prosUnits']);
      prosUnitsCtl.text = (u == 0 ? 1 : u).toStringAsFixed(0);
      prosUnitPriceCtl.text = _numText(e['prosUnitPrice']);
      labValueCtl.text = _numText(e['labValue']);
    } else {
      service = s(e['service']);
      amountCtl.text = _numText(e['amount']);
    }
    if (isDebt) {
      firstPayCtl.text = _numText(jsOr(d?['paidAmount'], d?['paid_amount']));
    }
    // تقرير الأسنان (على السجل، وللدين نسخته على صف الدين — م103).
    final rep = jsOr(e['report'], d?['report']);
    if (rep is Map && rep['entries'] is List) {
      reportEntries = [
        for (final x in rep['entries'] as List)
          if (x is Map) Map<String, Object?>.from(x),
      ];
      reportMeta = rep['meta'] is Map
          ? Map<String, Object?>.from(rep['meta'] as Map)
          : <String, Object?>{};
      hasReport = reportEntries.isNotEmpty;
    }
  }

  final nameCtl = TextEditingController();
  final phoneCtl = TextEditingController();

  // ══════════════════════════════════════════════════════════════════
  //  م390 — رقمُ الملفِّ **يُرى قبل الحفظ** (مطلبُ المالك)
  // ══════════════════════════════════════════════════════════════════
  //
  //  🔴 والمعروضُ **مرشَّحٌ لا محجوز**: لو كُتب في القاعدة عند فتح النموذج
  //  لضاع كلَّما أُغلق النموذجُ بلا حفظ، فتتقطّع الأرقامُ بلا سبب.
  //  ⇒ يُثبَّت عند الحفظ وحدَه عبر [applyFileCodeAfterSave].
  final fileCodeCtl = TextEditingController();

  /// هل كتب المستخدمُ رقماً بيده؟ يفرّق «لم يطلب رقماً بعينه» عن «طلبه».
  bool fileCodeEdited = false;

  /// المرشَّحُ الحرُّ **محسوبٌ مرّةً** لا مع كلِّ حرف.
  ///
  /// 🔴 حسابُه يمسح كلَّ الملفات ذات الأرقام (1500 عند المالك)، وكان
  /// يُنادى مع **كلِّ محرفٍ** يُكتب في حقل الاسم. ⇒ يُذكَّر هنا ويُحدَّث
  /// عند فتحِ النموذج وبعد كلِّ حفظٍ فقط.
  String _codeCandidate = '';

  /// يُحدّث الرقمَ المعروض — **ولا يدهس ما كتبه المستخدمُ بيده**.
  ///
  /// [deep] يُشغَّل عند **اختيار اقتراحٍ** أو فتحِ النموذج: قراءةٌ أشمل
  /// تجد صفَّ المريض ولو اختلف شكلُ مفتاحه. ومع الكتابةِ الحيّة يبقى
  /// مطفأً فلا تُدفع كلفتُه مع كلِّ حرف.
  void _refreshFileCode({bool deep = false}) {
    if (widget.editEntry != null) return; // تعديلُ سجلٍّ لا يُرقّم من جديد
    if (fileCodeEdited) return;
    final repos = ref.read(reposProvider);
    // A chosen legacy/custom id wins over a newly derived key. Keep the code
    // seen at selection as evidence if that registry row changes meanwhile.
    final selectedCode = '${_selectedRow?['file_code'] ?? ''}'.trim();
    if (selectedPatientId.isNotEmpty && selectedCode.isNotEmpty) {
      fileCodeCtl.text = selectedCode;
      return;
    }
    if (_codeCandidate.isEmpty) {
      _codeCandidate = nextFreeFileCode(
        repos,
        fingerprint: HardwareId.raw ?? '',
      );
    }
    if (selectedPatientId.isNotEmpty) {
      // An explicitly selected uncoded row must not borrow a legacy twin's code.
      fileCodeCtl.text = _codeCandidate;
      return;
    }
    final next = suggestedFileCode(
      repos,
      name: nameCtl.text,
      phone: phoneCtl.text,
      fingerprint: HardwareId.raw ?? '',
      deep: deep,
      cachedCandidate: _codeCandidate,
    );
    if (next != fileCodeCtl.text) fileCodeCtl.text = next;
  }

  final phone2Ctl = TextEditingController();
  final amountCtl = TextEditingController();
  final firstPayCtl = TextEditingController();
  final labValueCtl = TextEditingController();
  final notesCtl = TextEditingController();
  final prosUnitsCtl = TextEditingController(text: '1');
  final prosUnitPriceCtl = TextEditingController();

  // م356 — اليومُ المفتوحُ في دفتر اليوم إن مُرِّر، وإلا اليومُ الحقيقي.
  late String date = widget.initialDate ?? getCurrentDate();
  String clinic = '';

  /// م341 — تركيزُ الاسم بعد «حفظ وإضافة أخرى»، وعلمُ تطبيق التثبيت مرّةً.
  final nameFocus = FocusNode();
  final _desktopAmountFocus = FocusNode();
  bool _pinsApplied = false;
  String service = '';
  String payment = '';
  bool isDebt = false;

  /// م253 — سجلُّ توثيقٍ («مراجعة»): صفرٌ دائمٌ ⇒ لا قيمةَ تُحرَّر ولا
  /// طريقةَ دفعٍ ولا دَينَ. وتحديدُ الأسنان يبقى (قرارُ المالك).
  bool get _isDoc => isDocumentationOnly(service);

  bool showPhone2 = false;

  // ── نظام «التحاليل الثلاثية» — تحليلٌ واحدٌ ثابتُ الاسم والسعر (معزول مالياً) ──
  // التفعيل يظهر قائمة طريقة الدفع فقط — الاسم والسعر ثابتان من الإعدادات.
  bool hasAnalysis = false;
  String analysisPay = 'كاش';

  /// المريض المحدد — يُضبط فقط باختيار اقتراح صريح (سلوك الأصل)؛
  /// تغيير الاسم بعده يفكّ الربط.
  String selectedPatient = '';
  String selectedPatientId = '';
  Map<String, Object?>? _selectedRow;
  String? _selectionError;
  String _originalFileCode = '';

  void _clearVisitSelection() {
    selectedPatientId = '';
    _selectedRow = null;
    _selectionError = null;
  }

  bool _captureVisitSelection({String originalId = ''}) {
    _clearVisitSelection();
    try {
      _selectedRow = visitSelectionRow(
        ref.read(reposProvider),
        name: nameCtl.text,
        phone: phoneCtl.text,
        originalId: originalId,
        explicitSelection: true,
      );
      selectedPatientId = '${_selectedRow?['id'] ?? ''}';
      return true;
    } on ArgumentError catch (e) {
      _selectionError = '${e.message}';
      _snack(_selectionError!);
      return false;
    }
  }

  // تقرير الأسنان (وضع «تحديد الأسنان» كما في AddRecord.vue).
  bool hasReport = false;
  List<JMap> reportEntries = [];
  JMap reportMeta = {};

  // حقول المختبر للتركيبات.
  String labName = '';
  String prosType = '';

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _draftTimer?.cancel();
    _checkingRegistry?.cancel();
    for (final c in [
      nameCtl,
      fileCodeCtl,
      phoneCtl,
      phone2Ctl,
      amountCtl,
      firstPayCtl,
      labValueCtl,
      notesCtl,
      prosUnitsCtl,
      prosUnitPriceCtl,
    ]) {
      c.dispose();
    }
    _entryScroll.dispose();
    nameFocus.dispose();
    _desktopAmountFocus.dispose();
    super.dispose();
  }

  void _snack(String msg) => showAppToast(context, msg);

  /// onReportTgl + فتح الحوار: التفعيل يفتح المحدد؛ الإلغاء يمسح كل شيء.
  Future<void> _openReport() async {
    final result = await showToothReportDialog(
      context,
      entries: reportEntries,
      meta: reportMeta,
      teethOnly: true,
      patientName: nameCtl.text.trim(),
      patientPhone: phoneCtl.text.trim(),
      notation: ref.read(notationSystemProvider),
    );
    if (!mounted) return;
    setState(() {
      if (result == null) {
        hasReport = false;
        reportEntries = [];
        reportMeta = {};
      } else {
        reportEntries = result.entries;
        reportMeta = result.meta;
        hasReport = reportEntries.isNotEmpty;
      }
    });
  }

  /// onProsTypeChange — سعر النوع الافتراضي يملأ سعر الوحدة وقيمة المخبر.
  void _onProsTypeChange(List<JMap> labTypes) {
    JMap? sel;
    for (final t in labTypes) {
      if ('${t['name']}' == prosType) {
        sel = t;
        break;
      }
    }
    if (sel != null && jsTruthy(sel['defaultPrice'])) {
      prosUnitPriceCtl.text = formatEditableAmount(
        jsNumOr0(sel['defaultPrice']),
      );
      _onUnitsChange();
      return;
    }
    setState(() {});
  }

  /// onUnitsOrPriceChange — قيمة المخبر = وحدات × سعر الوحدة.
  void _onUnitsChange() {
    final units = jsNumOr0(prosUnitsCtl.text);
    final price = jsNumOr0(prosUnitPriceCtl.text);
    labValueCtl.text = formatEditableAmount((units == 0 ? 1 : units) * price);
    setState(() {});
  }

  /// بند 1 — تغييرُ المختبر يُحدّث الأنواعَ والسعرَ فوراً (توأم
  /// quick_visit_sheet الذي يعمل في ملفِّ المريض: قائمتُه تُقرأ من labName
  /// المختار — وهنا كانت تُقرأ من المختبرِ الافتراضيِّ الثابتِ فتبقى أنواعُ
  /// السابقِ ظاهرةً ومحدَّدة). [labTypes] = قائمةُ المختبرِ الجديدِ.
  /// النوعُ القديمُ الغريبُ عنها يُمسَح هو وسعرُه، والصالحُ فيها يُملأ
  /// بسعرِ الجديدِ فوراً. كلُّ مسارٍ يُعيد البناءَ (`_onUnitsChange` ينبض).
  void _onLabChanged(List<JMap> labTypes) {
    JMap? sel;
    for (final t in labTypes) {
      if ('${t['name']}' == prosType) {
        sel = t;
        break;
      }
    }
    if (prosType.isNotEmpty && sel == null) {
      prosType = '';
      prosUnitPriceCtl.clear();
      _onUnitsChange();
      return;
    }
    if (sel != null && jsTruthy(sel['defaultPrice'])) {
      prosUnitPriceCtl.text = formatEditableAmount(
        jsNumOr0(sel['defaultPrice']),
      );
      _onUnitsChange();
      return;
    }
    setState(() {});
  }

  void _applyDefaults(
    List<String> clinics,
    List<String> services,
    List<String> payments,
  ) {
    if (clinic.isEmpty && clinics.isNotEmpty) clinic = clinics.first;
    // م341 — التثبيتُ (جلسةُ التطبيق): يُطبَّق مرّةً عند بناء شاشةٍ **جديدة**
    // لا عند تعديل سجلٍّ قائم — فالتعديلُ يحمل تاريخَه وعيادتَه.
    if (!_pinsApplied && widget.editEntry == null) {
      _pinsApplied = true;
      final pins = ref.read(recordEntryPinsProvider);
      date = pins.startDate(date);
      clinic = pins.startClinic(clinics, clinic);
      // م443 — 🔴 يومُ العرض المفتوح يُثبَّت تلقائياً (بلاغ المالك 20-09):
      // «أضغط مرتين على دخل اليوم وأسحب ليومٍ سابق — التاريخ بزر + يتبعه،
      // لكن «حفظ وإضافة أخرى» تعيد اليومَ الحقيقي». الجذر: `initialDate`
      // يملأ الحقلَ عند الفتح فقط، وبعد الحفظ يرجع `startDate(today)` إلى
      // اليوم الحقيقي لأن pinDate لم يُفعَّل بيوم السحب. فالتاريخ المختار
      // (غير اليوم الحقيقي) يُثبَّت للجلسة: الإضافةُ التالية تفتح به وتبقى
      // عليه بعد كل حفظ — ويزول بإعادة التشغيل كباقي التثبيت (لا يُحفظ).
      final initial = widget.initialDate;
      if (initial != null && initial != getCurrentDate()) {
        final n = ref.read(recordEntryPinsProvider.notifier);
        final p = n.state;
        if (!p.pinDate || p.date != initial) {
          n.state = p.copyWith(pinDate: true, date: initial);
        }
      }
    }
    // م34 — المعالجة الافتراضية: آخر اختيار للمستخدم ← المُعدّة في
    // الإعدادات ← أول القائمة (توأم defaultService في الأصل).
    if (service.isEmpty && services.isNotEmpty) {
      service = defaultServiceFor(
        ref.read(localDbProvider),
        ref.read(appConfigProvider),
        services,
      );
    }
    if (payment.isEmpty && payments.isNotEmpty) payment = payments.first;
    // بند 1 — المختبرُ الافتراضيُّ (الإعدادات) يُملأ في النموذجِ الجديدِ
    // فيتبعُه النوعُ والسعرُ منذ الفتح (روحُ م430/ب: «نفسُ المختبرِ دائماً»)
    // — وتغييرُه يدوياً يُحدّث القائمةَ فوراً عبر _onLabChanged. التعديلُ
    // يحمل مختبرَ سجلِّه الأصليّ فلا يُمَسّ.
    if (labName.isEmpty && widget.editEntry == null) {
      final cfg = ref.read(appConfigProvider);
      final def = '${cfg['defaultLab'] ?? ''}'.trim();
      if (def.isNotEmpty && labsList(cfg).contains(def)) labName = def;
    }
  }

  bool _lastEditedPhone = false;

  void _identityChanged({required bool phone}) {
    _checkingRegistry?.cancel();
    _lastEditedPhone = phone;
    final linked = selectedPatient.isNotEmpty || selectedPatientId.isNotEmpty;
    if (linked &&
        phone2Ctl.text.isNotEmpty &&
        phone2Ctl.text == _selectedRow?['phone2']) {
      phone2Ctl.clear();
      showPhone2 = false;
    }
    _clearVisitSelection();
    selectedPatient = '';
    if (widget.editEntry == null &&
        !fileCodeEdited &&
        fileCodeCtl.text != _codeCandidate) {
      fileCodeCtl.text = _codeCandidate;
    }
    if (linked) setState(() {});
  }

  Widget _patientLookupButton() => TextButton.icon(
    key: const Key('entry-patient-search'),
    onPressed: _saving || clinic.isEmpty ? null : _chooseExistingPatient,
    style: TextButton.styleFrom(
      minimumSize: const Size(0, 32),
      padding: const EdgeInsets.symmetric(horizontal: 10),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    ),
    icon: const Icon(Icons.person_search_outlined, size: 19),
    label: const Text('بحث بالاسم أو الهاتف'),
  );

  void _changeClinic(String value) {
    if (clinic == value) return;
    _identityChanged(phone: false);
    setState(() => clinic = value);
  }

  Future<void> _chooseExistingPatient() async {
    if (_saving || clinic.isEmpty) return;
    FocusScope.of(context).unfocus();
    final scope = ref.read(syncContextProvider);
    final selectedClinic = clinic;
    final hit = await showDialog<PatientSearchHit>(
      context: context,
      builder: (_) => EntryPatientPicker(
        clinic: selectedClinic,
        initial: (_lastEditedPhone ? phoneCtl.text : nameCtl.text).trim(),
      ),
    );
    if (!mounted ||
        hit == null ||
        clinic != selectedClinic ||
        scope.isStaleEpoch ||
        !identical(scope, ref.read(syncContextProvider))) {
      return;
    }
    final row = ref.read(reposProvider).patients.getById(hit.id);
    if (row == null || arNorm('${row['name']}') != arNorm(hit.name)) {
      _snack('تغيّر الملف، أعد البحث');
      return;
    }
    setState(() {
      selectedPatient = nameCtl.text = '${row['name']}';
      phoneCtl.text = '${row['phone'] ?? ''}';
      phone2Ctl.text = '${row['phone2'] ?? ''}';
      showPhone2 = phone2Ctl.text.isNotEmpty;
      _lastEditedPhone = false;
      _selectedRow = Map<String, Object?>.from(row);
      selectedPatientId = hit.id;
      _selectionError = null;
      _refreshFileCode();
    });
    if (widget.horizontal && !_isDoc) _desktopAmountFocus.requestFocus();
    _snack('تم الربط بسجل المريض: ${hit.name}');
  }

  // ── المعلومات الطبية ──
  /// م96 — هاتف صف المريض المخزن (للمفتاح الهوياتي وقراءته الآمنة).
  String _patientRowPhone(String nm) =>
      '${ref.read(reposProvider).patients.getById(nm)?['phone'] ?? ''}';

  bool get _hasMedical {
    final nm = nameCtl.text.trim();
    if (selectedPatient.isEmpty || selectedPatient != nm) return false;
    final cfg = ref.read(appConfigProvider);
    // م96 — عزل هوياتي كامل: عيادة + هاتف (لا قراءة عارية بالاسم).
    final med = medicalScopedRead(
      cfg['patientMedical'],
      nm,
      clinic,
      phoneCtl.text,
      rowPhone: _patientRowPhone(nm),
    );
    return medicalHasData(med);
  }

  final _medicalAnchor = GlobalKey();

  Future<void> _openMedicalInfo() async {
    final nm = nameCtl.text.trim();
    if (nm.isEmpty) {
      _snack('أدخل اسم المريض أولاً');
      return;
    }
    final cfg = ref.read(appConfigProvider);
    final rowPhone = _patientRowPhone(nm);
    final saved = medicalScopedRead(
      cfg['patientMedical'],
      nm,
      clinic,
      phoneCtl.text,
      rowPhone: rowPhone,
    );
    // Restoring focus to the name field after a modal closes can scroll
    // the medical toggle underneath the phone's fixed save bar.
    FocusScope.of(context).unfocus();
    final epoch = ref.read(accountEpochProvider);
    final result = await showMedicalInfoDialog(
      context,
      patientName: nm,
      initial: saved is Map ? Map<String, Object?>.from(saved) : const {},
      conditions: medConditionsOf(cfg),
    );
    if (result == null ||
        !mounted ||
        epoch != ref.read(accountEpochProvider) ||
        ref.read(initialDataPendingProvider)) {
      return;
    }
    final repos = ref.read(reposProvider);
    final cur = Map<String, Object?>.from(ref.read(appConfigProvider));
    repos.settings.set('app.config', {
      ...cur,
      'patientMedical': medicalScopedWrite(
        cur['patientMedical'],
        nm,
        clinic,
        phoneCtl.text,
        result,
        rowPhone: rowPhone,
      ),
    });
    ref.read(configRevProvider.notifier).state++;
    // الإضافة الصريحة فعلٌ على هذا المريض ⇒ يصبح محدداً (سلوك الأصل).
    setState(() => selectedPatient = nm);
    _snack('تم حفظ المعلومات الطبية');
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final anchor = _medicalAnchor.currentContext;
      if (anchor != null) {
        Scrollable.ensureVisible(anchor, alignment: .5);
      }
    });
  }

  /// م90 — حارس السميّين: قبل حفظ زيارةٍ باسمٍ له وجودٌ سابق في العيادة
  /// المختارة، يوضَّح مصير الحفظ حين يكون الهاتف هو الفيصل — فلا يُنشأ
  /// سميٌّ بالخطأ ولا تُلحق زيارةُ سميٍّ جديد بملف مريضٍ قائم بصمت.
  ///
  ///  الحالات (بنفس قاعدة تقسيم م90 حرفياً):
  ///  • اسمٌ جديد كلياً، أو هاتفٌ مطابق لهوية قائمة، أو إضافة هاتفٍ أول
  ///    لمريض بلا هاتف ⇒ حفظٌ صامت (لا حوار).
  ///  • هاتفٌ فارغ والاسم القائم له هاتف ⇒ اختيار صريح، لا إلحاق بالاسم.
  ///  • هاتفٌ مختلف عن كل هواتف الاسم ⇒ حوار: سيُنشأ مريض جديد مستقل.
  Future<bool> _confirmTwinIdentity() async {
    final nm = nameCtl.text.trim();
    if (nm.isEmpty || selectedPatientId.isNotEmpty) return true;
    final repos = ref.read(reposProvider);
    // م189 — الهاتف المكتوب يُقارَن بهويات الصفوف، وهي **قانونية**
    // (normPhone) — فيجب تطبيعه بنفس الدالة. كان بأرقامه الخام فبقي صفر
    // البدء، فما طابق أبداً هويةَ مريضٍ قائم ⇒ حوار «سميّ جديد» كذباً
    // للمريض نفسه.
    final typedPhone = normPhone(phoneCtl.text);
    // م470 — تركيباتُ الاسم بالفهرس (مجموعةٌ أعمّ) بدل الجدول كاملاً، والشرطُ
    // الأصليُّ أدناه يحكم عليها كما هو.
    final twinPros = twinProstheticsSuperset(repos, nm);
    final rows = <Map<String, Object?>>[
      for (final r in repos.records.getByPatient(nm))
        if ('${r['clinic'] ?? ''}' == clinic) r,
      for (final p in twinPros)
        if ('${p['patient_name'] ?? p['name'] ?? ''}' == nm &&
            '${p['clinic'] ?? ''}' == clinic)
          p,
      for (final d in repos.debts.getDebtsByPatient(nm))
        if ('${d['clinic'] ?? ''}' == clinic) d,
    ];
    if (rows.isEmpty) return true;
    // م181 — قرار التوأمة بالحلّال الموروث: دفعةُ ما قبل م181 بلا هاتفٍ
    // تُحلّ لهوية أصلها فلا تُحسب «بلا هاتف» زوراً.
    // م470 — الفهرسُ نفسُه على إغلاق روابط الصفوف لا على الجداول كاملةً.
    final phones = distinctIdentityPhones(
      rows,
      twinIdentityIndex(repos, rows, twinPros),
    );

    if (typedPhone.isEmpty) {
      if (phones.isEmpty) return true; // كلاهما بلا هاتف — نفس الملف كما كان.
      _snack(
        'الهاتف فارغ ويوجد ملف بهذا الاسم وله هاتف — اختر المريض صراحة وأكّد هاتفه قبل حفظ الزيارة',
      );
      return false;
    }
    if (phones.isEmpty || phones.contains(typedPhone)) return true;
    return _twinDialog(
      'يوجد مريض بهذا الاسم في هذه العيادة برقم هاتف مختلف.\n\n'
      'بالمتابعة ستُنشأ بطاقة مريضٍ جديدة مستقلة مميّزة بهذا الرقم — '
      'وإن كان نفس المريض فارجع وصحّح رقم الهاتف.',
      proceedLabel: 'إنشاء مريض جديد',
    );
  }

  Future<bool> _twinDialog(
    String message, {
    required String proceedLabel,
  }) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Row(
          children: [
            Icon(
              Icons.people_alt_rounded,
              size: 16,
              color: GlassColors.of(context).goldDark,
            ),
            SizedBox(width: 6),
            Text(
              'اسم مكرر في العيادة',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w800,
                color: GlassColors.of(context).goldDark,
              ),
            ),
          ],
        ),
        content: Text(
          message,
          style: const TextStyle(fontSize: 12.5, height: 1.7),
        ),
        actions: [
          TextButton(
            key: const Key('twin-cancel'),
            onPressed: () => Navigator.pop(context, false),
            child: const Text('رجوع', style: TextStyle(fontSize: 12.5)),
          ),
          FilledButton(
            key: const Key('twin-proceed'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(proceedLabel, style: const TextStyle(fontSize: 12.5)),
          ),
        ],
      ),
    );
    return ok == true;
  }

  /// م96 — الحاسبة المصغرة من داخل حالة النموذج (توأم _openCalculator في
  /// الزيارة السريعة حرفياً): إلغاء تركيز الكيبورد ثم فتح الحوار بسياق
  /// النموذج نفسه وإدراج الناتج في حقل القيمة — كان الاستدعاء عبر مفتاح
  /// عام من ترويسة الورقة فلا يُدرج (بلاغ ما بعد 94).
  Future<void> _openCalcInsert() async {
    FocusManager.instance.primaryFocus?.unfocus();
    final v = await showMiniCalculator(context);
    if (v != null && mounted) {
      setState(
        () => amountCtl.text = v == v.roundToDouble()
            ? v.toStringAsFixed(0)
            : '$v',
      );
    }
  }

  /// م341 — يُحدّث حالةَ الجلسة بما هو مثبَّت (التاريخُ/العيادةُ الحاليان)
  /// كي تستعيدَه الشاشةُ التاليةُ بعد الإغلاق وإعادةِ الفتح.
  void _syncPins() {
    final n = ref.read(recordEntryPinsProvider.notifier);
    final p = n.state;
    if (p.pinDate && p.date != date) n.state = n.state.copyWith(date: date);
    if (p.pinClinic && p.clinic != clinic) {
      n.state = n.state.copyWith(clinic: clinic);
    }
  }

  void _togglePinClinic() {
    final n = ref.read(recordEntryPinsProvider.notifier);
    final on = !n.state.pinClinic;
    n.state = n.state.copyWith(pinClinic: on, clinic: on ? clinic : '');
    setState(() {});
  }

  /// مشبكُ تثبيتِ العيادة — ذهبيٌّ مملوءٌ حين مثبَّت، رماديٌّ مفرَّغٌ حين لا.
  /// (بند 2 — مشبكُ التاريخِ أُزيل: التاريخُ يبقى دائماً للنموذجِ التالي.)
  Widget _pinBtn({required bool date}) {
    final pins = ref.watch(recordEntryPinsProvider);
    final on = pins.pinClinic;
    return IconButton(
      key: const Key('rec-pin-clinic'),
      tooltip: on
          ? 'العيادةُ مثبَّتة — اضغط للإطلاق'
          : 'تثبيتُ هذه العيادة للإدخالات التالية',
      visualDensity: VisualDensity.compact,
      onPressed: _togglePinClinic,
      icon: Icon(
        on ? Icons.push_pin_rounded : Icons.push_pin_outlined,
        size: 17,
        color: on ? GlassColors.of(context).gold : GlassColors.of(context).mut,
      ),
    );
  }

  /// «حفظ وإضافة أخرى» — يحفظ ولا يُغلق، ويُعيد التركيزَ إلى الاسم.
  Widget _saveMoreBtn({bool fullWidth = true}) => OutlinedButton.icon(
    key: const Key('rec-save-more'),
    onPressed: _saveDisabled ? null : () => _save(keepOpen: true),
    style: OutlinedButton.styleFrom(
      foregroundColor: (widget.horizontal || GlassColors.active(context)
          ? GlassColors.of(context).brandText
          : GlassColors.of(context).brand700),
      backgroundColor: GlassColors.of(context).brand600.withValues(alpha: .05),
      side: BorderSide(
        color: GlassColors.of(context).brand600.withValues(alpha: .35),
      ),
      // 🔴 Size.fromHeight = عرضٌ لا نهائيّ: داخل Row (التخطيطُ الأفقيّ)
      //    يرمي performLayout — وقع فعلاً في أوّل تشغيلٍ لشاهد المكتب.
      minimumSize: fullWidth ? const Size.fromHeight(46) : const Size(0, 46),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    icon: const Icon(Icons.playlist_add_rounded, size: 18),
    label: const Text(
      'حفظ وإضافة أخرى',
      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800),
    ),
  );

  SaveRecordInput _formInput({String incomeDay = ''}) => SaveRecordInput(
    selectedPatientId: selectedPatientId,
    expectedFileCode: widget.editEntry == null
        ? fileCodeCtl.text
        : _originalFileCode,
    fileCodeEdited: fileCodeEdited,
    incomeDate: incomeDay,
    name: nameCtl.text,
    date: date,
    amount: jsNumOr0(amountCtl.text),
    clinic: clinic,
    service: service,
    payment: payment,
    isDebt: isDebt,
    firstPay: jsNumOr0(firstPayCtl.text),
    phone: phoneCtl.text.trim(),
    phone2: phone2Ctl.text.trim(),
    notes: notesCtl.text.trim(),
    labValue: jsNumOr0(labValueCtl.text),
    labName: labName,
    prosType: prosType,
    prosUnits: jsNumOr0(prosUnitsCtl.text) == 0
        ? 1
        : jsNumOr0(prosUnitsCtl.text),
    prosUnitPrice: jsNumOr0(prosUnitPriceCtl.text),
    report: hasReport && reportEntries.isNotEmpty
        ? {'entries': reportEntries, 'meta': reportMeta}
        : null,
    analysis: triAnalysisFor(
      creating: widget.editEntry == null,
      checked: hasAnalysis,
      cfg: ref.read(appConfigProvider),
      payment: analysisPay,
    ),
  );

  Future<void> _save({bool keepOpen = false}) async {
    // يشمل الاختصارات والاستدعاءات القديمة، لا تعطيل الزر المرئي وحده.
    if (_saving ||
        ref.read(initialDataPendingProvider) ||
        ref.read(subscriptionReadOnlyProvider)) {
      return;
    }
    if (!checkMoneyInput(context, [
      amountCtl.text,
      if (isDebt) firstPayCtl.text,
      if (isProsthetic(service)) ...[labValueCtl.text, prosUnitPriceCtl.text],
    ])) {
      return;
    }
    final epoch = ref.read(accountEpochProvider);
    _flushDraft();
    EntryWorkspace.savingVisit(context, true);
    setState(() => _saving = true);
    var committed = false;
    var warning = '';
    void followUp(VoidCallback action) {
      try {
        action();
      } catch (e, s) {
        recordError(e, s, context: 'add_record:committed_follow_up');
        warning = [
          if (warning.isNotEmpty) warning,
          'تعذّر إكمال بعض الخطوات اللاحقة — لا تُعد إدخال الزيارة',
        ].join('. ');
      }
    }

    void savedMessage(String message) {
      if (mounted) {
        _snack(warning.isEmpty ? message : 'تم الحفظ — $message. $warning');
      }
    }

    try {
      _syncPins();
      // تحقق نقي قبل الشبكة أو الحوارات، ثم يُعاد على المدخل النهائي.
      Object identity() => (
        nameCtl.text,
        phoneCtl.text,
        phone2Ctl.text,
        selectedPatientId,
        clinic,
        date,
        hasAnalysis,
      );
      final checkedIdentity = identity();
      final initialError = validateRecordInput(_formInput());
      if (initialError != null) {
        _snack(initialError);
        return;
      }
      // م167/ب — رقم هاتف ناقص (غير فارغ وأقل من 10 أرقام) يوقف الحفظ؛
      // الفارغ يمر كما كان (الحقل اختياري — لا كسر للبيانات القديمة).
      for (final ctl in [phoneCtl, phone2Ctl]) {
        final digits = ctl.text.replaceAll(RegExp(r'[^0-9]'), '');
        if (digits.isNotEmpty && digits.length < 10) {
          _snack('⚠ رقم الهاتف ناقص — الصيغة 09XXXXXXXX');
          return;
        }
      }
      // م149 — قاعدة تكرار التحليل: إن كانت علامة «التحاليل الثلاثية» مؤشَّرة
      // والمريض ممنوعاً (لم تمضِ المدة المضبوطة منذ آخر تحليل) يتوقف الحفظ
      // **كله** برسالة الخطأ حتى يزيل المستخدم العلامة — قرار المالك الصريح.
      {
        final cfg = ref.read(appConfigProvider);
        final wouldWriteAnalysis =
            widget.editEntry == null &&
            hasAnalysis &&
            triAnalysesEnabled(cfg) &&
            triAnalysesPrice(cfg) > 0;
        if (wouldWriteAnalysis) {
          // م187 — البوابة بدرجتيها: حجبٌ قاطع للهوية المؤكَّدة (نفس
          // الهاتف/المعرّف في أي عيادة بالمركز)، وتحذيرٌ قابل للتجاوز حين
          // يكون التطابق بالاسم وحده بلا هاتفٍ مميِّز.
          if (!await passTriGate(
            context,
            ref,
            patientName: nameCtl.text.trim(),
            clinic: clinic,
            phone: phoneCtl.text.trim(),
          )) {
            return;
          }
        }
      }
      if (!mounted) return;
      final repos = ref.read(reposProvider);
      if (widget.editEntry == null &&
          selectedPatientId.isEmpty &&
          syncFlags.fastFirstSync &&
          !localPatientNameExists(repos, nameCtl.text)) {
        try {
          if (ref.read(onlineProvider)) {
            final tp = ref.read(transportProvider);
            if (tp case final RegistryMatchTransport registry) {
              final scope = ref.read(syncContextProvider);
              final token = _checkingRegistry = PatientSearchCancellation();
              try {
                final matches = await registry
                    .registryMatch(nameCtl.text, cancellation: token)
                    .timeout(const Duration(seconds: 6));
                if (!mounted ||
                    token.isCancelled ||
                    scope.isStaleEpoch ||
                    epoch != ref.read(accountEpochProvider) ||
                    identity() != checkedIdentity ||
                    !identical(repos, ref.read(reposProvider))) {
                  return;
                }
                if (matches.isNotEmpty) mergePage(scope, matches);
              } catch (_) {
                if (mounted && !token.isCancelled && !scope.isStaleEpoch) {
                  _snack(
                    'تعذّر التحقق من الملف. أعد الحفظ أو اختر الملف من البحث',
                  );
                }
                return;
              } finally {
                token.cancel();
                _checkingRegistry = null;
              }
            } else if (tp case final ColdPatientReadTransport coldTp) {
              await consultServerForNewPatient(
                repos,
                name: nameCtl.text,
                confirmedAbsent: true,
                searchServer: (q) async {
                  if (isColdNameSearchEnabled()) {
                    return ref
                        .read(syncEngineProvider)
                        .searchColdPatientsNow(q);
                  }
                  final scope = ref.read(syncContextProvider);
                  final raw = await coldTp
                      .searchPatientsByName(q)
                      .timeout(const Duration(seconds: 6));
                  if (!mounted ||
                      scope.isStaleEpoch ||
                      epoch != ref.read(accountEpochProvider)) {
                    return [];
                  }
                  if (raw.isNotEmpty) {
                    mergePage(scope, raw);
                  }
                  return [for (final pr in raw) reconstruct(pr)];
                },
              );
              if (!mounted) return;
            }
          }
        } catch (_) {
          // أفضل جهد: تعذّر الاستعلام السحابي لا يوقف الحفظ المحلي.
        }
      }
      if (!mounted || epoch != ref.read(accountEpochProvider)) return;
      if (identity() != checkedIdentity) {
        _snack('تغيّرت بيانات الزيارة أثناء التحقق. راجعها ثم احفظ مجددًا');
        return;
      }
      // م90 — حارس السميّين قبل أي كتابة.
      if (!await _confirmTwinIdentity()) return;
      if (!mounted) return;
      // م101/م117 — يوم احتساب الإيراد:
      //  • إضافةٌ جديدة، أو تعديلٌ **غيّر التاريخ** فعلاً ⇒ يُسأل «أين يُحسب؟».
      //  • تعديلٌ بلا تغيير تاريخ ⇒ يُحتفظ بيوم الاحتساب الأصلي بلا سؤال
      //    (فلا يُزعَج الطبيب ولا يضيع اختيار «السجلات والمالية فقط»).
      final String incomeDay;
      final e = widget.editEntry;
      if (e != null && date == '${e['date'] ?? ''}') {
        incomeDay =
            '${e['incomeDate'] ?? ''}'; // الأصلي كما هو (قد يكون فارغاً/none).
      } else {
        final asked = await askIncomeDay(context, date);
        if (asked == null || !mounted) return;
        incomeDay = asked;
      }
      // م104/م117 — اليوم الفعلي للاحتساب مقفول؟ تنبيه ومتابعة بالتأكيد.
      // «none» خارج كل جداول اليوم فلا يُحرَس؛ الفارغ يعني تاريخ السجل.
      final guardDay = (incomeDay.isNotEmpty && incomeDay != kNoIncomeDay)
          ? incomeDay
          : (incomeDay == kNoIncomeDay ? '' : date);
      // Moving a posted entry affects both days. Confirm each closed day
      // once, even if the replacement is excluded from daily income.
      final originalIncome = '${e?['incomeDate'] ?? ''}';
      final originalDay = originalIncome.isEmpty
          ? '${e?['date'] ?? ''}'
          : originalIncome;
      for (final day in {
        if (e != null && originalDay != kNoIncomeDay) originalDay,
        guardDay,
      }) {
        if (!mounted || epoch != ref.read(accountEpochProvider)) return;
        if (!await confirmClosedDayWrite(context, repos.settings, day)) return;
      }
      if (!mounted) return;
      if (ref.read(initialDataPendingProvider) ||
          epoch != ref.read(accountEpochProvider) ||
          !identical(repos, ref.read(reposProvider))) {
        return;
      }
      final config = ref.read(appConfigProvider);
      if (_selectionError != null) throw ArgumentError(_selectionError);
      Map<String, Object?>? exactRow;
      if (selectedPatientId.isEmpty) {
        // Even the legacy name-only suggestion UI must not silently select
        // the first of two registry rows with the same name and phone.
        exactRow = visitSelectionRow(
          repos,
          name: nameCtl.text,
          phone: phoneCtl.text,
        );
      }
      final exactCode = '${exactRow?['file_code'] ?? ''}'.trim();
      if (widget.editEntry == null && !fileCodeEdited && exactCode.isNotEmpty) {
        // A typed identity can resolve a custom id only on this deep read;
        // its real code wins over an unrelated legacy-name fallback/candidate.
        fileCodeCtl.text = exactCode;
      } else {
        _refreshFileCode(deep: true);
      }
      final input = _formInput(incomeDay: incomeDay);
      final err = validateRecordInput(input);
      if (err != null) {
        _snack(err);
        return;
      }

      // ═══ م100 — وضع التعديل: إنشاء البديل أولاً ثم حذف الأصل ═══
      // الترتيب مقصود: فشلُ الإنشاء يُبقي الأصل سليماً (لا فقدان)؛
      // كلاهما في معاملة واحدة: فشل أي خطوة يُبقي الأصل بلا بديل.
      if (widget.editEntry != null) {
        preflightSaveRecord(repos, input);
        final edit = _edit!;
        final oldId = edit.id;
        if (_openingStaff != _staffKey() || _openingEpoch != epoch ||
            !ref.read(clinicMutationAllowedProvider) ||
            !ref.read(writableClinicsProvider).contains(edit.clinic) ||
            !ref.read(writableClinicsProvider).contains(input.clinic) ||
            !gateStaff(context, 'records.edit')) {
          throw ArgumentError('تغيّرت صلاحية التعديل. أعد فتح الزيارة.');
        }
        repos.db.transaction(() {
          final receipts = edit.check(repos);
          final res = saveNewRecord(repos, config, input);
          edit.relink(repos, receipts, res, input.clinic);
          final removed = deleteEntryCascade(
            repos,
            config,
            id: oldId,
            replacing: true,
            source: widget.editKind == 'p' ? 'p' : 'r',
          );
          if (removed == 0) throw ArgumentError('تعذّر استبدال السجل الأصلي.');
          if (_draftEnabled) {
            if (!_draftCurrent) throw ArgumentError('تغيّرت الجلسة، أعد فتح الزيارة.');
            _draft!.consume();
          }
          recordAudit(
            repos.db,
            action: 'record.replace',
            entity: widget.editKind == 'p' ? 'prosthetics' : 'records',
            entityId: res.entryId,
            detail: {'note': 'تعديل من الرئيسية', 'replaced': oldId},
          );
        });
        committed = true;
        _draftEnabled = false;
        _resetDraft();
        followUp(() => ref.read(patientsRevProvider.notifier).state++);
        followUp(() => ref.read(financeRevProvider.notifier).state++);
        followUp(() => widget.onSaved?.call());
        savedMessage('تم تعديل السجل');
        return;
      }

      final result = saveNewRecord(
        repos,
        config,
        input,
        onCommit: _draftEnabled ? () {
          if (!_draftCurrent) throw ArgumentError('تغيّرت الجلسة، أعد فتح الزيارة.');
          _draft!.consume();
        } : null,
      );
      _resetDraft();
      committed = true;
      warning = result.followUpWarning;
      var message = result.message;
      // m399: only assign an uncoded file after the prewrite identity guard
      // succeeds. A rejection must never reach assignment or success UI.
      followUp(() {
        final codeOut = applyFileCodeAfterSave(
          repos,
          name: input.name,
          phone: input.phone,
          patientId: result.patientId,
          typed: fileCodeCtl.text,
          edited: fileCodeEdited,
          fingerprint: HardwareId.raw ?? '',
        );
        // 🔴 **ولا تُغيَّر رسالةُ الحفظ حين لا شيءَ يُقال.** ألحقتُ الرقمَ
        //  بها أوّلاً فكسرتُ نصّاً تعتمده اختباراتٌ قائمة (م90) — والأهمُّ
        //  أنّ الرقمَ **مرئيٌّ في الحقلِ قبل الحفظ** أصلاً، فإلحاقُه ضجيجٌ.
        //  ⇒ لا يُقال شيءٌ إلا حين يختلف الواقعُ عمّا رآه المستخدم.
        if (codeOut.message.isNotEmpty) message = codeOut.message;
      });
      // م34 — تذكّر آخر معالجة اختارها المستخدم (تفضيل محلي فوري).
      followUp(() => rememberTreatment(ref.read(localDbProvider), service));
      followUp(() => ref.read(patientsRevProvider.notifier).state++);
      followUp(() => ref.read(financeRevProvider.notifier).state++);
      // نموذج سيُغلق: لا نولّد مرشحاً لنموذج تالٍ سيُرمى فوراً.
      if (keepOpen || widget.onSaved == null) {
        followUp(() {
          setState(() {
            if (widget.horizontal && keepOpen) _savedInSession++;
            nameCtl.clear();
            phoneCtl.clear();
            phone2Ctl.clear();
            // م390 — الرقمُ التالي للمريض القادم، وعلمُ التعديل يُصفَّر.
            fileCodeEdited = false;
            fileCodeCtl.clear();
            amountCtl.clear();
            firstPayCtl.clear();
            labValueCtl.clear();
            notesCtl.clear();
            isDebt = false;
            showPhone2 = false;
            selectedPatient = '';
            _clearVisitSelection();
            _lastEditedPhone = false;
            // بند 2 — التاريخُ المختارُ يبقى كما هو للنموذجِ التالي دائماً
            // (كان يعود إلى اليوم/المثبَّت فيُضطر العاملُ لإعادةِ اختيارِ يومٍ
            // سابقٍ مع كلِّ حفظ). فالدبوسُ صار بلا وظيفةٍ وأُزيل من الحقل —
            // والتثبيتُ عند الفتحِ الجديدِ (جلسةُ التطبيق) كما هو.
            hasReport = false;
            reportEntries = [];
            reportMeta = {};
            labName = '';
            prosType = '';
            prosUnitsCtl.text = '1';
            prosUnitPriceCtl.clear();
            // نظام «التحاليل الثلاثية» — تصفير حالة التحليل بعد الحفظ.
            hasAnalysis = false;
            analysisPay = 'كاش';
          });
          _codeCandidate = ''; // يُعاد حسابُه بعد أن استُهلك رقمُ هذه الزيارة
          _refreshFileCode(deep: true); // مرشَّحُ المريض القادم
          if (_draftEnabled && _draftSource.isNotEmpty) {
            _draftEnabled = false;
            for (final c in _draftFields.values) {
              c.removeListener(_queueDraft);
            }
            WidgetsBinding.instance.removeObserver(this);
            unawaited(_startDraft());
          }
          if (_entryScroll.hasClients) _entryScroll.jumpTo(0);
          nameFocus.requestFocus();
        });
      }
      // في الورقة السفلية: تُغلق بعد حفظٍ ناجح (جدول الدخل يتحدّث عبر
      // patientsRevProvider). خارج الورقة (onSaved == null) لا أثر.
      if (!keepOpen) followUp(() => widget.onSaved?.call());
      savedMessage(message);
    } on ArgumentError catch (e, s) {
      // تحقّق مدخلات — رسالة عربية جاهزة للمستخدم.
      if (committed) {
        recordError(e, s, context: 'add_record:committed_ui');
        if (mounted) {
          _snack(
            'تم الحفظ — تعذّر إكمال الخطوات اللاحقة. لا تُعد إدخال الزيارة',
          );
        }
      } else if (mounted) {
        _snack('${e.message}');
      }
    } catch (e, s) {
      // م77 — كان هذا المسار **مفتوحاً**: `on ArgumentError` وحده يلتقط
      // أخطاء التحقق، بينما `saveNewRecord` يفتح معاملة SQLite. فقرصٌ
      // ممتلئ أو قاعدة مغلقة أو خرق قيد يرمي `StateError`/`SqliteException`
      // كان يمرّ بلا التقاط، فتبتلعه المنطقة صامتاً **ويظنّ الطبيب أن
      // الزيارة حُفظت**. في سجلّ طبي، كتابةٌ يُظَنّ أنها نجحت أخطر بكثير
      // من كتابة تفشل بصوت عالٍ.
      //
      // المعاملة نفسها ذرّية (نقاط حفظ متداخلة) فلا صفّ نصفيّ على القرص —
      // الناقص كان إبلاغ المستخدم وتسجيل الأثر، لا سلامة البيانات.
      recordError(e, s, context: 'add_record:_save');
      if (mounted) {
        _snack(
          committed
              ? 'تم الحفظ — تعذّر إكمال الخطوات اللاحقة. لا تُعد إدخال الزيارة'
              : 'تعذّر الحفظ — لم تُسجَّل الزيارة. أعد المحاولة',
        );
      }
    } finally {
      if (mounted) {
        EntryWorkspace.savingVisit(context, false);
        setState(() => _saving = false);
      } else {
        _saving = false;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    // م192/ب — خيارات الإضافة تقتصر على العيادات القابلة للكتابة: عيادةٌ
    // قراءة-فقط (بعد تخفيض الخطة) لا تظهر في زرّ «+» إطلاقاً — هاتفاً
    // وسطح مكتب (هذه الشاشة تخدم النسختين). الصدّ الفعلي في طبقة الكتابة.
    final clinics = ref.watch(writableClinicsProvider);
    final config = ref.watch(appConfigProvider);
    // م253 — بلا المخفيّة (الإخفاءُ يمسّ قائمةَ الاختيار وحدَها).
    final services = visibleServices(config);
    final payments = (config['payments'] is List)
        ? (config['payments'] as List).map((e) => '$e').toList()
        : const <String>['كاش', 'تحويل'];
    _applyDefaults(clinics, services, payments);
    if ((_draftStarted || _edit != null) && !_saving) _queueDraft();

    final cur = ref.watch(currencyProvider);
    final n = formatNumber;
    final pros = isProsthetic(service);
    // إشعارٌ بصري بحت للوح المرسى: أقسامٌ مفتوحة (دين/تركيبات) ⇒ توسّع
    // تلقائي. بعد الإطار (لا داخل البناء) فلا setState-during-build، ولا
    // أثر على أي حقل/منطق. الهاتف لا يمرّر onExpandedContent فلا يتأثر.
    if (widget.onExpandedContent != null) {
      // نظام «التحاليل» — منطقة التحليل المنبسطة تحتاج مساحةً أيضاً.
      final needsRoom = isDebt || pros || hasAnalysis;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.onExpandedContent!(needsRoom);
      });
    }
    final amount = jsNumOr0(amountCtl.text);
    final lab = jsNumOr0(labValueCtl.text);
    final prosNet = (amount - lab).clamp(0, double.infinity);
    // النسبة الحية للمعاينة فقط — الحفظ يجمّد لقطته الخاصة.
    final prosPctLive = resolveDoctorPct(
      config,
      clinic: clinic,
      service: service,
      isPros: true,
      effectiveDate: date,
    );
    final prosDocShare = prosNet * (prosPctLive / 100);
    final prosClinShare = prosNet * ((100 - prosPctLive) / 100);

    // م167 — النمط الناعم الموحد (م163): تعبئة خافتة + حد شعري + زوايا
    // 12 + تركيز بلون العلامة — نظام واحد لكل الحقول في النسختين.
    OutlineInputBorder fieldBorder(Color color, [double w = 1]) =>
        OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: color, width: w),
        );
    // م436 — 🔴 نصوص الحقول تتوسّط دائماً (قرار المالك: «خلي النصوص تتوسط
    // داخل مربعات الإدخال والاختيار بشكل دائم — بدءاً من التاريخ»).
    // alignLabelWithHint لا يكفي: التوسيط نصيٌّ لا إطاريّ — فنوسّم dec
    // ونفرض textAlign.center على الحقول التي تقرؤه (انظر الاستعمالات).
    // م441 — 🔴 ارتفاعٌ موحّد لكل الحقول: `isDense` يجعل القوائم المنسدلة
    // أقصر من حقول النص (لقطة المالك: العيادة أطول من التاريخ، وطريقة الدفع
    // من المعالجة). constraints تفرض 46px داخلياً فتتساوى الأنواع كلها.
    InputDecoration dec(String hint) => InputDecoration(
      hintText: hint,
      hintStyle: TextStyle(
        fontSize: 12.5,
        color: GlassColors.of(context).faint,
      ),
      isDense: true,
      constraints: const BoxConstraints(minHeight: 46),
      filled: true,
      fillColor: GlassColors.active(context)
          ? GlassColors.of(context).surface2
          : GlassColors.of(context).ink.withValues(alpha: .038),
      contentPadding: EdgeInsets.symmetric(
        horizontal: 12,
        vertical: GlassColors.active(context) ? 8 : 13,
      ),
      enabledBorder: fieldBorder(GlassColors.of(context).line, .8),
      focusedBorder: fieldBorder(GlassColors.of(context).brand600, 1.4),
      border: fieldBorder(GlassColors.of(context).line, .8),
    );
    // م167/ب — ملصق عائم داخل الحقل (للأقسام المتمددة: تركيبات/دين).
    InputDecoration vdec(String label, {String hint = ''}) =>
        dec(hint).copyWith(
          labelText: label,
          floatingLabelBehavior: FloatingLabelBehavior.always,
          floatingLabelStyle: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w800,
            color: GlassColors.of(context).brandText,
          ),
        );
    // م167 — إيقاع موحد: ملصق 10.5 فوق الحقل وارتفاع ثابت 46 لكل صف.
    Widget labeled(String label, Widget field) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w800,
              color: GlassColors.of(context).mut,
            ),
          ),
        ),
        // م419 — 🔴 قصُّ الخطِّ العربي (بلاغُ المالك بصورة): «حشو عصب خلفي»
        // و«كاش» كانا يُقصّان من الأسفل داخل خانة الاختيار/الإدخال في
        // «زيارة جديدة». الجذر: الوضع الكلاسيكي قفل الحقلَ على ارتفاعٍ ثابت
        // 46px، والخطُّ العربي بارتفاعِ سطرٍ أكبر (ياء/حاء تَهبط تحت الأساس)
        // يفيض فيُقصّ. العلاج: ارتفاعٌ أدنى 46 يتمدّد مع المحتوى في **الوضعين**
        // — بلا قفلٍ ثابت. الورقة الخارجية تتمرّر فلا ينكسر التخطيط.
        // م441 — الحقل يملأ عرض خليته دائماً: كانت ConstrainedBox تسمح
        // للمحتوى بأن يضيق (القوائم المنسدلة تنكمش يميناً دون اليسار)،
        // فيختلف موضعها الأفقي عن توأمها. width: double.infinity يجعل
        // بداية ونهاية كل مربع على خطّ توأمه حرفياً.
        ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: 46,
            minWidth: double.infinity,
          ),
          child: field,
        ),
      ],
    );

    // ═══ التخطيط الأفقي متعدد الأعمدة (لوح الكمبيوتر المرسى فقط) ═══
    // فرعٌ جديد معزول تماماً: يوزّع نفس الحقول (بمفاتيحها ومنطقها حرفياً)
    // على أعمدةٍ أفقية بدل القائمة العمودية. الهاتف/الشاشة الكاملة
    // (horizontal:false الافتراضي) لا يمرّان به إطلاقاً.
    if (widget.horizontal) {
      return _horizontalBody(
        context: context,
        clinics: clinics,
        services: services,
        payments: payments,
        config: config,
        cur: cur,
        n: n,
        pros: pros,
        prosNet: prosNet,
        prosPctLive: prosPctLive,
        prosDocShare: prosDocShare,
        prosClinShare: prosClinShare,
        dec: dec,
        labeled: labeled,
      );
    }

    if (widget.compact) {
      return _phoneBody(
        clinics: clinics,
        services: services,
        payments: payments,
        config: config,
        cur: cur,
        pros: pros,
        prosNet: prosNet,
        prosPctLive: prosPctLive,
        prosDocShare: prosDocShare,
        prosClinShare: prosClinShare,
      );
    }

    // Only the standalone screen renders the daily totals.
    ref.watch(patientsRevProvider);
    // م312/ي-9ب — هذه الشاشةُ لا تعرض من الجداول إلا **أرقامَ اليوم**
    // (`todayPatients` · `todayIncome` · `todayDebt`)، فتقرأ **يومَها**.
    // والاختيارُ هنا في الشاشة لا في مزوّدٍ وسيط (درسُ م303).
    final tb = ref.watch(scopedDayReadsProvider)
        ? ref.watch(dayTablesProvider)
        : dayTablesFromFull(ref.watch(moneyTablesProvider));
    final records = tb.records;
    final prosthetics = tb.prosthetics;
    final debts = tb.debts;

    final tPatients = todayPatients(records, prosthetics);
    final tIncome = todayIncome(records, prosthetics, debts);
    final tDebt = todayDebt(debts);

    // م94 — المضغوط (ورقة الإدخال): قائمة منكمشة بلا تمرير ذاتي — التمرير
    // كله للتمريرة الخارجية الواحدة في الورقة (توأم الزيارة السريعة)،
    // وبلا حشوة جانبية (الورقة توفّر 16 من الجانبين).
    return ListView(
      controller: widget.scrollController,
      shrinkWrap: widget.compact,
      physics: widget.compact ? const NeverScrollableScrollPhysics() : null,
      padding: widget.compact
          ? EdgeInsets.zero
          : const EdgeInsets.fromLTRB(14, 8, 14, 90),
      children: [
        // ═══ م96: ترويسة الورقة داخل النموذج — العنوان + زر الحاسبة ═══
        //     (توأم ترويسة الزيارة السريعة؛ الحاسبة بحالة النموذج نفسها
        //      فتُدرج ناتجها في حقل القيمة مباشرة.)
        // ══════════════════════════════════════════════════════════════
        //  م392 — ترويسةُ الورقة: **العنوان · رقمُ الملفّ · الحاسبة** في
        //  سطرٍ واحدٍ متوازن (طلبُ المالك بصورةٍ ومستطيلٍ أحمر)
        // ══════════════════════════════════════════════════════════════
        //
        //  ① رقمُ الملفّ انتقل إلى **الفراغ في وسط الترويسة** — بلا سطرِ
        //     الشرحِ الذي كان بجانبه.
        //  ② والعنوانُ صار على **مستوى المربّع تماماً** بأقصى اليمين،
        //     **وحُذف الشرحُ تحته** («كل خيارات الإدخال — تُحفظ فوراً»).
        //
        //  🔴 وهذا يوفّر سطراً كاملاً من ارتفاع الورقة أيضاً — والورقةُ
        //  على الهاتف تُزاحمها لوحةُ المفاتيح، فكلُّ سطرٍ يُوفَّر مكسب.
        // ═══ م435 — ترويسة الورقة بقرار المالك (19-09): ═══
        //  • العنوانُ أقصى اليمين كما كان.
        //  • رقمُ الملفّ **أقصى اليسار مكانَ زرّ الحاسبة القديم** — بمربّعٍ
        //    يُشابه حجمَ العنوان ونصُّ الرقم **يمينُ مربّعه** (لا متوسّط).
        //  • زرُّ الحاسبة **غادر الترويسةَ إلى داخل حقل القيمة** (انظر
        //    الصفَّ الرابع) — فلا يبقى في الرأس زرٌّ عائم بلا صفّ.
        // ═══ م436 — توازن الترويسة (قرار المالك بلقطة 19-09 مساءً): ═══
        //  • العنوانُ صار بمستوى مربّع الرقم تماماً: خطٌّ أكبر (15) + أيقونة
        //    تقويمٍ صغيرةٌ قبله — فيتناظر الطرفان بصرياً في السطر الواحد.
        //  • ورقمُ الملفّ **يملأ مربّعه**: توسّطٌ تامٌّ وخطٌّ أوضح — لا
        //    يمينَه بعد الآن (صوّبت لقطةُ المالك قراءتي السابقة).
        if (widget.compact) ...[
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: GlassColors.of(
                    context,
                  ).brand600.withValues(alpha: .10),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: GlassColors.of(
                      context,
                    ).brand600.withValues(alpha: .22),
                    width: .8,
                  ),
                ),
                child: Icon(
                  Icons.event_note_rounded,
                  size: 17,
                  color: GlassColors.of(context).brand700,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                widget.editEntry != null ? 'تعديل زيارة' : 'زيارة جديدة',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 15.5,
                  fontWeight: FontWeight.w900,
                  color: GlassColors.of(context).brandText,
                ),
              ),
              const Spacer(),
              if (widget.editEntry == null)
                FileCodeBox(
                  controller: fileCodeCtl,
                  fieldKey: const Key('rec-file-code'),
                  compact: true,
                  onChanged: (_) => fileCodeEdited = true,
                ),
            ],
          ),
          const SizedBox(height: 12),
        ],
        // ═══ شريط ملخص اليوم — يُخفى داخل ورقة الإدخال المضغوطة (دخل اليوم
        //     صار له تبويب الرئيسية) ═══
        if (!widget.compact)
          Container(
            margin: const EdgeInsets.only(bottom: 8),
            decoration: BoxDecoration(
              color: GlassColors.of(context).surface2,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: GlassColors.of(context).line.withValues(alpha: .5),
                width: .6,
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: Row(
              children: [
                _todayCell(
                  key: const Key('today-patients'),
                  value: tPatients > 0 ? '$tPatients' : '—',
                  label: 'مريض',
                  onTap: () => _openSheet('patients'),
                ),
                _todayCell(
                  key: const Key('today-income'),
                  value: tIncome > 0 ? n(tIncome) : '—',
                  label: 'دخل اليوم',
                  onTap: () => _openSheet('income'),
                ),
                _todayCell(
                  key: const Key('today-debt'),
                  value: tDebt > 0 ? n(tDebt) : '—',
                  label: 'دين اليوم',
                  color: tDebt > 0
                      ? GlassColors.of(context).red
                      : GlassColors.of(context).goldDark,
                  onTap: () => _openSheet('debt'),
                ),
              ],
            ),
          ),

        // ═══ بطاقة الإدخال ═══ (المضغوط: بلا بطاقة — الحقول على سطح
        // الورقة مباشرة، توأم الزيارة السريعة — م94)
        _maybeCard(
          compact: widget.compact,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // م167 — في المضغوط: زر «اليوم» انتقل لرأس الورقة وسطر
              // «بيانات الزيارة» أُسقط (رأسٌ واحد لا ثلاثة أسطر).
              if (!widget.compact) ...[
                Row(
                  children: [
                    Icon(
                      Icons.edit_rounded,
                      size: 15,
                      color: GlassColors.of(context).brandIcon,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        'إدخال جديد',
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 13.5,
                          color: GlassColors.of(context).brandText,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
              ],

              // ── الصف 1: التاريخ + العيادة (متناظران) ──
              Row(
                // م441 — start مع ارتفاعٍ موحّد (46) من dec: لا stretch —
                // داخل قائمة متمرّرة stretch يفرض ارتفاعاً لانهائياً (كسر
                // شاهدَ م341 فوراً). التوازن يأتي من توحيد الارتفاع نفسِه.
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: labeled(
                      'التاريخ',
                      InkWell(
                        key: const Key('rec-date'),
                        borderRadius: BorderRadius.circular(4),
                        onTap: () async {
                          final picked = await showDatePicker(
                            context: context,
                            initialDate: DateTime.parse(date),
                            firstDate: DateTime(2020),
                            lastDate: DateTime(2035),
                          );
                          if (picked != null) {
                            setState(
                              () => date =
                                  '${picked.year.toString().padLeft(4, '0')}-'
                                  '${picked.month.toString().padLeft(2, '0')}-'
                                  '${picked.day.toString().padLeft(2, '0')}',
                            );
                          }
                        },
                        child: InputDecorator(
                          decoration: dec('').copyWith(
                            // م437 — 🔴 توزيع الأيقونات (قرار المالك):
                            // «اليوم» **يمين النص** (prefixIcon — يتوسط
                            // عمودياً معه في صفٍّ واحد حقيقي)، والدبوسُ
                            // **أقصى اليسار وحده** (suffixIcon) — نفس موضع
                            // دبوس العيادة حرفياً (توأمٌ بصريٌّ كامل). كانا
                            // متجاورَين يساراً فيرتفع النصُّ عن خطّهما.
                            prefixIcon: IconButton(
                              key: const Key('rec-today'),
                              tooltip: 'اليوم',
                              visualDensity: VisualDensity.compact,
                              onPressed: () {
                                setState(() => date = getCurrentDate());
                                // م432 — زر «اليوم» يكتب يومَ العرض الموحّد
                                // (فيتبعه الدفترُ والماليةُ والمصروفاتُ
                                // والمختبراتُ) لا الشهرَ وحدَه.
                                ref.read(viewDayProvider.notifier).state =
                                    getCurrentDate();
                                // بند 5 — ودفترُ اليومِ معه (يعود لليومِ
                                // مع الشاشةِ خلفَ الورقة).
                                ref.read(ledgerDayProvider.notifier).state =
                                    getCurrentDate();
                              },
                              icon: Icon(
                                Icons.today_rounded,
                                size: 17,
                                color: (GlassColors.active(context)
                                    ? GlassColors.of(context).brandText
                                    : GlassColors.of(context).brand700),
                              ),
                            ),
                            prefixIconConstraints: const BoxConstraints(
                              minWidth: 34,
                              minHeight: 34,
                            ),
                          ),
                          // م358 — كان النصُّ يُقصّ خلف أيقونتَي التثبيت واليوم
                          // على الهاتف («2026/08/2» بدل «2026/08/29») فظنّه
                          // المالكُ تاريخاً آخر. ينكمش بدل أن يُقصّ.
                          child: Center(
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                _enDate(date),
                                key: const Key('rec-date-text'),
                                maxLines: 1,
                                softWrap: false,
                                textDirection: TextDirection.ltr,
                                style: const TextStyle(
                                  fontSize: 14.5,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: labeled(
                      'العيادة',
                      // م436 — 🔴 الدبوس داخل المربّع (قرار المالك) — لكن
                      // 🔴 suffixIcon لا يُرسم داخل DropdownButtonFormField
                      // بإخفاء الأيقونة (درس م341 نفسُه: كسر شاهدَه فوراً).
                      // فالحاوية الخارجية تحمل حدودَ dec والدبوسَ، والقائمة
                      // داخلها بلا إطار — فيملأ الاثنان مربّعاً واحداً.
                      Container(
                        constraints: const BoxConstraints(minHeight: 46),
                        decoration: BoxDecoration(
                          color: GlassColors.active(context)
                              ? GlassColors.of(context).surface2
                              : GlassColors.of(
                                  context,
                                ).ink.withValues(alpha: .038),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: GlassColors.of(context).line,
                            width: .8,
                          ),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              // بند 3 — ورقةٌ سفليةٌ سريعةٌ بدل القائمةِ
                              // المنبثقة (كانت تخرج عن حدودِ الورقةِ وتتداخل
                              // مع النموذج — توأمُ م419 للمعالجةِ حرفياً:
                              // من الأسفل، كسولةُ البناء، بتمريرٍ داخليّ).
                              child: InkWell(
                                key: const Key('rec-clinic'),
                                borderRadius: BorderRadius.circular(10),
                                onTap: () async {
                                  final v = await showFastPickSheet<String>(
                                    context,
                                    title: 'العيادة',
                                    options: clinics,
                                    label: (c) => c,
                                    selectedValue: clinic.isEmpty
                                        ? null
                                        : clinic,
                                  );
                                  if (v == null || !mounted) return;
                                  _changeClinic(v);
                                },
                                // م436 — نصّها متوسّطٌ كباقي الحقول.
                                child: Padding(
                                  padding: const EdgeInsetsDirectional.only(
                                    start: 10,
                                  ),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          clinic.isEmpty
                                              ? 'اختر العيادة'
                                              : clinic,
                                          textAlign: TextAlign.center,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 14,
                                            color: clinic.isEmpty
                                                ? GlassColors.of(context).faint
                                                : null,
                                          ),
                                        ),
                                      ),
                                      Icon(
                                        Icons.keyboard_arrow_down_rounded,
                                        size: 16,
                                        color: GlassColors.of(context).mut2,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                            // م341 — مشبكُ تثبيت العيادة.
                            _pinBtn(date: false),
                            const SizedBox(width: 2),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),

              // ── الصف 2: الاسم أولاً ثم الهاتف (م167/ب — قرار المالك)،
              // نصفان متساويان وزر الرقم الثاني suffix داخل حقل الهاتف ──
              Row(
                crossAxisAlignment: CrossAxisAlignment
                    .start, // م441 — start: stretch يكسر القائمة المتمررة
                children: [
                  Expanded(
                    child: labeled(
                      'اسم المريض',
                      TextField(
                        key: const Key('rec-name'),
                        focusNode: nameFocus,
                        controller: nameCtl,
                        textAlign: TextAlign.center, // م436
                        decoration: dec('أدخل اسم المريض'),
                        onChanged: (_) => _identityChanged(phone: false),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: labeled(
                      'رقم الهاتف',
                      TextField(
                        key: const Key('rec-phone'),
                        controller: phoneCtl,
                        keyboardType: TextInputType.phone,
                        textAlign: TextAlign.center, // م436
                        textDirection: TextDirection.ltr,
                        decoration: dec('09XXXXXXXX').copyWith(
                          suffixIcon: showPhone2
                              ? null
                              : IconButton(
                                  key: const Key('rec-phone2-add'),
                                  tooltip: 'رقم ثانٍ',
                                  visualDensity: VisualDensity.compact,
                                  onPressed: () =>
                                      setState(() => showPhone2 = true),
                                  icon: Icon(
                                    Icons.add_rounded,
                                    size: 16,
                                    color: (GlassColors.active(context)
                                        ? GlassColors.of(context).brandText
                                        : GlassColors.of(context).brand700),
                                  ),
                                ),
                          suffixIconConstraints: const BoxConstraints(
                            minWidth: 34,
                            minHeight: 34,
                          ),
                        ),
                        onChanged: (_) => _identityChanged(phone: true),
                      ),
                    ),
                  ),
                ],
              ),
              // 🔴 م392 — والمربّعُ يبقى في التخطيط **غيرِ المضغوط** أيضاً:
              //  الترويسةُ التي انتقل إليها موجودةٌ في الورقة المضغوطة
              //  وحدَها (`widget.compact`). ولولا هذا لفقد هذا المسلكُ
              //  الميزةَ كلَّها بلا أن يلاحظ أحد.
              //
              //  🔴 و`!widget.compact` **شرطٌ لازمٌ لا زينة**: بدونه يظهر
              //  المربّعُ **مرّتين** في الورقة المضغوطة (ترويسةً وجسماً)
              //  بنفس المفتاح — أمسكه الاختبارُ بـ«عناصرُ أكثرُ من واحد».
              if (!widget.compact && widget.editEntry == null) ...[
                const SizedBox(height: 10),
                FileCodeBox(
                  controller: fileCodeCtl,
                  fieldKey: const Key('rec-file-code'),
                  compact: true,
                  onChanged: (_) => fileCodeEdited = true,
                ),
              ],
              if (showPhone2) ...[
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        key: const Key('rec-phone2'),
                        controller: phone2Ctl,
                        keyboardType: TextInputType.phone,
                        textDirection: TextDirection.ltr,
                        decoration: dec('رقم ثانٍ (اختياري)'),
                      ),
                    ),
                    IconButton(
                      key: const Key('rec-phone2-del'),
                      visualDensity: VisualDensity.compact,
                      onPressed: () => setState(() {
                        showPhone2 = false;
                        phone2Ctl.clear();
                      }),
                      icon: Icon(
                        Icons.close_rounded,
                        size: 15,
                        color: GlassColors.of(context).red,
                      ),
                    ),
                    const Spacer(),
                  ],
                ),
              ],

              if (widget.editEntry == null)
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: _patientLookupButton(),
                ),
              const SizedBox(height: 10),

              // ── الصف 3: المعالجة + طريقة الدفع (متناظران) ──
              Row(
                crossAxisAlignment: CrossAxisAlignment
                    .start, // م441 — start: stretch يكسر القائمة المتمررة
                children: [
                  Expanded(
                    child: labeled(
                      'المعالجة',
                      // م419 — ورقة سفلية سريعة بدل DropdownButtonFormField:
                      // القائمة كانت تنبثق أعلى الشاشة وتُبنى كلها كلَّ فتح
                      // (بطءٌ محسوس). الآن تفتح من الأسفل وتُبنى كسولاً.
                      InkWell(
                        key: const Key('rec-service'),
                        borderRadius: BorderRadius.circular(10),
                        onTap: () async {
                          final v = await showFastPickSheet<String>(
                            context,
                            title: 'المعالجة',
                            options: services,
                            label: (s) => s,
                            selectedValue: service.isEmpty ? null : service,
                          );
                          if (v == null) return;
                          setState(() {
                            service = v;
                            // م55 — اختيار المعالجة يُظهر سعرها المضبوط في
                            // الإعدادات فوراً في حقل القيمة (كان يملأ الفارغ
                            // فقط، فتبديل المعالجة يُبقي سعر السابقة). الحقل
                            // يبقى حراً للتعديل اليدوي بعد الملء، ومعالجة
                            // بلا سعر مضبوط لا تمس ما كتبه المستخدم.
                            // م181 — المقفلة (تركيبات) سعرها متغيّر: لا ملء
                            // تلقائياً أبداً حتى لو تسلّل رقم قديم مخزّن.
                            if (isDocumentationOnly(service)) {
                              amountCtl.text = '0';
                              isDebt = false;
                              firstPayCtl.text = '';
                              return;
                            }
                            final prices = config['servicePrices'];
                            final p0 = kVariablePriceServices.contains(service)
                                ? null
                                : (prices is Map ? prices[service] : null);
                            if (jsNumOr0(p0) > 0) {
                              amountCtl.text = formatEditableAmount(
                                jsNumOr0(p0),
                              );
                            }
                          });
                        },
                        child: Container(
                          // م442 — المعالجة على شبكة الحقول: minHeight 46
                          // مثل dec (كانت vertical:13 فقط فتقصر/تطول عن
                          // توأمها «طريقة الدفع» — لقطة المالك الحمراء).
                          constraints: const BoxConstraints(minHeight: 46),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 13,
                          ),
                          // م435 — توحيد الحدود مع باقي الحقول (dec).
                          decoration: BoxDecoration(
                            color: GlassColors.active(context)
                                ? GlassColors.of(context).surface2
                                : GlassColors.of(
                                    context,
                                  ).ink.withValues(alpha: .038),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: GlassColors.of(context).line,
                              width: .8,
                            ),
                          ),
                          child: Row(
                            children: [
                              // م436 — نصُّ المعالجة متوسّطٌ كباقي الحقول.
                              Expanded(
                                child: Text(
                                  service.isEmpty ? 'اختر المعالجة' : service,
                                  textAlign: TextAlign.center,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 14,
                                    color: service.isEmpty
                                        ? GlassColors.of(context).faint
                                        : null,
                                  ),
                                ),
                              ),
                              Icon(
                                Icons.keyboard_arrow_down_rounded,
                                size: 18,
                                color: GlassColors.of(context).mut2,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _isDoc
                        // م435 — «مراجعة»: مربّعٌ رماديٌّ بلا نصٍّ بنفس حجم
                        // وحدود باقي الحقول (قرار المالك — كان نصَّ
                        // LockedField «لا دفع — مراجعة» يُقصّ من الإطار
                        // المُعطَّل فيطفو فوق الخطّ).
                        ? labeled(
                            'طريقة الدفع',
                            const _ReviewGhostField(key: Key('rec-pay-locked')),
                          )
                        : labeled(
                            'طريقة الدفع',
                            DropdownButtonFormField<String>(
                              isDense: !GlassColors.active(context),
                              isExpanded: true,
                              key: const Key('rec-payment'),
                              icon: const SizedBox.shrink(),
                              initialValue: payment.isEmpty ? null : payment,
                              decoration: dec(''),
                              // م436 — نصوصها متوسّطة كباقي الحقول.
                              items: [
                                for (final p in payments)
                                  DropdownMenuItem(
                                    value: p,
                                    child: Center(
                                      child: Text(
                                        p,
                                        textAlign: TextAlign.center,
                                      ),
                                    ),
                                  ),
                              ],
                              selectedItemBuilder: (ctx) => [
                                for (final p in payments)
                                  Center(
                                    child: Text(p, textAlign: TextAlign.center),
                                  ),
                              ],
                              onChanged: (v) =>
                                  setState(() => payment = v ?? ''),
                            ),
                          ),
                  ),
                ],
              ),
              const SizedBox(height: 10),

              // ── الصف 4: القيمة + «تسجيل كدين» بجانبها (قرار المالك
              // 20-09: «انقل تسجيل كدين وحطه جنب القيمة») — القيمة يميناً
              // والمفتاح في خلية يسارها بنفس ارتفاع الشبكة. ──
              Row(
                // م442 — 🔴 end لا start (بلاغ المالك: «تسجيل الدين طالع
                // للاعلى»): خلية الدين بلا عنوان فوقها، فـstart يعلّقها بقمة
                // الصف (مستوى عنوان «القيمة») فتطفو. end يجلسها على قاعدة
                // الحقل — تحاذي المربعين قاعدةً بقاعدة. وارتفاع القيمة
                // محدود (46) فلا خطر لانهائية (درس stretch م441).
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: labeled(
                      'القيمة ($cur)',
                      _isDoc
                          // م435 — سجلُّ التوثيق («مراجعة»): مربّعٌ رماديٌّ
                          // **بنفس حجم وحدود باقي الحقول وبلا نصٍّ إطلاقاً**
                          // (قرار المالك) — كان LockedField بإطارٍ مُعطَّل
                          // مقصوصِ النصّ فيكسر شبكةَ الصفّ.
                          ? const _ReviewGhostField(
                              key: Key('rec-amount-locked'),
                            )
                          : TextField(
                              key: const Key('rec-amount'),
                              controller: amountCtl,
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                    decimal: true,
                                  ),
                              textAlign: TextAlign.center, // م436
                              // م435 — الحاسبة داخل الحقل: أيقونةٌ داخليةٌ
                              // صغيرةٌ أقصى اليسار (prefix في LTRِ الحقل
                              // الرقميّ) بخضرِ الهويّة — توأم _openCalcInsert
                              // نفسُه: تدرج الناتجَ في هذا الحقل مباشرةً.
                              decoration: dec('0').copyWith(
                                prefixIcon: InkWell(
                                  key: const Key('rec-calc'),
                                  borderRadius: BorderRadius.circular(8),
                                  onTap: _openCalcInsert,
                                  child: Padding(
                                    padding: const EdgeInsets.all(6),
                                    child: Icon(
                                      Icons.calculate_rounded,
                                      size: 18,
                                      color: GlassColors.of(context).brand700,
                                    ),
                                  ),
                                ),
                                prefixIconConstraints: const BoxConstraints(
                                  minWidth: 32,
                                  minHeight: 32,
                                ),
                              ),
                              onChanged: (_) => setState(() {}),
                            ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  // م440 — خلية «تسجيل كدين» بجانب القيمة (بلا ملصق: labeled
                  // ترفع حقل القيمة فوق عنوانها، والخلية المجاورة بلا عنوان
                  // تُحاذى قاعدة الحقل عبر CrossAxisAlignment.end).
                  Expanded(
                    child: _isDoc
                        ? const _ReviewGhostField(key: Key('rec-debt-locked'))
                        : _formToggleCard(
                            switchKey: const Key('rec-debt'),
                            value: isDebt,
                            onChanged: (v) => setState(() => isDebt = v),
                            label: 'تسجيل كدين',
                            active: isDebt,
                          ),
                  ),
                ],
              ),

              // ── قسم الدين ──
              // م169 — فوراً أسفل مفتاح «دين» (كان في ذيل النموذج بعيداً
              // عن مفتاحه — ملاحظة المالك): يظهر لحظة التفعيل تحت الصف.
              if (isDebt) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(11),
                  decoration: BoxDecoration(
                    color: GlassColors.of(context).surface2,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: GlassColors.of(
                        context,
                      ).gold.withValues(alpha: .35),
                      width: .9,
                    ),
                  ),
                  child: TextField(
                    key: const Key('rec-firstpay'),
                    controller: firstPayCtl,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: vdec('الدفعة الأولى', hint: '0'),
                  ),
                ),
              ],

              // ── قسم التركيبات ──
              if (pros) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(11),
                  decoration: BoxDecoration(
                    color: GlassColors.of(context).surface2,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: GlassColors.of(context).line,
                      width: .8,
                    ),
                  ),
                  child: Column(
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: DropdownButtonFormField<String>(
                              isDense: !GlassColors.active(context),
                              isExpanded: true,
                              key: const Key('rec-labname'),
                              initialValue: labName.isEmpty ? null : labName,
                              decoration: vdec('المختبر'),
                              items: [
                                for (final l in labsList(config))
                                  DropdownMenuItem(value: l, child: Text(l)),
                              ],
                              onChanged: (v) {
                                labName = v ?? '';
                                // بند 1 — الأنواعُ والسعرُ يتبعان المختبرَ
                                // الجديدَ فوراً (توأمُ ملفِّ المريض).
                                _onLabChanged(labTypesFor(config, labName));
                              },
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: DropdownButtonFormField<String>(
                              isDense: !GlassColors.active(context),
                              isExpanded: true,
                              key: const Key('rec-prostype'),
                              initialValue: prosType.isEmpty ? null : prosType,
                              decoration: vdec('نوع التركيبة'),
                              items: [
                                // بند 1 — أنواعُ **مختبرِ النموذجِ المختارِ**
                                // (كملفِّ المريضِ حرفياً)، لا المختبرِ
                                // الافتراضيِّ الثابت (م430/ب القديمُ كان
                                // يُبقي أنواعَ السابقِ ظاهرةً ومحدَّدة).
                                for (final t in labTypesFor(config, labName))
                                  DropdownMenuItem(
                                    value: '${t['name']}',
                                    child: Text('${t['name']}'),
                                  ),
                              ],
                              onChanged: (v) {
                                prosType = v ?? '';
                                _onProsTypeChange(labTypesFor(config, labName));
                              },
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              key: const Key('rec-prosunits'),
                              controller: prosUnitsCtl,
                              keyboardType: TextInputType.number,
                              decoration: vdec('عدد الواحدات', hint: '0'),
                              onChanged: (_) => _onUnitsChange(),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: TextField(
                              key: const Key('rec-prosunitprice'),
                              controller: prosUnitPriceCtl,
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                    decimal: true,
                                  ),
                              decoration: vdec('سعر الوحدة', hint: '0'),
                              onChanged: (_) => _onUnitsChange(),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: TextField(
                              key: const Key('rec-lab'),
                              controller: labValueCtl,
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                    decimal: true,
                                  ),
                              decoration: vdec('قيمة المعمل', hint: '0'),
                              onChanged: (_) => setState(() {}),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      // معاينة التقسيم الحية — الملصقات والصيغ الحرفية.
                      _previewRow(
                        'صافي الربح:',
                        n(prosNet),
                        GlassColors.of(context).goldDark,
                        key: const Key('pros-net'),
                      ),
                      // م180 — الميزة مطفأة ⇒ صفا النسب يختفيان
                      // (الصافي كله للعيادة).
                      if (ref.watch(ratesEnabledProvider)) ...[
                        _previewRow(
                          'نسبة الطبيب (${prosPctLive.toStringAsFixed(0)}%):',
                          n(prosDocShare),
                          (GlassColors.active(context)
                              ? GlassColors.of(context).green
                              : const Color(0xFF065F46)),
                          key: const Key('pros-doc'),
                        ),
                        _previewRow(
                          'نسبة العيادة (${(100 - prosPctLive).toStringAsFixed(0)}%):',
                          n(prosClinShare),
                          (GlassColors.active(context)
                              ? GlassColors.of(context).green
                              : const Color(0xFF047857)),
                          key: const Key('pros-clin'),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
              // م440 — 🔴 المسافة بين القيمة/الأقسام وشبكة المفاتيح
              // (بلاغ المالك: «مافي هامش») — أُسقطت عند كتابة م439.
              const SizedBox(height: 10),

              // ── م439              // ── م439 — شبكة التبديلات المحترفة ───────────────────────
              // كل بطاقة تمرّ عبر _formToggleCard: ارتفاع 46، حشوة 10، حد .7،
              // ونفس موضع Switch (يسار) والنص (يمين) في RTL. لا Flexible
              // مع ellipsis داخل مساحة ضيقة — FittedBox ينكمش عند الضرورة
              // كي لا تظهر «تحديد الأ...» أو «تسجيل ...» كما في لقطة 2350.
              //
              // عندما تكون التحاليل مفعّلة: Grid 2×2 متساوٍ.
              // عندما تكون معطلة: صف دين/أسنان ثم بطاقة المعلومات بعرض كامل
              // بدلاً من خلية فارغة تكسر الإيقاع البصري.
              // م440 — «تسجيل كدين» غادر الشبكة إلى جوار القيمة؛ الصفُّ
              // الأول صار «تحديد الأسنان» بعرض كامل (بلا خلية فارغة).
              Row(
                children: [
                  Expanded(
                    child: _formToggleCard(
                      switchKey: const Key('rec-report-tgl'),
                      value: hasReport,
                      onChanged: (v) {
                        if (v) {
                          setState(() => hasReport = true);
                          _openReport();
                        } else {
                          setState(() {
                            hasReport = false;
                            reportEntries = [];
                            reportMeta = {};
                          });
                        }
                      },
                      label: hasReport && reportEntries.isNotEmpty
                          ? 'تحديد الأسنان (${teethCount(reportEntries)})'
                          : 'تحديد الأسنان',
                      active: hasReport,
                      labelKey: const Key('rec-report-open'),
                      onLabelTap: hasReport ? _openReport : null,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              if (widget.editEntry == null && triAnalysesEnabled(config))
                Row(
                  children: [
                    Expanded(
                      child: _formToggleCard(
                        switchKey: const Key('rec-medical-tgl'),
                        value: _hasMedical,
                        onChanged: (_) => _openMedicalInfo(),
                        label: 'المعلومات الطبية',
                        active: _hasMedical,
                        labelKey: const Key('rec-medical-open'),
                        onLabelTap: _openMedicalInfo,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _formToggleCard(
                        switchKey: const Key('rec-analysis-toggle'),
                        value: hasAnalysis,
                        onChanged: (v) => setState(() {
                          hasAnalysis = v;
                          if (hasAnalysis) {
                            analysisPay =
                                (payment == 'كاش' || payment == 'تحويل')
                                ? payment
                                : 'كاش';
                          }
                        }),
                        label: 'التحاليل الثلاثية',
                        active: hasAnalysis,
                      ),
                    ),
                  ],
                )
              else
                _formToggleCard(
                  switchKey: const Key('rec-medical-tgl'),
                  value: _hasMedical,
                  onChanged: (_) => _openMedicalInfo(),
                  label: 'المعلومات الطبية',
                  active: _hasMedical,
                  labelKey: const Key('rec-medical-open'),
                  onLabelTap: _openMedicalInfo,
                ),

              // ── نظام «التحاليل» — منطقة التحليل المنبسطة ──
              if (hasAnalysis) ...[
                const SizedBox(height: 10),
                _analysisSection(keyPrefix: 'rec'),
              ],

              // ── معلومات مختصرة (قرار المالك — ميزة الملاحظات المختصرة) ──
              // كانت «ملاحظات» حبيسةَ قسم الدين؛ صارت حقلاً دائماً لكل
              // زيارة/دفعة: تُخزَّن على صف السجل نفسه (record.notes)
              // فتلتصق به وتعبر المزامنة ولا تظهر إلا في سياقه.
              const SizedBox(height: 10),
              TextField(
                key: const Key('rec-notes'),
                controller: notesCtl,
                maxLines: 2,
                minLines: 1,
                decoration: dec('معلومات مختصرة (اختياري)'),
              ),

              // زر الحفظ داخل المحتوى — في المضغوط بهوية زر «حفظ
              // الزيارة» الحبي في ورقة الزيارة السريعة حرفياً (م94).
              const SizedBox(height: 14),
              FilledButton.icon(
                key: const Key('rec-save'),
                onPressed: _saveDisabled ? null : _save,
                style: FilledButton.styleFrom(
                  backgroundColor: GlassColors.of(context).brand600,
                  foregroundColor: Colors.white,
                  elevation: 2,
                  minimumSize: const Size.fromHeight(50),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                icon: Icon(
                  widget.compact ? Icons.check_rounded : Icons.save_rounded,
                  size: widget.compact ? 19 : 18,
                ),
                label: Text(
                  widget.editEntry != null
                      ? 'حفظ التعديل'
                      : (widget.compact ? 'حفظ الزيارة' : 'حفظ البيانات'),
                  style: TextStyle(
                    fontSize: widget.compact ? 13.5 : 14,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              if (widget.editEntry == null) ...[
                const SizedBox(height: 8),
                _saveMoreBtn(),
              ],
            ],
          ),
        ),
      ],
    );
  }

  /// نموذج المكتب. يبقى شريط الحفظ ثابتاً وتُرصّ الأقسام تحت بعضها
  /// عندما لا تتسع النافذة لعمود مستقل للدفع.
  Widget _horizontalBody({
    required BuildContext context,
    required List<String> clinics,
    required List<String> services,
    required List<String> payments,
    required JMap config,
    required String cur,
    required String Function(num) n,
    required bool pros,
    required num prosNet,
    required double prosPctLive,
    required num prosDocShare,
    required num prosClinShare,
    required InputDecoration Function(String) dec,
    required Widget Function(String, Widget) labeled,
  }) {
    // ── العناصر الذرّية (منسوخة حرفياً من الوضع العمودي بمفاتيحها) ──

    // زر «اليوم».
    // م147 — زر «اليوم» انتقل إلى داخل حقل التاريخ (suffix صغير) بدل سطرٍ
    // مستقل في ترويسة القسم: أقرب لمكانه الوظيفي وأوفر مساحةً (طلب المالك).
    void setToday() {
      setState(() => date = getCurrentDate());
      // م432 — زر «اليوم» يكتب يومَ العرض الموحّد (فيتبعه الجميع).
      ref.read(viewDayProvider.notifier).state = getCurrentDate();
      // بند 5 — ودفترُ اليومِ معه.
      ref.read(ledgerDayProvider.notifier).state = getCurrentDate();
    }

    // م146/و — نظام قياسٍ واحد موحد؛ (م167: صف الأرباع ألغى rowGap).

    // م146 — زخرفة «كثيفة»: المسمى يعوم داخل إطار الحقل بدل سطرٍ مستقل
    // فوقه (نمط النماذج المكتبية الحديث) — يوفّر ~25 نقطة لكل صف، وهو
    // جوهر ميزانية اللاتمرير على شاشة 768.
    // م342 — حشوٌ أرحبُ للمكتب وحدَه (الهاتفُ على dec الأصليّ): 13 ← 16
    //    عمودياً، والتلميحُ 12.5 ← 13.5. «أحسها مضغوطة شوية» — قرارُ المالك.
    final compactHeight = MediaQuery.sizeOf(context).height < 700;
    InputDecoration hdec(String hint) => dec(hint).copyWith(
      fillColor: GlassColors.of(context).surface,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: GlassColors.of(context).line, width: .85),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(
          color: GlassColors.of(context).brandText,
          width: 1.5,
        ),
      ),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: GlassColors.of(context).line, width: .85),
      ),
      hintStyle: TextStyle(
        height: 1.2,
        fontSize: 13.5,
        color: GlassColors.of(context).mut,
      ),
    );

    InputDecoration ddec(String label, {String hint = ''}) =>
        hdec(hint).copyWith(
          labelText: label,
          floatingLabelBehavior: FloatingLabelBehavior.always,
          floatingLabelStyle: TextStyle(
            height: 1.2,
            // Flutter scales the floating outline label to 75%: 16 → 12,
            // matching the labels drawn around the identity row.
            fontSize: 16,
            fontWeight: FontWeight.w800,
            color: GlassColors.of(context).brandText,
          ),
          // A dense decorator may paint a 26–35px outline inside a 44px
          // widget. The standard minimum fills the constrained 44px frame.
          isDense: false,
          constraints: const BoxConstraints(minHeight: 44, maxHeight: 44),
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 12,
            vertical: 8,
          ),
        );

    InputDecoration identityDecoration(String label) => InputDecoration(
      isDense: false,
      filled: false,
      border: const OutlineInputBorder(borderSide: BorderSide.none),
      enabledBorder: const OutlineInputBorder(borderSide: BorderSide.none),
      focusedBorder: const OutlineInputBorder(borderSide: BorderSide.none),
      constraints: const BoxConstraints(minHeight: 44, maxHeight: 44),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      hintStyle: TextStyle(
        height: 1.2,
        fontSize: 13.5,
        color: GlassColors.of(context).mut,
      ),
    );
    InputDecoration flatField(String hint) => hdec(hint).copyWith(
      isDense: false,
      constraints: const BoxConstraints.tightFor(height: 44),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
    );
    final palette = GlassColors.of(context);
    Widget field(String title, Widget input) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 12.5,
            height: 1.35,
            fontWeight: FontWeight.w700,
            color: palette.mut,
          ),
        ),
        const SizedBox(height: 5),
        SizedBox(height: 44, child: input),
      ],
    );
    Widget identityBox(String title, Widget child) => field(
      title,
      Focus(
        canRequestFocus: false,
        skipTraversal: true,
        includeSemantics: false,
        child: Builder(
          builder: (fieldContext) {
            final focused = Focus.of(fieldContext).hasFocus;
            return DecoratedBox(
              decoration: BoxDecoration(
                color: palette.surface,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: focused ? palette.brandText : palette.line,
                  width: focused ? 1.5 : 1,
                ),
              ),
              child: child,
            );
          },
        ),
      ),
    );
    Widget choiceField(
      Key key,
      String title,
      String value,
      List<String> options,
      ValueChanged<String> changed,
    ) => Builder(
      builder: (anchorContext) => InkWell(
        key: key,
        borderRadius: BorderRadius.circular(8),
        onTap: () async {
          final panel = context.findRenderObject() as RenderBox;
          final picked = await showDesktopChoicePicker<String>(
            anchorContext,
            bounds: panel.localToGlobal(Offset.zero) & panel.size,
            title: title,
            options: options,
            label: (v) => v,
            selectedValue: value,
          );
          if (picked != null && mounted) changed(picked);
        },
        child: InputDecorator(
          textAlignVertical: TextAlignVertical.center,
          decoration: title == 'العيادة'
              ? identityDecoration(
                  title,
                ).copyWith(contentPadding: EdgeInsets.zero)
              : title == 'المعالجة' || title == 'طريقة الدفع'
              ? flatField('')
              : ddec(title),
          child: Row(
            children: [
              if (title == 'العيادة')
                SizedBox(
                  width: 40,
                  child: Icon(
                    Icons.keyboard_arrow_down_rounded,
                    size: 18,
                    color: GlassColors.of(context).mut2,
                  ),
                )
              else
                const SizedBox(width: 18),
              Expanded(
                child: Text(
                  value.isEmpty ? 'اختر $title' : value,
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    height: 1.2,
                    fontSize: 14,
                    color: value.isEmpty ? GlassColors.of(context).mut : null,
                  ),
                ),
              ),
              if (title != 'العيادة')
                Icon(
                  Icons.keyboard_arrow_down_rounded,
                  size: 18,
                  color: GlassColors.of(context).mut2,
                ),
            ],
          ),
        ),
      ),
    );

    final dateField = InkWell(
      key: const Key('rec-date'),
      borderRadius: BorderRadius.circular(4),
      onTap: () async {
        final picked = await showDatePicker(
          context: context,
          initialDate: DateTime.parse(date),
          firstDate: DateTime(2020),
          lastDate: DateTime(2035),
        );
        if (picked != null && mounted) {
          setState(
            () => date =
                '${picked.year.toString().padLeft(4, '0')}-'
                '${picked.month.toString().padLeft(2, '0')}-'
                '${picked.day.toString().padLeft(2, '0')}',
          );
        }
      },
      child: InputDecorator(
        textAlignVertical: TextAlignVertical.center,
        decoration: identityDecoration('التاريخ').copyWith(
          contentPadding: const EdgeInsetsDirectional.only(start: 32),
          // م167/ب — «اليوم» أيقونة فقط داخل الحقل (يساره).
          // بند 2 — دبوسُ التاريخِ أُزيل (التاريخُ يبقى دائماً للنموذجِ
          // التالي فلا وظيفةَ له)؛ زرُّ «اليوم» باقٍ كما هو.
          suffixIcon: IconButton(
            key: const Key('rec-today'),
            tooltip: 'اليوم',
            visualDensity: VisualDensity.compact,
            onPressed: setToday,
            icon: Icon(
              Icons.today_rounded,
              size: 17,
              color: (GlassColors.active(context)
                  ? GlassColors.of(context).brandText
                  : GlassColors.of(context).brandText),
            ),
          ),
          suffixIconConstraints: const BoxConstraints(
            minWidth: 32,
            maxWidth: 32,
            minHeight: 32,
          ),
        ),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            _enDate(date),
            textDirection: TextDirection.ltr,
            style: const TextStyle(
              height: 1.2,
              fontSize: 14.5,
              fontWeight: FontWeight.w800,
            ),
            maxLines: 1,
          ),
        ),
      ),
    );

    // بند 3 — توأمُ الهاتف: ورقةٌ سفليةٌ سريعةٌ للعيادةِ بدل القائمةِ
    // المنبثقةِ (تخرج عن حدودِ اللوحِ على المكتبِ أيضاً).
    final clinicField = Row(
      children: [
        Expanded(
          child: choiceField(
            const Key('rec-clinic'),
            'العيادة',
            clinic,
            clinics,
            _changeClinic,
          ),
        ),
        _pinBtn(date: false),
      ],
    );

    final phoneField = TextField(
      textAlign: TextAlign.center,
      textAlignVertical: TextAlignVertical.center,
      key: const Key('rec-phone'),

      textInputAction: TextInputAction.next,
      controller: phoneCtl,
      style: const TextStyle(height: 1.2, fontSize: 14),
      keyboardType: TextInputType.phone,
      textDirection: TextDirection.ltr,
      decoration: identityDecoration('رقم الهاتف').copyWith(
        hintText: '09XXXXXXXX',
        contentPadding: showPhone2
            ? null
            : const EdgeInsetsDirectional.only(start: 32),
        suffixIcon: showPhone2
            ? null
            : IconButton(
                key: const Key('rec-phone2-add'),
                tooltip: 'رقم ثانٍ',
                visualDensity: VisualDensity.compact,
                onPressed: () => setState(() => showPhone2 = true),
                icon: Icon(
                  Icons.add_rounded,
                  size: 16,
                  color: (GlassColors.active(context)
                      ? GlassColors.of(context).brandText
                      : GlassColors.of(context).brandText),
                ),
              ),
        suffixIconConstraints: const BoxConstraints(
          minWidth: 32,
          maxWidth: 32,
          minHeight: 32,
        ),
      ),
      onChanged: (_) => _identityChanged(phone: true),
    );

    final nameField = TextField(
      textAlign: TextAlign.center,
      textAlignVertical: TextAlignVertical.center,
      key: const Key('rec-name'),

      textInputAction: TextInputAction.next,
      focusNode: nameFocus,
      controller: nameCtl,
      style: const TextStyle(height: 1.2, fontSize: 14),
      decoration: identityDecoration(
        'اسم المريض',
      ).copyWith(hintText: 'أدخل اسم المريض'),
      onChanged: (_) => _identityChanged(phone: false),
    );

    final phone2Row = Row(
      children: [
        Expanded(
          child: TextField(
            textAlign: TextAlign.center,
            textAlignVertical: TextAlignVertical.center,
            key: const Key('rec-phone2'),
            controller: phone2Ctl,
            style: const TextStyle(height: 1.2, fontSize: 14),
            keyboardType: TextInputType.phone,
            textDirection: TextDirection.ltr,
            decoration: flatField('اختياري'),
          ),
        ),
        IconButton(
          key: const Key('rec-phone2-del'),
          visualDensity: VisualDensity.compact,
          onPressed: () => setState(() {
            showPhone2 = false;
            phone2Ctl.clear();
          }),
          icon: Icon(
            Icons.close_rounded,
            size: 15,
            color: GlassColors.of(context).red,
          ),
        ),
      ],
    );

    // اقتراحات الأسماء/الهواتف — سقفٌ بارتفاعها كي لا تكسر ميزانية
    // اللاتمرير أثناء الكتابة؛ تتمرر داخلياً عند الamounts الكثيرة.
    // م419 — ورقة سفلية سريعة للمعالجة (كان DropdownButtonFormField ينبثق
    // أعلى الشاشة ويُبنى كله كلَّ فتح ⇒ بطء). يحافظ مفتاح rec-service ومنطق
    // تعبئة السعر (م55/م181/م253) حرفياً.
    final serviceField = choiceField(
      const Key('rec-service'),
      'المعالجة',
      service,
      services,
      (v) {
        setState(() {
          service = v;
          // م253 — سجلُّ التوثيق: صفرٌ مقفولٌ وتصفيرُ الدين صراحةً (إخفاءُ
          // الحقلِ وحدَه يُبقي القيمةَ فيُنشأ دَينٌ بصفر).
          if (isDocumentationOnly(service)) {
            amountCtl.text = '0';
            isDebt = false;
            firstPayCtl.text = '';
            return;
          }
          // م181 — تركيبات سعرها متغيّر: لا ملء تلقائياً أبداً.
          final prices = config['servicePrices'];
          final p0 = kVariablePriceServices.contains(service)
              ? null
              : (prices is Map ? prices[service] : null);
          if (jsNumOr0(p0) > 0) {
            amountCtl.text = formatEditableAmount(jsNumOr0(p0));
          }
        });
      },
    );

    // م146 — الحاسبة زرٌّ صغير داخل حقل القيمة نفسه (suffix) بدل زرٍّ ضخم
    // في عمودٍ بعيد: أقرب لمكان الاستعمال وأوفر مساحةً (طلب المالك حرفياً).
    // م254 — 🔴 العِلَّةُ التي أبلغ عنها المالك: هذا تخطيطٌ **ثالثٌ** فاتني
    // في م253 (غطّيتُ تخطيطَ الهاتف وشريطَ الدفع المقسَّم وحدَهما)، فبقي
    // حقلُ القيمة قابلاً للتعديل في «زيارة جديدة» من الشاشة الرئيسية.
    // ودرسُه: عدُّ التخطيطات صريحاً لا الاكتفاء بأوّلِ موضعٍ يظهر بالبحث.
    final amountField = _isDoc
        // م435 (توأم الهاتف) — «مراجعة»: مربّعٌ رماديٌّ بلا نصٍّ بنفس مقاييس
        // حقول ddec حرفياً — كان LockedField يقصّ نصَّه ويكسر الشبكة.
        ? InputDecorator(
            key: const Key('rec-amount-locked'),
            decoration: flatField(''),
            child: const Text(
              'دون قيمة',
              textAlign: TextAlign.center,
              style: TextStyle(height: 1.2, fontSize: 14),
            ),
          )
        : TextField(
            textAlign: TextAlign.center,
            textAlignVertical: TextAlignVertical.center,
            key: const Key('rec-amount'),
            focusNode: _desktopAmountFocus,
            textInputAction: TextInputAction.next,
            controller: amountCtl,
            style: const TextStyle(height: 1.2, fontSize: 14),
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: flatField('0').copyWith(
              prefixIcon: const SizedBox.shrink(),
              prefixIconConstraints: const BoxConstraints.tightFor(width: 40),
              suffixIcon: IconButton(
                key: const Key('rec-calc'),
                tooltip: 'الحاسبة',
                onPressed: _openCalcInsert,
                visualDensity: VisualDensity.compact,
                icon: Icon(
                  Icons.calculate_rounded,
                  size: 19,
                  color: GlassColors.of(context).goldDark,
                ),
              ),
              suffixIconConstraints: const BoxConstraints(
                minWidth: 36,
                minHeight: 36,
              ),
            ),
            onChanged: (_) => setState(() {}),
          );

    // م146 — «رقاقة ميزة» موحّدة: بديل مفاتيح التبديل (toggles) لفتح
    // المحرّرات. المفتاح كان يوحي بإعدادٍ ثنائي بينما الفعل «افتح محرراً»؛
    // الرقاقة تعرض الحالة (تعبئة/عدّاد) وتفتح بالنقر، وزرُّ مسحٍ صغير
    // للإلغاء حيث يلزم (نمط الأنظمة المكتبية القياسي).
    Widget featureChip({
      required Key key,
      required IconData icon,
      required String label,
      required bool active,
      required VoidCallback onTap,
      Key? clearKey,
      VoidCallback? onClear,
    }) {
      final fg = active
          ? GlassColors.of(context).brandText
          : GlassColors.of(context).mut;
      return Material(
        color: active
            ? GlassColors.of(context).brand600.withValues(alpha: .10)
            : GlassColors.of(context).surface2,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(
            color: active
                ? GlassColors.of(context).brand600.withValues(alpha: .45)
                : GlassColors.of(context).line,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: key,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(10, 5, 6, 5),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 15, color: fg),
                const SizedBox(width: 5),
                Text(
                  label,
                  style: TextStyle(
                    height: 1.2,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: fg,
                  ),
                ),
                if (onClear != null) ...[
                  const SizedBox(width: 2),
                  InkWell(
                    key: clearKey,
                    customBorder: const CircleBorder(),
                    onTap: onClear,
                    child: Icon(
                      Icons.close_rounded,
                      size: 14,
                      color: GlassColors.of(context).mut2,
                    ),
                  ),
                ] else
                  const SizedBox(width: 4),
              ],
            ),
          ),
        ),
      );
    }

    // م147 — «تحديد الأسنان» أيقونةٌ فقط بجانب حقل المعالجة (طلب المالك):
    // مربّعٌ صغيرٌ 42 بشارة عدٍّ عند التحديد، يفتح المخطط بالنقر. الضغط
    // المطوّل يمسح التحديد (بديل زر المسح في الرقاقة القديمة).
    final teethActive = hasReport && reportEntries.isNotEmpty;
    final teethIconBtn = Tooltip(
      message: teethActive
          ? 'تحديد الأسنان (${teethCount(reportEntries)})'
          : 'تحديد الأسنان',
      child: Material(
        color: teethActive
            ? GlassColors.of(context).brand600.withValues(alpha: .10)
            : (GlassColors.active(context)
                  ? GlassColors.of(context).surface2
                  : GlassColors.of(context).surface),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(
            color: teethActive
                ? GlassColors.of(context).brand600.withValues(alpha: .50)
                : GlassColors.of(context).line,
            width: teethActive ? 1.1 : .85,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: const Key('rec-report-open'),
          onTap: () {
            if (!hasReport) setState(() => hasReport = true);
            _openReport();
          },
          onLongPress: teethActive
              ? () => setState(() {
                  hasReport = false;
                  reportEntries = [];
                  reportMeta = {};
                })
              : null,
          child: SizedBox(
            width: 32,
            height: 28,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Icon(
                  Icons.grid_view_rounded,
                  size: 18,
                  color: teethActive
                      ? GlassColors.of(context).brandText
                      : GlassColors.of(context).mut,
                ),
                if (teethActive)
                  PositionedDirectional(
                    top: 4,
                    end: 4,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: GlassColors.of(context).brand600,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        '${teethCount(reportEntries)}',
                        style: const TextStyle(
                          height: 1.2,
                          fontSize: 8.5,
                          fontWeight: FontWeight.w800,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );

    final medicalChip = featureChip(
      key: const Key('rec-medical-open'),
      icon: Icons.medical_information_outlined,
      label: _hasMedical ? 'المعلومات الطبية ✓' : 'المعلومات الطبية',
      active: _hasMedical,
      onTap: _openMedicalInfo,
    );

    // يظل الدين مستقلاً عن طريقة سداد الدفعة الأولى.
    final segPays = payments
        .where((p) => p.trim().isNotEmpty && p != 'دين')
        .toSet()
        .toList();
    if (segPays.isEmpty) segPays.add('كاش');
    final paySelected = segPays.contains(payment) ? payment : segPays.first;
    final segStyle = SegmentedButton.styleFrom(
      visualDensity: VisualDensity.compact,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      backgroundColor: GlassColors.of(context).surface2,
      foregroundColor: GlassColors.of(context).mut,
      selectedBackgroundColor: GlassColors.of(context).brand600,
      selectedForegroundColor: Colors.white,
      side: BorderSide(color: GlassColors.of(context).line),
      // لا textStyle هنا: يرث خط العلامة من الثيم (تحديده يدوياً كان
      // يطمس عائلة الخط فتُرسم التسميات بخطٍ غريب).
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
    );
    // م146/هـ (ملاحظة المالك): «كاش/تحويل تُختار مرةً واحدة» — الشريط
    // المقسّم يحمل طريقة الدفع وحدها وتبقى محددةً دائماً، و«دين» زرُّ
    // تبديلٍ مستقل بجانبه (بهوية الدين الذهبية) لا يزاحمها ولا يكررها:
    // تفعيله يفتح حقل الدفعة الأولى فقط، ومسمّى الحقل يُظهر الطريقة
    // المختارة تلقائياً — لا مصدرين لحقيقةٍ واحدة.
    final debtToggle = InkWell(
      key: const Key('rec-debt-toggle'),
      borderRadius: BorderRadius.circular(10),
      onTap: () => setState(() => isDebt = !isDebt),
      child: Row(
        children: [
          Expanded(
            child: Text(
              'تسجيل دين',
              style: TextStyle(
                fontWeight: FontWeight.w700,
                color: palette.ink,
                fontSize: 14,
              ),
            ),
          ),
          Switch.adaptive(
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            value: isDebt,
            activeTrackColor: palette.brand600,
            onChanged: (v) => setState(() => isDebt = v),
          ),
        ],
      ),
    );

    final analysisOn = widget.editEntry == null && triAnalysesEnabled(config);
    Widget summaryLine(String label, String value, {bool strong = false}) =>
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    height: 1.2,
                    fontSize: 12.5,
                    color: GlassColors.of(context).mut,
                  ),
                ),
              ),
              Text(
                value,
                style: TextStyle(
                  height: 1.2,
                  fontSize: strong ? 16 : 13,
                  fontWeight: FontWeight.w800,
                  color: GlassColors.of(context).brandText,
                ),
              ),
            ],
          ),
        );
    Widget sectionTitle(IconData icon, String title) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 19, color: palette.brandText),
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 16,
              height: 1.4,
              fontWeight: FontWeight.w900,
              color: palette.brandText,
            ),
          ),
        ),
      ],
    );
    final paymentPanel = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            sectionTitle(
              Icons.account_balance_wallet_outlined,
              'الدفع والملخص',
            ),
            const SizedBox(height: 18),
            if (_isDoc)
              Container(
                key: const Key('rec-pay-seg-locked'),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: GlassColors.of(context).surface2,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Text(
                  'زيارة توثيقية — دون قيمة أو دفعة',
                  style: TextStyle(height: 1.2, fontSize: 13),
                ),
              )
            else ...[
              Text(
                'طريقة الدفع',
                style: TextStyle(
                  color: palette.mut,
                  fontWeight: FontWeight.w700,
                  fontSize: 12.5,
                ),
              ),
              const SizedBox(height: 7),
              if (segPays.length <= 3 && segPays.every((p) => p.length <= 9))
                SegmentedButton<String>(
                  key: const Key('rec-payment-seg'),
                  style: segStyle,
                  showSelectedIcon: false,
                  expandedInsets: EdgeInsets.zero,
                  segments: [
                    for (final p in segPays)
                      ButtonSegment(
                        value: p,
                        label: Text(
                          p,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  selected: {paySelected},
                  onSelectionChanged: (v) => setState(() => payment = v.first),
                )
              else
                choiceField(
                  const Key('rec-payment-seg'),
                  'طريقة الدفع',
                  paySelected,
                  segPays,
                  (v) => setState(() => payment = v),
                ),
              const SizedBox(height: 12),
              debtToggle,
              if (analysisOn) _analToggle(config),
              if (isDebt) ...[
                const SizedBox(height: 8),
                field(
                  'الدفعة الأولى ($payment)',
                  TextField(
                    textAlign: TextAlign.center,
                    textAlignVertical: TextAlignVertical.center,
                    key: const Key('rec-firstpay'),
                    controller: firstPayCtl,
                    style: const TextStyle(height: 1.2, fontSize: 14),
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: flatField('0'),
                    onChanged: (_) => setState(() {}),
                  ),
                ),
              ],
            ],
            if (analysisOn && hasAnalysis) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      'دفع التحليل',
                      style: TextStyle(height: 1.2, fontSize: 12.5),
                    ),
                  ),
                  SegmentedButton<String>(
                    key: const Key('rec-analysis-pay'),
                    style: segStyle,
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(value: 'كاش', label: Text('كاش')),
                      ButtonSegment(value: 'تحويل', label: Text('تحويل')),
                    ],
                    selected: {analysisPay},
                    onSelectionChanged: (v) =>
                        setState(() => analysisPay = v.first),
                  ),
                ],
              ),
              summaryLine(
                'التحليل · مستقل عن الزيارة',
                '${n(triAnalysesPrice(config))} $cur',
              ),
            ],
          ],
        ),
        if (!_isDoc)
          Column(
            children: [
              Divider(height: compactHeight ? 20 : 26),
              summaryLine(
                'قيمة المعالجة',
                '${n(jsNumOr0(amountCtl.text))} $cur',
              ),
              summaryLine(
                'المدفوع للزيارة',
                '${n(isDebt ? jsNumOr0(firstPayCtl.text) : jsNumOr0(amountCtl.text))} $cur',
              ),
              summaryLine(
                'المتبقي للزيارة',
                '${n(isDebt ? (jsNumOr0(amountCtl.text) - jsNumOr0(firstPayCtl.text)).clamp(0, double.infinity) : 0)} $cur',
                strong: true,
              ),
            ],
          ),
      ],
    );

    // قسم التركيبات — صفّا إدخالٍ كثيفان + سطرُ معاينةٍ واحد.
    // م146/و — تظليلٌ خفيف بحدٍّ ناعم يجمّع الحقول بصرياً.
    final prosSection = Container(
      padding: EdgeInsets.all(compactHeight ? 8 : 10),
      decoration: BoxDecoration(
        color: GlassColors.of(context).surface2.withValues(alpha: .75),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: GlassColors.of(context).line.withValues(alpha: .75),
          width: .8,
        ),
      ),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: choiceField(
                  const Key('rec-labname'),
                  'المختبر',
                  labName,
                  labsList(config),
                  (v) {
                    labName = v;
                    _onLabChanged(labTypesFor(config, labName));
                  },
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: choiceField(
                  const Key('rec-prostype'),
                  'نوع التركيبة',
                  prosType,
                  [
                    for (final t in labTypesFor(config, labName))
                      t['name'].toString(),
                  ],
                  (v) {
                    prosType = v;
                    _onProsTypeChange(labTypesFor(config, labName));
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: TextField(
                  textAlign: TextAlign.center,
                  textAlignVertical: TextAlignVertical.center,
                  key: const Key('rec-prosunits'),
                  controller: prosUnitsCtl,
                  style: const TextStyle(height: 1.2, fontSize: 14),
                  keyboardType: TextInputType.number,
                  decoration: ddec('عدد الوحدات'),
                  onChanged: (_) => _onUnitsChange(),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: TextField(
                  textAlign: TextAlign.center,
                  textAlignVertical: TextAlignVertical.center,
                  key: const Key('rec-prosunitprice'),
                  controller: prosUnitPriceCtl,
                  style: const TextStyle(height: 1.2, fontSize: 14),
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: ddec('سعر الوحدة'),
                  onChanged: (_) => _onUnitsChange(),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: TextField(
                  textAlign: TextAlign.center,
                  textAlignVertical: TextAlignVertical.center,
                  key: const Key('rec-lab'),
                  controller: labValueCtl,
                  style: const TextStyle(height: 1.2, fontSize: 14),
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: ddec('قيمة المعمل'),
                  onChanged: (_) => setState(() {}),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          // المعاينة الحية سطرٌ واحد بثلاث خلايا متباعدة (كانت ثلاثة أسطر).
          Row(
            children: [
              Expanded(
                child: _previewRow(
                  'صافي الربح:',
                  n(prosNet),
                  GlassColors.of(context).goldDark,
                  key: const Key('pros-net'),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: _previewRow(
                  'الطبيب (${prosPctLive.toStringAsFixed(0)}%):',
                  n(prosDocShare),
                  (GlassColors.active(context)
                      ? GlassColors.of(context).green
                      : GlassColors.of(context).brandText),
                  key: const Key('pros-doc'),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: _previewRow(
                  'العيادة (${(100 - prosPctLive).toStringAsFixed(0)}%):',
                  n(prosClinShare),
                  (GlassColors.active(context)
                      ? GlassColors.of(context).green
                      : GlassColors.of(context).brandText),
                  key: const Key('pros-clin'),
                ),
              ),
            ],
          ),
        ],
      ),
    );

    final notesField = TextField(
      textAlign: TextAlign.center,
      textAlignVertical: TextAlignVertical.center,
      key: const Key('rec-notes'),
      controller: notesCtl,
      style: const TextStyle(height: 1.2, fontSize: 14),

      minLines: 1,
      maxLines: 2,
      decoration: flatField('اختياري'),
    );

    // م167 — زر الحفظ بنفس ارتفاع الحقول وزواياها (نظام واحد).
    final saveBtn = FilledButton.icon(
      key: const Key('rec-save'),
      onPressed: _saveDisabled ? null : _save,
      style: FilledButton.styleFrom(
        backgroundColor: GlassColors.of(context).brand600,
        foregroundColor: Colors.white,
        elevation: 1.5,
        minimumSize: const Size.fromHeight(46),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      icon: const Icon(Icons.check_rounded, size: 19),
      label: Text(
        _saving
            ? 'جارٍ الحفظ…'
            : widget.editEntry != null
            ? 'حفظ التعديل'
            : 'حفظ الزيارة',
        style: const TextStyle(
          height: 1.2,
          fontSize: 13,
          fontWeight: FontWeight.w800,
        ),
      ),
    );

    final editing = widget.editEntry != null;
    final fileCode = identityBox(
      'رقم الملف',
      FileCodeBox(
        controller: fileCodeCtl,
        fieldKey: const Key('rec-file-code'),
        compact: true,
        decoration: identityDecoration('رقم الملف'),
        textStyle: const TextStyle(
          height: 1.2,
          fontSize: 14,
          fontWeight: FontWeight.w800,
        ),
        onChanged: (_) => fileCodeEdited = true,
      ),
    );

    const gap = SizedBox(width: 12);
    Widget clinicalForm(bool narrow) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Expanded(
              child: sectionTitle(
                Icons.person_outline_rounded,
                'بيانات المريض',
              ),
            ),
            if (!editing) ...[
              if (!narrow)
                Text('F2', style: TextStyle(color: palette.mut2, fontSize: 11)),
              _patientLookupButton(),
            ],
          ],
        ),
        const SizedBox(height: 9),
        Row(
          children: [
            Expanded(flex: 6, child: identityBox('اسم المريض', nameField)),
            gap,
            Expanded(flex: 4, child: identityBox('رقم الهاتف', phoneField)),
          ],
        ),
        if (showPhone2) ...[
          const SizedBox(height: 10),
          field('رقم ثانٍ', phone2Row),
        ],
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(flex: 9, child: identityBox('العيادة', clinicField)),
            gap,
            Expanded(flex: 9, child: identityBox('التاريخ', dateField)),
            if (!editing && !narrow) ...[
              gap,
              Expanded(flex: 6, child: fileCode),
            ],
          ],
        ),
        if (!editing && narrow) ...[const SizedBox(height: 10), fileCode],
        Divider(height: 29, color: palette.line),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            sectionTitle(Icons.medical_services_outlined, 'المعالجة'),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                medicalChip,
                const SizedBox(width: 8),
                Tooltip(message: 'تحديد الأسنان', child: teethIconBtn),
              ],
            ),
          ],
        ),
        const SizedBox(height: 9),
        Row(
          children: [
            Expanded(flex: 6, child: field('نوع المعالجة', serviceField)),
            gap,
            Expanded(flex: 4, child: field('القيمة ($cur)', amountField)),
          ],
        ),
        if (pros) ...[const SizedBox(height: 16), prosSection],
        if (_isDoc) ...[
          const SizedBox(height: 8),
          const Text('مراجعة لتوثيق الزيارة فقط'),
        ],
        const SizedBox(height: 12),
        field('معلومات مختصرة', notesField),
      ],
    );

    final billing = Container(
      key: const Key('entry-billing'),
      constraints: BoxConstraints(minHeight: _isDoc ? 0 : 404),
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
      decoration: BoxDecoration(
        color: Color.alphaBlend(
          palette.brand600.withValues(alpha: .055),
          palette.surface,
        ),
        border: Border.all(color: palette.brand600.withValues(alpha: .16)),
        borderRadius: BorderRadius.circular(14),
      ),
      child: paymentPanel,
    );
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        if (!editing)
          const SingleActivator(LogicalKeyboardKey.f2): _chooseExistingPatient,
        for (final key in [
          LogicalKeyboardKey.enter,
          LogicalKeyboardKey.numpadEnter,
        ]) ...{
          SingleActivator(key, control: true): () => _save(),
          if (!editing)
            SingleActivator(key, control: true, shift: true): () =>
                _save(keepOpen: true),
        },
      },
      child: LayoutBuilder(
        builder: (context, bounds) {
          final stacked = bounds.maxWidth < 740;
          final narrow = bounds.maxWidth < 580;
          final content = Padding(
            padding: EdgeInsets.fromLTRB(
              narrow ? 12 : 22,
              16,
              narrow ? 12 : 22,
              16,
            ),
            child: stacked
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      clinicalForm(narrow),
                      const SizedBox(height: 18),
                      billing,
                    ],
                  )
                : Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(flex: 65, child: clinicalForm(false)),
                      const SizedBox(width: 24),
                      Expanded(flex: 35, child: billing),
                    ],
                  ),
          );
          return Column(
            key: const Key('desktop-visit-form'),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!bounds.hasBoundedHeight)
                content
              else
                Expanded(
                  child: Scrollbar(
                    controller: _entryScroll,
                    child: SingleChildScrollView(
                      controller: _entryScroll,
                      child: content,
                    ),
                  ),
                ),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 12,
                ),
                decoration: BoxDecoration(
                  color: palette.surface,
                  border: Border(top: BorderSide(color: palette.line)),
                ),
                child: Row(
                  children: [
                    if (!narrow)
                      Expanded(
                        flex: 5,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (_savedInSession > 0)
                              Text(
                                'تم الحفظ في هذه الجلسة  •  $_savedInSession',
                                key: const Key('entry-saved-count'),
                                style: TextStyle(
                                  color: palette.brandText,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 13,
                                ),
                              ),
                            Text(
                              editing
                                  ? 'Ctrl+Enter  حفظ التعديل'
                                  : 'Ctrl+Enter  حفظ    ·    Ctrl+Shift+Enter  حفظ وإضافة أخرى',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                height: 1.45,
                                fontSize: 12,
                                color: palette.mut,
                              ),
                            ),
                          ],
                        ),
                      ),
                    if (!editing) ...[
                      SizedBox(
                        width: narrow ? (bounds.maxWidth - 46) * .55 : 208,
                        height: 46,
                        child: _saveMoreBtn(fullWidth: false),
                      ),
                      const SizedBox(width: 10),
                    ],
                    SizedBox(
                      width: narrow ? (bounds.maxWidth - 46) * .45 : 176,
                      height: 46,
                      child: saveBtn,
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _maybeCard({required bool compact, required Widget child}) => compact
      ? child
      : Card(
          child: Padding(padding: const EdgeInsets.all(14), child: child),
        );

  /// نظام «التحاليل الثلاثية» — علامة صحٍّ + عنوان «التحاليل الثلاثية» بجانب
  /// مفتاح «دين». لا يظهر إلا في وضع الإنشاء (editEntry == null) وحين
  /// الميزة مفعّلة من الإعدادات — كان يظهر دائماً حتى في وضع التعديل حيث
  /// تُتجاهل قيمه صامتاً (خطأ مؤكد). الافتراض عند التفعيل: طريقة الدفع
  /// من دفع الزيارة إن كانت كاش/تحويل وإلا كاش.
  Widget _analToggle(JMap config) {
    // يُخفى في وضع التعديل أو حين الميزة معطّلة.
    if (widget.editEntry != null || !triAnalysesEnabled(config)) {
      return const SizedBox.shrink();
    }
    // م167/ج — مكوّن بارز بوزن «دين»: صحٌّ أكبر وخطٌّ أوضح (كان يبدو
    // إضافةً هامشية وهو ميزة أساسية — ملاحظة المالك).
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: 26,
          height: 26,
          child: Checkbox(
            key: const Key('rec-analysis-toggle'),
            value: hasAnalysis,
            activeColor: (GlassColors.active(context)
                ? GlassColors.of(context).brand600
                : GlassColors.of(context).green),
            visualDensity: VisualDensity.compact,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            onChanged: (v) => setState(() {
              hasAnalysis = v ?? false;
              if (hasAnalysis) {
                analysisPay = (payment == 'كاش' || payment == 'تحويل')
                    ? payment
                    : 'كاش';
              }
            }),
          ),
        ),
        const SizedBox(width: 5),
        Text(
          'التحاليل الثلاثية',
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w800,
            color: hasAnalysis
                ? (widget.horizontal || GlassColors.active(context)
                      ? GlassColors.of(context).brandIcon
                      : GlassColors.of(context).green)
                : GlassColors.of(context).mut,
          ),
        ),
      ],
    );
  }

  /// نظام «التحاليل الثلاثية» — منطقة مبسّطة: قائمة طريقة الدفع فقط.
  /// الاسم والسعر ثابتان من الإعدادات — لا قائمة أسماء ولا حقل سعر.
  Widget _analysisSection({
    required String keyPrefix,
    // م146 — الوضع الكثيف للوح المكتبي: حشوة أصغر وارتفاعٌ طبيعي.
    bool dense = false,
  }) {
    return Container(
      padding: EdgeInsets.all(dense ? 8 : 11),
      decoration: BoxDecoration(
        color: GlassColors.of(context).surface2,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color:
              (GlassColors.active(context)
                      ? GlassColors.of(context).brandIcon
                      : GlassColors.of(context).green)
                  .withValues(alpha: .35),
        ),
      ),
      child: DropdownButtonFormField<String>(
        isDense: !GlassColors.active(context),
        isExpanded: true,
        key: Key('$keyPrefix-analysis-pay'),
        initialValue: analysisPay,
        decoration: const InputDecoration(
          labelText: 'طريقة دفع التحاليل الثلاثية',
          isDense: true,
        ),
        items: const [
          DropdownMenuItem(value: 'كاش', child: Text('كاش')),
          DropdownMenuItem(value: 'تحويل', child: Text('تحويل')),
        ],
        onChanged: (v) => setState(() => analysisPay = v ?? 'كاش'),
      ),
    );
  }

  /// م439 — بطاقة تبديل موحّدة لكل مفاتيح ورقة الزيارة.
  ///
  /// أول طفل في Row تحت Directionality RTL يبدأ من اليمين: النصُّ ثابتٌ
  /// يميناً، وSwitch آخر الطفل ثابتٌ يساراً. FittedBox يمنع قص الكلمات
  /// العربية عند تكبير الخط أو ضيق الهاتف بلا تغيير ارتفاع Grid.
  Widget _formToggleCard({
    required Key switchKey,
    required bool value,
    required void Function(bool) onChanged,
    required String label,
    required bool active,
    Key? labelKey,
    VoidCallback? onLabelTap,
  }) {
    return Container(
      // م441 — minHeight لا height ثابت: مع stretch يمتدّ لخطّ جاره (خلية
      // الدين بجانب القيمة الممدودة)، ويبقى 46 أدنى كما كان.
      constraints: const BoxConstraints(minHeight: 46),
      decoration: BoxDecoration(
        color: active
            ? GlassColors.of(context).brand600.withValues(alpha: .08)
            : (GlassColors.active(context)
                  ? GlassColors.of(context).surface2
                  : GlassColors.of(context).ink.withValues(alpha: .038)),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: active
              ? GlassColors.of(context).brand600.withValues(alpha: .50)
              : GlassColors.of(context).line,
          width: active ? 1.1 : .8,
        ),
      ),
      padding: const EdgeInsetsDirectional.only(start: 7, end: 10),
      child: Row(
        textDirection: TextDirection.rtl,
        children: [
          Expanded(
            child: InkWell(
              key: labelKey,
              onTap: onLabelTap,
              borderRadius: BorderRadius.circular(8),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: AlignmentDirectional.centerStart,
                  child: Text(
                    label,
                    maxLines: 1,
                    softWrap: false,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: active
                          ? GlassColors.of(context).brandText
                          : GlassColors.of(context).mut,
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 5),
          _miniSwitch(key: switchKey, value: value, onChanged: onChanged),
        ],
      ),
    );
  }

  /// مفتاح تبديل مصغّر بنمط iOS (المسار الفاتح والإبهام الأبيض الكبير).
  Widget _miniSwitch({
    required Key key,
    required bool value,
    required void Function(bool) onChanged,
  }) {
    return Transform.scale(
      scale: .78,
      alignment: AlignmentDirectional.centerStart,
      child: Switch(
        key: key,
        value: value,
        onChanged: onChanged,
        activeTrackColor: GlassColors.of(context).brand600,
        thumbColor: const WidgetStatePropertyAll(Colors.white),
        inactiveTrackColor: GlassColors.of(
          context,
        ).faint2.withValues(alpha: .25),
        trackOutlineColor: WidgetStatePropertyAll(GlassColors.of(context).line),
        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
    );
  }

  Widget _todayCell({
    required Key key,
    required String value,
    required String label,
    Color? color,
    required VoidCallback onTap,
  }) {
    return Expanded(
      child: InkWell(
        key: key,
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 11),
          decoration: BoxDecoration(
            border: Border(
              right: BorderSide(
                color: GlassColors.of(context).line.withValues(alpha: .35),
                width: .5,
              ),
            ),
          ),
          child: Column(
            children: [
              Text(
                value,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w900,
                  // الفارغ «—» ذهبي كما الأصل.
                  color: value == '—'
                      ? GlassColors.of(context).goldDark
                      : (color ?? GlassColors.of(context).brandText),
                ),
              ),
              Text(
                label,
                style: TextStyle(
                  fontSize: 11.5,
                  color: (color ?? GlassColors.of(context).brandText)
                      .withValues(alpha: .72),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _previewRow(
    String label,
    String value,
    Color color, {
    required Key key,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1.5),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                color: GlassColors.of(context).mut,
              ),
            ),
          ),
          Text(
            value,
            key: key,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w800,
              color: color,
            ),
          ),
        ],
      ),
    );
  }

  // ═══ لوحات تفصيل العدادات ═══

  void _openSheet(String kind) {
    // م470 — كلُّ لوحةٍ بمداها المفهرس لا بالتاريخ كلِّه: «مرضى اليوم»
    // يقرأ `date == اليوم` من السجلات والتركيبات، و«دين اليوم» `date ==
    // اليوم` من كتلة الديون (فهرسُ م225) — وهما شرطا منطقهما الأصليّ
    // حرفياً، بترتيب rowid. و«كشف الحساب» يجلب مداه عند كلِّ تغيير.
    final repos = ref.read(reposProvider);
    final today = getCurrentDate();
    final isPatients = kind == 'patients';
    final records = isPatients
        ? entryLiveRows(repos, 'records', 'date = ?', [today])
        : const <JMap>[];
    final prosthetics = isPatients
        ? entryLiveRows(repos, 'prosthetics', 'date = ?', [today])
        : const <JMap>[];
    final debts = kind != 'income' && !isPatients
        ? entryLiveRows(repos, 'debts', "json_extract(data, '\$.date') = ?", [
            today,
          ])
        : const <JMap>[];
    final cur = ref.read(currencyProvider);
    final n = formatNumber;

    // م98 — كشف الدخل صار «كشفَ حساب» بمدى تاريخي وفلاتر — ودجةُ حالةٍ
    // مستقلة (تاريخا من/إلى + فلترا العيادة والدفع)، والافتراض اليوم
    // فيبقى فتحُه المعتاد «دخل اليوم» كما كان حرفياً.
    if (kind == 'income') {
      final cfg = ref.read(appConfigProvider);
      final clinics = [
        if (cfg['clinics'] is List)
          for (final c in cfg['clinics'] as List) '$c',
      ];
      final payments = [
        if (cfg['payments'] is List)
          for (final p in cfg['payments'] as List) '$p',
      ];
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: GlassColors.of(context).surface,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        builder: (_) => _IncomeStatementSheet(
          load: (from, to) => entryIncomeRangeTables(repos, from, to),
          clinics: clinics,
          payments: payments,
          currency: cur,
        ),
      );
      return;
    }

    final title = kind == 'patients' ? 'مرضى اليوم' : 'دين اليوم';

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: GlassColors.of(context).surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (context) {
        Widget clinicHeader(String clinic) => Padding(
          padding: const EdgeInsets.only(top: 10, bottom: 4),
          child: Row(
            children: [
              Icon(
                Icons.local_hospital_rounded,
                size: 14,
                color: GlassColors.of(context).brandIcon,
              ),
              const SizedBox(width: 5),
              Text(
                clinic,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  color: GlassColors.of(context).brandText,
                ),
              ),
            ],
          ),
        );

        Widget rowCard(Widget child) => Container(
          margin: const EdgeInsets.symmetric(vertical: 2),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: BoxDecoration(
            color: GlassColors.of(context).surface2,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: GlassColors.of(context).line),
          ),
          child: child,
        );

        final children = <Widget>[];
        if (kind == 'patients') {
          final groups = todayPatientsByClinic(records, prosthetics);
          if (groups.isEmpty) {
            children.add(_sheetEmpty('لا مرضى اليوم'));
          }
          for (final g in groups) {
            children.add(clinicHeader(g.clinic));
            for (final p in g.patients) {
              children.add(
                rowCard(
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              p.name,
                              style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            if (p.services.isNotEmpty)
                              Text(
                                p.services.join('، '),
                                style: TextStyle(
                                  fontSize: 11,
                                  color: GlassColors.of(context).mut2,
                                ),
                              ),
                          ],
                        ),
                      ),
                      Text(
                        '${p.visits} زيارة',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: GlassColors.of(context).mut,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            }
          }
        } else {
          final groups = todayDebtByClinic(debts);
          if (groups.isEmpty) {
            children.add(_sheetEmpty('لا ديون اليوم 🎉'));
          }
          for (final g in groups) {
            children.add(clinicHeader(g.clinic));
            for (final p in g.patients) {
              children.add(
                rowCard(
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              p.name,
                              style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            Text(
                              '${p.service.isNotEmpty ? '${p.service} · ' : ''}'
                              'الإجمالي ${n(p.total)} · المدفوع ${n(p.paid)}',
                              style: TextStyle(
                                fontSize: 11,
                                color: GlassColors.of(context).mut2,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Text(
                        '${n(p.remaining)} $cur',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                          color: GlassColors.of(context).red,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            }
            children.add(
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        'إجمالي ${g.clinic}',
                        style: TextStyle(
                          fontSize: 11,
                          color: GlassColors.of(context).mut,
                        ),
                      ),
                    ),
                    Text(
                      '${n(g.total)} $cur',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                        color: GlassColors.of(context).red,
                      ),
                    ),
                  ],
                ),
              ),
            );
          }
        }

        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 42,
                  height: 4,
                  decoration: BoxDecoration(
                    color: GlassColors.of(context).faint2,
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Icon(
                      kind == 'patients'
                          ? Icons.people_rounded
                          : kind == 'income'
                          ? Icons.credit_card_rounded
                          : Icons.error_outline_rounded,
                      size: 17,
                      color: kind == 'debt'
                          ? GlassColors.of(context).red
                          : GlassColors.of(context).brandIcon,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        title,
                        key: Key('sheet-$kind'),
                        style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    IconButton(
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close_rounded, size: 18),
                    ),
                  ],
                ),
                Flexible(
                  child: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: children,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _sheetEmpty(String msg) => Padding(
    padding: const EdgeInsets.all(18),
    child: Center(
      child: Text(
        msg,
        style: TextStyle(fontSize: 12, color: GlassColors.of(context).mut2),
      ),
    ),
  );
}

/// ============================================================================
///  م98 — «كشف الحساب»: كشف الدخل بمدى تاريخي وفلاتر
/// ============================================================================
///
///  تطوير لوحة «دخل اليوم» بطلب المالك الحرفي:
///    ١) الأحدث إضافةً يتصدّر دائماً (فرز incomeByClinicRange على createdAt).
///    ٢) فلترة بالعيادة وطريقة الدفع (الكل افتراضاً، ويتراكبان).
///    ٣) مدى تاريخي «من/إلى» بتقويمَين (الأقصى اليوم) — الافتراض
///       من=إلى=اليوم فيبقى الفتح المعتاد «دخل اليوم» بعينه، ومدُّ المدى
///       يقلب العنوان إلى «كشف حساب من س إلى ص» ويعرض تاريخ كل صف.
///
///  الإجماليات (لكل عيادة والكلي) تتبع المدى والفلاتر معاً — مفتاح
///  الإجمالي `sheet-income-total` القديم بعينه فلا يمسّ اختبار م23.
class _IncomeStatementSheet extends StatefulWidget {
  const _IncomeStatementSheet({
    required this.load,
    required this.clinics,
    required this.payments,
    required this.currency,
  });

  /// م470 — صفوفُ المدى `[from..to]` (مجموعةٌ أعمُّ مضمونة لشرط
  /// `incomeByClinicRange`) بدل الجدولين كاملين في الذاكرة.
  final ({List<JMap> records, List<JMap> prosthetics}) Function(
    String from,
    String to,
  )
  load;
  final List<String> clinics;
  final List<String> payments;
  final String currency;

  @override
  State<_IncomeStatementSheet> createState() => _IncomeStatementSheetState();
}

class _IncomeStatementSheetState extends State<_IncomeStatementSheet> {
  late String _from;
  late String _to;

  // م470 — آخرُ مدىً جُلب وصفوفُه: يُعاد الجلبُ عند تغيّر المدى فقط.
  (String, String)? _loadedRange;
  ({List<JMap> records, List<JMap> prosthetics})? _loaded;

  ({List<JMap> records, List<JMap> prosthetics}) get _tables {
    final range = (_from, _to);
    final cached = _loaded;
    if (cached != null && _loadedRange == range) return cached;
    _loadedRange = range;
    return _loaded = widget.load(_from, _to);
  }

  String? _clinic; // null = الكل
  String? _payment; // null = الكل

  @override
  void initState() {
    super.initState();
    _from = getCurrentDate();
    _to = _from;
  }

  bool get _isToday => _from == _to && _from == getCurrentDate();
  bool get _multiDay => _from != _to;

  String get _title => _isToday
      ? 'دخل اليوم'
      : _multiDay
      ? 'كشف حساب من $_from إلى $_to'
      : 'كشف حساب يوم $_from';

  DateTime _parse(String d) => DateTime.parse(d);
  String _fmt(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  Future<void> _pick({required bool isFrom}) async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _parse(isFrom ? _from : _to),
      firstDate: DateTime(2020),
      lastDate: now,
      locale: const Locale('ar'),
    );
    if (picked == null || !mounted) return;
    setState(() {
      if (isFrom) {
        _from = _fmt(picked);
        // «إلى» لا تسبق «من».
        if (_to.compareTo(_from) < 0) _to = _from;
      } else {
        _to = _fmt(picked);
        if (_to.compareTo(_from) < 0) _from = _to;
      }
    });
  }

  Widget _dateChip({
    required Key key,
    required String label,
    required String value,
    required VoidCallback onTap,
  }) => Expanded(
    child: InkWell(
      key: key,
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: GlassColors.of(context).surface2,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: GlassColors.of(context).line),
        ),
        child: Row(
          children: [
            Icon(
              Icons.calendar_month_rounded,
              size: 14,
              color: GlassColors.of(context).brandIcon,
            ),
            const SizedBox(width: 5),
            Text(
              '$label: ',
              style: TextStyle(
                fontSize: 11,
                color: GlassColors.of(context).mut2,
              ),
            ),
            Expanded(
              child: Text(
                value,
                textDirection: TextDirection.ltr,
                textAlign: TextAlign.left,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _filterDrop({
    required Key key,
    required String label,
    required String? value,
    required List<String> options,
    required void Function(String?) onChanged,
  }) => Expanded(
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: GlassColors.of(context).surface2,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: GlassColors.of(context).line),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String?>(
          key: key,
          value: value,
          isExpanded: true,
          isDense: true,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
            color: GlassColors.of(context).ink,
          ),
          hint: Text(
            '$label: الكل',
            style: TextStyle(
              fontSize: 11.5,
              color: GlassColors.of(context).mut2,
            ),
          ),
          items: [
            DropdownMenuItem<String?>(
              value: null,
              child: Text(
                '$label: الكل',
                style: const TextStyle(fontSize: 11.5),
              ),
            ),
            for (final o in options)
              DropdownMenuItem<String?>(
                value: o,
                child: Text(
                  o,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 11.5),
                ),
              ),
          ],
          onChanged: onChanged,
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final n = formatNumber;
    final cur = widget.currency;
    final src = _tables;
    final groups = incomeByClinicRange(
      src.records,
      src.prosthetics,
      from: _from,
      to: _to,
      clinic: _clinic,
      payment: _payment,
    );
    num grand = 0;
    for (final g in groups) {
      grand += g.total;
    }

    // خيارات الفلاتر: عيادات الإعدادات + «بدون عيادة»، وطرق الدفع +
    // «دين» (دفعات الديون تحمل هذه القيمة في صفوف السجلات).
    final clinicOptions = {...widget.clinics, 'المركز', kNoClinic}.toList();
    final paymentOptions = [
      ...widget.payments,
      if (!widget.payments.contains('دين')) 'دين',
    ];

    Widget clinicHeader(String clinic) => Padding(
      padding: const EdgeInsets.only(top: 10, bottom: 4),
      child: Row(
        children: [
          Icon(
            Icons.local_hospital_rounded,
            size: 14,
            color: GlassColors.of(context).brandIcon,
          ),
          const SizedBox(width: 5),
          Text(
            clinic,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w800,
              color: GlassColors.of(context).brandText,
            ),
          ),
        ],
      ),
    );

    Widget rowCard(Widget child) => Container(
      margin: const EdgeInsets.symmetric(vertical: 2),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: GlassColors.of(context).surface2,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: GlassColors.of(context).line),
      ),
      child: child,
    );

    final children = <Widget>[];
    if (groups.isEmpty) {
      children.add(
        Padding(
          padding: const EdgeInsets.all(18),
          child: Center(
            child: Text(
              _isToday ? 'لا دخل اليوم' : 'لا دخل في المدى المحدد',
              style: TextStyle(
                fontSize: 12,
                color: GlassColors.of(context).mut2,
              ),
            ),
          ),
        ),
      );
    }
    for (final g in groups) {
      children.add(clinicHeader(g.clinic));
      for (final p in g.patients) {
        final sub = [
          if (p.service.isNotEmpty) p.service,
          if (p.payment.isNotEmpty) p.payment,
          if (_multiDay) p.date,
        ].join(' · ');
        children.add(
          rowCard(
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        p.name,
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (sub.isNotEmpty)
                        Text(
                          sub,
                          style: TextStyle(
                            fontSize: 11,
                            color: GlassColors.of(context).mut2,
                          ),
                        ),
                    ],
                  ),
                ),
                Text(
                  '${n(p.amount)} $cur',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    color: GlassColors.of(context).goldDark,
                  ),
                ),
              ],
            ),
          ),
        );
      }
      children.add(
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  'إجمالي ${g.clinic}',
                  style: TextStyle(
                    fontSize: 11,
                    color: GlassColors.of(context).mut,
                  ),
                ),
              ),
              Text(
                '${n(g.total)} $cur',
                style: const TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          ),
        ),
      );
    }
    if (groups.isNotEmpty) {
      children.add(const Divider(height: 16));
      children.add(
        Row(
          children: [
            const Expanded(
              child: Text(
                'الإجمالي',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w900),
              ),
            ),
            Text(
              '${n(grand)} $cur',
              key: const Key('sheet-income-total'),
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w900,
                color: GlassColors.of(context).goldDark,
              ),
            ),
          ],
        ),
      );
    }

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 42,
              height: 4,
              decoration: BoxDecoration(
                color: GlassColors.of(context).faint2,
                borderRadius: BorderRadius.circular(3),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Icon(
                  Icons.credit_card_rounded,
                  size: 17,
                  color: GlassColors.of(context).brandIcon,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    _title,
                    key: const Key('sheet-income'),
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close_rounded, size: 18),
                ),
              ],
            ),
            // ── المدى التاريخي: من / إلى ──
            Row(
              children: [
                _dateChip(
                  key: const Key('income-range-from'),
                  label: 'من',
                  value: _from,
                  onTap: () => _pick(isFrom: true),
                ),
                const SizedBox(width: 8),
                _dateChip(
                  key: const Key('income-range-to'),
                  label: 'إلى',
                  value: _to,
                  onTap: () => _pick(isFrom: false),
                ),
              ],
            ),
            const SizedBox(height: 6),
            // ── الفلترة: العيادة / طريقة الدفع ──
            Row(
              children: [
                _filterDrop(
                  key: const Key('income-filter-clinic'),
                  label: 'العيادة',
                  value: _clinic,
                  options: clinicOptions,
                  onChanged: (v) => setState(() => _clinic = v),
                ),
                const SizedBox(width: 8),
                _filterDrop(
                  key: const Key('income-filter-payment'),
                  label: 'الدفع',
                  value: _payment,
                  options: paymentOptions,
                  onChanged: (v) => setState(() => _payment = v),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: children,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// م435 — مربّعُ «مراجعة» الرماديّ: حقلٌ مُقفلٌ **بنفس مقاييس حقول dec
/// حرفياً** (تعبئة ink .045 · حدّ line .7 · نصف قطر 12 · حشوة 13 عموديّة)
/// وبلا أيِّ نصٍّ — قرار المالك: «المربع باللون الرمادي بدون نص».
/// ويبقى قابلاً للمس كي يشرح نفسَه بلمسة (توأم LockedField في السلوك لا
/// الشكل).
class _ReviewGhostField extends StatelessWidget {
  const _ReviewGhostField({super.key});

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: kReviewLockedMsg,
      triggerMode: TooltipTriggerMode.tap,
      child: Container(
        height: GlassColors.active(context) ? 36 : 46,
        decoration: BoxDecoration(
          color: GlassColors.of(context).ink.withValues(alpha: .045),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: GlassColors.of(context).line, width: .7),
        ),
      ),
    );
  }
}
