// Real PostgreSQL SQL vs actual repository-backed MoneySnapshotService.computeLive.
// No fake money calculator, source-text parity assertion, or silent opt-out.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/data/rates/rate_snapshot.dart'
    show ratesFeatureEnabled;
import 'package:dental_clinic_flutter/features/finance/money_snapshots.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../test/finance/money_snapshot_support.dart';

typedef Json = Map<String, Object?>;

const owner = 'aaaaaaaa-0000-4000-8000-000000000001';
const other = 'bbbbbbbb-0000-4000-8000-000000000002';
const member = 'aaaaaaaa-0000-4000-8000-000000000003';
const admin = 'aaaaaaaa-0000-4000-8000-000000000004';
const revoked = 'aaaaaaaa-0000-4000-8000-000000000005';
const month = '2024-01';

int get rollbackCalcVersion =>
    Platform.environment['PHASE1_MONEY_SQL'] == '0138' ? 2 : 1;

class Pg {
  Pg(this.process, this.lines, this.stderr);
  final Process process;
  final StreamIterator<String> lines;
  final StringBuffer stderr;

  static Future<Pg> open() async {
    if (Platform.environment['PHASE1_MONEY_PG'] != '1') {
      throw StateError(
        'Required: PHASE1_MONEY_PG=1, PHASE1_PGHOST=127.0.0.1, '
        'PHASE1_PGPORT=<disposable local port>, PHASE1_PGUSER=postgres, '
        'NODE_PATH=<external pg@8.16.3 node_modules>. Never silently skipped.',
      );
    }
    final process = await Process.start('node', ['tool/phase1_money_pg.cjs']);
    final stderr = StringBuffer();
    process.stderr.transform(utf8.decoder).listen(stderr.write);
    final pg = Pg(
      process,
      StreamIterator(
        process.stdout.transform(utf8.decoder).transform(const LineSplitter()),
      ),
      stderr,
    );
    final ready = await pg.receive();
    expect(ready['ready'], true);
    // Evidence printed by the live bridge, not inferred from file names.
    stdout.writeln(
      'PostgreSQL disposable ${ready['database']}; loaded: ${ready['loaded']}',
    );
    return pg;
  }

  Future<Json> receive() async {
    if (!await lines.moveNext().timeout(const Duration(seconds: 30))) {
      throw StateError('PostgreSQL bridge stopped: $stderr');
    }
    return (jsonDecode(lines.current) as Map).cast<String, Object?>();
  }

  Future<Json> send(Json message) async {
    process.stdin.writeln(jsonEncode(message));
    return receive();
  }

  Future<List<Json>> query(
    String sql, [
    List<Object?> params = const [],
  ]) async {
    final result = await send({
      'action': 'query',
      'sql': sql,
      'params': params,
    });
    if (result.containsKey('error')) {
      throw StateError('PostgreSQL ${result['code']}: ${result['error']}');
    }
    return (result['rows'] as List)
        .cast<Map>()
        .map((r) => r.cast<String, Object?>())
        .toList();
  }

  Future<void> close() async {
    process.stdin.writeln(jsonEncode({'action': 'close'}));
    await process.stdin.close();
    await lines.cancel();
    expect(
      await process.exitCode.timeout(const Duration(seconds: 10)),
      0,
      reason: '$stderr',
    );
    expect(stderr.toString(), isEmpty);
  }
}

Json record(
  String id, {
  String date = '$month-10',
  Object amount = 100,
  String clinic = 'A',
  Json extra = const {},
}) => {
  'id': id,
  'name': 'synthetic',
  'date': date,
  'service': 'حشو',
  'amount': amount,
  'clinic': clinic,
  'payment': 'كاش',
  'isDebt': 0,
  'isPros': 0,
  'isDebtPayment': 0,
  ...extra,
};

Json prosthetic(String id, {Json extra = const {}}) => {
  'id': id,
  'name': 'synthetic',
  'date': '$month-15',
  'clinic': 'B',
  'amount': 0,
  'total': 400,
  'labValue': 100,
  'doctorShare': 120,
  'clinicShare': 180,
  'isDebt': 0,
  'payment': 'نقد',
  ...extra,
};

void main() {
  late Pg pg;
  late GenDb local;
  late MoneySnapshotService service;
  var serial = 0;

  Future<void> identity(String? uid, {String role = 'authenticated'}) async {
    await pg.query('reset role');
    await pg.query(
      "select set_config('request.jwt.claim.sub', '', false), "
      "set_config('request.jwt.claim.role', '', false), "
      "set_config('request.jwt.claims', \$1, false)",
      [
        jsonEncode({'sub': uid, 'role': role, 'fixture': 'not a signed JWT'}),
      ],
    );
    if (role == 'authenticated' || role == 'anon') {
      await pg.query('set role $role');
    }
  }

  Future<void> put(
    String entity,
    Json payload, {
    String uid = owner,
    bool deleted = false,
  }) async {
    await pg.query('reset role');
    await pg.query(
      'insert into public.sync_rows(user_id,entity,id,payload,clinic_id,_deleted,txid) '
      'values (\$1,\$2,\$3,\$4::jsonb,\$5,\$6,\$7) '
      'on conflict(user_id,entity,id) do update set payload=excluded.payload, '
      'clinic_id=excluded.clinic_id,_deleted=excluded._deleted,txid=excluded.txid',
      [
        uid,
        entity,
        payload['id'],
        jsonEncode(payload),
        payload['clinic'],
        deleted,
        ++serial,
      ],
    );
    if (uid != owner) return;
    final row = {...payload, '_deleted': deleted ? 1 : 0};
    switch (entity) {
      case 'records':
        local.repos.records.upsert(row);
      case 'prosthetics':
        local.repos.prosthetics.upsert(row);
      case 'debts':
        local.repos.debts.upsert(row);
      case 'expenses':
        local.repos.expenses.upsert(row);
    }
  }

  Future<List<Json>> compute(
    num pct, {
    String m = month,
    String uid = owner,
  }) async {
    await identity(uid);
    final result = await pg.send({
      'action': 'query',
      'sql': 'select * from public.compute_money_month(\$1,\$2)',
      'params': [m, pct],
    });
    expect(result.containsKey('error'), false, reason: '$m pct=$pct $result');
    expect(result['notices'], isEmpty, reason: '$m pct=$pct $result');
    return (result['rows'] as List)
        .cast<Map>()
        .map((r) => r.cast<String, Object?>())
        .toList();
  }

  Future<void> parity(num pct, {String m = month, List<Json>? rows}) async {
    final live = service.computeLive(m, pct);
    final sql = rows ?? await compute(pct, m: m);
    final expected = <String, Json>{'*': live.money.main};
    for (var i = 0; i < live.money.clinics.length; i++) {
      final c = live.money.clinics[i];
      expected['c:${c.name}'] = {
        'revenue': c.revenue,
        'doctor': c.doctor,
        'clinicShare': c.clinicShare,
        'lab': c.lab,
        'ord': i,
      };
    }
    expect(
      sql.length,
      expected.length,
      reason: 'no duplicate or missing clinic keys',
    );
    expect(live.money.main.length, 36);
    expect(sql.map((r) => r['clinic_key']).toSet(), expected.keys.toSet());
    for (final row in sql) {
      final key = row['clinic_key'] as String;
      expect(
        row['fields'],
        expected[key],
        reason: '$m pct=$pct $key every-field zero-cent parity',
      );
      expect(
        row['uses_fallback'],
        live.usesFallback,
        reason: '$m pct=$pct $key uses_fallback',
      );
      expect(row['month'], m);
      expect(row['calc_version'], kMoneySnapshotCalcVersion);
      expect(num.parse('${row['doctor_pct']}'), pct);
    }
  }

  Future<void> config(Json cfg, {String uid = owner}) =>
      put('settings', {'id': 'app.config', 'value': cfg}, uid: uid);

  Future<Json> build() async {
    await pg.query('reset role');
    final result = await pg.send({
      'action': 'query',
      'sql': 'select public.build_money_snapshots(24) as built',
    });
    expect(result.containsKey('error'), false, reason: '$result');
    return result;
  }

  Future<List<Json>> downloads({
    String uid = owner,
    List<String> months = const [month],
  }) async {
    await identity(uid);
    return pg.query('select * from public.get_money_snapshots(\$1::text[])', [
      months,
    ]);
  }

  setUpAll(() async {
    pg = await Pg.open();
    addTearDown(pg.close);
  });
  setUp(() async {
    await pg.query('reset role');
    await pg.query(
      'truncate public.money_month_snapshots, public.sync_rows, '
      'app_private.tenant_members, app_private.member_clinics, app_private.isolation_config, auth.users cascade',
    );
    await pg.query('insert into auth.users(id) select unnest(\$1::uuid[])', [
      [owner, other, member, admin, revoked],
    ]);
    local = GenDb.open();
    local.db.setOwnerUid(owner);
    service = MoneySnapshotService(
      local.repos,
      shadowSampleRate: 0,
      now: () => DateTime(2031),
    );
    await identity(owner);
  });
  tearDown(() => local.dispose());

  test(
    'bridge refuses missing opt-in, non-loopback host, bad port/user or missing external client path',
    () async {
      for (final fixture in [
        {'PHASE1_MONEY_PG': '', 'error': 'PHASE1_MONEY_PG=1'},
        {'PHASE1_PGHOST': 'example.invalid', 'error': 'literal loopback'},
        {'PHASE1_PGPORT': '0', 'error': 'PHASE1_PGPORT'},
        {'PHASE1_PGUSER': 'app_user', 'error': 'PHASE1_PGUSER=postgres'},
        {'NODE_PATH': '', 'error': 'NODE_PATH'},
      ]) {
        final env = {...fixture}..remove('error');
        final result = await Process.run('node', [
          'tool/phase1_money_pg.cjs',
        ], environment: env);
        expect(result.exitCode, isNot(0), reason: '$fixture');
        expect(result.stderr, contains(fixture['error']), reason: '$fixture');
        expect(
          result.stdout,
          isEmpty,
          reason: 'must refuse before opening a database',
        );
      }
    },
  );

  test(
    'legacy 100 pct0 => doctor0/fallback=true; frozen40 => doctor40/fallback=false',
    () async {
      await put('records', record('legacy'));
      expect(service.computeLive(month, 0).money.main['report/recDoctor'], 0);
      expect(service.computeLive(month, 0).usesFallback, true);
      await parity(0);
      await put(
        'records',
        record(
          'legacy',
          extra: {
            '_rateSnapshot': {'doctorPct': 40},
          },
        ),
      );
      expect(
        service.computeLive(month, 0).money.main['report/recDoctor'],
        4000,
      );
      expect(service.computeLive(month, 0).usesFallback, false);
      await parity(0);
    },
  );

  test(
    'null/absent/invalid snapshots and conservative structural fallback at zero revenue',
    () async {
      for (final snap in [
        null,
        'invalid',
        <String, Object?>{'doctorPct': 'bad'},
        <Object?>[],
      ]) {
        await put(
          'records',
          record('r', amount: 0, extra: {'_rateSnapshot': snap}),
        );
        expect(service.computeLive(month, 0).usesFallback, true);
        await parity(0);
      }
      // An object with missing/null doctorPct is frozen zero in actual Dart jsNumber.
      for (final snap in [
        <String, Object?>{},
        <String, Object?>{'doctorPct': null},
        {'doctorPct': '0'},
      ]) {
        await put('records', record('r', extra: {'_rateSnapshot': snap}));
        expect(service.computeLive(month, 50).usesFallback, false);
        await parity(50);
      }
    },
  );

  test(
    'analysis-only with invalid snapshot never structurally depends on rates; incomeDate is real',
    () async {
      await put(
        'records',
        record('analysis', extra: {'isAnalysis': 1, '_rateSnapshot': 'bad'}),
      );
      await put(
        'records',
        record(
          'income',
          date: '2023-12-31',
          amount: 7.25,
          extra: {'isAnalysis': true, 'incomeDate': '$month-01'},
        ),
      );
      expect(service.computeLive(month, 50).usesFallback, false);
      expect(service.computeLive(month, 50).money.main['yr/analyses'], 10725);
      await parity(50);
      await parity(0);
    },
  );

  test(
    'analysis-flag regular debt payments still probe rounded shares for every clinic',
    () async {
      Json payment(String id, num amount, String clinic) => record(
        id,
        amount: amount,
        clinic: clinic,
        extra: {'isAnalysis': true, 'isDebtPayment': 1},
      );
      await put('records', payment('a', 100, 'A'));
      expect(service.computeLive(month, 0).usesFallback, true);
      await parity(0);
      // The all-clinic share cancels, but each clinic still changes at 0/100.
      await put('records', payment('b', -100, 'B'));
      expect(service.computeLive(month, 50).usesFallback, true);
      await parity(50);
      // Compare the final whole-unit shares, not merely the raw cents.
      await put('records', payment('a', 0.49, 'A'));
      await put('records', payment('b', 0, 'B'));
      expect(service.computeLive(month, 50).usesFallback, false);
      await parity(50);
      await put('records', payment('a', 0.50, 'A'));
      expect(service.computeLive(month, 0).usesFallback, true);
      await parity(0);
    },
  );

  test(
    'prosthetic rows with missing snapshot are conservative even with stored shares',
    () async {
      await put('prosthetics', prosthetic('p'));
      expect(service.computeLive(month, 0).usesFallback, true);
      await parity(0);
    },
  );

  test(
    'frozen prosthetic debt payment still probes fallback-dependent lab/clinic',
    () async {
      await put('debts', {
        'id': 'd',
        'type': 'prosthetic',
        'date': '2023-01-01',
        'remaining': 100,
      });
      await put(
        'records',
        record(
          'p',
          extra: {
            'isDebtPayment': 1,
            'debtId': 'd',
            '_docAmount': 40,
            '_fullAmount': 120,
            '_rateSnapshot': {'doctorPct': 40},
          },
        ),
      );
      expect(service.computeLive(month, 50).usesFallback, true);
      for (final pct in [0, 37.5, 50, 100]) {
        await parity(pct);
      }
      await put(
        'records',
        record(
          'p',
          extra: {
            'isDebtPayment': 1,
            'debtId': 'd',
            '_docAmount': 40,
            '_labAmount': 20,
            '_fullAmount': 120,
            '_rateSnapshot': {'doctorPct': 40},
          },
        ),
      );
      expect(service.computeLive(month, 50).usesFallback, false);
      await parity(50);
    },
  );

  test('two expenses 0.004 each => total0, not round(sum)=1 cent', () async {
    for (var i = 0; i < 2; i++) {
      await put('expenses', {
        'id': 'e$i',
        'date': '$month-10',
        'amount': 0.004,
        'category': 'other',
      });
    }
    expect(service.computeLive(month, 50).money.main['exp/total'], 0);
    await parity(50);
  });

  test(
    'two clinics preserve independent historical whole-unit rounding',
    () async {
      await put('records', record('a', amount: 0.60, clinic: 'A'));
      await put('records', record('b', amount: 0.61, clinic: 'B'));
      final live = service.computeLive(month, 50).money;
      expect(live.main['report/recDoctor'], 100);
      expect(live.clinics.map((c) => c.doctor), [0, 0]);
      await parity(50);
    },
  );

  test(
    'record shares round base cents before percentage, then historical whole units',
    () async {
      // Four rounded-cent shares cross a whole-unit boundary; raw float shares do not.
      for (var i = 0; i < 4; i++) {
        await put(
          'records',
          record(
            'fraction$i',
            amount: 0.249,
            extra: {
              '_rateSnapshot': {'doctorPct': 50},
            },
          ),
        );
      }
      expect(service.computeLive(month, 0).money.main['report/recDoctor'], 100);
      await parity(0);
    },
  );

  test(
    'mixed payments/prosthetics/debts/incomeDate match every key and clinic',
    () async {
      await put(
        'records',
        record(
          'cash',
          amount: '١٢٣٫٥٠',
          extra: {
            'payment': ' نقد ',
            '_rateSnapshot': {'doctorPct': 40},
          },
        ),
      );
      await put(
        'records',
        record(
          'transfer',
          amount: 45.25,
          clinic: 'B',
          extra: {'payment': 'تحويل'},
        ),
      );
      await put(
        'records',
        record('doc-only', amount: 80, extra: {'service': 'مراجعة'}),
      );
      await put(
        'records',
        record('unpaid', amount: 60, extra: {'payment': 'دين'}),
      );
      await put(
        'records',
        record(
          'analysis',
          amount: 55.55,
          extra: {'isAnalysis': 1, 'incomeDate': '2024-02-02'},
        ),
      );
      await put(
        'records',
        record(
          'income',
          date: '2023-12-29',
          amount: 12.25,
          extra: {'isAnalysis': 'true', 'incomeDate': '$month-03'},
        ),
      );
      await put('debts', {
        'id': 'regular',
        'type': 'regular',
        'date': '2023-01-01',
        'remaining': 200,
      });
      await put('debts', {
        'id': 'pros',
        'type': 'prosthetic',
        'date': '2023-01-01',
        'remaining': 800,
      });
      await put(
        'records',
        record(
          'reg-pay',
          amount: 30.25,
          extra: {'isDebtPayment': 1, 'debtId': 'regular', 'payment': 'نقدي'},
        ),
      );
      await put(
        'records',
        record(
          'pros-pay',
          amount: 100,
          clinic: 'B',
          extra: {
            'isDebtPayment': 1,
            'debtId': 'pros',
            '_docAmount': 40,
            '_fullAmount': 120,
            '_labAmount': 20,
          },
        ),
      );
      await put('prosthetics', prosthetic('paid'));
      await put(
        'prosthetics',
        prosthetic('debt', extra: {'isDebt': 1, 'payment': 'دين'}),
      );
      await put('expenses', {
        'id': 'exp',
        'date': '$month-02',
        'amount': 33.3,
        'category': 'other',
      });
      for (final pct in [0, 37.5, 50, 100]) {
        await parity(pct);
        await parity(pct, m: '2023-12');
        await parity(pct, m: '2024-02');
      }
    },
  );

  test(
    'version boundary emits current3, historical version1 is not relabelled',
    () async {
      expect(kMoneySnapshotCalcVersion, 3);
      await put('records', record('r'));
      expect(
        (await compute(
          0,
        )).every((r) => r['calc_version'] == kMoneySnapshotCalcVersion),
        true,
      );
      await pg.query('reset role');
      await pg.query(
        "insert into money_month_snapshots(user_id,clinic_key,month,calc_version,fields,fp,built_by) "
        "select \$1,'*',\$2,1,'{}',fp,null from money_month_fp(\$1,\$2)",
        [owner, month],
      );
      expect(await downloads(), isEmpty);
      await pg.query('reset role');
      expect(
        (await pg.query(
          'select calc_version from money_month_snapshots',
        )).single['calc_version'],
        1,
      );
    },
  );

  test(
    'untrusted roles cannot upsert/build/write table, anon cannot compute/download',
    () async {
      for (final role in ['anon', 'authenticated']) {
        await identity(owner, role: role);
        for (final sql in [
          "select public.upsert_money_snapshots('x','2024-01','[]')",
          'select public.build_money_snapshots(1)',
          'select * from public.money_month_snapshots',
          "insert into public.money_month_snapshots(user_id,clinic_key,month,calc_version,fields,fp,built_by) "
              "values ('$owner','*','2024-01',$kMoneySnapshotCalcVersion,'{}','x',null)",
        ]) {
          final result = await pg.send({'action': 'query', 'sql': sql});
          expect(result['code'], '42501', reason: '$role $sql $result');
        }
      }
      await identity(null, role: 'anon');
      for (final sql in [
        "select * from compute_money_month('2024-01',0)",
        "select * from get_money_snapshots(array['2024-01'])",
      ]) {
        expect(
          (await pg.send({'action': 'query', 'sql': sql}))['code'],
          '42501',
        );
      }
      await identity(null);
      expect(
        (await pg.send({
          'action': 'query',
          'sql': "select * from compute_money_month('2024-01',0)",
        }))['code'],
        '28000',
      );
    },
  );

  test(
    'downloads reject client-built current version and server-built version1, accept only current server provenance',
    () async {
      await put('records', record('r'));
      await pg.query(
        "insert into money_month_snapshots(user_id,clinic_key,month,calc_version,fields,fp,built_by) "
        "select \$1,'*',\$2,\$3,'{}',fp,\$1 from money_month_fp(\$1,\$2)",
        [owner, month, kMoneySnapshotCalcVersion],
      );
      expect(await downloads(), isEmpty);
      await pg.query('reset role');
      await pg.query(
        'update money_month_snapshots set calc_version=1,built_by=null',
      );
      expect(await downloads(), isEmpty);
      await build();
      final rows = await downloads();
      expect(rows.map((r) => r['clinic_key']).toSet(), {'*', 'c:A'});
      expect(
        rows.every((r) => r['calc_version'] == kMoneySnapshotCalcVersion),
        true,
      );
    },
  );

  test(
    'version boundary denies server-built deployed2 and leaves historical rows unchanged',
    () async {
      await config({'doctorPct': 0});
      await put('records', record('r'));
      final result = await build();
      expect(result['notices'], isEmpty, reason: '$result');
      // Keep every genuine field, current fingerprint and server provenance;
      // only the old version makes these rows untrusted.
      for (final legacyVersion in [1, 2]) {
        await pg.query('reset role');
        await pg.query('update money_month_snapshots set calc_version=\$1', [
          legacyVersion,
        ]);
        final before = await pg.query(
          'select * from money_month_snapshots order by clinic_key',
        );
        expect(before, hasLength(2));
        expect(before.every((r) => r['built_by'] == null), true);
        expect(await downloads(), isEmpty, reason: 'legacy$legacyVersion');
        await pg.query('reset role');
        expect(
          await pg.query(
            'select * from money_month_snapshots order by clinic_key',
          ),
          before,
          reason: 'reject, never relabel or delete legacy$legacyVersion',
        );
      }
    },
  );

  test(
    'builder general rates use real moneyDoctorPctOf semantics including zero/null/blank/invalid flags',
    () async {
      await put('records', record('r'));
      for (final cfg in <Json>[
        {},
        {'ratesEnabled': false, 'doctorPct': 40},
        {'ratesEnabled': true, 'doctorPct': 0},
        {'doctorPct': '0'},
        {'ratesEnabled': true},
        {'ratesEnabled': true, 'doctorPct': null},
        {'ratesEnabled': true, 'doctorPct': '  '},
        {'ratesEnabled': true, 'doctorPct': 'bad'},
        {'doctorPct': '٤٠'},
        {'doctorPct': '4e1'},
        {'doctorPct': -5},
        {'doctorPct': 150},
        {'ratesEnabled': null, 'doctorPct': 40},
        {'ratesEnabled': 'true', 'doctorPct': 40},
        {
          'clinicRates': {
            'clinics': {'A': {}},
          },
        },
      ]) {
        await config(cfg);
        final want = moneyDoctorPctOf(cfg, ratesFeatureEnabled(cfg));
        final result = await build();
        expect(result['notices'], isEmpty, reason: '$cfg $result');
        final rows = await downloads();
        expect(rows, isNotEmpty, reason: '$cfg');
        expect(
          rows.every((r) => num.parse('${r['doctor_pct']}') == want),
          true,
          reason: '$cfg want $want',
        );
        final live = service.computeLive(month, want);
        expect(
          rows.singleWhere((r) => r['clinic_key'] == '*')['fields'],
          live.money.main,
          reason: '$cfg',
        );
      }
    },
  );

  for (final (raw, generalPct, usesFallback) in <(String, num, bool)>[
    ('1e999', 50, true),
    ('-1e999', 50, true),
    ('١e٩٩٩', 50, true),
    ('1e-999', 0, false),
    ('-1e-999', 0, false),
    ('١e-٩٩٩', 0, false),
    ('2e-324', 0, false),
    ('5e-324', 5e-324, false),
    ('1e-310', 1e-310, false),
    ('1e308', 100, false),
    ('-1e308', 0, false),
    ('0', 0, false),
  ]) {
    test('rate conversion general $raw builds without warning', () async {
      final cfg = {'ratesEnabled': true, 'doctorPct': raw};
      final want = moneyDoctorPctOf(cfg, ratesFeatureEnabled(cfg));
      expect(want, generalPct, reason: 'actual Dart rate resolution');
      await config(cfg);
      await put('records', record('r'));
      await parity(want);
      final result = await build();
      expect(result['notices'], isEmpty, reason: '$raw $result');
      expect(result['rows'], [
        {'built': 1},
      ]);
      await parity(want, rows: await downloads());
    });

    test(
      'rate conversion frozen $raw computes and builds without warning',
      () async {
        await config({'ratesEnabled': true, 'doctorPct': 37.5});
        final snapshot = {
          '_rateSnapshot': {'doctorPct': raw},
        };
        await put('records', record('r', extra: snapshot));
        for (final entity in ['records', 'prosthetics']) {
          if (entity == 'prosthetics') {
            // Isolate the prosthetic structural check from the regular-share path.
            await put('records', record('r', extra: snapshot), deleted: true);
            await put('prosthetics', prosthetic('p', extra: snapshot));
          }
          expect(
            service.computeLive(month, 37.5).usesFallback,
            usesFallback,
            reason: '$entity $raw actual Dart frozen-rate validity',
          );
          for (final pct in [0, 37.5, 100]) {
            await parity(pct);
          }
          final result = await build();
          expect(result['notices'], isEmpty, reason: '$entity $raw $result');
          expect(result['rows'], [
            {'built': 1},
          ]);
          await parity(37.5, rows: await downloads());
        }
      },
    );
  }

  test(
    'rate conversion stays separate from amounts and rollback restores the original rate helper',
    () async {
      await pg.query('reset role');
      final payload = jsonEncode({
        '_rateSnapshot': {'doctorPct': '1e999'},
      });
      expect(
        (await pg.query('select app_private.m_pct(\$1::jsonb,37.5) as pct', [
          payload,
        ])).single['pct'],
        37.5,
      );
      for (final raw in ['1e999', '1e-999']) {
        expect(
          (await pg.send({
            'action': 'query',
            'sql': 'select app_private.m_js(\$1::jsonb)',
            'params': [jsonEncode(raw)],
          }))['code'],
          '22003',
          reason: 'the shared amount parser must not change',
        );
      }
      expect(
        (await pg.query(
          "select has_function_privilege('authenticated','app_private.m_rate_js(jsonb)','execute') as allowed",
        )).single['allowed'],
        false,
      );
      try {
        final result = await pg.send({'action': 'rollback'});
        expect(result.containsKey('error'), false, reason: '$result');
        expect(
          (await pg.query(
            "select to_regprocedure('app_private.m_rate_js(jsonb)') is null as removed",
          )).single['removed'],
          true,
        );
        expect(
          (await pg.send({
            'action': 'query',
            'sql': 'select app_private.m_pct(\$1::jsonb,37.5)',
            'params': [payload],
          }))['code'],
          '22003',
          reason: 'rollback must restore the original m_pct conversion',
        );
      } finally {
        final upgraded = await pg.send({'action': 'upgrade'});
        expect(upgraded.containsKey('error'), false, reason: '$upgraded');
      }
      expect(
        (await pg.query('select app_private.m_pct(\$1::jsonb,37.5) as pct', [
          payload,
        ])).single['pct'],
        37.5,
      );
    },
  );

  test(
    'builder skips only an entire valid set, comparing every key/field/provenance value',
    () async {
      await config({'doctorPct': 0});
      await put('records', record('r'));
      expect((await build())['rows'], [
        {'built': 1},
      ]);
      expect((await build())['rows'], [
        {'built': 0},
      ]);
      await pg.query(
        "delete from money_month_snapshots where clinic_key='c:A'",
      );
      expect((await build())['rows'], [
        {'built': 1},
      ], reason: 'main row alone is not a complete set');
      await pg.query(
        "update money_month_snapshots set built_by=\$1 where clinic_key='c:A'",
        [owner],
      );
      expect((await build())['rows'], [
        {'built': 1},
      ]);
      await pg.query(
        "update money_month_snapshots set fields='{}' where clinic_key='c:A'",
      );
      expect(
        (await build())['rows'],
        [
          {'built': 1},
        ],
        reason: 'all fields, not just provenance, must match',
      );
      for (final change in [
        'calc_version=1',
        'calc_version=2',
        'uses_fallback=false',
        'doctor_pct=50',
        "fp='stale'",
      ]) {
        await pg.query(
          "update money_month_snapshots set $change where clinic_key='c:A'",
        );
        expect((await build())['rows'], [
          {'built': 1},
        ], reason: change);
      }
      await pg.query(
        "insert into money_month_snapshots select user_id,'c:obsolete',month,calc_version,"
        "fields,uses_fallback,doctor_pct,fp,built_at,built_by from money_month_snapshots where clinic_key='c:A'",
      );
      expect((await build())['rows'], [
        {'built': 1},
      ], reason: 'extra keys also invalidate the set');
      expect((await downloads()).map((r) => r['clinic_key']).toSet(), {
        '*',
        'c:A',
      });
    },
  );

  test(
    'builder replacement removes moved clinics and deletion of the last source row',
    () async {
      await config({'doctorPct': 0});
      await put('records', record('r'));
      await build();
      await put('records', record('r', amount: 123, clinic: 'B'));
      expect(
        await downloads(),
        isEmpty,
        reason: 'real fingerprint invalidates edit',
      );
      await build();
      expect((await downloads()).map((r) => r['clinic_key']).toSet(), {
        '*',
        'c:B',
      });
      await parity(0);
      await put(
        'records',
        record('r', amount: 123, clinic: 'B'),
        deleted: true,
      );
      await build();
      final empty = await downloads();
      expect(empty.map((r) => r['clinic_key']).toList(), ['*']);
      expect(empty.single['fields'], service.computeLive(month, 0).money.main);
      // Previously snapshotted months must still be visited after physical source removal.
      await put('records', record('r', clinic: 'C'));
      await build();
      await pg.query('delete from sync_rows where entity=\'records\'');
      local.db.execute('delete from records');
      await build();
      expect((await downloads()).map((r) => r['clinic_key']).toList(), ['*']);
    },
  );

  test(
    'builder includes tombstone-only months even without any prior snapshot',
    () async {
      await put('records', record('r'), deleted: true);
      expect((await build())['rows'], [
        {'built': 1},
      ]);
      expect((await downloads()).map((r) => r['clinic_key']).toList(), ['*']);
      await parity(0);
    },
  );

  test(
    'real membership functions isolate tenants, clinic members, admin and revoked RPC results',
    () async {
      await config({'doctorPct': 0});
      await put('records', record('a', clinic: 'A'));
      await put('records', record('b', amount: 200, clinic: 'B'));
      await put(
        'records',
        record('foreign', amount: 900, clinic: 'A'),
        uid: other,
      );
      await pg.query(
        'insert into app_private.tenant_members(user_id,tenant_id,role,active) '
        'values (\$1,\$4,\'clinic\',true),(\$2,\$4,\'admin\',true),(\$3,\$4,\'clinic\',false)',
        [member, admin, revoked, owner],
      );
      await pg.query(
        "insert into app_private.member_clinics values (\$1,'A')",
        [member],
      );
      await build();
      final all = await compute(0);
      expect(
        (all.singleWhere((r) => r['clinic_key'] == '*')['fields']
            as Map)['report/recTotal'],
        30000,
      );
      for (final rpc in ['compute', 'download']) {
        Future<List<Json>> call(String uid) =>
            rpc == 'compute' ? compute(0, uid: uid) : downloads(uid: uid);
        final clinicRows = await call(member);
        expect(clinicRows.map((r) => r['clinic_key']).toList(), ['c:A']);
        expect(
          clinicRows.single,
          all.singleWhere((r) => r['clinic_key'] == 'c:A'),
        );
        final adminRows = await call(admin);
        expect(adminRows.map((r) => r['clinic_key']).toSet(), {
          '*',
          'c:A',
          'c:B',
        });
        for (final row in adminRows) {
          expect(
            row,
            all.singleWhere((r) => r['clinic_key'] == row['clinic_key']),
          );
        }
        expect(await call(revoked), isEmpty);
        final foreign = await call(other);
        expect(
          (foreign.singleWhere((r) => r['clinic_key'] == '*')['fields']
              as Map)['report/recTotal'],
          90000,
        );
      }
    },
  );

  test(
    'builder restores every modified JWT setting on success and failed month; failure keeps whole old set',
    () async {
      await config({'doctorPct': 0});
      await put('records', record('a'));
      // A request is one transaction: checking after autocommit would conceal a leak.
      await pg.query('begin');
      addTearDown(() async {
        await pg.query('reset role');
        await pg.query('rollback');
      });
      await pg.query(
        "select set_config('request.jwt.claim.sub',\$1,true), "
        "set_config('request.jwt.claim.role','service_role',true), "
        "set_config('request.jwt.claims',\$2,true)",
        [
          other,
          jsonEncode({'sub': other, 'role': 'service_role', 'custom': 7}),
        ],
      );
      Future<List<Json>> settings() => pg.query(
        "select current_setting('request.jwt.claim.sub',true) as sub, "
        "current_setting('request.jwt.claim.role',true) as role, current_setting('request.jwt.claims',true) as claims",
      );
      final before = await settings();
      final success = await build();
      expect(success['rows'], [
        {'built': 1},
      ]);
      expect(success['notices'], isEmpty);
      expect(await settings(), before);
      final old = await pg.query(
        'select * from money_month_snapshots order by clinic_key',
      );
      expect(
        old.map((r) => r['clinic_key']).toSet(),
        {'*', 'c:A'},
        reason: 'claim.sub must not override internal owner',
      );
      expect(
        old.singleWhere((r) => r['clinic_key'] == '*')['fields'],
        service.computeLive(month, 0).money.main,
      );
      expect((await build())['rows'], [
        {'built': 0},
      ], reason: 'skip path must restore JWT settings too');
      expect(await settings(), before);
      await put('records', record('a', amount: 200, clinic: 'B'));
      // Actual PostgreSQL trigger exception inside INSERT, not a mocked transaction.
      await pg.query(
        "create function public.phase1_fail_insert() returns trigger language plpgsql as \$\$ "
        "begin raise exception 'phase1 injected insert failure'; end \$\$; "
        "create trigger phase1_fail before insert on money_month_snapshots for each row execute function phase1_fail_insert()",
      );
      final failure = await build();
      expect(failure['rows'], [
        {'built': 0},
      ]);
      expect(
        (failure['notices'] as List).single,
        contains('phase1 injected insert failure'),
      );
      expect(await settings(), before);
      expect(
        await pg.query(
          'select * from money_month_snapshots order by clinic_key',
        ),
        old,
      );
      await pg.query(
        'drop trigger phase1_fail on money_month_snapshots; drop function phase1_fail_insert()',
      );
      expect((await build())['rows'], [
        {'built': 1},
      ]);
      expect(await settings(), before);
    },
  );

  test(
    'version boundary rollback preserves legacy1/deployed2 without source loss; reapply rebuilds current3',
    () async {
      await config({'doctorPct': 0});
      await put('records', record('a'));
      await build();
      await pg.query('reset role');
      for (final (version, m) in [(1, '2023-11'), (2, '2023-12')]) {
        await pg.query(
          'insert into money_month_snapshots(user_id,clinic_key,month,calc_version,fields,fp,built_by) '
          'select \$1,\$2,\$3,\$4,\$5::jsonb,fp,\$6::uuid from money_month_fp(\$1,\$3)',
          [
            owner,
            'c:legacy$version',
            m,
            version,
            jsonEncode({'legacy': version}),
            version == 2 ? null : owner,
          ],
        );
      }
      final legacy = await pg.query(
        'select * from money_month_snapshots where month <> \$1 order by month,clinic_key',
        [month],
      );
      expect(legacy.map((r) => r['calc_version']).toList(), [1, 2]);
      final source = await pg.query(
        'select * from sync_rows order by entity,id',
      );
      final result = await pg.send({'action': 'rollback'});
      expect(result.containsKey('error'), false, reason: '$result');
      expect(
        await pg.query('select * from sync_rows order by entity,id'),
        source,
      );
      expect(
        await pg.query(
          'select * from money_month_snapshots order by month,clinic_key',
        ),
        legacy,
        reason: 'delete only derived v3, preserve legacy1/deployed2 unchanged',
      );
      expect(
        await downloads(),
        isEmpty,
        reason: 'v3 rows were removed, not relabelled',
      );
      expect(
        (await downloads(
          months: ['2023-11', '2023-12'],
        )).map((r) => r['clinic_key']).toSet(),
        {'c:legacy1', 'c:legacy2'},
        reason:
            'repository legacy get accepts both historical versions/provenances',
      );
      expect(
        (await compute(
          0,
        )).every((r) => r['calc_version'] == rollbackCalcVersion),
        true,
      );
      await pg.query('reset role');
      expect(
        (await pg.query(
          "select has_function_privilege('authenticated','public.upsert_money_snapshots(text,text,jsonb)','execute') as allowed",
        )).single['allowed'],
        true,
      );
      expect(
        (await build())['rows'],
        [
          {'built': 1},
        ],
        reason: 'restored builder runs the original computation',
      );
      final oldRows = await downloads();
      expect(oldRows.map((r) => r['clinic_key']).toSet(), {'*', 'c:A'});
      expect(
        oldRows.every((r) => r['calc_version'] == rollbackCalcVersion),
        true,
      );
      await pg.query('reset role');
      final upgraded = await pg.send({'action': 'upgrade'});
      expect(upgraded.containsKey('error'), false, reason: '$upgraded');
      await build();
      final current = await downloads();
      expect(current.map((r) => r['clinic_key']).toSet(), {'*', 'c:A'});
      expect(
        current.every((r) => r['calc_version'] == kMoneySnapshotCalcVersion),
        true,
      );
      await identity(owner);
      expect(
        (await pg.send({
          'action': 'query',
          'sql': "select upsert_money_snapshots('x','2024-01','[]')",
        }))['code'],
        '42501',
      );
      await parity(0);
    },
  );
}
