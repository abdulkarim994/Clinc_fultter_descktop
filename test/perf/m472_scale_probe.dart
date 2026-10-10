/// م472 — **مِسبارُ التوسّع: ١٠٠ ألف ← مليون ← عشرة ملايين** (شكلُ العشر سنين).
///
/// ## لماذا أداةٌ جديدة ولا يكفي `y0_baseline`
///
/// `y0_baseline` يقيس 20 ألفاً و100 ألف، ويقيس «شكلَ العشر سنين» **عند 100 ألف
/// فقط**. ودراسةُ التوسّع (`docs/SCALE_PLAN_1M_10M_AR.md`) احتاجت أرقاماً عند
/// **مليونٍ وعشرة ملايين** — وأعطت **إسقاطاً خطّياً** بدل قياس. هذا الملفُّ
/// يُغلق تلك الفجوة: **يقيس فعلاً** عند المقياس المطلوب، بشكل العشر سنين
/// (الصفوفُ موزَّعةٌ على 120 شهراً لا مضغوطةً في أربعة).
///
/// ## ما يقيسه
/// تقسيمٌ ثلاثيٌّ (استعلام · فكُّ JSON · بناء) لأثقلِ خمسِ شاشات، **مضافاً**
/// الشاشتَين اللتين تُعرّفان عنقَ الزجاجة عند المقياس الكبير:
///   • **قائمةُ المرضى** (`buildPatientMap`) — تُبنى من كلِّ الصفوف.
///   • **ضابطُ `getAll(records)`** مقابل **مجموعِ شهرٍ بالفهرس** (ي-1).
///
/// ## التشغيل — يدويٌّ عمداً (لا يدخل حزمة CI)
///
///     # الافتراضيّ: مليون صفّ
///     flutter test --no-pub test/perf/m472_scale_probe.dart
///     # مقياسٌ آخر (عشرة ملايين يحتاج ذاكرةً وقرصاً كبيرين — لا تعمل على CI)
///     SCALE=10000000 REPS=1 flutter test --no-pub test/perf/m472_scale_probe.dart
///
/// ⚠️ **عشرةُ ملايين صفٍّ** ≈ قاعدة 6–13 غ.ب وذروةُ ذاكرةٍ ~16 غ.ب إن حُمّل
/// الكلُّ ⇒ **لا تُشغَّل على مُشغّل CI عاديٍّ (7 غ.ب)**. المليونُ عمومـاً ممكن.
///
/// ⚠️ إن سبق التشغيلَ `analyze` أو `pub get`: أعِد زرعَ sqlcipher (فخُّ المشروع).
library;

import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/appointments/appointments_logic.dart';
import 'package:dental_clinic_flutter/features/appointments/appt_lifecycle.dart';
import 'package:dental_clinic_flutter/features/archive/month_stats.dart';
import 'package:dental_clinic_flutter/features/finance/profits_logic.dart';
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart';
import 'package:dental_clinic_flutter/features/records/home_logic.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'm222_data.dart' hide JMap;

typedef JMap = Map<String, Object?>;

/// المقاييسُ المطلوبة. الافتراضيّ **مليون** (أدنى طلبِ المالك). تُتجاوز بـ:
/// `SCALE=200000,1000000 flutter test …`
final List<int> _scales = () {
  final raw = Platform.environment['SCALE'];
  if (raw == null || raw.trim().isEmpty) return const [1000000];
  return raw
      .split(',')
      .map((s) => int.parse(s.trim()))
      .toList(growable: false);
}();

/// محاولاتٌ لكلِّ رقم — 3 افتراضاً (المقياسُ الكبيرُ يكلّف وقتاً).
final int _reps = () {
  final raw = Platform.environment['REPS'];
  final n = raw == null ? 3 : (int.tryParse(raw.trim()) ?? 3);
  return n < 1 ? 1 : n;
}();

const _ownerUid = 'm472-owner';

class Stat {
  Stat(List<int> samples) : _s = (samples.toList()..sort());
  final List<int> _s;
  int get median => _s[_s.length ~/ 2];
  int get min => _s.first;
  int get max => _s.last;
  Map<String, Object?> toJson() => {
    'ms': (median / 1000).toStringAsFixed(1),
    'min_ms': (min / 1000).toStringAsFixed(1),
    'max_ms': (max / 1000).toStringAsFixed(1),
  };
}

class Split {
  Split(this.screen, this.tables, this.queryUs, this.parseUs, this.buildUs,
      {this.rowsRead = 0, this.note = ''});
  final String screen;
  final List<String> tables;
  final Stat queryUs;
  final Stat parseUs;
  final Stat buildUs;
  final int rowsRead;
  final String note;
  int get totalMedian => queryUs.median + parseUs.median + buildUs.median;
  double pct(int part) => totalMedian == 0 ? 0 : part * 100 / totalMedian;
  Map<String, Object?> toJson() => {
    'screen': screen,
    'tables': tables,
    'rows_read': rowsRead,
    'query': queryUs.toJson(),
    'parse_json': parseUs.toJson(),
    'build_rows': buildUs.toJson(),
    'total_ms': (totalMedian / 1000).toStringAsFixed(1),
    'share_pct': {
      'query': pct(queryUs.median).toStringAsFixed(1),
      'parse_json': pct(parseUs.median).toStringAsFixed(1),
      'build_rows': pct(buildUs.median).toStringAsFixed(1),
    },
    if (note.isNotEmpty) 'note': note,
  };
}

Stat repeat<T>(T Function() prepare, void Function(T) body) {
  final samples = <int>[];
  for (var i = 0; i < _reps; i++) {
    final input = prepare();
    final sw = Stopwatch()..start();
    body(input);
    sw.stop();
    samples.add(sw.elapsedMicroseconds);
  }
  return Stat(samples);
}

/// إدخالٌ بـSQL خام — منقولٌ عن `y0_baseline` (اتحادُ مفاتيح كلِّ الصفوف).
int seedRaw(LocalDb db, String table, List<Map<String, Object?>> rows) {
  if (rows.isEmpty) return 0;
  final info = db.query('PRAGMA table_info($table)');
  final cols = {for (final r in info) '${r['name']}'};
  final union = <String>{};
  for (final r in rows) {
    union.addAll(r.keys);
  }
  final dropped = union.where((k) => !cols.contains(k)).toList();
  if (dropped.isNotEmpty) {
    throw StateError('m472: مفاتيحُ لا أعمدةَ لها في $table: $dropped');
  }
  final keys = union.toList();
  final ph = List.filled(keys.length, '?').join(', ');
  final stmt = db.db.prepare(
      'INSERT OR REPLACE INTO $table (${keys.join(', ')}) VALUES ($ph)');
  db.db.execute('BEGIN');
  try {
    for (final r in rows) {
      stmt.execute([for (final k in keys) r[k]]);
    }
    db.db.execute('COMMIT');
  } catch (e) {
    db.db.execute('ROLLBACK');
    rethrow;
  } finally {
    stmt.close();
  }
  return rows.length;
}

List<JMap> rawRows(LocalDb db, String table) {
  final oc = db.ownerClause();
  return db
      .query('SELECT * FROM $table WHERE _deleted = 0${oc.sql}', oc.params)
      .cast<JMap>();
}

List<JMap> parsedRows(LocalDb db, String table) => [
  for (final r in rawRows(db, table)) parseRowDataInPlace(r).cast<String, Object?>(),
];

void main() {
  final report = <String, Object?>{
    'item': 'م472 — مِسبارُ التوسّع',
    'generated_at': DateTime.now().toIso8601String(),
    'reps_per_number': _reps,
    'shape': 'عشرُ سنين: موزَّعةٌ على 120 شهراً',
    'encrypted': true,
    'scales': <Object?>[],
  };

  final outPath = Platform.environment['SCALE_REPORT'] ??
      p.join(Directory.current.path, 'm472_scale_report.json');

  tearDownAll(() {
    File(outPath).writeAsStringSync(
        const JsonEncoder.withIndent('  ').convert(report));
    stdout.writeln('\n📄 التقريرُ الخام: $outPath');
  });

  for (final scale in _scales) {
    group('م472 — مقياسُ $scale صفّ (شكلُ العشر سنين)', () {
      late Directory tmp;
      late LocalDb db;
      late Repositories repos;
      final splits = <Split>[];
      final scaleOut = <String, Object?>{'scale': scale};
      Map<String, Object?> coreClaim = <String, Object?>{};

      setUpAll(() {
        tmp = Directory.systemTemp.createTempSync('m472_${scale}_');
        db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'),
            encryptionKey: 'a' * 64);
        db.setOwnerUid(_ownerUid);
        repos = Repositories(db);

        final swGen = Stopwatch()..start();
        final gen = M222Generator(total: scale).build();
        swGen.stop();

        final swSeed = Stopwatch()..start();
        var n = 0;
        for (final e in gen.rows.entries) {
          for (final r in e.value) {
            r['owner_uid'] = _ownerUid;
          }
          n += seedRaw(db, e.key, e.value);
        }
        // شكلُ العشر سنين: إعادةُ توزيع تواريخ السجلات والتركيبات على 120 شهراً.
        for (final t in ['records', 'prosthetics']) {
          db.db.execute('''
UPDATE $t SET date = printf('%04d-%02d-%02d',
  2017 + ((rowid % 120) / 12),
  1 + ((rowid % 120) % 12),
  1 + (rowid % 28))
''');
        }
        db.db.execute('ANALYZE');
        swSeed.stop();

        scaleOut['rows_generated'] = n;
        scaleOut['counts'] = gen.truth.counts;
        scaleOut['gen_ms'] = swGen.elapsedMilliseconds;
        scaleOut['seed_ms'] = swSeed.elapsedMilliseconds;
        scaleOut['db_bytes'] =
            File(p.join(tmp.path, 'dental_clinic_offline.db')).lengthSync();
        scaleOut['rss_after_seed_mb'] =
            (ProcessInfo.currentRss / (1024 * 1024)).toStringAsFixed(1);
      });

      tearDownAll(() {
        scaleOut['screens'] = [for (final s in splits) s.toJson()];
        scaleOut['core_claim'] = coreClaim;
        (report['scales'] as List).add(scaleOut);
        db.close();
        tmp.deleteSync(recursive: true);
      });

      void screen(String name, List<String> tabs, void Function(List<List<JMap>>) build,
          {String note = ''}) {
        final q = repeat(() => null, (_) {
          for (final t in tabs) {
            rawRows(db, t);
          }
        });
        final pr = repeat(() => [for (final t in tabs) rawRows(db, t)], (raw) {
          for (final list in raw) {
            for (final r in list) {
              parseRowDataInPlace(r);
            }
          }
        });
        final b = repeat(() => [for (final t in tabs) parsedRows(db, t)], build);
        final rows = [for (final t in tabs) rawRows(db, t).length]
            .reduce((a, c) => a + c);
        splits.add(Split(name, tabs, q, pr, b, rowsRead: rows, note: note));
      }

      test('١ — البذرةُ مطابقةٌ للمقياس', () {
        expect(scaleOut['rows_generated'], scale);
        stdout.writeln('\n── م472 · $scale صف · قاعدةٌ '
            '${((scaleOut['db_bytes']! as int) / 1048576).toStringAsFixed(1)} م.ب '
            '· RSS ${scaleOut['rss_after_seed_mb']} م.ب ──');
      });

      test('٢ — التقسيمُ الثلاثيُّ لأثقل الشاشات', () {
        final month = kM222End.substring(0, 7);

        screen('دفترُ اليوم (فتحُ التطبيق)',
            const ['records', 'prosthetics', 'debts'],
            (ps) => ledgerTotals(todayLedgerRows(ps[0], ps[1], ps[2])),
            note: 'todayLedgerRows + ledgerTotals');

        // 🔴 عنقُ الزجاجة الأولُ عند المقياس الكبير.
        screen('خريطةُ المرضى (buildPatientMap)',
            const ['records', 'prosthetics', 'debts'],
            (ps) => buildPatientMap(ps[0], ps[1], ps[2]),
            note: 'التجميعُ المرجعيُّ لكلِّ مريض — O(كلِّ الصفوف)');

        screen('الأرباحُ الشهرية ($month)',
            const ['records', 'prosthetics', 'debts'],
            (ps) => getMonthlyReport(ps[0], ps[1], ps[2], month, 50),
            note: 'getMonthlyReport');

        screen('الأرشيف (كلُّ الشهور)',
            const ['records', 'prosthetics', 'debts'], (ps) {
          final rb = groupByMonth(ps[0]);
          final pb = groupByMonth(ps[1]);
          const empty = <JMap>[];
          for (final m in monthsOf(ps[0], ps[1])) {
            monthData(m,
                records: rb[m] ?? empty,
                prosthetics: pb[m] ?? empty,
                debts: ps[2]);
          }
        }, note: 'groupByMonth + monthData لكلِّ شهر');

        screen('المواعيد (buildApptMap)',
            const ['appointments', 'records', 'prosthetics', 'debts'], (ps) {
          final map = buildApptMap(
              appointments: ps[0], records: ps[1], prosthetics: ps[2]);
          hasUnassignedClinic(ps[0]);
          final day = map.keys.isEmpty ? <JMap>[] : map[map.keys.first]!;
          for (final r in day) {
            getPatientDebt(ps[3], '${r['name']}', phone: r['phone']);
          }
        }, note: 'أربعةُ مسوحٍ + getPatientDebt لكلِّ صف');

        // الزعمُ الجوهريّ: مجموعُ شهرٍ بالفهرس مقابل مسارِ getAll.
        {
          final from = '$month-01';
          final to = '$month-31';
          const sql = 'SELECT COUNT(*) c, COALESCE(SUM(amount),0) s '
              'FROM records WHERE date BETWEEN ? AND ? AND _deleted = 0';
          final plan = db.query('EXPLAIN QUERY PLAN $sql', [from, to]);
          final indexed = repeat(() => null, (_) {
            db.query(sql, [from, to]);
          });
          final fullPath = repeat(() => null, (_) {
            repos.records.getAll();
          });
          final inMonth = db
              .query('SELECT COUNT(*) c FROM records '
                  'WHERE date BETWEEN ? AND ? AND _deleted = 0', [from, to])
              .first['c'];
          coreClaim = {
            'month': month,
            'rows_in_month': inMonth,
            'plan': [for (final r in plan) '${r['detail']}'],
            'uses_index': plan.any((r) =>
                '${r['detail']}'.toUpperCase().contains('IDX_RECORDS_DATE')),
            'indexed_month_sum': indexed.toJson(),
            'full_getAll_path': fullPath.toJson(),
            'speedup': (fullPath.median / (indexed.median == 0 ? 1 : indexed.median))
                .toStringAsFixed(1),
          };
        }

        final bar = '═' * 78;
        stdout.writeln('\n$bar');
        stdout.writeln('م472 · $scale صف · الوسيطُ من $_reps محاولات (مث)');
        stdout.writeln('─' * 78);
        stdout.writeln('الشاشة'.padRight(34) +
            'استعلام'.padLeft(13) +
            'فكُّ JSON'.padLeft(13) +
            'بناء'.padLeft(13) +
            'المجموع'.padLeft(10));
        stdout.writeln('─' * 78);
        for (final s in splits) {
          String cell(int us) =>
              '${(us / 1000).toStringAsFixed(1)} (${s.pct(us).toStringAsFixed(0)}%)';
          stdout.writeln(s.screen.padRight(34) +
              cell(s.queryUs.median).padLeft(13) +
              cell(s.parseUs.median).padLeft(13) +
              cell(s.buildUs.median).padLeft(13) +
              (s.totalMedian / 1000).toStringAsFixed(1).padLeft(10));
        }
        stdout.writeln(bar);
        stdout.writeln('مجموعُ الشهر بالفهرس: '
            '${(coreClaim['indexed_month_sum']! as Map)['ms']} مث · '
            'مسار getAll: ${(coreClaim['full_getAll_path']! as Map)['ms']} مث · '
            '×${coreClaim['speedup']}');

        expect(splits.length, 5);
        for (final s in splits) {
          expect(s.totalMedian, greaterThan(0),
              reason: 'شاشةٌ بزمنٍ صفر = قياسٌ لم يجرِ: ${s.screen}');
        }
      }, timeout: const Timeout(Duration(minutes: 60)));
    });
  }
}
