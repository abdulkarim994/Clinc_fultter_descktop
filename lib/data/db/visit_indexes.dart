import '../../core/utils/ar_normalize.dart';

/// The native normalizer uses ASCII lower/trim and five space folds. Keep
/// uncommon scripts, other whitespace and residual runs in a small exception
/// index so the exact Dart normalizer remains authoritative for those rows.
final visitNameExpression = arNormSql('name');
final visitNameException =
    "CASE WHEN name GLOB '*[^ -~؀-ۿ]*' OR instr($visitNameExpression, '  ') > 0 THEN 1 ELSE 0 END";

const analysisNameExpression =
    r"CASE WHEN json_valid(data) THEN json_extract(data, '$.analysisName') END";

const revenueFlagExpression = r"CASE WHEN json_valid(data) THEN json_extract(data, '$.isAnalysis') END";
const revenueIncomeExpression =
    r"CASE WHEN json_valid(data) THEN json_extract(data, '$.incomeDate') END";
final visitReadIndexes = [
  'CREATE INDEX IF NOT EXISTS idx_records_revenue_day ON records($revenueIncomeExpression, owner_uid, id) WHERE _deleted = 0 AND $revenueFlagExpression IS NOT NULL',
  for (final table in ['records', 'prosthetics'])
    '''CREATE INDEX IF NOT EXISTS idx_visit_page_$table
       ON $table(patient_id, $visitEpochSql DESC, $visitActivitySql DESC, id DESC)
       WHERE _deleted=0 AND patient_id IS NOT NULL AND ${visitVisibilitySql(table)}''',
  'CREATE INDEX IF NOT EXISTS idx_visit_registry_name ON patients($visitNameExpression) WHERE _deleted = 0',
  'CREATE INDEX IF NOT EXISTS idx_visit_registry_exceptions ON patients($visitNameException) WHERE _deleted = 0 AND ($visitNameException) = 1',
  'CREATE INDEX IF NOT EXISTS idx_visit_analysis_name ON records($analysisNameExpression) WHERE _deleted = 0 AND $analysisNameExpression IS NOT NULL',
];

// Shared by the query and its expression indexes. SQLite only matches the
// indexed expression if the query uses the same syntax. Exclude relative dates
// such as 'now' from strftime: they are not stable index keys. Bad legacy JSON
// must never prevent a record being saved.
const _visitDay = r"""coalesce(CASE WHEN json_valid(data) THEN
  json_extract(data,'$.date') END,date)""";
const visitEpochSql =
    """CASE WHEN trim($_visitDay) GLOB '[0-9]*'
  THEN coalesce(CAST(strftime('%s',$_visitDay) AS INTEGER)*1000,0)
  ELSE 0 END""";
const visitActivitySql = r"""coalesce(CASE WHEN json_valid(data) THEN
  CAST(json_extract(data,'$._activityAt') AS REAL) END,0)""";
String visitVisibilitySql(String table) =>
    """
  coalesce(CASE WHEN json_valid(data) THEN json_extract(data,'\$.isDebt') END,
    ${table == 'records' ? 'isDebt,' : ''}0) IN (0,'')
  AND coalesce(CASE WHEN json_valid(data) THEN json_extract(data,'\$.isAnalysis') END,0) IN (0,'')""";
