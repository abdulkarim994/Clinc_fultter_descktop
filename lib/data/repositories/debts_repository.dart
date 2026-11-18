/// ============================================================================
///  Debts Repository — port of repositories/debts.repository.js
/// ============================================================================
library;

import '../../core/utils/js_compat.dart';
import '../db/local_db.dart';
import 'base_repository.dart';

const _columns = [
  'id',
  'patient_name',
  'total_amount',
  'paid_amount',
  'remaining',
  'status',
  'created_at',
  'updated_at',
  '_mod',
  '_deleted',
  'data',
  'owner_uid',
  '_hlc',
  '_dirty',
  '_origin',
  'server_seq',
  'clinic_id',
  'patient_id',
];

class DebtsMonthlyTotals {
  const DebtsMonthlyTotals({required this.count, required this.remaining});

  final int count;
  final double remaining;
}

class DebtsRepository extends BaseRepository {
  DebtsRepository(LocalDb db) : super(db, 'debts', _columns);

  List<Row> getUnpaidDebts() {
    final oc = db.ownerClause();
    final rows = db.query(
      "SELECT * FROM debts WHERE _deleted = 0 AND status != 'paid'${oc.sql} "
      'ORDER BY updated_at DESC',
      oc.params,
    );
    return [for (final r in rows) parseRowDataInPlace(r)];
  }

  List<Row> getDebtsByPatient(String patientName) {
    final oc = db.ownerClause();
    final rows = db.query(
      'SELECT * FROM debts WHERE _deleted = 0 AND patient_name = ?${oc.sql} '
      'ORDER BY updated_at DESC',
      [patientName, ...oc.params],
    );
    return [for (final r in rows) parseRowDataInPlace(r)];
  }

  /// Phase 4.1 — debts by the stable `patient_id` link key (indexed).
  /// (نظيرُ `records.getByPatientId` — للمسارات المقصورة م472/P1 التي لا
  /// تعتمد تطابقَ الاسمِ الحرفيّ، فالأسماءُ تتباين بين الصفوف.)
  List<Row> getByPatientId(String? patientId) {
    if (patientId == null || patientId.isEmpty) return const [];
    final oc = db.ownerClause();
    final rows = db.query(
      'SELECT * FROM debts WHERE _deleted = 0 AND patient_id = ?${oc.sql} '
      'ORDER BY updated_at DESC',
      [patientId, ...oc.params],
    );
    return [for (final r in rows) parseRowDataInPlace(r)];
  }

  /// Phase 3.2b — indexed monthly debt totals (unpaid debts whose blob `date`
  /// falls in `month`, summing `remaining`). Ported verbatim.
  DebtsMonthlyTotals? getMonthlyTotals(String? month) {
    if (month == null || month.isEmpty) return null;
    final oc = db.ownerClause('AND');
    // م225 — كان هذا آخرَ استعلامٍ ماليٍّ يمسح جدولَه كاملاً بعد م216:
    // `LIKE` على `json_extract` لا فهرسَ له إطلاقاً (قِيس: `SCAN debts`).
    //
    // صار **شرطَ نطاقٍ على التعبير نفسِه حرفياً** ليطابق فهرسَ التعبير
    // `idx_debts_data_date`. والحدُّ الأعلى أولُ يومٍ من الشهر التالي —
    // حصريٌّ، ونفسُ حسابِ `monthUpperBound` المستعمَل في بقية الجداول.
    //
    // **تكافؤُ النتيجة:** المقارنةُ النصّية على `YYYY-MM-DD` مطابقةٌ
    // للترتيب الزمني، و`LIKE 'YYYY-MM%'` يساوي `>= 'YYYY-MM-01' AND
    // < أولِ التالي` لكلِّ تاريخٍ صحيحِ الصيغة. وصفٌّ بلا تاريخٍ كان
    // يسقط بالشرط القديم (`IFNULL(...,'') LIKE 'YYYY-MM%'` كاذبٌ للفراغ)
    // ويسقط بالجديد أيضاً (`NULL >= ?` غيرُ محقَّق) — فلا فرق.
    final upper = monthUpperBound(month);
    if (upper == null) {
      // صيغةٌ شاذّة: نتراجع إلى السلوك القديم حرفياً بدل أن نُخطئ.
      final rows = db.query(
        '''SELECT
           COUNT(*) AS cnt,
           ROUND(SUM(COALESCE(remaining, json_extract(data,'\$.remaining'), 0)), 2) AS rem
         FROM debts
         WHERE _deleted = 0 AND IFNULL(status, '') <> 'paid'
           AND IFNULL(json_extract(data,'\$.date'), '') LIKE ?${oc.sql}''',
        ['$month%', ...oc.params],
      );
      final r = rows.isNotEmpty ? rows.first : const <String, Object?>{};
      return DebtsMonthlyTotals(
        count: jsNumOr0(r['cnt']).toInt(),
        remaining: jsNumOr0(r['rem']),
      );
    }
    final rows = db.query(
      '''SELECT
         COUNT(*) AS cnt,
         ROUND(SUM(COALESCE(remaining, json_extract(data,'\$.remaining'), 0)), 2) AS rem
       FROM debts
       WHERE _deleted = 0 AND IFNULL(status, '') <> 'paid'
         AND json_valid(data)
         AND json_extract(data,'\$.date') >= ?
         AND json_extract(data,'\$.date') < ?${oc.sql}''',
      ['$month-01', upper, ...oc.params],
    );
    final row = rows.isNotEmpty ? rows.first : const <String, Object?>{};
    return DebtsMonthlyTotals(
      count: jsNumOr0(row['cnt']).toInt(),
      remaining: jsNumOr0(row['rem']),
    );
  }

  /// م472-بطء (إصلاح ٣) — **إجماليُ متبقّي الديون غيرِ المسدَّدة بجمعٍ في SQL**
  /// بدل `getAll()` ثم جمعٍ في دارت (كان يُنادى على نبضةِ كلِّ تغييرٍ ماليّ).
  ///
  /// 🔴 **نفسُ دلالة `openDebtsRemaining` حرفياً** — وفارقٌ دقيقٌ يهمّ:
  /// دارت يقبل صفّاً **بلا حالة** (`d['status'] != 'paid'` صحيحٌ لـnull)،
  /// و`status <> 'paid'` في SQL كان **يُسقطه** (`NULL <> 'paid'` ⇒ NULL).
  /// فـ`IFNULL(status,'') <> 'paid'` تُدخله كما يُدخله دارت — والاختبارُ يثبته.
  num openRemainingTotal() {
    final oc = db.ownerClause();
    final r = db.queryFirst(
      "SELECT COALESCE(SUM(COALESCE(remaining, "
      "json_extract(data,'\$.remaining'), 0)), 0) s FROM debts "
      "WHERE _deleted = 0 AND IFNULL(status,'') <> 'paid'${oc.sql}",
      oc.params,
    );
    return jsNumOr0(r?['s']);
  }

  Row? markAsPaid(String id) {
    final debt = getById(id);
    if (debt == null) return null;
    final updated = {...debt, 'id': id, 'status': 'paid', '_mod': jsNow()};
    upsert(updated);
    return updated;
  }

  /// Add a payment — literal port INCLUDING the JS `||` coercion quirks
  /// (`Number(debt.paidAmount || debt.paid_amount) || 0`): a 0 value falls
  /// through to the snake_case column, exactly like the original.
  Row? addPayment(String id, num amount) {
    final debt = getById(id);
    if (debt == null) return null;
    final paidAmount =
        jsNumOr0(jsOr(debt['paidAmount'], debt['paid_amount'])) +
        jsNumber(amount);
    final remaining =
        jsNumOr0(
          jsOr(jsOr(debt['totalAmount'], debt['total_amount']), debt['total']),
        ) -
        paidAmount;
    final updated = <String, Object?>{
      ...debt,
      'id': id,
      'paidAmount': paidAmount,
      'paid_amount': paidAmount,
      'remaining': remaining > 0 ? remaining : 0,
      '_mod': jsNow(),
    };
    if (remaining <= 0) updated['status'] = 'paid';
    upsert(updated);
    return updated;
  }
}
