/// ============================================================================
///  م389/ب — **دمجُ ملفَّين بقرار المالك، وفكُّه** (المرحلة ٣)
/// ============================================================================
///
///  مطلبُ المالك بحرفه:
///  «لو بدي ادمج ملفين بملف واحد خيار إضافي واختار رقم ملف واحد منهم **انا
///  بختاره**» — ثمّ: «أكمل المرحلة 3».
///
///  ## الحقيقةُ البنيويّةُ التي يقوم عليها كلُّ هذا الملفّ
///
///  🔴 **هويّةُ المريض في هذه القاعدة هي اسمُه** (`patientKeyFor`)، وكلُّ
///  الجداول الأبناء ترتبط به بعمودٍ نصّيٍّ `patient_name` — **بصفرِ مفاتيحَ
///  أجنبيّة** إلى `patients.id`. ⇒ «دمجُ ملفَّين» في هذه البنية **ليس إلا
///  إعادةَ تسميةٍ إلى اسمٍ موجودٍ سلفاً**.
///
///  ولذلك لا يُكتب هنا مسلكُ اكتساحٍ ثانٍ: يُعاد استعمالُ
///  [editPatientCascadeDetailed] — المسلكُ المقيسُ المُختبَرُ الذي يمسح
///  السجلاتِ والتركيباتِ والديونَ والمواعيدَ والأشعّةَ والدورَ وصفَّ المريض.
///  وكتابةُ مسلكٍ ثانٍ كانت ستنسى جدولاً كما نُسيت الأشعّةُ والدورُ سنينَ
///  حتى أمسكهما م380/ج.
///
///  ## 🔴 وما يجب إصلاحُه **بعد** الاكتساح — وإلا ضاعت بياناتُ الباقي
///
///  الاكتساحُ يُعيد تسميةَ مفاتيحِ البطاقة الطبية والخطة العلاجية بـ
///  `clinicScopedRename`، وهي تكتب `out[newScoped] = out.remove(k)` —
///  أي **تدهس مفتاحَ الملفِّ الباقي بمفتاح الذاهب**. وهو صحيحٌ لإعادة
///  تسميةٍ (لا وجودَ للاسمِ الجديد) و**خطأٌ قاتلٌ في الدمج**: البطاقةُ
///  الطبيةُ للملفِّ الذي اخترتَ إبقاءه تُمحى.
///
///  ⇒ تُلتقط شرائحُ الملفَّين **قبل** الاكتساح، ثمّ تُصلَّح بعده بقاعدةٍ
///  واحدة: **الباقي يفوز**، وشريحةُ الذاهبِ تُنقل فقط حيث لا شيءَ للباقي.
///  ولا شيءَ يُمحى بلا رجعة — كلُّ ما أُزيح محفوظٌ في سجلِّ الدمج.
///
///  ## سجلُّ الدمجِ — ولماذا **محليٌّ غيرُ متزامن**
///
///  `merge_log` جدولٌ جديدٌ في [schemaSql] وليس في [syncEntities]. ثلاثةُ
///  أسبابٍ مقيسة:
///   ① **صفرُ تغييرٍ على الخادم** — ولا إذنَ لتغييره في هذا الأمر.
///   ② **صفرُ استهلاكٍ للمساحة**: حسابُ المالك على 864.8 كيلوبايت من 1.0
///      ميغابايت (86٪ مقيسٌ 2026-09-06)، ولقطاتُ الدمج تُثقله.
///   ③ نتيجةُ الدمجِ نفسُها **تتزامن طبيعياً** (صفوفٌ أُعيدت تسميتُها) ⇒
///      كلُّ الأجهزة ترى الملفَّ المدموجَ فوراً.
///
///  ⚠️ **وحدُّ ذلك مصرَّحٌ به**: فكُّ الدمج يعمل **من الجهاز الذي دمج**.
///  ولو دُمج على الهاتفِ لا يظهر خيارُ الفكِّ على الكمبيوتر. وهذا قيدُ
///  أمانٍ لا نقصُ ميزة: البديلُ كان يمسّ الخادمَ أو مساحةَ المالك.
///
///  ## 🔴 ولا قرشَ يتغيّر — وهذا **مقيسٌ لا مُدَّعى**
///
///  الدمجُ **يُعيد تسميةَ** صفوفٍ ولا يمسّ حقلَ مبلغٍ واحد: لا `amount` ولا
///  `paid` ولا `total_amount` ولا `remaining`. وشاهدُ تكافؤٍ على عيّنةٍ من
///  ستّة آلافِ صفٍّ يقارن المجاميعَ **قبل الدمج وبعده وبعد فكِّه** حرفياً.
library;

import 'dart:convert';

import '../../core/utils/ar_normalize.dart' show normAr;
import '../../data/repositories/patients_repository.dart' show patientKeyFor;
import '../../data/license/clinic_access.dart' show SubscriptionReadOnlyException;
import 'clinic_scope.dart' show JMap;
import 'patients_logic.dart' show editPatientCascadeDetailed;

/// الجداولُ التي ترتبط بالمريض باسمه — **مقيسةٌ من `schema_sql.dart`**.
///
/// 🔴 و`xrays` مستثناةٌ من كتابة `name` عمداً: هناك `name` **عنوانُ الصورة**
/// («أ»، «ب») واسمُ المريض في `patient_name` وحدَه. وكتابةُ الاسم في `name`
/// تدهس عنوانَ الصورة — أسقط ذلك `m355_xray_rows_source` فعلاً.
const List<({String entity, bool nameIsPatient})> kPatientLinkedTables = [
  (entity: 'records', nameIsPatient: true),
  (entity: 'prosthetics', nameIsPatient: true),
  (entity: 'debts', nameIsPatient: true),
  (entity: 'appointments', nameIsPatient: true),
  (entity: 'xrays', nameIsPatient: false),
  (entity: 'queue', nameIsPatient: true),
];

dynamic _repoOf(dynamic repos, String entity) {
  switch (entity) {
    case 'records':
      return repos.records;
    case 'prosthetics':
      return repos.prosthetics;
    case 'debts':
      return repos.debts;
    case 'appointments':
      return repos.appointments;
    case 'xrays':
      return repos.xrays;
    case 'queue':
      return repos.queue;
  }
  throw ArgumentError('جدولٌ غيرُ معروف: $entity');
}

String _nameKey(Object? v) => normAr('${v ?? ''}'.trim()).trim();

/// هل هذا الصفُّ يخصّ [name]؟ — بنفس تطبيعِ الاكتساح لا بمقارنةٍ حرفية.
///
/// 🔴 والمطابقةُ تقبل الحقلَ **أو** العمود: الأشعّةُ لا تحمل الاسمَ في
/// `name` إطلاقاً، فالبحثُ به وحدَه كان يُسقطها كلَّها (م380/ج).
bool _rowIsFor(JMap r, String key) =>
    _nameKey(r['name']) == key || _nameKey(r['patient_name']) == key;

/// مطابقةٌ **حرفيّةٌ** (تشذيبٌ فقط، بلا طيِّ الحروف).
bool _rowIsExactly(JMap r, String name) {
  final n = name.trim();
  return '${r['name'] ?? ''}'.trim() == n ||
      '${r['patient_name'] ?? ''}'.trim() == n;
}

/// 🔴 صفوفُ الملفِّ الذاهبِ **دون صفوفِ الباقي** — وهذا ليس تدقيقاً زائداً.
///
/// كشفه شاهدُ التكافؤ المالي: `normAr` **تطوي «ي» و«ى»** (والهمزةَ والتاءَ
/// المربوطة). فملفّان اسمُهما «سالم المرزوقي» و«سالم المرزوقى» — وهما
/// **أشهرُ حالةِ دمجٍ حقيقيةٍ في عيادةٍ عربية** — لهما **مفتاحُ تطبيعٍ
/// واحد**. ⇒ لو التُقطت المعرّفاتُ بالتطبيع وحدَه لدخلت صفوفُ **الباقي**
/// في اللقطة، فينقلها فكُّ الدمجِ إلى الذاهب: أي **إفسادُ حسابِ مريضٍ لم
/// يُدمج أصلاً**. والاستثناءُ الحرفيُّ للباقي يقطع ذلك.
bool _belongsToFrom(JMap r, String fromKey, String intoName) =>
    _rowIsFor(r, fromKey) && !_rowIsExactly(r, intoName);

/// معاينةٌ تُعرض على المالك **قبل** أن يقرّر — كم صفّاً ينتقل، وما الأرقام.
typedef MergePreview = ({
  int rows,
  Map<String, int> perTable,
  String? fromCode,
  String? intoCode,
  bool medicalConflict,
  bool bothExist,
});

MergePreview previewMerge(
  dynamic repos, {
  required String from,
  required String into,
}) {
  final kFrom = _nameKey(from);
  final perTable = <String, int>{};
  var rows = 0;
  for (final t in kPatientLinkedTables) {
    final n = (_repoOf(repos, t.entity).getAll() as List)
        .cast<JMap>()
        .where((r) => _belongsToFrom(r, kFrom, into))
        .length;
    if (n > 0) perTable[t.entity] = n;
    rows += n;
  }
  final a = repos.patients.getById(from) as JMap?;
  final b = repos.patients.getById(into) as JMap?;
  final slices = _configSlices(repos, from, into);
  return (
    rows: rows,
    perTable: perTable,
    fromCode: _code(a),
    intoCode: _code(b),
    // 🔴 تعارضُ بطاقةٍ طبيةٍ: **الباقي يفوز** ويُخبَر المالكُ صريحاً أنّ
    //  بطاقةَ الذاهبِ لم تُدهس بل حُفظت في سجلِّ الدمج.
    medicalConflict: slices.conflict,
    bothExist: a != null && b != null,
  );
}

String? _code(JMap? r) {
  final v = '${r?['file_code'] ?? ''}'.trim();
  return v.isEmpty ? null : v;
}

/// شرائحُ الإعداداتِ للملفَّين — مفاتيحُ `<اسم>` و`<اسم>|...` وحدَها.
({JMap from, JMap into, bool conflict}) _configSlices(
  dynamic repos,
  String a,
  String b,
) {
  final cfgV = repos.settings.get('app.config');
  final cfg = cfgV is Map ? Map<String, Object?>.from(cfgV) : <String, Object?>{};
  final fromS = <String, Object?>{};
  final intoS = <String, Object?>{};
  var conflict = false;
  for (final key in const ['patientMedical', 'treatmentPlans']) {
    final m = cfg[key];
    if (m is! Map) continue;
    final fa = <String, Object?>{}, fb = <String, Object?>{};
    for (final e in m.entries) {
      final k = '${e.key}';
      if (k == a.trim() || k.startsWith('${a.trim()}|')) fa[k] = e.value;
      if (k == b.trim() || k.startsWith('${b.trim()}|')) fb[k] = e.value;
    }
    if (fa.isNotEmpty) fromS[key] = fa;
    if (fb.isNotEmpty) intoS[key] = fb;
    // تعارضٌ حين يحمل الاثنان شيئاً في المفتاح نفسِه (بعد تبديل الاسم).
    for (final k in fa.keys) {
      final mapped = '${b.trim()}${k.substring(a.trim().length)}';
      if (fb.containsKey(mapped)) conflict = true;
    }
  }
  return (from: fromS, into: intoS, conflict: conflict);
}

/// نتيجةُ الدمج — وكلُّ رفضٍ له علاجُه المختلف.
enum MergeOutcome {
  done,
  sameFile,
  noSuchFile,
  badKeptCode,
  readOnly,
  failed,
}

/// 🔴 يدمج [from] في [into] — والرقمُ الباقي [keptCode] **اختيارُ المالك**.
///
/// [keptCode] يجب أن يكون رقمَ أحدِ الملفَّين أو فارغاً (فلا رقمَ للناتج).
/// ولا يُخترع رقمٌ ثالثٌ هنا إطلاقاً.
({MergeOutcome outcome, String? mergeId, int rows}) mergePatients(
  dynamic repos, {
  required String from,
  required String into,
  required String keptCode,
}) {
  final a = from.trim(), b = into.trim();
  // 🔴 **المقارنةُ حرفيّةٌ لا مطبَّعة.** لو قيست بالتطبيع لرُفض دمجُ
  //  «المرزوقي» في «المرزوقى» بحجّةِ «الملفان واحد» — وهما ملفّان
  //  منفصلان بمعرّفَين وبمالٍ منفصلٍ لكلٍّ منهما، وهي أشهرُ حالةِ دمجٍ
  //  في عيادةٍ عربية. (كشفه شاهدُ التكافؤ المالي.)
  if (a.isEmpty || b.isEmpty || a == b) {
    return (outcome: MergeOutcome.sameFile, mergeId: null, rows: 0);
  }
  final rowA = repos.patients.getById(a) as JMap?;
  final rowB = repos.patients.getById(b) as JMap?;
  if (rowA == null || rowB == null) {
    return (outcome: MergeOutcome.noSuchFile, mergeId: null, rows: 0);
  }
  final codeA = _code(rowA), codeB = _code(rowB);
  final kept = keptCode.trim();
  // 🔴 الرقمُ الباقي **من الملفَّين لا غير**: قبولُ أيِّ نصٍّ كان سيسمح
  //  بمنحِ رقمٍ مأخوذٍ لملفٍّ ثالثٍ من باب الدمج، فيتخطّى كلَّ حرّاسِ م388.
  if (kept.isNotEmpty && kept != codeA && kept != codeB) {
    return (outcome: MergeOutcome.badKeptCode, mergeId: null, rows: 0);
  }

  // ① لقطةٌ **قبل** أيِّ كتابة — وهي وحدَها ما يجعل الفكَّ ممكناً.
  final kFrom = _nameKey(a);
  final ids = <String, List<String>>{};
  for (final t in kPatientLinkedTables) {
    final list = (_repoOf(repos, t.entity).getAll() as List)
        .cast<JMap>()
        .where((r) => _belongsToFrom(r, kFrom, b))
        .map((r) => '${r['id']}')
        .where((s) => s.isNotEmpty)
        .toList();
    if (list.isNotEmpty) ids[t.entity] = list;
  }
  final slices = _configSlices(repos, a, b);
  final payload = jsonEncode({
    'ids': ids,
    'fromRow': rowA,
    'intoRowCode': codeB,
    'fromCode': codeA,
    'cfgFrom': slices.from,
    'cfgInto': slices.into,
  });

  final rows = ids.values.fold<int>(0, (s, l) => s + l.length);
  final mergeId = 'mg-${DateTime.now().millisecondsSinceEpoch}-'
      '${a.hashCode.toUnsigned(16).toRadixString(16)}';

  try {
    // ② الرقمُ يُحسم **قبل** الاكتساح: الاكتساحُ يمتنع عن النقل إن كان
    //    للملفَّين رقمان (م387/`fileCodeBlocked`) — وهو حارسٌ صحيحٌ ضدّ
    //    الدمجِ الضمنيّ. وهنا الدمجُ **صريحٌ بقرار المالك**، فيُفرَّغ رقمُ
    //    الذاهبِ ويُثبَّت اختيارُه على الباقي، فيمرّ الاكتساحُ بلا امتناع.
    repos.patients.updateLocal(a, {'file_code': ''});
    repos.patients.updateLocal(b, {'file_code': kept});

    // ③ الاكتساحُ المقيسُ نفسُه — بلا عيادةٍ (كلُّ العيادات) وبلا هويّة.
    final res = editPatientCascadeDetailed(
      repos,
      origName: a,
      newName: b,
      clinic: '',
    );

    // ④ 🔴 إصلاحُ الإعدادات: **الباقي يفوز**.
    _restoreConfigAfterMerge(repos, from: a, into: b, slices: slices);

    // ⑤ سجلُّ الدمج — بعد نجاحِ كلِّ ما سبق لا قبله.
    repos.db.execute(
      'INSERT OR REPLACE INTO merge_log'
      '(id, created_at, from_name, into_name, kept_code, payload, undone) '
      "VALUES (?, datetime('now'), ?, ?, ?, ?, 0)",
      [mergeId, a, b, kept, payload],
    );
    return (
      outcome: MergeOutcome.done,
      mergeId: mergeId,
      rows: rows == 0 ? res.rows : rows,
    );
  } on SubscriptionReadOnlyException {
    return (outcome: MergeOutcome.readOnly, mergeId: null, rows: 0);
  } catch (_) {
    return (outcome: MergeOutcome.failed, mergeId: null, rows: 0);
  }
}

/// **الباقي يفوز**: تُعاد شريحةُ الباقي كما كانت، وتُنقل شريحةُ الذاهبِ
/// فقط حيث لا مفتاحَ للباقي.
void _restoreConfigAfterMerge(
  dynamic repos, {
  required String from,
  required String into,
  required ({JMap from, JMap into, bool conflict}) slices,
}) {
  final cfgV = repos.settings.get('app.config');
  var cfg = cfgV is Map ? Map<String, Object?>.from(cfgV) : <String, Object?>{};
  var changed = false;
  for (final key in const ['patientMedical', 'treatmentPlans']) {
    final cur = cfg[key];
    if (cur is! Map) continue;
    final out = Map<String, Object?>.from(cur);
    // (أ) شريحةُ الباقي تُعاد حرفياً — تُصلّح أيَّ دهسٍ من إعادة التسمية.
    final b = slices.into[key];
    if (b is Map) {
      for (final e in b.entries) {
        out['${e.key}'] = e.value;
        changed = true;
      }
    }
    // (ب) وشريحةُ الذاهبِ تُنقل فقط حيث لا شيءَ للباقي — لا دهسَ ولا فقدان.
    final f = slices.from[key];
    if (f is Map) {
      for (final e in f.entries) {
        final k = '${e.key}';
        final mapped = '${into.trim()}${k.substring(from.trim().length)}';
        if (!out.containsKey(mapped)) {
          out[mapped] = e.value;
          changed = true;
        }
      }
    }
    if (changed) cfg[key] = out;
  }
  if (changed) repos.settings.set('app.config', cfg);
}

/// نتيجةُ فكِّ الدمج.
enum UnmergeOutcome { done, notFound, alreadyUndone, readOnly, failed }

/// 🔴 يفكّ دمجاً **من لقطتِه لا من الحالة الحالية**.
///
/// وهذا فرقٌ جوهريٌّ لا تفصيل: لو بُني الفكُّ على الحالة الحالية لعاد
/// الملفُّ بما صار عليه الباقي بعد الدمج — أي بصفوفٍ ليست له. واللقطةُ
/// تُعيد **ما كان تماماً**.
///
/// ⚠️ **وما أُضيف بعد الدمج يبقى للباقي**: زيارةٌ سُجّلت للملفِّ المدموج
/// بعد الدمج **لا يُخمَّن** لأيِّ الملفَّين تنتمي — تبقى حيث هي ويُخبَر
/// المالك. والتخمينُ على بياناتِ مريضٍ ممنوعٌ في هذا المشروع.
({UnmergeOutcome outcome, int rows}) unmergePatients(
  dynamic repos, {
  required String mergeId,
}) {
  final row = repos.db.queryFirst(
    'SELECT * FROM merge_log WHERE id = ?',
    [mergeId],
  ) as JMap?;
  if (row == null) return (outcome: UnmergeOutcome.notFound, rows: 0);
  if ('${row['undone'] ?? 0}' == '1') {
    return (outcome: UnmergeOutcome.alreadyUndone, rows: 0);
  }

  try {
    final snap = jsonDecode('${row['payload']}') as Map<String, Object?>;
    final from = '${row['from_name']}';
    final into = '${row['into_name']}';
    final ids = (snap['ids'] as Map?) ?? const {};
    final fromRow = (snap['fromRow'] as Map?) ?? const {};

    // ① صفُّ الملفِّ الذاهبِ يُعاد كما كان — ومعه رقمُه ورقمُ هاتفه.
    //    (وإحياءُ شاهدِ قبرِه يتمّ في منفذ الكتابة نفسِه — م389/أ.)
    final revived = Map<String, Object?>.from(fromRow)
      ..['id'] = from
      ..['name'] = from
      ..remove('_deleted')
      ..remove('_hlc')
      ..remove('_dirty')
      ..remove('server_seq');
    revived['file_code'] = '${snap['fromCode'] ?? ''}';
    repos.patients.upsertLocal(revived);

    // ② ورقمُ الباقي يعود إلى ما كان عليه قبل الدمج.
    repos.patients.updateLocal(into, {'file_code': '${snap['intoRowCode'] ?? ''}'});

    // ③ الصفوفُ **بمعرّفاتها المحفوظة** تُعاد إلى الاسمِ الأوّل.
    var moved = 0;
    for (final t in kPatientLinkedTables) {
      final list = (ids[t.entity] as List?) ?? const [];
      if (list.isEmpty) continue;
      final repo = _repoOf(repos, t.entity);
      for (final rawId in list) {
        final id = '$rawId';
        final cur = repo.getById(id) as JMap?;
        if (cur == null) continue; // حُذف بعد الدمج — لا يُخترع
        final phone = '${cur['phone'] ?? ''}';
        final pid = patientKeyFor(name: from, phone: phone);
        repo.upsertLocal({
          ...cur,
          'patient_name': from,
          // 🔴 و`xrays` لا يُكتب فيها `name` — هو عنوانُ الصورة لا الاسم.
          if (t.nameIsPatient) 'name': from,
          'patient_id': ?pid,
        });
        moved++;
      }
    }

    // ④ شريحتا الإعداداتِ تُعادان حرفياً كما كانتا قبل الدمج.
    _restoreConfigSlices(repos, snap);

    repos.db.execute('UPDATE merge_log SET undone = 1 WHERE id = ?', [mergeId]);
    return (outcome: UnmergeOutcome.done, rows: moved);
  } on SubscriptionReadOnlyException {
    return (outcome: UnmergeOutcome.readOnly, rows: 0);
  } catch (_) {
    return (outcome: UnmergeOutcome.failed, rows: 0);
  }
}

void _restoreConfigSlices(dynamic repos, Map<String, Object?> snap) {
  final cfgV = repos.settings.get('app.config');
  var cfg = cfgV is Map ? Map<String, Object?>.from(cfgV) : <String, Object?>{};
  var changed = false;
  for (final side in const ['cfgFrom', 'cfgInto']) {
    final s = snap[side];
    if (s is! Map) continue;
    for (final e in s.entries) {
      final key = '${e.key}';
      final slice = e.value;
      if (slice is! Map) continue;
      final cur = cfg[key];
      final out = cur is Map
          ? Map<String, Object?>.from(cur)
          : <String, Object?>{};
      for (final se in slice.entries) {
        out['${se.key}'] = se.value;
      }
      cfg[key] = out;
      changed = true;
    }
  }
  if (changed) repos.settings.set('app.config', cfg);
}

/// عمليّاتُ الدمج على **هذا الجهاز** — أحدثُها أوّلاً.
typedef MergeEntry = ({
  String id,
  String createdAt,
  String fromName,
  String intoName,
  String keptCode,
  bool undone,
});

List<MergeEntry> listMerges(dynamic repos, {bool includeUndone = true}) {
  try {
    final rows = repos.db.query(
      'SELECT id, created_at, from_name, into_name, kept_code, undone '
      'FROM merge_log ORDER BY created_at DESC, id DESC',
    ) as List;
    return [
      for (final r in rows.cast<JMap>())
        if (includeUndone || '${r['undone'] ?? 0}' != '1')
          (
            id: '${r['id']}',
            createdAt: '${r['created_at'] ?? ''}',
            fromName: '${r['from_name'] ?? ''}',
            intoName: '${r['into_name'] ?? ''}',
            keptCode: '${r['kept_code'] ?? ''}',
            undone: '${r['undone'] ?? 0}' == '1',
          ),
    ];
  } catch (_) {
    return const [];
  }
}

/// رسالةٌ لكلِّ نتيجةٍ — **وكلُّ رفضٍ فيه مخرج** (قاعدةُ المشروع).
String mergeOutcomeMessage(MergeOutcome o, {int rows = 0, String into = ''}) {
  switch (o) {
    case MergeOutcome.done:
      return 'تم الدمج — نُقل $rows سجلاً إلى ملف $into. '
          'ولم يتغير أي مبلغ. ويمكنك فك الدمج من نفس الصفحة';
    case MergeOutcome.sameFile:
      return 'الملفان واحد — اختر ملفين مختلفين';
    case MergeOutcome.noSuchFile:
      return 'أحد الملفين غير موجود — قد يكون حُذف أو أُعيدت تسميته. '
          'أعد فتح الصفحة وحاول من جديد';
    case MergeOutcome.badKeptCode:
      return 'الرقم الباقي يجب أن يكون رقم أحد الملفين — اختر من القائمة';
    case MergeOutcome.readOnly:
      return 'التطبيق في وضع القراءة لانتهاء الاشتراك — جدّد الاشتراك '
          'ليعود التعديل. والقراءة والتصدير يعملان الآن';
    case MergeOutcome.failed:
      return 'تعذّر الدمج ولم يكتمل — تحقق من مساحة الجهاز ثم أعد المحاولة، '
          'وإن تكرر فأبلغ الدعم';
  }
}

String unmergeOutcomeMessage(UnmergeOutcome o, {int rows = 0}) {
  switch (o) {
    case UnmergeOutcome.done:
      return 'تم فك الدمج — أُعيد $rows سجلاً إلى ملفه الأول. '
          'وما أُضيف بعد الدمج بقي في الملف الذي دمجت إليه';
    case UnmergeOutcome.notFound:
      return 'لم يُعثر على عملية الدمج — فك الدمج يعمل من الجهاز الذي '
          'دمج عليه. جرّب من ذلك الجهاز';
    case UnmergeOutcome.alreadyUndone:
      return 'هذا الدمج مفكوك سابقاً — لا شيء ينتظر';
    case UnmergeOutcome.readOnly:
      return 'التطبيق في وضع القراءة لانتهاء الاشتراك — جدّد الاشتراك '
          'ليعود التعديل. والقراءة والتصدير يعملان الآن';
    case UnmergeOutcome.failed:
      return 'تعذّر فك الدمج — تحقق من مساحة الجهاز ثم أعد المحاولة، '
          'وإن تكرر فأبلغ الدعم';
  }
}
