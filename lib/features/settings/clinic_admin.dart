/// م170 — إدارة العيادات المتقدمة (قرارات المالك 2026-08-12):
///
///  • **أرشفة الاسم القديم** (تعديل الاسم — «السجلات الجديدة فقط»): الاسم
///    القديم يخرج من قائمة العيادات النشطة إلى [kArchivedClinicsKey]
///    فيبقى عرضاً تاريخياً في السجلات والمالية (صفوفه لا تُمس) ويختفي من
///    نماذج الإدخال والحجوزات والفلاتر (كلها تقرأ clinicsOf النشطة).
///  • **تجميد اللقطة المالية ثم الحذف الحقيقي**: قبل حذف عيادةٍ يُجمَّد
///    ملخصها المالي الشهري في [kDeletedClinicsFinanceKey] (كتلة config
///    مرنة تعبر المزامنة — لا تغيير مخطط)، ثم تُحذف بيانات مرضاها فعلياً
///    بشواهد القبور (تصل Supabase وكل الأجهزة عبر المزامنة) وصورها عبر
///    طابور حذف R2 القائم — فالسجل المالي القديم يبقى عادياً كما طلب
///    المالك بينما بيانات المرضى تزول نهائياً.
///  • الترخيص بلا مساس: حد العيادات يبقى على الإضافة (cachedMaxClinics)،
///    والمؤرشفة ليست نشطة فلا تُحسب من الحد.
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart' show WidgetRef;

import '../../core/utils/js_compat.dart';
import '../../data/sync/feature_flags.dart' show rollupsEnabled;
import '../finance/total_guard.dart';
import '../../data/db/local_db.dart';
import '../../data/repositories/repositories.dart';
// م480 — حارسُ التغطيةِ الماليةِ: أيُّ مجموعٍ تاريخيٍّ يمرّ به قبلَ العرض.
import '../../data/sync/coverage_guard.dart' show CoverageResult, coverageFor;
import '../finance/analyses_filter.dart' show monthAnalysesTotals;
import '../finance/coverage_banner.dart' show coverageBannerFor;
import '../finance/profits_logic.dart' show getMonthlyReport;
import '../finance/treasury_logic.dart'
    show TreasurySlice, clinicCash, clinicXfer, prosPaidByMethod;
import '../patients/profile_actions.dart' show deletePatientData;
// م210 — حارسُ العيادة المحميّة (مسندُ حقيقةٍ واحد للواجهة والمنطق).
import 'clinic_write_guard.dart' show clinicIsReadOnly;
import '../xrays/storage_meter.dart' show StorageMeter;
import '../xrays/xray_pipeline.dart' show enqueuePendingDelete, markXrayDeleted;

typedef JMap = Map<String, Object?>;

/// مفتاح قائمة العيادات المؤرشفة في app.config (أسماءٌ تاريخية للعرض فقط).
const String kArchivedClinicsKey = 'archivedClinics';

/// مفتاح اللقطات المالية المجمدة للعيادات المحذوفة:
/// {اسم العيادة: {'YYYY-MM': {cash, xfer, prosCash, prosXfer, analCash,
///   analXfer, revenue, doctor, clinicShare}}}
const String kDeletedClinicsFinanceKey = 'deletedClinicsFinance';

/// العيادات المؤرشفة (أسماءٌ قديمة بعد «التعديل للجديد فقط») — عرضٌ فقط.
List<String> archivedClinicsOf(JMap cfg) => cfg[kArchivedClinicsKey] is List
    ? [
        for (final c in cfg[kArchivedClinicsKey] as List)
          if ('$c'.trim().isNotEmpty) '$c'.trim(),
      ]
    : const [];

// ══════════════════════════════════════════════════════════════════════════
//  م326 — 🔴 الاسمُ المؤرشفُ **الفارغُ** لا يُعرض. والمقياسُ لا التخمين.
// ══════════════════════════════════════════════════════════════════════════
//
//  بلاغُ المالك بلقطتين (2026-09-02): «تغييرُ اسم العيادة لَلآنَ بأرشف
//  الاسمَ القديم وأنا ما عاد بيدي خيارُ أرشفةِ عيادة… القديم توثيقٌ
//  تاريخيٌّ فقط». وفي شاشة السجلات **أربعُ بطاقاتٍ شبحية** موسومةٍ
//  «مؤرشفة»، كلُّها ٠ مريض · ٠ زيارة · ٠ د.ل.
//
//  م324 يمنع **ولادةَ** أسماءٍ مؤرشفةٍ جديدة (الاكتساحُ صار كاملاً).
//  لكنّ المولودَ سابقاً باقٍ، وحذفُ قسمِ الإعدادات لا يُخفيه: بطاقاتُ
//  السجلات تقرأ `archivedClinicsOf` مباشرةً لا ذلك القسم.
//
//  🔴 **ولماذا لا نقلَ تلقائياً**: `archivedClinics` قائمةُ أسماءٍ مسطّحة
//  **لا تحفظ من صار مَن**. فلا شيءَ في البيانات يربط «د.ملاذ رجب» بـ
//  «د.ملاذ رجب 2»، والمطابقةُ بالتشابه قد تنقل **رقماً مالياً** بين
//  عيادتين — وهو خطُّ المالك الأحمر: «لا يتغيّر رقمٌ ماليٌّ بقرش».
//
//  ⇒ فالقاعدةُ تقيس ولا تخمّن: **يُعرض الاسمُ المؤرشفُ إن حمل صفّاً
//  واحداً على الأقل، ويختفي إن كان فارغاً.** بلا حذفٍ ولا هجرةٍ هادمة —
//  الاسمُ باقٍ في `config`، والتغييرُ **عرضٌ بحت** فهو قابلٌ للرجوع
//  بسطرٍ واحد، ولا يمسّ صفّاً ولا مجموعاً.
//
//  والكياناتُ الستّةُ هي عينُها التي يكنسها `renameClinicCascade` —
//  `patientLinkedEntities` في `conflict.dart`. مصدرٌ واحدٌ للحقيقة:
//  ما يُكنس عند التسمية هو ما يُعدّ عند العرض. (ولو عُدَّت ثلاثةٌ فقط —
//  المالُ وحدَه — لاختفى اسمٌ يحمل مواعيدَ أو أشعّةً أو صفوفَ دورٍ
//  حقيقية، وهو فقدُ تاريخٍ لا تنظيف.)

/// م329 — 🔴 **استعلامُ وجودٍ لا قراءةٌ كاملة.**
///
/// الصيغةُ الأولى (م326 — عملي أمس) كانت ستَّ قراءاتِ `getAll` عند كلِّ نبضةِ
/// بيانات: صحيحةٌ منطقياً وخاطئةٌ سعوياً — **11.4 ثانية** عند عشر سنوات
/// (مقيس في م328). وهذه تسأل SQLite «هل يوجد صفٌّ واحد؟» بـ`LIMIT 1` لكلِّ
/// (اسم، كيان) فتتوقّف عند أوّل إصابةٍ ولا تفكّ JSON صفٍّ واحدٍ في Dart.
///
/// ## 🔴 أين تسكن العيادةُ فعلاً — قاعدةُ `prepareForStorage` لا الظنّ
///
/// `prepareForStorage` يكتب **الأعمدةَ المعروفةَ في أعمدتها وما سواها في
/// JSON** — فمفتاحُ `clinic` له مكانٌ واحدٌ لا اثنان لكلِّ جدول:
///
/// | الجدول | أين `clinic` | الفهرس |
/// |---|---|---|
/// | السجلات · المواعيد · الدور | **عمودُ `clinic`** (معروفٌ ⇒ لا يدخل JSON قطّ) | `idx_records_clinic` · `idx_appts_clinic` · `idx_queue_scope` |
/// | التركيبات · الأشعة · الديون | **JSON** (`clinic` ليس عموداً معروفاً فيها) | فهارسُ تعبيرٍ `idx_*_jclinic` |
///
/// وعمودُ `clinic_id` في التركيبات والأشعة **ليس مصدرَ حقيقة**: لا مرادفٌ
/// يملؤه من `clinic` (`_columnAliases` لا تعرفه)، فكتابةٌ عامّةٌ — كاكتساحِ
/// إعادة التسمية `{...r, 'clinic': newName}` — تُحدّث JSON وتترك العمودَ
/// على الاسم القديم. ⇒ الاستعلامُ عليه **يكذب** بعد إعادة التسمية، لا يبطئ
/// فقط. (مُبلَّغٌ عنه في PR م329 كخللٍ قائمٍ خارجَ نطاق هذا الإصلاح.)
///
/// ## ولماذا استعلامٌ واحدٌ مُفهرَسٌ لكلِّ جدولٍ بلا سقوطٍ ولا `OR`
///
/// صيغتي الثانيةُ (قبل المسبار) سألت عمودين بـ`OR` ثمّ سقطت إلى JSON حين
/// يفرغ العمود؛ فقاس المسبارُ عند 847 ألف صف **4.4 ثانية** لخمسة أسماء:
/// `OR` بين عمودين يُسقط المخطِّطَ إلى `SCAN`، وسقوطُ JSON يقيّم
/// `json_extract` على كلِّ صف (50 م.ث لكلِّ 34 ألف). ولمّا كان لكلِّ جدولٍ
/// مكانٌ واحدٌ للعيادة، فالسقوطُ لا يحرس شيئاً — يبطئ فقط.
bool clinicHasRows(LocalDb db, String clinic) {
  final c = clinic.trim();
  if (c.isEmpty) return false;
  final oc = db.ownerClause();
  const byColumn = ['records', 'appointments', 'queue_patients'];
  const byJson = ['prosthetics', 'xrays', 'debts'];
  for (final t in byColumn) {
    final hit = db.queryFirst(
      'SELECT 1 FROM $t WHERE _deleted = 0 AND clinic = ?${oc.sql} LIMIT 1',
      [c, ...oc.params],
    );
    if (hit != null) return true;
  }
  for (final t in byJson) {
    final hit = db.queryFirst(
      "SELECT 1 FROM $t WHERE _deleted = 0 AND json_extract(data, '\$.clinic') = ?"
      '${oc.sql} LIMIT 1',
      [c, ...oc.params],
    );
    if (hit != null) return true;
  }
  return false;
}

/// الأسماءُ المؤرشفةُ التي **لها تاريخٌ فعليّ** — وهي وحدَها تُعرض.
///
/// التكلفةُ ≤ 11 استعلامَ وجودٍ لكلِّ اسمٍ مؤرشف، لا تنمو مع حجم القاعدة.
List<String> archivedClinicsHavingRows(LocalDb db, JMap cfg) => [
  for (final a in archivedClinicsOf(cfg))
    if (clinicHasRows(db, a)) a,
];

/// اللقطات المالية المجمدة للعيادات المحذوفة.
JMap frozenClinicsFinanceOf(JMap cfg) => cfg[kDeletedClinicsFinanceKey] is Map
    ? Map<String, Object?>.from(cfg[kDeletedClinicsFinanceKey] as Map)
    : const {};

/// صف لقطةٍ مجمدة لشهرٍ: (اسم العيادة المحذوفة، حقول الشهر).
typedef FrozenRow = ({String clinic, JMap fields});

/// صفوف الشهر المجمدة للعيادات المحذوفة (للخزينة والأرباح) — قد تكون فارغة.
List<FrozenRow> frozenRowsForMonth(JMap cfg, String month) {
  final out = <FrozenRow>[];
  frozenClinicsFinanceOf(cfg).forEach((clinic, months) {
    if (months is! Map) return;
    final m = months[month];
    if (m is Map) {
      out.add((clinic: clinic, fields: Map<String, Object?>.from(m)));
    }
  });
  return out;
}

/// مجاميع الشهر المجمدة (تُضاف لصفوف جدول الإجمالي كي يبقى الشهر التاريخي
/// بأرقامه الصحيحة حرفياً بعد الحذف).
({num cash, num xfer, num prosCash, num prosXfer, num analCash, num analXfer})
frozenTotalsForMonth(JMap cfg, String month) {
  num cash = 0,
      xfer = 0,
      prosCash = 0,
      prosXfer = 0,
      analCash = 0,
      analXfer = 0;
  for (final row in frozenRowsForMonth(cfg, month)) {
    cash += jsNumOr0(row.fields['cash']);
    xfer += jsNumOr0(row.fields['xfer']);
    prosCash += jsNumOr0(row.fields['prosCash']);
    prosXfer += jsNumOr0(row.fields['prosXfer']);
    analCash += jsNumOr0(row.fields['analCash']);
    analXfer += jsNumOr0(row.fields['analXfer']);
  }
  return (
    cash: cash,
    xfer: xfer,
    prosCash: prosCash,
    prosXfer: prosXfer,
    analCash: analCash,
    analXfer: analXfer,
  );
}

/// م480 — حارسُ التغطيةِ للتاريخِ الماليِّ في شاشةِ إدارةِ العيادة.
///
/// 🔴 القاعدةُ 11 في الخطة: **لا نقصَ صامتَ أبداً**. أيُّ مجموعٍ تاريخيٍّ
/// يُعرض من هنا (لقطةُ عيادةٍ محذوفة، أو جردُ حذفٍ، أو مدى سنويّ) **يجب**
/// أن يمرّ بهذا الفحصِ أوّلاً: إن كان في المدى شهرٌ مُخلى (على السحابةِ)
/// تُعاد حالةُ `missing`، فتعرض الشاشةُ شريطَ الجلبِ **بدلَ** الرقمِ، ولا
/// يُعرض رقمٌ أصغرُ من الحقيقيِّ بصمت.
///
/// يستعمل [coverageFor] نفسَها التي تستعملها بقيةُ الشاشاتِ الماليةِ، والنمطُ
/// المتّبعُ في `statement_section.dart` و`profits_section.dart` (شريطٌ بدلَ
/// الإجمالي). [fromYm]/[toYm] بصيغةِ `YYYY-MM`.
CoverageResult clinicAdminCoverage(
  LocalDb db,
  String fromYm,
  String toYm,
) =>
    coverageFor(db, fromYm, toYm);

/// م480 — شريطُ التغطيةِ المشتركُ لشاشةِ إدارةِ العيادة (نمطُ
/// `statement_section`/`profits_section`): يُعيد الشريطَ إن كان المدى غيرَ
/// مكتملٍ، وإلا `null` فلا يُعرض رقمٌ ناقصٌ بصمت. [onFetch] ينفّذ الجلبَ عند
/// النقر (تُوصله الشاشةُ بمسارِ `fetchEvictedMonth`).
Widget? clinicAdminCoverageBanner(
  WidgetRef ref,
  String fromYm,
  String toYm,
  VoidCallback onFetch,
) =>
    coverageBannerFor(ref, fromYm, toYm, onFetch);

/// نسخ جداول سريان النسب مع نسب العيادة عند تغيير الاسم. يُحتفظ بالمفتاح
/// القديم في «الجديدة فقط»، وتُنسخ قواعده بمعرّفات مستقلة للاسم النشط.
int copyClinicRatePeriods(
  Repositories repos,
  JMap cfg,
  String oldName,
  String newName,
) {
  final raw = cfg['clinicRatePeriods'];
  if (raw is! List) return 0;
  var order = raw.length;
  var copied = 0;
  for (final entry in raw) {
    if (entry is! Map || '${entry['clinic'] ?? ''}'.trim() != oldName.trim()) {
      continue;
    }
    final rule = Map<String, Object?>.from(entry);
    final oldId = '${rule['id'] ?? 'rate'}';
    rule['id'] = '$oldId:clinic:${newName.trim()}';
    rule['clinic'] = newName.trim();
    repos.settings.configAddItem(
      const ['clinicRatePeriods'],
      rule,
      order: order++,
    );
    copied++;
  }
  return copied;
}

/// نسخ نسب الطبيب لعيادةٍ (من مدخل الاسم القديم إلى الجديد) — تُستدعى في
/// خياري التعديل معاً كي لا يفقد الاسم الجديد نِسَبه المضبوطة.
JMap copyClinicRates(JMap cfg, String oldName, String newName) {
  final ratesV = cfg['clinicRates'];
  if (ratesV is! Map) return cfg;
  final rates = Map<String, Object?>.from(ratesV);
  final clinicsV = rates['clinics'];
  if (clinicsV is! Map) return cfg;
  final clinics = Map<String, Object?>.from(clinicsV);
  final old = clinics[oldName];
  if (old is! Map) return cfg;
  clinics[newName] = jsonDeepCopy(old);
  rates['clinics'] = clinics;
  return {...cfg, 'clinicRates': rates};
}

/// م170 — تعديل الاسم «للسجلات الجديدة فقط»: الاسم القديم يؤرشف (عرضٌ
/// تاريخي) والجديد يحل محله في القائمة النشطة، والصفوف التاريخية لا تُمس.
/// يعيد true عند النجاح.
/// م204 — أعيدت كتابتها **بالنوايا الصريحة** بدل diff لقطةٍ كاملة.
///
///  ما كان (وأسقط إعادةَ تسمية المالك بصمت):
///   • قراءةُ لقطة ← تعديلُ نسخة ← `set('app.config')` بلا `configBase`:
///     يُعاد تجميع «الأساس» من قاعدةٍ قد تغيّرت بدورة مزامنةٍ خلفية بين
///     القراءتين، فيختلّ الفرق — وأسوأُه: `indexOf` يعود بـ−1 فتُتخطى
///     كتابةُ القائمة **بصمت** ويظنّ المستخدم أن التغيير تم.
///   • تشذيبُ الاسم القديم قبل حساب مفتاح الشاهدة: اسمٌ مخزَّن بمسافةٍ
///     خفية يجعل الشاهدة لا تطابق الصفَّ فيعيش الاسمان معاً.
///
///  الآن: شاهدةُ قبرٍ للقيمة **كما هي مخزَّنة حرفياً** + صفُّ الاسم الجديد
///  بترتيب القديم نفسه + أرشفةُ القديم + نسخُ النسب — أربعُ نوايا مستقلة
///  لا تمسّ ما سواها ولا تتأثر بلقطةٍ بائتة. (وهو ما توصي به تعليقات v30
///  نفسها للقوائم الحساسة.)
/// م210 — ويرفض العيادةَ القراءة-فقط قبل أي كتابة: كان هذا المسارُ هو
/// الثغرة، إذ يعطّل الحوارُ «كامل السجل» ويترك «الجديدة فقط» يكتب.
bool renameClinicNewOnly(
  Repositories repos,
  String oldName,
  String newName, {
  DateTime? now,
}) {
  final n = newName.trim();
  if (n.isEmpty) return false;
  // م210 — الحارسُ في المنطق لا في الزر: أرشفةُ الاسم القديم وإضافةُ
  // الجديد كتابتان على عيادةٍ محميّة، فتُرفضان أيّاً كان المستدعي.
  if (clinicIsReadOnly(repos, oldName)) return false;
  final v = repos.settings.get('app.config');
  final cfg = v is Map ? Map<String, Object?>.from(v) : <String, Object?>{};
  final clinics = [for (final c in (cfg['clinics'] as List? ?? const [])) '$c'];
  // القيمة المخزَّنة حرفياً: نطابق بالتشذيب لكن نُبقي الخام للشاهدة.
  final rawOld = clinics.firstWhere(
    (c) => c.trim() == oldName.trim(),
    orElse: () => '',
  );
  if (rawOld.isEmpty || rawOld.trim() == n) return false;
  if (clinics.any((c) => c.trim() == n)) return false;
  final order = clinics.indexOf(rawOld);

  // ١) شاهدةُ القديم بمفتاحه المخزَّن + ٢) الجديدُ في موضعه.
  repos.settings.configRemoveItem(const ['clinics'], rawOld);
  repos.settings.configAddItem(
    const ['clinics'],
    n,
    order: order < 0 ? clinics.length : order,
  );
  // ٣) أرشفةُ الاسم القديم (عرضٌ تاريخي) — عنصرُ قائمةٍ مستقل.
  final archived = archivedClinicsOf(cfg);
  if (!archived.any((a) => a.trim() == rawOld.trim())) {
    repos.settings.configAddItem(const [kArchivedClinicsKey], rawOld);
  }
  // ٤) نسخُ نسب الطبيب للاسم الجديد — ورقةٌ واحدة لا لقطةٌ كاملة.
  final ratesV = cfg['clinicRates'];
  if (ratesV is Map) {
    final rc = ratesV['clinics'];
    if (rc is Map && rc[rawOld] is Map) {
      repos.settings.configSetLeaf([
        'clinicRates',
        'clinics',
        n,
      ], jsonDeepCopy(rc[rawOld]));
    }
  }
  copyClinicRatePeriods(repos, cfg, rawOld, n);

  // ══ م324 — 🔴 **محاذاةُ الشهر ونقلُ ما لم يمضِ** ══
  //
  // ## بلاغُ المالك ونموذجُه الذهنيّ
  //
  // «عند إعادة التسمية يعطي تنبيه أنه **من هذا الشهر** سيتم تغييرُ الاسم،
  // وسجلاتُ الأشهر السابقة تبقى بنفس الاسم».
  //
  // وهذا **ليس** ما كان يحدث: الدالّةُ أعلاه لا تلمس صفاً واحداً، فالفاصلُ
  // كان **لحظةَ التعديل** لا **حدَّ الشهر**. ⇒ تسميةٌ في الخامسَ عشرَ تُبقي
  // أربعةَ عشرَ يوماً على الاسم القديم وتضع الباقيَ على الجديد، فيظهر في
  // **تقرير الشهر الواحد عيادتان لعيادةٍ واحدة**.
  //
  // ## وعلّتان أخريان كشفهما الفحصُ — وهما سببُ توسيع القاعدة
  //
  // 🔴 **المواعيدُ المستقبليةُ تُتَيَّم**: كلُّ منتقِيات المواعيد وفلاترِها
  // تقرأ `clinicsOf(cfg)` = **النشطةَ وحدَها** (`appointments_tab.dart`
  // 121/276/345/1751 · `appointments_desktop.dart:141`). فموعدُ الأسبوع
  // القادم على الاسم القديم **يبقى في البيانات ويغيب عن كلِّ شاشة**.
  // ⇒ فالمواعيدُ تنتقل **كلُّها من اليوم فصاعداً** لا شهرَها فقط: هي
  // **عملٌ لم يحدث بعد**، لا تاريخٌ يُحفظ.
  //
  // 🔴 **والدورُ حاضرٌ لا تاريخ**: `queue_patients` صفوفُ يومٍ جارٍ ⇒ تنتقل
  // كاملةً.
  //
  // ## القاعدة
  //
  //     التاريخُ يبقى · والحاضرُ والمستقبلُ ينتقلان.
  //
  // | الكيان | ما ينتقل |
  // |---|---|
  // | records · prosthetics · debts · xrays | صفوفُ **الشهر الجاري** |
  // | appointments | **كلُّ ما تاريخُه ≥ اليوم** (أيَّ شهرٍ كان) |
  // | queue_patients | **الكلّ** |
  //
  // 💰 **وأثرُه على الأرقام — بصراحة**: مجموعُ الشهر **لا يتغيّر بقرش**؛
  // الذي يتغيّر **توزيعُه بين اسمين**، وهو المقصودُ بعينه. والشاهدُ في
  // `test/m324_rename_month_aligned_test.dart` يُثبت ثباتَ المجموع.
  //
  // ## 🔴 ولماذا يُشحن **مطفأً** خلافاً لأخوته
  //
  // مفاتيحُ م288/م314 تقول «غائبٌ ⇒ مُشغَّل»، وذلك **لميزاتٍ أذن بها المالك
  // بعد تجريبها**. وهذه تُغيّر **نسبةَ عيادةٍ في تقريرٍ ماليّ**، فتسري
  // عليها القاعدةُ السابعة: «أيُّ ميزةٍ عاليةِ الأثر تُشحن مطفأة حتى يأذن
  // المالكُ بعد تجريبها على عدّة أجهزة». ⇒ **غائبٌ ⇒ مطفأ** هنا.
  if (renameMonthAlignedEnabled(cfg)) {
    _sweepPresentAndFuture(repos, rawOld, n, now: now ?? DateTime.now());
  }
  return true;
}

/// م324 — مفتاحُ محاذاةِ الشهر. المصدر: `app.config.renameMonthAligned`.
///
/// 🔴 **الغيابُ إطفاءٌ** — خلافاً لأخوته في م288/م314 (انظر الشرحَ في
/// [renameClinicNewOnly]): هذه تمسّ توزيعَ رقمٍ ماليٍّ بين عيادتين، فلا
/// تُشحن مُشغَّلةً بلا إذنٍ صريحٍ بعد تجريب.
bool renameMonthAlignedEnabled(JMap config) {
  final v = config['renameMonthAligned'];
  if (v == null) return false; // غائبٌ ⇒ **مطفأ** (القاعدةُ السابعة)
  if (v is bool) return v; // منطقيٌّ صريحٌ ⇒ يُحترم (ومنه مخرجُ الطوارئ)
  return false; // نوعٌ لا نثق به ⇒ السلوكُ القديم
}

/// م324 — نقلُ صفوفِ الحاضرِ والمستقبل من [oldName] إلى [newName].
///
/// [now] مُمرَّرةٌ لا مقروءةٌ من الساعة: اختبارٌ يبني تواريخَه بنفسه (ودرسُ
/// «اختبارٌ بتاريخٍ ثابتٍ قنبلةٌ موقوتة» يقتضي حقنَ الساعة لا تثبيتَها).
void _sweepPresentAndFuture(
  Repositories repos,
  String oldName,
  String newName, {
  required DateTime now,
}) {
  String p2(int v) => v.toString().padLeft(2, '0');
  final month = '${now.year}-${p2(now.month)}'; // YYYY-MM
  final today = '$month-${p2(now.day)}'; // YYYY-MM-DD
  final cl = oldName.trim();

  bool mine(JMap r) => '${r['clinic'] ?? ''}'.trim() == cl;
  String dateOf(JMap r) => '${r['date'] ?? ''}';

  void sweep(
    List<JMap> rows,
    void Function(JMap) save,
    bool Function(JMap) take,
  ) {
    for (final r in rows) {
      if (mine(r) && take(r)) save({...r, 'clinic': newName});
    }
  }

  // التاريخُ يبقى: الشهرُ الجاري وحدَه ينتقل.
  bool thisMonth(JMap r) => dateOf(r).startsWith(month);
  sweep(repos.records.getAll(), repos.records.upsertLocal, thisMonth);
  sweep(repos.prosthetics.getAll(), repos.prosthetics.upsertLocal, thisMonth);
  sweep(repos.debts.getAll(), repos.debts.upsertLocal, thisMonth);
  sweep(repos.xrays.getAll(), repos.xrays.upsertLocal, thisMonth);

  // 🔴 المستقبلُ ينتقل كلُّه: موعدٌ على اسمٍ مؤرشفٍ يغيب عن كلِّ منتقٍ.
  // (والمقارنةُ نصّيةٌ صالحةٌ لأنّ الصيغةَ `YYYY-MM-DD` مرتَّبةٌ معجمياً.)
  sweep(
    repos.appointments.getAll(),
    repos.appointments.upsertLocal,
    (r) => dateOf(r).compareTo(today) >= 0,
  );

  // والحاضر: الدورُ صفوفُ يومٍ جارٍ.
  sweep(repos.queue.getAll(), repos.queue.upsertLocal, (_) => true);
}

/// جرد ما سيُحذف مع العيادة — أرقامٌ فعلية لحوار التأكيد الخطير.
({
  int records,
  int analyses,
  int pros,
  int debts,
  int appts,
  int xrays,
  int patients,
})
clinicDeleteInventory(Repositories repos, JMap cfg, String clinic) {
  final cl = clinic.trim();
  bool inClinic(JMap r) => '${r['clinic'] ?? ''}'.trim() == cl;
  final recs = repos.records.getAll().where(inClinic).toList();
  final analyses = recs.where((r) => jsTruthy(r['isAnalysis'])).length;
  final pros = repos.prosthetics.getAll().where(inClinic).length;
  final debts = repos.debts.getAll().where(inClinic).length;
  final appts = repos.appointments.getAll().where(inClinic).length;
  final names = <String>{
    for (final r in recs) '${r['name'] ?? ''}'.trim(),
    for (final p in repos.prosthetics.getAll().where(inClinic))
      '${p['name'] ?? ''}'.trim(),
    for (final d in repos.debts.getAll().where(inClinic))
      '${d['name'] ?? ''}'.trim(),
  }..remove('');
  // صور الأشعة: صفوف المستودع الموسومة بالعيادة + مفاتيح معارض config
  // الموسومة بها (اتحادٌ بلا تكرار — المصدران قد يتقاطعان).
  final keys = <String>{};
  for (final x in repos.xrays.getAll()) {
    final xc = '${x['clinic_id'] ?? ''}'.trim();
    if (xc == cl) {
      final k = '${x['file_key'] ?? ''}'.trim();
      if (k.isNotEmpty) keys.add(k);
    }
  }
  final metaV = cfg['xrayMeta'];
  if (metaV is Map) {
    metaV.forEach((k, m) {
      if (m is Map && '${m['clinic'] ?? ''}'.trim() == cl) keys.add('$k');
    });
  }
  return (
    records: recs.length - analyses,
    analyses: analyses,
    pros: pros,
    debts: debts,
    appts: appts,
    xrays: keys.length,
    patients: names.length,
  );
}

/// تجميد اللقطة المالية الشهرية للعيادة قبل حذفها: لكل شهرٍ فيه نشاط —
/// كاش/تحويل الإيراد، التركيبات المدفوعة كاش/تحويل، التحاليل كاش/تحويل،
/// وأرباح الشهر (الإيراد/حصة الطبيب/حصة العيادة) بلقطات الصفوف نفسها.
Map<String, JMap> freezeClinicFinance(
  Repositories repos,
  JMap cfg,
  String clinic,
) {
  final cl = clinic.trim();
  final records = repos.records.getAll().cast<JMap>();
  final prosthetics = repos.prosthetics.getAll().cast<JMap>();
  final debts = repos.debts.getAll().cast<JMap>();
  bool inClinic(JMap r) => '${r['clinic'] ?? ''}'.trim() == cl;

  // أشهر النشاط من تواريخ صفوف العيادة (سجلات + تركيبات).
  final months = <String>{};
  for (final r in [
    ...records.where(inClinic),
    ...prosthetics.where(inClinic),
  ]) {
    final d = '${r['date'] ?? ''}';
    if (d.length >= 7) months.add(d.substring(0, 7));
  }

  final out = <String, JMap>{};
  final doctorPct = jsNumOr0(jsOr(cfg['doctorPct'], 50));
  for (final month in months) {
    // لا تُجمَّد لقطةٌ من مدىً غيرِ مكتمل — الرقمُ الأصغرُ سيُعامَل لاحقاً
    // كسجلٍّ نهائيٍّ للعيادةِ المحذوفة.
    if (!assessMoneyRange(
      repos.db,
      month,
      month,
      sealedRollupCoversGaps: rollupsEnabled(cfg),
    ).isFinal) {
      continue;
    }
    final s = TreasurySlice(
      month,
      records: records,
      prosthetics: prosthetics,
      debts: debts,
    );
    final cash = clinicCash(s, cl);
    final xfer = clinicXfer(s, cl);
    final prosPay = prosPaidByMethod(
      [...s.pros.where((p) => p['clinic'] == cl)],
      [...s.pdPays.where((r) => r['clinic'] == cl)],
    );
    // التحاليل الثلاثية للعيادة في الشهر (معزولة مالياً — قسم مستقل).
    final anal = monthAnalysesTotals([
      ...records.where((r) => inClinic(r)),
    ], month: month);
    // أرباح الشهر بنطاق العيادة (لقطات الصفوف أولاً — الحساب القائم).
    final rep = getMonthlyReport(
      [
        for (final r in records)
          if (inClinic(r) && '${r['date'] ?? ''}'.startsWith(month)) r,
      ],
      [
        for (final p in prosthetics)
          if (inClinic(p) && '${p['date'] ?? ''}'.startsWith(month)) p,
      ],
      debts,
      month,
      doctorPct,
    );
    final fields = <String, Object?>{
      'cash': cash,
      'xfer': xfer,
      'prosCash': prosPay.cash,
      'prosXfer': prosPay.xfer,
      'analCash': anal.cash,
      'analXfer': anal.transfer,
      'revenue': rep.grandTotal,
      'doctor': rep.doctorTotal,
      'clinicShare': rep.clinicTotal,
    };
    final any = fields.values.any((v) => jsNumOr0(v) != 0);
    if (any) out[month] = fields;
  }
  return out;
}

/// م170 — الحذف الحقيقي الشامل للعيادة (تجميدٌ ثم كنس):
///  1. تجميد اللقطة المالية في config (يبقى السجل المالي القديم عادياً).
///  2. حذف بيانات كل مريضٍ عبر [deletePatientData] القائم (صفوف + أشعة +
///     طابور R2 + الحصة + كتل config الموسومة) بنطاق هذه العيادة.
///  3. كنس البقايا (استراحات/مواعيد بلا مريض/صفوف شاردة/صفوف أشعة موسومة).
///  4. تنظيف config: إزالة العيادة من القائمة النشطة والمؤرشفة ونسبها.
/// يعيد عدد الصفوف الملموسة. **لا رجعة فيه** — التأكيد على المنادي.
int deleteClinicCascade(
  Repositories repos, {
  required String clinic,
  required LocalDb db,
  required StorageMeter meter,
}) {
  final cl = clinic.trim();
  if (cl.isEmpty) return 0;
  // م210 — عيادةٌ قراءة-فقط لا تُحذف كما لا تُعاد تسميتُها (قرار المالك):
  // الحذفُ أشدُّ الكتابات — يُجمّد ماليتها ويمحو بيانات مرضاها بشواهد
  // قبورٍ تصل كلَّ الأجهزة. ورفضُه هنا يسبق أول لمسةٍ لأي صف.
  if (clinicIsReadOnly(repos, cl)) return 0;
  var touched = 0;

  JMap cfgNow() {
    final v = repos.settings.get('app.config');
    return v is Map ? Map<String, Object?>.from(v) : <String, Object?>{};
  }

  // 1) التجميد أولاً — قبل مسّ أي صف (قرار المالك: المالية القديمة تبقى).
  final frozen = freezeClinicFinance(repos, cfgNow(), cl);
  if (frozen.isNotEmpty) {
    final cfg = cfgNow();
    final all = frozenClinicsFinanceOf(cfg);
    repos.settings.set('app.config', {
      ...cfg,
      kDeletedClinicsFinanceKey: {...all, cl: frozen},
    });
  }

  bool inClinic(JMap r) => '${r['clinic'] ?? ''}'.trim() == cl;

  // 2) حذف بيانات كل مريضٍ في العيادة عبر المسار السلطوي القائم.
  final names = <String>{
    for (final r in repos.records.getAll().where(inClinic))
      '${r['name'] ?? ''}'.trim(),
    for (final p in repos.prosthetics.getAll().where(inClinic))
      '${p['name'] ?? ''}'.trim(),
    for (final d in repos.debts.getAll().where(inClinic))
      '${d['name'] ?? ''}'.trim(),
  }..remove('');
  for (final name in names) {
    touched += deletePatientData(
      repos,
      cfgNow(),
      name: name,
      clinic: cl,
      db: db,
      meter: meter,
    );
  }

  // 3) كنس البقايا — مواعيد العيادة (استراحات/مواعيد بلا صفوف مرضى).
  for (final a in repos.appointments.getAll().where(inClinic)) {
    repos.appointments.delete('${a['id']}');
    touched++;
  }
  // صفوف شاردة دفاعياً (لا يفترض بقاؤها بعد كنس المرضى).
  for (final r in repos.records.getAll().where(inClinic)) {
    repos.records.delete('${r['id']}');
    touched++;
  }
  for (final p in repos.prosthetics.getAll().where(inClinic)) {
    repos.prosthetics.delete('${p['id']}');
    touched++;
  }
  for (final d in repos.debts.getAll().where(inClinic)) {
    repos.debts.delete('${d['id']}');
    touched++;
  }
  // صفوف أشعةٍ موسومة بالعيادة لم يلتقطها كنس المرضى (اسمٌ غاب عن الجداول).
  for (final x in repos.xrays.getAll()) {
    if ('${x['clinic_id'] ?? ''}'.trim() != cl) continue;
    final key = '${x['file_key'] ?? ''}'.trim();
    repos.xrays.delete('${x['id']}');
    if (key.isNotEmpty) {
      markXrayDeleted(db, key);
      enqueuePendingDelete(db, key);
      meter.removeKey(key);
    }
    touched++;
  }

  // 4) تنظيف config: القائمة النشطة + المؤرشفة + نسب العيادة.
  final cfg = cfgNow();
  final clinics = [
    for (final c in (cfg['clinics'] as List? ?? const []))
      if ('$c' != cl) '$c',
  ];
  final archived = [
    for (final c in archivedClinicsOf(cfg))
      if (c != cl) c,
  ];
  var next = <String, Object?>{
    ...cfg,
    'clinics': clinics,
    kArchivedClinicsKey: archived,
  };
  final ratesV = next['clinicRates'];
  if (ratesV is Map) {
    final rates = Map<String, Object?>.from(ratesV);
    final rc = rates['clinics'];
    if (rc is Map && rc.containsKey(cl)) {
      final m = Map<String, Object?>.from(rc)..remove(cl);
      rates['clinics'] = m;
      next = {...next, 'clinicRates': rates};
    }
  }
  final periods = next['clinicRatePeriods'];
  if (periods is List) {
    next = {
      ...next,
      'clinicRatePeriods': [
        for (final rule in periods)
          if (rule is! Map || '${rule['clinic'] ?? ''}'.trim() != cl) rule,
      ],
    };
  }
  repos.settings.set('app.config', next);
  return touched;
}

/// نسخة عميقة لخرائط/قوائم config (قيمٌ JSON بسيطة).
Object? jsonDeepCopy(Object? v) {
  if (v is Map) {
    return {for (final e in v.entries) '${e.key}': jsonDeepCopy(e.value)};
  }
  if (v is List) return [for (final x in v) jsonDeepCopy(x)];
  return v;
}
