/// م354 — **مصدرُ شجرة الأشعة: عيادةٌ ← مريضٌ ← صور، من جدول `xrays` بـSQL**
///
/// ## بلاغُ المالك (2026-09-04)
///
/// «اجعل الفرزَ أوّل شيءٍ حسب العيادة على شكل مجلدٍ شكلُه مختلف وداخله مجلداتُ
/// المرضى … لا تحمّل كلَّ صور الأشعة مرةً واحدة من السحابة، حمّل فقط المجلدَ
/// الذي أفتحه … وطريقةُ عرض المجلدات ما لازم يحمّل كلَّ المجلدات مرةً وحدة —
/// نفس سلوك سجل المرضى … ادرس أفضل خطة بحيث يستطيع تحمّل 10 سنوات».
///
/// ## القياسُ قبل التغيير
///
/// * المستكشفُ (م352/م353) كان يبني مجلداتَه من **الإعدادات**
///   (`config.patientXrays` + `config.xrayMeta`)، وهي تُخزَّن صفاً لكل صورة
///   (~2.7 صفٍّ لكل صورة — تعليقُ `settings_repository.dart`): عشرُ سنواتٍ
///   بمعدّل 20 صورة/يوم ≈ 70 ألف صورة ≈ 190 ألف صفِّ إعداداتٍ تُجمَّع وتُمرَّر
///   كلُّها لبناء الجذر. وكان يطلب مصغّراتَ كلِّ المجلد فورَ فتحه، وأيقونةُ كلِّ
///   مجلدٍ ظاهرٍ تطلب معاينةً من السحابة.
/// * جدولُ `xrays` صفٌّ لكل صورة، مفهرسٌ بـ`clinic_id` و`patient_id`
///   و`owner_uid`، وفيه `created_at` و`data.bytes` — كلُّ ما يحتاجه العرضُ
///   المجمَّع بلا لمس الإعدادات (إلا **اسمَ** الصورة من `xrayMeta`، خريطةٌ
///   في الذاكرة محمَّلةٌ أصلاً).
///
/// ## التصميم
///
/// * **ثلاثةُ استعلاماتٍ مجمَّعة** لا قوائمُ في الذاكرة: العياداتُ
///   (`GROUP BY clinic_id`)، والمرضى داخل عيادةٍ (`GROUP BY` معرّفِ المريض
///   مقيَّداً بالعيادة)، والصورُ داخل مريض. الصفوفُ القديمةُ بلا عيادة مجلدٌ
///   واحد «بلا عيادة» — كلُّ صفٍّ يظهر **مرةً واحدة** بالضبط.
/// * **ترقيمٌ بنموّ الحدّ** كسجلّ المرضى (`records_desktop`): `LIMIT n+1`
///   ويكبر n بـ[kXrayPageSize] عند نهاية التمرير؛ الصفُّ الزائدُ يكشف
///   `hasMore` بلا `COUNT`. البحثُ والترتيبُ في SQL نفسِه — لا يتوقّفان على
///   تحميل الكلّ.
/// * معرّفُ المريض للتجميع: `patient_id` إن وُجد وإلا الاسمُ المشذَّب (الصفوفُ
///   القديمةُ جداً). الهاتفُ للعرض من صفِّ المريض (`patients.phone`) — لأن
///   `patient_id` يحمل الهاتفَ **مطبَّعاً** (بلا صفرٍ أوّل) فلا يُعرض حرفياً.
/// * الأحجامُ من `data.bytes` بـ`json_extract` (تستعمله الهجراتُ أصلاً)، مع
///   تراجعٍ بلا أحجامٍ إن غابت json1 — لا يسقط العرضُ بسبب الحجم.
///
/// كلُّ ما هنا بلا Riverpod ولا ودجات؛ يُختبر على قاعدةٍ حقيقيةٍ في الذاكرة.
library;

import 'dart:convert' show jsonDecode;

import '../../core/utils/ar_normalize.dart' show arNorm, arNormSql, normPhone;
import '../../data/db/local_db.dart';
import 'xray_explorer_model.dart' show XrayItem, XraySort;
import 'xray_store.dart' show xrayGalleryKey;

/// حجمُ الصفحة — 60 كسجلّ المرضى.
const int kXrayPageSize = 60;

/// عنوانُ مجلد الصور التي بلا عيادة (صفوفٌ قديمةٌ قبل وسم العيادة).
const String kXrayNoClinicTitle = 'بلا عيادة';

/// صفحةٌ من عقد: العناصرُ وهل بقي بعدها.
typedef XrayPage<T> = ({List<T> items, bool hasMore});

/// مجلدُ عيادة (المستوى الأوّل).
class XrayClinicNode {
  const XrayClinicNode({
    required this.clinicId,
    required this.patients,
    required this.images,
    required this.latestTs,
  });

  /// `clinic_id` كما في الجدول — فارغٌ للصور بلا عيادة.
  final String clinicId;
  final int patients;
  final int images;

  /// أحدثُ صورة (مللي) — صفرٌ حين لا تواريخ.
  final int latestTs;

  bool get untagged => clinicId.trim().isEmpty;
  String get title => untagged ? kXrayNoClinicTitle : clinicId.trim();

  /// مفتاحُ ودجةٍ آمن (الفارغُ يصبح `_none`).
  String get widgetKey => untagged ? '_none' : clinicId;

  String get countLabel => '$patients مريض · $images صورة';
}

/// مجلدُ مريضٍ داخل عيادة (المستوى الثاني).
class XrayPatientNode {
  const XrayPatientNode({
    required this.clinicId,
    required this.pk,
    required this.name,
    required this.phone,
    required this.images,
    required this.bytes,
    required this.latestTs,
    required this.latestKey,
  });

  final String clinicId;

  /// معرّفُ التجميع: `patient_id` أو الاسمُ المشذَّب للصفوف القديمة.
  final String pk;
  final String name;

  /// هاتفُ العرض (من صفِّ المريض، وإلا المطبَّعُ من المعرّف، وإلا فارغ).
  final String phone;
  final int images;

  /// مجموعُ الأحجام (صفرٌ = غيرُ معروف).
  final int bytes;
  final int latestTs;

  /// مفتاحُ أحدثِ صورة — لمعاينة أيقونة المجلد من المخبأ المحلي فقط.
  final String latestKey;

  String get title => name.trim().isEmpty ? '(بلا اسم)' : name.trim();
  String get subtitle => phone.isEmpty ? 'بلا هاتف' : phone;

  /// سطلُ الإعدادات المتوقَّع (اسم|أرقام الهاتف) — لدلالة الحذف المشتركة.
  String get bucket => xrayGalleryKey(name, phone: phone.isEmpty ? null : phone);
}

/// يفصل هاتفَ `patient_id` الهوياتي: `p:911:اسم` ⇒ `911`، وإلا فارغ.
String phoneOfPatientKey(String pk) {
  if (!pk.startsWith('p:')) return '';
  final i = pk.indexOf(':', 2);
  return i < 0 ? pk.substring(2) : pk.substring(2, i);
}

/// مللي ثانية من `created_at` (ISO) — صفرٌ حين فارغٌ أو تالف.
int xrayCreatedMs(Object? iso) {
  final s = '${iso ?? ''}'.trim();
  if (s.isEmpty) return 0;
  return DateTime.tryParse(s)?.millisecondsSinceEpoch ?? 0;
}

class XrayTreeSource {
  XrayTreeSource(
    this.db, {
    required this.nameOf,
    required this.metaTsOf,
    required this.sizeOf,
  });

  final LocalDb db;

  /// اسمُ الصورة من `xrayMeta` (المصدرُ الوحيدُ للاسم — إعادةُ التسمية تكتبه).
  final String Function(String key) nameOf;

  /// تاريخُ `xrayMeta.createdAt` (مللي) — صفرٌ حين غائب؛ فيُؤخذ تاريخُ الصف.
  final int Function(String key) metaTsOf;

  /// حجمُ الصورة من عدّاد الحصة حين لا `bytes` في الصف.
  final int Function(String key) sizeOf;

  /// معرّفُ التجميع للمريض داخل SQL.
  static const pkSql =
      "COALESCE(NULLIF(TRIM(patient_id),''), TRIM(IFNULL(patient_name,'')))";

  /// الحجمُ من كتلة `data` — يُغلَّف بـ`json_valid` كي لا تُسقِط كتلةٌ تالفةٌ
  /// الاستعلامَ كلَّه.
  static const _bytesSql =
      "CASE WHEN json_valid(data) THEN COALESCE(json_extract(data,'\$.bytes'),0) ELSE 0 END";

  /// شرطُ العيادة بصيغةٍ تستعمل الفهرس (`IFNULL` حولَ العمود يُبطله).
  String _clinicWhere(String clinicId, List<Object?> params) {
    final c = clinicId.trim();
    if (c.isEmpty) return "(clinic_id IS NULL OR TRIM(clinic_id) = '')";
    params.add(c);
    return 'clinic_id = ?';
  }

  // ── المستوى الأوّل: العيادات ─────────────────────────────────────────────

  /// كلُّ العيادات التي لها صور (عددُها بالعشرات لا بالآلاف — بلا ترقيم).
  List<XrayClinicNode> clinics() {
    final oc = db.ownerClause();
    final rows = db.query(
      "SELECT TRIM(IFNULL(clinic_id,'')) AS cid, COUNT(*) AS n, "
      'COUNT(DISTINCT $pkSql) AS pts, '
      "MAX(IFNULL(created_at,'')) AS latest "
      'FROM xrays WHERE _deleted = 0${oc.sql} '
      'GROUP BY cid ORDER BY latest DESC, cid ASC',
      oc.params,
    );
    return [
      for (final r in rows)
        XrayClinicNode(
          clinicId: '${r['cid'] ?? ''}',
          patients: (r['pts'] as num?)?.toInt() ?? 0,
          images: (r['n'] as num?)?.toInt() ?? 0,
          latestTs: xrayCreatedMs(r['latest']),
        ),
    ];
  }

  // ── المستوى الثاني: مرضى عيادة ───────────────────────────────────────────

  /// مرضى عيادةٍ واحدة، `limit` عقدةً (+1 لكشف البقية)، بحثٌ وترتيبٌ في SQL.
  XrayPage<XrayPatientNode> patients(
    String clinicId, {
    XraySort sort = XraySort.newest,
    String query = '',
    int limit = kXrayPageSize,
  }) {
    final lim = limit < 1 ? kXrayPageSize : limit;
    final params = <Object?>[];
    final where = <String>['_deleted = 0', _clinicWhere(clinicId, params)];
    final oc = db.ownerClause();
    if (oc.sql.isNotEmpty) {
      where.add(oc.sql.replaceFirst(RegExp(r'^\s*AND\s*'), ''));
      params.addAll(oc.params);
    }
    final q = query.trim();
    if (q.isNotEmpty) {
      final nq = arNorm(q);
      final digits = normPhone(q);
      final ors = <String>[];
      if (nq.isNotEmpty) {
        ors.add("${arNormSql("IFNULL(patient_name,'')")} LIKE ?");
        params.add('%$nq%');
      }
      if (digits.isNotEmpty) {
        ors.add("IFNULL(patient_id,'') LIKE ?");
        params.add('p:%$digits%');
      }
      if (ors.isNotEmpty) where.add('(${ors.join(' OR ')})');
    }
    final order = switch (sort) {
      XraySort.newest => 'latest DESC',
      XraySort.name => 'name ASC',
      XraySort.size => 'bytes DESC',
      XraySort.count => 'n DESC',
    };
    String sql(bool withBytes) =>
        'SELECT $pkSql AS pk, TRIM(IFNULL(patient_name,\'\')) AS name, '
        'COUNT(*) AS n, ${withBytes ? 'SUM($_bytesSql)' : '0'} AS bytes, '
        "MAX(IFNULL(created_at,'')) AS latest, IFNULL(file_key, id) AS latest_key, "
        'patient_id AS pid '
        'FROM xrays WHERE ${where.join(' AND ')} '
        'GROUP BY pk ORDER BY $order, pk ASC LIMIT ?';
    List<Row> rows;
    try {
      rows = db.query(sql(true), [...params, lim + 1]);
    } catch (_) {
      // بلا json1 (بناءٌ شاذّ): نفسُ الشجرة بلا أحجام — لا يسقط العرض.
      rows = db.query(sql(false), [...params, lim + 1]);
    }
    final hasMore = rows.length > lim;
    final page = hasMore ? rows.sublist(0, lim) : rows;
    return (
      items: [for (final r in page) _patientNode(clinicId, r)],
      hasMore: hasMore,
    );
  }

  XrayPatientNode _patientNode(String clinicId, Row r) {
    final pk = '${r['pk'] ?? ''}';
    final pid = '${r['pid'] ?? ''}'.trim();
    return XrayPatientNode(
      clinicId: clinicId.trim(),
      pk: pk,
      name: '${r['name'] ?? ''}',
      phone: _displayPhone(pid.isEmpty ? pk : pid),
      images: (r['n'] as num?)?.toInt() ?? 0,
      bytes: (r['bytes'] as num?)?.toInt() ?? 0,
      latestTs: xrayCreatedMs(r['latest']),
      latestKey: '${r['latest_key'] ?? ''}',
    );
  }

  final _phoneCache = <String, String>{};

  /// هاتفُ العرض: صفُّ المريض (كما كُتب) وإلا المطبَّعُ من المعرّف.
  String _displayPhone(String pid) {
    if (pid.isEmpty) return '';
    final hit = _phoneCache[pid];
    if (hit != null) return hit;
    String out = '';
    try {
      final r = db.queryFirst(
        'SELECT phone FROM patients WHERE patient_id = ? '
        "AND IFNULL(_deleted,0) = 0 AND TRIM(IFNULL(phone,'')) <> '' LIMIT 1",
        [pid],
      );
      out = '${r?['phone'] ?? ''}'.trim();
    } catch (_) {
      out = '';
    }
    if (out.isEmpty) out = phoneOfPatientKey(pid);
    return _phoneCache[pid] = out;
  }

  // ── المستوى الثالث: صورُ مريضٍ داخل عيادة ────────────────────────────────

  /// صورُ مريضٍ واحد داخل عيادةٍ واحدة، الأحدثُ أوّلاً، `limit` (+1).
  /// [limit] = صفرٌ أو أقل ⇒ **الكلُّ** (للمشاركة/حذف المجلد كاملاً).
  XrayPage<XrayItem> items(String clinicId, String pk, {int limit = kXrayPageSize}) {
    final params = <Object?>[];
    final where = <String>['_deleted = 0', _clinicWhere(clinicId, params)];
    where.add('$pkSql = ?');
    params.add(pk);
    final oc = db.ownerClause();
    if (oc.sql.isNotEmpty) {
      where.add(oc.sql.replaceFirst(RegExp(r'^\s*AND\s*'), ''));
      params.addAll(oc.params);
    }
    final all = limit < 1;
    final sql = 'SELECT id, file_key, created_at, clinic_id, data '
        'FROM xrays WHERE ${where.join(' AND ')} '
        "ORDER BY IFNULL(created_at,'') DESC, id DESC${all ? '' : ' LIMIT ?'}";
    final rows = db.query(sql, all ? params : [...params, limit + 1]);
    final hasMore = !all && rows.length > limit;
    final page = hasMore ? rows.sublist(0, limit) : rows;
    final out = <XrayItem>[];
    final seen = <String>{};
    for (final r in page) {
      final key = '${r['file_key'] ?? r['id'] ?? ''}';
      if (key.isEmpty || !seen.add(key)) continue;
      var bytes = 0;
      var rowName = '';
      final raw = r['data'];
      if (raw is String && raw.isNotEmpty) {
        try {
          final d = jsonDecode(raw);
          final b = d is Map ? d['bytes'] : null;
          if (b is num) bytes = b.toInt();
          // م355 — الاسمُ من الصف أوّلاً (الكتابةُ مزدوجة)، ثم الإعدادات تراجعاً.
          if (d is Map) rowName = '${d['name'] ?? ''}'.trim();
        } catch (_) {/* كتلةٌ تالفة — الحجمُ من العدّاد والاسمُ من الإعدادات */}
      }
      if (bytes <= 0) bytes = sizeOf(key);
      final metaTs = metaTsOf(key);
      out.add(XrayItem(
        key: key,
        name: rowName.isNotEmpty ? rowName : nameOf(key),
        createdAt: metaTs > 0 ? metaTs : xrayCreatedMs(r['created_at']),
        clinic: '${r['clinic_id'] ?? ''}'.trim(),
        bytes: bytes,
      ));
    }
    return (items: out, hasMore: hasMore);
  }

  /// كلُّ صور المريض داخل العيادة (لمشاركة المجلد أو حذفه كاملاً).
  List<XrayItem> allItems(String clinicId, String pk) =>
      items(clinicId, pk, limit: 0).items;

  /// عددُ كلِّ الصور الحيّة في الحساب — لحارس التوافق مع الإعدادات.
  int countAll() {
    final oc = db.ownerClause();
    final r = db.queryFirst(
      'SELECT COUNT(*) AS n FROM xrays WHERE _deleted = 0${oc.sql}',
      oc.params,
    );
    return (r?['n'] as num?)?.toInt() ?? 0;
  }
}
