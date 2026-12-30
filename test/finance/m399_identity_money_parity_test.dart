/// m399: genuine M222Generator -> SQL -> fresh repository snapshots.
/// Identity edits must preserve every cent, row ID and financial link. These
/// tests never read production data, contact a server or upload a fixture.
library;

import 'dart:convert';

import 'package:dental_clinic_flutter/core/money.dart' show toCents;
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart';
import 'package:dental_clinic_flutter/features/finance/statement_logic.dart'
    hide JMap;
import 'package:dental_clinic_flutter/features/finance/treasury_logic.dart'
    hide JMap;
import 'package:dental_clinic_flutter/features/patients/patient_merge.dart';
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart'
    show editPatientCascadeDetailed;
import 'package:flutter_test/flutter_test.dart';

import 'money_db_fixture.dart';
import 'money_fingerprint.dart' hide JMap;

typedef RowsByTable = Map<String, List<JMap>>;

// Fresh reads, deliberately NOT fx.records / fx.prosthetics / fx.debts: those
// lists were captured at fixture creation and cannot witness a later write.
RowsByTable _read(Repositories repos) => {
  'records': repos.records.getAll().cast<JMap>(),
  'prosthetics': repos.prosthetics.getAll().cast<JMap>(),
  'debts': repos.debts.getAll().cast<JMap>(),
  'appointments': repos.appointments.getAll().cast<JMap>(),
  'xrays': repos.xrays.getAll().cast<JMap>(),
  'queue': repos.queue.getAll().cast<JMap>(),
  'expenses': repos.expenses.getAll().cast<JMap>(),
};

// Financial fields include JSON-only totals, installment arrays, rate snapshots,
// classification flags and both link directions. Missing and null both mean no
// value; no numeric tolerance and no identity-based row filtering is allowed.
const _financialFields = [
  'id',
  'date',
  'incomeDate',
  'clinic',
  'clinic_id',
  'amount',
  'paid',
  'total',
  'total_amount',
  'totalAmount',
  'paid_amount',
  'paidAmount',
  'remaining',
  'labValue',
  'labPaid',
  'labCost',
  'lab_cost',
  'doctorShare',
  'clinicShare',
  'doctorPct',
  '_rateSnapshot',
  '_fullAmount',
  'installments',
  'payment',
  'payment_method',
  'status',
  'type',
  'service',
  'category',
  'isDebt',
  'isPros',
  'isDebtPayment',
  'isAnalysis',
  'isBreak',
  'est_manual',
  'estimated',
  'discount',
  'cost',
  'price',
  'quantity',
  'prosUnits',
  'prosType',
  'debtId',
  'recordId',
  'prostheticId',
  'analysisOf',
];

Object? _ordered(Object? value) {
  if (value is Map) {
    final keys = value.keys.map((k) => '$k').toList()..sort();
    return {for (final key in keys) key: _ordered(value[key])};
  }
  if (value is List) return value.map(_ordered).toList();
  return value;
}

Map<String, String> _rowsFingerprint(RowsByTable rows) => {
  for (final table in rows.entries)
    for (final row in table.value)
      '${table.key}/${row['id']}': jsonEncode(
        _ordered({
          for (final key in _financialFields) key: row[key],
          if (table.key == 'xrays') 'title': row['name'],
        }),
      ),
};

Map<String, int> _money(MoneyFixture fx, RowsByTable rows) {
  final records = rows['records']!;
  final pros = rows['prosthetics']!;
  final debts = rows['debts']!;
  final result = moneyFingerprint(
    records: records,
    prosthetics: pros,
    debts: debts,
    months: fx.months,
    clinics: fx.clinics,
    doctorPct: 50,
  );
  // No fingerprint metric is dropped. Statement labels are expected to change,
  // but global/month/clinic totals and row counts must not change.
  void statement(String prefix, List<StatementGroup> groups) {
    final totals = statementTotals(groups);
    result['$prefix/grand'] = toCents(totals.grand);
    result['$prefix/cash'] = toCents(totals.cash);
    result['$prefix/xfer'] = toCents(totals.xfer);
    result['$prefix/analyses'] = toCents(totals.analyses);
    result['$prefix/rows'] = groups.fold(0, (n, g) => n + g.patients.length);
  }

  for (final month in fx.months) {
    final groups = financialStatement(
      records,
      pros,
      debts,
      from: '$month-01',
      to: '$month-31',
    );
    final slice = TreasurySlice(
      month,
      byIncomeDate: true,
      records: records,
      prosthetics: pros,
      debts: debts,
    );
    final totals = statementTotals(groups);
    // Real semantics: treasury grand EXCLUDES analyses; statement includes them.
    expect(
      toCents(totals.grand),
      toCents(treasuryTotals(slice).grand) +
          toCents(analysesTotals(slice).total),
      reason: '$month statement = treasury + analyses',
    );
    expect(toCents(totals.analyses), toCents(analysesTotals(slice).total));
    statement('$month/statement', groups);
    for (final clinic in fx.clinics) {
      final clinicGroups = groups.where((g) => g.clinic == clinic).toList();
      statement('$month/statementClinic/$clinic', clinicGroups);
      expect(
        toCents(statementTotals(clinicGroups).grand),
        toCents(clinicCash(slice, clinic)) +
            toCents(clinicXfer(slice, clinic)) +
            toCents(clinicProsTotalPaid(slice, clinic)) +
            toCents(clinicAnalyses(slice, clinic).total),
        reason: '$month/$clinic',
      );
      final analysis = clinicAnalyses(slice, clinic);
      result['$month/analysesClinic/$clinic/total'] = toCents(analysis.total);
      result['$month/analysesClinic/$clinic/cash'] = toCents(analysis.cash);
      result['$month/analysesClinic/$clinic/transfer'] = toCents(
        analysis.transfer,
      );
    }
  }
  final from = '${fx.months.first}-01', to = '${fx.months.last}-31';
  final global = financialStatement(records, pros, debts, from: from, to: to);
  statement('global/statement', global);
  for (final clinic in fx.clinics) {
    statement(
      'global/statementClinic/$clinic',
      global.where((g) => g.clinic == clinic).toList(),
    );
  }
  return result;
}

void _requireParity(
  Map<String, int> beforeMoney,
  Map<String, int> afterMoney,
  RowsByTable before,
  RowsByTable after,
) {
  final moneyDiff = diffMoney(beforeMoney, afterMoney);
  final a = _rowsFingerprint(before), b = _rowsFingerprint(after);
  final changed = {...a.keys, ...b.keys}.where((k) => a[k] != b[k]).toList();
  if (moneyDiff.isNotEmpty || changed.isNotEmpty) {
    throw StateError('Money: $moneyDiff; financial rows/links: $changed');
  }
}

// Independent fixture ownership oracle: registry IDs are authoritative. For
// unkeyed rows, M222 queue generation copies the chosen patient's name + phone;
// financial children can inherit an owner through typed domain relationships.
// This does NOT call production selection/preview/phone normalization, nor read
// post-write identities to decide what should have moved. In particular M222
// analyses may link to a different patient's visit: a real PID wins that clash.
Set<String> _ownedRowKeys(RowsByTable rows, List<JMap> patients, String owner) {
  final registry = {for (final p in patients) '${p['id']}': p};
  final entries = {
    for (final table in rows.entries.where((e) => e.key != 'expenses'))
      for (final row in table.value) '${table.key}/${row['id']}': row,
  };
  final owners = <String, String>{};
  for (final entry in entries.entries) {
    final row = entry.value;
    final pid = '${row['patient_id'] ?? ''}';
    if (registry.containsKey(pid)) {
      owners[entry.key] = pid;
    } else if (pid.isEmpty && '${row['phone'] ?? ''}'.isNotEmpty) {
      final matches = patients.where((p) =>
          p['name'] == (row['patient_name'] ?? row['name']) &&
          p['phone'] == row['phone']).toList();
      if (matches.length == 1) owners[entry.key] = '${matches.single['id']}';
    }
  }
  // Resolve links by table, not a global ID search or production first-match
  // ordering. Conflicting parent owners never authorize an unkeyed child.
  const links = {
    'debtId': 'debts',
    'recordId': 'records',
    'prostheticId': 'prosthetics',
    'analysisOf': 'records',
  };
  var changed = true;
  while (changed) {
    changed = false;
    for (final entry in entries.entries) {
      if (owners.containsKey(entry.key) ||
          '${entry.value['patient_id'] ?? ''}'.isNotEmpty) {
        continue;
      }
      final parents = <String>{};
      var unresolved = false;
      for (final link in links.entries) {
        final id = '${entry.value[link.key] ?? ''}';
        if (id.isEmpty) continue;
        final parent = owners['${link.value}/$id'];
        if (parent == null) {
          unresolved = true;
        } else {
          parents.add(parent);
        }
      }
      if (!unresolved && parents.length == 1) {
        owners[entry.key] = parents.single;
        changed = true;
      }
    }
  }
  return owners.entries.where((e) => e.value == owner).map((e) => e.key).toSet();
}

// The ONLY identity differences allowed are on independently owned source keys.
// All target/unrelated row identities must remain identical, not merely totals.
void _expectIdentityMove(
  RowsByTable before,
  RowsByTable after, {
  required String fromId,
  required String intoId,
  required String intoName,
  required String intoPhone,
  Set<String>? ownedKeys,
}) {
  var moved = 0;
  for (final table in before.entries) {
    final actual = {for (final r in after[table.key]!) '${r['id']}': r};
    expect(actual.length, table.value.length, reason: table.key);
    for (final old in table.value) {
      final now = actual['${old['id']}']!;
      final selected = ownedKeys != null
          ? ownedKeys.contains('${table.key}/${old['id']}')
          : table.key != 'expenses' && old['patient_id'] == fromId;
      if (selected) moved++;
      for (final field in [
        'patient_id',
        'patient_name',
        'phone',
        'phone2',
        if (table.key != 'xrays') 'name',
      ]) {
        final expected = selected
            ? switch (field) {
                'patient_id' => intoId,
                'name' || 'patient_name' => intoName,
                'phone' => intoPhone,
                _ => old[field],
              }
            : old[field];
        expect(
          now[field],
          expected,
          reason: '${table.key}/${old['id']}/$field',
        );
      }
    }
  }
  expect(moved, greaterThan(0));
  if (ownedKeys != null) {
    expect(moved, ownedKeys.length, reason: 'Every expected source key exists');
  }
}

void _expectSameIdentities(RowsByTable before, RowsByTable after) {
  for (final table in before.entries) {
    final actual = {for (final r in after[table.key]!) '${r['id']}': r};
    expect(actual.length, table.value.length);
    for (final old in table.value) {
      for (final key in [
        'patient_id',
        'patient_name',
        'name',
        'phone',
        'phone2',
      ]) {
        expect(
          actual['${old['id']}']![key],
          old[key],
          reason: '${table.key}/${old['id']}/$key after undo',
        );
      }
    }
  }
}

void main() {
  setUp(syncFlags.resetForTest);
  tearDown(syncFlags.resetForTest);

  test('ownership oracle honors exact IDs, queue phone and inherited links', () {
    final patients = <JMap>[
      {'id': 'a', 'name': 'same', 'phone': '0911'},
      {'id': 'b', 'name': 'same', 'phone': '0922'},
    ];
    final rows = <String, List<JMap>>{
      'debts': [{'id': 'd', 'patient_id': 'a'}],
      'records': [
        {'id': 'payment', 'debtId': 'd'},
        {'id': 'analysis', 'analysisOf': 'payment'},
        // A foreign registry owner remains foreign despite misleading links.
        {'id': 'foreign', 'patient_id': 'b', 'debtId': 'd'},
        {'id': 'conflict', 'debtId': 'd', 'analysisOf': 'foreign'},
      ],
      'queue': [
        {'id': 'qa', 'patient_name': 'same', 'phone': '0911'},
        {'id': 'qb', 'patient_name': 'same', 'phone': '0922'},
        {'id': 'unknown', 'patient_name': 'same'},
      ],
      'expenses': [{'id': 'not-a-patient-row', 'patient_id': 'a'}],
    };
    expect(_ownedRowKeys(rows, patients, 'a'), {
      'debts/d', 'records/payment', 'records/analysis', 'queue/qa',
    });
    expect(_ownedRowKeys(rows, patients, 'b'), {'records/foreign', 'queue/qb'});
  });

  test('production code 143XJ survives rename of exactly 19 child rows', () {
    syncFlags.phoneIdentity = true;
    final db = LocalDb.open(':memory:');
    addTearDown(db.close);
    final repos = Repositories(db);
    const name = 'مريض شاهد 143', renamed = 'مريض شاهد مصحح';
    const phone = '0919292281';
    final pid = patientKeyFor(name: name, phone: phone)!;
    repos.patients.upsertLocal({
      'id': pid,
      'patient_id': pid,
      'name': name,
      'phone': phone,
      'file_code': '143XJ',
      'notes': 'saved medical note',
    });
    // 14 records + debts/prosthetics/appointments/xrays/queue = 19 children.
    for (var i = 0; i < 14; i++) {
      repos.records.upsertLocal({
        'id': 'r$i',
        'patient_id': pid,
        'name': name,
        'phone': phone,
        'clinic': 'A',
        'date': '2026-08-01',
        'amount': 143.19 + i,
        'paid': 19.43,
        if (i == 0) 'debtId': 'd1',
      });
    }
    repos.debts.upsertLocal({
      'id': 'd1',
      'patient_id': pid,
      'name': name,
      'phone': phone,
      'clinic': 'A',
      'total_amount': 230.19,
      'paid_amount': 30.19,
      'remaining': 200,
      'recordId': 'r0',
      'prostheticId': 'p1',
    });
    repos.prosthetics.upsertLocal({
      'id': 'p1',
      'patient_id': pid,
      'name': name,
      'phone': phone,
      'clinic': 'A',
      'total': 500.19,
      'labValue': 100.01,
      'doctorShare': 200.09,
      'clinicShare': 200.09,
    });
    repos.appointments.upsertLocal({
      'id': 'a1',
      'patient_id': pid,
      'name': name,
      'phone': phone,
      'clinic': 'A',
    });
    repos.xrays.upsertLocal({
      'id': 'x1',
      'patient_id': pid,
      'patient_name': name,
      'phone': phone,
      'name': 'front view title',
      'clinic': 'A',
    });
    repos.queue.upsertLocal({
      'id': 'q1',
      'patient_id': pid,
      'name': name,
      'phone': phone,
      'clinic': 'A',
    });
    final before = _read(repos);
    expect(before.values.fold<int>(0, (n, rows) => n + rows.length), 19);
    final result = editPatientCascadeDetailed(
      repos,
      origName: name,
      newName: renamed,
      clinic: 'A',
      sourcePatientId: pid,
      sourcePhone: phone,
    );
    expect(result.blocked, isFalse);
    expect(result.rows, 19);
    expect(result.fileCodeMoved, isTrue);
    final next = result.destinationPatientId;
    expect(repos.patients.getById(pid), isNull);
    expect(repos.patients.getById(next)!['file_code'], '143XJ');
    expect(repos.patients.byFileCode('143XJ').single['id'], next);
    expect(repos.patients.getById(next)!['notes'], 'saved medical note');
    final after = _read(repos);
    expect(_rowsFingerprint(after), _rowsFingerprint(before));
    _expectIdentityMove(
      before,
      after,
      fromId: pid,
      intoId: next,
      intoName: renamed,
      intoPhone: phone,
    );
  });

  test(
    'genuine M222 6000: before / rename / equal-code merge / undo, cent exact',
    () {
      final fx = buildMoneyFixture(total: 6000);
      addTearDown(fx.dispose);
      final repos = fx.repos;
      final seeded = _read(repos);
      expect(
        seeded.values.fold<int>(0, (n, rows) => n + rows.length) +
            repos.patients.getAll().length,
        6000,
      );
      // Select actual linked patient IDs, never a synthetic replacement dataset.
      final source = repos.patients.getAll().firstWhere(
        (p) => [
          'records',
          'prosthetics',
          'debts',
        ].every((t) => seeded[t]!.any((r) => r['patient_id'] == p['id'])),
      );
      final target = repos.patients.getAll().firstWhere(
        (p) =>
            p['id'] != source['id'] &&
            seeded['records']!.any((r) => r['patient_id'] == p['id']),
      );
      final sourceId = '${source['id']}', targetId = '${target['id']}';
      for (final id in [sourceId, targetId]) {
        repos.patients.updateLocal(id, {'file_code': '143XJ'});
      }
      syncFlags.phoneIdentity =
          true; // legacy IDs remain; rename yields modern ID
      final before = _read(repos);
      final beforeMoney = _money(fx, before);
      expect(realMoneyProblem(beforeMoney), isNull);
      expect(
        beforeMoney.entries.any(
          (e) => e.key.endsWith('/analyses/total') && e.value > 0,
        ),
        isTrue,
      );
      expect(
        before['records']!.any((r) => '${r['debtId'] ?? ''}'.isNotEmpty),
        isTrue,
      );
      final ownedKeys = _ownedRowKeys(
        before, repos.patients.getAll().cast<JMap>(), sourceId,
      );
      final exactKeys = {
        for (final table in before.entries.where((e) => e.key != 'expenses'))
          for (final row in table.value)
            if (row['patient_id'] == sourceId) '${table.key}/${row['id']}',
      };
      final queueKeys = {
        for (final row in before['queue']!)
          if (row['patient_name'] == source['name'] &&
              row['phone'] == source['phone']) 'queue/${row['id']}',
      };
      // Regression explanation, not a replacement hardcoded count: the old
      // PID-only oracle omitted queue rows, whose generator has no patient_id.
      expect(queueKeys, isNotEmpty);
      expect(ownedKeys.difference(exactKeys), queueKeys);
      for (final row in before['queue']!) {
        expect('${row['patient_id'] ?? ''}', isEmpty);
      }
      final sourceCount = ownedKeys.length;
      final renamedName = '${source['name']} مصحح';
      final rename = editPatientCascadeDetailed(
        repos,
        origName: '${source['name']}',
        newName: renamedName,
        sourcePatientId: sourceId,
        sourcePhone: '${source['phone']}',
      );
      expect(rename.blocked, isFalse);
      expect(rename.rows, sourceCount);
      expect(rename.rows, greaterThan(0));
      final renamedId = rename.destinationPatientId;
      expect(renamedId, isNot(sourceId));
      expect(repos.patients.getById(sourceId), isNull);
      expect(repos.patients.getById(renamedId)!['file_code'], '143XJ');
      final renamed = _read(repos);
      final renamedMoney = _money(fx, renamed);
      _requireParity(beforeMoney, renamedMoney, before, renamed);
      _expectIdentityMove(
        before,
        renamed,
        fromId: sourceId,
        intoId: renamedId,
        intoName: renamedName,
        intoPhone: '${source['phone']}',
        ownedKeys: ownedKeys,
      );

      final merge = mergePatients(
        repos,
        from: renamedId,
        into: targetId,
        keptCode: '143XJ',
      );
      expect(merge.outcome, MergeOutcome.done);
      expect(merge.rows, sourceCount);
      expect(merge.mergeId, isNotNull);
      expect(repos.patients.getById(renamedId), isNull);
      expect(repos.patients.getById(targetId)!['file_code'], '143XJ');
      final merged = _read(repos);
      final mergedMoney = _money(fx, merged);
      _requireParity(beforeMoney, mergedMoney, before, merged);
      _expectIdentityMove(
        renamed,
        merged,
        fromId: renamedId,
        intoId: targetId,
        intoName: '${target['name']}',
        intoPhone: '${target['phone']}',
        ownedKeys: ownedKeys,
      );

      final undo = unmergePatients(repos, mergeId: merge.mergeId!);
      expect(undo.outcome, UnmergeOutcome.done);
      expect(undo.rows, sourceCount);
      final undone = _read(repos);
      _requireParity(beforeMoney, _money(fx, undone), before, undone);
      // Undo reverses the merge, NOT the earlier rename.
      _expectSameIdentities(renamed, undone);
      expect(repos.patients.getById(sourceId), isNull);
      expect(repos.patients.getById(renamedId)!['file_code'], '143XJ');
      expect(repos.patients.getById(targetId)!['file_code'], '143XJ');
      expect(listMerges(repos).single.undone, isTrue);
    },
  );

  test('negative witness: a genuine one-cent edit fails the parity guard', () {
    final fx = buildMoneyFixture(total: 6000);
    addTearDown(fx.dispose);
    final before = _read(fx.repos), beforeMoney = _money(fx, _read(fx.repos));
    final row = before['records']!.firstWhere((r) => r['isAnalysis'] == 1);
    fx.repos.records.updateLocal('${row['id']}', {
      'amount': (toCents(row['amount']) + 1) / 100,
    });
    final after = _read(fx.repos), afterMoney = _money(fx, _read(fx.repos));
    expect(diffMoney(beforeMoney, afterMoney), isNotEmpty);
    expect(
      () => _requireParity(beforeMoney, afterMoney, before, after),
      throwsA(isA<StateError>()),
    );
  });

  test(
    'negative witness: link-only corruption fails even with equal totals',
    () {
      final fx = buildMoneyFixture(total: 6000);
      addTearDown(fx.dispose);
      final before = _read(fx.repos), beforeMoney = _money(fx, _read(fx.repos));
      final row = before['records']!.firstWhere(
        (r) => r['isAnalysis'] == 1 && '${r['analysisOf'] ?? ''}'.isNotEmpty,
      );
      final other = before['records']!.firstWhere(
        (r) => r['id'] != row['analysisOf'] && r['id'] != row['id'],
      );
      fx.repos.records.updateLocal('${row['id']}', {'analysisOf': other['id']});
      final after = _read(fx.repos), afterMoney = _money(fx, _read(fx.repos));
      expect(
        diffMoney(beforeMoney, afterMoney),
        isEmpty,
        reason: 'Aggregates alone cannot detect a changed financial link',
      );
      expect(
        _rowsFingerprint(after)['records/${row['id']}'],
        isNot(_rowsFingerprint(before)['records/${row['id']}']),
      );
      expect(
        () => _requireParity(beforeMoney, afterMoney, before, after),
        throwsA(isA<StateError>()),
      );
    },
  );
}
