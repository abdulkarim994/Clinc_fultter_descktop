/// Scale bench: 100k / 300k / 1M rows, ~4 years (12 chunks x 4 months), 3 clinics,
/// encrypted SQLCipher DB. Measurement-only. Not part of the normal suite.
///
///   SCALE=100000 MODE=seed  flutter test --no-pub test/perf/scale_bench.dart
///   SCALE=100000 MODE=run ONLY=a,b flutter test --no-pub test/perf/scale_bench.dart
///   SCALE=100000 MODE=legacy ONLY=a flutter test ...
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:dental_clinic_flutter/app/providers.dart'
    show reposProvider, appConfigProvider;
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/pull.dart' show mergePage;
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:dental_clinic_flutter/features/appointments/appointments_logic.dart';
import 'package:dental_clinic_flutter/features/appointments/appointments_range.dart';
import 'package:dental_clinic_flutter/features/appointments/appointments_tab.dart'
    show apptFlaggedTablesProvider, apptDebtsForNamesProvider, apptNamesKey;
import 'package:dental_clinic_flutter/features/archive/month_stats.dart'
    show sortByDateNewest;
import 'package:dental_clinic_flutter/features/finance/analyses_filter.dart'
    show monthAnalysesTotals;
import 'package:dental_clinic_flutter/features/finance/money_snapshot_serving.dart';
import 'package:dental_clinic_flutter/features/finance/money_tables.dart';
import 'package:dental_clinic_flutter/features/finance/profits_logic.dart';
import 'package:dental_clinic_flutter/features/finance/scoped_money_reads.dart';
import 'package:dental_clinic_flutter/features/finance/statement_logic.dart';
import 'package:dental_clinic_flutter/features/finance/treasury_logic.dart'
    show TreasurySlice, treasuryTotals;
import 'package:dental_clinic_flutter/features/labs/labs_scoped.dart';
import 'package:dental_clinic_flutter/features/patients/patient_profile_identity.dart'
    show resolvePatientProfileSource;
import 'package:dental_clinic_flutter/features/patients/patient_profile_screen.dart'
    show profileAggTables;
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart'
    show patientForClinic;
import 'package:dental_clinic_flutter/features/patients/patients_tab.dart';
import 'package:dental_clinic_flutter/features/records/home_logic.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'm222_counting_db.dart';
import 'm222_data.dart' hide JMap;
import 'm472_scale_probe.dart' show seedRaw;

typedef JMap = Map<String, Object?>;

final int scale = int.parse(Platform.environment['SCALE'] ?? '100000');
final String mode = Platform.environment['MODE'] ?? 'run';
final String dbDir =
    Platform.environment['DBDIR'] ?? '/tmp/scale_db_$scale';
final String outFile = Platform.environment['OUT'] ??
    '/agent/workspace/build/scale/raw_$scale.jsonl';
final Set<String> only = {
  for (final s in (Platform.environment['ONLY'] ?? '').split(','))
    if (s.trim().isNotEmpty) s.trim()
};
final int repsEnv = int.parse(Platform.environment['REPS'] ?? '3');
const ownerUid = 'scale-owner';
const chunks = 12; // 12 x 4 months = 48 months = 4 years
const rssLimitMb = 2500;
const scenarioLimitSec = 600;

// ───────────────────────── watchdog isolate ─────────────────────────
SendPort? _wd;
Future<void> startWatchdog() async {
  final rp = ReceivePort();
  await Isolate.spawn(_wdMain, [rp.sendPort, outFile]);
  _wd = await rp.first as SendPort;
}

void _wdMain(List<Object?> a) {
  final main = a[0] as SendPort;
  final out = a[1] as String;
  final rp = ReceivePort();
  main.send(rp.sendPort);
  String name = '';
  var start = DateTime.now();
  var active = false;
  rp.listen((m) {
    final l = m as List;
    if (l[0] == 'start') {
      name = l[1] as String;
      start = DateTime.now();
      active = true;
    } else {
      active = false;
    }
  });
  Timer.periodic(const Duration(milliseconds: 250), (_) {
    if (!active) return;
    final rss = ProcessInfo.currentRss / 1048576;
    final el = DateTime.now().difference(start).inSeconds;
    String? why;
    if (rss > rssLimitMb) why = 'RSS ${rss.toStringAsFixed(0)} MB > $rssLimitMb MB';
    if (el > scenarioLimitSec) why = 'wall ${el}s > ${scenarioLimitSec}s';
    if (why != null) {
      File(out).writeAsStringSync(
          '${jsonEncode({
                'scenario': name,
                'scale': scale,
                'status': 'ABORTED',
                'reason': why,
                'rss_mb': rss.round(),
                'elapsed_s': el,
              })}\n',
          mode: FileMode.append,
          flush: true);
      exit(3);
    }
  });
}

// ───────────────────────── date / row shifting ─────────────────────────
final _ymdRe = RegExp(r'^(\d{4})-(\d{2})-(\d{2})');
String shiftYmd(String s, int months) {
  final m = _ymdRe.firstMatch(s);
  if (m == null || months == 0) return s;
  var y = int.parse(m[1]!), mo = int.parse(m[2]!), d = int.parse(m[3]!);
  final t = y * 12 + (mo - 1) - months;
  y = t ~/ 12;
  mo = t % 12 + 1;
  if (d > 28) d = 28;
  return '${y.toString().padLeft(4, '0')}-${mo.toString().padLeft(2, '0')}-${d.toString().padLeft(2, '0')}${s.substring(10)}';
}

final _blobDateRe =
    RegExp(r'"(date|archivedOn|incomeDate)":"(\d{4}-\d{2}-\d{2})"');

void shiftChunk(Map<String, List<JMap>> rows, int c) {
  if (c == 0) return;
  final off = 4 * c;
  final cache = <String, String>{};
  String sh(String s) => cache.putIfAbsent(s, () => shiftYmd(s, off));
  final idFrom = 't222-', idTo = 't222c$c-';
  for (final list in rows.values) {
    for (final r in list) {
      for (final k in r.keys.toList()) {
        final v = r[k];
        if (v is String) {
          var nv = v;
          if (nv.contains(idFrom)) nv = nv.replaceAll(idFrom, idTo);
          if ((k == 'date' || k == 'last_visit') && _ymdRe.hasMatch(nv)) {
            nv = sh(nv);
          }
          if (k == 'data') {
            nv = nv.replaceAllMapped(_blobDateRe,
                (m) => '"${m[1]}":"${sh(m[2]!)}"');
          }
          r[k] = nv;
        }
      }
    }
  }
}

String shiftYm(String ym, int c) => shiftYmd('$ym-01', 4 * c).substring(0, 7);

// ───────────────────────── seeding ─────────────────────────
Future<void> seed() async {
  final dir = Directory(dbDir);
  if (dir.existsSync()) dir.deleteSync(recursive: true);
  dir.createSync(recursive: true);
  final db = LocalDb.open(p.join(dbDir, 'dental_clinic_offline.db'),
      encryptionKey: 'a' * 64);
  db.setOwnerUid(ownerUid);
  final truth = <String, Map<String, double>>{};
  void addT(String ym, String k, num v) {
    final m = truth.putIfAbsent(ym, () => <String, double>{});
    m[k] = (m[k] ?? 0) + v.toDouble();
  }

  final sw = Stopwatch()..start();
  final per = scale ~/ chunks;
  JMap? tmplRec, tmplPat;
  for (var c = 0; c < chunks; c++) {
    final n = c == chunks - 1 ? scale - per * (chunks - 1) : per;
    final g = M222Generator(total: n, seed: 222 + c).build();
    for (final ym in g.truth.months.keys) {
      final t = g.truth.months[ym]!;
      final nym = shiftYm(ym, c);
      addT(nym, 'recCash', t.recCash);
      addT(nym, 'recXfer', t.recXfer);
      addT(nym, 'analyses', t.analyses);
      addT(nym, 'prosRevenue', t.prosRevenue);
      addT(nym, 'prosLab', t.prosLab);
      addT(nym, 'expTotal', t.expTotal);
      addT(nym, 'expCash', t.expCash);
      addT(nym, 'debtOpenRemaining', t.debtOpenRemaining);
      addT(nym, 'debtOpenCount', t.debtOpenCount);
    }
    if (c == 0) {
      tmplPat = Map<String, Object?>.from(g.rows['patients']!.first);
      tmplRec = Map<String, Object?>.from(g.rows['records']!.firstWhere((r) {
        final d = '${r['data']}';
        return r['payment'] == 'كاش' &&
            r['isDebt'] == 0 &&
            r['isPros'] == 0 &&
            r['isDebtPayment'] == 0 &&
            !d.contains('isAnalysis') &&
            !d.contains('isBreak') &&
            !d.contains('debtId');
      }));
    }
    shiftChunk(g.rows, c);
    for (final e in g.rows.entries) {
      for (final r in e.value) {
        r['owner_uid'] = ownerUid;
      }
      seedRaw(db, e.key, e.value);
    }
    stdout.writeln('seeded chunk $c/$chunks n=$n  '
        '${sw.elapsed.inSeconds}s rss=${(ProcessInfo.currentRss / 1048576).round()}MB');
  }
  // injected long-history patient: 10 plain cash visits (100.00) per month x 48
  const heavy = 'مريض السجل الطويل';
  final pat = Map<String, Object?>.from(tmplPat!)
    ..['id'] = heavy
    ..['patient_id'] = heavy
    ..['name'] = heavy
    ..['clinic_id'] = '55'
    ..['owner_uid'] = ownerUid
    ..['last_visit'] = '2026-08-20'
    ..['data'] = jsonEncode({'test_run_id': 'm222', 'clinic': '55'});
  seedRaw(db, 'patients', [pat]);
  final hr = <JMap>[];
  var hid = 0;
  for (var mth = 0; mth < 48; mth++) {
    final ym = shiftYmd('2026-08-01', mth).substring(0, 7);
    for (var k = 0; k < 10; k++) {
      final r = Map<String, Object?>.from(tmplRec!);
      final data = jsonDecode('${r['data']}') as Map;
      data['name'] = heavy;
      data['clinic'] = '55';
      r['id'] = 't222h-rec-${hid++}';
      r['patient_name'] = heavy;
      r['patient_id'] = heavy;
      r['clinic'] = '55';
      r['clinic_id'] = '55';
      r['amount'] = 100.0;
      r['date'] = '$ym-${(k + 1).toString().padLeft(2, '0')}';
      r['data'] = jsonEncode(data);
      r['owner_uid'] = ownerUid;
      hr.add(r);
      addT(ym, 'recCash', 100.0);
    }
  }
  seedRaw(db, 'records', hr);
  db.db.execute('ANALYZE');
  final counts = <String, int>{};
  for (final t in [
    'patients', 'records', 'prosthetics', 'debts', 'appointments',
    'expenses', 'queue_patients'
  ]) {
    counts[t] = db.query('SELECT COUNT(*) c FROM $t').first['c'] as int;
  }
  File(p.join(dbDir, 'truth.json')).writeAsStringSync(jsonEncode({
    'truth': truth,
    'counts': counts,
    'heavy_patient': heavy,
    'seed_s': sw.elapsed.inSeconds,
  }));
  db.close();
  final bytes = File(p.join(dbDir, 'dental_clinic_offline.db')).lengthSync();
  File(outFile).writeAsStringSync(
      '${jsonEncode({
            'scenario': '_seed',
            'scale': scale,
            'counts': counts,
            'total_rows': counts.values.fold<int>(0, (a, b) => a + b),
            'db_bytes': bytes,
            'seed_s': sw.elapsed.inSeconds,
            'peak_rss_mb': (ProcessInfo.maxRss / 1048576).round(),
            'months': truth.length,
          })}\n',
      mode: FileMode.append);
}

// ───────────────────────── measuring ─────────────────────────
late LocalDb realDb;
late CountingDb cdb;
late Repositories repos;
late Map<String, Map<String, double>> truthMap;

ProviderContainer mk([Map<String, Object?>? cfg]) => ProviderContainer(
      overrides: [
        reposProvider.overrideWithValue(repos),
        if (cfg != null) appConfigProvider.overrideWithValue(cfg),
      ],
    );

final legacyCfg = <String, Object?>{
  'scopedMonthReads': false,
  'scopedDebtReads': false,
  'scopedDayReads': false,
  'patientsPage': false,
};

Future<void> record(
  String name,
  String section,
  Object? Function() body, {
  int? reps,
  String note = '',
  void Function()? prepare,
}) async {
  if (only.isNotEmpty && !only.contains(name)) return;
  _wd?.send(['start', name]);
  final times = <int>[];
  int q = 0, rr = 0, w = 0;
  Object? info;
  final nRep = reps ?? repsEnv;
  String status = 'ok';
  String? err;
  try {
    for (var i = 0; i < nRep; i++) {
      prepare?.call();
      cdb.reset();
      final sw = Stopwatch()..start();
      final o = body();
      sw.stop();
      times.add(sw.elapsedMicroseconds);
      if (i == 0) {
        q = cdb.queries;
        rr = cdb.rowsRead;
        w = cdb.writes;
        info = o;
      }
      if (sw.elapsed.inSeconds > 40) break; // too slow to repeat
    }
  } catch (e, st) {
    status = 'ERROR';
    err = '$e\n${st.toString().split('\n').take(4).join('\n')}';
  }
  _wd?.send(['stop']);
  final s = times.toList()..sort();
  final rec = {
    'scenario': name,
    'section': section,
    'scale': scale,
    'status': status,
    'error': ?err,
    'reps': times.length,
    if (s.isNotEmpty) ...{
      'ms_median': s[s.length ~/ 2] / 1000,
      'ms_min': s.first / 1000,
      'ms_max': s.last / 1000,
      'ms_first': times.first / 1000,
    },
    'queries': q,
    'rows_read': rr,
    'writes': w,
    'rss_mb': (ProcessInfo.currentRss / 1048576).round(),
    'max_rss_mb': (ProcessInfo.maxRss / 1048576).round(),
    'info': ?info,
    if (note.isNotEmpty) 'note': note,
  };
  File(outFile).writeAsStringSync('${jsonEncode(rec)}\n', mode: FileMode.append);
  stdout.writeln('[$scale] $name: ${s.isEmpty ? status : '${(s[s.length ~/ 2] / 1000).toStringAsFixed(1)} ms'} q=$q rows=$rr rss=${rec['rss_mb']}MB');
}

bool near(num a, num b) => (a - b).abs() <= 0.05;

Future<void> runAll() async {
  await startWatchdog();
  final t = jsonDecode(File(p.join(dbDir, 'truth.json')).readAsStringSync())
      as Map<String, dynamic>;
  truthMap = {
    for (final e in (t['truth'] as Map).entries)
      e.key as String: {
        for (final f in (e.value as Map).entries)
          f.key as String: (f.value as num).toDouble()
      }
  };
  final heavy = t['heavy_patient'] as String;
  realDb = LocalDb.open(p.join(dbDir, 'dental_clinic_offline.db'),
      encryptionKey: 'a' * 64);
  realDb.setOwnerUid(ownerUid);
  cdb = CountingDb(realDb);
  repos = Repositories(cdb);

  const clinic = '55';
  const month = '2026-07'; // recent, populated month (chunk 0)
  const oldMonth = '2023-09';
  const year = '2026';
  final months = truthMap.keys.toList()..sort();

  // ── 0. financial truth ──
  if (only.isEmpty || only.contains('truth_check')) {
    _wd?.send(['start', 'truth_check']);
    final diffs = <String>[];
    var checked = 0;
    final sums = <String, double>{};
    final scopedReports = <String, MonthlyReport>{};
    for (final ym in months) {
      final tr = truthMap[ym]!;
      final rt = repos.records.getMonthlyTotals(ym);
      final cash = rt?.cash ?? 0, xfer = rt?.xfer ?? 0;
      if (!near(cash, tr['recCash'] ?? 0)) {
        diffs.add('$ym records.cash app=$cash truth=${tr['recCash']}');
      }
      if (!near(xfer, tr['recXfer'] ?? 0)) {
        diffs.add('$ym records.xfer app=$xfer truth=${tr['recXfer']}');
      }
      final pr = repos.prosthetics.getMonthlyTotals(ym);
      if (!near(pr?.revenue ?? 0, tr['prosRevenue'] ?? 0)) {
        diffs.add('$ym pros.revenue app=${pr?.revenue} truth=${tr['prosRevenue']}');
      }
      if (!near(pr?.labCost ?? 0, tr['prosLab'] ?? 0)) {
        diffs.add('$ym pros.lab app=${pr?.labCost} truth=${tr['prosLab']}');
      }
      final ex = repos.expenses.monthExpenseTotals(ym);
      if (!near(ex.total, tr['expTotal'] ?? 0)) {
        diffs.add('$ym exp.total app=${ex.total} truth=${tr['expTotal']}');
      }
      if (!near(ex.cash, tr['expCash'] ?? 0)) {
        diffs.add('$ym exp.cash app=${ex.cash} truth=${tr['expCash']}');
      }
      final dt = repos.debts.getMonthlyTotals(ym);
      if (!near(dt?.remaining ?? 0, tr['debtOpenRemaining'] ?? 0)) {
        diffs.add('$ym debt.remaining app=${dt?.remaining} truth=${tr['debtOpenRemaining']}');
      }
      // Dart report through the real scoped providers (the screen path)
      final c = mk();
      final tb = c.read(monthMoneyTablesProvider(ym));
      final rep = getMonthlyReport(tb.records, tb.prosthetics, tb.debts, ym, 50);
      c.dispose();
      if (!near(rep.recCash, tr['recCash'] ?? 0)) {
        diffs.add('$ym REPORT recCash app=${rep.recCash} truth=${tr['recCash']}');
      }
      if (!near(rep.recXfer, tr['recXfer'] ?? 0)) {
        diffs.add('$ym REPORT recXfer app=${rep.recXfer} truth=${tr['recXfer']}');
      }
      // NOTE: MonthlyReport.prosRevenue is CASH-BASIS by owner decision (m112,
      // profits_logic.dart ~line 120) while the generator truth is accrual
      // (sum of pros totals) - not comparable, so it is NOT checked here.
      scopedReports[ym] = rep;
      for (final k in ['recCash', 'recXfer', 'prosRevenue', 'expTotal']) {
        sums[k] = (sums[k] ?? 0) + (tr[k] ?? 0);
      }
      checked++;
    }
    // scoped-vs-full equivalence of the Dart report (cash-basis pros revenue etc.)
    var fullEq = 'skipped (scale > 300k: full tables would exceed memory budget)';
    var fullEqDiffs = 0;
    if (scale <= 300000) {
      final fr = repos.records.getAll().cast<JMap>();
      final fp = repos.prosthetics.getAll().cast<JMap>();
      final fd = repos.debts.getAll().cast<JMap>();
      for (final ym in months) {
        final a = getMonthlyReport(fr, fp, fd, ym, 50);
        final b = scopedReports[ym]!;
        if (!near(a.recCash, b.recCash) || !near(a.recXfer, b.recXfer) ||
            !near(a.prosRevenue, b.prosRevenue) || !near(a.grandTotal, b.grandTotal) ||
            !near(a.prosLabCost, b.prosLabCost) || !near(a.doctorTotal, b.doctorTotal)) {
          fullEqDiffs++;
          diffs.add('$ym scoped-vs-full report differ: pros ${b.prosRevenue} vs ${a.prosRevenue}');
        }
      }
      fullEq = fullEqDiffs == 0 ? 'scoped == full for all ${months.length} months' : '$fullEqDiffs months differ';
    }
    _wd?.send(['stop']);
    File(outFile).writeAsStringSync(
        '${jsonEncode({
              'scenario': 'truth_check',
              'scoped_vs_full_report': fullEq,
              'scale': scale,
              'months_checked': checked,
              'checks_per_month': 10,
              'mismatches': diffs.length,
              'mismatch_samples': diffs.take(20).toList(),
              'truth_sums': sums,
              'status': diffs.isEmpty ? 'MATCH' : 'MISMATCH',
            })}\n',
        mode: FileMode.append);
    stdout.writeln('[$scale] truth_check: ${diffs.isEmpty ? 'MATCH' : 'MISMATCH ${diffs.length}'} over $checked months');
  }

  // ── discover real names for patients paths ──
  String typical = '', typicalPrefix = '';
  {
    final names = repos.patients.clinicOrderedNames(clinic);
    typical = names.length > 10 ? names[names.length ~/ 2] : (names.isEmpty ? '' : names.first);
    typicalPrefix = typical.length >= 7 ? typical.substring(0, 7) : typical;
  }

  // ═══ 1. Patients ═══
  await record('patients_names_order', 'patients', () {
    return repos.patients.clinicOrderedNames(clinic).length;
  }, note: 'clinicOrderedNames(clinic) – SQL ordered names for ONE clinic (cold)');

  await record('patients_list_first_page', 'patients', () {
    final c = mk();
    final r = c.read(clinicPageRowsProvider(
        (clinic: clinic, offset: 0, limit: kClinicPageSize)));
    c.dispose();
    return {'rows': r.rows.length, 'totalNames': r.totalNames};
  }, note: 'real path: clinicPageRowsProvider (names SQL + getByBlobNames x3 + buildPatientMap), cold container');

  await record('patients_clinic_cards', 'patients', () {
    final c = mk();
    final r = c.read(clinicCardsProvider(
        clinicCardsKeyOf(month, ['55', 'تتنت', 'ع6'], const [])));
    c.dispose();
    return {'cards': r.length};
  }, note: 'clinic landing cards for one month (clinicCardTables + clinicCards)');

  await record('patients_search_keystrokes', 'patients', () {
    final c = mk();
    final per = <double>[];
    var n = 0;
    for (var i = 1; i <= typicalPrefix.length; i++) {
      final sw = Stopwatch()..start();
      n = c
          .read(clinicQueryTopRowsProvider((
            clinic: clinic,
            query: typicalPrefix.substring(0, i),
            debtOnly: false,
            showArchived: false,
          )))
          .length;
      per.add(sw.elapsedMicroseconds / 1000);
    }
    c.dispose();
    return {
      'query': typicalPrefix,
      'per_key_ms': per,
      'last_hits': n,
      'first_key_ms': per.first,
      'warm_median_ms': (per.skip(1).toList()..sort())[(per.length - 1) ~/ 2],
    };
  }, note: 'clinicQueryRowsProvider per keystroke; first key includes cold names+norm cache, later keys warm');

  Object? profile(String name) {
    final src = resolvePatientProfileSource(repos, name: name);
    final id = src.patientId ?? name;
    final row = repos.patients.getById(id);
    final tb = profileAggTables(repos, name);
    final agg = patientForClinic(name, clinic,
        records: tb.records, prosthetics: tb.prosthetics, debts: tb.debts);
    return {
      'resolved': row != null,
      'records': tb.records.length,
      'pros': tb.prosthetics.length,
      'debts': tb.debts.length,
      'agg': agg != null,
    };
  }

  await record('patient_profile_typical', 'patients', () => profile(typical),
      note: 'open_patient_profile path: resolve + getById + profileAggTables + patientForClinic');
  await record('patient_profile_long_history', 'patients', () => profile(heavy),
      note: 'injected patient with 480 visits over 48 months');

  // ═══ 2. Profits ═══
  await record('profits_month', 'profits', () {
    final c = mk();
    final tb = c.read(monthMoneyTablesProvider(month));
    final r = getMonthlyReport(tb.records, tb.prosthetics, tb.debts, month, 50);
    c.dispose();
    return {'recs': tb.records.length, 'pros': tb.prosthetics.length, 'debts': tb.debts.length, 'recTotal': r.recTotal};
  }, note: 'monthMoneyTablesProvider (scoped default) + getMonthlyReport');

  await record('profits_month_old', 'profits', () {
    final c = mk();
    final tb = c.read(monthMoneyTablesProvider(oldMonth));
    final r = getMonthlyReport(tb.records, tb.prosthetics, tb.debts, oldMonth, 50);
    c.dispose();
    return {'recs': tb.records.length, 'recTotal': r.recTotal};
  }, note: 'same, month 3 years back');

  await record('profits_year', 'profits', () {
    final c = mk();
    final prev = '${int.parse(year) - 1}';
    final range = yearsRange([prev, year]);
    final tb = c.read(rangeMoneyTablesProvider(range));
    final yr = yearReport(year,
        records: tb.records,
        prosthetics: tb.prosthetics,
        debts: tb.debts,
        doctorPct: 50,
        expensesOf: (m) => repos.expenses.monthExpenseTotals(m).total,
        sourceFrom: range.from,
        sourceToExcl: range.toExcl);
    final yrs = c.read(profitYearsProvider);
    c.dispose();
    return {'recs': tb.records.length, 'pros': tb.prosthetics.length, 'debts': tb.debts.length, 'revenue': yr.revenue, 'years': yrs};
  }, reps: 2, note: 'yearly view: rangeMoneyTablesProvider(2 years: selected+previous) + yearReport (12x getMonthlyReport + 12 expense queries)');

  // F2 — السنوية من اللقطات. DRAIN=1 ⇒ يبني الطابورَ كلَّه (التشغيلُ الأول)،
  // وإلا يخدم فقط (التشغيلُ الثاني). SHADOW=1 يُبقي المطابقةَ الظلية.
  await record('profits_year_snap', 'profits', () {
    final shadow = Platform.environment['SHADOW'] == '1';
    final c = ProviderContainer(overrides: [
      reposProvider.overrideWithValue(repos),
      moneyShadowRateProvider.overrideWithValue(shadow ? 1.0 : 0.0),
    ]);
    final prev = '${int.parse(year) - 1}';
    final cur = c.read(yearProfitsProvider((year: year, pct: 50)));
    final pv = c.read(yearProfitsProvider((year: prev, pct: 50)));
    var built = 0;
    if (Platform.environment['DRAIN'] == '1') {
      final q = c.read(snapshotBuildQueueProvider);
      while (q.pending > 0) {
        built += q.drain(2);
      }
    }
    final out = {
      'revenue': cur?.report.revenue,
      'prevRevenue': pv?.report.revenue,
      'snapMonths': cur?.snapshotMonths,
      'liveMonths': cur?.liveMonths,
      'built': built,
    };
    c.dispose();
    return out;
  }, reps: 1, note: 'F2 yearly view served from snapshots (selected + previous year)');

  // ═══ 3. Treasury ═══
  await record('treasury_month', 'treasury', () {
    final c = mk();
    final tb = c.read(monthMoneyTablesProvider(month));
    final s = TreasurySlice(month,
        records: tb.records, prosthetics: tb.prosthetics, debts: tb.debts);
    final tot = treasuryTotals(s);
    monthAnalysesTotals(tb.records, month: month);
    final ex = repos.expenses.monthExpenseTotals(month);
    final links = prosCaseLinkTables(repos, tb, scopedMonth: true, scopedDebts: true);
    c.dispose();
    return {'recs': tb.records.length, 'links_debts': links.debts.length, 'exp': ex.total, 'tot': '$tot'.length};
  }, note: 'monthMoneyTablesProvider + TreasurySlice + treasuryTotals + analyses + expenses + prosCaseLinkTables');

  // ═══ 4. Statement ═══
  Object? statement(String from, String to, String q) {
    final c = mk();
    final src = c.read(statementTablesFilteredProvider((from: from, to: to, name: q.trim(), clinics: '')));
    final groups = financialStatement(src.records, src.prosthetics, src.debts,
        from: from, to: to, nameQuery: q);
    final tot = statementTotals(groups);
    c.dispose();
    return {
      'src_records': src.records.length,
      'src_pros': src.prosthetics.length,
      'src_debts': src.debts.length,
      'groups': groups.length,
      'grand': '${tot.grand}',
    };
  }

  await record('statement_patient_1y', 'statement', () => statement('2026-01-01', '2026-12-31', heavy),
      note: 'statementTablesProvider(1 year) + financialStatement(nameQuery=patient)');
  await record('statement_patient_full_history', 'statement', () => statement('2000-01-01', '2099-12-31', heavy),
      reps: 2, note: 'whole history range, nameQuery filters in Dart AFTER reading all rows of range');

  // ═══ 5. Appointments ═══
  await record('appts_phone_list', 'appointments', () {
    final c = mk();
    final appts = c.read(apptPhoneRangeRowsProvider('2026-07-12'));
    final flagged = c.read(apptFlaggedTablesProvider);
    final map = buildApptMap(
        appointments: appts, records: flagged.records, prosthetics: flagged.prosthetics);
    final day = map['2026-07-15'] ?? <JMap>[];
    final up = c.read(apptUpcomingRowsProvider);
    final upMap = buildApptMap(
        appointments: up, records: flagged.records, prosthetics: flagged.prosthetics);
    final debts = c.read(apptDebtsForNamesProvider(
        apptNamesKey([for (final a in day) '${a['name'] ?? ''}'])));
    c.dispose();
    return {'appts': appts.length, 'flagged_recs': flagged.records.length, 'flagged_pros': flagged.prosthetics.length, 'day_rows': day.length, 'upcoming': up.length, 'upMap': upMap.length, 'debts_for_day': debts.length};
  }, note: 'appointments_tab build: phone range + apptFlaggedTables (json_extract appointment IS NOT NULL) + upcoming + debts for day names');

  await record('appts_desktop_week', 'appointments', () {
    final c = mk();
    final wk = repos.appointments.getByDateRange('2026-07-12', '2026-07-18');
    final flagged = c.read(apptFlaggedTablesProvider);
    final map = buildApptMap(
        appointments: wk.cast<JMap>(), records: flagged.records, prosthetics: flagged.prosthetics);
    c.dispose();
    return {'week_appts': wk.length, 'flagged_recs': flagged.records.length, 'days': map.length};
  }, note: 'appointments_week_view: getByDateRange(week) + apptFlaggedTablesProvider + buildApptMap');

  // ═══ 6. Debts / Labs / Expenses / Home ═══
  await record('debts_list', 'debts', () {
    final c = mk();
    final d = c.read(debtsOnlyProvider);
    sortByDateNewest(d);
    c.dispose();
    return {'debts': d.length};
  }, reps: 2, note: 'debtsOnlyProvider = debts.getAll() (full table) + sortByDateNewest (phone & desktop debts tabs)');

  await record('debts_open_superset', 'debts', () {
    final d = openDebtsSuperset(repos);
    return {'open_debts': d.length};
  }, note: 'openDebtsSuperset (scoped open debts via idx_debts_status) – for reference');

  final labs = ['مختبر النور', 'مختبر الأمل', 'مختبر دنتال'];
  await record('labs_desktop', 'labs', () {
    final c = mk();
    final data = c.read(labsDeskDataProvider((labsJson: jsonEncode(labs), period: month)));
    final views = labsDeskViews(labs, data, period: month);
    c.dispose();
    return {'period_pros': data.period.prosthetics.length, 'open_pros': data.open.prosthetics.length, 'period_debts': data.period.debts.length, 'open_debts': data.open.debts.length, 'views': views.length};
  }, note: 'labsDeskDataProvider(period=month) + labsDeskViews');

  await record('labs_phone', 'labs', () {
    final c = mk();
    final pp = c.read(labsPeriodProsProvider(month));
    final yrs = c.read(labsYearsProvider);
    c.dispose();
    return {'period_pros': pp.length, 'years': yrs};
  }, note: 'labs_tab: labsPeriodProsProvider + labsYearsProvider');

  await record('expenses_month_total', 'expenses', () {
    final r = repos.expenses.monthExpenseTotals(month);
    return {'total': r.total};
  });

  await record('home_today_ledger', 'home', () {
    final c = mk();
    final dt = c.read(dayTablesForProvider('2026-07-15'));
    final rows = todayLedgerRows(dt.records, dt.prosthetics, dt.debts);
    final tot = ledgerTotals(rows);
    c.dispose();
    return {'recs': dt.records.length, 'pros': dt.prosthetics.length, 'debts': dt.debts.length, 'ledger_rows': rows.length, 'tot': '$tot'.length};
  }, note: 'dayTablesForProvider(busy day) + todayLedgerRows + ledgerTotals (scoped day reads)');

  // ═══ legacy (full getAll) paths, run in separate processes ═══
  await record('legacy_records_getAll', 'legacy', () {
    return repos.records.getAll().length;
  }, reps: 2, note: 'BaseRepository.getAll() on records (known ~1.36 s @100k claim)');

  await record('legacy_patient_map', 'legacy', () {
    final c = mk();
    final m = c.read(patientMapProvider);
    c.dispose();
    return {'patients': m.length};
  }, reps: 1, note: 'patientMapProvider: getAll x3 + buildPatientMap + dropOrphanPatientGroups');

  await record('legacy_profits_month_full', 'legacy', () {
    final c = mk(legacyCfg);
    final tb = c.read(monthMoneyTablesProvider(month));
    final r = getMonthlyReport(tb.records, tb.prosthetics, tb.debts, month, 50);
    c.dispose();
    return {'recs': tb.records.length, 'recTotal': r.recTotal};
  }, reps: 1, note: 'scopedMonthReads=false: moneyTablesProvider = getAll x3 + getMonthlyReport');

  await record('legacy_home_ledger_full', 'legacy', () {
    final c = mk(legacyCfg);
    final tb = c.read(moneyTablesProvider);
    final rows = todayLedgerRows(tb.records, tb.prosthetics, tb.debts);
    c.dispose();
    return {'ledger_rows': rows.length};
  }, reps: 1, note: 'scopedDayReads=false path: getAll x3 + todayLedgerRows');

  // ═══ 7. Sync merge (mutates DB: keep last) ═══
  await record('sync_merge_1000_insert', 'sync', () {
    final gen = M222Generator(total: 2500, seed: 7000 + _mergeRun).build();
    final tag = 'mg${_mergeRun}x${DateTime.now().microsecondsSinceEpoch}';
    shiftChunk(gen.rows, 0);
    final pulls = <PullRow>[];
    var seq = 1;
    for (final tbl in ['patients', 'records', 'prosthetics', 'debts', 'appointments', 'expenses']) {
      final take = tbl == 'records' ? 520 : tbl == 'patients' ? 75 : tbl == 'appointments' ? 160 : tbl == 'debts' ? 80 : tbl == 'prosthetics' ? 70 : 95;
      for (final r in gen.rows[tbl]!.take(take)) {
        final id = '${r['id']}'.replaceAll('t222-', 't222$tag-');
        final payload = <String, Object?>{};
        for (final e in r.entries) {
          final k = e.key;
          if (k.startsWith('_') || k == 'data' || k == 'owner_uid' || k == 'server_seq') continue;
          payload[k] = e.value;
        }
        final blob = r['data'];
        if (blob is String && blob.isNotEmpty) {
          payload.addAll((jsonDecode(blob.replaceAll('t222-', 't222$tag-')) as Map).cast<String, Object?>());
        }
        payload['id'] = id;
        if (payload['debtId'] is String) payload['debtId'] = '${payload['debtId']}'.replaceAll('t222-', 't222$tag-');
        if (tbl == 'patients') { payload['id'] = '$id-$tag'; payload['name'] = '${payload['name']}-$tag'; payload['patient_id'] = payload['id']; }
        pulls.add(PullRow(
            entity: tbl,
            id: '${payload['id']}',
            payload: payload,
            clinicId: r['clinic_id'],
            hlc: '${DateTime.now().millisecondsSinceEpoch + seq}:0:srvbench',
            deleted: false,
            origin: 'srvbench',
            serverSeq: 5000000 + _mergeRun * 10000 + seq,
            txid: 5000000 + _mergeRun * 10000 + seq));
        seq++;
      }
    }
    _mergeRun++;
    _lastPulls = pulls;
    final ctx = SyncContext(db: cdb, repos: repos, transport: FakeSyncServer());
    final before = realDb.query('SELECT COUNT(*) c FROM records').first['c'];
    cdb.reset();
    final sw = Stopwatch()..start();
    final merged = mergePage(ctx, pulls);
    sw.stop();
    final after = realDb.query('SELECT COUNT(*) c FROM records').first['c'];
    return {'pulls': pulls.length, 'merged': merged, 'records_before': before, 'records_after': after, 'merge_only_ms': sw.elapsedMicroseconds / 1000};
  }, reps: 3, note: 'mergePage(1000 NEW rows, mixed tables) into DB already holding N rows (body time includes row-build; info.merge_only_ms is merge only)');

  await record('sync_merge_1000_update', 'sync', () {
    final now = DateTime.now().millisecondsSinceEpoch;
    final pulls = [
      for (var i = 0; i < _lastPulls.length; i++)
        PullRow(
            entity: _lastPulls[i].entity,
            id: _lastPulls[i].id,
            payload: _lastPulls[i].payload,
            clinicId: _lastPulls[i].clinicId,
            hlc: '${now + 100000 + i + _mergeRun * 1000}:0:srvbench',
            deleted: false,
            origin: 'srvbench',
            serverSeq: 9000000 + i,
            txid: 9000000 + i)
    ];
    final ctx = SyncContext(db: cdb, repos: repos, transport: FakeSyncServer());
    cdb.reset();
    final sw = Stopwatch()..start();
    final merged = mergePage(ctx, pulls);
    sw.stop();
    _mergeRun++;
    return {'pulls': pulls.length, 'merged': merged, 'merge_only_ms': sw.elapsedMicroseconds / 1000};
  }, reps: 1, note: 'mergePage re-merging the same 1000 rows with newer HLC (update path)');

  realDb.close();
}

int _mergeRun = 0;
List<PullRow> _lastPulls = [];

void main() {
  test('scale bench $mode $scale', () async {
    if (mode == 'seed') {
      await seed();
    } else {
      await runAll();
    }
  }, timeout: const Timeout(Duration(minutes: 120)));
}
