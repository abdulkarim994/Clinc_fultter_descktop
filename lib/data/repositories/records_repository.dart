/// ============================================================================
///  Records (treatments) Repository — port of records.repository.js
/// ============================================================================
library;

import '../../core/utils/js_compat.dart';
import '../db/local_db.dart';
import '../db/visit_indexes.dart';
import 'base_repository.dart';

const _columns = [
  'id', 'patient_name', 'date', 'service', 'amount', 'clinic',
  'created_at', 'updated_at', '_mod', '_deleted', 'data',
  'clinic_id', '_hlc', '_dirty', '_origin', 'server_seq', 'owner_uid',
  // Phase 2a hot financial columns (names match the record keys exactly so
  // prepareForStorage routes them to columns, not the blob).
  'payment', 'isDebt', 'isPros', 'isDebtPayment', 'debtId',
  'patient_id',
  // م265/د-1 — عمودان محليّان صِرفان: يُحذفان قبل السلك في `buildOp`،
  // ولا يدهسهما صفٌّ قادمٌ من الخادم (يكتب الحاضرَ في خريطته فقط).
  '_tier', '_tier_at',
];

/// Monthly financial totals — mirror of getMonthlyTotals()'s return shape.
class RecordsMonthlyTotals {
  const RecordsMonthlyTotals({
    required this.count,
    required this.cash,
    required this.xfer,
    required this.total,
    required this.doctorShare,
    required this.clinicShare,
  });

  final int count;
  final double cash;
  final double xfer;
  final double total;
  final int doctorShare;
  final double clinicShare;
}

class RecordsRepository extends BaseRepository {
  RecordsRepository(LocalDb db) : super(db, 'records', _columns);

  List<Row> getByDateRange(String from, String through) {
    final oc = db.ownerClause();
    final bounded = through.trim().isNotEmpty;
    final rows = db.query(
      'SELECT * FROM records WHERE _deleted = 0 AND date >= ? '
      '${bounded ? 'AND date <= ? ' : ''}${oc.sql} ORDER BY date ASC',
      [from, if (bounded) through, ...oc.params],
    );
    return [for (final r in rows) parseRowDataInPlace(r)];
  }

  List<Row> getByDebtId(String debtId) {
    if (debtId.isEmpty) return const [];
    final oc = db.ownerClause();
    final rows = db.query(
      'SELECT * FROM records WHERE _deleted = 0 AND debtId = ?${oc.sql}',
      [debtId, ...oc.params],
    );
    return [for (final r in rows) parseRowDataInPlace(r)];
  }

  List<Row> getByMonth(String month) {
    final oc = db.ownerClause();
    // م216 — نطاقٌ مفهرس بدل `LIKE 'شهر%'` (انظر `monthUpperBound`).
    final upper = monthUpperBound(month);
    final dateSql = upper == null ? 'date LIKE ?' : 'date >= ? AND date < ?';
    final dateParams = upper == null
        ? <Object?>['$month%']
        : <Object?>['$month-01', upper];
    final rows = db.query(
      'SELECT * FROM records WHERE _deleted = 0 AND $dateSql${oc.sql} '
      'ORDER BY date DESC',
      [...dateParams, ...oc.params],
    );
    return [for (final r in rows) parseRowDataInPlace(r)];
  }

  /// One keyset page of treatment records, newest first, excluding
  /// prosthetics (`isPros = 0`) to match the flat records list.
  PageResult getRecordsPage({
    int limit = 50,
    PageCursor? cursor,
    bool includePros = false,
  }) => getPage(
    orderBy: 'date',
    dir: 'DESC',
    limit: limit,
    cursor: cursor,
    where: includePros ? '' : 'COALESCE(isPros,0) = 0',
  );

  // ════════════════════════════════════════════════════════════════════════
  //  م472/البند 11 (ي-2) — **القراءةُ النحيفة**: بلا حقل `report`
  // ════════════════════════════════════════════════════════════════════════
  //
  // تقريرُ الأسنان (`data.report`) أثقلُ حقلٍ في كتلة السجل. ومساراتُ
  // قائمة المرضى **لا تحتاج محتواه بل علماً بوجوده** (`anyReport`). فهذه
  // القراءةُ تُرجع **نفسَ الكتلة بنفس مفاتيحها** ناقصَ `report`، وتحسب
  // وجودَه علماً في SQL (`_hasReport`).
  //
  // ## 🔴 لماذا `json_remove` لا `json_extract` لكلِّ حقل
  //
  // صيغةُ «استخراج كلِّ حقل» (م283) **سقطت**: (أ) تكسر `installments as
  // List?` فتفقد قائمةً حقيقية، و(ب) تُفسد عقدَ `containsKey`، ومكسبُها
  // ×1.8 فقط. أمّا `json_remove` فيُبقي كلَّ حقلٍ **بنوعه الحقيقي**، فـ
  // `parseRowDataInPlace` يعمل كما هو. والدليلُ مُشغَّلٌ في
  // `test/perf/y2_records_probe.dart`: كلُّ حقلٍ عدا `report` مطابقٌ حرفياً،
  // والقوائمُ محفوظة، ولا تسرُّبَ لمحتوى التقرير.
  //
  // ## 🔴 والأعمدةُ من المخطَّط الحيّ (`knownColumns`) لا تُعدَّد بيدي
  //
  // تعديدُها يدوياً يُسقط أعمدةً تضيفها الترحيلاتُ (`clinic_id` · `_hlc` …)
  // **صامتةً** — خطأٌ ينتظر أن يقع. فالمرآةُ المضبوطةُ للجدول هي المصدر.
  late final String _leanSelectPrefix = () {
    final passthrough = knownColumns.where((c) => c != 'data').join(', ');
    // 🔴 العلَمُ يحاكي `_entryHasReport` **حرفياً** لا «الوجودَ» فقط:
    //   • `report` قائمةٌ ⇒ غيرُ فارغة.
    //   • `report` كائنٌ ⇒ `report.entries` قائمةٌ غيرُ فارغة.
    //   • غيرُ ذلك (غائبٌ · فارغٌ · نوعٌ آخر) ⇒ صفر.
    // (الوجودُ المجرّد كان **يفترق** عن المسار الكامل عند تقريرٍ فارغٍ صريح.
    const hasReport =
        "CASE "
        "WHEN json_type(data, '\$.report') = 'array' "
        "  THEN json_array_length(data, '\$.report') > 0 "
        "WHEN json_type(data, '\$.report') = 'object' "
        "  THEN json_array_length(data, '\$.report.entries') > 0 "
        "ELSE 0 END AS _hasReport";
    return 'SELECT $passthrough, '
        "json_remove(data, '\$.report') AS data, "
        '$hasReport ';
  }();

  List<Row> _leanQuery(String where, List<Object?> params) {
    final oc = db.ownerClause();
    final rows = db.query(
      '$_leanSelectPrefix FROM $tableName '
      'WHERE _deleted = 0 $where${oc.sql} ORDER BY rowid',
      [...params, ...oc.params],
    );
    for (final r in rows) {
      parseRowDataInPlace(r);
    }
    return rows;
  }

  /// كلُّ السجلات الحيّة قراءةً نحيفة (بلا تقرير الأسنان) — نظيرُ [getAll].
  List<Row> getLeanAll() => _leanQuery('', const []);

  /// السجلاتُ الحيّة لأسماءٍ بعينها قراءةً نحيفة — نظيرُ
  /// [BaseRepository.getByBlobNames] بالشرط والفصل نفسِهما.
  List<Row> getLeanByBlobNames(Iterable<String> names) {
    final want = {
      for (final n in names)
        if (n.trim().isNotEmpty) n.trim(),
    }.toList();
    if (want.isEmpty) return const [];
    final out = <Row>[];
    const chunk = 500;
    for (var i = 0; i < want.length; i += chunk) {
      final slice = want.sublist(
        i,
        i + chunk > want.length ? want.length : i + chunk,
      );
      final marks = List.filled(slice.length, '?').join(',');
      out.addAll(
        _leanQuery("AND json_extract(data, '\$.name') IN ($marks)", slice),
      );
    }
    return out;
  }

  /// Phase 4.1 — records by the stable `patient_id` link key (indexed).
  List<Row> getByPatientId(String? patientId) {
    if (patientId == null || patientId.isEmpty) return const [];
    final oc = db.ownerClause();
    final rows = db.query(
      'SELECT * FROM records WHERE _deleted = 0 AND patient_id = ?${oc.sql} '
      'ORDER BY date DESC',
      [patientId, ...oc.params],
    );
    return [for (final r in rows) parseRowDataInPlace(r)];
  }

  /// Return only possible repeat checks. The domain gate still validates the
  /// analysis flag and resolves inherited phones across the owner's clinics.
  List<Row> analysisCandidates(String analysisName) {
    final oc = db.ownerClause();
    final rows = db.query(
      'SELECT * FROM records WHERE _deleted = 0 AND '
      '$analysisNameExpression IS NOT NULL AND $analysisNameExpression = ? '
      '${oc.sql} ORDER BY rowid',
      [analysisName, ...oc.params],
    );
    return [for (final row in rows) parseRowDataInPlace(row)];
  }

  List<Row> getByPatient(String patientName) {
    final oc = db.ownerClause();
    final rows = db.query(
      'SELECT * FROM records WHERE _deleted = 0 AND patient_name = ?${oc.sql} '
      'ORDER BY date DESC',
      [patientName, ...oc.params],
    );
    return [for (final r in rows) parseRowDataInPlace(r)];
  }

  /// Phase 2a — indexed monthly financial totals computed in SQL, proven 1:1
  /// at cent precision against the JS aggregate. Ported verbatim, including
  /// the per-row frozen `_rateSnapshot` doctor split and the prosthetic-debt-
  /// payment exclusion.
  RecordsMonthlyTotals? getMonthlyTotals(String? month, [num doctorPct = 50]) {
    if (month == null || month.isEmpty) return null;
    final oc = db.ownerClause('AND');
    // م216 — نطاقٌ مفهرس بدل `LIKE 'شهر%'`: هذا أثقلُ استعلامٍ ماليٍّ في
    // التطبيق وكان يمسح `records` كاملاً في كل عرضٍ للأرباح.
    final upper = monthUpperBound(month);
    final dateSql = upper == null ? 'date LIKE ?' : 'date >= ? AND date < ?';
    final dateParams = upper == null
        ? <Object?>['$month%']
        : <Object?>['$month-01', upper];
    final rows = db.query(
      '''WITH rec AS (
         SELECT amount, payment,
           COALESCE(isDebt,0) AS isDebt, COALESCE(isPros,0) AS isPros,
           COALESCE(isDebtPayment,0) AS isDebtPayment, debtId,
           COALESCE(json_extract(data,'\$.isAnalysis'),0) AS isAnalysis,
           json_extract(data,'\$._rateSnapshot.doctorPct') AS snapPct
         FROM records
         WHERE _deleted = 0 AND $dateSql${oc.sql}
       ),
       r AS (
         SELECT rec.*,
           CASE WHEN json_extract(d.data,'\$.type') = 'prosthetic' THEN 1 ELSE 0 END AS isProsDebtPay
         FROM rec LEFT JOIN debts d ON d.id = rec.debtId AND d._deleted = 0
       ),
       inc AS (
         -- نظام «التحاليل» — استبعاد صفوف التحاليل احترازاً (معزولة مالياً).
         SELECT * FROM r WHERE isProsDebtPay = 0 AND COALESCE(isAnalysis,0) = 0 AND (
           (isDebt = 0 AND isPros = 0 AND isDebtPayment = 0 AND IFNULL(payment,'') <> 'دين')
           OR isDebtPayment = 1)
       )
       SELECT
         SUM(CASE WHEN isDebtPayment = 0 THEN 1 ELSE 0 END) AS cnt,
         ROUND(SUM(CASE WHEN payment IN ('كاش','نقد','نقدي') THEN amount ELSE 0 END), 2) AS cash,
         ROUND(SUM(amount), 2) AS total,
         SUM(amount * (COALESCE(snapPct, ?) / 100.0)) AS docShareRaw
       FROM inc''',
      [...dateParams, ...oc.params, doctorPct],
    );
    final row = rows.isNotEmpty ? rows.first : const <String, Object?>{};
    final cash = jsNumOr0(row['cash']);
    final total = jsNumOr0(row['total']);
    // Per-row split using each operation's frozen `_rateSnapshot` (COALESCE to
    // the live doctorPct only for legacy rows) — byte-parity with the JS sum.
    final doctorShare = jsRound(jsNumOr0(row['docShareRaw']));
    return RecordsMonthlyTotals(
      count: jsNumOr0(row['cnt']).toInt(),
      cash: cash,
      xfer: round2(total - cash),
      total: total,
      doctorShare: doctorShare,
      clinicShare: round2(total - doctorShare),
    );
  }
}
