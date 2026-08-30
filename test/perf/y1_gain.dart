/// ي-1 — **قياسُ المكسب الفعليِّ للمالك** بعد الوصل، بالشكل الصحيح.
///
/// ## لماذا هذا الملفُّ لازم
///
/// كلُّ إثباتاتِ م279…م281 أثبتت **الصحّة** (صفرُ فرقٍ ماليّ) — ولم تُثبت
/// **المكسب**. والمالكُ لا يرى «صفرَ فرق»، يرى الشاشةَ تفتح أو تتأخّر.
/// فهذا القياسُ يجيب سؤالَه: **بكم صار أسرع، وماذا يعني بعد عشر سنين؟**
///
/// ## وبالشكل الصحيح لا بالعيّنة المضغوطة
///
/// درسُ ي-0: مولّدُ م222 يضغط كلَّ الصفوف في **أربعة أشهر**، فيُبخِس المكسبَ
/// نحو 400 ضعفاً. فهذا القياسُ يوزّع الصفوفَ على **120 شهراً** — أي «عيادةٌ
/// حجمُها الشهريُّ ثابتٌ وعمرُها عشرُ سنين»، وهو السؤالُ الحقيقيّ.
///
///     flutter test --no-pub test/perf/y1_gain.dart
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/finance/profits_logic.dart';
import 'package:dental_clinic_flutter/features/finance/treasury_logic.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../finance/money_db_fixture.dart' show seedRawRows;
import 'm222_data.dart' hide JMap;

typedef JMap = Map<String, Object?>;

const _ownerUid = 'y1-gain-owner';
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

void main() {
  test('ي-1 — المكسبُ المقيس بشكل العشر سنين', () {
    final tmp = Directory.systemTemp.createTempSync('y1_gain_');
    final db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'),
        encryptionKey: 'a' * 64);
    db.setOwnerUid(_ownerUid);
    final repos = Repositories(db);

    // 100 ألفَ صفٍّ موزَّعةً على 120 شهراً — «عشرُ سنين بحجمٍ شهريٍّ ثابت».
    final gen = M222Generator(total: 100000).build();
    for (final e in gen.rows.entries) {
      for (final r in e.value) {
        r['owner_uid'] = _ownerUid;
      }
      seedRawRows(db, e.key, e.value.cast<JMap>());
    }
    for (final t in ['records', 'prosthetics']) {
      db.db.execute('''
UPDATE $t SET date = printf('%04d-%02d-%02d',
  2017 + ((rowid % 120) / 12),
  1 + ((rowid % 120) % 12),
  1 + (rowid % 28))
''');
    }
    db.db.execute('ANALYZE');

    const month = '2026-06';
    final inMonth = db
        .query('SELECT COUNT(*) c FROM records '
            "WHERE date LIKE '$month%' AND _deleted = 0")
        .first['c'];
    final totalRecs =
        db.query('SELECT COUNT(*) c FROM records WHERE _deleted = 0')
            .first['c'];

    // ── المسارُ القديم: ثلاثةُ مسوحٍ كاملةٍ ثم التجميعُ في Dart ──────────
    final oldTreasury = _timeMedian(() {
      final r = repos.records.getAll().cast<JMap>();
      final pr = repos.prosthetics.getAll().cast<JMap>();
      final d = repos.debts.getAll().cast<JMap>();
      treasuryTotals(
          TreasurySlice(month, records: r, prosthetics: pr, debts: d));
    });
    final oldProfits = _timeMedian(() {
      final r = repos.records.getAll().cast<JMap>();
      final pr = repos.prosthetics.getAll().cast<JMap>();
      final d = repos.debts.getAll().cast<JMap>();
      getMonthlyReport(r, pr, d, month, 50);
    });

    // ── المسارُ الجديد: صفوفُ الشهر من الفهرس · والديونُ كاملة ──────────
    final newTreasury = _timeMedian(() {
      final r = repos.records.getForMonth(month).cast<JMap>();
      final pr = repos.prosthetics.getForMonth(month).cast<JMap>();
      final d = repos.debts.getAll().cast<JMap>();
      treasuryTotals(
          TreasurySlice(month, records: r, prosthetics: pr, debts: d));
    });
    final newProfits = _timeMedian(() {
      final r = repos.records.getForMonth(month).cast<JMap>();
      final pr = repos.prosthetics.getForMonth(month).cast<JMap>();
      final d = repos.debts.getAll().cast<JMap>();
      getMonthlyReport(r, pr, d, month, 50);
    });

    // ── وقائمةُ السنوات: مسحٌ كاملٌ مقابل DISTINCT ────────────────────
    final oldYears = _timeMedian(() {
      profitYears(repos.records.getAll().cast<JMap>(),
          repos.prosthetics.getAll().cast<JMap>());
    });
    final newYears = _timeMedian(() {
      <String>{
        ...repos.records.distinctYears(),
        ...repos.prosthetics.distinctYears(),
      };
    });

    // ── وأين يبقى الزمنُ بعد الوصل؟ ─────────────────────────────────
    //
    // 🔴 سؤالٌ لازمٌ للأمانة: التسريعُ ليس لانهائياً، وله **سقفٌ مقصود**.
    // الديونُ تُقرأ كاملةً بقرار المالك («لا تُبرَّد أبداً») — فهي أرضيةُ
    // الزمن التي لا ينزل تحتها ي-1. وقياسُها يفصل «ما كسبناه» عن «ما
    // اختَرنا ألّا نمسّه».
    final debtsOnly = _timeMedian(() {
      repos.debts.getAll();
    });
    final monthRowsOnly = _timeMedian(() {
      repos.records.getForMonth(month);
      repos.prosthetics.getForMonth(month);
    });

    // 🔴 **وهل يمكن خفضُ الأرضية بلا تبريدِ دَينٍ واحد؟**
    //
    // الديونُ تُقرأ لسببين: مراجعةٌ **بالمعرّف** (`isProsDebtPay`) وحسابُ
    // المتبقّي. ولا واحدٌ منهما يحتاج **كتلةَ `data` JSON** — أضخمَ ما في
    // الصف. فالقراءةُ النحيفة (البند ي-2) تخفض الأرضيةَ **بلا استثناءِ
    // دَينٍ واحدٍ من الحساب** — أي بلا مساسٍ بقاعدة المالك إطلاقاً.
    // وهذا القياسُ يقول بكم، فيكون قرارُ ي-2 برقمٍ لا بتقدير.
    const leanDebtCols = 'id, patient_name, total_amount, paid_amount, '
        'remaining, status';
    final debtsLean = _timeMedian(() {
      db.query('SELECT $leanDebtCols FROM debts WHERE _deleted = 0');
    });

    final bar = '═' * 74;
    stdout.writeln('\n$bar');
    stdout.writeln('ي-1 · شكلُ العشر سنين · $totalRecs صفَّ سجلاتٍ على '
        '120 شهراً · صفوفُ الشهر: $inMonth');
    stdout.writeln('─' * 74);
    stdout.writeln('العملية'.padRight(26) +
        'قديم'.padLeft(12) +
        'جديد'.padLeft(12) +
        'التسريع'.padLeft(12));
    stdout.writeln('─' * 74);
    void row(String name, int o, int n) => stdout.writeln(name.padRight(26) +
        '${_ms(o)} مث'.padLeft(12) +
        '${_ms(n)} مث'.padLeft(12) +
        '×${(o / n).toStringAsFixed(1)}'.padLeft(12));
    row('الخزينة (شهر)', oldTreasury, newTreasury);
    row('الأرباح (شهر)', oldProfits, newProfits);
    row('قائمةُ السنوات', oldYears, newYears);
    stdout.writeln('─' * 74);
    stdout.writeln('وأرضيةُ الزمن الباقية (بقرار المالك: الديونُ لا تُبرَّد):');
    stdout.writeln('  قراءةُ الديون كاملةً   : ${_ms(debtsOnly)} مث '
        '(${(debtsOnly * 100 / newProfits).toStringAsFixed(0)}% من الزمن '
        'الجديد)');
    stdout.writeln('  صفوفُ الشهر بالفهرس   : ${_ms(monthRowsOnly)} مث');
    stdout.writeln('─' * 74);
    stdout.writeln('وهل تُخفض الأرضيةُ بلا تبريدِ دَين؟ (يخصُّ قرارَ ي-2):');
    stdout.writeln('  الديونُ كاملةً بكتلة JSON : ${_ms(debtsOnly)} مث');
    stdout.writeln('  الديونُ بأعمدةٍ نحيفةٍ فقط : ${_ms(debtsLean)} مث '
        '⇒ ×${(debtsOnly / debtsLean).toStringAsFixed(1)}');
    stdout.writeln(bar);

    // حارسٌ واحدٌ فقط: المكسبُ حقيقيٌّ لا هامشيّ. والبوّابةُ فضفاضةٌ عمداً
    // (§17-٤ «نعدّ ولا نوقّت») كي لا ترفرف على حاويةٍ مشتركة.
    expect(newTreasury * 2 < oldTreasury, isTrue,
        reason: 'الخزينة: لا مكسبَ يُذكر — راجعِ الفهرسَ والمدى');
    expect(newProfits * 2 < oldProfits, isTrue,
        reason: 'الأرباح: لا مكسبَ يُذكر');

    db.close();
    tmp.deleteSync(recursive: true);
  }, timeout: const Timeout(Duration(minutes: 30)));
}
