/// تبويب السجلات — نقل بنيوي كامل لثلاثية الأصل (م10-أ/ب):
///   • **بوابة العيادات** (ClinicsLanding): بطاقات العيادات بإحصاءات
///     الشهر المختار (مرضى فريدون، زيارات، الدخل الحرفي، شارة الديون
///     المعلقة) + البحث الشامل عبر العيادات (اسم ضبابي مرتب أو وضع هاتف)
///     ونتائجه تفتح ملف المريض مباشرة.
///   • **مرضى العيادة** (ClinicPatients): تجميع patientMap الحرفي، بحث
///     وفرز الأصل الخمسة، صف المريض بشاراته (دين/تركيبات/تقرير)، زر
///     «المزيد» بلوحة الإجراءات (زيارة جديدة تنتقل للرئيسية مربوطة،
///     السجل الكامل، تعديل البيانات باكتساح الجداول الأربعة، خطة
///     العلاج، طباعة PDF).
library;

import '../../app/payment_revision.dart';
import '../../core/theme/phone_glass_theme.dart';
import 'dart:async';
import 'dart:collection' show LinkedHashMap;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';

import '../../app/providers.dart';
import '../../core/utils/exclusive_action.dart';
import '../xrays/prepare_recycle.dart';
import '../../widgets/app_skeleton.dart'
    show AppSkeleton, AppSkeletonGate, AppSkeletonVariant;
import '../../core/utils/js_compat.dart';
import '../../core/utils/ar_normalize.dart' show normAr;
import '../print/treatment_tables.dart' show formatNumber;
import 'clinic_directory.dart';
import 'archive_store.dart' show PatientArchiveStore;
import 'clinic_scope.dart' show medicalScopedKey;
import 'patient_profile_target.dart'
    show resolvePatientProfileTarget, patientProfileForTarget, PatientProfileRoute;
import 'patient_profile_identity.dart' show resolvePatientProfileSource;
import '../finance/money_tables.dart'
    show
        clinicCardTables,
        moneyTablesProvider,
        patientsPageEnabledProvider,
        scopedMonthReadsProvider;
import '../finance/finance_screen.dart' show financeRevProvider;
import '../../data/db/local_db.dart' show parseRowDataInPlace;
import '../../data/repositories/repositories.dart' show Repositories;
import 'patients_logic.dart';
import 'orphan_groups.dart' show dropOrphanPatientGroups;
import 'patient_scope_rows.dart' show patientScopedRows;
import 'scoped_list_rows.dart';
import '../finance/analyses_registry.dart'
    show AnalysesRegistryEntry, AnalysesRegistryScreen, revenueAccessProvider;
// م168 — مدخل السجل يظهر بالتفعيل أو بوجود تاريخٍ ظاهر (قبل الإيقاف).
import '../settings/analyses3.dart' show triDisabledOn;
// م170 — بطاقات العيادات المؤرشفة (عرض تاريخي).
import '../appointments/appointments_tab.dart'
    show apptBookDraftProvider, apptRevProvider;
import '../shell/app_shell.dart' show activeTabProvider;
import 'file_code_scan.dart'
    show handleFileCodeSubmit, kFileCodeSearchHint, scanFileCodeWithCamera;
import 'quick_visit_sheet.dart' show showQuickVisitSheet;
import '../../data/search/patient_search_session.dart'
    show PatientSearchSession;
import 'unified_search_section.dart'
    show UnifiedSearchServerSection, createAppPatientSearchSession;
import 'legacy_history_search_section.dart' show LegacyHistorySearchSection, showLegacyVisits;
import '../staff/staff_gate.dart' show gateStaff, staffAllowed;
import '../../core/widgets/app_toast.dart' show showAppToast;
import '../../core/widgets/double_confirm.dart' show confirmDelete;
import 'profile_actions.dart' show deletePatientData, patientImagesForDeletion;
import '../../core/theme/app_theme.dart' show BrandColors;

/// Capture before opening an editor. A display name / aggregated first phone is
/// not an exact selection when several registry rows share that name. Leave
/// unresolved selections to the transactional backend guard, never pick first.
({String? patientId, String? phone, String? phone2}) patientRenameSource(
  dynamic repos, {
  required String name,
  String patientId = '',
  String phone = '',
  String identity = '',
}) => resolvePatientProfileSource(
  repos,
  name: name,
  patientId: patientId,
  phone: phone,
  identity: identity,
);

/// Registry-only files have no contribution to the money/activity aggregates.
/// Keep them available offline without manufacturing a zero-value visit.
final bookingFilesProvider = Provider.autoDispose
    .family<List<ClinicPatientRow>, String>((ref, clinic) {
      ref.watch(clinicPatientsRevision(clinic));
      ref.watch(patientsRevProvider);
      final repos = ref.watch(reposProvider);
      final oc = repos.db.ownerClause();
      final rows = repos.db.query(
        "SELECT name,phone FROM patients WHERE _deleted=0 AND clinic_id=? "
        "AND COALESCE(last_visit,'')='' "
        "AND json_extract(CASE WHEN json_valid(data) THEN data END,'\$.fromBooking')=1"
        "${oc.sql} ORDER BY name",
        [clinic, ...oc.params],
      );
      if (rows.isEmpty) return const [];
      final archived = PatientArchiveStore(repos.settings).archivedKeys();
      return rows.map((r) {
        final phone = '${r['phone'] ?? ''}';
        final agg = PatientAgg('${r['name']}', clinic, '', phone);
        return ClinicPatientRow(
          agg: agg,
          hasDebt: false,
          hasPros: false,
          hasReport: false,
          phones: phone,
          searchPhones: [phone],
          archived: aggArchived(archived, agg),
        );
      }).toList();
    });

List<ClinicPatientRow> includeBookingFiles(
  List<ClinicPatientRow> rows,
  List<ClinicPatientRow> files,
) {
  if (files.isEmpty) return rows;
  final seen = {for (final row in rows) (row.agg.clinic, row.agg.name)};
  return [
    ...rows,
    for (final file in files)
      if (seen.add((file.agg.clinic, file.agg.name))) file,
  ];
}

/// نبضة إعادة قراءة بعد كتابات المرضى/السجلات.
final patientsRevProvider = StateProvider<int>((ref) => 0);

/// نص البحث الشامل في البوابة — يبذره goPatient من المواعيد وغيرها.
final patientSearchProvider = StateProvider<String>((ref) => '');

/// العيادة المفتوحة داخل التبويب (null = البوابة).
final openClinicProvider = StateProvider<String?>((ref) => null);

/// مسودة «زيارة جديدة» من لوحة إجراءات المريض — تستهلكها الرئيسية
/// (توأم query {patient, clinic} في الأصل).
final addVisitDraftProvider = StateProvider<Map<String, String>?>((ref) => null);

/// خريطة المرضى المجمعة — المصدر الواحد للبوابة والقوائم.
final patientMapProvider = Provider<Map<String, PatientAgg>>((ref) {
  ref.watch(patientsRevProvider);
  // م216 — **حُذفت مراقبةُ `patientSearchProvider` من هنا.**
  //
  //  كانت كلُّ ضغطةِ زرٍّ في حقل البحث تُبطل هذه الخريطةَ فتُعاد قراءةُ
  //  ثلاثةِ جداولٍ كاملةً (`records` + `prosthetics` + `debts`) ويُبنى
  //  فهرسُ الهوية من جديد ويُمَرَّ على الثلاثة مرتين — **لكل حرف**.
  //  عيادةٌ بعشرين ألف سجلٍّ ⇒ تجميدُ الواجهة عند كل حرفٍ يُكتب (أسوأُ
  //  اختناقٍ مقيسٍ في تدقيق م214).
  //
  //  والتصفيةُ بالبحث تجري في الودجة على الخريطة الجاهزة لا في بنائها،
  //  فالنتائجُ لا تتغير حرفاً. والغرضُ المصرَّحُ في التعليق القديم
  //  («يلتقط كتاباتٍ خارجية حدثت بلا نبضة») يؤدّيه `patientsRevProvider`
  //  أعلاه: الكتاباتُ المحلية تنبضه، ودمجُ المزامنة ينبضه أيضاً.
  // م234 — **تُقرأ من المستودع مباشرةً بقصد، لا من المصدر المشترك.**
  //
  //  ربطتُها أولاً بالمصدر المشترك لجداول المال فأسقطت الحزمةُ اختبارَي م4:
  //  الخريطةُ **مذكّرةٌ أصلاً** بنبضة `patientsRevProvider`، فقراءتُها
  //  الأولى كانت تجري في لحظتها الخاصة. وربطُها بمصدرٍ قد يكون **قُيّم
  //  قبلها** (عند إقلاعِ الرئيسية) يجعلها ترث تقييمَه الأقدمَ، فيتّسع
  //  فارقُ التقادم وتغيب صفوفٌ كُتبت بينهما.
  //
  //  ولا مكسبَ في الربط أصلاً: ثلاثُ القراءات هنا تجري **عند تغيّر
  //  النبضة فقط** لا لكلِّ حرفٍ يُكتب — ومكسبُ م234 جاء من `clinicCards`
  //  و`clinicPatients` و`triHasVisibleHistory`، لا من هذه.
  final repos = ref.watch(reposProvider);
  // م271/د-10ب — **بلا نسخِ الصفوف**. مستهلكا هذه الخريطة اثنان فقط:
  // `clinicPatients` (شاراتُ الصفوف) و`landingSearchResults` (البحث)،
  // وكلاهما صار يقرأ من المجمِّعات — بتكافؤٍ مُثبَتٍ حقلاً بحقلٍ في
  // `m271_lean_patient_map_test.dart` قبل تشغيل هذا السطر.
  //
  // وملفُّ المريض والطباعةُ **لا يمرّان من هنا**: `patientForClinic` يبني
  // خريطتَه من صفوف مريضٍ واحدٍ مرشَّحةٍ سلفاً، وبالافتراض `collectEntries:
  // true` — فتبقى زياراتُه معروضةً كما هي.
  // ف4/الديون — الدَّينُ اليتيمُ ودفعةُ الدَّين اليتيمة لا يُنشئان بطاقةً
  // (انظر orphan_groups.dart) — نفسُ قاعدةِ مصدرِ أسماءِ الصفحة.
  final recs = repos.records.getAll();
  final pros = repos.prosthetics.getAll();
  final dbts = repos.debts.getAll();
  return dropOrphanPatientGroups(
    buildPatientMap(recs, pros, dbts, collectEntries: false),
    records: recs,
    prosthetics: pros,
    debts: dbts,
    registeredNames: repos.patients.registeredPatientNames(),
  );
});

/// ═══════════════════════════════════════════════════════════════════════
///  م263/ج-1 — صفوفُ قائمةِ العيادة **مذكَّرةً**: أكبرُ اختناقٍ مقيسٍ باقٍ
/// ═══════════════════════════════════════════════════════════════════════
///
/// **القياسُ الذي قرّر هذا الميلستون** (على عتاد خادم؛ الهاتفُ ~4× أبطأ):
///
/// | السجلات | المرضى | بناءُ الخريطة | **بناءُ الصفوف** | الفلترة |
/// |---|---|---|---|---|
/// | 2,000  | 500   | 129 مث | 50 مث  | 17 مث |
/// | 10,000 | 2,500 | 350 مث | 232 مث | 40 مث |
/// | 30,000 | 7,500 | 856 مث | **717 مث** | 77 مث |
///
/// و`clinicPatients` كانت تُنادى **داخل `build` مباشرةً في النسختين**
/// (الهاتف والمكتب) بلا تذكير — وحقلُ البحث في كلتيهما يُعيد البناءَ مع
/// **كلِّ ضغطةِ مفتاح**. أي **717 مث لكلِّ حرفٍ** عند 30 ألف سجل على
/// الخادم — وأربعةُ أضعافها على هاتفٍ متوسط.
///
/// وهي أثقلُ من كلِّ ما عولج في الحزمة ب مجتمعاً، ولم تظهر في تدقيقاتها
/// لأنها **ليست `getAll()`**: الدالةُ تأخذ الجداولَ جاهزةً ثم تبني فوقها
/// فهرسَ هويةٍ وفهرسَي هواتفَ ثم تمرّ على المرضى واحداً واحداً.
///
/// ## ولماذا التذكيرُ لا ترقيمُ الصفحات
///
/// نصَّت الخطةُ على ترقيمِ صفحاتٍ من المستودع (`getPatientsPage`).
/// **القياسُ والقراءةُ معاً رجّحا التذكير**، ولهذين السببين:
///
///   ١) `clinicPatients` تبني `IdentityIndex` **عابراً لكلِّ الصفوف**:
///      دفعةٌ أو دينٌ بلا هاتفٍ **يرث هويةَ أصله** (م181/م90). فتقسيمُ
///      المرضى صفحاتٍ يعني بناءَ الفهرس على جزءٍ من البيانات ⇒ شاراتُ
///      دَينٍ خاطئةٌ وهوياتٌ منقسمة. و**خطأُ شارةٍ أسوأُ من بطء**.
///   ٢) والحزمة **د** (الدرج والمستودع) تحدّ ما على الجهاز أصلاً، فتحلّ
///      مشكلةَ الحجم من جذرها بلا لمسِ منطق الهوية.
///
/// والتذكيرُ يعطي **نفسَ المكسب** الذي طُلب من الترقيم — صفرَ عملٍ لكلِّ
/// إعادةِ رسم — بلا أيِّ خطرٍ على صحّة الصفوف.
///
/// ## الإبطال
/// يُبطَل عند نبضة البيانات (عبر `moneyTablesProvider` و`patientMapProvider`)
/// **وعند الأرشفة** (`patientsRevProvider` — تنبضه الأرشفةُ وإلغاؤها).
/// م447 — أسماء العيادة مرتبةً بالنشاط تُذكّر وحدها: صفوف ترتيب نحيفة
/// فقط (اسم/تاريخ/نشاط)، فتبديل 20→40 لا يعيد ثلاث استعلامات ترتيب ولا فرز
/// 1800 مريض. يُبطَل بنبضة المرضى نفسها.
final clinicActivityNamesProvider = Provider.family<List<String>, String>((
  ref,
  clinic,
) {
  ref.watch(clinicPatientsRevision(clinic));
  final repos = ref.watch(reposProvider);
  // م472-بطء (إصلاح ٢) — الأسماءُ مرتَّبةً **في SQL** بنفس مفتاح
  // activityPageNames (يُثبته m472_clinic_ordered_names_test): لا جلبَ
  // 45 ألف صفٍّ إلى دارت ثم فرزاً — C يفعل الاثنين.
  return repos.patients.clinicOrderedNames(clinic);
});

/// م473-بحث — نظيرُ [clinicActivityNamesProvider] **مطبَّعاً سلفاً**.
///
/// التطبيعُ (`normAr`) مرّةً لكلِّ بياناتٍ لا مرّةً لكلِّ حرف: يُعاد الحسابُ
/// فقط حين تتبدّل القائمةُ المذكَّرة (نفسُ نبضةِ الإبطال)، فيطابق
/// `matchedClinicNamesForQuery` على الجاهز (`fuzzyMatchN`) بلا SQL مكرَّرٍ
/// ولا تطبيعٍ مكرَّر. الترتيبُ والطولُ موازيان للقائمة الأمّ (فهرسٌ لفهرس).
final clinicActivityNormNamesProvider = Provider.family<List<String>, String>((
  ref,
  clinic,
) {
  return [
    for (final n in ref.watch(clinicActivityNamesProvider(clinic))) normAr(n),
  ];
});

/// م310/ي-8 — **صفوفُ صفحة مستقلة** لعيادة، بلا بناءِ خريطةِ المرضى.
///
/// ## المسار
///
///   ١) `clinicOrderRows` — صفوفٌ نحيفةٌ للترتيب (م309).
///   ٢) `activityPageNames` — أسماءُ الصفحة، بالمفتاحِ المشترك.
///   ٣) صفوفُ **هؤلاء الأسماء وحدَهم** عبر عياداتهم كلِّها ⇒ خريطةٌ صغيرةٌ
///      ثم `clinicPatients` كما هي.
///
/// المقيس (م308/ب · أكثفُ عيادةٍ · 16,580 صفّاً): **3,700.6 ← 234.8 مث**
/// ⇒ **×15.8**.
///
/// ## 🔴 لماذا تُجلب صفوفُ المريض من **كلِّ** عياداته
///
/// قرارُ انقسامِ الهوية (م90) يُتَّخذ من صفوفِ المريضِ كلِّها. فجلبُ صفوفِ
/// العيادةِ الحاليةِ وحدَها يقلب القرارَ ⇒ **شارةُ دَينٍ خاطئةٌ أو مريضٌ
/// منقسمٌ زوراً**. والترشيحُ بالعيادةِ يبقى حيث هو: داخلَ `clinicPatients`.
///
/// ## ⚠️ وحدودُه المعلنة — يُنادى من الشاشة **بشروطٍ** لا مطلقاً
///
/// صالحٌ **للفرز الافتراضيّ وحدَه** («الأحدثُ نشاطاً») وبلا بحثٍ وبلا فلترِ
/// «عليه دين». وفرزُ «الإجمالي» **لا يُرقَّم أبداً**: مفتاحُه مالٌ يُجمَّع
/// من الصفوف، وترتيبٌ من مصدرٍ آخر يعني قائمةً مختلفة.
/// ## 🔴 م315 — والصفحةُ **تنمو بالتمرير**، وإلا صار الترقيمُ سقفاً
///
/// م310 شحن الصفحةَ الأولى بلا وسيلةٍ لبلوغ ما بعدها: فرأى المالكُ عشرين
/// مريضاً في عيادةٍ فيها خمسةٌ وخمسون — **مرضى مخفيّون لا قائمةٌ أسرع**.
/// وهذا عيبٌ في الشحن لا في القياس: البندُ أُثبت تكافؤُه على **صفحةٍ**، ولم
/// يُثبت أنّ صفحةً واحدةً تكفي.
///
/// فصار [limit] **جزءاً من مفتاحِ العائلة**: تكبر الشاشةُ حدَّها عند
/// التمرير فيُعاد الحسابُ لصفحةٍ أوسع. والحدُّ يُقارَن بـ[totalNames]
/// (عددُ الأسماءِ المميّزةِ في العيادة) فتعرف الشاشةُ **متى تقف**.
///
/// ⚠️ و[totalNames] **بالأسماء لا بالبطاقات**: الاسمُ قد ينقسم بالهوية
/// (م90) فيُنتج بطاقتين ⇒ العددان يفترقان بحقٍّ. ولهذا لا يُعرض بديلاً عن
/// عدّ البطاقات بل **إلى جانبه** حتى تنتهي الصفحات.
/// 🔴 **وم317/ب — عيبٌ أمسكه حارسُ المكتب، وكان شاحناً منذ 2283**
///
/// `clinicRowsProvider` يمرّر `archivedKeys` إلى [clinicPatients] فتُوسَم
/// البطاقةُ `archived`، ثم يحجبها `filterClinicPatients` حين
/// `showArchived == false`. ومسارُ الصفحةِ (م310) **لم يمرّرها** ⇒ الوسمُ
/// يبقى `false` للجميع ⇒ **المؤرشفون يظهرون في القائمة** بينما المفتاحُ
/// مطفأ. وشرطُ الترقيمِ `!showArchived` يعني أنّ الخطأَ يقع **في الحالة
/// الافتراضية بالضبط** لا في حالةٍ نادرة.
///
/// ولم يُمسكه اختبارُ الهاتف لأنّ حرّاسَ م310 قارنوا **بطاقةً ببطاقةٍ** مع
/// مسارٍ كاملٍ بُني هو أيضاً **بلا** `archivedKeys` — فالمرجعُ كان مصاباً
/// بنفسِ العيب، فسكت الطرفان. وأمسكَه `desktop_records_test` القائمُ حين
/// صار المكتبُ يُرقَّم.
///
/// ⚠️ **الدرسُ**: مرجعٌ يُبنى بنفسِ نقصِ المسارِ المُختبَر لا يُثبت شيئاً —
/// وحارسُ سلوكٍ من شاشةٍ حقيقيةٍ أمسكَ ما فاتَ حارسَ تكافؤٍ حسابيّ.
typedef ClinicPageKey = ({String clinic, int offset, int limit});

/// حجمُ الصفحةِ الواحدة — تكبر الشاشةُ حدَّها بمضاعفاته.
const kClinicPageSize = 20;

typedef _PageCursorKey = ({int offset, int limit});
typedef _ActivityCursor = ({int act, String name});

const int _kMaxPageCursorCacheEntries = 64;

/// مخبأُ مؤشّراتِ الـkeyset المحدودُ السعة (≤ 64 مدخلاً لكلِّ نطاق)، يُفرَغ
/// تلقائياً عند نبضةِ `patientsRevProvider` أو تغيّرِ المستودعات.
class _PageCursorCache {
  final Map<String, LinkedHashMap<_PageCursorKey, _ActivityCursor>> _scopes =
      {};

  _ActivityCursor? get(String scope, _PageCursorKey key) {
    final map = _scopes[scope];
    if (map == null) return null;
    final val = map.remove(key);
    if (val == null) return null;
    map[key] = val;
    return val;
  }

  void put(String scope, _PageCursorKey key, _ActivityCursor cursor) {
    final map = _scopes.putIfAbsent(
      scope,
      () => LinkedHashMap<_PageCursorKey, _ActivityCursor>(),
    );
    map.remove(key);
    map[key] = cursor;
    while (map.length > _kMaxPageCursorCacheEntries) {
      map.remove(map.keys.first);
    }
    while (_scopes.length > _kMaxPageCursorCacheEntries) {
      _scopes.remove(_scopes.keys.first);
    }
  }

  ({int offset, _ActivityCursor cursor})? nearestBefore(
    String scope, {
    required int targetOffset,
    required int limit,
  }) {
    final map = _scopes[scope];
    if (map == null || map.isEmpty) return null;
    ({int offset, _ActivityCursor cursor})? best;
    for (final e in map.entries) {
      if (e.key.limit != limit || e.key.offset >= targetOffset) continue;
      if (best == null || e.key.offset > best.offset) {
        best = (offset: e.key.offset, cursor: e.value);
      }
    }
    return best;
  }
}

final _pageCursorCacheProvider = Provider<_PageCursorCache>((ref) {
  ref.watch(patientsRevProvider);
  ref.watch(reposProvider);
  return _PageCursorCache();
});

List<String> _pagedNamesKeyset({
  required _PageCursorCache cache,
  required String scope,
  required int offset,
  required int limit,
  required List<({String name, int act})> Function({
    required int limit,
    _ActivityCursor? after,
  })
  fetchKeyed,
}) {
  if (limit <= 0) return const <String>[];
  if (offset <= 0) {
    final page = fetchKeyed(limit: limit, after: null);
    if (page.isNotEmpty) {
      cache.put(
        scope,
        (offset: 0, limit: limit),
        (act: page.last.act, name: page.last.name),
      );
    }
    return [for (final e in page) e.name];
  }

  final prevCursor = cache.get(scope, (offset: offset - limit, limit: limit));
  if (prevCursor != null) {
    final page = fetchKeyed(limit: limit, after: prevCursor);
    if (page.isNotEmpty) {
      cache.put(
        scope,
        (offset: offset, limit: limit),
        (act: page.last.act, name: page.last.name),
      );
    }
    return [for (final e in page) e.name];
  }

  final nearest = cache.nearestBefore(
    scope,
    targetOffset: offset,
    limit: limit,
  );
  var curOffset = nearest == null ? 0 : nearest.offset + limit;
  _ActivityCursor? cursor = nearest?.cursor;
  while (curOffset < offset) {
    final step = offset - curOffset < limit ? offset - curOffset : limit;
    final skipped = fetchKeyed(limit: step, after: cursor);
    if (skipped.isEmpty) return const <String>[];
    cursor = (act: skipped.last.act, name: skipped.last.name);
    if (step == limit) {
      cache.put(scope, (offset: curOffset, limit: limit), cursor);
    }
    curOffset += step;
  }
  final page = fetchKeyed(limit: limit, after: cursor);
  if (page.isNotEmpty) {
    cache.put(
      scope,
      (offset: offset, limit: limit),
      (act: page.last.act, name: page.last.name),
    );
  }
  return [for (final e in page) e.name];
}

({
  List<JMap> recs,
  List<JMap> pros,
  List<JMap> dbts,
  Map<String, PatientAgg> map,
})
_buildPagePatientMap(Repositories repos, List<String> names) {
  final recs = repos.records.getByBlobNames(names).cast<JMap>();
  final pros = repos.prosthetics.getByBlobNames(names).cast<JMap>();
  final dbts = repos.debts.getByBlobNames(names).cast<JMap>();
  final map = dropOrphanPatientGroups(
    buildPatientMap(recs, pros, dbts, collectEntries: false),
    records: recs,
    prosthetics: pros,
    debts: dbts,
    registeredNames: repos.patients.registeredAmong(names),
  );
  return (recs: recs, pros: pros, dbts: dbts, map: map);
}

final clinicPageRowsProvider =
    Provider.family<
      ({List<ClinicPatientRow> rows, int totalNames}),
      ClinicPageKey
    >((ref, key) {
      final repos = ref.watch(reposProvider);
      final cache = ref.read(_pageCursorCacheProvider);
      // م447 — من ذاكرة الأسماء المرتبة: كل صفحة تأخذ 20 اسماً فقط، ولا
      // تعيد قراءة/فرز صفوف الترتيب عند الانتقال 20→40.
      // S2-B — صفحةٌ بالمفتاح من جدول النشاط المُصان (لا قائمةُ كلِّ الأسماء).
      ref.watch(clinicPatientsRevision(key.clinic));
      final totalNames = repos.patients.clinicActivityCount(key.clinic);
      final names = key.offset >= totalNames
          ? const <String>[]
          : _pagedNamesKeyset(
              cache: cache,
              scope: 'c:${key.clinic}',
              offset: key.offset,
              limit: key.limit,
              fetchKeyed: ({required int limit, _ActivityCursor? after}) =>
                  repos.patients.clinicActivityPageKeyed(
                    key.clinic,
                    limit: limit,
                    after: after,
                  ),
            );
      if (names.isEmpty) {
        return (rows: const <ClinicPatientRow>[], totalNames: totalNames);
      }
      final g = _buildPagePatientMap(repos, names);
      return (
        rows: clinicPatients(
          key.clinic,
          patientMap: g.map,
          records: g.recs,
          prosthetics: g.pros,
          debts: g.dbts,
          // 🔴 م317/ب — بلا هذا يظهر المؤرشفون والمفتاحُ مطفأ (انظر أعلاه).
          archivedKeys: PatientArchiveStore(repos.settings).archivedKeys(),
        ),
        totalNames: totalNames,
      );
    });

/// ══ م317/ي-8ج — **والمكتبُ يُرقَّم أيضاً** (قاعدةُ المنصّتين) ══
///
/// 🔴 تدقيقٌ بعد بلاغِ المالك «كل التحسينات شملت الهاتف والكمبيوتر صح؟»
/// كشف أنّ الجواب **لا**: `records_desktop` يبقى على `clinicRowsProvider`
/// لكلِّ عيادةٍ في النطاق. فالمكتبُ **لم يُخفِ مريضاً قطُّ** (ولا وقع عليه
/// عطلُ م315) — لكنه لم يَنَل ×15.8 كذلك. وقاعدةُ المالك صريحة: كلُّ تغييرٍ
/// يصل الجهازين في الميلستون نفسِه. فهذا سدُّ ثغرةٍ لا ميزةٌ جديدة.
///
/// ## والفرقُ البنيويُّ عن الهاتف: **دمجُ عياداتٍ**
///
/// «كلُّ العيادات» تدمج نطاقاً كاملاً. فتُدمج صفوفُ الترتيب النحيفةُ من كلِّ
/// عيادةٍ ثم تُنادى [activityPageNames] **نفسُها** على المجموع — فمصدرُ
/// الترتيب واحدٌ للجهازين حرفياً، ولا تُكتب صيغةٌ ثانيةٌ تفترق صامتةً.
///
/// ## 🔴 وبرهانُ أنّ الصفحةَ لا تُفوّت بطاقةً تستحقُّ الظهور
///
/// الترقيمُ **بالأسماء** والعرضُ **بالبطاقات**، والاسمُ قد يُنتج بطاقاتٍ
/// عدّةً (عيادتان · انقسامُ هوية). فهل تسقط بطاقةٌ من أوائلِ البطاقات لأنّ
/// اسمَها خارجُ أوائلِ الأسماء؟ **لا** — والحجّةُ:
///
///   مفتاحُ الاسمِ = **أقصى** نشاطٍ لبطاقاته. فلو رتّبت بطاقةٌ فوقَ العتبةِ
///   `X`، فمفتاحُ اسمِها ≥ X. ولو سبقَ اسمَها `limit` اسماً، فلكلٍّ منها
///   بطاقةٌ نشاطُها ≥ مفتاحه > X ⇒ **`limit` بطاقةً على الأقلِّ فوقَها** ⇒
///   ليست من أوائلِ `limit` بطاقةً. عكسُ النقيض: **كلُّ بطاقةٍ من أوائلِ
///   `limit` بطاقةً اسمُها في أوائلِ `limit` اسماً.**
///
/// ⇒ فالصفحةُ **تحوي أوائلَ البطاقات كلَّها** وقد تضمّ معها بطاقةً أقدمَ
/// لاسمٍ نشيطٍ — زيادةٌ لا نقص. وهذا مُختبَرٌ في م317 لا مُدَّعىً هنا.
///
/// ⚠️ والمفتاحُ نصٌّ لأنّ عائلةَ Riverpod تحتاج تكافؤاً بنيوياً، و`List`
/// لا يُقايس بمحتواه. فالعياداتُ تُوصل بـ`\u0000` (لا يقع في اسمِ عيادة).
typedef ClinicsPageKey = ({String clinicsJoined, int offset, int limit});

/// فاصلُ مفتاحِ العائلة — محرفٌ لا يُكتب في اسمِ عيادة.
const kClinicsKeySep = '\u0000';

String clinicsPageKeyOf(List<String> clinics) => clinics.join(kClinicsKeySep);

/// م447 — أسماء نطاق العيادات مرتبةً وتُذكّر مرة: صفحة جديدة لا تعيد
/// دمج/فرز 10 سنوات عند كل 20 مريض.
final clinicsActivityNamesProvider = Provider.family<List<String>, String>((
  ref,
  clinicsJoined,
) {
  ref.watch(patientsRevProvider);
  final repos = ref.watch(reposProvider);
  final clinics = clinicsJoined.isEmpty
      ? const <String>[]
      : clinicsJoined.split(kClinicsKeySep);
  // S2-B — (مرجعُ الأسماء الكاملة للبحث فقط؛ الصفحاتُ لا تمرّ من هنا.)
  final merged = <({String name, Object? date, Object? activityAt})>[];
  for (final c in clinics) {
    merged.addAll(repos.patients.clinicOrderRows(c));
  }
  return activityPageNames(merged, limit: merged.length);
});

final clinicsPageRowsProvider =
    Provider.family<
      ({List<ClinicPatientRow> rows, int totalNames}),
      ClinicsPageKey
    >((ref, key) {
      final repos = ref.watch(reposProvider);
      final cache = ref.read(_pageCursorCacheProvider);

      final clinics = key.clinicsJoined.isEmpty
          ? const <String>[]
          : key.clinicsJoined.split(kClinicsKeySep);
      for (final clinic in clinics) {
        ref.watch(clinicPatientsRevision(clinic));
      }
      if (clinics.isEmpty) {
        return (rows: const <ClinicPatientRow>[], totalNames: 0);
      }

      final archived = PatientArchiveStore(repos.settings).archivedKeys();
      // م447 — نطاق العيادات يحتفظ بأسماء الترتيب الخفيفة عبر المزود أدناه.
      // S2-B — صفحةٌ من جدول النشاط المُصان عبر نطاق العيادات بالمفتاح.
      final totalNames = repos.patients.clinicsActivityCount(clinics);
      final names = key.offset >= totalNames
          ? const <String>[]
          : _pagedNamesKeyset(
              cache: cache,
              scope: 'm:${key.clinicsJoined}',
              offset: key.offset,
              limit: key.limit,
              fetchKeyed: ({required int limit, _ActivityCursor? after}) =>
                  repos.patients.clinicsActivityPageKeyed(
                    clinics,
                    limit: limit,
                    after: after,
                  ),
            );
      if (names.isEmpty) {
        return (rows: const <ClinicPatientRow>[], totalNames: totalNames);
      }

      final g = _buildPagePatientMap(repos, names);
      return (
        rows: <ClinicPatientRow>[
          for (final c in clinics)
            ...clinicPatients(
              c,
              patientMap: g.map,
              records: g.recs,
              prosthetics: g.pros,
              debts: g.dbts,
              // 🔴 م317/ب — نفسُ وسمِ الأرشفة الذي يمرّره المسارُ الكامل.
              archivedKeys: archived,
            ),
        ],
        totalNames: totalNames,
      );
    });

final clinicRowsProvider = Provider.family<List<ClinicPatientRow>, String>((
  ref,
  clinic,
) {
  // م472/P1-القائمة — الاحتياطُ المقصورُ خلف المفتاح نفسه: صفوفُ أسماءِ
  // العيادة (مع إغلاقِ روابط الهوية — انظر scoped_list_rows.dart) بدلَ
  // ستِّ قراءاتٍ كاملة. والمفتاحُ المطفأ يُبقي الكودَ القديمَ حرفياً.
  if (ref.watch(patientsPageEnabledProvider)) {
    // م263/م231 — **تكافؤُ الإبطال** مع `moneyTablesProvider` المستبدَل:
    // نبضةُ مالٍ أو موعدٍ تُبطل المذكَّر وإلا عُرضت شاراتٌ قديمة.
    ref.watch(patientsRevProvider);
    ref.watch(financeRevProvider);
    ref.watch(apptRevProvider);
    // م473-بحث — الكونُ المذكَّر نفسه (لا استعلامَ SQL لكلِّ حرف).
    final names = ref.watch(clinicActivityNamesProvider(clinic));
    return clinicScopedRows(
      clinic,
      ref.watch(reposProvider),
      names: names,
      // م472/البند 11 — القراءةُ النحيفة (مطفأةٌ افتراضاً؛ الغيابُ إطفاء).
      lean: leanRecordsEnabled(ref.watch(appConfigProvider)),
    );
  }
  final tb = ref.watch(moneyTablesProvider);
  final map = ref.watch(patientMapProvider);
  // الأرشفةُ وإلغاؤها تنبضان `patientsRev`. و`moneyTablesProvider` يراقبها
  // أصلاً، فالإبطالُ يصل من هناك حتى بلا هذا السطر — جرّبتُه فبقي الاختبارُ
  // أخضر. لكنَّ السطرَ يبقى **مقصوداً**: تبعيّةُ مجموعةِ المؤرشفين تصير
  // **محليّةً ومعلَنة** بدل أن تتّكل على تفصيلٍ داخليٍّ في مزوّدٍ آخر —
  // فلو ضاقت مراقباتُ `moneyTables` يوماً لم تَعُد الأرشفةُ تُصلح نفسَها
  // صامتةً.
  ref.watch(patientsRevProvider);
  final archived = PatientArchiveStore(
    ref.watch(reposProvider).settings,
  ).archivedKeys();
  return clinicPatients(
    clinic,
    patientMap: map,
    records: tb.records,
    prosthetics: tb.prosthetics,
    debts: tb.debts,
    archivedKeys: archived,
  );
});

/// م472/P1-القائمة — **بطاقاتُ البحث المقصور** لشاشة العيادة (هاتف/مكتب).
///
/// تُستعمل حين يُكتب استعلامٌ اسميٌّ والمفتاحُ مشتغل (البوّابة
/// [useScopedClinicQuery]) — بدلَ ستِّ قراءاتٍ كاملةٍ عند كلِّ حرف.
/// وتُعاد تصفيتُها في الشاشة (`filterClinicPatients` على نفس الاستعلام)
/// فيجتمع البحثُ مع فلترِ الدَّين والأرشفة والفرز على بطاقاتٍ كاملة.
/// بحثُ الهاتف والمفتاحُ المطفأ يبقيان على [clinicRowsProvider] كما كانا.
final clinicQueryRowsProvider =
    Provider.family<List<ClinicPatientRow>, ({String clinic, String query})>((
      ref,
      key,
    ) {
      // م263/م231 — تكافؤُ الإبطال (انظر الفرعَ أعلاه).
      ref.watch(patientsRevProvider);
      ref.watch(financeRevProvider);
      ref.watch(apptRevProvider);
      // م473-بحث — الكونُ المذكَّر ونظيرُه المطبَّع: لا SQL ولا تطبيعَ
      // لكلِّ حرفٍ مميّز — المطابقةُ وحدَها تُعاد (وهي الرخيصةُ الباقية).
      return clinicQueryRows(
        key.clinic,
        key.query,
        ref.watch(reposProvider),
        names: ref.watch(clinicActivityNamesProvider(key.clinic)),
        normNames: ref.watch(clinicActivityNormNamesProvider(key.clinic)),
        // م472/البند 11 — القراءةُ النحيفة (مطفأةٌ افتراضاً).
        lean: leanRecordsEnabled(ref.watch(appConfigProvider)),
      );
    });

/// B1 — نظيرُ [clinicQueryRowsProvider] **بأعلى الصلة فقط** (انظر
/// `clinicQueryRowsTop`): الشاشتان تمرّران فلترَي الدَّين والأرشفة ليُوسَّع
/// الجلبُ حتى يكفي ما يُعرض بعد الترشيح.
final clinicQueryTopRowsProvider =
    Provider.family<
      List<ClinicPatientRow>,
      ({String clinic, String query, bool debtOnly, bool showArchived})
    >((ref, key) {
      ref.watch(patientsRevProvider);
      ref.watch(financeRevProvider);
      ref.watch(apptRevProvider);
      return clinicQueryRowsTop(
        key.clinic,
        key.query,
        ref.watch(reposProvider),
        names: ref.watch(clinicActivityNamesProvider(key.clinic)),
        normNames: ref.watch(clinicActivityNormNamesProvider(key.clinic)),
        lean: leanRecordsEnabled(ref.watch(appConfigProvider)),
        debtOnly: key.debtOnly,
        showArchived: key.showArchived,
      );
    });

/// م470 — مفتاحُ [clinicCardsProvider]: الشهرُ وقائمةُ البطاقات بترتيبها.
typedef ClinicCardsKey = ({String month, String clinicsJoined});

/// م470 — المفتاحُ من المصادر نفسِها التي تراقبها الشاشتان. تُبنى القائمةُ
/// هنا (العياداتُ ثم المؤرشفةُ ذاتُ التاريخ غيرُ المكرّرة — م170/م326).
ClinicCardsKey clinicCardsKeyOf(
  String month,
  List<String> clinics,
  List<String> archivedShown,
) => (
  month: month,
  clinicsJoined: [
    ...clinics,
    for (final a in archivedShown)
      if (!clinics.contains(a)) a,
  ].join('\u0000'),
);

/// م470 — **بطاقاتُ العيادات لشهرٍ واحد**، مصدرٌ واحدٌ للهاتف والكمبيوتر.
///
/// كانت الشاشتان تراقبان `moneyTablesProvider` (التاريخُ كلُّه في الذاكرة)
/// لتعرضا شهراً. والآن تُقرأ صفوفُ الشهر وحدَها مع الديونِ المرتبطة بها
/// والمفتوحة ([clinicCardTables]) — والناتجُ بطاقاتٌ صغيرةٌ لا صفوف.
///
/// 🔴 **الشهرُ والعياداتُ مفتاحٌ من الشاشة، لا مراقبةٌ داخل المزوّد** — قيدٌ
/// مقيس: النسخةُ الأولى راقبت `clinicsProvider` بداخله، وهو يعيد قائمةً
/// جديدةً عند كلِّ تغيّرٍ في الإعدادات. فحين تعود الشاشةُ من «الإعدادات»
/// (`TickerMode` يستأنف الاشتراكات) كانت القائمةُ الجديدةُ تُبطل هذا المزوّدَ
/// **أثناء البناء** ⇒ `setState during build` (أسقط م6ر×2 وم4ج) — عَرَضُ
/// م299 نفسُه. وتبعيّاتُه الداخليةُ الآن نبضاتٌ وعَلَمٌ منطقيٌّ لا يُخطِر إلا
/// إن تغيّرت قيمتُه.
///
/// و**لا `autoDispose`** (قيدُ م299). والعائلةُ صغيرة: مفتاحٌ لكلِّ شهرٍ
/// يُفتح، وقيمتُه بطاقاتٌ معدودة.
///
/// وعند إطفاء `scopedMonthReads` (مخرجُ الطوارئ) يعود إلى الجداول الكاملة.
final clinicCardsProvider = Provider.family<List<ClinicCard>, ClinicCardsKey>((
  ref,
  key,
) {
  ref.watch(patientsRevProvider);
  ref.watch(financeRevProvider);
  ref.watch(apptRevProvider);
  final tb = ref.watch(scopedMonthReadsProvider)
      ? clinicCardTables(ref.watch(reposProvider), key.month)
      : ref.watch(moneyTablesProvider);
  return clinicCards(
    clinics: key.clinicsJoined.isEmpty
        ? const <String>[]
        : key.clinicsJoined.split('\u0000'),
    month: key.month,
    records: tb.records,
    prosthetics: tb.prosthetics,
    debts: tb.debts,
  );
});

/// م470 — صفوفُ «التحاليل» التي قد يحتاجها `triHasVisibleHistory`، **كسولةً**.
///
/// الدالّةُ لا تمرّ على الصفوف أصلاً في الحالتين الغالبتين (الميزةُ مفعّلة،
/// أو لم تُوقَف قطّ) — فالاستعلامُ لا يجري إلا إن بدأ التكرار. والمجموعةُ
/// أعمُّ مضمونة لشرطها: `isAnalysis` حاضرٌ، و`TRIM(date) <= off` ⇒ العمودُ
/// الخامُ `<= off || U+10FFFF` (المسافاتُ البادئةُ تُصغّره، واللاحقةُ تبقيه
/// دون الحدّ) — ثم تطبّق الدالّةُ شرطَها الأصليَّ.
Iterable<Map<String, Object?>> triHistoryCandidates(
  Repositories repos,
  Map<String, Object?> cfg,
) sync* {
  final off = triDisabledOn(cfg);
  final db = repos.db;
  final oc = db.ownerClause();
  final bound = off.isEmpty ? '\u{10FFFF}' : '$off\u{10FFFF}';
  final rows = db.query(
    'SELECT * FROM records WHERE _deleted = 0 AND date <= ? '
    "AND json_extract(data, '\$.isAnalysis') IS NOT NULL${oc.sql}",
    [bound, ...oc.params],
  );
  for (final r in rows) {
    yield parseRowDataInPlace(r);
  }
}

class PatientsTab extends ConsumerWidget {
  const PatientsTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final open = ref.watch(openClinicProvider);
    return open == null
        ? const _ClinicsLanding()
        : ClinicPatientsScreen(clinicName: open);
  }
}

// ═══════════════ البوابة: بطاقات العيادات + البحث الشامل ═══════════════

class _ClinicsLanding extends ConsumerStatefulWidget {
  const _ClinicsLanding();

  @override
  ConsumerState<_ClinicsLanding> createState() => _ClinicsLandingState();
}

class _ClinicsLandingState extends ConsumerState<_ClinicsLanding> {
  bool phoneMode = false;
  late final TextEditingController searchCtl;

  /// م385 — يُركّز حقلَ البحث حين يطلب المستخدمُ الكتابةَ بيده بعد تعذُّر
  ///  المسح. 🔴 وبلا هذا يصير زرُّ «أكتب الرقم بيدي» **وعداً لا يُنفَّذ**:
  ///  تُغلق الكاميرا ولا يحدث شيءٌ، فلا يعرف المستخدمُ أين يكتب.
  ///  و**ملكيّتُه للحالة** (initState/dispose) لا للبناء — عقدةٌ تُنشأ في
  ///  `build` تُفقد التركيزَ عند كلِّ إعادةِ رسم.
  final FocusNode searchFocus = FocusNode();

  /// م473-بحث — مهلةُ البحث في البوابة (280مث، نفسُ نمط القائمتين).
  ///
  /// كانت كلُّ ضغطةِ مفتاحٍ تُسقط المزوّدَ فوراً فيُعاد المسحُ الكاملُ
  /// (814مث عند 115 ألف صفٍّ) **لكلِّ حرف** — والاستعلاماتُ القصيرةُ
  /// (حرفٌ أو حرفان) تفشل المسارَ السريعَ دائماً فتمسح الكلَّ حتماً.
  /// فصار النصُّ المطبَّق بعد المهلة، والمسحُ/البذرُ الخارجيُّ فوريٌّ.
  Timer? _searchDebounce;

  static const _searchDebounceMs = 280;

  /// آخرُ نصٍّ طُبِّق على المزوّد (مهلةً أو بذراً خارجياً): به نميّز تغيّرَ
  /// المزوّد من الخارج عن تخلّفِه أثناء الكتابة، فلا تُمحى الحروفُ المكتوبةُ
  /// بإعادةِ رسمٍ تقع في نافذةِ المهلة.
  String _appliedQuery = '';

  /// البحث الموحّد (قرار المالك 2026-10-22) — **جلسةٌ واحدة** لنتائج الخادم:
  /// مهلةُ 300مث ورمزُ تسلسلٍ يُسقط المتقادم، وصفحاتُ 20 بالـkeyset. حلّت محلَّ
  /// مسلكَي م474 (الباردُ الذي يدمج عند الغياب) وم475/ه-2 (الصفحاتُ بالمعرّف):
  /// كانا يُسألان **فقط عند الغياب المحليّ التامّ** فيُخفيان مريضاً سحابياً
  /// متى وُجد سميٌّ محليٌّ واحد، ويبتلعان الأخطاءَ فيقولان «لا نتائج» أوفلاين.
  late final PatientSearchSession _session;

  // Legacy intent is caller-owned and advances before the next child frame.
  // The route reader below is ref-free; restored text never revives a token.
  int _legacyIntentGeneration = 0;
  String _legacyIntentText = '';
  ProviderSubscription<String>? _legacySeedSubscription;

  bool _isLegacyIntentCurrent(int generation) =>
      mounted && generation == _legacyIntentGeneration;

  void _onLegacyTextChanged() {
    final text = searchCtl.text;
    if (text == _legacyIntentText) return;
    _legacyIntentText = text;
    _legacyIntentGeneration++;
  }

  void _onSearchChanged(String _) {
    // الخادمُ: الجلسةُ تُمهل وحدَها (300مث) وتُسقط المتقادم.
    _session.setQuery(searchCtl.text);
    setState(() {});
    _searchDebounce?.cancel();
    _searchDebounce = Timer(
      const Duration(milliseconds: _searchDebounceMs),
      () {
        if (!mounted) return;
        _appliedQuery = searchCtl.text;
        ref.read(patientSearchProvider.notifier).state = searchCtl.text;
      },
    );
  }

  @override
  void initState() {
    super.initState();
    _appliedQuery = ref.read(patientSearchProvider);
    searchCtl = TextEditingController(text: _appliedQuery);
    _legacyIntentText = searchCtl.text;
    searchCtl.addListener(_onLegacyTextChanged);
    _legacySeedSubscription = ref.listenManual(patientSearchProvider, (_, next) {
      // Our debounce stamps _appliedQuery before publishing its own echo.
      // An external seed retires old callbacks even before controller rebuild.
      if (mounted && next != _appliedQuery) _legacyIntentGeneration++;
    });
    _session = createAppPatientSearchSession(ref, filterKey: () => phoneMode);
    // بحثٌ مبذورٌ من الخارج (goPatient) قبل فتح التبويب.
    ref.listenManual(activeTabProvider, (prev, next) {
      if (mounted && prev == 'clinics' && next != 'clinics') _clearSearch();
    });
    if (_appliedQuery.trim().isNotEmpty) _session.setQuery(_appliedQuery);
  }

  void _clearSearch() {
    _searchDebounce?.cancel();
    _legacyIntentGeneration++;
    searchFocus.unfocus();
    searchCtl.clear();
    _appliedQuery = '';
    _session.setQuery('');
    ref.read(patientSearchProvider.notifier).state = '';
    setState(() {});
  }

  @override
  void dispose() {
    _legacyIntentGeneration++;
    _legacySeedSubscription?.close();
    searchCtl.removeListener(_onLegacyTextChanged);
    _searchDebounce?.cancel();
    _session.dispose();
    searchFocus.dispose();
    searchCtl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(patientsRevProvider);
    final clinics = ref.watch(clinicsProvider);
    final month = ref.watch(selectedMonthProvider);
    final cur = ref.watch(currencyProvider);
    final n = formatNumber;
    final query = ref.watch(patientSearchProvider);
    // مزامنة الحقل عند بذر البحث خارجياً (goPatient من المواعيد) — **فقط**
    // حين تغيَّر المزوّد فعلاً منذ آخرِ تطبيق: أثناء الكتابة (مهلةٌ نشطةٌ
    // والمزوّدُ متخلّف) تُترَك الحروفُ المكتوبةُ ولا تُمحى بإعادةِ رسم.
    if (query != _appliedQuery) {
      _appliedQuery = query;
      if (searchCtl.text != query) {
        searchCtl.text = query;
      }
      // الجلسةُ تُبلَّغ بعد الإطار: إشعارُ مستمعيها داخل البناء ممنوع.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && searchCtl.text == query) _session.setQuery(query);
      });
    }

    final searching = searchCtl.text.trim().isNotEmpty;
    // م170 — العيادات المؤرشفة (اسمٌ قديم بعد تعديل «للجديد فقط») تبقى
    // ببطاقاتها التاريخية في السجلات — عرضٌ وتصفح فقط، لا إدخال عليها.
    // م470 — شهرٌ واحدٌ بمزوّدٍ مشترك مع الكمبيوتر، لا التاريخُ كلُّه.
    final cards = searching
        ? const <ClinicCard>[]
        : ref.watch(
            clinicCardsProvider(
              clinicCardsKeyOf(
                month,
                clinics,
                ref.watch(archivedClinicsShownProvider),
              ),
            ),
          );
    // Canonical identity results come only from the thin, paged session.

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 90),
      children: [
        // ── v56 — البحث الشامل **فوق** الشبكة بهوية بحث الديون
        // الموحدة (طلب المالك): حقل 36 بخط 12 وحد رمادي رفيع + مربع
        // نمط البحث الذهبي 38×36 — بلا بطاقة زجاجية حاضنة. ──
        Row(
          key: const Key('landing-search-card'),
          children: [
            Expanded(
              child: SizedBox(
                height: 36,
                child: TextField(
                  key: const Key('patient-search'),
                  controller: searchCtl,
                  focusNode: searchFocus,
                  keyboardType: phoneMode
                      ? TextInputType.phone
                      : TextInputType.text,
                  style: const TextStyle(fontSize: 12),
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: phoneMode
                        ? 'بحث برقم الهاتف...'
                        : kFileCodeSearchHint,
                    hintStyle: TextStyle(
                      fontSize: 12,
                      color: GlassColors.of(context).mut2,
                    ),
                    prefixIcon: Icon(
                      Icons.search_rounded,
                      size: 16,
                      color: GlassColors.of(context).mut2,
                    ),
                    filled: true,
                    fillColor: GlassColors.of(context).surface,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 10),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(
                        color: GlassColors.of(context).line,
                        width: .8,
                      ),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(
                        color: GlassColors.of(context).line,
                        width: .8,
                      ),
                    ),
                  ),
                  onChanged: _onSearchChanged,
                  // م384 — الإرسالُ (Enter أو مسحةُ قارئ USB) يجرّب الرقمَ
                  //  أوّلاً. وإن لم يكن رقماً **فلا شيءَ يحدث** ويبقى بحثُ
                  //  الأسماء كما كان حرفياً — الميزةُ تُضاف ولا تحلّ محلَّ شيء.
                  textInputAction: TextInputAction.search,
                  onSubmitted: (v) => handleFileCodeSubmit(
                    context,
                    ref,
                    v,
                    onConsumed: () {
                      // يُفرَّغ الحقلُ بعد استهلاكِ الرقم: فلا يبقى رقمُ
                      // المريض السابق فيه فيُرشِّح القائمةَ إلى فراغ، ولا
                      // تلتصق مسحتان.
                      _searchDebounce?.cancel();
                      searchCtl.clear();
                      _appliedQuery = '';
                      _session.setQuery('');
                      ref.read(patientSearchProvider.notifier).state = '';
                    },
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            // م385 — 🔴 **زرُّ مسحِ بطاقة المريض** — وهو ربطُ الكاميرا بالواجهة.
            //
            //  بلا هذا الزرِّ تبقى الشاشةُ والفاكُّ كوداً لا يبلغه المستخدمُ
            //  أبداً — وهو بعينه ما وقع للبحث السحابيِّ القديم فصار ميّتاً وهو
            //  يبدو موجوداً. ولذلك يحرسه اختبارُ مصدرٍ صريح.
            //
            //  ويقع **بجانب حقل البحث**: فالمسحُ والكتابةُ طريقان إلى الشيء
            //  نفسِه، فيرى المستخدمُ البديلَ حيث يقف.
            Material(
              color: GlassColors.of(context).brand600.withValues(alpha: .08),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
                side: BorderSide(
                  color: GlassColors.of(context).brand600.withValues(alpha: .3),
                ),
              ),
              // 🔴 م392 — **بنيةُ زرِّ الفلتر حرفياً** لا `IconButton`.
              //
              //  بلاغُ المالك: «أيقونة الـQR صغيرة مقارنةً بالمربّع». والسبب
              //  أنّ `IconButton` يضيف حشوَ كثافةٍ بصريّةٍ خاصّاً به، فيتّسع
              //  المربّعُ وتبقى الأيقونةُ صغيرةً داخله — بينما زرُّ الفلتر
              //  `SizedBox(38×36)` عارٍ. ⇒ تُوحَّد البنيةُ فيتطابق المربّعان
              //  ويكبر الرمزُ ليملأه.
              child: InkWell(
                key: const Key('scan-file-code'),
                borderRadius: BorderRadius.circular(10),
                onTap: () => scanFileCodeWithCamera(
                  context,
                  ref,
                  // تعذّر المسحُ ⇒ يُركّز الحقلُ فيكتب الرقمَ حيث يقف.
                  onManualEntry: () => searchFocus.requestFocus(),
                ),
                child: SizedBox(
                  width: 38,
                  height: 36,
                  child: Icon(
                    Icons.qr_code_scanner_rounded,
                    size: 22,
                    color: (GlassColors.active(context)
                        ? GlassColors.of(context).brandIcon
                        : GlassColors.of(context).brand600),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            // زر نمط البحث — مربع ذهبي 38×36 (عائلة قمع الديون).
            Material(
              color: GlassColors.of(context).gold.withValues(alpha: .08),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
                side: BorderSide(
                  color: GlassColors.of(context).gold.withValues(alpha: .3),
                ),
              ),
              child: PopupMenuButton<bool>(
                key: const Key('search-phone-mode'),
                tooltip: 'نمط البحث',
                onSelected: (v) {
                  if (phoneMode != v) _legacyIntentGeneration++;
                  setState(() => phoneMode = v);
                  _session.refreshScope();
                },
                itemBuilder: (context) => [
                  PopupMenuItem(
                    value: false,
                    child: Row(
                      children: [
                        Icon(
                          Icons.search_rounded,
                          size: 15,
                          color: !phoneMode
                              ? GlassColors.of(context).brand600
                              : GlassColors.of(context).mut2,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          'الاسم',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: !phoneMode
                                ? FontWeight.w800
                                : FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                  PopupMenuItem(
                    value: true,
                    child: Row(
                      children: [
                        Icon(
                          Icons.dialpad_rounded,
                          size: 15,
                          color: phoneMode
                              ? GlassColors.of(context).brand600
                              : GlassColors.of(context).mut2,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          'رقم الهاتف',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: phoneMode
                                ? FontWeight.w800
                                : FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                child: SizedBox(
                  width: 38,
                  height: 36,
                  child: Icon(
                    Icons.filter_alt_outlined,
                    size: 22,
                    color: BrandColors.goldText,
                  ),
                ),
              ),
            ),
          ],
        ),
        // ── نتائج البحث الشامل — مباشرة تحت الشريط (v56). ──
        // One ranked, identity-bearing list; no competing aggregate tier.
        if (searching) ...[
          const SizedBox(height: 8),
          UnifiedSearchServerSection(
            session: _session,
            legacyCardKeyPrefix: 'patient-card-',
            showAllHits: true,
            historyBuilder: (empty) => LegacyHistorySearchSection(
              empty: empty,
              query: searchCtl.text,
              intentGeneration: _legacyIntentGeneration,
              isIntentCurrent: _isLegacyIntentCurrent,
              canonicalNames: {for (final hit in _session.hits) hit.name},
            ),
          ),
        ],
        const SizedBox(height: 12),
        // The unified registry also works when triple analysis is disabled.
        if (!searching && ref.watch(revenueAccessProvider)) ...[
          AnalysesRegistryEntry(
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const AnalysesRegistryScreen()),
            ),
          ),
          const SizedBox(height: 12),
        ],
        // ── شبكة بطاقات العيادات — **تختفي أثناء البحث** (قرار المالك
        // 2026-10-22): البحثُ قائمةٌ واحدةٌ لا تنافسها البطاقات. ──
        if (searching)
          const SizedBox.shrink()
        else if (cards.isEmpty)
          Padding(
            padding: const EdgeInsets.all(24),
            child: Center(
              child: Text(
                'لا توجد عيادات — أضِفها من الإعدادات ← العيادات والمعالجات',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 12.5,
                  color: GlassColors.of(context).mut2,
                ),
              ),
            ),
          )
        else ...[
          // م155 — بطاقات صفّية صغيرة بهوية الخزينة الجديدة (م154):
          // صفٌّ أنيق لكل عيادة بدل الشبكة الكبيرة (قرار المالك).
          for (var i = 0; i < cards.length; i++) ...[
            if (i > 0) const SizedBox(height: 8),
            _clinicRow(cards[i], cur, n),
          ],
        ],
      ],
    );
  }

  /// م155 — بطاقة العيادة الصفّية: توأم TreasuryMasterRow بروحها —
  /// قرص أيقونة صغير + الاسم يميناً وسطرُ الإحصاء (مرضى · زيارات)
  /// خفيفاً تحته، والدخل الشهري يساراً خلف صلاحيته (clinics.sums م125)
  /// مع سهم الدخول. الضغط يفتح مرضى العيادة كما كان حرفياً.
  Widget _clinicRow(ClinicCard c, String cur, String Function(Object?) n) {
    // م192/ب — عيادة قراءة-فقط (بعد تخفيض الخطة): تبقى مفتوحةً للعرض
    // والبحث، لكنها تتمايز رمادياً بشارة «قراءة فقط» — هاتفاً وسطح مكتب
    // (هذا الصف مشترك عبر _MasterPanel).
    final readonly = ref.watch(readonlyClinicsProvider).contains(c.name.trim());
    // م319 — **اسمٌ قديمٌ مؤرشف**: يُعرض للاطّلاع التاريخيّ (م170) وكان
    // يظهر **بلا أيِّ علامة** فيبدو عيادةً نشطةً كغيرها — وهو ما جعل
    // المالكَ يعدّ ثمانَ عياداتٍ في السجلات وخمساً في الإعدادات.
    final archived = ref
        .watch(archivedClinicsShownProvider)
        .map((e) => e.trim())
        .contains(c.name.trim());
    return Material(
      color: readonly
          ? GlassColors.of(context).ink.withValues(alpha: .04)
          : GlassColors.of(context).surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: GlassColors.of(context).line, width: .8),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: Key('clinic-card-${c.name}'),
        onTap: () {
          _clearSearch();
          ref.read(openClinicProvider.notifier).state = c.name;
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          child: Row(
            children: [
              // ① قرص الأيقونة — مصغّر من 40 إلى 30 (هوية البطاقة الكبيرة).
              Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  color: readonly
                      ? GlassColors.of(context).ink.withValues(alpha: .08)
                      : const Color.fromRGBO(27, 94, 71, .1),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Icon(
                  readonly
                      ? Icons.lock_outline_rounded
                      : Icons.home_work_outlined,
                  size: 16,
                  color: readonly
                      ? GlassColors.of(context).mut
                      : GlassColors.of(context).brand,
                ),
              ),
              const SizedBox(width: 9),
              // ② الاسم + سطر الإحصاء الخفيف (مرضى · زيارات الشهر).
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            c.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w800,
                              letterSpacing: .3,
                              color: readonly
                                  ? GlassColors.of(
                                      context,
                                    ).ink.withValues(alpha: .55)
                                  : GlassColors.of(context).brandText,
                            ),
                          ),
                        ),
                        if (archived) ...[
                          const SizedBox(width: 6),
                          Container(
                            key: Key('clinic-archived-badge-${c.name}'),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: GlassColors.of(
                                context,
                              ).line.withValues(alpha: .6),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              'مؤرشفة',
                              style: TextStyle(
                                fontSize: 9,
                                fontWeight: FontWeight.w800,
                                color: GlassColors.of(context).mut,
                              ),
                            ),
                          ),
                        ],
                        if (readonly) ...[
                          const SizedBox(width: 6),
                          Container(
                            key: Key('clinic-readonly-badge-${c.name}'),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: GlassColors.of(
                                context,
                              ).ink.withValues(alpha: .07),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              'قراءة فقط',
                              style: TextStyle(
                                fontSize: 9,
                                fontWeight: FontWeight.w800,
                                color: GlassColors.of(
                                  context,
                                ).ink.withValues(alpha: .6),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${c.patientCount} مريض · '
                      '${c.visitCount} زيارة هذا الشهر',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 10.5,
                        height: 1.1,
                        color: GlassColors.of(
                          context,
                        ).ink.withValues(alpha: .65),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              // ③ الدخل الشهري — خلف صلاحيته المستقلة (م125 كما كان).
              if (staffAllowed('clinics.sums'))
                Text(
                  '${n(c.income)} $cur',
                  textDirection: TextDirection.ltr,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w900,
                    color: BrandColors.goldText,
                    fontFeatures: [FontFeature.tabularFigures()],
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

// ═══════════════ مرضى العيادة ═══════════════

class ClinicPatientsScreen extends ConsumerStatefulWidget {
  const ClinicPatientsScreen({super.key, required this.clinicName});

  final String clinicName;

  @override
  ConsumerState<ClinicPatientsScreen> createState() =>
      _ClinicPatientsScreenState();
}

class _ClinicPatientsScreenState extends ConsumerState<ClinicPatientsScreen> {
  final searchCtl = TextEditingController();
  int _legacyIntentGeneration = 0;
  String _legacyIntentText = '';

  bool _isLegacyIntentCurrent(int generation) =>
      mounted && generation == _legacyIntentGeneration;

  void _onLegacyTextChanged() {
    final text = searchCtl.text;
    if (text == _legacyIntentText) return;
    _legacyIntentText = text;
    _legacyIntentGeneration++;
  }

  /// م263/ج-3 — مهلةُ بحثٍ في **قائمة مرضى العيادة**.
  ///
  /// بعد تذكير الصفوف (ج-1) لم تعد كلُّ ضغطةِ مفتاحٍ تبني الصفوفَ من جديد،
  /// لكنها ما زالت تُعيد **الفلترةَ والفرزَ** على كامل القائمة (77 مث عند
  /// 30 ألف سجلٍّ على الخادم) **وتُعيد بناءَ الودجات**. فالمهلةُ تجمع
  /// الحروفَ المتتالية في عملٍ واحد — نفسُ نمط م261/م262.
  Timer? _searchDebounce;

  /// نصُّ البحث **المُطبَّق** بعد المهلة — لا محتوى الحقل لحظةَ الكتابة.
  String _query = '';

  static const _searchDebounceMs = 280;

  /// البحث الموحّد — جلسةُ الخادم **مقصورةً على هذه العيادة** (تصفيةٌ على
  /// العميل بـ`clinic_id`)، والواجهةُ تقول ذلك صراحةً تحت النتائج.
  late final PatientSearchSession _session;

  // Thin registry hits cannot verify financial/activity/archive predicates.
  // Explicit tools retain the original local financial-card semantics only.
  bool get _richSearchMode => debtOnly || showArchived || _localSortSelected;

  static const _localSearchLabel =
      'نتائج محلية فقط — فلاتر الدين والأرشفة والنشاط لا تشمل الخادم';

  void _onSearchChanged(String _) {
    _session.setQuery(searchCtl.text);
    // Switch immediately away from browse/rich providers while typing; the
    // shared session owns its own debounce and canonical visible budget.
    setState(() {});
    _searchDebounce?.cancel();
    _searchDebounce = Timer(
      const Duration(milliseconds: _searchDebounceMs),
      () {
        if (!mounted) return;
        setState(() => _query = searchCtl.text);
      },
    );
  }

  // ── م315 — نموُّ الصفحة بالتمرير ────────────────────────────────────────
  //
  // 🔴 **بلاغُ المالك**: «عم يعرض 20 اسم بس» في عيادةٍ فيها 55. وم310 شحن
  // صفحةً أولى بلا بابٍ إلى ما بعدها ⇒ الترقيمُ صار **حجباً**.
  //
  // والحدُّ يكبر ولا يصغر ما دامت الشاشةُ مفتوحةً: فما ظهر لا يختفي تحت
  // إصبعِ المالك وهو يمرّر.

  final _listCtl = ScrollController();

  /// سقفُ **الأسماء** المطلوبةُ الآن (لا البطاقات — م298).
  int _pageOffset = 0;

  /// عددُ أسماءِ العيادة كلِّها — للعرض ولمعرفةِ متى نقف. `null` خارجَ
  /// وضعِ الترقيم.
  int? _totalNames;

  /// هل بقيت صفحاتٌ؟ يُحدَّث في `build` ويقرؤه مستمعُ التمرير.
  bool _hasMore = false;

  void _onListScroll() {
    if (!_hasMore || !_listCtl.hasClients) return;
    final pos = _listCtl.position;
    // 🔴 والتوسيعُ **قبل** بلوغِ القاع بشاشةٍ تقريباً، فلا يرى المالكُ وقفةً.
    if (pos.pixels < pos.maxScrollExtent - 600) return;
    setState(() => _pageOffset += kClinicPageSize);
  }

  bool phoneMode = false;
  String sortBy = 'activity';
  bool _localSortSelected = false;
  bool debtOnly = false; // م64 — فلتر «عليه دين/متبقٍ»

  // م75 — أرشفة المرضى
  bool showArchived = false; // إظهار المؤرشفين في القائمة والبحث
  bool selectMode = false; // وضع التحديد المتعدد
  final Set<String> selected = {}; // مفاتيح (اسم|عيادة) المحدَّدين
  // م450 — تقدم الحذف الجماعي؛ يمنع ضغطاً ثانياً ويجعل كل ملف واضحاً للمستخدم.
  bool _deletingPatients = false;
  int _deleteProgress = 0;
  int _deleteTotal = 0;
  bool _cancelPatientDelete = false;

  @override
  void initState() {
    super.initState();
    searchCtl.addListener(_onLegacyTextChanged);
    _session = createAppPatientSearchSession(
      ref,
      clinicFilter: () => widget.clinicName,
      localOnly: () => _richSearchMode,
      filterKey: () =>
          (phoneMode, sortBy, _localSortSelected, debtOnly, showArchived),
    );
    ref.listenManual(activeTabProvider, (prev, next) {
      if (!mounted || prev != 'clinics' || next == 'clinics') return;
      setState(_clearClinicQuery);
      ref.read(patientSearchProvider.notifier).state = '';
    });
    _listCtl.addListener(_onListScroll);
  }

  void _clearClinicQuery() {
    _searchDebounce?.cancel();
    _legacyIntentGeneration++;
    searchCtl.clear();
    _query = '';
    _pageOffset = 0;
    _session.setQuery('');
  }

  @override
  void didUpdateWidget(covariant ClinicPatientsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.clinicName != widget.clinicName) {
      _legacyIntentGeneration++;
      _pageOffset = 0;
      _totalNames = null;
      _hasMore = false;
      selected.clear();
      selectMode = false;
      _session.refreshScope();
    }
  }

  @override
  void dispose() {
    _legacyIntentGeneration++;
    searchCtl.removeListener(_onLegacyTextChanged);
    _searchDebounce?.cancel();
    _session.dispose();
    _listCtl.dispose();
    searchCtl.dispose();
    super.dispose();
  }

  void _snack(String msg) => showAppToast(context, msg);

  PatientArchiveStore get _archive =>
      PatientArchiveStore(ref.read(reposProvider).settings);

  /// م189 — مفتاح الصفّ **بالهوية** (اسم|عيادة|هاتف): كان بلا هاتف فكان
  /// النقر على أحد السميَّين يحدّد الآخر معه ويؤرشفهما معاً (بلاغ المالك).
  String _pkey(ClinicPatientRow p) =>
      medicalScopedKey(p.agg.name, p.agg.clinic, p.agg.phone);

  void _exitSelect() => setState(() {
    selectMode = false;
    selected.clear();
  });

  void _toggleSelect(ClinicPatientRow p) => setState(() {
    final k = _pkey(p);
    if (!selected.remove(k)) selected.add(k);
    if (selected.isEmpty) selectMode = false;
  });

  void _enterSelect(ClinicPatientRow p) => setState(() {
    selectMode = true;
    selected
      ..clear()
      ..add(_pkey(p));
  });

  @override
  Widget build(BuildContext context) {
    ref.watch(clinicPatientsRevision(widget.clinicName));
    final cur = ref.watch(currencyProvider);
    final n = formatNumber;

    final identitySearch = searchCtl.text.trim().isNotEmpty && !_richSearchMode;

    // م263/ج-1 — من المصدر المذكَّر: صفرُ بناءٍ لكلِّ إعادةِ رسم.
    //
    // م310/ي-8 — والصفحةُ الأولى وحدَها **حين يصحّ ذلك**، وإلا القائمةُ
    // كاملةً كما كانت. والشروطُ ليست تحفّظاً بل شرطُ تكافؤ:
    //
    //   • الفرزُ **الافتراضيُّ** وحدَه: بقيةُ الفرزات مفاتيحُها غيرُ
    //     المفتاحِ الذي رُتِّبت به الصفحة — و«الإجمالي» **مالٌ** فلا يُرقَّم
    //     أبداً (ترتيبٌ من مصدرٍ آخر = قائمةٌ مختلفة).
    //   • **بلا بحث**: البحثُ يمشي على القائمة، فصفحةٌ + بحثٌ = نتيجةٌ
    //     تختفي صامتةً (م299).
    //   • **بلا فلترِ «عليه دين»**: شارةٌ محسوبةٌ بعد البناء، فترشيحُها على
    //     صفحةٍ يُنقص مرضى.
    //   • **وبلا «إظهار المؤرشفين»**: الإخفاءُ يقع بعد البناء أيضاً.
    //
    // 🔴 والاختيارُ **هنا في الشاشة** لا في مزوّدٍ وسيطٍ يمرّر — درسُ م303:
    // حدُّ تمريرٍ جديدٌ عند أوّلِ تركيبٍ يُسقط `setState during build`.
    final canPage =
        ref.watch(patientsPageEnabledProvider) &&
        sortBy == 'activity' &&
        _query.trim().isEmpty &&
        !debtOnly &&
        !showArchived;
    // م315 — والصفحةُ تنمو بالتمرير: بلا هذا كان الترقيمُ **يُخفي مرضى**.
    final loadedDirectory = ref.watch(patientsPageEnabledProvider)
        ? watchClinicDirectory(ref, widget.clinicName) : null;
    final directory = canPage && !selectMode && !_richSearchMode &&
        searchCtl.text.trim().isEmpty
        ? loadedDirectory : null;
    var moreToLoad = false;
    List<ClinicPatientRow> rows;
    if (identitySearch) {
      rows = const [];
      _totalNames = null;
    } else if (canPage) {
      // م447 — لا نموّ limit يعيد بناء أول 20: كل offset مزود مستقل
      // متذكر. عند 20→40 تُحسب صفحة 20 فقط، والصفحة 0 تبقى من الذاكرة.
      final pages = <({List<ClinicPatientRow> rows, int totalNames})>[
        for (var offset = 0; offset <= _pageOffset; offset += kClinicPageSize)
          ref.watch(
            clinicPageRowsProvider((
              clinic: widget.clinicName,
              offset: offset,
              limit: kClinicPageSize,
            )),
          ),
      ];
      rows = [for (final p in pages) ...p.rows];
      _totalNames = pages.isEmpty ? 0 : pages.last.totalNames;
      moreToLoad = _pageOffset + kClinicPageSize < (_totalNames ?? 0);
    } else if (useScopedClinicQuery(
      query: _query,
      phoneMode: phoneMode,
      flagEnabled: ref.watch(patientsPageEnabledProvider),
    )) {
      // م472/P1-القائمة — البحثُ المقصور (انظر clinicQueryRowsProvider).
      rows = ref.watch(
        clinicQueryTopRowsProvider((
          clinic: widget.clinicName,
          query: _query,
          debtOnly: debtOnly,
          showArchived: showArchived,
        )),
      );
      _totalNames = null;
    } else {
      rows = ref.watch(clinicRowsProvider(widget.clinicName));
      _totalNames = null;
    }
    if (!identitySearch) {
      final expanded = includeBookingFiles(
        rows,
        ref.watch(bookingFilesProvider(widget.clinicName)),
      );
      if (_totalNames != null)
        _totalNames = _totalNames! + expanded.length - rows.length;
      rows = expanded;
    }
    _hasMore = moreToLoad && directory?.online != true;
    // 🔴 وإن كانت الصفحةُ **أقصرَ من الشاشة** (نافذةٌ عريضةٌ على الكمبيوتر)
    // فلا تمريرَ يقع ⇒ لا مستمعَ يُنادى ⇒ يقف العدُّ عند العشرين إلى الأبد.
    // فتُوسَّع بعد أوّلِ إطارٍ حتى تملأ الشاشةَ ويصير التمريرُ ممكناً.
    if (moreToLoad) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_hasMore || !_listCtl.hasClients) return;
        if (_listCtl.position.maxScrollExtent > 0) return;
        setState(() => _pageOffset += kClinicPageSize);
      });
    }
    final filtered = filterClinicPatients(
      rows,
      query: _query,
      phoneMode: phoneMode,
      sortBy: sortBy,
      debtOnly: debtOnly,
      showArchived: showArchived, // م75
    );

    final directoryIds = directory == null ? null : directoryLocalIds(ref, filtered);
    return Column(
      children: [
        // ── v59 — صف واحد مدمج على خلفية الصفحة (توأم صف الديون):
        // [رجوع | الاسم+العدد | الحقل الممتد | قمع أدوات واحد]. ──
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 0),
          child: Row(
            children: [
              // زر رجوع مدوّر بصبغة العلامة.
              Material(
                color: GlassColors.of(context).brand600.withValues(alpha: .08),
                borderRadius: BorderRadius.circular(10),
                child: InkWell(
                  key: const Key('clinic-back'),
                  borderRadius: BorderRadius.circular(10),
                  onTap: () =>
                      ref.read(openClinicProvider.notifier).state = null,
                  child: SizedBox(
                    width: 38,
                    height: 36,
                    child: Icon(
                      Icons.arrow_back_rounded,
                      size: 18,
                      color: GlassColors.of(context).brandIcon,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              // الاسم + العدد — عمود مضغوط يتقلص رشيقاً عند الضيق.
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 110),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: AlignmentDirectional.centerStart,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.clinicName,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w800,
                          color: GlassColors.of(context).brandText,
                        ),
                      ),
                      // م315 — «٢٠ من ٥٥» ما دامت صفحاتٌ باقيةً: العددُ
                      // المعروضُ وحدَه كان يقول للمالك إنّ عيادتَه أصغرُ
                      // ممّا هي.
                      Text(
                        identitySearch
                            ? 'نتائج البحث'
                            : directory != null && (!directory.failed || directory.hits.isNotEmpty)
                            ? (directory.hits.isEmpty && directory.more
                                ? 'ملفات المرضى'
                                : '${directory.hits.length} ملف${directory.more ? ' +' : ''}')
                            : moreToLoad
                            ? '${filtered.length} من ${_totalNames ?? filtered.length} مريض'
                            : '${filtered.length} مريض',
                        style: TextStyle(
                          fontSize: 10.5,
                          color: GlassColors.of(context).mut2,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 8),
              // v56 — الحقل بهوية بحث الديون الموحدة (36/خط 12/حد line).
              Expanded(
                child: SizedBox(
                  height: 36,
                  child: TextField(
                    key: const Key('cp-search'),
                    controller: searchCtl,
                    keyboardType: phoneMode
                        ? TextInputType.phone
                        : TextInputType.text,
                    style: const TextStyle(fontSize: 12),
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: phoneMode
                          ? 'بحث برقم الهاتف...'
                          : 'بحث عن مريض...',
                      hintStyle: TextStyle(
                        fontSize: 12,
                        color: GlassColors.of(context).mut2,
                      ),
                      prefixIcon: Icon(
                        Icons.search_rounded,
                        size: 16,
                        color: GlassColors.of(context).mut2,
                      ),
                      filled: true,
                      fillColor: GlassColors.of(context).surface,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 10,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(
                          color: GlassColors.of(context).line,
                          width: .8,
                        ),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(
                          color: GlassColors.of(context).line,
                          width: .8,
                        ),
                      ),
                    ),
                    onChanged: _onSearchChanged,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              // ── v59 — قمع الأدوات الواحد (توأم قمع الديون): يجمع نمط
              // البحث والفرز وفلتر الدين في قائمة مؤشَّرة واحدة، ويتلون
              // بالأحمر حين يكون فلتر الدين فعالاً. ──
              Material(
                color: debtOnly
                    ? GlassColors.of(context).red.withValues(alpha: .12)
                    : GlassColors.of(context).gold.withValues(alpha: .08),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                  side: BorderSide(
                    color: debtOnly
                        ? GlassColors.of(context).red.withValues(alpha: .4)
                        : GlassColors.of(context).gold.withValues(alpha: .3),
                  ),
                ),
                child: PopupMenuButton<String>(
                  key: const Key('cp-tools'),
                  tooltip: 'أدوات البحث والفرز',
                  onSelected: (v) {
                    final oldFilters =
                        (phoneMode, sortBy, _localSortSelected, debtOnly, showArchived);
                    setState(() {
                      if (v == 'mode:name') phoneMode = false;
                      if (v == 'mode:phone') phoneMode = true;
                      if (v.startsWith('sort:')) {
                        _localSortSelected = v != 'sort:search';
                        sortBy = _localSortSelected
                            ? v.substring(5)
                            : 'activity';
                      }
                      if (v == 'debt') debtOnly = !debtOnly;
                      if (v == 'archived') showArchived = !showArchived; // م75
                      if (oldFilters !=
                          (phoneMode, sortBy, _localSortSelected, debtOnly, showArchived)) {
                        _legacyIntentGeneration++;
                      }
                    });
                    _pageOffset = 0;
                    _session.refreshScope();
                  },
                  itemBuilder: (context) => [
                    CheckedPopupMenuItem(
                      key: const Key('cp-mode-name'),
                      value: 'mode:name',
                      checked: !phoneMode,
                      child: const Text(
                        'بحث بالاسم',
                        style: TextStyle(fontSize: 12.5),
                      ),
                    ),
                    CheckedPopupMenuItem(
                      key: const Key('cp-mode-phone'),
                      value: 'mode:phone',
                      checked: phoneMode,
                      child: const Text(
                        'بحث برقم الهاتف',
                        style: TextStyle(fontSize: 12.5),
                      ),
                    ),
                    const PopupMenuDivider(height: 6),
                    if (searchCtl.text.trim().isNotEmpty)
                      CheckedPopupMenuItem(
                        key: const Key('cp-sort-search'),
                        value: 'sort:search',
                        checked: !_localSortSelected,
                        child: const Text(
                          'ترتيب البحث الموحد',
                          style: TextStyle(fontSize: 12.5),
                        ),
                      ),
                    for (final e in clinicSortLabels.entries)
                      CheckedPopupMenuItem(
                        key: Key('cp-sort-${e.key}'),
                        value: 'sort:${e.key}',
                        checked:
                            sortBy == e.key &&
                            (searchCtl.text.trim().isEmpty ||
                                _localSortSelected),
                        child: Text(
                          e.value,
                          style: const TextStyle(fontSize: 12.5),
                        ),
                      ),
                    const PopupMenuDivider(height: 6),
                    CheckedPopupMenuItem(
                      key: const Key('cp-filter-debt'),
                      value: 'debt',
                      checked: debtOnly,
                      child: const Text(
                        'عليه دين/متبقٍ فقط',
                        style: TextStyle(fontSize: 12.5),
                      ),
                    ),
                    // م75 — إظهار المؤرشفين (مخفيون افتراضياً).
                    CheckedPopupMenuItem(
                      key: const Key('cp-filter-archived'),
                      value: 'archived',
                      checked: showArchived,
                      child: const Text(
                        'إظهار المؤرشفين',
                        style: TextStyle(fontSize: 12.5),
                      ),
                    ),
                  ],
                  child: SizedBox(
                    width: 38,
                    height: 36,
                    child: Icon(
                      debtOnly
                          ? Icons.filter_alt_rounded
                          : Icons.filter_alt_outlined,
                      size: 16,
                      color: debtOnly
                          ? BrandColors.redText
                          : BrandColors.goldText,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 6),

        if (searchCtl.text.trim().isNotEmpty && _richSearchMode)
          const Padding(
            key: Key('phone-search-local-only'),
            padding: EdgeInsets.symmetric(horizontal: 14, vertical: 4),
            child: Text(_localSearchLabel, style: TextStyle(fontSize: 11)),
          ),

        // ── م75 — شريط التحديد المتعدد (يظهر في وضع التحديد فقط) ──
        if (selectMode) _selectionBar(filtered),

        // ── القائمة ──
        // Canonical identity search and locally verified rich cards are
        // mutually exclusive; thin remote metadata cannot verify money.
        Expanded(
          child: identitySearch
              ? ListView(
                  controller: _listCtl,
                  padding: const EdgeInsets.fromLTRB(14, 4, 14, 90),
                  children: [
                    UnifiedSearchServerSection(
                      session: _session,
                      legacyCardKeyPrefix: 'patient-card-',
                      showAllHits: true,
                      historyBuilder: (empty) => LegacyHistorySearchSection(
                        empty: empty,
                        query: searchCtl.text,
                        clinic: widget.clinicName,
                        intentGeneration: _legacyIntentGeneration,
                        isIntentCurrent: _isLegacyIntentCurrent,
                        canonicalNames: {for (final hit in _session.hits) hit.name},
                      ),
                    ),
                  ],
                )
              : directory != null
              ? UnifiedSearchServerSection(
                  key: ObjectKey(directory),
                  session: _session,
                  directory: directory,
                  directoryScroll: _listCtl,
                  directoryCard: (h, open) => _patientRow(h.displayRow, cur, n,
                      subtitle: h.directorySubtitle, open: open, fileCode: h.fileCode),
                  nativeCards: {
                    for (final row in filtered)
                      ?directoryIds![row]: (_) => _patientRow(row, cur, n,
                          patientId: directoryIds[row] ?? ''),
                  },
                )
              : filtered.isEmpty && ref.watch(initialDataPendingProvider)
              ? const PendingPatientList()
              : filtered.isEmpty
              ? Center(
                  child: Text(
                    searchCtl.text.trim().isNotEmpty
                        ? 'لا توجد نتائج'
                        : 'لا يوجد مرضى في هذه العيادة',
                    style: TextStyle(
                      fontSize: 13,
                      color: GlassColors.of(context).mut2,
                    ),
                  ),
                )
              : ListView.builder(
                  controller: _listCtl,
                  padding: const EdgeInsets.fromLTRB(14, 4, 14, 90),
                  // م315 — سطرٌ أخيرٌ يقول «جارٍ تحميل المزيد» ما بقيت صفحات.
                  itemCount: filtered.length + (moreToLoad ? 1 : 0),
                  itemBuilder: (context, i) => i < filtered.length
                      ? _patientRow(filtered[i], cur, n)
                      : (i == filtered.length && moreToLoad)
                      ? Padding(
                          key: const Key('patients-more'),
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: AppSkeletonGate(
                            isLoading: true,
                            hasData: false,
                            delay: const Duration(milliseconds: 180),
                            placeholderHeight: 72,
                            skeletonBuilder: (_) => const AppSkeleton(
                              variant: AppSkeletonVariant.patientCard,
                              itemCount: 1,
                            ),
                            builder: (_) => const SizedBox(height: 72),
                          ),
                        )
                      : const SizedBox.shrink(),
                ),
        ),
      ],
    );
  }

  Widget _patientRow(
    ClinicPatientRow p,
    String cur,
    String Function(Object?) n, {
    String? subtitle,
    String patientId = '',
    String fileCode = '',
    VoidCallback? open,
  }) {
    final remote = subtitle != null;
    final name = p.agg.name;
    final isSel = selected.contains(_pkey(p));
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 4),
      // م75 — تمييز الصف المحدَّد بخلفية خفيفة.
      color: isSel
          ? GlassColors.of(context).brand600.withValues(alpha: .08)
          : null,
      child: InkWell(
        // م90 — الهوية تدخل المفتاح عند انقسام السميّين (وإلا كما كان).
        key: Key(
          'patient-card-$name'
          '${p.agg.identity.isEmpty ? '' : '|${p.agg.identity}'}',
        ),
        borderRadius: BorderRadius.circular(14),
        // م75 — الضغط المطوّل يدخل وضع التحديد؛ وفي وضع التحديد النقر
        // يبدّل الاختيار بدل فتح الملف.
        onLongPress: remote || selectMode ? null : () => _enterSelect(p),
        onTap: remote ? open : selectMode
            ? () => _toggleSelect(p)
            : () => _openProfile(
                name,
                patientId: patientId,
                phone: p.agg.phone,
                identity: p.agg.identity,
              ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
          child: Row(
            children: [
              if (selectMode)
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: 4),
                  child: Icon(
                    isSel
                        ? Icons.check_circle_rounded
                        : Icons.radio_button_unchecked_rounded,
                    size: 22,
                    color: isSel
                        ? GlassColors.of(context).brand600
                        : GlassColors.of(context).mut2,
                  ),
                ),
              CircleAvatar(
                radius: 17,
                backgroundColor: GlassColors.of(
                  context,
                ).brand600.withValues(alpha: .1),
                child: Icon(
                  Icons.person_rounded,
                  size: 17,
                  color: (GlassColors.active(context)
                      ? GlassColors.of(context).brandIcon
                      : GlassColors.of(context).brand600),
                ),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // م64 — لا شارات بجانب الاسم في قائمة السجلات (أُزيلت
                    // دين/تركيبات/تقرير بطلب المالك؛ فلتر الدين يعوّضها).
                    // م75 — شارة «مؤرشف» الرمادية عند إظهار المؤرشفين.
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            name,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        if (p.archived) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: GlassColors.of(
                                context,
                              ).mut2.withValues(alpha: .15),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              'مؤرشف',
                              style: TextStyle(
                                fontSize: 9.5,
                                color: GlassColors.of(context).mut2,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    Text(
                      // م90 — سطر الهاتف الصغير يفرّق السميّين بصرياً.
                      subtitle ?? '${p.agg.identity.isEmpty ? '' : '${p.agg.phone.isEmpty ? 'بلا رقم' : p.agg.phone} • '}'
                      '${p.agg.visitCount} زيارة • آخر: ${p.agg.lastDate.isEmpty ? '—' : p.agg.lastDate}',
                      style: TextStyle(
                        fontSize: 11,
                        color: GlassColors.of(context).mut2,
                      ),
                    ),
                  ],
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    remote ? '—' : n(p.agg.total),
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w800,
                      color: BrandColors.goldText,
                    ),
                  ),
                  Text(
                    cur,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: GlassColors.of(context).mut2,
                    ),
                  ),
                ],
              ),
              // م75 — في وضع التحديد نُخفي ⋮ (الأفعال تصير جماعية من الشريط).
              if (remote)
                PopupMenuButton<String>(
                  enabled: open != null,
                  icon: Icon(Icons.more_vert_rounded, size: 17, color: GlassColors.of(context).mut2),
                  onSelected: (action) {
                    if (action == 'copy') {
                      unawaited(Clipboard.setData(ClipboardData(text: fileCode)));
                    } else {
                      open?.call();
                    }
                  },
                  itemBuilder: (_) => [
                    const PopupMenuItem(value: 'open', child: Text('فتح الملف')),
                    if (fileCode.isNotEmpty)
                      const PopupMenuItem(value: 'copy', child: Text('نسخ رقم الملف')),
                  ],
                )
              else if (!selectMode)
                IconButton(
                  key: Key('patient-more-$name'),
                  visualDensity: VisualDensity.compact,
                  onPressed: () => _openMore(p, patientId),
                  icon: Icon(
                    Icons.more_vert_rounded,
                    size: 17,
                    color: GlassColors.of(context).mut2,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// م421 — حذف ملف مريض (فردي أو جماعي) بنفس سلوك الحذف الكامل داخل الملف:
  /// deletePatientData بعزل العيادة/الهوية + حذف الصور من الجهاز وR2 (م420).
  /// يحترم صلاحية patients.delete وتحذير التأكيد المزدوج وتحرير الحصة.
  Future<void> _deletePatients(List<ClinicPatientRow> pts) =>
      runExclusive(this,'_deletePatients',()=>_deletePatientsImpl(pts));

  Future<void> _deletePatientsImpl(List<ClinicPatientRow> pts) async {
    if (pts.isEmpty) return;
    if (!gateStaff(context, 'patients.delete')) return; // م191/ب-٢
    final repos = ref.read(reposProvider);
    final cfg = ref.read(appConfigProvider);
    final db = ref.read(localDbProvider);
    final meter = ref.read(storageMeterProvider);
    final store = ref.read(xrayStoreProvider);
    final queue = ref.read(xrayUploadQueueProvider);
    final syncCtx = ref.read(syncContextProvider);
    final isMany = pts.length > 1;
    final first = pts.first.agg;
    final ok = await confirmDelete(
      context,
      config: cfg,
      type: 'pat',
      title: isMany
          ? 'حذف ${pts.length} ملفات مرضى نهائياً؟'
          : 'حذف ملف المريض «${first.name}» نهائياً؟',
      msg:
          'سيتم حذف كل بيانات ${isMany ? "هؤلاء المرضى" : "هذا المريض"}: '
          'سجلات العلاج والتركيبات والديون و**صور الأشعة من الجهاز والسحابة**.\n'
          'الاستعادة متاحة للإدارة من سلة هذا الجهاز ما دامت السجلات المحذوفة محفوظة.',
    );
    if (!ok || !mounted) return;
    setState(() {
      _deletingPatients = true;
      _deleteProgress = 0;
      _deleteTotal = pts.length;
      _cancelPatientDelete = false;
    });
    // ننتظر إطاراً مرئياً فعلياً، لا مجرد microtask، كي لا يقفز الحذف
    // السريع من التأكيد إلى «تم الحذف» بلا أن يرى المالك التقدم.
    await WidgetsBinding.instance.endOfFrame;
    var deleted = 0;
    for (final p in pts) {
      if (_cancelPatientDelete) break;
      // نفس مسار الحذف الكامل: الهوية + العيادة + رقم الملف الدقيق.
      final source = patientRenameSource(
        repos,
        name: p.agg.name,
        phone: p.agg.phone,
        identity: p.agg.identity,
      );
      if(!mounted || syncCtx.isStaleEpoch) break;
      final images=patientImagesForDeletion(repos,p.agg.name,p.agg.phone,p.agg.clinic,source.patientId??'');
      if(!await prepareRecycleImages(ref,images.map((r)=>'${r['id']}')) || !mounted || syncCtx.isStaleEpoch) break;
      deletePatientData(
        repos,
        repos.settings.assembledConfig(),
        name: p.agg.name,
        patientId: source.patientId ?? '',
        clinic: p.agg.clinic,
        identity: p.agg.identity,
        phone: p.agg.phone,
        db: db,
        meter: meter,
        xrayStore: store,
        queue: queue, // م420 — حذف حقيقي من R2
        syncCtx: syncCtx,
      );
      deleted++;
      if (mounted) {
        setState(() => _deleteProgress = deleted);
        // م453/ب — نافذة مرئية بين المرضى (وليست تأخيراً صفرياً لا يرسمه
        // Flutter). 280ms يكفي للقراءة والحركة ويتيح زر الإلغاء.
        await Future<void>.delayed(const Duration(milliseconds: 280));
      }
    }
    if (!mounted) return;
    setState(() => _deletingPatients = false);
    _exitSelect();
    ref.read(configRevProvider.notifier).state++;
    ref.read(patientsRevProvider.notifier).state++;
    // متصل ⇒ تصريف طابور حذف R2 فوراً + تبليغ الخادم بالقياس الجديد.
    if (syncCtx.isOnline()) unawaited(queue?.drainNow() ?? Future.value());
    unawaited(meter.reportUp());
    showAppToast(
      context,
      _cancelPatientDelete
          ? 'تم إيقاف الحذف — حُذف $deleted من أصل ${pts.length}'
          : (deleted == 1 ? 'تم حذف ملف المريض' : 'تم حذف $deleted ملفات مرضى'),
    );
  }

  /// م75 — شريط التحديد: العدد + أرشفة/إلغاء + خروج. يعرض «إلغاء الأرشفة»
  /// حين يكون كل المحدَّدين مؤرشفين، و«أرشفة» فيما عدا ذلك.
  /// م421 — يضاف زر «حذف» بجانبه: حذف ملف المريض (بلا عودة) مع دعم متعدد.
  Widget _selectionBar(List<ClinicPatientRow> visible) {
    final sel = [
      for (final p in visible)
        if (selected.contains(_pkey(p))) p,
    ];
    final allArchived = sel.isNotEmpty && sel.every((p) => p.archived);
    if (_deletingPatients) {
      final total = _deleteTotal == 0 ? 1 : _deleteTotal;
      final progress = _deleteProgress / total;
      return Container(
        key: const Key('patients-delete-progress'),
        margin: const EdgeInsets.fromLTRB(14, 0, 14, 6),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: GlassColors.of(context).red.withValues(alpha: .10),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: [
            SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(
                value: progress,
                strokeWidth: 2.5,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'جارٍ حذف $_deleteProgress من أصل $_deleteTotal',
                key: const Key('patients-delete-progress-text'),
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            TextButton(
              key: const Key('patients-delete-cancel'),
              onPressed: () => setState(() => _cancelPatientDelete = true),
              child: const Text('إلغاء'),
            ),
          ],
        ),
      );
    }
    return Container(
      margin: const EdgeInsets.fromLTRB(14, 0, 14, 6),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: BoxDecoration(
        color: GlassColors.of(context).brand600.withValues(alpha: .1),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          IconButton(
            key: const Key('sel-exit'),
            visualDensity: VisualDensity.compact,
            onPressed: _exitSelect,
            icon: const Icon(Icons.close_rounded, size: 20),
          ),
          Expanded(
            child: Text(
              'محدَّد: ${sel.length}',
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
            ),
          ),
          // م421 — زر حذف الملف (بجانب أرشفة): يظهر دوماً في وضع التحديد.
          FilledButton.icon(
            key: const Key('sel-delete'),
            style: FilledButton.styleFrom(
              backgroundColor: GlassColors.of(context).red,
              foregroundColor: GlassColors.active(context)
                  ? GlassColors.of(context).inkInverse
                  : null,
              visualDensity: VisualDensity.compact,
            ),
            onPressed: sel.isEmpty ? null : () => _deletePatients(sel),
            icon: const Icon(Icons.delete_outline_rounded, size: 16),
            label: const Text('حذف', style: TextStyle(fontSize: 12.5)),
          ),
          const SizedBox(width: 6),
          if (allArchived)
            FilledButton.icon(
              key: const Key('sel-unarchive'),
              style: FilledButton.styleFrom(
                backgroundColor: GlassColors.of(context).brand600,
                visualDensity: VisualDensity.compact,
              ),
              onPressed: sel.isEmpty ? null : () => _unarchiveSelected(visible),
              icon: const Icon(Icons.unarchive_rounded, size: 16),
              label: const Text(
                'إلغاء الأرشفة',
                style: TextStyle(fontSize: 12.5),
              ),
            )
          else
            FilledButton.icon(
              key: const Key('sel-archive'),
              style: FilledButton.styleFrom(
                backgroundColor: GlassColors.of(context).red,
                foregroundColor: GlassColors.active(context)
                    ? GlassColors.of(context).inkInverse
                    : null,
                visualDensity: VisualDensity.compact,
              ),
              onPressed: sel.isEmpty ? null : () => _archiveSelected(visible),
              icon: const Icon(Icons.archive_rounded, size: 16),
              label: const Text('أرشفة', style: TextStyle(fontSize: 12.5)),
            ),
        ],
      ),
    );
  }

  /// م171 — «حجز موعد» لمريضٍ من السجلات: مسودة {اسم/هاتف/عيادة} ثم فتح
  /// تبويب المواعيد ليفتح معالجه معبأً (والقفز لاحقاً بالنقر على موعده).
  void _bookAppt(ClinicPatientRow p, String patientId) {
    ref.read(apptBookDraftProvider.notifier).state = {
      'patient_id': patientId,
      'name': p.agg.name,
      'phone': p.agg.phone,
      'clinic': widget.clinicName,
    };
    ref.read(activeTabProvider.notifier).state = 'calendar';
  }

  // ── لوحة الإجراءات السريعة ──
  void _openMore(ClinicPatientRow p, String patientId) {
    final name = p.agg.name;
    Widget action(Key key, IconData icon, String label, VoidCallback onTap) =>
        ListTile(
          key: key,
          dense: true,
          leading: Icon(
            icon,
            size: 18,
            color: GlassColors.of(context).brandIcon,
          ),
          title: Text(
            label,
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
          ),
          onTap: () {
            Navigator.pop(context);
            onTap();
          },
        );

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: GlassColors.of(context).surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      // م75 — قابلة للتمرير: بعد إضافة فعل الأرشفة صارت العناصر قد تتجاوز
      // ارتفاع النوافذ الصغيرة. SingleChildScrollView يمنع أي تجاوز مهما
      // زادت الأفعال مستقبلاً بدل كسر التخطيط.
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        name,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w800,
                          color: BrandColors.goldText,
                        ),
                      ),
                    ),
                    IconButton(
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close_rounded, size: 18),
                    ),
                  ],
                ),
              ),
              action(
                Key('act-visit-$name'),
                Icons.add_rounded,
                'زيارة جديدة',
                () => _addVisit(p, patientId),
              ),
              // م171 — «حجز موعد» من لوحة إجراءات المريض (طلب المالك).
              if (staffAllowed('records.add'))
                action(
                  Key('act-book-$name'),
                  Icons.event_available_rounded,
                  'حجز موعد',
                  () => _bookAppt(p, patientId),
                ),
              action(
                Key('act-profile-$name'),
                Icons.description_rounded,
                'السجل الكامل',
                () => _openProfile(
                  name,
                  patientId: patientId,
                  phone: p.agg.phone,
                  identity: p.agg.identity,
                ),
              ),
              action(
                Key('act-edit-$name'),
                Icons.edit_rounded,
                'تعديل البيانات',
                () => _editPatient(p),
              ),
              action(
                Key('act-plan-$name'),
                Icons.checklist_rounded,
                'خطة العلاج',
                () => _openProfile(
                  name,
                  patientId: patientId,
                  phone: p.agg.phone,
                  identity: p.agg.identity,
                ),
              ),
              action(
                Key('act-print-$name'),
                Icons.print_rounded,
                'طباعة PDF',
                () => _openProfile(
                  name,
                  patientId: patientId,
                  print: true,
                  phone: p.agg.phone,
                  identity: p.agg.identity,
                ),
              ),
              // م75 — أرشفة/إلغاء أرشفة المريض الواحد.
              if (p.archived)
                action(
                  Key('act-unarchive-$name'),
                  Icons.unarchive_rounded,
                  'إلغاء الأرشفة',
                  () => _unarchiveOne(p),
                )
              else
                action(
                  Key('act-archive-$name'),
                  Icons.archive_rounded,
                  'أرشفة المريض',
                  () => _confirmArchive([p]),
                ),
              // م421 — «حذف المريض» آخر عنصر (طلب المالك): نفس سلوك حذف
              // الملف الموجود داخل ملف المريض — حذف كامل بلا عودة مع الصور
              // من الجهاز والسحابة (م420). يظهر بصلاحية patients.delete.
              if (staffAllowed('patients.delete'))
                action(
                  Key('act-delete-$name'),
                  Icons.delete_forever_rounded,
                  p.archived ? 'حذف من الأرشيف' : 'حذف المريض',
                  () => _deletePatients([p]),
                ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }

  void _openProfile(
    String name, {
    bool print = false,
    String patientId = '',
    String phone = '',
    String identity = '',
  }) {
    final target = resolvePatientProfileTarget(
      ref.read(reposProvider),
      name: name,
      patientId: patientId,
      phone: phone,
      clinic: widget.clinicName,
      identity: identity,
      autoPrint: print,
    );
    if (patientId.isNotEmpty && target?.patientId != patientId) {
      _snack('تغيّر الملف. أعد اختيار المريض من السجلات');
      return;
    }
    if (target == null) {
      showLegacyVisits(context,name,widget.clinicName);
      return;
    }
    Navigator.of(
      context,
    ).push(PatientProfileRoute<void>(patientProfileForTarget(target)));
  }

  // ── م75 — أرشفة المرضى ──────────────────────────────────────────────────

  /// حوار تأكيد يوضّح صراحةً أن المال والمعالجات لا تتأثر — أهم سطر للطبيب.
  Future<void> _confirmArchive(List<ClinicPatientRow> pts) async {
    if (pts.isEmpty) return;
    // م191/ب-٢ — الأرشفة كانت بلا أي فحص (مفرداً وجماعياً).
    if (!gateStaff(context, 'patients.archive')) return;
    final count = pts.length;
    final title = count == 1
        ? 'أرشفة «${pts.first.agg.name}»؟'
        : 'أرشفة $count مرضى؟';
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          title,
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
        ),
        content: const Text(
          'سيختفون من القائمة والبحث، ويمكن إظهارهم في أي وقت من '
          '«إظهار المؤرشفين». معالجاتهم وأموالهم لا تتأثر إطلاقاً، '
          'ويعودون تلقائياً عند أول زيارة جديدة.',
          style: TextStyle(fontSize: 13, height: 1.6),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            key: const Key('archive-confirm'),
            style: FilledButton.styleFrom(
              backgroundColor: GlassColors.of(context).red,
              foregroundColor: GlassColors.active(context)
                  ? GlassColors.of(context).inkInverse
                  : null,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('أرشفة'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;

    final targets = [
      for (final p in pts)
        (name: p.agg.name, clinic: p.agg.clinic, phone: p.agg.phone),
    ];
    _archive.archiveAll(targets);
    _exitSelect();
    ref.read(patientsRevProvider.notifier).state++;

    // تراجع فوري — الأرشفة قرار سريع، ورجعتها يجب أن تكون أسرع.
    // م239 — فوقَ النوافذ، والإزاحةُ مدمجةٌ في المساعد.
    showAppToast(
      context,
      count == 1 ? 'أُرشف مريض' : 'أُرشف $count مرضى',
      actionLabel: 'تراجع',
      onAction: () {
        _archive.unarchiveAll(targets);
        ref.read(patientsRevProvider.notifier).state++;
      },
    );
  }

  void _unarchiveOne(ClinicPatientRow p) {
    if (!gateStaff(context, 'patients.archive')) return; // م191/ب-٢
    _archive.unarchive(p.agg.name, p.agg.clinic, p.agg.phone);
    ref.read(patientsRevProvider.notifier).state++;
    _snack('أُلغيت أرشفة «${p.agg.name}»');
  }

  /// أفعال الشريط الجماعي على المحدَّدين حسب حالتهم.
  void _archiveSelected(List<ClinicPatientRow> visible) {
    final pts = [
      for (final p in visible)
        if (selected.contains(_pkey(p))) p,
    ];
    _confirmArchive([
      for (final p in pts)
        if (!p.archived) p,
    ]);
  }

  void _unarchiveSelected(List<ClinicPatientRow> visible) {
    if (!gateStaff(context, 'patients.archive')) return; // م191/ب-٢
    final pts = [
      for (final p in visible)
        if (selected.contains(_pkey(p)) && p.archived) p,
    ];
    _archive.unarchiveAll([
      for (final p in pts)
        (name: p.agg.name, clinic: p.agg.clinic, phone: p.agg.phone),
    ]);
    final c = pts.length;
    _exitSelect();
    ref.read(patientsRevProvider.notifier).state++;
    _snack(c == 1 ? 'أُلغيت أرشفة مريض' : 'أُلغيت أرشفة $c مرضى');
  }

  /// م58 — زيارة جديدة من قائمة المرضى: ورقة الزيارة السريعة نفسها
  /// (بلا مغادرة القائمة)، و«الخيارات الكاملة» تسلك المسار القديم.
  void _addVisit(ClinicPatientRow p, String patientId) {
    if (!gateStaff(context, 'records.add')) return;
    final target = resolvePatientProfileTarget(
      ref.read(reposProvider),
      name: p.agg.name,
      phone: p.agg.phone,
      patientId: patientId,
      clinic: widget.clinicName,
      identity: p.agg.identity,
    );
    if (target == null || (patientId.isNotEmpty && target.patientId != patientId)) {
      _snack('تعذّر تحديد الملف. افتح ملف المريض قبل تسجيل الزيارة.');
      return;
    }
    showQuickVisitSheet(
      context,
      name: target.name,
      clinic: target.clinic,
      patientId: target.patientId,
      phone: target.phone,
      onFullOptions: () {
        if (!mounted) return;
        ref.read(addVisitDraftProvider.notifier).state = target.visitDraft;
        ref.read(homeJumpProvider.notifier).state++;
      },
    );
  }

  /// تعديل بيانات المريض — الاسم والهاتفان باكتساح الجداول الأربعة.
  Future<void> _editPatient(ClinicPatientRow p) async {
    // ═══ م191/ب-٢ — أخطر تفاوتٍ كشفه الجرد ═══
    // هذا الفعل يعيد كتابة الاسم والهاتفين **باكتساح أربعة جداول**، وكان
    // في الهاتف بلا حراسةٍ ولا حتى إخفاء، بينما نظيرُه في الكمبيوتر مخفيٌّ
    // خلف `records.edit`. ومفتاحُه الآن مستقل: تعديل هويةٍ ليس كتعديل صف.
    if (!gateStaff(context, 'patients.edit')) return;
    final repos = ref.read(reposProvider);
    // م-عزل الهوية — قصر مصادر التعبئة على صفوف هذه الهوية: هاتفُ السميّ
    // لا يُعبَّأ في حوار تعديل سميّه.
    // م181 — بالحلّال الموروث (دفعة/دين بلا هاتف يتبعان أصلهما).
    // S2-B — صفوفُ هذا المريض وروابطُها فقط (لا ستُّ قراءاتٍ كاملة).
    final scope = patientScopedRows(repos, name: p.agg.name);
    final idIdx = IdentityIndex(scope.records, scope.prosthetics, scope.debts);
    final all =
        [...scope.records, ...scope.prosthetics, ...scope.debts]
            .where(
              (r) =>
                  r['name'] == p.agg.name &&
                  rowMatchesIdentity(r, p.agg.identity, idIdx),
            )
            .toList()
          ..sort(
            (a, b) => '${b['date'] ?? ''}'.compareTo('${a['date'] ?? ''}'),
          );
    String firstWith(String key) {
      for (final r in all) {
        if (jsTruthy(r[key])) return '${r[key]}';
      }
      return '';
    }

    final source = patientRenameSource(
      repos,
      name: p.agg.name,
      phone: p.agg.phone,
      identity: p.agg.identity,
    );
    final sourcePatientId = source.patientId;
    final originalSourcePhone = source.phone;
    if (sourcePatientId == null) {
      showAppToast(
        context,
        'تعذّر تحديد الملف بدقة — استخدم البحث بالهاتف أو رقم الملف',
      );
      return;
    }
    final nameCtl = TextEditingController(text: p.agg.name);
    final phoneCtl = TextEditingController(
      text: originalSourcePhone ?? firstWith('phone'),
    );
    final phone2Ctl = TextEditingController(
      text: source.phone2 ?? firstWith('phone2'),
    );

    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('تعديل بيانات المريض'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              key: const Key('edit-pat-name'),
              controller: nameCtl,
              decoration: const InputDecoration(
                isDense: true,
                labelText: 'الاسم',
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              key: const Key('edit-pat-phone'),
              controller: phoneCtl,
              keyboardType: TextInputType.phone,
              decoration: const InputDecoration(
                isDense: true,
                labelText: 'رقم الهاتف',
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              key: const Key('edit-pat-phone2'),
              controller: phone2Ctl,
              keyboardType: TextInputType.phone,
              decoration: const InputDecoration(
                isDense: true,
                labelText: 'رقم ثانٍ',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            key: const Key('edit-pat-save'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('حفظ'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final freshSource = patientRenameSource(
      repos,
      name: p.agg.name,
      patientId: sourcePatientId,
      phone: originalSourcePhone ?? '',
      identity: p.agg.identity,
    );
    if (freshSource.patientId != sourcePatientId ||
        freshSource.phone != originalSourcePhone ||
        freshSource.phone2 != source.phone2) {
      showAppToast(
        context,
        'تغيّرت بيانات الملف أثناء فتح النافذة — لم نكتب فوق التغيير الأحدث. '
        'أعد فتح الملف ثم راجع البيانات',
      );
      return;
    }
    late final CascadeResult res;
    try {
      res = editPatientCascadeDetailed(
        repos,
        sourcePatientId: sourcePatientId,
        sourcePhone: originalSourcePhone,
        sourcePhone2: source.phone2,
        origName: p.agg.name,
        newName: nameCtl.text,
        phone: phoneCtl.text.trim(),
        phone2: phone2Ctl.text.trim(),
        clinic: widget.clinicName, // م35 — محصور بعيادة الشاشة.
        identity: p.agg.identity, // م-عزل الهوية — لا يمسّ السميّ.
      );
    } catch (_) {
      _snack('تعذّر تحديث بيانات المريض — لم تُحفظ التغييرات. أعد المحاولة');
      return;
    }
    if (res.blocked) {
      _snack('لم تُحفظ التغييرات: ${res.message}');
      return;
    }
    ref.read(patientsRevProvider.notifier).state++;
    // ترحيل treatmentPlans مع الاسم يكتب app.config — نبضة الإعدادات
    // تعيد بناء سطر «خطة علاج: س/ص» على البطاقات فوراً.
    ref.read(configRevProvider.notifier).state++;
    _snack('تم تحديث بيانات المريض (${res.rows} صفاً)');
  }
}

/// نبضة القفز للرئيسية — تلتقطها الصدفة (كسر الاستيراد الدائري).
final homeJumpProvider = StateProvider<int>((ref) => 0);


class PendingPatientList extends ConsumerWidget {
  const PendingPatientList({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final active = ref.watch(syncActivityProvider.select((s) => s.active));
    if (active) {
      return const SingleChildScrollView(
        child: AppSkeleton(variant: AppSkeletonVariant.patientCard, itemCount: 6),
      );
    }
    return Center(
      child: TextButton.icon(
        icon: const Icon(Icons.refresh),
        onPressed: () => ref.read(syncEngineProvider).syncNow(),
        label: const Text('لم يكتمل تحميل المرضى • إعادة المحاولة'),
      ),
    );
  }
}
