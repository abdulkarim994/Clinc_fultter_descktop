/// ============================================================================
///  م491 — **فهرسُ المرضى الدائم**: التحديثُ والبحث
/// ============================================================================
///
///  الجدولُ يبنيه bootstrap (هجرة `patientIndexStatements`) دفعةً واحدةً من
///  الصفوفِ المحلية؛ وهنا:
///    • `patientIndexOnWrite` — تُنادى من **منفذ الكتابة الوحيد** في
///      `BaseRepository` بعد كل upsert/bulk/حذفٍ لجدول المرضى، فتقرأ الحالةَ
///      المخزَّنةَ النهائية وتكتب صفَّ الفهرس (أو تحذفه لمقبورٍ).
///    • `searchPatientsIndexed` — ثلاثُ استعلاماتٍ مفهرسة (بادئةُ اسم ·
///      بادئةُ كود · جزءُ هاتف) تُدمَج بلا تكرارٍ بترتيب أُلفة:
///      الاسمُ أوّلاً ثم الكودُ ثم الهاتف، وداخلَ كلٍّ الأحدثُ زيارةً.
///
///  لا تُدخل هذه الطبقةُ التطبيعَ من عندها: كلُّه من `core/search/normalize`
///  — نفس دوالِّ الهجرة SQL توأماً.
library;

import '../../core/search/normalize.dart';
import '../db/local_db.dart';

/// تحديثُ صفِّ فهرسِ مريضٍ واحدٍ من الحالةِ المخزَّنة (بعد الكتابة).
///
/// تُقرأ القاعدةُ ولا يُبنى الصفُّ من خريطة الكتابة: الكتابةُ قد تكون جزئيةً
/// (`upsertRecord` يكتب الأعمدةَ الحاضرةَ فقط) فيكون الصفُّ المخزَّنُ هو
/// الحقيقةَ الكاملة.
void patientIndexOnWrite(LocalDb db, String patientId) {
  if (patientId.isEmpty) return;
  try {
    final row = db.queryFirst(
      'SELECT name, phone, file_code, last_visit, IFNULL(_deleted, 0) d '
      'FROM patients WHERE id = ?',
      [patientId],
    );
    if (row == null || '${row['d']}' == '1') {
      db.execute(
        'DELETE FROM patient_index WHERE patient_id = ?',
        [patientId],
      );
      return;
    }
    db.execute(
      'INSERT OR REPLACE INTO patient_index '
      '(patient_id, name_norm, phone_norm, file_code_norm, last_visit, '
      "updated_at) VALUES (?, ?, ?, ?, ?, datetime('now'))",
      [
        patientId,
        normalizeSearchName('${row['name'] ?? ''}'),
        normalizeSearchPhone(row['phone']),
        normalizeForCodePrefix('${row['file_code'] ?? ''}'),
        row['last_visit'],
      ],
    );
  } catch (_) {
    /* أفضلُ جهد — لا يُسقط كتابةَ المريض */
  }
}

/// بحثٌ محليٌّ مفهرسٌ دقيقٌ — يعيد صفوفاً خامّةً من `patients` (غيرَ مفكوكة)،
/// فالمُستدعي (الريبو) يمرّرها على `parseRowDataInPlace`.
///
/// [limit] سقفٌ صريحٌ لكل استعلام (قاعدة السقوف): لا نتيجةَ ناقصةً بلا بيان.
List<Row> searchPatientsIndexed(
  LocalDb db,
  String query, {
  int limit = 10,
}) {
  final q = query.trim();
  if (q.isEmpty || limit <= 0) return const [];

  final nq = normalizeSearchName(q);
  final cq = normalizeForCodePrefix(q);
  final pq = normalizeSearchPhone(q);

  final oc = db.ownerClause();
  final seen = <String>{};
  final out = <Row>[];

  List<Row> run(String where, List<Object?> params) {
    try {
      return db.query(
        'SELECT p.* FROM patient_index i '
        'JOIN patients p ON p.id = i.patient_id '
        'WHERE IFNULL(p._deleted, 0) = 0${oc.sql} AND ($where) '
        'ORDER BY p.last_visit DESC, p.name ASC LIMIT ?',
        [...oc.params, ...params, limit],
      );
    } catch (_) {
      return const [];
    }
  }

  void absorb(List<Row> rows) {
    for (final r in rows) {
      if (seen.add('${r['id']}')) out.add(r);
    }
  }

  // ١) بادئةُ الاسم المطبَّع — الأُلفةُ الأعلى.
  //
  // نطاقُ `>= .. <` بدل `LIKE` عن قصد: شرطُ `ESCAPE` يُلغي تحسينَ الفهرس
  // في SQLite فيتحوّل البحثُ إلى مسحٍ كامل، والنطاقُ يستعمل
  // `idx_patient_index_name` مباشرةً (نفسُ الدلالة: بادئةٌ حرفية بلا أنماط).
  if (nq.isNotEmpty) {
    absorb(run(
      'i.name_norm >= ? AND i.name_norm < ?',
      [nq, '$nq\uffff'],
    ));
  }
  // ٢) بادئةُ رقم الملفّ.
  if (cq.isNotEmpty) {
    absorb(run(
      'i.file_code_norm >= ? AND i.file_code_norm < ?',
      [cq, '$cq\uffff'],
    ));
  }
  // ٣) أيُّ جزءٍ من الهاتف (٣ أرقامٍ على الأقل — وإلا فهي ضجّة).
  if (pq.length >= 3) {
    absorb(run('instr(i.phone_norm, ?) > 0', [pq]));
  }

  if (out.length > limit) return out.sublist(0, limit);
  return out;
}
