/// Per-connection, read-only semantic functions. SQLite resolves eligibility,
/// links and source order before invoking the streaming reducers below.
library;

import 'dart:convert';
import 'dart:typed_data';
import 'package:sqlite3/sqlite3.dart' hide Row;
import '../../core/patients/patient_read_fold.dart';
import '../../core/utils/ar_normalize.dart';
import '../../core/utils/js_compat.dart';
import 'local_db.dart';

final _registered = Expando<bool>('patient-read-functions');
final _plans = Expando<Map<String, PreparedStatement>>('patient-read-plans');
final _cardRootIndexes = Expando<bool>('patient-card-root-indexes');

/// Connection-owned SQL plans only, never cached rows or source JSON. Every
/// call binds all parameters anew and resets the native statement afterward.
List<Row> selectPatientRead(LocalDb db, String sql, List<Object?> params) {
  final plan = _plans[db.db]!.putIfAbsent(sql, () => db.db.prepare(sql));
  try {
    return [
      for (final row in plan.select(params)) Map<String, Object?>.from(row),
    ];
  } finally {
    plan.reset();
  }
}

Object? patientReadValue(Object? token) {
  if (token == null || token is! String) return token;
  final trimmed = token.trimLeft();
  // SQLite JSON expressions may hand a UDF either canonical JSON text or the
  // already-unquoted scalar. Decode only unmistakable compound/quoted values;
  // an unquoted text value such as "null" remains text.
  if (!(trimmed.startsWith('"') ||
      trimmed.startsWith('{') ||
      trimmed.startsWith('['))) {
    return token;
  }
  try {
    return jsonDecode(token);
  } on FormatException {
    return token;
  }
}

String patientReadText(Object? token) => '${patientReadValue(token) ?? ''}';

/// Financial keys preserve Dart == (including int == double, but not true == 1).
String? _keyValue(Object? v) {
  if (v == null) return 'null';
  if (v is int) return 'n:$v';
  if (v is double) {
    // Dart compares integral doubles to ints without rounding the int first.
    // In particular 2^53 and 2^53+1 must remain distinct keys.
    if (v.isFinite &&
        v >= -9223372036854775808.0 &&
        v < 9223372036854775808.0 &&
        v == v.truncateToDouble()) {
      return 'n:${v.toInt()}';
    }
    return 'n:$v';
  }
  if (v is String) return 's:$v';
  if (v is bool) return 'b:$v';
  // Distinct decoded maps/lists are never equal to each other in the oracle.
  return null;
}

/// Restore JSON distinctions that SQLite's json_extract exposes as native
/// callback values (notably booleans versus integer 1/0). Compound values are
/// decoded only when a projected field actually contains one.
Object? patientReadSqlValue(Object? value, Object? type) {
  switch (type) {
    case 'true':
      return true;
    case 'false':
      return false;
    case 'null':
      return null;
    case 'array':
    case 'object':
      return value is String ? jsonDecode(value) : value;
    default:
      return value;
  }
}

/// Install lookup metadata only when a permitted card read actually needs it.
/// In particular, opening a visit page must not scan history to build indexes.
/// The first card call pays the installation cost in its own synchronous read;
/// no raw rows or financial results are cached here.
void ensurePatientCardRootIndexes(LocalDb db) {
  if (_cardRootIndexes[db.db] == true) return;
  // Root selection must not visit the history table just to check the JSON
  // name's type, ownership and deletion flag. On report-heavy databases those
  // deferred table seeks dominate the entire aggregate, even though EXPLAIN
  // already says SEARCH on the old single-expression name indexes. These are
  // raw lookup indexes, not derived or persisted financial summaries.
  for (final (table, index) in [
    ('records', 'idx_records_jname_read'),
    ('prosthetics', 'idx_pros_jname_read'),
    ('debts', 'idx_debts_jname_read'),
  ]) {
    db.execute('''CREATE INDEX IF NOT EXISTS $index ON $table(
      json_extract(data, '\$.name'), json_type(data, '\$.name'),
      owner_uid, _deleted)''');
  }
  _cardRootIndexes[db.db] = true;
}

void registerPatientReadFunctions(LocalDb db) {
  if (_registered[db.db] == true) return;
  final plans = <String, PreparedStatement>{};
  _plans[db.db] = plans;
  db.beforeClose(() {
    for (final plan in plans.values) {
      plan.close();
    }
    plans.clear();
    _plans[db.db] = null;
    _registered[db.db] = null;
    _cardRootIndexes[db.db] = null;
  });
  void scalar(String name, int count, ScalarFunction fn) =>
      db.db.createFunction(
        functionName: name,
        argumentCount: AllowedArgumentCount(count),
        deterministic: true,
        function: fn,
      );
  scalar('pr_text', 1, (a) => patientReadText(a[0]));
  scalar('pr_id', 1, (a) => '${patientReadValue(a[0])}');
  scalar('pr_trim', 1, (a) => patientReadText(a[0]).trim());
  scalar('pr_truth', 1, (a) => jsTruthy(patientReadValue(a[0])));
  scalar('pr_in_set', 2, (a) {
    final allowed = (jsonDecode(a[1] as String) as List).cast<String>();
    return allowed.contains(patientReadText(a[0])) ? 1 : 0;
  });
  scalar('pr_typed_text', 2, (a) => '${patientReadSqlValue(a[0], a[1]) ?? ''}');
  scalar('pr_typed_id', 2, (a) => '${patientReadSqlValue(a[0], a[1])}');
  scalar('pr_typed_key', 2, (a) => _keyValue(patientReadSqlValue(a[0], a[1])));
  scalar(
    'pr_typed_truth',
    2,
    (a) => jsTruthy(patientReadSqlValue(a[0], a[1])) ? 1 : 0,
  );
  scalar('pr_visit_date', 2, (a) => _visitDateKey(a[0], a[1]));
  scalar('pr_visit_activity', 4, (a) {
    final activity = jsNumber(patientReadSqlValue(a[0], a[1]));
    if (activity.isFinite && activity > 0) return activity;
    return _visitDateKey(a[2], a[3]);
  });
  scalar('pr_visit_sort_text', 1, (a) {
    final units = '${patientReadValue(a[0]) ?? ''}'.codeUnits;
    final bytes = Uint8List(units.length * 2);
    for (var i = 0; i < units.length; i++) {
      bytes[i * 2] = units[i] >> 8;
      bytes[i * 2 + 1] = units[i] & 0xff;
    }
    return bytes;
  });
  scalar('pr_typed_own', 4, (a) {
    final raw = normPhone('${patientReadSqlValue(a[0], a[1]) ?? ''}');
    if (raw.isNotEmpty) return raw;
    final pid = '${patientReadSqlValue(a[2], a[3]) ?? ''}';
    if (!pid.startsWith('p:')) return '';
    final cut = pid.indexOf(':', 2);
    return normPhone(cut < 0 ? pid.substring(2) : pid.substring(2, cut));
  });
  scalar('pr_own', 2, (a) {
    final raw = normPhone(patientReadText(a[0]));
    if (raw.isNotEmpty) return raw;
    final pid = patientReadText(a[1]);
    if (!pid.startsWith('p:')) return '';
    final cut = pid.indexOf(':', 2);
    return normPhone(cut < 0 ? pid.substring(2) : pid.substring(2, cut));
  });
  db.db.createAggregateFunction(
    functionName: 'pr_fold',
    argumentCount: const AllowedArgumentCount(51),
    function: const _Fold(),
  );
  db.db.createAggregateFunction(
    functionName: 'pr_phones',
    argumentCount: const AllowedArgumentCount(2),
    function: const _Phones(),
  );
  _registered[db.db] = true;
}

int _visitDateKey(Object? value, Object? type) {
  final date = '${patientReadSqlValue(value, type) ?? ''}';
  return DateTime.tryParse(date)?.millisecondsSinceEpoch ?? 0;
}

Object patientReadNumber(num value) =>
    value.isFinite ? value : {'number': '$value'};
num patientReadNum(Object? value) =>
    value is num ? value : double.parse((value as Map)['number'] as String);

class _Treatment {
  _Treatment(this.service, this.isPros);
  final String service;
  final bool isPros;
  num paid = 0, gross = 0;
  int count = 0;
}

class _State extends PatientMoneyFold {
  String phone = '', lastDate = '', headerPhone = '';
  String? firstClinic;
  num lastMod = 0, lastActivity = 0, analysis = 0;
  bool sawActivity = false, anyPros = false, anyReport = false, creator = false;
  bool hasDebt = false, hasDebtRow = false;
  int visible = 0, projectedRows = 0, projectedBytes = 0;
  final services = <String>{}, allPhones = <String>{};
  final treatments = <String, _Treatment>{};
  void activity(num key) {
    if (!sawActivity || key > lastActivity) {
      lastActivity = key;
      sawActivity = true;
    }
  }

  Map<String, Object?> finish() {
    final groups =
        [
            ?treatments['تركيبات'],
            ...treatments.values.where((g) => !g.isPros),
          ].where((g) => g.gross > 0).toList()
          ..sort((a, b) => b.paid.compareTo(a.paid));
    return {
      'total': patientReadNumber(total),
      'grossTotal': patientReadNumber(grossTotal),
      'debtTotal': patientReadNumber(debtTotal),
      'debtRemaining': patientReadNumber(debtRemaining),
      'labTotal': patientReadNumber(labTotal),
      'labPaid': patientReadNumber(labPaid),
      'visitCount': visitCount,
      'phone': phone,
      'lastDate': lastDate,
      'lastMod': patientReadNumber(lastMod),
      'lastActivity': patientReadNumber(lastActivity),
      'sawActivity': sawActivity,
      'firstClinic': firstClinic,
      'anyPros': anyPros,
      'anyReport': anyReport,
      'services': services.toList(),
      'allPhones': allPhones.toList(),
      'creator': creator,
      'hasDebt': hasDebt,
      'hasDebtRow': hasDebtRow,
      'analysisTotal': patientReadNumber(analysis),
      'visibleVisitCount': visible,
      'headerPhone': headerPhone,
      'projectedRows': projectedRows,
      'projectedBytes': projectedBytes,
      'treatments': [
        for (var i = 0; i < groups.length; i++)
          {
            'service': groups[i].service,
            'isPros': groups[i].isPros,
            'paidTotal': patientReadNumber(groups[i].paid),
            'grossTotal': patientReadNumber(groups[i].gross),
            'count': groups[i].count,
            'colorIdx': i % 6,
          },
      ],
    };
  }
}

class _Fold implements AggregateFunction<_State> {
  const _Fold();
  @override
  AggregateContext<_State> createContext() => AggregateContext(_State());
  @override
  void step(SqliteArguments a, AggregateContext<_State> context) {
    final s = context.value;
    // Fixed projected SQLite columns arrive as native callback values. Decode
    // only compound fields instead of round-tripping a per-visit JSON map.
    // Reports, installments, notes and arbitrary source keys never enter.
    final r = <String, Object?>{};
    for (var fieldIndex = 0; fieldIndex < _foldFields.length; fieldIndex++) {
      final argIndex = fieldIndex * 2;
      r[_foldFields[fieldIndex]] = patientReadSqlValue(
        a[argIndex],
        a[argIndex + 1],
      );
    }
    final controlIndex = _foldFields.length * 2;
    s.projectedRows++;
    s.projectedBytes += a[controlIndex + 8] as int;
    final kind = a[controlIndex] as int, isPros = a[controlIndex + 1] == 1;
    final debt = a[controlIndex + 2] == null
        ? null
        : <String, Object?>{
            'paidAmount': patientReadValue(a[controlIndex + 2]),
          };
    final matched = a[controlIndex + 3] == 1, money = a[controlIndex + 4] == 1;
    final profile = a[controlIndex + 5] == 1,
        treatment = a[controlIndex + 6] == 1;
    final treatmentDebt = a[controlIndex + 7] == null
        ? null
        : <String, Object?>{
            'paidAmount': patientReadValue(a[controlIndex + 7]),
          };
    if (profile && kind < 2) {
      if (kind == 0 && jsTruthy(r['isAnalysis'])) {
        s.analysis += jsNumOr0(r['amount']);
      }
      if (!jsTruthy(r['isDebt']) && !jsTruthy(r['isAnalysis'])) s.visible++;
    }
    if (money) {
      if (s.phone.isEmpty) {
        s.phone = '${r['phone'] ?? ''}'.replaceAll(RegExp(r'[^0-9]'), '');
      }
      if (kind < 2) {
        s.foldEntryMoney(r, debt);
        s.firstClinic ??= '${r['clinic'] ?? ''}';
        s.anyPros |= isPros;
        s.anyReport |= jsTruthy(r['_hasReport']);
        if (jsTruthy(r['phone'])) s.allPhones.add('${r['phone']}');
        if (jsTruthy(r['phone2'])) s.allPhones.add('${r['phone2']}');
        if (s.headerPhone.isEmpty && jsTruthy(r['phone'])) {
          s.headerPhone = '${r['phone']}';
        }
        if (kind == 1 || !jsTruthy(r['isDebtPayment'])) s.creator = true;
        final date = '${r['date'] ?? ''}';
        if (s.lastDate.isEmpty || date.compareTo(s.lastDate) > 0) {
          s.lastDate = date;
        }
        final mod = jsNumOr0(r['_mod']);
        if (mod > s.lastMod) s.lastMod = mod;
        final act = jsNumOr0(r['_activityAt']);
        s.activity(
          act != 0
              ? act
              : (DateTime.tryParse(date)?.millisecondsSinceEpoch ?? 0),
        );
        if (jsTruthy(r['service'])) s.services.add('${r['service']}');
      } else {
        s.hasDebtRow = true;
        // Badge requires RAW name and clinic equality, supplied by SQL.
        s.hasDebt |= jsTruthy(r['_badge']);
        s.activity(0);
        s.foldDebtMoney(r, matched: matched);
        if (!matched) {
          final date = '${r['date'] ?? ''}';
          if (date.isNotEmpty &&
              (s.lastDate.isEmpty || date.compareTo(s.lastDate) > 0)) {
            s.lastDate = date;
          }
          if (jsTruthy(r['service'])) s.services.add('${r['service']}');
        }
      }
    }
    if (!profile || !treatment || kind == 2) return;
    if (kind == 0 && (!money || isPros || jsTruthy(r['isDebtPayment']))) return;
    final svc = kind == 1
        ? 'تركيبات'
        : (jsTruthy(r['service']) ? '${r['service']}' : 'أخرى');
    if (kind == 0 && svc == 'تركيبات') return;
    final g = s.treatments.putIfAbsent(svc, () => _Treatment(svc, kind == 1));
    // entries.amount is already jsNumOr0(amount || total) in the old caller.
    final amount = kind == 1
        ? jsNumOr0(r['total'])
        : patientEntryAmount({...r, 'amount': patientEntryAmount(r)});
    final paid = kind == 1 || jsTruthy(r['isDebt'])
        ? patientTreatmentPaid(
            r,
            treatmentDebt,
            prosthetic: kind == 1,
            amount: amount,
          )
        : amount;
    g.paid += paid;
    g.gross += amount;
    g.count++;
  }

  @override
  Object finalize(AggregateContext<_State> context) =>
      jsonEncode(context.value.finish());
}

const _foldFields = [
  'clinic',
  'phone',
  'phone2',
  'amount',
  'total',
  'totalAmount',
  'paidAmount',
  'remaining',
  'type',
  'labValue',
  'labPaid',
  'date',
  '_mod',
  '_activityAt',
  'service',
  'isDebt',
  'isDebtPayment',
  'isAnalysis',
  '_t',
  '_hasReport',
  '_badge',
];

String patientReadFoldProjection(String payloadExpression) => [
  for (final field in _foldFields) ...[
    "json_extract($payloadExpression, '\$.$field')",
    "json_type($payloadExpression, '\$.$field')",
  ],
].join(', ');

class _Phones implements AggregateFunction<StringBuffer> {
  const _Phones();
  @override
  AggregateContext<StringBuffer> createContext() =>
      AggregateContext(StringBuffer());
  @override
  void step(SqliteArguments a, AggregateContext<StringBuffer> context) {
    final ph = '${patientReadText(a[0])} ${patientReadText(a[1])}'
        .replaceAll(RegExp(r'[^0-9 ]'), '')
        .trim();
    if (ph.isEmpty) return;
    if (context.value.isNotEmpty) context.value.write(' ');
    context.value.write(ph);
  }

  @override
  Object finalize(AggregateContext<StringBuffer> context) =>
      context.value.toString();
}
