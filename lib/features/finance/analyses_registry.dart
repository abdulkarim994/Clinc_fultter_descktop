/// السجل الموحّد للإيرادات الإضافية. يستخدم القيد المالي القديم نفسه
/// ويحفظ نوع الإيراد واسمه وقت التحصيل. تشمل الفلاتر كل التاريخ المتاح.
/// يُحسب إجمالي الشهر الحالي باستقلال عن إجمالي النتائج المطبوعة.
library;

import 'extra_revenue.dart';
import 'revenue_editor.dart';
import 'revenue_history.dart';
import '../../data/audit/recycle_bin.dart' show DeletionBatch;
import '../records/day_close_store.dart';
import '../staff/staff_session.dart' show staffCreatedBy, currentStaffProvider;
import '../staff/staff_clinics.dart' show staffClinicsOf;
import '../../core/theme/phone_glass_theme.dart';
import '../../core/widgets/full_text_toast.dart';
import 'dart:async' show Timer;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/money.dart' show formatEditableAmount, fromCents, toCents;
import '../../core/utils/js_compat.dart';
import '../print/print_service.dart' show loadPdfBrand, printOrSharePdf;
import '../print/reports.dart' show simpleTablePdf;
import '../print/treatment_tables.dart' show formatNumber;
// م168 — بعد الإيقاف يصير السجل عرضاً تاريخياً فقط (بلا تعديل/حذف).
import '../settings/analyses3.dart' show triAnalysesEnabled;
import '../../core/utils/ar_normalize.dart' show normPhone;
import '../patients/patient_profile_target.dart'
    show resolvePatientProfileTarget, patientProfileForTarget;
import '../patients/patients_logic.dart'
    show LazyIdentityResolver, PhoneResolver, identityOfRow;
import '../patients/patients_tab.dart' show patientsRevProvider;
import '../staff/staff_gate.dart' show gateStaff, staffAllowed;
import 'analyses_filter.dart' show currentMonthTotal, filterAnalysesRows;
import 'finance_screen.dart' show financeRevProvider;
import 'money_tables.dart' show moneyTablesProvider;
import '../../core/widgets/app_toast.dart' show showAppToast;

export 'revenue_history.dart' show revenueAccessProvider;

typedef _JMap = Map<String, Object?>;

/// م316 — عددُ سطورِ السجلِّ المرسومةِ في الدفعة الواحدة.
///
/// خمسون تملأ أكثرَ من شاشةٍ على الهاتف وعلى الكمبيوتر معاً، فلا يظنُّ
/// المالكُ أنّ سجلَّه قُصّ — والزرُّ تحتها يقول كم بقي بالضبط.
const kAnalysesDrawStep = 50;

/// صفوف السجل النقية — م154: **الأرشيف الكامل** (كل الشهور) مرتباً الأحدث
/// أولاً بمنع تكرارٍ بالمعرّف — السجل الدائم في «السجلات» لا يصفر أبداً؛
/// التصفير الشهري صار شأن الخزينة الجديدة وحدها.
List<Map<String, Object?>> analysesRegistryRows(
  List<Map<String, Object?>> records,
) {
  final seen = <String>{};
  final out = <Map<String, Object?>>[
    for (final r in records)
      if (jsTruthy(r['isAnalysis']) &&
          '${r['id'] ?? ''}'.isNotEmpty &&
          seen.add('${r['id']}'))
        r,
  ];
  out.sort((a, b) {
    final day = revenueDay(b).compareTo(revenueDay(a));
    return day != 0 ? day : '${b['id']}'.compareTo('${a['id']}');
  });
  return out;
}

/// ══ م276/ح — 🔴 صفوفُ السجل **مذكَّرةٌ** لا مبنيّةٌ في كلِّ إطار ══
///
/// بلاغُ المالك على قاعدةٍ فيها ٢٠ ألف صف: «التحاليل الثلاثية وقت أفتحها
/// أحسّ بثقلٍ كبير».
///
/// والقياسُ وجد خرقاً مزدوجاً لقاعدة §17-١ («لا `getAll()` في `build`»):
/// `build` كانت تقرأ **جدولَ السجلات كلَّه** (٨٥١٥ صفاً) وتُرشّحه وتفرزه —
/// ثم **تُعيد ذلك كلَّه مع كلِّ حرفٍ يُكتب في البحث** (`onChanged` ⇐
/// `setState`) ومع كلِّ نقرةِ فلتر.
///
/// 🔴 والقراءةُ ليست أثقلَ ما فيها: **الفرزُ** `O(n log n)` على ثمانية آلاف
/// صفٍّ يقع بين ضغطةِ حرفٍ وظهورِه — وهو ما يُحسّ «ثقلاً» لا بطءَ فتحٍ فقط.
///
/// والعلاجُ نمطُ م263/م271 نفسُه: مزوّدٌ مذكَّرٌ يقرأ من `moneyTablesProvider`
/// (المصدرُ المذكَّرُ المشترك) فيُبنى **مرّةً لكلِّ نبضةِ بيانات** لا مرّةً
/// لكلِّ إطار. والترشيحُ بالنصِّ يبقى في `build` — وهو مسحٌ خطّيٌّ رخيصٌ على
/// صفوف **التحاليل** وحدَها (١٢ صفاً عند المالك) لا على الجدول كلِّه.
/// ══ م291/ي-8 — 🔴 والترشيحُ نزل إلى القاعدة: **11.6% تُقرأ لا 100%** ══
///
/// م276 (فوق) أصلح «مرّةً لكلِّ إطار» ⇒ «مرّةً لكلِّ نبضة». وبقي أنّ النبضةَ
/// الواحدةَ تقرأ **الجدولَ كلَّه**. وأعاد المالكُ البلاغَ بعد م288: «السجلاتُ
/// والتحاليلُ عندما أفتحهم لحدِّ الآن فيها بطء».
///
/// والمقيسُ على قاعدته: **1,010 صفَّ تحليلٍ من 8,693** = 11.6%. فيُرشَّح في
/// القاعدة: **142.4 مث ⇒ 42.8 مث · ×3.3**، وحارسُ التطابق يعطي **1,853 صفّاً
/// من المسارين معاً** — لا «أسرعُ وأنقص».
///
/// 🔴 **وثمنٌ أُعلنه ولا أُخفيه**: `moneyTablesProvider` مصدرٌ **مشترَك**، فلو
/// كانت الخزينةُ قد بنته سلفاً كانت التحاليلُ تقرأ منه **بلا كلفةٍ إطلاقاً**.
/// وبعد هذا التغيير تدفع التحاليلُ استعلامَها الخاصَّ (~43 مث) **مرّةً لكلِّ
/// نبضة** حتى في تلك الحالة. فالميزانُ:
///
///   • التحاليلُ أوّلاً (أو وحدَها) ⇒ **توفيرُ ~100 مث** وعدمُ تحميلِ 8,500
///     صفٍّ مفكوكٍ إلى الذاكرة أصلاً — وهو الأهمُّ على الهاتف.
///   • الخزينةُ ثم التحاليل ⇒ **زيادةُ ~43 مث** مرّةً لكلِّ نبضة.
///
/// والمقايضةُ مقبولةٌ لأنّ الكلفةَ تصير **متناسبةً مع المعروض**. ⚠️ ولو ظهر
/// عكسُ ذلك عند المالك فالمخرجُ لحظيٌّ: `scopedAnalysesReads: false`.
///
/// 🔴 **وتصحيحُ زعمٍ كتبتُه هنا (م293)**: كان مكتوباً «فلا تنمو مع عمرِ
/// العيادة» — **وهذا غيرُ دقيق**، وأمسكه تدقيقُ م292. الترشيحُ على **علمٍ**
/// (`isAnalysis`) لا على **تاريخ**: فنسبةُ صفوف التحاليل ثابتةٌ (11.6%) لكنّ
/// **عددَها ينمو مع العمر** — نحو 70 ألف صفٍّ بعد عشر سنين. فالصحيح: تنمو
/// **أبطأَ 8.6×**، لا «لا تنمو». والفرقُ ليس لفظياً: البندُ الذي «لا ينمو»
/// يُشطب من الحزمة ي، والذي «ينمو أبطأ» يبقى فيها حتى يُقصَر بتاريخٍ أيضاً.
/// ⇒ **ولا تُبشّر بمكسبٍ أوسعَ من قياسه** (قاعدةُ المالك ١٠).
///
/// ⚠️ **ولا يُنقل الترشيحُ النصّيُّ ولا الفرزُ إلى القاعدة**: `jsTruthy` هو
/// الحكمُ (قد تكون القيمةُ `true` أو `1` أو `"true"`)، ومنعُ التكرار
/// بالمعرّف والفرزُ يبقيان في Dart **حرفياً** — فالتغييرُ يضيّق **ما يُقرأ**
/// ولا يمسّ **كيف يُحكم**.
bool scopedAnalysesReadsEnabled(Map<String, Object?> config) {
  final v = config['scopedAnalysesReads'];
  if (v == null) return true; // غائبٌ ⇒ الافتراضُ الجديد
  if (v is bool) return v; // منطقيٌّ صريحٌ ⇒ يُحترم (ومنه مخرجُ الطوارئ)
  return false; // نوعٌ لا نثق به ⇒ السلوكُ القديم (درسُ م288)
}

final scopedAnalysesReadsProvider = Provider<bool>(
  (ref) => scopedAnalysesReadsEnabled(ref.watch(appConfigProvider)),
);

/// ══ م293 — 🔴 وجدولُ الحركات كان يمسح الثلاثةَ **في كلِّ إطار** ══
///
/// م291 ضيّق **مزوّدَ الصفوف** إلى 11.6%، وأعاد المالكُ البلاغَ. وكشف تدقيقُ
/// م292 السبب: `_movesTable` — التي تُنادى من `build` — كانت تقرأ
/// `records` + `prosthetics` + `debts` **كاملةً** وتبني فوقها `IdentityIndex`
/// و`rawByCanon` في **كلِّ** إعادةِ بناء. فالمكسبُ ذهب إلى قراءةِ الصفوف
/// وبقي أثقلُ جزءٍ خارجَه. **درسٌ منهجيّ: تضييقُ مزوّدٍ لا يعني تضييقَ
/// الشاشة — تُقاس `build` نفسُها.**
///
/// 🔴 **ولا يُقصَر أيٌّ من الثلاثة — والسببُ دلاليٌّ محسوم (م181)**:
/// `IdentityIndex` يحلّ هويةَ صفٍّ **بالمشي على الروابط** (`analysisOf` ⇐
/// `debtId` ⇐ `recordId`)، وصفُّ التحليل غالباً **بلا هاتف** (على قاعدة
/// المالك: 106 صفَّ سجلٍّ فقط من 8,693 يحمل هاتفاً). فتقصيرُ القوائم يقطع
/// السلسلةَ ⇒ **الصفُّ يُنسب إلى سميِّ صاحبه أو يفقد هويته**، وهو خطأُ
/// **هويةِ مريضٍ** لا خطأُ سرعة. و`rawByCanon` كذلك يحتاج «أيَّ صفٍّ يشارك
/// الهوية» (م190) فهو عابرٌ للشهور بنيوياً.
///
/// ⇒ فالتصحيحُ **تذكيرٌ لا تضييق**: نفسُ البِنى بنفسِ المدخلات، تُبنى مرّةً
/// لكلِّ نبضةِ بيانات. فتُدفع الكلفةُ عند الفتح مرّةً، **وتصير كلُّ نقرةِ
/// فلترٍ وكلُّ حرفٍ مجانيةً** — وذاك ما يُحسّ «بطئاً» فعلاً.
///
/// ⚠️ ويُشارك هذا المزوّدَ مسارُ **الطباعة** (`_print`) الذي كان يُعيد بناءَ
/// البِنى الثلاثِ نفسِها — فلا نسختان تفترقان.
/// ══ م294 — 🔴 والفتحُ نفسُه: **لا قراءةَ جداولَ إطلاقاً** ══
///
/// م293 ذكَّر هذه البِنى فصارت تُبنى مرّةً لكلِّ نبضةٍ لا لكلِّ إطار — **وبقيت
/// تلك المرّةُ هي زمنَ الفتح**، وهو ما يشكو منه المالك. ومسبارُ م294 على شكلِ
/// الإنتاج (سجلاتٌ بلا هاتفٍ تقريباً — 1.2%) فصَّل الزمن:
///
/// | الجزء | الزمن | النسبة من الفتح |
/// |---|---|---|
/// | **القراءاتُ الثلاثُ الكاملة** | **180.5 مث** | **62%** |
/// | بناءُ `IdentityIndex` وحدَه | 2.2 مث | 1% |
/// | خريطةُ `rawByCanon` وحدَها | 3.2 مث | 1% |
///
/// ⇒ **الثقلُ ثمنُ المادّة لا العمل.** فيُستبدل الفهرسُ العالميُّ
/// بـ[LazyIdentityResolver] — نفسُ الخوارزمية، والآباءُ بـ`getById`
/// (مفتاحٌ أوّليٌّ مفهرس). ولا صفَّ يُقرأ إلا إن احتاجته سلسلةٌ فعلاً.
///
/// ## وثلاثةُ قراراتِ صحّةٍ في هذا المزوّد
///
/// ١) **`byId` سقط** — كان لهاتفِ «الزيارةِ الأصل» (`analysisOf`)، وهو الآن
///    `getById` مباشرةً: نفسُ الصفِّ بنفسِ المصدر، بلا خريطةٍ لـ8,500 صف.
///
/// ٢) 🔴 **`rawByCanon` مؤجَّلةٌ لا محذوفة.** دلالتُها «أوّلُ صفٍّ في ترتيب
///    (سجلات ⇒ تركيبات ⇒ ديون) يشارك الهويةَ» — ولا تُحاكى بقراءةٍ مفهرسة.
///    فبقيت **كما هي حرفياً**، لكنها تُبنى **عند أوّل حاجةٍ فعلية** فقط.
///    وعلى قاعدة المالك يرجع الحلّالُ فارغاً لأكثرِ الصفوف (1.2% تحمل
///    هاتفاً) ⇒ **لا تُبنى إطلاقاً في الغالب**، وإن بُنيت فبنفسِ نتيجتها
///    السابقة تماماً. أي: **صفرُ تغييرٍ في المخرَج، وصفرُ كلفةٍ في الشائع.**
///
/// ٣) والحلّالُ **مذكَّرٌ لكلِّ نبضة** فيتقاسم مخبأَه كلُّ صفوفِ الجدول —
///    فسلسلتان تمرّان بأبٍ واحدٍ لا تقرآنه مرّتين.
class AnalysesPhoneIndex {
  AnalysesPhoneIndex(this.resolver, this._rawTables);

  final LazyIdentityResolver resolver;

  /// جالبُ الجداول الثلاثة — **يُنادى عند أوّل حاجةٍ فقط**.
  final List<Map<String, Object?>> Function() _rawTables;

  Map<String, String>? _raw;

  /// م190 — قانونيٌّ ⇒ خام، ليُعرض الرقمُ بصفر البدء كما كتبه المالك.
  /// وتُبنى **عند أوّل استعلامٍ حقيقيّ** لا عند إنشاء المزوّد.
  Map<String, String> get rawByCanon {
    final cached = _raw;
    if (cached != null) return cached;
    final out = <String, String>{};
    for (final row in _rawTables()) {
      final d = '${row['phone'] ?? ''}'.replaceAll(RegExp(r'[^0-9]'), '');
      if (d.isEmpty) continue;
      // `putIfAbsent` بقصد: **الأوّلُ يفوز** — نفسُ دلالةِ الكود السابق
      // حرفياً. وتبديلُها بـ`[]=` يجعل الأخيرَ يفوز فيتغيّر الرقمُ المعروض.
      out.putIfAbsent(normPhone(d), () => d);
    }
    return _raw = out;
  }

  /// هل بُنيت الخريطةُ فعلاً؟ — للحرّاس والقياس لا للعرض.
  bool get rawWasBuilt => _raw != null;
}

final analysesPhoneIndexProvider = Provider<AnalysesPhoneIndex>((ref) {
  // نبضاتُ البيانات نفسُها التي يراقبها المصدرُ المشترك.
  ref.watch(financeRevProvider);
  ref.watch(patientsRevProvider);
  final repos = ref.watch(reposProvider);
  return AnalysesPhoneIndex(
    LazyIdentityResolver(
      records: (id) => repos.records.getById(id),
      prosthetics: (id) => repos.prosthetics.getById(id),
      debts: (id) => repos.debts.getById(id),
    ),
    () => [
      ...repos.records.getAll().cast<Map<String, Object?>>(),
      ...repos.prosthetics.getAll().cast<Map<String, Object?>>(),
      ...repos.debts.getAll().cast<Map<String, Object?>>(),
    ],
  );
});

final analysesRegistryRowsProvider = Provider<List<Map<String, Object?>>>((
  ref,
) {
  // م470 — `moneyTablesProvider` هنا **مخرجُ طوارئٍ وحدَه** (المفتاحُ مطفأٌ
  // ⇒ السلوكُ القديمُ حرفياً). والمسارُ المشحونُ مقصورٌ منذ م291: الحكمُ
  // `jsTruthy(isAnalysis)` على الصفِّ نفسِه لا على أبيه، و`isAnalysis` ليس
  // عموداً ⇒ «المفتاحُ في الكتلة غيرُ null» مجموعةٌ أعمُّ مضمونة، ومسحُها
  // بالفهرس الجزئي يكفي لأن ترتيب العرض يتبع يوم القبض ثم المعرّف.
  // وتكافؤُه حقلاً بحقلٍ وترتيباً في m470_finance_scoped.
  if (!ref.watch(scopedAnalysesReadsProvider)) {
    return analysesRegistryRows(ref.watch(moneyTablesProvider).records);
  }
  // نبضةُ البيانات نفسُها التي يراقبها المصدرُ المشترك — فلا يتقادم السجل.
  ref.watch(financeRevProvider);
  ref.watch(patientsRevProvider);
  return analysesRegistryRows(
    ref.watch(reposProvider).records.getWhereJsonFlagPresent('isAnalysis'),
  );
});

/// م154 — شاشة «إيراد التحاليل الثلاثية» داخل السجلات (الهاتف): السجل
/// الدائم الكامل بفلاتره — انتقل من الخزينة بقرار المالك، فالخزينة صارت
/// شهريةً تصفر وهذا أرشيفٌ تاريخي لا يصفر.
class AnalysesRegistryScreen extends StatelessWidget {
  const AnalysesRegistryScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text(
          revenueTitle,
          style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
        ),
        centerTitle: true,
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
        children: const [AnalysesRegistryCard(dense: true)],
      ),
    );
  }
}

/// م154 — مدخل السجل المثبّت (بطاقة/صفّ مضغوط): يظهر أعلى قائمة المرضى
/// على الجهازين ويفتح السجل الكامل — لا يظهر إلا حين الميزة مفعّلة.
class AnalysesRegistryEntry extends StatelessWidget {
  const AnalysesRegistryEntry({super.key, required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: GlassColors.of(context).surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color:
              (GlassColors.active(context)
                      ? GlassColors.of(context).brandIcon
                      : GlassColors.of(context).green)
                  .withValues(alpha: .35),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: const Key('anal-registry-entry'),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              Icon(
                Icons.add_chart_rounded,
                size: 18,
                color: (GlassColors.active(context)
                    ? GlassColors.of(context).brandIcon
                    : GlassColors.of(context).green),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  revenueTitle,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                    color: GlassColors.of(context).brandText,
                  ),
                ),
              ),
              Text(
                'السجل الكامل',
                style: TextStyle(
                  fontSize: 11,
                  color: GlassColors.of(context).mut2,
                ),
              ),
              const SizedBox(width: 4),
              Icon(
                Icons.chevron_right_rounded,
                size: 18,
                color: GlassColors.of(context).mut,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// بطاقة سجلات التحاليل الثلاثية — نموذجا سطح المكتب والهاتف من مصدرٍ واحد.
class AnalysesRegistryCard extends ConsumerStatefulWidget {
  const AnalysesRegistryCard({
    super.key,
    this.dense = false,
    this.showIndex = false,
    this.showDate = false,
    this.inlineTotal = false,
    this.drawStep,
  });

  /// true = قائمة الهاتف المكثفة؛ false = جدول سطح المكتب الكامل.
  final bool dense;

  /// م155 — عمود «#» التسلسلي في جدول سطح المكتب (لوح السجلات).
  final bool showIndex;

  /// م155 — عمود «التاريخ» في جدول سطح المكتب (لوح السجلات).
  final bool showDate;

  /// م155 — صف «الإجمالي» ختاماً داخل الجدول (مجموع الظاهر بعد الفلاتر).
  final bool inlineTotal;

  /// م316 — حجمُ دفعةِ الرسم. `null` = [kAnalysesDrawStep].
  ///
  /// 🔴 **موجودٌ لأجلِ القياس**: بلا وسيلةٍ لرسمِ السجلِّ كلَّه لا يمكن
  /// إثباتُ أنّ الطيَّ نفع — و«قياسُ ما قبلُ» بعد التغيير مستحيلٌ بلا مقبض.
  /// ولا تمرّره الشاشاتُ الحيّة.
  final int? drawStep;

  @override
  ConsumerState<AnalysesRegistryCard> createState() =>
      _AnalysesRegistryCardState();
}

class _AnalysesRegistryCardState extends ConsumerState<AnalysesRegistryCard> {
  final _searchCtl = TextEditingController();

  /// م276/ح — النصُّ المطبَّق على الترشيح (مؤجَّلٌ ٢٨٠ مث بعد آخر حرف).
  ///
  /// 🔴 والفصلُ بين «ما يُكتب» و«ما يُرشَّح به» ليس تجميلاً: بلا تأجيلٍ
  /// يُعاد بناءُ الشجرة كلِّها مع كلِّ ضغطةِ مفتاح — والكاتبُ السريع يدفع
  /// ثمنَ كلِّ حرفٍ مرّتين (بناءٌ ثم بناءٌ يُلغيه). ٢٨٠ مث هي القيمةُ
  /// المعتمَدة في م263 لبحث المرضى — فالسلوكُ واحدٌ في الشاشتين.
  String _query = '';
  String _typeId = '';
  bool _acting = false;
  Timer? _searchDebounce;

  /// وضع فلتر الطريقة: 'all' | 'cash' | 'transfer'.
  String _mode = 'all';

  /// فلتر العيادة — فارغ = كل العيادات.
  String _clinic = '';

  // ── م316 — 🔴 السجلُّ يُرسم على دفعات ────────────────────────────────────
  //
  // **بلاغُ المالك (الثالثُ على هذه الشاشة)**: «بطيء بالفتح». وم276 ضيّق
  // البناءَ المتكرِّر، وم293 أسقط ثلاثةَ مسوحٍ في كلِّ إطار — وبقي البطء.
  //
  // والقياسُ (م316) دلّ على الطبقةِ التي لم تُلمس: القراءةُ **31.6 مث** على
  // عشرين ألفَ صفٍّ و**160.8 مث** على مئةِ ألف — لكنّ الجدولَ يبني
  // **990** ثم **5,036** سطراً ودجاتٍ **دفعةً واحدةً** في `Column` (لا
  // قائمةً كسولة). فالثقلُ في الرسم لا في القراءة.
  //
  // ⚠️ **وفهرسُ التعبير جُرِّب فسقط**: خطةُ SQLite بقيت `SCAN records`
  // (`IS NOT NULL` لا ينتقي فهرساً هنا) والزمنُ لم يتغيّر — فلم يُضَف.
  // (ولا يُضاف فهرسٌ لا يُقاس أثرُه — درسُ الفهرس المكرَّر في م302.)
  //
  // 🔴 **والطيُّ عرضٌ لا ترشيح**: المجموعُ وعددُ البنود والطباعةُ تبقى على
  // **كلِّ** الصفوف. فلا رقمَ مالِيٌّ يتغيّر بقرش.

  /// كم سطراً يُرسم الآن. يكبر بزرِّ «عرض المزيد».
  late int _drawLimit = widget.drawStep ?? kAnalysesDrawStep;

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchCtl.dispose();
    super.dispose();
  }

  void _onSearchChanged(String v) {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 280), () {
      if (!mounted) return;
      setState(() {
        _query = v;
        _drawLimit =
            widget.drawStep ?? kAnalysesDrawStep; // فلترٌ جديدٌ ⇒ من أوّله
      });
    });
  }

  /// عيادة الصف للعرض (clinic ثم clinic_id احتياطاً — نفس اصطلاح الفلتر).
  static String _rowClinic(_JMap r) {
    if (centerReceipt(r)) return 'المركز';
    final c = '${r['clinic'] ?? ''}'.trim();
    if (c.isNotEmpty && c != 'null') return c;
    return '${r['clinic_id'] ?? ''}'.trim();
  }

  /// م189 — رقم هاتف الصفّ للعرض (طلب المالك: عمودٌ يميّز مريضاً عن سميّه).
  ///
  /// ثلاثة مصادر بالترتيب: عمودُه الخام ⇐ **الخام من زيارته الأصل**
  /// (`analysisOf` — فصفوفُ ما قبل م189 المكتوبة بلا هاتف تظهر بأرقامها)
  /// ⇐ القانوني من الحلّال الموروث. الخام مقدَّمٌ ليقرأ المالك الرقم كما
  /// كتبه (بصفر البدء) لا مطبَّعاً.
  ///
  /// م190 — وحين لا يبقى إلا القانوني (بلا صفر البدء) يُردُّ شكلُه الخام من
  /// أي صفٍّ يشاركه الهوية ([rawByCanon]) — فلا يرى المالك رقماً ناقص
  /// الصفر أبداً (بلاغه: «يعرض رقم الهاتف بدون 0 — اجعله بصفر»).
  String _name(_JMap r) => revenuePatient(r);

  String _rowPhoneText(_JMap r, AnalysesPhoneIndex ph) {
    if (centerReceipt(r)) return '—';
    String raw(Object? v) => '${v ?? ''}'.replaceAll(RegExp(r'[^0-9]'), '');
    final own = raw(r['phone']);
    if (own.isNotEmpty) return own;
    // م294 — الأبُ بقراءةٍ بالمفتاح الأوّليّ بدل خريطةٍ لكلِّ السجلات.
    final parentId = '${r['analysisOf'] ?? ''}';
    if (parentId.isNotEmpty && parentId != 'null') {
      final parent = ref.read(reposProvider).records.getById(parentId);
      if (parent != null) {
        final p = raw(parent['phone']);
        if (p.isNotEmpty) return p;
      }
    }
    if (_name(r).isEmpty) return '—';
    final canon = ph.resolver.phoneOf(r);
    // 🔴 الخريطةُ لا تُبنى إلا هنا — وهذا السطرُ لا يُنفَّذ لأكثرِ الصفوف.
    if (canon.isEmpty) return '—';
    return ph.rawByCanon[canon] ?? canon;
  }

  /// م190 — فتح ملف المريض من السجل (طلب المالك) بهويته **الموروثة**:
  /// صفُّ التحليل قد يكون بلا هاتف، فتُحلّ هويته عن زيارته الأصل — وبها
  /// يفتح ملف صاحبه لا ملف سميّه. بلا عيادة لا ملف، فنكتفي بتنبيه.
  void _openPatient(_JMap r, PhoneResolver idx) {
    if (centerReceipt(r)) return;
    final name = '${r['name'] ?? r['patient_name'] ?? ''}'.trim();
    final clinic = _rowClinic(r);
    if (name.isEmpty || clinic.isEmpty) {
      showAppToast(context, 'لا يمكن فتح الملف: بيانات الصف ناقصة');
      return;
    }
    final repos = ref.read(reposProvider);
    final target = resolvePatientProfileTarget(
      repos,
      name: name,
      patientId: '${r['patient_id'] ?? ''}',
      phone: '${r['phone'] ?? ''}',
      clinic: clinic,
      identity: identityOfRow(r, idx),
    );
    if (target == null) {
      showAppToast(context, 'تعذّر تحديد ملف المريض بدقة');
      return;
    }
    Navigator.of(
      context,
    ).push(MaterialPageRoute(builder: (_) => patientProfileForTarget(target)));
  }

  @override
  Widget build(BuildContext context) {
    if (!ref.watch(revenueAccessProvider)) return const SizedBox.shrink();
    ref.watch(financeRevProvider);
    final cur = ref.watch(currencyProvider);
    final clinics = ref.watch(clinicsProvider);
    final n = formatNumber;
    final today = getCurrentDate();
    final month = today.length >= 7 ? today.substring(0, 7) : today;

    // م276/ح — من المصدر المذكَّر: لا `getAll()` ولا فرزَ في كلِّ إطار.
    final history = ref.watch(revenueHistoryProvider);
    final available = ref.watch(analysesRegistryRowsProvider);
    final assigned = staffClinicsOf(ref.watch(currentStaffProvider));
    final allRows = assigned.isEmpty
        ? available
        : [
            for (final r in available)
              if (assigned.contains(revenueClinic(r))) r,
          ];
    final cfg = ref.watch(appConfigProvider);
    final types = revenueTypes(cfg);
    final labels = {
      if (types.values.any((t) => t.pharmacy && t.enabled) || allRows.any(pharmacyReceipt))
        pharmacyGroup: 'الصيدلية',
      for (final t in types.values)
        if (t.enabled) t.id: t.name,
    };
    for (final row in allRows) {
      final id = revenueId(row);
      labels.putIfAbsent(id, () => types[id]?.name ?? revenueLabel(row));
    }
    final selected = labels.containsKey(_typeId) ? _typeId : '';
    final writable = ref.watch(clinicMutationAllowedProvider);
    final canAdd =
        writable &&
        types.values.any((t) => t.enabled) &&
        staffAllowed('records.add') &&
        assigned.isEmpty;
    final visible = filterAnalysesRows(
      allRows,
      query: _query,
      typeId: selected,
      mode: _mode,
      clinic: _clinic,
    );
    final total = currentMonthTotal(visible, today: today);
    final det = staffAllowed('treasury.details');

    // م187 — هوية حاوية «جدول الحركات» حرفياً: بيضاء مسطّحة بزوايا 12
    // وحدٍّ رقيق (بدل ارتفاع Card) — فتتطابق البطاقتان بصرياً.
    return Container(
      key: const Key('anal-reg-card'),
      decoration: BoxDecoration(
        color: (GlassColors.active(context)
            ? GlassColors.of(context).surface.withValues(alpha: .90)
            : Colors.white),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: GlassColors.of(context).line, width: .8),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 10, 10, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // ── الرأس: أيقونة + الاسم + زر الطباعة ─────────────────────────
            Row(
              children: [
                Icon(
                  Icons.add_chart_rounded,
                  size: 18,
                  color: (GlassColors.active(context)
                      ? GlassColors.of(context).brandIcon
                      : GlassColors.of(context).green),
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    'سجل الإيرادات',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w900,
                      color: GlassColors.of(context).brandText,
                    ),
                  ),
                ),
                if (canAdd)
                  FilledButton.icon(
                    key: const Key('revenue-add'),
                    onPressed: () => _edit(null),
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      visualDensity: VisualDensity.compact,
                    ),
                    icon: const Icon(Icons.add_rounded, size: 18),
                    label: const Text('إضافة'),
                  ),
                IconButton(
                  key: const Key('anal-reg-print'),
                  visualDensity: VisualDensity.compact,
                  tooltip: 'طباعة السجل',
                  icon: Icon(
                    Icons.print_rounded,
                    size: 17,
                    color: GlassColors.of(context).brandIcon,
                  ),
                  onPressed: visible.isEmpty || !det
                      ? null
                      : () => _print(visible, cur),
                ),
              ],
            ),
            const SizedBox(height: 8),
            // ── شريط الفلترة: بحث + طريقة الدفع + العيادة (تتركب معاً) ─────
            if (history.isLoading) const LinearProgressIndicator(minHeight: 2),
            if (history.hasError)
              TextButton.icon(
                onPressed: () => ref.invalidate(revenueHistoryProvider),
                icon: const Icon(Icons.refresh, size: 17),
                label: const Text('السجل المحفوظ على الجهاز · تحديث'),
              ),
            if (labels.isNotEmpty)
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final e in {'': 'الكل', ...labels}.entries)
                      Padding(
                        padding: const EdgeInsetsDirectional.only(
                          end: 6,
                          bottom: 8,
                        ),
                        child: ChoiceChip(
                          key: ValueKey('revenue-filter-${e.key}'),
                          label: Text(e.value),
                          selected: selected == e.key,
                          onSelected: (_) => setState(() {
                            _typeId = e.key;
                            _drawLimit = widget.drawStep ?? kAnalysesDrawStep;
                          }),
                        ),
                      ),
                  ],
                ),
              ),
            _filterBar(clinics, showClinics: _clinic.isNotEmpty ||
                allRows.any((r) => revenueClinic(r).isNotEmpty)),
            const SizedBox(height: 8),
            // ── الجسم: جدول سطح المكتب أو قائمة الهاتف المكثفة ─────────────
            if (visible.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 18),
                child: Center(
                  child: Text(
                    allRows.isEmpty
                        ? (types.values.any((t) => t.enabled)
                              ? 'لا توجد إيرادات إضافية بعد'
                              : 'أضف نوعًا من الإعدادات ← الإيرادات الإضافية للمركز')
                        : 'لا نتائج مطابقة للفلاتر',
                    key: const Key('anal-reg-empty'),
                    style: TextStyle(
                      fontSize: 12,
                      color: GlassColors.of(context).mut,
                    ),
                  ),
                ),
              )
            else
              // م187 — جدول واحد بهوية الحركات للهاتف والكمبيوتر معاً.
              _movesTable(visible, cur, n),
            // ── التذييل: إجمالي الشهر الميلادي الجاري وحده ─────────────────
            const SizedBox(height: 8),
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
                  Expanded(
                    child: Text(
                      'إجمالي الشهر الحالي ($month)',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: GlassColors.of(context).strong,
                      ),
                    ),
                  ),
                  Text(
                    det ? '${n(total)} $cur' : '—',
                    key: const Key('anal-reg-total'),
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w900,
                      color: GlassColors.of(context).green,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ── شريط الفلترة ──────────────────────────────────────────────────────────

  Widget _filterBar(List<String> clinics, {required bool showClinics}) {
    final search = TextField(
      key: const Key('anal-reg-search'),
      controller: _searchCtl,
      style: const TextStyle(fontSize: 12.5),
      decoration: InputDecoration(
        isDense: true,
        hintText: 'بحث بالنوع أو الاسم أو الهاتف أو الملاحظة',
        prefixIcon: const Icon(Icons.search_rounded, size: 16),
        prefixIconConstraints: const BoxConstraints(
          minWidth: 30,
          minHeight: 30,
        ),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
        contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      ),
      onChanged: _onSearchChanged,
    );
    // نمط عنوان المقطع يُمرَّر على النص نفسه (يندمج مع النمط الموروث
    // فتبقى عائلة خط التطبيق) — لا عبر styleFrom(textStyle) الذي يستبدله.
    const segTxt = TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700);
    final paySeg = SegmentedButton<String>(
      key: const Key('anal-reg-filter'),
      style: SegmentedButton.styleFrom(
        visualDensity: VisualDensity.compact,
        backgroundColor: GlassColors.of(context).surface2,
        foregroundColor: GlassColors.of(context).mut,
        selectedBackgroundColor: (GlassColors.active(context)
            ? GlassColors.of(context).brand600
            : GlassColors.of(context).green),
        selectedForegroundColor: Colors.white,
        side: BorderSide(
          color: GlassColors.of(context).green.withValues(alpha: .40),
        ),
      ),
      showSelectedIcon: false,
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
      selected: {_mode},
      onSelectionChanged: (s) => setState(() {
        _mode = s.first;
        _drawLimit = widget.drawStep ?? kAnalysesDrawStep;
      }),
    );
    final clinicDd = DropdownButtonFormField<String>(
      key: const Key('anal-reg-clinic'),
      initialValue: _clinic,
      isDense: true,
      // يتمدد لعرض قيده ويقصّ النص الطويل — يمنع فيض الصف على الشاشات
      // الضيقة (النموذج المكثف) بدل أن يفرض عرضه الجوهري.
      isExpanded: true,
      decoration: InputDecoration(
        isDense: true,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
        contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      ),
      // نمط البنود على النصوص نفسها (يندمج مع الموروث فتبقى عائلة الخط).
      items: [
        DropdownMenuItem(
          value: '',
          child: Text(
            'كل العيادات',
            style: TextStyle(
              fontSize: 12,
              color: GlassColors.of(context).strong,
            ),
          ),
        ),
        for (final c in clinics)
          DropdownMenuItem(
            value: c,
            child: Text(
              c,
              style: TextStyle(
                fontSize: 12,
                color: GlassColors.of(context).strong,
              ),
            ),
          ),
      ],
      onChanged: (v) => setState(() {
        _clinic = v ?? '';
        _drawLimit = widget.drawStep ?? kAnalysesDrawStep;
      }),
    );

    // الهاتف: البحث سطرٌ ثم العيادة سطرٌ ثم الطريقة — رصٌّ عمودي لأن عرض
    // المقاطع الثلاثة + القائمة معاً يفيض على الشاشات الضيقة؛
    // سطح المكتب: صفٌّ واحد.
    if (widget.dense) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          search,
          const SizedBox(height: 6),
          if (showClinics) ...[clinicDd, const SizedBox(height: 6)],
          Center(child: paySeg),
        ],
      );
    }
    return Row(
      children: [
        Expanded(flex: 3, child: search),
        const SizedBox(width: 8),
        paySeg,
        if (showClinics) ...[
          const SizedBox(width: 8),
          Expanded(flex: 2, child: clinicDd),
        ],
      ],
    );
  }

  // ── م187 — جدول واحد بهوية «جدول الحركات» في الخزينة ────────────────
  //
  // قرار المالك: «تحويل شكل التحاليل الثلاثية بالسجلات إلى جدول مشابه
  // جدول الحركات في الخزينة (مشابه تماماً) مع بقاء إمكانية الحذف
  // والتعديل — تغيير تصميم بس». فزال ازدواج (جدول مكتبي + بطاقات هاتف)
  // إلى **جدول واحد** بنسختين كالحركات حرفياً: صفّ رؤوس بخطّ الرؤوس
  // نفسه، وفواصل بين الصفوف، وشارة دفعٍ ملوّنة، وأرقام بخطٍّ جدوليّ،
  // وتذييل مجموعٍ أخضر. المنطق (الفلاتر/التعديل/الحذف/الطباعة) لم يُمس.

  TextStyle _head() => TextStyle(
    fontSize: 11,
    fontWeight: FontWeight.w800,
    color: GlassColors.of(context).mut2,
  );

  /// عرض أعمدة الحركات نفسها: التاريخ/الدفع/القيمة ثابتة والاسم يتمدد.
  double get _wDate => widget.dense ? 74 : 92;
  // م190 — نِسَب الأعمدة (رأساً وصفّاً): الاسم أعرضها، ثم الهاتف والعيادة
  // متساويان، ثم الدفع والقيمة. مصدرٌ واحد ⇒ تناظرٌ حتمي بلا حسابات يدوية.
  int get _fName => 3;
  int get _fPhone => widget.dense ? 3 : 2;
  int get _fClinic => 2;
  int get _fPay => 2;
  int get _fVal => 2;
  double get _wAct => widget.dense ? 34 : 34;

  Widget _movesTable(List<_JMap> rows, String cur, String Function(Object?) n) {
    // م294 — 🔴 **تعبئةُ الآباء بدفعةٍ واحدةٍ قبل بناءِ الصفوف.**
    //
    // الجدولُ يبني كلَّ صفوفه (حلقةُ `for`)، فبلا هذه السطور تصير الهويةُ
    // ألفَ بحثةٍ بالمفتاح ⇒ **لا مكسبَ** (×1.1 مقيسٌ). ومعها استعلامٌ واحدٌ
    // للآباء المعروفين سلفاً ⇒ ×2.3 على زمن الفتح.
    // م316 — وتعبئةُ الآباء **للمرسومِ وحدَه**: الهويةُ تُحلّ لسطرٍ يُرسم،
    // فتعبئتُها لآلافٍ مطويّةٍ عملٌ لا يراه أحد.
    final drawn = rows.length < _drawLimit ? rows.length : _drawLimit;
    {
      final repos = ref.read(reposProvider);
      ref
          .read(analysesPhoneIndexProvider)
          .resolver
          .prefetch(
            rows.take(drawn).toList(),
            recordsBatch: (ids) =>
                repos.records.getByIds(ids).cast<Map<String, Object?>>(),
            prostheticsBatch: (ids) =>
                repos.prosthetics.getByIds(ids).cast<Map<String, Object?>>(),
            debtsBatch: (ids) =>
                repos.debts.getByIds(ids).cast<Map<String, Object?>>(),
          );
    }
    // م168 — التعديل/الحذف بالتفعيل وحده: بعد الإيقاف عرضٌ تاريخي فقط.
    final cfg = ref.watch(appConfigProvider);
    final triOn = triAnalysesEnabled(cfg);
    final writable = ref.watch(clinicMutationAllowedProvider);
    final clinics = ref.watch(writableClinicsProvider);
    final centerAccess = staffClinicsOf(ref.watch(currentStaffProvider)).isEmpty;
    bool editable(_JMap r) =>
        (centerReceipt(r) ? centerAccess : clinics.contains(revenueClinic(r))) &&
        (triOn || revenueId(r) != triRevenueId);

    final canEdit = writable && staffAllowed('records.edit');
    final canDel = writable && staffAllowed('records.delete');
    final det = staffAllowed('treasury.details');
    final fs = widget.dense ? 11.5 : 12.5;
    final gap = widget.dense ? 8.0 : 10.0;
    // م189 — مصدر أرقام عمود الهاتف: صفوف السجلات بمعرّفاتها (للوراثة عن
    // الزيارة الأصل) + الحلّال الموروث احتياطاً.
    // م293 — ومن **المزوّد المذكَّر** لا ثلاثةِ مسوحٍ في كلِّ إطار.
    final ph = ref.watch(analysesPhoneIndexProvider);
    // 🔴 م316 — والمجموعُ والعدُّ يُحسبان على **كلِّ** الصفوف لا المرسومةِ
    // منها: الطيُّ عرضٌ لا ترشيح، فلا قرشَ يتغيّر (قاعدةُ المالك ٩).
    int visibleSum = 0;
    for (final r in rows) {
      visibleSum += toCents(r['amount']);
    }

    Widget? actions(_JMap row) => !editable(row)
        ? null
        : PopupMenuButton<String>(
            key: Key('anal-reg-menu-${row['id']}'),
            tooltip: 'خيارات',
            padding: EdgeInsets.zero,
            itemBuilder: (_) => [
              if (canEdit)
                PopupMenuItem(
                  key: Key('anal-reg-edit-${row['id']}'),
                  value: 'edit',
                  child: const Text('تعديل', style: TextStyle(fontSize: 12.5)),
                ),
              if (canDel)
                PopupMenuItem(
                  key: Key('anal-reg-del-${row['id']}'),
                  value: 'del',
                  child: Text(
                    'حذف',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: GlassColors.of(context).red,
                    ),
                  ),
                ),
            ],
            onSelected: (v) => v == 'edit' ? _edit(row) : _delete(row),
            child: Icon(
              Icons.more_vert_rounded,
              size: 16,
              color: GlassColors.of(context).mut2,
            ),
          );

    final compact = widget.dense && MediaQuery.sizeOf(context).width < 520;
    Widget receipt(_JMap row) {
      final colors = GlassColors.of(context);
      final name = _name(row);
      final phone = _rowPhoneText(row, ph);
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              flex: 5,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    receiptDescription(row),
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                      color: colors.brandText,
                    ),
                  ),
                  if (name.isNotEmpty)
                    InkWell(
                      key: Key('anal-reg-open-${row['id']}'),
                      onTap: centerReceipt(row)
                          ? null
                          : () => _openPatient(row, ph.resolver),
                      child: Text(
                        name,
                        style: const TextStyle(
                          fontWeight: FontWeight.w600,
                          decoration: TextDecoration.underline,
                        ),
                      ),
                    ),
                  if (phone != '—')
                    Text(
                      phone,
                      key: Key('anal-reg-phone-${row['id']}'),
                      textDirection: TextDirection.ltr,
                      style: TextStyle(color: colors.mut, fontSize: 12),
                    ),
                  Text(
                    '${_rowClinic(row)} · ${revenueDay(row)}',
                    style: TextStyle(color: colors.mut, fontSize: 11.5),
                  ),
                  if (jsTruthy(row['extraRevenueNote']))
                    Text(
                      '${row['extraRevenueNote']}',
                      style: TextStyle(color: colors.strong, fontSize: 12),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              flex: 3,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      '${n(row['amount'])} $cur',
                      style: TextStyle(
                        color: colors.green,
                        fontSize: 15,
                        fontWeight: FontWeight.w900,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                  const SizedBox(height: 4),
                  _payChip(row),
                ],
              ),
            ),
            if (canEdit || canDel)
              SizedBox(width: 36, height: 46, child: actions(row)),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (compact) ...[
          Row(
            children: [
              Expanded(
                child: Text(
                  'الحركات (${rows.length})',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (det)
                Flexible(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      '${n(fromCents(visibleSum))} $cur',
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ),
            ],
          ),
          for (final row in rows.take(drawn)) ...[
            Divider(height: 1, color: GlassColors.of(context).line),
            receipt(row),
          ],
        ] else ...[
          // ── رأس الجدول (هوية الحركات: فواصل واضحة وتوسيط الدفع والقيمة) ──
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: Row(
              children: [
                if (widget.showIndex)
                  SizedBox(
                    width: 26,
                    child: Text(
                      '#',
                      style: _head(),
                      textAlign: TextAlign.center,
                    ),
                  ),
                if (widget.showDate)
                  SizedBox(
                    width: _wDate,
                    child: Text('التاريخ', style: _head()),
                  ),
                SizedBox(width: gap),
                // م190 — شبكة نسبٍ واحدة للرأس وللصفوف (بلاغ المالك: «لا يوجد
                // تناظر بحجم الأعمدة»): كانت الأسماء والعيادات تتمدد بينما
                // الهاتف والدفع والقيمة بعروضٍ ثابتة صغيرة، فيتكدّس نصف الجدول
                // يميناً ويبقى يسارُه فارغاً. النِّسَب أدناه مصدرٌ واحد للاثنين.
                Expanded(
                  flex: _fName,
                  child: Text(
                    'النوع والمريض',
                    style: _head(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                SizedBox(width: gap),
                // م189 — عمود رقم الهاتف بعد الاسم: يميّز المريض عن سميّه.
                Expanded(
                  flex: _fPhone,
                  child: Text(
                    'الهاتف',
                    style: _head(),
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                SizedBox(width: gap),
                Expanded(
                  flex: _fClinic,
                  child: Text(
                    'العيادة',
                    style: _head(),
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                SizedBox(width: gap),
                Expanded(
                  flex: _fPay,
                  child: Text(
                    'الدفع',
                    style: _head(),
                    textAlign: TextAlign.center,
                  ),
                ),
                SizedBox(width: gap),
                Expanded(
                  flex: _fVal,
                  child: Text(
                    'القيمة',
                    style: _head(),
                    textAlign: TextAlign.center,
                  ),
                ),
                if (canEdit || canDel) SizedBox(width: _wAct),
              ],
            ),
          ),
          Divider(height: 1, color: GlassColors.of(context).line),
          for (var i = 0; i < drawn; i++) ...[
            Padding(
              padding: EdgeInsets.symmetric(
                horizontal: 8,
                vertical: widget.dense ? 5 : 6,
              ),
              child: Row(
                children: [
                  if (widget.showIndex)
                    SizedBox(
                      width: 26,
                      child: Text(
                        '${i + 1}',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: fs - 1.5,
                          fontWeight: FontWeight.w700,
                          color: GlassColors.of(context).mut2,
                        ),
                      ),
                    ),
                  if (widget.showDate)
                    SizedBox(
                      width: _wDate,
                      child: Text(
                        revenueDay(rows[i]),
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: fs - 1,
                          fontWeight: FontWeight.w700,
                          color: GlassColors.of(context).ink,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  SizedBox(width: gap),
                  // م190 — الاسم مفتاحُ ملف المريض (طلب المالك): يفتح ملفه
                  // **بهويته الموروثة** عن زيارته — فيفتح ملف صاحبه لا سميّه.
                  Expanded(
                    flex: _fName,
                    child: InkWell(
                      key: Key('anal-reg-open-${rows[i]['id']}'),
                      onTap: centerReceipt(rows[i]) || _name(rows[i]).isEmpty
                          ? null
                          : () => _openPatient(rows[i], ph.resolver),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            receiptDescription(rows[i]),
                            style: TextStyle(
                              fontSize: fs,
                              fontWeight: FontWeight.w800,
                              color: GlassColors.of(context).brandText,
                            ),
                          ),
                          if (_name(rows[i]).isNotEmpty)
                            Text(
                              _name(rows[i]),
                              style: TextStyle(
                                fontSize: fs,
                                decoration: centerReceipt(rows[i]) ? null : TextDecoration.underline,
                              ),
                            ),
                          if (!widget.showDate)
                            Text(
                              revenueDay(rows[i]),
                              style: TextStyle(
                                fontSize: fs - 1,
                                color: GlassColors.of(context).mut,
                              ),
                            ),
                          if (jsTruthy(rows[i]['extraRevenueNote']))
                            Text(
                              '${rows[i]['extraRevenueNote']}',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: fs - 1),
                            ),
                        ],
                      ),
                    ),
                  ),
                  SizedBox(width: gap),
                  Expanded(
                    flex: _fPhone,
                    child: Text(
                      _rowPhoneText(rows[i], ph),
                      key: Key('anal-reg-phone-${rows[i]['id']}'),
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: fs - 1,
                        fontWeight: FontWeight.w700,
                        color: GlassColors.of(context).mut,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ).withFullTextOnTap(context, _rowPhoneText(rows[i], ph)),
                  ),
                  SizedBox(width: gap),
                  Expanded(
                    flex: _fClinic,
                    child: Text(
                      _rowClinic(rows[i]),
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: fs - .5,
                        fontWeight: FontWeight.w700,
                        color: GlassColors.of(context).strong,
                      ),
                    ),
                  ),
                  SizedBox(width: gap),
                  Expanded(
                    flex: _fPay,
                    child: Center(child: _payChip(rows[i])),
                  ),
                  SizedBox(width: gap),
                  Expanded(
                    flex: _fVal,
                    child: Text(
                      n(jsNumOr0(rows[i]['amount'])),
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: fs,
                        fontWeight: FontWeight.w800,
                        color: GlassColors.of(context).green,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                  // م187 — التعديل والحذف في قائمةٍ واحدة مضغوطة: تبقى القدرتان
                  // كما هما (نفس مفاتيح م145) بلا أن يتكسّر إيقاع أعمدة الحركات.
                  if (canEdit || canDel)
                    SizedBox(width: _wAct, child: actions(rows[i])),
                ],
              ),
            ),
            Divider(height: 1, color: GlassColors.of(context).line),
          ],
          // ── م316 — زرُّ «عرض المزيد» حين تُطوى بقيّةُ السطور ────────────────
        ],
        if (drawn < rows.length)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Center(
              child: TextButton.icon(
                key: const Key('anal-reg-more'),
                onPressed: () => setState(
                  () => _drawLimit += widget.drawStep ?? kAnalysesDrawStep,
                ),
                icon: Icon(
                  Icons.expand_more_rounded,
                  size: 18,
                  color: GlassColors.of(context).brandIcon,
                ),
                label: Text(
                  'عرض المزيد — بقي ${rows.length - drawn} من ${rows.length}',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    color: GlassColors.of(context).brandText,
                  ),
                ),
              ),
            ),
          ),
        // م155 — صف الإجمالي ختاماً داخل الجدول (مواصفة المالك) — بهوية
        // تذييل الحركات: كبسولة خضراء ورقمٌ جدوليّ.
        if (widget.inlineTotal)
          Container(
            key: const Key('anal-reg-inline-total'),
            margin: const EdgeInsets.only(top: 6),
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
                // م190 — التذييل بنفس نِسَب الجدول: المجموع يقع تحت عمود
                // «القيمة» بالضبط (كان بعرضٍ ثابتٍ فينزاح عنه).
                Expanded(
                  flex: _fName + _fPhone + _fClinic + _fPay,
                  child: Text(
                    'المجموع (${rows.length} بند)',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w900,
                      color: GlassColors.of(context).strong,
                    ),
                  ),
                ),
                SizedBox(width: gap * 4),
                Expanded(
                  flex: _fVal,
                  child: Text(
                    det ? n(fromCents(visibleSum)) : '—',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w900,
                      color: GlassColors.of(context).green,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                if (canEdit || canDel) SizedBox(width: _wAct),
              ],
            ),
          ),
      ],
    );
  }

  /// شارة الطريقة — أخضر للكاش وذهبيٌّ داكن للتحويل (اصطلاح جدول اليوم).
  Widget _payChip(_JMap r) {
    final isCash = r['payment'] == 'كاش';
    final color = isCash
        ? GlassColors.of(context).green
        : (GlassColors.active(context)
              ? GlassColors.of(context).orange
              : const Color(0xFF8A6D1B));
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: .10),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        '${r['payment'] ?? ''}',
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w800,
          color: color,
        ),
      ),
    );
  }

  // ── تعديل/حذف بند (قدرات م145 منقولة حرفياً بمفاتيح anal-reg-*) ──────────

  void _changed() {
    ref.read(financeRevProvider.notifier).state++;
    ref.read(patientsRevProvider.notifier).state++;
    setState(() {
      _drawLimit = widget.drawStep ?? kAnalysesDrawStep;
    });
  }

  Future<void> _edit(_JMap? r) async {
    if (_acting ||
        !ref.read(revenueAccessProvider) ||
        !gateStaff(context, r == null ? 'records.add' : 'records.edit')) {
      return;
    }
    _acting = true;
    try {
      final saved = await showDialog<bool>(
        context: context,
        builder: (_) =>
            RevenueEditor(original: r, typeId: _typeId),
      );
      if (mounted && saved == true) {
        if (r == null) {
          _typeId = '';
          _mode = 'all';
          _clinic = '';
          _query = '';
          _searchCtl.clear();
          _searchDebounce?.cancel();
        }
        _changed();
      }
    } finally {
      _acting = false;
    }
  }

  Future<void> _delete(_JMap r) async {
    if (_acting ||
        !ref.read(revenueAccessProvider) ||
        !gateStaff(context, 'records.delete')) {
      return;
    }
    final epoch = ref.read(accountEpochProvider);
    final actor = staffCreatedBy();
    final repos = ref.read(reposProvider);
    _acting = true;
    try {
      final ok = await showDialog<bool>(
        context: context,
        builder: (dctx) => AlertDialog(
          title: const Text('حذف الإيراد', style: TextStyle(fontSize: 14)),
          content: Text(
            'حذف إيراد «${revenueLabel(r)}» بقيمة '
            '${formatEditableAmount(jsNumOr0(r['amount']))}؟',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dctx, false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              key: const Key('anal-reg-del-confirm'),
              style: FilledButton.styleFrom(
                backgroundColor: (GlassColors.active(context)
                    ? const Color(0xFFB42345)
                    : GlassColors.of(context).red),
              ),
              onPressed: () => Navigator.pop(dctx, true),
              child: const Text('حذف'),
            ),
          ],
        ),
      );
      if (ok != true || !mounted || epoch != ref.read(accountEpochProvider)) {
        return;
      }
      if (!await confirmClosedDayWrite(
            context,
            repos.settings,
            revenueDay(r),
          ) ||
          !mounted) {
        return;
      }
      if (!ref.read(revenueAccessProvider) ||
          epoch != ref.read(accountEpochProvider) ||
          actor != staffCreatedBy() ||
          !ref.read(clinicMutationAllowedProvider) ||
          !gateStaff(context, 'records.delete') ||
          (centerReceipt(r)
              ? staffClinicsOf(ref.read(currentStaffProvider)).isNotEmpty
              : !ref.read(writableClinicsProvider).contains(revenueClinic(r))) ||
          !revenueUnchanged(repos.records.getById('${r['id']}'), r)) {
        showAppToast(context, 'تغيّر السجل أو صلاحية الحذف. أعد فتحه');
        return;
      }
      repos.db.transaction(() {
        final batch = DeletionBatch(repos.db);
        final id = '${r['id']}';
        batch.capture(repos.records, id, () => repos.records.delete(id));
        batch.finish();
      });
      _changed();
    } catch (_) {
      if (mounted) showAppToast(context, 'تعذّر حذف الإيراد');
    } finally {
      _acting = false;
    }
  }

  Future<void> _print(List<_JMap> rows, String cur) async {
    final epoch = ref.read(accountEpochProvider);
    final staff = ref.read(currentStaffProvider);
    final fonts = await loadPdfBrand(ref);
    if (!mounted ||
        epoch != ref.read(accountEpochProvider) ||
        staff != ref.read(currentStaffProvider) ||
        !ref.read(revenueAccessProvider)) {
      return;
    }
    final n = formatNumber;
    // م293 — من المزوّد المذكَّر نفسِه الذي يستعمله الجدول، فلا تفترق
    // أرقامُ الطباعة عن أرقام الشاشة ولا يُبنى الفهرسُ مرّتين.
    final ph = ref.read(analysesPhoneIndexProvider);
    var sumC = 0;
    final tableRows = <List<String>>[];
    for (final r in rows) {
      final amt = jsNumOr0(r['amount']);
      sumC += toCents(amt);
      tableRows.add([
        revenueDay(r),
        '${receiptDescription(r)} ${_name(r)}',
        // م189 — الهاتف في الطباعة أيضاً (توأم عمود الشاشة).
        _rowPhoneText(r, ph),
        _rowClinic(r),
        '${r['payment'] ?? ''}',
        '${n(amt)} $cur',
      ]);
    }
    final sum = fromCents(sumC);
    final today = getCurrentDate();
    final bytes = await simpleTablePdf(
      fonts,
      title: revenueTitle,
      subtitle: 'تاريخ الطباعة $today',
      headers: const [
        'التاريخ',
        'النوع والمريض',
        'الهاتف',
        'العيادة',
        'الطريقة',
        'السعر',
      ],
      rows: tableRows,
      totRow: ['إجمالي النتائج', '', '', '', '', '${n(sum)} $cur'],
    );
    if (!mounted ||
        epoch != ref.read(accountEpochProvider) ||
        staff != ref.read(currentStaffProvider) ||
        !ref.read(revenueAccessProvider)) {
      return;
    }
    final msg = await printOrSharePdf(
      ref.read(dbDirProvider),
      bytes,
      'analyses_registry.pdf',
      context: context,
    );
    if (mounted) {
      showAppToast(context, msg);
    }
  }
}
