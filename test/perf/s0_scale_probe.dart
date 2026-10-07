/// س0 — مسبارُ المليون/المليونين (سجلات). لا يُشغَّل مع الحزمة العادية (ليس *_test).
///
///     S0_RECORDS=1000000 S0_OUT=/tmp/s0_1m.json \
///       flutter test --no-pub test/perf/s0_scale_probe.dart
///
/// يبذر مولّدَ م222 بحجمٍ صغير (200 ألف صف) ثم **يضاعف** السجلات والمرضى
/// بـ`INSERT…SELECT` حتى العددِ المطلوب (ذاكرةٌ ثابتة)، ويوزّع التواريخ على
/// 120 شهراً، ثم يقيس: مجموعَ الشهر بالفهرس، بحثَ المرضى، صفوفَ مريضٍ واحد،
/// فتحَ القاعدة، وأخيراً `getAll` الكاملَ (إن S0_GETALL=1) مع RSS.
library;

import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:dental_clinic_flutter/features/patients/patients_logic.dart'
    show activityPageNames, fuzzyScore;
import 'package:dental_clinic_flutter/features/appointments/appointments_logic.dart'
    show fuzzyMatch;
import 'm222_benchmark.dart' show seedRaw;
import 'm222_data.dart' hide JMap;

const _uid = 's0-owner';
int _rssMb() => ProcessInfo.currentRss ~/ 1048576;

({double ms, double min, double max}) _rep(void Function() f, [int n = 5]) {
  final s = <int>[];
  for (var i = 0; i < n; i++) {
    final sw = Stopwatch()..start();
    f();
    s.add(sw.elapsedMicroseconds);
  }
  s.sort();
  return (ms: s[n ~/ 2] / 1000, min: s.first / 1000, max: s.last / 1000);
}

Map<String, Object?> _j(({double ms, double min, double max}) r) => {
      'ms': r.ms.toStringAsFixed(2),
      'min_ms': r.min.toStringAsFixed(2),
      'max_ms': r.max.toStringAsFixed(2),
    };

void main() {
  final target =
      int.parse(Platform.environment['S0_RECORDS'] ?? '1000000');
  final outPath = Platform.environment['S0_OUT'] ?? 's0_probe.json';
  final doGetAll = Platform.environment['S0_GETALL'] == '1';
  final report = <String, Object?>{'target_records': target};

  test('س0 · مسبار $target سجل', () {
    final tmp = Directory.systemTemp.createTempSync('s0_probe_');
    final dbPath = p.join(tmp.path, 'dental_clinic_offline.db');
    var db = LocalDb.open(dbPath, encryptionKey: 'a' * 64);
    db.setOwnerUid(_uid);
    final sw0 = Stopwatch()..start();
    final gen = M222Generator(total: 200000).build();
    for (final e in gen.rows.entries) {
      for (final r in e.value) {
        r['owner_uid'] = _uid;
      }
      seedRaw(db, e.key, e.value);
    }
    gen.rows.clear();
    report['base_seed_s'] = (sw0.elapsedMilliseconds / 1000).toStringAsFixed(1);

    int cnt(String t) =>
        db.query('SELECT COUNT(*) c FROM $t WHERE _deleted = 0').first['c']
            as int;
    final baseRec = cnt('records');
    final basePat = cnt('patients');
    report['base_records'] = baseRec;
    report['base_patients'] = basePat;

    // مضاعفةٌ: نسخٌ بمعرّفاتٍ جديدة حتى بلوغ الهدف.
    final sw1 = Stopwatch()..start();
    final recCols = db
        .query('PRAGMA table_info(records)')
        .map((r) => '${r['name']}')
        .toList();
    final patCols = db
        .query('PRAGMA table_info(patients)')
        .map((r) => '${r['name']}')
        .toList();
    String sel(List<String> cols, int k, {bool patients = false}) => cols
        .map((c) {
          if (c == 'id') return "'k$k-' || id";
          if (c == 'data') return "json_set(data, '\$.id', 'k$k-' || id)";
          if (patients && c == 'name') return "name || ' $k'";
          return c;
        })
        .join(', ');
    final copies = (target / baseRec).ceil();
    db.db.execute('BEGIN');
    for (var k = 1; k < copies; k++) {
      db.db.execute('INSERT INTO records (${recCols.join(', ')}) '
          'SELECT ${sel(recCols, k)} FROM records WHERE id NOT LIKE \'k%\' '
          'LIMIT ${(target - baseRec - (k - 1) * baseRec).clamp(1, baseRec)}');
      db.db.execute('INSERT INTO patients (${patCols.join(', ')}) '
          'SELECT ${sel(patCols, k, patients: true)} FROM patients '
          "WHERE id NOT LIKE 'k%'");
    }
    db.db.execute('COMMIT');
    // 120 شهراً (2017-01 … 2026-12)
    db.db.execute('''
UPDATE records SET date = printf('%04d-%02d-%02d',
  2017 + ((rowid % 120) / 12), 1 + ((rowid % 120) % 12), 1 + (rowid % 28))''');
    db.db.execute('ANALYZE');
    report['inflate_s'] = (sw1.elapsedMilliseconds / 1000).toStringAsFixed(1);
    final recs = cnt('records');
    final pats = cnt('patients');
    report['records'] = recs;
    report['patients'] = pats;
    for (final t in [
      'debts', 'appointments', 'xrays', 'prosthetics', 'expenses'
    ]) {
      report['rows_$t'] = cnt(t);
    }
    final size = File(dbPath).lengthSync();
    report['db_mb'] = (size / 1048576).toStringAsFixed(0);
    report['rss_after_seed_mb'] = _rssMb();

    // فتحُ القاعدة من جديد
    db.close();
    final swo = Stopwatch()..start();
    db = LocalDb.open(dbPath, encryptionKey: 'a' * 64);
    db.setOwnerUid(_uid);
    db.query('SELECT COUNT(*) c FROM records WHERE date >= ? AND date < ?',
        ['2026-06-01', '2026-07-01']);
    report['open_and_first_query_ms'] = swo.elapsedMilliseconds;

    const month = '2026-06';
    const sql = 'SELECT COUNT(*) c, COALESCE(SUM(amount),0) s FROM records '
        'WHERE date BETWEEN ? AND ? AND _deleted = 0';
    report['month_rows'] =
        db.query(sql, ['$month-01', '$month-31']).first['c'];
    report['month_plan'] = [
      for (final r in db.query('EXPLAIN QUERY PLAN $sql', ['a', 'b']))
        '${r['detail']}'
    ];
    report['q_month_sum'] =
        _j(_rep(() => db.query(sql, ['$month-01', '$month-31'])));
    report['q_month_rows_page50'] = _j(_rep(() => db.query(
        'SELECT * FROM records WHERE date BETWEEN ? AND ? AND _deleted = 0 '
        'ORDER BY date DESC LIMIT 50',
        ['$month-01', '$month-31'])));

    final nameRow = db.query(
        'SELECT patient_name n FROM records WHERE id LIKE ? LIMIT 1',
        ['k1-%']).first;
    final name = '${nameRow['n']}';
    report['q_patient_rows_by_name'] = _j(_rep(() => db.query(
        'SELECT * FROM records WHERE patient_name = ? AND _deleted = 0',
        [name])));
    report['patient_rows_found'] = db.query(
        'SELECT COUNT(*) c FROM records WHERE patient_name = ? AND _deleted = 0',
        [name]).first['c'];
    report['q_patient_search_prefix'] = _j(_rep(() => db.query(
        'SELECT * FROM patients WHERE name >= ? AND name < ? AND _deleted = 0 '
        'LIMIT 50',
        [name.substring(0, 3), '${name.substring(0, 2)}\uFFFF'])));
    report['q_patient_search_contains'] = _j(_rep(() => db.query(
        'SELECT * FROM patients WHERE name LIKE ? AND _deleted = 0 LIMIT 50',
        ['%${name.substring(2, 5)}%'])));
    report['q_debts_open_count'] = _j(_rep(() => db.query(
        "SELECT COUNT(*) c FROM debts WHERE status != 'paid' AND _deleted = 0")));
    // مسارُ أسماء العيادة (أساسُ الترقيم والبحثِ المُرقَّم): صفوفُ الترتيب النحيفة
    final clinic = '${db.query('SELECT clinic c FROM records WHERE clinic IS NOT NULL LIMIT 1').first['c']}';
    final repos0 = Repositories(db);
    late List<({String name, Object? date, Object? activityAt})> order;
    report['clinicOrderRows_ms'] =
        _j(_rep(() => order = repos0.patients.clinicOrderRows(clinic), 3));
    report['clinicOrderRows_n'] = order.length;
    late List<String> names;
    report['activityPageNames_ms'] = _j(_rep(
        () => names = activityPageNames(order, limit: order.length), 3));
    report['distinct_names'] = names.length;
    final sq = names[names.length ~/ 2].substring(0, 3);
    late int hits;
    report['fuzzy_filter_names_ms'] = _j(_rep(() {
      final sc = <(String, int)>[];
      for (final n in names) {
        if (fuzzyMatch(sq, n)) sc.add((n, fuzzyScore(sq, n)));
      }
      hits = sc.length;
    }, 3));
    report['fuzzy_hits'] = hits;
    report['rss_after_queries_mb'] = _rssMb();

    File(outPath).writeAsStringSync(
        const JsonEncoder.withIndent('  ').convert(report));
    stdout.writeln(const JsonEncoder.withIndent('  ').convert(report));

    if (doGetAll) {
      final repos = Repositories(db);
      final before = _rssMb();
      final swg = Stopwatch()..start();
      final pr = repos.patients.getAll();
      report['getAll_patients'] = {
        'rows': pr.length,
        'ms': swg.elapsedMilliseconds,
        'rss_delta_mb': _rssMb() - before
      };
      File(outPath).writeAsStringSync(
          const JsonEncoder.withIndent('  ').convert(report));
      final b2 = _rssMb();
      final swr = Stopwatch()..start();
      final rr = repos.records.getAll();
      report['getAll_records'] = {
        'rows': rr.length,
        'ms': swr.elapsedMilliseconds,
        'rss_delta_mb': _rssMb() - b2,
        'rss_peak_mb': _rssMb()
      };
      File(outPath).writeAsStringSync(
          const JsonEncoder.withIndent('  ').convert(report));
      stdout.writeln(report['getAll_patients']);
      stdout.writeln(report['getAll_records']);
    }
    db.close();
    tmp.deleteSync(recursive: true);
  }, timeout: const Timeout(Duration(minutes: 60)));
}
