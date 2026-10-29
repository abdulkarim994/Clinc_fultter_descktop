/// مقارنةُ المسارِ السريعِ (لقطةٌ / SQL / نافذة) بمسحٍ كاملٍ للصفوفِ الخام.
///
/// حين تكون التغطيةُ مثبتةً يتطابق الإجماليُّ بالقرش. حين تكون ناقصةً
/// (إخلاءٌ، شهرٌ قبلَ أرضيةِ التاريخ، تمهيدٌ لم يكتمل، مدىً مختلط)
/// يعيد المسارُ السريعُ «غير نهائي» ولا يُعيد الرقمَ الأصغر.
library;

import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/core/finance/profits_logic.dart';
import 'package:dental_clinic_flutter/core/finance/treasury_logic.dart';
import 'package:dental_clinic_flutter/core/money.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/finance/rollups_service.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/coverage_guard.dart';
import 'package:dental_clinic_flutter/data/sync/db_sync.dart';
import 'package:dental_clinic_flutter/data/sync/hot_window_bootstrap.dart';
import 'package:dental_clinic_flutter/features/finance/coverage_banner.dart';
import 'package:dental_clinic_flutter/features/finance/profits_source.dart';
import 'package:dental_clinic_flutter/features/finance/scoped_money_reads.dart'
    show statementTotalsSql;
import 'package:dental_clinic_flutter/features/finance/statement_logic.dart';
import 'package:dental_clinic_flutter/features/finance/total_guard.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'money_db_fixture.dart' show seedRawRows;

const _owner = 'guard-scan-owner';
const _pct = 50;

void main() {
  late Directory tmp;
  late LocalDb db;
  late Repositories repos;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('guard_scan_');
    db = LocalDb.open(p.join(tmp.path, 'g.db'), encryptionKey: 'e' * 64);
    db.setOwnerUid(_owner);
    repos = Repositories(db);
    _seedMonths(db);
  });

  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
  });

  test('مدىً مكتمل: أرباحُ الشهر والسنة والمسارُ السريع = المسحُ الكامل', () {
    final rows = _loaded(repos);
    for (final month in ['2025-01', '2025-11', '2026-05']) {
      final full = _scanMonth(rows, month);
      final fast = _fastMonth(db, rows, month, rollupsOn: true);
      expect(fast, isNotNull, reason: '$month مكتمل');
      expect(fast, full, reason: '$month المسارُ السريع يطابق المسح');
    }
    final yearFull = _scanYear(rows, '2025');
    final yearFast = _fastYear(db, rows, '2025', rollupsOn: true);
    expect(yearFast, yearFull);

    final sql = statementTotalsSql(
      repos,
      from: '2025-01-01',
      to: '2025-12-31',
    ).grandC;
    expect(
      sql,
      _scanStatementBefore(rows, '2025-01-01', '2025-12-31'),
    );

    final slice = TreasurySlice(
      '2025-08',
      records: rows.records,
      prosthetics: rows.prosthetics,
      debts: rows.debts,
    );
    final scoped = TreasurySlice(
      '2025-08',
      records: [
        for (final r in rows.records)
          if ('${r['date']}'.startsWith('2025-08')) r,
      ],
      prosthetics: rows.prosthetics,
      debts: rows.debts,
    );
    expect(treasuryTotals(scoped).grand, treasuryTotals(slice).grand);
    expect(
      assessMoneyRange(db, '2025-08', '2025-08').isFinal,
      isTrue,
    );
  });

  test('إخلاءُ شهرٍ بلا لقطة: المسارُ السريع يُعلن النقص ولا يُعيد الأصغر', () {
    final before = _loaded(repos);
    final oracle = _scanMonth(before, '2025-06');
    final yearOracle = _scanYear(before, '2025');
    expect(oracle, greaterThan(0));

    _evict(db, '2025-06');

    final after = _loaded(repos);
    final naive = _scanMonth(after, '2025-06');
    expect(naive, lessThan(oracle));

    expect(_fastMonth(db, after, '2025-06', rollupsOn: true), isNull);
    expect(_fastYear(db, after, '2025', rollupsOn: true), isNull);
    expect(_scanYear(after, '2025'), lessThan(yearOracle));

    final fastStatement = _fastStatement(repos, '2025-01-01', '2025-12-31');
    expect(fastStatement, isNull);
    expect(
      statementTotalsSql(repos, from: '2025-01-01', to: '2025-12-31').grandC,
      lessThan(_scanStatementBefore(before, '2025-01-01', '2025-12-31')),
    );

    // شهرٌ مجاورٌ لم يُخْلَ يبقى مطابقاً للمسح.
    expect(
      _fastMonth(db, after, '2025-07', rollupsOn: true),
      _scanMonth(after, '2025-07'),
    );
    expect(assessMoneyRange(db, '2026-01', '2026-06').isFinal, isTrue);
  });

  test('مدىً مختلط: سنةٌ فيها شهرٌ مُخلى وشهورٌ مكتملة لا تُجمَع كرقمٍ نهائي',
      () {
    final before = _loaded(repos);
    _evict(db, '2025-02');
    _evict(db, '2026-01');
    final after = _loaded(repos);

    expect(_fastYear(db, after, '2025', rollupsOn: true), isNull);
    expect(_fastYear(db, after, '2026', rollupsOn: true), isNull);
    // 2026-05 داخلَ السنةِ الناقصة لكن الشهرُ وحدَه مكتمل.
    expect(
      _fastMonth(db, after, '2026-05', rollupsOn: true),
      _scanMonth(before, '2026-05'),
    );
    final mixed = assessMoneyRange(
      db,
      '2025-01',
      '2026-06',
      sealedRollupCoversGaps: true,
    );
    expect(mixed.isFinal, isFalse);
    expect(mixed.missingMonths, containsAll(['2025-02', '2026-01']));
  });

  test('لقطةٌ مختومةٌ ثم إخلاء: الرقمُ السريع = مسحُ الصفوفِ قبلَ الحذف', () {
    final before = _loaded(repos);
    const month = '2025-03';
    final oracleReport = getMonthlyReport(
      before.records,
      before.prosthetics,
      before.debts,
      month,
      _pct,
    );
    final oracle = toCents(oracleReport.grandTotal);
    _storeRollup(db, month, oracleReport);
    _evict(db, month);

    final after = _loaded(repos);
    expect(_scanMonth(after, month), lessThan(oracle));
    expect(_fastMonth(db, after, month, rollupsOn: true), oracle);

    // الخزينةُ لا تأخذ لقطةَ الأرباحِ برهاناً لتفصيلِ الكاش.
    expect(assessMoneyRange(db, month, month).isFinal, isFalse);
    expect(
      assessMoneyRange(db, month, month, sealedRollupCoversGaps: true).isFinal,
      isTrue,
    );
  });

  test('تمهيدٌ لم يكتمل وأرضيةُ تاريخ: لا رقمَ نهائي حتى لو وُجدت صفوف', () {
    final rows = _loaded(repos);
    final live = _scanMonth(rows, '2026-05');
    expect(live, greaterThan(0));

    setMetaValue(db, hotBootStartedKey, '1');
    expect(hotBootInProgress(db), isTrue);
    expect(_fastMonth(db, rows, '2026-05', rollupsOn: true), isNull);
    expect(
      assessMoneyRange(db, '2026-05', '2026-05').kind,
      MoneyTotalKind.syncing,
    );

    setMetaValue(db, hotBootKey, '1');
    setMetaValue(db, historyFloorKey, '2026-01-01');
    expect(hotBootInProgress(db), isFalse);
    expect(_fastMonth(db, rows, '2026-05', rollupsOn: false), _scanMonth(rows, '2026-05'));
    expect(_fastMonth(db, rows, '2025-04', rollupsOn: true), isNull);
    expect(
      assessMoneyRange(db, '2025-04', '2025-04').kind,
      MoneyTotalKind.partial,
    );
    expect(assessExpenseMonth(db, '2025-04').isFinal, isFalse);
    expect(assessExpenseMonth(db, '2026-05').isFinal, isTrue);
  });

  test('ديون: الجمعُ الكامل يطابق SQL، وإخلاءُ شهرِ ديون يمنع الإجمالي', () {
    db.execute(
      'INSERT INTO debts (id, patient_name, remaining, status, _deleted, data) '
      'VALUES (?, ?, ?, ?, 0, ?)',
      [
        'd1',
        'أ',
        40,
        'unpaid',
        jsonEncode({'date': '2025-04-02', 'remaining': 40, 'name': 'أ'}),
      ],
    );
    db.execute(
      'INSERT INTO debts (id, patient_name, remaining, status, _deleted, data) '
      'VALUES (?, ?, ?, ?, 0, ?)',
      [
        'd2',
        'ب',
        15,
        'unpaid',
        jsonEncode({'date': '2026-02-02', 'remaining': 15, 'name': 'ب'}),
      ],
    );
    final folded = _foldOpenDebts(repos);
    expect(assessDebtsLifetime(db).isFinal, isTrue);
    expect(toCents(repos.debts.openRemainingTotal()), toCents(folded));

    db.transaction(() {
      logEvictedMonths(db, [('debts', '2025-04')]);
      db.execute("DELETE FROM debts WHERE id = 'd1'");
    });
    expect(assessDebtsLifetime(db).isFinal, isFalse);
    expect(
      assessDebtsRange(db, '2025-04-01', '2025-04-30').kind,
      MoneyTotalKind.partial,
    );
    expect(
      assessDebtsRange(db, '2026-02-01', '2026-02-28').isFinal,
      isTrue,
    );
    expect(
      toCents(repos.debts.openRemainingTotal()),
      lessThan(toCents(folded)),
    );
  });

  test('عبارةُ العرض لا تُعيد الرقمَ حين التقييمُ ليس نهائياً', () {
    const partial = MoneyRangeAssessment(
      kind: MoneyTotalKind.partial,
      missingMonths: {'2025-06'},
    );
    const syncing = MoneyRangeAssessment(
      kind: MoneyTotalKind.syncing,
      missingMonths: {'2026-05'},
    );
    const done = MoneyRangeAssessment(
      kind: MoneyTotalKind.finalTotal,
      missingMonths: {},
    );
    expect(moneyTotalText(partial, '1,250'), 'غير مكتمل');
    expect(moneyTotalText(syncing, '1,250'), 'جارٍ التحميل');
    expect(moneyTotalText(done, '1,250'), '1,250');
    expect(moneyTotalText(partial, '1,250').contains(RegExp(r'\d')), isFalse);
  });

  testWidgets('بطاقةُ النقص لا تعرض رقماً', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: IncompleteTotal(
          assessment: MoneyRangeAssessment(
            kind: MoneyTotalKind.partial,
            missingMonths: {'2025-06'},
          ),
        ),
      ),
    ));
    expect(find.byKey(const Key('incomplete-total')), findsOneWidget);
    expect(find.text('إجمالي غير مكتمل'), findsOneWidget);
    expect(find.textContaining(RegExp(r'\d')), findsNothing);
  });
}

typedef _Rows = ({
  List<Map<String, Object?>> records,
  List<Map<String, Object?>> prosthetics,
  List<Map<String, Object?>> debts,
});

void _seedMonths(LocalDb db) {
  final records = <Map<String, Object?>>[];
  var n = 0;
  for (var y = 2025; y <= 2026; y++) {
    final last = y == 2026 ? 6 : 12;
    for (var m = 1; m <= last; m++) {
      final ym = '$y-${m.toString().padLeft(2, '0')}';
      for (var i = 0; i < 4; i++) {
        n++;
        records.add({
          'id': 'g-$n',
          'patient_name': 'مريض $n',
          'date': '$ym-${(i + 1).toString().padLeft(2, '0')}',
          'service': 'حشو',
          'amount': 100.0 + m + i,
          'clinic': 'عيادة',
          'payment': 'كاش',
          'isDebt': 0,
          'isPros': 0,
          'isDebtPayment': 0,
          'owner_uid': _owner,
          '_mod': n,
          '_deleted': 0,
          '_dirty': 0,
          'data': jsonEncode({
            'payment': 'كاش',
            'service': 'حشو',
            'clinic': 'عيادة',
            'name': 'مريض $n',
          }),
        });
      }
    }
  }
  seedRawRows(db, 'records', records);
}

_Rows _loaded(Repositories repos) => (
      records: repos.records.getAll().cast<Map<String, Object?>>(),
      prosthetics: repos.prosthetics.getAll().cast<Map<String, Object?>>(),
      debts: repos.debts.getAll().cast<Map<String, Object?>>(),
    );

int _scanMonth(_Rows rows, String month) => toCents(
      getMonthlyReport(
        rows.records,
        rows.prosthetics,
        rows.debts,
        month,
        _pct,
      ).grandTotal,
    );

int _scanYear(_Rows rows, String year) => toCents(
      yearReport(
        year,
        records: rows.records,
        prosthetics: rows.prosthetics,
        debts: rows.debts,
        doctorPct: _pct,
      ).revenue,
    );

/// نفسُ قرارِ الشاشة: لا قرشَ نهائي إلا بتقييمٍ مكتمل، ثم الهجينُ أو الحي.
int? _fastMonth(
  LocalDb db,
  _Rows rows,
  String month, {
  required bool rollupsOn,
}) {
  final guard = assessMoneyRange(
    db,
    month,
    month,
    sealedRollupCoversGaps: rollupsOn,
  );
  if (!guard.isFinal) return null;
  final hybrid = monthReportHybrid(
    db,
    month,
    liveComputer: () => getMonthlyReport(
      rows.records,
      rows.prosthetics,
      rows.debts,
      month,
      _pct,
    ),
    rollupsEnabled: rollupsOn,
  );
  final report = hybrid.report ??
      getMonthlyReport(
        rows.records,
        rows.prosthetics,
        rows.debts,
        month,
        _pct,
      );
  return toCents(report.grandTotal);
}

int? _fastYear(
  LocalDb db,
  _Rows rows,
  String year, {
  required bool rollupsOn,
}) {
  final guard = assessMoneyRange(
    db,
    '$year-01',
    '$year-12',
    sealedRollupCoversGaps: rollupsOn,
  );
  if (!guard.isFinal) return null;
  MonthlyReport live(String m) => getMonthlyReport(
        rows.records,
        rows.prosthetics,
        rows.debts,
        m,
        _pct,
      );
  final hybrid = yearReportHybrid(
    db,
    year,
    liveComputer: live,
    rollupsEnabled: rollupsOn,
  );
  final report = hybrid.report ??
      yearReport(
        year,
        records: rows.records,
        prosthetics: rows.prosthetics,
        debts: rows.debts,
        doctorPct: _pct,
      );
  return toCents(report.revenue);
}

int _scanStatementBefore(_Rows rows, String from, String to) {
  final groups = financialStatement(
    rows.records,
    rows.prosthetics,
    rows.debts,
    from: from,
    to: to,
  );
  return toCents(statementTotals(groups).grand);
}

int? _fastStatement(Repositories repos, String from, String to) {
  final guard = assessMoneyRange(
    repos.db,
    from.substring(0, 7),
    to.substring(0, 7),
  );
  if (!guard.isFinal) return null;
  return statementTotalsSql(repos, from: from, to: to).grandC;
}

void _evict(LocalDb db, String month) {
  db.transaction(() {
    logEvictedMonths(db, [('records', month)]);
    db.execute(
      'DELETE FROM records WHERE substr(date, 1, 7) = ?',
      [month],
    );
  });
}

void _storeRollup(LocalDb db, String month, MonthlyReport report) {
  final rollup = MonthlyRollup(
    scope: 'all',
    month: month,
    report: report,
    clinicRows: [
      ClinicProfitRow(
        'عيادة',
        report.grandTotal,
        report.doctorTotal,
        report.clinicTotal,
        report.prosLabCost,
      ),
    ],
    fingerprint: const {
      'row_count': 4,
      'max_txid': 1,
      'amount_hash': 'sealed-for-test',
    },
    logicVersion: kProfitsLogicVersion,
    computedAt: '2026-01-01T00:00:00.000Z',
    deviceId: 'test-device',
  );
  db.execute(
    'INSERT OR REPLACE INTO monthly_rollups (scope, month, payload) '
    'VALUES (?, ?, ?)',
    ['all', month, jsonEncode(rollup.toJson())],
  );
}

num _foldOpenDebts(Repositories repos) {
  var cents = 0;
  for (final d in repos.debts.getAll()) {
    if ('${d['status'] ?? ''}' == 'paid') continue;
    cents += toCents(d['remaining'] as num? ?? 0);
  }
  return fromCents(cents);
}
