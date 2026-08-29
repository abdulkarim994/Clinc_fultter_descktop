/// ============================================================================
///  Expenses Repository — مصروفات العيادة.
/// ============================================================================
///
///  الفئات (`category`):
///    • `salary_withdrawal` — سحب راتب موظف (`employee_id` مضبوط، `date` تاريخ السحب)
///    • `cleaning`          — مواد التنظيف
///    • `dental`            — المواد السنية / مواد العيادة
///    • `other`             — مصروفات أخرى
///
///  كيان متزامن جديد يتدفّق عبر `sync_rows` العام (لا جدول خادم جديد). توحيد
///  السحوبات مع المصروفات في جدولٍ واحد يمنح إجمالياً واحداً واستعلامَ طباعةٍ
///  يومياً واحداً يشمل كل شيء.
library;

import '../db/local_db.dart';
import 'base_repository.dart';

const _columns = [
  'id', 'clinic_id', 'category', 'title', 'amount', 'date', 'employee_id',
  'payment', 'note', 'created_at', 'updated_at',
  '_mod', '_hlc', '_deleted', '_dirty', '_origin', 'server_seq', 'owner_uid',
  'data',
];

class ExpensesRepository extends BaseRepository {
  ExpensesRepository(LocalDb db) : super(db, 'expenses', _columns);

  /// بنود شهرٍ ما (`date` يبدأ بـ `YYYY-MM`)، أحدث أولاً. أساس القوائم
  /// والإجمالي الشهري. مرشّح [category] اختياري لقائمة قسمٍ بعينه.
  List<Row> getByMonth(String month, {String? category}) {
    final oc = db.ownerClause();
    final catSql = category == null ? '' : ' AND category = ?';
    // م216 — نطاقٌ مفهرس بدل `LIKE 'شهر%'` (الأخيرُ يُبطل فهرسَ التاريخ
    // فيمسح الجدولَ كاملاً في كل تقريرٍ شهري). النتائجُ متطابقة.
    final upper = monthUpperBound(month);
    final dateSql = upper == null ? 'date LIKE ?' : 'date >= ? AND date < ?';
    final dateParams =
        upper == null ? <Object?>['$month%'] : <Object?>['$month-01', upper];
    final rows = db.query(
      'SELECT * FROM expenses WHERE _deleted = 0 AND $dateSql$catSql${oc.sql} '
      'ORDER BY date DESC, created_at DESC',
      [...dateParams, ?category, ...oc.params],
    );
    return [for (final r in rows) parseRowDataInPlace(r)];
  }

  /// بنود يومٍ بعينه (`date == day`, بصيغة `YYYY-MM-DD`) — أساس طباعة استهلاك
  /// اليوم في الدفعة القادمة.
  List<Row> getByDay(String day) {
    final oc = db.ownerClause();
    final rows = db.query(
      'SELECT * FROM expenses WHERE _deleted = 0 AND date = ?${oc.sql} '
      'ORDER BY created_at DESC',
      [day, ...oc.params],
    );
    return [for (final r in rows) parseRowDataInPlace(r)];
  }

  /// مجموع سحوبات موظفٍ في شهر (فئة `salary_withdrawal`). أساس حساب المتبقّي
  /// — يصفّر تلقائياً مطلع كل شهر لأنه يقيّد بـ `date LIKE 'month%'`.
  double salaryWithdrawn(String month, String employeeId) {
    final oc = db.ownerClause();
    // م216 — نطاقٌ مفهرس بدل LIKE (انظر monthUpperBound).
    final upper = monthUpperBound(month);
    final dateSql = upper == null ? 'date LIKE ?' : 'date >= ? AND date < ?';
    final dateParams =
        upper == null ? <Object?>['$month%'] : <Object?>['$month-01', upper];
    final r = db.queryFirst(
      "SELECT COALESCE(SUM(amount),0) AS s FROM expenses "
      "WHERE _deleted = 0 AND category = 'salary_withdrawal' "
      "AND employee_id = ? AND $dateSql${oc.sql}",
      [employeeId, ...dateParams, ...oc.params],
    );
    return ((r?['s'] as num?) ?? 0).toDouble();
  }

  /// سحوبات موظفٍ في شهر، أحدث أولاً (لتفصيل الموظف).
  List<Row> salaryWithdrawals(String month, String employeeId) {
    final oc = db.ownerClause();
    // م216 — نطاقٌ مفهرس بدل LIKE (انظر monthUpperBound).
    final upper = monthUpperBound(month);
    final dateSql = upper == null ? 'date LIKE ?' : 'date >= ? AND date < ?';
    final dateParams =
        upper == null ? <Object?>['$month%'] : <Object?>['$month-01', upper];
    final rows = db.query(
      "SELECT * FROM expenses WHERE _deleted = 0 "
      "AND category = 'salary_withdrawal' AND employee_id = ? AND $dateSql"
      "${oc.sql} ORDER BY date DESC, created_at DESC",
      [employeeId, ...dateParams, ...oc.params],
    );
    return [for (final r in rows) parseRowDataInPlace(r)];
  }

  /// م201 — **كلُّ** مسحوبات موظفٍ بلا قيدِ شهر: عددُها ومجموعُها.
  ///
  ///  وُجدت لأن حوار حذف الموظف كان يحذف بلا أن يعرف — ولا أن يُعرِّف — أن
  ///  للموظف سجلاً مالياً. والمالك طلب تنبيهاً يوضح المبالغ ويخيّر في
  ///  مصيرها، وذلك يستلزم رقماً حقيقياً لا قيداً بالشهر المعروض.
  ({int count, double total}) salaryWithdrawalsAll(String employeeId) {
    final oc = db.ownerClause();
    final r = db.queryFirst(
      'SELECT COUNT(*) AS c, COALESCE(SUM(amount),0) AS s FROM expenses '
      "WHERE _deleted = 0 AND category = 'salary_withdrawal' "
      'AND employee_id = ?${oc.sql}',
      [employeeId, ...oc.params],
    );
    return (
      count: ((r?['c'] as num?) ?? 0).toInt(),
      total: ((r?['s'] as num?) ?? 0).toDouble(),
    );
  }

  /// م201 — معرّفاتُ كل مسحوبات موظف (لحذفها إن اختار المدير ذلك صراحةً).
  List<String> salaryWithdrawalIds(String employeeId) {
    final oc = db.ownerClause();
    final rows = db.query(
      'SELECT id FROM expenses WHERE _deleted = 0 '
      "AND category = 'salary_withdrawal' AND employee_id = ?${oc.sql}",
      [employeeId, ...oc.params],
    );
    return [for (final r in rows) '${r['id']}'];
  }

  /// مجموع فئةٍ في شهر (للأقسام والإجمالي).
  double categoryTotal(String month, String category) {
    final oc = db.ownerClause();
    // م216 — نطاقٌ مفهرس بدل LIKE (انظر monthUpperBound).
    final upper = monthUpperBound(month);
    final dateSql = upper == null ? 'date LIKE ?' : 'date >= ? AND date < ?';
    final dateParams =
        upper == null ? <Object?>['$month%'] : <Object?>['$month-01', upper];
    final r = db.queryFirst(
      "SELECT COALESCE(SUM(amount),0) AS s FROM expenses "
      "WHERE _deleted = 0 AND category = ? AND $dateSql${oc.sql}",
      [category, ...dateParams, ...oc.params],
    );
    return ((r?['s'] as num?) ?? 0).toDouble();
  }

  /// إجماليات مصروفات شهرٍ مقسّمةً حسب نوع الدفع (لدمجها في الخزينة/الأرباح):
  /// total = كل الفئات؛ cash = كاش/نقد/نقدي؛ xfer = ما عداها. الغياب = كاش.
  ({double total, double cash, double xfer}) monthExpenseTotals(String month) {
    final oc = db.ownerClause();
    // م216 — نطاقٌ مفهرس بدل LIKE (انظر monthUpperBound).
    final upper = monthUpperBound(month);
    final dateSql = upper == null ? 'date LIKE ?' : 'date >= ? AND date < ?';
    final dateParams =
        upper == null ? <Object?>['$month%'] : <Object?>['$month-01', upper];
    final r = db.queryFirst(
      "SELECT COALESCE(SUM(amount),0) AS t, "
      "COALESCE(SUM(CASE WHEN COALESCE(payment,'كاش') IN ('كاش','نقد','نقدي') "
      "THEN amount ELSE 0 END),0) AS c, "
      "COALESCE(SUM(CASE WHEN COALESCE(payment,'كاش') NOT IN ('كاش','نقد','نقدي') "
      "THEN amount ELSE 0 END),0) AS x "
      "FROM expenses WHERE _deleted = 0 AND $dateSql${oc.sql}",
      [...dateParams, ...oc.params],
    );
    double d(Object? v) => ((v as num?) ?? 0).toDouble();
    return (total: d(r?['t']), cash: d(r?['c']), xfer: d(r?['x']));
  }

  /// المسحوب التراكمي من راتب موظفٍ حتى نهاية [month] شاملاً (كل السحوبات
  /// المؤرّخة قبل أوّل الشهر التالي). أساس سياسة ترحيل الرواتب.
  double salaryWithdrawnThrough(String month, String employeeId) {
    final parts = month.split('-');
    final y = int.parse(parts[0]);
    final m = int.parse(parts[1]);
    final ny = m == 12 ? y + 1 : y;
    final nm = m == 12 ? 1 : m + 1;
    final boundary =
        '${ny.toString().padLeft(4, '0')}-${nm.toString().padLeft(2, '0')}-01';
    final oc = db.ownerClause();
    final r = db.queryFirst(
      "SELECT COALESCE(SUM(amount),0) AS s FROM expenses "
      "WHERE _deleted = 0 AND category = 'salary_withdrawal' "
      "AND employee_id = ? AND date < ?${oc.sql}",
      [employeeId, boundary, ...oc.params],
    );
    return ((r?['s'] as num?) ?? 0).toDouble();
  }
}
