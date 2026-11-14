/// م472/P1-القائمة — **صفوفٌ مقصورةٌ بالاسم مع إغلاقِ روابط الهوية**
/// لمسارات الاحتياط في قائمة العيادة (بحثٌ/دَين/أرشفة/فرزٌ غيرُ افتراضيّ).
///
/// ## لماذا التقييدُ **بالأسماء** لا بالمعرّفات
///
/// `clinicPatients` يبني قراراتٍ عابرةً للصفوف: اتحادُ الهواتف بالاسم
/// (`phoneIdxByName`) وشارةُ الدَّين بالاسم. فالتقييدُ بـ`patient_id`
/// (كما في بحث البوابة م472/P1) يقسّم السميَّين ويغيّر البطاقات. أمّا
/// التقييدُ بالأسماء فيُحضر **كلَّ صفوف تلك الأسماء عبر العيادات كلِّها**
/// (نفسُ بدائيّةِ مسار الصفحة م310) فتبقى القراراتُ مطابقةً.
///
/// ## ولماذا **إغلاقُ الروابط**
///
/// `IdentityIndex.phoneOf` يتبع روابط (`debtId/recordId/prostheticId/
/// analysisOf`) **داخل مجموعة الصفوف الممرَّرة وحدَها**. فصفٌّ قديمٌ بلا
/// هاتفٍ ولا `patient_id` مسكوكٍ (`p:…`) يرث هاتفَه من أبٍ قد يختلف اسمُه
/// عن مجموعة الأسماء (صفوفُ المزامنةِ الخام لا تختم `patient_id`).
/// فبعد الجلب بالاسم تُجمَع معرّفاتُ الروابط وتُجلَب آباؤها بـ`getByIds`
/// (يُرشّح المحذوف كـ`getAll`) حتى الثبات — وإلا انقسمت الهويةُ زوراً.
///
/// ## العقد
///
/// • الإخراجُ **مجموعةٌ** (لا تكرارَ لمعرّفٍ في الجدول الواحد) — وإلا
///   ضُوعفت المجاميع.
/// • الترتيبُ غيرُ مضمونٍ كالقديم (`getAll` بلا `ORDER BY`)؛ البصمةُ في
///   الاختبار تشمل `firstClinic` لتمسك أيَّ حساسيةٍ للترتيب.
/// • الفشلُ يُرمى (تكافؤُ الرمي مع المسار المستبدَل) — والمفتاحُ المطفأ
///   يُبقي الكودَ القديمَ حرفياً في الشاشتين.
library;

import '../appointments/appointments_logic.dart' show JMap, fuzzyMatchN;
import '../../core/search/suggest_limit.dart';
import '../../core/utils/ar_normalize.dart' show normAr;
import '../../data/repositories/repositories.dart' show Repositories;
import 'archive_store.dart' show PatientArchiveStore;
import 'patient_identity_guard.dart' show identityLinkTargets;
import 'patients_logic.dart'
    show
        buildPatientMap,
        clinicPatients,
        ClinicPatientRow,
        filterClinicPatients,
        fuzzyScoreN;

/// صفوفُ الجداول الثلاثة المقصورة — مخرَجُ آلية P1-القائمة.
typedef ScopedListRows = ({
  List<JMap> records,
  List<JMap> prosthetics,
  List<JMap> debts,
});

/// بوّابةُ الاستعمال في الشاشتين (هاتف/مكتب): المقصورُ للبحث الاسميّ فقط.
///
/// • بحثُ الهاتف يحتاج الكتلَ (الأرقامُ في `data`) فلا تُعرف الأسماءُ
///   نحيفاً ⇒ المسارُ الكاملُ كما كان.
/// • الاستعلامُ الفارغُ لا يستدعي مقصوراً (مسارُ الصفحة/الاحتياط يحكمه).
bool useScopedClinicQuery({
  required String query,
  required bool phoneMode,
  required bool flagEnabled,
}) =>
    flagEnabled && !phoneMode && query.trim().isNotEmpty;

/// م472/البند 11 — مفتاحُ **القراءة النحيفة** للسجلات (بلا تقرير الأسنان).
///
/// م472-تفعيل (إذنُ المالك) — صار **مفعّلاً افتراضياً**: الغيابُ تشغيلٌ ·
/// `false` مخرجُ الطوارئ يُعيد المسارَ الكاملَ فوراً · `true` صريحٌ تشغيل ·
/// نوعٌ غريبٌ إطفاء (عند الشكِّ القديم). المصدر: `app.config.leanRecords`.
bool leanRecordsEnabled(Map<String, Object?> config) {
  final v = config['leanRecords'];
  if (v is bool) return v; // منطقيٌّ صريحٌ يُحترم
  return v == null; // الغيابُ تشغيلٌ · نوعٌ غريبٌ إطفاء
}

/// الأسماءُ المطابقةُ لاستعلامٍ من كونِ العيادة النحيف (`clinicOrderRows`:
/// اسمٌ فقط بلا كتل).
///
/// يُمسح الكونُ **كلُّه** بـ`fuzzyMatch` (رخيصٌ على أسماءٍ فقط) فالمجموعةُ
/// **كاملةٌ بالبناء** — لا عتبةَ ولا قاعدةَ تغطية: كلُّ ما سيُعرض بعد
/// الترشيح داخلُها حتماً، وما خارجُها لا يطابق أصلاً. (وبهذا تختلف عن
/// البوابة: تلك بلا سقفَ عرضَ 15 فاحتاجت FTS وتغطيةً؛ وهنا الترشيحُ
/// اللاحقُ `filterClinicPatients` على نفس الاستعلام فيُعيد التصفيةَ نفسَها.)
Set<String> matchedClinicNamesForQuery(
  String clinic,
  String query,
  Repositories repos, {
  /// م473-بحث — كونٌ مذكَّر من المنادي (قائمةُ `clinicActivityNamesProvider`
  /// المذكَّرة + نظيرُها المطبَّع سلفاً): يُتجاوَز استعلامُ SQL لكلِّ حرف،
  /// والاستعلامُ يُطبَّع مرّةً واحدة. بلا هما يُستعلَم SQL كما كان حرفياً
  /// (مساراتُ الاختبار القديمة) — والنتيجةُ مساويةٌ دائماً.
  List<String>? names,
  List<String>? normNames,
}) {
  final q = query.trim();
  if (q.isEmpty) return const {};
  // م473-بحث — مرّةً واحدةً لا في كلِّ مقارنة (نفسُ السلسلةِ تُقارَن).
  final nq = normAr(q);
  final out = <String>{};
  if (names != null) {
    for (var i = 0; i < names.length; i++) {
      final nn = (normNames != null && i < normNames.length)
          ? normNames[i]
          : normAr(names[i]);
      if (fuzzyMatchN(nq, nn)) out.add(names[i]);
    }
    return out;
  }
  for (final n in repos.patients.clinicOrderedNames(clinic)) {
    if (fuzzyMatchN(nq, normAr(n))) out.add(n);
  }
  return out;
}

/// أسماءُ العيادة كلُّها (لمسار الاحتياط بلا بحث) — مرآةُ
/// `clinicActivityNamesProvider` بلا فرز (المجموعةُ وحدَها تلزم).
Set<String> allClinicNames(
  String clinic,
  Repositories repos, {
  /// م473-بحث — القائمةُ المذكَّرة نفسُها من المنادي: بلا استعلامٍ مكرَّر.
  List<String>? names,
}) {
  if (names != null) return names.toSet();
  final out = <String>{};
  out.addAll(repos.patients.clinicOrderedNames(clinic));
  return out;
}

/// الجلبُ المقصورُ مع إغلاقِ الروابط (انظر أعلى الملف).
///
/// الأسماءُ الفارغةُ تُرجع فراغاً (كالمسار الكامل لعيادةٍ بلا صفوف).
/// [lean] — حين يُشتعل مفتاحُ `leanRecords`: تُقرأ السجلاتُ **نحيفةً**
/// (بلا تقرير الأسنان) — نفسُ الصفوف حقلاً بحقلٍ عدا `report`، مع `_hasReport`
/// (يشهدُ عليه `m472_lean_read_test`). والتركيباتُ والديونُ كما هي (بلا حقل
/// تقريرٍ ثقيل).
ScopedListRows scopedRowsForNames(
  Set<String> names,
  Repositories repos, {
  bool lean = false,
}) {
  final records = <String, JMap>{};
  final prosthetics = <String, JMap>{};
  final debts = <String, JMap>{};

  Map<String, JMap> tableOf(String table) => switch (table) {
        'records' => records,
        'prosthetics' => prosthetics,
        'debts' => debts,
        _ => throw ArgumentError('جدولُ هويةٍ خارجَ الثلاثة: $table'),
      };

  void absorb(String table, JMap row, List<(String, JMap)> frontier) {
    final id = '${row['id'] ?? ''}';
    if (id.isEmpty) return;
    final map = tableOf(table);
    if (map.containsKey(id)) return; // المجموعةُ لا تكرارَ فيها.
    map[id] = row;
    frontier.add((table, row));
  }

  var frontier = <(String, JMap)>[];
  if (names.isNotEmpty) {
    final recRows = lean
        ? repos.records.getLeanByBlobNames(names)
        : repos.records.getByBlobNames(names);
    for (final r in recRows.cast<JMap>()) {
      absorb('records', r, frontier);
    }
    for (final r in repos.prosthetics.getByBlobNames(names).cast<JMap>()) {
      absorb('prosthetics', r, frontier);
    }
    for (final r in repos.debts.getByBlobNames(names).cast<JMap>()) {
      absorb('debts', r, frontier);
    }
  }

  // إغلاقُ الروابط حتى الثبات: آباءُ الصفوف المقصورة (بالمعرّف، مع ترشيح
  // المحذوف داخلَ `getByIds`) جزءٌ من المادة نفسِها التي يراها المسارُ
  // الكامل. تنتهي الحلقةُ حتماً (كلُّ دورةٍ تضيف صفاً جديداً أو تقف).
  while (frontier.isNotEmpty) {
    final want = <String, Set<String>>{
      'records': <String>{},
      'prosthetics': <String>{},
      'debts': <String>{},
    };
    for (final (_, row) in frontier) {
      for (final link in identityLinkTargets.entries) {
        final target = link.value;
        if (target != 'records' &&
            target != 'prosthetics' &&
            target != 'debts') {
          continue; // `IdentityIndex` لا يرى غيرَ الثلاثة أصلاً.
        }
        final id = '${row[link.key] ?? ''}';
        if (id.isEmpty || id == 'null') continue;
        if (!tableOf(target).containsKey(id)) want[target]!.add(id);
      }
    }
    frontier = [];
    for (final e in want.entries) {
      if (e.value.isEmpty) continue;
      final fetched = switch (e.key) {
        'records' => repos.records.getByIds(e.value),
        'prosthetics' => repos.prosthetics.getByIds(e.value),
        _ => repos.debts.getByIds(e.value),
      };
      for (final r in fetched.cast<JMap>()) {
        absorb(e.key, r, frontier);
      }
    }
  }

  return (
    records: records.values.toList(),
    prosthetics: prosthetics.values.toList(),
    debts: debts.values.toList(),
  );
}

/// بطاقاتُ العيادة لمسار الاحتياط المقصور (بلا بحث): نفسُ خطِّ
/// `clinicRowsProvider` القديم حرفياً — خريطةٌ ثم `clinicPatients` — لكن
/// على صفوف الأسماء المقصورة (مع إغلاقِ الروابط) بدلَ ستِّ قراءاتٍ كاملة
/// (ثلاثٍ للخريطة وثلاثٍ للجداول). يُعاد ترشيحُ الناتج في الشاشة
/// (`debtOnly`/الأرشفة/الفرز) على بطاقاتٍ كاملةٍ فيبقى دقيقاً.
List<ClinicPatientRow> clinicScopedRows(
  String clinic,
  Repositories repos, {
  bool lean = false,

  /// م473-بحث — أسماءٌ مذكَّرة من المنادي (تُتجاوَز قراءةُ SQL).
  List<String>? names,
}) {
  final rows = scopedRowsForNames(allClinicNames(clinic, repos, names: names),
      repos,
      lean: lean);
  final archived = PatientArchiveStore(repos.settings).archivedKeys();
  final map = buildPatientMap(
    rows.records,
    rows.prosthetics,
    rows.debts,
    collectEntries: false,
  );
  return clinicPatients(
    clinic,
    patientMap: map,
    records: rows.records,
    prosthetics: rows.prosthetics,
    debts: rows.debts,
    archivedKeys: archived,
  );
}

/// بطاقاتُ العيادة لمسار البحث المقصور (يُعاد ترشيحُها في الشاشة
/// بـ`filterClinicPatients` على نفس الاستعلام — فيجتمع البحثُ مع
/// فلترِ الدَّين والأرشفة والفرز على بطاقاتٍ كاملة).
///
/// الأسماءُ الفارغةُ ⇒ فراغٌ (كونٌ ممسوحٌ كاملٌ بلا مطابق — ولا رجوعَ
/// للكامل: هذه ليست حالةَ شكٍّ بل نتيجةٌ مثبتة).
List<ClinicPatientRow> clinicQueryRows(
  String clinic,
  String query,
  Repositories repos, {
  bool lean = false,

  /// م473-بحث — كونٌ مذكَّر + نظيرُه المطبَّع من المنادي (تُتجاوَز قراءةُ
  /// SQL لكلِّ حرف ويُطبَّع الاستعلامُ مرّةً).
  List<String>? names,
  List<String>? normNames,
}) {
  final matched = matchedClinicNamesForQuery(clinic, query, repos,
      names: names, normNames: normNames);
  if (matched.isEmpty) return const [];
  final rows = scopedRowsForNames(matched, repos, lean: lean);
  final archived = PatientArchiveStore(repos.settings).archivedKeys();
  final map = buildPatientMap(
    rows.records,
    rows.prosthetics,
    rows.debts,
    collectEntries: false,
  );
  return clinicPatients(
    clinic,
    patientMap: map,
    records: rows.records,
    prosthetics: rows.prosthetics,
    debts: rows.debts,
    archivedKeys: archived,
  );
}


/// B1 — **بحثُ العيادة بأعلى الصلة فقط** (بلا تحميلِ كلِّ المطابقين).
///
/// الاستعلامُ القصيرُ (حرفٌ/حرفان) يطابق «احتواءً» آلافَ الأسماء، وكان
/// [clinicQueryRows] يجلب صفوفَ **كلِّهم** (ثلاثُ قراءاتٍ بالاسم) فيستغرق
/// ثوانيَ عند المليون. هنا تُرتَّب الأسماءُ المطابقةُ بنفس مفتاح
/// `filterClinicPatients` (fuzzyScore ثم الاسم) ثم تُحمَّل صفوفُ أعلى
/// `need*2` فقط، ويُوسَّع ×4 حتى يبلغ الناتجُ **بعد الترشيح الفعليّ**
/// (دَين/أرشفة) حدَّ [need] أو تنفد الأسماء. فالقائمةُ المعروضةُ (أوّلُ
/// [need]) مطابقةٌ للمسار الكامل، والبطاقاتُ نفسُها (الجلبُ بالاسم مع إغلاق
/// الروابط) فالمجاميعُ (سنتات) متطابقة.
List<ClinicPatientRow> clinicQueryRowsTop(
  String clinic,
  String query,
  Repositories repos, {
  bool lean = false,
  List<String>? names,
  List<String>? normNames,
  int need = kSearchSuggestLimit,
  bool debtOnly = false,
  bool showArchived = false,
}) {
  final matched = matchedClinicNamesForQuery(clinic, query, repos,
      names: names, normNames: normNames);
  if (matched.isEmpty) return const [];
  final nq = normAr(query.trim());
  final ranked = [
    for (final n in matched) (score: fuzzyScoreN(nq, normAr(n)), name: n),
  ]..sort((a, b) {
      final s = a.score.compareTo(b.score);
      return s != 0 ? s : a.name.compareTo(b.name);
    });
  final archived = PatientArchiveStore(repos.settings).archivedKeys();
  var limit = need * 2;
  for (;;) {
    final take = limit >= ranked.length ? ranked.length : limit;
    final rows = scopedRowsForNames(
        {for (final r in ranked.take(take)) r.name}, repos,
        lean: lean);
    final map = buildPatientMap(
      rows.records,
      rows.prosthetics,
      rows.debts,
      collectEntries: false,
    );
    final cards = clinicPatients(
      clinic,
      patientMap: map,
      records: rows.records,
      prosthetics: rows.prosthetics,
      debts: rows.debts,
      archivedKeys: archived,
    );
    if (take >= ranked.length) return cards;
    final visible = filterClinicPatients(cards,
        query: query,
        phoneMode: false,
        sortBy: 'name',
        debtOnly: debtOnly,
        showArchived: showArchived);
    if (visible.length >= need) return cards;
    limit *= 4;
  }
}
