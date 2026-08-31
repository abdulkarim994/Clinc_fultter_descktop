/// ي-8 — **مسبارُ الشكوى الحقيقية**: المالكُ يقول «السجلاتُ والتحاليلُ
/// عندما أفتحهم لحدِّ الآن فيها بطء» على حسابِ 20,000 صفّ.
///
/// ## لماذا هذا المسبار قبل أيِّ سطرٍ من العلاج
///
/// مفتاحُ م288 (`scopedMonthReads`) شُغّل أمس **فأسرع شاشاتِ المال ×5.7…×9.5**
/// — لكنّ شاشةَ السجلات **لا تمرُّ به إطلاقاً**: `patientMapProvider` يقرأ من
/// المستودع مباشرةً بقصدٍ موثَّق (م234)، فما مسَّه المفتاحُ ولا كان يُفترض.
/// فشكوى المالك **متوقَّعةٌ لا مفاجئة**، والسؤالُ: أين الكلفةُ بالضبط؟
///
/// 🔴 **ويُقاس على 20,000 صفّاً — حجمُ حسابِه الفعليّ — لا على 100,000.**
/// قياسُ ي-0 كان على مئة ألفٍ ليكشف نموَّ المنحنى، وهو صحيحٌ لغرضه؛ لكنّ
/// الاستدلالَ منه على ما يشعر به المالكُ **اليوم** استقراءٌ لا قياس. ودرسُ
/// م284 طازج: العيّنةُ التي لا تشبه الواقعَ **تقلب الحكم** لا تُبهته فقط.
///
/// ## ما يُفصَل
///
///   ١) قراءةُ الجداول الثلاثة (`getAll` ×3) — ما يُصلحه الترقيمُ.
///   ٢) بناءُ خريطة المرضى — ما يُصلحه ي-7/ي-8.
///   ٣) الفرزُ والتصفيةُ التي تجري في الودجة على الخريطة الجاهزة.
///   ٤) و**كم يكفي للشاشة الأولى فعلاً**: الشاشةُ تعرض ~20 مريضاً، فكم
///      يكلّف بناءُ 20 مقابل بناءِ الكلّ؟ هذا هو سقفُ المكسب الممكن.
///
///     flutter test --no-pub test/perf/y8_records_screen_probe.dart
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../finance/money_db_fixture.dart' show seedRawRows;
import 'm222_data.dart' hide JMap;

typedef JMap = Map<String, Object?>;

const _ownerUid = 'y8-probe-owner';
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
  test('ي-8 — أين بطءُ شاشة السجلات عند 20 ألف صفّ', () {
    final tmp = Directory.systemTemp.createTempSync('y8_probe_');
    final db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'),
        encryptionKey: 'a' * 64);
    db.setOwnerUid(_ownerUid);
    final repos = Repositories(db);

    // 20,000 — حجمُ حسابِ المالك المقيس (م222).
    final gen = M222Generator(total: 20000).build();
    for (final e in gen.rows.entries) {
      for (final r in e.value) {
        r['owner_uid'] = _ownerUid;
      }
      seedRawRows(db, e.key, e.value.cast<JMap>());
    }
    db.db.execute('ANALYZE');

    // ── ١) القراءةُ وحدَها ────────────────────────────────────────────────
    final readAll = _timeMedian(() {
      repos.records.getAll();
      repos.prosthetics.getAll();
      repos.debts.getAll();
    });

    final recs = repos.records.getAll().cast<JMap>();
    final pros = repos.prosthetics.getAll().cast<JMap>();
    final dbts = repos.debts.getAll().cast<JMap>();

    // ── ٢) بناءُ الخريطة (القراءةُ خارجَ الساعة) ──────────────────────────
    final buildMap = _timeMedian(() => buildPatientMap(recs, pros, dbts));

    // ── ٣) والبناءُ في وضعِ القائمة — بلا نسخِ صفوفِ كلِّ مريض ────────────
    //     هذا ما تحتاجه القائمةُ فعلاً: اسمٌ وهاتفٌ ومجاميع، لا الصفوف.
    final buildList =
        _timeMedian(() => buildPatientMap(recs, pros, dbts, collectEntries: false));

    final map = buildPatientMap(recs, pros, dbts);

    // ── ٤) الفرزُ الذي تجريه الودجة ───────────────────────────────────────
    final sortOnly = _timeMedian(() {
      final xs = map.values.toList()
        ..sort((a, b) => b.lastDate.compareTo(a.lastDate));
      xs.take(20).toList();
    });

    // ── ٥) 🔴 وسقفُ المكسب: كم يكفي للشاشة الأولى؟ ────────────────────────
    //
    // الشاشةُ تعرض نحو 20 مريضاً. فلو أمكن بناءُ العشرين وحدَهم، فكم
    // الفرق؟ ويُقاس بأخذِ صفوفِ أحدثِ 20 مريضاً **وحدَهم** ثم البناء —
    // وهذا **حدٌّ أعلى متفائلٌ** لا خطةَ تنفيذ: التقسيمُ نفسُه يكلّف،
    // والمجاميعُ الكليةُ (إن عُرضت) تحتاج كلَّ الصفوف.
    final top20 = (map.values.toList()
          ..sort((a, b) => b.lastDate.compareTo(a.lastDate)))
        .take(20)
        .map((e) => e.phone)
        .toSet();
    List<JMap> only(List<JMap> src) =>
        src.where((r) => top20.contains('${r['phone'] ?? ''}')).toList();
    final r20 = only(recs), p20 = only(pros), d20 = only(dbts);
    final build20 = _timeMedian(() => buildPatientMap(r20, p20, d20));

    final total = readAll + buildMap + sortOnly;
    final bar = '═' * 76;
    stdout.writeln('\n$bar');
    stdout.writeln('ي-8 · شاشةُ السجلات · ${recs.length + pros.length + dbts.length} '
        'صفاً (سجلات ${recs.length} · تركيبات ${pros.length} · ديون ${dbts.length})');
    stdout.writeln('     ومرضى: ${map.length}');
    stdout.writeln('─' * 76);
    void row(String label, int us) => stdout.writeln(
        '${label.padRight(38)}: ${_ms(us).padLeft(8)} مث  '
        '${(us * 100 / total).toStringAsFixed(0).padLeft(3)}%');
    row('١) قراءةُ الجداول الثلاثة', readAll);
    row('٢) بناءُ خريطة المرضى', buildMap);
    row('٣) الفرزُ + أوّلُ 20', sortOnly);
    stdout.writeln('─' * 76);
    stdout.writeln('⇒ المجموعُ التقديريُّ لفتحِ الشاشة : ${_ms(total)} مث');
    stdout.writeln('─' * 76);
    stdout.writeln('وضعُ القائمة (بلا نسخِ الصفوف)        : ${_ms(buildList)} مث '
        '⇒ ×${(buildMap / buildList).toStringAsFixed(1)} على البناء');
    stdout.writeln('بناءُ أحدثِ 20 مريضاً وحدَهم           : ${_ms(build20)} مث '
        '⇒ ×${(buildMap / build20).toStringAsFixed(1)} (حدٌّ أعلى متفائل)');
    stdout.writeln(bar);

    // لا بوّابةَ أداءٍ — مسبارُ قرارٍ لا حارس.
    expect(map, isNotEmpty, reason: 'بلا مرضى لا معنى للقياس');

    db.close();
    tmp.deleteSync(recursive: true);
  }, timeout: const Timeout(Duration(minutes: 30)));
}
