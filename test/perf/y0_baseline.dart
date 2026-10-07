/// ي-0 — قياسُ الأساس للحزمة ي («لا ينمو مع الزمن»).
///
/// **ما يفعله هذا الملفُّ ولا يفعله م222**: م222 يقيس **زمناً كلياً** لكلِّ
/// سيناريو (ومعه عددُ الاستعلامات والصفوفِ المقروءة) وسقفُه **20 ألف صف**.
/// و§21 يطلب لكلِّ شاشةٍ ثقيلةٍ **ثلاثةَ أرقامٍ منفصلة** وعلى **مقياسين**
/// (20 ألفاً و100 ألف):
///
///   ١) زمنُ الاستعلام   — `db.query(...)` وحدَه **بلا فكِّ JSON**
///   ٢) زمنُ فكِّ JSON    — `parseRowDataInPlace` على **نفس** الصفوف
///   ٣) زمنُ بناء الصفوف — دوالُّ المنطق (`todayLedgerRows` · `buildPatientMap` …)
///
/// 🔴 **الحكمُ المترتّب**: إن أثبت القياسُ أنّ فكَّ JSON **ليس** هو الثقل
/// ⇒ **يُسقَط البند ي-2 ولا يُنفَّذ**. بندان في الحزمة د سقطا هكذا بالضبط.
///
/// ## لماذا `LocalDb.query` هو القياسُ الصحيح للاستعلام
///
/// `query` = `db.select` + نسخةُ خريطةٍ واحدةٍ لكلِّ صف، **بلا** أيِّ
/// `jsonDecode`. وفكُّ JSON يقع كلُّه في `parseRowDataInPlace` التي
/// يستدعيها `getAll` بعدها. فالفصلُ بينهما فصلٌ حقيقيٌّ لا تقديريّ.
///
/// ## لماذا صفوفٌ طازجةٌ لكلِّ تكرار
///
/// `parseRowDataInPlace` **تعدّل في مكانها** (تُدمج الحمولةَ فوق الأعمدة
/// وتحذف `_deleted`). فقياسُها مرتين على نفس القائمة يقيس الثانيةَ على
/// صفوفٍ **مفكوكةٍ سلفاً** — رقمٌ كاذبٌ أصغرُ من الحقيقة. فكلُّ تكرارٍ
/// يأخذ صفوفاً طازجةً **خارجَ الساعة**.
///
/// ## الوسيط لا المتوسط
///
/// أوّلُ تكرارٍ يدفع تسخينَ مخبأ صفحات SQLCipher، والحاويةُ مشتركة. فكلُّ
/// رقمٍ **وسيطُ خمسِ محاولات** ومعه الأصغرُ والأكبرُ ليُرى التشتّت.
///
///     flutter test --no-pub test/perf/y0_baseline.dart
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

/// المقياسان اللذان يطلبهما §21 بالنصّ.
///
/// ويمكن تجاوزُهما بـ`Y0_SCALES=2000,5000` — لتجربةِ سلامةِ الهيكل بسرعةٍ
/// قبل تشغيلِ المقياس الكامل (توليدُ 100 ألفِ صفٍّ وحدَه دقائق).
/// **والأرقامُ المنشورةُ تكون من التشغيل بلا تجاوز.**
final List<int> _scales = () {
  final raw = Platform.environment['Y0_SCALES'];
  if (raw == null || raw.trim().isEmpty) return const [20000, 100000];
  return raw
      .split(',')
      .map((s) => int.parse(s.trim()))
      .toList(growable: false);
}();
const _ownerUid = 'y0-owner';

/// خمسُ محاولاتٍ لكلِّ رقم — الوسيطُ يُنشر.
const _reps = 5;

typedef JMap = Map<String, Object?>;

/// ثلاثيةُ أزمنةٍ لشاشةٍ واحدة (ميكروثانية).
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

/// إحصاءُ محاولاتٍ متعددة.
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

/// يشغّل [body] خمسَ مراتٍ ويُرجع الإحصاء. و[prepare] يجري **خارجَ الساعة**
/// فيُعطي كلَّ محاولةٍ مُدخلاً طازجاً (لازمٌ لفكِّ JSON الذي يعدّل في مكانه).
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

/// إدخالٌ بـSQL خام — منقولٌ حرفياً عن `m222_benchmark.dart` (ولا يُستورد
/// منه لأنّ ذاك الملفَّ يحمل `main()`).
///
/// ⚠ **اتحادُ مفاتيحِ كلِّ الصفوف — لا مفاتيحُ الأول**: صفوفُ السجلات
/// غيرُ متجانسةِ الشكل (الزيارةُ المدفوعة بلا `debtId`، ودفعةُ الدَّين معه)،
/// وأولُ صفٍّ زيارةٌ مدفوعة — فيسقط عمودُ `debtId` من كلِّ الإدخالات صامتاً
/// فتصير دفعاتُ الديون بلا دَينٍ مقابل. الاتحادُ يسدّ هذا.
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
    throw StateError('ي-0: مفاتيحُ لا أعمدةَ لها في $table: $dropped');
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

/// استعلامٌ خامٌّ **بلا فكِّ JSON** — نفسُ SQL الذي يستعمله `getAll`.
List<JMap> rawRows(LocalDb db, String table) {
  final oc = db.ownerClause();
  return db
      .query('SELECT * FROM $table WHERE _deleted = 0${oc.sql}', oc.params)
      .cast<JMap>();
}

/// صفوفٌ مفكوكةٌ بالكامل (= ما يُرجعه `getAll`).
List<JMap> parsedRows(LocalDb db, String table) =>
    [for (final r in rawRows(db, table)) parseRowDataInPlace(r).cast<String, Object?>()];

void main() {
  final report = <String, Object?>{
    'item': 'ي-0 — قياسُ الأساس',
    'package': 'الحزمة ي — لا ينمو مع الزمن',
    'generated_at': DateTime.now().toIso8601String(),
    'reps_per_number': _reps,
    'statistic': 'median of $_reps (min/max included)',
    'encrypted': true,
    'window': {'from': kM222Start, 'to': kM222End},
    'scales': <Object?>[],
  };

  tearDownAll(() {
    // س0 — مسارُ التقرير قابلٌ للتجاوز (`Y0_OUT`)؛ وكان ثابتاً على
    // `/agent/workspace` فيسقط `tearDownAll` على أيِّ جهازٍ آخر.
    final f = File(Platform.environment['Y0_OUT'] ?? 'y0_baseline.json');
    f.writeAsStringSync(const JsonEncoder.withIndent('  ').convert(report));
    stdout.writeln('\n📄 التقريرُ الخام: ${f.path}');
  });

  for (final scale in _scales) {
    group('ي-0 — الفصلُ الثلاثيُّ عند $scale صف', () {
      late Directory tmp;
      late LocalDb db;
      late Repositories repos;
      final splits = <Split>[];
      final scaleOut = <String, Object?>{'scale': scale};

      setUpAll(() {
        tmp = Directory.systemTemp.createTempSync('y0_${scale}_');
        // مشفَّرةٌ كالإنتاج — AES على كلِّ صفحةٍ مقروءةٍ كلفةٌ حقيقية.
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
        // ANALYZE ليُبنى المخطّطُ على تعدادٍ حقيقيٍّ لا افتراضيّ.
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
        (report['scales'] as List).add(scaleOut);
        db.close();
        tmp.deleteSync(recursive: true);
      });

      test('١ — البذرةُ مطابقةٌ للمقياس المطلوب', () {
        // س0 — تسامحٌ 0.01٪: عند المقاييس الكبيرة (≥1M) يفقد المولّدُ صفّاً
        // أو صفّين (`continue` عند rem<=0.02) فكان الاختبارُ يسقط بـ999,999.
        expect((scaleOut['rows_generated'] as int).toDouble(),
            closeTo(scale.toDouble(), scale * 0.0001));
        stdout.writeln('\n── ي-0 · $scale صف · '
            'قاعدةٌ ${((scaleOut['db_bytes']! as int) / 1048576).toStringAsFixed(1)} م.ب '
            '· RSS ${scaleOut['rss_after_seed_mb']} م.ب ──');
      });

      test('٢ — الفصلُ الثلاثيُّ لكلِّ شاشةٍ ثقيلة', () {
        // ══ الشاشةُ ١: دفترُ اليوم (فتحُ التطبيق) ══════════════════════
        // ثلاثةُ جداولَ كاملةٍ ثم بناءُ السجلِّ ومجاميعِه.
        {
          const tabs = ['records', 'prosthetics', 'debts'];
          final q = repeat(() => null, (_) {
            for (final t in tabs) {
              rawRows(db, t);
            }
          });
          final pr = repeat(
              () => [for (final t in tabs) rawRows(db, t)],
              (raw) {
                for (final list in raw) {
                  for (final r in list) {
                    parseRowDataInPlace(r);
                  }
                }
              });
          final b = repeat(
              () => [for (final t in tabs) parsedRows(db, t)],
              (ps) {
                ledgerTotals(todayLedgerRows(ps[0], ps[1], ps[2]));
              });
          final rows = [for (final t in tabs) rawRows(db, t).length]
              .reduce((a, c) => a + c);
          splits.add(Split('دفترُ اليوم (فتحُ التطبيق)', tabs, q, pr, b,
              rowsRead: rows, note: 'todayLedgerRows + ledgerTotals'));
        }

        // ══ الشاشةُ ٢: خريطةُ المرضى ═══════════════════════════════════
        {
          const tabs = ['records', 'prosthetics', 'debts'];
          final q = repeat(() => null, (_) {
            for (final t in tabs) {
              rawRows(db, t);
            }
          });
          final pr = repeat(
              () => [for (final t in tabs) rawRows(db, t)],
              (raw) {
                for (final list in raw) {
                  for (final r in list) {
                    parseRowDataInPlace(r);
                  }
                }
              });
          final b = repeat(
              () => [for (final t in tabs) parsedRows(db, t)],
              (ps) {
                buildPatientMap(ps[0], ps[1], ps[2]);
              });
          final rows = [for (final t in tabs) rawRows(db, t).length]
              .reduce((a, c) => a + c);
          splits.add(Split('خريطةُ المرضى (buildPatientMap)', tabs, q, pr, b,
              rowsRead: rows, note: 'التجميعُ المرجعيُّ لكلِّ مريض'));
        }

        // ══ الشاشةُ ٣: الأرباحُ الشهرية ═════════════════════════════════
        {
          const tabs = ['records', 'prosthetics', 'debts'];
          final month = kM222End.substring(0, 7);
          final q = repeat(() => null, (_) {
            for (final t in tabs) {
              rawRows(db, t);
            }
          });
          final pr = repeat(
              () => [for (final t in tabs) rawRows(db, t)],
              (raw) {
                for (final list in raw) {
                  for (final r in list) {
                    parseRowDataInPlace(r);
                  }
                }
              });
          final b = repeat(
              () => [for (final t in tabs) parsedRows(db, t)],
              (ps) {
                getMonthlyReport(ps[0], ps[1], ps[2], month, 50);
              });
          final rows = [for (final t in tabs) rawRows(db, t).length]
              .reduce((a, c) => a + c);
          splits.add(Split('الأرباحُ الشهرية ($month)', tabs, q, pr, b,
              rowsRead: rows, note: 'getMonthlyReport'));
        }

        // ══ الشاشةُ ٤: الأرشيف (كلُّ الشهور) ═══════════════════════════
        {
          const tabs = ['records', 'prosthetics', 'debts'];
          final q = repeat(() => null, (_) {
            for (final t in tabs) {
              rawRows(db, t);
            }
          });
          final pr = repeat(
              () => [for (final t in tabs) rawRows(db, t)],
              (raw) {
                for (final list in raw) {
                  for (final r in list) {
                    parseRowDataInPlace(r);
                  }
                }
              });
          final b = repeat(
              () => [for (final t in tabs) parsedRows(db, t)],
              (ps) {
                final rb = groupByMonth(ps[0]);
                final pb = groupByMonth(ps[1]);
                const empty = <JMap>[];
                for (final m in monthsOf(ps[0], ps[1])) {
                  monthData(m,
                      records: rb[m] ?? empty,
                      prosthetics: pb[m] ?? empty,
                      debts: ps[2]);
                }
              });
          final rows = [for (final t in tabs) rawRows(db, t).length]
              .reduce((a, c) => a + c);
          splits.add(Split('الأرشيف (بعد م227)', tabs, q, pr, b,
              rowsRead: rows, note: 'groupByMonth + monthData لكلِّ شهر'));
        }

        // ══ الشاشةُ ٥: المواعيد ════════════════════════════════════════
        {
          const tabs = ['appointments', 'records', 'prosthetics', 'debts'];
          final q = repeat(() => null, (_) {
            for (final t in tabs) {
              rawRows(db, t);
            }
          });
          final pr = repeat(
              () => [for (final t in tabs) rawRows(db, t)],
              (raw) {
                for (final list in raw) {
                  for (final r in list) {
                    parseRowDataInPlace(r);
                  }
                }
              });
          final b = repeat(
              () => [for (final t in tabs) parsedRows(db, t)],
              (ps) {
                final map = buildApptMap(
                    appointments: ps[0], records: ps[1], prosthetics: ps[2]);
                hasUnassignedClinic(ps[0]);
                final day = map.keys.isEmpty
                    ? <JMap>[]
                    : map[map.keys.first]!;
                for (final r in day) {
                  getPatientDebt(ps[3], '${r['name']}', phone: r['phone']);
                }
              });
          final rows = [for (final t in tabs) rawRows(db, t).length]
              .reduce((a, c) => a + c);
          splits.add(Split('المواعيد (buildApptMap)', tabs, q, pr, b,
              rowsRead: rows, note: 'أربعةُ مسوحٍ + getPatientDebt لكلِّ صف'));
        }

        // ══ مِسبارُ ي-2: القراءةُ النحيفة (Projection) ═══════════════════
        //
        // 🔴 **لماذا لا يكفي وزنُ فكِّ JSON وحدَه للحكم على ي-2.**
        //
        // ي-2 ليس «تسريعَ jsonDecode» بل **مسارُ قراءةٍ لا يفكُّ الكتلةَ
        // إطلاقاً**، ويقرأ الأعمدةَ المرقّاةَ وحدَها. فهو يقتطع شيئين:
        //   • كلَّ زمنِ فكِّ JSON، و
        //   • جزءاً من **زمن الاستعلام** نفسِه — لأنّ `SELECT *` يقرأ عمودَ
        //     `data` (أضخمُ أعمدة الصف) فيدفع فكَّ تشفيرِ صفحاتِه ونسخَ
        //     نصِّه إلى Dart، بينما القراءةُ النحيفة لا تلمسه.
        //
        // فالحكمُ على ي-2 يقوم على **الفرقِ الكلّيِّ المقيس** بين المسارين،
        // لا على نصيبِ فكِّ JSON في المسار الحالي.
        {
          const lean = 'patient_name, date, service, amount, clinic';
          final oc = db.ownerClause();

          final full = repeat(() => null, (_) {
            repos.records.getAll();
          });
          final leanQ = repeat(() => null, (_) {
            db.query(
                'SELECT $lean FROM records WHERE _deleted = 0${oc.sql}',
                oc.params);
          });
          final starQ = repeat(() => null, (_) {
            db.query('SELECT * FROM records WHERE _deleted = 0${oc.sql}',
                oc.params);
          });

          final gain = full.median - leanQ.median;
          scaleOut['probe_y2_lean_read'] = {
            'full_path_getAll': full.toJson(),
            'select_star_only': starQ.toJson(),
            'lean_projection_only': leanQ.toJson(),
            'lean_vs_full_saved_ms': (gain / 1000).toStringAsFixed(1),
            'lean_vs_full_speedup':
                (full.median / leanQ.median).toStringAsFixed(2),
            'note': 'القراءةُ النحيفةُ تحذف فكَّ JSON **وعمودَ data معه**',
          };
        }

        // ══ مِسبارُ ي-1: التجميعُ في SQL مقابل التجميعِ في Dart ══════════
        //
        // ي-1 يزعم أنّ زمنَ المجاميع يصير **مستقلاً عن عدد الصفوف**. وهذا
        // قابلٌ للقياس الآن بلا كتابةِ سطرٍ في التطبيق: `SUM(...)` على
        // الفهرس مقابل المسار الحالي (سحبُ ثلاثةِ جداولَ ثم التجميع في Dart).
        {
          final month = kM222End.substring(0, 7);
          final oc = db.ownerClause();

          final dartWay = repeat(
              () => [
                    for (final t in ['records', 'prosthetics', 'debts'])
                      parsedRows(db, t)
                  ],
              (ps) {
                getMonthlyReport(ps[0], ps[1], ps[2], month, 50);
              });
          // ويُضاف إليه زمنُ القراءةِ نفسِها — فالمسارُ الحقيقيُّ يقرأ ثم يجمع.
          final dartWayFull = repeat(() => null, (_) {
            final r = parsedRows(db, 'records');
            final p2 = parsedRows(db, 'prosthetics');
            final d = parsedRows(db, 'debts');
            getMonthlyReport(r, p2, d, month, 50);
          });
          final sqlWay = repeat(() => null, (_) {
            db.query(
                'SELECT COUNT(*) c, COALESCE(SUM(amount),0) s FROM records '
                "WHERE _deleted = 0 AND date LIKE '$month%'${oc.sql}",
                oc.params);
            db.query(
                'SELECT COUNT(*) c, COALESCE(SUM(amount),0) s '
                'FROM prosthetics '
                "WHERE _deleted = 0 AND date LIKE '$month%'${oc.sql}",
                oc.params);
            db.query(
                'SELECT COUNT(*) c, COALESCE(SUM(paid_amount),0) s FROM debts '
                "WHERE _deleted = 0${oc.sql}",
                oc.params);
          });

          scaleOut['probe_y1_sql_aggregate'] = {
            'dart_way_build_only': dartWay.toJson(),
            'dart_way_read_plus_build': dartWayFull.toJson(),
            'sql_aggregate_only': sqlWay.toJson(),
            'speedup_vs_full_path':
                (dartWayFull.median / (sqlWay.median == 0 ? 1 : sqlWay.median))
                    .toStringAsFixed(1),
            'note': 'مجاميعُ SQL تقريبيةُ الشكل هنا — الغرضُ قياسُ رتبةِ '
                'الكلفة لا استبدالُ منطقِ التقرير',
          };
        }

        // ══ مِسبارُ الزعمِ الجوهريِّ للحزمة ي ═════════════════════════════
        //
        // الخارطةُ تزعم: «المجاميعُ فهرسٌ … لا شيءَ في هذا التصميم ينمو مع
        // الزمن». وهذا زعمٌ **قابلٌ للتكذيب**، ويُقاس هكذا: مجموعُ شهرٍ
        // بـ`date BETWEEN ? AND ?` على `idx_records_date`. فإن كان الزمنُ
        // **هو نفسُه** عند 20 ألفاً و100 ألف ⇒ الزعمُ صحيح. وإن تضاعف
        // ×5 مثلَ الباقي ⇒ الزعمُ يحتاج تصحيحاً في نصِّ الخارطة.
        //
        // ⚠️ ومسبارُ ي-1 أعلاه استعمل `LIKE 'شهر%'` وجدولَ ديونٍ بلا
        // مرشّحِ تاريخ — فهو يقيس **رتبةَ الكلفة** لا حدَّها الأدنى. وهذا
        // المسبارُ هو الحدُّ الأدنى الحقيقيّ.
        {
          final month = kM222End.substring(0, 7);
          final from = '$month-01';
          final to = '$month-31';
          final oc = db.ownerClause();
          const sql = 'SELECT COUNT(*) c, COALESCE(SUM(amount),0) s '
              'FROM records WHERE date BETWEEN ? AND ? AND _deleted = 0';

          final plan = db.query('EXPLAIN QUERY PLAN $sql', [from, to]);
          final indexed = repeat(() => null, (_) {
            db.query('$sql${oc.sql}', [from, to, ...oc.params]);
          });
          final rowsInMonth = db.query(
              'SELECT COUNT(*) c FROM records WHERE date BETWEEN ? AND ? '
              'AND _deleted = 0',
              [from, to]);

          scaleOut['probe_y_core_claim'] = {
            'sql': sql,
            'plan': [for (final r in plan) '${r['detail']}'],
            'uses_index': plan.any((r) =>
                '${r['detail']}'.toUpperCase().contains('IDX_RECORDS_DATE')),
            'rows_matching_month': rowsInMonth.first['c'],
            'indexed_range_sum': indexed.toJson(),
          };
        }

        // ══ مرجعٌ ضابط: getAll مقابل مجموعِ الشطرين ════════════════════
        // إن كان `getAll` ≈ استعلامٌ + فكٌّ، فالفصلُ صادقٌ ولا شيءَ ثالثٌ
        // مخفيٌّ بينهما. وهذا هو **شاهدُ صدقِ القياس** نفسِه.
        {
          final ga = repeat(() => null, (_) {
            repos.records.getAll();
          });
          final qOnly = repeat(() => null, (_) {
            rawRows(db, 'records');
          });
          final pOnly = repeat(() => rawRows(db, 'records'), (raw) {
            for (final r in raw) {
              parseRowDataInPlace(r);
            }
          });
          scaleOut['control_records_getAll'] = {
            'getAll': ga.toJson(),
            'query_only': qOnly.toJson(),
            'parse_only': pOnly.toJson(),
            'query_plus_parse_ms':
                ((qOnly.median + pOnly.median) / 1000).toStringAsFixed(1),
            'unexplained_ms':
                ((ga.median - qOnly.median - pOnly.median) / 1000)
                    .toStringAsFixed(1),
          };
        }

        // ══ طباعةٌ مقروءةٌ في السجل ════════════════════════════════════
        final bar = '═' * 78;
        final dash = '─' * 78;
        String cell(int us, Split s) {
          final ms = (us / 1000).toStringAsFixed(1);
          final share = s.pct(us).toStringAsFixed(0);
          return '$ms ($share%)';
        }

        stdout.writeln('\n$bar');
        stdout.writeln('ي-0 · $scale صف · الوسيطُ من $_reps محاولات (مث)');
        stdout.writeln(dash);
        stdout.writeln('الشاشة'.padRight(34) +
            'استعلام'.padLeft(13) +
            'فكُّ JSON'.padLeft(13) +
            'بناء'.padLeft(13) +
            'المجموع'.padLeft(10));
        stdout.writeln(dash);
        for (final s in splits) {
          stdout.writeln(s.screen.padRight(34) +
              cell(s.queryUs.median, s).padLeft(13) +
              cell(s.parseUs.median, s).padLeft(13) +
              cell(s.buildUs.median, s).padLeft(13) +
              (s.totalMedian / 1000).toStringAsFixed(1).padLeft(10));
        }
        stdout.writeln(bar);
        stdout.writeln('ضابط getAll(records): '
            '${scaleOut['control_records_getAll']}');

        // حارسٌ واحدٌ فقط: القياسُ أنتج أرقاماً لكلِّ شاشةٍ ثقيلة.
        expect(splits.length, 5);
        for (final s in splits) {
          expect(s.totalMedian, greaterThan(0),
              reason: 'شاشةٌ بزمنٍ صفرٍ = قياسٌ لم يجرِ فعلاً: ${s.screen}');
        }
      }, timeout: const Timeout(Duration(minutes: 30)));
    });
  }

  // ══════════════════════════════════════════════════════════════════════
  //  مسبارُ «شكلِ العشر سنين» — الزعمُ المركزيُّ للحزمة ي
  // ══════════════════════════════════════════════════════════════════════
  //
  // 🔴 **قصورٌ منهجيٌّ في المقياس أعلاه يجب إعلانُه**: مولّدُ م222 يوزّع
  // كلَّ الصفوف على نافذةِ **أربعةِ أشهرٍ ثابتة** (`kM222Start`…`kM222End`).
  // فالانتقالُ من 20 ألفاً إلى 100 ألف **لا يحاكي عشرَ سنين** — بل يحاكي
  // عيادةً حجمُها الشهريُّ خمسةُ أضعاف. وهي **عيّنةُ حجمٍ لا عيّنةُ عمر**،
  // وهو نفسُ التحفّظ الذي يذكره «الدليل الشامل» عن بيانات الحساب التجريبي.
  //
  // والسؤالُ الذي تقوم عليه الحزمةُ كلُّها مختلف:
  //
  //   **إذا بقي الحجمُ الشهريُّ كما هو (~5,030 صفاً) وطال العمرُ عشرَ سنين
  //   (~604 ألف صف) — هل يبطؤ التطبيق؟**
  //
  // فهذا المسبارُ يبني الشكلَ الصحيح: نفسُ 100 ألفِ صفٍّ **موزَّعةً على
  // 120 شهراً** بدل أربعة. فإن ثبت أنّ مجموعَ الشهر بالفهرس **لا يتغيّر**
  // بينما مسارُ `getAll` ينمو ⇒ الزعمُ صحيحٌ وي-1 مبرَّرٌ برقم.
  group('ي-0 · مسبارُ شكلِ العشر سنين (120 شهراً)', () {
    late Directory tmp;
    late LocalDb db;
    late Repositories repos;
    final out = <String, Object?>{};

    setUpAll(() {
      tmp = Directory.systemTemp.createTempSync('y0_tenyear_');
      db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'),
          encryptionKey: 'a' * 64);
      db.setOwnerUid(_ownerUid);
      repos = Repositories(db);

      final gen = M222Generator(total: 100000).build();
      for (final e in gen.rows.entries) {
        for (final r in e.value) {
          r['owner_uid'] = _ownerUid;
        }
        seedRaw(db, e.key, e.value);
      }

      // إعادةُ توزيعِ التواريخ على 120 شهراً (2017-01 … 2026-12) بشكلٍ
      // حتميٍّ — الغرضُ **شكلُ التوزيع** لا واقعيةُ كلِّ صف.
      for (final t in ['records', 'prosthetics']) {
        db.db.execute('''
UPDATE $t SET date = printf('%04d-%02d-%02d',
  2017 + ((rowid % 120) / 12),
  1 + ((rowid % 120) % 12),
  1 + (rowid % 28))
''');
      }
      db.db.execute('ANALYZE');

      out['db_bytes'] =
          File(p.join(tmp.path, 'dental_clinic_offline.db')).lengthSync();
      out['records_total'] = db
          .query('SELECT COUNT(*) c FROM records WHERE _deleted = 0')
          .first['c'];
    });

    tearDownAll(() {
      report['ten_year_shape'] = out;
      db.close();
      tmp.deleteSync(recursive: true);
    });

    test('مجموعُ الشهر بالفهرس مقابل مسارِ getAll على 120 شهراً', () {
      const month = '2026-06';
      const sql = 'SELECT COUNT(*) c, COALESCE(SUM(amount),0) s FROM records '
          'WHERE date BETWEEN ? AND ? AND _deleted = 0';
      final inMonth = db
          .query('SELECT COUNT(*) c FROM records '
              'WHERE date BETWEEN ? AND ? AND _deleted = 0',
              ['$month-01', '$month-31'])
          .first['c'];

      final plan = db.query('EXPLAIN QUERY PLAN $sql', ['a', 'b']);
      final indexed = repeat(() => null, (_) {
        db.query(sql, ['$month-01', '$month-31']);
      });
      final fullPath = repeat(() => null, (_) {
        repos.records.getAll();
      });

      out['month_probed'] = month;
      out['rows_in_month'] = inMonth;
      out['plan'] = [for (final r in plan) '${r['detail']}'];
      out['indexed_month_sum'] = indexed.toJson();
      out['full_getAll_path'] = fullPath.toJson();
      out['speedup'] =
          (fullPath.median / (indexed.median == 0 ? 1 : indexed.median))
              .toStringAsFixed(1);

      stdout.writeln('\n${'═' * 78}');
      stdout.writeln('ي-0 · شكلُ العشر سنين · '
          '${out['records_total']} صفَّ سجلاتٍ على 120 شهراً');
      stdout.writeln('  صفوفُ الشهر المستهدَف ($month): $inMonth');
      stdout.writeln('  مجموعُ الشهر بالفهرس : '
          '${(indexed.median / 1000).toStringAsFixed(1)} مث');
      stdout.writeln('  مسارُ getAll الحالي  : '
          '${(fullPath.median / 1000).toStringAsFixed(1)} مث');
      stdout.writeln('  الفارق: ×${out['speedup']}');
      stdout.writeln('═' * 78);

      expect(indexed.median, greaterThan(0));
    }, timeout: const Timeout(Duration(minutes: 30)));
  });
}
