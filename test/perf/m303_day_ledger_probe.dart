/// م303/ي-9 — **المرحلةُ ٧**: دفترُ اليوم يقرأ عشرَ سنين ليعرض **يوماً**.
///
/// ## ما وجده تدقيقُ المرحلة ٧ (وقلبَ شكلَ البند)
///
/// ي-9 مكتوبٌ في الخارطة «نافذةٌ في الذاكرة: الهاتف 180 يوماً · الكمبيوتر
/// سنتان». وقبل بنائه جردتُ **من يقرأ الجدولَ كاملاً عند فتح الشاشة**
/// فظهر ما لم تكن الخارطةُ تعرفه:
///
/// 🔴 **`moneyTablesProvider` — القراءةُ الكاملةُ — ما زال يُراقَب على مسارِ
/// الفتح في ثلاثةَ عشرَ شاشة**، والمفتاحُ `scopedMonthReads` **لا يحكمه**:
/// إنما يحكم مزوّدَي الشهر/المدى وحدَهما. فمكاسبُ م279…م302 مقصورةٌ على
/// الأرباح والخزينة، وكلُّ شاشةٍ أخرى ما زالت تحمل الجداولَ الثلاثةَ كلَّها.
///
/// ## 🔴 ولماذا لا تُوضع «نافذةٌ» على ذلك المزوّد المشترك
///
/// لأن ثلاثاً من الشاشاتِ الثلاثةَ عشرَ **تُلزمها القاعدةُ بالكمال**:
///
///   • **ملفُّ المريض** — وهو **طلبُ المالك الأولُ نصّاً**: «الأطباءُ
///     لإمكانية معرفة سجلِّ كلِّ مريضٍ حتى بعد سنوات». فنافذةٌ هنا تُخفي
///     تاريخَ المريض **صامتةً** — أي تنقض الهدفَ الذي بُني له البند.
///   • **الديون** — قرارُ المالك: «لا تُبرَّد أبداً».
///   • **كشفُ الحساب** — رقمٌ ماليٌّ تراكميّ.
///
/// ⇒ فالنافذةُ على مزوّدٍ **مشتركٍ** بين هؤلاء وغيرِهم تُنقص رقماً أو
/// تاريخاً بلا أن يظهر شيء. **والصوابُ قراءةٌ مقصورةٌ لكلِّ شاشةٍ على حِدة،
/// دقيقةً لا نافذةً** — كما فعل م279 بالأرباح.
///
/// ## وأصلحُ شاشةٍ للبدء: **دفترُ اليوم**
///
/// يعرض **يوماً واحداً**، ويقرأ **كلَّ شيء**. وهو الشاشةُ الرئيسيةُ في
/// المكتب (`home_desktop`) وشاشةُ دخلِ اليوم في الهاتف
/// (`daily_income_screen`) ⇒ **توأمٌ** كما تُلزم §17-٣.
///
/// ### 🔴 والفخُّ الموثَّقُ سلفاً: يومُ الاحتساب ليس `date`
///
/// م101: `effDay(r) = incomeDate ?? date`. ولذلك حذّر م279 نصّاً: «هذه
/// الدالّةُ لمساراتِ الشهر وحدَها، **ولا تُستعمل لدفتر اليوم** وإلا اختفى
/// مبلغٌ وصل في شهرٍ وسُجّل في آخر».
///
/// فالقراءةُ المقصورةُ هنا **`date = اليوم` أو `incomeDate = اليوم`** — وهي
/// **مجموعةٌ أوسعُ** من `effDay == اليوم` لا أضيقُ منها:
///
///   | الصف | يُلتقَط بـ | وحكمُ Dart بعدها |
///   |---|---|---|
///   | `date=اليوم` بلا `incomeDate` | الشرطُ الأول | يدخل ✓ |
///   | `date=س` و`incomeDate=اليوم` | الشرطُ الثاني | يدخل ✓ |
///   | `date=اليوم` و`incomeDate=ص` | الشرطُ الأول | **يُستبعد** في Dart ✓ |
///
/// ⇒ **SQL يُضيّق، وDart يحكم** — نفسُ مبدأ م291 حرفياً. فلا حكمَ ينتقل إلى
/// الاستعلام، ولا صفَّ لازمٌ يسقط.
///
/// ### والديونُ مُغلقةٌ بنفسِ برهانِ م302
///
/// دفترُ اليوم لا يلمس الديونَ إلا بثلاثِ خرائطَ **بحثاً بمفتاح**، ومفاتيحُها
/// كلُّها من صفوفِ اليوم: `debtById[r['debtId']]` · `debtByRecord[r['id']]` ·
/// `debtByPros[p['id']]`.
///
///     flutter test --no-pub test/perf/m303_day_ledger_probe.dart
library;

import 'dart:io';

import 'package:dental_clinic_flutter/core/utils/js_compat.dart'
    show getCurrentDate;
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/records/home_logic.dart';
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

void main() {
  test('م303 — دفترُ اليوم: يومٌ واحدٌ بدل عشرِ سنين', () {
    final tmp = Directory.systemTemp.createTempSync('m303_');
    final db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'),
        encryptionKey: 'a' * 64);
    const uid = 'm303-owner';
    db.setOwnerUid(uid);
    final repos = Repositories(db);

    final gen = M222Generator(total: 100000).build();
    for (final e in gen.rows.entries) {
      for (final r in e.value) {
        r['owner_uid'] = uid;
      }
      seedRawRows(db, e.key, e.value.cast<JMap>());
    }

    // شكلُ العشر سنين (نفسُ توزيعِ ي-1)، ثم **يومُ اليوم** يُملأ بحجمٍ
    // واقعيّ: العيادةُ المرجعيةُ تنمو ~152 صفّاً/شهر ⇒ نحو 7 في اليوم.
    // ونُسخّي فنجعلها 40 — أسوأَ حالةٍ ليوم مزدحم.
    final today = getCurrentDate();
    for (final t in ['records', 'prosthetics']) {
      db.db.execute('''
UPDATE $t SET date = printf('%04d-%02d-%02d',
  2017 + ((rowid % 120) / 12),
  1 + ((rowid % 120) % 12),
  1 + (rowid % 28))
''');
      db.db.execute(
          "UPDATE $t SET date = ? WHERE rowid % 1000 < 20", [today]);
    }
    // وحالةُ م101 الحقيقية: صفوفٌ تاريخُها قديمٌ ووصل مالُها اليوم.
    db.db.execute(
        "UPDATE records SET data = json_set(data, '\$.incomeDate', ?) "
        'WHERE rowid % 1000 = 500',
        [today]);
    db.db.execute('ANALYZE');

    final totalRecs =
        db.query('SELECT COUNT(*) c FROM records WHERE _deleted = 0')
            .first['c'] as int;

    // ── أ) المسارُ القائم: الجداولُ الثلاثةُ كاملةً ثم البناءُ في Dart ──
    final fullRead = _timeMedian(() {
      repos.records.getAll();
      repos.prosthetics.getAll();
      repos.debts.getAll();
    });
    final allR = repos.records.getAll().cast<JMap>();
    final allP = repos.prosthetics.getAll().cast<JMap>();
    final allD = repos.debts.getAll().cast<JMap>();
    final fullBuild = _timeMedian(() => todayLedgerRows(allR, allP, allD));
    final truth = todayLedgerRows(allR, allP, allD);

    // ── ب) المسارُ المقصور: صفوفُ اليوم (مجموعةٌ أوسعُ) + ديونُ مفاتيحِها ──
    //
    // 🔴 ولا فهرسَ يُنشأ هنا: أضافتها الهجرةُ (م303/6.8)، فيُقاس على ما
    // يُشحن فعلاً لا على فهرسٍ من صنعِ المسبار. وبنفسِ دوالِّ المستودع
    // التي يناديها المزوّدُ — لا SQL موازٍ قد يفترق عن الشحن.
    var scopedRecs = 0, scopedPros = 0, scopedDebts = 0;
    late List<LedgerRow> got;
    final scopedTotal = _timeMedian(() {
      final r = repos.records.getForIncomeDay(today).cast<JMap>();
      final q = repos.prosthetics.getForIncomeDay(today).cast<JMap>();
      final d = repos.debts
          .getByIdsInTableOrder({
            for (final x in r)
              if (x['debtId'] != null) '${x['debtId']}',
            ...repos.debts.getIdsByJsonFieldIn(
                'recordId', [for (final x in r) '${x['id']}']),
            ...repos.debts.getIdsByJsonFieldIn(
                'prostheticId', [for (final x in q) '${x['id']}']),
          })
          .cast<JMap>();
      scopedRecs = r.length;
      scopedPros = q.length;
      scopedDebts = d.length;
      got = todayLedgerRows(r, q, d);
    });

    final fullTotal = fullRead + fullBuild;
    final bar = '═' * 78;
    stdout.writeln('\n$bar');
    stdout.writeln('م303 · دفترُ اليوم · $totalRecs صفَّ سجلٍّ على 120 شهراً '
        '· اليومُ $today');
    stdout.writeln('─' * 78);
    stdout.writeln('  ${'أ) الجداولُ الثلاثةُ كاملةً'.padRight(38)}'
        '${_ms(fullRead)} مث'.padLeft(14));
    stdout.writeln('  ${'   ثم بناءُ صفوفِ اليوم في Dart'.padRight(38)}'
        '${_ms(fullBuild)} مث'.padLeft(14));
    stdout.writeln('  ${'⇒ زمنُ الشاشة كلُّه'.padRight(38)}'
        '${_ms(fullTotal)} مث'.padLeft(14));
    stdout.writeln('─' * 78);
    stdout.writeln('  ${'ب) صفوفُ اليوم + ديونُ مفاتيحِها'.padRight(38)}'
        '${_ms(scopedTotal)} مث'.padLeft(14));
    stdout.writeln('  ${'⇒ التسريع'.padRight(38)}'
        '×${(fullTotal / scopedTotal).toStringAsFixed(1)}'.padLeft(14));
    stdout.writeln('─' * 78);
    stdout.writeln('  الصفوفُ في الذاكرة: سجلات $scopedRecs · تركيبات '
        '$scopedPros · ديون $scopedDebts '
        '(بدل ${allR.length} · ${allP.length} · ${allD.length})');
    stdout.writeln('─' * 78);
    stdout.writeln('  صفوفُ الدفتر — الكامل ${truth.length} · '
        'المقصور ${got.length}');
    stdout.writeln(bar);

    // 🔴 الحارسُ الحاسم: **نفسُ الصفوف حرفياً** — لا صفٌّ زائدٌ ولا ناقص.
    expect(got.length, truth.length,
        reason: '🔴 عددُ صفوفِ دفتر اليوم اختلف ⇒ دخلُ يومٍ ناقصٌ أو مكرَّر');
    expect(truth.length, greaterThan(0),
        reason: 'دفترٌ فارغٌ لا يُثبت شيئاً — راجعْ تعبئةَ اليوم');
    for (var i = 0; i < truth.length; i++) {
      final a = truth[i], b = got[i];
      expect(b.id, a.id, reason: 'ترتيبُ الصفِّ $i اختلف');
      expect(b.value, a.value, reason: 'القيمةُ في الصفِّ $i (${a.name})');
      expect(b.paid, a.paid, reason: 'المدفوعُ في الصفِّ $i (${a.name})');
      expect(b.remaining, a.remaining,
          reason: 'المتبقّي في الصفِّ $i (${a.name})');
      expect(b.payment, a.payment, reason: 'طريقةُ الدفع في الصفِّ $i');
    }

    // وحارسُ فخِّ م101 تحديداً: صفٌّ تاريخُه قديمٌ ومالُه وصل اليوم **موجود**.
    final lateMoney = db.query(
        "SELECT COUNT(*) c FROM records WHERE _deleted = 0 "
        "AND json_extract(data, '\$.incomeDate') = ? AND date <> ?",
        [today, today]).first['c'] as int;
    stdout.writeln('  🔴 فخُّ م101 — صفوفٌ تاريخُها قديمٌ ومالُها اليوم: '
        '$lateMoney (يجب أن تكون في الدفتر)');
    expect(lateMoney, greaterThan(0),
        reason: 'لم تُولَّد حالةُ م101 ⇒ الفخُّ غيرُ مُختبَر');

    db.close();
    tmp.deleteSync(recursive: true);
  }, timeout: const Timeout(Duration(minutes: 30)));
}
