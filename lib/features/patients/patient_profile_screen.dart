/// ملف المريض الشامل — نقل جوهر PatientProfile.vue فوق المستودعات المنقولة:
/// ترويسة بإحصاءات محسوبة من السجلات الفعلية، قائمة السجلات والتركيبات،
/// الديون مع سداد قسط (المصدر الوحيد للحقيقة: مصفوفة الأقساط + إعادة اشتقاق
/// المجاميع بنفس recomputeDebts المنقول)، والخطة العلاجية المخزنة في
/// config.treatmentPlans (تُدمج بنيوياً عبر المزامنة).
library;

import '../../core/widgets/money_input.dart';
import '../../core/money.dart' show formatEditableAmount, fromCents, toCents, shareCents;
import '../../core/theme/phone_glass_theme.dart';
import 'dart:async' show unawaited;
import 'dart:convert' show jsonEncode;
import 'dart:math' as math;
import 'dart:typed_data' show Uint8List;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemUiOverlayStyle;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app/data_revision.dart' show bumpDataRevision;
import '../../app/providers.dart';
import '../../core/utils/exclusive_action.dart';
import '../xrays/prepare_recycle.dart';
import '../../data/cloud/supabase_transport.dart' show SupabaseTransport;
import 'profile_pages.dart';
import 'profile_settings_identity.dart';
import 'profile_history_review.dart';
import '../staff/staff_session.dart' show currentStaffProvider, staffIsAdmin;
import '../../widgets/app_skeleton.dart';
import '../../data/license/clinic_access.dart';
import '../../core/widgets/shiny_fab.dart' show ShinyFab;
import '../desktop/desktop_gate.dart' show isDesktopUi;
import '../desktop/widgets/desktop_dialogs.dart' show showDesktopDialog;
import 'patient_profile_target.dart'
    show resolvePatientProfileTarget, patientProfileForTarget, PatientProfileRoute;
import '../../core/utils/ar_normalize.dart' show normAr;
import '../../core/utils/js_compat.dart';
import '../../core/file_code.dart';
import 'file_code_card_sheet.dart' show showFileCodeCard;
import 'file_code_manual.dart' show showManualFileCodeSheet;
import '../../core/device/hardware_id.dart' show HardwareId;
import '../../data/rates/rate_snapshot.dart' show resolveDoctorPct;
import '../../core/widgets/double_confirm.dart';
import '../../core/widgets/fast_pick_sheet.dart' show showFastPickSheet;
import '../archive/month_stats.dart' show byDateNewestFirst;
import '../finance/installment_dialog.dart'
    show showDebtPaymentsDialog, showInstallmentDialog;
import '../finance/finance_screen.dart' show financeRevProvider;
import 'clinic_scope.dart' show medicalScopedWrite;
import 'record_row_logic.dart';
import 'treatment_plan_store.dart';
import '../print/print_service.dart';
import '../print/reports.dart' show patientFilePdf, pdfLogoBytes;
import '../print/treatment_tables.dart' show formatNumber;
import '../records/tooth_report_dialog.dart'
    show showToothReportDialog, activeTeeth, teethKeysOf;
import 'audit_log.dart' show appendAudit, hasAudit;
import 'audit_trail.dart' show AuditAction, recordAudit;
import '../xrays/xray_camera_screen.dart' show XrayCameraScreen;
import '../xrays/xray_section.dart';
import '../../data/license/license_state.dart' show xrayAllowedProvider;
import '../appointments/appointments_tab.dart'
    show
        BookingFullScreen,
        apptBookDraftProvider,
        apptGoDayProvider,
        apptGoFocusProvider,
        apptRevProvider;
import '../shell/app_shell.dart' show activeTabProvider;
import '../appointments/appt_lifecycle.dart'
    show
        apptStatusColor,
        apptStatusLabel,
        bookingSystemOf,
        patientUpcomingAppointments;
import '../queue/queue_screen.dart'
    show
        QueueBoardScreen,
        queueAddDraftProvider,
        queueGoFocusIdProvider,
        queueViewProvider,
        queueRevProvider;
import '../queue/queue_routes.dart' show kQueueBoardRouteName;
import '../appointments/appointments_logic.dart' show to12h;
import '../desktop/desktop_shell.dart' show desktopTabProvider;
import '../records/analysis_actions.dart' show promptAddAnalysisToVisit;
import '../records/day_close_store.dart' show confirmClosedDayWrite;
import '../records/income_day_dialog.dart' show askIncomeDay;
import '../records/medical_info_dialog.dart';
import '../records/medical_conditions.dart';
import '../records/tooth_notation.dart' show ToothLabel;
import '../records/tooth_label_widget.dart';
import '../records/tooth_summary.dart';
import '../finance/money_tables.dart' show MoneyTables;
import '../../data/db/local_db.dart' show parseRowDataInPlace;
import '../../data/repositories/patient_read_repository.dart'
    show
        PatientReadScope,
        PatientTreatmentSummary,
        PatientVisitContext,
        PatientVisitKey;
import '../../data/repositories/base_repository.dart' show BaseRepository;
import '../../data/repositories/repositories.dart' show Repositories;
import '../../data/sync/engine.dart' show PatientHistoryOutcome;
import 'patient_profile_reads.dart'
    show
        readProfileActionTables,
        readProfilePrintTables,
        readProfileEffectiveIdentity,
        assertPatientProfileReadScope,
        PatientProfileReads,
        PatientVisitPageSession;
import 'patient_profile_session.dart' show PatientProfileSession;
import 'patient_profile_export_guard.dart' show PatientProfileExportFence;
import 'patient_profile_identity.dart' show resolvePatientProfileSource;
import 'patient_visits_list.dart' show PatientVisitsList;
import 'patient_identity_guard.dart' show identityLinkTargets;
import 'shared_patient_readonly.dart'
    show
        SharedPatientBanner,
        isPatientReadOnlyForMember,
        kSharedPatientBannerAr;
import 'patients_logic.dart'
    show
        CascadeResult,
        LazyIdentityResolver,
        PatientAgg,
        TreatmentCardRec,
        PhoneResolver,
        TreatmentCardGroup,
        distinctIdentityPhones,
        editPatientCascadeDetailed,
        patientForClinic,
        rowMatchesIdentity,
        treatmentCards;
import 'patients_tab.dart'
    show
        addVisitDraftProvider,
        homeJumpProvider,
        patientsRevProvider,
        patientRenameSource;
import 'profile_actions.dart'
    show deleteEntryCascade, deletePatientData, patientImagesForDeletion, updateRecAmount;
import 'quick_info_dialog.dart' show showQuickInfoDialog;
import 'quick_visit_sheet.dart' show showQuickVisitSheet;
import '../settings/analyses3.dart' show triAnalysesEnabled;
import '../staff/staff_gate.dart' show gateStaff, staffAllowed;
import '../../core/widgets/app_toast.dart' show showAppToast;
import '../../core/theme/app_theme.dart' show BrandColors;

typedef JMap = Map<String, Object?>;

/// Injectable boundaries keep the real screen testable without replacing sync
/// or PDF implementation. Production defaults retain the existing services.
typedef PatientProfileHistoryFetcher = Future<PatientHistoryOutcome> Function(
  String patientId,
  String patientName,
);
final patientProfileHistoryFetcherProvider = Provider<PatientProfileHistoryFetcher>(
  (ref) => (patientId, patientName) => ref.read(syncEngineProvider)
      .fetchPatientHistoryOutcome(key: patientId),
);

typedef PatientProfileVisitSessionFactory = PatientVisitPageSession Function(
  Repositories repositories,
  PatientReadScope scope,
);
final patientProfileVisitSessionFactoryProvider = Provider<PatientProfileVisitSessionFactory>(
  (ref) => (repositories, scope) =>
      PatientVisitPageSession(PatientProfileReads(repositories), scope),
);

typedef PatientProfilePdfExporter = Future<String> Function({
  required Uint8List bytes,
  required String filename,
  required String patientName,
  required BuildContext context,
});
final patientProfilePdfExporterProvider = Provider<PatientProfilePdfExporter>(
  (ref) => ({required bytes, required filename, required patientName, required context}) =>
      printOrSharePdf(ref.read(dbDirProvider), bytes, filename,
        auditDb: ref.read(localDbProvider), auditEntity: 'patients',
        auditId: patientName, context: context),
);

/// Optional observation/suspension at the completed PDF boundary. It receives
/// only a local row count, never patient data. Production has no hook.
final patientProfilePdfReadyHookProvider = Provider<
  Future<void> Function(int localRowCount)?
>((ref) => null);

// ══════════════════════════════════════════════════════════════════════
//  م470 — قراءاتُ الملفِّ **بلا جداولَ كاملة**: مجموعةٌ أعمُّ من SQL
//  مفهرس، ثم المسندُ الأصليُّ في دارت حرفياً (SQL يُضيّق، ودارت يحكم).
// ══════════════════════════════════════════════════════════════════════
//
//  كان الملفُّ يراقب `moneyTablesProvider` (التاريخُ كلُّه: ~1.1 مليون صفٍّ
//  عند عشر سنين) ويبني فوقه `IdentityIndex` في كلِّ بناء ⇒ ثوانٍ وغيغابايتان
//  فيقتل أندرويد التطبيق. و`name` في الكتلة لا عمود (م382) ⇒ فهارسُ التعبير
//  `idx_*_jname` (م470/6.9).

/// م470 — محارفُ المسافة التي يقصّها `String.trim` في دارت (White_Space في
/// يونيكود + BOM)، تُمرَّر لـ`trim(X, Y)` في SQLite فيتطابق القصّان.
/// حارسُها يمرّ على كلِّ محارف BMP (`m470_patient_profile_scoped_test`).
const kDartTrimChars =
    '\t\n\u000B\f\r \u0085\u00A0\u1680'
    '\u2000\u2001\u2002\u2003\u2004\u2005\u2006\u2007\u2008\u2009\u200A'
    '\u2028\u2029\u202F\u205F\u3000\uFEFF';

/// مدياتُ «يبدأ بمسافة» `[lo, hi)` على الفهرس — محارفُ [kDartTrimChars]
/// المتتالية تُدمج مدىً واحداً.
final List<(String, String)> _trimStartRanges = () {
  final cs = kDartTrimChars.codeUnits.toSet().toList()..sort();
  final out = <(String, String)>[];
  var lo = cs.first, hi = cs.first;
  for (final c in cs.skip(1)) {
    if (c == hi + 1) {
      hi = c;
      continue;
    }
    out.add((String.fromCharCode(lo), String.fromCharCode(hi + 1)));
    lo = hi = c;
  }
  out.add((String.fromCharCode(lo), String.fromCharCode(hi + 1)));
  return out;
}();

/// م470 — هل قد يطابق الاسمَ نصُّ قيمةٍ **غيرِ نصّية** (`'${5}'` · `'${true}'`
/// · `'${[..]}'` · `'${{..}}'`)؟ فهرسُ النصِّ لا يراها، فتُضاف لها حينئذٍ
/// فقط شعبةٌ غيرُ مفهرسة. وكلُّ `num.toString` يقبله `num.tryParse`.
bool nameMayMatchNonText(String s) =>
    num.tryParse(s) != null ||
    s == 'true' ||
    s == 'false' ||
    s.startsWith('[') ||
    s.startsWith('{');

const _ridKey = '__m470_rid';

/// م470 — صفوفُ اتحادِ شُعَبٍ (كلٌّ شرطٌ مفهرس) **بترتيب الجدول** (`rowid`)،
/// وهو ترتيبُ `getAll()` (مسحٌ كامل؛ وشرطُ الحساب بـ`+` لا يخطف فهرساً —
/// م469). والترتيبُ شرطُ تكافؤ: `buildPatientMap` والفرزُ غيرُ المستقرّ
/// و«أوّلُ مطابق» كلُّها تتبعه. والتفريدُ بـ`rowid` لا بالمعرّف.
List<JMap> _rowsInTableOrder(
  BaseRepository repo,
  List<(String, List<Object?>)> branches,
) {
  final oc = repo.db.ownerClause();
  final byRid = <int, JMap>{};
  for (final (where, params) in branches) {
    for (final r in repo.db.query(
      'SELECT rowid AS $_ridKey, * FROM ${repo.tableName} '
      'WHERE _deleted = 0 AND ($where)${oc.sql}',
      [...params, ...oc.params],
    )) {
      // يُنزع قبل الدمج فيبقى الصفُّ مفتاحاً بمفتاح كصفِّ getAll.
      final rid = r.remove(_ridKey) as int;
      byRid.putIfAbsent(rid, () => parseRowDataInPlace(r));
    }
  }
  final keys = byRid.keys.toList()..sort();
  return [for (final k in keys) byRid[k]!];
}

const _jName = "json_extract(data, '\$.name')";

/// م470 — مجموعةٌ أعمُّ لـ`r['name'] == name` (مساواةٌ خامّة): نصٌّ لا
/// يساوي نصاً إلا حرفياً، و`json_extract` يعيد النصَّ كما هو ⇒ شعبةٌ واحدة.
/// (لا `getByBlobNames`: تقصّ الاسمَ المطلوب فلا تكون أعمّ لاسمٍ بمسافة.)
List<JMap> rowsByExactBlobName(BaseRepository repo, String name) =>
    _rowsInTableOrder(repo, [
      ('$_jName = ?', [name]),
    ]);

/// م470 — مجموعةٌ أعمُّ لمسند `_prosRaw` القديم:
/// `'${r['patient_name'] ?? r['name'] ?? ''}' == name`. و`patient_name`
/// عمودٌ معروف (لا يدخل الكتلة — `prepareForStorage`) فيطابق بالعمود
/// (`idx_pros_patient`)، أو بـ`data.name` حين يكون العمودُ فارغاً.
List<JMap> prosByLegacyName(BaseRepository repo, String name) =>
    _rowsInTableOrder(repo, [
      ('patient_name = ?', [name]),
      ('$_jName = ?', [name]),
      // اسمٌ فارغ يطابق صفّاً عمودُه واسمُه غائبان معاً.
      if (name.isEmpty) ('patient_name IS NULL', const []),
      if (nameMayMatchNonText(name))
        (
          "typeof(patient_name) NOT IN ('text', 'null') OR "
              "json_type(data, '\$.name') NOT IN ('text', 'null')",
          const [],
        ),
    ]);

/// م470 — مجموعةٌ أعمُّ لمسند `patientForClinic`:
/// `'${r['name'] ?? ''}'.trim() == nm` ⇒ والمسندُ نفسُه مطبَّقٌ بعدها.
///
/// اسمٌ نصّيٌّ يُقصّ إلى [nm] إمّا **يبدأ بـnm** (مسافةٌ في آخره فقط ⇒ مدى
/// البادئة `[nm, nm+U+10FFFF)` على الفهرس) وإمّا **يبدأ بمسافة** (مدياتُ
/// [_trimStartRanges]). و`trim(…, kDartTrimChars) = nm` يُضيّق داخل المدى
/// فلا يُحضَر كلُّ من يبدأ اسمُه بـnm.
List<JMap> rowsByTrimmedName(BaseRepository repo, String nm) {
  if (nm.isEmpty) return const [];
  const cut = '$_jName >= ? AND $_jName < ? AND trim($_jName, ?) = ?';
  return [
    for (final r in _rowsInTableOrder(repo, [
      (cut, [nm, '$nm\u{10FFFF}', kDartTrimChars, nm]),
      for (final (lo, hi) in _trimStartRanges)
        (cut, [lo, hi, kDartTrimChars, nm]),
      if (nameMayMatchNonText(nm))
        ("json_type(data, '\$.name') NOT IN ('text', 'null')", const []),
    ]))
      if ('${r['name'] ?? ''}'.trim() == nm) r,
  ];
}

/// م470 — جداولُ `patientForClinic` بدل الثلاثة الكاملة، **بلا تغيير ناتج**:
///
///   • `mine(r)` يبدأ بـ`'${r['name']}'.trim() == nm` ⇒ ما خارج
///     [rowsByTrimmedName] لا يُجمَّع أصلاً (وبترتيب الجدول نفسه).
///   • و`IdentityIndex` الداخليُّ (فوق ما يُمرَّر) لا يُسأل إلا عن صفوفٍ
///     اجتازت الاسم، ولا يلمس من الجدول إلا **آباءها بالمعرّف** عبر
///     `identityLinkTargets` ⇒ يُضاف إغلاقُها المتعدّي (أبٌ فجدُّه…) حتى
///     الثبات، فكلُّ بحثٍ يجد ما كان يجده في الجدول الكامل. ولا أبَ يجتاز
///     الاسمَ إلا وهو من المرشّحين أصلاً ⇒ موضعُ الآباء في الذيل لا يُرى.
///   • وتكفي `treatmentCards` أيضاً: مساواتُها الخامّةُ للاسم أضيقُ من القصّ.
///
/// و[canon] يوحّد مثيلَ الصفِّ بمعرّفه (توأمُ مثيلات moneyTables — انظر
/// `ProfileRevCache`).
MoneyTables profileAggTables(
  Repositories repos,
  String name, {
  JMap Function(String table, JMap row)? canon,
}) {
  final nm = name.trim();
  final repoOf = <String, BaseRepository>{
    'records': repos.records,
    'prosthetics': repos.prosthetics,
    'debts': repos.debts,
  };
  final lists = {for (final t in repoOf.keys) t: <JMap>[]};
  final present = {for (final t in repoOf.keys) t: <String>{}};
  final missing = {for (final t in repoOf.keys) t: <String>{}};
  JMap take(String t, JMap r) {
    final c = canon == null ? r : canon(t, r);
    lists[t]!.add(c);
    present[t]!.add('${c['id']}');
    return c;
  }

  // م470 — اسمٌ مقصوصُه فارغ: `patientForClinic` يعيد null فلا يُجمَّع شيء،
  // لكنّ `treatmentCards` تطابق `r['name'] == name` **خاماً** ('' أو مسافات)
  // ⇒ مرشّحوه المساواةُ الخامّة لا القصّ (وإلا اختفت بطاقاتٌ كانت تظهر).
  var frontier = <JMap>[
    for (final t in repoOf.keys)
      for (final r
          in nm.isEmpty
              ? rowsByExactBlobName(repoOf[t]!, name)
              : rowsByTrimmedName(repoOf[t]!, nm))
        take(t, r),
  ];
  while (frontier.isNotEmpty) {
    final want = {for (final t in repoOf.keys) t: <String>{}};
    for (final r in frontier) {
      for (final link in identityLinkTargets.entries) {
        final id = '${r[link.key] ?? ''}';
        if (id.isEmpty || id == 'null') continue;
        if (present[link.value]!.contains(id)) continue;
        if (missing[link.value]!.contains(id)) continue;
        want[link.value]!.add(id);
      }
    }
    frontier = [];
    for (final t in repoOf.keys) {
      if (want[t]!.isEmpty) continue;
      for (final r in repoOf[t]!.getByIds(want[t]!)) {
        if (present[t]!.contains('${r['id']}')) continue;
        frontier.add(take(t, r));
      }
      for (final id in want[t]!) {
        if (!present[t]!.contains(id)) missing[t]!.add(id);
      }
    }
  }
  return (
    records: lists['records']!,
    prosthetics: lists['prosthetics']!,
    debts: lists['debts']!,
  );
}

/// م470 — ديونٌ يشير حقلٌ من [fields] في كتلتها إلى [id]، بترتيب الجدول
/// (فهرسا `recordId`/`prostheticId` — م302/م303). `null` = معرّفٌ لا يصلح
/// مفتاحاً (غائب/فارغ/«null»/غير نصّ): `d[f] == null` حينها يطابق كلَّ دَينٍ
/// بلا رابط، فيرجع المستدعي إلى المسح القديم حرفياً.
List<JMap>? debtsLinkedSuperset(
  BaseRepository debts,
  Object? id,
  List<String> fields,
) {
  if (id is! String || id.isEmpty || id == 'null') return null;
  return _rowsInTableOrder(debts, [
    for (final f in fields) ("json_extract(data, '\$.$f') = ?", [id]),
  ]);
}

/// م470 — ذاكرةُ الملفِّ **لمراجعة بياناتٍ واحدة** (نبضاتُ patients/finance/
/// appt والمستودعات — المفتاحُ نفسُه الذي كان يُبطل moneyTablesProvider).
///
/// تحمل الحلّالَ الكسول (مخبؤه الداخليّ يعيش ما عاشت المراجعة) و**خريطةَ
/// مثيلاتٍ بالمعرّف**: الصفوفُ التي كانت تأتي من moneyTables كانت مثيلاً
/// واحداً لكلِّ (جدول، معرّف)، و`phoneOf` تفحص `identical(parent, r)`. فكلُّ
/// صفٍّ يحلّ محلَّ صفٍّ منها يمرّ من [canon]، والآباءُ تُجلب منه، فيبقى
/// `identical` صادقاً حيث كان وكاذباً حيث كان (صفوفُ الاستعلامات الطازجة
/// كـ`_recordsRaw` لا تُوحَّد — ولم تكن من moneyTables). عامّةٌ لحارسها.
class ProfileRevCache {
  ProfileRevCache(this.key, this.repos) {
    resolver = LazyIdentityResolver(
      records: (id) => _fetch('records', id),
      prosthetics: (id) => _fetch('prosthetics', id),
      debts: (id) => _fetch('debts', id),
    );
  }

  final Map<String,List<JMap>> raw = {};
  String? resolvedIdentity;
  ProfileSettingsIdentity? settingsIdentity;
  PatientAgg? summary;
  List<TreatmentCardGroup>? treatment;
  int? visitCount;
  ({int count, int unpaid, int gross, int paid, int remaining, bool dirty})?
  exactHeader;
  num? analyses;
  final Map<String,List<JMap>> filtered = {};
  final Object key;
  final Repositories repos;
  late final LazyIdentityResolver resolver;
  final Map<String, Map<String, JMap?>> _rows = {
    'records': {},
    'prosthetics': {},
    'debts': {},
  };
  final Map<String, MoneyTables> _agg = {};

  JMap? _fetch(String table, String id) {
    final m = _rows[table]!;
    if (m.containsKey(id)) return m[id];
    final BaseRepository repo = switch (table) {
      'records' => repos.records,
      'prosthetics' => repos.prosthetics,
      _ => repos.debts,
    };
    return m[id] = repo.getById(id);
  }

  /// معرّفٌ لا يكون أباً (فارغ/«null»/غائب — `phoneOf` تتخطّاه) لا يُوحَّد،
  /// كي لا يُطوى صفّان مختلفان في مثيلٍ واحد.
  JMap canon(String table, JMap row) {
    final id = row['id'];
    if (id is! String || id.isEmpty || id == 'null') return row;
    return _rows[table]![id] ??= row;
  }

  MoneyTables aggTables(String name) =>
      _agg[name] ??= profileAggTables(repos, name, canon: canon);
}

class PatientProfileScreen extends ConsumerStatefulWidget {
  const PatientProfileScreen({
    super.key,
    required this.patientName,
    this.patientId = '',
    this.clinic = '',
    this.identity = '',
    this.autoPrint = false,
  });

  final String patientName;

  /// م410 — معرّف صفّ المريض الدقيق من نقطة الاختيار. الاسم والهاتف قابلان
  /// للتعديل وليسا مرجعَ كتابة. فارغٌ لمسارات legacy التي لم تحمل المعرّف بعد.
  final String patientId;

  /// عزل العيادة — التجميعة والصفوف تقتصر عليها عند تمريرها (توأم
  /// المسار المتداخل clinic/patient في الأصل).
  final String clinic;

  /// م90 — الهوية الفرعية عند تشابه الأسماء داخل العيادة الواحدة:
  /// `p:<هاتف>` أو `none` (من التجميعة المنقسمة)، و'' = السلوك القائم
  /// حرفياً (كل الصفوف). فعليّتها تُشتق حيّاً في الحالة — لو زال الانقسام
  /// (وُحِّدت الهواتف بعد فتح الشاشة) تُهمَل فلا يختفي صفٌّ من الملف.
  final String identity;

  /// فتح الطباعة مباشرة (توأم query print=1).
  final bool autoPrint;

  @override
  ConsumerState<PatientProfileScreen> createState() =>
      _PatientProfileScreenState();
}

class _PatientProfileScreenState extends ConsumerState<PatientProfileScreen> {
  static const _identityValueFontSize = 13.0;
  static const _identityValueFontWeight = FontWeight.w800;

  String get name => widget.patientName;
  String get clinic => widget.clinic;

  /// م172 — متحكم قسم الأشعة: يربط زرَّي «رفع/تصوير» العائمين بمساره.
  final _profileScroll = ScrollController();
  ProfilePages? _pages;
  int? _lastProfileMerge;
  int _visibleLimit = 20;
  bool _requestingMore = false;

  void _onProfileScroll() {
    final visits = _visitPageSession;
    final remote = _pages?.section('visits');
    if (!mounted ||
        activeSection != 'visits' ||
        !_profileScroll.hasClients ||
        _profileScroll.position.extentAfter > 420 ||
        visits == null ||
        visits.pageError != null ||
        visits.isLoading ||
        visits.isLoadingMore ||
        remote?.failed == true ||
        remote?.busy == true ||
        _requestingMore ||
        !(visits.hasMore || remote?.more == true)) {
      return;
    }
    unawaited(_loadMoreProfileVisits());
  }

  void _selectSection(String section) {
    setState(() => activeSection = section);
    if (section == 'visits' && _visitPageSession == null) {
      unawaited(_loadMoreProfileVisits());
    }
    final pages = _pages;
    if (pages == null || !const {'debts', 'appts', 'xrays'}.contains(section)) {
      return;
    }
    final status = pages.section(section);
    if (!status.started && !status.busy) unawaited(pages.next(section));
  }

  Widget _sectionProgress(ProfilePages pages, String key) {
    final state = pages.section(key);
    if (state.busy) {
      return const AppSkeleton(
        variant: AppSkeletonVariant.patientCard,
        itemCount: 2,
      );
    }
    if (!state.more) return const SizedBox.shrink();
    return Center(
      child: TextButton.icon(
        key: Key('pp-cloud-$key'),
        onPressed: () => unawaited(pages.next(key)),
        icon: Icon(state.failed ? Icons.refresh : Icons.expand_more),
        label: Text(state.failed ? 'إعادة تحميل' : 'عرض المزيد'),
      ),
    );
  }

  void _redrawPages() {
    if (!mounted) return;
    // A profile merge need not trigger a global projection (e.g. an
    // embedded route). Invalidate only this route's derived data.
    if (_pages?.mergedRevision != _lastProfileMerge) {
      _lastProfileMerge = _pages?.mergedRevision;
      _revCache = null;
    }
    setState(() {});
  }

  void _dropPages() {
    _pages
      ?..removeListener(_redrawPages)
      ..dispose();
    _pages = null;
    _lastProfileMerge = null;
    _visibleLimit = 20;
    _requestingMore = false;
  }

  void _configurePages(Repositories repos, PatientReadScope scope) {
    _dropPages();
    if (!scope.exactRegistry) return;
    final source = ref.read(syncContextProvider);
    final transport = source.transport;
    if (transport is! SupabaseTransport) return;
    final auth = ref.read(authProvider);
    if (auth is! SignedIn) return;
    final actor = auth.user.uid;
    final membership = ref.read(membershipProvider).membership;
    final tenant = membership?.isMember == true ? membership!.tenantId : actor;
    if (actor != scope.ownerUid || tenant.isEmpty) return;
    final engine = ref.read(syncEngineProvider);
    _pages = ProfilePages(
      engine: engine,
      transport: transport,
      actor: actor,
      id: scope.patientId,
      clinic: scope.clinic,
      owner: scope.ownerUid,
      tenant: tenant,
      current: () {
        if (!mounted ||
            !identical(source, ref.read(syncContextProvider)) ||
            !identical(repos, ref.read(reposProvider))) {
          return false;
        }
        final user = ref.read(authProvider);
        final member = ref.read(membershipProvider);
        final live = member.membership;
        if (live?.tenantId != membership?.tenantId ||
            live?.epoch != membership?.epoch ||
            live?.permissionEpoch != membership?.permissionEpoch ||
            (live?.isClinicScoped == true &&
                (!live!.permissions.patientsRecords ||
                    !live.clinics.contains(scope.clinic))) ||
            user is! SignedIn ||
            user.user.uid != actor ||
            member.locked ||
            member.permissionLeaseExpired) {
          return false;
        }
        try {
          return _samePatientReadTarget(scope, _patientProfileReadScope(repos));
        } catch (_) {
          return false;
        }
      },
    )..addListener(_redrawPages);
  }

  final _xrayCtl = XraySectionController();

  /// قسم الملف النشط — activeSection (visits|debts|xrays|plan).
  String activeSection = 'visits';
  bool _historyLimited = false;
  PatientProfileSession? _profileSession;
  Repositories? _historyRepositories;
  bool _historyRefreshScheduled = false;
  bool _initialVisitPending = true;
  PatientVisitPageSession? _visitPageSession;
  bool _visitPageRefreshScheduled = false;
  int _printRequestGeneration = 0;
  // م65 — بطاقة الملخص قابلة للطي (مطوية افتراضياً — توفير مساحة):
  // الشريط المضغوط يعرض خلاصة سطر واحد، واللمس يوسع للبطاقة الكاملة.
  bool summaryOpen = false;

  bool _inClinic(JMap r) =>
      clinic.isEmpty || (r['clinic'] ?? r['clinic_id']) == clinic;

  /// م-عزل (قرار المالك أ/ب) — مريضٌ مخزَّنةٌ عيادتُه عند عيادةٍ أخرى وجهازُ
  /// المستخدم حسابُ عيادة ⇒ **صفُّ المريض للعرض فقط** (تعديل/حذف/دمج/رقم ملف).
  /// إضافةُ زيارات عيادته تبقى (صفوفٌ أخرى بعيادته). المالك: بلا قيد.
  bool get _sharedReadOnly => isPatientReadOnlyForMember(
    _patientRow(ref.read(reposProvider)),
    ref.read(membershipProvider).membership,
  );

  /// يرفض كتابةً على صفّ المريض المشترك برسالةٍ واضحة (حارسٌ في كل مسار دخول:
  /// الورقة، النقر المزدوج على الهاتف، رقم الملف).
  bool _blockSharedWrite() {
    if (ref.read(subscriptionReadOnlyProvider) ||
        ref.read(membershipProvider).membership?.isClinicScoped == true) {
      _snackMsg('هذا الملف متاح للقراءة فقط');
      return true;
    }
    if (!_sharedReadOnly) return false;
    _snackMsg(kSharedPatientBannerAr);
    return true;
  }

  /// م410 — إذا وصلت الشاشة بمعرّف دقيق فهو المرجع الوحيد لصف المريض.
  /// لا نرتدّ إلى الاسم عند اختفاء الصف، كي لا نقرأ أو نكتب ملفَّ سميٍّ.
  JMap? _patientRow(dynamic repos) {
    final exact = widget.patientId.trim();
    if (exact.isNotEmpty) {
      final row = repos.patients.getById(exact);
      // م438 — 🔴 **التحقق بالاسم المستخرج من المعرّف لا بوسيط الاسم الخام**
      // (بلاغ المالك: «ادريس سلطان» يفتح ملفاً فارغاً من دفتر اليوم). الجذر:
      // المعرّف `n:X` يحمل X **مطبَّعاً** بـ normAr (يطيّب التشكيل والحالة)،
      // بينما يبقى widget.patientName خاماً (بـ«إدريس» مثلاً). فالتطابق
      // الحرفيّ بين الخام والمخزّن يفشل ⇒ patient==null ⇒ رقم ملف فارغ
      // ومجاميع 0 رغم ظهور الزيارات (getByExactPatientId تتسامح بـ
      // _patientNameFromId — م429). فنطابق المخزّن مع الاسم المستخرج من
      // المعرّف نفسِه (المقطع بعد آخر «:») — وهو ما كُتب فعلاً عند الإنشاء.
      // ولا يضعف الأمان: المعرّف الدقيق غير الفارغ يبقى المرجعَ الوحيد،
      // والتحقق يمنع ملفَّ سميٍّ مختلفٍ تماماً (اسمٌ آخر لا مجرد تشكيل).
      if (row is! Map) return null;
      final stored = normAr('${row['name'] ?? ''}').trim();
      // الاسم المطبَّع من المعرّف (n:X ← X) أو من الوسيط إن كان المعرّف
      // بلا مقطع اسمٍ (معرّف خادمي قديم PID لا يحمل اسماً).
      final idName = exact.contains(':')
          ? normAr(exact.substring(exact.lastIndexOf(':') + 1)).trim()
          : normAr(name).trim();
      if (stored != idName && stored != normAr(name).trim()) {
        return null;
      }
      return Map<String, Object?>.from(row);
    }
    // A name-only entry must resolve uniquely in the live allowed registry.
    // Never select the first same-name row or infer identity from full history.
    final source = resolvePatientProfileSource(
      repos, name: name, identity: widget.identity,
    );
    final resolvedId = source.patientId;
    if (resolvedId == null || resolvedId.isEmpty) return null;
    final row = repos.patients.getById(resolvedId);
    return row == null ? null : Map<String, Object?>.from(row);
  }

  List<JMap> get _recordsRaw => _cache().raw.putIfAbsent('records', _readRecords);
  List<JMap> _readRecords() {
    final repos = ref.read(reposProvider);
    final exact = widget.patientId.trim();
    final rows = exact.isNotEmpty
        ? repos.records.getByPatientId(exact)
        : repos.records.getByPatient(name);
    return [
      for (final row in rows)
        if (_inClinic(row) && (exact.isEmpty || row['patient_id'] == exact))
          row,
    ];
  }

  /// م234 — **مسحٌ كاملٌ كان يجري أربعةَ عشرَ مرةً لكلِّ بناء.**
  ///
  ///  صفوفُ الملفِّ الثلاثة **خواصُّ لا حقول**، وكلُّ استعمالٍ يمرّ على
  ///  `_byIdentity` ← `_identityNow()` ← `[.._recordsRaw, .._prosRaw,
  ///  .._debtsRaw]`. والاستعمالاتُ: `_records` خمسٌ · `_pros` خمسٌ ·
  ///  `_debts` أربعٌ = **14**. و`_recordsRaw`/`_debtsRaw` استعلامانِ
  ///  **مفهرسان** بالاسم (رخيصان)، أمّا هذا فكان **مسحاً كاملاً** للجدول.
  ///
  ///  والمقيس عند 20 ألف صف: بناءُ الملف **42 استعلاماً · 19,698 صفاً ·
  ///  257 م.ث**، ولو حُسب مرةً **18.6 م.ث** ⇒ **13.8×**.
  ///
  ///  والتكافؤُ **مُبرهَن** لا مُرجَّح: `moneyTablesProvider.prosthetics` هو
  ///  حرفياً ناتجُ `repos.prosthetics.getAll()` — نفسُ الصفوف بنفس الترتيب،
  ///  ويُبطَل بنبضةِ البيانات نفسِها التي كان الملفُّ يعتمد عليها. فالمرشّحُ
  ///  بعده لم يُمَسّ، والنتيجةُ مطابقةٌ صفاً بصف.
  ///
  ///  م470 — ولا moneyTables أيضاً (التاريخُ كلُّه في الذاكرة): مجموعةٌ أعمُّ
  ///  مفهرسةٌ بترتيب الجدول ([prosByLegacyName]) ثم **المسندُ نفسُه**،
  ///  وتوحيدُ المثيل ([ProfileRevCache.canon]) لأن صفوفَه كانت من moneyTables.
  List<JMap> get _prosRaw => _cache().raw.putIfAbsent('pros', _readPros);
  List<JMap> _readPros() {
    final repos = ref.read(reposProvider);
    final exact = widget.patientId.trim();
    final rows = exact.isNotEmpty
        ? repos.prosthetics.getByPatientId(exact)
        : [
            for (final row in prosByLegacyName(repos.prosthetics, name))
              if ('${row['patient_name'] ?? row['name'] ?? ''}' == name)
                _cache().canon('prosthetics', row),
          ];
    return [
      for (final row in rows)
        if (_inClinic(row) && (exact.isEmpty || row['patient_id'] == exact))
          row,
    ];
  }

  List<JMap> get _debtsRaw => _cache().raw.putIfAbsent('debts', _readDebts);
  List<JMap> _readDebts() {
    final repos = ref.read(reposProvider);
    final exact = widget.patientId.trim();
    final rows = exact.isNotEmpty
        ? repos.debts.getByPatientId(exact)
        : repos.debts.getDebtsByPatient(name);
    return [
      for (final row in rows)
        if (_inClinic(row) && (exact.isEmpty || row['patient_id'] == exact))
          row,
    ];
  }

  /// م181 — حلّال الهوية الموروث للملف: من قوائم المستودعات **الكاملة**
  /// (لا المرشّحة بالاسم) كي تجد دفعةُ ما قبل م181 دينَها وسجلَّها حتى
  /// خارج ترشيح العيادة، فتتبع هوية صاحبها لا «بلا رقم».
  ///
  /// م470 — 🔴 كان `IdentityIndex` فوق الجداول الثلاثة **كاملةً** في كلِّ
  /// بناء (ثوانٍ وغيغابايتان عند عشر سنين). و`phoneOf` لا تلمس منها إلا
  /// الآباءَ **بالمعرّف** ⇒ [LazyIdentityResolver] يسير الخوارزميةَ نفسَها
  /// (نفسُ `linkKeys` وجدولِ كلِّ رابط وحارسِ الدورات و`identical`) ويجلب
  /// الأبَ بـ`getById` (`_deleted = 0` وشرطُ الحساب = صفوفُ getAll نفسُها).
  /// تكافؤُه مُثبَتٌ في م294/م329 و`m470_patient_profile_scoped_test`.
  /// ويُذكَّر لكلِّ مراجعة بيانات لا لكلِّ نداء ([_cache]).
  PhoneResolver _identityIdx() => _cache().resolver;

  ProfileRevCache? _revCache;

  /// م470 — ذاكرةُ المراجعة الحالية: تُجدَّد متى تغيّرت نبضةٌ من النبضات
  /// التي كانت تُبطل moneyTablesProvider (أو المستودعات) — لا قبل ولا بعد.
  ProfileRevCache _cache() {
    final repos = ref.read(reposProvider);
    final key = (
      repos,
      ref.read(patientsRevProvider),
      ref.read(financeRevProvider),
      ref.read(apptRevProvider),
      repos.db.getOwnerUid(),
      name,
      clinic,
      widget.patientId,
      widget.identity,
    );
    final c = _revCache;
    if (c != null && c.key == key) return c;
    return _revCache = ProfileRevCache(key, repos);
  }

  /// م90 — الهوية الفعلية الآن: تُعتمد هوية الفتح ما دامت مجموعة
  /// (اسم|عيادة) منقسمة فعلاً (هاتفان مختلفان فأكثر بين كل صفوفها)؛ وإلا
  /// أُهملت — فتعديلُ بياناتٍ وحَّد الهواتف لا يُخفي صفوفاً من الملف.
  String _identityNow() {
    if (widget.patientId.trim().isNotEmpty) return '';
    if (widget.identity.isEmpty) return '';
    final cache = _cache();
    if(cache.resolvedIdentity!=null)return cache.resolvedIdentity!;
    final rows = [..._recordsRaw, ..._prosRaw, ..._debtsRaw];
    return cache.resolvedIdentity = distinctIdentityPhones(rows, _identityIdx()).length >= 2
        ? widget.identity
        : '';
  }

  List<JMap> _byIdentity(List<JMap> rows) {
    final id = _identityNow();
    if (id.isEmpty) return rows;
    final idx = _identityIdx();
    return [
      for (final r in rows)
        if (rowMatchesIdentity(r, id, idx)) r,
    ];
  }

  /// م90 — صفوف الملف الثلاثة بعد ترشيح الهوية: كلُّ ما تحتها (الإحصاءات،
  /// الأقسام، الطباعة) يرى صفوف هذه الهوية وحدها تلقائياً.
  List<JMap> get _records => _cache().filtered.putIfAbsent('records',()=>_byIdentity(_recordsRaw));

  List<JMap> get _pros => _cache().filtered.putIfAbsent('pros',()=>_byIdentity(_prosRaw));

  List<JMap> get _debts => _cache().filtered.putIfAbsent('debts',()=>_byIdentity(_debtsRaw));

  /// م235 — **قيمةُ التحاليل لهذا المريض** (بطلب المالك).
  ///
  ///  ## لماذا لم تكن محسوبةً أصلاً
  ///
  ///  `patients_logic` تستثني صفوفَ التحاليل من `grossTotal` و`total`
  ///  **بقصدٍ موثَّق**: «التحليلُ لا يزيد عددَ الزيارات ولا الإجمالي — دخلٌ
  ///  مخبريٌّ معزول». وهذان الرقمان يُغذّيان أيضاً **بطاقاتَ العيادات
  ///  وصفوفَ البحث والترتيب**.
  ///
  ///  ## فالإضافةُ عند **العرض** لا في قلب الحساب — قرارُ المالك (أ)
  ///
  ///  فتظهر التحاليلُ في ملخّصِ الملفِّ وورقتِه، **ولا يتغيّر رقمٌ واحدٌ**
  ///  في بطاقات العيادات ولا في البحث ولا في الأرباح.
  ///
  ///  ## وتُضاف إلى **الإجمالي والمدفوع معاً** — لا الإجمالي وحدَه
  ///
  ///  لأن صفَّ التحليل يُكتب دائماً بـ`isDebt: 0` و`isDebtPayment: 0` مع
  ///  وسيلةِ دفعٍ (`record_saver`) — أي **مقبوضٌ بالكامل، ولا يمكن أن يكون
  ///  ديناً**. فإضافتُه للإجمالي وحدَه تكسر المعادلةَ المعروضة
  ///  «الإجمالي = المدفوع + المتبقي» وتُظهر فرقاً لا يقابله دَين.
  ///
  ///  ويُحسب من `_records` **بعد ترشيح الهوية** — فسميُّ المريض لا تُحسب
  ///  تحاليلُه هنا، تماماً كبقيةِ أرقام الملف.
  num get _analysesTotal {
    num s = 0;
    for (final r in _records) {
      if (jsTruthy(r['isAnalysis'])) s += jsNumOr0(r['amount']);
    }
    return s;
  }

  // v55 — بطاقات دين الملف مطوية افتراضياً (نمط v54).
  final Set<String> expandedProfDebts = {};

  @override
  void initState() {
    super.initState();
    _profileScroll.addListener(_onProfileScroll);
    _profileSession = _createProfileSession()
      ?..addListener(_onProfileSessionChanged);
    _beginOpening();
  }

  int _openingGeneration = 0;
  bool _awaitingVisitPage = true;

  void _beginOpening() {
    final generation = ++_openingGeneration;
    _initialVisitPending = true;
    _awaitingVisitPage = true;
    // م79 — تسجيل الاطّلاع. «من اطّلع على ملف هذا المريض؟» هو أكثر ما
    // يُسأل عنه في تحقيق تسريب بيانات صحية، ولم يكن يُسجَّل إطلاقاً.
    //
    // يُسجَّل بعد الإطار الأول لا داخل initState: الكتابة على القاعدة
    // أثناء بناء الشجرة تُخالف انضباط هذا المشروع، والتأخير غير محسوس.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || generation != _openingGeneration) return;
      recordAudit(
        ref.read(localDbProvider),
        action: AuditAction.viewPatient,
        entity: 'patients',
        // **هنا يُخزَّن مفتاح المريض صراحةً — وهو الاستثناء المقصود.**
        //
        // القاعدة في هذا المشروع ألّا تدخل بيانات المرضى السجلّات. لكن
        // سجلّ التدقيق حالة معاكسة: سجلٌّ يقول «اطّلع أحدٌ على مريضٍ ما»
        // بلا تحديد **عديم القيمة تماماً** — والسؤال الذي وُجد لأجله هو
        // «من اطّلع على ملف فلان؟». فإخفاء المعرّف هنا يُفرغ الميزة.
        //
        // ولذلك لا يمرّ [entityId] عبر الحاجب، بخلاف [detail]. والحماية
        // تأتي من مكان آخر: الجدول مقيَّد بالمالك في RLS، وسياسته إدراج
        // فقط، فلا يقرؤه غير صاحبه ولا يعيد أحد كتابته.
        entityId: widget.patientId.isEmpty
            ? widget.patientName
            : widget.patientId,
        detail: {
          'clinic': widget.clinic,
          'autoPrint': widget.autoPrint,
          // م90 — تمييز السميّين في سجل الاطلاع أيضاً.
          if (widget.identity.isNotEmpty) 'identity': widget.identity,
        },
      );
      // The audit changes SQLite total_changes(), part of the read revision.
      // Acquire the visit cursor after that write, never before it.
      setState(() => _initialVisitPending = false);
      _profileSession?.startHistoryAfterFirstFrame();
      // Submit the identity frame before starting local visit work. A
      // patient switch before this callback cancels the previous reader.
      WidgetsBinding.instance.scheduleFrameCallback((_) {
        if (!mounted || generation != _openingGeneration) return;
        if (activeSection == 'visits' && _visitPageSession == null) {
          unawaited(_loadMoreProfileVisits());
        }
        if (mounted) setState(() => _awaitingVisitPage = false);
      });
    });
    if (widget.autoPrint) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) {
          if (mounted && generation == _openingGeneration) _printPatientSummary();
        },
      );
    }
  }

  PatientProfileSession? _createProfileSession() {
    final repos = ref.read(reposProvider);
    final PatientReadScope scope;
    try {
      scope = _patientProfileReadScope(repos);
    } catch (_) {
      _dropPages();
      _historyRepositories = null;
      return null;
    }
    _historyRepositories = repos;
    _configurePages(repos, scope);
    final patientId = scope.patientId;
    final patientName = widget.patientName;
    return PatientProfileSession(
      repos.patientReads,
      scope,
      historyOnly: true,
      fetchHistory: () async {
        final contextAtStart = ref.read(syncContextProvider);
        if (contextAtStart.transport is SupabaseTransport) {
          final pages = _pages;
          if (pages == null || !pages.valid) {
            return const PatientHistoryOutcome(
              merged: 0,
              ok: false,
              capped: false,
            );
          }
          unawaited(pages.readSummary());
          await pages.next('visits');
          return PatientHistoryOutcome(
            merged: 0,
            ok: pages.valid && !pages.section('visits').failed,
            capped: false,
          );
        }
        final outcome = await ref.read(patientProfileHistoryFetcherProvider)(
          patientId, patientName,
        );
        if (!mounted) {
          return const PatientHistoryOutcome(
            merged: 0,
            ok: true,
            capped: false,
          );
        }
        final contextNow = ref.read(syncContextProvider);
        if (!identical(contextNow, contextAtStart) || contextNow.isStaleEpoch) {
          return const PatientHistoryOutcome(
            merged: 0,
            ok: true,
            capped: false,
          );
        }
        return outcome;
      },
    );
  }

  PatientVisitPageSession? _createVisitPageSession() {
    try {
      final repos = ref.read(reposProvider);
      final scope = _patientProfileReadScope(repos);
      return ref.read(patientProfileVisitSessionFactoryProvider)(repos, scope);
    } catch (_) {
      // Name-only/legacy profiles without a registered patient cannot use the
      // bounded repository contract. The rest of the legacy profile remains
      // available; the visit list reports unavailable instead of materializing
      // all rows as a substitute page.
      return null;
    }
  }

  void _onProfileSessionChanged() {
    final session = _profileSession;
    if (!mounted || session == null) return;
    // A repository replacement can leave the old database valid. A live
    // screen binding, not merely that old database's revision, owns the result.
    final repos = ref.read(reposProvider);
    if (!identical(repos, _historyRepositories)) return;
    try {
      if (!_samePatientReadTarget(session.scope, _patientProfileReadScope(repos))) {
        return;
      }
    } catch (_) {
      return;
    }
    if (session.isHistoryLoading) {
      // A manual retry must visibly disable the button and keep local rows.
      if (_historyLimited) setState(() {});
      return;
    }
    final outcome = session.historyOutcome;
    final limited = session.historyError != null ||
        outcome == null || !outcome.ok || outcome.capped;
    // A successful empty response also completes the initial skeleton.
    if (_historyLimited || limited || (_visitPageSession?.items.isEmpty ?? true)) {
      setState(() => _historyLimited = limited);
    }
  }

  void _onVisitPageSessionChanged() {
    if (!mounted) return;
    setState(() {});
  }

  void _refreshHistoryOwnership(Repositories repos) {
    PatientReadScope? current;
    try {
      current = _patientProfileReadScope(repos);
    } catch (_) {
      // Missing/revoked ownership must release the previous history session.
    }
    final session = _profileSession;
    if (identical(repos, _historyRepositories) && current != null &&
        session != null && _samePatientReadTarget(session.scope, current)) {
      return; // Audit/history-only revision changes retain their source status.
    }
    if ((session == null && current == null) || _historyRefreshScheduled) return;
    _historyRefreshScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _historyRefreshScheduled = false;
      if (!mounted) return;
      _profileSession
        ?..removeListener(_onProfileSessionChanged)
        ..dispose();
      _historyLimited = false;
      _profileSession = _createProfileSession()
        ?..addListener(_onProfileSessionChanged);
      _profileSession?.startHistoryAfterFirstFrame();
      setState(() {});
    });
  }

  Future<void> _loadMoreProfileVisits() async {
    var session = _visitPageSession;
    if (session == null) {
      session = _createVisitPageSession();
      if (session == null) return;
      _visitPageSession = session..addListener(_onVisitPageSessionChanged);
      await session.loadInitial();
      return;
    }

    final repos = ref.read(reposProvider);
    final PatientReadScope scope;
    try {
      scope = _patientProfileReadScope(repos);
    } catch (_) {
      _invalidateVisitPageSession(session);
      return;
    }
    if (!identical(session.reads.repos, repos)) {
      session = _replaceVisitPageSession(repos, scope);
      await session.loadInitial();
      return;
    }
    if (!_samePatientReadScope(session.scope, scope)) {
      session.replaceScope(scope);
      await session.loadInitial();
      return;
    }
    final pages = _pages;
    if (pages != null &&
        pages.section('visits').more &&
        session.pageError == null) {
      if (_requestingMore || pages.section('visits').busy) return;
      if (pages.section('visits').failed) unawaited(pages.readSummary());
      _requestingMore = true;
      final before = _visibleLimit;
      if (pages.section('visits').started) _visibleLimit += 20;
      try {
        await pages.next('visits');
        if (!mounted || !identical(pages, _pages) || !pages.valid) return;
        if (pages.section('visits').failed) {
          _visibleLimit = before;
          if (session.hasMore) {
            await session.loadMore();
            _visibleLimit = math.max(before, session.items.length);
          }
          return;
        }
        _historyLimited = false;
        final latest = _patientProfileReadScope(repos);
        if (!_samePatientReadScope(session.scope, latest)) {
          session.replaceScope(latest);
          await session.loadInitial(limit: _visibleLimit);
        } else if (session.hasMore) {
          await session.loadMore();
        }
      } finally {
        if (identical(pages, _pages)) _requestingMore = false;
      }
      return;
    }
    if (session.pageError != null || session.items.isEmpty) {
      await session.retryPage();
    } else {
      await session.loadMore();
      _visibleLimit = math.max(_visibleLimit, session.items.length);
    }
  }

  void _refreshVisitPageIfStale(Repositories repos) {
    final session = _visitPageSession;
    if (activeSection != 'visits' || session == null || _visitPageRefreshScheduled) {
      return;
    }
    PatientReadScope? currentScope;
    try {
      currentScope = _patientProfileReadScope(repos);
    } catch (_) {
      // The scope may disappear between frames; clear the old page below.
    }
    if (identical(session.reads.repos, repos) &&
        currentScope != null &&
        _samePatientReadScope(session.scope, currentScope)) {
      return;
    }

    _visitPageRefreshScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      _visitPageRefreshScheduled = false;
      if (!mounted || activeSection != 'visits' ||
          !identical(session, _visitPageSession)) {
        return;
      }
      try {
        final currentRepos = ref.read(reposProvider);
        final scope = _patientProfileReadScope(currentRepos);
        if (!identical(session.reads.repos, currentRepos)) {
          final replacement = _replaceVisitPageSession(currentRepos, scope);
          await replacement.loadInitial();
        } else if (!_samePatientReadScope(session.scope, scope)) {
          session.replaceScope(scope);
          await session.loadInitial(
            limit: scope.exactRegistry ? _visibleLimit : 20,
          );
        }
      } catch (_) {
        _invalidateVisitPageSession(session);
      }
    });
  }

  PatientVisitPageSession _replaceVisitPageSession(
    Repositories repos,
    PatientReadScope scope,
  ) {
    _visitPageSession
      ?..removeListener(_onVisitPageSessionChanged)
      ..dispose();
    final replacement = ref.read(patientProfileVisitSessionFactoryProvider)(
      repos, scope,
    );
    _visitPageSession = replacement..addListener(_onVisitPageSessionChanged);
    return replacement;
  }

  void _invalidateVisitPageSession(PatientVisitPageSession session) {
    if (!mounted || !identical(session, _visitPageSession)) return;
    session
      ..removeListener(_onVisitPageSessionChanged)
      ..dispose();
    _visitPageSession = null;
    setState(() {});
  }

  bool _samePatientReadScope(PatientReadScope a, PatientReadScope b) =>
      _samePatientReadTarget(a, b) && a.revision == b.revision;

  bool _samePatientReadTarget(PatientReadScope a, PatientReadScope b) =>
      identical(a.databaseIdentity, b.databaseIdentity) &&
      a.ownerUid == b.ownerUid &&
      a.patientId == b.patientId &&
      a.exactRegistry == b.exactRegistry &&
      a.name == b.name &&
      a.clinic == b.clinic &&
      a.identity == b.identity;

  @override
  void didUpdateWidget(covariant PatientProfileScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    final targetChanged =
        oldWidget.patientName != widget.patientName ||
        oldWidget.patientId != widget.patientId ||
        oldWidget.clinic != widget.clinic ||
        oldWidget.identity != widget.identity;
    if (!targetChanged) return;
    _printRequestGeneration++;
    activeSection = 'visits';
    if (_profileScroll.hasClients) _profileScroll.jumpTo(0);
    _profileSession
      ?..removeListener(_onProfileSessionChanged)
      ..dispose();
    _historyLimited = false;
    _profileSession = _createProfileSession()
      ?..addListener(_onProfileSessionChanged);
    _visitPageSession
      ?..removeListener(_onVisitPageSessionChanged)
      ..dispose();
    _visitPageSession = null;
    _revCache = null;
    summaryOpen = false;
    expandedProfDebts.clear();
    _beginOpening();
  }

  @override
  void dispose() {
    _profileScroll.dispose();
    _dropPages();
    _profileSession
      ?..removeListener(_onProfileSessionChanged)
      ..dispose();
    _visitPageSession
      ?..removeListener(_onVisitPageSessionChanged)
      ..dispose();
    super.dispose();
  }

  PatientReadScope _patientProfileReadScope(Repositories repos) {
    final patient = _patientRow(repos);
    final patientId = widget.patientId.trim().isNotEmpty
        ? widget.patientId.trim()
        : '${patient?['id'] ?? ''}';
    final ownerUid = repos.db.getOwnerUid();
    if (patient == null ||
        patientId.isEmpty ||
        ownerUid == null ||
        ownerUid.isEmpty) {
      throw StateError('Patient profile identity is unavailable');
    }
    final scope = PatientReadScope(
      databaseIdentity: repos.patientReads.databaseIdentity,
      ownerUid: ownerUid,
      patientId: patientId,
      name: widget.patientName,
      clinic: widget.clinic,
      identity: widget.identity,
      revision: repos.patientReads.revision,
      exactRegistry:
          widget.patientId.trim().isNotEmpty && widget.clinic.trim().isNotEmpty,
    );
    assertPatientProfileReadScope(repos, scope);
    return scope;
  }

  /// للاستدعاء من build: من الإعدادات المُراقَبة (لا قراءة موفّر مبطَل
  /// أثناء البناء). وللاستدعاء من الأحداث: عبر ref.read (آمن في callbacks).
  /// v29 — المصدر الوحيد للمراحل: مخزن «كل مرحلة صف مستقل». الاستيراد
  /// من الإعدادات القديمة يجري مرة واحدة عند أول قراءة (بمعرّفاتها).
  TreatmentPlanStore get _planStore =>
      TreatmentPlanStore(ref.read(reposProvider).settings);

  ProfileSettingsIdentity get _settingsAddress =>
      _cache().settingsIdentity ??= ProfileSettingsIdentity.resolve(
        ref.read(reposProvider),
        widget.patientId,
        name,
        _medPhone(),
      );

  ProfileSettingsIdentity get _byId =>
      ProfileSettingsIdentity.byId(widget.patientId);

  Object? _medical(Map<String, Object?> cfg) {
    final map = cfg['patientMedical'];
    if (widget.patientId.isNotEmpty) {
      final exact = _byId.readMedical(map, clinic);
      if (exact != null) return exact;
    }
    return _settingsAddress.readMedical(map, clinic);
  }

  ProfileSettingsIdentity _planAddress() {
    if (widget.patientId.isNotEmpty &&
        _planStore.preview(_byId.name, clinic, exactOnly: true).isNotEmpty) {
      return _byId;
    }
    return _settingsAddress;
  }

  void _preparePlan(ProfileSettingsIdentity address) {
    if (!address.exactOnly) {
      _planStore.read(
        address.name,
        clinic,
        phone: address.phone,
        legacyConfig: ref.read(appConfigProvider),
      );
    }
  }

  List<JMap> _stagesFrom(
    Map<String, Object?> cfg,
    ProfileSettingsIdentity address,
  ) => [
    for (final st in _planStore.preview(
      address.name,
      clinic,
      phone: address.phone,
      legacyConfig: cfg,
      exactOnly: address.exactOnly,
    ))
      st.toJson(),
  ];

  /// نبضة إعادة قراءة بعد كتابة صف مرحلة.
  void _planChanged() {
    ref.read(configRevProvider.notifier).state++;
    setState(() {});
  }

  /// الدين المرتبط بسجل/تركيبة — _linkedDebtOf حرفياً.
  /// م234 — **طازجةٌ بقصد، لكن مفهرسةٌ حيث يمكن.**
  ///
  ///  جرّبتُ أولاً تغذيتَها من المصدر المذكّر (لأنها تُنادى لكلِّ صفٍّ معروض
  ///  وكانت مسحاً كاملاً في كلِّ نداء). **فأسقطت الحزمةُ اختبارَ م103**:
  ///  `_openTeethSelector` **يكتب** ثم يقرأ هذه الدالةَ ليكتب على الدَّين
  ///  المرتبط، فقرأت نسخةً قديمةً فلم تجد الدَّين، فلم تظهر رقاقةُ السنّ.
  ///  أي أن هذا **مسارُ كتابةٍ ثم قراءةٍ** — وهو نفسُ الحدِّ الذي أعلنتُه في
  ///  م231 لفحصِ التعارض: ما يكتب أو يمنع يقرأ طازجاً.
  ///
  ///  والمكسبُ أُخذ من الطريق الصحيح: حين يحمل الصفُّ `debtId` صريحاً
  ///  فالبحثُ **استعلامٌ مفهرسٌ بالمفتاح** لا مسحٌ — ونتيجتُه مطابقةٌ
  ///  برهاناً لأن `id` مفتاحٌ أوّليٌّ فريد، فأولُ مطابقٍ في المسح هو الصفُّ
  ///  الوحيدُ الذي يُرجعه `getById`. والمسحُ يبقى للمسار القديم وحدَه
  ///  (`recordId`/`prostheticId`) حيث لا فهرسَ يُغنِي عنه.
  JMap? _linkedDebtOf(JMap rec) {
    final debtId = jsOr(rec['debtId'], rec['_debtId']);
    if (jsTruthy(debtId)) {
      return ref.read(reposProvider).debts.getById('$debtId');
    }
    // 🔴 م262/ب-6 — **تُركت على القراءة الطازجة عمداً، وهذا تراجعٌ عن
    // تغييرٍ أخطأتُ فيه.** حاولتُ تغذيتَها من المصدر المذكَّر فأسقط ذلك
    // حارسَ م234 فوراً — وهو حارسٌ كُتب لأن م103 سقط بهذا التغيير نفسِه
    // من قبل: `_openTeethSelector` **يكتب** ثم يقرأ هنا ليحدّث الدَّينَ
    // المرتبط، فقراءةٌ من ذاكرةٍ لم تُبطَل بعدُ لا تجد الدَّينَ فتختفي
    // رقاقةُ السنّ. وهو نصُّ القاعدة: **ما يكتب يقرأ طازجاً** (§17-٢).
    // والمكسبُ هنا يأتي من فرع `getById` أعلاه (استعلامٌ مفهرس)، وهذا
    // المسحُ ارتدادٌ للبيانات القديمة التي بلا `debtId` وحدَها.
    // م470 — كان هذا المسحُ يجري **لكلِّ صفٍّ معروض** بلا debtId (من
    // `_teethStructured` في البناء). الرابطان مفهرسان الآن ⇒ الديونُ المشيرةُ
    // إلى الصفِّ وحدَها بترتيب الجدول، والمسندُ نفسُه و«أوّلُ مطابق». طازجٌ
    // كما كان (استعلامٌ لا ذاكرة) فلا يمسّ حارسَ م234.
    final linked = _debtsLinkedTo(rec['id'], const [
      'recordId',
      'prostheticId',
    ]);
    for (final d in linked) {
      if (d['recordId'] == rec['id'] || d['prostheticId'] == rec['id']) {
        return d;
      }
    }
    return null;
  }

  /// م470 — ديونٌ تشير إلى [id] بأحد [fields] (مجموعةٌ أعمُّ مفهرسة بترتيب
  /// الجدول). ومعرّفٌ لا يصلح مفتاحاً يرجع إلى المسح القديم حرفياً — وهو
  /// الموضعُ الوحيدُ للمسح الكامل في الملف (حارس م262).
  List<JMap> _debtsLinkedTo(Object? id, List<String> fields) {
    final repos = ref.read(reposProvider);
    return debtsLinkedSuperset(repos.debts, id, fields) ?? repos.debts.getAll();
  }

  /// القراءة القانونية للأسنان — _resolveTeeth: أسنان الدين المرتبط تفوز،
  /// ثم تقرير الصف نفسه (بشكليه: مصفوفة أو {entries, meta}).
  (List<JMap>, JMap) _resolveTeeth(JMap rec) {
    List<JMap> asList(Object? v) => v is List
        ? [
            for (final e in v)
              if (e is Map) Map<String, Object?>.from(e),
          ]
        : const [];
    JMap asMap(Object? v) => v is Map ? Map<String, Object?>.from(v) : const {};

    final debt = _linkedDebtOf(rec);
    if (debt != null) {
      final dr = debt['report'];
      if (dr is List && dr.isNotEmpty) {
        return (asList(dr), asMap(debt['reportMeta']));
      }
      if (dr is Map && asList(dr['entries']).isNotEmpty) {
        return (
          asList(dr['entries']),
          asMap(jsOr(dr['meta'], debt['reportMeta'])),
        );
      }
    }
    final r = rec['report'];
    if (r is List && r.isNotEmpty) {
      return (asList(r), asMap(rec['reportMeta']));
    }
    if (r is Map && asList(r['entries']).isNotEmpty) {
      return (asList(r['entries']), asMap(jsOr(r['meta'], rec['reportMeta'])));
    }
    // م103 — ملاذ أخير شافٍ للبيانات القائمة: صف «دفعة» ظاهرٌ في الملف
    // بينما أسنانُ معالجته محفوظة على صف أصل الدين **المخفي** (isDebt) —
    // ديونٌ أُنشئت قبل نسخة التقرير على الدين. نصعد عبر debt.recordId/
    // prostheticId إلى الأصل ونقرأ تقريره. عرضٌ محض — لا كتابة.
    if (debt != null) {
      final originId =
          '${jsOr(debt['recordId'], jsOr(debt['prostheticId'], ''))}';
      if (originId.isNotEmpty && originId != '${rec['id']}') {
        final repos = ref.read(reposProvider);
        final origin =
            repos.records.getById(originId) ??
            repos.prosthetics.getById(originId);
        final or = origin?['report'];
        if (or is List && or.isNotEmpty) {
          return (asList(or), asMap(origin!['reportMeta']));
        }
        if (or is Map && asList(or['entries']).isNotEmpty) {
          return (
            asList(or['entries']),
            asMap(jsOr(or['meta'], origin!['reportMeta'])),
          );
        }
      }
    }
    return (const [], const {});
  }

  /// مفاتيح أسنان صف للعرض المضغوط.
  /// قائمة الأسنان المهيكلة (رباعي + رقم + وسم لبني) — teethList حرفياً
  /// بلا تكرار. م100/7: العلم p يقرأ وسم `d:'P'` (غيابه = دائم، فالصفوف
  /// القديمة تمرّ كما كانت)، وسنّا الدائم واللبني بنفس الموضع لا يندمجان.
  List<({String q, int n, bool p})> _teethStructured(JMap rec) {
    final (report, _) = _resolveTeeth(rec);
    final seen = <String>{};
    final out = <({String q, int n, bool p})>[];
    for (final e in report) {
      for (final t in activeTeeth(e['teeth'])) {
        final q = '${jsOr(t['q'], 'UR')}';
        final n = jsNumOr0(t['n']).toInt();
        final p = '${t['d'] ?? ''}' == 'P';
        if (seen.add('$q:$n${p ? ':P' : ''}')) out.add((q: q, n: n, p: p));
      }
    }
    return out;
  }

  /// محرر أسنان سجل — openTeethSelector/onTeethConfirm: يحفظ على الصف
  /// (سجل أو تركيبة) وعلى الدين المرتبط (المصدر الوحيد لحقيقة المعالجة)،
  /// تعديل إداري: يختم upsertLocal الساعة والقذارة دون أي حقل نشاط.
  Future<void> _openTeethSelector(JMap rec) async {
    // م127 — تعديل الأسنان المعالجة ضمن صلاحية تعديل السجلات.
    if (!gateStaff(context, 'records.edit')) return;
    final (report, meta) = _resolveTeeth(rec);
    final result = await showToothReportDialog(
      context,
      entries: report,
      meta: meta,
      teethOnly: true,
      patientName: name,
      notation: ref.read(notationSystemProvider),
    );
    if (result == null) return;
    final repos = ref.read(reposProvider);
    final ts = jsIsoNow();
    // م65 — قيد سجل التعديلات لتغيير الأسنان (توأم _saveTeethToRecord):
    // «تحديد الأسنان: N سن ← M سن».
    final oldCount = teethKeysOf(report).length;
    final newCount = teethKeysOf(result.entries).length;
    // م358 — 🔴 الشكلُ القانونيُّ للتقرير `{entries, meta}` (كما يكتبه
    // record_saver ويصفه واصفُ الدمج `records.report`). كان يُكتب هنا
    // **مصفوفةً عارية** فيعبر الدمجُ الحقليُّ (واصفُ كائن على غير كائن) ويسقط
    // التقريرُ بعد أوّل دورة مزامنة — «تظهر ثانيتَين ثم تختفي» (بلاغ المالك).
    final canonical = <String, Object?>{
      'entries': result.entries,
      'meta': result.meta,
    };
    final patch = {
      'report': canonical,
      'reportMeta': result.meta,
      'updated_at': ts,
      '_edited': true,
      '_audit': appendAudit(
        rec,
        {'report': 'changed'},
        valueOverrides: {'report': (old: '$oldCount سن', new_: '$newCount سن')},
      ),
    };
    // _saveTeethToRecord — سجل أولاً ثم تركيبة.
    final r = repos.records.getById('${rec['id']}');
    if (r != null) {
      // v31 — كتابة مطابقة للنيّة: تُطبَّق حقول التعديل فقط.
      repos.records.upsertLocal({...r, ...patch}, base: r);
    } else {
      final p = repos.prosthetics.getById('${rec['id']}');
      if (p != null) {
        repos.prosthetics.upsertLocal({...p, ...patch}, base: p);
      }
    }
    // _writeTeethToDebt — نسخة واحدة على الدين المرتبط.
    final debt = _linkedDebtOf(rec);
    if (debt != null) {
      repos.debts.upsertLocal({
        ...debt,
        'report': canonical,
        'reportMeta': result.meta,
      }, base: debt);
      // م103 — وإن كان الصفُّ المحرَّر بطاقةَ «دفعة» ظاهرة، فالحقيقة
      // الكاملة محفوظة أيضاً على صف أصل الدين المخفي (isDebt/تركيبة
      // دَينية): ننسخ التقرير إليه كذلك فلا تتباعد النسخ الثلاث أبداً
      // (تباعدٌ رُصد فعلاً على الخادم قبل هذا الإصلاح).
      final originId =
          '${jsOr(debt['recordId'], jsOr(debt['prostheticId'], ''))}';
      if (originId.isNotEmpty && originId != '${rec['id']}') {
        final or0 = repos.records.getById(originId);
        if (or0 != null) {
          repos.records.upsertLocal({
            ...or0,
            'report': canonical,
            'reportMeta': result.meta,
            'updated_at': ts,
          }, base: or0);
        } else {
          final op0 = repos.prosthetics.getById(originId);
          if (op0 != null) {
            repos.prosthetics.upsertLocal({
              ...op0,
              'report': canonical,
              'reportMeta': result.meta,
              'updated_at': ts,
            }, base: op0);
          }
        }
      }
    }
    setState(() {});
  }

  // v50 — «طباعة تقرير الأسنان» حُذفت نهائياً من قائمة ⋮ بطلب المالك
  // (الدالة وخيار القائمة والاستيراد أُزيلوا؛ بانية التقرير نفسها باقية
  // في مكتبة الطباعة).

  /// م43/v55 — بطاقة الدين داخل الملف بنمط v54 المطوي: العنوان الرئيسي
  /// **اسم المعالجة** (لا اسم المريض — نحن في ملفه أصلاً)، «المتبقي»
  /// الأحمر وزر «دفعة» حاضران دائماً بالرأس، شريط تقدم رفيع دائم،
  /// والتفاصيل (الثلاثي والشريط العريض وسجل الدفعات) بنقرة الرأس.
  Widget _debtCard(JMap d) {
    final id = '${d['id']}';
    final isPaid = d['status'] == 'paid';
    final total = jsNumOr0(jsOr(d['totalAmount'], d['total']));
    final paid = jsNumOr0(d['paidAmount']);
    final remaining = jsNumOr0(d['remaining']);
    final pct = total > 0 ? ((paid / total) * 100).clamp(0, 100).round() : 0;
    final isPros = d['type'] == 'prosthetic';
    final n = formatNumber;
    final expanded = expandedProfDebts.contains(id);

    Widget cell(String label, num v, Color color) => Column(
      children: [
        Text(
          label,
          style: TextStyle(fontSize: 10.5, color: GlassColors.of(context).mut2),
        ),
        const SizedBox(height: 2),
        Text(
          n(v),
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w800,
            color: color,
          ),
        ),
      ],
    );

    return Container(
      key: Key('debt-card-$id'),
      decoration: BoxDecoration(
        color: GlassColors.of(context).surface,
        borderRadius: BorderRadius.circular(16),
        // حد ملون بالحالة — rgba(45,212,160,.5) / rgba(255,68,85,.5).
        border: Border.all(
          color: isPaid
              ? const Color.fromRGBO(45, 212, 160, .5)
              : const Color.fromRGBO(255, 68, 85, .5),
        ),
        boxShadow: [
          BoxShadow(
            color: (GlassColors.active(context)
                ? GlassColors.of(context).brand900.withValues(alpha: .06)
                : const Color.fromRGBO(10, 48, 36, .06)),
            blurRadius: 8,
            offset: Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // ── الرأس المطوي — نقرة تفتح/تطوي ──
          InkWell(
            key: Key('pd-head-$id'),
            borderRadius: BorderRadius.circular(16),
            onTap: () => setState(
              () => expanded
                  ? expandedProfDebts.remove(id)
                  : expandedProfDebts.add(id),
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 8, 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: 6,
                          runSpacing: 3,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            // العنوان الرئيسي: اسم المعالجة.
                            Text(
                              '${jsOr(d['service'], 'دين')}',
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w900,
                                color: (GlassColors.active(context)
                                    ? GlassColors.of(context).gold
                                    : const Color(0xFFC9A24B)),
                              ),
                            ),
                            _statusChip(isPaid, remaining, total, paid),
                            if (isPros)
                              _miniBadge(
                                'تركيبات',
                                (GlassColors.active(context)
                                    ? GlassColors.of(context).brandIcon
                                    : const Color(0xFF1B5E47)),
                                const Color.fromRGBO(27, 94, 71, .1),
                                const Color.fromRGBO(27, 94, 71, .25),
                              ),
                          ],
                        ),
                        const SizedBox(height: 3),
                        Text(
                          '${d['date'] ?? ''}',
                          style: TextStyle(
                            fontSize: 10.5,
                            color: GlassColors.of(context).mut2,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 6),
                  // المتبقي — أبرز رقم بالبطاقة.
                  Column(
                    children: [
                      Text(
                        'المتبقي',
                        style: TextStyle(
                          fontSize: 9.5,
                          color: GlassColors.of(context).mut2,
                        ),
                      ),
                      Text(
                        n(remaining),
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w900,
                          color: (GlassColors.active(context)
                              ? GlassColors.of(context).red
                              : const Color(0xFFDC2626)),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(width: 8),
                  // زر الدفعة السريع — حاضر دائماً بلا توسيع.
                  if (!isPaid)
                    Container(
                      height: 30,
                      decoration: BoxDecoration(
                        gradient: GlassColors.of(context).brandGradient,
                        borderRadius: BorderRadius.circular(50),
                      ),
                      child: Material(
                        color: Colors.transparent,
                        child: InkWell(
                          key: Key('pay-$id'),
                          borderRadius: BorderRadius.circular(50),
                          onTap: () => _payInstallment(d),
                          child: const Padding(
                            padding: EdgeInsets.symmetric(horizontal: 10),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.add_circle_outline_rounded,
                                  size: 13,
                                  color: Colors.white,
                                ),
                                SizedBox(width: 4),
                                Text(
                                  'دفعة',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w800,
                                    color: Colors.white,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  AnimatedRotation(
                    turns: expanded ? .5 : 0,
                    duration: const Duration(milliseconds: 200),
                    child: Icon(
                      Icons.keyboard_arrow_down_rounded,
                      size: 20,
                      color: GlassColors.of(context).mut,
                    ),
                  ),
                  // كبب الخيارات (نفس أفعاله).
                  SizedBox(
                    width: 28,
                    height: 28,
                    child: PopupMenuButton<String>(
                      key: Key('debt-kebab-$id'),
                      tooltip: 'خيارات',
                      padding: EdgeInsets.zero,
                      icon: Icon(
                        Icons.more_vert_rounded,
                        size: 17,
                        color: GlassColors.of(context).mut2,
                      ),
                      onSelected: (v) {
                        switch (v) {
                          case 'pay':
                            _payInstallment(d);
                          case 'payments':
                            _showDebtPayments(d);
                        }
                      },
                      itemBuilder: (context) => [
                        if (!isPaid)
                          const PopupMenuItem(
                            value: 'pay',
                            child: Text(
                              'تسجيل دفعة',
                              style: TextStyle(fontSize: 12.5),
                            ),
                          ),
                        const PopupMenuItem(
                          value: 'payments',
                          child: Text(
                            'سجل الدفعات',
                            style: TextStyle(fontSize: 12.5),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          // ── شريط تقدم رفيع دائم — النسبة تُقرأ وهي مطوية ──
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 2, 12, 10),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: LinearProgressIndicator(
                key: Key('debt-progress-$id'),
                value: pct / 100,
                minHeight: 4,
                backgroundColor: const Color.fromRGBO(15, 42, 32, .08),
                color: isPaid
                    ? (GlassColors.active(context)
                          ? GlassColors.of(context).green
                          : const Color(0xFF1E7A52))
                    : (GlassColors.active(context)
                          ? GlassColors.of(context).gold
                          : const Color(0xFFC9A24B)),
              ),
            ),
          ),

          // ── التفاصيل الموسعة (بنقرة الرأس) ──
          if (expanded)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // شبكة المبالغ الثلاثية.
                  Row(
                    children: [
                      Expanded(
                        child: cell(
                          'الإجمالي',
                          total,
                          (GlassColors.active(context)
                              ? GlassColors.of(context).orange
                              : const Color(0xFFB45309)),
                        ),
                      ),
                      Expanded(
                        child: cell(
                          'المدفوع',
                          paid,
                          (GlassColors.active(context)
                              ? GlassColors.of(context).green
                              : (BrandColors.darkMode
                                    ? const Color(0xFF34D399)
                                    : const Color(0xFF065F46))),
                        ),
                      ),
                      Expanded(
                        child: cell(
                          'المتبقي',
                          remaining,
                          (GlassColors.active(context)
                              ? GlassColors.of(context).red
                              : const Color(0xFFDC2626)),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),

                  // شريط التقدم العريض + «X% مسدد».
                  ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: LinearProgressIndicator(
                      value: pct / 100,
                      minHeight: 8,
                      backgroundColor: const Color.fromRGBO(15, 42, 32, .08),
                      color: isPaid
                          ? (GlassColors.active(context)
                                ? GlassColors.of(context).green
                                : const Color(0xFF1E7A52))
                          : (GlassColors.active(context)
                                ? GlassColors.of(context).gold
                                : const Color(0xFFC9A24B)),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Center(
                    child: Text(
                      '$pct% مسدد',
                      style: TextStyle(
                        fontSize: 10.5,
                        color: GlassColors.of(context).mut2,
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),

                  // سجل الدفعات.
                  _goldOutlineBtn(
                    key: Key('debt-payments-$id'),
                    label: isPaid ? 'عرض سجل الدفعات' : 'الدفعات',
                    icon: Icons.receipt_long_rounded,
                    expand: true,
                    onTap: () => _showDebtPayments(d),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _statusChip(bool isPaid, num remaining, num total, num paid) {
    final partial = !isPaid && paid > 0;
    final (bg, fg, border, label) = isPaid
        ? (
            const Color.fromRGBO(45, 212, 160, .12),
            (GlassColors.active(context)
                ? GlassColors.of(context).green
                : const Color(0xFF1E7A52)),
            const Color.fromRGBO(45, 212, 160, .28),
            'مسدد',
          )
        : partial
        ? (
            const Color.fromRGBO(255, 149, 0, .12),
            (GlassColors.active(context)
                ? GlassColors.of(context).orange
                : const Color(0xFFB8860B)),
            const Color.fromRGBO(255, 149, 0, .28),
            'جزئي',
          )
        : (
            const Color.fromRGBO(255, 68, 85, .12),
            (GlassColors.active(context)
                ? GlassColors.of(context).red
                : const Color(0xFFC0392B)),
            const Color.fromRGBO(255, 68, 85, .28),
            'غير مسدد',
          );
    return _miniBadge(label, fg, bg, border);
  }

  Widget _miniBadge(String label, Color fg, Color bg, Color border) =>
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: border),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            color: fg,
          ),
        ),
      );

  // v55 — _gradientBtn أُزيلت: زر «دفعة» المدمج في رأس البطاقة حل محل
  // زر «تسجيل دفعة» العريض.

  Widget _goldOutlineBtn({
    required Key key,
    required String label,
    required IconData icon,
    required VoidCallback onTap,
    bool expand = false,
  }) {
    final btn = Material(
      color: const Color.fromRGBO(201, 162, 75, .08),
      borderRadius: BorderRadius.circular(50),
      child: InkWell(
        key: key,
        onTap: onTap,
        borderRadius: BorderRadius.circular(50),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(50),
            border: Border.all(color: const Color.fromRGBO(201, 162, 75, .3)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 13,
                color: (GlassColors.active(context)
                    ? GlassColors.of(context).goldDark
                    : const Color(0xFF9C7A2E)),
              ),
              const SizedBox(width: 5),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: (GlassColors.active(context)
                      ? GlassColors.of(context).goldDark
                      : const Color(0xFF9C7A2E)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    return expand ? SizedBox(width: double.infinity, child: btn) : btn;
  }

  /// سجل دفعات الدين — ورقة بأقساطه مرتبة كالأصل.
  /// v34 — سجل الدفعات **الموحّد** (نفس نافذة قسم الديون بالمالية
  /// حرفياً): معلومات الدين + شريط التقدم + دفعات مرقمة + إلغاء دفعة
  /// بنقرتين — كانت النسخة القديمة ورقة عرض فقط بلا حذف.
  void _showDebtPayments(JMap d) async {
    await showDebtPaymentsDialog(
      context,
      ref,
      d,
      onChanged: () {
        bumpDataRevision(ref); // م-إصلاح — نبض موحّد لكل الشاشات.
        if (mounted) setState(() {});
      },
    );
    if (mounted) setState(() {});
  }

  /// سداد قسط — عبر إجراء confirmInst الموحّد (يحدّث الدين **وينشئ سجل
  /// الدفعة المرتبط** الذي تتغذى عليه الخزينة والأرشيف — إصلاح جولة الترميم).
  /// v33 — نافذة تسجيل الدفعة **الموحّدة** (نفس نافذة قسم الديون
  /// بالمالية حرفياً): التاريخ + طريقة الدفع من إعدادات الحساب + معاينة
  /// التقسيم — كانت النسخة القديمة حقل مبلغ فقط وتثبّت «كاش» بالكود.
  void _payInstallment(JMap debt) async {
    // م119 — تسجيل دفعات الديون صلاحية مستقلة.
    if (!gateStaff(context, 'debts.pay')) return;
    final outcome = await showInstallmentDialog(context, ref, debt);
    if (outcome == null || !mounted) return;
    setState(() {});
    if (mounted) {
      showAppToast(
        context,
        outcome.isFull ? 'تم سداد الدين بالكامل!' : 'تم تسجيل الدفعة',
      );
    }
  }

  /// زر واتساب — sendWaTemplate: قوالب الإعدادات بملء {name}/{center}
  /// وإلا فتح المحادثة مباشرة (url_launcher).
  Future<void> _openWhatsApp() async {
    // م-عزل الهوية — الهاتف من مُحلّل الهوية المفتوحة (_knownPhone) لا من
    // patients.getById(name): بعد فصل صف المريض بالمعرّف الهاتفي صار
    // getById(name) يعيد null للتوائم فيتعطّل واتساب. _knownPhone يتبع
    // الهوية المعروضة (كبقية مسارات الهاتف في الملف).
    final phone = _knownPhone().replaceAll(RegExp(r'[^0-9]'), '');
    if (phone.isEmpty) {
      showAppToast(context, 'لا رقم هاتف لهذا المريض');
      return;
    }
    final cfg = ref.read(appConfigProvider);
    final templates = [
      for (final t in (cfg['waTemplates'] as List? ?? const []))
        if (t is Map && (jsTruthy(t['lbl']) || jsTruthy(t['msg'])))
          Map<String, Object?>.from(t),
    ];
    String fill(Object? msg) => '${msg ?? ''}'
        .replaceAll('{name}', name)
        .replaceAll('{center}', '${cfg['centerName'] ?? ''}')
        .replaceAll('{clinic}', '')
        .replaceAll('{time}', '');
    String? text;
    if (templates.isNotEmpty) {
      final chosen = await showDialog<JMap>(
        context: context,
        builder: (context) => SimpleDialog(
          title: const Text('قالب الرسالة'),
          children: [
            for (final t in templates)
              SimpleDialogOption(
                key: Key('wa-tpl-${t['lbl']}'),
                onPressed: () => Navigator.pop(context, t),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${t['lbl'] ?? ''}',
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                      ),
                    ),
                    Text(
                      fill(t['msg']),
                      style: TextStyle(
                        fontSize: 11,
                        color: GlassColors.of(context).mut,
                      ),
                    ),
                  ],
                ),
              ),
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, {'msg': ''}),
              child: const Text(
                'بلا قالب — فتح المحادثة فقط',
                style: TextStyle(fontSize: 12),
              ),
            ),
          ],
        ),
      );
      if (chosen == null) return;
      text = fill(chosen['msg']);
    }
    final url = (text != null && text.isNotEmpty)
        ? 'https://wa.me/$phone?text=${Uri.encodeComponent(text)}'
        : 'https://wa.me/$phone';
    try {
      await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
    } catch (_) {
      if (mounted) {
        showAppToast(context, 'تعذّر فتح واتساب');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final cfg = ref.watch(appConfigProvider); // مُراقب — يعيد البناء نظيفاً
    ref.watch(patientsRevProvider);
    // م470 — النبضتان اللتان كان moneyTablesProvider يراقبهما نيابةً عنّا:
    // تُراقَبان مباشرةً فيبقى سلوكُ إعادة البناء كما كان حرفياً.
    ref.watch(financeRevProvider);
    ref.watch(apptRevProvider);
    // م453 — حجز الدور يكتب في queue_patients لا appointments.
    ref.watch(queueRevProvider);
    final repos = ref.watch(reposProvider);
    final membership = ref.watch(membershipProvider);
    if (membership.locked ||
        (membership.membership?.isClinicScoped == true &&
            (!ref.watch(
                  clinicSectionAllowedProvider(ClinicSection.patientsRecords),
                ) ||
                !membership.membership!.clinics.contains(clinic)))) {
      return const Scaffold(
        body: SafeArea(child: Center(child: BackButton())),
      );
    }
    final financeAllowed =
        membership.membership?.isClinicScoped != true ||
        ref.watch(clinicSectionAllowedProvider(ClinicSection.finance));
    _refreshHistoryOwnership(repos);
    _refreshVisitPageIfStale(repos);
    // ══════════════════════════════════════════════════════════════
    //  م390 — 🔴 **صفُّ المريض يُقرأ بهويّته لا باسمه وحدَه**
    // ══════════════════════════════════════════════════════════════
    //
    //  بلاغُ المالك المقيس: ملفّان جديدان **لا يُظهران سطرَ رقم الملفّ
    //  إطلاقاً** — لا الرقمَ ولا «منح رقم ملف». والقياسُ على الخادم أظهر
    //  أنّ للملفَّين رقمَين فعلاً؛ الشاشةُ هي التي لا تراهما.
    //
    //  الجذر: مع تشغيل هويّة الهاتف يصير مفتاحُ صفِّ المريض
    //  `p:<هاتف>:<اسم>`، و`getById(name)` يعيد `null` ⇒ `patient == null`
    //  ⇒ `_fileCodeLine` تُعيد فراغاً. وهو **الفخُّ نفسُه** الموثَّقُ سلفاً
    //  في مسار واتساب أعلاه («getById(name) يعيد null للتوائم») — وُثّق
    //  هناك ولم يُعمَّم، فعاد في ميزةٍ جديدة.
    final patient = _patientRow(repos);
    // On a registered profile the first frame needs just the registry row.
    // Never materialize histories, calculate totals or show placeholder zeros.
    final opening = _initialVisitPending && _profileSession != null;
    final exact =
        widget.patientId.trim().isNotEmpty && clinic.trim().isNotEmpty;
    PatientReadScope? headerScope;
    if (exact && _profileSession != null && !opening) {
      try {
        headerScope = _patientProfileReadScope(repos);
      } on StateError {
        // The route is being retired. Never reuse the previous owner's header.
      }
    }
    final cache = _cache();
    final localHeader = headerScope != null
        ? cache.exactHeader ??= repos.patientReads.readExactHeader(headerScope)
        : null;
    final compact = exact && (!summaryOpen || headerScope == null);
    final records = opening || compact ? const <JMap>[] : _records;
    final pros = opening || compact ? const <JMap>[] : _pros;
    final debts =
        opening ||
            !financeAllowed ||
            (exact && headerScope == null) ||
            (compact && activeSection != 'debts')
        ? const <JMap>[]
        : _debts;
    // v55 — المسددة تختفي تلقائياً من قسم الدين وعدّاده (تبقى صفوفها
    // في القاعدة تاريخاً صامتاً فلا تختل الإجماليات ولا سجل الدفعات).
    final activeDebts = [
      for (final d in debts)
        if (d['status'] != 'paid') d,
    ];
    final openingTarget = (
      widget.patientId,
      clinic,
      ref.read(accountEpochProvider),
      repos,
    );
    bool canWritePlan(ProfileSettingsIdentity? selected) {
      if (!mounted ||
          selected == null ||
          openingTarget !=
              (
                widget.patientId,
                clinic,
                ref.read(accountEpochProvider),
                ref.read(reposProvider),
              )) {
        return false;
      }
      final current = _planAddress();
      return current.name == selected.name &&
          current.phone == selected.phone &&
          current.exactOnly == selected.exactOnly;
    }

    final planAddress =
        (activeSection == 'plan' || summaryOpen) &&
            (!exact || headerScope != null)
        ? _planAddress()
        : null;
    final stages = planAddress == null
        ? const <JMap>[]
        : _stagesFrom(cfg, planAddress);
    final cur = ref.watch(currencyProvider);
    final n = formatNumber;

    // التجميعة المعزولة بالعيادة — patientForClinic (نفس رياضيات الخريطة).
    // م-عزل الهوية — تُمرَّر الهوية الفعلية الآن فتُرشَّح الصفوف المجمَّعة
    // بها: ترويسةُ الإجمالي/المدفوع/الديون/الزيارات تطابق صفوف الهوية
    // (_records/_pros/_debts) نفسها — إصلاح لقطة المالك 0/0/0.
    //
    // م438 — 🔴 **التجميع باسم الصفّ المستخلص بالمعرّف لا بوسيط الاسم
    // الخام** (بلاغ المالك: الإجمالي 0 من دفتر اليوم). الجذر المقيس:
    // patientForClinic تطابق r['name'] المخزّن بالاسم الممرَّر **حرفياً**
    // (trim فقط). فحين يحمل المعرّفُ الدقيق الاسمَ المطبَّع (n:X) بينما
    // يبقى patientName الوسيطُ خاماً («إدريس» مقابل «ادريس» المخزّنة)،
    // تفشل المطابقةُ فيسقط التجميعُ إلى PatientAgg(name) الفارغة = 0/0/0.
    // فنقرأ باسم الصفّ الذي أقرّته _patientRow (storedName) حين يكون
    // المعرّف دقيقاً — وهو الاسم الذي كُتبت به الصفوف فعلاً.
    final idNow = opening ? '' : _identityNow();
    final exactPatientId = widget.patientId.trim();
    // اسمُ القراءة: المخزّن حين أقرّه المعرّف (م438)، وإلا الوسيط كما كان.
    final readName = exactPatientId.isNotEmpty && patient != null
        ? '${patient['name'] ?? name}'
        : name;
    // م438/ب — الملخص والبطاقات يستعملان **نفس الصفوف التي ستُعرض**، لا
    // مساراً ثانياً يعيد فلترة moneyTables بمساواة raw patient_id الحرفية.
    // كانت الزيارات تظهر عبر getByExactPatientId المتسامح (م429)، بينما
    // الملخص يصفّر لأن raw alias لا يساوي registry id. توحيد المصدر يلغي
    // افتراق «زيارتان ظاهرتان / إجمالي صفر» بنيوياً.
    //
    // م470 — ومسارُ legacy (بلا معرّف) كان يمرّر الجداولَ **كاملةً**؛ صار
    // [profileAggTables]: مرشّحو الاسم المقصوص + إغلاقُ آبائهم — كلُّ ما
    // يراه patientForClinic وtreatmentCards منها، بلا صفٍّ واحدٍ زائد الأثر.
    final legacy = !opening && exactPatientId.isEmpty ? _cache().aggTables(readName) : null;
    final scopedRecords = legacy?.records ?? records;
    final scopedPros = legacy?.prosthetics ?? pros;
    final scopedDebts = legacy?.debts ?? debts;
    // م235 — قيمةُ التحاليل تُحسب مرةً واحدةً لكلِّ بناء (لا خاصّةً تُنادى
    // في أربعة مواضعَ، وهو درسُ م234 مباشرةً).
    final cents = localHeader?.dirty == false ? _pages?.totals : null;
    final partialTotals =
        _pages != null &&
        cents == null &&
        (_pages!.section('visits').more || _pages!.section('debts').more);
    final anal = opening || compact || cents != null
        ? 0
        : (cache.analyses ??= _analysesTotal);
    final agg = opening
        ? PatientAgg(readName)
        : compact
        ? (PatientAgg(readName)
            ..grossTotal =
                ((cents?['gross'] as int?) ?? localHeader?.gross ?? 0) / 100
            ..total = ((cents?['paid'] as int?) ?? localHeader?.paid ?? 0) / 100
            ..debtRemaining =
                ((cents?['remaining'] as int?) ?? localHeader?.remaining ?? 0) /
                100)
        : cache.summary ??=
        patientForClinic(
          readName,
          clinic,
          records: scopedRecords,
          prosthetics: scopedPros,
          debts: scopedDebts,
          identity: idNow,
        ) ??
        PatientAgg(readName);
    if (summaryOpen && cents != null) {
      agg.grossTotal = (cents['gross'] as int) / 100;
      agg.total = (cents['paid'] as int) / 100;
      agg.debtRemaining = (cents['remaining'] as int) / 100;
    }
    final cards = !summaryOpen ? const <TreatmentCardGroup>[] :
        cache.treatment ??= treatmentCards(
      patient: agg,
      patientName: name,
      clinic: clinic,
      prosthetics: scopedPros,
      debts: scopedDebts,
      identity: idNow,
      idx: _identityIdx(), // م181 — الوراثة عبر الروابط
    );
    final tpDone = stages.where((st) => st['done'] == true).length;

    // Keep the established full local count for the legacy header, but do not
    // construct a full visit list. Display rows come only from the page session.
    final remoteVisits=_pages?.section('visits');
    final visibleVisitCount = opening ? 0 : localHeader!=null
        ? math.max(localHeader.count,remoteVisits?.count??0) : cache.visitCount ??=
        records
            .where((r) => !jsTruthy(r['isDebt']) && !jsTruthy(r['isAnalysis']))
            .length +
        pros
            .where((p) => !jsTruthy(p['isDebt']) && !jsTruthy(p['isAnalysis']))
            .length;
    final visitPageSession = _visitPageSession;
    final loadedVisits = activeSection == 'visits'
        ? visitPageSession?.items ?? const <JMap>[]
        : const <JMap>[];
    final awaitingRemoteVisits =
        (_profileSession?.isHistoryLoading == true ||
            remoteVisits?.busy == true) &&
        visibleVisitCount == 0 &&
        visitPageSession != null &&
        loadedVisits.isEmpty &&
        visitPageSession.pageError == null;

    final headerPhone = () {
      // أول هاتف من قيود المريض (patientPhone حرفياً) ثم صف المرضى.
      for (final e in agg.entries) {
        if (jsTruthy(e['phone'])) return '${e['phone']}';
      }
      return '${patient?['phone'] ?? ''}' == 'null'
          ? ''
          : '${patient?['phone'] ?? ''}';
    }();
    // المعلومات الطبية تُقرأ بنفس مفتاح العزل المستعمل في محررها؛ لا حساب
    // جديد للعمر ولا كشفٌ لبياناته خارج ما خزّنه المحرر.
    final medical =
        opening ||
            (exact && headerScope == null) ||
            !staffAllowed('patients.medical')
        ? null
        : _medical(cfg);
    final headerAge = medical is Map ? '${medical['age'] ?? ''}'.trim() : '';

    return _profileSystemOverlay(
      context,
      Scaffold(
        // م44 — الشريط الشفاف: شريحة علوية بتدرج الهوية بارتفاع شريط
        // النظام (أيقونات بيضاء على أخضر — لا فاتح على فاتح).
        body: Column(
          children: [
            Container(
              key: const Key('pp-statusbar-cap'),
              height: MediaQuery.paddingOf(context).top,
              decoration: BoxDecoration(
                color: GlassColors.active(context)
                    ? null
                    : GlassColors.of(context).paper,
                gradient: GlassColors.active(context)
                    ? GlassColors.of(context).brandGradient
                    : null,
              ),
            ),
            Expanded(
              child: SafeArea(
                top: false,
                child: CustomScrollView(
                  controller: _profileScroll,
                  // v48 — هوامش جانبية مقلصة (14←9) كي تتسع بطاقة السجل إلى
                  // ~95% من عرض الشاشة (طلب المالك) مع بقاء الأقسام كلها
                  // محاذاةً للحواف نفسها — تناسق عام.
                  slivers: [
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(9, 8, 9, 0),
                      sliver: SliverList(
                        delegate: SliverChildListDelegate([
                          // م-عزل — شريطُ «تابع لعيادة أخرى» (يُبنى من العضوية الحيّة).
                          if (isPatientReadOnlyForMember(
                            patient,
                            ref.watch(membershipProvider).membership,
                          ))
                            const SharedPatientBanner(),
                          if (activeSection == 'visits' &&
                              visitPageSession == null && !_awaitingVisitPage)
                            const Padding(
                              padding: EdgeInsets.only(bottom: 8),
                              child: Text(
                                'الزيارات والطباعة غير متاحتين لغياب نطاق مريض موثوق. '
                                'سجّل الدخول للحساب الصحيح، ثم افتح المريض من قائمة المرضى '
                                'واختر الملف المسجّل الصحيح؛ أعد المحاولة بعد استعادة الصلاحية.',
                                key: Key('pp-profile-identity-unavailable'),
                              ),
                            ),
                          // م405 — العنوانان طرفان متكافئان بين زري التحكم:
                          // الاسم يبدأ من اليمين (اتجاه الملف RTL) والعيادة من اليسار.
                          // لا نسمح للعيادة أن تنافس الاسم بقياسها الطبيعي؛ لكلٍّ منهما
                          // حيزٌ مرنٌ معلوم. وعندما لا تكفي الحدود الدنيا، نبدّل إلى
                          // تكديس واضح بدلاً من قصّ اسم عيادة أو إظهار ellipsis.
                          LayoutBuilder(
                            builder: (context, constraints) {
                              final scale =
                                  MediaQuery.textScalerOf(context).scale(14) /
                                  14;
                              const controlsAndGaps = 98.0;
                              final minimumTitleWidth = 102.0 * scale;
                              final inlineTitles =
                                  constraints.maxWidth >=
                                  controlsAndGaps + (minimumTitleWidth * 2);
                              final colors = GlassColors.of(context);

                              final patientName = Text(
                                name,
                                key: const Key('pp-header-name'),
                                maxLines: null,
                                overflow: TextOverflow.clip,
                                softWrap: true,
                                textAlign: TextAlign.right,
                                style: TextStyle(
                                  fontSize: 21,
                                  fontWeight: FontWeight.w900,
                                  color: colors.brandText,
                                ),
                              );
                              // مهم: لا ellipsis لاسم العيادة. الارتفاع حرٌّ داخل
                              // ListView، لذا يبقى الاسم الطويل كاملاً وقابلاً للقراءة.
                              final clinicName = Text(
                                clinic.isEmpty ? '—' : clinic,
                                key: const Key('pp-header-clinic'),
                                maxLines: null,
                                overflow: TextOverflow.clip,
                                softWrap: true,
                                textAlign: TextAlign.left,
                                textWidthBasis: TextWidthBasis.parent,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  color: colors.mut,
                                ),
                              );

                              if (inlineTitles) {
                                return Container(
                                  key: const Key('pp-header-controls'),
                                  constraints: const BoxConstraints(
                                    minHeight: 54,
                                  ),
                                  child: Row(
                                    // نثبّت ترتيب مناطق الهيدر، حتى لو وصلته شاشة
                                    // مضيفة باتجاه افتراضي مختلف.
                                    textDirection: TextDirection.rtl,
                                    crossAxisAlignment:
                                        CrossAxisAlignment.center,
                                    children: [
                                      _headerControl(
                                        key: const Key('pp-back'),
                                        icon: Icons.arrow_back_rounded,
                                        tooltip: 'رجوع',
                                        onTap: () =>
                                            Navigator.of(context).maybePop(),
                                      ),
                                      const SizedBox(width: 6),
                                      Expanded(
                                        child: Align(
                                          alignment:
                                              AlignmentDirectional.centerStart,
                                          child: patientName,
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      Expanded(
                                        child: Align(
                                          alignment:
                                              AlignmentDirectional.centerEnd,
                                          child: clinicName,
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      _headerControl(
                                        key: const Key('pp-actions'),
                                        icon: Icons.more_vert_rounded,
                                        tooltip: 'الإجراءات',
                                        emphasized: true,
                                        onTap: _openActionsSheet,
                                      ),
                                    ],
                                  ),
                                );
                              }

                              // م405/هاتف مكبّر الخط: الأزرار تبقى على الطرفين،
                              // والعنوانان يتكدسان بكامل العرض بدلاً من فيضان Row.
                              return Container(
                                key: const Key('pp-header-controls'),
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    SizedBox(
                                      height: 42,
                                      child: Row(
                                        textDirection: TextDirection.rtl,
                                        children: [
                                          _headerControl(
                                            key: const Key('pp-back'),
                                            icon: Icons.arrow_back_rounded,
                                            tooltip: 'رجوع',
                                            onTap: () => Navigator.of(
                                              context,
                                            ).maybePop(),
                                          ),
                                          const Spacer(),
                                          _headerControl(
                                            key: const Key('pp-actions'),
                                            icon: Icons.more_vert_rounded,
                                            tooltip: 'الإجراءات',
                                            emphasized: true,
                                            onTap: _openActionsSheet,
                                          ),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(height: 8),
                                    Align(
                                      alignment:
                                          AlignmentDirectional.centerStart,
                                      child: patientName,
                                    ),
                                    const SizedBox(height: 4),
                                    Align(
                                      alignment: AlignmentDirectional.centerEnd,
                                      child: clinicName,
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
                          const SizedBox(height: 4),
                          Container(
                            key: const Key('pp-identity-card'),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                            decoration: BoxDecoration(
                              color: GlassColors.of(context).surface,
                              borderRadius: BorderRadius.circular(18),
                              border: Border.all(
                                color: GlassColors.of(context).line,
                              ),
                            ),
                            child: Builder(
                              builder: (context) {
                                final colors = GlassColors.of(context);
                                final phoneVisible = staffAllowed(
                                  'patients.phones',
                                );
                                // تبقى وسيلة الاتصال متاحة حتى حين تحجب الصلاحية الرقم.
                                final phoneValue =
                                    phoneVisible && headerPhone.isNotEmpty
                                    ? headerPhone
                                    : '—';
                                // م409 — شبكة هوية حقيقية 2×2: صفّان ثابتان وأربع
                                // خلايا متطابقة. داخل كل خلية سطر واحد فقط (التسمية
                                // ثم القيمة/الفعل)، فيبقى الرأس بلا مستوى بصري ثالث
                                // حتى عند عرض 360 وتكبير الخط.
                                const identityCellHeight = 46.0;
                                Widget fileCodeItem() => _profileInfoItem(
                                  key: const Key('pp-header-file-code'),
                                  label: 'رقم الملف',
                                  valueChildren: _fileCodeLine(patient),
                                );
                                Widget phoneItem() => _profileInfoItem(
                                  key: const Key('pp-header-phone'),
                                  label: 'رقم الهاتف',
                                  valueChildren: [
                                    Semantics(
                                      hint: 'اضغط مرتين لتعديل الهاتف',
                                      child: GestureDetector(
                                        key: const Key('pp-phone-edit-target'),
                                        behavior: HitTestBehavior.opaque,
                                        onDoubleTap: () =>
                                            _editPatientData(focusPhone: true),
                                        child: Text(
                                          // LRE/PDF يبقيان الرقم LTR داخل الحاوية RTL.
                                          '\u202A$phoneValue\u202C',
                                          maxLines: 1,
                                          overflow: TextOverflow.clip,
                                          softWrap: false,
                                          textDirection: TextDirection.ltr,
                                          style: TextStyle(
                                            fontSize: _identityValueFontSize,
                                            fontWeight:
                                                _identityValueFontWeight,
                                            color: colors.ink,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                  trailing: headerPhone.isEmpty
                                      ? null
                                      : IconButton(
                                          key: const Key('pp-call'),
                                          tooltip: 'اتصال',
                                          padding: EdgeInsets.zero,
                                          constraints:
                                              const BoxConstraints.tightFor(
                                                width: 36,
                                                height: 36,
                                              ),
                                          visualDensity: VisualDensity.compact,
                                          onPressed: () => launchUrl(
                                            Uri.parse(
                                              'tel:${headerPhone.replaceAll(RegExp(r'[^0-9+]'), '')}',
                                            ),
                                            mode:
                                                LaunchMode.externalApplication,
                                          ),
                                          icon: Icon(
                                            Icons.call_rounded,
                                            size: 19,
                                            color: colors.brandIcon,
                                          ),
                                        ),
                                );
                                Widget ageItem() => _profileInfoItem(
                                  key: const Key('pp-header-age'),
                                  label: 'العمر',
                                  valueChildren: [
                                    Semantics(
                                      hint: 'اضغط مرتين لفتح المعلومات الطبية',
                                      child: GestureDetector(
                                        key: const Key('pp-age-medical-target'),
                                        behavior: HitTestBehavior.opaque,
                                        onDoubleTap: _openMedical,
                                        child: Text(
                                          '\u202A${headerAge.isEmpty ? '—' : headerAge}\u202C',
                                          maxLines: 1,
                                          overflow: TextOverflow.clip,
                                          softWrap: false,
                                          textDirection: TextDirection.ltr,
                                          style: TextStyle(
                                            fontSize: _identityValueFontSize,
                                            fontWeight:
                                                _identityValueFontWeight,
                                            color: colors.ink,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                );
                                final medicalAction = SizedBox.expand(
                                  key: const Key('pp-header-medical'),
                                  child: staffAllowed('patients.medical')
                                      ? TextButton(
                                          key: const Key('pp-medical'),
                                          onPressed: _openMedical,
                                          style: TextButton.styleFrom(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 2,
                                              vertical: 3,
                                            ),
                                            minimumSize: Size.zero,
                                            tapTargetSize: MaterialTapTargetSize
                                                .shrinkWrap,
                                            foregroundColor: colors.brandIcon,
                                            backgroundColor: colors.brandIcon
                                                .withValues(alpha: .08),
                                            shape: RoundedRectangleBorder(
                                              borderRadius:
                                                  BorderRadius.circular(12),
                                              side: BorderSide(
                                                color: colors.brandIcon
                                                    .withValues(alpha: .18),
                                              ),
                                            ),
                                          ),
                                          // سطح الزر يملأ الخلية كلها، أما السطر
                                          // الداخلي فيصغّر كوحدة واحدة عند الحاجة.
                                          child: FittedBox(
                                            fit: BoxFit.scaleDown,
                                            alignment:
                                                AlignmentDirectional.center,
                                            child: Row(
                                              mainAxisSize: MainAxisSize.min,
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.center,
                                              children: [
                                                Text(
                                                  'طبي:',
                                                  maxLines: 1,
                                                  overflow: TextOverflow.clip,
                                                  softWrap: false,
                                                  style: TextStyle(
                                                    fontSize: 11,
                                                    fontWeight: FontWeight.w700,
                                                    color: colors.mut,
                                                  ),
                                                ),
                                                const SizedBox(width: 4),
                                                Icon(
                                                  Icons
                                                      .medical_information_rounded,
                                                  size: 17,
                                                ),
                                                const SizedBox(width: 3),
                                                Text(
                                                  'المعلومات الطبية',
                                                  maxLines: 1,
                                                  overflow: TextOverflow.clip,
                                                  softWrap: false,
                                                  // م476 — نصُّ الزر ورث brandIcon (3.99)
                                                  // فنثبّت حبراً متكيفاً صراحةً.
                                                  style: TextStyle(
                                                    fontSize:
                                                        _identityValueFontSize,
                                                    fontWeight:
                                                        _identityValueFontWeight,
                                                    color: GlassColors.of(
                                                      context,
                                                    ).ink,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        )
                                      // الصلاحية لا تتغير: يبقى مكان الخلية فقط كي لا
                                      // يختل الصف الثاني الثابت عند حجب الفعل.
                                      : const SizedBox.shrink(),
                                );

                                return Column(
                                  key: const Key('pp-identity-facts'),
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    Row(
                                      children: [
                                        Expanded(
                                          child: SizedBox(
                                            height: identityCellHeight,
                                            child: fileCodeItem(),
                                          ),
                                        ),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: SizedBox(
                                            height: identityCellHeight,
                                            child: phoneItem(),
                                          ),
                                        ),
                                      ],
                                    ),
                                    Row(
                                      children: [
                                        Expanded(
                                          child: SizedBox(
                                            height: identityCellHeight,
                                            child: ageItem(),
                                          ),
                                        ),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: SizedBox(
                                            height: identityCellHeight,
                                            child: medicalAction,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                );
                              },
                            ),
                          ),
                          const SizedBox(height: 8),
                          // ── بطاقة الملخص القابلة للطي (م65) — توفير مساحة: الشريط
                          // المضغوط يعرض الخلاصة بسطر واحد، واللمس يوسع للبطاقة الكاملة
                          // بترتيب PatientProfile.vue الحرفي. ──
                          if (!financeAllowed)
                            const SizedBox.shrink()
                          else if (opening || (awaitingRemoteVisits &&
                              records.isEmpty && pros.isEmpty && debts.isEmpty))
                            const SizedBox(
                              height: 54,
                              child: AppSkeleton(
                                variant: AppSkeletonVariant.tableRow,
                                itemCount: 1,
                              ),
                            )
                          else
                          Card(
                            clipBehavior: Clip.antiAlias,
                            child: Column(
                              children: [
                                if (partialTotals && financeAllowed)
                                  const Padding(
                                    padding: EdgeInsets.only(top: 5),
                                    child: Text('إجمالي البيانات المتاحة',
                                      style:TextStyle(fontSize:11)),
                                  ),
                                InkWell(
                                  key: const Key('pp-summary-toggle'),
                                  onTap: () => setState(
                                    () => summaryOpen = !summaryOpen,
                                  ),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 10,
                                    ),
                                    child: Row(
                                      children: [
                                        Expanded(
                                          child: summaryOpen
                                              ? Text(
                                                  'الملخص المالي',
                                                  style: TextStyle(
                                                    fontSize: 11.5,
                                                    fontWeight: FontWeight.w800,
                                                    color: GlassColors.of(
                                                      context,
                                                    ).mut,
                                                  ),
                                                )
                                              // م202 — المضغوط على الكمبيوتر:
                                              // `FittedBox` كان يُصغّر السطرَ كله
                                              // ليتّسع في عرض الهاتف؛ وفي لوحٍ عريض
                                              // يترك النصَّ صغيراً وسْطَ فراغٍ واسع.
                                              // على الكمبيوتر نتركه بمقاسه الطبيعي
                                              // مع فواصلَ أوسع — «معلومات واضحة بدون
                                              // فراغات كبيرة».
                                              : isDesktopUi(context)
                                              ? Row(
                                                  key: const Key(
                                                    'pp-mini-wide',
                                                  ),
                                                  children: [
                                                    _miniStat(
                                                      'الإجمالي',
                                                      // م235 — يضمّ قيمةَ التحاليل.
                                                      n(agg.grossTotal + anal),
                                                      GlassColors.of(
                                                        context,
                                                      ).mut,
                                                    ),
                                                    const SizedBox(width: 14),
                                                    _miniStat(
                                                      'المدفوع',
                                                      n(agg.total + anal),
                                                      (GlassColors.active(
                                                            context,
                                                          )
                                                          ? GlassColors.of(
                                                              context,
                                                            ).green
                                                          : (BrandColors
                                                                    .darkMode
                                                                ? const Color(
                                                                    0xFF34D399,
                                                                  )
                                                                : const Color(
                                                                    0xFF065F46,
                                                                  ))),
                                                    ),
                                                    const SizedBox(width: 14),
                                                    _miniStat(
                                                      'الديون',
                                                      agg.debtRemaining > 0
                                                          ? n(agg.debtRemaining)
                                                          : '0',
                                                      agg.debtRemaining > 0
                                                          ? GlassColors.of(
                                                              context,
                                                            ).red
                                                          : (GlassColors.active(
                                                                  context,
                                                                )
                                                                ? GlassColors.of(
                                                                    context,
                                                                  ).green
                                                                : (BrandColors
                                                                          .darkMode
                                                                      ? const Color(
                                                                          0xFF4ADE80,
                                                                        )
                                                                      : const Color(
                                                                          0xFF16A34A,
                                                                        ))),
                                                    ),
                                                    if (stages.isNotEmpty) ...[
                                                      const SizedBox(width: 14),
                                                      Text(
                                                        'خطة $tpDone/${stages.length}',
                                                        style: TextStyle(
                                                          fontSize: 12,
                                                          fontWeight:
                                                              FontWeight.w800,
                                                          color:
                                                              (GlassColors.active(
                                                                context,
                                                              )
                                                              ? GlassColors.of(
                                                                  context,
                                                                ).green
                                                              : (BrandColors
                                                                        .darkMode
                                                                    ? const Color(
                                                                        0xFF4ADE80,
                                                                      )
                                                                    : const Color(
                                                                        0xFF16A34A,
                                                                      ))),
                                                        ),
                                                      ),
                                                    ],
                                                  ],
                                                )
                                              : FittedBox(
                                                  fit: BoxFit.scaleDown,
                                                  alignment:
                                                      AlignmentDirectional
                                                          .centerStart,
                                                  child: Row(
                                                    children: [
                                                      _miniStat(
                                                        'الإجمالي',
                                                        // م235 — يضمّ التحاليل.
                                                        n(
                                                          agg.grossTotal + anal,
                                                        ),
                                                        GlassColors.of(
                                                          context,
                                                        ).mut,
                                                      ),
                                                      _miniDot(),
                                                      _miniStat(
                                                        'المدفوع',
                                                        n(agg.total + anal),
                                                        (GlassColors.active(
                                                              context,
                                                            )
                                                            ? GlassColors.of(
                                                                context,
                                                              ).green
                                                            : (BrandColors
                                                                      .darkMode
                                                                  ? const Color(
                                                                      0xFF34D399,
                                                                    )
                                                                  : const Color(
                                                                      0xFF065F46,
                                                                    ))),
                                                      ),
                                                      _miniDot(),
                                                      _miniStat(
                                                        'الديون',
                                                        agg.debtRemaining > 0
                                                            ? n(agg.debtRemaining)
                                                            : '0',
                                                        agg.debtRemaining > 0
                                                            ? GlassColors.of(
                                                                context,
                                                              ).red
                                                            : (GlassColors.active(
                                                                    context,
                                                                  )
                                                                  ? GlassColors.of(
                                                                      context,
                                                                    ).green
                                                                  : (BrandColors
                                                                            .darkMode
                                                                        ? const Color(
                                                                            0xFF4ADE80,
                                                                          )
                                                                        : const Color(
                                                                            0xFF16A34A,
                                                                          ))),
                                                      ),
                                                      if (stages
                                                          .isNotEmpty) ...[
                                                        _miniDot(),
                                                        Text(
                                                          'خطة $tpDone/${stages.length}',
                                                          style: TextStyle(
                                                            fontSize: 11,
                                                            fontWeight:
                                                                FontWeight.w700,
                                                            color:
                                                                (GlassColors.active(
                                                                  context,
                                                                )
                                                                ? GlassColors.of(
                                                                    context,
                                                                  ).green
                                                                : (BrandColors
                                                                          .darkMode
                                                                      ? const Color(
                                                                          0xFF4ADE80,
                                                                        )
                                                                      : const Color(
                                                                          0xFF16A34A,
                                                                        ))),
                                                          ),
                                                        ),
                                                      ],
                                                    ],
                                                  ),
                                                ),
                                        ),
                                        Icon(
                                          summaryOpen
                                              ? Icons.keyboard_arrow_up_rounded
                                              : Icons
                                                    .keyboard_arrow_down_rounded,
                                          size: 19,
                                          color: GlassColors.of(context).mut,
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                                if (summaryOpen)
                                  // م202 — **تصميمان مختلفان لا مقياسٌ واحد ممدود.**
                                  // العرضُ يُقاس من الحاوي نفسه لا من النافذة: لوحُ
                                  // التفصيل على الكمبيوتر جزءٌ من شاشةٍ مقسومة، فقد
                                  // يكون 700px داخل نافذةٍ عرضُها 1400 — والاعتماد
                                  // على عرض النافذة كان سيرسم خمسة أعمدةٍ في لوحٍ
                                  // يتّسع لثلاثة.
                                  LayoutBuilder(
                                    builder: (ctx, cons) {
                                      final w = cons.maxWidth;
                                      // م202 — الشكلُ يتبع **العرض المتاح** لا
                                      // المنصّة وحدها: لوحُ التفصيل قد يضيق إلى
                                      // 420px داخل نافذةٍ عرضُها 1600، وثلاثُ خلايا
                                      // أفقية في 420 تفيض (قاسه اختبارُ اللوح
                                      // الضيّق: فيضٌ بـ53 بكسل). فدون العتبة نعود
                                      // للتصميم العمودي — وهذا معنى «تصميمٌ مختلف
                                      // عند الحاجة» لا تصميمٌ واحد مفروض.
                                      final wide =
                                          isDesktopUi(context) && w >= 560;
                                      // أعمدةُ بطاقات المعالجات تتبع العرض المتاح
                                      // فعلاً — «استغلال مساحة الشاشة بشكل أفضل».
                                      final scale=MediaQuery.textScalerOf(ctx).scale(12)/12;
                                          final maxCols=((w-22)/(110*scale.clamp(1,1.5))).floor().clamp(2,6);
                                          final rows=(cards.length/maxCols).ceil();
                                          final cols=rows==0?1:(cards.length/rows).ceil();
                                          final cellHeight=(26+40*scale).ceilToDouble();
                                          final debtColor = agg.debtRemaining > 0
                                          ? GlassColors.of(context).red
                                          : (GlassColors.active(context)
                                                ? GlassColors.of(context).green
                                                : (BrandColors.darkMode
                                                      ? const Color(0xFF4ADE80)
                                                      : const Color(
                                                          0xFF16A34A,
                                                        )));
                                      return Padding(
                                        padding: EdgeInsets.fromLTRB(
                                          14,
                                          0,
                                          14,
                                          wide ? 10 : 14,
                                        ),
                                        child: Column(
                                          children: [
                                            // الملخص المالي الثلاثي.
                                            Row(
                                              children: wide
                                                  ? [
                                                      _ppStatWide(
                                                        'الإجمالي',
                                                        // م235 — يضمّ التحاليل.
                                                        n(
                                                          agg.grossTotal + anal,
                                                        ),
                                                        cur,
                                                        GlassColors.of(
                                                          context,
                                                        ).mut,
                                                        key: const Key(
                                                          'pp-total',
                                                        ),
                                                      ),
                                                      _ppStatWide(
                                                        'المدفوع',
                                                        n(agg.total + anal),
                                                        cur,
                                                        (GlassColors.active(
                                                              context,
                                                            )
                                                            ? GlassColors.of(
                                                                context,
                                                              ).green
                                                            : (BrandColors
                                                                      .darkMode
                                                                  ? const Color(
                                                                      0xFF34D399,
                                                                    )
                                                                  : const Color(
                                                                      0xFF065F46,
                                                                    ))),
                                                        key: const Key(
                                                          'pp-paid',
                                                        ),
                                                      ),
                                                      _ppStatWide(
                                                        'الديون',
                                                        agg.debtRemaining > 0
                                                            ? n(agg.debtRemaining)
                                                            : '0',
                                                        agg.debtRemaining > 0
                                                            ? cur
                                                            : '',
                                                        debtColor,
                                                        key: const Key(
                                                          'pp-debt',
                                                        ),
                                                        // إبرازُ المتبقّي: هو الرقم
                                                        // الذي يُتّخذ عليه قرار.
                                                        emphasize:
                                                            agg.debtRemaining >
                                                            0,
                                                        onTap:
                                                            agg.debtRemaining >
                                                                0
                                                            ? () => _selectSection('debts')
                                                            : null,
                                                      ),
                                                      // خطةُ العلاج في السطر نفسه على
                                                      // الكمبيوتر — سطرٌ مستقل لأربع
                                                      // كلماتٍ إهدارُ ارتفاع.
                                                      if (stages.isNotEmpty)
                                                        Padding(
                                                          padding:
                                                              const EdgeInsets.only(
                                                                right: 6,
                                                              ),
                                                          child: Container(
                                                            key: const Key(
                                                              'pp-plan-chip',
                                                            ),
                                                            padding:
                                                                const EdgeInsets.symmetric(
                                                                  horizontal:
                                                                      10,
                                                                  vertical: 9,
                                                                ),
                                                            decoration: BoxDecoration(
                                                              color:
                                                                  const Color.fromRGBO(
                                                                    22,
                                                                    163,
                                                                    74,
                                                                    .07,
                                                                  ),
                                                              borderRadius:
                                                                  BorderRadius.circular(
                                                                    10,
                                                                  ),
                                                              border: Border.all(
                                                                color:
                                                                    const Color.fromRGBO(
                                                                      22,
                                                                      163,
                                                                      74,
                                                                      .22,
                                                                    ),
                                                              ),
                                                            ),
                                                            child: Row(
                                                              children: [
                                                                Icon(
                                                                  Icons
                                                                      .checklist_rounded,
                                                                  size: 13,
                                                                  color:
                                                                      (GlassColors.active(
                                                                        context,
                                                                      )
                                                                      ? GlassColors.of(
                                                                          context,
                                                                        ).green
                                                                      : (BrandColors.darkMode
                                                                            ? const Color(
                                                                                0xFF4ADE80,
                                                                              )
                                                                            : const Color(
                                                                                0xFF16A34A,
                                                                              ))),
                                                                ),
                                                                const SizedBox(
                                                                  width: 5,
                                                                ),
                                                                Text(
                                                                  'خطة $tpDone/'
                                                                  '${stages.length}',
                                                                  style: TextStyle(
                                                                    fontSize:
                                                                        12,
                                                                    fontWeight:
                                                                        FontWeight
                                                                            .w800,
                                                                    color:
                                                                        (GlassColors.active(
                                                                          context,
                                                                        )
                                                                        ? GlassColors.of(
                                                                            context,
                                                                          ).green
                                                                        : (BrandColors.darkMode
                                                                              ? const Color(
                                                                                  0xFF4ADE80,
                                                                                )
                                                                              : const Color(
                                                                                  0xFF16A34A,
                                                                                ))),
                                                                  ),
                                                                ),
                                                              ],
                                                            ),
                                                          ),
                                                        ),
                                                    ]
                                                  : [
                                                      _ppStat(
                                                        'الإجمالي',
                                                        // م235 — يضمّ التحاليل.
                                                        n(
                                                          agg.grossTotal + anal,
                                                        ),
                                                        cur,
                                                        GlassColors.of(
                                                          context,
                                                        ).mut,
                                                        key: const Key(
                                                          'pp-total',
                                                        ),
                                                      ),
                                                      _ppStat(
                                                        'المدفوع',
                                                        n(agg.total + anal),
                                                        cur,
                                                        (GlassColors.active(
                                                              context,
                                                            )
                                                            ? GlassColors.of(
                                                                context,
                                                              ).green
                                                            : (BrandColors
                                                                      .darkMode
                                                                  ? const Color(
                                                                      0xFF34D399,
                                                                    )
                                                                  : const Color(
                                                                      0xFF065F46,
                                                                    ))),
                                                        key: const Key(
                                                          'pp-paid',
                                                        ),
                                                      ),
                                                      _ppStat(
                                                        'الديون',
                                                        agg.debtRemaining > 0
                                                            ? n(agg.debtRemaining)
                                                            : '0',
                                                        agg.debtRemaining > 0
                                                            ? cur
                                                            : '',
                                                        debtColor,
                                                        key: const Key(
                                                          'pp-debt',
                                                        ),
                                                        onTap:
                                                            agg.debtRemaining >
                                                                0
                                                            ? () => _selectSection('debts')
                                                            : null,
                                                      ),
                                                    ],
                                            ),
                                            // بطاقات المعالجات لكل نوع خدمة.
                                            if (cards.isNotEmpty) ...[
                                              Divider(height: wide ? 16 : 20),
                                              GridView.count(
                                                crossAxisCount: cols,
                                                shrinkWrap: true,
                                                physics:
                                                    const NeverScrollableScrollPhysics(),
                                                mainAxisSpacing: 6,
                                                crossAxisSpacing: 6,
                                                // م41 — الخلية تطول مع تكبير الخط:
                                                // لا قص.
                                                mainAxisExtent: cellHeight,
                                                children: [
                                                  for (final c in cards)
                                                    _tcCard(c, n),
                                                ],
                                              ),
                                            ],
                                            // الهاتف: سطرُ الخطة كما كان حرفياً.
                                            if (!wide && stages.isNotEmpty)
                                              Padding(
                                                padding: const EdgeInsets.only(
                                                  top: 8,
                                                ),
                                                child: Row(
                                                  children: [
                                                    Icon(
                                                      Icons.checklist_rounded,
                                                      size: 12,
                                                      color:
                                                          (GlassColors.active(
                                                            context,
                                                          )
                                                          ? GlassColors.of(
                                                              context,
                                                            ).green
                                                          : (BrandColors
                                                                    .darkMode
                                                                ? const Color(
                                                                    0xFF4ADE80,
                                                                  )
                                                                : const Color(
                                                                    0xFF16A34A,
                                                                  ))),
                                                    ),
                                                    const SizedBox(width: 4),
                                                    Text(
                                                      'خطة علاج: $tpDone/'
                                                      '${stages.length} مرحلة',
                                                      key: const Key(
                                                        'pp-plan-line',
                                                      ),
                                                      style: TextStyle(
                                                        fontSize: 11.5,
                                                        fontWeight:
                                                            FontWeight.w700,
                                                        color:
                                                            (GlassColors.active(
                                                              context,
                                                            )
                                                            ? GlassColors.of(
                                                                context,
                                                              ).green
                                                            : (BrandColors
                                                                      .darkMode
                                                                  ? const Color(
                                                                      0xFF4ADE80,
                                                                    )
                                                                  : const Color(
                                                                      0xFF16A34A,
                                                                    ))),
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                          ],
                                        ),
                                      );
                                    },
                                  ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 10),

                          // ── تبويبات الأقسام — rec-filter-bar حرفياً ──
                          Row(
                            children: [
                              _secTab(
                                'visits',
                                'الزيارات',
                                Icons.description_rounded,
                              ),
                              if (financeAllowed) _secTab(
                                'debts',
                                'الديون${activeDebts.isNotEmpty ? ' (${activeDebts.length})' : ''}',
                                Icons.add_circle_outline_rounded,
                              ),
                              // م171 — المواعيد بعد الديون وقبل الأشعة (طلب المالك).
                              _secTab(
                                'appts',
                                _appointmentTabLabel(),
                                Icons.event_note_rounded,
                              ),
                              // م348 — تبويبُ الأشعة يتبع الخطة: `allow_xray=false`
                              // (من الخطة أو من اللوحة) يُخفيه على الهاتف والمكتب معاً.
                              if (ref.watch(xrayAllowedProvider))
                                _secTab(
                                  'xrays',
                                  'الأشعة',
                                  Icons.add_circle_outline_rounded,
                                )
                              else
                                _leaveXraysIfOpen(),
                              _secTab(
                                'plan',
                                'خطة العلاج',
                                Icons.check_box_outlined,
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),

                          // ── الخطة العلاجية ──
                          if (_pages case final pages?
                              when const {
                                'appts',
                                'debts',
                                'xrays',
                              }.contains(activeSection))
                            _sectionProgress(pages, activeSection),
                          if (activeSection == 'plan')
                            _Section(
                              title: 'خطة العلاج',
                              trailing: IconButton(
                                key: const Key('tp-add'),
                                icon: Icon(
                                  Icons.add_circle_rounded,
                                  color: (GlassColors.active(context)
                                      ? GlassColors.of(context).brandIcon
                                      : GlassColors.of(context).brand600),
                                ),
                                onPressed: () async {
                                  final ctl = TextEditingController();
                                  final desc = await showDialog<String>(
                                    context: context,
                                    builder: (context) => AlertDialog(
                                      title: const Text('مرحلة جديدة'),
                                      content: TextField(
                                        key: const Key('tp-desc'),
                                        controller: ctl,
                                        autofocus: true,
                                        decoration: const InputDecoration(
                                          hintText: 'وصف المرحلة الجديدة...',
                                        ),
                                      ),
                                      actions: [
                                        TextButton(
                                          onPressed: () =>
                                              Navigator.pop(context),
                                          child: const Text('إلغاء'),
                                        ),
                                        FilledButton(
                                          key: const Key('tp-save'),
                                          onPressed: () => Navigator.pop(
                                            context,
                                            ctl.text.trim(),
                                          ),
                                          child: const Text('إضافة'),
                                        ),
                                      ],
                                    ),
                                  );
                                  if (desc != null && desc.isNotEmpty) {
                                    // م127 — كتابة خطة العلاج ضمن صلاحية تعديل السجلات.
                                    if (!mounted ||
                                        !gateStaff(
                                          this.context,
                                          'records.edit',
                                        )) {
                                      return;
                                    }
                                    if (ref.read(initialDataPendingProvider)) {
                                      return;
                                    }
                                    if (planAddress == null ||
                                        !canWritePlan(planAddress)) {
                                      return;
                                    }
                                    _preparePlan(planAddress);
                                    _planStore.add(
                                      planAddress.name,
                                      clinic,
                                      desc,
                                      phone: planAddress.phone,
                                    );
                                    _planChanged();
                                  }
                                },
                              ),
                              child: stages.isEmpty
                                  ? Padding(
                                      padding: EdgeInsets.all(10),
                                      child: Text(
                                        'لا توجد مراحل — أضف مرحلة',
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: GlassColors.of(context).mut2,
                                        ),
                                      ),
                                    )
                                  : Column(
                                      children: [
                                        for (var i = 0; i < stages.length; i++)
                                          CheckboxListTile(
                                            key: Key('tp-stage-$i'),
                                            dense: true,
                                            controlAffinity:
                                                ListTileControlAffinity.leading,
                                            value: stages[i]['done'] == true,
                                            title: Text(
                                              '${stages[i]['desc']}',
                                              style: TextStyle(
                                                fontSize: 13,
                                                decoration:
                                                    stages[i]['done'] == true
                                                    ? TextDecoration.lineThrough
                                                    : null,
                                              ),
                                            ),
                                            subtitle:
                                                '${stages[i]['doneDate'] ?? ''}'
                                                    .isNotEmpty
                                                ? Text(
                                                    'أُنجز: ${stages[i]['doneDate']}',
                                                    style: const TextStyle(
                                                      fontSize: 11.5,
                                                    ),
                                                  )
                                                : null,
                                            // حذف المرحلة — توأم removeStage (زر ✕ لكل مرحلة
                                            // في TreatmentPlan.vue): stages.splice(i, 1).
                                            secondary: IconButton(
                                              key: Key('tp-remove-$i'),
                                              icon: Icon(
                                                Icons.close_rounded,
                                                size: 16,
                                                color:
                                                    (GlassColors.active(context)
                                                    ? GlassColors.of(
                                                        context,
                                                      ).red
                                                    : const Color(0xFFDC2626)),
                                              ),
                                              tooltip: 'حذف المرحلة',
                                              onPressed: () {
                                                // v29 — الحذف = شاهد قبر على صف المرحلة نفسه:
                                                // ينتشر حتماً لكل الأجهزة ولا يُبعث أبداً.
                                                if (!gateStaff(
                                                  context,
                                                  'records.edit',
                                                )) {
                                                  return;
                                                }
                                                if (ref.read(
                                                  initialDataPendingProvider,
                                                )) {
                                                  return;
                                                }
                                                if (planAddress == null ||
                                                    !canWritePlan(planAddress)) {
                                                  return;
                                                }
                                                _preparePlan(planAddress);
                                                _planStore.remove(
                                                  planAddress.name,
                                                  clinic,
                                                  '${stages[i]['id']}',
                                                  phone: planAddress.phone,
                                                );
                                                _planChanged();
                                              },
                                            ),
                                            onChanged: (v) {
                                              // v29 — يمس صف هذه المرحلة وحدها.
                                              if (!gateStaff(
                                                context,
                                                'records.edit',
                                              )) {
                                                return;
                                              }
                                              if (ref.read(
                                                initialDataPendingProvider,
                                              )) {
                                                return;
                                              }
                                              if (planAddress == null ||
                                                  !canWritePlan(planAddress)) {
                                                return;
                                              }
                                              _preparePlan(planAddress);
                                              _planStore.setDone(
                                                planAddress.name,
                                                clinic,
                                                '${stages[i]['id']}',
                                                v == true,
                                                doneDate: getCurrentDate(),
                                                phone: planAddress.phone,
                                              );
                                              _planChanged();
                                            },
                                          ),
                                      ],
                                    ),
                            ),
                          const SizedBox(height: 12),

                          // ── الديون ──
                          if (activeSection == 'debts') ...[
                            // م43/v55 — بطاقة الدين المطوية (نمط v54) والمسددة مختفية
                            // تلقائياً من القسم.
                            if (activeDebts.isEmpty &&
                                _pages?.section('debts').busy != true)
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 34,
                                ),
                                child: Column(
                                  children: [
                                    Icon(
                                      Icons.check_rounded,
                                      size: 40,
                                      color: (GlassColors.active(context)
                                          ? GlassColors.of(context).green
                                          : const Color(0xFF1E7A52)),
                                    ),
                                    const SizedBox(height: 8),
                                    Text(
                                      'لا توجد ديون',
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: GlassColors.of(context).mut2,
                                      ),
                                    ),
                                  ],
                                ),
                              )
                            else
                              for (final d in activeDebts) ...[
                                _debtCard(d),
                                const SizedBox(height: 8),
                              ],
                            const SizedBox(height: 4),
                          ],
                        ]),
                      ),
                    ),

                    // Only loaded page rows enter this lazy sliver. The legacy
                    // local summary/actions above remain unchanged.
                    if (activeSection == 'visits')
                      PatientVisitsList(
                        items: loadedVisits,
                        contexts: visitPageSession?.contexts ?? const {},
                        fullCount: visibleVisitCount,
                        pageError:
                            visitPageSession?.pageError ??
                            (remoteVisits?.failed == true &&
                                    !(visitPageSession?.hasMore ?? false)
                                ? StateError('Visit page unavailable')
                                : null),
                        contextError: visitPageSession?.contextError,
                        isLoadingContexts: visitPageSession?.isLoadingContexts ?? false,
                        onRetryContexts: visitPageSession?.retryContexts,
                        isUnavailable: visitPageSession == null && !_awaitingVisitPage,
                        isLoading: awaitingRemoteVisits ||
                            (visitPageSession?.isLoading ?? _awaitingVisitPage),
                        localOnly: _historyLimited,
                        isLoadingMore:
                            (visitPageSession?.isLoadingMore ?? false) ||
                            (remoteVisits?.busy == true &&
                                loadedVisits.isNotEmpty),
                        hasMore:
                            (visitPageSession?.hasMore ?? false) ||
                            remoteVisits?.more == true,
                        onMore: _loadMoreProfileVisits,
                        accentColor: GlassColors.of(context).gold,
                        titleColor: GlassColors.of(context).brandText,
                        mutedColor: GlassColors.of(context).mut2,
                        itemBuilder: (context, item, index, visitContext) =>
                            _recordRowCard(
                              item,
                              index,
                              cur,
                              n,
                              visitContext: visitContext,
                            ),
                      ),

                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(9, 0, 9, 24),
                      sliver: SliverList(
                        delegate: SliverChildListDelegate([
                          // ── م171 — المواعيد: حجوزات المريض القادمة، النقر
                          // ينقل ليوم الحجز في تبويب المواعيد، وزر حجزٍ سريع ──
                          if (activeSection == 'appts')
                            _Section(
                              title: 'المواعيد المحجوزة',
                              child: _appointmentsBody(),
                            ),

                          // ── صور الأشعة ──
                          if (activeSection == 'xrays' &&
                              ref.watch(xrayAllowedProvider))
                            _Section(
                              title: 'صور الأشعة',
                              // العيادة تُمرَّر لوسم الصور الجديدة (المرحلة H — دائم)
                              // وترشيح العزل خلف علمه.
                              // م-عزل الهوية — الهاتف (هوية الفتح إن انقسمت، وإلا
                              // هاتف الصف/السجلات) يعزل معرض السميّ.
                              child: XraySection(
                                patientId: widget.patientId,
                                patientName: name,
                                clinic: widget.clinic,
                                phone: _medPhone(),
                                controller: _xrayCtl, // م172
                              ),
                            ),

                          // م58 — زر «إضافة زيارة» العريض استُبدل بالدائرة العائمة
                          // الذهبية (floatingActionButton) التي تفتح ورقة الزيارة
                          // السريعة — مساحة سفلية كي لا تحجب الدائرة آخر قسم.
                          const SizedBox(height: 56),
                        ]),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
        // م58/م59 — الدائرة العائمة الخاصة بالمريض (هوية ShinyFab).
        // م172 — صارت **سياقيةً بحسب التبويب** (قرار المالك): الزيارات «+»،
        // الديون «تسجيل دفعة» ذهبيةً إن وُجد دينٌ مفتوح، المواعيد «حجز
        // موعد»، الأشعة زرا «تصوير/رفع» متراصان، وخطة العلاج بلا زر.
        // Keep the Scaffold slot stable while checking access and switching
        // sections. A newly inserted FAB starts at scale zero, which can send
        // the first tap through to a visit row or leave an old action active.
        floatingActionButton: KeyedSubtree(
          key: const ValueKey('profile-section-action'),
          child: ref.watch(initialDataPendingProvider) || opening
              ? const SizedBox.shrink()
              : _contextFab(activeDebts) ?? const SizedBox.shrink(),
        ),
        floatingActionButtonLocation: FloatingActionButtonLocation.endFloat,
      ),
    );
  }

  // ═══ م11: بطاقة الزيارة التوأم (RecordRow) ═══

  /// ألوان أرباع بالمر — palmer-UR/UL/LR/LL كالأصل.
  static const _palmerColors = {
    'UR': Color(0xFF15604A),
    'UL': Color(0xFF0E7490),
    'LR': Color(0xFFA16207),
    'LL': Color(0xFF9333EA),
  };

  Widget _recordRowCard(
    JMap e,
    int i,
    String cur,
    String Function(Object?) n, {
    PatientVisitContext? visitContext,
  }) {
    final isP = e['_kind'] == 'p';
    // Missing/pending context is explicitly unavailable, not an invitation to
    // reconstruct debt/report state through the legacy full-table helpers.
    final teeth = visitContext == null
        ? const <({String q, int n, bool p})>[]
        : _teethStructured(e);
    // م100 — نظام العرض المُزامَن (Palmer/FDI) لرقائق أسنان البطاقة.
    final sys = ref.read(notationSystemProvider);
    final amount = jsNumOr0(isP ? e['total'] : e['amount']);
    // م65 — «معدل» يظهر أيضاً لمن لديه قيود _audit بلا علم _edited
    // (تعديل بيانات المريض في Vue لا يرفع العلم لكنه يكتب القيود).
    final isModified = jsTruthy(e['_edited']) || hasAudit(e);
    final linkedDebt = visitContext?.linkedDebt;
    final rawPayment = '${e['payment'] ?? ''}';
    // displayPayment — توأم RecordRow: «دين» يبقى «دين»؛ غيره كما هو.
    final payment = rawPayment == 'دين' ? 'دين' : rawPayment;
    final isCash = payment == 'كاش' || payment == 'نقد' || payment == 'نقدي';
    final isDebtRow = payment == 'دين';

    // الدين المرتبط بدفعة (لأجل الخدمة النظيفة ورقم الدفعة والشارة).
    final payDebt = visitContext?.paymentDebt;

    // العرض عبر الدوال النقية (record_row_logic — مُختبَرة في م27).
    final serviceLabel = recordDisplayService(e, payDebt: payDebt, isPros: isP);
    final instLabel = visitContext?.installmentLabel ?? '';
    final String? installmentLabel = instLabel.isEmpty ? null : instLabel;

    // v48 — الشارة مصغّرة إلى ~70% من حجمها السابق (خط 11.5←8،
    // حشوة 7/1.5←5/1) لتسكن زاوية البطاقة العلوية اليمنى بلا تزاحم.
    Widget topBadge(
      String label,
      Color color, {
      Key? key,
      VoidCallback? onTap,
    }) {
      final chip = Container(
        key: onTap == null ? key : null,
        margin: const EdgeInsets.only(left: 3),
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
        decoration: BoxDecoration(
          color: color.withValues(alpha: .12),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: color.withValues(alpha: .35)),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 8,
            fontWeight: FontWeight.w800,
            color: color,
          ),
        ),
      );
      if (onTap == null) return chip;
      return InkWell(
        key: key,
        onTap: onTap,
        borderRadius: BorderRadius.circular(20),
        child: chip,
      );
    }

    // ═══ v48 — هندسة البطاقة الموحّدة (طلب المالك — ١٢ بنداً) ═══
    //   • ارتفاع واحد لكل البطاقات مهما اختلف المحتوى — التناظر مضمون
    //     (يتدرّج مع مقياس خط النظام حمايةً من القص).
    //   • عنقود الشارات المصغّر (~70%) يسكن الزاوية العلوية اليمنى فوق
    //     المحتوى (Stack) — «معدل» أولها عند الزاوية تماماً.
    //   • اسم المعالجة هو البطل: أكبر خطاً، مرتسٍ يميناً بنقطة موحدة
    //     عبر كل البطاقات (v49) فتتراص الأسماء تحت بعض.
    //   • عمود الأسنان الثابت بمكانه (م29/م41: يضيق تدريجياً فوق مقياس
    //     «كبير»)؛ رقاقات أصغر قليلاً بتباعد متساوٍ، وFittedBox يمنع
    //     أي فيضان مهما كثرت الأسنان.
    //   • المبلغ فوق التاريخ متراصفين يساراً قرب الكبب، والكبب ⋮ على
    //     بعد ٦ نقاط من الحافة اليسرى — لا عنصر يلاصق حواف البطاقة.
    final ts = MediaQuery.textScalerOf(context).scale(10) / 10;
    final teethColWidth = ts <= 1.35
        ? 84.0
        : math.max(48.0, 84.0 - (ts - 1.35) * 130);
    // م144 — فتحة ثابتة لعمود المبلغ/التاريخ (نمط عمود الأسنان نفسه):
    // كان العمود Flexible بحصة 1 من 9 فيمنحه Flutter ~20ن فقط على عرض
    // هاتف حقيقي (360ن)، وFittedBox يعيد تصغير النص ليطابقها — فبدا
    // المبلغ والتاريخ ضئيلين مهما رُفع حجم الخط (شكوى المالك مرتين).
    // الفتحة الثابتة تضمن الرسم بالحجم الكامل دائماً، وتتدرّج مع مقياس
    // خط النظام، وتتراصف عبر كل البطاقات (تناظرٌ أدق من المرن).
    final amountColWidth = 72.0 * ts.clamp(1.0, 1.6);
    // م64 — الشارات الفعلية بعد إزالة شارة الدفعة الخضراء: دين، تركيبات،
    // معدل (لم تعد isDebtPay ترسم شارة).
    final hasBadges =
        isP ||
        (linkedDebt != null && linkedDebt['status'] != 'paid') ||
        isModified;
    // v49 — 92←74: فراغ أبيض أقل فتظهر معالجات أكثر بالشاشة الواحدة
    // (طلب المالك) مع بقاء الارتفاع موحداً وكل حمايات التقليص.
    final cardH = 74.0 * ts.clamp(1.0, 1.8);

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 4),
      height: cardH,
      decoration: BoxDecoration(
        color: GlassColors.of(context).surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: GlassColors.of(context).line),
      ),
      child: Stack(
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(12, 8, 6, 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                // ── ١) اسم المعالجة — البطل، مرتسٍ يميناً بنقطة موحدة ──
                // v49 — بدل التمركز: محاذاة يمينية ثابتة بمسافة بسيطة عن
                // الحافة (حشوة البداية 12) فتتراص الأسماء تحت بعض
                // بتناظر تام عبر كل البطاقات (طلب المالك).
                Expanded(
                  flex: 5,
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Text(
                      serviceLabel,
                      key: Key('rr-service-$i'),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                // ── ٢) عمود الأسنان الثابت (موضع دائم لا يتحرك) ──
                SizedBox(
                  width: teethColWidth,
                  height: double.infinity,
                  child: teeth.isEmpty
                      ? const SizedBox.shrink(key: Key('rr-teeth-empty'))
                      : FittedBox(
                          fit: BoxFit.scaleDown,
                          child: SizedBox(
                            width: teethColWidth,
                            child: Wrap(
                              key: Key('rr-teeth-$i'),
                              spacing: 4,
                              runSpacing: 4,
                              alignment: WrapAlignment.center,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                // م105 — تعدد الأرباع ⇒ شبكة Palmer الصليبية
                                // (خط أفقي بين الفكين + وسطي عمودي، ونصفها
                                // لفكٍّ واحد) بأقسام مضغوطة بالمدى واتجاهٍ
                                // سريري مرآتي — كصور المالك حرفياً.
                                // م104 — ربعٌ واحد ⇒ خلية القوس بالمدى.
                                ...() {
                                  final refs = [
                                    for (final t in teeth)
                                      (q: t.q, n: t.n, primary: t.p),
                                  ];
                                  final cross = toothCrossModel(
                                    refs,
                                    system: sys,
                                  );
                                  if (cross != null) {
                                    return [
                                      // انكماش ذاتي: شبكة FDI الكاملة أعرض
                                      // من عمود 84ن — تتقلص لتلائمه بدل
                                      // الفيضان (Palmer تمر بلا تقليص).
                                      FittedBox(
                                        fit: BoxFit.scaleDown,
                                        // م106 — مقياس أكبر (كان 0.8 صغيراً
                                        // جداً بشكوى المالك): الانكماش
                                        // الذاتي يحمي من تجاوز عرض العمود،
                                        // فالرفع يكبّر كل ما اتسع له.
                                        child: ToothCrossView(
                                          cross,
                                          quadrantColor: (q) =>
                                              _palmerColors[q] ??
                                              GlassColors.of(context).brand600,
                                          scale: 1.15,
                                        ),
                                      ),
                                    ];
                                  }
                                  return [
                                    for (final g in summarizeTeethRefs(
                                      refs,
                                      system: sys,
                                    ))
                                      ToothLabelView(
                                        ToothLabel(
                                          g.text,
                                          g.quadrant,
                                          palmerBorder: g.palmerBorder,
                                        ),
                                        color:
                                            _palmerColors[g.quadrant] ??
                                            GlassColors.of(context).brand600,
                                        scale: 0.7,
                                      ),
                                  ];
                                }(),
                              ],
                            ),
                          ),
                        ),
                ),
                const SizedBox(width: 6),
                // ── ٣) الوسط: طريقة الدفع | دفعة N ──
                Expanded(
                  flex: 3,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: Text(
                            payment,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                              color: isCash
                                  ? (GlassColors.active(context)
                                        ? GlassColors.of(context).green
                                        : const Color(0xFF22C55E))
                                  : isDebtRow
                                  ? GlassColors.of(context).red
                                  : GlassColors.of(context).brandText,
                            ),
                          ),
                        ),
                        if (installmentLabel != null)
                          Text(
                            ' | $installmentLabel',
                            key: Key('rr-inst-$i'),
                            style: TextStyle(
                              fontSize: 11.5,
                              color: GlassColors.of(context).mut2,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                // ── ٤) المبلغ والتاريخ فوق بعض بمحاذاة يسارية ──
                // م144 — فتحة ثابتة (amountColWidth) بدل Flexible الجائعة:
                // حصة 1 من 9 كانت تهبط لـ~20ن على الهواتف فيتقزّم النص
                // (م133 عالج فيضان 35ن لكن بثمن التقزّم). الثابتة ترسم
                // 17/13/12 بحجمها الكامل، وFittedBox داخلها يبقى صمّام
                // أمان «لا فيضان أبداً» (v48/v49) للمبالغ الطويلة جداً
                // أو مقاييس الخط الكبيرة — تصغيرٌ رشيق داخل الفتحة فقط.
                SizedBox(
                  width: amountColWidth,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: AlignmentDirectional.centerEnd,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              n(amount),
                              key: Key('rr-amount-$i'),
                              style: const TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                            Text(
                              ' $cur',
                              style: TextStyle(
                                fontSize: 13,
                                color: GlassColors.of(context).mut2,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          fmtDisplayDate('${e['date'] ?? ''}'),
                          style: TextStyle(
                            fontSize: 12,
                            color: GlassColors.of(context).mut2,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                // ── ٥) قائمة ⋮ قرب الحافة اليسرى (فجوة ٦ نقاط فقط) ──
                SizedBox(
                  width: 30,
                  // م419 — ورقة سفلية سريعة بدل PopupMenuButton (بلاغ المالك:
                  // «الخيارات بتفتح ببطء — تصميم النافذة الجانبية المنبثقة»).
                  // تفتح من أسفل الشاشة وتُبنى كسولاً فتفتح أسرع. نفس
                  // المفاتيح (rr-kebab/rr-edit/rr-teeth/rr-note/rr-del) ونفس
                  // الإجراءات حرفياً — لا يتغيّر سلوكٌ غير السرعة والموضع.
                  child: IconButton(
                    key: Key('rr-kebab-$i'),
                    tooltip: 'خيارات',
                    padding: EdgeInsets.zero,
                    icon: Icon(
                      Icons.more_vert_rounded,
                      size: 17,
                      color: GlassColors.of(context).mut2,
                    ),
                    onPressed: () async {
                      final options = <String>[
                        'edit-value',
                        'select-teeth',
                        'quick-info',
                        if (linkedDebt != null) 'debt',
                        'delete',
                      ];
                      // مفاتيح العناصر بنفس ترتيب options (عقد الاختبارات م11).
                      final keys = <Key>[
                        Key('rr-edit-$i'),
                        Key('rr-teeth-$i'),
                        Key('rr-note-$i'),
                        if (linkedDebt != null) Key('rr-debt-$i'),
                        Key('rr-del-$i'),
                      ];
                      final v = await showFastPickSheet<String>(
                        context,
                        title: 'خيارات السجل',
                        options: options,
                        itemKeys: keys,
                        label: (o) => switch (o) {
                          'edit-value' => 'تعديل القيمة',
                          'select-teeth' => 'تحديد الأسنان المعالجة',
                          'quick-info' => 'معلومات مختصرة',
                          'debt' => 'الدين المرتبط',
                          _ => 'حذف السجل',
                        },
                        icon: (o) => switch (o) {
                          'edit-value' => Icons.edit_rounded,
                          'select-teeth' => Icons.mood_rounded,
                          'quick-info' => Icons.sticky_note_2_outlined,
                          'debt' => Icons.error_outline_rounded,
                          _ => Icons.delete_outline_rounded,
                        },
                        isDestructive: (o) => o == 'delete',
                      );
                      if (v == null || !mounted) return;
                      switch (v) {
                        case 'edit-value':
                          _editEntryAmount(e);
                        case 'select-teeth':
                          _openTeethSelector(e);
                        // معلومات مختصرة — ملاحظة هذه الدفعة/الزيارة حصراً.
                        case 'quick-info':
                          showQuickInfoDialog(
                            context,
                            ref,
                            kind: e['_kind'] == 'p' ? 'p' : 'r',
                            id: '${e['id']}',
                            patientName:
                                '${e['name'] ?? e['patient_name'] ?? ''}',
                          );
                        case 'debt':
                          setState(() => activeSection = 'debts');
                        case 'delete':
                          _deleteEntry(e);
                      }
                    },
                  ),
                ),
              ],
            ),
          ),
          // عنقود الزاوية العلوية اليمنى — فوق المحتوى كي يبقى منقوراً:
          // «معدل» أولاً (عند الزاوية تماماً) ثم تركيبات ثم دين — نفس
          // المفاتيح والنقر (سجل التعديلات في _showAuditLog) حرفياً.
          if (hasBadges)
            PositionedDirectional(
              top: 6,
              start: 8,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (isModified)
                    topBadge(
                      'معدل',
                      GlassColors.of(context).goldDark,
                      key: Key('rr-modified-$i'),
                      onTap: () => _showAuditLog(e),
                    ),
                  if (isP)
                    topBadge('تركيبات', GlassColors.of(context).goldDark),
                  if (linkedDebt != null && linkedDebt['status'] != 'paid')
                    topBadge('دين', GlassColors.of(context).red),
                  // م380/هـ — 🔴 **وسمُ «مسدَّد» للدَّين المدفوع بالكامل.**
                  //
                  //   صارت هذه الصفوفُ تُعرض (قرارُ المالك: الخيار «أ»)
                  //   بعد أن كانت تختفي من التبويبَين معاً بينما تحسبها
                  //   الترويسة. وبلا وسمٍ يقرؤها الطبيبُ **دَيناً قائماً**
                  //   فيطالب مريضاً سدّد — وذلك أسوأُ من إخفائها.
                  if (linkedDebt != null && linkedDebt['status'] == 'paid')
                    topBadge(
                      'مسدَّد',
                      GlassColors.of(context).brandIcon,
                      key: Key('rr-debt-paid-$i'),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  // م400 — لا نضع نمط النظام على مسار المكتب أو زجاج الهاتف: الجذر هو
  // صاحب النمطين. الكلاسيكي الهاتفي وحده يحتاج شريطاً بلون الورق وأيقوناتٍ داكنة.
  Widget _profileSystemOverlay(BuildContext context, Widget child) {
    if (isDesktopUi(context) || GlassColors.active(context)) return child;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.dark.copyWith(
        statusBarColor: GlassColors.of(context).paper,
      ),
      child: child,
    );
  }

  Widget _headerControl({
    required Key key,
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
    bool emphasized = false,
  }) {
    final colors = GlassColors.of(context);
    return Material(
      color: emphasized ? colors.gold.withValues(alpha: .12) : colors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: emphasized ? colors.gold.withValues(alpha: .3) : colors.line,
        ),
      ),
      child: InkWell(
        key: key,
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Tooltip(
          message: tooltip,
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Icon(icon, size: 20, color: colors.brandIcon),
          ),
        ),
      ),
    );
  }

  /// م409 — حقيقة هوية في خلية شبكة ثابتة: تسمية قصيرة ثم قيمة/فعل في
  /// **السطر نفسه**. الـFittedBox يصغّر الصف كاملاً عند تكبير الخط، فلا يضيف
  /// قيمةً صفاً ثانياً داخل الخلية ولا يخلق مستوىً بصرياً ثالثاً في البطاقة.
  Widget _profileInfoItem({
    required Key key,
    required String label,
    required List<Widget> valueChildren,
    Widget? trailing,
  }) {
    final colors = GlassColors.of(context);
    return Container(
      key: key,
      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 3),
      child: Center(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          alignment: AlignmentDirectional.center,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Text(
                '$label:',
                maxLines: 1,
                overflow: TextOverflow.clip,
                softWrap: false,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: colors.mut,
                ),
              ),
              const SizedBox(width: 4),
              ...valueChildren,
              if (trailing != null) ...[const SizedBox(width: 2), trailing],
            ],
          ),
        ),
      ),
    );
  }

  // ═══ م11: لوحة الإجراءات وأفعال الهيدر ═══

  /// م-عزل الهوية — هاتف الهوية المفتوحة: إن فُتح الملف بهوية سميٍّ
  /// `p:<هاتف>` (تشابهٌ داخل العيادة) فهاتفُها هو المعرّف القاطع لكل ما
  /// يتبع الهوية (طبية/خطة/معرض أشعة) — لا هاتفَ أول صفٍّ بالاسم (يخلط
  /// السميّين). فارغٌ حين لا هوية منقسمة (السلوك القديم).
  String _identityPhone() {
    final id = _identityNow();
    return id.startsWith('p:') ? id.substring(2) : '';
  }

  String _knownPhone() {
    // م410 — المعرّف الدقيق يتقدّم على كل استنباط اسمي. إن اختفى الصف لا
    // نلتقط هاتف سميٍّ؛ نعيد فراغاً فيفشل المسار بأمان.
    final exact = widget.patientId.trim();
    if (exact.isNotEmpty) {
      final row = ref.read(reposProvider).patients.getById(exact);
      return '${row?['phone'] ?? ''}'.replaceAll('null', '');
    }
    // الهوية المفتوحة أولاً — فلا يُلتقط هاتف سميٍّ من صفوفه.
    final idp = _identityPhone();
    if (idp.isNotEmpty) return idp;
    for (final e in ref.read(reposProvider).records.getByPatient(name)) {
      if (jsTruthy(e['phone'])) return '${e['phone']}';
    }
    return '';
  }

  /// م96 — هاتف صف المريض المخزن (المرجع القياسي لمفتاح المعلومات الطبية).
  /// م-عزل الهوية — تتقدّمه هوية الفتح المنقسمة (هاتفها القاطع).
  String _rowPhone() {
    final exact = widget.patientId.trim();
    if (exact.isNotEmpty) {
      return '${ref.read(reposProvider).patients.getById(exact)?['phone'] ?? ''}'
          .replaceAll('null', '');
    }
    final idp = _identityPhone();
    if (idp.isNotEmpty) return idp;
    return '${ref.read(reposProvider).patients.getById(name)?['phone'] ?? ''}'
        .replaceAll('null', '');
  }

  /// هاتف مفتاح المعلومات الطبية: هوية الفتح ← هاتف الصف ← هاتف السجلات.
  String _medPhone() {
    final idp = _identityPhone();
    if (widget.patientId.isNotEmpty) return _rowPhone().trim();
    if (idp.isNotEmpty) return idp;
    final r = _rowPhone().trim();
    return r.isNotEmpty ? r : _knownPhone();
  }

  /// م58 — الدائرة العائمة: ورقة الزيارة السريعة (بلا مغادرة الملف).
  void _openQuickVisit() {
    // م119 — إضافة الزيارات صلاحية مستقلة.
    if (!gateStaff(context, 'records.add')) return;
    // م192/ب — لا إضافة في عيادة قراءة-فقط (دفاعٌ إن وصلها مسار آخر).
    if (ref.read(readonlyClinicsProvider).contains(clinic.trim())) {
      showAppToast(context, clinicReadonlyMessage(clinic));
      return;
    }
    showQuickVisitSheet(
      context,
      name: name,
      clinic: clinic,
      phone: _knownPhone(),
      patientId: widget.patientId,
      onFullOptions: _addVisit,
    );
  }

  /// زيارة جديدة — للرئيسية مربوطة بالمريض وعيادته (query الأصل).
  /// م58 — صار مسار «الخيارات الكاملة» من ورقة الزيارة السريعة.
  void _addVisit() {
    if (!mounted) return;
    final phone = _knownPhone();
    ref.read(addVisitDraftProvider.notifier).state = {
      'patient_id': widget.patientId,
      'name': name,
      'clinic': clinic,
      'phone': phone,
    };
    Navigator.of(context).popUntil((r) => r.isFirst);
    ref.read(homeJumpProvider.notifier).state++;
  }

  /// لوحة إجراءات الهيدر — Actions Bottom Sheet حرفياً.
  bool _canReviewHistory() {
    if (!mounted || widget.patientId.isEmpty || clinic.isEmpty) return false;
    final user = ref.read(authProvider);
    final member = ref.read(membershipProvider);
    final staff = ref.read(currentStaffProvider);
    return user is SignedIn &&
        member.isOwner &&
        !member.locked &&
        !member.permissionLeaseExpired &&
        member.membership?.active == true &&
        member.membership?.tenantId == user.user.uid &&
        ref.read(reposProvider).db.getOwnerUid() == user.user.uid &&
        !ref.read(initialDataPendingProvider) &&
        !ref.read(subscriptionReadOnlyProvider) &&
        ref.read(writableClinicsProvider).contains(clinic) &&
        (staff == null || staffIsAdmin(staff)) &&
        staffAllowed('records.edit') &&
        staffAllowed('patients.phones');
  }

  Future<void> _reviewHistory() async {
    if (!_canReviewHistory()) return;
    final repos = ref.read(reposProvider);
    final epoch = ref.read(accountEpochProvider);
    try {
      final scope = _patientProfileReadScope(repos);
      final review = ProfileHistoryReview(
        repos,
        scope,
        () =>
            _canReviewHistory() &&
            widget.patientId == scope.patientId &&
            clinic == scope.clinic &&
            epoch == ref.read(accountEpochProvider) &&
            identical(repos, ref.read(reposProvider)),
      );
      await showHistoryReview(context, review, () => bumpDataRevision(ref));
    } catch (_) {
      if (mounted) _snackMsg('تعذّر التحقق من الملف');
    }
  }

  void _openActionsSheet() {
    // م150 — إغلاق الورقة/الحوار بسياق **الورقة نفسها** لا بسياق الشاشة:
    // على الكمبيوتر الملف داخل ملاّح DetailHost المتداخل والحوار على الملاّح
    // الجذري — Navigator.pop(context) بسياق الشاشة كان يُسقط شاشة الملف من
    // اللوح (لا الحوار)، فتبقى القائمة معلقة ويرتدّ الفعل التالي على حارس
    // !mounted بصمت (حذف المريض «لا يعمل أبداً» — بلاغ المالك 2026-08-09).
    Widget action(
      BuildContext sheetCtx,
      Key key,
      IconData icon,
      String label,
      VoidCallback onTap, {
      Color? color,
    }) => ListTile(
      key: key,
      dense: true,
      leading: Icon(
        icon,
        size: 18,
        color: color ?? GlassColors.of(context).brandIcon,
      ),
      title: Text(
        label,
        style: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
      onTap: () {
        Navigator.pop(sheetCtx);
        onTap();
      },
    );

    // م235 — **اللوحةُ تنزلق.**
    //
    //  إضافةُ خيارِ الطباعة الثالث جعلتها **تفيض 23 بكسلاً** في شاشةٍ
    //  قصيرة (أسقطها اختبارُ م11). والعلاجُ ليس حذفَ الخيار: لوحةٌ ثابتةُ
    //  الطول تفيض عند **كلِّ** إجراءٍ يُضاف مستقبلاً، وعند تكبيرِ خطِّ
    //  النظام، وعلى الشاشات القصيرة. فصارت قابلةَ التمرير: لا يتغيّر شكلُها
    //  حين تتّسع، وتنزلق حين لا تتّسع.
    Widget body(BuildContext sheetCtx) => SafeArea(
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
                        color: GlassColors.of(context).goldDark,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(sheetCtx),
                    icon: const Icon(Icons.close_rounded, size: 18),
                  ),
                ],
              ),
            ),
            if (_historyLimited && _profileSession != null)
              action(
                sheetCtx,
                const Key('pp-history-limited'),
                Icons.cloud_sync_outlined,
                _profileSession!.isHistoryLoading
                    ? 'جارٍ تحديث الزيارات…'
                    : 'تحديث الزيارات من السحابة',
                _profileSession!.retryHistory,
              ),
            action(
              sheetCtx,
              const Key('pp-act-wa'),
              Icons.chat_rounded,
              'واتساب',
              _openWhatsApp,
              color: const Color(0xFF25D366),
            ),
            if (_canReviewHistory())
              action(
                sheetCtx,
                const Key('pp-review-history'),
                Icons.manage_search,
                'مراجعة السجلات المحلية',
                _reviewHistory,
              ),
            action(
              sheetCtx,
              const Key('pp-act-print'),
              Icons.print_rounded,
              'طباعة PDF',
              _printPatientSummary,
            ),
            // م235 — خيارُ طباعةٍ ثالثٌ بطلب المالك: **بلا المتبقي**.
            //   يُسقط عمودَ الدين وصندوقَ الرصيد ولا يضع صفراً مكانهما —
            //   فورقةٌ تُعطي المريضَ رقمَ دينٍ خاطئاً أسوأُ من ورقةٍ لا تذكره.
            action(
              sheetCtx,
              const Key('pp-act-print-nodebt'),
              Icons.picture_as_pdf_rounded,
              'طباعة PDF بدون المتبقي',
              () => _printPatientSummary(hideRemaining: true),
            ),
            // م-عزل — تعديل/حذف صفّ مريضٍ تابعٍ لعيادةٍ أخرى مُعطَّلان (الحارسُ
            // داخل الدالتين أيضاً).
            if (!_sharedReadOnly)
              action(
                sheetCtx,
                const Key('pp-act-edit'),
                Icons.edit_rounded,
                'تعديل بيانات المريض',
                _editPatientData,
              ),
            // م147 — «إضافة التحاليل الثلاثية»: يظهر فقط عند تفعيل الميزة
            // في الإعدادات (triAnalysesEnabled) وللمستخدم صلاحية records.add.
            // يضيف تحليلاً لآخر زيارة قائمة للمريض (لا زيارة جديدة).
            if (triAnalysesEnabled(ref.read(appConfigProvider)) &&
                staffAllowed('records.add'))
              action(
                sheetCtx,
                const Key('pp-act-add-analysis'),
                Icons.science_outlined,
                'إضافة التحاليل الثلاثية',
                _addTriAnalysisToLastVisit,
              ),
            // م171 — «حجز موعد» من ورقة إجراءات البطاقة (طلب المالك).
            if (staffAllowed('records.add'))
              action(
                sheetCtx,
                const Key('pp-act-book'),
                Icons.event_available_rounded,
                'حجز موعد',
                _bookAppointment,
              ),
            if (!_sharedReadOnly)
              action(
                sheetCtx,
                const Key('pp-act-del'),
                Icons.delete_outline_rounded,
                'حذف المريض',
                _deletePatient,
                color: GlassColors.of(context).red,
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );

    // نسخة الكمبيوتر: اللوحة نفسها حوار مركزي (لا ورقة بعرض الشاشة) —
    // مسار الهاتف أدناه كما هو حرفياً.
    if (isDesktopUi(context)) {
      showDesktopDialog<void>(context, width: 380, builder: body);
      return;
    }
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: GlassColors.of(context).surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: body,
    );
  }

  /// م171 — مواعيد المريض القادمة (المعلقة) بهويته (الاسم + هاتف الهوية
  /// لاستبعاد السميّ) — مصدر تبويب «المواعيد» وعدّاده.
  String _appointmentTabLabel() {
    final count = _pages == null
        ? _patientAppts().length
        : _pages!.section('appts').count;
    return (count ?? 0) > 0 ? 'المواعيد ($count)' : 'المواعيد';
  }

  List<JMap> _patientAppts() {
    final repos = ref.read(reposProvider);
    final exact = widget.patientId.trim();
    final rows = exact.isNotEmpty
        ? repos.appointments.getByPatientId(exact)
        : repos.appointments.getByPatient(name);
    // م453 — الدور حجز أيضاً لكنه محفوظ بكيان مستقل. نطابقه بهوية الملف
    // ونحوّله لشكل الموعد كي يستفيد من فرز/استبعاد المواعيد المنتهية نفسه.
    final phone = _medPhone();
    final queueRows = <JMap>[
      for (final q in repos.queue.getByPatient(name).cast<JMap>())
        if (q["freeBooking"] != 1 &&
            _inClinic(q) &&
            (exact.isEmpty || q['patient_id'] == exact) &&
            (phone.isEmpty ||
                '${q['phone'] ?? ''}'.isEmpty ||
                '${q['phone']}' == phone))
          {
            ...q,
            'id': 'queue:${q['id']}',
            'name': q['patient_name'],
            'time': q['est_time'],
            'status': '${q['state']}' == 'done' ? 'completed' : 'waiting',
            '_bookingSource': 'queue',
          },
    ];
    return patientUpcomingAppointments(
      [
        for (final r in rows)
          if (r["freeBooking"] != 1 &&
              _inClinic(r) &&
              (exact.isEmpty || r['patient_id'] == exact))
            r,
        ...queueRows,
      ],
      name,
      phone: phone,
    ).cast<JMap>();
  }

  /// م171 — جسم تبويب «المواعيد»: قائمة الحجوزات القادمة (التاريخ/الوقت/
  /// العيادة/الحالة) — النقر ينقل ليوم الحجز، وزر حجزٍ سريع أعلى القائمة.
  Widget _appointmentsBody() {
    final appts = _patientAppts();
    String latin(String d) => d.replaceAll('-', '/');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // م172 — زر المربع أُزيل: الحجز صار بالزر العائم الدائري السفلي
        // (قرار المالك) — pp-fab-book.
        if (appts.isEmpty)
          Padding(
            padding: const EdgeInsets.all(14),
            child: Text(
              'لا توجد مواعيد محجوزة قادمة',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12,
                color: GlassColors.of(context).mut2,
              ),
            ),
          )
        else
          for (final a in appts)
            Container(
              margin: const EdgeInsets.symmetric(vertical: 3),
              child: Material(
                color: GlassColors.of(context).surface,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: BorderSide(
                    color: GlassColors.of(context).line,
                    width: .7,
                  ),
                ),
                child: ListTile(
                  key: Key('pp-appt-${a['id']}'),
                  dense: true,
                  leading: Icon(
                    Icons.event_rounded,
                    size: 18,
                    color: apptStatusColor('${a['status'] ?? 'pending'}'),
                  ),
                  title: Text(
                    '${latin('${a['date'] ?? ''}')}'
                    '${'${a['time'] ?? ''}'.isNotEmpty ? ' • ${to12h('${a['time']}')}' : ''}',
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  subtitle: Text(
                    '${'${a['clinic'] ?? ''}'.isNotEmpty ? '${a['clinic']} • ' : ''}'
                    '${apptStatusLabel('${a['status'] ?? 'pending'}')}',
                    style: TextStyle(
                      fontSize: 11,
                      color: GlassColors.of(context).mut,
                    ),
                  ),
                  trailing: Icon(
                    Icons.arrow_back_ios_new_rounded,
                    size: 12,
                    color: GlassColors.of(context).faint,
                  ),
                  // الانتقال إلى وجه الحجز نفسه، مع إبراز صف الموعد.
                  onTap: () => _goToPatientBooking(a),
                ),
              ),
            ),
      ],
    );
  }

  /// الانتقال من الملف إلى الموعد المحدد نفسه؛ الدور يفتح لوحته وتاريخه،
  /// والتقليدي يفتح الجدول/الأسبوع مع إبراز بطاقة الموعد.
  void _goToPatientBooking(JMap booking) {
    final date = '${booking['date'] ?? ''}'.trim();
    if (date.isEmpty) return;
    if ('${booking['_bookingSource'] ?? ''}' == 'queue') {
      final clinics = ref.read(clinicsProvider);
      var targetClinic = '${booking['clinic'] ?? clinic}'.trim();
      if (!clinics.contains(targetClinic) && clinics.length == 1) {
        targetClinic = clinics.first;
      }
      if (!clinics.contains(targetClinic)) {
        _snackMsg('تعذّر تحديد عيادة هذا الحجز');
        return;
      }
      final queue = ref.read(queueViewProvider.notifier);
      queue.openClinic(targetClinic);
      queue.setDate(date);
      final period = '${booking['period'] ?? 'morning'}';
      queue.setPeriod(period == 'evening' ? 'evening' : 'morning');
      ref.read(queueGoFocusIdProvider.notifier).state = '${booking['id'] ?? ''}'
          .replaceFirst('queue:', '');
      ref.read(apptGoFocusProvider.notifier).state = null;
      if (isDesktopUi(context)) {
        ref.read(desktopTabProvider.notifier).state = 'calendar';
      } else {
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            settings: const RouteSettings(name: kQueueBoardRouteName),
            builder: (_) => const QueueBoardScreen(),
          ),
        );
      }
      return;
    }

    ref.read(apptGoFocusProvider.notifier).state = {
      'id': '${booking['id'] ?? ''}',
      'date': date,
      'time': '${booking['time'] ?? ''}',
      'clinic': '${booking['clinic'] ?? ''}',
    };
    // اكتب الهدف أولاً؛ المستمعُ لأيام الهبوط قد يعمل فوراً عند تغيير اليوم
    // ويستهلك المعرّف في الإطار نفسه.
    ref.read(apptGoDayProvider.notifier).state = date;
    if (isDesktopUi(context)) {
      ref.read(desktopTabProvider.notifier).state = 'calendar';
    } else {
      final navigator = Navigator.of(context);
      navigator.popUntil((route) => route.isFirst);
      ref.read(activeTabProvider.notifier).state = 'calendar';
    }
  }

  /// م172 — الزر العائم السياقي بحسب التبويب المفتوح (قرار المالك).
  Widget? _contextFab(List<JMap> activeDebts) {
    // م192/ب — عيادةٌ قراءة-فقط (بعد تخفيض الخطة): بطاقة المريض تُفتح
    // وتُعرض بياناته القديمة كاملةً، لكن كل أزرار الإضافة (زيارة/دفعة/
    // موعد/أشعة) تختفي — والصدّ الفعلي في طبقة الكتابة لا هنا فقط.
    if (ref.watch(subscriptionReadOnlyProvider) ||
        ref.watch(membershipProvider).membership?.isClinicScoped == true ||
        ref.watch(readonlyClinicsProvider).contains(clinic.trim())) {
      return null;
    }
    switch (activeSection) {
      case 'visits':
        // الزيارات — زر «+» القائم حرفياً (زيارة سريعة).
        return ShinyFab(
          key: const Key('pp-add-visit'),
          tooltip: 'إضافة زيارة',
          onTap: _openQuickVisit,
        );
      case 'debts':
        // الديون — «تسجيل دفعة» ذهبيةً، فقط إن وُجد دينٌ مفتوح.
        if (activeDebts.isEmpty) return null;
        return ShinyFab(
          key: const Key('pp-fab-pay'),
          tooltip: 'تسجيل دفعة',
          icon: Icons.payments_rounded,
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomLeft,
            colors: [
              GlassColors.of(context).gold,
              GlassColors.of(context).goldDark,
            ],
          ),
          glowColor: GlassColors.of(context).gold,
          onTap: () => _payFromFab(activeDebts),
        );
      case 'appts':
        // المواعيد — «حجز موعد» دائري (بدل زر المربع — أُزيل).
        if (!staffAllowed('records.add')) return null;
        return ShinyFab(
          key: const Key('pp-fab-book'),
          tooltip: 'حجز موعد',
          icon: Icons.event_available_rounded,
          onTap: _bookAppointment,
        );
      case 'xrays':
        // الأشعة — زران متراصان: «تصوير مباشر» (هاتف فقط) فوق «رفع».
        // م348 — لا أزرارَ حين رفعُ الأشعة موقوفٌ للحساب.
        if (!ref.watch(xrayAllowedProvider)) return null;
        if (!staffAllowed('records.add')) return null;
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!isDesktopUi(context)) ...[
              ShinyFab(
                key: const Key('pp-fab-camera'),
                tooltip: 'تصوير مباشر',
                icon: Icons.photo_camera_rounded,
                size: 48,
                onTap: _openInAppCamera,
              ),
              const SizedBox(height: 10),
            ],
            ShinyFab(
              key: const Key('pp-fab-upload'),
              tooltip: 'رفع صورة / صور',
              icon: Icons.upload_rounded,
              size: 48,
              onTap: () => _xrayCtl.upload(),
            ),
          ],
        );
      default:
        return null; // خطة العلاج — بلا زر عائم.
    }
  }

  /// م172 — «تسجيل دفعة» من الزر العائم: دينٌ واحد يفتح نافذة الدفعة
  /// الموحدة مباشرةً، وأكثر يعرض ورقة اختيار الدين أولاً.
  void _payFromFab(List<JMap> activeDebts) {
    if (activeDebts.isEmpty) return;
    if (activeDebts.length == 1) {
      _payInstallment(activeDebts.first);
      return;
    }
    final n = formatNumber;
    final cur = ref.read(currencyProvider);
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: GlassColors.of(context).surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetCtx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(16, 14, 16, 6),
              child: Text(
                'اختر الدين لتسجيل الدفعة',
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w800,
                  color: GlassColors.of(context).goldDark,
                ),
              ),
            ),
            for (final d in activeDebts)
              ListTile(
                key: Key('pp-fab-pay-${d['id']}'),
                dense: true,
                leading: Icon(
                  Icons.payments_rounded,
                  size: 18,
                  color: GlassColors.of(context).goldDark,
                ),
                title: Text(
                  '${d['service'] ?? d['name'] ?? 'دين'}',
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                subtitle: Text(
                  'المتبقي: ${n(jsNumOr0(d['remaining']))} $cur',
                  style: TextStyle(
                    fontSize: 11,
                    color: GlassColors.of(context).red,
                  ),
                ),
                onTap: () {
                  Navigator.pop(sheetCtx);
                  _payInstallment(d);
                },
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  /// م173 — فتح الكاميرا الداخلية (قرار المالك الجديد): اللقطات تُحفظ
  /// مؤقتاً داخل جلسة التصوير، ثم شاشة المراجعة تعيد **المحدَّد فقط**
  /// فيُرفع بمسار رفع الأشعة نفسه — والباقي يُتجاهل نهائياً.
  Future<void> _openInAppCamera() async {
    if (!gateStaff(context, 'records.add')) return;
    final shots = await Navigator.of(context).push<List<(String, Uint8List)>>(
      MaterialPageRoute(builder: (_) => XrayCameraScreen(patientName: name)),
    );
    if (shots == null || shots.isEmpty) return;
    await _xrayCtl.addCaptured(shots);
  }

  String _ymd(DateTime day) =>
      '${day.year.toString().padLeft(4, '0')}-'
      '${day.month.toString().padLeft(2, '0')}-'
      '${day.day.toString().padLeft(2, '0')}';

  Future<String?> _choosePatientBookingDate() async {
    final now = DateTime.tryParse(getCurrentDate()) ?? DateTime.now();
    var selected = DateTime(now.year, now.month, now.day);
    final picked = await showDialog<DateTime>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: const Text('اختر تاريخ الحجز أولاً'),
          content: SizedBox(
            width: 330,
            height: 365,
            child: CalendarDatePicker(
              key: const Key('patient-book-date-picker'),
              initialDate: selected,
              firstDate: DateTime(2000),
              lastDate: DateTime(2100),
              onDateChanged: (date) => setDialogState(() {
                selected = DateTime(date.year, date.month, date.day);
              }),
            ),
          ),
          actions: [
            TextButton(
              key: const Key('patient-book-date-cancel'),
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              key: const Key('patient-book-date-confirm'),
              onPressed: () => Navigator.pop(dialogContext, selected),
              child: const Text('اختيار هذا اليوم'),
            ),
          ],
        ),
      ),
    );
    return picked == null ? null : _ymd(picked);
  }

  /// من ملف المريض نختار التاريخ أولاً؛ ثم يفتح النظام المحدد نموذجاً
  /// معبأً بالاسم والهاتف والعيادة في ذلك اليوم.
  Future<void> _bookAppointment() async {
    final date = await _choosePatientBookingDate();
    if (date == null || !mounted) return;

    if (bookingSystemOf(ref.read(appConfigProvider)) == 'queue') {
      final clinics = ref.read(clinicsProvider);
      final targetClinic = clinics.contains(clinic)
          ? clinic
          : (clinics.length == 1 ? clinics.first : '');
      if (targetClinic.isEmpty) {
        _snackMsg('اختر عيادةً أولاً لفتح لوحة الدور');
        return;
      }
      ref.read(queueAddDraftProvider.notifier).state = {
        'patient_id': widget.patientId.isNotEmpty
            ? widget.patientId
            : _patientRow(ref.read(reposProvider))?['id'],
        'name': name,
        'phone': _medPhone(),
      };
      final queue = ref.read(queueViewProvider.notifier);
      queue.openClinic(targetClinic);
      queue.setDate(date);
      if (isDesktopUi(context)) {
        ref.read(desktopTabProvider.notifier).state = 'calendar';
      } else {
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            settings: const RouteSettings(name: kQueueBoardRouteName),
            fullscreenDialog: true,
            builder: (_) => const QueueBoardScreen(),
          ),
        );
      }
      return;
    }

    if (isDesktopUi(context)) {
      ref.read(apptBookDraftProvider.notifier).state = {
        'patient_id': widget.patientId.isNotEmpty
            ? widget.patientId
            : _patientRow(ref.read(reposProvider))?['id'],
        'name': name,
        'phone': _medPhone(),
        'clinic': clinic,
        'date': date,
      };
      ref.read(desktopTabProvider.notifier).state = 'calendar';
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => BookingFullScreen(
          preset: {
            'patient_id': widget.patientId.isNotEmpty
                ? widget.patientId
                : _patientRow(ref.read(reposProvider))?['id'],
            'name': name,
            'phone': _medPhone(),
            'clinic': clinic,
            'date': date,
          },
        ),
      ),
    );
  }

  /// آخر زيارة محلية للمريض لمسار الإجراء الصريح. لا تعتمد على عدد صفوف
  /// قائمة العرض الحالية، وتُستدعى مستقلةً عن build من ورقة الإجراءات.
  JMap? _lastVisitEntry() {
    final repos = ref.read(reposProvider);
    final scope = _patientProfileReadScope(repos);
    final tables = readProfileActionTables(repos, scope);
    final identity = readProfileEffectiveIdentity(repos, scope, tables: tables);
    final identityIndex = _identityIdx();
    final entries =
        [
              for (final row in tables.records)
                if (rowMatchesIdentity(row, identity, identityIndex))
                  {...row, '_kind': 'r'},
              for (final row in tables.prosthetics)
                if (rowMatchesIdentity(row, identity, identityIndex))
                  {...row, '_kind': 'p'},
            ]
            .where((r) => !jsTruthy(r['isDebt']) && !jsTruthy(r['isAnalysis']))
            .toList()
          ..sort(byDateNewestFirst);
    return entries.isEmpty ? null : entries.first;
  }

  /// إضافة تحليلٍ ثلاثيٍّ لآخر زيارة قائمة للمريض — من ثلاث نقاط بطاقة
  /// المريض. لا زيارة جديدة تُنشأ؛ التحليل يُلحق بآخر صفٍّ موجود عبر
  /// النافذة المشتركة (كاش/تحويل بسعر الإعدادات).
  Future<void> _addTriAnalysisToLastVisit() async {
    final repos = ref.read(reposProvider);
    final PatientReadScope scope;
    final JMap? visit;
    try {
      scope = _patientProfileReadScope(repos);
      visit = _lastVisitEntry();
    } catch (_) {
      _snackMsg('تعذّر التحقق من الزيارة؛ حدّث الملف وأعد المحاولة');
      return;
    }
    if (visit == null) {
      _snackMsg('لا توجد زيارة لإضافة تحليل إليها');
      return;
    }
    final visitId = '${visit['id'] ?? ''}';
    final visitKind = '${visit['_kind'] ?? ''}';
    if (visitId.isEmpty || (visitKind != 'r' && visitKind != 'p')) {
      _snackMsg('تعذّر التحقق من الزيارة؛ حدّث الملف وأعد المحاولة');
      return;
    }
    final added = await promptAddAnalysisToVisit(
      context,
      ref,
      analysisOf: visitId,
      patientName: name,
      patientId: visit['patient_id'] as String?,
      clinic: '${visit['clinic'] ?? clinic}',
      date: '${visit['date'] ?? getCurrentDate()}',
      incomeDate: visit['incomeDate'] as String?,
      visitScope: scope,
      visitKey: PatientVisitKey(kind: visitKind, id: visitId),
    );
    if (added && mounted) {
      bumpDataRevision(ref);
      setState(() {});
    }
  }

  /// تعديل بيانات المريض — نفس نافذة قائمة العيادة (اكتساح 4 جداول).
  Future<void> _editPatientData({bool focusPhone = false}) =>
      runExclusive(this,'_editPatientData',()=>_editPatientDataImpl(focusPhone: focusPhone));

  Future<void> _editPatientDataImpl({bool focusPhone = false}) async {
    if (_blockSharedWrite()) return; // م-عزل: مريضُ عيادةٍ أخرى للعرض فقط
    // م127 — إعادة كتابة اسم/هاتف المريض عبر الجداول صلاحية تعديل.
    if (!gateStaff(context, 'records.edit')) return;
    final repos = ref.read(reposProvider);
    // م35 — تعبئة النافذة من صفوف عيادة الملف وحدها.
    // م262/ب-6 — **قراءاتٌ بنطاق المريض** بدل ثلاثةِ مسوحٍ كاملةٍ ثم ترشيح.
    // كان هذا يمسح كلَّ السجلات والتركيبات والديون ليأخذ صفوفَ مريضٍ واحد
    // — وهو حرفياً ما وصفه المالك بـ«فتحُ السجل يحمّل كل شيء».
    // والتركيباتُ بلا قراءةٍ مفهرسةٍ بالاسم، فتأتي من المصدر المذكَّر.
    // م470 — صار لها فهرسُ `data.name`: مساواةٌ خامّةٌ بترتيب الجدول، والمسندُ
    // أدناه (`r['name'] == name`) يحكم كما كان.
    final all = widget.patientId.trim().isNotEmpty
        ? const <JMap>[]
        : ([
          ...repos.records.getByPatient(name),
          ...rowsByExactBlobName(repos.prosthetics, name),
          ...repos.debts.getDebtsByPatient(name),
        ].where((r) => r['name'] == name && _inClinic(r)).toList()..sort(
          (a, b) => '${b['date'] ?? ''}'.compareTo('${a['date'] ?? ''}'),
        ));
    String firstWith(String key) {
      for (final r in all) {
        if (jsTruthy(r[key])) return '${r[key]}';
      }
      return '';
    }

    final source = patientRenameSource(
      repos,
      name: name,
      patientId: widget.patientId,
      phone: _knownPhone(),
      identity: widget.identity,
    );
    final sourcePatientId = source.patientId;
    final originalSourcePhone = source.phone;
    if (sourcePatientId == null) {
      _snackMsg(
        'تغيّرت هوية الملف منذ فتحه — لم نعدل مريضاً آخر. '
        'أغلق الملف وافتحه من القائمة ثم أعد المحاولة',
      );
      return;
    }
    final nameCtl = TextEditingController(text: name);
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
              key: const Key('pp-edit-name'),
              autofocus: !focusPhone,
              controller: nameCtl,
              decoration: const InputDecoration(
                isDense: true,
                labelText: 'الاسم',
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              key: const Key('pp-edit-phone'),
              autofocus: focusPhone,
              controller: phoneCtl,
              keyboardType: TextInputType.phone,
              decoration: const InputDecoration(
                isDense: true,
                labelText: 'رقم الهاتف',
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              key: const Key('pp-edit-phone2'),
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
            key: const Key('pp-edit-save'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('حفظ'),
          ),
        ],
      ),
    );
    final editedName = nameCtl.text;
    final editedPhone = phoneCtl.text;
    final editedSecond = phone2Ctl.text;
    if (ok != true ||
        !mounted ||
        !identical(repos, ref.read(reposProvider)) ||
        (widget.patientId.isNotEmpty && widget.patientId != sourcePatientId)) {
      return;
    }
    final freshSource = patientRenameSource(
      repos,
      name: name,
      patientId: sourcePatientId,
      phone: originalSourcePhone ?? '',
      identity: widget.identity,
    );
    if (freshSource.patientId != sourcePatientId ||
        freshSource.phone != originalSourcePhone ||
        freshSource.phone2 != source.phone2) {
      _snackMsg(
        'تغيّرت بيانات الملف أثناء فتح النافذة — لم نكتب فوق التغيير الأحدث. '
        'أغلق الملف وافتحه من جديد ثم راجع البيانات',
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
        origName: name,
        newName: editedName,
        phone: editedPhone.trim(),
        phone2: editedSecond.trim(),
        clinic: clinic, // م35 — الاكتساح محصور بعيادة الملف.
        // م181 — كان الاكتساح بلا حصر هوية: تعديلُ بيانات سميٍّ كان يكتب
        // اسمه وهاتفه فوق **كل** صفوف الاسم في العيادة (صفوف سميّه معه!).
        // الهوية الفعلية تحصر الاكتساح بصفوف هذا الملف وحدها.
        identity: widget.identity,
      );
    } catch (_) {
      _snackMsg('تعذّر تحديث بيانات المريض — لم تُحفظ التغييرات. أعد المحاولة');
      return;
    }
    if (res.blocked) {
      _snackMsg('لم تُحفظ التغييرات: ${res.message}');
      return;
    }
    ref.read(patientsRevProvider.notifier).state++;
    // ترحيل treatmentPlans مع الاسم يكتب app.config — نبضة الإعدادات.
    ref.read(configRevProvider.notifier).state++;
    // The writer returns the canonical identity (Arabic digits, prefixes,
    // retained original phone and no-phone cases), not digits-only UI guesses.
    final nextIdentity = res.destinationIdentity;
    if ((editedName.trim() != name || nextIdentity != widget.identity) &&
        mounted) {
      // الاسم أو الهوية تغيّرا — أعد فتح الملف بهما.
      final nn = editedName.trim();
      final target = resolvePatientProfileTarget(
        repos,
        name: nn,
        patientId: res.destinationPatientId,
        clinic: clinic,
        identity: nextIdentity,
      );
      if (target == null) {
        _snackMsg(
          'تم تحديث البيانات، لكن تعذّر إعادة فتح الملف بهويته الجديدة',
        );
        return;
      }
      Navigator.of(context).pushReplacement(
        PatientProfileRoute<void>(patientProfileForTarget(target)),
      );
    } else {
      setState(() {});
    }
    final extra = res.skippedNoPhone > 0
        ? ' · ${res.skippedNoPhone} صفاً بلا رقم هاتف لم يُنقل — راجعه'
        : '';
    _snackMsg('تم تحديث بيانات المريض (${res.rows} صفاً)$extra');
  }

  /// حذف المريض — deletePatientData حرفياً بعدّاد حماية المرضى.
  Future<void> _deletePatient() =>
      runExclusive(this,'_deletePatient',()=>_deletePatientImpl());

  Future<void> _deletePatientImpl() async {
    if (_blockSharedWrite()) return; // م-عزل: مريضُ عيادةٍ أخرى للعرض فقط
    // م142 — البوابة كانت غائبة عن حذف المريض: نضيف صلاحية حذف السجلات.
    if (!gateStaff(context, 'records.delete')) return;
    final repos = ref.read(reposProvider);
    if (_patientRow(repos) == null) {
      _snackMsg(
        'تغيّرت هوية الملف منذ فتحه — لم نحذف شيئاً. '
        'أغلق الملف وافتحه من القائمة ثم أعد المحاولة',
      );
      return;
    }
    // م35 — الحذف معزول بالعيادة، وم-عزل الهوية — معزولٌ بالهوية أيضاً:
    // عدّ صفوف هذه الهوية وحدها فلا يعرض العدّاد صفوف السميّ.
    final idNow = _identityNow();
    final idPhone = _medPhone();
    // نفس القوائم التي يعرضها الملف: عند توفر ID هي استعلامات patient_id
    // الدقيقة، فيطابق عدّاد التأكيد ما سيحذفه الكاتب.
    final patRecs = _recordsRaw.length;
    final patPros = _prosRaw.length;
    final patDebts = _debtsRaw.length;
    // م142 — عدد صور الأشعة (يُحسب قبل تجريد config كي يطابق الفعلي المحذوف).
    // م424 — 🔴 العدّاد يقرأ بنفس اتحاد الحذف (galleryRows بالهاتف + الاسم
    // الصرف) — فما يظهر في العدّاد هو ما يُحذف هو ما يراه القسم، حرفياً.
    final cfg = ref.read(appConfigProvider);
    final images=patientImagesForDeletion(repos,name,idPhone,clinic,widget.patientId);
    final imgs=images.length;
    final ok = await confirmDelete(
      context,
      config: cfg,
      type: 'pat',
      title: clinic.isEmpty
          ? 'حذف جميع بيانات المريض «$name»؟'
          : 'حذف بيانات المريض «$name» في «$clinic»؟',
      msg:
          'سيتم حذف:\n'
          '• $patRecs سجل علاج\n'
          '• $patPros سجل تركيبات\n'
          '• $patDebts سجل ديون\n'
          '• $imgs صورة أشعة\n'
          'إجمالي: ${patRecs + patPros}\n'
          'الاستعادة متاحة للإدارة من سلة هذا الجهاز ما دامت السجلات المحذوفة محفوظة',
    );
    if (!ok || !mounted) return;
    final meter = ref.read(storageMeterProvider); // م142
    if(!await prepareRecycleImages(ref,images.map((r)=>'${r['id']}')) || !mounted ||
      !identical(ref.read(reposProvider),repos) || _patientRow(repos)==null) return;
    deletePatientData(
      repos,
      ref.read(appConfigProvider),
      name: name,
      patientId: widget.patientId,
      clinic: clinic,
      // م-عزل الهوية — الحذف يرشّح بالهوية والهاتف: بيانات السميّ لا تُمس.
      identity: idNow,
      phone: idPhone,
      db: ref.read(localDbProvider), // م142 — حارس المحذوف + طابور R2
      meter: meter, // م142 — تحرير الحصة
      // م418 — مخزن الأشعة الفعلي: يحذف ملفات الصور من القرص مع صفوفها.
      xrayStore: ref.read(xrayStoreProvider),
      // م420 — 🔴 طابور R2 + سياق المزامنة: ليمسّ الحذفُ الكائناتِ السحابية
      // لا ملفاتِ الجهاز وحدها (بلاغ المالك: الصور باقية في النسخ الاحتياطي).
      queue: ref.read(xrayUploadQueueProvider),
      syncCtx: ref.read(syncContextProvider),
    );
    ref.read(configRevProvider.notifier).state++;
    ref.read(patientsRevProvider.notifier).state++;
    // م142 — متصل ⇒ تصريف طابور حذف R2 فوراً + تبليغ الخادم بالقياس الجديد.
    if (ref.read(syncContextProvider).isOnline()) {
      unawaited(
        ref.read(xrayUploadQueueProvider)?.drainNow() ?? Future.value(),
      );
    }
    unawaited(meter.reportUp());
    _snackMsg('تم حذف جميع بيانات المريض: $name');
    Navigator.of(context).maybePop();
  }

  // ═══ م10-ج: مساعدات الواجهة والأفعال ═══

  static const _tcColors = [
    (Color(0x10EAB308), Color(0x26EAB308), Color(0xFFEAB308)),
    (Color(0x101B5E47), Color(0x261B5E47), Color(0xFF15604A)),
    (Color(0x1022C55E), Color(0x2622C55E), Color(0xFF22C55E)),
    (Color(0x10A855F7), Color(0x26A855F7), Color(0xFFA855F7)),
    (Color(0x10F97316), Color(0x26F97316), Color(0xFFF97316)),
    (Color(0x10EC4899), Color(0x26EC4899), Color(0xFFEC4899)),
  ];

  /// م65 — عنصر الخلاصة المضغوطة في شريط الملخص المطوي.
  Widget _miniStat(String label, String value, Color color) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          '$label ',
          style: TextStyle(fontSize: 10.5, color: GlassColors.of(context).mut2),
        ),
        Text(
          value,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w800,
            color: color,
          ),
        ),
      ],
    );
  }

  Widget _miniDot() => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 6),
    child: Text(
      '•',
      style: TextStyle(fontSize: 11, color: GlassColors.of(context).mut2),
    ),
  );

  /// م202 — **خليةُ الملخص للكمبيوتر: أفقيةٌ لا عمودية.**
  ///
  ///  بلاغ المالك: «الملخص المالي غير مناسب لشاشة الكمبيوتر بعد التوسيع…
  ///  لا أريد مجرد تكبير/تصغير نفس البطاقة… تقليل ارتفاع البطاقات».
  ///
  ///  والجذر المقيس: شاشةُ الكمبيوتر **تستضيف شاشة الهاتف حرفياً** داخل
  ///  حاوٍ غيرَ محدود العرض (`DetailHost`)، فتتّسع اللوحة بلا حدٍّ وتبقى
  ///  الخلية بمقاسات الهاتف: ثلاثةُ أسطرٍ متراكبة وسْطَ فراغٍ أفقي واسع.
  ///  فالعلاج ليس تحجيماً بل **شكلاً آخر**: العنوانُ يميناً والقيمةُ يساراً
  ///  في سطرٍ واحد ⇒ الارتفاعُ يقارب النصف، والعرضُ يُستغَلّ.
  Widget _ppStatWide(
    String label,
    String value,
    String cur,
    Color color, {
    required Key key,
    VoidCallback? onTap,
    bool emphasize = false,
  }) {
    return Expanded(
      child: InkWell(
        key: key,
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Container(
          // م202 — علمُ الإبراز في المفتاح: عقدٌ ظاهرٌ يُختبَر بلا تنقيبٍ
          // في شجرة الديكور (الحاويةُ الداخلية قد تتغير بإعادة تصميم).
          key: emphasize ? const Key('pp-emph') : null,
          height:22+MediaQuery.textScalerOf(context).scale(22),
          margin: const EdgeInsets.symmetric(horizontal: 3),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
          decoration: BoxDecoration(
            color: color.withValues(alpha: emphasize ? .11 : .06),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: color.withValues(alpha: emphasize ? .38 : .2),
              width: emphasize ? 1.4 : 1,
            ),
          ),
          child: Row(
            children: [
              // حمايةٌ مزدوجة: العنوانُ يتقلّص والقيمةُ تتقلّص — فلا فيضَ
              // في أي عرضٍ مهما ضاق (نصوصٌ عربية وأرقامٌ كبيرة معاً).
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: GlassColors.of(context).mut2,
                  ),
                ),
              ),
              const SizedBox(width: 6),

              // الأرقام بأرقامٍ جدولية: أعمدةُ المبالغ تتراصف عمودياً فتُقرأ
              // مقارنةً لا قراءةً منفردة — وهو ما يعني «ترتيب الأرقام
              // والمبالغ بشكل احترافي».
              Expanded(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: AlignmentDirectional.centerEnd,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: [
                      Text(
                        value,
                        style: TextStyle(
                          fontSize: emphasize ? 17 : 15.5,
                          fontWeight: FontWeight.w900,
                          color: color,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                      if (cur.isNotEmpty) ...[
                        const SizedBox(width: 4),
                        Text(
                          cur,
                          style: TextStyle(
                            fontSize: 10.5,
                            color: GlassColors.of(context).mut2,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _ppStat(
    String label,
    String value,
    String cur,
    Color color, {
    required Key key,
    VoidCallback? onTap,
  }) {
    return Expanded(
      child: InkWell(
        key: key,
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Container(
          height:24+MediaQuery.textScalerOf(context).scale(42),
          margin: const EdgeInsets.symmetric(horizontal: 3),
          padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
          decoration: BoxDecoration(
            color: color.withValues(alpha: .07),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: color.withValues(alpha: .22)),
          ),
          // م202 — الهاتف: العملةُ على سطر القيمة لا سطراً ثالثاً. ثلاثةُ
          // أسطرٍ في بطاقةٍ لثلاث كلمات كان إهداراً للشاشة العمودية —
          // والمالك طلب «بطاقات أصغر ومعلومات مرتبة بشكل مختصر».
          child: Column(
            mainAxisAlignment:MainAxisAlignment.center,
            children: [
              Text(
                label,
                style: TextStyle(
                  fontSize: 11,
                  color: GlassColors.of(context).mut2,
                ),
              ),
              const SizedBox(height: 1),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      value,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w900,
                        color: color,
                      ),
                    ),
                    if (cur.isNotEmpty) ...[
                      const SizedBox(width: 3),
                      Text(
                        cur,
                        style: TextStyle(
                          fontSize: 10.5,
                          color: GlassColors.of(context).mut2,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _tcCard(TreatmentCardGroup c, String Function(Object?) n) {
    final palette = GlassColors.of(context);
    final colors = GlassColors.active(context)
        ? (palette.surface2, palette.line, palette.brandText)
        : _tcColors[c.colorIdx];
    return InkWell(
      key: Key('tc-card-${c.service}'),
      borderRadius: BorderRadius.circular(12),
      onTap: () => _openTreatmentDetail(c, n),
      child: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: colors.$1,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: colors.$2),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              c.service,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: colors.$3,
              ),
            ),
            FittedBox(fit:BoxFit.scaleDown,child:Text(
              n(c.paidTotal),
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w900,
                color: colors.$3,
              ),
            )),
          ],
        ),
      ),
    );
  }

  /// م348 — كان المستخدمُ على تبويب الأشعة لحظةَ إيقافه (نبضةٌ من اللوحة)
  /// ⇒ ننقله إلى الزيارات بعد الإطار (لا setState داخل build)، ولا يبقى
  /// على قسمٍ اختفى تبويبُه.
  Widget _leaveXraysIfOpen() {
    if (activeSection == 'xrays') {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && activeSection == 'xrays') {
          setState(() => activeSection = 'visits');
        }
      });
    }
    return const SizedBox.shrink();
  }

  Widget _secTab(String id, String label, IconData icon) {
    final on = activeSection == id;
    return Expanded(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2.5),
        child: Material(
          color: on
              ? (GlassColors.active(context)
                    ? GlassColors.of(context).brand600
                    // م476 — أبيضٌ على الذهب الداكن كان 4.01؛ نغمقه في الداكن.
                    : (BrandColors.darkMode
                          ? const Color(0xFF7A5F22)
                          : GlassColors.of(context).goldDark))
              : GlassColors.of(context).surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(24),
            side: BorderSide(
              color: on
                  ? GlassColors.of(context).goldDark
                  : GlassColors.of(context).line,
            ),
          ),
          child: InkWell(
            key: Key('psec-$id'),
            borderRadius: BorderRadius.circular(24),
            onTap: () => _selectSection(id),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 9),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    icon,
                    size: 12,
                    color: on ? Colors.white : GlassColors.of(context).mut,
                  ),
                  const SizedBox(width: 3),
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                        color: on ? Colors.white : GlassColors.of(context).mut,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// نافذة تفصيل معالجة — تُقرأ الصفوف عند الطلب ولا تُحتفظ في البطاقة.
  Future<void> _openTreatmentDetail(
    TreatmentCardGroup c,
    String Function(Object?) n,
  ) async {
    final repos = ref.read(reposProvider);
    final List<TreatmentCardRec> details;
    try {
      final scope = _patientProfileReadScope(repos);
      details = PatientProfileReads(repos).readTreatmentDetails(
        scope,
        PatientTreatmentSummary(
          service: c.service,
          isPros: c.isPros,
          paidTotal: c.paidTotal,
          grossTotal: c.grossTotal,
          count: c.records.length,
          colorIdx: c.colorIdx,
        ),
      );
    } catch (_) {
      if (mounted) {
        _snackMsg('تعذّر تحميل تفاصيل المعالجة؛ حدّث الملف وأعد المحاولة');
      }
      return;
    }
    if (!mounted) return;
    final detail = TreatmentCardGroup(c.service, isPros: c.isPros)
      ..paidTotal = c.paidTotal
      ..grossTotal = c.grossTotal
      ..colorIdx = c.colorIdx
      ..records.addAll(details);
    final cur = ref.read(currencyProvider);
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        key: Key('tc-detail-${detail.service}'),
        title: Row(
          children: [
            Expanded(
              child: Text(detail.service, style: const TextStyle(fontSize: 15)),
            ),
            Text(
              '${n(detail.paidTotal)} $cur',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w900,
                color: GlassColors.of(context).goldDark,
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: double.maxFinite,
          child: ListView(
            shrinkWrap: true,
            children: [
              for (final r in detail.records)
                Container(
                  margin: const EdgeInsets.symmetric(vertical: 3),
                  padding: const EdgeInsets.all(9),
                  decoration: BoxDecoration(
                    color: GlassColors.of(context).surface2,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: GlassColors.of(context).line),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              r.date.isEmpty ? '—' : r.date,
                              style: const TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          Text(
                            '${n(r.paid)} / ${n(r.amount)}',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w800,
                              color: r.paid >= r.amount
                                  ? (GlassColors.active(context)
                                        ? GlassColors.of(context).green
                                        : (BrandColors.darkMode
                                              ? const Color(0xFF4ADE80)
                                              : const Color(0xFF16A34A)))
                                  : GlassColors.of(context).red,
                            ),
                          ),
                        ],
                      ),
                      if (r.isPros)
                        Text(
                          'المخبر ${n(r.labValue)} · الطبيب ${n(r.doctorShare)} · العيادة ${n(r.clinicShare)}',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: GlassColors.of(context).mut2,
                          ),
                        ),
                      if (r.debt != null &&
                          (r.debt!['installments'] is List) &&
                          (r.debt!['installments'] as List).isNotEmpty) ...[
                        const SizedBox(height: 3),
                        Text(
                          'الدفعات:',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: GlassColors.of(context).mut,
                          ),
                        ),
                        for (final inst
                            in (r.debt!['installments'] as List)
                                .whereType<Map>()
                                .toList()
                                .reversed)
                          Text(
                            '· ${inst['date'] ?? ''} — ${n(jsNumOr0(inst['amount']))} $cur',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: GlassColors.of(context).mut2,
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('إغلاق'),
          ),
        ],
      ),
    );
  }

  /// م64 — سجل التعديلات (توأم openHistory + audit-box في RecordRow.vue):
  /// يقرأ مصفوفة _audit من القيد ويعرض القيود الأحدث أولاً ({الحقل،
  /// من ← إلى، الوقت}). فارغة ⇒ رسالة «لا توجد تعديلات مسجلة».
  void _showAuditLog(JMap e) {
    final raw = e['_audit'];
    final entries = <JMap>[
      for (final a in (raw is List ? raw : const []))
        if (a is Map) Map<String, Object?>.from(a),
    ]..sort((a, b) => jsNumOr0(b['at']).compareTo(jsNumOr0(a['at'])));

    String fmtWhen(Object? at) {
      final ms = jsNumOr0(at).toInt();
      if (ms <= 0) return '';
      final d = DateTime.fromMillisecondsSinceEpoch(ms);
      return '${d.year}-${d.month.toString().padLeft(2, '0')}-'
          '${d.day.toString().padLeft(2, '0')} '
          '${d.hour.toString().padLeft(2, '0')}:'
          '${d.minute.toString().padLeft(2, '0')}';
    }

    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: GlassColors.of(context).surface,
        title: const Text(
          'سجل التعديلات',
          style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
        ),
        content: SizedBox(
          width: 320,
          child: entries.isEmpty
              ? Text(
                  'لا توجد تعديلات مسجّلة لهذا السجل.',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: GlassColors.of(context).mut2,
                  ),
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final a in entries)
                      Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: GlassColors.of(context).surface2,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: GlassColors.of(context).line,
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Expanded(
                                  child: Text(
                                    '${a['label'] ?? a['field'] ?? ''}',
                                    style: const TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                                Text(
                                  fmtWhen(a['at']),
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    color: GlassColors.of(context).mut2,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    '${a['old'] ?? '—'}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: GlassColors.of(context).red,
                                    ),
                                  ),
                                ),
                                const Padding(
                                  padding: EdgeInsets.symmetric(horizontal: 6),
                                  child: Icon(
                                    Icons.arrow_back_rounded,
                                    size: 13,
                                  ),
                                ),
                                Flexible(
                                  child: Text(
                                    '${a['new'] ?? '—'}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                      color: GlassColors.of(context).green,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('إغلاق'),
          ),
        ],
      ),
    );
  }

  /// تعديل قيد — نافذة الأصل: تاريخ/نوع المعالجة (محروس عند وجود
  /// دفعات أو دين)/طريقة الدفع/القيمة/قيمة المعمل بمعاينة الحصص الحية
  /// من اللقطة المجمدة.
  Future<void> _editEntryAmount(JMap e) =>
      runExclusive(this,'_editEntryAmount',()=>_editEntryAmountImpl(e));

  Future<void> _editEntryAmountImpl(JMap e) async {
    // م119 — تعديل السجلات صلاحية مستقلة.
    if (!gateStaff(context, 'records.edit')) return;
    final isP = e['_kind'] == 'p';
    final cfg = ref.read(appConfigProvider);
    final payments = [
      for (final pm in (cfg['payments'] as List? ?? const [])) '$pm',
    ];
    final services = [
      for (final sv in (cfg['services'] as List? ?? const []))
        if ('$sv' != 'تركيبات') '$sv',
    ];
    // الحارس: لا تغيير للنوع عند وجود دين مرتبط (دفعات/رصيد) — الأصل.
    // م262/ب-6 — من المصدر المذكَّر: الربطُ بالمعرّف لا بالاسم فلا تصلح
    // قراءةٌ بنطاق المريض هنا، لكنَّ المذكَّرَ يُغني عن مسحٍ جديد.
    // م470 — والربطُ بالمعرّف **مفهرسٌ** (recordId/prostheticId في الكتلة):
    // الديونُ المشيرةُ إليه وحدَها، والمسندُ نفسُه يحكم.
    final hasLinkedDebt = _debtsLinkedTo(
      e['id'],
      [isP ? 'prostheticId' : 'recordId'],
    ).any((d) => isP ? d['prostheticId'] == e['id'] : d['recordId'] == e['id']);
    final canChangeService = !isP && !hasLinkedDebt && !jsTruthy(e['isDebtPayment']);

    final amountCtl = TextEditingController(
      text: formatEditableAmount(jsNumOr0(isP ? e['total'] : e['amount'])),
    );
    final labCtl = TextEditingController(
      text: formatEditableAmount(jsNumOr0(e['labValue'])),
    );
    var date = '${e['date'] ?? ''}';
    var payment = '${e['payment'] ?? ''}';
    var service = '${e['service'] ?? ''}';
    // نسبة المعاينة: اللقطة المجمدة أو نسبة تركيبات العيادة الحالية.
    final snap = e['_rateSnapshot'];
    final snapPct = snap is Map ? num.tryParse('${snap['doctorPct']}') : null;
    final prosPct =
        snapPct ??
        resolveDoctorPct(
          cfg,
          clinic: '${e['clinic'] ?? ''}',
          isPros: true,
          effectiveDate: date,
        );

    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDlg) {
          final amount = jsNumOr0(amountCtl.text);
          final lab = jsNumOr0(labCtl.text);
          final netC = toCents(amount) - toCents(lab);
          final net = fromCents(netC);
          final doc = fromCents(shareCents(netC, prosPct));
          return AlertDialog(
            title: Text(
              'تعديل ${isP ? 'تركيبة' : 'سجل'}',
              style: const TextStyle(fontSize: 15),
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  OutlinedButton.icon(
                    key: const Key('edit-date-btn'),
                    style: OutlinedButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: () async {
                      final picked = await showDatePicker(
                        context: context,
                        initialDate: DateTime.tryParse(date) ?? DateTime.now(),
                        firstDate: DateTime(2020),
                        lastDate: DateTime(2035),
                      );
                      if (picked != null) {
                        setDlg(
                          () => date =
                              '${picked.year.toString().padLeft(4, '0')}-'
                              '${picked.month.toString().padLeft(2, '0')}-'
                              '${picked.day.toString().padLeft(2, '0')}',
                        );
                      }
                    },
                    icon: const Icon(Icons.event_rounded, size: 14),
                    label: Text(
                      date.isEmpty ? 'التاريخ' : date,
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                  const SizedBox(height: 8),
                  if (canChangeService && services.isNotEmpty)
                    DropdownButtonFormField<String>(
                      key: const Key('edit-service'),
                      initialValue: services.contains(service) ? service : null,
                      decoration: const InputDecoration(
                        isDense: true,
                        labelText: 'نوع المعالجة',
                      ),
                      items: [
                        for (final sv in services)
                          DropdownMenuItem(value: sv, child: Text(sv)),
                      ],
                      onChanged: (v) => setDlg(() => service = v ?? service),
                    )
                  else if (!isP)
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: GlassColors.of(
                          context,
                        ).gold.withValues(alpha: .12),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        'لا يمكن تغيير نوع المعالجة لأن هذه العملية تحتوي على دفعات أو رصيد دين.',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: (GlassColors.active(context)
                              ? GlassColors.of(context).goldDark
                              : const Color(0xFFA16207)),
                        ),
                      ),
                    ),
                  const SizedBox(height: 8),
                  if (payments.isNotEmpty)
                    DropdownButtonFormField<String>(
                      key: const Key('edit-payment'),
                      initialValue: payments.contains(payment) ? payment : null,
                      decoration: const InputDecoration(
                        isDense: true,
                        labelText: 'طريقة الدفع',
                      ),
                      items: [
                        for (final pm in payments)
                          DropdownMenuItem(value: pm, child: Text(pm)),
                      ],
                      onChanged: (v) => setDlg(() => payment = v ?? payment),
                    ),
                  const SizedBox(height: 8),
                  TextField(
                    key: const Key('edit-amount-input'),
                    controller: amountCtl,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: InputDecoration(
                      isDense: true,
                      labelText: isP ? 'الإجمالي' : 'القيمة',
                    ),
                    onChanged: (_) => setDlg(() {}),
                  ),
                  if (isP) ...[
                    const SizedBox(height: 8),
                    TextField(
                      key: const Key('edit-lab-input'),
                      controller: labCtl,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(
                        isDense: true,
                        labelText: 'قيمة المعمل',
                      ),
                      onChanged: (_) => setDlg(() {}),
                    ),
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: GlassColors.of(context).surface2,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: GlassColors.of(context).line),
                      ),
                      child: Column(
                        children: [
                          _prevRow('الصافي:', formatNumber(net)),
                          // م180 — الميزة مطفأة ⇒ لا حصص: الصافي كله
                          // للعيادة، والصفان يختفيان.
                          if (ref.watch(ratesEnabledProvider)) ...[
                            _prevRow('حصة الطبيب:', formatNumber(doc)),
                            _prevRow('حصة العيادة:', formatNumber(net - doc)),
                          ],
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('إلغاء'),
              ),
              FilledButton(
                key: const Key('edit-amount-save'),
                style: FilledButton.styleFrom(
                  backgroundColor: GlassColors.of(context).gold,
                  foregroundColor: GlassColors.of(context).brand900,
                ),
                onPressed: () {
                  if (!checkMoneyInput(context, [amountCtl.text, if (isP) labCtl.text])) return;
                  Navigator.pop(context, true);
                },
                child: const Text('حفظ'),
              ),
            ],
          );
        },
      ),
    );
    if (ok != true) return;
    // م102 — تغيير تاريخ السجل: أين يُحسب الإيراد؟ (نفس تنبيه م101 —
    // كل مبلغ يُحسب في يومٍ واحد بالضبط؛ الإلغاء = لا حفظ).
    String? incomeDay;
    if (date != '${e['date'] ?? ''}') {
      if (!mounted) return;
      final picked = await askIncomeDay(context, date);
      if (picked == null) return;
      // م104 — يوم الاحتساب مقفول؟ تنبيه ومتابعة بالتأكيد فقط.
      if (!mounted) return;
      if (!await confirmClosedDayWrite(
        context,
        ref.read(reposProvider).settings,
        picked,
      )) {
        return;
      }
      // اختيار «بتاريخ السجل» = مسح الحقل؛ «إيراد اليوم» = تعيينه.
      incomeDay = picked == date ? '' : picked;
    }
    if (!mounted) return;
    final changed = updateRecAmount(
      ref.read(reposProvider),
      ref.read(appConfigProvider),
      id: '${e['id']}',
      type: isP ? 'p' : 'r',
      newAmount: jsNumOr0(amountCtl.text),
      labValue: isP ? jsNumOr0(labCtl.text) : null,
      date: date,
      payment: payment,
      service: canChangeService ? service : null,
      incomeDate: incomeDay,
    );
    if (!changed) {
      _snackMsg(jsTruthy(e['isDebtPayment'])
          ? 'تعذّر تعديل القسط بأمان. راجع الدفعة في قسم الديون.'
          : 'تعذّر الحفظ. تحقّق من الدين والدفعات المرتبطة بالسجل.');
      return;
    }
    ref.read(patientsRevProvider.notifier).state++;
    ref.read(financeRevProvider.notifier).state++;
    setState(() {});
    _snackMsg('تم تعديل القيمة');
  }

  Widget _prevRow(String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 1),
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
          style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800),
        ),
      ],
    ),
  );

  /// حذف قيد — delRec بعدّاد dcConfirm نوع السجلات.
  Future<void> _deleteEntry(JMap e) =>
      runExclusive(this,'_deleteEntry',()=>_deleteEntryImpl(e));

  Future<void> _deleteEntryImpl(JMap e) async {
    // م119 — حذف السجلات صلاحية مستقلة.
    if (!gateStaff(context, 'records.delete')) return;
    final ok = await confirmDelete(
      context,
      config: ref.read(appConfigProvider),
      type: 'rec',
      title: 'حذف السجل',
      msg: 'هل أنت متأكد من حذف هذا السجل؟',
    );
    if (!ok || !mounted) return;
    final touched = deleteEntryCascade(
      ref.read(reposProvider),
      ref.read(appConfigProvider),
      id: '${e['id']}',
      source: e['_kind'] == 'p' ? 'p' : 'r',
    );
    if (touched == 0) {
      _snackMsg('تعذّر مطابقة السجل بأمان. راجع الدفعات المرتبطة به.');
      return;
    }
    ref.read(patientsRevProvider.notifier).state++;
    ref.read(financeRevProvider.notifier).state++;
    setState(() {});
    _snackMsg('تم حذف السجل');
  }

  void _snackMsg(String msg) => showAppToast(context, msg);

  // ══════════════════════════════════════════════════════════════════════
  //  م383 — رقمُ الملفّ في الترويسة
  //
  //  ## لماذا المنحُ **عند الطلب** لا تلقائياً عند إنشاء المريض
  //
  //  قِيس أنّ التطبيقَ **لا يملك شاشةَ «إضافة مريض» إطلاقاً**: المريضُ يولد
  //  ضمنياً في `record_saver` عند أوّلِ حفظِ سجلّ — وهو مسارٌ يجري داخل
  //  معاملةٍ **يكتب فيها المالُ**. ووضعُ مسحِ «أعلى تسلسل» على كلِّ حفظِ
  //  سجلٍّ يثقّل أسخنَ مسارٍ في التطبيق ويقرّب الميزةَ من المال بلا داعٍ.
  //
  //  ⇒ الرقمُ يُمنح **حين يُطلب** (فتحُ الملفِّ ولمسُ الزرّ)، فتبقى الميزةُ
  //  **صفرَ مساسٍ** بمسار الحفظ والمال. ولا ترقيمَ جماعيَّ للقدامى.
  // ══════════════════════════════════════════════════════════════════════
  List<Widget> _fileCodeLine(Map<String, Object?>? patient) {
    final code = normalizeFileCode('${patient?['file_code'] ?? ''}');
    // التحرير اليدوي متعمد أن يكون نقراً مزدوجاً: لا زر تحرير ظاهر داخل الهوية.
    // هدف الرمز وحده يستقبل النقر المزدوج؛ زر الطباعة فعل مستقل بنقرة واحدة.
    if (code != null) {
      final codeText = Text(
        // م409 — يعزل الرمز اللاتيني/الرقمي عن اتجاه بطاقة المعلومات RTL.
        // صف الخلية كله يعالج بـFittedBox الأب؛ لا نقطع رمزاً صحيحاً بنقاط.
        '\u202A$code\u202C',
        maxLines: 1,
        overflow: TextOverflow.clip,
        softWrap: false,
        textDirection: TextDirection.ltr,
        style: TextStyle(
          fontSize: _identityValueFontSize,
          fontWeight: _identityValueFontWeight,
          color: GlassColors.of(context).brandIcon,
        ),
      );
      final editTarget = Semantics(
        hint: 'اضغط مرتين لتعديل رقم الملف',
        child: GestureDetector(
          key: const Key('pp-file-code-edit-target'),
          behavior: HitTestBehavior.opaque,
          onDoubleTap: _editFileCodeManually,
          child: codeText,
        ),
      );
      return [
        editTarget,
        const SizedBox(width: 3),
        IconButton(
          key: const Key('pp-file-code'),
          tooltip: 'طباعة بطاقة الملف',
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints.tightFor(width: 32, height: 32),
          visualDensity: VisualDensity.compact,
          onPressed: () => showFileCodeCard(context, code),
          icon: Icon(
            Icons.print_rounded,
            size: 17,
            color: GlassColors.of(context).brandIcon,
          ),
        ),
      ];
    }
    if (patient == null) return const [];
    return [
      Semantics(
        hint: 'اضغط مرتين لإدخال رقم ملف يدوياً',
        child: GestureDetector(
          key: const Key('pp-file-code-edit-target'),
          behavior: HitTestBehavior.opaque,
          onDoubleTap: _editFileCodeManually,
          child: TextButton(
            key: const Key('pp-file-code-assign'),
            onPressed: _assignFileCode,
            style: TextButton.styleFrom(
              padding: EdgeInsets.zero,
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text('منح رقم ملف'),
          ),
        ),
      ),
    ];
  }

  /// م388 — يفتح بطاقةَ الإدخالِ اليدويّ (منحاً أو تعديلاً).
  ///
  /// 🔴 المنطقُ كلُّه في `file_code_manual.dart` **مشتركاً بين المنصّتين**:
  /// هذه الشاشةُ هي نفسُها على الهاتف والمكتب (`PostLoginGate` مدخلٌ وحيد)،
  /// فربطُها هنا يفي تحقّقَ م240 بلا نسخِ منطقٍ لكلِّ منصّة.
  void _editFileCodeManually() {
    if (_blockSharedWrite()) return; // م-عزل: صفُّ المريض للعرض فقط
    final row = _patientRow(ref.read(reposProvider));
    final exact = '${row?['id'] ?? ''}'.trim();
    if (exact.isEmpty) {
      _snackMsg(
        'تعذّر تحديد ملف المريض بأمان — أغلق الملف وافتحه من القائمة ثم حاول',
      );
      return;
    }
    showManualFileCodeSheet(
      context,
      ref,
      patientId: exact,
      onChanged: () {
        if (mounted) setState(() {});
      },
    );
  }

  /// م383 — يمنح المريضَ رقمَ ملفٍّ ويخبر المستخدمَ بالنتيجة.
  ///
  /// 🔴 كلُّ مسارٍ هنا **يقول شيئاً**: النجاحُ يعرض الرقم، والفشلُ يشرح
  /// السببَ ويعطي مخرجاً. زرٌّ يُضغط فلا يحدث شيءٌ هو العطبُ الذي مُنع.
  void _assignFileCode() {
    if (_blockSharedWrite()) return; // م-عزل: صفُّ المريض للعرض فقط
    final repos = ref.read(reposProvider);
    // بصمةُ الجهاز نفسِه (لا الحساب): المطلوبُ أن يفترق **جهازان**.
    // وتعذُّرُ قراءتها يعطي سلسلةً فارغةً ⇒ لاحقةٌ ثابتةٌ مشتركة، وذاك
    // مقبولٌ لأنّ كشفَ التعارض في البحث يمسك ما ينجو منها.
    final fingerprint = HardwareId.raw ?? '';
    // 🔴 م390 — **المعرّفُ من الصفِّ نفسِه لا من الاسم**: مع هويّة الهاتف
    //  يكون `p:<هاتف>:<اسم>`، والمنحُ بالاسم يخاطب صفّاً لا وجودَ له.
    final row = _patientRow(repos);
    final pid = '${row?['id'] ?? ''}'.trim();
    if (pid.isEmpty) {
      _snackMsg(
        'تعذّر تحديد ملف المريض بأمان — أغلق الملف وافتحه من القائمة ثم حاول',
      );
      return;
    }
    try {
      final code = repos.patients.assignFileCode(pid, fingerprint: fingerprint);
      if (code == null) {
        _snackMsg(
          'تعذّر منح رقم ملف — أعد فتح الملف وحاول مرة أخرى، '
          'وإن تكرر فأبلغ الدعم',
        );
        return;
      }
      ref.read(patientsRevProvider.notifier).state++;
      setState(() {});
      _snackMsg('رقم الملف: $code');
    } on SubscriptionReadOnlyException {
      // 🔴 م390 — كان هذا يسقط في `catch` عامٍّ فيقول «تحقق من مساحة
      //  الجهاز» — سببٌ خاطئٌ تماماً وبلا مخرج. بلّغ المالكُ عنه بصورة.
      _snackMsg(
        'الاشتراك منتهٍ والتطبيق في وضع القراءة — جدّد الاشتراك '
        'ليعود منح الأرقام. والقراءة والتصدير يعملان الآن',
      );
    } on ClinicReadonlyException {
      _snackMsg(
        'هذه العيادة غير مفعّلة في خطتك فلا تُقبل الكتابة عليها — '
        'فعّلها من الاشتراك أو ارفع خطتك، ثم أعد المحاولة',
      );
    } catch (_) {
      _snackMsg('تعذّر حفظ رقم الملف — أعد المحاولة، وإن تكرر فأبلغ الدعم');
    }
  }

  /// المعلومات الطبية — نفس محرر الرئيسية على config.patientMedical.
  Future<void> _openMedical() async {
    // م121 — حارس دفاعي: المعلومات الطبية بصلاحيتها.
    if (!gateStaff(context, 'patients.medical')) return;
    final cfg = ref.read(appConfigProvider);
    // م96 — عزل هوياتي كامل: عيادة + هاتف (لا قراءة عارية بالاسم).
    final saved = _medical(cfg);
    final address =
        widget.patientId.isNotEmpty &&
            _byId.readMedical(cfg['patientMedical'], clinic) != null
        ? _byId
        : _settingsAddress;
    final target = (
      widget.patientId,
      name,
      clinic,
      ref.read(accountEpochProvider),
      ref.read(reposProvider),
    );
    final result = await showMedicalInfoDialog(
      context,
      readOnly: ref.read(subscriptionReadOnlyProvider) || _sharedReadOnly ||
          ref.read(membershipProvider).membership?.isClinicScoped == true,
      patientName: name,
      initial: saved is Map ? Map<String, Object?>.from(saved) : const {},
      conditions: medConditionsOf(cfg),
    );
    if (result == null ||
        !mounted ||
        target !=
            (
              widget.patientId,
              name,
              clinic,
              ref.read(accountEpochProvider),
              ref.read(reposProvider),
            ) ||
        _blockSharedWrite() || !gateStaff(context, 'patients.medical')) {
      return;
    }
    final repos = ref.read(reposProvider);
    final cur = Map<String, Object?>.from(ref.read(appConfigProvider));
    // م96 — الكتابة لمفتاح الهوية (اسم|عيادة|هاتف) وحده.
    repos.settings.set('app.config', {
      ...cur,
      'patientMedical': medicalScopedWrite(
        cur['patientMedical'],
        address.name,
        clinic,
        address.phone,
        result,
        rowPhone: address.phone,
      ),
    });
    ref.read(configRevProvider.notifier).state++;
    _snackMsg('تم حفظ المعلومات الطبية');
  }

  /// طباعة ملف المريض — قالب الأصل الكامل (الشعار + بيانات المريض +
  /// سجل الخدمات والمدفوعات + المجاميع + التواقيع + التذييل).
  /// م235 — `hideRemaining` نسخةٌ ثانيةٌ من نفسِ الورقة بلا عمودِ الدين
  /// وبلا صندوقِ «الرصيد المتبقي». لا مسارَ حسابٍ ثانياً: نفسُ الصفوف
  /// ونفسُ المجاميع، والفرقُ في العرض وحدَه.
  bool _preparingPdf = false;
  Future<void> _printPatientSummary({bool hideRemaining = false}) async {
    if (_preparingPdf) return;
    if (!staffAllowed('print')) {
      _snackMsg('الطباعة والمشاركة تتطلبان صلاحية من الإدارة');
      return;
    }
    _preparingPdf = true;
    try {
      _snackMsg('جارٍ إعداد ملف PDF…');
      await _preparePatientPdf(hideRemaining);
    } catch (_) {
      if (mounted)
        _snackMsg('تعذّر إعداد التقرير أو فتح الطباعة. أعد المحاولة.');
    } finally {
      _preparingPdf = false;
    }
  }

  Future<void> _preparePatientPdf(bool hideRemaining) async {
    if (ref.read(membershipProvider).membership?.isClinicScoped == true &&
        !ref.read(clinicSectionAllowedProvider(ClinicSection.finance))) {
      _snackMsg('طباعة التقرير المالي تحتاج صلاحية الحسابات');
      return;
    }
    final printGeneration = ++_printRequestGeneration;
    final pages = _pages;
    if (pages != null) {
      final complete = await pages.preparePrint();
      if (!mounted ||
          printGeneration != _printRequestGeneration ||
          !identical(pages, _pages)) {
        return;
      }
      if (!complete) {
        _snackMsg(
          'تعذّر التحقق من جميع صفحات الملف للطباعة. تحقق من الاتصال ثم أعد المحاولة.',
        );
        return;
      }
    }
    final cfg = ref.read(appConfigProvider);
    final cur = ref.read(currencyProvider);
    final repos = ref.read(reposProvider);
    final PatientReadScope scope;
    final MoneyTables tbPrint;
    final String printIdentity;
    try {
      scope = _patientProfileReadScope(repos);
      tbPrint = readProfilePrintTables(repos, scope);
      printIdentity = readProfileEffectiveIdentity(repos, scope, tables: tbPrint);
    } catch (_) {
      if (mounted && printGeneration == _printRequestGeneration) {
        _snackMsg('تعذّرت قراءة الملف المحلي كاملاً؛ لم تُنشأ ورقة جزئية');
      }
      return;
    }
    var fence = PatientProfileExportFence(
      repositories: repos, scope: scope, targetKey: _printTargetKey,
    );
    final originEpoch = ref.read(accountEpochProvider);
    final operatorId = ref.read(currentStaffProvider)?['id'];
    final medicalAllowed = staffAllowed('patients.medical');
    final phonesAllowed = staffAllowed('patients.phones');
    final originalPatient = _patientRow(repos);
    // SQLite total_changes() also counts unrelated writes such as sync
    // receipts and audit events. Rebind only to an identical patient report.
    bool check() {
      if (!mounted ||
          printGeneration != _printRequestGeneration ||
          !identical(ref.read(reposProvider), repos) ||
          originEpoch != ref.read(accountEpochProvider) ||
          operatorId != ref.read(currentStaffProvider)?['id'] ||
          phonesAllowed != staffAllowed('patients.phones') ||
          medicalAllowed != staffAllowed('patients.medical') ||
          !staffAllowed('print') ||
          (ref.read(membershipProvider).membership?.isClinicScoped == true &&
              !ref.read(clinicSectionAllowedProvider(ClinicSection.finance))))
        return false;
      if (_permitsPrint(fence, printGeneration)) return true;
      final fresh = _patientProfileReadScope(repos);
      if (!_samePatientReadTarget(scope, fresh) ||
          fence.targetKey != _printTargetKey ||
          jsonEncode(cfg) != jsonEncode(ref.read(appConfigProvider)) ||
          jsonEncode(originalPatient) !=
              jsonEncode(repos.patients.getById(scope.patientId)))
        return false;
      final now = readProfilePrintTables(repos, fresh);
      if (jsonEncode([tbPrint.records, tbPrint.prosthetics, tbPrint.debts]) !=
          jsonEncode([now.records, now.prosthetics, now.debts]))
        return false;
      fence = PatientProfileExportFence(
        repositories: repos,
        scope: fresh,
        targetKey: _printTargetKey,
      );
      return _permitsPrint(fence, printGeneration);
    }

    bool verifySource() {
      try {
        if (check()) return true;
      } catch (_) {}
      if (mounted && printGeneration == _printRequestGeneration) {
        _snackMsg('تغيّرت بيانات الملف أو صلاحيات الوصول. أعد فتح التقرير.');
      }
      return false;
    }

    if (!verifySource()) return;
    final printIdentityIndex = _identityIdx();
    final agg =
        patientForClinic(
          '${_patientRow(repos)?['name'] ?? name}',
          clinic,
          records: tbPrint.records,
          prosthetics: tbPrint.prosthetics,
          debts: tbPrint.debts,
          identity: printIdentity,
        ) ??
        PatientAgg(name);
    final debts = tbPrint.debts
        .where(
          (row) => rowMatchesIdentity(row, printIdentity, printIdentityIndex),
        )
        .toList();
    final records = tbPrint.records
        .where(
          (row) => rowMatchesIdentity(row, printIdentity, printIdentityIndex),
        )
        .toList();
    final prosthetics = tbPrint.prosthetics
        .where(
          (row) => rowMatchesIdentity(row, printIdentity, printIdentityIndex),
        )
        .toList();
    final entries = [
      // م448/هـ — تشمل صفوف دفعات الدين المرتبطة (isDebtPayment). كانت
      // تُستثنى هنا ثم يبقى أصل الدين المجمع 550 فقط؛ وهذا أصل العيب.
      ...records.map((r) => ({...r, '_kind': 'r'})),
      ...prosthetics.map((p) => ({...p, '_kind': 'p'})),
    ]..sort(byDateNewestFirst); // م114 — الأحدث أعلى في الطباعة أيضاً.

    final phone = () {
      for (final e in agg.entries) {
        if (jsTruthy(e['phone'])) return '${e['phone']}';
      }
      return '';
    }();
    num analysisTotal = 0;
    for (final row in records) {
      if (jsTruthy(row['isAnalysis'])) analysisTotal += jsNumOr0(row['amount']);
    }

    // ══ م276/ز — 🔴 بطءُ الطباعة: عملٌ مكرَّرٌ بلا داعٍ لا خوارزميةٌ بطيئة ══
    //
    // بلاغُ المالك: «الطباعة… فيه بطء شوي». والقياسُ وجد ضربتين اجتماعُهما
    // يجعل الورقةَ تثقل مع كِبَر القاعدة لا مع كِبَر الملف:
    //
    //  ١) **مسحُ الديون لكلِّ صف**: الحلقةُ الداخلية `for (final d in debts)`
    //     تجعل الكلفةَ (عددُ صفوف المريض × عددُ ديون العيادة كلِّها) —
    //     ١٦٠٠ ديناً عند المالك، فملفٌ بأربعين صفاً = ٦٤ ألف مقارنة.
    //     والفهرسُ يُبنى **مرّةً** فتصير الكلفةُ خطّية.
    //
    //  ٢) 🔴 تُحضَّر الأسنانُ مرّةً واحدةً لكلِّ صف عبر `structuredTeeth`
    //     وتُستعمل نتيجتُها للمجموعات الربعية والشبكة الصليبية معاً؛ فلا نعيد
    //     حلَّ روابط الهوية والديون لنفس الصف مرتين.
    //
    // 🔴 ولا يُخالف هذا حارسَ م234 («ما يكتب يقرأ طازجاً»): التذكيرُ هنا
    // عمرُه **بناءُ ورقةٍ واحدة** ولا كتابةَ داخله — لا مخبأٌ يعمّر بين
    // النداءات، ولا صلةَ له بمسار `_openTeethSelector` الذي فرض تلك القاعدة.
    final debtByRecord = <Object?, JMap>{};
    final debtByPros = <Object?, JMap>{};
    for (final d in debts) {
      if (jsTruthy(d['recordId'])) {
        debtByRecord.putIfAbsent(d['recordId'], () => d);
      }
      if (jsTruthy(d['prostheticId'])) {
        debtByPros.putIfAbsent(d['prostheticId'], () => d);
      }
    }
    // م448 — recordId في installment هو رابط صف الدفعة الحقيقي. نحمله
    // برقم تسلسلي كي لا تتحول تفاصيل الدين إلى نص خدمة «دفعة دين».
    final installmentByRecordId = <Object?, ({JMap debt, JMap inst, int no})>{};
    for (final debt in debts) {
      final installments = (debt['installments'] as List? ?? const [])
          .whereType<Map>()
          .toList();
      for (var i = 0; i < installments.length; i++) {
        final inst = Map<String, Object?>.from(installments[i]);
        if (jsTruthy(inst['recordId'])) {
          installmentByRecordId[inst['recordId']] = (
            debt: debt,
            inst: inst,
            no: i + 1,
          );
        }
      }
    }
    final notation = ref.read(notationSystemProvider);
    List<({String q, int n, bool primary})> structuredTeeth(JMap row) => [
      for (final t in _teethStructured(row)) (q: t.q, n: t.n, primary: t.p),
    ];
    final rows =
        [
              for (final e in entries)
                // م448/هـ — أصل الدين ليس دفعة. حين يملك installments نعرض دفعاته
                // المرتبطة فقط، فلا يظهر صف «دين» المجمع بجانبها.
                if (!(jsTruthy(e['isDebt']) &&
                    // السجل العادي يربط بـrecordId، والتركيبة بـprostheticId.
                    // كان فحص recordId وحده يترك أصل تركيب الدين فيظهر 3,000/دين.
                    (((e['_kind'] == 'p'
                                    ? debtByPros[e['id']]
                                    : debtByRecord[e['id']])?['installments']
                                as List? ??
                            const [])
                        .isNotEmpty)))
                  () {
                    final isP = e['_kind'] == 'p';
                    final linkedInstallment = installmentByRecordId[e['id']];
                    final JMap? debt =
                        linkedInstallment?.debt ??
                        (isP ? debtByPros[e['id']] : debtByRecord[e['id']]);
                    final amount = jsNumOr0(isP ? e['total'] : e['amount']);
                    final paid = linkedInstallment == null
                        ? (debt != null ? jsNumOr0(debt['paidAmount']) : amount)
                        : jsNumOr0(linkedInstallment.inst['amount']);
                    // نداءٌ واحدٌ لكلِّ صف — والقائمتان أدناه تقرآن نتيجتَه.
                    final teeth = structuredTeeth(e);
                    return (
                      date:
                          '${linkedInstallment?.inst['incomeDate'] ?? linkedInstallment?.inst['date'] ?? e['date'] ?? ''}',
                      // الخدمة الأصلية، لا عنوان سجل الدفعة التقني.
                      service: linkedInstallment == null
                          ? '${e['service'] ?? 'تركيبة'}'
                          : '${linkedInstallment.debt['service'] ?? e['service'] ?? 'تركيبة'}',
                      // م104 — نفس تلخيص بطاقة الملف حرفياً في الورقة المطبوعة:
                      // مجموعات ربعية بالمدى، بنظام العرض المُزامَن.
                      teeth: summarizeTeethRefs(teeth, system: notation),
                      // م105 — الشبكة الصليبية عند تعدد الأرباع (تتقدم على المجموعات).
                      cross: toothCrossModel(teeth, system: notation),
                      payment:
                          '${linkedInstallment?.inst['payment'] ?? e['payment'] ?? ''}',
                      installment: linkedInstallment == null
                          ? ''
                          : '${linkedInstallment.no}',
                      paid: paid,
                      debt: debt != null ? jsNumOr0(debt['remaining']) : 0,
                    );
                  }(),
              // م448/ج — fallback **للسجل القديم فقط**: إن فقدت دفعة واحدة رابط
              // recordId، لا يملك المسار الطبيعي ما يطابقه فنطبع installments مباشرة.
              // الديون الحديثة المرتبطة لا تدخل هنا وتبقى بنتيجتها السابقة حرفياً.
              for (final debt in debts)
                if ((debt['installments'] as List? ?? const [])
                    .whereType<Map>()
                    .every((inst) => !jsTruthy(inst['recordId'])))
                  for (
                    var i = 0;
                    i < (debt['installments'] as List? ?? const []).length;
                    i++
                  )
                    () {
                      final raw = (debt['installments'] as List)[i];
                      if (raw is! Map) return null;
                      final inst = Map<String, Object?>.from(raw);
                      final paid = jsNumOr0(inst['amount']);
                      final before = [
                        for (var j = 0; j < i; j++)
                          if ((debt['installments'] as List)[j] is Map)
                            jsNumOr0(
                              ((debt['installments'] as List)[j]
                                  as Map)['amount'],
                            ),
                      ].fold<num>(0, (sum, value) => sum + value);
                      final remaining =
                          (jsNumOr0(debt['total']) - before - paid).clamp(
                            0,
                            double.infinity,
                          );
                      // م448/د — تحديد الأسنان محفوظ على أصل الدين (report). كل دفعة
                      // هي جزء من العلاج نفسه، فتأخذ الملخص/الشبكة نفسيهما بدل خلية —.
                      final debtTeeth = structuredTeeth(debt);
                      return (
                        date:
                            '${inst['incomeDate'] ?? inst['date'] ?? debt['date'] ?? ''}',
                        service: '${debt['service'] ?? 'تركيبة'}',
                        teeth: summarizeTeethRefs(debtTeeth, system: notation),
                        cross: toothCrossModel(debtTeeth, system: notation),
                        payment: '${inst['payment'] ?? debt['payment'] ?? ''}',
                        installment: '${i + 1}',
                        paid: paid,
                        debt: remaining,
                      );
                    }(),
            ]
            .whereType<
              ({
                String date,
                String service,
                List<ToothGroupLabel> teeth,
                ToothCrossModel? cross,
                String payment,
                String installment,
                num paid,
                num debt,
              })
            >()
            .toList()
          ..sort((a, b) => b.date.compareTo(a.date));

    final fonts = await loadPdfBrand(ref);
    if (!verifySource()) return;
    // v50 — شعار أبيض/أسود في الورقة الرسمية (تحويل رمادية قبل البناء).
    pdfLogoBytes = await grayscalePngBytes(pdfLogoBytes);
    if (!verifySource()) return;
    // v50 — المعلومات الطبية المحفوظة تُطبع فوق الجدول (م96: مفتاح الهوية).
    final med = !staffAllowed('patients.medical') ? null : _medical(cfg);
    final bytes = await patientFilePdf(
      fonts,
      centerName: '${jsOr(cfg['centerName'], 'عيادة الأسنان')}',
      patientName: name,
      // م446 — QR الترويسة يأخذ رقم الملف نفسه (لا يعيد اشتقاق هوية/اسم).
      patientFileCode: '${_patientRow(repos)?['file_code'] ?? ''}',
      // م127 — فحص المنظومة: الهاتف محجوب بالشاشة فيُحجب بالطباعة أيضاً.
      phone: staffAllowed('patients.phones') ? phone : '—',
      visitCount: agg.visitCount,
      currency: cur,
      reportDate: getCurrentDate(),
      rows: rows,
      // م451 — مصدر الإجمالي هو ما طُبع فعلياً: لا يمكن لأصل دين تركيب
      // أن يدخل مع دفعاته حتى لو عاد مسار صف جديد مستقبلاً. التحاليل فقط
      // تضاف خارج هذه الصفوف كما كانت.
      totalServices:
          rows.fold<num>(0, (sum, row) => sum + row.paid) + analysisTotal,
      totalPaid:
          rows.fold<num>(0, (sum, row) => sum + row.paid) + analysisTotal,
      totalRemaining: agg.debtRemaining,
      hideRemaining: hideRemaining,
      medical: med is Map ? Map<String, Object?>.from(med) : null,
    );
    if (!verifySource()) return;
    final readyHook = ref.read(patientProfilePdfReadyHookProvider);
    if (readyHook != null) await readyHook(rows.length);
    if (!verifySource()) return;
    final exporter = ref.read(patientProfilePdfExporterProvider);
    // No asynchronous gap is allowed between this fresh check and export.
    if (!mounted || !verifySource()) return;
    final msg = await exporter(
      bytes: bytes,
      filename: hideRemaining ? 'patient_${name}_no_debt.pdf' : 'patient_$name.pdf',
      patientName: name,
      context: context,
    );
    if (mounted) _snackMsg(msg);
  }

  String get _printTargetKey => [
    widget.patientId, name, clinic, widget.identity,
  ].map((part) => '${part.length}:$part').join();

  bool _permitsPrint(PatientProfileExportFence fence, int generation) {
    if (!mounted || generation != _printRequestGeneration) return false;
    try {
      final current = ref.read(reposProvider);
      return fence.permits(
        repositories: current,
        scope: _patientProfileReadScope(current),
        targetKey: _printTargetKey,
        permitted: staffAllowed('print'),
      );
    } catch (_) {
      return false;
    }
  }
}

class _Section extends StatelessWidget {
  const _Section({required this.title, required this.child, this.trailing});

  final String title;
  final Widget child;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 5,
                  height: 17,
                  decoration: BoxDecoration(
                    color: GlassColors.of(context).gold,
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    title,
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 13.5,
                      // م476 — brand900 الثابت كان 1.22 على السطح الداكن.
                      color: GlassColors.of(context).brandText,
                    ),
                  ),
                ),
                ?trailing,
              ],
            ),
            child,
          ],
        ),
      ),
    );
  }
}
