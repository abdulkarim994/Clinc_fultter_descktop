/// ============================================================================
///  X-Rays Repository — port of repositories/xrays.repository.js
/// ============================================================================
///
///  Metadata + thumbnails live locally; full images live in R2. The Phase 6
///  verify-before-cleanup invariant is preserved: an offline-only capture's
///  thumbnail is the ONLY copy, so it is never cleaned up before a confirmed
///  upload.
library;

import 'dart:convert';

import '../../core/utils/js_compat.dart';
import '../db/local_db.dart';
import '../db/active_patient_cache.dart';
import 'base_repository.dart';
import 'patients_repository.dart';

const _columns = [
  'id', 'patient_name', 'file_key', 'thumbnail_data',
  'upload_status', 'created_at', '_mod', '_deleted', 'data',
  'checksum', 'clinic_id', '_hlc', '_dirty', '_origin', 'server_seq',
  'owner_uid',
  'patient_id',
  // م265/د-1 — عمودان محليّان صِرفان: يُحذفان قبل السلك في `buildOp`،
  // ولا يدهسهما صفٌّ قادمٌ من الخادم (يكتب الحاضرَ في خريطته فقط).
  '_tier', '_tier_at',
];

class XraysRepository extends BaseRepository {
  XraysRepository(LocalDb db) : super(db, 'xrays', _columns);

  /// All xrays for a specific patient.
  List<Row> getByPatient(String patientName) {
    final oc = db.ownerClause();
    final rows = db.query(
      'SELECT * FROM xrays WHERE _deleted = 0 AND patient_name = ?${oc.sql} '
      'ORDER BY created_at DESC',
      [patientName, ...oc.params],
    );
    return [for (final r in rows) parseRowDataInPlace(r)];
  }

  /// Store a thumbnail for an xray.
  void saveThumbnail(String fileKey, String thumbnailDataUrl) {
    db.execute(
      'UPDATE xrays SET thumbnail_data = ?, _mod = ? WHERE file_key = ?',
      [thumbnailDataUrl, jsNow(), fileKey],
    );
  }

  /// Get a thumbnail for an xray.
  String? getThumbnail(String fileKey) {
    final row = db.queryFirst(
      'SELECT thumbnail_data FROM xrays WHERE file_key = ? AND _deleted = 0',
      [fileKey],
    );
    return row?['thumbnail_data'] as String?;
  }

  /// Remove a thumbnail.
  void removeThumbnail(String fileKey) {
    db.execute(
      'UPDATE xrays SET thumbnail_data = NULL, _mod = ? WHERE file_key = ?',
      [jsNow(), fileKey],
    );
  }

  /// Xrays that haven't been uploaded yet (for retry).
  List<Row> getPendingUploads() {
    final oc = db.ownerClause();
    final rows = db.query(
      'SELECT * FROM xrays WHERE _deleted = 0 '
      "AND upload_status = 'pending'${oc.sql} ORDER BY created_at ASC",
      oc.params,
    );
    return [for (final r in rows) parseRowDataInPlace(r)];
  }

  /// Mark an xray as uploaded — records the confirmed `file_key` + integrity
  /// `checksum` and marks the row `_dirty = 1` so the delta engine pushes the
  /// file_key to other devices.
  void markUploaded(String id,
      {String? fileKey, String? checksum, int? bytes}) {
    final hlc = db.hlc.tick(db.deviceId);
    db.execute(
      "UPDATE xrays SET upload_status = 'uploaded', "
      'file_key = COALESCE(?, file_key), '
      'checksum = COALESCE(?, checksum), '
      '_dirty = 1, _hlc = ?, _origin = ?, _mod = ? WHERE id = ?',
      [fileKey, checksum, hlc, db.deviceId, jsNow(), id],
    );
    if (bytes != null && bytes > 0) setBytes(id, bytes);
  }

  /// م197 — يكتب **حجم الملف الحقيقي** في كتلة `data` للصف، فيصل مع الحِمل
  /// إلى الخادم (`payload->>'bytes'`) ويصبح عدّاد المساحة مجموعَ صفوفٍ لا
  /// آخرَ تقريرِ جهاز.
  ///
  ///  لماذا هنا لا في upsert: `prepareForStorage` **يستبدل** كتلة `data`
  ///  بالمفاتيح الزائدة كلها، فتمريرُ صفٍّ جزئي عبرها يمحو ما فيها. نقرأ
  ///  الكتلة ونُدمج مفتاحاً واحداً ونعيدها — لا فقدان لحقلٍ قائم. ونتجنّب
  ///  دوال JSON في SQL كي لا نعلّق على وجود json1 في بناء sqlcipher.
  void setBytes(String id, int bytes) {
    if (bytes <= 0) return;
    _setDataKey(id, 'bytes', bytes);
  }

  /// م355/أ — **اسمُ الصورة في الصف** (كتلة `data`): كان الاسمُ يعيش في
  /// `config.xrayMeta` وحدَها (0 من 514 صفاً على الخادم فيه اسم)، فلا
  /// يستطيع قارئٌ أن يستغني عن الإعدادات. يُختم `_dirty=1` فيتزامن كأيِّ
  /// تعديلٍ محليّ (الدمجُ الحقليُّ مفعَّلٌ لكيان `xrays`).
  void setName(String id, String name, {bool activatePatient = true}) {
    final n = name.trim();
    if (n.isEmpty) return;
    if (!activatePatient || db.getOwnerUid() == null) {
      _setDataKey(id, 'name', n);
      return;
    }
    db.transaction(() {
      if (!_setDataKey(id, 'name', n)) return;
      final row = db.queryFirst(
        'SELECT id, owner_uid, patient_id, clinic_id FROM xrays WHERE id = ?',
        [id],
      );
      if (row != null) {
        ActivePatientCache(db).recordRowMutation('xrays', row, jsNow());
      }
      db.kickSync();
    });
  }

  /// مفتاحٌ واحدٌ في كتلة `data` — بلا استبدال الكتلة (انظر [setBytes])
  /// وبلا كتابةٍ عبثية حين القيمةُ هي هي. يعيد هل كُتب شيء.
  bool _setDataKey(String id, String key, Object? value) {
    final row = db.queryFirst('SELECT data FROM xrays WHERE id = ?', [id]);
    if (row == null) return false;
    final raw = row['data'];
    Map<String, Object?> blob = {};
    if (raw is String && raw.trim().isNotEmpty) {
      try {
        final d = jsonDecode(raw);
        if (d is Map) blob = Map<String, Object?>.from(d);
      } catch (_) {/* كتلةٌ تالفة — لا نُسقط القيمة بسببها */}
    }
    if (blob[key] == value) return false; // لا كتابةَ عبثية ولا نبضةَ مزامنة
    blob[key] = value;
    final hlc = db.hlc.tick(db.deviceId);
    db.execute(
      'UPDATE xrays SET data = ?, _dirty = 1, _hlc = ?, _origin = ?, _mod = ? '
      'WHERE id = ?',
      [jsonEncode(blob), hlc, db.deviceId, jsNow(), id],
    );
    return true;
  }

  /// م355/ب — **صورُ معرض المريض من الجدول** بدلالة الإعدادات نفسِها
  /// (`xrayKeysFor` + `isolationFilteredKeys`) حرفياً:
  /// * هويةُ الملف `p:هاتف:اسم` (أو `n:اسم` بلا هاتف)، **و**السطلُ القديمُ
  ///   بالاسم: صفوفٌ معرّفُها الاسمُ المشذَّب (ردمُ المرحلة 4.1) أو صفوفٌ
  ///   بلا معرّفٍ باسمها، **و**صفوفُ الهويةِ بلا هاتفٍ لنفس الاسم (صورةٌ
  ///   التُقطت قبل تسجيل الهاتف — كانت تظهر من سطل الاسم).
  /// * [clinic] غيرُ الفارغة ⇒ صورُ العيادة + غيرُ الموسومة (عزلُ العيادة);
  ///   الفارغةُ ⇒ كلُّ العيادات.
  /// الترتيبُ زمنيٌّ تصاعديٌّ كترتيب الإلحاق في قائمة الإعدادات.
  List<Row> galleryRows(String? clinic, String patientName, {Object? phone}) {
    final nm = patientName.trim();
    if (nm.isEmpty) return const [];
    final cid = clinicKeyFor(clinic);
    final ids = <String>{
      patientKeyFor(name: nm, phone: '${phone ?? ''}') ?? nm,
      patientKeyFor(name: nm, phone: '') ?? nm,
      nm,
    };
    final params = <Object?>[...ids, nm];
    final marks = List.filled(ids.length, '?').join(',');
    var where = '_deleted = 0 AND (patient_id IN ($marks) '
        "OR (IFNULL(patient_id,'') = '' AND TRIM(IFNULL(patient_name,'')) = ?))";
    if (cid.isNotEmpty) {
      where += " AND (clinic_id = ? OR IFNULL(clinic_id,'') = '')";
      params.add(cid);
    }
    final oc = db.ownerClause();
    final rows = db.query(
      'SELECT * FROM xrays WHERE $where${oc.sql} '
      "ORDER BY IFNULL(created_at,'') ASC, id ASC",
      [...params, ...oc.params],
    );
    return [for (final r in rows) parseRowDataInPlace(r)];
  }

  /// Add an xray entry with metadata, stamping the stable link keys (Phase H).
  /// م-عزل الهوية — [phone] (متى مُرِّر) يُنتج `patient_id` هوياتياً
  /// (`patientKeyFor(name:, phone:)`) فيعزل صور المتشابهين: استعلامات
  /// [getByClinicPatient]/[getByPatientId] تطابق هذا المعرّف. غيابُ الهاتف
  /// وpatientId يُبقي المشتق القديم (اسم/هوية-بلا-هاتف) حرفياً.
  Row addXray(
    String patientName,
    String fileKey, {
    String? thumbnailData,
    String clinic = '',
    String clinicId = '',
    String patientId = '',
    Object? phone,
    int? bytes,
    String? checksum,
    // م355/أ — اسمُ العرض (اسمُ الملف بلا لاحقة) يسكن الصفَّ أيضاً.
    String name = '',
  }) {
    final xray = <String, Object?>{
      'id': fileKey,
      'patient_name': patientName,
      'file_key': fileKey,
      'thumbnail_data': thumbnailData,
      'upload_status': 'pending',
      'created_at': jsIsoNow(),
      'clinic_id': clinicId.isNotEmpty ? clinicId : clinicKeyFor(clinic),
      'patient_id': patientId.isNotEmpty
          ? patientId
          : (patientKeyFor(name: patientName, phone: '${phone ?? ''}') ?? ''),
      '_mod': jsNow(),
      // م197 — الحجم الحقيقي لحظةَ الالتقاط. مفتاحٌ زائدٌ ⇒ يسكن كتلة
      // `data` فيسافر مع الحِمل، والخادم يجمع الصفوف بدل الوثوق بتقرير
      // آخرِ جهاز.
      if (bytes != null && bytes > 0) 'bytes': bytes,
      // SHA-256 of the stored full-resolution payload (not the preview).
      if (checksum != null && checksum.isNotEmpty) 'checksum': checksum,
      if (name.trim().isNotEmpty) 'name': name.trim(),
    };
    upsertLocal(xray);
    return xray;
  }

  /// Phase H — one patient's xrays INSIDE one clinic, with the self-healing
  /// legacy fallback (a row with NULL keys is matched by name, never hidden).
  /// م-عزل الهوية — [phone] (متى مُرِّر) يشدّ المطابقة إلى معرّف الهاتف
  /// (`patientKeyFor(name:, phone:)`) فلا تظهر صور سميٍّ بهاتف مختلف؛ مع
  /// **تراجع اسمي** للصفوف القديمة عديمة المعرّف (لا تختفي صورة قديمة).
  /// غيابُ الهاتف = السلوك القائم حرفياً (المطابقة بمعرّف الاسم/العيادة).
  List<Row> getByClinicPatient(String? clinic, String patientName,
      {Object? phone}) {
    final cid = clinicKeyFor(clinic);
    final ph = '${phone ?? ''}';
    final pid = patientKeyFor(name: patientName, phone: ph) ??
        patientName.trim();
    if (cid.isEmpty) {
      // بلا عيادة: نطابق المعرّف الهوياتي مع تراجع اسمي للصفوف عديمة المعرّف.
      final oc = db.ownerClause();
      final rows = db.query(
        'SELECT * FROM xrays WHERE _deleted = 0 '
        "AND (patient_id = ? OR (IFNULL(patient_id,'') = '' "
        "  AND TRIM(IFNULL(patient_name,'')) = ?))${oc.sql} "
        'ORDER BY created_at DESC',
        [pid, patientName.trim(), ...oc.params],
      );
      return [for (final r in rows) parseRowDataInPlace(r)];
    }
    final oc = db.ownerClause();
    final rows = db.query(
      'SELECT * FROM xrays WHERE _deleted = 0 '
      "AND (patient_id = ? OR (IFNULL(patient_id,'') = '' "
      "  AND TRIM(IFNULL(patient_name,'')) = ?)) "
      "AND (clinic_id = ? OR IFNULL(clinic_id,'') = '')${oc.sql} "
      'ORDER BY created_at DESC',
      [pid, patientName.trim(), cid, ...oc.params],
    );
    return [for (final r in rows) parseRowDataInPlace(r)];
  }

  /// Phase H — xrays for a stable patient link key (clinic-agnostic).
  List<Row> getByPatientId(String? patientId) {
    final pid = (patientId ?? '').trim();
    if (pid.isEmpty) return const [];
    final oc = db.ownerClause();
    final rows = db.query(
      'SELECT * FROM xrays WHERE _deleted = 0 '
      "AND (patient_id = ? OR (IFNULL(patient_id,'') = '' AND TRIM(IFNULL(patient_name,'')) = ?))${oc.sql} "
      'ORDER BY created_at DESC',
      [pid, pid, ...oc.params],
    );
    return [for (final r in rows) parseRowDataInPlace(r)];
  }

  /// Clean up thumbnails older than [maxAgeMs] — Phase 6 verify-before-cleanup:
  /// NEVER nulls the thumbnail of an image that is not confirmed uploaded.
  void cleanupOldThumbnails([int maxAgeMs = 30 * 24 * 60 * 60 * 1000]) {
    final cutoff = jsNow() - maxAgeMs;
    db.execute(
      'UPDATE xrays SET thumbnail_data = NULL '
      'WHERE _mod < ? AND thumbnail_data IS NOT NULL '
      "AND upload_status = 'uploaded' AND file_key IS NOT NULL",
      [cutoff],
    );
  }

  /// Count xrays for a patient.
  int countByPatient(String patientName) {
    final oc = db.ownerClause();
    final result = db.queryFirst(
      'SELECT COUNT(*) as cnt FROM xrays '
      'WHERE _deleted = 0 AND patient_name = ?${oc.sql}',
      [patientName, ...oc.params],
    );
    return (result?['cnt'] as int?) ?? 0;
  }
}
