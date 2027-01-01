/// م164 — شاشة الحجوزات (النظام التقليدي) للهاتف — تصميم جديد كلياً للمس:
///   • رقائق العيادات أعلى الشاشة (عيادة واحدة ⇒ تُختار تلقائياً؛ التعدد ⇒
///     الاختيار إلزامي قبل أي حجز — لا استخدام لأول عيادة تلقائياً).
///   • شريط أيام أفقي (أسبوعان) بعدّادات المواعيد + زر «اليوم» + قفزة لأي
///     تاريخ — بدل التقويم الشهري الذي كان يستهلك معظم الشاشة.
///   • Timeline عمودي: الوقت يميناً وبطاقة (الاسم + الخدمة + شارة الحالة
///     اسماً ولوناً) وخط «الآن» في يوم اليوم والاستراحات ☕ بلون كهرماني.
///   • الضغط على بطاقة ⇒ ورقة إجراءات سريعة: اتصال/واتساب/SMS/دين بالمتبقي/
///     الحالة التالية بنقرة/تعديل/نسخ/إنهاء الزيارة/سجل المريض/إلغاء/لم
///     يحضر/حذف — بلا صفحات متتالية.
///   • معالج إضافة (موعد أو استراحة) بورقة سفلية واحدة: العيادة ← التاريخ ←
///     شبكة أوقات الدوام (المشغول والاستراحات معطلة) ← المريض ← الخدمة.
///   • دورة الحياة: إنهاء الزيارة يختم archivedOn وينقل الصف لقسم «أرشيف
///     اليوم» (لا ازدواج) ⇒ حذف تلقائي بعد يومين بشواهد قبور تمر بالمزامنة.
///   • القيم القديمة pending/scheduled تُقرأ «قادم»؛ الحفظ الجديد يبقى
///     'pending' للتوافق الخلفي الكامل مع الأجهزة القديمة.
/// الكتابة كلها عبر upsertLocal/delete ⇒ مختومة dirty وجاهزة للمزامنة.
library;

import 'booking_identity.dart';
import '../../data/audit/recycle_bin.dart';
import '../../app/payment_revision.dart';
import 'dart:async' show unawaited;
import 'dart:convert' show jsonDecode, jsonEncode;

import '../../core/theme/phone_glass_theme.dart';
import 'package:flutter/material.dart';
import '../../core/display_prefs.dart' show applyDisplayPrefs, k24Hour;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app/providers.dart';
import '../../core/utils/exclusive_action.dart';
import '../notifications/owner_booking_alerts.dart';
import '../../data/db/local_db.dart' show parseRowDataInPlace;
import '../../data/repositories/base_repository.dart' show BaseRepository;
import '../../data/repositories/repositories.dart' show Repositories;
// م212 — تنبيهُ العيادة المحميّة الموحّد (مصدرُه م210).
import '../settings/readonly_notice.dart'
    show blockedByReadOnly, showReadOnlyClinicNotice;
import '../staff/staff_gate.dart' show gateStaff;
import '../../core/utils/js_compat.dart';
import '../../core/utils/uid.dart';
import '../../core/widgets/double_confirm.dart';
import '../../data/repositories/patients_repository.dart' show clinicKeyFor;
import '../patients/patients_tab.dart'
    show patientSearchProvider, patientsRevProvider;

import 'recent_patient_name_field.dart';
import '../shell/app_shell.dart' show activeTabProvider;
import '../finance/finance_screen.dart' show financeRevProvider;
import 'appointments_table.dart' show apptArchivePurgeIds;
// م-مرحلة6 — نطاقٌ تاريخيٌّ + جلبُ الأسبوع البعيد + شارة «بانتظار الرفع».
import 'appointments_range.dart'
    show
        ApptPendingBadge,
        ApptWeekBanner,
        ApptWeekLoader,
        ApptWeekStatus,
        apptPendingUpload,
        apptPhoneRangeRowsProvider,
        apptPushAckBridgeProvider,
        apptUpcomingRowsProvider,
        kApptStripDays;
import '../../core/utils/week_start.dart'
    show addDaysYmd, weekStartWeekdayOf, weekStartYmd;
import 'appointments_logic.dart';
import 'booking_scope.dart';
import 'appt_lifecycle.dart' hide JMap;
import '../../core/widgets/app_toast.dart' show showAppToast;
import '../../core/theme/app_theme.dart' show BrandColors;

// Presentation-only status tones: keep lifecycle values and classic colors intact.
Color _glassApptStatusColor(BuildContext context, Object? raw) {
  if (!GlassColors.active(context)) return apptStatusColor(raw);
  return switch (normApptStatus(raw)) {
    'confirmed' => const Color(0xFF67E8F9),
    'arrived' => const Color(0xFFD8B4FE),
    'waiting' => GlassColors.of(context).orange,
    'in_treatment' => const Color(0xFFA5B4FC),
    'completed' => GlassColors.of(context).green,
    'cancelled' => GlassColors.of(context).red,
    'no_show' => const Color(0xFFF9A8D4),
    _ => GlassColors.of(context).goldLight,
  };
}

/// نبضة إعادة قراءة بعد كل كتابة موعد.
final apptRevProvider = StateProvider<int>((ref) => 0);

/// مسودة «موعد متابعة» القادمة من شاشة الإضافة (اسم/هاتف/خدمة/عيادة) —
/// توأم query {followup:'1', ...}. يستهلكها التبويب (أو شاشة الدور) مرة.
final followUpDraftProvider = StateProvider<JMap?>((ref) => null);

/// م171 — يوم الهبوط المطلوب عند فتح تبويب المواعيد (من مربع مواعيد
/// بطاقة المريض: «النقر يأخذني ليوم الحجز») — يُستهلك مرةً ثم يُصفَّر.
final apptGoDayProvider = StateProvider<String>((ref) => '');

/// الموعد المطلوب تركيزه عند الهبوط من ملف المريض (الهوية/الوقت/العيادة).
/// يستهلكه جدول الهاتف أو أسبوع المكتب مرةً واحدةً بعد تبديل الشاشة.
final apptGoFocusProvider = StateProvider<JMap?>((ref) => null);

/// نسخةٌ مؤقتة من موعد سطح المكتب، تُلصق بنقرة خانة في يوم/وقت جديدين.
final apptCopiedAppointmentProvider = StateProvider<JMap?>((ref) => null);

/// م171 — مسودة «حجز موعد» من سجل المريض {name, phone, clinic}: يفتح بها
/// المعالج معبأً (توأم مسودة المتابعة بلا وسمها) — تُستهلك ثم تُصفَّر.
final apptBookDraftProvider = StateProvider<JMap?>((ref) => null);

/// م164 — العيادة المختارة في شاشة الحجوزات (تبقى عبر التنقل بين التبويبات).
final apptClinicProvider = StateProvider<String>((ref) => '');

/// م173 — التبويب المفتوح في شاشة الحجز (0 الجدول، 1 أرشيف اليوم،
/// 2 القادمة) — يبقى عبر مغادرة التبويب والعودة إليه خلال الجلسة.
final apptViewTabProvider = StateProvider<int>((ref) => 0);

// ══════════ م470 — قراءاتٌ مقصورةٌ بدل `moneyTablesProvider` ══════════
//
// شاشاتُ الحجز كانت تراقب التاريخَ كلَّه (سجلاتٍ وتركيباتٍ وديوناً) لتقرأ
// منه ثلاثةَ أسئلةٍ ضيّقة: «الصفوفُ الحاملةُ موعداً» و«ديونُ هذه الأسماء»
// و«صفوفُ هذا الاسم». وعند شكلِ العشر سنين يكلّف ذلك ثوانيَ وجيجابايتين
// بعد كلِّ حفظ. فالقاعدةُ هنا: **SQL يُحضر مجموعةً أوسعَ مضمونةً، والمرشِّحُ
// الأصليُّ في Dart يُطبَّق عليها بلا تغيير** — فلا يتغيّر صفٌّ ولا قرش.
//
// وثلاثةُ شروطٍ تجعل «الأوسع» مضموناً لا مرجّحاً:
//   • `name` و`appointment` **في الكتلة وحدَها** (لا عمودَ بهما في الجداول
//     الثلاثة)، و`parseRowDataInPlace` يأخذهما منها ⇒ `json_extract` يرى
//     القيمةَ نفسَها التي يراها Dart.
//   • **الترتيبُ ترتيبُ `getAll()`** (مسحُ rowid): `phoneForName` والفرزُ
//     بالوقت ليسا مستقرَّين حتماً، فتغيّرُ ترتيبِ المدخل قد يغيّر المعروض.
//     ويُفرز في Dart لا بـ`ORDER BY rowid` — مقيسٌ: المخطِّطُ يُسقط الفهرسَ
//     الجزئيَّ حينها ويمسح الجدولَ كلَّه ليتجنّب الفرز.
//   • أيُّ خطأٍ في القراءة المقصورة (كتلةٌ تالفةٌ منعت بناءَ الفهرس في
//     الهجرة) ⇒ **الجدولُ الكاملُ كما كان**، لا نتيجةٌ ناقصة.

/// م470 — نصٌّ سليمُ الترميز (لا نصفَ بديلٍ يتيم).
///
/// SQLite يفكّ `"\ud800"` في الكتلة إلى بايتاتٍ غيرِ صالحة، ومعاملُ Dart
/// يُرمَّز بديلاً (U+FFFD) ⇒ لا تطابقَ في SQL مع أنّ Dart يطابق. مقيسٌ في
/// اختبار م470. فالاسمُ المعيبُ يسقط إلى الجدول الكامل.
bool _m470WellFormed(String s) {
  for (var i = 0; i < s.length; i++) {
    final c = s.codeUnitAt(i);
    if (c >= 0xD800 && c <= 0xDBFF) {
      if (i + 1 < s.length) {
        final d = s.codeUnitAt(i + 1);
        if (d >= 0xDC00 && d <= 0xDFFF) {
          i++;
          continue;
        }
      }
      return false;
    }
    if (c >= 0xDC00 && c <= 0xDFFF) return false;
  }
  return true;
}

/// م470 — صفوفُ [repo] المطابقةُ لأيٍّ من [wheres] (كلٌّ بمعاملاته)، مفكوكةً
/// **بترتيب rowid** — أو `null` عند أيِّ خطأٍ فيعود المستدعي للجدول الكامل.
List<JMap>? _m470Rows(
  BaseRepository repo,
  List<(String, List<Object?>)> wheres,
) {
  try {
    final db = repo.db;
    final oc = db.ownerClause();
    final rows = <JMap>[];
    for (final (where, params) in wheres) {
      rows.addAll(
        db.query(
          'SELECT rowid AS _m470_rid, * FROM ${repo.tableName} '
          'WHERE _deleted = 0 AND $where${oc.sql}',
          [...params, ...oc.params],
        ),
      );
    }
    rows.sort(
      (a, b) => (a['_m470_rid'] as int).compareTo(b['_m470_rid'] as int),
    );
    return [for (final r in rows) parseRowDataInPlace(r..remove('_m470_rid'))];
  } on Exception {
    return null;
  }
}

/// م470 — مدخلُ `buildApptMap` من [repo]: الصفوفُ التي في كتلتها
/// `appointment` غيرُ فارغ (فهرسٌ جزئيٌّ `idx_*_jappt`).
///
/// أوسعُ مضمون: `buildApptMap` لا يأخذ إلا `jsTruthy(r['appointment'])`،
/// والقيمةُ الصادقةُ ليست `null` قطعاً ⇒ `json_extract` ليس NULL.
List<JMap> apptFlaggedRows(BaseRepository repo) =>
    _m470Rows(repo, [
      ("json_extract(data, '\$.appointment') IS NOT NULL", const []),
    ]) ??
    repo.getAll();

/// م470 — صفوفُ [repo] التي `name` في كتلتها **يساوي حرفياً** أحدَ [names].
///
/// أوسعُ مضمون لكلِّ مرشِّحٍ يطابق `r['name'] == name` (`getPatientDebt`
/// و`phoneForName` وآخرُ خدمة): نصٌّ يساوي نصّاً في Dart ⇔ بايتاتُ UTF-8
/// نفسُها في SQL. وعمداً **بلا `trim`** — بخلاف `getByBlobNames` الذي
/// يقصّ المسافات فيُسقط ديْنَ «علي » عن صاحب الموعد «علي ».
List<JMap> apptRowsForNames(BaseRepository repo, Iterable<String> names) {
  final want = names.toSet().toList();
  if (want.isEmpty) return const [];
  if (!want.every(_m470WellFormed)) return repo.getAll();
  const chunk = 500; // حدُّ متغيّرات SQLite
  return _m470Rows(repo, [
        for (var i = 0; i < want.length; i += chunk)
          () {
            final slice = want.sublist(
              i,
              i + chunk > want.length ? want.length : i + chunk,
            );
            return (
              "json_extract(data, '\$.name') IN "
                  '(${List.filled(slice.length, '?').join(',')})',
              slice,
            );
          }(),
      ]) ??
      repo.getAll();
}

/// م470 — بذورُ اقتراحِ الأسماء: **أوّلُ صفٍّ لكلِّ قيمةِ `name` خام**
/// بترتيب rowid، مختزلاً إلى `{'name': القيمة}`.
///
/// `apptNameSuggestions` يبني مجموعةً مرتّبةً بأوّلِ ظهورٍ لكلِّ نصّ؛ وأوّلُ
/// ظهورٍ لأيِّ نصٍّ هو أصغرُ rowid في مجموعةِ قيمته الخام ⇒ البذورُ تعطي
/// المجموعةَ نفسَها بالترتيب نفسِه. والتجميعُ على **النصِّ الخام للقيمة**
/// (`->` يرجعه حرفياً، ومقيسٌ في اختبار م470) ثم `jsonDecode` في Dart —
/// فالقيمةُ مفكوكةٌ بمفكّك Dart نفسِه لا بمفكّك SQLite. والاسمُ الضبابيُّ
/// لا يُضيَّق بفهرس، فهذا مسحٌ بلا خرائطَ صفوفٍ لا قراءةٌ مقصورة.
///
/// و**`json_valid` قبل `->`** (داخل `CASE` ليُضمن الترتيب): SQLite يقبل
/// JSON5 (`{name:'x'}`) ويُرجع منه اسماً، بينما `jsonDecode` يرفضه فلا يرى
/// Dart فيه اسماً — مقيسٌ في اختبار م470. والكتلةُ التالفةُ تُتخطّى كما
/// يتخطّاها `parseRowDataInPlace`، لا تُسقط القراءةَ كلَّها إلى الجدول الكامل.
List<JMap> apptNameSeedRows(BaseRepository repo) {
  try {
    final db = repo.db;
    final oc = db.ownerClause();
    final rows = db.query(
      'SELECT MIN(rowid) AS rid, '
      "CASE WHEN json_valid(data) THEN data -> '\$.name' END AS tok "
      'FROM ${repo.tableName} '
      "WHERE _deleted = 0 AND typeof(data) = 'text'${oc.sql} GROUP BY tok",
      oc.params,
    );
    rows.sort((a, b) => (a['rid'] as int).compareTo(b['rid'] as int));
    return [
      for (final r in rows)
        if (r['tok'] != null) {'name': jsonDecode(r['tok'] as String)},
    ];
  } on Exception {
    return repo.getAll();
  }
}

/// م470 — الصفوفُ الحاملةُ موعداً من السجلات والتركيبات، لـ`buildApptMap`.
///
/// يراقب **نبضاتِ `moneyTablesProvider` الثلاثَ نفسَها** ⇒ يُبطَل في
/// اللحظات نفسِها (ومنها `apptRev` وحدَه — درسُ م231).
final apptFlaggedTablesProvider =
    Provider.autoDispose<({List<JMap> records, List<JMap> prosthetics})>((ref) {
      ref.watch(appointmentSourceRevision);
      ref.watch(apptRevProvider);
      final repos = ref.watch(reposProvider);
      final scope = ref.watch(clinicBookingScopeProvider);
      // Appointment flags must not reveal clinical rows without read access.
      final allowed = ref.watch(clinicSectionAllowedProvider(ClinicSection.patientsRecords));
      return (
        records: allowed ? scopeClinicBookingRows(apptFlaggedRows(repos.records), scope) : <JMap>[],
        prosthetics: allowed ? scopeClinicBookingRows(apptFlaggedRows(repos.prosthetics), scope) : <JMap>[],
      );
    });

/// م470 — مفتاحُ [apptDebtsForNamesProvider]: قائمةٌ مرتّبةٌ بلا تكرار،
/// بـJSON كي ترجع الأسماءُ حرفياً أيّاً كانت محارفُها.
String apptNamesKey(Iterable<String> names) =>
    jsonEncode(names.toSet().toList()..sort());

/// م470 — ديونُ أسماءٍ معروضةٍ بعينها (مفتاحُها [apptNamesKey]) بدل جدول
/// الديون كلِّه، ولنفس النبضات الثلاث.
final apptDebtsForNamesProvider = Provider.autoDispose
    .family<List<JMap>, String>((ref, key) {
      ref.watch(patientsRevProvider);
      ref.watch(financeRevProvider);
      ref.watch(apptRevProvider);
      final names = (jsonDecode(key) as List).cast<String>();
      if (!ref.watch(clinicSectionAllowedProvider(ClinicSection.finance))) return [];
      return scopeClinicBookingRows(
        apptRowsForNames(ref.watch(reposProvider).debts, names),
        ref.watch(clinicBookingScopeProvider),
      );
    });

/// م470 — دينُ صاحبِ موعدٍ عند فتح قائمته: `getPatientDebt` نفسُه على
/// ديونِ اسمه وحدَه (قراءةٌ لحظيةٌ كما كانت `ref.read` للجداول).
num apptPatientDebt(Repositories repos, String name, {Object? phone}) =>
    getPatientDebt(apptRowsForNames(repos.debts, [name]), name, phone: phone);

/// م470 — صفوفُ الأسماء لنموذجَي الحجز: تُقرأ عند أوّلِ حاجةٍ لكلِّ اسم ثم
/// تُحفظ طوالَ عمرِ النموذج (لقطةٌ كما كانت لقطةُ م220).
class ApptNameRows {
  ApptNameRows(this._repos);

  List<String> recent(List<String> clinics) =>
      recentBookingNames(_repos, clinics);
  Future<({String id, String phone})?> chooseFile(
    BuildContext context,
    String name,
  ) => chooseBookingFile(context, _repos, name);

  final Repositories _repos;
  final _byName =
      <
        String,
        ({List<JMap> records, List<JMap> prosthetics, List<JMap> debts})
      >{};
  ({List<JMap> records, List<JMap> prosthetics})? _seed;

  /// صفوفُ [name] حرفياً من الجداول الثلاثة، بترتيب `getAll()`.
  ({List<JMap> records, List<JMap> prosthetics, List<JMap> debts}) forName(
    String name,
  ) => _byName.putIfAbsent(
    name,
    () => (
      records: apptRowsForNames(_repos.records, [name]),
      prosthetics: apptRowsForNames(_repos.prosthetics, [name]),
      debts: apptRowsForNames(_repos.debts, [name]),
    ),
  );

  /// `phoneForName` نفسُه على صفوفِ الاسم.
  String phoneFor(String name, List<JMap> appointments) {
    final t = forName(name);
    return phoneForName(
      name,
      records: t.records,
      prosthetics: t.prosthetics,
      debts: t.debts,
      appointments: appointments,
    );
  }

  /// A1 — `phoneForName` بصفوفِ مواعيد الاسم وحدِه (idx_appts_patient)، لا
  /// الجدولِ كلِّه، وبترتيب الإدخال كـ`getAll()`.
  String phoneOf(String name) => phoneFor(
    name,
    _repos.appointments
        .getByPatientNameRowid(name)
        .cast<Map<String, Object?>>(),
  );

  /// بذورُ `apptNameSuggestions` ([apptNameSeedRows]) — عند أوّلِ حرفين.
  ({List<JMap> records, List<JMap> prosthetics}) get nameSeed => _seed ??= (
    records: apptNameSeedRows(_repos.records),
    prosthetics: apptNameSeedRows(_repos.prosthetics),
  );
}

class AppointmentsTab extends ConsumerStatefulWidget {
  const AppointmentsTab({
    super.key,
    this.dayOnly = false,
    this.initialDay,
    this.bookPreset,
  });

  /// م166 — وضع «يوم فقط»: جدول اليوم + زرا الإضافة والاستراحة فقط
  /// (بلا رأس ولا شريط أيام ولا أرشيف ولا قادمة) — لشاشة اليوم الكاملة.
  final bool dayOnly;

  /// اليوم الابتدائي (شاشة اليوم الكاملة تمرر يومها).
  final String? initialDay;

  /// م173 — مسودة حجزٍ تُفتح بها فوراً (شاشة الحجز الكاملة من بطاقة
  /// المريض): {name, phone, clinic} — تمريرٌ مباشر لا عبر المزوّد كي لا
  /// تخطفها نسخة التبويب الحية خلف البطاقة.
  final JMap? bookPreset;

  @override
  ConsumerState<AppointmentsTab> createState() => _AppointmentsTabState();
}

/// م173 — شاشة الحجز الكاملة (قرار المالك): «حجز موعد» من بطاقة المريض
/// أو ثلاث نقاطها يفتح نافذةً بملء الشاشة تستضيف واجهة الحجز نفسها
/// بمسودة معبأة — والرجوع/الإغلاق يعيد لبطاقة المريض حيث كانت.
class BookingFullScreen extends StatelessWidget {
  const BookingFullScreen({super.key, this.preset});

  /// مسودة {name, phone, clinic} — null يفتح الشاشة بلا معالج.
  final JMap? preset;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: GlassColors.of(context).paper,
      appBar: AppBar(
        title: const Text(
          'الحجز',
          style: TextStyle(fontSize: 15, fontWeight: FontWeight.w900),
        ),
        backgroundColor: GlassColors.of(context).brand,
        foregroundColor: GlassColors.of(context).goldLight,
      ),
      body: AppointmentsTab(bookPreset: preset),
    );
  }
}

/// م166 — شاشة اليوم الكاملة (هاتف): كل مواعيد يومٍ لعيادةٍ بشاشة مستقلة
/// بنفس البطاقات وورقة الإجراءات وزرّي الإضافة والاستراحة — بلا أرشيف
/// (قرار المالك). إعادة استعمال كاملة لمكوّن الحجوزات بوضع «يوم فقط».
class DayScheduleScreen extends ConsumerWidget {
  const DayScheduleScreen({super.key, required this.day});

  final String day;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final clinics = ref.watch(clinicsProvider);
    final clinic = clinics.length == 1
        ? clinics.first
        : ref.watch(apptClinicProvider);
    final label = clinic.isEmpty
        ? ''
        : ' — ${clinic == kNoClinic ? 'غير محددة' : clinic}';
    return Scaffold(
      appBar: AppBar(
        title: Text(
          '$day (${dayLabel(day)})$label',
          style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w800),
        ),
      ),
      body: AppointmentsTab(dayOnly: true, initialDay: day),
    );
  }
}

class _AppointmentsTabState extends ConsumerState<AppointmentsTab>
    with SingleTickerProviderStateMixin {
  String selectedDay = '';
  String _focusAppointmentId = '';
  final GlobalKey _focusAppointmentKey = GlobalKey();
  final GlobalKey _focusUpcomingKey = GlobalKey();
  final GlobalKey _focusArchiveKey = GlobalKey();

  /// م173 — متحكم التبويبات الثلاثة (الجدول/أرشيف اليوم/القادمة) بمؤشر
  /// منزلق وسحبٍ أفقي — الفهرس يُحفظ في المزوّد ليبقى خلال الجلسة.
  late final TabController _tabCtl;

  /// م173 — فلتر أرشيف اليوم (all/completed/cancelled/no_show).
  String _archFilter = 'all';

  /// م-مرحلة6 — مرساةُ شريط الأيام: الشريطُ أسبوعان تقويميان (سبت→جمعة)
  /// يبدآن بأسبوع المرساة. النقرُ داخل الشريط لا يزحزحه.
  String _stripAnchor = '';

  /// م-مرحلة6 — بداية الشريط المحسوبة في آخر بناء (يقرؤها الشريط).
  String _curStripStart = '';

  /// م-مرحلة6 — أسبوعُ اليوم المختار وحالةُ تحميله (لافتة «غير محمّل»).
  String _curFocusWeek = '';
  ApptWeekStatus _curWeekStatus = ApptWeekStatus.idle;

  /// م-مرحلة6 — منسّقُ جلب الأسبوع البعيد (أسبوعٌ واحدٌ عند الطلب).
  final ApptWeekLoader _weekLoader = ApptWeekLoader();

  @override
  void initState() {
    super.initState();
    selectedDay = widget.initialDay ?? getCurrentDate();
    _tabCtl = TabController(
      length: 3,
      vsync: this,
      initialIndex: widget.dayOnly
          ? 0
          : ref.read(apptViewTabProvider).clamp(0, 2),
    );
    _tabCtl.addListener(() {
      if (!widget.dayOnly && !_tabCtl.indexIsChanging) {
        ref.read(apptViewTabProvider.notifier).state = _tabCtl.index;
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // م173 — مسودة شاشة الحجز الكاملة (من بطاقة المريض): فتح المعالج
      // معبأً مباشرةً — تمريرٌ مباشر بلا مزوّد.
      final bp = widget.bookPreset;
      if (bp != null) {
        final clinic = '${bp['clinic'] ?? ''}';
        if (clinic.isNotEmpty) {
          ref.read(apptClinicProvider.notifier).state = clinic;
        }
        if (jsTruthy(bp['name'])) {
          _openWizard(
            preset: {
              'name': bp['name'],
              'phone': bp['phone'],
              'clinic': clinic,
              'date': bp['date'],
            },
          );
        }
      }
      // م166 — شاشة اليوم لا تنظف الأرشيف ولا تخطف مسودة المتابعة.
      if (widget.dayOnly) return;
      _purgeOldArchive();
      _consumeFollowUpDraft();
      // م171 — الهبوط على يوم حجزٍ محدد ثم فتح معالجٍ معبأ إن وُجدت مسودة.
      _consumeGoDay();
      _consumeBookDraft();
    });
  }

  @override
  void dispose() {
    _tabCtl.dispose();
    super.dispose();
  }

  void _selectDay(String day) {
    setState(() {
      selectedDay = day;
      _focusAppointmentId = '';
    });
  }

  /// م-مرحلة6 — بداية شريط الأيام: أسبوعان تقويميان يبدآن بالسبت (إعداد
  /// `weekStart`) ويحويان اليومَ المختار. يومٌ داخل الشريط لا يزحزحه؛ والقفزُ
  /// خارجه (منتقي التاريخ/«اليوم»/هبوطٌ من ملف مريض) يرسيه على أسبوعه.
  String _stripStartFor(int startWeekday) {
    var start = weekStartYmd(
      _stripAnchor.isEmpty ? selectedDay : _stripAnchor,
      startWeekday: startWeekday,
    );
    final end = addDaysYmd(start, kApptStripDays - 1);
    if (_stripAnchor.isEmpty ||
        selectedDay.compareTo(start) < 0 ||
        selectedDay.compareTo(end) > 0) {
      _stripAnchor = selectedDay;
      start = weekStartYmd(selectedDay, startWeekday: startWeekday);
    }
    return start;
  }

  void _jumpToAppointment(String day, String id) {
    setState(() {
      selectedDay = day;
      _focusAppointmentId = id;
    });
    _tabCtl.animateTo(0);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = _focusAppointmentKey.currentContext;
      if (!mounted || target == null) return;
      unawaited(
        Scrollable.ensureVisible(
          target,
          duration: const Duration(milliseconds: 320),
          curve: Curves.easeOutCubic,
          alignment: .42,
        ),
      );
    });
  }

  /// م171 — الهبوط على يوم الحجز القادم من مربع مواعيد بطاقة المريض.
  void _consumeGoDay() {
    final go = ref.read(apptGoDayProvider);
    if (go.isEmpty || !mounted) return;
    ref.read(apptGoDayProvider.notifier).state = '';
    final focus = ref.read(apptGoFocusProvider);
    ref.read(apptGoFocusProvider.notifier).state = null;
    _focusAppointmentId = '${focus?['id'] ?? ''}';
    // Push links select the current list; patient-file links keep the
    // established day-schedule behavior when no target list is supplied.
    final list = focus?['list'];
    _tabCtl.index = list == 'archive' ? 1 : list == 'upcoming' ? 2 : 0;
    _archFilter = 'all';
    setState(() => selectedDay = go);
    if (_focusAppointmentId.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final target = switch (_tabCtl.index) {
          1 => _focusArchiveKey.currentContext,
          2 => _focusUpcomingKey.currentContext,
          _ => _focusAppointmentKey.currentContext,
        };
        if (!mounted || target == null) return;
        unawaited(
          Scrollable.ensureVisible(
            target,
            duration: const Duration(milliseconds: 320),
            curve: Curves.easeOutCubic,
            alignment: .42,
          ),
        );
      });
    }
  }

  /// م171 — فتح المعالج معبأً بمسودة حجزٍ من سجل المريض (الثلاث نقاط/
  /// بطاقة المريض) — اسمٌ وهاتفٌ وعيادةٌ جاهزة، بلا وسم متابعة.
  void _consumeBookDraft() {
    final draft = ref.read(apptBookDraftProvider);
    if (draft == null || !mounted) return;
    ref.read(apptBookDraftProvider.notifier).state = null;
    final clinic = '${draft['clinic'] ?? ''}';
    if (clinic.isNotEmpty) {
      ref.read(apptClinicProvider.notifier).state = clinic;
    }
    _openWizard(
      preset: {
        'patient_id': draft['patient_id'],
        'name': draft['name'],
        'phone': draft['phone'],
        'clinic': clinic,
        'date': draft['date'],
      },
    );
  }

  /// م164 — تنظيف الأرشيف: حذف المؤرشف الأقدم من يومين (شواهد قبور تمر
  /// بالمزامنة — توأم purgeOldDays في نظام الدور).
  void _purgeOldArchive() {
    final repos = ref.read(reposProvider);
    final ids = apptArchivePurgeIds(repos.appointments, getCurrentDate());
    for (final id in ids) {
      repos.appointments.delete(id);
      clearOwnerBookingCreated(ref, entity: 'appointments', bookingId: id);
    }
    if (ids.isNotEmpty) _bump();
  }

  /// مسودة المتابعة (goFollowUpAppt) — تفتح المعالج مسبق التعبئة بعيادة
  /// السجل الذي جاءت منه (م164).
  void _consumeFollowUpDraft() {
    final draft = ref.read(followUpDraftProvider);
    if (draft == null || !mounted) return;
    ref.read(followUpDraftProvider.notifier).state = null;
    final clinic = '${draft['clinic'] ?? ''}';
    if (clinic.isNotEmpty) {
      ref.read(apptClinicProvider.notifier).state = clinic;
    }
    _openWizard(
      followUp: true,
      preset: {
        'patient_id': draft['patient_id'],
        'name': draft['name'],
        'phone': draft['phone'],
        'service': draft['service'],
        'clinic': clinic,
        'notes': jsTruthy(draft['name'])
            ? 'متابعة — ${draft['service'] ?? ''}'
            : '',
      },
    );
  }

  void _bump() {
    ref.read(apptRevProvider.notifier).state++;
    if (mounted) setState(() {});
  }

  void _snack(String msg) => showAppToast(context, msg);

  Future<void> _launch(String url) =>
      launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);

  // ── قراءة الحالة المشتركة ──

  String get _clinic {
    final clinics = ref.read(clinicsProvider);
    if (clinics.length == 1) return clinics.first;
    final selected = ref.read(apptClinicProvider);
    final scoped = ref.read(membershipProvider).membership?.isClinicScoped == true;
    return scoped && !clinics.contains(selected) ? '' : selected;
  }

  // ── كتابة الحالات (دورة الحياة) ──

  void _setStatus(String id, String status) {
    // م191/ب-٢ — المواعيد كانت **بلا أي صلاحية**: أي موظفٍ يلغي موعداً أو
    // يعلّمه منتهياً. وهذه نقطة الاختناق الوحيدة لكل تغييرات الحالة.
    if (!gateStaff(context, 'appointments.manage')) return;
    final repos = ref.read(reposProvider);
    final a = repos.appointments.getById(id);
    if (a == null) return;
    final terminal = kTerminalStatuses.contains(status);
    repos.appointments.upsertLocal({
      ...a,
      'status': status,
      // ختم يوم الأرشفة عند الانتقال لحالة نهائية — يمسحه التراجع.
      'archivedOn': terminal ? getCurrentDate() : '',
      '_mod': jsNow(),
    });
    _bump();
  }

  void _finishVisit(String id) {
    _setStatus(id, 'completed');
    _snack('تم إنهاء الزيارة — انتقل الموعد لأرشيف اليوم');
  }

  Future<void> _deleteAppt(JMap a) =>
      runExclusive(this,'_deleteAppt',()=>_deleteApptImpl(a));

  Future<void> _deleteApptImpl(JMap a) async {
    // م191/ب-٢ — الحذف مفتاحٌ مستقل عن الإدارة (أشدّ من تغيير الحالة).
    if (!gateStaff(context, 'appointments.delete')) return;
    final ok = await confirmDelete(
      context,
      config: ref.read(appConfigProvider),
      type: 'appt',
      title: isBreakRow(a) ? 'حذف الاستراحة؟' : 'حذف الموعد نهائياً؟',
      msg: isBreakRow(a)
          ? '${jsOr(a['name'], 'استراحة')}'
          : 'المريض: ${a['name'] ?? '—'}',
    );
    if (!ok) return;
    final bookingId = '${a['id']}';
    recycleSingle(ref.read(reposProvider).appointments, bookingId);
    clearOwnerBookingCreated(ref, entity: 'appointments', bookingId: bookingId);
    _snack('تم الحذف');
    _bump();
  }

  void _goPatient(String? name) {
    if (name == null || name.isEmpty) return;
    ref.read(patientSearchProvider.notifier).state = name;
    ref.read(activeTabProvider.notifier).state = 'clinics';
  }

  // ═════════════════════════ البناء ═════════════════════════

  @override
  Widget build(BuildContext context) {
    ref.watch(apptRevProvider);
    ref.watch(apptClinicProvider);
    // م470 — الصفوفُ الحاملةُ موعداً وحدَها، لا التاريخُ كلُّه.
    final flagged = ref.watch(apptFlaggedTablesProvider);
    final cfg = ref.watch(appConfigProvider);
    applyDisplayPrefs(cfg);
    final centerName = ref.watch(centerNameProvider);
    final currency = ref.watch(currencyProvider);
    final clinics = ref.watch(clinicsProvider);
    final clinic = _clinic;
    final today = getCurrentDate();
    // م-مرحلة6 — **نطاقٌ تاريخيٌّ لا الجدولُ كلُّه** (كان `getAll()` عبر
    // `appointmentsTableProvider`): الأسبوع الحالي + أسبوعان + نافذةُ الشريط
    // التي انتقل إليها المستخدم، كلُّها بـ`getByDateRange`. مذكّرٌ بنبضة
    // `apptRev` كسابقه (م231) — نقرةُ يومٍ داخل الشريط لا تقرأ صفاً.
    final weekStartWd = weekStartWeekdayOf(cfg);
    final stripStart = _stripStartFor(weekStartWd);
    _curStripStart = stripStart;
    final appointments = ref.watch(apptPhoneRangeRowsProvider(stripStart));
    // عودةُ الاتصال تعيد محاولة أسبوعٍ «غير محمّل»؛ وإقرارُ الدفع يُسقط
    // شارة «بانتظار الرفع» فوراً.
    ref.watch(onlineProvider);
    ref.watch(apptPushAckBridgeProvider);
    // م-مرحلة6 — أسبوعُ اليوم المختار خارج التغطية المحلية ⇒ يُجلب **هو
    // وحده** من الخادم (لا الأسابيع بينه وبين اليوم).
    _curFocusWeek = weekStartYmd(selectedDay, startWeekday: weekStartWd);
    _curWeekStatus = _weekLoader.ensure(
      ref,
      _curFocusWeek,
      startWeekday: weekStartWd,
      onChanged: () {
        if (mounted) setState(() {});
      },
    );

    // م172 — وصول مسودة حجزٍ/يوم هبوطٍ والتبويب مفتوحٌ أصلاً (الزر
    // العائم في الصدفة أو بطاقة مريضٍ فوق نفس التبويب): استهلاكٌ فوري.
    ref.listen(apptBookDraftProvider, (prev, next) {
      if (next != null) _consumeBookDraft();
    });
    ref.listen(apptGoDayProvider, (prev, next) {
      if (next.isNotEmpty) _consumeGoDay();
    });
    final apptMap = buildApptMap(
      appointments: appointments,
      records: flagged.records,
      prosthetics: flagged.prosthetics,
    );

    // صفوف اليوم المختار للعيادة الحالية — مرتبةً بالوقت (بلا وقتٍ آخراً).
    // م164 — بعيادة واحدة لا فلترة: الصفوف القديمة بلا عيادة تخص العيادة
    // الوحيدة بداهةً (توافق خلفي كامل — لا موعد يختفي بعد التحديث).
    final filterKey = clinics.length <= 1 ? '' : clinic;
    final dayAll = filterByClinic([...?apptMap[selectedDay]], filterKey)
      ..sort((a, b) {
        final ta = hhmmToMinutes(a['time']) ?? 24 * 60;
        final tb = hhmmToMinutes(b['time']) ?? 24 * 60;
        return ta.compareTo(tb);
      });
    final (active, archived) = splitDayRows(dayAll);
    // م470 — الديونُ لا تُستشار إلا بأسماء صفوف `active` (ورقةُ الإجراءات
    // السريعة ← `getPatientDebt`) ⇒ ديونُ هذه الأسماء أوسعُ مضمون.
    final debts = ref.watch(
      apptDebtsForNamesProvider(
        apptNamesKey([for (final a in active) '${a['name'] ?? ''}']),
      ),
    );
    // م-مرحلة6 — «القادمة» من `getUpcoming` (اليوم فصاعداً) لا من نطاق
    // الشريط — فلا تتقلّص القائمةُ بتقلّص القراءة.
    final upMap = buildApptMap(
      appointments: ref.watch(apptUpcomingRowsProvider),
      records: flagged.records,
      prosthetics: flagged.prosthetics,
    );
    final upcoming = upcomingForClinic(upMap, filterKey, today: today);
    if (_focusAppointmentId.isNotEmpty &&
        !upcoming.any((a) => '${a['id']}' == _focusAppointmentId)) {
      // The ordinary upcoming preview is capped at twelve. The selected-day
      // window already holds a deep-linked row even beyond that preview (or
      // beyond the repository's 500-row future cap); include only that one.
      final focusedMap = buildApptMap(
        appointments: [
          for (final a in appointments)
            if ('${a['id']}' == _focusAppointmentId) a,
        ],
        records: const [],
        prosthetics: const [],
      );
      upcoming.insertAll(0,
        upcomingForClinic(focusedMap, filterKey, today: today));
    }
    final needClinic = clinics.length > 1 && clinic.isEmpty;
    Widget withAlerts(Widget child, Iterable<JMap> rows) =>
        OwnerBookingAlertsScope(
          entity: 'appointments',
          bookingIds: [
            for (final a in rows)
              if (a['_src'] != 'rec' && !isBreakRow(a)) '${a['id'] ?? ''}',
          ],
          revision: ref.watch(apptRevProvider),
          child: child,
        );

    // ── م166: وضع «يوم فقط» — الجدول وزرا الإضافة فقط (شاشة اليوم) ──
    if (widget.dayOnly) {
      final entries = active.isEmpty
          ? const <_TimelineEntry>[]
          : _timelineEntries(active, today);
      final dayCount = active.where((a) => !isBreakRow(a)).length;
      return withAlerts(
        ListView.builder(
          key: const Key('appointments-day-only'),
          padding: const EdgeInsets.fromLTRB(10, 10, 10, 24),
          itemCount: 2 + (active.isEmpty ? 1 : entries.length),
          itemBuilder: (context, i) {
            if (i == 0) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          key: const Key('appt-add-toggle'),
                          style: FilledButton.styleFrom(
                            backgroundColor: GlassColors.of(context).gold,
                            foregroundColor: GlassColors.of(context).brand900,
                            padding: const EdgeInsets.symmetric(vertical: 10),
                          ),
                          onPressed: () => _openWizard(),
                          icon: const Icon(Icons.add_rounded, size: 17),
                          label: const Text(
                            'إضافة موعد',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      OutlinedButton.icon(
                        key: const Key('appt-add-break'),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: (GlassColors.active(context)
                              ? GlassColors.of(context).orange
                              : (BrandColors.darkMode
                                    ? BrandColors.orangeText
                                    : const Color(0xFFB45309))),
                          side: BorderSide(
                            color: (GlassColors.active(context)
                                ? GlassColors.of(context).orange
                                : const Color(0xFFD97706)),
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 10,
                          ),
                        ),
                        onPressed: () => _openWizard(breakMode: true),
                        icon: const Icon(
                          Icons.free_breakfast_rounded,
                          size: 15,
                        ),
                        label: const Text(
                          'استراحة',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  // م-مرحلة6 — حالة الأسبوع غير المغطّى محلياً.
                  _weekBanner(),
                ],
              );
            }
            if (i == 1) {
              return Padding(
                padding: const EdgeInsets.fromLTRB(10, 8, 10, 4),
                child: Text(
                  '$dayCount موعد',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    color: GlassColors.of(context).brandText,
                  ),
                ),
              );
            }
            if (active.isEmpty) {
              return Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Center(
                    child: Text(
                      'لا مواعيد في هذا اليوم',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: GlassColors.of(context).mut2,
                      ),
                    ),
                  ),
                ),
              );
            }
            return _timelineEntryCard(
              entries[i - 2],
              debts,
              centerName,
              currency,
            );
          },
        ),
        active,
      );
    }

    // ── م173 — واجهة الحجز الجديدة (قرار المالك): رأسٌ بعنوان «الحجز»
    // يميناً ومحدد عيادةٍ كبير يساراً، وشريط ثلاثة تبويبات بمؤشر منزلق
    // (جدول المواعيد/أرشيف اليوم/المواعيد القادمة) بسحبٍ أفقي بينها —
    // كلُّ قسمٍ في تبويبه المستقل بدل قائمةٍ واحدة متراصة. ──
    return Column(
      key: const Key('appointments-tab'),
      children: [
        _headerBar(
          clinics,
          clinic,
          apptMap,
          today,
          hasUnassigned: hasUnassignedClinic(appointments),
        ),
        _tabsBar(archived.length, upcoming.length),
        Expanded(
          child: TabBarView(
            controller: _tabCtl,
            children: [
              withAlerts(
                _scheduleTabView(
                  needClinic,
                  clinics,
                  apptMap,
                  filterKey,
                  active,
                  debts,
                  centerName,
                  currency,
                  today,
                ),
                active,
              ),
              withAlerts(
                _archiveTabView(needClinic, clinics, archived),
                archived,
              ),
              withAlerts(
                _upcomingTabView(needClinic, clinics, upcoming, clinic),
                upcoming,
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// م173 — رأس شاشة الحجز: العنوان الكبير يميناً واختيار العيادة بخطٍّ
  /// كبير يساراً (بدل السطر الصغير) — ينقر فيفتح ورقة الاختيار.
  /// م220 — `hasUnassigned` يأتي محسوباً من القائمة المقروءة في `build`
  /// بدل مسحٍ ثانٍ كاملٍ لجدول المواعيد داخل `menuChildren` (وهي تُبنى
  /// بلا كسلٍ في كلِّ إعادةِ بناء). نفسُ الصفوف ⇒ نفسُ القرار.
  Widget _headerBar(
    List<String> clinics,
    String clinic,
    Map<String, List<JMap>> apptMap,
    String today, {
    required bool hasUnassigned,
  }) {
    final none = clinic.isEmpty;
    final label = none
        ? 'اختر العيادة'
        : clinic == kNoClinic
        ? 'غير محددة'
        : clinic;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 4),
      child: Row(
        children: [
          Icon(
            Icons.event_note_rounded,
            size: 19,
            color: GlassColors.of(context).goldDark,
          ),
          const SizedBox(width: 7),
          Expanded(
            child: Text(
              'الحجز',
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w900,
                color: GlassColors.of(context).brandText,
              ),
            ),
          ),
          if (clinics.length == 1)
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 190),
              child: Text(
                clinics.first,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w900,
                  color: (GlassColors.active(context)
                      ? GlassColors.of(context).brandText
                      : GlassColors.of(context).brandText),
                ),
              ),
            )
          else
            // م174 — قائمة منسدلة تنبثق تحت السهم مباشرةً (قرار المالك —
            // كانت ورقةً سفلية): نفس العناصر حرفياً بعدّاد مواعيد اليوم.
            MenuAnchor(
              style: MenuStyle(
                backgroundColor: WidgetStatePropertyAll(
                  GlassColors.of(context).surface,
                ),
                elevation: const WidgetStatePropertyAll(6),
                shape: WidgetStatePropertyAll(
                  RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                    side: BorderSide(color: GlassColors.of(context).line),
                  ),
                ),
              ),
              menuChildren: [
                for (final c in clinics) _clinicMenuItem(c, c, apptMap, today),
                if (hasUnassigned)
                  _clinicMenuItem(kNoClinic, 'غير محددة', apptMap, today),
              ],
              builder: (ctx, controller, _) => InkWell(
                key: const Key('appt-clinic-pill'),
                borderRadius: BorderRadius.circular(12),
                onTap: () =>
                    controller.isOpen ? controller.close() : controller.open(),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 2,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 170),
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w900,
                            color: none
                                ? GlassColors.of(context).goldDark
                                : (GlassColors.active(context)
                                      ? GlassColors.of(context).brandText
                                      : GlassColors.of(context).brandText),
                          ),
                        ),
                      ),
                      Icon(
                        Icons.expand_more_rounded,
                        size: 19,
                        color: none
                            ? GlassColors.of(context).goldDark
                            : (GlassColors.active(context)
                                  ? GlassColors.of(context).brandText
                                  : (GlassColors.active(context)
                                        ? GlassColors.of(context).brandText
                                        : GlassColors.of(context).brandText)),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// م174 — عنصر القائمة المنسدلة لعيادة: اختيارٌ بنقرة + عدّاد مواعيد
  /// اليوم (توأم صفوف الورقة السفلية السابقة بنفس المفاتيح حرفياً).
  Widget _clinicMenuItem(
    String value,
    String label,
    Map<String, List<JMap>> apptMap,
    String today,
  ) {
    final on = ref.read(apptClinicProvider) == value;
    final n = filterByClinic(
      [...?apptMap[today]],
      value,
    ).where((a) => !isBreakRow(a) && !isTerminalStatus(a['status'])).length;
    return MenuItemButton(
      key: Key('appt-clinic-$value'),
      onPressed: () => ref.read(apptClinicProvider.notifier).state = value,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 200),
        child: Row(
          children: [
            Icon(
              on
                  ? Icons.radio_button_checked_rounded
                  : Icons.radio_button_off_rounded,
              size: 17,
              color: on
                  ? (GlassColors.active(context)
                        ? GlassColors.of(context).brandText
                        : GlassColors.of(context).brand600)
                  : GlassColors.of(context).mut2,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: on ? FontWeight.w900 : FontWeight.w700,
                  color: on
                      ? (GlassColors.active(context)
                            ? GlassColors.of(context).brandText
                            : GlassColors.of(context).brandText)
                      : GlassColors.of(context).ink,
                ),
              ),
            ),
            Text(
              n > 0 ? '$n اليوم' : '—',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: n > 0
                    ? (GlassColors.active(context)
                          ? GlassColors.of(context).brandText
                          : GlassColors.of(context).brand600)
                    : GlassColors.of(context).mut2,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// م173 — شريط التبويبات الثلاثة بمؤشرٍ منزلق بهوية التطبيق (توأم
  /// تبويبات بطاقة المريض في الصورة المرجعية): النشط أخضر العلامة بخطٍّ
  /// سفلي منزلق، وغير النشط باهت — مع عدّادين للأرشيف والقادمة.
  Widget _tabsBar(int archCount, int upCount) {
    Widget tab(Key key, String label, int? count) => Tab(
      key: key,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
          if (count != null && count > 0) ...[
            const SizedBox(width: 4),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 5),
              decoration: BoxDecoration(
                color: GlassColors.of(context).gold.withValues(alpha: .18),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: GlassColors.of(context).gold.withValues(alpha: .45),
                ),
              ),
              child: Text(
                '$count',
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w800,
                  color: GlassColors.of(context).goldDark,
                ),
              ),
            ),
          ],
        ],
      ),
    );
    return Container(
      decoration: BoxDecoration(
        color: GlassColors.of(context).surface,
        border: Border(
          bottom: BorderSide(color: GlassColors.of(context).line, width: .8),
        ),
      ),
      child: TabBar(
        controller: _tabCtl,
        labelColor: GlassColors.of(context).brandText,
        unselectedLabelColor: GlassColors.of(context).mut,
        labelStyle: const TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w900,
        ),
        unselectedLabelStyle: const TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w700,
        ),
        indicatorColor: GlassColors.of(context).brand600,
        indicatorWeight: 3,
        indicatorSize: TabBarIndicatorSize.label,
        dividerColor: Colors.transparent,
        tabs: [
          tab(const Key('appt-tab-schedule'), 'جدول المواعيد', null),
          tab(const Key('appt-tab-archive'), 'أرشيف اليوم', archCount),
          tab(const Key('appt-tab-upcoming'), 'المواعيد القادمة', upCount),
        ],
      ),
    );
  }

  /// م173 — تبويب «جدول المواعيد»: شريط الأيام وأزرار الإضافة وجدول
  /// اليوم فقط (الأرشيف والقادمة انتقلا لتبويبيهما).
  Widget _scheduleTabView(
    bool needClinic,
    List<String> clinics,
    Map<String, List<JMap>> apptMap,
    String filterKey,
    List<JMap> active,
    List<JMap> debts,
    String centerName,
    String currency,
    String today,
  ) {
    final entries = (needClinic || active.isEmpty)
        ? const <_TimelineEntry>[]
        : _timelineEntries(active, today);
    final dayCount = active.where((a) => !isBreakRow(a)).length;
    final itemCount = needClinic
        ? 2
        : (2 + (active.isEmpty ? 1 : entries.length));

    return ListView.builder(
      key: const Key('appt-view-schedule'),
      // م165 — هوامش مشدودة: استغلال أفضل لعرض الهاتف.
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 84),
      itemCount: itemCount,
      itemBuilder: (context, i) {
        if (i == 0) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // م-مرحلة6 — حالة الأسبوع غير المغطّى محلياً (تحميل/غير محمّل).
              _weekBanner(),
              Card(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              '$selectedDay (${dayLabel(selectedDay)})',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w800,
                                color: GlassColors.of(context).brandText,
                              ),
                            ),
                          ),
                          IconButton(
                            key: const Key('appt-today'),
                            tooltip: 'اليوم',
                            visualDensity: VisualDensity.compact,
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(
                              minWidth: 32,
                              minHeight: 32,
                            ),
                            onPressed: () => _selectDay(today),
                            icon: Icon(
                              Icons.today_rounded,
                              size: 18,
                              color: GlassColors.of(context).brandIcon,
                            ),
                          ),
                          IconButton(
                            key: const Key('appt-jump-date'),
                            tooltip: 'الانتقال لتاريخ',
                            visualDensity: VisualDensity.compact,
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(
                              minWidth: 32,
                              minHeight: 32,
                            ),
                            onPressed: () async {
                              final init =
                                  DateTime.tryParse(selectedDay) ??
                                  DateTime.now();
                              final picked = await showDatePicker(
                                context: context,
                                initialDate: init,
                                firstDate: DateTime(2020),
                                lastDate: DateTime(2035),
                              );
                              if (picked != null) {
                                _selectDay(_ymd(picked));
                              }
                            },
                            icon: Icon(
                              Icons.calendar_month_rounded,
                              size: 18,
                              color: GlassColors.of(context).brandIcon,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 5),
                      SizedBox(
                        height: 58,
                        child: ListView.builder(
                          scrollDirection: Axis.horizontal,
                          itemCount: kApptStripDays,
                          itemBuilder: (_, idx) => _stripDay(
                            addDaysYmd(_curStripStart, idx),
                            apptMap,
                            filterKey,
                            today,
                          ),
                        ),
                      ),
                      const SizedBox(height: 7),
                      Row(
                        children: [
                          Expanded(
                            child: FilledButton.icon(
                              key: const Key('appt-add-toggle'),
                              style: FilledButton.styleFrom(
                                backgroundColor: GlassColors.of(context).gold,
                                foregroundColor: GlassColors.of(
                                  context,
                                ).brand900,
                                padding: const EdgeInsets.symmetric(
                                  vertical: 10,
                                ),
                              ),
                              onPressed: () => _openWizard(),
                              icon: const Icon(Icons.add_rounded, size: 17),
                              label: const Text(
                                'إضافة موعد',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          OutlinedButton.icon(
                            key: const Key('appt-add-break'),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: (GlassColors.active(context)
                                  ? GlassColors.of(context).orange
                                  : (BrandColors.darkMode
                                        ? BrandColors.orangeText
                                        : const Color(0xFFB45309))),
                              side: BorderSide(
                                color: (GlassColors.active(context)
                                    ? GlassColors.of(context).orange
                                    : const Color(0xFFD97706)),
                              ),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 9,
                                vertical: 10,
                              ),
                            ),
                            onPressed: () => _openWizard(breakMode: true),
                            icon: const Icon(
                              Icons.free_breakfast_rounded,
                              size: 15,
                            ),
                            label: const Text(
                              'استراحة',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        }

        if (i == 1) {
          if (needClinic) {
            return Card(
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: _clinicPrompt(clinics),
              ),
            );
          }
          // ── جدول اليوم (Timeline) — م165: بلا تكرار التاريخ (في الرأس) ──
          return Card(
            margin: const EdgeInsets.only(top: 4, bottom: 2),
            child: InkWell(
              key: const Key('appt-day-open'),
              borderRadius: BorderRadius.circular(12),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => DayScheduleScreen(day: selectedDay),
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        'مواعيد ${dayLabel(selectedDay)} — $dayCount موعد',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                          color: GlassColors.of(context).brandText,
                        ),
                      ),
                    ),
                    Icon(
                      Icons.open_in_full_rounded,
                      size: 14,
                      color: GlassColors.of(context).brandIcon,
                    ),
                  ],
                ),
              ),
            ),
          );
        }

        if (active.isEmpty) {
          return Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Center(
                child: Text(
                  'لا مواعيد في هذا اليوم',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: GlassColors.of(context).mut2,
                  ),
                ),
              ),
            ),
          );
        }

        return _timelineEntryCard(entries[i - 2], debts, centerName, currency);
      },
    );
  }

  /// م173 — تبويب «أرشيف اليوم»: القسم المنقول من القائمة المتراصة إلى
  /// تبويبه المستقل، مع شرائح تصفيةٍ بالحالة (الكل/مكتمل/ملغى/لم يحضر).
  Widget _archiveTabView(
    bool needClinic,
    List<String> clinics,
    List<JMap> archived,
  ) {
    if (needClinic) {
      return ListView.builder(
        key: const Key('appt-view-archive'),
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 84),
        itemCount: 1,
        itemBuilder: (_, _) => Card(child: _clinicPrompt(clinics)),
      );
    }
    final rows = [
      for (final a in archived)
        if (_archFilter == 'all' || normApptStatus(a['status']) == _archFilter)
          a,
    ];
    final focusedIndex = rows.indexWhere((a) => '${a['id']}' == _focusAppointmentId);
    if (focusedIndex > 0) rows.insert(0, rows.removeAt(focusedIndex));
    Widget filterChip(String value, String label) {
      final on = _archFilter == value;
      return InkWell(
        key: Key('appt-arch-f-$value'),
        borderRadius: BorderRadius.circular(16),
        onTap: () => setState(() => _archFilter = value),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: on
                ? (GlassColors.active(context)
                      ? GlassColors.of(context).brand600
                      : GlassColors.of(context).goldDark)
                : GlassColors.of(context).gold.withValues(alpha: .1),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: on
                  ? GlassColors.of(context).goldDark
                  : GlassColors.of(context).gold.withValues(alpha: .4),
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w800,
              color: on ? Colors.white : GlassColors.of(context).goldDark,
            ),
          ),
        ),
      );
    }

    return ListView.builder(
      key: const Key('appt-view-archive'),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 84),
      itemCount: 1 + (rows.isEmpty ? 1 : rows.length),
      itemBuilder: (context, i) {
        if (i == 0) {
          return Card(
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.inventory_2_outlined,
                        size: 14,
                        color: GlassColors.of(context).goldDark,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          'أرشيف اليوم (${archived.length})',
                          key: const Key('appt-archive-title'),
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w800,
                            color: GlassColors.of(context).goldDark,
                          ),
                        ),
                      ),
                      Flexible(
                        child: Text(
                          'يُحذف تلقائياً بعد يومين',
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 10,
                            color: GlassColors.of(context).mut2,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (archived.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          filterChip('all', 'الكل'),
                          const SizedBox(width: 5),
                          filterChip('completed', 'مكتمل'),
                          const SizedBox(width: 5),
                          filterChip('cancelled', 'ملغى'),
                          const SizedBox(width: 5),
                          filterChip('no_show', 'لم يحضر'),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          );
        }
        if (rows.isEmpty) {
          return Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Center(
                child: Text(
                  archived.isEmpty
                      ? 'لا مواعيد مؤرشفة اليوم'
                      : 'لا صفوف بهذه الحالة',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: GlassColors.of(context).mut2,
                  ),
                ),
              ),
            ),
          );
        }
        final row = rows[i - 1];
        final focused = '${row['id']}' == _focusAppointmentId;
        return Card(
          key: focused ? _focusArchiveKey : null,
          color: focused ? GlassColors.of(context).gold.withValues(alpha: .14) : null,
          shape: focused ? RoundedRectangleBorder(
            side: BorderSide(color: GlassColors.of(context).goldDark, width: 2),
            borderRadius: BorderRadius.circular(10),
          ) : null,
          margin: const EdgeInsets.symmetric(vertical: 2),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            child: _archivedRow(row),
          ),
        );
      },
    );
  }

  /// م173 — تبويب «المواعيد القادمة»: القائمة منقولةً لتبويبها مجمعةً
  /// بالأيام برؤوس تواريخ — والنقر يقفز ليوم الحجز في تبويب الجدول.
  Widget _upcomingTabView(
    bool needClinic,
    List<String> clinics,
    List<JMap> upcoming,
    String clinic,
  ) {
    if (needClinic) {
      return ListView.builder(
        key: const Key('appt-view-upcoming'),
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 84),
        itemCount: 1,
        itemBuilder: (_, _) => Card(child: _clinicPrompt(clinics)),
      );
    }
    // تجميعٌ بالتاريخ (القائمة أصلاً مرتبة تصاعدياً بالتاريخ فالوقت).
    final days = <String, List<JMap>>{};
    for (final a in upcoming) {
      days.putIfAbsent('${a['date']}', () => []).add(a);
    }
    // Pin the alert's day/row while focused so a distant lazy-list item
    // is visible immediately; normal chronological order resumes on day change.
    final focusedDay = upcoming.where(
      (a) => '${a['id']}' == _focusAppointmentId,
    ).firstOrNull?['date'];
    final orderedDays = [
      if (focusedDay != null) ...days.entries.where((e) => e.key == focusedDay),
      ...days.entries.where((e) => e.key != focusedDay),
    ];
    for (final entry in orderedDays) {
      final index = entry.value.indexWhere(
        (a) => '${a['id']}' == _focusAppointmentId,
      );
      // Preserve the existing numeric-time ordering of every other row.
      if (index > 0) {
        entry.value.insert(0, entry.value.removeAt(index));
      }
    }
    final flat = <({String? day, int dayCount, JMap? row})>[
      for (final e in orderedDays) ...[
        (day: e.key, dayCount: e.value.length, row: null),
        for (final a in e.value) (day: null, dayCount: 0, row: a),
      ],
    ];

    return ListView.builder(
      key: const Key('appt-view-upcoming'),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 84),
      itemCount: upcoming.isEmpty ? 1 : flat.length,
      itemBuilder: (context, i) {
        if (upcoming.isEmpty) {
          return Card(
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Row(
                children: [
                  const Expanded(
                    child: Text(
                      'المواعيد القادمة',
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  Flexible(
                    child: Text(
                      'لا توجد مواعيد قادمة',
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        color: GlassColors.of(context).mut2,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        }
        final item = flat[i];
        if (item.day != null) {
          final day = item.day!;
          // ── رأس اليوم: التاريخ + اسم اليوم + عدّاد ──
          return Padding(
            padding: const EdgeInsets.fromLTRB(6, 9, 6, 4),
            child: Row(
              children: [
                Icon(
                  Icons.calendar_today_rounded,
                  size: 12,
                  color: dayDiff(day) == 0
                      ? const Color(0xFFF59E0B)
                      : (GlassColors.active(context)
                            ? GlassColors.of(context).brandText
                            : GlassColors.of(context).brand600),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    '$day (${dayLabel(day)})',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w900,
                      color: dayDiff(day) == 0
                          ? (GlassColors.active(context)
                                ? GlassColors.of(context).orange
                                : (BrandColors.darkMode
                                      ? BrandColors.orangeText
                                      : const Color(0xFFB45309)))
                          : GlassColors.of(context).brandText,
                    ),
                  ),
                ),
                Text(
                  '${item.dayCount}',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w800,
                    color: GlassColors.of(context).mut,
                  ),
                ),
              ],
            ),
          );
        }
        final a = item.row!;
        final focused = '${a['id']}' == _focusAppointmentId;
        return InkWell(
          key: Key('upcoming-${a['id']}'),
          borderRadius: BorderRadius.circular(10),
          // النقر يقفز ليوم الحجز ويبرز بطاقته في الجدول.
          onTap: () =>
              _jumpToAppointment('${a['date'] ?? ''}', '${a['id'] ?? ''}'),
          child: Container(
            key: focused ? _focusUpcomingKey : null,
            margin: const EdgeInsets.symmetric(vertical: 2, horizontal: 2),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            decoration: BoxDecoration(
              color: focused
                  ? GlassColors.of(context).gold.withValues(alpha: .14)
                  : GlassColors.of(context).surface2,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: focused ? GlassColors.of(context).goldDark : GlassColors.of(context).line,
                width: focused ? 2 : 1,
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${a['name'] ?? ''}',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: GlassColors.of(context).brandText,
                        ),
                      ),
                      // م165ب — أغمق للقراءة والتوقيت أبرز.
                      Text.rich(
                        TextSpan(
                          children: [
                            if (jsTruthy(a['time']))
                              TextSpan(
                                text: to12h('${a['time']}'),
                                style: TextStyle(
                                  fontWeight: FontWeight.w800,
                                  color: GlassColors.of(context).brandText,
                                ),
                              )
                            else
                              const TextSpan(text: 'بلا وقت'),
                            TextSpan(
                              text:
                                  ' — ${jsOr(a['service'], '—')}'
                                  '${clinic.isEmpty && apptClinicOf(a).isNotEmpty ? ' — ${apptClinicOf(a)}' : ''}',
                            ),
                          ],
                        ),
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: GlassColors.of(
                            context,
                          ).ink.withValues(alpha: .68),
                        ),
                      ),
                    ],
                  ),
                ),
                if (a['_src'] != 'rec' && !isBreakRow(a))
                  OwnerBookingAlertStatus(
                    bookingId: '${a['id']}',
                    compact: true,
                  ),
                Icon(
                  Icons.arrow_back_ios_new_rounded,
                  size: 11,
                  color: GlassColors.of(context).faint,
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  String _ymd(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  /// مُطالبة اختيار العيادة — لا جدول قبل تحديدها (التعدد ⇒ إلزامي).
  Widget _clinicPrompt(List<String> clinics) {
    return Padding(
      padding: const EdgeInsets.all(8),
      child: Column(
        children: [
          // م165 — أيقونة طبية (كانت storefront تشبه الدكان).
          Icon(
            Icons.medical_services_rounded,
            size: 28,
            color: (GlassColors.active(context)
                ? GlassColors.of(context).brandIcon
                : GlassColors.of(context).brand600),
          ),
          const SizedBox(height: 6),
          const Text(
            'اختر العيادة لعرض جدولها',
            style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 3),
          Text(
            'كل عيادة لها مواعيدها وجدولها واستراحاتها الخاصة',
            style: TextStyle(fontSize: 11, color: GlassColors.of(context).mut2),
          ),
        ],
      ),
    );
  }

  /// م-مرحلة6 — لافتة الأسبوع: «جارٍ التحميل» / «غير محمّل — يحتاج اتصال» /
  /// «تعذّر» بزر إعادة. فارغةٌ حين يكون الأسبوع مغطّى محلياً.
  Widget _weekBanner() => ApptWeekBanner(
    status: _curWeekStatus,
    onRetry: () {
      _weekLoader.retry(_curFocusWeek);
      setState(() {});
    },
  );

  // ── خلية يوم في الشريط ──
  Widget _stripDay(
    String ds,
    Map<String, List<JMap>> apptMap,
    String clinic,
    String today,
  ) {
    final rows = filterByClinic([...?apptMap[ds]], clinic);
    final count = rows
        .where((a) => !isBreakRow(a) && !isTerminalStatus(a['status']))
        .length;
    final selected = ds == selectedDay;
    final isToday = ds == today;
    final d = DateTime.parse('${ds}T00:00:00');
    const wd = ['إث', 'ثل', 'أر', 'خم', 'جم', 'سب', 'أح'];
    return InkWell(
      key: Key('cal-day-$ds'),
      borderRadius: BorderRadius.circular(10),
      onTap: () => _selectDay(ds),
      child: Container(
        width: 42,
        margin: const EdgeInsetsDirectional.only(end: 4),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
          color: selected
              ? GlassColors.of(context).brand600
              : isToday
              ? GlassColors.of(context).gold.withValues(alpha: .18)
              : GlassColors.of(context).surface2,
          border: Border.all(
            color: selected
                ? GlassColors.of(context).brand600
                : isToday
                ? GlassColors.of(context).gold
                : GlassColors.of(context).line,
            width: isToday && !selected ? 1.2 : .8,
          ),
        ),
        // م41/م164 — FittedBox: على مقاييس الخط الكبيرة تنكمش الخلية
        // بدل الفيضان (ارتفاع الشريط ثابت 62).
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                wd[d.weekday - 1],
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  color: selected
                      ? Colors.white70
                      : GlassColors.of(context).mut2,
                ),
              ),
              Text(
                '${d.day}',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w800,
                  color: selected ? Colors.white : GlassColors.of(context).ink,
                ),
              ),
              SizedBox(
                height: 13,
                child: count > 0
                    ? Container(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        decoration: BoxDecoration(
                          color: selected
                              ? Colors.white
                              : GlassColors.of(context).brand600,
                          borderRadius: BorderRadius.circular(7),
                        ),
                        child: Text(
                          '$count',
                          style: TextStyle(
                            fontSize: 9.5,
                            fontWeight: FontWeight.w800,
                            color: selected
                                ? GlassColors.of(context).brandText
                                : Colors.white,
                          ),
                        ),
                      )
                    : null,
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ── الـ Timeline ──
  List<_TimelineEntry> _timelineEntries(List<JMap> active, String today) {
    final out = <_TimelineEntry>[];
    final isToday = selectedDay == today;
    final now = TimeOfDay.now();
    final nowMin = now.hour * 60 + now.minute;
    var nowInserted = !isToday;

    for (final a in active) {
      final t = hhmmToMinutes(a['time']);
      if (!nowInserted && t != null && t > nowMin) {
        out.add(_TimelineEntry.now(nowMin));
        nowInserted = true;
      }
      out.add(_TimelineEntry.row(a));
    }
    if (!nowInserted && isToday) out.add(_TimelineEntry.now(nowMin));
    return out;
  }

  Widget _timelineEntryCard(
    _TimelineEntry entry,
    List<JMap> debts,
    String centerName,
    String currency,
  ) {
    final child = entry.nowMin != null
        ? _nowLine(entry.nowMin!)
        : _timelineRow(entry.row!, debts, centerName, currency);
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 2),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
        child: child,
      ),
    );
  }

  Widget _nowLine(int nowMin) {
    return Padding(
      key: const Key('appt-now-line'),
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Text(
            'الآن ${to12h(minutesToHHMM(nowMin))}',
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w800,
              color: (GlassColors.active(context)
                  ? GlassColors.of(context).red
                  : Color(0xFFDC2626)),
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Divider(
              color: (GlassColors.active(context)
                  ? GlassColors.of(context).red
                  : Color(0xFFDC2626)),
              thickness: 1,
            ),
          ),
        ],
      ),
    );
  }

  Widget _timelineRow(
    JMap a,
    List<JMap> debts,
    String centerName,
    String currency,
  ) {
    final id = '${a['id']}';
    final focused = _focusAppointmentId == id;
    final time = '${a['time'] ?? ''}';
    final isRec = a['_src'] == 'rec';
    final isBreak = isBreakRow(a);

    final timeCol = SizedBox(
      width: 44,
      child: Column(
        children: [
          // م165 — FittedBox: «10:00 ص» بسطرٍ واحد في العمود الأنحف.
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              time.isEmpty ? '—' : to12h(time),
              maxLines: 1,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w800,
                color: isBreak
                    ? (GlassColors.active(context)
                          ? GlassColors.of(context).orange
                          : (BrandColors.darkMode
                                ? BrandColors.orangeText
                                : const Color(0xFFB45309)))
                    : (GlassColors.active(context)
                          ? GlassColors.of(context).brandText
                          : GlassColors.of(context).brandText),
              ),
            ),
          ),
          Text(
            '${apptDurationMin(a)} د',
            style: TextStyle(
              fontSize: 9.5,
              color: GlassColors.of(context).mut2,
            ),
          ),
        ],
      ),
    );

    if (isBreak) {
      // ── الاستراحة ☕ — لون كهرماني مميز، ليست مريضاً ──
      return Padding(
        key: focused ? _focusAppointmentKey : null,
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            timeCol,
            const SizedBox(width: 6),
            Expanded(
              child: Material(
                color: focused
                    ? GlassColors.of(context).gold.withValues(alpha: .18)
                    : (GlassColors.active(context)
                          ? GlassColors.of(
                              context,
                            ).orange.withValues(alpha: .14)
                          : const Color(0xFFFEF3C7)),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: focused
                      ? BorderSide(
                          color: GlassColors.of(context).gold,
                          width: 2.2,
                        )
                      : const BorderSide(color: Color(0xFFF59E0B), width: .8),
                ),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  key: Key('appt-row-$id'),
                  onTap: () => _openBreakSheet(a),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    child: Row(
                      children: [
                        const Text('☕', style: TextStyle(fontSize: 14)),
                        const SizedBox(width: 7),
                        Expanded(
                          child: Text(
                            '${jsOr(a['name'], 'استراحة')} — ${apptDurationMin(a)} دقيقة',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                              color: (GlassColors.active(context)
                                  ? GlassColors.of(context).orange
                                  : Color(0xFF92400E)),
                            ),
                          ),
                        ),
                        // م-مرحلة6 — استراحةٌ لم تُرفع بعد.
                        if (apptPendingUpload(a)) ...[
                          ApptPendingBadge(
                            key: Key('appt-pending-$id'),
                            compact: true,
                          ),
                          const SizedBox(width: 4),
                        ],
                        Icon(
                          Icons.edit_rounded,
                          size: 13,
                          color: (GlassColors.active(context)
                              ? GlassColors.of(context).orange
                              : Color(0xFFB45309)),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    }

    final status = normApptStatus(a['status']);
    return Padding(
      key: focused ? _focusAppointmentKey : null,
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          timeCol,
          const SizedBox(width: 6),
          Expanded(
            child: Material(
              color: focused
                  ? GlassColors.of(context).gold.withValues(alpha: .13)
                  : GlassColors.of(context).surface2,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: focused
                    ? BorderSide(
                        color: GlassColors.of(context).gold,
                        width: 2.2,
                      )
                    : BorderSide(color: GlassColors.of(context).line),
              ),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                key: Key('appt-row-$id'),
                onTap: isRec
                    ? () => _goPatient('${a['name'] ?? ''}')
                    : () => _openQuickActions(a, debts, centerName, currency),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${a['name'] ?? '—'}',
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w800,
                                color: (GlassColors.active(context)
                                    ? GlassColors.of(context).brandText
                                    : GlassColors.of(context).brandText),
                              ),
                            ),
                            const SizedBox(height: 1),
                            Text(
                              '${jsOr(a['service'], '—')}'
                              '${isRec ? ' · من السجل' : ''}',
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11,
                                color: GlassColors.of(context).mut,
                              ),
                            ),
                            // م-مرحلة6 — كُتب محلياً ولم يُقِرّه الخادم بعد.
                            if (apptPendingUpload(a)) ...[
                              const SizedBox(height: 3),
                              ApptPendingBadge(key: Key('appt-pending-$id')),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(width: 6),
                      if (!isRec) NewBookingChip(bookingId: id),
                      if (!isRec)
                        OwnerBookingAlertStatus(bookingId: id, compact: true),
                      _statusPill(status),
                      if (!isRec) ...[
                        const SizedBox(width: 2),
                        IconButton(
                          key: Key('appt-done-$id'),
                          tooltip: 'إنهاء الزيارة',
                          visualDensity: VisualDensity.compact,
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(
                            minWidth: 30,
                            minHeight: 30,
                          ),
                          onPressed: () => _finishVisit(id),
                          icon: Icon(
                            Icons.check_rounded,
                            size: 17,
                            color: (GlassColors.active(context)
                                ? GlassColors.of(context).green
                                : Color(0xFF22C55E)),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _statusPill(String status) {
    final color = _glassApptStatusColor(context, status);
    final prefix = switch (status) {
      'upcoming' => '⏱ ',
      'completed' => '✓ ',
      'cancelled' => '✕ ',
      'no_show' => '✕ ',
      _ => '',
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: .1),
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: color.withValues(alpha: .3), width: .7),
      ),
      child: Text(
        '$prefix${apptStatusLabel(status)}',
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w800,
          color: color,
        ),
      ),
    );
  }

  // ── صف الأرشيف ──
  Widget _archivedRow(JMap a) {
    final id = '${a['id']}';
    final isBreak = isBreakRow(a);
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 2),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: GlassColors.of(context).surface2.withValues(alpha: .6),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: GlassColors.of(context).line),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${jsOr(a['name'], isBreak ? 'استراحة' : '—')}',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: GlassColors.of(context).mut,
                  ),
                ),
                Text(
                  '${jsTruthy(a['time']) ? '${to12h('${a['time']}')} · ' : ''}'
                  '${jsOr(a['service'], '—')}',
                  style: TextStyle(
                    fontSize: 10.5,
                    color: GlassColors.of(context).mut2,
                  ),
                ),
              ],
            ),
          ),
          if (!isBreak && a['_src'] != 'rec') NewBookingChip(bookingId: id),
          if (!isBreak && a['_src'] != 'rec')
            OwnerBookingAlertStatus(bookingId: id, compact: true),
          _statusPill(normApptStatus(a['status'])),
          IconButton(
            key: Key('appt-undone-$id'),
            tooltip: 'تراجع — إعادة للجدول',
            visualDensity: VisualDensity.compact,
            onPressed: () {
              _setStatus(id, 'upcoming');
              _snack('أُعيد الموعد للجدول الحالي');
            },
            icon: const Icon(
              Icons.replay_rounded,
              size: 16,
              color: Color(0xFFF59E0B),
            ),
          ),
          IconButton(
            key: Key('appt-arch-del-$id'),
            tooltip: 'حذف',
            visualDensity: VisualDensity.compact,
            onPressed: () => _deleteAppt(a),
            icon: Icon(
              Icons.delete_outline_rounded,
              size: 15,
              color: GlassColors.of(context).red,
            ),
          ),
        ],
      ),
    );
  }

  // ═════════════════ ورقة الإجراءات السريعة ═════════════════

  void _openQuickActions(
    JMap a,
    List<JMap> debts,
    String centerName,
    String currency,
  ) {
    final id = '${a['id']}';
    final phone = cleanPhone(a['phone']);
    final debt = getPatientDebt(debts, '${a['name'] ?? ''}', phone: a['phone']);
    final status = normApptStatus(a['status']);
    final next = nextApptStatus(status);

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: GlassColors.of(context).surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (sheetCtx) {
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // ── رأس: المريض + الحالة + العيادة ──
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${a['name'] ?? '—'}',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w900,
                              color: (GlassColors.active(context)
                                  ? GlassColors.of(context).brandText
                                  : GlassColors.of(context).brand900),
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '${a['date']}'
                            '${jsTruthy(a['time']) ? ' · ${to12h('${a['time']}')}' : ''}'
                            ' · ${jsOr(a['service'], '—')}'
                            '${apptClinicOf(a).isNotEmpty ? '\n🏥 ${apptClinicOf(a)}' : ''}',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: GlassColors.of(context).mut,
                            ),
                          ),
                        ],
                      ),
                    ),
                    _statusPill(status),
                  ],
                ),
                const SizedBox(height: 12),

                // ── تواصل ──
                if (phone.isNotEmpty)
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      _chip(
                        'اتصال',
                        (GlassColors.active(context)
                            ? GlassColors.of(context).brandIcon
                            : const Color(0xFF15604A)),
                        key: Key('appt-call-$id'),
                        onTap: () => _launch('tel:$phone'),
                      ),
                      _chip(
                        'تذكير واتساب',
                        const Color(0xFF25D366),
                        key: Key('appt-wa-$id'),
                        onTap: () => _launch(
                          'https://wa.me/$phone?text=${Uri.encodeComponent(waReminderText(a, centerName))}',
                        ),
                      ),
                      _chip(
                        'SMS',
                        GlassColors.of(context).goldDark,
                        key: Key('appt-sms-$id'),
                        onTap: () => _launch(
                          'sms:$phone?body=${Uri.encodeComponent(smsReminderText(a, centerName))}',
                        ),
                      ),
                      if (debt > 0) ...[
                        _chip(
                          'دين $debt $currency',
                          (GlassColors.active(context)
                              ? GlassColors.of(context).red
                              : const Color(0xFFEF4444)),
                          key: Key('appt-debtwa-$id'),
                          onTap: () => _launch(
                            'https://wa.me/$phone?text=${Uri.encodeComponent(debtWaText(a, debt, currency, centerName))}',
                          ),
                        ),
                        _chip(
                          'SMS دين',
                          (GlassColors.active(context)
                              ? GlassColors.of(context).red
                              : const Color(0xFFEF4444)),
                          key: Key('appt-debtsms-$id'),
                          onTap: () => _launch(
                            'sms:$phone?body=${Uri.encodeComponent(debtSmsText(a, debt, currency, centerName))}',
                          ),
                        ),
                      ],
                    ],
                  ),
                if (phone.isNotEmpty) const SizedBox(height: 10),

                // ── دورة الحياة ──
                if (next != null)
                  _sheetAction(
                    key: Key('appt-next-$id'),
                    icon: Icons.fast_forward_rounded,
                    color: _glassApptStatusColor(context, next),
                    label: 'الحالة التالية: ${apptStatusLabel(next)}',
                    onTap: () {
                      Navigator.pop(sheetCtx);
                      _setStatus(id, next);
                      if (next == 'completed') {
                        _snack('تم إنهاء الزيارة — انتقل الموعد لأرشيف اليوم');
                      }
                    },
                  ),
                _sheetAction(
                  key: Key('appt-finish-$id'),
                  icon: Icons.task_alt_rounded,
                  color: (GlassColors.active(context)
                      ? GlassColors.of(context).green
                      : const Color(0xFF15803D)),
                  label: 'إنهاء الزيارة (أرشيف اليوم)',
                  onTap: () {
                    Navigator.pop(sheetCtx);
                    _finishVisit(id);
                  },
                ),
                Row(
                  children: [
                    Expanded(
                      child: _sheetAction(
                        key: Key('appt-cancel-appt-$id'),
                        icon: Icons.cancel_outlined,
                        color: (GlassColors.active(context)
                            ? GlassColors.of(context).red
                            : const Color(0xFFB91C1C)),
                        label: 'إلغاء',
                        onTap: () {
                          Navigator.pop(sheetCtx);
                          _setStatus(id, 'cancelled');
                          _snack('أُلغي الموعد — انتقل لأرشيف اليوم');
                        },
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: _sheetAction(
                        key: Key('appt-noshow-$id'),
                        icon: Icons.person_off_outlined,
                        color: (GlassColors.active(context)
                            ? const Color(0xFFF9A8D4)
                            : const Color(0xFF9F1239)),
                        label: 'لم يحضر',
                        onTap: () {
                          Navigator.pop(sheetCtx);
                          _setStatus(id, 'no_show');
                          _snack('سُجّل «لم يحضر» — انتقل لأرشيف اليوم');
                        },
                      ),
                    ),
                  ],
                ),
                const Divider(height: 18),

                // ── إدارة ──
                Row(
                  children: [
                    Expanded(
                      child: _sheetAction(
                        key: Key('appt-edit-$id'),
                        icon: Icons.edit_rounded,
                        color: (GlassColors.active(context)
                            ? GlassColors.of(context).brandText
                            : GlassColors.of(context).brandText),
                        label: 'تعديل',
                        onTap: () {
                          Navigator.pop(sheetCtx);
                          _openWizard(edit: a);
                        },
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: _sheetAction(
                        key: Key('appt-copy-$id'),
                        icon: Icons.copy_rounded,
                        color: (GlassColors.active(context)
                            ? GlassColors.of(context).brandText
                            : GlassColors.of(context).brandText),
                        label: 'نسخ الموعد',
                        onTap: () {
                          Navigator.pop(sheetCtx);
                          _openWizard(
                            preset: {
                              'patient_id': a['patient_id'],
                              'name': a['name'],
                              'phone': a['phone'],
                              'service': a['service'],
                              'notes': a['notes'],
                              'clinic': apptClinicOf(a),
                              'durationMin': a['durationMin'],
                            },
                          );
                        },
                      ),
                    ),
                  ],
                ),
                _sheetAction(
                  key: Key('appt-patient-$id'),
                  icon: Icons.folder_shared_rounded,
                  color: GlassColors.of(context).goldDark,
                  label: freeBooking(a)
                      ? 'إضافة في سجلات المرضى'
                      : 'فتح سجل المريض',
                  onTap: () {
                    Navigator.pop(sheetCtx);
                    if (freeBooking(a)) {
                      if (!gateStaff(context, 'records.add') ||
                          !gateStaff(context, 'appointments.manage'))
                        return;
                      try {
                        registerBooking(ref.read(reposProvider), a);
                        ref.read(patientsRevProvider.notifier).state++;
                        _bump();
                        _snack('تم إنشاء الملف وربطه بالحجز');
                      } catch (_) {
                        _snack(
                          'تعذّر إنشاء الملف. راجع العيادة أو اختر الملف الموجود من تعديل الحجز.',
                        );
                      }
                      return;
                    }
                    _goPatient('${a['name'] ?? ''}');
                  },
                ),
                _sheetAction(
                  key: Key('appt-del-$id'),
                  icon: Icons.delete_outline_rounded,
                  color: GlassColors.of(context).red,
                  label: 'حذف الموعد',
                  onTap: () async {
                    Navigator.pop(sheetCtx);
                    await _deleteAppt(a);
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _sheetAction({
    required Key key,
    required IconData icon,
    required Color color,
    required String label,
    required VoidCallback onTap,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Material(
        color: color.withValues(alpha: .06),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(11),
          side: BorderSide(color: color.withValues(alpha: .22), width: .8),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: key,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                Icon(icon, size: 16, color: color),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    label,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                      color: color,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _chip(
    String label,
    Color color, {
    required Key key,
    required VoidCallback onTap,
  }) {
    return InkWell(
      key: key,
      borderRadius: BorderRadius.circular(20),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        decoration: BoxDecoration(
          color: color.withValues(alpha: .1),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: color.withValues(alpha: .3)),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
            color: color,
          ),
        ),
      ),
    );
  }

  // ═════════════════ ورقة الاستراحة (تعديل/حذف) ═════════════════

  void _openBreakSheet(JMap a) {
    _openWizard(edit: a, breakMode: true);
  }

  // ═════════════════ معالج الإضافة/التعديل ═════════════════

  /// ورقة سفلية واحدة: العيادة ← التاريخ ← الوقت ← المريض ← الخدمة —
  /// أو وضع الاستراحة ☕ (اسم اختياري + مدة). [edit] صفٌّ قائم للتعديل،
  /// [preset] تعبئة مسبقة (متابعة/نسخ)، [followUp] وضع موعد المتابعة.
  void _openWizard({
    JMap? edit,
    JMap? preset,
    bool followUp = false,
    bool breakMode = false,
  }) {
    // م191/ب-٢ — بوابةُ الإنشاء والتعديل والاستراحة معاً (كلها تمرّ هنا).
    if (!gateStaff(context, 'appointments.manage')) return;
    final cfg = ref.read(appConfigProvider);
    // م212 — أهدافُ الحجز هي العياداتُ القابلةُ للكتابة وحدها (قاعدة
    // م192/ب نفسُها التي تحكم زرَّي «+»): كانت القائمةُ الكاملةُ تُعرض
    // فيختار المستخدمُ عيادةً محميّةً ثم يُرفض حفظُه في المستودع (م192)
    // وفي الخادم — وعدٌ كاذبٌ في الواجهة. العرضُ والمرشحاتُ لم تُمَس.
    // م376 — توأمُ المكتب (`appointments_desktop._openForm`): الفحصُ **قبل**
    // حارس م212 وللإنشاء والتحرير معاً. بعد م372 تصير `clinics` أدناه فارغةً
    // عند انتهاء الاشتراك، فيُعرض حقلُ العيادة شرطةً `—` ولا يُحفظ شيء —
    // مسدودٌ بلا مخرج. وهنا يُقال السببُ (الاشتراك) والمخرجُ (التجديد).
    if (blockedByReadOnly(context, ref)) return;
    final roSet = ref.read(readonlyClinicsProvider);
    if (edit != null && roSet.contains('${edit['clinic'] ?? ''}'.trim())) {
      // تحريرُ حجزٍ قائمٍ في عيادةٍ محميّة: إخبارٌ واضح بدل نموذجٍ
      // سيُرفض حفظُه — والحجزُ نفسُه يبقى معروضاً كما هو.
      showReadOnlyClinicNotice(context);
      return;
    }
    final clinics = [
      for (final c in ref.read(clinicsProvider))
        if (!roSet.contains(c.trim())) c,
    ];
    final src = edit ?? preset ?? const <String, Object?>{};
    final isBreak = breakMode || (edit != null && isBreakRow(edit));

    var wClinic = '${src['clinic'] ?? ''}';
    if (wClinic.isEmpty) wClinic = _clinic;
    // م212 — مسودةٌ (من بطاقة مريض) أو تبويبُ عرضٍ على عيادةٍ محميّة:
    // لا تُقترح هدفاً للكتابة؛ وعيادةٌ وحيدةٌ قابلةٌ للكتابة تُثبَّت.
    if (roSet.contains(wClinic.trim())) wClinic = '';
    if (wClinic.isEmpty && clinics.length == 1) wClinic = clinics.first;
    var wDate = '${src['date'] ?? ''}';
    if (wDate.isEmpty) wDate = selectedDay;
    var wTime = '${src['time'] ?? ''}';
    var chosenId = '${src['patient_id'] ?? ''}';
    final nameCtl = TextEditingController(text: '${src['name'] ?? ''}');
    final phoneCtl = TextEditingController(text: '${src['phone'] ?? ''}');
    final serviceCtl = TextEditingController(text: '${src['service'] ?? ''}');
    final notesCtl = TextEditingController(text: '${src['notes'] ?? ''}');
    final nameFocus = FocusNode();
    final dur = jsNumOr0(src['durationMin']).toInt();
    final durationCtl = TextEditingController(
      text: dur > 0 ? '$dur' : (isBreak ? '30' : ''),
    );
    // م167/ب — اقتراحات صفّية (اسم + هاتف) بنمط «زيارة جديدة».
    var suggestions = <JMap>[];

    // م220 — لقطةٌ واحدةٌ لكلِّ فتحةِ ورقة، لا لكلِّ ضغطةِ مفتاح.
    //
    // الجذرُ المقيس: هذه القراءاتُ الأربعُ كانت **داخل** `StatefulBuilder`،
    // و`setSheet` يُنادى عند كلِّ حرفٍ في الاسم وكلِّ اختيارِ عيادةٍ أو
    // تاريخٍ أو وقت ⇒ أربعةُ مسوحٍ كاملةٍ لأثقلِ الجداول مع كلِّ ضغطة.
    //
    // واللقطةُ آمنةٌ لأن مسارَ الحفظ يكتب ثم **يُغلق الورقةَ فوراً**
    // (`Navigator.pop` ثم `_bump`) — فلا تحتاج الورقةُ يوماً أن ترى صفاً
    // كُتب في عمرها. والاقتراحاتُ نفسُها من نفسِ الصفوف ⇒ نتيجةٌ مطابقة.
    final repos = ref.read(reposProvider);
    // م470 — لا جداولَ كاملة: الورقةُ لا تسأل المالَ إلا «صفوفَ هذا الاسم»
    // (`phoneForName` وآخرُ خدمة، وكلاهما بتطابقٍ تامٍّ للاسم) ⇒ تُقرأ
    // صفوفُ كلِّ اسمٍ عند أوّلِ حاجةٍ وتبقى لقطةً طوالَ عمرِ الورقة.
    final nameRows = ApptNameRows(repos);
    // م231 — طازجةٌ بقصد: مدخلُ فحصِ التعارض والاستراحة (انظر نظيرَه
    // المكتبيَّ). قراءةٌ واحدةٌ عند فتح الورقة لا وزنَ لها.
    // A1 — لا getAll: صفوفُ يومٍ بعينه (لقطةٌ لكلّ تاريخ، idx_appts_date)
    // وهاتفُ الاسم من صفوف الاسم.
    final dayCache = <String, List<JMap>>{};
    List<JMap> dayRows(String date) => dayCache.putIfAbsent(
      date,
      () => repos.appointments.getByDate(date).cast<Map<String, Object?>>(),
    );
    // م-مرحلة6 — **معرّفُ الموعد الجديد مرةً لكل فتحة نموذج** (كان يُولَّد
    // داخل الحفظ): نقرةٌ مزدوجةٌ على «حفظ» أو إعادةُ محاولةٍ بعد تحذير
    // التعارض تكتب الصفَّ **نفسَه** لا صفّين. و[saving] يصدّ الحفظَ الثاني
    // ما دام الأول جارياً (ويُفتح ثانيةً إن رجع المستخدم لتغيير الوقت).
    final newApptId = genId();
    var saving = false;

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: GlassColors.of(context).surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (sheetCtx) {
        // م164 — نفس نمط م163 الناعم لحقول الإدخال (اتساق كامل).
        final inputTheme = Theme.of(sheetCtx).copyWith(
          inputDecorationTheme: InputDecorationTheme(
            isDense: true,
            filled: true,
            fillColor: GlassColors.of(context).ink.withValues(alpha: .045),
            hintStyle: TextStyle(
              fontSize: 12,
              color: GlassColors.of(context).mut2,
            ),
            labelStyle: TextStyle(
              fontSize: 12,
              color: GlassColors.of(context).mut,
            ),
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 10,
            ),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide.none,
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(
                color: GlassColors.of(context).line,
                width: .7,
              ),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(
                color: GlassColors.of(context).brand600,
                width: 1.3,
              ),
            ),
          ),
        );
        final recentNamesCache = <String, List<String>>{};
        return StatefulBuilder(
          builder: (sheetCtx, setSheet) {
            // م220 — القراءاتُ الأربعُ رُفعت فوق `showModalBottomSheet`.

            // م455 — آخر عشرة مرضى من سجل العيادة مرتبةً بالنشاط. تُستخدم
            // للسهم وللبحث في الحقل نفسه، بلا تحميل القائمة كلها تحت الحقل.
            List<String> recentClinicNames() {
              final scope = clinics.length > 1
                  ? (wClinic.isEmpty || wClinic == kNoClinic
                        ? clinics
                        : <String>[wClinic])
                  : clinics;
              final cacheKey = scope.join('\u0000');
              return recentNamesCache.putIfAbsent(
                cacheKey,
                () => recentBookingNames(repos, scope),
              );
            }

            List<JMap> clinicSuggest(String q) {
              final qt = q.trim();
              if (qt.isEmpty) return const [];
              final names = recentClinicNames()
                  .where((name) => fuzzyMatch(qt, name))
                  .take(10);
              return [
                for (final nm in names)
                  {'name': nm, 'phone': nameRows.phoneOf(nm)},
              ];
            }

            void selectPatientName(String selectedName) async {
              chosenId = '';
              final file = await nameRows.chooseFile(sheetCtx, selectedName);
              if (!sheetCtx.mounted) return;
              if (file == null) {
                setSheet(() {
                  nameCtl.clear();
                  phoneCtl.clear();
                });
                return;
              }
              setSheet(() {
                nameCtl.text = selectedName;
                chosenId = file.id;
                suggestions = [];
                phoneCtl.text = file.id.isEmpty
                    ? nameRows.phoneOf(selectedName)
                    : file.phone;
                if (serviceCtl.text.trim().isEmpty) {
                  final recs =
                      [
                        for (final r in nameRows.forName(selectedName).records)
                          if (r['name'] == selectedName &&
                              (file.id.isEmpty || r['patient_id'] == file.id) &&
                              jsTruthy(r['service']))
                            r,
                      ]..sort(
                        (a, b) => '${b['date'] ?? ''}'.compareTo(
                          '${a['date'] ?? ''}',
                        ),
                      );
                  if (recs.isNotEmpty) {
                    serviceCtl.text = '${recs.first['service']}';
                  }
                }
              });
            }

            // صفوف يوم/عيادة الهدف — لتعطيل الأوقات المشغولة في الشبكة.
            // بعيادة واحدة لا فلترة (القديم بلا عيادة يحجب وقته أيضاً).
            final targetDay = filterByClinic([
              for (final x in dayRows(wDate))
                if ('${x['date']}' == wDate) x,
            ], clinics.length <= 1 ? '' : wClinic);
            final slotMin = () {
              final n = jsNumOr0(durationCtl.text).toInt();
              return n > 0 ? n : 30;
            }();

            void save() {
              if (saving) return;
              final name = nameCtl.text.trim();
              // م212 — الشرطُ على القابلة للكتابة لا القائمة الكاملة: حسابٌ
              // كاملُه 5 وقابلُه 1 كان يُطالَب باختيارٍ من قائمةٍ مخفية.
              if (clinics.length > 1 && wClinic.isEmpty) {
                _snack('⚠ اختر العيادة أولاً — لا حجز بدون عيادة');
                return;
              }
              if (!isBreak && name.isEmpty) {
                _snack('⚠ أدخل اسم المريض');
                return;
              }
              if (wDate.isEmpty) {
                _snack('⚠ أدخل التاريخ');
                return;
              }
              if (isBreak && wTime.isEmpty) {
                _snack('⚠ حدد وقت الاستراحة');
                return;
              }

              // كشف التعارض — الاستراحة منعٌ قاطع والموعد تحذيرٌ قابل للتجاوز.
              Future<bool> conflictOk() async {
                if (wTime.isEmpty) return true;
                final exceptId = edit == null ? null : '${edit['id']}';
                // أولاً: أي استراحةٍ متداخلة ⇒ منعٌ قاطع (تُفحص كلها لا
                // أولها — موعدٌ متداخلٌ قبلها لا يحجبها عن الفحص).
                if (!isBreak) {
                  final bHit = overlappingRow(
                    [
                      for (final x in targetDay)
                        if (isBreakRow(x)) x,
                    ],
                    wTime,
                    slotMin,
                    exceptId: exceptId,
                  );
                  if (bHit != null) {
                    _snack(
                      '⛔ لا يمكن الحجز فوق استراحة '
                      '(${jsOr(bHit['name'], 'استراحة')} ${to12h('${bHit['time']}')})',
                    );
                    return false;
                  }
                }
                final hit = overlappingRow(
                  targetDay,
                  wTime,
                  slotMin,
                  exceptId: exceptId,
                );
                if (hit == null) return true;
                if (isBreakRow(hit)) {
                  _snack(
                    '⛔ لا يمكن الحجز فوق استراحة '
                    '(${jsOr(hit['name'], 'استراحة')} ${to12h('${hit['time']}')})',
                  );
                  return false;
                }
                final go = await showDialog<bool>(
                  context: sheetCtx,
                  builder: (dCtx) => AlertDialog(
                    title: const Text(
                      'تعارض بالوقت',
                      style: TextStyle(fontSize: 14),
                    ),
                    content: Text(
                      'يتداخل هذا الوقت مع موعد «${hit['name']}» '
                      '(${to12h('${hit['time']}')} · ${apptDurationMin(hit)} د).\n'
                      'حفظ رغم التعارض؟',
                      style: const TextStyle(fontSize: 12.5),
                    ),
                    actions: [
                      TextButton(
                        key: const Key('appt-conflict-cancel'),
                        onPressed: () => Navigator.pop(dCtx, false),
                        child: const Text('تغيير الوقت'),
                      ),
                      FilledButton(
                        key: const Key('appt-conflict-save'),
                        onPressed: () => Navigator.pop(dCtx, true),
                        child: const Text('حفظ رغم التعارض'),
                      ),
                    ],
                  ),
                );
                return go == true;
              }

              saving = true;
              conflictOk().then((ok) {
                if (!ok) {
                  saving = false;
                  return;
                }
                final durTxt = durationCtl.text.trim();
                final durMin = durTxt.isEmpty ? 0 : jsNumOr0(durTxt).toInt();
                if (edit != null) {
                  final prev = repos.appointments.getById('${edit['id']}');
                  if (prev != null) {
                    repos.appointments.upsertLocal({
                      ...prev,
                      'name': isBreak
                          ? (name.isEmpty ? 'استراحة' : name)
                          : name,
                      'phone': phoneCtl.text,
                      'date': wDate,
                      'time': wTime,
                      'service': isBreak ? '' : serviceCtl.text,
                      'notes': notesCtl.text,
                      'clinic': wClinic == kNoClinic ? '' : wClinic,
                      'clinic_id': wClinic == kNoClinic
                          ? ''
                          : clinicKeyFor(wClinic),
                      'patient_name': isBreak ? '' : name,
                      ...bookingLink(isBreak ? '' : chosenId),
                      if (durMin > 0) 'durationMin': durMin,
                      '_mod': jsNow(),
                    });
                  }
                  _snack(isBreak ? 'تم تعديل الاستراحة' : 'تم تعديل الموعد');
                } else {
                  final auth = ref.read(authProvider);
                  repos.appointments.upsertLocal({
                    'id': newApptId,
                    'uid': auth is SignedIn ? auth.user.uid : '',
                    'name': isBreak ? (name.isEmpty ? 'استراحة' : name) : name,
                    'phone': isBreak ? '' : phoneCtl.text,
                    'date': wDate,
                    'time': wTime,
                    'service': isBreak ? '' : serviceCtl.text,
                    'notes': notesCtl.text,
                    // التوافق الخلفي: 'pending' تُقرأ «قادم» في الكتالوج.
                    'status': 'pending',
                    'booking_kind': followUp ? 'review' : 'new',
                    if (isBreak) 'isBreak': 1,
                    ...bookingLink(isBreak ? '' : chosenId),
                    'clinic': wClinic == kNoClinic ? '' : wClinic,
                    'clinic_id': wClinic == kNoClinic
                        ? ''
                        : clinicKeyFor(wClinic),
                    if (durMin > 0) 'durationMin': durMin,
                    '_mod': jsNow(),
                    '_t': 'a',
                  });
                  if (!isBreak) {
                    markOwnerBookingCreated(
                      ref,
                      entity: 'appointments',
                      bookingId: newApptId,
                    );
                  }
                  _snack(
                    isBreak
                        ? 'تمت إضافة الاستراحة ☕'
                        : (followUp
                              ? 'تم حفظ موعد المتابعة'
                              : 'تم إضافة الموعد'),
                  );
                }
                if (sheetCtx.mounted) Navigator.pop(sheetCtx);
                // الهبوط مباشرة على العيادة + التاريخ المحفوظين.
                if (wClinic.isNotEmpty && wClinic != kNoClinic) {
                  ref.read(apptClinicProvider.notifier).state = wClinic;
                }
                setState(() => selectedDay = wDate);
                _bump();
                ref.read(patientsRevProvider.notifier).state++;
                // م179 — العودة التلقائية لتبويب الإضافة بعد موعد المتابعة
                // صارت **دائمة**: خيار followUpAuto أُلغي نهائياً (قرار
                // المالك) والسلوك مُثبَّت على ما كان سارياً فعلياً (الافتراضي
                // كان `!= false` أي مفعّلاً — وإن كان مفتاح الإعدادات يعرضه
                // مطفأً، وهو تناقضٌ زال بإلغاء الخيار).
                if (followUp) {
                  ref.read(activeTabProvider.notifier).state = 'home';
                }
              });
            }

            final slots = buildTimeSlots(cfg);
            return Theme(
              data: inputTheme,
              child: SafeArea(
                child: Padding(
                  padding: EdgeInsets.only(
                    bottom: MediaQuery.of(sheetCtx).viewInsets.bottom,
                  ),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          isBreak
                              ? (edit != null
                                    ? 'تعديل الاستراحة ☕'
                                    : 'استراحة جديدة ☕')
                              : edit != null
                              ? 'تعديل الموعد'
                              : (followUp ? 'موعد متابعة' : 'موعد جديد'),
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w900,
                            color: (GlassColors.active(context)
                                ? GlassColors.of(context).brandText
                                : GlassColors.of(context).brand900),
                          ),
                        ),
                        const SizedBox(height: 10),

                        // ── 1) العيادة — إلزامية عند التعدد ──
                        _wizH('العيادة *'),
                        if (clinics.length <= 1)
                          Text(
                            clinics.isEmpty ? '—' : clinics.first,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w800,
                              color: (GlassColors.active(context)
                                  ? GlassColors.of(context).brandText
                                  : (GlassColors.active(context)
                                        ? GlassColors.of(context).brandText
                                        : GlassColors.of(context).brandText)),
                            ),
                          )
                        else
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              for (final c in clinics)
                                InkWell(
                                  key: Key('appt-w-clinic-$c'),
                                  borderRadius: BorderRadius.circular(16),
                                  onTap: () => setSheet(() => wClinic = c),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 11,
                                      vertical: 6,
                                    ),
                                    decoration: BoxDecoration(
                                      color: wClinic == c
                                          ? GlassColors.of(context).brand600
                                          : GlassColors.of(
                                              context,
                                            ).brand600.withValues(alpha: .07),
                                      borderRadius: BorderRadius.circular(16),
                                      border: Border.all(
                                        color: wClinic == c
                                            ? GlassColors.of(context).brand600
                                            : GlassColors.of(
                                                context,
                                              ).brand600.withValues(alpha: .25),
                                      ),
                                    ),
                                    child: Text(
                                      c,
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w800,
                                        color: wClinic == c
                                            ? Colors.white
                                            : (GlassColors.active(context)
                                                  ? GlassColors.of(
                                                      context,
                                                    ).brandText
                                                  : GlassColors.of(
                                                      context,
                                                    ).brandText),
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        const SizedBox(height: 10),

                        // ── 2) التاريخ ──
                        _wizH('التاريخ *'),
                        OutlinedButton.icon(
                          key: const Key('appt-date'),
                          style: OutlinedButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                          ),
                          onPressed: () async {
                            final init = wDate.isNotEmpty
                                ? DateTime.tryParse(wDate) ?? DateTime.now()
                                : DateTime.now();
                            final picked = await showDatePicker(
                              context: sheetCtx,
                              initialDate: init,
                              firstDate: DateTime(2020),
                              lastDate: DateTime(2035),
                            );
                            if (picked != null) {
                              setSheet(() => wDate = _ymd(picked));
                            }
                          },
                          icon: const Icon(Icons.event_rounded, size: 14),
                          label: Text(
                            wDate.isEmpty
                                ? 'اختر التاريخ'
                                : '$wDate (${dayLabel(wDate)})',
                            style: const TextStyle(fontSize: 11.5),
                          ),
                        ),
                        const SizedBox(height: 10),

                        // ── 3) الوقت — شبكة أوقات الدوام ──
                        _wizH(isBreak ? 'وقت الاستراحة *' : 'الوقت'),
                        Wrap(
                          spacing: 5,
                          runSpacing: 5,
                          children: [
                            if (!isBreak)
                              _slotChip(
                                key: const Key('appt-time-none'),
                                label: 'بلا وقت',
                                selected: wTime.isEmpty,
                                disabled: false,
                                onTap: () => setSheet(() => wTime = ''),
                              ),
                            for (final s in slots)
                              Builder(
                                builder: (_) {
                                  final hit = overlappingRow(
                                    targetDay,
                                    s,
                                    slotMin,
                                    exceptId: edit == null
                                        ? null
                                        : '${edit['id']}',
                                  );
                                  final blocked =
                                      hit != null && isBreakRow(hit);
                                  final busy = hit != null && !isBreakRow(hit);
                                  return _slotChip(
                                    key: Key('appt-slot-$s'),
                                    label:
                                        '${to12h(s)}${blocked
                                            ? ' ☕'
                                            : busy
                                            ? ' •'
                                            : ''}',
                                    selected: wTime == s,
                                    disabled: blocked,
                                    busy: busy,
                                    onTap: () => setSheet(() => wTime = s),
                                  );
                                },
                              ),
                          ],
                        ),
                        // إدخال وقتٍ دقيق (منتقي الساعة) — نفس مفتاح الأصل.
                        Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: TextButton.icon(
                            key: const Key('appt-time'),
                            onPressed: () async {
                              final picked = await showTimePicker(
                                context: sheetCtx,
                                initialTime: TimeOfDay.now(),
                                builder: (context, child) => MediaQuery(
                                  data: MediaQuery.of(
                                    context,
                                  ).copyWith(alwaysUse24HourFormat: k24Hour),
                                  child: child!,
                                ),
                              );
                              if (picked != null) {
                                setSheet(
                                  () => wTime =
                                      '${picked.hour.toString().padLeft(2, '0')}:'
                                      '${picked.minute.toString().padLeft(2, '0')}',
                                );
                              }
                            },
                            icon: const Icon(Icons.schedule_rounded, size: 13),
                            label: Text(
                              wTime.isEmpty
                                  ? 'وقت مخصص…'
                                  : 'الوقت: ${to12h(wTime)}',
                              style: const TextStyle(fontSize: 11),
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),

                        // ── 4) المريض / اسم الاستراحة ──
                        if (isBreak) ...[
                          _wizH('اسم الاستراحة (اختياري)'),
                          TextField(
                            key: const Key('appt-break-name'),
                            controller: nameCtl,
                            style: const TextStyle(fontSize: 12),
                            decoration: const InputDecoration(
                              isDense: true,
                              hintText: 'استراحة، غداء، اجتماع، وقت شخصي…',
                            ),
                          ),
                        ] else ...[
                          _wizH('المريض *'),
                          Row(
                            children: [
                              Expanded(
                                child: RecentPatientNameField(
                                  fieldId: 'appt-name',
                                  controller: nameCtl,
                                  focusNode: nameFocus,
                                  recentNames: recentClinicNames(),
                                  onSelected: selectPatientName,
                                  style: const TextStyle(fontSize: 12),
                                  decoration: const InputDecoration(
                                    isDense: true,
                                    labelText: 'اسم المريض *',
                                  ),
                                  onChanged: (v) => setSheet(() {
                                    chosenId = '';
                                    suggestions = clinicSuggest(v);
                                  }),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: TextField(
                                  key: const Key('appt-phone'),
                                  controller: phoneCtl,
                                  keyboardType: TextInputType.phone,
                                  style: const TextStyle(fontSize: 12),
                                  decoration: const InputDecoration(
                                    isDense: true,
                                    labelText: 'رقم الهاتف',
                                  ),
                                ),
                              ),
                            ],
                          ),
                          if (suggestions.isNotEmpty)
                            Container(
                              margin: const EdgeInsets.only(top: 6),
                              padding: const EdgeInsets.all(6),
                              decoration: BoxDecoration(
                                color: GlassColors.of(
                                  context,
                                ).gold.withValues(alpha: .06),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: GlassColors.of(
                                    context,
                                  ).gold.withValues(alpha: .25),
                                ),
                              ),
                              child: SizedBox(
                                height: (suggestions.length.clamp(1, 4) * 44)
                                    .toDouble(),
                                child: ListView.builder(
                                  padding: EdgeInsets.zero,
                                  itemCount: suggestions.length,
                                  itemBuilder: (context, index) {
                                    final sg = suggestions[index];
                                    return InkWell(
                                      key: Key('appt-suggest-${sg['name']}'),
                                      borderRadius: BorderRadius.circular(8),
                                      onTap: () =>
                                          selectPatientName('${sg['name']}'),
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 8,
                                          vertical: 6,
                                        ),
                                        child: Row(
                                          children: [
                                            Expanded(
                                              child: Text(
                                                '${sg['name']}',
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                  fontSize: 12,
                                                  fontWeight: FontWeight.w700,
                                                ),
                                              ),
                                            ),
                                            if ('${sg['phone'] ?? ''}'
                                                .isNotEmpty)
                                              Text(
                                                '${sg['phone']}',
                                                textDirection:
                                                    TextDirection.ltr,
                                                style: TextStyle(
                                                  fontSize: 11,
                                                  color: GlassColors.of(
                                                    context,
                                                  ).mut2,
                                                ),
                                              ),
                                          ],
                                        ),
                                      ),
                                    );
                                  },
                                ),
                              ),
                            ),
                          const SizedBox(height: 8),
                          TextField(
                            key: const Key('appt-service'),
                            controller: serviceCtl,
                            style: const TextStyle(fontSize: 12),
                            decoration: const InputDecoration(
                              isDense: true,
                              labelText: 'الخدمة / سبب الزيارة',
                              hintText: 'مثال: كشف، تنظيف، حشو...',
                            ),
                          ),
                        ],
                        const SizedBox(height: 8),

                        // ── 5) المدة + ملاحظات ──
                        TextField(
                          key: const Key('appt-duration'),
                          controller: durationCtl,
                          keyboardType: TextInputType.number,
                          style: const TextStyle(fontSize: 12),
                          decoration: const InputDecoration(
                            isDense: true,
                            labelText: 'المدة (دقائق)',
                            hintText: 'افتراضي 30',
                          ),
                          onChanged: (_) => setSheet(() {}),
                        ),
                        if (!isBreak) ...[
                          const SizedBox(height: 8),
                          TextField(
                            key: const Key('appt-notes'),
                            controller: notesCtl,
                            maxLines: 2,
                            style: const TextStyle(fontSize: 12),
                            decoration: const InputDecoration(
                              isDense: true,
                              labelText: 'ملاحظات',
                              hintText: 'ملاحظات إضافية...',
                            ),
                          ),
                        ],
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            Expanded(
                              child: FilledButton(
                                key: const Key('appt-save'),
                                style: FilledButton.styleFrom(
                                  backgroundColor: GlassColors.of(context).gold,
                                  foregroundColor: GlassColors.of(
                                    context,
                                  ).brand900,
                                ),
                                onPressed: save,
                                child: Text(
                                  edit != null
                                      ? 'تحديث'
                                      : isBreak
                                      ? 'إضافة الاستراحة'
                                      : 'حفظ الموعد',
                                  style: const TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            if (edit != null && isBreak)
                              OutlinedButton(
                                key: Key('appt-break-del-${edit['id']}'),
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: GlassColors.of(context).red,
                                ),
                                onPressed: () {
                                  Navigator.pop(sheetCtx);
                                  _deleteAppt(edit);
                                },
                                child: const Text(
                                  'حذف',
                                  style: TextStyle(fontSize: 12),
                                ),
                              ),
                            const SizedBox(width: 8),
                            OutlinedButton(
                              key: const Key('appt-cancel'),
                              onPressed: () => Navigator.pop(sheetCtx),
                              child: const Text(
                                'إلغاء',
                                style: TextStyle(fontSize: 12),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    ).whenComplete(() {
      // تحرير المتحكمات بعد إغلاق الورقة بإطار (لا استخدام بعد التحرير).
      WidgetsBinding.instance.addPostFrameCallback((_) {
        nameCtl.dispose();
        nameFocus.dispose();
        phoneCtl.dispose();
        serviceCtl.dispose();
        notesCtl.dispose();
        durationCtl.dispose();
      });
    });
  }

  Widget _wizH(String t) => Padding(
    padding: const EdgeInsets.only(bottom: 5),
    child: Text(
      t,
      style: TextStyle(
        fontSize: 10.5,
        fontWeight: FontWeight.w800,
        color: GlassColors.of(context).mut,
      ),
    ),
  );

  Widget _slotChip({
    required Key key,
    required String label,
    required bool selected,
    required bool disabled,
    bool busy = false,
    required VoidCallback onTap,
  }) {
    final color = disabled
        ? (GlassColors.active(context)
              ? GlassColors.of(context).orange
              : (BrandColors.darkMode
                    ? BrandColors.orangeText
                    : const Color(0xFFB45309)))
        : busy
        ? GlassColors.of(context).mut2
        : (GlassColors.active(context)
              ? GlassColors.of(context).brandText
              : GlassColors.of(context).brandText);
    return InkWell(
      key: key,
      borderRadius: BorderRadius.circular(9),
      onTap: disabled ? null : onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(
          color: selected
              ? GlassColors.of(context).brand600
              : disabled
              ? (GlassColors.active(context)
                    ? GlassColors.of(context).orange.withValues(alpha: .14)
                    : const Color(0xFFFEF3C7))
              : busy
              ? GlassColors.of(context).line.withValues(alpha: .4)
              : GlassColors.of(context).surface2,
          borderRadius: BorderRadius.circular(9),
          border: Border.all(
            color: selected
                ? GlassColors.of(context).brand600
                : disabled
                ? const Color(0xFFF59E0B)
                : GlassColors.of(context).line,
            width: .8,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 10.5,
            fontWeight: FontWeight.w700,
            decoration: busy && !selected ? TextDecoration.lineThrough : null,
            color: selected ? Colors.white : color,
          ),
        ),
      ),
    );
  }
}

class _TimelineEntry {
  const _TimelineEntry.now(this.nowMin) : row = null;
  const _TimelineEntry.row(this.row) : nowMin = null;

  final int? nowMin;
  final JMap? row;
}
