/// ============================================================================
///  Patients Repository — literal port of repositories/patients.repository.js
/// ============================================================================
///
///  Includes the stable-key derivers (`patientKeyFor` / `clinicKeyFor` /
///  `clinicScopedKey`) — the single source of truth the repos, DTOs and
///  migrations all share, preserved with identical semantics (including the
///  PHONE_IDENTITY gate defaulting to the legacy TRIM(name) key).
library;

import 'package:sqlite3/sqlite3.dart' show AllowedArgumentCount, ScalarFunction;

import '../../core/file_code.dart';
import '../../core/search/normalize.dart';
import '../../core/utils/ar_normalize.dart';
import '../db/local_db.dart';
import '../db/visit_indexes.dart';
import '../db/patient_activity_sql.dart';
import '../license/clinic_access.dart' show SubscriptionReadOnlyException;
import '../sync/db_sync.dart' show getMetaValue;
import '../sync/feature_flags.dart';
import '../sync/window_bootstrap.dart' show fileCodeFloorKey;
import 'base_repository.dart';

const _columns = [
  'id', 'name', 'phone', 'notes', 'last_visit',
  'created_at', 'updated_at', '_mod', '_deleted', 'data', 'owner_uid',
  '_hlc', '_dirty', '_origin', 'server_seq', 'clinic_id',
  'patient_id',
  // م383 — 🔴 وجودُه في هذه القائمة هو ما يجعله عموداً حقيقياً. لو غاب عنها
  //  لسقط إلى كتلة `data` التي تُعاد كتابتُها كاملةً في كلِّ حفظ ⇒ يُمحى
  //  الرقمُ صامتاً عند أوّلِ تعديلٍ لا يحمله.
  'file_code',
];

/// Phase C4 — only reach for the server when the local search returns FEWER
/// than this many hits.
const coldSearchMinLocal = 5;

/// Phase A — single source of truth for a patient's stable link key.
/// PHONE_IDENTITY OFF (default) → `TRIM(name) || null` (legacy, byte-for-byte).
/// ON → deterministic identity key: `p:<normPhone>:<normAr(name)>` or
/// `n:<normAr(name)>`.
String? patientKeyFor({String? name, String? phone}) {
  if (!isPhoneIdentityEnabled()) {
    final t = (name ?? '').trim();
    return t.isEmpty ? null : t;
  }
  final nm = normAr(name ?? '');
  final ph = normPhone(phone);
  if (nm.isEmpty && ph.isEmpty) return null;
  return ph.isNotEmpty ? 'p:$ph:$nm' : 'n:$nm';
}

/// Back-compat alias — with PHONE_IDENTITY OFF identical to TRIM(name).
String? patientIdForName(String? name) => patientKeyFor(name: name);

/// م-عزل الهوية — **الحلّال الموحّد** لمعرّف المريض الفعلي على أي صف
/// (سجل/تركيبة/دين/موعد/أشعة أو صف مرضى). المصدر الوحيد للحقيقة الذي
/// تشترك فيه الكتابة (record_saver) والاكتساح والردم:
///
///  • إن حمل الصفُّ `patient_id` **غير فارغ وغير مساوٍ TRIM(name)** فهو
///    معرّف هوياتي مسكوك سلفاً (p:هاتف:اسم أو n:اسم أو PID خادمي) —
///    يُعتمد كما هو (لا نعيد اشتقاق فوق هوية موجودة).
///  • وإلا يُشتق من (اسم الصف + هاتفه) عبر [patientKeyFor] — فيفصل
///    سميّين بهاتفين مختلفين حتى لو كان عمود patient_id القديم = الاسم.
///
/// يقبل مفاتيح الاسم بكلا الشكلين (`name` للصفوف المالية، `patient_name`
/// للأشعة) فيعمل موحّداً عبر كل الجداول.
String? resolvePid(Map<Object?, Object?> row) {
  final rawName = (row['name'] ?? row['patient_name']);
  final name = rawName is String ? rawName : '${rawName ?? ''}';
  final existing = '${row['patient_id'] ?? ''}'.trim();
  if (existing.isNotEmpty && existing != name.trim()) return existing;
  return patientKeyFor(name: name, phone: '${row['phone'] ?? ''}');
}

/// Phase H — single source of truth for a clinic's stable id
/// (`clinic_id == TRIM(clinic)` — deterministic, sync-stable).
String clinicKeyFor(String? clinic) => (clinic ?? '').trim();

/// Phase H — composite clinic-scoped patient key `clinic_id|patient_id`.
String? clinicScopedKey({String? clinic, String? name, String? phone}) {
  final ck = clinicKeyFor(clinic);
  final pk = patientKeyFor(name: name, phone: phone) ?? '';
  if (ck.isEmpty && pk.isEmpty) return null;
  return '$ck|$pk';
}

/// Phase C4 hook — server phone-search (Supabase), injected when the cloud
/// layer is wired (M5). Returns already-mapped rows; local always wins on id.
typedef ColdPhoneSearch = List<Row> Function(String query);

/// م474 — خطّافُ البحثِ الاسميِّ البارد: الخادمُ عند الغيابِ المحليِّ.
/// غيرُ متزامنٍ (RPC شبكة) — ولذلك لم يكن بالإمكانِ سلوكُ مسلكِ الهاتفِ
/// المتزامنِ الميّت؛ يُنادَى من مسارٍ غيرِ متزامنٍ (صندوقُ البحثِ بعد المهلة)
/// ويُدمَج بالمعرّف (المحليُّ يفوز) — الباردُ **يضيف فقط**.
typedef ColdNameSearch = Future<List<Row>> Function(String query);

final _searchFunctions = Expando<bool>('patient-search-functions');

/// Prefix-safe digit folding only; raw stored file numbers are never rewritten.
/// Unlike full barcode validation, a partial suffix remains a valid query.
String normalizeLocalFileCodePrefix(String value) {
  final out = StringBuffer();
  for (final rune in normalizeSearchFileCode(value).runes) {
    out.writeCharCode(switch (rune) {
      >= 0x0660 && <= 0x0669 => rune - 0x0660 + 0x30,
      >= 0x06f0 && <= 0x06f9 => rune - 0x06f0 + 0x30,
      _ => rune,
    });
  }
  return out.toString();
}

/// Per-connection read-only scalar functions, not schema or data writes. This
/// keeps SQL filtering and Dart normalization identical even without trigram.
void registerPatientSearchFunctions(LocalDb db) {
  if (_searchFunctions[db.db] == true) return;
  void scalar(String name, int count, ScalarFunction function) =>
      db.db.createFunction(
        functionName: name,
        argumentCount: AllowedArgumentCount(count),
        deterministic: true,
        function: function,
      );
  scalar('p4_search_name', 1, (a) => normalizeSearchName('${a[0] ?? ''}'));
  scalar('p4_registry_name', 1, (a) => arNorm('${a[0] ?? ''}'));
  scalar('p4_search_phone', 1, (a) => normalizeSearchPhone(a[0]));
  scalar(
    'p4_search_code',
    1,
    (a) => normalizeLocalFileCodePrefix('${a[0] ?? ''}'),
  );
  scalar(
    'p4_search_similarity',
    2,
    (a) => trigramSimilarity(a[0] as String, a[1] as String),
  );
  scalar('p4_search_simkey', 2, (a) {
    final name = a[0] as String;
    final sim = trigramSimilarity(name, a[1] as String);
    final inverse = 1000000 - (sim * 1000000).round().clamp(0, 1000000);
    return '${inverse.toString().padLeft(7, '0')}:$name';
  });
  _searchFunctions[db.db] = true;
}

class PatientsRepository extends BaseRepository {
  PatientsRepository(LocalDb db) : super(db, 'patients', _columns);

  /// Cold-search + online-state hooks (test/DI seams; both default "offline",
  /// so every gate keeps its byte-identical default behaviour).
  ColdPhoneSearch? coldPhoneSearch;
  ColdNameSearch? coldNameSearch;
  bool Function() isOnline = () => false;

  /// م306/ي-5 — **أسماءُ المرضى التي تحتوي المقطعَ في أيِّ موضع**، بفهرس
  /// الثلاثيات بدل المرور على خريطةِ المرضى كلِّها.
  ///
  /// ## الدلالةُ المضمونة — وهي ما يجعل البندَ آمناً
  ///
  /// تُرجع **بالضبط** مجموعةَ `normAr(name).contains(normAr(query))`، وهي
  /// عينُ الشرطِ الأولِ في `fuzzyMatch`. و`fuzzyScore` يعطي هذه المجموعةَ
  /// الدرجاتِ 0 (تطابق) و1 (بادئة) و2 (احتواء) — أي **كلَّ ما درجتُه ≤ 2**.
  /// فما تفقده هي فقط ذيلُ «مسافةِ التحرير» (درجة 3 فأعلى)، **وهو يأتي
  /// بعدها في الترتيب دائماً**.
  ///
  /// ⇒ فالمستدعي يستطيع الاستغناءَ عن المسحِ الكامل **متى كفاه ما هنا**،
  /// ويعود إليه حين لا يكفي. وهذا عقدٌ يُبنى عليه ترقيمُ القائمة (ي-8).
  ///
  /// 🔴 **وحدُّ الثلاثةِ أحرفٍ بنيويٌّ في FTS5**: استعلامٌ أقصرُ يعيد `null`
  /// — **لا قائمةً فارغة**. والفرقُ جوهريّ: الفارغةُ تعني «لا أحد»،
  /// و`null` تعني «لا أعرف، اسألِ المسارَ القديم». وخلطُهما يُخفي مرضى.
  ///
  /// وكذلك أيُّ فشلٍ (محرّكٌ بلا `trigram`) ⇒ `null` لا فراغ.
  List<String>? containsNamePids(String? query) {
    final q = arNorm(query ?? '').trim();
    if (q.length < 3) return null; // أقصرُ من ثلاثيةٍ ⇒ لا يخدمه الفهرس
    try {
      final uid = db.getOwnerUid();
      final ownerSql = uid != null
          ? ' AND ${LocalDb.ownerPredicate('p.')}'
          : '';
      final match = '"${q.replaceAll('"', '""')}"';
      final rows = db.query(
        'SELECT f.pid FROM patients_tri f '
        'JOIN patients p ON p.id = f.pid '
        'WHERE f.norm MATCH ? AND p._deleted = 0$ownerSql',
        uid != null ? [match, uid] : [match],
      );
      return [for (final r in rows) '${r['pid']}'];
    } catch (_) {
      return null; // لا أعرف ⇒ المسارُ القديم، لا فراغٌ كاذب
    }
  }

  /// م307/ي-5 — نظيرُ [containsNamePids] يُرجع **الأسماءَ المطبَّعة** نفسَها
  /// كما يحفظها الفهرس (`arNormSql` = `LOWER(TRIM(...))`).
  ///
  /// ولماذا الأسماءُ لا المعرّفات: خريطةُ المرضى مفاتيحُها (اسمٌ|عيادة)، فمن
  /// الاسمِ يُوصَل إلى مجموعاته بفهرسِ أسماءَ مذكَّرٍ عليها (م307) — أمّا
  /// المعرّفُ فيلزمه استعلامٌ ثانٍ ثم ربطٌ، بلا فائدة.
  ///
  /// ونفسُ عقدِ [containsNamePids] حرفياً: `null` تعني «لا أعرف» لا «لا أحد».
  Set<String>? containsNormNames(String? query) {
    final q = arNorm(query ?? '').trim();
    if (q.length < 3) return null;
    try {
      final uid = db.getOwnerUid();
      final ownerSql = uid != null
          ? ' AND ${LocalDb.ownerPredicate('p.')}'
          : '';
      final match = '"${q.replaceAll('"', '""')}"';
      final rows = db.query(
        'SELECT f.norm FROM patients_tri f '
        'JOIN patients p ON p.id = f.pid '
        'WHERE f.norm MATCH ? AND p._deleted = 0$ownerSql',
        uid != null ? [match, uid] : [match],
      );
      return {for (final r in rows) '${r['norm']}'};
    } catch (_) {
      return null;
    }
  }

  /// S2-B — عمودا (id, file_code) لكلِّ مريضٍ حيّ بلا فكِّ الكتلة (لتقرير
  /// الأرقام والمكرَّرات).
  List<Row> fileCodeColumn() {
    final oc = db.ownerClause();
    return db.query(
      'SELECT id, file_code FROM patients WHERE _deleted = 0${oc.sql}',
      oc.params,
    );
  }

  /// S2-B — صفوفُ السجلّ الحيّةُ بمعرّفاتٍ معطاة (بالمفتاح الأوّلي) —
  /// بنفس شكلِ `getAll` (كتلةٌ مفكوكة) لكن لهذه المعرّفات وحدَها.
  List<Row> registryByIds(Iterable<String> ids) {
    final want = {
      for (final i in ids)
        if (i.trim().isNotEmpty) i.trim(),
    }.toList();
    if (want.isEmpty) return const [];
    final oc = db.ownerClause();
    final out = <Row>[];
    for (var i = 0; i < want.length; i += 400) {
      final part = want.sublist(
        i,
        i + 400 > want.length ? want.length : i + 400,
      );
      final ph = part.map((_) => '?').join(',');
      out.addAll([
        for (final r in db.query(
          'SELECT * FROM patients WHERE _deleted = 0 AND id IN ($ph)${oc.sql}',
          [...part, ...oc.params],
        ))
          parseRowDataInPlace(r),
      ]);
    }
    return out;
  }

  /// Batch-load live patient registry rows keyed by `id` (400-id chunks).
  Map<String, Row> getByPatientIds(Iterable<String> ids) {
    final rows = registryByIds(ids);
    if (rows.isEmpty) return const {};
    return {
      for (final r in rows)
        if ('${r['id'] ?? ''}'.isNotEmpty) '${r['id']}': r,
    };
  }

  /// Batch-load live records, prosthetics, and debts by `patient_id` (400-id
  /// chunks), eliminating N+1 queries in scoped landing search maps.
  ({List<Row> records, List<Row> prosthetics, List<Row> debts})
  linkedRowsByPatientIds(Iterable<String> patientIds) {
    final want = {
      for (final i in patientIds)
        if (i.trim().isNotEmpty) i.trim(),
    }.toList();
    if (want.isEmpty) {
      return (
        records: const <Row>[],
        prosthetics: const <Row>[],
        debts: const <Row>[],
      );
    }
    final oc = db.ownerClause();
    final recs = <Row>[];
    final pros = <Row>[];
    final dbts = <Row>[];
    for (var i = 0; i < want.length; i += 400) {
      final part = want.sublist(
        i,
        i + 400 > want.length ? want.length : i + 400,
      );
      final ph = part.map((_) => '?').join(',');
      final params = [...part, ...oc.params];
      for (final r in db.query(
        'SELECT * FROM records WHERE _deleted = 0 AND patient_id IN ($ph)${oc.sql} '
        'ORDER BY date DESC',
        params,
      )) {
        recs.add(parseRowDataInPlace(r));
      }
      for (final r in db.query(
        'SELECT * FROM prosthetics WHERE _deleted = 0 AND patient_id IN ($ph)${oc.sql} '
        'ORDER BY date DESC',
        params,
      )) {
        pros.add(parseRowDataInPlace(r));
      }
      for (final r in db.query(
        'SELECT * FROM debts WHERE _deleted = 0 AND patient_id IN ($ph)${oc.sql} '
        'ORDER BY updated_at DESC',
        params,
      )) {
        dbts.add(parseRowDataInPlace(r));
      }
    }
    return (records: recs, prosthetics: pros, debts: dbts);
  }

  /// Scoped indexed fallback hits when FTS5 trigram / `patient_activity`
  /// search is unavailable — queries `patients` directly with a hard [limit]
  /// instead of falling back to `getAll()` across 3 tables.
  List<({String id, String name})> searchLandingFallbackHits(
    String query, {
    required bool phoneMode,
    int limit = 60,
  }) {
    if (phoneMode) {
      return searchPhoneHits(query, limit: limit) ?? const [];
    }
    final q = arNorm(query).trim();
    if (q.isEmpty) return const [];
    try {
      final oc = db.ownerClause();
      final n = arNormSql('name');
      final rows = db.query(
        'SELECT id, name FROM patients WHERE _deleted = 0 '
        'AND instr($n, ?) > 0${oc.sql} '
        'ORDER BY CASE WHEN $n = ? THEN 0 '
        'WHEN substr($n, 1, ?) = ? THEN 1 ELSE 2 END, '
        'last_visit DESC, id LIMIT ?',
        [q, ...oc.params, q, q.length, q, limit],
      );
      final hits = <({String id, String name})>[
        for (final r in rows) (id: '${r['id']}', name: '${r['name']}'),
      ];
      final act = searchActivityNames(query, limit: limit);
      if (act != null && act.isNotEmpty) {
        final seenNames = {for (final h in hits) h.name.trim()};
        for (final name in act) {
          if (seenNames.add(name.trim())) {
            hits.add((id: '', name: name));
          }
        }
      }
      return hits;
    } catch (_) {
      return const [];
    }
  }

  /// S2-B — صفوفُ السجلّ الحيّةُ التي **اسمُها المطبَّعُ** (`arNorm`) يساوي
  /// المطبَّعَ لـ[name]، حتى مع اسم قصير أو فهرس ثلاثيات غير متاح.
  /// تُستعمل لتضييق قراءةِ الهوية بدل `getAll` (المقارنةُ بالتطبيع كانت في دارت).
  List<Row> registryByNormName(String name) {
    final n = arNorm(name);
    if (n.isEmpty) return const [];
    registerPatientSearchFunctions(db);
    final oc = db.ownerClause();
    // This identity-resolution API promises ALL normalized namesakes. A raw
    // equality fallback (or trigram equality alone) cannot prove completeness
    // for short names, missing indexes, long spaces or Unicode case folding.
    // Normalize the registry name column, never histories or all registry blobs.
    return [
      for (final r in db.query(
        'SELECT patients.* FROM (SELECT rowid AS rid FROM patients WHERE _deleted = 0 '
        'AND $visitNameExpression = ? UNION SELECT rowid FROM patients '
        'WHERE _deleted = 0 AND ($visitNameException) = 1 '
        ') AS candidates CROSS JOIN patients ON patients.rowid = candidates.rid '
        'WHERE p4_registry_name(name) = ?${oc.sql} ORDER BY id',
        [n, n, ...oc.params],
      ))
        parseRowDataInPlace(r),
    ];
  }

  /// Same candidate set as registryByNormName for a bounded page. Only
  /// identity columns are needed to attach native controls to cloud cards.
  Map<String,List<Row>> directoryCandidates(Iterable<String> names) {
    final values = names.map(arNorm).where((n)=>n.isNotEmpty).toSet().toList();
    if (values.isEmpty) return const {};
    registerPatientSearchFunctions(db);
    final owner = db.ownerClause();
    final result = <String,List<Row>>{};
    for (var start=0; start<values.length; start+=200) {
      final part = values.skip(start).take(200).toList();
      final marks = List.filled(part.length,'?').join(',');
      final rows = db.query(
        'SELECT id,name,phone FROM (SELECT rowid AS rid FROM patients WHERE _deleted=0 '
        'AND $visitNameExpression IN ($marks) UNION SELECT rowid FROM patients '
        'WHERE _deleted=0 AND ($visitNameException)=1) AS candidates '
        'CROSS JOIN patients ON patients.rowid=candidates.rid '
        'WHERE p4_registry_name(name) IN ($marks)${owner.sql}',
        [...part,...part,...owner.params],
      );
      for (final row in rows) {
        (result[arNorm('${row['name']}')] ??= []).add(row);
      }
    }
    return result;
  }

  /// Complete local registry candidates for profile identity resolution.
  /// Unlike interactive search this has no result cap: ambiguity must be
  /// determined from the complete owner-scoped normalized-name match set.
  List<Row> profileCandidates(String name) => registryByNormName(name);

  /// S2-B — **أفضلُ [limit] مريضاً يحتوي اسمُهم المقطعَ** مرتَّبين بدرجة
  /// `fuzzyScoreN` (تطابقٌ ثم بادئةٌ ثم احتواء) ثم الاسم — في SQL، فلا
  /// تُنقل آلافُ النتائج إلى دارت لمقطعٍ شائع.
  ///
  /// ≥ 3 أحرف ⇒ فهرسُ الثلاثيات (`patients_tri`)؛ أقلُّ ⇒ `instr` على الفهرس
  /// نفسِه (مسحُ جدولِ المرضى لا السجلات). `null` عند أيِّ إخفاق (محرّكٌ بلا
  /// trigram…) ⇒ المنادي يعود للمسار القديم.
  List<({String id, String name, String norm})>? searchNameHits(
    String? query, {
    int limit = 40,
  }) {
    final q = arNorm(query ?? '').trim();
    if (q.isEmpty) return const [];
    try {
      final uid = db.getOwnerUid();
      final ownerSql = uid != null
          ? ' AND ${LocalDb.ownerPredicate('p.')}'
          : '';
      final tri = q.length >= 3;
      final where = tri ? 'f.norm MATCH ?' : 'instr(f.norm, ?) > 0';
      final bind = tri ? '"${q.replaceAll('"', '""')}"' : q;
      final rows = db.query(
        'SELECT p.id AS id, p.name AS name, f.norm AS norm '
        'FROM patients_tri f JOIN patients p ON p.id = f.pid '
        'WHERE $where AND p._deleted = 0$ownerSql '
        'ORDER BY CASE WHEN f.norm = ? THEN 0 '
        'WHEN substr(f.norm, 1, ?) = ? THEN 1 ELSE 2 END, p.name, p.id '
        'LIMIT ?',
        [bind, ?uid, q, q.length, q, limit],
      );
      return [
        for (final r in rows)
          (id: '${r['id']}', name: '${r['name']}', norm: '${r['norm']}'),
      ];
    } catch (_) {
      return null;
    }
  }

  /// أسماءٌ من `patient_activity` (كلُّ اسمٍ له سجلٌّ فعليٌّ في عيادة، حتى غير
  /// المسجَّل في جدول المرضى — صفوفُ إرثٍ أو مزامنةٌ من تطبيقٍ آخر) يحتوي
  /// اسمُها المطبَّعُ [query]. جدولٌ صغير (صفٌّ لكلِّ مريضٍ×عيادة).
  /// `null` إن لم يُبنَ الجدولُ بعد أو فشل الاستعلام ⇒ المسارُ الكامل.
  List<String>? searchActivityNames(String? query, {int limit = 40}) {
    final q = arNorm(query ?? '').trim();
    if (q.isEmpty) return const [];
    try {
      if (!patientActivityBuilt()) return null;
      final n = arNormSql('name');
      final rows = db.query(
        'SELECT name FROM (SELECT DISTINCT name FROM patient_activity '
        'WHERE creators > 0 OR debts > 0) '
        'WHERE instr($n, ?) > 0 '
        'ORDER BY CASE WHEN $n = ? THEN 0 WHEN substr($n, 1, ?) = ? THEN 1 '
        'ELSE 2 END, name LIMIT ?',
        [q, q, q.length, q, limit],
      );
      return [for (final r in rows) '${r['name']}'];
    } catch (_) {
      return null;
    }
  }

  /// S2-B — مرضى يحتوي هاتفُهم الأرقامَ [digits] (مسحُ جدول المرضى لا
  /// السجلات). `null` عند الإخفاق.
  List<({String id, String name})>? searchPhoneHits(
    String digits, {
    int limit = 60,
  }) {
    final query = normalizeSearchPhone(digits);
    if (query.isEmpty) return const [];
    try {
      registerPatientSearchFunctions(db);
      final oc = db.ownerClause();
      final rows = db.query(
        'SELECT id, name FROM patients WHERE _deleted = 0 '
        'AND (instr(p4_search_phone(phone), ?) > 0 '
        "OR instr(p4_search_phone(CASE WHEN json_valid(data) THEN "
        "CASE WHEN json_type(data, '\$.phone2') IN ('text','integer','real') "
        "THEN json_extract(data, '\$.phone2') END END), ?) > 0)"
        '${oc.sql} ORDER BY last_visit DESC, id LIMIT ?',
        [query, query, ...oc.params, limit],
      );
      return [for (final r in rows) (id: '${r['id']}', name: '${r['name']}')];
    } catch (_) {
      return null;
    }
  }

  /// أرقامُ الملفات للمرضى المشار إليهم في صفوف إدخال اليوم — استعلامٌ
  /// مجمّعٌ بالـIDs حتى لا نُصدر استعلاماً لكل صف.
  Map<String, String> fileCodesByIds(Iterable<String> patientIds) {
    final ids = patientIds
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toSet()
        .toList();
    if (ids.isEmpty) return const {};
    final out = <String, String>{};
    final uid = db.getOwnerUid();
    final ownerSql = uid != null ? ' AND ${LocalDb.ownerPredicate()}' : '';
    for (var start = 0; start < ids.length; start += 400) {
      final chunk = ids.skip(start).take(400).toList();
      final marks = List.filled(chunk.length, '?').join(',');
      try {
        final rows = db.query(
          'SELECT id, file_code FROM patients '
          'WHERE (_deleted = 0 OR _deleted IS NULL) AND id IN ($marks)$ownerSql',
          [...chunk, ?uid],
        );
        for (final row in rows) {
          final id = '${row['id'] ?? ''}';
          final code = '${row['file_code'] ?? ''}'.trim();
          if (id.isNotEmpty && code.isNotEmpty) out[id] = code;
        }
      } catch (_) {
        // رقم الملف تحسيني في دفتر اليوم؛ فشل الاستعلام لا يمنع عرض الدخل.
      }
    }
    return out;
  }

  /// م383 — **المرضى الحاملون رقمَ الملفِّ هذا بالضبط**.
  ///
  /// ## لماذا تُرجع قائمةً لا صفّاً واحداً
  ///
  /// لاحقةُ الجهاز تُقلّل التصادمَ ولا تُلغيه (حرفان = 529 احتمالاً). فلو
  /// أعادت هذه المفردةُ «أوّلَ مطابق» لفتحت **ملفَّ مريضٍ خاطئ** في اليوم
  /// الذي يقع فيه التصادم — وهو أسوأُ عطبٍ ممكنٍ في هذه الميزة كلِّها.
  ///
  /// ⇒ تُرجع **كلَّ** المطابقين، وعلى الواجهة أن تعرضهم حين يزيدون على واحد.
  ///
  /// والبحثُ **مطابقةٌ تامّةٌ** لا احتواء: رقمُ ملفٍّ ليس اسماً يُبحث بمقطعٍ
  /// منه، و`102AB` يجب ألّا يطابق `1102AB`.
  List<Row> byFileCode(String? code) {
    final c = (code ?? '').trim().toUpperCase();
    if (c.isEmpty) return const [];
    try {
      final uid = db.getOwnerUid();
      final ownerSql = uid != null ? ' AND ${LocalDb.ownerPredicate()}' : '';
      return db.query(
        'SELECT * FROM patients '
        'WHERE file_code = ? AND _deleted = 0$ownerSql',
        uid != null ? [c, uid] : [c],
      );
    } catch (_) {
      return const [];
    }
  }

  /// م383 — أعلى تسلسلٍ مُنح في هذا الحساب، أو `null` إن لم يُمنح رقمٌ بعد.
  ///
  /// 🔴 **يشمل المحذوفين عمداً**: رقمُ مريضٍ حُذف ملفُّه **لا يُعاد منحُه**.
  /// لو أُعيد لصارت لاصقةٌ مطبوعةٌ قديمةٌ في يد مريضٍ تفتح ملفَّ مريضٍ آخر —
  /// والورقُ المطبوعُ لا يُستدعى من الجيوب.
  int? highestFileCodeSeq() {
    try {
      final uid = db.getOwnerUid();
      final ownerSql = uid != null ? ' AND ${LocalDb.ownerPredicate()}' : '';
      final rows = db.query(
        'SELECT file_code FROM patients '
        'WHERE file_code IS NOT NULL AND file_code <> \'\'$ownerSql',
        uid != null ? [uid] : const [],
      );
      int? best;
      for (final r in rows) {
        final parts = parseFileCode(normalizeFileCode('${r['file_code']}'));
        if (parts == null) continue;
        if (best == null || parts.seq > best) best = parts.seq;
      }
      // T2: السجلُّ المحلّيُّ قد يكون جزئياً ⇒ لا يقلّ عن أعلى رقمٍ على الخادم.
      int? floor;
      try {
        floor = int.tryParse('${getMetaValue(db, fileCodeFloorKey) ?? ''}');
      } catch (_) {}
      if (floor != null && (best == null || floor > best)) best = floor;
      return best;
    } catch (_) {
      return null;
    }
  }

  /// م383 — هل الرقمُ مأخوذٌ **بأيِّ حال**، حتى على ملفٍّ محذوف؟
  ///
  /// يختلف عن [byFileCode] عمداً: ذاك للبحث (فلا يُظهر المحذوفين)، وهذا
  /// للمنح (فلا يمنح رقمَ محذوفٍ لأنّ بطاقتَه المطبوعةَ ما زالت في جيبٍ ما).
  bool fileCodeTaken(String code) {
    try {
      final uid = db.getOwnerUid();
      final ownerSql = uid != null ? ' AND ${LocalDb.ownerPredicate()}' : '';
      // م418 — رقم ملفٍّ محذوفٍ **حرٌّ**: بطاقته المطبوعة لا تفتح أحداً (البحث
      // يفلتر _deleted=0)، فلا معنى لحجزه إلى الأبد. يُتحرر لملف جديد.
      final rows = db.query(
        'SELECT 1 FROM patients WHERE file_code = ? AND _deleted = 0$ownerSql LIMIT 1',
        uid != null ? [code, uid] : [code],
      );
      return rows.isNotEmpty;
    } catch (_) {
      // 🔴 عند تعذُّرِ القراءة نقول «مأخوذ» لا «حرّ»: منحُ رقمٍ مكرَّرٍ أسوأُ
      //  من تخطّي رقمٍ حرّ، فالأرقامُ لا تنفد والملفَّ الخاطئ يُفتح مرّة.
      return true;
    }
  }

  /// م383 — **يمنح المريضَ رقمَ ملفٍّ إن لم يكن له واحد، ويعيده.**
  ///
  /// ## خاصّيّتان تُحدّدان صحّةَ هذه المفردة
  ///
  /// ١. **لا تمنح رقماً ثانياً أبداً.** من له رقمٌ يُعاد رقمُه كما هو مهما
  ///    تكرّر النداء — فإعادةُ فتحِ الملفِّ أو طبعُ البطاقة مرّةً ثانيةً
  ///    **لا تولّد رقماً جديداً**. ولولا ذلك لحمل المريضُ بطاقتين.
  ///
  /// ٢. **عدمُ التكرار مصدرُه [highestFileCodeSeq] لا الحلقة.** المرشَّحُ
  ///    هو «أعلى تسلسلٍ موجودٍ + ١» — وأعلى الموجودِ يشمل **المحذوفين**،
  ///    فالرقمُ الجديدُ أعلى من كلِّ رقمٍ مُنح على هذا الجهاز، ولا يمكن أن
  ///    يكون مأخوذاً.
  ///
  ///    🔴 **وقُيس أنّ فرعَ [fileCodeTaken] أدناه غيرُ قابلٍ للبلوغ اليوم**
  ///    من هذا المسار (لا يوجد صفٌّ عند «الأعلى + ١» لأنّ الأعلى هو الأعلى).
  ///    أربعةُ شواهدَ سالبةٍ عليه **لم تسقط**، فصُحّح الادّعاءُ ولم يُضعَّف
  ///    الاختبار. ويبقى الفحصُ **شبكةَ انحدار**: لو رشّح أحدٌ يوماً المحذوفين
  ///    من [highestFileCodeSeq] لعاد التكرارُ ممكناً، وعندها يمسكه هذا
  ///    الفحص. والدالّةُ نفسُها مُختبَرةٌ مباشرةً.
  ///
  /// تُعيد `null` إن لم يوجد المريضُ أو تعذّر إيجادُ رقمٍ حرّ.
  String? assignFileCode(
    String patientId, {
    required String fingerprint,
    int maxTries = 64,
  }) {
    final row = getById(patientId);
    if (row == null) return null;

    final existing = normalizeFileCode('${row['file_code'] ?? ''}');
    if (existing != null) return existing;

    final suffix = fileCodeSuffixFor(fingerprint);
    var seq = highestFileCodeSeq();

    for (var i = 0; i < maxTries; i++) {
      final candidate = nextFileCode(highestSeq: seq, suffix: suffix);
      if (!fileCodeTaken(candidate.code)) {
        updateLocal(patientId, {'file_code': candidate.code});
        return candidate.code;
      }
      seq = candidate.seq; // مأخوذ ⇒ الذي يليه
    }
    return null;
  }

  /// م384 — **الترقيمُ التلقائيّ**: يمنح كلَّ ملفٍّ بلا رقمٍ رقمَه.
  ///
  /// ## لماذا اكتساحٌ لا منحٌ عند الإنشاء
  ///
  /// المريضُ في هذا التطبيق **لا يُنشأ بشاشةٍ خاصّة** — يولد صفُّه ضمنياً عند
  /// أوّلِ حفظِ سجلٍّ، **داخل معاملةٍ تُكتب فيها أرقامٌ مالية** (`record_saver`).
  /// فحقنُ منحِ الرقم هناك يضع كتابةً غيرَ مالية في مسار المال، وأيُّ استثناءٍ
  /// منها يُسقط المعاملةَ **فيضيع المبلغ**. والقاعدةُ الأولى في هذا المشروع
  /// أنّ رقماً مالياً لا يتغيّر بقرش.
  ///
  /// ⇒ الاكتساحُ يجري **بعد** المعاملة لا داخلَها. والنتيجةُ عند المالك هي
  /// المطلوبةُ حرفياً: **كلُّ ملفٍّ يحمل رقماً بلا أن يضغط أحدٌ زرّاً** — ولا
  /// قرشَ في مسار المال يمسّه هذا العمل.
  ///
  /// ## وهو نفسُه علاجُ الملفّات القديمة
  ///
  /// الملفُّ القديمُ بلا رقمٍ والملفُّ الجديدُ بلا رقمٍ **حالةٌ واحدةٌ** لهذا
  /// الاستعلام: `file_code IS NULL OR file_code = ''`. فمطلبان بميكانيزمٍ
  /// واحدٍ لا اثنين — ولا مسارَ ترحيلٍ لمرّةٍ واحدةٍ يُنسى صيانتُه.
  ///
  /// ## ثلاثُ خصائصَ تُحدّد صحّتَها
  ///
  /// ١. **متكرّرةُ الأمان**: نداؤها مرّتين لا يمنح رقماً ثانياً لأحد — من له
  ///    رقمٌ لا يظهر في الاستعلام أصلاً.
  /// ٢. **التسلسلُ يُحسب مرّةً واحدةً** ويُزاد في الذاكرة. ولو نُوديت
  ///    [assignFileCode] لكلِّ مريضٍ لأعادت مسحَ الجدول كلِّه في كلِّ مرّة
  ///    (تربيعيّة) — فعيادةٌ بألفَي مريضٍ تُجمِّد التطبيق.
  /// ٣. 🔴 **تتوقّف بهدوءٍ في وضع القراءة**: الحسابُ المنتهيُّ يرمي
  ///    [SubscriptionReadOnlyException] من منفذ الكتابة، ولو تُركت لصعدت إلى
  ///    الواجهة **فأُغلقت الشاشةُ على مريضٍ ينتظر**. فالمنحُ تحسينُ راحةٍ لا
  ///    ضرورةَ عملٍ ⇒ يُهجر صامتاً ويُستأنف عند التجديد.
  ///
  /// [limit] سقفُ الدفعة. ويعيد عددَ ما مُنح.
  ///
  /// 🔴 **م387 — رُفع من 200 إلى 5000، وهذا قياسٌ لا تخمين.**
  ///
  /// كان 200 «حتى لا يُثقل الإقلاع». والقياسُ عند المالك: **1580 مريضاً**
  /// ⇒ ثمانيةُ جلساتِ دخولٍ لإكمال الترقيم. و«ميزةٌ تلقائيةٌ تحتاج ثمانيَ
  /// جلسات» ليست تلقائيةً بأيِّ معنًى مفيد — وهو ما رآه المالكُ فعلاً.
  ///
  /// وثلاثةُ أسبابٍ تجعل الرفعَ آمناً:
  ///  ① الحلقةُ **لا تمسح الجدولَ لكلِّ صفّ** — «الأعلى» يُحسب مرّةً واحدةً
  ///    ويُزاد في الذاكرة ⇒ الكلفةُ خطّيةٌ لا تربيعية.
  ///  ② صارت تجري في **نبضةِ ما بعد المزامنة** لا في مسار الرسم، وتلك
  ///    تجري أصلاً بعد دمجِ مئاتِ الصفوف.
  ///  ③ ومتكرّرةُ الأمان: النداءُ الثاني يجد صفراً فيخرج فوراً — فالكلفةُ
  ///    تُدفع **مرّةً واحدةً في عمر الحساب** لا في كلِّ دورة.
  ///
  /// والسقفُ يبقى موجوداً لا يُلغى: حسابٌ بمئاتِ الآلاف يبقى محكوماً،
  /// وتكملُ البقيّةُ في الدورة التالية بلا أن تتوقّف الميزةُ عند أحد.
  ///
  /// 🔴 **م390 — تُعيد حصيلةً لا عدداً واحداً.** بلاغُ المالك المقيس بصورة:
  /// الشاشةُ تكتب «ملفات بلا رقم: 1010» ثمّ تقول «كل الملفات لها أرقام —
  /// لا شيء ينتظر». والسبب أنّ هذه المفردةَ كانت تُعيد **صفراً** في ثلاث
  /// حالاتٍ مختلفةٍ تماماً: لا شيءَ ينتظر · وضعُ القراءة صدَّها · وكلُّ
  /// الصفوف عصيّة. فقرأ المُنادي الصفرَ على أنه «تمّ» — وهو ادّعاءٌ كاذب.
  /// ⇒ الفصلُ هنا في المصدر، والرسالةُ عند المُنادي تُبنى على الحصيلة.
  FileCodeSweep assignMissingFileCodes({
    required String fingerprint,
    int limit = 5000,
  }) {
    const empty = (granted: 0, blocked: 0, readOnly: false);
    if (limit <= 0) return empty;
    final List<Row> pending;
    try {
      final uid = db.getOwnerUid();
      final ownerSql = uid != null ? ' AND ${LocalDb.ownerPredicate()}' : '';
      pending = db.query(
        'SELECT id FROM patients '
        "WHERE (file_code IS NULL OR file_code = '') "
        'AND _deleted = 0$ownerSql LIMIT ?',
        uid != null ? [uid, limit] : [limit],
      );
    } catch (_) {
      return empty; // قراءةٌ متعذّرة ⇒ لا منحَ. لا يُعطَّل غيرُه.
    }
    if (pending.isEmpty) return empty;

    final suffix = fileCodeSuffixFor(fingerprint);
    var seq = highestFileCodeSeq(); // مرّةً واحدةً — لا في الحلقة.
    var granted = 0;
    var blocked = 0;

    for (final r in pending) {
      final id = '${r['id'] ?? ''}';
      if (id.isEmpty) continue;
      final candidate = nextFileCode(highestSeq: seq, suffix: suffix);
      seq = candidate.seq;
      try {
        updateLocal(id, {'file_code': candidate.code});
        granted++;
      } on SubscriptionReadOnlyException {
        // وضعُ القراءة: يُهجر الاكتساحُ كلُّه — لا صفٌّ بعده سينجح.
        return (
          granted: granted,
          blocked: pending.length - granted,
          readOnly: true,
        );
      } catch (_) {
        // صفٌّ عصيٌّ (عيادةٌ غيرُ مفعّلةٍ مثلاً) ⇒ يُتخطّى ولا يُوقف الدفعة،
        // **ويُعدّ** — فصفرُ الممنوحِ مع عصيٍّ ليس «لا شيء ينتظر».
        blocked++;
        continue;
      }
    }
    return (granted: granted, blocked: blocked, readOnly: false);
  }

  /// م388 — **يمنح المريضَ رقماً يختاره المالكُ بنفسه** (لا رقماً تلقائياً).
  ///
  /// ## لماذا لزمت مفردةٌ مستقلّةٌ عن [assignFileCode]
  ///
  /// تلك تمنح **الرقمَ التالي في التسلسل** ولا تقبل رقماً معطًى، وترفض
  /// المنحَ لمن له رقمٌ سلفاً. ومطلبُ المالك مختلفٌ في الاثنين:
  ///  • عنده بطاقاتٌ **مطبوعةٌ سلفاً** بأرقامٍ يريد ربطَها بمرضاها.
  ///  • ويريد **تعديلَ** رقمٍ قائمٍ («يمكن تعديل الكود لسبب»).
  ///
  /// 🔴 وتُعيد سببَ الرفضِ لا `bool`: «الصيغةُ خطأ» و«الرقمُ مأخوذٌ لمريضٍ
  /// آخر» و«لا مريضَ بهذا الاسم» ثلاثةُ أخطاءٍ **مختلفةُ العلاج**، ودمجُها
  /// في «فشل» يجعل المالكَ يجرّب عشواءً.
  SetFileCodeOutcome setFileCodeManually(
    String patientId,
    String rawCode, {
    String? expectedCurrentCode,
    bool requireExpectedCurrent = false,
  }) {
    final code = normalizeFileCode(rawCode);
    if (code == null) return SetFileCodeOutcome.badFormat;

    final row = getById(patientId);
    if (row == null || '${row['id'] ?? ''}' != patientId) {
      return SetFileCodeOutcome.noSuchPatient;
    }

    final current = normalizeFileCode('${row['file_code'] ?? ''}');
    if (requireExpectedCurrent &&
        current != normalizeFileCode(expectedCurrentCode)) {
      return SetFileCodeOutcome.stale;
    }
    if (current == code) return SetFileCodeOutcome.unchanged;

    // م418 — الرقم المحذوف يُتحرر: fileCodeTaken يستثني المحذوفين. لكن نكشف
    // «كان لملف محذوف» ليعيده المنادي بحذر — بطاقة المحذوف المطبوعة قد تفتح
    // هذا الملف الجديد إن مُسحت.
    var freedFromDeleted = false;
    if (fileCodeTaken(code)) {
      // ...إلا إن كان الحاملُ **هو هذا المريضُ نفسُه** في صفٍّ محذوف: مالكٌ
      //  حذف ملفاً ثمّ أعاد إنشاءه بالاسم نفسِه له الحقُّ في رقمِه القديم.
      var onlySelf = false;
      try {
        final uid = db.getOwnerUid();
        final ownerSql = uid != null ? ' AND ${LocalDb.ownerPredicate()}' : '';
        final holders = db.query(
          'SELECT DISTINCT id FROM patients WHERE file_code = ?$ownerSql',
          uid != null ? [code, uid] : [code],
        );
        onlySelf = holders.length == 1 && '${holders.first['id']}' == patientId;
      } catch (_) {
        onlySelf = false; // تعذّرت القراءةُ ⇒ نقول «مأخوذ» لا «حرّ».
      }
      if (!onlySelf) return SetFileCodeOutcome.taken;
    } else {
      // الرقم حرٌّ الآن — لكن هل كان لملفٍّ محذوف؟ نكشفه للتحذير.
      try {
        final uid = db.getOwnerUid();
        final ownerSql = uid != null ? ' AND ${LocalDb.ownerPredicate()}' : '';
        final deletedHolder = db.queryFirst(
          'SELECT 1 FROM patients WHERE file_code = ? AND _deleted = 1$ownerSql LIMIT 1',
          uid != null ? [code, uid] : [code],
        );
        freedFromDeleted = deletedHolder != null;
      } catch (_) {
        freedFromDeleted = false; // تعذّر الكشف ⇒ نمضي بلا تحذير.
      }
    }

    try {
      updateLocal(patientId, {'file_code': code});
    } on SubscriptionReadOnlyException {
      return SetFileCodeOutcome.readOnly;
    } catch (_) {
      return SetFileCodeOutcome.writeFailed;
    }
    // م418 — التحرير من محذوفٍ يتقدّم على assigned/replaced ليُعرض التحذير.
    if (freedFromDeleted) return SetFileCodeOutcome.freedFromDeleted;
    return current == null
        ? SetFileCodeOutcome.assigned
        : SetFileCodeOutcome.replaced;
  }

  /// م392 — المرضى الذين يبدأ رقمُ ملفِّهم بـ[prefix] — **لاقتراحاتِ البحث**.
  ///
  /// 🔴 وتُعيد **كلَّ** المطابقين بلا توحيد: مطلبُ المالك «مرات يكون مكرر»،
  /// فإخفاءُ الثاني يجعله يفتح ملفاً ويظنّه الوحيد. والحدُّ [limit] يمنع
  /// قائمةً لا تنتهي حين يكتب رقماً قصيراً.
  List<Row> byFileCodePrefix(String prefix, {int limit = 25}) {
    final pfx = normalizeLocalFileCodePrefix(prefix.trim());
    if (pfx.isEmpty) return const [];
    try {
      registerPatientSearchFunctions(db);
      final uid = db.getOwnerUid();
      final ownerSql = uid != null ? ' AND ${LocalDb.ownerPredicate()}' : '';
      // ⚠️ تُهرَّب محارفُ LIKE: مريضٌ رقمُه يحوي `%` مستحيلٌ بصيغتنا، لكنّ
      //  الإفلاتَ من التهريب عادةٌ سيّئةٌ تُورث.
      final esc = escapeLikePattern(pfx);
      return db.query(
        'SELECT * FROM patients '
        "WHERE p4_search_code(file_code) LIKE ? ESCAPE '\\' AND _deleted = 0$ownerSql "
        'ORDER BY p4_search_code(file_code), id LIMIT ?',
        uid != null ? ['$esc%', uid, limit] : ['$esc%', limit],
      );
    } catch (_) {
      return const [];
    }
  }

  /// م388 — **الأرقامُ التي يحملها أكثرُ من مريضٍ واحد** — إخبارٌ لا حسم.
  ///
  /// ## لماذا يقع التكرارُ أصلاً
  ///
  /// لاحقةُ الجهاز تُقلّل التصادمَ ولا تُلغيه (٥٢٩ احتمالاً)، وجهازان
  /// مقطوعان عن الشبكة قد يمنحان الرقمَ نفسَه. ويقع أيضاً حين يُدخل المالكُ
  /// رقماً يدوياً على جهازٍ ويصل من جهازٍ آخرَ رقمٌ مثلُه.
  ///
  /// 🔴 **ولا دمجَ ولا حسمَ هنا إطلاقاً** — قرارُ المالك: «دون دمجٍ تلقائيٍّ
  /// للملفّات». فوظيفةُ هذه الدالّةِ **أن يرى المالكُ الحالاتَ** فيقرّر هو.
  /// والدمجُ مرحلةٌ لاحقةٌ مستقلّةٌ بتأكيدِه وبقابليّةِ فكّ.
  ///
  /// تُعيد: الرقمَ ← أسماءَ حاملِيه (اثنان أو أكثر)، مرتَّبةً بالرقم فيبقى
  /// الترتيبُ ثابتاً بين العروض فلا تتراقص القائمةُ أمام المالك.
  Map<String, List<String>> duplicateFileCodes() {
    try {
      final uid = db.getOwnerUid();
      final ownerSql = uid != null ? ' AND ${LocalDb.ownerPredicate()}' : '';
      final rows = db.query(
        'SELECT id, file_code, name, phone FROM patients '
        "WHERE file_code IS NOT NULL AND file_code <> '' "
        'AND _deleted = 0$ownerSql',
        uid != null ? [uid] : const [],
      );
      // 🔴 **التمايزُ بالمعرّفِ لا بالاسم — تصحيحُ خطأٍ منّي كشفه شاهدٌ سالب.**
      //  كتبتُ أوّلاً توحيداً بالأسماء بحجّةِ «صفّان لمريضٍ واحدٍ ليسا
      //  تعارضاً». والقياسُ أظهر العكس: مع هويّةِ الهاتف يكون **للسميَّين**
      //  صفّان بمعرّفَين (`p:091:سالم` و`p:092:سالم`) — وهما مريضان
      //  مختلفان. فتوحيدُ الأسماء كان **سيُخفي تعارضاً حقيقياً** بين سميَّين
      //  يتقاسمان رقماً، وهو بعينه أخطرُ ما يريد المالكُ رؤيته.
      //  والمعرّفُ فريدٌ في الجدول ⇒ التمايزُ به قاطعٌ بلا اجتهاد.
      final byCode = <String, Map<String, ({String name, String phone})>>{};
      for (final r in rows) {
        final c = normalizeFileCode('${r['file_code']}');
        if (c == null) continue;
        final id = '${r['id'] ?? ''}';
        final n = '${r['name'] ?? ''}'.trim();
        if (id.isEmpty || n.isEmpty) continue;
        (byCode[c] ??= {})[id] = (name: n, phone: '${r['phone'] ?? ''}'.trim());
      }
      final out = <String, List<String>>{};
      for (final e in byCode.entries) {
        if (e.value.length < 2) continue;
        // ⚠️ وحين يتشابه الاسمُ بين حاملَين تُلحق آخرُ أربعةٍ من الهاتف:
        //  «سالم · سالم» لا يُميّز شيئاً أمام المالك، فيُظنّ عرضاً مكرّراً.
        final names = e.value.values.map((v) => v.name).toList();
        final labels = <String>[];
        for (final v in e.value.values) {
          final same = names.where((n) => n == v.name).length > 1;
          final tail = v.phone.length > 4
              ? v.phone.substring(v.phone.length - 4)
              : v.phone;
          labels.add(same && tail.isNotEmpty ? '${v.name} ($tail)' : v.name);
        }
        labels.sort();
        out[e.key] = labels;
      }
      final keys = out.keys.toList()..sort();
      return {for (final k in keys) k: out[k]!};
    } catch (_) {
      return const {};
    }
  }

  /// م309/ي-8 — **صفوفُ ترتيبٍ نحيفةٌ لعيادةٍ واحدة**: الاسمُ والتاريخُ
  /// و`_activityAt` **خامّةً**، بلا فكِّ كتلةٍ ولا بناءِ مجمِّعات.
  ///
  /// ## لماذا هكذا بالضبط
  ///
  /// م308 أسقط جدولَ المرضى مصدراً للترتيب (عمودٌ يتقادم · صفٌّ لكلِّ اسمٍ
  /// لا لكلِّ عيادة · والفرزُ الافتراضيُّ لا عمودَ له · والدَّينُ يُنشئ
  /// مجموعةً). فالمصدرُ الصحيحُ **صفوفُ العيادة نفسُها**.
  ///
  /// 🔴 **ولا يُحسب مفتاحُ الترتيب هنا**: تُرجَع الحقولُ الخامّةُ ويحسبها
  /// `activityKeyOf` في Dart — **الدالّةُ نفسُها** التي يستعملها
  /// `buildPatientMap` ⇒ فلا صيغتان تفترقان.
  ///
  /// ⚠️ **واختلافُ الجدولين مقصودٌ في الكود لا سهو**: `records` عمودُه
  /// `clinic`، و`prosthetics` **لا عمودَ عيادةٍ فيه** (عمودُه `clinic_id`
  /// وقيمةُ العرض في الكتلة) ⇒ فمرشِّحُ العيادةِ يختلف بينهما. وهذا ما
  /// أسقط فكرةَ «مسحِ الأعمدة» أصلاً (م308/ب).
  ///
  /// و**الديونُ تدخل بأسمائها**: الدَّينُ يُنشئ مجموعةً في
  /// `buildPatientMap`، ومجموعتُه بلا نشاطٍ (حلقةُ الديون لا تمسّ
  /// `lastActivity`) ⇒ مفتاحُها صفرٌ فتأتي في الآخر. فلو أُسقطت أسماؤها
  /// **نقص مريضٌ من القائمة** — لا تأخّر ترتيبه فقط.
  ///
  /// ══ ف4/الديون — 🔴 **الدَّينُ وحدَه لا يُنشئ بطاقة** (إصلاحُ الجذر) ══
  ///
  /// بلاغُ «بطاقةُ مريضٍ بصفر»: دَينٌ يتيمٌ غيرُ مسدَّدٍ (أصلُه غيرُ محليّ)
  /// كان يُدخل اسمَه هنا ⇒ بطاقةٌ إجماليُّها `paidAmount = 0`. فصار الاسمُ
  /// **يُنشئه** صفٌّ من ثلاثة فقط:
  ///   • سجلٌّ في العيادة **ليس دفعةَ دَين** (`isDebtPayment = 0`)،
  ///   • أو تركيبةٌ في العيادة،
  ///   • أو دَينٌ في العيادة **لمريضٍ له صفٌّ حيٌّ في جدول المرضى** —
  ///     وهذا يحفظ ديونَ ما قبل م308 المستقلّة (دَينٌ مُدخَلٌ يدوياً بلا سجل)
  ///     لمن له ملفٌّ مسجَّل.
  /// ودفعاتُ الديون والديونُ اليتيمةُ **تبقى في حسابِ مفتاحِ النشاط** لاسمٍ
  /// أنشأه غيرُها (فلا يتغيّر ترتيبُ أحدٍ قائم) لكنها **لا تُنشئ اسماً**.
  ///
  /// ⚠️ **وتسجيلُ المريض بالاسمِ لا بالعيادة — عمداً**: م308 نفسُه وثّق أنّ
  /// جدولَ المرضى «صفٌّ لكلِّ اسمٍ لا لكلِّ عيادة» و`clinic_id` فيه أوّلُ
  /// عيادةٍ رآها فقط. فاشتراطُ تطابقِ العيادة كان سيُخفي ديناً قديماً مستقلّاً
  /// لمريضٍ مسجَّلٍ في عيادةٍ أخرى — وهو بعينه ما طُلب حفظُه.
  List<({String name, Object? date, Object? activityAt})> clinicOrderRows(
    String clinic,
  ) {
    final oc = db.ownerClause();
    final out = <({String name, Object? date, Object? activityAt})>[];
    // ف4 — الأسماءُ التي أنشأها صفٌّ «مُنشِئ» (انظر أعلاه).
    final creators = <String>{};
    const nameX = "json_extract(data, '\$.name')";
    const clinicX = "json_extract(data, '\$.clinic')";
    const actX = "json_extract(data, '\$._activityAt')";
    // ف4 — الدَّينُ مُنشِئٌ فقط لاسمٍ مسجَّلٍ في جدول المرضى (حيّ).
    final regX =
        'CASE WHEN TRIM($nameX) IN '
        '(SELECT TRIM(name) FROM patients WHERE _deleted = 0${oc.sql}) '
        'THEN 1 ELSE 0 END';
    for (final (table, clinicExpr, withActivity) in const [
      ('records', 'clinic', true),
      ('prosthetics', clinicX, true),
      // الدَّينُ يُنشئ مجموعةً ولا يمسّ `lastActivity` ⇒ مفتاحُه صفر.
      ('debts', clinicX, false),
    ]) {
      final creatorX = switch (table) {
        'records' =>
          'CASE WHEN COALESCE(isDebtPayment, 0) = 0 '
              'THEN 1 ELSE 0 END',
        'prosthetics' => '1',
        _ => regX,
      };
      final cols = withActivity
          ? 'date d, $actX a, $creatorX c'
          : 'NULL d, NULL a, $creatorX c';
      final rows = db.query(
        'SELECT $nameX nm, $cols '
        'FROM $table WHERE _deleted = 0 AND $clinicExpr = ?${oc.sql}',
        [
          // معاملاتُ استعلامِ التسجيل الفرعيّ تسبق `WHERE` نصّياً.
          if (table == 'debts') ...oc.params,
          clinic,
          ...oc.params,
        ],
      );
      for (final r in rows) {
        final nm = '${r['nm'] ?? ''}'.trim();
        if (nm.isEmpty) continue;
        if ('${r['c'] ?? 0}' == '1') creators.add(nm);
        out.add((name: nm, date: r['d'], activityAt: r['a']));
      }
    }
    // ف4 — يبقى كلُّ صفٍّ لاسمٍ مُنشَأ (فيدخل نشاطُ دفعاته في مفتاحه كما
    // كان)، ويسقط اسمٌ لا مُنشِئَ له أصلاً.
    return [
      for (final r in out)
        if (creators.contains(r.name)) r,
    ];
  }

  /// م472-بطء (إصلاح ٢) — **أسماءُ العيادة مرتَّبةً في SQL** بدل جلب كل صفوف
  /// العيادة إلى دارت ثم فرزها.
  ///
  /// ## لماذا
  /// `clinicOrderRows`+`activityPageNames` تُنزّل **كل** صفوف العيادة إلى دارت
  /// (45 ألف سجلّاً في الحساب الكبير) ثم تبني خريطةً وتفرزها — في **كل** نبضة
  /// بيانات. وهذا هو ثقلُ قائمة المرضى. لكن **المعروضُ صفحةٌ واحدة (20 اسماً)**،
  /// ولا حاجةَ لتمرير الكل إلى دارت.
  ///
  /// ## التكافؤ — **بنفس المفتاح حرفياً**
  /// `activityKeyOf`: أقصى `_activityAt`، وإلا تاريخُ الصفّ (ميلي ثانية).
  /// و`compareByActivity`: المفتاحُ تنازلاً ثم الاسمُ تصاعداً. وهذا ما تحسبه
  /// الجملةُ أدناه (`MAX` لكلِّ اسم · `ORDER BY ma DESC, nm ASC`) — والتفاعلُ
  /// يثبته اختبارُ تكافؤٍ على بياناتٍ عدائية.
  ///
  /// 🔴 **ولا مصدرَ حقيقةٍ ثانٍ**: لا جدولَ مُصان — قراءةٌ محسوبةٌ من الجداول
  /// نفسِها في كل نداء (فلا تقادم). المكسبُ: صفرُ تخصيصٍ لمصفوفةِ العيادة في
  /// دارت وصفرُ فرزٍ في دارت (C يفعل الاثنين).
  ///
  /// ⚠️ **المقيَّد**: `debts` عمودُ عيادتها في الكتلة (`$.clinic`) ولا عمودَ
  /// `date` لها ⇒ تاريخُها/نشاطُها صفرٌ (كما في `clinicOrderRows` تماماً).
  ///
  /// ف4/الديون — **وقاعدةُ «المُنشِئ» نفسُها** (انظر [clinicOrderRows]):
  /// العمودُ `c` = 1 لصفٍّ يُنشئ الاسم، و`HAVING MAX(c) = 1` يُسقط اسماً لم
  /// يُنشئه شيء — والنشاطُ (`MAX(a)`) يبقى على **كلِّ** صفوف الاسم كما كان.
  List<String> clinicOrderedNames(String clinic) {
    // S2-B — من جدول النشاط المُصان (مسحُ فهرسٍ مغطٍّ) لا من مسح الجداول.
    // أيُّ إخفاقٍ (جدولٌ غيرُ موجود) ⇒ المسحُ القديمُ حرفياً.
    try {
      return _activityNames(clinic, limit: null);
    } catch (_) {
      return clinicOrderedNamesScan(clinic);
    }
  }

  /// S2-B — شرطُ «يوجد مُنشِئ» على صفِّ `patient_activity` (قاعدةُ المالك:
  /// الدَّينُ وحدَه لا يُنشئ بطاقةً إلا لمريضٍ مسجَّلٍ في جدول المرضى).
  String _activityEligible(String alias, OwnerClause oc) =>
      '($alias.creators > 0 OR ($alias.debts > 0 AND EXISTS ('
      'SELECT 1 FROM patients p WHERE p.name = $alias.name '
      'AND p._deleted = 0${oc.sql.replaceAll('owner_uid', 'p.owner_uid')})))';

  /// يُعيد حسابَ المجموعات المعلَّمة `stale` (مُقطَّعاً). رخيصٌ حين لا شيء.
  void refreshPatientActivity() {
    final pending = db.queryFirst(
      'SELECT 1 AS x FROM patient_activity WHERE stale = 1 LIMIT 1',
    );
    if (pending == null) return;
    for (var guard = 0; guard < 10000; guard++) {
      for (final stmt in refreshStaleSql(limit: 2000)) {
        db.execute(stmt);
      }
      if (db.queryFirst(
            'SELECT 1 AS x FROM patient_activity '
            'WHERE stale = 1 LIMIT 1',
          ) ==
          null) {
        return;
      }
    }
  }

  /// FX2 — البناءُ الأوّلُ المؤجَّل (بعد أول إطار) في معاملةٍ واحدة ثم العلم.
  /// يُرجع true إن بُني الآن. لا يفعل شيئاً إن كان مبنياً. أيُّ إخفاقٍ ⇒
  /// ROLLBACK ويبقى الاحتياطُ بالمسح (يُعاد المحاولةُ في الإقلاع التالي).
  bool ensurePatientActivityBuilt() {
    if (patientActivityBuilt()) return false;
    try {
      db.execute('BEGIN');
      try {
        for (final stmt in rebuildSql()) {
          db.execute(stmt);
        }
        db.execute(
          "INSERT OR REPLACE INTO metadata(key, value) VALUES (?, '1')",
          [patientActivityFlag],
        );
        db.execute('COMMIT');
      } catch (_) {
        db.execute('ROLLBACK');
        rethrow;
      }
      _activityBuiltCache = true;
      return true;
    } catch (_) {
      return false;
    }
  }

  /// يعيد بناءَ `patient_activity` من الصفر (إصلاحٌ/اختبار).
  void rebuildPatientActivity() {
    for (final stmt in rebuildSql()) {
      db.execute(stmt);
    }
  }

  bool _activityBuiltCache = false;

  /// FX2 — هل بُني `patient_activity` من الصفر (علمُ [patientActivityFlag])؟
  /// قبل ذلك (أو إن أخفق البناء) تعمل القراءةُ بالمسح القديم — فلا قائمةَ
  /// ناقصة تُعرض بصمت. يُخزَّن «نعم» فقط (العلمُ لا يُمسح).
  bool patientActivityBuilt() {
    if (_activityBuiltCache) return true;
    try {
      final r = db.queryFirst('SELECT 1 AS x FROM metadata WHERE key = ?', [
        patientActivityFlag,
      ]);
      if (r != null) _activityBuiltCache = true;
    } catch (_) {}
    return _activityBuiltCache;
  }

  /// مسحٌ قديمٌ بمفتاح النشاط (احتياط): (اسم، نشاط) مرتّبة كالجدول.
  List<({String name, int act})> _scanKeyed(String clinic) {
    final out = <({String name, int act})>[];
    for (final r in _clinicScanRows(clinic)) {
      out.add((name: '${r['nm']}', act: (r['ma'] as num?)?.toInt() ?? 0));
    }
    return out;
  }

  List<({String name, int act})> _activityKeyedNames(
    String clinic, {
    required int? limit,
    ({int act, String name})? after,
  }) {
    if (!patientActivityBuilt()) {
      var l = _scanKeyed(clinic);
      if (after != null) {
        l = [
          for (final e in l)
            if (e.act < after.act ||
                (e.act == after.act && e.name.compareTo(after.name) > 0))
              e,
        ];
      }
      if (limit != null && l.length > limit) l = l.sublist(0, limit);
      return l;
    }
    refreshPatientActivity();
    final oc = db.ownerClause();
    final cur = after == null
        ? ''
        : ' AND (pa.act < ? OR (pa.act = ? AND pa.name > ?))';
    final rows = db.query(
      'SELECT pa.name AS nm, pa.act AS act FROM patient_activity pa '
      'WHERE pa.clinic = ?$cur AND ${_activityEligible('pa', oc)} '
      'ORDER BY pa.act DESC, pa.name ASC'
      '${limit == null ? '' : ' LIMIT $limit'}',
      [
        clinic,
        if (after != null) ...[after.act, after.act, after.name],
        ...oc.params,
      ],
    );
    return [
      for (final r in rows)
        (name: '${r['nm']}', act: (r['act'] as num?)?.toInt() ?? 0),
    ];
  }

  List<String> _activityNames(
    String clinic, {
    required int? limit,
    ({int act, String name})? after,
  }) => [
    for (final e in _activityKeyedNames(clinic, limit: limit, after: after))
      e.name,
  ];

  /// S2-B — **صفحةٌ بالمفتاح (keyset)** من أسماء عيادةٍ مرتَّبةً بالنشاط:
  /// `ORDER BY act DESC, name ASC` — بنفس مفتاح [clinicOrderedNames].
  /// [after] = (act, name) لآخر عنصرٍ من الصفحة السابقة.
  List<String> clinicActivityPage(
    String clinic, {
    int limit = 20,
    ({int act, String name})? after,
  }) => _activityNames(clinic, limit: limit, after: after);

  /// Keyed variant of [clinicActivityPage] returning `(name, act)` pairs so
  /// callers can cache the end-of-page keyset cursor without extra queries.
  List<({String name, int act})> clinicActivityPageKeyed(
    String clinic, {
    int limit = 20,
    ({int act, String name})? after,
  }) => _activityKeyedNames(clinic, limit: limit, after: after);

  /// مفتاحُ نشاط اسمٍ في عيادة (للّحاق بالصفحة التالية).
  ({int act, String name})? clinicActivityKeyOf(String clinic, String name) {
    if (!patientActivityBuilt()) {
      for (final e in _scanKeyed(clinic)) {
        if (e.name == name) return (act: e.act, name: name);
      }
      return null;
    }
    final r = db.queryFirst(
      'SELECT act FROM patient_activity WHERE clinic = ? AND name = ?',
      [clinic, name],
    );
    if (r == null) return null;
    return (act: (r['act'] as num).toInt(), name: name);
  }

  /// عددُ أسماء العيادة المؤهَّلة (فهرسٌ مغطٍّ — بلا رجوعٍ للجداول).
  int clinicActivityCount(String clinic) {
    if (!patientActivityBuilt()) return _scanKeyed(clinic).length;
    refreshPatientActivity();
    final oc = db.ownerClause();
    final r = db.queryFirst(
      'SELECT COUNT(*) AS n FROM patient_activity pa '
      'WHERE pa.clinic = ? AND ${_activityEligible('pa', oc)}',
      [clinic, ...oc.params],
    );
    return (r?['n'] as num?)?.toInt() ?? 0;
  }

  /// Keyed page across [clinics] using true SQL keyset filtering [after].
  ///
  /// For multi-clinic ranges, excludes any `(clinic, name)` shadowed by a
  /// higher `act` in another clinic of [clinics] via `NOT EXISTS` on the
  /// `(clinic, name)` primary key so advancing past [after] neither skips nor
  /// repeats cross-clinic patients.
  List<({String name, int act})> clinicsActivityPageKeyed(
    List<String> clinics, {
    int limit = 20,
    ({int act, String name})? after,
  }) {
    if (clinics.isEmpty || limit <= 0) return const [];
    final uniqueClinics = clinics.toSet().toList();
    if (uniqueClinics.length == 1) {
      return _activityKeyedNames(
        uniqueClinics.single,
        limit: limit,
        after: after,
      );
    }

    final best = <String, int>{};
    if (!patientActivityBuilt()) {
      for (final c in uniqueClinics) {
        for (final e in _scanKeyed(c)) {
          final cur = best[e.name];
          if (cur == null || e.act > cur) best[e.name] = e.act;
        }
      }
      final list =
          [
            for (final e in best.entries)
              if (after == null ||
                  e.value < after.act ||
                  (e.value == after.act && e.key.compareTo(after.name) > 0))
                (name: e.key, act: e.value),
          ]..sort((a, b) {
            final c = b.act.compareTo(a.act);
            return c != 0 ? c : a.name.compareTo(b.name);
          });
      return list.take(limit).toList();
    }

    refreshPatientActivity();
    final oc = db.ownerClause();
    final cur = after == null
        ? ''
        : ' AND (pa.act < ? OR (pa.act = ? AND pa.name > ?))';
    for (final c in uniqueClinics) {
      final otherClinics = [
        for (final x in uniqueClinics)
          if (x != c) x,
      ];
      final oph = otherClinics.map((_) => '?').join(',');
      final rows = db.query(
        'SELECT pa.name AS nm, pa.act AS act FROM patient_activity pa '
        'WHERE pa.clinic = ?$cur AND ${_activityEligible('pa', oc)} '
        'AND NOT EXISTS ('
        'SELECT 1 FROM patient_activity o '
        'WHERE o.clinic IN ($oph) AND o.name = pa.name '
        'AND o.act > pa.act AND ${_activityEligible('o', oc)}'
        ') '
        'ORDER BY pa.act DESC, pa.name ASC LIMIT ?',
        [
          c,
          if (after != null) ...[after.act, after.act, after.name],
          ...oc.params,
          ...otherClinics,
          ...oc.params,
          limit,
        ],
      );
      for (final r in rows) {
        final n = '${r['nm']}';
        final a = (r['act'] as num).toInt();
        final prev = best[n];
        if (prev == null || a > prev) best[n] = a;
      }
    }
    final list = [for (final e in best.entries) (name: e.key, act: e.value)]
      ..sort((a, b) {
        final c = b.act.compareTo(a.act);
        return c != 0 ? c : a.name.compareTo(b.name);
      });
    return list.take(limit).toList();
  }

  /// صفحةُ أسماءِ نطاق عياداتٍ: أوّلُ [limit] اسمٍ مميّزٍ بأقصى نشاطٍ عبر
  /// العيادات (نفسُ `activityPageNames` على الدمج) بدعم مؤشّر [after].
  List<String> clinicsActivityPage(
    List<String> clinics, {
    int limit = 20,
    ({int act, String name})? after,
  }) => [
    for (final e in clinicsActivityPageKeyed(
      clinics,
      limit: limit,
      after: after,
    ))
      e.name,
  ];

  /// عددُ الأسماء المميّزة عبر نطاق عيادات.
  int clinicsActivityCount(List<String> clinics) {
    if (clinics.isEmpty) return 0;
    if (!patientActivityBuilt()) {
      return {
        for (final c in clinics) ...[for (final e in _scanKeyed(c)) e.name],
      }.length;
    }
    refreshPatientActivity();
    final oc = db.ownerClause();
    final ph = clinics.map((_) => '?').join(',');
    final r = db.queryFirst(
      'SELECT COUNT(DISTINCT pa.name) AS n FROM patient_activity pa '
      'WHERE pa.clinic IN ($ph) AND ${_activityEligible('pa', oc)}',
      [...clinics, ...oc.params],
    );
    return (r?['n'] as num?)?.toInt() ?? 0;
  }

  /// أسماءٌ من [names] مسجَّلةٌ في جدول المرضى (بالفهرس لا بمسح الجدول).
  Set<String> registeredAmong(Iterable<String> names) {
    final list = names.toSet().toList();
    if (list.isEmpty) return <String>{};
    try {
      final oc = db.ownerClause();
      final out = <String>{};
      for (var i = 0; i < list.length; i += 400) {
        final part = list.sublist(
          i,
          i + 400 > list.length ? list.length : i + 400,
        );
        final ph = part.map((_) => '?').join(',');
        final rows = db.query(
          'SELECT DISTINCT name FROM patients WHERE _deleted = 0 '
          'AND name IN ($ph)${oc.sql}',
          [...part, ...oc.params],
        );
        for (final r in rows) {
          final n = '${r['name'] ?? ''}'.trim();
          if (n.isNotEmpty) out.add(n);
        }
      }
      return out;
    } catch (_) {
      return <String>{};
    }
  }

  /// المسحُ القديمُ الكاملُ (مرجعُ التكافؤ في الاختبارات + احتياطُ الإخفاق).
  List<String> clinicOrderedNamesScan(String clinic) => [
    for (final r in _clinicScanRows(clinic)) '${r['nm']}',
  ];

  List<Map<String, Object?>> _clinicScanRows(String clinic) {
    final oc = db.ownerClause();
    const nameX = "json_extract(data, '\$.name')";
    const clinicX = "json_extract(data, '\$.clinic')";
    // مفتاحُ النشاط: `_activityAt` إن كان ≠ صفر، وإلا تاريخُ الصفّ بالمللي.
    const act =
        "COALESCE(NULLIF(CAST(json_extract(data, '\$._activityAt') "
        "AS INTEGER), 0), CAST((julianday(date) - 2440587.5) * 86400000 "
        'AS INTEGER), 0)';
    final rows = db.query(
      'SELECT nm, MAX(a) ma FROM ('
      "SELECT TRIM($nameX) nm, $act a, "
      'CASE WHEN COALESCE(isDebtPayment, 0) = 0 THEN 1 ELSE 0 END c '
      'FROM records '
      'WHERE _deleted = 0 AND clinic = ?${oc.sql} '
      'UNION ALL '
      "SELECT TRIM($nameX), $act, 1 FROM prosthetics "
      'WHERE _deleted = 0 AND $clinicX = ?${oc.sql} '
      'UNION ALL '
      "SELECT TRIM($nameX), 0, "
      'CASE WHEN TRIM($nameX) IN '
      '(SELECT TRIM(name) FROM patients WHERE _deleted = 0${oc.sql}) '
      'THEN 1 ELSE 0 END FROM debts '
      'WHERE _deleted = 0 AND $clinicX = ?${oc.sql}'
      ") WHERE nm IS NOT NULL AND nm <> '' "
      'GROUP BY nm HAVING MAX(c) = 1 ORDER BY ma DESC, nm ASC',
      [
        clinic, ...oc.params, //
        clinic, ...oc.params, //
        ...oc.params, // استعلامُ التسجيل الفرعيّ (يسبق WHERE الديون نصّياً)
        clinic, ...oc.params,
      ],
    );
    return rows;
  }

  /// ف4/الديون — **أسماءُ المرضى المسجَّلين** (صفٌّ حيٌّ في جدول المرضى)،
  /// مشذَّبةً كما يشذّبها `TRIM` في [clinicOrderedNames].
  ///
  /// يمرّرها مُنادو `buildPatientMap` لقوائم البطاقات إلى
  /// `dropOrphanPatientGroups` فيبقى الدَّينُ المستقلُّ القديمُ لمريضٍ مسجَّلٍ
  /// ظاهراً، ويسقط الدَّينُ اليتيمُ — **نفسُ القاعدة** على مسار الخريطة
  /// الكاملة ومسار الصفحة. فشلُ القراءة ⇒ مجموعةٌ فارغة (لا رمي): الأسوأُ أن
  /// تسقط بطاقةُ دَينٍ مجرّدٍ لحظةً، لا أن تنكسر الشاشة.
  Set<String> registeredPatientNames() {
    try {
      final oc = db.ownerClause();
      final rows = db.query(
        'SELECT DISTINCT TRIM(name) nm FROM patients '
        'WHERE _deleted = 0${oc.sql}',
        oc.params,
      );
      return {
        for (final r in rows)
          if ('${r['nm'] ?? ''}'.isNotEmpty) '${r['nm']}',
      };
    } catch (_) {
      return <String>{};
    }
  }

  /// Search patients by name — FTS5 fast path with the normalised index,
  /// falling back to the LIKE scan on ANY failure (behaviour can only
  /// improve, never regress).
  List<Row> searchByName(String? query) {
    if (query == null || query.trim().isEmpty) return getAll();

    // ── Phase 4.2 FTS5 fast path ──
    final tokens = arNorm(
      query,
    ).split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();
    if (tokens.isNotEmpty) {
      try {
        final match = tokens
            .map((t) => '"${t.replaceAll('"', '""')}"*')
            .join(' ');
        final uid = db.getOwnerUid();
        final ownerSql = uid != null
            ? ' AND ${LocalDb.ownerPredicate('p.')}'
            : '';
        final rows = db.query(
          'SELECT p.* FROM patients_fts f JOIN patients p ON p.id = f.pid '
          'WHERE f.norm MATCH ? AND p._deleted = 0$ownerSql '
          'ORDER BY p.last_visit DESC',
          uid != null ? [match, uid] : [match],
        );
        return _coldAugment(query, [
          for (final r in rows) parseRowDataInPlace(r),
        ]);
      } catch (_) {
        /* fall through to LIKE */
      }
    }
    final oc = db.ownerClause();
    final rows = db.query(
      'SELECT * FROM patients WHERE _deleted = 0 AND name LIKE ?${oc.sql} '
      'ORDER BY last_visit DESC',
      ['%${query.trim()}%', ...oc.params],
    );
    return _coldAugment(query, [for (final r in rows) parseRowDataInPlace(r)]);
  }

  /// Phase C4 — "local first, then server" augmentation. STRICTLY gated:
  /// flag OFF / offline / non-phone query / enough local hits → local
  /// untouched. Only then phone-search the server and merge (local wins on id
  /// clash — cold can only ADD). Any error falls back to local.
  List<Row> _coldAugment(String query, List<Row> local) {
    try {
      if (!isColdFetchEnabled() || !isOnline()) return local;
      if (normPhone(query).isEmpty) return local;
      if (local.length >= coldSearchMinLocal) return local;
      final search = coldPhoneSearch;
      if (search == null) return local;
      final cold = search(query);
      return _mergeById(local, cold);
    } catch (_) {
      return local;
    }
  }

  /// utils/coldMerge.mergeById — local always wins on id clash.
  static List<Row> _mergeById(List<Row> local, List<Row> cold) {
    final seen = {for (final r in local) r['id']};
    return [
      ...local,
      for (final r in cold)
        if (!seen.contains(r['id'])) r,
    ];
  }

  /// م474 — البحثُ الاسميُّ البارد (غيرُ متزامن): «محليٌّ أوّلاً ثمّ
  /// الخادمُ عند الغيابِ التامّ» — توأمُ `lookupFileCodeFull` دلالياً.
  ///
  /// ## البواباتُ (تُعيد `local` كما هي عند أيِّ إخفاق)
  /// علمٌ (`coldNameSearch`) · شبكةٌ · خطّافٌ موصولٌ · استعلامٌ مُطبَّعٌ
  /// طولُه ≥ 2 · **وغيابٌ محليٌّ تامٌّ** (`local.isEmpty`): ما دام المحليُّ
  /// يجد شيئاً فلا سؤالَ للخادم (كلُّ حرفٍ إضافيٍّ يُضيّق لا يوسّع، والسؤالُ
  /// عند كلِّ مسحةٍ ناجحةٍ إسرافٌ بلا فائدة — حكمُ 0097/م384 نفسه).
  /// والباردُ يُدمَج بالمعرّف (المحليُّ يفوز) — **يضيف فقط**. لا ترمي أبداً.
  Future<List<Row>> searchColdByName(String query, List<Row> local) async {
    try {
      if (local.isNotEmpty) return local;
      if (!isColdNameSearchEnabled()) return local;
      if (!isOnline()) return local;
      final q = query.trim();
      if (q.length < 2) return local;
      // أرقامُ الهواتفِ ليست أسماءً: لها مسلكُها (الميّتُ الموروثُ) فلا
      // يُهدَر نداءُ بحثٍ اسميٍّ على سلسلةِ أرقامٍ لن تطابق اسماً أبداً.
      if (normPhone(q).isNotEmpty) return local;
      final search = coldNameSearch;
      if (search == null) return local;
      final cold = await search(q);
      if (cold.isEmpty) return local;
      return _mergeById(local, cold);
    } catch (_) {
      return local;
    }
  }

  /// Patients with recent visits (dashboard).
  List<Row> getRecentPatients([int limit = 20]) {
    final oc = db.ownerClause();
    final rows = db.query(
      'SELECT * FROM patients WHERE _deleted = 0${oc.sql} '
      'ORDER BY last_visit DESC LIMIT ?',
      [...oc.params, limit],
    );
    return [for (final r in rows) parseRowDataInPlace(r)];
  }

  /// One keyset page of patients, most recently visited first.
  PageResult getPatientsPage({int limit = 50, PageCursor? cursor}) =>
      getPage(orderBy: 'last_visit', dir: 'DESC', limit: limit, cursor: cursor);

  /// Build/refresh the patients table from records + prosthetics — literal
  /// port of cacheFromRecords (last_visit = max date, _mod = max _mod,
  /// patient_id stamped via the stable deriver).
  List<Row> cacheFromRecords(List<Row>? records, List<Row>? prosthetics) {
    final patientMap = <String, Row>{};
    final allRecs = [...(records ?? const []), ...(prosthetics ?? const [])];

    for (final r in allRecs) {
      final rawName = r['name'];
      if (rawName is! String || rawName.trim().isEmpty) continue;
      final name = rawName.trim();
      final existing =
          patientMap[name] ??
          <String, Object?>{
            'id': name,
            'name': name,
            'patient_id': patientIdForName(name),
            'last_visit': null,
            '_mod': 0,
          };

      final date = r['date'];
      final lastVisit = existing['last_visit'];
      if (lastVisit == null ||
          (date is String &&
              date.compareTo((lastVisit as String?) ?? '') > 0)) {
        if (date != null) existing['last_visit'] = date;
      }

      final mod = (r['_mod'] is num) ? (r['_mod'] as num).toInt() : 0;
      if (mod > ((existing['_mod'] as num?)?.toInt() ?? 0)) {
        existing['_mod'] = mod;
      }

      patientMap[name] = existing;
    }

    final patients = patientMap.values.toList();
    if (patients.isNotEmpty) {
      bulkUpsert(patients);
    }
    return patients;
  }
}
