/// م230 — **مصدرٌ واحدٌ مذكّرٌ لجداول المال، لكلِّ الشاشات وكلتا النسختين.**
///
///  ## لماذا وُجد هذا الملف
///
///  بناه م225 داخل شاشةِ لوحةِ المكتب باسمٍ يبدأ بـ«desk»، فاستفادت منه
///  نسخةُ **المكتب** وحدَها — والاسمُ نفسُه كان جزءاً من سبب الغفلة. وسأل المالكُ: «الإصلاحُ على نسخة
///  الديسكتوب والهاتف صح؟» — والجوابُ المقيس كان **لا**.
///
///  فجردتُ الشاشاتَ غيرَ المكتبية فوجدتُ **سبعاً** تقرأ الجداولَ في `build`،
///  ومنها ما فيه العيبُ نفسُه حرفياً: `debts_section.dart` (ديونُ الهاتف)
///  فيها `onChanged: (_) => setState(() {})` مع `getAll()` في البناء — أي
///  **مسحٌ كاملٌ لكلِّ حرفٍ يُكتب**، وهو بالضبط ما أُصلح للمكتب في م225.
///
///  فنُقل المزوّدُ إلى ملفٍ محايدٍ وسُمّي باسمٍ لا يذكر منصّة، كي لا يعود
///  أحدٌ يظنّه خاصاً بالمكتب.
///
///  ## القيدُ الحاكمُ في تصميمه
///
///  يراقب **نبضاتِ البيانات وحدَها**: `patientsRev` و`financeRev` (تُزادان
///  معاً في `bumpDataRevision`) و`apptRev`. فأيُّ كتابةٍ محلية أو دمجِ
///  مزامنةٍ يُبطله فوراً، ولا شيءَ غيرُ ذلك. فمرشّحاتُ الواجهة والبحثُ
///  والعملةُ والإعداداتُ تُعيد البناءَ **بلا قراءةٍ واحدة**.
///
///  ودخولُ `apptRev` هنا **تصحيحٌ فرضه القياس** لا زينة: مسارٌ حقيقيٌّ يكتب
///  سجلَّ زيارةٍ يحمل حقلَ موعدٍ ثم يزيد `apptRev` وحدَه. ولمّا افترضتُ
///  الانفصالَ أسقطت الحزمةُ ثلاثةَ اختبارات (م169) لأن الموعدَ المشتقَّ
///  اختفى من جدول الأسبوع. والكتابةُ لكلِّ حرفٍ لا تمسّ `apptRev`، فلا
///  ينقص من المكسب شيء.
///
///  ولا يقرأ المصادقة — **درسُ م219** حيث أسقطت دورةُ اعتمادٍ 478 اختباراً.
///
///  ## ولماذا مصدرٌ **واحدٌ** لا واحدٌ لكلِّ شاشة
///
///  الشاشاتُ تقرأ **نفسَ الجداول الثلاثة**. فمصدرٌ لكلِّ شاشةٍ يعني نسخاً
///  متعدّدةً في الذاكرة، وعملاً مضاعفاً عند كلِّ نبضة، **واحتمالَ أن تُبطَل
///  إحداها دون الأخرى فتظهر شاشتان بأرقامٍ مختلفةٍ لحظةً**. فالوحدةُ هنا
///  قرارُ صحّةٍ قبل أن تكون قرارَ أداء.
library;

import 'dart:async' show unawaited;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/utils/js_compat.dart' show getCurrentDate;
import '../../data/db/local_db.dart' show LocalDb, parseRowDataInPlace;
import '../../data/repositories/repositories.dart' show Repositories;
import '../../data/sync/db_sync.dart' show getMetaValue;
import '../../data/sync/transport.dart' show MoneySnapshotTransport;
import '../../app/providers.dart';
import '../appointments/appointments_tab.dart' show apptRevProvider;
import '../patients/patients_tab.dart' show patientsRevProvider;
import 'finance_screen.dart' show financeRevProvider;
import 'money_coverage_registry.dart' show trackMoneyRange;
import 'money_snapshot_sync.dart'
    show discoverRemoteMoneyYears, readRemoteMoneyYears;
import 'profits_logic.dart' show profitYears;

typedef MoneyTables = ({
  List<Map<String, Object?>> records,
  List<Map<String, Object?>> prosthetics,
  List<Map<String, Object?>> debts,
});

/// م303 — جداولُ دفترِ اليوم: الثلاثةُ المعتادةُ **ومعها** صفوفُ فهرسِ
/// علامات التحاليل، في **مزوّدٍ واحدٍ** (انظر [dayTablesProvider] للسبب).
typedef DayTables = ({
  List<Map<String, Object?>> records,
  List<Map<String, Object?>> prosthetics,
  List<Map<String, Object?>> debts,
  List<Map<String, Object?>> analysisRows,
});

/// م303 — الجداولُ الكاملةُ في ثوبِ [DayTables]، **بلا نسخٍ ولا تغييرِ سلوك**.
///
/// مسارُ الإطفاء: نفسُ الكائناتِ الثلاثةِ بعينها، و`analysisRows` **هي
/// قائمةُ السجلات نفسُها** — و`buildAnalysisIndex` يتجاهل غيرَ التحاليل
/// أصلاً، فتمريرُ الجدولِ كلِّه **هو السلوكُ القديم حرفياً**.
DayTables dayTablesFromFull(MoneyTables src) => (
      records: src.records,
      prosthetics: src.prosthetics,
      debts: src.debts,
      analysisRows: src.records,
    );

/// م280/ي-1 · **م288 — مُشغَّلٌ افتراضياً بإذن المالك.**
///
/// شُحن مطفأً في م280 عملاً بقاعدة المالك: كلُّ ميزةٍ عاليةِ الأثر تُشحن
/// مطفأةً حتى يأذن. **وأذِن في 2026-08-31** بعد أن أُثبت في م279…م282 أنّ
/// **لا رقمَ ماليَّ يتغيّر بقرش** عبر 191 حقلاً — ومنها حالاتٌ عدائيةٌ لا
/// يولّدها مولّدُ البيانات (دفعةٌ على دَينٍ من شهرٍ سابق).
///
/// ## 🔴 ولماذا `!= false` لا `== true`
///
/// أجهزةُ المالك القائمةُ **لا تحمل هذا المفتاحَ في إعداداتها إطلاقاً**
/// (كُتب المفتاحُ بعد نشرها، ولا هجرةَ تكتبه). فلو بقي الشرطُ `== true`
/// لبقيت الميزةُ **مطفأةً على كلِّ جهازٍ قائمٍ إلى الأبد** — ويصير القلبُ
/// إعلاناً بلا أثر. فالغائبُ يعني «اتبع الافتراضَ الجديد».
///
/// وقيمةُ `false` **الصريحةُ** تظلّ مسموعة، فيبقى الإطفاءُ **لحظياً بلا
/// تحديثِ نسخة**: [monthMoneyTablesProvider] يرجع حينها إلى الجداول
/// الكاملة نفسِها — وهذا مخرجُ الطوارئ، ولا يُنزَع.
///
/// ## 🔴 والنوعُ الغريبُ يُطفئ لا يُشغّل
///
/// كتبتُ الشرطَ أوّلاً `v != false`، فكان **نصُّ** `'false'` يُفسَّر
/// **تشغيلاً** — أي أنّ محاولةَ إطفاءٍ بقيمةٍ خاطئةِ النوع تفعل عكسَ
/// مقصودها **صامتةً**. والقاعدةُ: عند الشكِّ اسقُطْ إلى **السلوك القديم**،
/// فالإطفاءُ آمنٌ دائماً والتشغيلُ ليس كذلك.
///
///   • غائبٌ            ⇒ **مُشغَّل** (الافتراضُ الجديد).
///   • `true` / `false` ⇒ يُحترم كما هو.
///   • أيُّ نوعٍ آخر     ⇒ **مطفأ** (لا نثق بما لا نفهم).
///
/// المصدر: `app.config.scopedMonthReads`.
bool scopedMonthReadsEnabled(Map<String, Object?> config) {
  final v = config['scopedMonthReads'];
  if (v == null) return true; // غائبٌ ⇒ الافتراضُ الجديد
  if (v is bool) return v; // منطقيٌّ صريحٌ ⇒ يُحترم (ومنه مخرجُ الطوارئ)
  return false; // نوعٌ لا نثق به ⇒ السلوكُ القديم
}

final scopedMonthReadsProvider = Provider<bool>(
    (ref) => scopedMonthReadsEnabled(ref.watch(appConfigProvider)));

/// م302 — مفتاحُ **تضييقِ صفوفِ الديون** في شاشاتِ المال.
///
/// ## ما قاسه م302 ولماذا هذا البند موجودٌ أصلاً
///
/// بدأ القياسُ على «الجمعِ داخلَ SQL» (ي-1/ب · المرحلةُ ٦) فأسقطه: بعد
/// تقصيرِ القراءةِ على الشهر (م279…م288) صار الجمعُ في Dart **1%** من زمنِ
/// الشاشة والقراءةُ **99%** — و**92–94% من زمنِ الشاشة كلِّه قراءةُ جدولِ
/// الديونِ كاملاً** (158 مث من 168 عند شكلِ العشر سنين). والصفوفُ اللازمةُ
/// فعلاً **2.1%** من الجدول ⇒ **×65** في المسبار.
///
/// ## والصفوفُ اللازمةُ **مُغلَقةٌ برهاناً لا احتمالاً**
///
/// شاشاتُ المال لا تلمس الديونَ إلا في ثلاثةِ أبوابٍ كلُّها بحثٌ بمفتاح،
/// **ومداخلُها كلُّها صفوفُ المدى نفسِه** الذي يقرأه المزوّد:
///
///   • `isProsDebtPay(r, debts)` — تُنادى على `r` من **صفوفِ المدى** حصراً،
///     فتبحث بـ`r['debtId']`. ⇒ فبإحضارِ كلِّ `debtId` يحمله صفٌّ في المدى
///     **يستحيل** أن يقصُر البحث.
///   • `openDebts` — دَينٌ **تاريخُه في المدى** وحالتُه ليست `paid`.
///   • `crossMonthPayments` و`getCasesWithPayments` — دَينٌ بـ`prostheticId`
///     لتركيبةٍ **من تركيباتِ المدى**.
///
/// 🔴 **ولماذا الإغلاقُ شرطُ أمانٍ لا زينةُ برهان**: لو غاب دَينُ تركيبةٍ
/// عن المُحضَر لأرجعت `isProsDebtPay` **false**، فتُصنَّف دفعةُ دَينِ
/// تركيبةٍ **دفعةً عادية** — فينتقل مالٌ بين حصّةِ الطبيبِ والعيادةِ
/// **صامتاً** بلا خطأٍ ولا شاشةٍ فارغةٍ تُنبّه. فالإغلاقُ **بنيويٌّ**:
/// المجموعةُ مبنيّةٌ من الصفوفِ نفسِها التي ستُسأل عنها.
///
/// ## ولا شيءَ من ي-2 يُعاد فتحُه
///
/// هذا تضييقُ **صفوفٍ** لا تضييقُ **أعمدة**: الصفُّ يُرجَع بكتلته كاملةً،
/// فعقدُ `installments as List?` وعقدُ `containsKey` (م283) **لا يُلامسان**.
/// وخلاصةُ م284 بحرفها: «**المكسبُ في الصفوف لا في الأعمدة**».
///
/// ## 🔴 ويُشحن **مطفأً**
///
/// مسارُ مالٍ ⇒ قاعدةُ المالك: «أيُّ ميزةٍ عاليةِ الأثر تُشحن مطفأة حتى
/// يأذن المالك». فالغيابُ **إطفاءٌ** هنا — عكسُ [scopedMonthReadsEnabled]
/// الذي أذِن المالكُ بتشغيله في م288. وأيُّ نوعٍ لا نفهمه ⇒ إطفاءٌ أيضاً.
///
/// المصدر: `app.config.scopedDebtReads`.
/// ## ✅ **مُشغَّلٌ افتراضياً بإذن المالك (2026-09-01)**
///
/// أذِن بتفعيل التحسينات كلِّها بعد اكتمال إثباتاتها. والصيغةُ نظيرُ
/// [scopedMonthReadsEnabled] حرفياً (م288):
///
///   • غائبٌ            ⇒ **مُشغَّل** (الأجهزةُ القائمةُ لا تحمل المفتاح،
///     فلو بقي `== true` لبقيت الميزةُ مطفأةً عليها إلى الأبد).
///   • `true` / `false` ⇒ يُحترم — و`false` **مخرجُ الطوارئ** يعمل لحظياً
///     بلا تحديثِ نسخة، ولا يُنزَع.
///   • أيُّ نوعٍ آخر     ⇒ **مطفأ** (عند الشكِّ اسقُطْ إلى السلوك القديم).
bool scopedDebtReadsEnabled(Map<String, Object?> config) {
  final v = config['scopedDebtReads'];
  if (v == null) return true; // غائبٌ ⇒ الافتراضُ الجديد (إذنُ المالك)
  if (v is bool) return v; // منطقيٌّ صريحٌ ⇒ يُحترم (ومنه مخرجُ الطوارئ)
  return false; // نوعٌ لا نثق به ⇒ السلوكُ القديم
}

final scopedDebtReadsProvider = Provider<bool>(
    (ref) => scopedDebtReadsEnabled(ref.watch(appConfigProvider)));

/// م302 — صفوفُ الديونِ اللازمةُ لمدى شاشةِ مالٍ، **ولا صفَّ أكثر**.
///
/// اتحادُ الأبوابِ الثلاثةِ الموصوفةِ في [scopedDebtReadsEnabled]، مبنيّاً
/// **من [records] و[prosthetics] نفسِها** التي ستُمرَّر إلى منطقِ المال ⇒
/// فالإغلاقُ بنيويٌّ لا اتفاقيّ.
///
/// ⚠️ والدمجُ **بأولِ ظهورٍ يفوز** (`putIfAbsent`) لا بالإسناد: `debtsByIdIndex`
/// (م226) يبني فهرسَه بأولِ ظهورٍ ليطابق المسحَ الخطّيَّ الأصليّ، فلو دمجنا
/// هنا بـ«الأخيرُ يفوز» لأمكن أن يختلف الصفُّ المختارُ عند تكرارِ معرّفٍ.
List<Map<String, Object?>> debtsForRange(
  Repositories repos, {
  required List<Map<String, Object?>> records,
  required List<Map<String, Object?>> prosthetics,
  required String from,
  required String toExcl,
}) {
  final byId = <Object?, Map<String, Object?>>{};
  void take(Iterable<Map<String, Object?>> rows) {
    for (final d in rows) {
      byId.putIfAbsent(d['id'], () => d);
    }
  }

  take(repos.debts
      .getByIds([
        for (final r in records)
          if (r['debtId'] != null) '${r['debtId']}',
      ])
      .cast<Map<String, Object?>>());
  take(repos.debts
      .getByJsonDateRange(from, toExcl)
      .cast<Map<String, Object?>>());
  take(repos.debts
      .getByJsonFieldIn('prostheticId', [
        for (final q in prosthetics)
          if (q['id'] != null) '${q['id']}',
      ])
      .cast<Map<String, Object?>>());
  return byId.values.toList();
}

/// م470 — **الديونُ غيرُ المسدَّدة** (مجموعةٌ أعمُّ مضمونة) بفهرس `status`.
///
/// المستهلكون يطبّقون شرطَهم الأصليَّ `d['status'] != 'paid'` على الصفّ
/// المدموج. و`status` **عمودٌ معروفٌ** لجدول الديون، فـ`prepareForStorage`
/// يضعه في العمود ولا يدخل الكتلةَ أبداً ⇒ قيمةُ الصفِّ المدموج هي قيمةُ
/// العمود حرفياً، و`IS NULL OR <> 'paid'` تطابق `!= 'paid'` في دارت (null
/// غيرُ مسدَّد). وحارسُه: `test/m470_clinic_cards_scoped_test.dart`.
List<Map<String, Object?>> openDebtsSuperset(Repositories repos,
    {bool tableOrder = false}) {
  final db = repos.db;
  final oc = db.ownerClause();
  // ثلاثةُ فروعٍ لا `OR` واحد: الـ`OR` مع `IS NULL` يُسقط المخطِّطَ إلى مسحٍ
  // كامل (مقيس). و`INDEXED BY` لأن الإحصاءاتِ تجعله يمسح فرعَ `IS NULL`
  // وهو فارغٌ غالباً؛ والفهرسُ من المخطّط الأساس فوجودُه مضمون.
  final branches = [
    for (final w in const [
      "status < 'paid'",
      "status > 'paid'",
      'status IS NULL',
    ])
      'SELECT *${tableOrder ? ', rowid AS _rid' : ''} FROM debts INDEXED BY idx_debts_status '
          'WHERE _deleted = 0 AND $w${oc.sql}',
  ];
  final rows = db.query(branches.join(' UNION ALL '),
      [for (var i = 0; i < branches.length; i++) ...oc.params]);
  if (tableOrder) {
    // E2 — ترتيبُ مسحِ الجدول (rowid) كما كان `getAll()` ⇒ تعادلاتُ الفرز
    // في الشاشتين لا تتبدّل.
    rows.sort((a, b) => (a['_rid'] as int).compareTo(b['_rid'] as int));
    for (final r in rows) {
      r.remove('_rid');
    }
  }
  return [for (final r in rows) parseRowDataInPlace(r)];
}

/// م470 — مصدرُ **بطاقات العيادات** لشهرٍ واحد، بدل التاريخ كلِّه.
///
/// `clinicCards` تقرأ ثلاثةَ أشياء، وكلٌّ منها مجموعةٌ أعمُّ مضمونة هنا:
///   • صفوفُ الشهر (مرضى · زيارات · دخل · دفعاتُ ديون): شرطُها
///     `date.substring(0,7) == month` ⇒ كلُّ مطابقٍ في `[month, التالي)`.
///   • `hasDebt`: دَينٌ **من أيِّ شهر** يشير إلى صفٍّ من صفوف الشهر
///     (`recordId`/`prostheticId`) ⇒ يُجلب بالمعرّفات عبر فهرسيهما — وهو
///     قيدُ م299 الذي أوقف الوصلَ أوّلَ مرّة: الديونُ **لا تُقصَر بالشهر**.
///   • `cDebts`: كلُّ ديون العيادة غيرِ المسدَّدة بلا قيدِ شهر ⇒
///     [openDebtsSuperset].
///   و`prosIds` يصنّف صفَّ الشهر تركيبةً إن طابق معرّفَ **أيِّ** تركيبة ⇒
///   تُضاف التركيباتُ التي تحمل معرّفَ سجلٍّ من صفوف الشهر (تصادمٌ نظريّ).
MoneyTables clinicCardTables(Repositories repos, String month) {
  final range = monthRange(month);
  final records = repos.records
      .getForRange(range.from, range.toExcl)
      .cast<Map<String, Object?>>();
  final monthPros = repos.prosthetics
      .getForRange(range.from, range.toExcl)
      .cast<Map<String, Object?>>();
  final recIds = [for (final r in records) '${r['id']}'];
  final pros = <Map<String, Object?>>[...monthPros];
  final seenPros = <Object?>{for (final q in monthPros) q['id']};
  for (final q in repos.prosthetics.getByIds(recIds)) {
    if (seenPros.add(q['id'])) pros.add(q);
  }
  final ids = [...recIds, for (final q in monthPros) '${q['id']}'];
  final byId = <Object?, Map<String, Object?>>{};
  void take(Iterable<Map<String, Object?>> rows) {
    for (final d in rows) {
      byId.putIfAbsent(d['id'], () => d);
    }
  }

  take(repos.debts.getByJsonFieldIn('recordId', ids).cast());
  take(repos.debts.getByJsonFieldIn('prostheticId', ids).cast());
  take(openDebtsSuperset(repos));
  return (records: records, prosthetics: pros, debts: byId.values.toList());
}

/// م280/ي-1 — جداولُ المال **لشهرٍ واحد**: السجلاتُ والتركيباتُ من الفهرس،
/// **والديونُ كاملةٌ دائماً**.
///
/// ## متى يُستعمل هذا بدل [moneyTablesProvider]
///
/// في شاشةٍ **كلُّ ما تعرضه محسوبٌ على شهرٍ واحد** (الخزينة مثلاً). ولا
/// يُستعمل حيث يلزم مدىً أوسع: الأرشيفُ (كلُّ الشهور) · قائمةُ السنوات ·
/// المواعيدُ · دفترُ اليوم.
///
/// ## 🔴 لماذا الديونُ كاملةٌ ولا تُقصَر
///
/// (١) يُراجَع إليها **بالمعرّف** لتصنيف صفٍّ (`isProsDebtPay`) وقد يكون
/// الدَّينُ من شهرٍ آخرَ تماماً — فتقصيرُها يُغيّر أرقاماً (مُثبَتٌ في م279:
/// **98 حقلاً**). و(٢) قاعدةُ المالك: **الديونُ لا تُبرَّد أبداً**.
/// وجدولُها بلا عمود `date` أصلاً، فالتقصيرُ ممتنعٌ بنيوياً لا بشرطٍ يُنسى.
///
/// ## والإطفاءُ يعطي **نفسَ الكائن حرفياً**
///
/// عند الإطفاء يُعاد [moneyTablesProvider] نفسُه — لا نسخةٌ ولا مسارٌ
/// موازٍ — فلا يمكن أن يتباعد السلوكان ما دام المفتاحُ مطفأً.
final monthMoneyTablesProvider =
    Provider.autoDispose.family<MoneyTables, String>((ref, month) =>
        ref.watch(rangeMoneyTablesProvider(monthRange(month))));

/// مدىً نصفُ مفتوحٍ `[from, toExcl)` بصيغة `YYYY-MM` أو `YYYY-MM-DD`.
///
/// سجلٌّ (record) لا صنف: مساواتُه **بنيويةٌ** فيصلح مفتاحاً لعائلةِ مزوّدٍ
/// بلا كتابةِ `==`/`hashCode` — ونسيانُهما كان سيُعيد القراءةَ كلَّ بناء.
typedef MoneyRange = ({String from, String toExcl});

/// مدى شهرٍ واحد.
MoneyRange monthRange(String m) => (from: m, toExcl: _nextMonthOf(m));

/// مدىً يغطّي [years] كلَّها — من أصغرِها إلى ما بعد أكبرِها.
///
/// شاشةُ الأرباح تحتاج السنةَ المختارة **والسابقة** (مقارنةُ العام بالعام)،
/// فتُقرأان بمدىً واحدٍ لا باستعلامَين.
MoneyRange yearsRange(Iterable<String> years) {
  final ys = years.where((y) => y.length == 4).toList()..sort();
  if (ys.isEmpty) return (from: '', toExcl: '');
  final last = int.tryParse(ys.last) ?? 0;
  if (last == 0) return (from: '', toExcl: '');
  return (from: '${ys.first}-01', toExcl: '${last + 1}-01');
}

String _nextMonthOf(String month) {
  final y = int.tryParse(month.length >= 4 ? month.substring(0, 4) : '') ?? 0;
  final m = int.tryParse(month.length >= 7 ? month.substring(5, 7) : '') ?? 0;
  if (y == 0 || m < 1 || m > 12) return month; // فاسدٌ ⇒ مدىً فارغ
  final ny = m == 12 ? y + 1 : y;
  final nm = m == 12 ? 1 : m + 1;
  return '${ny.toString().padLeft(4, '0')}-${nm.toString().padLeft(2, '0')}';
}

/// Supplement date-scoped records with analyses paid in this range but
/// performed outside it. Original IDs win; downstream receipt logic selects
/// by incomeDate while other treasury/profit logic continues filtering date.
List<Map<String, Object?>> moneyRecordsForRange(Repositories repos,
    String from, String toExcl) {
  if (from.isEmpty || toExcl.isEmpty || from.compareTo(toExcl) >= 0) return [];
  final records = [...repos.records.getForRange(from, toExcl)];
  final ids = {for (final row in records) '${row['id']}'};
  final oc = repos.db.ownerClause();
  final rows = repos.db.query(
    "SELECT * FROM records WHERE _deleted = 0 "
    "AND json_extract(data, '\$.incomeDate') >= ? "
    "AND json_extract(data, '\$.incomeDate') < ?${oc.sql}",
    [from, toExcl, ...oc.params],
  );
  for (final raw in rows) {
    final row = parseRowDataInPlace(raw);
    final flag = row['isAnalysis'];
    if ((flag == true || flag == 1 || flag == '1' || flag == 'true') &&
        ids.add('${row['id']}')) {
      records.add(row);
    }
  }
  return records;
}

/// م281/ي-1 — جداولُ المال **لمدىً زمنيٍّ**: السجلاتُ والتركيباتُ من
/// الفهرس، **والديونُ كاملةٌ دائماً** (تُراجَع بالمعرّف · ولا تُبرَّد أبداً).
///
/// وعند إطفاء المفتاح يُعاد [moneyTablesProvider] **نفسُه حرفياً**.
/// 🔴 **`autoDispose` مقصودٌ ولازم — لا زينة.**
///
/// عائلةُ مزوّدٍ **بلا** تخلُّصٍ تلقائيٍّ تحتفظ بمُدخلةٍ لكلِّ مفتاحٍ **إلى
/// الأبد**. فمالكٌ يتنقّل بين شهورِ سنتين يُراكم 24 مُدخلةً، وبعد عشر سنين
/// تعود القاعدةُ كلُّها إلى الذاكرة — **فيُبطَل المكسبُ من حيث جاء**، ويُنقض
/// حارسُ م229/٥ («ذاكرتان لنفس البيانات») من بابٍ خفيّ.
///
/// وبـ`autoDispose` تُحرَّر مُدخلةُ الشهر السابق لحظةَ توقُّفِ الشاشة عن
/// مراقبتها، فتبقى الذاكرةُ **ثابتةً بحجم النافذة المعروضة** لا بعددِ
/// الشهور التي زارها المستخدم. وهذا شرطُ «لا ينمو مع الزمن» نفسُه.
final rangeMoneyTablesProvider =
    Provider.autoDispose.family<MoneyTables, MoneyRange>((ref, range) {
  // م-مرحلة5 — يُعلَن المدى «معروضاً» ما دام مراقَباً (قبل فرع الإطفاء: النقصُ
  // المحليُّ لا يتعلّق بطريقة القراءة). لا مراقبةَ مزوّدٍ جديدة ولا كتابةَ
  // حالة — سجلٌّ عاديٌّ تقرؤه لافتةُ التغطية فتجلب الناقصَ من السحابة.
  trackMoneyRange(ref, range.from, range.toExcl);
  if (!ref.watch(scopedMonthReadsProvider)) {
    return ref.watch(moneyTablesProvider);
  }
  // نفسُ النبضات التي يراقبها المصدرُ الكامل — فلا يُفقد إبطالٌ.
  ref.watch(patientsRevProvider);
  ref.watch(financeRevProvider);
  ref.watch(apptRevProvider);
  final repos = ref.watch(reposProvider);
  final records = moneyRecordsForRange(repos, range.from, range.toExcl);
  final prosthetics = repos.prosthetics
      .getForRange(range.from, range.toExcl)
      .cast<Map<String, Object?>>();
  return (
    records: records,
    prosthetics: prosthetics,
    // م302 — الأرضيةُ المقيسة: قراءةُ الديونِ كاملةً **92–94%** من زمنِ
    // هذه الشاشة. ومطفأةٌ افتراضاً (مسارُ مال) — انظر
    // [scopedDebtReadsEnabled] للبرهانِ على أنّ المجموعةَ مُغلقة.
    debts: ref.watch(scopedDebtReadsProvider)
        ? debtsForRange(repos,
            records: records,
            prosthetics: prosthetics,
            from: range.from,
            toExcl: range.toExcl)
        : repos.debts.getAll().cast<Map<String, Object?>>(),
  );
});

final _profitYearRe = RegExp(r'^\d{4}$');

Set<String> _snapshotYears(LocalDb db) {
  final out = <String>{};
  try {
    final owner = db.getOwnerUid() ?? '';
    final rows = db.query(
      'SELECT DISTINCT substr(month, 1, 4) y FROM money_snapshots '
      'WHERE owner_uid = ? AND stale = 0',
      [owner],
    );
    for (final r in rows) {
      final y = '${r['y'] ?? ''}';
      if (_profitYearRe.hasMatch(y)) out.add(y);
    }
  } catch (_) {}
  return out;
}

void _takeFrozenYears(Object? raw, Set<String> out) {
  if (raw is Map) {
    for (final e in raw.entries) {
      final k = '${e.key}'.trim();
      if (k.length >= 4 && _profitYearRe.hasMatch(k.substring(0, 4))) {
        out.add(k.substring(0, 4));
      }
      _takeFrozenYears(e.value, out);
    }
  } else if (raw is List) {
    for (final item in raw) {
      if (item is Map) {
        for (final key in const ['month', 'year', 'date']) {
          final v = '${item[key] ?? ''}'.trim();
          if (v.length >= 4 && _profitYearRe.hasMatch(v.substring(0, 4))) {
            out.add(v.substring(0, 4));
          }
        }
      }
    }
  }
}

Set<String> _extraKnownYears(Repositories repos, Map<String, Object?> cfg) {
  final out = <String>{
    ..._snapshotYears(repos.db),
    ...readRemoteMoneyYears(repos.db),
  };
  _takeFrozenYears(cfg['deletedClinicsFinance'], out);
  _takeFrozenYears(cfg['frozenClinicProfits'], out);
  return out;
}

/// م281/ي-1 — سنواتُ الأرباح من القاعدة بـ`DISTINCT` بدل مسحِ كلِّ الصفوف.
///
/// 🔴 **مطابقٌ لـ`profitYears` حرفياً**: اتحادُ سنواتِ السجلات والتركيبات
/// والديون والمصروفات ولقطات المال **مع السنةِ الحالية دائماً**، ومرتَّبٌ **تنازلياً**.
final profitYearsProvider = Provider<List<String>>((ref) {
  final cfg = ref.watch(appConfigProvider);
  final repos = ref.watch(reposProvider);
  final extra = _extraKnownYears(repos, cfg);
  if (!ref.watch(scopedMonthReadsProvider)) {
    final src = ref.watch(moneyTablesProvider);
    return profitYears(
      src.records,
      src.prosthetics,
      debts: src.debts,
      extraYears: extra,
    );
  }
  ref.watch(patientsRevProvider);
  ref.watch(financeRevProvider);
  ref.watch(apptRevProvider);

  var disposed = false;
  ref.onDispose(() => disposed = true);

  final ys = <String>{
    ...repos.records.distinctYears(),
    ...repos.records.distinctJsonYears('incomeDate'),
    ...repos.prosthetics.distinctYears(),
    ...repos.expenses.distinctYears(),
    ...repos.debts.distinctJsonYears(),
    ...extra,
    '${DateTime.now().year}',
  };

  final floor = '${getMetaValue(repos.db, 'sync.window.floor.v1') ?? ''}';
  if (floor.isNotEmpty && floor != 'null') {
    try {
      final ctx = ref.read(syncContextProvider);
      if (ctx.transport is MoneySnapshotTransport && ctx.isOnline()) {
        unawaited(
          Future.microtask(() async {
            if (disposed) return;
            final added =
                await discoverRemoteMoneyYears(ctx, skipYears: ys);
            if (added && !disposed) {
              ref.read(financeRevProvider.notifier).state++;
            }
          }),
        );
      }
    } catch (_) {/* حاويةُ اختبارٍ بلا سياق مزامنة */}
  }

  return ys.toList()..sort((a, b) => b.compareTo(a));
});

/// م303/ي-9 — مفتاحُ **قراءةِ دفترِ اليوم يوماً واحداً** بدل عشرِ سنين.
///
/// نظيرُ [scopedDebtReadsEnabled] في كلِّ شيء: الغيابُ **إطفاءٌ** (مسارُ
/// مال)، والنوعُ الذي لا نفهمه إطفاءٌ. المصدر: `app.config.scopedDayReads`.
bool scopedDayReadsEnabled(Map<String, Object?> config) {
  final v = config['scopedDayReads'];
  if (v == null) return true; // غائبٌ ⇒ الافتراضُ الجديد (إذنُ المالك)
  if (v is bool) return v; // منطقيٌّ صريحٌ ⇒ يُحترم (ومنه مخرجُ الطوارئ)
  return false; // نوعٌ لا نثق به ⇒ السلوكُ القديم
}

final scopedDayReadsProvider = Provider<bool>(
    (ref) => scopedDayReadsEnabled(ref.watch(appConfigProvider)));

/// م307/ي-5 — مفتاحُ **بحثِ الأسماء من القاعدة** بدل المسحِ في الذاكرة.
///
/// نظيرُ [scopedDayReadsEnabled] في كلِّ شيء: الغيابُ إطفاءٌ، والنوعُ الذي
/// لا نفهمه إطفاءٌ. المصدر: `app.config.dbNameSearch`.
bool dbNameSearchEnabled(Map<String, Object?> config) {
  final v = config['dbNameSearch'];
  if (v == null) return true; // غائبٌ ⇒ الافتراضُ الجديد (إذنُ المالك)
  if (v is bool) return v; // منطقيٌّ صريحٌ ⇒ يُحترم (ومنه مخرجُ الطوارئ)
  return false; // نوعٌ لا نثق به ⇒ السلوكُ القديم
}

final dbNameSearchProvider = Provider<bool>(
    (ref) => dbNameSearchEnabled(ref.watch(appConfigProvider)));

/// م310/ي-8 — مفتاحُ **صفحةِ قائمةِ المرضى**. نظيرُ إخوته: الغيابُ إطفاءٌ،
/// والنوعُ الذي لا نفهمه إطفاءٌ. المصدر: `app.config.patientsPage`.
bool patientsPageEnabled(Map<String, Object?> config) {
  final v = config['patientsPage'];
  if (v == null) return true; // غائبٌ ⇒ الافتراضُ الجديد (إذنُ المالك)
  if (v is bool) return v; // منطقيٌّ صريحٌ ⇒ يُحترم (ومنه مخرجُ الطوارئ)
  return false; // نوعٌ لا نثق به ⇒ السلوكُ القديم
}

final patientsPageEnabledProvider = Provider<bool>(
    (ref) => patientsPageEnabled(ref.watch(appConfigProvider)));

/// م303 — جداولُ **دفترِ اليوم**: صفوفُ اليومِ وديونُ مفاتيحِها، ومعها
/// صفوفُ فهرسِ علامات التحاليل.
///
/// ## القياسُ الذي أوجبها (المرحلةُ ٧)
///
/// جردتُ من يقرأ الجدولَ كاملاً **عند فتح الشاشة** فظهر أنّ
/// [moneyTablesProvider] ما زال يُراقَب في **ثلاثةَ عشرَ شاشة** — والمفتاحُ
/// `scopedMonthReads` **لا يحكمه**. فمكاسبُ م279…م302 مقصورةٌ على الأرباح
/// والخزينة، وكلُّ شاشةٍ أخرى تحمل الجداولَ الثلاثةَ كلَّها.
///
/// ودفترُ اليوم أوضحُها تناقضاً: **يعرض يوماً ويقرأ عشرَ سنين** — 973.7 مث
/// عند 42,500 صفٍّ، منها 918.8 قراءةً و55.0 بناءً ⇒ **×20.1**، والصفوفُ في
/// الذاكرة 902 بدل 42,500 (`test/perf/m303_day_ledger_probe.dart`).
///
/// ## 🔴 ولماذا «قراءةٌ مقصورةٌ» لا «نافذةُ ذاكرةٍ» كما كُتب في ي-9
///
/// ي-9 يقترح نافذةً (الهاتف 180 يوماً · الكمبيوتر سنتان) على ما يُحمَّل.
/// **ونافذةٌ على مزوّدٍ مشتركٍ تكسر ثلاثَ شاشاتٍ تُلزمها القاعدةُ بالكمال**:
/// ملفُّ المريض (**طلبُ المالك الأولُ نصّاً**: «معرفةُ سجلِّ كلِّ مريضٍ حتى
/// بعد سنوات») · الديونُ («لا تُبرَّد أبداً») · كشفُ الحساب. فالنافذةُ
/// تُنقص تاريخاً أو رقماً **بلا أن يظهر شيء**.
///
/// ⇒ فالصوابُ **قراءةٌ مقصورةٌ لكلِّ شاشةٍ بمداها الدقيق** — كما فعل م279
/// بالأرباح. وهذا أوّلُ تطبيقٍ لذلك المبدأ، ومقصورٌ على دفترِ اليوم وحدَه.
///
/// ## والصفوفُ اللازمةُ **مُغلقةٌ برهاناً** — ثلاثةُ أبوابٍ لكلِّ قائمة
///
///   • **السجلاتُ والتركيبات**: `date = اليوم` **أو** `incomeDate = اليوم`.
///     مجموعةٌ **أوسعُ** من `effDay == اليوم` (م101) لا أضيقُ: صفٌّ تاريخُه
///     اليومَ وقبضُه غداً **يُقرأ** ثم **يستبعده Dart** بمنطقِه الأصليّ.
///     ⇒ **SQL يُضيّق وDart يحكم** — نفسُ مبدأ م291.
///   • **الديون**: `todayLedgerRows` لا يلمسها إلا بثلاثِ خرائطَ بحثاً
///     بمفتاح، ومفاتيحُها كلُّها من صفوفِ اليوم — `debtId` و`recordId`
///     (م93: الرابطُ الحقيقيُّ على صفِّ الدَّين لا على السجل) و`prostheticId`.
///   • **صفوفُ فهرسِ التحاليل**: `analysisRowMarks` يقرأ الفهرسَ بمفتاحين
///     فقط — `byRecord[صفُّ اليوم.id]` و`byPatDay['الاسم|اليوم']`.
///
/// 🔴 **وصفوفُ اليوم وحدَها لا تكفي الفهرسَ** — وهي غلطةٌ كتبتُها أوّلاً
/// وكشفها شاهدٌ سالب: زيارةٌ تاريخُها أمسِ ووصل مالُها اليومَ تظهر في
/// الدفتر، وتحليلُها مكتوبٌ **بتاريخ أمس** ⇒ صفُّ التحليل ليس من صفوف
/// اليوم ⇒ **تختفي علامةُ «التحاليل ✓»** بلا خطأٍ ولا رقمٍ يتغيّر. فلها
/// بابُها الخاصُّ: `analysisOf ∈ معرّفاتِ صفوفِ اليوم` ∪ `date = اليوم`.
///
/// ## 🔴 ولماذا **مزوّدٌ واحدٌ** لا اثنان
///
/// كتبتُهما أوّلاً مزوّدَين، فأسقط ذلك اختبارَي تبديلِ الحساب (م32 · م36)
/// بخطأِ الإطار **`setState() called during build`**. والسببُ **مُعيَّنٌ من
/// أثرِ النداء لا مُخمَّن**: الشاشةُ تراقب المزوّدَين وكلاهما يراقب
/// [moneyTablesProvider] ⇒ **مُعيَّنٌ ماسيٌّ (diamond)**. فعند تبديلِ
/// الحساب يُبطَل `repos` أثناء البناء، فيُنظَّف السلفُ في أثناء `watch`
/// (`_maybeRebuildDependencies` ← `flush` ← `_notifyListeners`) فيُبطل
/// المزوّدُ الثاني نفسَه ⇒ `scheduleRefresh` داخلَ بناءٍ جارٍ.
///
/// ومزوّدٌ واحدٌ = **حدُّ مراقبةٍ واحدٌ** من الشاشة ⇒ لا مُعيَّنَ ماسيّاً.
/// (وهذا نفسُ صنفِ العطل الذي أوقف وصلَ المرحلةِ ٣ — وهنا عُرف سببُه
/// فأُزيل بالتصميم لا بالتراجع.)
///
/// ## 🔴 ولماذا **لا فرعَ إطفاءٍ داخلَ هذا المزوّد** — والسببُ مقيسٌ لا مُخمَّن
///
/// كتبتُه أوّلاً بفرعِ إطفاءٍ يُعيد `ref.watch(moneyTablesProvider)` — كما
/// يفعل مقصورُ الشهر. **فأسقط اختبارَي تبديلِ الحساب (م32 · م36)** بخطأِ
/// الإطار `setState() called during build`. وعزلتُ السببَ بالتجربة: ليس
/// `appConfigProvider` (جرّبتُ إسقاطَه فبقي العطل)، بل **حدُّ التمريرِ
/// نفسُه**: صارت الشاشةُ تراقب مزوّداً وسيطاً يمرّر [moneyTablesProvider]،
/// فعند أوّلِ تركيبٍ (`mount`) يُنظَّف السلفُ الوسِخُ داخلَ `watch`
/// (`_addListener` ← `flush` ← `_notifyListeners`) فيُبطل مستمعٌ آخرُ نفسَه
/// ⇒ جدولةُ تحديثٍ داخلَ بناءٍ جارٍ. ودفترُ اليوم **أوّلُ شاشةٍ تُركَّب عند
/// الإقلاع**، فهو أكثرُ ما يصادف هذه اللحظة.
///
/// ⇒ فالاختيارُ **في الشاشة** لا في المزوّد:
///
/// ```dart
/// final src = ref.watch(scopedDayReadsProvider)
///     ? ref.watch(dayTablesProvider)        // المقصورُ — لا يمسّ الكاملَ
///     : dayTablesFromFull(ref.watch(moneyTablesProvider)); // كما كان حرفياً
/// ```
///
/// فحينَ يكون المفتاحُ مطفأً — **وهو الافتراضُ المشحون** — تراقب الشاشةُ
/// [moneyTablesProvider] **مباشرةً كما كانت قبل هذا البند**، فلا حدَّ جديدٌ
/// ولا خطرَ جديد. وحينَ يُشغَّل، لا يلمس [dayTablesProvider] الكاملَ إطلاقاً.
/// (وهذا نفسُ صنفِ العطل الذي أوقف وصلَ المرحلةِ ٣ — وهنا عُرف سببُه فأُزيل
/// بالتصميم لا بالتراجع.)
final dayTablesProvider = Provider<DayTables>(
    (ref) => ref.watch(dayTablesForProvider(getCurrentDate())));

/// م356 — نفسُ [dayTablesProvider] **ليومٍ محدَّد** (`YYYY-MM-DD`): دفترُ
/// اليوم صار يتنقّل بين الأيام الماضية، فالقراءةُ المقصورةُ تُقصَر على اليوم
/// المفتوح لا على اليوم الحقيقي وحدَه. الجسمُ هو هو حرفياً.
final dayTablesForProvider = Provider.family<DayTables, String>((ref, day) {
  // نفسُ النبضات التي يراقبها المصدرُ الكامل — فلا يُفقد إبطالٌ.
  ref.watch(patientsRevProvider);
  ref.watch(financeRevProvider);
  ref.watch(apptRevProvider);
  final repos = ref.watch(reposProvider);

  final records =
      repos.records.getForIncomeDay(day).cast<Map<String, Object?>>();
  final prosthetics =
      repos.prosthetics.getForIncomeDay(day).cast<Map<String, Object?>>();

  // كشفُ المعرّفات بلا كتلةٍ، ثم إحضارٌ **بترتيبِ الجدول** — والترتيبُ
  // شرطُ تكافؤٍ لا زينة: `todayLedgerRows` يفكُّ تعادلَ `createdAt` بترتيبِ
  // الإدخال، و`debtByPros`/`debtByRecord` يُبنيان بالإسنادِ (الأخيرُ يفوز).
  // م312 — **وبابٌ رابع: دَينٌ تاريخُه اليوم**.
  //
  // 🔴 كشفه فحصُ شاشةِ «إضافة سجل» قبل وصلِها: `todayDebt` تجمع
  // `d['date'] == اليوم` — أي **بتاريخِ الدَّين نفسِه**، لا بارتباطه بصفٍّ.
  // فدَينٌ سُجّل اليومَ بلا دفعةٍ ولا تركيبةٍ **لا يمرّ بأيٍّ من الأبواب
  // الثلاثة** ⇒ كان سيغيب فيظهر «دَينُ اليوم» **أقلَّ من الحقيقة**.
  //
  // وزيادتُه لا تضرّ دفترَ اليوم: خرائطُه بحثٌ بمفتاح، وصفٌّ زائدٌ لا
  // يُنادى. والتكافؤُ مُثبَتٌ في م303 بعد الإضافة لا مزعوم.
  final nextDay = () {
    final d = DateTime.tryParse(day);
    if (d == null) return day;
    final n = d.add(const Duration(days: 1));
    return '${n.year.toString().padLeft(4, '0')}-'
        '${n.month.toString().padLeft(2, '0')}-'
        '${n.day.toString().padLeft(2, '0')}';
  }();
  final debts = repos.debts
      .getByIdsInTableOrder({
        for (final r in records)
          if (r['debtId'] != null) '${r['debtId']}',
        ...repos.debts.getIdsByJsonFieldIn(
            'recordId', [for (final r in records) '${r['id']}']),
        ...repos.debts.getIdsByJsonFieldIn(
            'prostheticId', [for (final q in prosthetics) '${q['id']}']),
        for (final d in repos.debts.getByJsonDateRange(day, nextDay))
          '${d['id']}',
      })
      .cast<Map<String, Object?>>();

  final analysisById = <Object?, Map<String, Object?>>{};
  for (final rows in [
    repos.records
        .getByJsonFieldIn('analysisOf', [for (final r in records) '${r['id']}'])
        .cast<Map<String, Object?>>(),
    repos.records.getForDateExact(day).cast<Map<String, Object?>>(),
  ]) {
    for (final r in rows) {
      analysisById.putIfAbsent(r['id'], () => r);
    }
  }

  return (
    records: records,
    prosthetics: prosthetics,
    debts: debts,
    analysisRows: analysisById.values.toList(),
  );
});

/// م311/ي-9ب — **جدولُ الديون وحدَه** لشاشتَي الديون (الهاتف والمكتب).
///
/// ## القياسُ الذي أوجبه
///
/// جردُ م303: شاشتا الديون تراقبان [moneyTablesProvider] فتُقرأ **الجداولُ
/// الثلاثةُ كاملةً**، وهما لا تستعملان إلا `.debts`. فقراءةُ السجلاتِ
/// والتركيباتِ هدرٌ محضٌ عند أوّلِ فتحٍ لهما.
///
/// ## 🔴 ولماذا هذا **ليس** مصدراً ثانياً بالمعنى الذي يمنعه م230
///
/// القاعدةُ هناك: «لا نسختان في الذاكرة لنفسِ الجداول، فتُبطَل إحداهما دون
/// الأخرى **فتظهر شاشتان برقمين مختلفين لحظةً**». وهذا المزوّد:
///
///   • يُعرَّف **في هذا الملفِّ المشترك** لا في شاشة (وهو نصُّ حارس م230).
///   • يراقب **نفسَ النبضات** الثلاث ⇒ يُبطَل في اللحظةِ نفسِها، فيستحيل
///     أن يتقادم أحدُهما دون الآخر.
///   • ويُرجع **نتيجةَ `getAll()` نفسَها حرفياً** — نفسُ الصفوف ونفسُ
///     الترتيب. فلا رقمَ يمكن أن يختلف، والفرقُ في **ما لا يُقرأ** فقط.
///
/// وقرارُ المالك «الديونُ لا تُبرَّد أبداً» **قائمٌ ولا يُمسّ**: الجدولُ
/// يُقرأ كاملاً هنا كما كان.
final debtsOnlyProvider = Provider<List<Map<String, Object?>>>((ref) {
  ref.watch(patientsRevProvider);
  ref.watch(financeRevProvider);
  ref.watch(apptRevProvider);
  // E2 — **الديونُ المفتوحةُ فقط** عبر فهرس `status` ([openDebtsSuperset])،
  // لا الجدولُ كاملاً: الشاشتان تُخفيان المسدَّدَ نهائياً (`status != 'paid'`)
  // فلا يلزمهما تاريخُ المسدَّد. والمسدَّدُ يُجلَب صفحاتٍ عبر [paidDebtsPage].
  return openDebtsSuperset(ref.watch(reposProvider), tableOrder: true);
});

/// E2 — صفحةُ الديون **المسدَّدة** (مفتاحٌ تتابعيّ: تاريخُ الكتلة تنازلياً ثم
/// المعرّف تنازلياً). [after] = `(date, id)` آخرِ صفٍّ من الصفحة السابقة.
List<Map<String, Object?>> paidDebtsPage(
  Repositories repos, {
  ({String date, String id})? after,
  int limit = 50,
}) {
  final db = repos.db;
  final oc = db.ownerClause();
  const dateExpr = "IFNULL(json_extract(data, '\$.date'), '')";
  final cursor = after == null
      ? ''
      : ' AND ($dateExpr < ? OR ($dateExpr = ? AND id < ?))';
  final rows = db.query(
    "SELECT * FROM debts WHERE _deleted = 0 AND status = 'paid'$cursor"
    '${oc.sql} ORDER BY $dateExpr DESC, id DESC LIMIT ?',
    [
      if (after != null) ...[after.date, after.date, after.id],
      ...oc.params,
      limit,
    ],
  );
  return [for (final r in rows) parseRowDataInPlace(r)];
}

/// E2 — مجموعُ **المسدَّد** بالقروش في SQL (بلا تحميل صفوف): `SUM(paid_amount)`
/// للمسدَّدة. للتحقّق من التكافؤ مع حسابِ دارت على الصفوف المحمّلة.
int paidDebtsPaidCents(Repositories repos) {
  final oc = repos.db.ownerClause();
  final r = repos.db.query(
    "SELECT SUM(CAST(ROUND(IFNULL(json_extract(data, '\$.paidAmount'), IFNULL(paid_amount,0)) * 100) AS INTEGER)) s "
    "FROM debts WHERE _deleted = 0 AND status = 'paid'${oc.sql}",
    oc.params,
  );
  return (r.first['s'] as num?)?.toInt() ?? 0;
}

final moneyTablesProvider = Provider<MoneyTables>((ref) {
  ref.watch(patientsRevProvider);
  ref.watch(financeRevProvider);
  // م231 — **نبضةُ المواعيد نبضةُ بياناتٍ أيضاً، بالقياس لا بالافتراض.**
  //
  // كتبتُ أولاً أن الانفصالَ صحيحٌ في الاتجاهين، فأسقطت الحزمةُ ثلاثةَ
  // اختبارات: مسارٌ حقيقيٌّ يكتب **سجلَّ زيارةٍ** يحمل حقلَ موعدٍ ثم يزيد
  // `apptRev` **وحدَه**، فبقيت جداولُ المال على نسختها القديمة واختفى
  // الموعدُ المشتقُّ من جدول الأسبوع. فالافتراضُ كان خاطئاً والقياسُ أصلحه.
  //
  // والثمنُ ضئيلٌ ومحسوب: الحجزُ فعلُ مستخدمٍ نادرٌ (مرّاتٌ في الساعة) لا
  // حرفٌ في حقلِ بحث — فيُعيد قراءةً واحدةً بعده. أمّا الكتابةُ لكلِّ حرف
  // فلا تمسّ `apptRev` إطلاقاً، فكلُّ مكاسبِ م225…م231 باقيةٌ كما هي.
  ref.watch(apptRevProvider);
  final repos = ref.watch(reposProvider);
  return (
    records: repos.records.getAll().cast<Map<String, Object?>>(),
    prosthetics: repos.prosthetics.getAll().cast<Map<String, Object?>>(),
    debts: repos.debts.getAll().cast<Map<String, Object?>>(),
  );
});
