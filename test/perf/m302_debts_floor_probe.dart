/// م302/ب — **الأرضيةُ المكشوفة**: 92–94% من زمنِ شاشاتِ المال هو قراءةُ
/// جدولِ الديونِ **كاملاً**. فهل تُخفض بلا استثناءِ دَينٍ واحدٍ من الحساب؟
///
/// ## من أين جاء السؤال
///
/// م302/أ قاس المرحلةَ ٦ (ي-1/ب · الجمعُ في SQL) فوجد الجمعَ في Dart **1%**
/// من زمنِ الشاشة، والقراءةَ **99%** — و**92–94% منها الديونُ وحدَها**.
/// وهو تأكيدٌ مستقلٌّ لما قِيس في م283 (87–95%) لكن **بشكلِ العشر سنين**.
///
/// ## 🔴 وما لا يُعاد فتحُه
///
/// «القراءةُ النحيفة» للديون (ي-2) **مغلقةٌ نهائياً** (م283/م284): تكسر
/// عقدَ `installments as List?` وعقدَ `containsKey`، وترقيةُ الأعمدة تُنشئ
/// مصدرَ حقيقةٍ ثانياً لأرقامٍ مالية. **ولا يُعاد فتحُ شيءٍ من ذلك هنا.**
///
/// وقرارُ المالك «الديونُ لا تُبرَّد أبداً» **قائمٌ ولا يُمسّ**: لا دَينَ
/// يُستثنى من حسابٍ، ولا يُنقل إلى مستودعٍ بارد.
///
/// ## فالفرضيةُ المقيسةُ هنا: **أقلُّ صفوفٍ لا أقلُّ أعمدة**
///
/// خلاصةُ م284 بحرفها: «**المكسبُ في الصفوف لا في الأعمدة**». وشاشاتُ المال
/// لا تلمس من الديون إلا ثلاثةَ أبوابٍ **كلُّها بحثٌ بمفتاح**:
///
///   • `isProsDebtPay` → دَينُ **معرِّفٍ** يحمله صفُّ الشهر (`debtId`).
///   • `openDebts`     → دَينٌ **تاريخُه في الشهر** وحالتُه ليست `paid`.
///   • دفعاتُ التركيبات → دَينٌ بـ**`prostheticId`** لتركيبةٍ معروضة.
///
/// ⇒ فالصفوفُ اللازمةُ **اتحادُ ثلاثِ مجموعاتٍ صغيرة**، لا الجدولُ كلُّه.
/// والصفُّ المُرجَع **كاملُ الكتلة حرفياً** — لا إسقاطَ عمودٍ ولا اسمَ
/// مستعارٍ ⇒ العقدان اللذان أسقطا ي-2 **لا يُلامسان**.
///
/// و`date`/`prostheticId` داخلَ كتلةِ JSON (جدولُ `debts` بلا عمودِ تاريخ)،
/// فيلزمهما **فهرسُ تعبيرٍ** — و`date` له فهرسُه منذ م225،: `json_extract(data,'$.date')`. 🔴 وهذا **ليس**
/// مصدرَ حقيقةٍ ثانياً — SQLite يبنيه من `data` نفسِها ويحدّثه في كلِّ
/// كتابةٍ آليّاً، فيستحيل أن يتقادم. وهو الفرقُ الجوهريُّ عن «ترقيةِ عمودٍ
/// بترحيل» التي رُفضت في م284.
///
/// **وهذا مسبارُ قرارٍ لا اقتراحُ شحن**: يقيس السقفَ وحدَه. فإن ثبت المكسبُ
/// فالبندُ يحتاج بعدَه بصمةً ماليةً حقلاً بحقل (م278) وشاهداً سالباً.
///
///     flutter test --no-pub test/perf/m302_debts_floor_probe.dart
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../finance/money_db_fixture.dart' show seedRawRows;
import 'm222_data.dart' hide JMap;

typedef JMap = Map<String, Object?>;

const _reps = 5;
const _month = '2026-06';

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
  test('م302/ب — أرضيةُ الديون: أقلُّ صفوفٍ لا أقلُّ أعمدة', () {
    final tmp = Directory.systemTemp.createTempSync('m302b_');
    final db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'),
        encryptionKey: 'a' * 64);
    const uid = 'm302b-owner';
    db.setOwnerUid(uid);
    final repos = Repositories(db);

    final gen = M222Generator(total: 100000).build();
    for (final e in gen.rows.entries) {
      for (final r in e.value) {
        r['owner_uid'] = uid;
      }
      seedRawRows(db, e.key, e.value.cast<JMap>());
    }
    // شكلُ العشر سنين (نفسُ توزيعِ ي-1) للسجلات والتركيبات.
    for (final t in ['records', 'prosthetics']) {
      db.db.execute('''
UPDATE $t SET date = printf('%04d-%02d-%02d',
  2017 + ((rowid % 120) / 12),
  1 + ((rowid % 120) % 12),
  1 + (rowid % 28))
''');
    }
    // والديونُ كذلك — تاريخُها داخلَ الكتلة، فيُوزَّع فيها.
    db.db.execute('''
UPDATE debts SET data = json_set(data, '\$.date',
  printf('%04d-%02d-%02d',
    2017 + ((rowid % 120) / 12),
    1 + ((rowid % 120) % 12),
    1 + (rowid % 28)))
''');
    db.db.execute('ANALYZE');

    final totalDebts =
        db.query('SELECT COUNT(*) c FROM debts WHERE _deleted = 0')
            .first['c'] as int;

    // ── أ) الأرضيةُ اليوم: الجدولُ كلُّه بكتلته ────────────────────────
    final all = _timeMedian(() => repos.debts.getAll());

    // ── ب) الصفوفُ اللازمةُ فعلاً — بابٌ بابٌ، بالكتلةِ كاملةً ────────
    //
    // فهرسا تعبيرٍ: يبنيهما SQLite من `data` ويحدّثهما آليّاً ⇒ لا تقادم.
    // 🔴 ولا فهرسَ تاريخٍ يُنشأ هنا: `idx_debts_data_date` موجودٌ منذ م225
    // على **نفسِ التعبير**. وكنتُ أنشأتُ نظيراً له فأسقط حارسَ م225 —
    // فيُقاس المكسبُ على الفهرسِ القائم لا على مكرَّرٍ من صنعي.
    db.db.execute('ANALYZE');

    final monthRecs = repos.records.getForMonth(_month).cast<JMap>();
    final monthPros = repos.prosthetics.getForMonth(_month).cast<JMap>();
    final wantIds = <String>{
      for (final r in monthRecs)
        if (r['debtId'] != null) '${r['debtId']}',
    };
    final wantPros = <String>{
      for (final q in monthPros) '${q['id']}',
    };

    const toExcl = '2026-07';
    var got = 0;
    final needed = _timeMedian(() {
      final byId = repos.debts.getByIds(wantIds);
      final byDate = db.query(
          "SELECT * FROM debts WHERE _deleted = 0 "
          "AND json_extract(data, '\$.date') >= ? "
          "AND json_extract(data, '\$.date') < ?",
          [_month, toExcl]);
      final byPros = db.query(
          "SELECT * FROM debts WHERE _deleted = 0 "
          "AND json_extract(data, '\$.prostheticId') IN "
          "(${List.filled(wantPros.length, '?').join(',')})",
          wantPros.toList());
      got = {
        for (final r in [...byId, ...byDate, ...byPros]) '${r['id']}',
      }.length;
    });

    final bar = '═' * 78;
    stdout.writeln('\n$bar');
    stdout.writeln('م302/ب · أرضيةُ الديون · $totalDebts دَيناً على '
        '120 شهراً · الشهرُ $_month');
    stdout.writeln('─' * 78);
    stdout.writeln('  ${'أ) الجدولُ كلُّه (الأرضيةُ اليوم)'.padRight(40)}'
        '${_ms(all)} مث'.padLeft(14));
    stdout.writeln('  ${'ب) الصفوفُ اللازمةُ بالكتلةِ كاملةً'.padRight(40)}'
        '${_ms(needed)} مث'.padLeft(14));
    stdout.writeln('  ${'⇒ التسريع'.padRight(40)}'
        '×${(all / needed).toStringAsFixed(1)}'.padLeft(14));
    stdout.writeln('─' * 78);
    stdout.writeln('  الصفوفُ المُحضَرة: $got من $totalDebts '
        '(${(got * 100 / totalDebts).toStringAsFixed(1)}%)');
    stdout.writeln('  المعرّفاتُ المطلوبةُ من صفوفِ الشهر: ${wantIds.length}'
        ' · التركيباتُ المعروضة: ${wantPros.length}');
    stdout.writeln('─' * 78);
    stdout.writeln('🔴 ولا يُشحن هذا بلا بصمةٍ ماليةٍ حقلاً بحقل + شاهدٍ '
        'سالبٍ يُثبت أنّ الحارسَ يصرخ.');
    stdout.writeln(bar);

    expect(got, greaterThan(0), reason: 'م302/ب — لم يُحضَر دَينٌ واحد');
    expect(got, lessThan(totalDebts),
        reason: 'م302/ب — أُحضر الجدولُ كلُّه ⇒ لا فرضيةَ تُقاس');

    db.close();
    tmp.deleteSync(recursive: true);
  }, timeout: const Timeout(Duration(minutes: 30)));
}
