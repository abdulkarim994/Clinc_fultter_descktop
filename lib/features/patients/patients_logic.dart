/// منطق قسم السجلات — نقل حرفي من patients.store.js وClinicsLanding.vue
/// وClinicPatients.vue:
///   • **recordAmount**: توحيد مبلغ الصف amount ?? total ?? totalAmount.
///   • **buildPatientMap**: التجميع المرجعي لكل مريض (زيارات، إجمالي
///     محصَّل، إجمالي كلي، آخر تاريخ/تعديل/نشاط سريري، خدمات، ديون
///     وأرصدة مخابر) — الدين المرتبط بسجل يستبدل مبلغه بالمدفوع فقط،
///     والدين غير المرتبط يُحسب زيارةً بمدفوعه (حرفياً بكل فروعه).
///   • **clinicCards**: بطاقات بوابة العيادات — مرضى وزيارات الشهر،
///     الدخل (استبعاد ما ارتبط بدين + إضافة دفعات ديون الشهر)، الديون
///     المعلقة.
///   • **landingSearchResults**: البحث الشامل (اسم ضبابي مرتب fuzzyScore
///     أو وضع هاتف بالأرقام) حد 15 مع عيادة أول قيد.
///   • **clinicPatients/filterClinicPatients**: مرضى عيادة بشاراتهم
///     (دين نشط/تركيبات/تقرير) وفهرس هواتفهم، وأنماط الفرز الخمسة
///     بأولوية البحث.
library;

import 'treatment_plan_store.dart';
import '../../data/repositories/patients_repository.dart'
    show patientKeyFor;
import '../../data/sync/merge/config_tombs.dart';
import '../../core/utils/ar_normalize.dart';
import '../../core/locked_services.dart' show isDocumentationOnly;
import '../../core/utils/js_compat.dart';
import 'audit_log.dart' show appendAudit;
import 'clinic_scope.dart'
    show clinicScopedKey, clinicScopedRename, medicalScopedKey;
import '../appointments/appointments_logic.dart'
    show fuzzyMatch, levenshtein;

typedef JMap = Map<String, Object?>;

/// recordAmount — حرفياً (amount ?? total ?? totalAmount).
num recordAmount(JMap? r) {
  if (r == null) return 0;
  final v = r.containsKey('amount') && r['amount'] != null
      ? r['amount']
      : (r.containsKey('total') && r['total'] != null
          ? r['total']
          : r['totalAmount']);
  return jsNumOr0(v);
}

/// fuzzyScore — حرفياً من search.js (0 تطابق، 1 بادئة، 2 احتواء، 3+ مسافة).
int fuzzyScore(String query, String name) {
  final q = normAr(query);
  final n = normAr(name);
  if (n == q) return 0;
  if (n.startsWith(q)) return 1;
  if (n.contains(q)) return 2;
  return 3 + levenshtein(q, n);
}

// ── م90 — تمييز المتشابهين داخل العيادة الواحدة (بالهاتف) ──────────────────
//
//  قرار مالك يحدّث م35 جزئياً: (اسم|عيادة) وحدها تدمج مريضَين متشابهين في
//  نفس العيادة. المميّز الطبيعي هو الهاتف — وهو أصلاً جزء هوية الخلفية
//  (p:هاتف:اسم من هجرة الهوية الهاتفية) — فيُعتمد **في طبقة العرض والتنقل
//  فقط**: صفر مساس بمفاتيح المزامنة أو الحمولات.
//
//  قاعدة التقسيم الحتمية:
//  • هاتفٌ مميز واحد أو لا شيء في مجموعة (اسم|عيادة) ⇒ هوية واحدة تضم
//    الكل (ومنها الصفوف بلا هاتف) — سلوك م35 حرفياً، فلا يتغيّر أي مريض
//    قائم غير متشابه.
//  • هاتفان مختلفان فأكثر ⇒ تنقسم: صفوف كل هاتف هوية `p:<رقم مطبَّع>`،
//    والصفوف بلا هاتف هوية `none` («بلا رقم») مستقلة — لا تخمين في
//    إلحاقها بأحد الهاتفين.
//  الهاتف الأول وحده هو المعرِّف (كما patientKeyFor في الخلفية) —
//  phone2 وسيلة تواصل لا هوية.
//
// ── م181 — الحلّال الموحّد بالوراثة (العزل الجذري) ─────────────────────────
//
//  م90 كان يقرأ هاتف كل صفٍّ **الخام وحده**، وسجلات الدفعات (الدفعة
//  الأولى ودفعات الديون) كانت تُكتب بلا هاتفٍ ولا معرّف — فكل دفعةٍ
//  لمريضٍ متشابهٍ كانت تلد مريض «بلا رقم» شبحاً بصفر قيم، وترويسة الملف
//  تنكسر (لقطات بلاغ المالك). الحل الجذري طبقتان:
//  • كتابةً: كل صفٍّ يُسكّ بهويته كاملة (هاتف + patient_id) — انظر
//    record_saver وdebt_actions.
//  • قراءةً: [IdentityIndex] يحلّ هوية أي صفٍّ من ثلاثة مصادر بالترتيب:
//    هاتفه الخام ← هاتف patient_id المسكوك (`p:<هاتف>:…`) ← **وراثةً من
//    صفّ أصله عبر الروابط الموجودة** (دفعة→دينها عبر debtId، دين→سجله
//    عبر recordId/prostheticId، تحليل→زيارته عبر analysisOf) — فتُصلَح
//    بيانات ما قبل م181 المكسورة قراءةً، حتمياً وبلا هجرة كتابة.

// ── م189 — شكلٌ واحدٌ للهاتف في فضاء الهوية (السبب الجذري للملف الشبح) ────
//
//  كان في فضاء الهوية الواحد **شكلان** للرقم نفسه: هاتف الصفّ الخام يُقرأ
//  بأرقامه كما كُتب (`0919292281`)، والهاتف المسكوك في `patient_id` يمرّ
//  على التطبيع القانوني (`patientKeyFor` ⇒ `normPhone`) فيفقد صفر البدء
//  (`919292281`). فصفٌّ يرث هويته من المعرّف (صفّ التحليل مثلاً) يصير هويةً
//  **أخرى** لنفس الشخص ⇒ ملفٌّ ثالث بصفر زيارات وبرقمٍ بلا صفر — وهو
//  حرفياً ما أظهرته لقطة المالك (`91929228I` مقابل `0919292281`).
//
//  العلاج: التطبيع القانوني ([normPhone]) في **كلا** المصدرين — فالمقارنة
//  تصير على شكلٍ واحد، ويذوب الملف الشبح **قراءةً** بلا أي هجرة بيانات.
//  والعرض يبقى بالرقم كما كتبه المالك (انظر [PatientAgg.phone]).

/// هاتف الهوية القانوني لصفٍّ (فارغ = بلا هاتف) — من عموده الخام.
/// م189 — بالتطبيع القانوني نفسه الذي يسكّ به المعرّف، لا بالأرقام الخام.
String rowIdentityPhone(JMap r) => normPhone('${r['phone'] ?? ''}');

/// أرقام الهاتف الخام لصفٍّ **للعرض** (كما كُتب) — لا للهوية.
String rowRawPhone(JMap r) =>
    '${r['phone'] ?? ''}'.replaceAll(RegExp(r'[^0-9]'), '');

/// م181 — هاتف patient_id المسكوك (`p:<هاتف>:<اسم>`) أو فارغ.
/// م189 — يمرّ على [normPhone] أيضاً فيتّحد شكلُه بشكل هاتف العمود.
String _pidPhone(JMap r) {
  final pid = '${r['patient_id'] ?? ''}';
  if (!pid.startsWith('p:')) return '';
  final cut = pid.indexOf(':', 2);
  final ph = cut < 0 ? pid.substring(2) : pid.substring(2, cut);
  return normPhone(ph);
}

/// م294 — العقدُ المشترك بين حلّالَي الهوية، فيقبلهما كلُّ مستدعٍ **بلا
/// تفريعٍ ولا نسختين من منطقِ الهوية**.
abstract interface class PhoneResolver {
  /// هاتفُ هويةِ الصف، أو نصٌّ فارغٌ = «بلا رقم» حقيقةً.
  String phoneOf(JMap r);
}

/// م181 — فهرس الروابط: يحلّ هوية الصفوف المرتبطة وراثةً من أصولها.
/// يُبنى مرة واحدة لكل عملية تجميع/ترشيح من الجداول الثلاثة معاً.
class IdentityIndex implements PhoneResolver {
  IdentityIndex(List<JMap> records, List<JMap> prosthetics, List<JMap> debts)
      : _byId = {
          for (final r in records) '${r['id']}': r,
          for (final p in prosthetics) '${p['id']}': p,
          for (final d in debts) '${d['id']}': d,
        };

  final Map<String, JMap> _byId;

  /// روابط الأصل بترتيب القرب: دفعة→دينها، دين→سجله/تركيبته، تحليل→زيارته.
  ///
  /// م294 — عامٌّ ليتقاسمَه [LazyIdentityResolver] **فلا تُكتب القائمةُ
  /// مرّتين**: نسختان تفترقان يوماً ⇒ هويتان مختلفتان لنفس الصف.
  static const linkKeys = ['debtId', 'recordId', 'prostheticId', 'analysisOf'];

  /// هاتف هوية الصف: الخام ← المسكوك ← الموروث عبر الروابط (عمق محدود
  /// بمجموعة زيارةٍ ضد أي دورة). فارغ = «بلا رقم» حقيقةً.
  @override
  String phoneOf(JMap r, [Set<String>? seen]) {
    final own = rowIdentityPhone(r);
    if (own.isNotEmpty) return own;
    final minted = _pidPhone(r);
    if (minted.isNotEmpty) return minted;
    for (final k in linkKeys) {
      final id = '${r[k] ?? ''}';
      if (id.isEmpty || id == 'null') continue;
      final parent = _byId[id];
      if (parent == null || identical(parent, r)) continue;
      final visited = seen ?? {'${r['id']}'};
      if (!visited.add(id)) continue;
      final ph = phoneOf(parent, visited);
      if (ph.isNotEmpty) return ph;
    }
    return '';
  }
}

/// ══ م294 — 🔴 نفسُ الحلّال، **بلا قراءةِ الجداول الثلاثة** ══
///
/// ## القياسُ الذي أوجبه
///
/// بلاغُ المالك الثالثُ على شاشةٍ واحدة («إيرادُ التحاليل الثلاثية بالسجلات
/// بطيء» — نسخة 2270). ومسبارُ م294 على شكلِ الإنتاج فصَّل زمنَ الفتح:
///
/// | الجزء | الزمن | النسبة |
/// |---|---|---|
/// | القراءاتُ الثلاثُ الكاملة | **180.5 مث** | **62%** |
/// | بناءُ [IdentityIndex] وحدَه | 2.2 مث | 1% |
/// | خريطةُ `rawByCanon` وحدَها | 3.2 مث | 1% |
///
/// 🔴 **فالثقلُ ليس الفهرسَ بل ثمنَ إحضارِ مادّته.** و[IdentityIndex] — عند
/// قراءةِ كودِه لا وصفِه — **مجرّدُ خريطةِ «معرّف ← صف»**: `phoneOf` لا
/// تستعمل من الجداول شيئاً إلا **البحثَ بالمعرّف** على الروابط. أي أنّ
/// 11,500 صفٍّ تُقرأ وتُفكُّ كتلةُ JSON لكلٍّ منها، لأجلِ حِفنةِ بحثاتٍ
/// بالمفتاح الأوّليّ — **وهو مفهرسٌ سلفاً**.
///
/// ودرسٌ منهجيّ: ثلاثةُ ميلستونات (م276 · م291 · م293) عالجت **متى** يُبنى
/// هذا الفهرسُ، ولم يسأل أحدٌ **لماذا يحتاج بناؤه قراءةَ الجداول**. فالسؤالُ
/// عن الحاجة أنفعُ من تحسين التنفيذ.
///
/// ## فهذا الحلّالُ **نفسُ الخوارزمية حرفياً**، ومصدرُ الآباء `getById`
///
/// ولا تُقصَر نافذةٌ ولا يُغيَّر ترتيبٌ ولا تُسقَط حالة:
///
///   • نفسُ الأسبقية: هاتفُ الصف ⇐ المسكوك (`p:`) ⇐ الموروثُ بالروابط.
///   • نفسُ [IdentityIndex.linkKeys] وبنفسِ الترتيب (قائمةٌ واحدةٌ مشتركة).
///   • نفسُ حارسِ الدورات (مجموعةُ `seen`) ونفسُ فحصِ `identical`.
///
/// 🔴 **وتفصيلٌ دقيقٌ يقرّر الصحّة**: [IdentityIndex] يبني خريطةً واحدةً من
/// الثلاثة بترتيب `records` ثم `prosthetics` ثم `debts` — وفي حرفيّةِ Dart
/// **المتأخّرُ يطغى** عند تكرار المعرّف. فلو تصادم معرّفٌ بين جدولين لفاز
/// **صفُّ الديون**. ولذلك يبحث هذا الحلّالُ بالترتيب **المعاكس** (ديون ⇐
/// تركيبات ⇐ سجلات) ويأخذ أوّلَ موجود — فيوافق الخريطةَ في الحالة الشاذّة
/// كما يوافقها في العادية. ويُثبته حارسٌ على تصادمٍ مصنوع.
///
/// ⚠️ **وهو ليس بديلاً عن ي-7**: ي-7 يُلغي المشيَ أصلاً بتخزين الهوية، وهذا
/// يُلغي **ثمنَ مادّةِ المشي** وحدَه — خطوةٌ آمنةٌ قبله لا مكانَه.
class LazyIdentityResolver implements PhoneResolver {
  LazyIdentityResolver({
    required this.records,
    required this.prosthetics,
    required this.debts,
  });

  /// جالبُ صفٍّ بمعرّفه من كلِّ جدول — يُمرَّر من المستودعات في الإنتاج،
  /// ومن خرائطَ في الاختبار.
  final JMap? Function(String id) records;
  final JMap? Function(String id) prosthetics;
  final JMap? Function(String id) debts;

  /// مخبأُ ما أُحضر — فلا يُقرأ صفٌّ مرّتين ولو تشاركته سلاسلُ عدّة.
  /// و`null` قيمةٌ مخبَّأةٌ أيضاً («بحثتُ فلم أجد») فلا يُعاد الاستعلامُ
  /// الفاشلُ لكلِّ صفٍّ يشير إلى معرّفٍ محذوف.
  final Map<String, JMap?> _memo = {};

  int _fetches = 0;

  /// عددُ القراءاتِ الفعلية — للحرّاس والقياس لا للعرض.
  int get fetchCount => _fetches;

  JMap? _lookup(String id) {
    if (_memo.containsKey(id)) return _memo[id];
    _fetches++;
    // الترتيبُ المعاكسُ بقصد — انظر شرحَ «المتأخّرُ يطغى» أعلاه.
    final found = debts(id) ?? prosthetics(id) ?? records(id);
    _memo[id] = found;
    return found;
  }

  /// م294 — 🔴 **تعبئةٌ مسبقةٌ بدفعةٍ واحدة** — وهي مكسبُ البند لا الكسلُ.
  ///
  /// قياسُ م294: الكسلُ وحدَه أعطى **×1.1 فقط**، لأنّ جدولَ الشاشة يبني
  /// **كلَّ** صفوفه (حلقةُ `for` لا `ListView.builder`) فألفُ بحثةٍ بالمفتاح
  /// ≈ قراءةُ الجدول. أمّا استعلامٌ واحدٌ مجمَّعٌ للآباء المعروفين سلفاً
  /// فأعطى **×5.8** على فهرسِ اليوم و**×2.3 على زمنِ الفتح كلِّه**.
  ///
  /// ⇒ **المكسبُ في عددِ الاستعلامات لا في تأجيلها.**
  ///
  /// ⚠️ ولا يغيّر هذا **مخرجاً**: `phoneOf` تعمل كما هي، والمخبأُ يجيبها
  /// بنفسِ الصفوف التي كانت ستُقرأ فرديّاً. فالتعبئةُ **تسريعٌ بحت** — وإن
  /// فشلت أو نقصت رجع البحثُ الفرديُّ تلقائياً، فلا يُنتج نقصُها خطأً.
  void prefetch(
    Iterable<JMap> rows, {
    required List<JMap> Function(Iterable<String> ids) recordsBatch,
    required List<JMap> Function(Iterable<String> ids) prostheticsBatch,
    required List<JMap> Function(Iterable<String> ids) debtsBatch,
  }) {
    final want = <String>{};
    for (final r in rows) {
      for (final k in IdentityIndex.linkKeys) {
        final id = '${r[k] ?? ''}';
        if (id.isEmpty || id == 'null' || _memo.containsKey(id)) continue;
        want.add(id);
      }
    }
    if (want.isEmpty) return;
    // نفسُ أسبقيةِ [_lookup]: ديونٌ ⇐ تركيبات ⇐ سجلات، والأوّلُ يفوز.
    for (final load in [debtsBatch, prostheticsBatch, recordsBatch]) {
      final remaining = [
        for (final id in want)
          if (_memo[id] == null) id,
      ];
      if (remaining.isEmpty) break;
      _fetches++;
      for (final row in load(remaining)) {
        final id = '${row['id'] ?? ''}';
        if (id.isEmpty) continue;
        _memo[id] ??= row;
      }
    }
    // وما لم يُوجد يُسجَّل غياباً صريحاً فلا يُعاد الاستعلامُ عنه لاحقاً.
    for (final id in want) {
      _memo.putIfAbsent(id, () => null);
    }
  }

  /// توأمُ [IdentityIndex.phoneOf] حرفياً.
  @override
  String phoneOf(JMap r, [Set<String>? seen]) {
    final own = rowIdentityPhone(r);
    if (own.isNotEmpty) return own;
    final minted = _pidPhone(r);
    if (minted.isNotEmpty) return minted;
    for (final k in IdentityIndex.linkKeys) {
      final id = '${r[k] ?? ''}';
      if (id.isEmpty || id == 'null') continue;
      final parent = _lookup(id);
      if (parent == null || identical(parent, r)) continue;
      final visited = seen ?? {'${r['id']}'};
      if (!visited.add(id)) continue;
      final ph = phoneOf(parent, visited);
      if (ph.isNotEmpty) return ph;
    }
    return '';
  }
}

/// هوية الصفّ الفرعية داخل مجموعةٍ **منقسمة**: `p:<هاتف>` أو `none`.
/// م181 — بالحلّال الموروث عند تمرير [idx] (المسار المعتمد في كل العرض).
String identityOfRow(JMap r, [PhoneResolver? idx]) {
  final ph = idx?.phoneOf(r) ?? rowIdentityPhone(r);
  return ph.isEmpty ? 'none' : 'p:$ph';
}

/// الهواتف المميزة غير الفارغة داخل صفوف مجموعةٍ واحدة — قرار الانقسام.
Set<String> distinctIdentityPhones(Iterable<JMap> rows,
        [IdentityIndex? idx]) =>
    {
      for (final r in rows)
        if ((idx?.phoneOf(r) ?? rowIdentityPhone(r)).isNotEmpty)
          idx?.phoneOf(r) ?? rowIdentityPhone(r),
    };

/// هل يخصّ الصفُّ الهويةَ المطلوبة؟ هويةٌ فارغة = الكل (السلوك القائم).
/// م181 — بالحلّال الموروث عند تمرير [idx].
bool rowMatchesIdentity(JMap r, String identity, [IdentityIndex? idx]) {
  if (identity.isEmpty) return true;
  final ph = idx?.phoneOf(r) ?? rowIdentityPhone(r);
  return identity == 'none' ? ph.isEmpty : identity == 'p:$ph';
}

/// م181 — هوية الملاحة لصفٍّ من المستودعات مباشرة (فتح ملف المريض من أي
/// شاشة: الديون، دخل اليوم، سطح المكتب…): تُبنى الفهرسة من الجداول
/// الثلاثة فيرث الصفُّ المرتبط هويةَ أصله — **كل مسارات الفتح تمرّ من
/// هنا** فلا يفتح مسارٌ ملفاً بهويةٍ خاطئة تخلط سميّاً بسميّه.
/// م329 — 🔴 **هويّةُ صفٍّ واحدٍ بقراءاتٍ معدودة، لا بفهرسِ الجداول كلِّها.**
///
/// كانت تبني [IdentityIndex] من `getAll()` **ثلاثِ مرّات** لتعرف هاتفَ صفٍّ
/// واحدٍ عند النقر — ستّةُ مواضعَ استدعاءٍ (الديون · اللوحة · دفترُ اليوم ·
/// الأقساط). مقيسٌ في م328: 5.9 ثانية و+953 ميغابايت لقراءةِ السجلات وحدَها
/// عند عشر سنوات. و[LazyIdentityResolver] (م310) يسير خوارزميةَ `phoneOf`
/// نفسَها حرفاً — بترتيبِ الأسبقيةِ نفسِه (الديونُ ثم التركيباتُ ثم السجلات)
/// — لكنّه يجلب الصفَّ المرتبطَ **عند الحاجة** بـ`getById`. والتكافؤُ مُثبَتٌ
/// لكلِّ صفٍّ في `m329_bounded_hot_paths_test.dart`.
String navIdentityOf(dynamic repos, JMap row) => identityOfRow(
      row,
      LazyIdentityResolver(
        records: (id) => repos.records.getById(id) as JMap?,
        prosthetics: (id) => repos.prosthetics.getById(id) as JMap?,
        debts: (id) => repos.debts.getById(id) as JMap?,
      ),
    );

/// تجميعة مريض — صنوان قيم buildPatientMap.
/// م35 (قرار مالك): الهوية = (اسم + عيادة) — نفس الاسم في عيادتين
/// تجميعتان مستقلتان تماماً.
/// م90: وعند التشابه داخل العيادة الواحدة تنقسم بالهاتف ([identity]).
class PatientAgg {
  PatientAgg(this.name,
      [this.clinic = '', this.identity = '', String phone = ''])
      : _idPhone = phone;

  final String name;
  final String clinic;

  /// م90 — الهوية الفرعية: '' = موحّدة (لا تشابه)، `p:<هاتف>` أو `none`
  /// عند انقسام مجموعة (اسم|عيادة) على هاتفين فأكثر.
  final String identity;

  /// هاتف الهوية القانوني (بلا صفر البدء) — أساس المقارنة لا العرض.
  final String _idPhone;

  /// أول هاتفٍ خامٍ رآه التجميع (كما كتبه المستخدم) — للعرض وحده.
  String _rawPhone = '';

  /// م90 — هاتف العرض للتفريق البصري (فارغ للهوية الموحّدة و«بلا رقم»).
  /// م189 — **الخام يتقدّم على القانوني**: بعد توحيد شكل الهوية صار
  /// `_idPhone` بلا صفر البدء، وعرضه هكذا يربك المالك (رقمٌ يخالف ما
  /// كتبه). فالعرض بالرقم كما كُتب، والمقارنة بالقانوني — كلٌّ في بابه.
  /// وبهذا تبقى المفاتيح المشتقّة من هاتف العرض (المعلومات الطبية/الخطة/
  /// الأرشفة) كما كانت حرفياً لكل مريضٍ قائم.
  String get phone => _rawPhone.isNotEmpty ? _rawPhone : _idPhone;

  /// م189 — يسجّل هاتف الصفّ الخام (أول غير فارغٍ يفوز).
  void noteRawPhone(Object? raw) {
    if (_rawPhone.isNotEmpty) return;
    final d = '${raw ?? ''}'.replaceAll(RegExp(r'[^0-9]'), '');
    if (d.isNotEmpty) _rawPhone = d;
  }
  final List<JMap> entries = [];
  num total = 0;
  num grossTotal = 0;
  int visitCount = 0;
  String lastDate = '';
  num lastMod = 0;

  /// مفتاحُ «الأحدثِ نشاطاً» — **أقصى** [activityKeyOf] على صفوف المجموعة.
  ///
  /// ══ م323 — البذرةُ صفرٌ والمفتاحُ قد يكون سالباً ══
  ///
  /// كان الطيُّ `if (act > lastActivity)` على بذرةِ **صفر** ⇒ **يرفض كلَّ
  /// مفتاحٍ سالب**. و[activityKeyOf] تُرجع سالباً فعلاً: `jsNumOr0` تمرّر
  /// السوالبَ كما هي (تُصفّر NaN والصفرَ وحدَهما)، و
  /// `DateTime.parse('1959-03-02').millisecondsSinceEpoch` سالبٌ — ولا حارسَ
  /// في المشروع يمنع تاريخاً قبل 1970 (خطأُ إدخالٍ واقعيّ: تاريخُ ميلادٍ في
  /// خانةِ التاريخ).
  ///
  /// 🔴 وأثرُه **افتراقُ ترتيبين**: جانبُ الصفحة ([activityPageNames]) يبذر
  /// بـ`null` فيقبل السالب، وهذا الجانبُ يبذر بصفرٍ فيرفضه ⇒ المريضُ يهبط
  /// في الصفحة **تحت** مرضى الدَّينِ المجرّد ويتساوى معهم في العرض.
  ///
  /// ⚠️ **والدرسُ أعمُّ من الحالة**: مشاركةُ [activityKeyOf] بين الطرفين
  /// توحّد **الصيغة** ولا توحّد **الطيَّ فوقها**. الحجّةُ البنيويةُ في م309
  /// صحيحةٌ لنصفِ المسافة.
  num lastActivity = 0;

  /// م323 — هل طُوي مفتاحُ نشاطٍ واحدٌ على الأقل؟ فبلا هذا يستحيل التمييزُ
  /// بين «لا صفوفَ أصلاً» (المفتاحُ صفرٌ بحقّ) و«صفٌّ مفتاحُه سالب».
  bool sawActivity = false;

  /// م323 — طيُّ مفتاحٍ واحدٍ بالقاعدة الصحيحة: أوّلُ مفتاحٍ يُبذَر كما هو،
  /// ثم **الأقصى**. يُنادى من مسارِ السجلات ومن مسارِ الديون معاً فلا
  /// يفترق حسابان.
  void foldActivity(num key) {
    if (!sawActivity || key > lastActivity) {
      lastActivity = key;
      sawActivity = true;
    }
  }

  final Set<String> services = {};
  num debtTotal = 0;
  num debtRemaining = 0;
  num labTotal = 0;
  num labPaid = 0;

  /// م271/د-10ب — خلاصاتٌ تُحسب أثناء التجميع، فتُغني قائمةَ المرضى عن
  /// [entries] كلِّها.
  ///
  /// `entries` تنسخ **كلَّ صفٍّ** إلى خريطةٍ جديدة (`{...r, '_s':…}`) —
  /// مئةُ ألفِ نسخةِ خريطةٍ لمئةِ ألفِ صف. وقائمةُ المرضى لا تحتاج منها
  /// إلا ثلاثةَ أشياء: أوّلَ عيادةٍ رآها الصف، وهل فيه تركيبة، وهل فيه
  /// تقرير. فتُحسب هنا مباشرةً ويبقى النسخُ لمن يحتاج الصفوفَ فعلاً
  /// (ملفُّ المريض والطباعة).
  /// `null` = لا صفوفَ بعد (توأمُ `entries.isEmpty` حرفياً). ونصٌّ فارغٌ
  /// معناه «أوّلُ صفٍّ بلا عيادة» — والتمييزُ بينهما لازمٌ لا تجميليّ.
  String? firstClinic;
  bool anyPros = false;
  bool anyReport = false;

  /// كلُّ هواتف صفوف المريض (`phone` و`phone2`) — توأمُ ما كان البحثُ
  /// بالهاتف يستخرجه من `entries` بمسحها كلَّها.
  final Set<String> allPhones = {};
}

/// م309/ي-8 — **صفحةُ أسماءٍ بترتيبِ «الأحدثِ نشاطاً»**، من صفوفٍ نحيفة.
///
/// ## العقد
///
/// تُعطى صفوفَ العيادةِ النحيفةَ (`clinicOrderRows`) فتُرجع **أسماءَ الصفحة
/// الأولى** بنفسِ ترتيبِ الشاشة الافتراضيِّ — قبل بناءِ أيِّ مجمِّع.
///
/// و`limit` **بالأسماء لا بالبطاقات** (م298): الاسمُ الواحدُ يظهر في كلِّ
/// عياداته وقد ينقسم بالهوية، فصفحةُ عشرين اسماً قد تُنتج بطاقاتٍ أكثر —
/// وهو المقصود، وإلا انقسم مريضٌ بين صفحتين.
///
/// 🔴 **وفكُّ التعادلِ بالاسم مقصود**: مفاتيحُ النشاط تتساوى كثيراً (صفرٌ
/// لكلِّ مجموعةِ دَينٍ مثلاً)، و`sort` في Dart **غيرُ مستقرّ** ⇒ بلا فكِّ
/// تعادلٍ حتميٍّ تختلف الصفحةُ بين تشغيلين على نفسِ البيانات، فيستحيل
/// إثباتُ التكافؤ. (نفسُ درسِ م307.)
List<String> activityPageNames(
  List<({String name, Object? date, Object? activityAt})> rows, {
  int limit = 20,
}) {
  final byName = <String, num>{};
  for (final r in rows) {
    final k = activityKeyOf(activityAt: r.activityAt, date: r.date);
    final cur = byName[r.name];
    if (cur == null || k > cur) byName[r.name] = k;
  }
  final names = byName.keys.toList()
    // م323 — **المقارِنُ المشترك**: هو نفسُه الذي يرتّب البطاقاتَ في
    // [filterClinicPatients]، فلا ترتيبان على نفسِ البيانات.
    ..sort((a, b) => compareByActivity(
          keyA: byName[a]!,
          nameA: a,
          keyB: byName[b]!,
          nameB: b,
        ));
  return names.take(limit).toList();
}

/// ══ م323 — 🔴 **مقارِنُ «الأحدثِ نشاطاً» الوحيد** ══
///
/// ## العلّةُ التي يسدّها
///
/// كان لكلِّ طرفٍ فاكُّ تعادلٍ خاصّ:
///
/// | الطرف | المفتاح | فكُّ التعادل |
/// |---|---|---|
/// | اختيارُ الصفحة ([activityPageNames]) | `activityKeyOf` | **الاسمُ تصاعداً** |
/// | عرضُ الشاشة ([filterClinicPatients]) | `agg.lastActivity` | **`lastDate` تنازلاً** |
///
/// وبرهانُ «لا بطاقةَ تُفوَّت» (م315/م317) يقوم **ضمناً** على أنّ الترتيبَ
/// الكلّيَّ واحدٌ على الطرفين. فاسمان متعادلان على **حدِّ الصفحة** بالضبط ⇒
/// جانبُ الأسماء يُبقي الأسبقَ أبجدياً، وجانبُ العرضِ كان سيُقدّم الأحدثَ
/// تاريخاً ⇒ **البطاقةُ التي يضعها ترتيبُ الشاشةِ داخلَ أوّلِ `limit` قد لا
/// تكون في الصفحة المجلوبة**.
///
/// (والأثرُ مُخفَّفٌ لا منعدم: م315 يُنمّي الصفحةَ حتى `totalNames` فلا
/// اختفاءَ **دائم** — لكنّ ترتيبَ الصفحة الأولى يفترق عن ترتيبِ الشاشة غيرِ
/// المرقّمة، وهو عينُ نقضِ ادّعاءِ التكافؤ.)
///
/// ## 🔴 ولماذا الاسمُ لا التاريخ
///
/// لا يكفي «توحيدُ المقارِنَين» أيّاً كان — يجب أن يكون المفتاحُ **قابلاً
/// للحساب على الطرفين بنفس القيمة**. وهذا يُخرج `lastDate`:
///
/// * مفتاحُ النشاطِ للاسم = **أقصى** مفاتيحِ صفوفه. والأقصى **تجميعيّ**
///   (`max(max(a),max(b)) == max(a∪b)`) ⇒ قيمتُه على جانب الصفوف تساوي
///   قيمتَها على جانب البطاقات **حتماً**، ولو تعدّدت بطاقاتُ الاسم.
/// * أمّا `lastDate` فأقصى **مستقلٌّ** عن أقصى النشاط: بطاقةٌ قد تحمل أعلى
///   نشاطٍ وأخرى أعلى تاريخ ⇒ زوجُ (نشاط، تاريخ) على مستوى **الاسم** لا
///   يساوي زوجَ أفضلِ **بطاقة**. فالتاريخُ فاكُّ تعادلٍ **غيرُ قابلٍ
///   للبرهان** عبر الطرفين، والاسمُ نصٌّ واحدٌ لا يختلف.
///
/// ⇒ الترتيبُ الموحَّد: **النشاطُ تنازلاً ثم الاسمُ تصاعداً**. فيصير
/// «أوّلُ `limit` اسماً في ترتيب العرض» مساوياً حرفياً لمُخرَج
/// [activityPageNames] — برهانٌ لا ادّعاء.
///
/// ## وما ثمنُ إسقاط التاريخ من فكِّ التعادل
///
/// **لا شيءَ يُخسر، وحتميّةٌ تُكسب.** التعادلُ في مفتاح النشاط يقع غالباً
/// حين يكون `_activityAt` صفراً فيُرتدّ إلى التاريخ نفسِه ⇒ الطرفان
/// متعادلان في التاريخ أيضاً ⇒ فاكُّ التعادلِ القديمُ **لا يفكّ شيئاً**،
/// و`List.sort` في دارت **غيرُ مستقرّ** ⇒ الترتيبُ كان **عشوائياً بين
/// تشغيلين**. فاستبدالُ عشوائيٍّ بأبجديٍّ تحسينٌ صريح.
int compareByActivity({
  required num keyA,
  required String nameA,
  required num keyB,
  required String nameB,
}) {
  final c = keyB.compareTo(keyA); // الأحدثُ نشاطاً أولاً
  return c != 0 ? c : nameA.compareTo(nameB); // ثم الاسمُ — حتميٌّ دائماً
}

/// م309/ي-8 — **مفتاحُ ترتيبِ «الأحدثِ نشاطاً»** لصفٍّ واحد.
///
/// ## لماذا دالّةٌ منفصلة
///
/// ترقيمُ قائمةِ العيادة يحتاج «مَن أوّلُ عشرين» **قبل** بناءِ المجمِّعات —
/// وإلا بُنيت كلُّها فلا مكسب. والمفتاحُ **لا يُولَّد في SQL**: إعادةُ
/// إنتاجه هناك مصدرُ حقيقةٍ ثانٍ **للترتيب** يفترق صامتاً — وفرقُ المنطقةِ
/// الزمنية بين `DateTime.parse` المحليِّ و`strftime` بـUTC وحدَه يكفي لقلبِ
/// ترتيبِ مريضين.
///
/// ⇒ فـSQL يُرجع **الحقلين الخامَّين** (`_activityAt` و`date`)، و**هذه
/// الدالّةُ** تحسب المفتاح — وهي **نفسُها** التي يناديها [buildPatientMap]
/// ⇒ فمهما تغيّرت الصيغةُ لاحقاً تغيّرت في الطرفين معاً بحكمِ البنية، لا
/// بانتباهِ من يعدّلها.
///
/// (والصيغةُ منقولةٌ حرفياً: `_activityAt` إن لم يكن صفراً، وإلا تاريخُ
/// الصفِّ بالمللي، وإلا صفر.)
num activityKeyOf({Object? activityAt, Object? date}) {
  final act = jsNumOr0(activityAt);
  if (act != 0) return act;
  final d = '${date ?? ''}';
  if (d.isEmpty) return 0;
  return DateTime.tryParse(d)?.millisecondsSinceEpoch ?? 0;
}

/// buildPatientMap — النقل الحرفي الكامل.
/// م35: التجميع الافتراضي بمفتاح (اسم|عيادة)؛ [groupByClinic]=false يعيد
/// التجميع العالمي بالاسم (للتجميعة الشاملة عند فتح ملف بلا عيادة).
/// م181 — [splitSameName]=false يعطّل انقسام المتشابهين كلياً (تجميعة
/// واحدة بالاسم): يمرّره patientForClinic بعد ترشيح الصفوف بالهوية سلفاً
/// فتطابق الترويسةُ الصفوفَ الظاهرة دائماً (كان بحث خريطةٍ منقسمة بمفتاح
/// الاسم المجرد يعيد null ⇒ ترويسة 0/0/0 — لقطة بلاغ المالك).
/// [collectEntries] — حين `false` **لا تُنسخ صفوفُ المريض** إلى
/// `agg.entries`؛ تُحسب بدلها الخلاصاتُ الثلاث (`firstClinic` · `anyPros` ·
/// `anyReport`) وهي كلُّ ما تحتاجه قائمةُ المرضى. والافتراضُ `true` كي
/// يبقى كلُّ مُستدعٍ قائمٍ على سلوكه حرفياً.
Map<String, PatientAgg> buildPatientMap(
    List<JMap> recs, List<JMap> pros, List<JMap> dbts,
    {bool groupByClinic = true,
    bool splitSameName = true,
    bool collectEntries = true}) {
  final all = [...recs, ...pros];
  // وسم صفوف التركيبات قبل الدمج (توأم _t == 'p').
  final prosIds = {for (final p in pros) '${p['id']}'};
  final map = <String, PatientAgg>{};
  final matchedDebtIds = <String>{};

  // م181 — حلّال الهوية الموروث: يُبنى من الجداول الثلاثة معاً فتحلّ
  // دفعةٌ بلا هاتف إلى هوية دينها وسجلها (إصلاح بيانات ما قبل م181).
  final idx = IdentityIndex(recs, pros, dbts);

  // م267/د-10 — مؤشّرُ «صفٌّ ← دَينُه»: يُبنى **مرةً** بدل مسحِ جدول
  // الديون كاملاً لكلِّ صفِّ دَين.
  //
  // كانت المطابقةُ حلقةً داخل حلقة: لكلِّ صفٍّ عليه `isDebt` يُمسح `dbts`
  // من أوّله حتى أوّل تطابق. أي **O(صفوفِ الدين × الديون)** — وهو حدٌّ
  // ينمو بمربّع حجم العيادة لا بحجمها. والمقيس على نِسَب الإنتاج (7٪
  // صفوفَ دين): 20 ألفاً ⇒ 348 مث · 60 ألفاً ⇒ 1,197 مث، منها ~150 مث
  // من هذا الحدِّ وحدَه — ويصير الغالبَ عند مئاتِ الآلاف.
  //
  // 🔴 **والدلالةُ محفوظةٌ حرفياً في أمرين**، وكلاهما أمسكه اختبارٌ كتبتُه
  // قبل أن أثق بالتغيير:
  //
  //   ١) **الأوّلُ يفوز**: الحلقةُ كانت تأخذ أوّلَ تطابقٍ بترتيب `dbts` ثم
  //      تتوقف. فالمؤشّرُ يُبنى بالترتيب نفسِه و`putIfAbsent` تُبقي الأوّلَ.
  //      تبديلُها بـ`[]=` يجعل **الأخيرَ** يفوز — تغييرُ رقمٍ ماليٍّ صامتٌ
  //      حين يشير دَينان إلى صفٍّ واحد (`agg.total += dbt.paidAmount`).
  //
  //   ٢) **المفتاحُ القيمةُ الخام لا نصُّها**: أوّلُ صياغةٍ كانت
  //      `'\$rid'` مع تخطّي الفارغ، فانحرفت عن المقارنة الأصلية
  //      (`d['recordId'] == r['id']`) في حالتين: معرّفٌ فارغٌ يطابق رابطاً
  //      فارغاً، ورابطٌ `null` يطابق معرّفاً `null`. والمفتاحُ الخام يجعل
  //      المقارنةَ **هي هي** — نفسُ `==` بنفسِ الأنواع، بلا استثناءات
  //      تحتاج برهاناً على أنها غيرُ قابلةٍ للبلوغ.
  final debtByRecordId = <Object?, JMap>{};
  final debtByProstheticId = <Object?, JMap>{};
  for (final d in dbts) {
    debtByRecordId.putIfAbsent(d['recordId'], () => d);
    debtByProstheticId.putIfAbsent(d['prostheticId'], () => d);
  }

  // م90 — تمريرة أولى: هواتف كل مجموعة (اسم|عيادة) من الجداول الثلاثة
  // معاً — فيتطابق قرارُ الانقسام بين حلقتي السجلات والديون حتماً.
  final groupPhones = <String, Set<String>>{};
  if (splitSameName) {
    for (final r in [...all, ...dbts]) {
      final nm = '${r['name'] ?? ''}'.trim();
      if (nm.isEmpty) continue;
      final cl = groupByClinic ? '${r['clinic'] ?? ''}'.trim() : '';
      final ph = idx.phoneOf(r);
      if (ph.isNotEmpty) {
        (groupPhones[clinicScopedKey(nm, cl)] ??= {}).add(ph);
      }
    }
  }

  // مفتاح الصفّ وهويته: انقسامٌ فقط عند هاتفين مختلفين فأكثر في المجموعة.
  (String, String) keyAndIdentity(JMap r, String nm, String cl) {
    final base = clinicScopedKey(nm, cl);
    if ((groupPhones[base]?.length ?? 0) < 2) return (base, '');
    final ident = identityOfRow(r, idx);
    return ('$base||$ident', ident);
  }

  PatientAgg aggFor(JMap r, String nm, String cl) {
    final (k, ident) = keyAndIdentity(r, nm, cl);
    final agg = map[k] ??= PatientAgg(nm, cl, ident,
        ident.startsWith('p:') ? ident.substring(2) : '');
    // م189 — هاتف العرض من الصفوف نفسها (كما كُتب) لا من الهوية القانونية.
    agg.noteRawPhone(r['phone']);
    return agg;
  }

  for (final r in all) {
    final nm = '${r['name'] ?? ''}'.trim();
    if (nm.isEmpty) continue;
    // م35 — مفتاح التجميع المركب (اسم|عيادة): لا اندماج بين العيادات.
    final cl = groupByClinic ? '${r['clinic'] ?? ''}'.trim() : '';
    final agg = aggFor(r, nm, cl);

    final isPros = r['_t'] == 'p' || prosIds.contains('${r['id']}');
    // م271/د-10ب — الخلاصاتُ تُحسب دائماً (ثمنُها ثلاثةُ فحوصٍ)، والنسخُ
    // الكاملُ يقع فقط لمن طلبه.
    agg.firstClinic ??= '${r['clinic'] ?? ''}';
    if (isPros) agg.anyPros = true;
    if (!agg.anyReport && _entryHasReport(r)) agg.anyReport = true;
    if (jsTruthy(r['phone'])) agg.allPhones.add('${r['phone']}');
    if (jsTruthy(r['phone2'])) agg.allPhones.add('${r['phone2']}');
    if (collectEntries) {
      agg.entries.add({
        ...r,
        '_s': isPros ? 'p' : 'r',
        'amount': jsNumOr0(jsOr(r['amount'], r['total'])),
      });
    }

    final entryGross = jsNumOr0(jsOr(r['amount'], r['total']));

    if (jsTruthy(r['isDebtPayment'])) {
      // دفعات الديون محسوبة سلفاً في paidAmount — لا شيء هنا.
    } else if (jsTruthy(r['isDebt'])) {
      agg.visitCount++;
      agg.grossTotal += entryGross;
      // م267/د-10 — قراءةٌ واحدةٌ من المؤشّر بدل مسحِ الجدول.
      final JMap? dbt = isPros
          ? debtByProstheticId[r['id']]
          : debtByRecordId[r['id']];
      if (dbt != null) matchedDebtIds.add('${dbt['id']}');
      agg.total +=
          dbt != null ? jsNumOr0(dbt['paidAmount']) : entryGross;
    } else if (!jsTruthy(r['isAnalysis'])) {
      // نظام «التحاليل» — التحليل لا يزيد عدد الزيارات ولا الإجمالي
      // (دخلٌ مخبري معزول). يبقى في [entries] للعرض فقط دون أثرٍ مالي.
      agg.visitCount++;
      agg.grossTotal += entryGross;
      agg.total += entryGross;
    }

    final date = '${r['date'] ?? ''}';
    if (agg.lastDate.isEmpty || date.compareTo(agg.lastDate) > 0) {
      agg.lastDate = date;
    }
    final mod = jsNumOr0(r['_mod']);
    if (mod > agg.lastMod) agg.lastMod = mod;
    // م309 — **الصيغةُ في دالّةٍ واحدةٍ** يشاركها ترقيمُ القائمة، فلا
    // تفترق نسختان من نفسِ الحساب.
    final act = activityKeyOf(activityAt: r['_activityAt'], date: date);
    agg.foldActivity(act); // م323 — طيٌّ يقبل السالب (انظر PatientAgg)
    if (jsTruthy(r['service'])) agg.services.add('${r['service']}');
  }

  for (final d in dbts) {
    final nm = '${d['name'] ?? ''}'.trim();
    if (nm.isEmpty) continue;
    final cl = groupByClinic ? '${d['clinic'] ?? ''}'.trim() : '';
    // م90 — الدين يُنسب لهوية هاتفه هو (نفس قاعدة الانقسام).
    final agg = aggFor(d, nm, cl);
    // ══ م323 — 🔴 **مرآةُ `clinicOrderRows` حرفياً** ══
    //
    // مصدرُ ترتيبِ الصفحة يُصدر لجدول `debts` **`NULL d, NULL a` عمداً**
    // (`patients_repository.dart` — الدَّينُ يُنشئ مجموعةً ولا نشاطَ له)
    // ⇒ `activityKeyOf(null, null) == 0`، فكلُّ اسمٍ له دَينٌ **يُطوى فيه
    // صفرٌ** على ذلك الجانب.
    //
    // وهذا الجانبُ لم يكن يطوي شيئاً في حلقة الديون ⇒ الطرفان يتفقان على
    // مريضِ الدَّينِ المجرَّد (صفرٌ هنا وصفرٌ هناك) **ويفترقان** حين يجتمع
    // للاسمِ صفٌّ بمفتاحٍ سالبٍ ودَينٌ: الصفحةُ `max(سالب, 0) = 0` وهذا
    // الجانبُ يبقى على السالب.
    //
    // ⇒ نطوي الصفرَ لكلِّ دَينٍ **قبل** فحص `matchedDebtIds`، تماماً كما
    // يُصدره `clinicOrderRows` لكلِّ صفِّ دَينٍ بلا استثناء. فيصير المفتاحُ
    // على الطرفين: `max({مفاتيحُ السجلات} ∪ {0 لكلِّ دَين})` — تعريفٌ واحدٌ
    // لا تعريفان.
    agg.foldActivity(0);
    agg.debtTotal += jsNumOr0(jsOr(d['totalAmount'], d['total']));
    agg.debtRemaining += jsNumOr0(d['remaining']);
    if (d['type'] == 'prosthetic') {
      agg.labTotal += jsNumOr0(d['labValue']);
      agg.labPaid += jsNumOr0(d['labPaid']);
    }
    if (!matchedDebtIds.contains('${d['id']}')) {
      final debtGross = jsNumOr0(jsOr(d['totalAmount'], d['total']));
      agg.visitCount++;
      agg.grossTotal += debtGross;
      agg.total += jsNumOr0(d['paidAmount']);
      final date = '${d['date'] ?? ''}';
      if (date.isNotEmpty &&
          (agg.lastDate.isEmpty || date.compareTo(agg.lastDate) > 0)) {
        agg.lastDate = date;
      }
      if (jsTruthy(d['service'])) agg.services.add('${d['service']}');
    }
  }

  return map;
}

// ── بوابة العيادات ──────────────────────────────────────────────────────────

class ClinicCard {
  const ClinicCard({
    required this.name,
    required this.patientCount,
    required this.visitCount,
    required this.income,
    required this.debtCount,
  });

  final String name;
  final int patientCount;
  final int visitCount;
  final num income;
  final int debtCount;
}

/// clinicCards — حرفياً: سجلات وتركيبات الشهر (لا دفعات)، الدخل
/// recordAmount مع استبعاد المرتبط بدين + دفعات ديون الشهر، الديون
/// المعلقة (كل status != paid).
List<ClinicCard> clinicCards({
  required List<String> clinics,
  required String month,
  required List<JMap> records,
  required List<JMap> prosthetics,
  required List<JMap> debts,
}) {
  final prosIds = {for (final p in prosthetics) '${p['id']}'};
  final allRecs = [...records, ...prosthetics];
  final monthRecs = [
    for (final r in allRecs)
      // نظام «التحاليل» — معزولة عن بطاقات العيادات: لا مريضاً ولا زيارةً
      // ولا دخلاً (دخلها المخبري خارج بوابة العيادات كلياً).
      // م253 — «مراجعة» توثيقٌ لا مال: تُستثنى من **بطاقة العيادة**
      // المالية. والاستثناءُ ضروريٌّ لا تجميليّ: `visitCount` هنا عدُّ
      // صفوفٍ لا ينظر إلى القيمة ⇒ يتضخّم بلا هذا الفحص.
      // وملفُّ المريض وإدخالُ اليوم يبقيان يعرضانها (قرارُ المالك).
      if ('${r['date'] ?? ''}'.length >= 7 &&
          '${r['date']}'.substring(0, 7) == month &&
          !jsTruthy(r['isAnalysis']) &&
          !isDocumentationOnly(r['service']) &&
          !jsTruthy(r['isDebtPayment']))
        r,
  ];

  return [
    for (final name in clinics)
      () {
        final cRecs = [
          for (final r in monthRecs)
            if (r['clinic'] == name) r,
        ];
        final patients = <String>{
          for (final r in cRecs)
            if (jsTruthy(r['name'])) '${r['name']}',
        };
        num income = 0;
        for (final r in cRecs) {
          final isPros = prosIds.contains('${r['id']}');
          final hasDebt = isPros
              ? debts.any((d) => d['prostheticId'] == r['id'])
              : debts.any((d) => d['recordId'] == r['id']);
          if (hasDebt) continue;
          income += recordAmount(r);
        }
        num debtPayments = 0;
        for (final r in records) {
          if (jsTruthy(r['isDebtPayment']) &&
              r['clinic'] == name &&
              '${r['date'] ?? ''}'.length >= 7 &&
              '${r['date']}'.substring(0, 7) == month) {
            debtPayments += jsNumOr0(r['amount']);
          }
        }
        final cDebts = [
          for (final d in debts)
            if (d['clinic'] == name && d['status'] != 'paid') d,
        ];
        return ClinicCard(
          name: name,
          patientCount: patients.length,
          visitCount: cRecs.length,
          income: income + debtPayments,
          debtCount: cDebts.length,
        );
      }(),
  ];
}

/// م307/ي-5 — فهرسُ **الاسمِ المطبَّع ⇒ مجموعاتُه** على خريطةِ المرضى،
/// مذكَّرٌ بمرجعٍ ضعيفٍ كنظيرِه في م226.
///
/// ## لماذا يلزم
///
/// فهرسُ القاعدة (م306) يُرجع **أسماءً**، وخريطةُ المرضى مفاتيحُها
/// (اسمٌ\|عيادة) — والاسمُ الواحدُ يظهر في كلِّ عياداته. فبلا هذا الفهرس
/// يبقى الوصولُ من اسمٍ إلى مجموعاته **مسحاً على الخريطة كلِّها**، وهو
/// عينُ ما نتخلّص منه (511 مث على 19,366 مجموعة — م305).
///
/// ويُبنى **مرّةً لكلِّ خريطة** (أي مرّةً لكلِّ نبضةِ بيانات) لا لكلِّ حرفٍ
/// يُكتب. وحارسُ التقادمِ طولُ الخريطة، كما في م226.
///
/// ⚠️ والمفتاحُ **مشذَّبٌ** بعد التطبيع ليطابق `arNormSql` في القاعدة
/// (`LOWER(TRIM(...))`) — وإلا لم يلتقِ الطرفان على اسمٍ حوله فراغ.
final Expando<({int len, Map<String, List<PatientAgg>> byName})>
    _nameIdxByMap = Expando('م307/فهرس-أسماء-الخريطة');

Map<String, List<PatientAgg>> nameIndexOf(Map<String, PatientAgg> map) {
  final c = _nameIdxByMap[map];
  if (c != null && c.len == map.length) return c.byName;
  final byName = <String, List<PatientAgg>>{};
  for (final a in map.values) {
    (byName[normAr(a.name).trim()] ??= []).add(a);
  }
  _nameIdxByMap[map] = (len: map.length, byName: byName);
  return byName;
}

/// م392 — هل يبدو ما كُتب **بدايةَ رقمِ ملفّ**؟
///
/// مطلبُ المالك: «عند كتابة كود يعطي اقتراحات حسب رقم الكود».
///
/// 🔴 والتمييزُ عن رقمِ الهاتف مقصودٌ ومقيس: أرقامُ الملفات تبدأ من **100**
/// فلا تبدأ بصفرٍ أبداً، وأرقامُ الهواتف هنا تبدأ بـ`09`. ⇒ اشتراطُ أن يكون
/// أوّلُ محرفٍ رقماً **غيرَ صفر** يفصل الحالتين بلا التباس. ولولاه لظهرت
/// اقتراحاتُ أرقامِ ملفاتٍ لمن يكتب رقمَ هاتف.
bool looksLikeFileCodePrefix(String query) {
  final q = query.trim();
  if (q.length < 2) return false;
  var digits = 0;
  for (var i = 0; i < q.length; i++) {
    final c = q.codeUnitAt(i);
    final isDigit = c >= 0x30 && c <= 0x39;
    if (isDigit) {
      if (i == 0 && c == 0x30) return false; // يبدأ بصفر ⇒ هاتفٌ لا رقمُ ملفّ
      if (digits == i) digits++; // الأرقامُ متّصلةٌ من البداية
      continue;
    }
    // بعد الأرقام: أحرفٌ لاتينيّةٌ فقط (لاحقةُ الجهاز).
    final up = q[i].toUpperCase();
    final isAlpha = up.codeUnitAt(0) >= 0x41 && up.codeUnitAt(0) <= 0x5A;
    if (!isAlpha) return false;
  }
  return digits >= 2;
}

/// م392 — نتائجُ البحثِ **برقم الملفّ**، مبنيّةٌ من صفوفِ المرضى المطابقة.
///
/// 🔴 **ولا تُوحَّد المكرَّرات**: مطلبُ المالك «مرات يكون مكرر» — فإخفاءُ
/// الثاني يجعله يفتح ملفاً ويظنّه الوحيد، وهو أخطرُ ما في هذه الميزة.
///
/// وتُبنى من خريطةِ المرضى نفسِها لتُعرض بالبطاقةِ ذاتِها (مبلغٌ وزياراتٌ
/// وآخرُ تاريخ) بلا مسلكِ عرضٍ ثانٍ يفترق عن الأوّل.
List<LandingResult> fileCodeSearchResults(
  Iterable<Map<String, Object?>> codeRows, {
  required Map<String, PatientAgg> patientMap,
}) {
  final byName = nameIndexOf(patientMap);
  final out = <LandingResult>[];
  final seen = <String>{};
  for (final r in codeRows) {
    final nm = '${r['name'] ?? ''}'.trim();
    if (nm.isEmpty) continue;
    final aggs = byName[normAr(nm)] ?? const <PatientAgg>[];
    if (aggs.isEmpty) continue;
    for (final a in aggs) {
      // مفتاحُ تفرقةٍ يشمل الهويّةَ والعيادة: سميّان أو ملفّان في عيادتين
      // يظهران معاً، ولا يتكرّر الصفُّ الواحدُ مرّتين.
      final key = '${a.name}|${a.identity}|${a.clinic}';
      if (!seen.add(key)) continue;
      out.add(LandingResult(
          a, a.clinic.isNotEmpty ? a.clinic : (a.firstClinic ?? '')));
    }
  }
  return out;
}

class LandingResult {
  const LandingResult(this.agg, this.clinic);

  final PatientAgg agg;
  final String clinic;
}

/// م307 — مقارِنُ ترتيبِ نتائج البحث: الدرجةُ أوّلاً **ثم الاسمُ فالعيادة**.
///
/// 🔴 **وفكُّ التعادلِ بالاسمِ تصحيحٌ مقصودٌ لا زينة**: `List.sort` في Dart
/// **غيرُ مستقرّ**، وكان المقارِنُ يقايس الدرجةَ وحدَها — فترتيبُ المتعادلين
/// كان **غيرَ محدَّدٍ أصلاً**، وقد يختلف بين تشغيلين على نفس البيانات.
/// وبلا حتميّةٍ لا يمكن إثباتُ أنّ المسارَ السريعَ يُرجع ما يُرجعه القديم.
/// فصار الترتيبُ حتميّاً في **المسارَين معاً** — وهو تغييرٌ مرئيٌّ صغيرٌ
/// (ترتيبُ متعادلين) يُصحّح لا مواصفةً تُنقض.
/// 🔴 **والدرجةُ تُحسب مرّةً لكلِّ مرشَّحٍ لا مرّةً لكلِّ مقارنة**: قِيس أنّ
/// الترتيبَ كان يستهلك أكثرَ زمنِ البحث بعد الوصل (192 مث من 512)، لأن
/// `fuzzyScore` **يُطبِّع الاسمَ في كلِّ نداء** — فترتيبُ ألفِ مرشَّحٍ يعني
/// نحوَ عشرين ألفَ تطبيعٍ لنفسِ الأسماء. فتُحسب الدرجةُ سلفاً ثم يُرتَّب
/// عليها (تزيينٌ ثم فرزٌ ثم تجريد). والنتيجةُ **مطابقةٌ حرفاً** — نفسُ
/// الدرجةِ ونفسُ فكِّ التعادل — والمكسبُ يفيد **المسارَين معاً**.
List<PatientAgg> _sortedByFuzzy(String q, List<PatientAgg> cand) {
  final dec = [
    for (final p in cand) (score: fuzzyScore(q, p.name), agg: p),
  ]..sort((a, b) {
      final s = a.score.compareTo(b.score);
      if (s != 0) return s;
      final n = a.agg.name.compareTo(b.agg.name);
      return n != 0 ? n : a.agg.clinic.compareTo(b.agg.clinic);
    });
  return [for (final d in dec) d.agg];
}

/// searchResults — البحث الشامل حرفياً: وضع هاتف بالأرقام عبر phone
/// المريض وقيوده، أو اسم ضبابي مرتباً بـ fuzzyScore؛ حد 15؛ العيادة
/// من أول قيد.
/// حدُّ ما يُعرض من نتائج البحث الشامل (كان رقماً حرفياً في الأصل).
const kLandingLimit = 15;

List<LandingResult> landingSearchResults(
  String query, {
  required Map<String, PatientAgg> patientMap,
  required bool phoneMode,
  /// م307/ي-5 — **المسارُ السريع (اختياريٌّ ومطفأٌ افتراضياً)**: يُرجع
  /// أسماءَ المرضى المطبَّعةَ التي تحتوي المقطعَ، من فهرسِ القاعدة.
  ///
  /// ## متى يُستعمل — والشرطُ الذي يجعله مكافئاً
  ///
  /// الفهرسُ يُرجع **بالضبط** مجموعةَ الاحتواء (م306)، وهي في `fuzzyScore`
  /// كلُّ ما درجتُه **≤ 2** (تطابقٌ · بادئةٌ · احتواء). وذيلُ مسافةِ
  /// التحرير درجتُه **3 فأعلى** فيأتي بعدها في الترتيب **دائماً**.
  ///
  /// ⇒ فإن بلغت نتائجُ الفهرس **حدَّ العرض** ([kLandingLimit]) فما يُعرض
  /// مأخوذٌ منها كلِّه، **ويستحيل** أن يزحمه صفٌّ من الذيل. وإن لم تبلغه
  /// فالذيلُ قد يظهر ⇒ **يُعاد المسحُ الكامل كما كان**، فلا نتيجةَ تُفقد.
  ///
  /// 🔴 و`null` تعني «لا أعرف» (استعلامٌ أقصرُ من ثلاثةِ أحرفٍ أو محرّكٌ
  /// بلا `trigram`) ⇒ المسارُ القديم. وهي **ليست** مجموعةً فارغة.
  Set<String>? Function(String q)? normNamesOf,
}) {
  final q = query.trim();
  if (q.isEmpty) return const [];

  // ── المسارُ السريع: فهرسُ القاعدة ثم فهرسُ أسماءِ الخريطة ─────────────
  if (!phoneMode && normNamesOf != null) {
    final names = normNamesOf(q);
    if (names != null) {
      final byName = nameIndexOf(patientMap);
      final cand = <PatientAgg>[
        for (final n in names) ...?byName[n],
      ];
      if (cand.length >= kLandingLimit) {
        return [
          for (final p in _sortedByFuzzy(q, cand).take(kLandingLimit))
            LandingResult(
                p, p.clinic.isNotEmpty ? p.clinic : (p.firstClinic ?? '')),
        ];
      }
      // أقلُّ من حدِّ العرض ⇒ الذيلُ قد يظهر، فلا يُقصَّر المسح.
    }
  }

  List<PatientAgg> pts;
  if (phoneMode) {
    final digits = q.replaceAll(RegExp(r'[^0-9]'), '');
    if (digits.isEmpty) return const [];
    pts = [
      for (final p in patientMap.values)
        if (() {
          // م271/د-10ب — من المجمِّع لا من نسخِ الصفوف.
          return p.allPhones.any((ph) =>
              ph.replaceAll(RegExp(r'[^0-9]'), '').contains(digits));
        }())
          p,
    ];
  } else {
    pts = _sortedByFuzzy(q, [
      for (final p in patientMap.values)
        if (fuzzyMatch(q, p.name)) p,
    ]);
  }
  return [
    // م35 — عيادة التجميعة نفسها (الهوية المركبة)، لا أول قيد.
    for (final p in pts.take(15))
      LandingResult(
          p,
          p.clinic.isNotEmpty ? p.clinic : (p.firstClinic ?? '')),
  ];
}

// ── مرضى العيادة ────────────────────────────────────────────────────────────

class ClinicPatientRow {
  const ClinicPatientRow({
    required this.agg,
    required this.hasDebt,
    required this.hasPros,
    required this.hasReport,
    required this.phones,
    this.archived = false,
  });

  final PatientAgg agg;
  final bool hasDebt;
  final bool hasPros;
  final bool hasReport;
  final String phones;

  /// م75 — مؤرشف: يُخفى من القائمة والبحث افتراضياً، ويظهر بشارة رمادية
  /// عند تفعيل «إظهار المؤرشفين».
  final bool archived;
}

bool _entryHasReport(JMap e) {
  final rep = e['report'];
  if (rep is List) return rep.isNotEmpty;
  if (rep is Map) {
    final entries = rep['entries'];
    return entries is List && entries.isNotEmpty;
  }
  return false;
}

/// patients (ClinicPatients) — حرفياً: مرضى لهم قيد في العيادة، شارات
/// الدين النشط/التركيبات/التقرير، وفهرس هواتف من الجداول الثلاثة.
List<ClinicPatientRow> clinicPatients(
  String clinicName, {
  required Map<String, PatientAgg> patientMap,
  required List<JMap> records,
  required List<JMap> prosthetics,
  required List<JMap> debts,
  // م75 — مفاتيح المرضى المؤرشفين (اسم|عيادة). كل صف يُوسم بحالته؛
  // الترشيح النهائي (إخفاء/إظهار) في filterClinicPatients كي يبقى بناء
  // القائمة واحداً والقرار في مكان واحد.
  Set<String> archivedKeys = const {},
}) {
  // م-عزل الهوية — الفهرس بمفتاح **اسم|هوية** (لا الاسم وحده): صفوف كل
  // هوية هاتفية تُجمَّع منفصلة، فلا يتسرّب هاتفُ سميٍّ إلى بحث/عرض سميّه.
  // (بقاء البناء عابراً للعيادات كالأصل — الترشيح بالعيادة في العرض.)
  // م181 — الهوية بالحلّال الموروث (دفعة/دين بلا هاتف تتبع أصلها).
  final idIdx = IdentityIndex(records, prosthetics, debts);
  final phoneIdx = <String, String>{};
  final phoneIdxByName = <String, String>{};
  for (final r in [...records, ...prosthetics, ...debts]) {
    final name = '${r['name'] ?? ''}';
    if (name.isEmpty) continue;
    final ph = ('${r['phone'] ?? ''} ${r['phone2'] ?? ''}')
        .replaceAll(RegExp(r'[^0-9 ]'), '')
        .trim();
    if (ph.isEmpty) continue;
    final k = '$name|${identityOfRow(r, idIdx)}';
    phoneIdx[k] = ('${phoneIdx[k] ?? ''} $ph').trim();
    // اتحادُ هواتف الاسم — للهوية الموحّدة (غير المنقسمة) التي تضم كل صفوفه.
    phoneIdxByName[name] = ('${phoneIdxByName[name] ?? ''} $ph').trim();
  }

  return [
    // م35 — التجميعات صارت (اسم|عيادة): مرضى هذه العيادة هم تجميعاتها
    // فقط، وشارة الدين من ديون العيادة نفسها لا من عيادة أخرى.
    for (final p in patientMap.values)
      if (p.clinic == clinicName)
        ClinicPatientRow(
          agg: p,
          // م90 — دين السميّ لا يشعل شارة سميّه: الدين يُنسب لهويته.
          hasDebt: debts.any((d) =>
              d['name'] == p.name &&
              '${d['clinic'] ?? ''}' == clinicName &&
              d['status'] != 'paid' &&
              rowMatchesIdentity(d, p.identity, idIdx)),
          // م271/د-10ب — مجمِّعاتٌ تُحسب أثناء البناء، مكافئةٌ حرفياً:
          // `_s == 'p'` هو `isPros` نفسُه، و`_t == 'p'` جزءٌ منه.
          hasPros: p.anyPros,
          hasReport: p.anyReport,
          // م90 — هوية منقسمة: هاتفها وحده (من فهرس اسم|هوية)؛ الموحّدة:
          // اتحاد هواتف الاسم (لها هاتف مميّز واحد على الأكثر بحكم عدم
          // الانقسام، فالاتحاد هو ذلك الهاتف).
          phones: p.identity.isEmpty
              ? phoneIdxByName[p.name] ?? ''
              : (phoneIdx['${p.name}|${p.identity}'] ?? p.phone),
          // م189 — حالةُ الأرشفة **بالهوية**: كانت بمفتاح «اسم|عيادة» وحده
          // فكان السميّان مؤرشفَين معاً حتماً (بلاغ المالك).
          archived: aggArchived(archivedKeys, p),
        ),
  ];
}

/// م189 — هل هذه **الهوية** مؤرشفة؟
///
/// قراءة متدرجة مقصودة:
///  1) مفتاح الهوية «اسم|عيادة|هاتف» — العزل الحقيقي بين السميَّين.
///  2) ثم مفتاح «اسم|عيادة» القديم — **لكن للمجموعة غير المنقسمة وحدها**:
///     فمرضى ما قبل م189 المؤرشفون (ومعظمهم بلا سميّ) لا تُفقد أرشفتهم،
///     وفي الوقت نفسه لا يعود المفتاح القديم يجمع السميَّين في مصيرٍ واحد.
bool aggArchived(Set<String> keys, PatientAgg p) {
  if (keys.contains(medicalScopedKey(p.name, p.clinic, p.phone))) return true;
  if (p.identity.isEmpty) {
    return keys.contains(clinicScopedKey(p.name, p.clinic));
  }
  return false;
}

/// أنماط الفرز — sortBy الأصل.
const clinicSortLabels = {
  'activity': 'الأحدث نشاطاً',
  'date': 'آخر زيارة',
  'name': 'الاسم',
  'amount': 'الإجمالي',
  'modified': 'آخر تعديل',
};

/// filteredPatients — حرفياً: البحث أولاً (هاتف بالأرقام أو اسم ضبابي
/// مرتب)، وإلا الفرز المختار (الافتراضي النشاط السريري ثم آخر زيارة).
List<ClinicPatientRow> filterClinicPatients(
  List<ClinicPatientRow> pts, {
  required String query,
  required bool phoneMode,
  required String sortBy,
  // م64 — فلتر «عليه دين/متبقٍ»: يقصر القائمة على المرضى ذوي دين مفتوح.
  bool debtOnly = false,
  // م75 — إظهار المؤرشفين: افتراضاً false فيُخفَون من القائمة والبحث معاً
  // (كما يُخفى المحذوف). تفعيله يُظهرهم ببشارة رمادية في الواجهة.
  bool showArchived = false,
}) {
  // الإخفاء أولاً وقبل أي بحث أو فرز: القرار في مكان واحد فلا يتسرّب
  // مؤرشف عبر مسار البحث بينما يُخفى في مسار الفرز.
  var out = showArchived
      ? [...pts]
      : [for (final p in pts) if (!p.archived) p];
  if (debtOnly) {
    out = [for (final p in out) if (p.hasDebt) p];
  }
  final q = query.trim();
  if (q.isNotEmpty) {
    if (phoneMode) {
      final digits = q.replaceAll(RegExp(r'[^0-9]'), '');
      if (digits.isEmpty) return const [];
      return [
        for (final p in out)
          if (p.phones.replaceAll(' ', '').contains(digits)) p,
      ];
    }
    final named = [
      for (final p in out)
        if (fuzzyMatch(q, p.agg.name)) p,
    ]..sort((a, b) => fuzzyScore(q, a.agg.name)
        .compareTo(fuzzyScore(q, b.agg.name)));
    return named;
  }
  // ══ م323 — كلُّ فرزٍ يفكُّ تعادلَه بالاسم ══
  //
  // `List.sort` في دارت **غيرُ مستقرّ**، فأيُّ فرزٍ بمفتاحٍ قابلٍ للتعادل
  // (المبلغُ · التاريخُ · زمنُ التعديل) كان يُعطي ترتيباً **يختلف بين
  // تشغيلين على نفسِ البيانات** — والمالكُ يقرأ هذه القائمة. والاسمُ فاكُّ
  // تعادلٍ حتميٌّ ومجانيّ.
  switch (sortBy) {
    case 'name':
      out.sort((a, b) => a.agg.name.compareTo(b.agg.name));
    case 'amount':
      out.sort((a, b) {
        final c = b.agg.total.compareTo(a.agg.total);
        return c != 0 ? c : a.agg.name.compareTo(b.agg.name);
      });
    case 'date':
      out.sort((a, b) {
        final c = b.agg.lastDate.compareTo(a.agg.lastDate);
        return c != 0 ? c : a.agg.name.compareTo(b.agg.name);
      });
    case 'modified':
      out.sort((a, b) {
        final c = b.agg.lastMod.compareTo(a.agg.lastMod);
        return c != 0 ? c : a.agg.name.compareTo(b.agg.name);
      });
    default: // activity
      // 🔴 **المقارِنُ المشترك** — نفسُه الذي يختار أسماءَ الصفحة في
      // [activityPageNames]. فلا يمكن أن يفترق الترتيبان بنيوياً.
      out.sort((a, b) => compareByActivity(
            keyA: a.agg.lastActivity,
            nameA: a.agg.name,
            keyB: b.agg.lastActivity,
            nameB: b.agg.name,
          ));
  }
  return out;
}

/// saveEditPatient — اكتساح تعديل بيانات المريض: الاسم الجديد (+ الهاتفان
/// إن مُرِّرا) على السجلات/التركيبات/الديون، والاسم + الهاتف الأول فقط
/// على المواعيد. يعيد عدد الصفوف المعدلة.
/// م35 (قرار مالك): [clinic] غير الفارغة تحصر الاكتساح بصفوف تلك العيادة
/// — مريض العيادة الأخرى بنفس الاسم لا يُمس؛ وتُهاجر مفاتيح الخطة
/// العلاجية والبطاقة الطبية المركبة (اسم|عيادة) معه.
/// م380 — نتيجةُ الاكتساح: كم صفّاً نُقل، وكم صفّاً **تُرك بحقٍّ** لأنّه
/// بلا هاتفٍ وسط انقسامِ سميَّين (مجهولُ الانتماء — لا نخمّن عليه).
/// * [touched] — العددُ التاريخيُّ كما كان: صفوفٌ **زائداً** وحدةَ ترحيلِ
///   خطةِ العلاج/البطاقة الطبية إن تغيّرت. يبقى كما هو فلا يُكسر مستدعٍ.
/// * [rows] — 🔴 **الصفوفُ وحدَها**. وهو ما يُعرض للمالك: رقمٌ يقرؤه ويثق
///   به يجب أن يعني ما يقوله — «3 صفاً» بينما نُقل صفّان كذبةٌ صغيرة.
/// * [skippedNoPhone] — صفوفٌ تُركت بحقٍّ (بلا هاتفٍ وسط انقسامِ سميَّين).
/// م387 — أُضيف [fileCodeMoved] و[fileCodeBlocked] لأنّ ترحيلَ صفِّ المريض
/// له **ثلاثُ نتائجَ** لا نتيجةٌ واحدة، ولكلٍّ منها ما يُقال للمستخدم:
///  • `moved: true`   — الرقمُ تبع الاسمَ الجديد (الحالةُ الطبيعية).
///  • `blocked: true`  — 🔴 الاسمُ الجديدُ له ملفٌّ ورقمٌ سلفاً ⇒ **لم يُدمج
///    شيءٌ ولم يُنقل رقم**، ويجب أن يُخبَر المستخدمُ لأنّ بطاقةَ الرقم
///    القديمِ ستتوقّف عن فتح شيء.
///  • كلاهما `false`   — لا رقمَ أصلاً، أو الاسمُ لم يتغيّر.
typedef CascadeResult = ({
  int touched,
  int rows,
  int skippedNoPhone,
  bool fileCodeMoved,
  bool fileCodeBlocked,
});

/// م380 — الغلافُ المتوافق: يعيد العددَ وحدَه كما كان، فلا يُكسر مستدعٍ.
int editPatientCascade(
  dynamic repos, {
  required String origName,
  required String newName,
  String phone = '',
  String phone2 = '',
  String clinic = '',
  String identity = '',
}) =>
    editPatientCascadeDetailed(
      repos,
      origName: origName,
      newName: newName,
      phone: phone,
      phone2: phone2,
      clinic: clinic,
      identity: identity,
    ).touched;

/// م380 — الاكتساحُ بنتيجةٍ مفصّلة (انظر [CascadeResult]).
CascadeResult editPatientCascadeDetailed(
  dynamic repos, {
  required String origName,
  required String newName,
  String phone = '',
  String phone2 = '',
  String clinic = '',
  // م-عزل الهوية — [identity] (p:هاتف / none) تحصر الاكتساح بصفوف تلك
  // الهوية وحدها: تعديلُ بيانات سميٍّ لا يمسّ صفوف سميّه (الاسم/الهاتف).
  // فارغةٌ = السلوك القائم (كل صفوف الاسم في العيادة — م35).
  String identity = '',
}) {
  final nm = newName.trim();
  if (nm.isEmpty) {
    return (
      touched: 0,
      rows: 0,
      skippedNoPhone: 0,
      fileCodeMoved: false,
      fileCodeBlocked: false,
    );
  }
  final cl = clinic.trim();
  final allRecs = repos.records.getAll() as List<JMap>;
  final allPros = repos.prosthetics.getAll() as List<JMap>;
  final allDebts = repos.debts.getAll() as List<JMap>;
  // م181 — نطاق الهوية بالحلّال الموروث: دفعات ما قبل م181 بلا هاتفٍ
  // تتبع دينَها فتُكتسح مع صاحبها لا مع «بلا رقم».
  final idx = IdentityIndex(allRecs, allPros, allDebts);
  // 🔴 والتشذيبُ مع التطبيع: `normAr` تطوي الهمزةَ والتاءَ المربوطة لكنّها
  //   **لا تشذّب المسافات** — ومسافةٌ طرفيةٌ واحدةٌ كانت تكفي لتيتيم الصفّ.
  String nameKey(Object? v) => normAr('${v ?? ''}'.trim()).trim();
  final origNorm = nameKey(origName);
  bool inScope(JMap r) =>
      // 🔴 م380/أ — **تطبيعٌ عربيٌّ لا مقارنةٌ حرفية.** كان `==` خامّاً بينما
      //   القراءةُ تطبّع (`arNormSql`/`normAr`) ⇒ صفوفٌ **تراها** القراءةُ
      //   ولا **يمسّها** المسح: مسافةٌ طرفيةٌ أو «أ» مقابل «ا» تكفي لتيتيم
      //   الصفِّ عند إعادة التسمية.
      // 🔴 والمطابقةُ تقبل الحقلَ **أو** العمود: الأشعّةُ لا تحمل اسمَ
      //   المريض في `name` إطلاقاً، فالبحثُ به وحدَه كان يُسقطها كلَّها.
      (nameKey(r['name']) == origNorm ||
          nameKey(r['patient_name']) == origNorm) &&
      (cl.isEmpty || '${r['clinic'] ?? ''}'.trim() == cl) &&
      // 🔴 م380 — **فلترُ الهويّة يبقى صارماً كما هو، عن قصد.**
      //
      //   جرّبتُ توسيعَه ليضمّ الصفوفَ **بلا هاتف** حين يكون للملفّ هاتف —
      //   ثمّ أسقط القياسُ الحجّةَ: `_identityNow()` لا تُعيد هويّةً إلا حين
      //   يحمل المريضُ **هاتفَين مختلفَين** (`distinctIdentityPhones` تستبعد
      //   الفارغ ⇒ هاتفٌ واحدٌ + صفوفٌ بلا هاتف = هويّةٌ فارغةٌ = الكلُّ في
      //   النطاق أصلاً). فالحالةُ الوحيدةُ التي يعمل فيها الفلترُ هي
      //   **انقسامٌ حقيقيٌّ بين سميَّين** — وفيها صفٌّ بلا هاتفٍ **مجهولُ
      //   الانتماء بحقّ**، وضمُّه لأحدهما تخمينٌ يخلط بيانات مريضَين.
      //
      //   وذلك أخطرُ من تركه: م181 بُني بعد حادثةٍ حقيقيةٍ من هذا النوع.
      //   فالقاعدةُ هنا **لا نخمّن على بياناتِ مريض** — بل نُبلغ (انظر
      //   `skippedNoPhone` أدناه).
      rowMatchesIdentity(r, identity, idx);

  /// 🔴 م380 — صفوفٌ **بلا هاتف** تحت الاسم والعيادة نفسِهما تركها فلترُ
  /// الهويّة. لا نضمّها (تخمينٌ على بيانات مريض) **ولا نُخفيها**: تُعدّ
  /// وتُبلَّغ، فيقرّر المالكُ بنفسه.
  var skippedNoPhone = 0;
  var rowsTouched = 0;
  bool ambiguousNoPhone(JMap r) =>
      identity.isNotEmpty &&
      identity != 'none' &&
      nameKey(r['name']) == origNorm &&
      (cl.isEmpty || '${r['clinic'] ?? ''}'.trim() == cl) &&
      idx.phoneOf(r).isEmpty;

  var touched = 0;
  /// [patientNameKey] — 🔴 **معنى الحقل يختلف بالجدول.** في `records` و
  /// `prosthetics` و`debts` و`appointments` و`queue` الحقلُ `name` هو اسمُ
  /// المريض. أمّا في `xrays` فـ`name` **عنوانُ الصورة** («أ»، «ب») واسمُ
  /// المريض يسكن العمودَ `patient_name` وحدَه — وكتابةُ الاسم في `name`
  /// هناك تدهس عنوانَ الصورة (أسقط ذلك `m355_xray_rows_source` فعلاً).
  void sweep(List<JMap> rows, void Function(JMap) save,
      {bool withPhone2 = true,
      bool withPid = true,
      bool patientNameKey = true}) {
    for (final r in rows) {
      if (!inScope(r)) {
        if (ambiguousNoPhone(r)) skippedNoPhone++;
        continue;
      }
      {
        // م181 — إعادة سكّ معرّف المريض مع كل اكتساح: الهوية المسكوكة
        // تلاحق الاسم/الهاتف الجديدين (هاتف النموذج وإلا هاتف الصف) —
        // فلا يبقى معرّفٌ قديم يشدّ الصف لهوية ما قبل التعديل.
        final effPhone =
            phone.isNotEmpty ? phone : '${r['phone'] ?? ''}';
        final pid = patientKeyFor(name: nm, phone: effPhone);
        final changes = <String, Object?>{
          // 🔴 م380 — **العمودُ صراحةً**: هو ما تستعلم به شاشاتُ المريض
          //   (`WHERE patient_name = ?`)، و`base_repository` يملؤه مرّةً
          //   واحدةً فقط فلا يتبع إعادةَ التسمية. وبلا هذا السطر تبقى
          //   التسميةُ «نصفَ إعادة»: الخزينةُ ترى الجديدَ والسجلاتُ القديم.
          'patient_name': nm,
          if (patientNameKey) 'name': nm,
          if (phone.isNotEmpty) 'phone': phone,
          if (withPhone2 && phone2.isNotEmpty) 'phone2': phone2,
          if (withPid && pid != null) 'patient_id': pid,
        };
        save({
          ...r,
          ...changes,
          // م65 — قيود سجل التعديلات على كل صف مكتسَح (توأم
          // _patEditChanges في PatientProfile.vue): الاسم/الهاتفان.
          '_audit': appendAudit(r, changes),
        });
        touched++;
        rowsTouched++;
      }
    }
  }

  sweep(allRecs, (r) => repos.records.upsertLocal(r));
  sweep(allPros, (r) => repos.prosthetics.upsertLocal(r));
  sweep(allDebts, (r) => repos.debts.upsertLocal(r));
  sweep(repos.appointments.getAll() as List<JMap>,
      (r) => repos.appointments.upsertLocal(r),
      withPhone2: false);
  // 🔴 م380/ج — **الأشعّةُ والحجزُ بالدور كانا خارجَ المسح تماماً.**
  //
  //   طلبُ المالك حرفياً: «يبقى نفس الملفّ بس يتغير الاسم بكل مكان
  //   (السجلات · الديون · الحجز · الأشعة · خطة العلاج)». والأربعةُ الأولى
  //   كانت تُمسح؛ **والأشعّةُ والدورُ لم يُمسحا قطُّ منذ كُتب هذا الكود** —
  //   فكلُّ مريضٍ أُعيدت تسميتُه سابقاً فقد رابطَ أشعّته وحجزِه بصمت.
  //   (وخطةُ العلاج والبطاقةُ الطبيةُ تُهاجران أدناه عبر مفاتيح النطاق.)
  //
  //   ولا هاتفَ ثانياً فيهما (`withPhone2: false`) كالمواعيد: عمودُهما
  //   `phone` واحدٌ لا اثنان.
  sweep(repos.xrays.getAll() as List<JMap>,
      (r) => repos.xrays.upsertLocal(r),
      withPhone2: false,
      patientNameKey: false); // `name` هنا عنوانُ الصورة لا اسمُ المريض
  sweep(repos.queue.getAll() as List<JMap>,
      (r) => repos.queue.upsertLocal(r),
      withPhone2: false);

  // ترحيل الخطة العلاجية والبطاقة الطبية مع تغيير الاسم — بمفاتيح النطاق
  // المركب (اسم|عيادة) مع القراءة المتدرجة للإرث القديم بالاسم.
  if (nm != origName) {
    final cfgV = repos.settings.get('app.config');
    var cfg = cfgV is Map
        ? Map<String, Object?>.from(cfgV)
        : <String, Object?>{};
    // هل ما زال الاسم القديم مستعملاً في عيادة أخرى؟ (يقرر مصير الإرث)
    final othersStillUse = cl.isNotEmpty &&
        [
          ...repos.records.getAll() as List<JMap>,
          ...repos.prosthetics.getAll() as List<JMap>,
          ...repos.debts.getAll() as List<JMap>,
        ].any((r) =>
            r['name'] == origName &&
            '${r['clinic'] ?? ''}'.trim() != cl);
    var changed = false;
    for (final key in const ['treatmentPlans', 'patientMedical']) {
      final before = cfg[key];
      final after = clinicScopedRename(before, origName, nm, cl,
          othersStillUseLegacy: othersStillUse);
      if (before is! Map || !_sameKeys(before, after)) {
        cfg[key] = after;
        changed = true;
        // v28 — إعادة التسمية تزيل المفتاح القديم: شاهد صريح حتى لا يعود
        // بالدمج من نسخة الجهاز الآخر، مع رفع أي شاهد عن المفتاح الجديد.
        if (before is Map) {
          for (final k in before.keys) {
            if (!after.containsKey(k)) {
              cfg = markMapKeyDeleted(cfg, key, '$k');
            }
          }
        }
        for (final k in after.keys) {
          cfg = clearMapKeyTomb(cfg, key, k);
        }
      }
    }
    if (changed) {
      repos.settings.set('app.config', cfg);
      touched++;
    }
    // v29 — صفوف مراحل الخطة تُنقل إلى المفتاح الجديد (نفس المعرّفات)
    // وتُختم القديمة بشواهد قبور — فالحذف والنقل حتميان على كل الأجهزة.
    // م97 — بهاتف صف المريض (القديم وإلا الجديد): مفتاح الهوية ومفتاح
    // العيادة كلاهما إلى هوية الاسم الجديد (المريض يحتفظ بهاتفه).
    // م-عزل الهوية — هاتف الهوية المفتوحة أولاً (p:هاتف) ثم الهاتف الجديد
    // المُدخَل ثم صف المرضى — فيُنقل مفتاح خطة السميّ الصحيح لا الآخر.
    final rowPhone = () {
      if (identity.startsWith('p:')) return identity.substring(2);
      if (phone.trim().isNotEmpty) return phone.trim();
      final p =
          '${repos.patients.getById(origName)?['phone'] ?? repos.patients.getById(nm)?['phone'] ?? ''}';
      return p == 'null' ? '' : p;
    }();
    TreatmentPlanStore(repos.settings).moveTo(origName, nm, cl,
        phone: rowPhone);
  }
  // ══════════════════════════════════════════════════════════════════════
  //  م387 — 🔴 **ترحيلُ صفِّ المريضِ نفسِه — ومعه رقمُ ملفِّه**
  // ══════════════════════════════════════════════════════════════════════
  //
  //  ## العطبُ المقيسُ الذي يُصلحه هذا
  //
  //  كان هذا المسارُ يُحدّث **الجداولَ الأبناءَ وحدَها** (السجلات · التركيبات
  //  · الديون · المواعيد · الأشعة · الدور) **ولا يلمس جدولَ المرضى إطلاقاً**.
  //  فبعد تصحيحِ اسمٍ كانت النتيجةُ المقيسةُ بتجربةٍ حقيقية:
  //
  //    قبل:  id=زينب · name=زينب · code=102AB
  //    بعد:  id=زينب · name=زينب · code=102AB   ← لم يتغيّر شيء
  //
  //  والقائمةُ تُبنى من صفوف الأبناء فتُظهر الاسمَ الجديد — **وصفُّ المرضى
  //  الذي يحمل الرقمَ باقٍ على الاسم القديم**. ⇒ تُفتح الملفَّ بالاسم الجديد
  //  فلا ترى رقماً، وتبحث بالرقم فيفتح اسماً لم يبقَ له سجلّ. أي أنّ
  //  **بطاقةَ المريض المطبوعةَ تصير ورقةً لا تفتح شيئاً** — وهو مطلبُ المالك
  //  الصريح: «عند إعادة تسمية مريضٍ يبقى الكودُ الخاصُّ فيه باسمه الجديد».
  //
  //  ## ولماذا لا يُدمج عند التصادم — قرارٌ صريح
  //
  //  إن كان الاسمُ الجديدُ له صفُّ مرضى **وله رقمٌ خاصٌّ به**، فالنقلُ يعني
  //  اختيارَ أحدِ الرقمَين وإهدارَ الآخر — أي **دمجَ ملفَّين ضمناً**. وقرارُ
  //  المالك: «دون دمجٍ تلقائيٍّ للملفّات». ⇒ يُمتنع، ويُرفع علمُ
  //  [CascadeResult.fileCodeBlocked] ليُخبر المستخدمَ صريحاً.
  //
  //  🔴 **ولا حذفَ صلباً**: الصفُّ القديمُ يُختم بشاهدِ قبرٍ عبر `delete`
  //  (`_deleted = 1` مع طابعٍ جديد) فينتشر الحذفُ على كلِّ الأجهزة. وحذفٌ
  //  صلبٌ هنا كان سيُعيد الصفَّ من أوّل مزامنةٍ من جهازٍ آخر.
  var fileCodeMoved = false;
  var fileCodeBlocked = false;
  if (nm != origName) {
    try {
      final oldRow = repos.patients.getById(origName) as JMap?;
      if (oldRow != null) {
        final oldCode = '${oldRow['file_code'] ?? ''}'.trim();
        final target = repos.patients.getById(nm) as JMap?;
        final targetCode = '${target?['file_code'] ?? ''}'.trim();

        if (target != null && targetCode.isNotEmpty && oldCode.isNotEmpty) {
          // 🔴 رقمان مختلفان ⇒ امتناعٌ تامّ: لا نقلَ ولا شاهدَ قبر.
          //  فالصفّان يبقيان كما هما، ولا يُهدر رقمٌ بلا علمِ المالك.
          fileCodeBlocked = true;
        } else {
          // الحالةُ الطبيعية: يُنقل ما يحمله الصفُّ القديمُ إلى الاسم الجديد.
          //
          //  والأعمدةُ المنقولةُ **بياناتُ مريضٍ أصليةٌ لا تُشتقّ من غيرها**:
          //  الرقمُ والهاتفُ والملاحظاتُ وآخرُ زيارة. ولا يُنقل `id` ولا
          //  `_hlc` ولا `server_seq` — تلك ملكُ الصفِّ الجديد.
          final moved = <String, Object?>{'id': nm, 'name': nm};
          if (oldCode.isNotEmpty && targetCode.isEmpty) {
            moved['file_code'] = oldCode;
          }
          for (final k in const ['phone', 'phone2', 'notes', 'last_visit']) {
            final v = oldRow[k];
            // لا يُدهس حقلٌ مملوءٌ في الصفِّ الجديد بفارغٍ من القديم.
            final has = '${target?[k] ?? ''}'.trim().isNotEmpty;
            if (v != null && '$v'.trim().isNotEmpty && !has) moved[k] = v;
          }
          // والهاتفُ المُدخَلُ في الحوار يسبق القديمَ (المستخدمُ صحّحه الآن).
          if (phone.trim().isNotEmpty) moved['phone'] = phone.trim();
          if (phone2.trim().isNotEmpty) moved['phone2'] = phone2.trim();

          repos.patients.upsertLocal(moved);
          fileCodeMoved = oldCode.isNotEmpty && targetCode.isEmpty;

          // شاهدُ قبرٍ للصفِّ القديم — فقد انتقل كلُّ ما فيه.
          repos.patients.delete(origName);
        }
      }
    } catch (_) {
      // ترحيلُ صفِّ المرضى **لا يُسقط إعادةَ التسمية كلَّها**: الأبناءُ
      // نُقلوا سلفاً وهم الأهمّ (المالُ والسجلات). وفشلُ هذا الجزء يعني
      // «الرقمُ لم ينتقل» لا «التسميةُ فشلت» — والعلمُ يبقى false فيُخبر
      // المستخدمَ بالحقيقة.
    }
  }

  return (
    touched: touched,
    rows: rowsTouched,
    skippedNoPhone: skippedNoPhone,
    fileCodeMoved: fileCodeMoved,
    fileCodeBlocked: fileCodeBlocked,
  );
}

bool _sameKeys(Map a, Map b) =>
    a.length == b.length && a.keys.every(b.containsKey);

// ── م10-ج: ملف المريض ──────────────────────────────────────────────────────

/// patientForClinic — تجميعة مريض معزولة بعيادة (نفس رياضيات الخريطة
/// العالمية على صفوف مرشّحة). عيادة فارغة = عالمي.
/// م-عزل الهوية — [identity] غير الفارغة (p:هاتف / none) تحصر الصفوف
/// المجمَّعة بتلك الهوية عبر [rowMatchesIdentity]، فترويسة الملف (الإجمالي/
/// المدفوع/الديون/الزيارات) تطابق **الصفوف المرشحة بالهوية** نفسها ولا
/// تخلط سميّاً بسميّه (هذا سبب لقطة المالك 0/0/0). فارغةٌ = السلوك القائم.
/// م181 — إصلاحان جذريان:
/// • الترشيح بالحلّال الموروث ([IdentityIndex] على القوائم الكاملة) —
///   فدفعةُ ما قبل م181 بلا هاتفٍ تتبع دينَها لا هويةَ «بلا رقم».
/// • البناء بلا انقسام (splitSameName:false): الصفوف مرشّحة سلفاً،
///   والانقسام الداخلي كان يشظّي الخريطة بمفاتيح `اسم||هوية` فيعود بحثُ
///   الاسم المجرد null ⇒ ترويسة 0/0/0 رغم سجلات ظاهرة (لقطة المالك).
PatientAgg? patientForClinic(
  String name,
  String clinic, {
  required List<JMap> records,
  required List<JMap> prosthetics,
  required List<JMap> debts,
  String identity = '',
}) {
  final nm = name.trim();
  if (nm.isEmpty) return null;
  final idx = IdentityIndex(records, prosthetics, debts);
  bool inClinic(JMap r) => clinic.isEmpty || r['clinic'] == clinic;
  bool mine(JMap r) =>
      '${r['name'] ?? ''}'.trim() == nm &&
      inClinic(r) &&
      rowMatchesIdentity(r, identity, idx);
  // م35 — الصفوف مرشّحة سلفاً: تجميع عالمي بالاسم يعيد تجميعة واحدة
  // صحيحة سواء فُتح الملف بعيادة أم بلا عيادة.
  return buildPatientMap(
    [for (final r in records) if (mine(r)) r],
    [for (final p in prosthetics) if (mine(p)) p],
    [for (final d in debts) if (mine(d)) d],
    groupByClinic: false,
    splitSameName: false,
  )[nm];
}

class TreatmentCardRec {
  const TreatmentCardRec({
    required this.id,
    required this.date,
    required this.amount,
    required this.paid,
    this.debt,
    this.isPros = false,
    this.labValue = 0,
    this.doctorShare = 0,
    this.clinicShare = 0,
  });

  final String id;
  final String date;
  final num amount;
  final num paid;
  final JMap? debt;
  final bool isPros;
  final num labValue;
  final num doctorShare;
  final num clinicShare;
}

class TreatmentCardGroup {
  TreatmentCardGroup(this.service, {required this.isPros});

  final String service;
  final bool isPros;
  final List<TreatmentCardRec> records = [];
  num paidTotal = 0;
  num grossTotal = 0;
  int colorIdx = 0;
}

/// treatmentCards — حرفياً: التركيبات مجموعة «تركيبات» بمدفوع دينها إن
/// وُجد (والدين غير المسدد بلا دين مرتبط = 0 للمدفوع)، والسجلات العادية
/// بخدمتها (أصل الدين بمدفوع دينه)، مرتبة تنازلياً بالمدفوع.
List<TreatmentCardGroup> treatmentCards({
  required PatientAgg patient,
  required String patientName,
  required String clinic,
  required List<JMap> prosthetics,
  required List<JMap> debts,
  // م-عزل الهوية — تحصر التركيبات والديون المرشّحة بهوية المريض المفتوح
  // (p:هاتف / none) فلا تظهر بطاقات معالجات سميّه. فارغة = السلوك القائم.
  // (سجلات المجموعات تأتي من patient.entries المرشّحة سلفاً بالهوية.)
  String identity = '',
  // م181 — حلّال الهوية الموروث من المنادي (الملف يبنيه من قوائمه الخام
  // الثلاث) — فيتبع دينٌ بلا هاتفٍ سجلَّه لا هويةَ «بلا رقم».
  IdentityIndex? idx,
}) {
  bool scoped(JMap r) =>
      r['name'] == patientName &&
      (clinic.isEmpty || r['clinic'] == clinic) &&
      rowMatchesIdentity(r, identity, idx);
  final pros = [for (final p in prosthetics) if (scoped(p)) p];
  final myDebts = [for (final d in debts) if (scoped(d)) d];
  final groups = <String, TreatmentCardGroup>{};

  for (final p in pros) {
    final g = groups['تركيبات'] ??=
        TreatmentCardGroup('تركيبات', isPros: true);
    final total = jsNumOr0(p['total']);
    JMap? debt;
    for (final d in myDebts) {
      if (d['prostheticId'] == p['id']) {
        debt = d;
        break;
      }
    }
    final paid = debt != null
        ? jsNumOr0(debt['paidAmount'])
        : (jsTruthy(p['isDebt']) ? 0 : total);
    g.records.add(TreatmentCardRec(
      id: '${p['id']}',
      date: '${p['date'] ?? ''}',
      amount: total,
      paid: paid,
      debt: debt,
      isPros: true,
      labValue: jsNumOr0(p['labValue']),
      doctorShare: jsNumOr0(p['doctorShare']),
      clinicShare: jsNumOr0(p['clinicShare']),
    ));
    g.paidTotal += paid;
    g.grossTotal += total;
  }

  for (final r in patient.entries) {
    if (r['_s'] == 'p' || r['_t'] == 'p') continue;
    if (jsTruthy(r['isDebtPayment'])) continue;
    final svc = jsTruthy(r['service']) ? '${r['service']}' : 'أخرى';
    if (svc == 'تركيبات') continue;
    final g = groups[svc] ??= TreatmentCardGroup(svc, isPros: false);
    final amount = jsNumOr0(jsOr(r['amount'], r['total']));
    if (jsTruthy(r['isDebt'])) {
      JMap? debt;
      for (final d in myDebts) {
        if (d['recordId'] == r['id']) {
          debt = d;
          break;
        }
      }
      final paid = debt != null ? jsNumOr0(debt['paidAmount']) : amount;
      g.records.add(TreatmentCardRec(
          id: '${r['id']}',
          date: '${r['date'] ?? ''}',
          amount: amount,
          paid: paid,
          debt: debt));
      g.paidTotal += paid;
      g.grossTotal += amount;
    } else {
      g.records.add(TreatmentCardRec(
          id: '${r['id']}',
          date: '${r['date'] ?? ''}',
          amount: amount,
          paid: amount));
      g.paidTotal += amount;
      g.grossTotal += amount;
    }
  }

  final out = [
    for (final g in groups.values)
      if (g.grossTotal > 0) g,
  ]..sort((a, b) => b.paidTotal.compareTo(a.paidTotal));
  for (var i = 0; i < out.length; i++) {
    out[i].colorIdx = i % 6;
  }
  return out;
}
