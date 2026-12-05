import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/data/repositories/patient_read_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

import '../support/phase3_patient_fixture.dart';

class _ProbeState {
  int rows = 0;
  num amount = 0;
  int flags = 0;
}

class _JsonProbe implements AggregateFunction<_ProbeState> {
  const _JsonProbe();

  @override
  AggregateContext<_ProbeState> createContext() =>
      AggregateContext(_ProbeState());

  @override
  void step(SqliteArguments args, AggregateContext<_ProbeState> context) {
    final row = (jsonDecode(args[0] as String) as Map).cast<String, Object?>();
    final state = context.value;
    state.rows++;
    state.amount += row['amount'] as num;
    if (row['isDebt'] == 1) state.flags++;
    if (row['isDebtPayment'] == 1) state.flags += 2;
  }

  @override
  Object finalize(AggregateContext<_ProbeState> context) =>
      _summary(context.value);
}

class _NativeProbe implements AggregateFunction<_ProbeState> {
  const _NativeProbe();

  @override
  AggregateContext<_ProbeState> createContext() =>
      AggregateContext(_ProbeState());

  @override
  void step(SqliteArguments args, AggregateContext<_ProbeState> context) {
    final state = context.value;
    state.rows++;
    state.amount += args[4] as num;
    if (args[5] == 1) state.flags++;
    if (args[6] == 1) state.flags += 2;
  }

  @override
  Object finalize(AggregateContext<_ProbeState> context) =>
      _summary(context.value);
}

String _summary(_ProbeState state) =>
    '${state.rows}|${state.amount}|${state.flags}';

void main() {
  test('SQLite VM, expression-index and aggregate-boundary diagnostics', () {
    final fixture = Phase3PatientFixture();
    addTearDown(fixture.dispose);

    final inserts = <(String, Map<String, Object?>)>[];
    for (final count in [100, 1000, 10000]) {
      final name = 'Synthetic VM $count';
      fixture.repos.patients.upsert({'id': 'vm-$count', 'name': name});
      for (var i = 0; i < count; i++) {
        final id = 'vm-$count-$i';
        inserts.add((
          id,
          {
            'id': id,
            'name': name,
            'clinic': Phase3PatientFixture.clinic,
            'phone': '0911',
            'amount': i + 0.125,
            'isDebt': i % 5 == 0,
            'isDebtPayment': i % 7 == 0,
            'service': 'VM probe service',
            'date': '2026-12-05',
          },
        ));
      }
    }
    for (var i = 0; i < 10000; i++) {
      final id = 'vm-unselected-$i';
      inserts.add((
        id,
        {
          'id': id,
          'name': 'Synthetic VM unselected',
          'clinic': Phase3PatientFixture.clinic,
          'amount': i + 0.25,
        },
      ));
    }
    fixture.db.transaction(() {
      for (final (id, row) in inserts) {
        fixture.insert('records', id, row);
      }
    });

    final queries = <PatientReadQuery>[];
    final reader = PatientReadRepository(fixture.db, onQuery: queries.add);
    fixture.db.db.createAggregateFunction(
      functionName: 'vm_json_probe',
      argumentCount: const AllowedArgumentCount(1),
      function: const _JsonProbe(),
    );
    fixture.db.db.createAggregateFunction(
      functionName: 'vm_native_probe',
      argumentCount: const AllowedArgumentCount(7),
      function: const _NativeProbe(),
    );

    final indexes = fixture.db.query('''
      SELECT name, tbl_name, sql FROM sqlite_master
      WHERE type = 'index' AND name IN (
        'idx_records_jname', 'idx_pros_jname', 'idx_debts_jname')
      ORDER BY name
    ''');
    stdout.writeln('VM_INDEX_SQL=${jsonEncode(indexes)}');

    const directRoot = '''SELECT rowid FROM records INDEXED BY idx_records_jname
      WHERE _deleted = 0 AND (+owner_uid = ? OR +owner_uid IS NULL)
        AND json_extract(data, '\$.name') IN
          (SELECT value FROM json_each(?))''';
    const wrappedRoot =
        '''SELECT rowid FROM records INDEXED BY idx_records_jname
      WHERE _deleted = 0 AND (+owner_uid = ? OR +owner_uid IS NULL)
        AND pr_trim(pr_text(json_extract(data, '\$.name'))) IN
          (SELECT value FROM json_each(?))''';
    final owner = Phase3PatientFixture.owner;

    List<Map<String, Object?>> vmRows(String sql, List<Object?> params) => [
      for (final row in fixture.db.query('EXPLAIN $sql', params))
        Map<String, Object?>.from(row),
    ];

    List<Map<String, Object?>> planRows(String sql, List<Object?> params) => [
      for (final row in fixture.db.query('EXPLAIN QUERY PLAN $sql', params))
        Map<String, Object?>.from(row),
    ];

    List<Map<String, Object?>> interestingVm(
      String sql,
      List<Object?> params,
    ) => vmRows(sql, params).where((r) {
      final op = r['opcode'];
      final p4 = '${r['p4'] ?? ''}';
      return const {
            'OpenRead',
            'Rewind',
            'SeekGE',
            'SeekGT',
            'IdxGT',
            'IdxGE',
            'IdxRowid',
            'DeferredSeek',
            'Function',
            'PureFunc',
            'Next',
            'Prev',
            'AggStep',
            'AggFinal',
          }.contains(op) ||
          p4.contains('idx_records_jname');
    }).toList();

    for (final count in [100, 1000, 10000]) {
      final name = 'Synthetic VM $count';
      final params = [
        owner,
        jsonEncode([name]),
      ];
      final directRows = fixture.db.query(directRoot, params);
      final wrappedRows = fixture.db.query(wrappedRoot, params);
      expect(directRows.length, count);
      expect(wrappedRows.length, count);
      stdout.writeln(
        jsonEncode({
          'VM_ROOT': count,
          'directPlan': planRows(directRoot, params),
          'wrappedPlan': planRows(wrappedRoot, params),
          'directBytecode': interestingVm(directRoot, params),
          'wrappedBytecode': interestingVm(wrappedRoot, params),
        }),
      );

      final direct = fixture.db.db.prepare(directRoot);
      final wrapped = fixture.db.db.prepare(wrappedRoot);
      try {
        for (var i = 0; i < 2; i++) {
          direct.select(params);
          wrapped.select(params);
        }
        final directUs = <int>[], wrappedUs = <int>[];
        for (var i = 0; i < 10; i++) {
          late int d, w;
          void runDirect() {
            final timer = Stopwatch()..start();
            expect(direct.select(params).length, count);
            d = timer.elapsedMicroseconds;
          }

          void runWrapped() {
            final timer = Stopwatch()..start();
            expect(wrapped.select(params).length, count);
            w = timer.elapsedMicroseconds;
          }

          if (i.isEven) {
            runDirect();
            runWrapped();
          } else {
            runWrapped();
            runDirect();
          }
          directUs.add(d);
          wrappedUs.add(w);
        }

        final jsonFields = const [
          'id',
          'name',
          'clinic',
          'phone',
          'amount',
          'isDebt',
          'isDebtPayment',
          'service',
          'date',
        ];
        final jsonArgs = jsonFields
            .map((field) => "'$field', json_extract(data, '\$.$field')")
            .join(',');
        final nativeArgs = const [
          'id',
          'name',
          'clinic',
          'phone',
          'amount',
          'isDebt',
          'isDebtPayment',
        ].map((field) => "json_extract(data, '\$.$field')").join(',');
        final nativeSql = '''SELECT vm_native_probe($nativeArgs)
          FROM records INDEXED BY idx_records_jname
          WHERE _deleted = 0 AND (+owner_uid = ? OR +owner_uid IS NULL)
            AND json_extract(data, '\$.name') IN
              (SELECT value FROM json_each(?))''';
        final jsonSql = '''SELECT vm_json_probe(json_object($jsonArgs))
          FROM records INDEXED BY idx_records_jname
          WHERE _deleted = 0 AND (+owner_uid = ? OR +owner_uid IS NULL)
            AND json_extract(data, '\$.name') IN
              (SELECT value FROM json_each(?))''';
        final native = fixture.db.db.prepare(nativeSql);
        final json = fixture.db.db.prepare(jsonSql);
        try {
          final nativeResult = native.select(params).single.values.single;
          final jsonResult = json.select(params).single.values.single;
          expect(nativeResult, jsonResult);
          for (var i = 0; i < 2; i++) {
            native.select(params);
            json.select(params);
          }
          final nativeUs = <int>[], jsonUs = <int>[];
          for (var i = 0; i < 10; i++) {
            late int n, j;
            void runNative() {
              final timer = Stopwatch()..start();
              native.select(params);
              n = timer.elapsedMicroseconds;
            }

            void runJson() {
              final timer = Stopwatch()..start();
              json.select(params);
              j = timer.elapsedMicroseconds;
            }

            if (i.isEven) {
              runNative();
              runJson();
            } else {
              runJson();
              runNative();
            }
            nativeUs.add(n);
            jsonUs.add(j);
          }
          int median(List<int> values) {
            final sorted = [...values]..sort();
            return sorted[sorted.length ~/ 2];
          }

          stdout.writeln(
            'VM_MICRO=${jsonEncode({'visits': count, 'directRootUs': directUs, 'wrappedRootUs': wrappedUs, 'nativeProjectionAggregateUs': nativeUs, 'jsonObjectDecodeAggregateUs': jsonUs, 'nativeProjectionP50Us': median(nativeUs), 'jsonObjectDecodeP50Us': median(jsonUs), 'nativeAggregate': nativeResult, 'jsonAggregate': jsonResult, 'cachedPreparedSelect': true})}',
          );
        } finally {
          native.close();
          json.close();
        }
      } finally {
        direct.close();
        wrapped.close();
      }
    }

    reader.readCards(names: ['Synthetic VM 10000'], clinics: {});
    final actual = queries.singleWhere((q) => q.sql.contains('phone_groups'));
    stdout.writeln(
      jsonEncode({
        'VM_ACTUAL_CANDIDATE_PLAN': planRows(actual.sql, actual.parameters),
        'VM_ACTUAL_CANDIDATE_BYTECODE': interestingVm(
          actual.sql,
          actual.parameters,
        ),
      }),
    );
  });
}
