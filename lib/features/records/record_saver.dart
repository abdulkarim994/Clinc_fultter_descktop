/// ============================================================================
///  حفظ السجل — نقل حرفي لمنطق saveRec في AddRecord.vue (مسار الإنشاء)
/// ============================================================================
///
///  نفس البنية المالية بايتاً ببايت: سجل عادي أو تركيبة (isProsthetic بنفس
///  التعبير النمطي)، لقطة نسب مجمّدة عند الإنشاء، دينٌ مرتبط عند «دين» بنوع
///  regular/prosthetic مع الدفعة الأولى (قسط + سجل isDebtPayment بخدمة
///  «دفعة أولى (دين)» أو «تركيبات (دفعة أولى)») وحسابات labPaid/doctorEarned
///  للتركيبات — والكتابة عبر upsertLocal فتُختم dirty+HLC وتدخل طابور
///  المزامنة. مسار التعديل (editId) يُنقل لاحقاً؛ هذا مسار الإنشاء الكامل.
library;

import '../../core/file_code.dart' show normalizeFileCode;
import '../../core/error_log.dart' show recordError;
import '../../core/money.dart' show fromCents, quantize, shareCents, toCents;
import '../../core/locked_services.dart' show isDocumentationOnly, kReviewService;
import '../../core/utils/js_compat.dart';
import '../../core/utils/uid.dart';
import '../../data/audit/audit_trail.dart' show recordAudit;
import '../../data/db/local_db.dart' show LocalDb;
import '../../data/rates/rate_snapshot.dart';
import '../../data/repositories/repositories.dart';
import '../../data/sync/feature_flags.dart';
import '../patients/archive_store.dart' show PatientArchiveStore;
// م329 — الحلُّ الكسولُ للهوية: صفوفُ الربط بـgetById عند الحاجة لا فهرسٌ
// من ثلاثةِ جداولَ كاملةٍ مع كلِّ حفظ (مقيس: 348 صفاً لهويّةِ صفٍّ واحد).
import '../patients/patients_logic.dart' show LazyIdentityResolver;
import '../staff/staff_session.dart' show staffCreatedBy;
import '../../core/utils/ar_normalize.dart' show arNorm, arNormSql, normPhone;
import '../settings/analyses3.dart'
    show
        kTriAnalysesName,
        scanTriAnalyses,
        triAnalysesEnabled,
        triAnalysesPrice,
        triRepeatGate,
        triRepeatMonths;

typedef JMap = Map<String, Object?>;

/// نقل utils/format.isProsthetic حرفياً.
final _prosRe = RegExp(
  '(تركيب|بروتيز|جسر|طقم|crown|prosth)',
  caseSensitive: false,
);
bool isProsthetic(String? service) =>
    (service != null && _prosRe.hasMatch(service)) || service == 'تركيبات';

/// مدخل تحليلٍ مخبري مرافق للزيارة — نظام «التحاليل» (دخل مخبري خاص
/// بالعيادة، معزول مالياً عن كل شيء). عند تفعيله على النموذج يُكتب صفُّ
/// تحليلٍ موسومٌ [isAnalysis]=1 في جدول السجلات نفسه — لا جدول جديد.
class AnalysisInput {
  const AnalysisInput({
    required this.name,
    required this.price,
    required this.payment,
  });

  /// اسم التحليل (من قائمة التحاليل المفعّلة في الإعدادات).
  final String name;

  /// قيمة التحليل (حرة على النموذج).
  final num price;

  /// طريقة الدفع (كاش/تحويل) — معزولة عن دفع الزيارة نفسها.
  final String payment;
}

/// دالة نقية عليا لبناء مدخل التحليل الثلاثي — تعيد null إن لم تتحقق
/// جميع الشروط: وضع الإنشاء (creating)، ووضع العلامة (checked)، وتفعيل
/// الميزة في الإعدادات (triAnalysesEnabled)، وسعرٌ موجب (> 0). وإلا
/// تعيد AnalysisInput بالاسم الثابت والسعر من الإعدادات وطريقة الدفع
/// المطبّعة (أي قيمة غير 'تحويل' تُعامل 'كاش').
AnalysisInput? triAnalysisFor({
  required bool creating,
  required bool checked,
  required Map<String, Object?> cfg,
  required String payment,
}) {
  if (!creating) return null;
  if (!checked) return null;
  if (!triAnalysesEnabled(cfg)) return null;
  final price = triAnalysesPrice(cfg);
  if (price <= 0) return null;
  return AnalysisInput(
    name: kTriAnalysesName,
    price: price,
    payment: payment == 'تحويل' ? 'تحويل' : 'كاش',
  );
}

/// م147 — إضافة تحليلٍ ثلاثيٍّ إلى زيارةٍ **قائمة** (من جدول إدخال اليوم أو
/// ثلاث نقاط بطاقة المريض)، بسلوكٍ مطابقٍ لإضافته من «زيارة جديدة»: السعر
/// ثابتٌ من الإعدادات، والطريقة المختارة (كاش/تحويل) وحدها متغيّرة. يكتب
/// صفَّ isAnalysis معزولاً مربوطاً بـ[analysisOf] (معرّف صف الزيارة) عبر
/// المستودع المتزامن — نفس بنية الصف في [saveNewRecord] حرفياً.
///
/// يعيد true إن كُتب الصف، وfalse إن تعذّر (ميزة معطّلة أو سعرٌ ≤ 0) —
/// فلا صفوف تحليلٍ شبح. لا يمسّ الزيارة الأصل ولا أي حارسٍ مالي.
bool addAnalysisToVisit(
  Repositories repos, {
  required String analysisOf,
  required String patientName,
  String? patientId,
  required String clinic,
  required String date,
  String? incomeDate,
  required Map<String, Object?> cfg,
  required String payment,

  /// م187 — هاتف المريض للبوابة (الهوية بالهاتف لا بالاسم).
  String phone = '',

  /// م187 — تجاوزُ **التحذير** وحده بعد موافقة الطبيب الصريحة (هوية
  /// غير مؤكَّدة: اسمٌ مكرر بلا هاتف مميِّز). الحجب القاطع لا يُتجاوَز.
  bool overrideWarn = false,
  PatientReadScope? visitScope,
  PatientVisitKey? visitKey,
}) {
  if ((visitScope == null) != (visitKey == null) ||
      (visitKey != null && visitKey.id != analysisOf)) {
    return false;
  }
  if (!triAnalysesEnabled(cfg)) return false;
  final aPrice = quantize(triAnalysesPrice(cfg));
  if (aPrice <= 0) return false;
  // م149 — حارس قاعدة التكرار في الكاتب نفسه (دفاعٌ في العمق): أي مسارِ
  // استدعاءٍ مستقبلي لا يفحص مسبقاً يُصَدُّ هنا أيضاً — فلا صف يخالف المدة.
  // م187 — البوابة بدرجتيها: الحجب يُصدّ دائماً، والتحذير يمضي فقط بعلم
  // [overrideWarn] الصريح (الواجهة تضعه بعد موافقة الطبيب).
  final allRecs = repos.records.getAll().cast<Map<String, Object?>>();
  final gate = triRepeatGate(
    scan: scanTriAnalyses(
      allRecs,
      patientId: patientId,
      patientName: patientName,
      phone: phone,
      normalize: arNorm,
      normPhone: normPhone,
      // م189 — الحلّال الموروث في الكاتب أيضاً (دفاعٌ في العمق): يجب أن
      // يحكم الكاتبُ والواجهةُ بنفس الهوية حتماً، وإلا صدّ الكاتبُ ما
      // أجازته البوابة (أو العكس).
      phoneOfRow: LazyIdentityResolver(
        records: repos.records.getById,
        prosthetics: repos.prosthetics.getById,
        debts: repos.debts.getById,
      ).phoneOf,
    ),
    today: getCurrentDate(),
    repeatMonths: triRepeatMonths(cfg),
  );
  if (gate.isBlocked) return false;
  if (gate.isWarning && !overrideWarn) return false;
  final aPay = payment == 'تحويل' ? 'تحويل' : 'كاش';
  final nowMod = jsNow();
  // م189 — الصفّ يُسكّ **بهويته كاملة** (هاتفٌ + معرّف) كصفوف الدفعات في
  // م181. كان يُكتب بلا هاتفٍ إطلاقاً، فكانت ثمرتاه المُبلَّغتان:
  //  • التنبيه يقول «لا رقم هاتف يميّز بينهما» ولو كان للمريض رقم —
  //    لأن الصفّ المخزَّن الذي يُقارَن به لا يحمل رقماً.
  //  • وصفٌّ بلا هوية يلد ملفاً فارغاً بصفر زيارات في سجلات المريض.
  final aPhone = phone.trim();
  final aPid =
      patientId ??
      (isPhoneIdentityEnabled() && aPhone.isNotEmpty
          ? patientKeyFor(name: patientName.trim(), phone: aPhone)
          : null);
  if (visitScope != null) {
    try {
      if (repos.patientReads.readVisit(visitScope, visitKey!) == null) {
        return false;
      }
    } catch (_) {
      return false;
    }
  }
  repos.records.upsertLocal({
    'id': genId(),
    'createdBy': ?staffCreatedBy(),
    'date': date,
    'name': patientName,
    'patient_name': patientName,
    'amount': aPrice,
    'phone': ?(aPhone.isEmpty ? null : aPhone),
    'patient_id': ?aPid,
    'clinic': clinic,
    'clinic_id': clinic,
    'service': 'تحاليل',
    'payment': aPay,
    'incomeDate': ?incomeDate,
    // حرّاس العزل — عددٌ لا منطقيّ (توأم صف saveNewRecord حرفياً).
    'isAnalysis': 1,
    'isDebt': 0,
    'isPros': 0,
    'isDebtPayment': 0,
    'analysisName': kTriAnalysesName,
    'analysisOf': analysisOf,
    // م187 — أثرُ التجاوز على الصف (عددٌ لا منطقيّ) للتتبّع لاحقاً.
    if (overrideWarn) 'triOverride': 1,
    '_t': 'r',
    '_activityAt': nowMod,
  });
  return true;
}

class SaveRecordInput {
  const SaveRecordInput({
    required this.name,
    required this.date,
    required this.amount,
    required this.clinic,
    required this.service,
    required this.payment,
    this.isDebt = false,
    this.firstPay = 0,
    this.phone = '',
    this.phone2 = '',
    this.selectedPatientId = '',
    this.expectedFileCode = '',
    this.fileCodeEdited = false,
    this.notes = '',
    this.labValue = 0,
    this.prosType = '',
    this.prosUnits = 1,
    this.prosUnitPrice = 0,
    this.labStatus = '',
    this.labName = '',
    this.report,
    this.incomeDate = '',
    this.analysis,
  });

  final String name;
  final String date;
  final num amount;
  final String clinic;
  final String service;
  final String payment;
  final bool isDebt;
  final num firstPay;
  final String phone;
  final String phone2;

  /// m399: exact registry id explicitly selected by the caller, never a guess.
  /// A stale id or changed name/phone association rejects the entire save.
  final String selectedPatientId;

  /// Code displayed for this identity at submission (not a stale new-patient
  /// candidate). A valid nonempty mismatch rejects before any visit is written.
  /// Empty preserves the legacy name/phone-only API.
  final String expectedFileCode;

  /// True only for an explicit user edit; a taken automatic candidate for a
  /// genuinely new/uncoded patient may still be reassigned after saving.
  final bool fileCodeEdited;
  final String notes;
  final num labValue;
  final String prosType;
  final num prosUnits;
  final num prosUnitPrice;
  final String labStatus;
  final String labName;
  final JMap? report;

  /// م101 — يوم احتساب الإيراد حين يختلف عن تاريخ السجل (فارغ = التاريخ
  /// نفسه): يقرؤه جدول دخل اليوم فلا يُحسب المبلغ في يومين.
  final String incomeDate;

  /// نظام «التحاليل» — تحليلٌ مخبري مرافق للزيارة (null = لا تحليل).
  /// يُكتب صفَّه المعزول في نفس معاملة الحفظ. **وضع التعديل يمرّره null**
  /// (لا يُعاد إنشاء التحليل عند استبدال السجل).
  final AnalysisInput? analysis;
}

class SaveRecordResult {
  const SaveRecordResult({
    required this.entryId,
    this.debtId,
    this.patientId,
    required this.isPros,
    required this.message,
    this.followUpWarning = '',
  });

  final String entryId;
  final String? debtId;

  /// Exact registry row written by the saver (not a name/phone-derived key).
  /// Optional for backward-compatible construction by older callers.
  final String? patientId;
  final bool isPros;
  final String message;
  final String followUpWarning;
}

/// رسائل التحقق العربية نفسها (كانت toasts).
String? validateRecordInput(SaveRecordInput f) {
  if (f.name.trim().isEmpty) return 'يرجى إدخال اسم المريض';
  if (f.date.isEmpty) return 'يرجى اختيار التاريخ';
  // م254 — 🔴 عِلَّةٌ قاطعةٌ كشفها اختبارُ حفظٍ من طرفٍ إلى طرف: سجلُّ
  // «مراجعة» قيمتُه صفرٌ **بالتصميم**، وهذا الحارسُ كان يرفضه ⇒ ميزةُ م253
  // كانت **غيرَ قابلةٍ للاستعمال** أصلاً (تُختار المعالجةُ فلا يُحفظ شيء).
  // ولم يكشفها شيءٌ في م253 لأن اختباراتي فحصت الواجهةَ والمالية ولم
  // تُكمل دورةَ الحفظ. والصفرُ يبقى مرفوضاً لكلِّ ما عداها.
  if (f.amount.isNaN ||
      (isDocumentationOnly(f.service) ? f.amount < 0 : f.amount <= 0)) {
    return isDocumentationOnly(f.service)
        ? 'قيمة المراجعة صفر — لا تُدخل قيمةً سالبة'
        : 'يرجى إدخال قيمة صحيحة أكبر من صفر';
  }
  if (f.clinic.isEmpty) return 'يرجى اختيار العيادة';
  if (f.service.isEmpty) return 'يرجى اختيار الخدمة';
  return null;
}

/// m399: resolve the write destination without changing any registry/history.
/// Legacy callers retain their keys only when doing so is unambiguous.
({String rowId, String? pid}) _newVisitIdentity(
  Repositories repos,
  SaveRecordInput f,
) {
  final name = f.name.trim();
  final legacyPid = isPhoneIdentityEnabled()
      ? patientKeyFor(name: name, phone: f.phone)
      : null;
  final legacyRowId = legacyPid != null && legacyPid.startsWith('p:')
      ? legacyPid
      : name;
  final selectedId = f.selectedPatientId.trim();
  final expected = normalizeFileCode(f.expectedFileCode);
  Never refuse(String message) => throw ArgumentError(message);
  bool active(JMap row) => !jsTruthy(row['_deleted']);
  bool sameName(JMap row) => arNorm('${row['name'] ?? ''}') == arNorm(name);
  final phone = normPhone(f.phone);
  bool compatible(JMap row) {
    final existingPhone = normPhone(row['phone']);
    return sameName(row) &&
        (existingPhone == phone || (phone.isNotEmpty && existingPhone.isEmpty));
  }

  JMap? row;
  if (selectedId.isNotEmpty) {
    row = repos.patients.getById(selectedId);
    if (row == null ||
        !active(row) ||
        !sameName(row) ||
        normPhone(row['phone']) != phone) {
      refuse(
        'تغيّر الملف المختار أو اسمه أو هاتفه — أعد اختيار المريض قبل حفظ الزيارة',
      );
    }
  } else {
    // A derived/name key is not proof of identity: inspect all same-name
    // registry candidates, including custom ids, before choosing a destination.
    final owner = repos.db.getOwnerUid();
    final candidates = repos.db.query(
      'SELECT id, name, phone FROM patients WHERE _deleted = 0 '
      'AND ${arNormSql('name')} = ?'
      '${owner == null ? '' : ' AND ${LocalDb.ownerPredicate()}'}',
      [arNorm(name), ?owner],
    );
    if (phone.isEmpty &&
        candidates.any((r) => normPhone(r['phone']).isNotEmpty)) {
      refuse(
        'الهاتف فارغ ويوجد ملف بهذا الاسم وله هاتف — اختر المريض صراحة وأكّد هاتفه قبل حفظ الزيارة',
      );
    }
    final exact = candidates
        .where((r) => normPhone(r['phone']) == phone)
        .toList();
    final legacy = candidates.where(compatible).toList();
    final matches = exact.isNotEmpty ? exact : legacy;
    if (matches.length > 1 ||
        (exact.isEmpty &&
            matches.isNotEmpty &&
            candidates.length > matches.length)) {
      refuse(
        'يوجد أكثر من ملف بهذا الاسم والهاتف — اختر المريض صراحة قبل حفظ الزيارة',
      );
    }
    if (matches.length == 1) {
      row = repos.patients.getById('${matches.single['id']}');
      if (row == null || !active(row) || !compatible(row)) {
        refuse('تغيّر ملف المريض — أعد اختياره قبل حفظ الزيارة');
      }
    } else {
      // No compatible row: do not overwrite a differently identified or
      // tombstoned row occupying the legacy creation key, even without a code.
      if (repos.patients.getById(legacyRowId) != null) {
        refuse(
          'مفتاح المريض مستخدم لملف آخر — راجع الاسم والهاتف واختر الملف الصحيح',
        );
      }
    }
  }

  final rowId = row == null ? legacyRowId : '${row['id']}';
  final current = normalizeFileCode('${row?['file_code'] ?? ''}');
  if (expected != null && current != null && expected != current) {
    refuse(
      'رقم الملف $expected لا يطابق الملف الموجود $current لنفس المريض — '
      'لم تُحفظ الزيارة. اختر الملف الصحيح أو ميّز الاسم والهاتف',
    );
  }
  if (f.fileCodeEdited &&
      expected != null &&
      expected != current &&
      repos.patients.fileCodeTaken(expected)) {
    refuse(
      'رقم الملف $expected مأخوذ لملف آخر — لم تُحفظ الزيارة. راجع رقم الملف',
    );
  }
  // Stage 1 identity contract: every newly written child row carries the exact
  // registry destination, including legacy/name-key rows. `rowId` is already
  // the validated stable destination; dropping it here recreated name fallback
  // on the very next profile open.
  return (rowId: rowId, pid: rowId);
}

/// Preflight input + patient/file_code identity guard before opening an outer
/// write transaction (preserves zero-transaction / zero-write guarantee on
/// rejected edits).
void preflightSaveRecord(Repositories repos, SaveRecordInput f) {
  final err = validateRecordInput(f);
  if (err != null) throw ArgumentError(err);
  _newVisitIdentity(repos, f);
}

SaveRecordResult saveNewRecord(
  Repositories repos,
  JMap config,
  SaveRecordInput f, {
  // QA-only cold append: caller must have verified and staged the exact
  // owner registry in an outer transaction. This is not a generic fixed-ID
  // API, and must not be used by ordinary visit forms.
  String? exactDocumentationEntryId,
}) {
  final coldDocumentation = exactDocumentationEntryId != null;
  if (exactDocumentationEntryId != null) {
    final id = exactDocumentationEntryId;
    if (!repos.db.isInTransaction ||
        id.isEmpty || id != id.trim() || id.length > 128 ||
        f.selectedPatientId.isEmpty || f.service != kReviewService ||
        f.amount != 0 || f.payment.isNotEmpty || f.isDebt || f.firstPay != 0 ||
        f.analysis != null || f.report != null || f.fileCodeEdited ||
        f.incomeDate.isNotEmpty || f.labValue != 0 || f.prosUnits != 1 ||
        f.prosUnitPrice != 0 || f.prosType.isNotEmpty ||
        f.labName.isNotEmpty || f.labStatus.isNotEmpty) {
      throw ArgumentError('Invalid exact documentation-only append');
    }
    final raw = repos.db.queryFirst(
      'SELECT owner_uid,clinic_id,_dirty,_deleted FROM patients WHERE id=?',
      [f.selectedPatientId],
    );
    final owner = repos.db.getOwnerUid();
    if (owner == null || raw == null || raw['owner_uid'] != owner ||
        raw['clinic_id'] != f.clinic || jsTruthy(raw['_dirty']) ||
        jsTruthy(raw['_deleted'])) {
      throw StateError('Clean exact registry required for cold review');
    }
  }
  final err = validateRecordInput(f);
  if (err != null) throw ArgumentError(err);

  // Preflight before transaction/any writes; repeat under the write lock below.
  final identity = _newVisitIdentity(repos, f);
  final hasOuterTransaction = repos.db.isInTransaction;
  final name = f.name.trim();
  final nowMod = jsNow();
  // م101 — يوم الاحتساب يُخزَّن فقط حين يخالف تاريخ السجل.
  final String? incomeDay = (f.incomeDate.isNotEmpty && f.incomeDate != f.date)
      ? f.incomeDate
      : null;
  final ip = isProsthetic(f.service);
  // م276/د — 🔴 **سجلُّ «مراجعة» لا نوعَ دفعٍ له.**
  //
  // بلاغُ المالك: «الكاش والتحويل رمادي بدون خيار… حالياً بضيف صفر كاش
  // وهذا خطأ — ما لازم يضيف شي بنوع الدفع».
  //
  // والواجهةُ كانت صادقةً (م253: شارةٌ مقفولةٌ «لا دفع — مراجعة»)، لكنّ
  // **الكاتبَ لم يسمعها**: `f.payment` يصل بقيمته الافتراضية «كاش» فيُخزَّن
  // صفٌّ بقيمةٍ صفرٍ ونوعِ دفعٍ «كاش». فما يُعرض على الشاشة يخالف ما يُكتب
  // في القاعدة — وهو بالضبط النوعُ الذي يُكتشف متأخّراً في تقريرٍ يُصدَّر.
  //
  // 🔴 **ولا فلسَ يتحرّك بهذا الإصلاح**: `home_logic` يتخطّى معالجاتِ
  // التوثيق أصلاً قبل أيِّ جمعٍ (الأسطر 205 · 298 · 695)، فالصفرُ لم يكن
  // يدخل مجموعَ «كاش» أبداً. الخطأُ كان في **البيان** لا في الحساب:
  // صفٌّ يقول «كاش» عن دفعةٍ لم تقع. والقراءةُ في كلِّ مكانٍ `?? ''`
  // فالفراغُ آمنٌ سلوكياً (محروسٌ باختبار تساوٍ حقلاً بحقل).
  final isDoc = isDocumentationOnly(f.service);

  /// نوعُ الدفع المكتوب: فارغٌ لسجلِّ التوثيق · «دين» للمؤجَّل · وإلا المختار.
  final payMethod = isDoc ? '' : (f.isDebt ? 'دين' : f.payment);
  final pid = identity.pid;

  // م85 — تُضبَط المبالغ على القرش عند الكتابة فلا يُخزَّن غبارٌ دون القرش.
  final lab = ip ? quantize(f.labValue) : 0.0;
  final amount = quantize(f.amount);
  final net = (amount - lab) > 0 ? quantize(amount - lab) : 0.0;

  late String entryId;
  String? debtId;

  // دفعة صفر/ج — العملية ذرّية: التركيبة/السجل + الدين + سجل الدفعة الأولى
  // + ربط المريض إما تُكتب كلها أو لا شيء. انهيار في المنتصف كان يترك ديناً
  // بلا سجل دفعته أو دخلاً مختلاً بلا مسار إصلاح. الركلة تُطلق مرة واحدة
  // بعد الالتزام.
  repos.db.transaction(() {
    if (_newVisitIdentity(repos, f) != identity) {
      throw ArgumentError(
        'تغيّر ملف المريض أثناء الحفظ — أعد اختياره ثم حاول مجدداً',
      );
    }
    if (coldDocumentation) {
      // Primary-key collision includes tombstones and foreign-account rows.
      // Never upsert over an existing operation or resurrect a deleted one.
      for (final table in const ['records', 'prosthetics', 'debts']) {
        if (repos.db.queryFirst('SELECT id FROM $table WHERE id=?',
            [exactDocumentationEntryId]) != null) {
          throw StateError('Documentation entry id already exists');
        }
      }
    }
    if (ip) {
      // ── تركيبة ──
      entryId = genId();
      final prosSnap = buildRateSnapshot(
        config,
        clinic: f.clinic,
        service: f.service,
        isPros: true,
        effectiveDate: f.date,
      );
      final pct = jsNumOr0(prosSnap['doctorPct']);
      // الحصّتان بالقروش الصحيحة، والعيادة بالطرح ⇒ مجموعهما = net بالضبط.
      final netC = toCents(net);
      final docC = shareCents(netC, pct);
      final docShare = fromCents(docC);
      final clinShare = fromCents(netC - docC);
      repos.prosthetics.upsertLocal({
        'id': entryId,
        'createdBy': ?staffCreatedBy(), // م120 — هوية المُدخِل
        'date': f.date,
        'name': name,
        'patient_name': name,
        'total': amount,
        'labValue': lab,
        'patient_id': ?pid,
        '_rateSnapshot': prosSnap,
        'doctorShare': docShare,
        'clinicShare': clinShare,
        'phone': f.phone.isEmpty ? null : f.phone,
        'phone2': f.phone2.isEmpty ? null : f.phone2,
        'payment': payMethod,
        'incomeDate': ?incomeDay,
        'clinic': f.clinic,
        'clinic_id': f.clinic,
        // م76 — رقمٌ لا منطقي. كان هنا `f.isDebt` خاماً، و`isDebt` **ليس
        // عموداً مرقّى في `prosthetics`** (بينما هو مرقّى في `records` —
        // انظر السطر النظير في مسار السجل العادي أدناه)، فكان
        // `prepareForStorage` يسلكه إلى كتلة `data` عبر jsonEncode فتُخزَّن
        // `"isDebt": false` منطقيةً وتُدفع كما هي إلى الخادم. المُقيّد
        // `_bindable` ينقذ مسار الأعمدة صامتاً ولا منقذ لمسار الكتلة:
        // حقلٌ واحد، مسارا تخزين، وناجٍ واحد.
        'isDebt': f.isDebt ? 1 : 0,
        '_t': 'p',
        '_activityAt': nowMod,
        if (f.labStatus.isNotEmpty) 'labStatus': f.labStatus,
        if (f.labName.isNotEmpty) 'labName': f.labName,
        if (f.prosType.isNotEmpty) 'prosType': f.prosType,
        'prosUnits': f.prosUnits,
        'prosUnitPrice': f.prosUnitPrice,
        if (f.report != null) 'report': f.report,
      });

      if (f.isDebt) {
        final firstPay = quantize(
          jsNumOr0(f.firstPay).clamp(0, amount.toDouble()),
        );
        debtId = genId();
        final firstPayC = toCents(firstPay);
        final labC = toCents(lab);
        final toLabC = firstPayC < labC ? firstPayC : labC;
        final toProfitC = firstPayC - toLabC;
        final toLab = fromCents(toLabC);
        final firstDocAmt = toProfitC > 0
            ? fromCents(shareCents(toProfitC, pct))
            : 0;
        final amountC = toCents(amount);
        final initRemC = amountC > firstPayC ? amountC - firstPayC : 0;
        final initRem = fromCents(initRemC);
        final isFull = initRemC <= 1;
        final installments = <JMap>[];
        String? firstPayRecId;
        if (firstPay > 0) {
          firstPayRecId = genId();
          installments.add({
            'id': genId(),
            'createdBy': ?staffCreatedBy(), // م120
            'amount': firstPay,
            'docAmount': firstDocAmt,
            'date': f.date,
            'incomeDate': ?incomeDay,
            'payment': f.payment,
            'recordId': firstPayRecId,
            'createdAt': nowMod,
          });
        }
        repos.debts.upsertLocal({
          'id': debtId,
          'createdBy': ?staffCreatedBy(), // م120
          'date': f.date,
          'name': name,
          'patient_name': name,
          'phone': f.phone,
          'notes': f.notes,
          'patient_id': ?pid,
          'type': 'prosthetic',
          'status': isFull ? 'paid' : (firstPay > 0 ? 'partial' : 'unpaid'),
          'total': amount,
          'totalAmount': amount,
          'total_amount': amount,
          'labValue': lab,
          'labPaid': toLab,
          'paidAmount': firstPay,
          'paid_amount': firstPay,
          'remaining': initRem,
          'doctorEarned': firstDocAmt,
          'payment': f.payment,
          'clinic': f.clinic,
          'clinic_id': f.clinic,
          'service': f.service,
          'prostheticId': entryId,
          'installments': installments,
          // م103 — نسخة تقرير الأسنان على الدين (تكافؤ Vue): ملف المريض يخفي
          // صف أصل الدين (isDebt/التركيبة الدَّينية) ويقرأ أسنان البطاقة
          // الظاهرة من الدين أولاً (_resolveTeeth) — بلا هذه النسخة كانت
          // أسنان المعالجات الدَّينية تُحفظ على الصف المخفي وحده فتبدو
          // «مختفية» من الملف (بلاغ ما بعد 102، مثبت من صفوف الخادم الحي).
          if (f.report != null) 'report': f.report,
          '_t': 'd',
        });
        if (firstPay > 0) {
          repos.records.upsertLocal({
            'id': firstPayRecId,
            'createdBy': ?staffCreatedBy(), // م120
            'date': f.date,
            'name': name,
            'patient_name': name,
            'amount': firstPay,
            '_fullAmount': firstPay,
            '_labAmount': toLab,
            '_docAmount': firstDocAmt,
            '_rateSnapshot': prosSnap,
            'clinic': f.clinic,
            'clinic_id': f.clinic,
            'service': 'تركيبات (دفعة أولى)',
            'payment': f.payment,
            'incomeDate': ?incomeDay,
            // م181 — سكّ الهوية على سجل الدفعة الأولى (كان بلا هاتف ولا
            // معرّف): صفٌّ بلا هوية في مجموعةٍ منقسمة كان يلد مريض «بلا
            // رقم» شبحاً بصفر قيم — أصل بلاغ المالك «ملفان بدل ملف».
            'phone': f.phone.isEmpty ? null : f.phone,
            'phone2': f.phone2.isEmpty ? null : f.phone2,
            'patient_id': ?pid,
            'isDebt': 0,
            'isPros': 0,
            'isDebtPayment': 1,
            'debtId': debtId,
            'debtPaymentType': isFull ? 'full' : 'partial',
            '_t': 'r',
            '_activityAt': nowMod,
          });
        }
      }
    } else {
      // ── سجل عادي ──
      entryId = exactDocumentationEntryId ?? genId();
      repos.records.upsertLocal({
        'id': entryId,
        'createdBy': ?staffCreatedBy(), // م120
        'date': f.date,
        'name': name,
        'patient_name': name,
        'amount': amount,
        'patient_id': ?pid,
        '_rateSnapshot': buildRateSnapshot(
          config,
          clinic: f.clinic,
          service: f.service,
          isPros: false,
          effectiveDate: f.date,
        ),
        'clinic': f.clinic,
        'clinic_id': f.clinic,
        'service': f.service,
        'payment': payMethod,
        'incomeDate': ?incomeDay,
        'isDebt': f.isDebt ? 1 : 0,
        'isPros': 0,
        'phone': f.phone.isEmpty ? null : f.phone,
        'phone2': f.phone2.isEmpty ? null : f.phone2,
        'notes': f.notes.isEmpty ? null : f.notes,
        '_t': 'r',
        '_activityAt': nowMod,
        if (f.report != null) 'report': f.report,
      });

      if (f.isDebt) {
        final firstPay = quantize(
          jsNumOr0(f.firstPay).clamp(0, amount.toDouble()),
        );
        debtId = genId();
        final amountC = toCents(amount);
        final firstPayC = toCents(firstPay);
        final initRemC = amountC > firstPayC ? amountC - firstPayC : 0;
        final initRem = fromCents(initRemC);
        final isFull = initRemC <= 1;
        final installments = <JMap>[];
        String? firstPayRecId;
        if (firstPay > 0) {
          firstPayRecId = genId();
          installments.add({
            'id': genId(),
            'createdBy': ?staffCreatedBy(), // م120
            'amount': firstPay,
            'date': f.date,
            'incomeDate': ?incomeDay,
            'payment': f.payment,
            'recordId': firstPayRecId,
            'createdAt': nowMod,
          });
        }
        repos.debts.upsertLocal({
          'id': debtId,
          'createdBy': ?staffCreatedBy(), // م120
          'date': f.date,
          'name': name,
          'patient_name': name,
          'phone': f.phone,
          'notes': f.notes,
          'patient_id': ?pid,
          'type': 'regular',
          'status': isFull ? 'paid' : (firstPay > 0 ? 'partial' : 'unpaid'),
          'totalAmount': amount,
          'total': amount,
          'total_amount': amount,
          'paidAmount': firstPay,
          'paid_amount': firstPay,
          'remaining': initRem,
          'payment': f.payment,
          'clinic': f.clinic,
          'clinic_id': f.clinic,
          'service': f.service,
          'recordId': entryId,
          'installments': installments,
          // م103 — نسخة تقرير الأسنان على الدين (انظر توأمها في فرع
          // التركيبات أعلاه): الصف الظاهر بالملف يقرأ من الدين أولاً.
          if (f.report != null) 'report': f.report,
          '_t': 'd',
        });
        if (firstPay > 0) {
          repos.records.upsertLocal({
            'id': firstPayRecId,
            'createdBy': ?staffCreatedBy(), // م120
            'date': f.date,
            'name': name,
            'patient_name': name,
            'amount': firstPay,
            '_fullAmount': firstPay,
            '_rateSnapshot': buildRateSnapshot(
              config,
              clinic: f.clinic,
              service: f.service,
              isPros: false,
              effectiveDate: f.date,
            ),
            'clinic': f.clinic,
            'clinic_id': f.clinic,
            'service': 'دفعة أولى (دين)',
            'payment': f.payment,
            'incomeDate': ?incomeDay,
            // م181 — سكّ الهوية (توأم فرع التركيبات أعلاه): بلا هوية كان
            // هذا الصف يلد «بلا رقم» شبحاً عند تشابه الأسماء.
            'phone': f.phone.isEmpty ? null : f.phone,
            'phone2': f.phone2.isEmpty ? null : f.phone2,
            'patient_id': ?pid,
            'isDebt': 0,
            'isPros': 0,
            'isDebtPayment': 1,
            'debtId': debtId,
            'debtPaymentType': isFull ? 'full' : 'partial',
            '_t': 'r',
            '_activityAt': nowMod,
          });
        }
      }
    }

    // ── نظام «التحاليل» — صفُّ التحليل المعزول ──
    // يُكتب داخل نفس المعاملة الذرّية بعد تحديد entryId وقبل ربط المريض،
    // فينجو أو يفشل مع الزيارة معاً. الصف موسومٌ isAnalysis:1 (عددٌ لا
    // منطقيّ — تُقرؤه الحرّاس المالية بـ jsTruthy) مع حرّاس isDebt/isPros/
    // isDebtPayment صفراً (فلا يسلكه أي مسار دين/تركيبة/دفعة) وservice
    // 'تحاليل'. analysisOf يربطه بسجل الزيارة (entryId) — والعمود name/
    // patient_id يجمعانه للمريض عرضاً بلا أي أثرٍ مالي (كل الحرّاس التسعة
    // تستبعده من الأرباح والخزينة والأرشيف وعدّادات المريض).
    final an = f.analysis;
    if (an != null) {
      final allRows = repos.records.getAll().cast<Map<String, Object?>>();
      final aPrice = quantize(an.price);
      // م149 — حارس قاعدة التكرار الأخير: واجهة «زيارة جديدة» توقف الحفظ كله
      // برسالة الخطأ قبل الوصول هنا؛ هذا صمام أمانٍ إضافي يمنع كتابة صفٍّ
      // مخالفٍ للمدة لو تجاوز أي مسارٍ مستقبلي فحص الواجهة (تنجو الزيارة
      // وحدها بلا صف تحليل — لا فقدان بياناتٍ ولا خرق قاعدة).
      // م187 — صمام الأمان بدرجتَي البوابة: الحجب القاطع يمنع الكتابة
      // دائماً، والتحذير (اسمٌ مكرر بلا هاتف مميِّز) يمضي لأن الواجهة قد
      // أخذت موافقة الطبيب صراحةً قبل الوصول هنا (passTriGate).
      // م276/و — 🔴 **الكاتبُ كان يحكم بهويةٍ غيرِ هويةِ البوابة.**
      //
      // القاعدةُ مكتوبةٌ في هذا الملف نفسِه (م189، السطر ~١٢٧): «يجب أن يحكم
      // الكاتبُ والواجهةُ بنفس الهوية حتماً، وإلا صدّ الكاتبُ ما أجازته
      // البوابة (أو العكس)». وهذا الموضعُ كان **الوحيدَ** المخالف: مرّر
      // الهاتفَ ونسي `phoneOfRow`.
      //
      // والفرقُ ليس نظرياً: صفُّ تحليلٍ قديمٌ (قبل م189) بلا عمود هاتف يرث
      // هاتفَ زيارته الأصل عند البوابة **ولا يرثه هنا**. فالبوابةُ ترى
      // «هاتفان مختلفان ⇒ شخصان» وتُجيز، ويرى الكاتبُ «اسمٌ مجرّدٌ بلا
      // هاتف» فيُصنّف التطابقَ تخميناً. اليومَ التخمينُ يمضي (تحذيرٌ لا
      // حجب) فلا أثرَ ظاهر — وغداً تُشدَّد القاعدةُ فيسقط الصفُّ **صامتاً**
      // بعد أن قال النظامُ للطبيب إنّ الإضافة مسموحة.
      //
      // (بلاغُ المالك عن السميَّين: القياسُ أثبت أن هاتفين صريحين مختلفين
      //  يمرّان في المسارين — وهذا الإصلاحُ يُغلق الباب الذي كان سيُعيده.)
      final aGate = triRepeatGate(
        scan: scanTriAnalyses(
          allRows,
          patientId: pid,
          patientName: name,
          phone: f.phone,
          normalize: arNorm,
          normPhone: normPhone,
          phoneOfRow: LazyIdentityResolver(
            records: repos.records.getById,
            prosthetics: repos.prosthetics.getById,
            debts: repos.debts.getById,
          ).phoneOf,
        ),
        today: getCurrentDate(),
        repeatMonths: triRepeatMonths(config),
      );
      final aRepeatOk = !aGate.isBlocked;
      if (aPrice > 0 && aRepeatOk) {
        final aPay = (an.payment == 'كاش' || an.payment == 'تحويل')
            ? an.payment
            : 'كاش';
        repos.records.upsertLocal({
          'id': genId(),
          'createdBy': ?staffCreatedBy(), // م120 — هوية المُدخِل
          'date': f.date,
          'name': name,
          'patient_name': name,
          'amount': aPrice,
          'patient_id': ?pid,
          // م181 — الهاتف أيضاً (كان patient_id وحده): كل صفٍّ يحمل هويته
          // كاملةً فلا يعتمد العرض على استنتاجٍ من صفوفٍ أخرى.
          'phone': f.phone.isEmpty ? null : f.phone,
          'phone2': f.phone2.isEmpty ? null : f.phone2,
          'clinic': f.clinic,
          'clinic_id': f.clinic,
          'service': 'تحاليل',
          'payment': aPay,
          'incomeDate': ?incomeDay,
          // حرّاس العزل — عددٌ لا منطقيّ (توأم isDebt/isPros في السجل العادي).
          'isAnalysis': 1,
          'isDebt': 0,
          'isPros': 0,
          'isDebtPayment': 0,
          'analysisName': an.name,
          'analysisOf': entryId,
          // م187 — تجاوزُ تحذيرٍ (هوية غير مؤكَّدة) يُوسم للتتبّع.
          if (aGate.isWarning) 'triOverride': 1,
          '_t': 'r',
          '_activityAt': nowMod,
        });
      }
    }

    // ── ربط المريض (توأم linkRecordToPatient): آخر زيارة = أحدث تاريخ ──
    // م-عزل الهوية — **صفُّ المرضى بمعرّف هوية الهاتف عند وجوده**: سميّان
    // بهاتفين مختلفين صفّان منفصلان في جدول المرضى (`p:هاتف:اسم`) فلا يكتب
    // أحدهما فوق هاتف الآخر ولا آخر زيارته. `name` يبقى عموداً.
    //
    // **حصريّة الهاتف مقصودة**: المميِّز الذي يفصل السميّين هو الهاتف وحده.
    // مريضٌ بلا هاتف (معرّفه `n:اسم` أو TRIM(name) مع PHONE_IDENTITY OFF)
    // لا سميَّ هاتفيّاً له، فيبقى صفُّه بمعرّف الاسم — كي لا ينكسر البحث
    // `patients.getById(name)` المنتشر (تعبئة الهاتف/آخر زيارة). فمع OFF
    // (كل الاختبارات القديمة) لا يتغيّر أي شيء حرفياً.
    // Use the exact validated registry destination, including legacy/custom ids.
    // Never migrate it to a derived key or merge another row on new-visit save.
    // A cold append has only a verified immutable registry snapshot, not
    // complete history. Do not rewrite its last_visit or legacy aliases with
    // new clocks (a newer remote visit may exist). The actual review itself is
    // the durable active-cache mutation and stays linked by exact primary id.
    if (!coldDocumentation) {
      final rowId = identity.rowId;
      final existing = repos.patients.getById(rowId);
      final prevVisit = '${existing?['last_visit'] ?? ''}';
      repos.patients.upsertLocal({
        ...?existing,
        'id': rowId,
        'name': name,
        if (f.phone.isNotEmpty) 'phone': f.phone,
        'last_visit': (prevVisit.isEmpty || f.date.compareTo(prevVisit) > 0)
            ? f.date
            : prevVisit,
        'patient_id': ?pid,
      });
    }
    recordAudit(
      repos.db,
      action: 'record.add',
      entity: ip ? 'prosthetics' : 'records',
      entityId: entryId,
      detail: {
        'amount': amount,
        'isPros': ip ? 1 : 0,
        'isDebt': f.isDebt ? 1 : 0,
        'service': f.service,
        'clinic': f.clinic,
      },
    );
  }); // repos.db.transaction

  // م75 — العودة التلقائية (قرار المالك): مريض مؤرشف حصل على معالجة/تركيبة
  // جديدة يعود نشطاً بحكم الفعل، فلا يحتاج الطبيب أن يتذكّر من أرشف. بعد
  // الالتزام لا داخله: إلغاء الأرشفة كتابةُ إعدادات مستقلة، وإبقاؤها خارج
  // معاملة السجل يمنع أي تشابك، ولا تفعل شيئاً إن لم يكن مؤرشفاً.
  // م189 — العودة التلقائية بهوية المريض (هاتفه) لا باسمه وحده:
  // زيارةٌ لسميٍّ لا تُخرج سميَّه من الأرشيف.
  var followUpWarning = '';
  try {
    // The archive store's fallback deletes name/clinic keys. A cold exact
    // file cannot prove those legacy aliases belong to it. Preserve them.
    if (!coldDocumentation) {
      PatientArchiveStore(
        repos.settings,
      ).autoReactivateOnActivity(name, f.clinic, f.phone);
    }
  } catch (e, s) {
    // نقطة الحفظ الداخلية ليست التزاماً: فشل الاستبدال يُرجع الأصل أيضاً.
    if (hasOuterTransaction) rethrow;
    recordError(e, s, context: 'record_saver:archive_follow_up');
    followUpWarning = 'تعذّرت إعادة تنشيط المريض المؤرشف — راجع الأرشيف';
  }

  var msg = ip ? 'تم حفظ التركيبة' : 'تم حفظ السجل';
  if (f.isDebt) msg += ' + تم إنشاء دين جديد مرتبط';
  return SaveRecordResult(
    entryId: entryId,
    debtId: debtId,
    patientId: identity.rowId,
    isPros: ip,
    message: msg,
    followUpWarning: followUpWarning,
  );
}
