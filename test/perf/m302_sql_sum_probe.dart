/// م302/ي-1ب — **المرحلةُ ٦**: هل بقيَ مكسبٌ في «الجمعِ داخلَ SQL»؟
///
/// ## لماذا يُقاس قبل أن يُبنى
///
/// الخارطةُ تصف ي-1 بأنه «الأكبرُ والأأمن»، وحُجّتُها المكتوبةُ: «اليوم تُسحب
/// 8,510 صفوفٍ إلى الذاكرة لعرضِ مجموعِ شهر». **وتلك الحجّةُ سقط نصفُها
/// الأول**: م279…م282 قصّرت القراءةَ على الشهر، وم288 فعّلتها. فما يُسحب
/// اليوم **شهرٌ واحدٌ لا 8,510 صفّاً**. فالسؤالُ ليس «هل SQL أسرعُ من Dart»
/// بل: **كم بقيَ من المكسب بعد أن صار المدخلُ شهراً واحداً؟**
///
/// ## وبالشكل الصحيح — لا بالشهر المنتفخ
///
/// 🔴 درسُ ي-0: مولّدُ م222 يضغط كلَّ الصفوف في أربعة أشهر. فلو قِستُ على
/// «أكثفِ شهرٍ» فيه لقِستُ شهراً فيه آلافُ الصفوف، وهو **تحاملٌ لصالحِ
/// البناء**: ينفخ كلفةَ الجمع في Dart فيجعل SQL تبدو ضرورةً. فهذا القياسُ
/// يوزّع الصفوفَ على **120 شهراً** كما فعل ي-1 — أي شهرٌ بحجمه الحقيقيّ.
///
/// وأقيس **حجمَين**: شهرَ العيادةِ العاديّة، وشهرَ مركزٍ كبيرٍ (×10) — لأن
/// المالكَ ذكر «المراكزُ الكبيرة» صريحاً في هدفه.
///
/// ## 🔴 وثمنُ البند معروفٌ سلفاً — فالمكسبُ يجب أن يستحقّه
///
/// `getMonthlyReport` تحسب حقولاً ماليّةً بدلالاتٍ لا تُختصر:
///
///   • النِّسبةُ المجمَّدةُ في الصفِّ تسبق النسبةَ الحيّة (`_rateSnapshot`).
///   • م101 — الإيرادُ على **يوم وصولِ المال** (`incomeDate`) لا `date`.
///   • تصنيفُ دفعاتِ الديون وربطُها بأصولها العابرةِ للشهور (م157/م267).
///   • واستثناءُ «مراجعة» (توثيقٌ لا مال — م253) والتحاليل (معزولةٌ — م168).
///
/// وكتابةُ ذلك في SQL تُنشئ **مصدرَ حقيقةٍ ثانياً لأرقامٍ مالية** — وهو
/// **بعينه** سببُ إسقاطِ ي-2 (م284) ورفضِ تجميعِ قائمة المرضى (م290). فلا
/// يُنقض هذا المبدأُ إلا بمكسبٍ يستحقّه، ولا يُعرف إلا بالقياس.
///
///     flutter test --no-pub test/perf/m302_sql_sum_probe.dart
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/finance/profits_logic.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../finance/money_db_fixture.dart' show seedRawRows;
import 'm222_data.dart' hide JMap;

typedef JMap = Map<String, Object?>;

const _reps = 5;

int _median(List<int> xs) {
  final s = xs.toList()..sort();
  return s[s.length ~/ 2];
}

int _timeMedian(void Function() body) => _median([
      for (var i = 0; i < _reps; i++)
        (() {
          final sw = Stopwatch()..start();
          body();
          sw.stop();
          return sw.elapsedMicroseconds;
        })(),
    ]);

String _ms(int us) => (us / 1000).toStringAsFixed(1);

/// نتيجةُ قياسٍ واحدٍ لحجمٍ واحد.
class _Shape {
  _Shape(this.label, this.totalRecs, this.monthRecs, this.read, this.agg,
      this.sqlCeiling, this.debtsOnly);
  final String label;
  final int totalRecs, monthRecs, read, agg, sqlCeiling, debtsOnly;
  int get total => read + agg;
}

const _month = '2026-06';

/// يُنصِّب قاعدةً بـ[total] صفّاً موزَّعةً على 120 شهراً، ويقيس.
_Shape _measure(String label, int total) {
  final uid = 'm302-$total';
  final tmp = Directory.systemTemp.createTempSync('m302_');
  final db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'),
      encryptionKey: 'a' * 64);
  db.setOwnerUid(uid);
  final repos = Repositories(db);

  final gen = M222Generator(total: total).build();
  for (final e in gen.rows.entries) {
    for (final r in e.value) {
      r['owner_uid'] = uid;
    }
    seedRawRows(db, e.key, e.value.cast<JMap>());
  }
  // نفسُ توزيعِ ي-1 حرفاً بحرف: عشرُ سنين بحجمٍ شهريٍّ ثابت.
  for (final t in ['records', 'prosthetics']) {
    db.db.execute('''
UPDATE $t SET date = printf('%04d-%02d-%02d',
  2017 + ((rowid % 120) / 12),
  1 + ((rowid % 120) % 12),
  1 + (rowid % 28))
''');
  }
  db.db.execute('ANALYZE');

  final totalRecs =
      db.query('SELECT COUNT(*) c FROM records WHERE _deleted = 0')
          .first['c'] as int;
  final monthRecs = db
      .query("SELECT COUNT(*) c FROM records "
          "WHERE _deleted = 0 AND date LIKE '$_month%'")
      .first['c'] as int;

  const pct = 50;

  // ── أ) المسارُ القائم اليوم (بعد م288): قراءةٌ مقصورةٌ ثم جمعٌ في Dart ──
  final read = _timeMedian(() {
    repos.records.getForMonth(_month);
    repos.prosthetics.getForMonth(_month);
    repos.debts.getAll();
  });
  final debtsOnly = _timeMedian(() => repos.debts.getAll());

  final recs = repos.records.getForMonth(_month).cast<JMap>();
  final pros = repos.prosthetics.getForMonth(_month).cast<JMap>();
  final dbts = repos.debts.getAll().cast<JMap>();
  final agg =
      _timeMedian(() => getMonthlyReport(recs, pros, dbts, _month, pct));

  // ── ب) وسقفُ «الجمعِ في SQL»: مجاميعُ خامٌّ بلا أيٍّ من الدلالات ───────
  //
  // 🔴 **سقفٌ متفائلٌ لا تصميم**: يجمع المبالغَ بلا لقطةِ نسبةٍ، ولا
  // `incomeDate`، ولا تصنيفِ دفعاتِ ديون، ولا استثناءِ «مراجعة»/التحاليل،
  // ولا ربطِ دَينٍ عابرٍ للشهور. فالتصميمُ الحقيقيُّ **أبطأُ من هذا الرقم
  // حتماً** — ويُقارن به ليُعرف أنّ **حتى السقفَ** لا يستحقّ الثمن.
  const toExcl = '2026-07';
  final sqlCeiling = _timeMedian(() {
    db.query(
        "SELECT COUNT(*) n, "
        "  SUM(COALESCE(json_extract(data, '\$.amount'), 0)) a, "
        "  SUM(COALESCE(json_extract(data, '\$.paid'), 0)) p "
        'FROM records WHERE _deleted = 0 AND date >= ? AND date < ?',
        [_month, toExcl]);
    db.query(
        "SELECT COUNT(*) n, "
        "  SUM(COALESCE(json_extract(data, '\$.total'), 0)) t, "
        "  SUM(COALESCE(json_extract(data, '\$.labValue'), 0)) l "
        'FROM prosthetics WHERE _deleted = 0 AND date >= ? AND date < ?',
        [_month, toExcl]);
  });

  db.close();
  tmp.deleteSync(recursive: true);
  return _Shape(
      label, totalRecs, monthRecs, read, agg, sqlCeiling, debtsOnly);
}

void main() {
  test('م302 — ما بقيَ من مكسبِ الجمعِ في SQL بعد تقصيرِ القراءة', () {
    final shapes = [
      _measure('عيادةٌ عاديةٌ · عشرُ سنين', 20000),
      _measure('مركزٌ كبيرٌ ×5 · عشرُ سنين', 100000),
    ];

    final bar = '═' * 78;
    stdout.writeln('\n$bar');
    stdout.writeln('م302 · الجمعُ في SQL — ما بقيَ منه بعد م288 · '
        'الشهرُ المقيس $_month');
    stdout.writeln(bar);

    for (final s in shapes) {
      stdout.writeln('\n▸ ${s.label} · ${s.totalRecs} صفَّ سجلٍّ · '
          'وفي الشهر ${s.monthRecs}');
      stdout.writeln('─' * 78);
      void row(String n, int us) => stdout.writeln('  ${n.padRight(38)}'
          '${_ms(us)} مث'.padLeft(12) +
          '${(us * 100 / s.total).toStringAsFixed(0)}%'.padLeft(8));
      row('القراءةُ المقصورة (منها الديونُ كاملةً)', s.read);
      row('  ↳ الديونُ وحدَها — أرضيةٌ بقرار المالك', s.debtsOnly);
      row('الجمعُ في Dart (الحقولُ بدلالاتها)', s.agg);
      stdout.writeln('  ${'⇒ زمنُ الشاشة كلُّه'.padRight(38)}'
          '${_ms(s.total)} مث'.padLeft(12));
      stdout.writeln('─' * 78);
      stdout.writeln('  ${'سقفُ SQL (خامٌّ بلا دلالات)'.padRight(38)}'
          '${_ms(s.sqlCeiling)} مث'.padLeft(12));
      final gain = s.agg - s.sqlCeiling;
      final pctOfScreen = gain * 100 / s.total;
      stdout.writeln('  ${'⇒ أقصى ما يُوفَّر (سقفٌ لا يُنال)'.padRight(38)}'
          '${_ms(gain)} مث'.padLeft(12) +
          '${pctOfScreen.toStringAsFixed(0)}%'.padLeft(8));
    }

    stdout.writeln('\n$bar');
    stdout.writeln('🔴 والثمنُ مقابلَ ذلك: مصدرُ حقيقةٍ ثانٍ للأرقامِ المالية');
    stdout.writeln('   (لقطةُ النسبة · incomeDate · تصنيفُ دفعاتِ الديون · '
        'استثناءُ المراجعة والتحاليل)');
    stdout.writeln('   وهو بعينه سببُ إسقاطِ ي-2 (م284) ورفضِ تجميعِ '
        'القائمة (م290).');
    stdout.writeln(bar);

    for (final s in shapes) {
      expect(s.monthRecs, greaterThan(0),
          reason: 'م302 — الشهرُ المقيس فارغٌ: التوزيعُ لم يُطبَّق '
              '(${s.label})');
    }
  }, timeout: const Timeout(Duration(minutes: 30)));
}
