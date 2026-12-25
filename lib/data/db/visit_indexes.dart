import '../../core/utils/ar_normalize.dart';

/// The native normalizer uses ASCII lower/trim and five space folds. Keep
/// uncommon scripts, other whitespace and residual runs in a small exception
/// index so the exact Dart normalizer remains authoritative for those rows.
final visitNameExpression = arNormSql('name');
final visitNameException =
    "CASE WHEN name GLOB '*[^ -~؀-ۿ]*' OR instr($visitNameExpression, '  ') > 0 THEN 1 ELSE 0 END";

const analysisNameExpression =
    r"CASE WHEN json_valid(data) THEN json_extract(data, '$.analysisName') END";

final visitReadIndexes = [
  'CREATE INDEX IF NOT EXISTS idx_visit_registry_name ON patients($visitNameExpression) WHERE _deleted = 0',
  'CREATE INDEX IF NOT EXISTS idx_visit_registry_exceptions ON patients($visitNameException) WHERE _deleted = 0 AND ($visitNameException) = 1',
  'CREATE INDEX IF NOT EXISTS idx_visit_analysis_name ON records($analysisNameExpression) WHERE _deleted = 0 AND $analysisNameExpression IS NOT NULL',
];
