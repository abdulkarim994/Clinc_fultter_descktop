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

import '../../core/finance/cash_payment.dart' show cashPaymentSqlCondition;
import '../../core/money.dart' show fromCents, toCents;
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
  List<Row> getByMonth(String month, {String? category,Set<String>? clinics}) {
    final owner=db.getOwnerUid();
    if (clinics!=null && (clinics.isEmpty || owner==null || owner.isEmpty)) return const [];
    final clinicSql=clinics==null?'': ' AND clinic_id IN (${List.filled(clinics.length,'?').join(',')}) AND owner_uid=?';
    final oc = db.ownerClause();
    final catSql = category == null ? '' : ' AND category = ?';
    // م216 — نطاقٌ مفهرس بدل `LIKE 'شهر%'` (الأخيرُ يُبطل فهرسَ التاريخ
    // فيمسح الجدولَ كاملاً في كل تقريرٍ شهري). النتائجُ متطابقة.
    final upper = monthUpperBound(month);
    final dateSql = upper == null ? 'date LIKE ?' : 'date >= ? AND date < ?';
    final dateParams =
        upper == null ? <Object?>['$month%'] : <Object?>['$month-01', upper];
    final rows = db.query(
      'SELECT * FROM expenses WHERE _deleted = 0 AND $dateSql$catSql$clinicSql${oc.sql} '
      'ORDER BY date DESC, created_at DESC',
      [...dateParams, ?category, ...?clinics,if(clinics!=null) owner,...oc.params],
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
      "SELECT COALESCE(SUM(CAST(ROUND(COALESCE(amount, 0) * 100) AS INTEGER)),0) AS s FROM expenses "
      "WHERE _deleted = 0 AND category = 'salary_withdrawal' "
      "AND employee_id = ? AND $dateSql${oc.sql}",
      [employeeId, ...dateParams, ...oc.params],
    );
    return fromCents(((r?['s'] as num?) ?? 0).toInt()).toDouble();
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
      'SELECT COUNT(*) AS c, COALESCE(SUM(CAST(ROUND(COALESCE(amount, 0) * 100) AS INTEGER)),0) AS s FROM expenses '
      "WHERE _deleted = 0 AND category = 'salary_withdrawal' "
      'AND employee_id = ?${oc.sql}',
      [employeeId, ...oc.params],
    );
    return (
      count: ((r?['c'] as num?) ?? 0).toInt(),
      total: fromCents(((r?['s'] as num?) ?? 0).toInt()).toDouble(),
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
      "SELECT COALESCE(SUM(CAST(ROUND(COALESCE(amount, 0) * 100) AS INTEGER)),0) AS s FROM expenses "
      "WHERE _deleted = 0 AND category = ? AND $dateSql${oc.sql}",
      [category, ...dateParams, ...oc.params],
    );
    return fromCents(((r?['s'] as num?) ?? 0).toInt()).toDouble();
  }

  /// إجماليات مصروفات شهرٍ مقسّمةً حسب نوع الدفع (لدمجها في الخزينة/الأرباح):
  /// total = كل الفئات؛ cash = كاش/نقد/نقدي؛ xfer = ما عداها. الغياب = كاش.
  ///
  /// م-مرحلة5 — الشرطُ من المصنِّف الموحّد (`cashPaymentSqlCondition` بفراغٍ
  /// = كاش) نظيرَ `expenseIsCash` حرفياً: كان `COALESCE(payment,'كاش')` يعدّ
  /// **النصَّ الفارغ** `''` تحويلاً بينما تعدّه دارت كاشاً، ولا يقصّ
  /// المسافات. الإجماليُّ `t` لا يتغيّر؛ يتغيّر توزيعُ الكاش/التحويل وحده.
  ({double total, double cash, double xfer}) monthExpenseTotals(String month,{Set<String>? clinics}) {
    final owner=db.getOwnerUid();
    if(clinics!=null&&(clinics.isEmpty||owner==null||owner.isEmpty)) return (total:0.0,cash:0.0,xfer:0.0);
    final clinicSql=clinics==null?'': ' AND clinic_id IN (${List.filled(clinics.length,'?').join(',')}) AND owner_uid=?';
    final oc = db.ownerClause();
    // م216 — نطاقٌ مفهرس بدل LIKE (انظر monthUpperBound).
    final upper = monthUpperBound(month);
    final dateSql = upper == null ? 'date LIKE ?' : 'date >= ? AND date < ?';
    final dateParams =
        upper == null ? <Object?>['$month%'] : <Object?>['$month-01', upper];
    final cashSql = cashPaymentSqlCondition('payment', emptyIsCash: true);
    final r = db.queryFirst(
      "SELECT COALESCE(SUM(CAST(ROUND(COALESCE(amount, 0) * 100) AS INTEGER)),0) AS t, "
      "COALESCE(SUM(CASE WHEN $cashSql "
      "THEN CAST(ROUND(COALESCE(amount, 0) * 100) AS INTEGER) ELSE 0 END),0) AS c, "
      "COALESCE(SUM(CASE WHEN NOT ($cashSql) "
      "THEN CAST(ROUND(COALESCE(amount, 0) * 100) AS INTEGER) ELSE 0 END),0) AS x "
      "FROM expenses WHERE _deleted = 0 AND $dateSql$clinicSql${oc.sql}",
      [...dateParams, ...?clinics,if(clinics!=null) owner,...oc.params],
    );
    double d(Object? v) => fromCents(((v as num?) ?? 0).toInt()).toDouble();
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
      "SELECT COALESCE(SUM(CAST(ROUND(COALESCE(amount, 0) * 100) AS INTEGER)),0) AS s FROM expenses "
      "WHERE _deleted = 0 AND category = 'salary_withdrawal' "
      "AND employee_id = ? AND date < ?${oc.sql}",
      [employeeId, boundary, ...oc.params],
    );
    return fromCents(((r?['s'] as num?) ?? 0).toInt()).toDouble();
  }

  // ══════════════════════════════════════════════════════════════════════
  //  المرحلة 8 — صفحاتٌ وبحثٌ وملخّصٌ منفصلٌ عن التفاصيل (بلا تغيير أرقام)
  // ══════════════════════════════════════════════════════════════════════

  /// شرطُ «بنودُ فترةٍ (+ قسمٌ اختياري + بحثٌ اختياري)» — نفسُ شرطِ
  /// [getByMonth] حرفياً (نطاقٌ مفهرسٌ + مرشّحُ المالك) مع مرشّحَي القسم
  /// والبحث. البحثُ `LIKE` على `title`/`note` بهروبِ `% _ \` فتبحث الرموزُ
  /// نفسُها لا كمحارف بدل.
  ({String sql, List<Object?> params}) _periodWhere(String month,
      {String? category, String query = ''}) {
    final oc = db.ownerClause();
    final upper = monthUpperBound(month);
    final dateSql = upper == null ? 'date LIKE ?' : 'date >= ? AND date < ?';
    final dateParams =
        upper == null ? <Object?>['$month%'] : <Object?>['$month-01', upper];
    final catSql = category == null ? '' : ' AND category = ?';
    final q = query.trim();
    final esc = q
        .replaceAll('\\', '\\\\')
        .replaceAll('%', '\\%')
        .replaceAll('_', '\\_');
    final like = '%$esc%';
    final searchSql = q.isEmpty
        ? ''
        : " AND (title LIKE ? ESCAPE '\\' OR note LIKE ? ESCAPE '\\')";
    return (
      sql: '_deleted = 0 AND $dateSql$catSql$searchSql${oc.sql}',
      params: [
        ...dateParams,
        ?category,
        if (q.isNotEmpty) ...[like, like],
        ...oc.params,
      ],
    );
  }

  /// ملخّصُ فترةٍ **بلا تفاصيل**: عددُ البنود ومجموعُها **بالقروش الصحيحة**
  /// (يقرأ عمودَ `amount` وحدَه، ويجمع بـ[toCents] كما يفعل `sumMoney`).
  ({int count, int cents}) periodSummary(String month,
      {String? category, String query = ''}) {
    final w = _periodWhere(month, category: category, query: query);
    final rows = db.query('SELECT amount FROM expenses WHERE ${w.sql}', w.params);
    var cents = 0;
    for (final r in rows) {
      cents += toCents(r['amount']);
    }
    return (count: rows.length, cents: cents);
  }

  /// إجمالي الشهر (كلُّ الأقسام) — **مطابقٌ** لـ
  /// `sumMoney(getByMonth(month), 'amount')` رقماً، بلا فكِّ كتلة صفٍّ واحد.
  num monthTotal(String month) => fromCents(periodSummary(month).cents);

  /// صفحةٌ من بنود فترةٍ مرتّبةً **أحدثُ أولاً**: `date ↓` ثم `_mod ↓` ثم
  /// `id ↓` (الترتيبُ نفسُه الذي تفرزه القائمةُ، مع `id` فاصلاً حتميّاً).
  ///
  /// مفتاحُ التصفّح ([after]) لا `OFFSET`: لا تكرارَ ولا فقدَ عند التعادل
  /// ولا عند إضافةِ بندٍ أثناء التصفّح.
  ExpensePage pageByMonth(String month,
      {String? category,
      String query = '',
      int limit = 50,
      ExpenseCursor? after}) {
    final lim = limit < 1 ? 50 : limit;
    final w = _periodWhere(month, category: category, query: query);
    final cur = after == null
        ? ''
        : ' AND (date < ? OR (date = ? AND (COALESCE(_mod,0) < ? '
            'OR (COALESCE(_mod,0) = ? AND id < ?))))';
    final rows = db.query(
      'SELECT * FROM expenses WHERE ${w.sql}$cur '
      'ORDER BY date DESC, COALESCE(_mod,0) DESC, id DESC LIMIT ?',
      [
        ...w.params,
        if (after != null) ...[
          after.date,
          after.date,
          after.mod,
          after.mod,
          after.id,
        ],
        lim + 1,
      ],
    );
    final hasMore = rows.length > lim;
    final items = [
      for (final r in (hasMore ? rows.sublist(0, lim) : rows))
        parseRowDataInPlace(r),
    ];
    final last = items.isEmpty ? null : items.last;
    return ExpensePage(
      items: items,
      hasMore: hasMore,
      next: last == null
          ? null
          : (
              date: '${last['date']}',
              mod: (last['_mod'] as num?) ?? 0,
              id: '${last['id']}',
            ),
    );
  }
}

/// مؤشّرُ صفحةٍ في [ExpensesRepository.pageByMonth].
typedef ExpenseCursor = ({String date, num mod, String id});

/// صفحةُ بنود.
class ExpensePage {
  const ExpensePage(
      {required this.items, required this.hasMore, required this.next});
  final List<Row> items;
  final bool hasMore;
  final ExpenseCursor? next;
}
