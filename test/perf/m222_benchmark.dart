/// م222 — هيكلُ قياسِ الأداء تحت حمل بيانات حقيقي.
///
///  **لا يُدرَج في الحزمة الأساسية بقصد**: اللاحقةُ ليست `_test.dart`، فلا
///  يُثقل الـ1827 اختباراً. يُشغَّل صراحةً:
///
///      flutter test test/perf/m222_benchmark.dart
///
///  ## ما يُقاس ولماذا هكذا
///
///  الشاشاتُ نفسُها لا تُبنى في اختبارٍ بلا محيطٍ كامل، **والكلفةُ ليست في
///  الودجة بل في نمطِ الوصول إلى البيانات**: كم استعلاماً وكم صفاً يُقرأ
///  لكلِّ ضغطةِ مفتاح، وكم مرورٍ على القوائم في التجميع. فهذا الهيكلُ يقيس
///  **نمطَ الوصول الحقيقي المستخرَج من الشاشات سطراً بسطر** — وهو ما ينفجر
///  عند 100 ألف صف.
///
///  ## القياسُ على قاعدةٍ **مشفَّرة**
///
///  الإنتاجُ يعمل على SQLCipher، وAES على كلِّ صفحةٍ مقروءة كلفةٌ حقيقية.
///  فالقياسُ هنا مشفَّرٌ ليطابق ما يدفعه المستخدم، ومعه سطرُ «ضريبةِ التشفير»
///  بمقارنةٍ غير مشفَّرة.
///
///  ## الحقيقةُ المالية أولاً
///
///  قبل أيِّ رقمِ سرعة، يتحقّق الهيكلُ أن مجاميعَ التطبيق **تطابق الحقيقةَ
///  المرجعية** المسجَّلةَ لحظةَ التوليد. أيُّ فرقٍ يُبلَّغ ولا يُسكَت.
library;

import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/appointments/appointments_logic.dart';
import 'package:dental_clinic_flutter/features/appointments/appt_lifecycle.dart';
import 'package:dental_clinic_flutter/features/archive/month_stats.dart';
import 'package:dental_clinic_flutter/features/finance/profits_logic.dart';
import 'package:dental_clinic_flutter/features/records/home_logic.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'm222_counting_db.dart';
import 'm222_data.dart' hide JMap;

const _scales = [1000, 5000, 10000, 20000];
const _ownerUid = 'm222-owner';

/// نتيجةُ قياسٍ واحد.
class Meas {
  Meas(this.name, this.micros, this.queries, this.rowsRead, {this.note = ''});
  final String name;
  final int micros;
  final int queries;
  final int rowsRead;
  final String note;
  Map<String, Object?> toJson() => {
        'name': name,
        'ms': (micros / 1000).toStringAsFixed(1),
        'queries': queries,
        'rows_read': rowsRead,
        if (note.isNotEmpty) 'note': note,
      };
}

late CountingDb _cdb;

/// يقيس عمليةً: يصفّر العدّادات، يشغّل، يُرجع القياس.
Meas measure(String name, void Function() body, {String note = ''}) {
  _cdb.reset();
  final sw = Stopwatch()..start();
  body();
  sw.stop();
  return Meas(name, sw.elapsedMicroseconds, _cdb.queries, _cdb.rowsRead,
      note: note);
}

/// إدخالٌ بـSQL خام: يحفظ `_mod`/`updated_at`/`data` كما ولّدها المولّد
/// (المستودعُ يُعيد وسمَها، فيُفقد التوزيعُ الزمنيُّ المقصود).
int seedRaw(LocalDb db, String table, List<Map<String, Object?>> rows) {
  if (rows.isEmpty) return 0;
  final info = db.query('PRAGMA table_info($table)');
  final cols = {for (final r in info) '${r['name']}'};
  // ⚠ **اتحادُ مفاتيحِ كلِّ الصفوف — لا مفاتيحُ الأول.**
  //
  // كان هذا خطأً حقيقياً في الهيكل: صفوفُ السجلات **غيرُ متجانسةِ الشكل**
  // (الزيارةُ المدفوعة بلا `debtId`، ودفعةُ الدَّين معه)، وأولُ صفٍّ زيارةٌ
  // مدفوعة — فسقط عمودُ `debtId` من كلِّ الإدخالات صامتاً، فصارت كلُّ
  // دفعاتِ الديون بلا دَينٍ مقابل، واختلّ كلُّ تجميعٍ يعتمد على الوصلة.
  // والحارسُ كان يفحص الصفَّ الأولَ أيضاً فلم يكشفه. الاتحادُ يسدّ الاثنين.
  final union = <String>{};
  for (final r in rows) {
    union.addAll(r.keys);
  }
  final dropped = union.where((k) => !cols.contains(k)).toList();
  if (dropped.isNotEmpty) {
    // حارسٌ صريح: مفتاحٌ يسقط صامتاً = بياناتٌ ناقصةٌ وقياسٌ كاذب.
    throw StateError('م222: مفاتيحُ لا أعمدةَ لها في $table: $dropped');
  }
  final keys = union.toList();
  final ph = List.filled(keys.length, '?').join(', ');
  final sql = 'INSERT OR REPLACE INTO $table (${keys.join(', ')}) '
      'VALUES ($ph)';
  final stmt = db.db.prepare(sql);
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

String _planOf(LocalDb db, String sql, List<Object?> ps) {
  try {
    return db
        .query('EXPLAIN QUERY PLAN $sql', ps)
        .map((r) => '${r['detail']}')
        .join(' | ');
  } catch (e) {
    return 'EXPLAIN failed: $e';
  }
}

void main() {
  final report = <String, Object?>{
    'milestone': 'م222',
    'generated_at': DateTime.now().toIso8601String(),
    'window': {'from': kM222Start, 'to': kM222End},
    'test_run_id': kM222TestRunId,
    'clinics': kM222Clinics,
    'scales': <Object?>[],
  };

  tearDownAll(() {
    final f = File('/agent/workspace/m222_bench.json');
    f.writeAsStringSync(
        const JsonEncoder.withIndent('  ').convert(report));
    stdout.writeln('\n📄 التقريرُ الخام: ${f.path}');
  });

  for (final scale in _scales) {
    group('م222 — مقياسٌ عند $scale صف', () {
      late Directory tmp;
      late LocalDb real;
      late Repositories repos;
      late GenResult gen;
      final meas = <Meas>[];
      final scaleOut = <String, Object?>{'scale': scale};

      setUpAll(() {
        tmp = Directory.systemTemp.createTempSync('m222_${scale}_');
        // مشفَّرةٌ كالإنتاج (مفتاحٌ ثابتٌ — القياسُ لا الأمن).
        real = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'),
            encryptionKey: 'a' * 64);
        real.setOwnerUid(_ownerUid);
        _cdb = CountingDb(real);
        repos = Repositories(_cdb);

        final swGen = Stopwatch()..start();
        gen = M222Generator(total: scale).build();
        swGen.stop();

        final swSeed = Stopwatch()..start();
        var n = 0;
        for (final e in gen.rows.entries) {
          // كلُّ الصفوف تُنسب لهذا المالك — عزلُ المالك مفعَّل.
          for (final r in e.value) {
            r['owner_uid'] = _ownerUid;
          }
          n += seedRaw(real, e.key, e.value);
        }
        // ANALYZE ليُبنى المخطّطُ على تعدادٍ حقيقي لا افتراضي.
        real.db.execute('ANALYZE');
        swSeed.stop();

        scaleOut['rows_generated'] = n;
        scaleOut['counts'] = gen.truth.counts;
        scaleOut['gen_ms'] = (swGen.elapsedMilliseconds);
        scaleOut['seed_ms'] = (swSeed.elapsedMilliseconds);
        scaleOut['db_bytes'] =
            File(p.join(tmp.path, 'dental_clinic_offline.db')).lengthSync();
        scaleOut['rss_after_seed_mb'] =
            (ProcessInfo.currentRss / (1024 * 1024)).toStringAsFixed(1);
      });

      tearDownAll(() {
        scaleOut['measurements'] = [for (final m in meas) m.toJson()];
        (report['scales'] as List).add(scaleOut);
        real.close();
        tmp.deleteSync(recursive: true);
      });

      test('١ — العددُ المولَّدُ مطابقٌ للمطلوب بالضبط', () {
        expect(gen.truth.totalRows, scale);
        expect(scaleOut['rows_generated'], scale);
      });

      test('٢ — الحقيقةُ المالية: مجاميعُ التطبيق تطابق المرجعَ شهراً بشهر',
          () {
        final months = gen.truth.months.keys.toList()..sort();
        final diffs = <String>[];
        for (final ym in months) {
          final t = gen.truth.months[ym]!;
          final got = repos.records.getMonthlyTotals(ym);
          if (got == null) {
            diffs.add('$ym: التطبيقُ أعاد null والمرجعُ ${t.recTotal}');
            continue;
          }
          bool near(num a, num b) => (a - b).abs() <= 0.05;
          if (!near(got.cash, t.recCash)) {
            diffs.add('$ym كاش: تطبيق=${got.cash} مرجع=${t.recCash}');
          }
          if (!near(got.xfer, t.recXfer)) {
            diffs.add('$ym تحويل: تطبيق=${got.xfer} مرجع=${t.recXfer}');
          }
          if (!near(got.total, t.recTotal)) {
            diffs.add('$ym إجمالي: تطبيق=${got.total} مرجع=${t.recTotal}');
          }
        }
        scaleOut['financial_equivalence'] =
            diffs.isEmpty ? 'مطابق ${months.length} شهراً' : diffs;
        expect(diffs, isEmpty,
            reason: 'فرقٌ ماليٌّ بين التطبيق والمرجع — اكتشافٌ لا يُسكَت');
      });

      test('٣ — التركيبات والمصروفات والديون: تطابقٌ مع المرجع', () {
        final months = gen.truth.months.keys.toList()..sort();
        final diffs = <String>[];
        for (final ym in months) {
          final t = gen.truth.months[ym]!;
          final pros = repos.prosthetics.getMonthlyTotals(ym);
          final pRev = pros?.revenue ?? 0;
          final pLab = pros?.labCost ?? 0;
          if ((pRev - t.prosRevenue).abs() > 0.05) {
            diffs.add('$ym تركيبات: تطبيق=$pRev مرجع=${t.prosRevenue}');
          }
          if ((pLab - t.prosLab).abs() > 0.05) {
            diffs.add('$ym مختبر: تطبيق=$pLab مرجع=${t.prosLab}');
          }
          final exp = repos.expenses.monthExpenseTotals(ym);
          if ((exp.total - t.expTotal).abs() > 0.05) {
            diffs.add('$ym مصروفات: تطبيق=${exp.total} مرجع=${t.expTotal}');
          }
          if ((exp.cash - t.expCash).abs() > 0.05) {
            diffs.add('$ym مصروفاتٌ كاش: تطبيق=${exp.cash} '
                'مرجع=${t.expCash}');
          }
          final debt = repos.debts.getMonthlyTotals(ym);
          final dRem = debt?.remaining ?? 0;
          if ((dRem - t.debtOpenRemaining).abs() > 0.05) {
            diffs.add('$ym ديون: تطبيق=$dRem مرجع=${t.debtOpenRemaining}');
          }
        }
        scaleOut['financial_equivalence_2'] =
            diffs.isEmpty ? 'مطابق ${months.length} شهراً' : diffs;
        expect(diffs, isEmpty);
      });

      test('٤ — سيناريوهاتُ الاستعمال: زمنٌ واستعلاماتٌ وصفوفٌ مقروءة', () {
        final doctorPct = 50;

        // (أ) فتحُ التطبيق: لوحةُ المكتب تقرأ ثلاثةَ جداولَ ثم تبني السجل.
        meas.add(measure('فتح التطبيق (لوحة اليوم)', () {
          final recs = repos.records.getAll().cast<Map<String, Object?>>();
          final pros = repos.prosthetics.getAll().cast<Map<String, Object?>>();
          final debts = repos.debts.getAll().cast<Map<String, Object?>>();
          final rows = todayLedgerRows(recs, pros, debts);
          ledgerTotals(rows);
          buildAnalysisIndex(recs);
        }, note: 'ثلاثةُ مسوحٍ كاملة + بناءُ سجلِّ اليوم'));

        // (أ-٢) **تبديلُ مرشّحٍ في لوحة المكتب** — ستُّ ضغطاتٍ لا تغيّر
        //       بياناتٍ: قبل م225 كلُّ واحدةٍ تُعيد ثلاثةَ مسوحٍ كاملة،
        //       وبعده القراءةُ مذكّرةٌ فتبقى إعادةُ البناء وحدَها.
        const toggles = 6;
        _cdb.reset();
        final swOld = Stopwatch()..start();
        for (var i = 0; i < toggles; i++) {
          final r = repos.records.getAll().cast<Map<String, Object?>>();
          final p2 = repos.prosthetics.getAll().cast<Map<String, Object?>>();
          final d2 = repos.debts.getAll().cast<Map<String, Object?>>();
          ledgerTotals(todayLedgerRows(r, p2, d2));
        }
        swOld.stop();
        meas.add(Meas('لوحة المكتب: $toggles تبديلاتِ مرشّح — قبل م225',
            swOld.elapsedMicroseconds, _cdb.queries, _cdb.rowsRead,
            note: 'ثلاثةُ مسوحٍ كاملةٍ لكلِّ ضغطة'));

        _cdb.reset();
        final swNew = Stopwatch()..start();
        final cr = repos.records.getAll().cast<Map<String, Object?>>();
        final cp = repos.prosthetics.getAll().cast<Map<String, Object?>>();
        final cd = repos.debts.getAll().cast<Map<String, Object?>>();
        for (var i = 0; i < toggles; i++) {
          ledgerTotals(todayLedgerRows(cr, cp, cd));
        }
        swNew.stop();
        meas.add(Meas('لوحة المكتب: $toggles تبديلاتِ مرشّح — بعد م225',
            swNew.elapsedMicroseconds, _cdb.queries, _cdb.rowsRead,
            note: 'قراءةٌ واحدةٌ مذكّرة'));

        // (ب) البحثُ في المرضى — ثمانيةُ أحرفٍ متتالية كما يكتب المستخدم.
        const q = 'محمد الف';
        var keystrokeQueries = 0;
        var keystrokeRows = 0;
        final swKeys = Stopwatch()..start();
        for (var i = 1; i <= q.length; i++) {
          _cdb.reset();
          repos.patients.searchByName(q.substring(0, i));
          keystrokeQueries += _cdb.queries;
          keystrokeRows += _cdb.rowsRead;
        }
        swKeys.stop();
        meas.add(Meas('البحث في المرضى (${q.length} أحرف)',
            swKeys.elapsedMicroseconds, keystrokeQueries, keystrokeRows,
            note: 'المجموعُ لكلِّ ضغطاتِ المفاتيح'));

        // (ج) البحثُ في الديون أثناء الكتابة — الشاشةُ تقرأ الجدولَ كاملاً
        //     في كلِّ إعادةِ بناء، والتصفيةُ في Dart.
        var dq = 0, dr = 0;
        final swDebt = Stopwatch()..start();
        for (var i = 1; i <= q.length; i++) {
          _cdb.reset();
          final all = repos.debts.getAll().cast<Map<String, Object?>>();
          final needle = q.substring(0, i);
          all.where((d) => '${d['patient_name']}'.contains(needle)).length;
          dq += _cdb.queries;
          dr += _cdb.rowsRead;
        }
        swDebt.stop();
        meas.add(Meas('الديون: بحثٌ بالنمط القديم (${q.length} أحرف)',
            swDebt.elapsedMicroseconds, dq, dr,
            note: 'قبل م225 — مسحٌ كاملٌ لكلِّ حرف'));

        // (ج-٢) **بعد م225**: قراءةٌ واحدةٌ مذكّرةٌ ثم تصفيةٌ في Dart لكلِّ
        //       حرف — وهو ما تفعله الشاشةُ فعلاً الآن عبر مزوّدٍ مذكّر.
        _cdb.reset();
        final swDebt2 = Stopwatch()..start();
        final cached = repos.debts.getAll().cast<Map<String, Object?>>();
        for (var i = 1; i <= q.length; i++) {
          final needle = q.substring(0, i);
          cached.where((d) => '${d['patient_name']}'.contains(needle)).length;
        }
        swDebt2.stop();
        meas.add(Meas('الديون: بحثٌ بعد التحفيظ (${q.length} أحرف)',
            swDebt2.elapsedMicroseconds, _cdb.queries, _cdb.rowsRead,
            note: 'بعد م225 — قراءةٌ واحدةٌ لا تتكرّر مع الحروف'));

        // (د) المواعيد: نمطُ التبويب الحقيقي.
        meas.add(measure('المواعيد (بناءُ الخريطة + الديون لكلِّ صف)', () {
          final appts = repos.appointments.getAll().cast<Map<String, Object?>>();
          final recs = repos.records.getAll().cast<Map<String, Object?>>();
          final pros = repos.prosthetics.getAll().cast<Map<String, Object?>>();
          final debts = repos.debts.getAll().cast<Map<String, Object?>>();
          final map = buildApptMap(
              appointments: appts, records: recs, prosthetics: pros);
          hasUnassignedClinic(appts);
          // البحثُ عن دَينِ المريض لكلِّ صفٍّ معروض — مصدرُ التربيعية.
          final day = map.keys.isEmpty
              ? <Map<String, Object?>>[]
              : map[map.keys.first]!;
          for (final r in day) {
            getPatientDebt(debts, '${r['name']}', phone: r['phone']);
          }
        }, note: 'أربعةُ مسوحٍ + getPatientDebt لكلِّ صف'));

        // (هـ) الأرباحُ الشهرية.
        final month = kM222End.substring(0, 7);
        meas.add(measure('الأرباحُ الشهرية ($month)', () {
          final recs = repos.records.getAll().cast<Map<String, Object?>>();
          final pros = repos.prosthetics.getAll().cast<Map<String, Object?>>();
          final debts = repos.debts.getAll().cast<Map<String, Object?>>();
          getMonthlyReport(recs, pros, debts, month, doctorPct);
        }));

        // (هـ-٢) **م229 — إعاداتُ بناءِ شاشة الأرباح.**
        //
        //  الشاشةُ تُعاد بناءً عند تبديلِ العرض (شهري/سنوي/كشف) ومنتقي
        //  الشهر والسنة وتغيّرِ العملة ومفتاحِ النسب — **ولا واحدةٌ منها
        //  تُغيّر صفاً**. وكانت كلُّ واحدةٍ تُعيد ثلاثةَ مسوحٍ كاملة.
        const rebuilds = 5;
        _cdb.reset();
        final swProfOld = Stopwatch()..start();
        for (var i = 0; i < rebuilds; i++) {
          final r = repos.records.getAll().cast<Map<String, Object?>>();
          final p5 = repos.prosthetics.getAll().cast<Map<String, Object?>>();
          final d5 = repos.debts.getAll().cast<Map<String, Object?>>();
          profitYears(r, p5);
          getMonthlyReport(r, p5, d5, month, doctorPct);
        }
        swProfOld.stop();
        meas.add(Meas('الأرباح: $rebuilds إعاداتِ بناء — قبل م229',
            swProfOld.elapsedMicroseconds, _cdb.queries, _cdb.rowsRead,
            note: 'ثلاثةُ مسوحٍ كاملةٍ لكلِّ إعادة'));

        _cdb.reset();
        final swProfNew = Stopwatch()..start();
        final pr = repos.records.getAll().cast<Map<String, Object?>>();
        final pp = repos.prosthetics.getAll().cast<Map<String, Object?>>();
        final pd = repos.debts.getAll().cast<Map<String, Object?>>();
        for (var i = 0; i < rebuilds; i++) {
          profitYears(pr, pp);
          getMonthlyReport(pr, pp, pd, month, doctorPct);
        }
        swProfNew.stop();
        meas.add(Meas('الأرباح: $rebuilds إعاداتِ بناء — بعد م229',
            swProfNew.elapsedMicroseconds, _cdb.queries, _cdb.rowsRead,
            note: 'قراءةٌ واحدةٌ مذكّرة'));

        // (و) الأرباحُ السنوية — اثنا عشرَ تقريراً شهرياً.
        meas.add(measure('الأرباحُ السنوية (12 شهراً)', () {
          final recs = repos.records.getAll().cast<Map<String, Object?>>();
          final pros = repos.prosthetics.getAll().cast<Map<String, Object?>>();
          final debts = repos.debts.getAll().cast<Map<String, Object?>>();
          profitYears(recs, pros);
          yearReport('2026',
              records: recs,
              prosthetics: pros,
              debts: debts,
              doctorPct: doctorPct,
              expensesOf: (m) => repos.expenses.monthExpenseTotals(m).total);
        }, note: 'يستدعي التقريرَ الشهريَّ 12 مرة'));

        // (ز) الأرشيف — **قبل م227**: كلُّ شهرٍ يمرّ على القوائم كاملةً.
        meas.add(measure('الأرشيف — قبل م227', () {
          final recs = repos.records.getAll().cast<Map<String, Object?>>();
          final pros = repos.prosthetics.getAll().cast<Map<String, Object?>>();
          final debts = repos.debts.getAll().cast<Map<String, Object?>>();
          for (final m in monthsOf(recs, pros)) {
            monthData(m, records: recs, prosthetics: pros, debts: debts);
          }
        }, note: 'monthData لكلِّ شهرٍ على القوائم الكاملة'));

        // **بعد م227**: قراءةٌ واحدةٌ تسلسلية ثم تجميعٌ واحدٌ بالشهر.
        meas.add(measure('الأرشيف — بعد م227', () {
          final recs = repos.records.getAll().cast<Map<String, Object?>>();
          final pros = repos.prosthetics.getAll().cast<Map<String, Object?>>();
          final debts = repos.debts.getAll().cast<Map<String, Object?>>();
          final rb = groupByMonth(recs);
          final pb = groupByMonth(pros);
          const empty = <Map<String, Object?>>[];
          for (final m in monthsOf(recs, pros)) {
            monthData(m,
                records: rb[m] ?? empty,
                prosthetics: pb[m] ?? empty,
                debts: debts);
          }
        }, note: 'كلُّ شهرٍ على دلوه وحده'));

        // (ز-٢) **عزلُ الجزء الحسابي**: القوائمُ مقروءةٌ سلفاً، فيُقاس
        //       المرورُ على الذاكرة وحدَه — وهو ما يغيّره م227 فعلاً.
        //       (وهو الجزءُ الذي ينمو ضرباً بعددِ الأشهر.)
        final ar = repos.records.getAll().cast<Map<String, Object?>>();
        final ap = repos.prosthetics.getAll().cast<Map<String, Object?>>();
        final ad = repos.debts.getAll().cast<Map<String, Object?>>();
        final aMonths = monthsOf(ar, ap);
        _cdb.reset();
        final swCalcOld = Stopwatch()..start();
        for (final m in aMonths) {
          monthData(m, records: ar, prosthetics: ap, debts: ad);
        }
        swCalcOld.stop();
        meas.add(Meas(
            'الأرشيف/حساب فقط — قبل م227 (${aMonths.length} أشهر)',
            swCalcOld.elapsedMicroseconds, 0, 0,
            note: 'مرورٌ على القوائم كاملةً لكلِّ شهر'));

        final swCalcNew = Stopwatch()..start();
        final rb2 = groupByMonth(ar);
        final pb2 = groupByMonth(ap);
        const empty2 = <Map<String, Object?>>[];
        for (final m in aMonths) {
          monthData(m,
              records: rb2[m] ?? empty2,
              prosthetics: pb2[m] ?? empty2,
              debts: ad);
        }
        swCalcNew.stop();
        meas.add(Meas(
            'الأرشيف/حساب فقط — بعد م227 (${aMonths.length} أشهر)',
            swCalcNew.elapsedMicroseconds, 0, 0,
            note: 'تجميعٌ واحدٌ ثم دلوٌ لكلِّ شهر'));

        // (ز-٣) **م228 — الفتحةُ الثانيةُ للأرشيف.**
        //
        //  ما يفعله المستخدمُ فعلاً: يفتح الأرشيفَ، يدخل شهراً، يرجع،
        //  يدخل آخر. كلُّ واحدةٍ كانت قراءةً كاملةً وحساباً لكلِّ الأشهر.
        //  وبعد م228 تُحسب مرةً لكلِّ **تغييرِ بيانات** — فالمحاكاةُ هنا:
        //  أربعُ فتحاتٍ متتالية بلا كتابةٍ بينها.
        const opens = 4;
        _cdb.reset();
        final swOpensOld = Stopwatch()..start();
        for (var i = 0; i < opens; i++) {
          final r = repos.records.getAll().cast<Map<String, Object?>>();
          final p3 = repos.prosthetics.getAll().cast<Map<String, Object?>>();
          final d3 = repos.debts.getAll().cast<Map<String, Object?>>();
          final rb3 = groupByMonth(r);
          final pb3 = groupByMonth(p3);
          const e3 = <Map<String, Object?>>[];
          for (final m in monthsOf(r, p3)) {
            monthData(m,
                records: rb3[m] ?? e3, prosthetics: pb3[m] ?? e3, debts: d3);
          }
        }
        swOpensOld.stop();
        meas.add(Meas('الأرشيف: $opens فتحاتٍ — قبل م228',
            swOpensOld.elapsedMicroseconds, _cdb.queries, _cdb.rowsRead,
            note: 'قراءةٌ وحسابٌ كاملان لكلِّ فتحة'));

        _cdb.reset();
        final swOpensNew = Stopwatch()..start();
        // الحسابُ مرةً واحدة (ما يفعله المزوّدُ المذكّر)…
        final r4 = repos.records.getAll().cast<Map<String, Object?>>();
        final p4 = repos.prosthetics.getAll().cast<Map<String, Object?>>();
        final d4 = repos.debts.getAll().cast<Map<String, Object?>>();
        final rb4 = groupByMonth(r4);
        final pb4 = groupByMonth(p4);
        const e4 = <Map<String, Object?>>[];
        final cachedMonths = <String, MonthData>{
          for (final m in monthsOf(r4, p4))
            m: monthData(m,
                records: rb4[m] ?? e4, prosthetics: pb4[m] ?? e4, debts: d4),
        };
        // …ثم الفتحاتُ التالية قراءةٌ من الذاكرة.
        var sink = 0.0;
        for (var i = 0; i < opens; i++) {
          for (final v in cachedMonths.values) {
            sink += v.total;
          }
        }
        expect(sink, greaterThanOrEqualTo(0));
        swOpensNew.stop();
        meas.add(Meas('الأرشيف: $opens فتحاتٍ — بعد م228',
            swOpensNew.elapsedMicroseconds, _cdb.queries, _cdb.rowsRead,
            note: 'حسابٌ واحدٌ ثم قراءةٌ من الذاكرة'));

        // (ح) إغلاقُ الوردية والطباعة.
        meas.add(measure('إغلاقُ الوردية / الطباعة', () {
          final recs = repos.records.getAll().cast<Map<String, Object?>>();
          final pros = repos.prosthetics.getAll().cast<Map<String, Object?>>();
          final debts = repos.debts.getAll().cast<Map<String, Object?>>();
          final rows = todayLedgerRows(recs, pros, debts);
          totalsWithAnalyses(ledgerTotals(rows), dayAnalysesTotals(recs));
        }));

        // (ط) أوّليّاتُ الوصول.
        meas.add(measure('getAll (السجلات)', () {
          repos.records.getAll();
        }));
        final someId = '${gen.rows['records']!.last['id']}';
        meas.add(measure('getById × 200', () {
          for (var i = 0; i < 200; i++) {
            repos.records.getById(someId);
          }
        }));
        meas.add(measure('getPage (صفحةٌ واحدة)', () {
          repos.records.getRecordsPage(limit: 50);
        }));
        meas.add(measure('الفرزُ والصفحُ في المرضى', () {
          repos.patients.getPatientsPage(limit: 50);
        }));

        // (ي) التجميعاتُ المالية على مستوى SQL.
        meas.add(measure('records.getMonthlyTotals', () {
          repos.records.getMonthlyTotals(month);
        }));
        meas.add(measure('prosthetics.getMonthlyTotals', () {
          repos.prosthetics.getMonthlyTotals(month);
        }));
        meas.add(measure('debts.getMonthlyTotals', () {
          repos.debts.getMonthlyTotals(month);
        }, note: 'LIKE على json_extract — مسحٌ مضمون'));
        meas.add(measure('expenses.monthExpenseTotals', () {
          repos.expenses.monthExpenseTotals(month);
        }));
        meas.add(measure('المواعيدُ القادمة', () {
          repos.appointments.getUpcoming(50);
        }));

        // كلُّ قياسٍ يجب أن يكون قد نُفِّذ فعلاً.
        expect(meas.length, greaterThan(14));
      });

      test('٥ — خططُ التنفيذ: أين مسحُ الجدولِ الكامل', () {
        final month = kM222End.substring(0, 7);
        final upper = '${month.substring(0, 4)}-'
            '${(int.parse(month.substring(5)) + 1).toString().padLeft(2, '0')}-01';
        final oc = real.ownerClause();
        final plans = <String, String>{
          'records.getByMonth': _planOf(
              real,
              'SELECT * FROM records WHERE _deleted = 0 '
                  'AND date >= ? AND date < ?${oc.sql} ORDER BY date DESC',
              ['$month-01', upper, ...oc.params]),
          'records.getAll': _planOf(real,
              'SELECT * FROM records WHERE _deleted = 0${oc.sql}', oc.params),
          'records.getByPatient': _planOf(
              real,
              'SELECT * FROM records WHERE _deleted = 0 '
                  'AND patient_name = ?${oc.sql} ORDER BY date DESC',
              ['محمد', ...oc.params]),
          'debts.getMonthlyTotals (قبل م225 — LIKE)': _planOf(
              real,
              "SELECT COUNT(*) AS cnt FROM debts WHERE _deleted = 0 "
                  "AND status != 'paid' "
                  "AND IFNULL(json_extract(data,'\$.date'), '') LIKE ?"
                  '${oc.sql}',
              ['$month%', ...oc.params]),
          'debts.getMonthlyTotals (بعد م225 — نطاق)': _planOf(
              real,
              "SELECT COUNT(*) AS cnt FROM debts WHERE _deleted = 0 "
                  "AND status != 'paid' "
                  "AND json_extract(data,'\$.date') >= ? "
                  "AND json_extract(data,'\$.date') < ?"
                  '${oc.sql}',
              ['$month-01', upper, ...oc.params]),
          'debts.getUnpaidDebts': _planOf(
              real,
              "SELECT * FROM debts WHERE _deleted = 0 AND status != 'paid'"
                  '${oc.sql} ORDER BY updated_at DESC',
              oc.params),
          'patients.searchByName(LIKE)': _planOf(
              real,
              'SELECT * FROM patients WHERE _deleted = 0 '
                  'AND name LIKE ?${oc.sql} ORDER BY last_visit DESC',
              ['%محمد%', ...oc.params]),
          'appointments.getByDateRange': _planOf(
              real,
              'SELECT * FROM appointments WHERE _deleted = 0 '
                  'AND date >= ? AND date <= ?${oc.sql} '
                  'ORDER BY date ASC, time ASC',
              ['$month-01', '$month-28', ...oc.params]),
          'expenses.getByMonth': _planOf(
              real,
              'SELECT * FROM expenses WHERE _deleted = 0 '
                  'AND date >= ? AND date < ?${oc.sql} '
                  'ORDER BY date DESC, created_at DESC',
              ['$month-01', upper, ...oc.params]),
          'prosthetics.getByMonth': _planOf(
              real,
              'SELECT * FROM prosthetics WHERE _deleted = 0 '
                  'AND date >= ? AND date < ?${oc.sql} ORDER BY date DESC',
              ['$month-01', upper, ...oc.params]),
        };
        scaleOut['query_plans'] = plans;
        // مسحُ الجدول في استعلامٍ شهريٍّ مفهرسٍ انحدارٌ حقيقي.
        expect(plans['records.getByMonth']!.toUpperCase(),
            contains('IDX_RECORDS_DATE'),
            reason: 'مكسبُ م216 يجب أن يبقى قائماً عند $scale صف');
      });

      test('٦ — ضريبةُ التشفير: نفسُ البيانات بلا SQLCipher', () {
        final t2 = Directory.systemTemp.createTempSync('m222_plain_');
        final plain = LocalDb.open(p.join(t2.path, 'plain.db'));
        plain.setOwnerUid(_ownerUid);
        try {
          for (final e in gen.rows.entries) {
            seedRaw(plain, e.key, e.value);
          }
          plain.db.execute('ANALYZE');
          final r2 = Repositories(plain);
          final month = kM222End.substring(0, 7);
          final sw = Stopwatch()..start();
          r2.records.getAll();
          r2.records.getMonthlyTotals(month);
          sw.stop();
          final swEnc = Stopwatch()..start();
          repos.records.getAll();
          repos.records.getMonthlyTotals(month);
          swEnc.stop();
          scaleOut['cipher_tax'] = {
            'plain_ms': (sw.elapsedMicroseconds / 1000).toStringAsFixed(1),
            'encrypted_ms':
                (swEnc.elapsedMicroseconds / 1000).toStringAsFixed(1),
          };
        } finally {
          plain.close();
          t2.deleteSync(recursive: true);
        }
      });
    });
  }
}
