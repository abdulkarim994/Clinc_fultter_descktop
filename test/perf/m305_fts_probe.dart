/// م305/ي-5 — **هل يستطيع بحثُ القاعدة (FTS) أن يحلّ محلَّ البحث الحالي؟**
///
/// ## لماذا هذا السؤالُ الآن
///
/// م299 أثبت أنّ **ترقيمَ قائمة المرضى (ي-8) ممنوعٌ** ما دام البحثُ يمشي على
/// خريطةِ المرضى كلِّها: صفحةٌ + بحثٌ في الذاكرة = **نتائجُ تختفي صامتةً**
/// (يكتب المالكُ اسماً موجوداً فلا يظهر لأنه خارج الصفحة). ⇒ فالترتيبُ
/// **ي-5 ← ي-8**، وي-5 هو وصلُ `patients_fts` المبنيِّ والمحفَّزِ وغيرِ
/// الموصول.
///
/// ونصُّ ي-5 في الخارطة يشترط: «**بإثبات مطابقته للبحث الحالي** على العربية
/// بتشكيلها وهمزاتها». فهذا المسبارُ يفحص الشرطَ قبل كتابةِ سطرٍ واحد.
///
/// ## 🔴 والشكُّ المبدئيُّ من قراءةِ الكود لا من الحدس
///
/// البحثُ الحاليُّ `fuzzyMatch` **يتسامح مع الخطأ الإملائي**:
///
/// ```dart
/// if (n.contains(q)) return true;                 // احتواءٌ في أيِّ موضع
/// if (q.length <= 2) return n.startsWith(q);
/// final maxDist = max(2, q.length ~/ 3);
/// return levenshtein(q, n) <= maxDist;            // ← مسافةُ تحرير
/// ```
///
/// و FTS5 بـ`unicode61` يطابق **بادئاتِ الكلمات** — لا يعرف الاحتواءَ في
/// وسطِ كلمةٍ ولا مسافةَ التحرير. ⇒ فالفرضيةُ أنه **أضيقُ** من الحالي، وأنّ
/// استبدالَه المباشرَ **يُسقط نتائجَ يراها المالكُ اليوم**.
///
/// وهذا المسبارُ يقيس **حجمَ الفجوة بالأرقام** لا بالوصف، ويقيس أيضاً
/// **هل البحثُ بطيءٌ أصلاً** — فلو لم يكن، فقيمةُ ي-5 كلُّها في تمكينِ ي-8
/// لا في السرعة، وذاك يغيّر كيف يُصمَّم.
///
///     flutter test --no-pub test/perf/m305_fts_probe.dart
library;

import 'dart:io';

import 'package:dental_clinic_flutter/core/utils/ar_normalize.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/appointments/appointments_logic.dart'
    show fuzzyMatch;
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart';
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

String _ms(int us) => (us / 1000).toStringAsFixed(2);

void main() {
  test('م305 — بحثُ القاعدة مقابل البحث الحالي: الفجوةُ والكلفة', () {
    final tmp = Directory.systemTemp.createTempSync('m305_');
    final db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'),
        encryptionKey: 'a' * 64);
    const uid = 'm305-owner';
    db.setOwnerUid(uid);
    final repos = Repositories(db);

    final gen = M222Generator(total: 100000).build();
    for (final e in gen.rows.entries) {
      for (final r in e.value) {
        r['owner_uid'] = uid;
      }
      seedRawRows(db, e.key, e.value.cast<JMap>());
    }
    db.db.execute('ANALYZE');

    final nPatients =
        db.query('SELECT COUNT(*) c FROM patients WHERE _deleted = 0')
            .first['c'] as int;
    final nFts =
        db.query('SELECT COUNT(*) c FROM patients_fts').first['c'] as int;

    final map = buildPatientMap(
      repos.records.getAll(),
      repos.prosthetics.getAll(),
      repos.debts.getAll(),
      collectEntries: false,
    );

    // ── استعلاماتٌ واقعيةٌ مشتقّةٌ من الأسماء الموجودة فعلاً ──────────────
    //
    // لا أخترع أسماءً: آخذ اسماً حقيقياً ثم أشتقُّ منه أربعةَ أنماطٍ يكتبها
    // المالكُ فعلاً — بادئةٌ · كلمةٌ ثانيةٌ · مقطعٌ من وسطِ كلمةٍ · وخطأٌ
    // إملائيٌّ بحرفٍ واحد.
    final names = map.values.map((a) => a.name).toList();
    expect(names.toSet().length, greaterThan(1000),
        reason: 'حوضُ أسماءٍ ضيّقٌ لا يُقاس عليه بحث');

    // ── اشتقاقُ الاستعلامات — **بحرّاسَ تمنع انهيارَها إلى استعلامٍ واحد** ──
    //
    // 🔴 هذا الحارسُ مكتوبٌ بدمِ غلطةٍ وقعت هنا: أخذتُ اسماً أوّلُ كلمةٍ فيه
    // **ثلاثةُ أحرف** («أمل»)، فصار «مقطعُ الوسط» و«الخطأُ الإملائيّ» هما
    // الكلمةَ نفسَها حرفياً — فقِستُ استعلاماً واحداً ثلاثَ مرّاتٍ وخرجت
    // بأربعةِ أرقامٍ متطابقةٍ كِدتُ أبني عليها حكماً. **التطابقُ المريبُ هو
    // ما كشفها، لا القراءة.** فصار الاشتقاقُ يشترط طولاً، والحارسُ يسقط.
    final sample = names.firstWhere(
        (n) => n.split(' ').first.length >= 6 && n.split(' ').length > 1,
        orElse: () => '');
    expect(sample, isNotEmpty,
        reason: 'لا اسمَ أوّلُ كلمةٍ فيه ستةُ أحرفٍ ⇒ لا يُشتقُّ منه '
            'استعلامٌ يفرّق بين الأنماط');
    final parts = sample.split(' ');
    final first = parts.first;

    /// خطأٌ إملائيٌّ حقيقيّ: يُبدَّل حرفٌ في الوسط بحرفٍ آخر — فلا يبقى
    /// المقطعُ محتوىً في الاسم، فيُختبر مسارُ مسافةِ التحرير وحدَه.
    String typo(String s) {
      final mid = s.length ~/ 2;
      final rep = s[mid] == 'م' ? 'ن' : 'م';
      return '${s.substring(0, mid)}$rep${s.substring(mid + 1)}';
    }

    final queries = <(String, String)>[
      ('بادئةُ الاسم الأول', first.substring(0, 4)),
      ('الكلمةُ الثانية', parts[1]),
      ('مقطعٌ من وسطِ كلمة', first.substring(2, 5)),
      ('خطأٌ إملائيٌّ بحرف', typo(first)),
    ];

    // حارسٌ ثانٍ: الاستعلاماتُ **مختلفةٌ فعلاً** — وإلا فالجدولُ كذبةٌ مرتّبة.
    expect(queries.map((e) => e.$2).toSet().length, queries.length,
        reason: '🔴 استعلامان متطابقان ⇒ الجدولُ يقيس الشيءَ نفسَه مرّتين '
            '(هي الغلطةُ التي وقعت أوّلاً)');
    // وحارسٌ ثالث: الخطأُ الإملائيُّ **ليس محتوىً** في الاسم، وإلا لم
    // يُختبر مسارُ مسافةِ التحرير إطلاقاً.
    expect(normAr(sample).contains(normAr(typo(first))), isFalse,
        reason: '🔴 «الخطأُ الإملائيّ» ما زال محتوىً في الاسم ⇒ لا يمرّ '
            'على levenshtein فلا يُقاس ما زعمتُ قياسَه');

    final bar = '═' * 78;
    stdout.writeln('\n$bar');
    stdout.writeln('م305 · $nPatients مريضاً في الجدول · $nFts في فهرس FTS '
        '· ${map.length} مجموعةً في الخريطة');
    stdout.writeln(bar);

    // ── أ) هل البحثُ الحاليُّ بطيءٌ أصلاً؟ ────────────────────────────────
    final searchUs = _timeMedian(() {
      landingSearchResults(parts.first,
          patientMap: map, phoneMode: false);
    });
    stdout.writeln('\nأ) كلفةُ البحث الحاليِّ (على الخريطةِ في الذاكرة): '
        '${_ms(searchUs)} مث');
    stdout.writeln('   ⇒ وهي **لا تشمل** بناءَ الخريطة — ذاك ثقلُ الفتح، '
        'لا ثقلُ الكتابة.');

    // ── ب) الفجوةُ الدلالية: ماذا يجد كلٌّ منهما؟ ────────────────────────
    stdout.writeln('\nب) ماذا يجد كلٌّ منهما (على نفسِ البيانات):');
    stdout.writeln('─' * 78);
    stdout.writeln('  ${'الاستعلام'.padRight(26)}'
        '${'الحالي'.padLeft(10)}${'FTS'.padLeft(10)}'
        '${'يفقدها FTS'.padLeft(14)}');
    stdout.writeln('─' * 78);

    var totalMissed = 0;
    var ftsUsTotal = 0;
    for (final (label, q) in queries) {
      // الحالي: كلُّ من يطابقه `fuzzyMatch` (لا الخمسةَ عشرَ المعروضةَ فقط —
      // فالمقارنةُ على المجموعةِ لا على النافذة).
      final cur = <String>{
        for (final a in map.values)
          if (fuzzyMatch(q, a.name)) normAr(a.name),
      };

      // FTS: بادئةُ الكلمة — وهو أوسعُ ما يقدمه `unicode61` بلا مقاربة.
      final esc = q.replaceAll('"', '');
      late List<Map<String, Object?>> hits;
      ftsUsTotal += _timeMedian(() {
        hits = db.query(
            'SELECT p.name FROM patients_fts f '
            'JOIN patients p ON p.id = f.pid '
            "WHERE patients_fts MATCH ? AND p._deleted = 0",
            ['"${normAr(esc)}"*']);
      });
      final got = <String>{for (final h in hits) normAr('${h['name']}')};
      final missed = cur.difference(got);
      totalMissed += missed.length;

      stdout.writeln('  ${label.padRight(26)}'
          '${cur.length}'.padLeft(10) +
          '${got.length}'.padLeft(10) +
          '${missed.length}'.padLeft(14));
    }
    stdout.writeln('─' * 78);
    stdout.writeln('  كلفةُ استعلامِ FTS الواحد: '
        '${_ms(ftsUsTotal ~/ queries.length)} مث');

    stdout.writeln('\n$bar');
    if (totalMissed > 0) {
      stdout.writeln('🔴 **FTS أضيقُ من البحث الحالي**: يفقد $totalMissed '
          'اسماً في هذه العيّنة وحدَها.');
      stdout.writeln('   ⇒ استبدالُه المباشرَ **يُخفي مرضى موجودين** — وهو '
          'ما سمّاه م299 «أسوأَ من البطء».');
      stdout.writeln('   ⇒ فنصُّ ي-5 («مطابقةٌ للبحث الحالي») **غيرُ قابلٍ '
          'للتحقيق باستبدال**، ويلزمه تصميمٌ آخر.');
    } else {
      stdout.writeln('FTS لم يفقد شيئاً في هذه العيّنة — تُوسَّع العيّنةُ '
          'قبل أيِّ قرار.');
    }
    // ── ج) م307 — المكسبُ **بعد الوصل**: نفسُ الدالّةِ بمسارَيها ─────────
    //
    // يُقاس على الدالّةِ المشحونةِ نفسِها لا على استعلامٍ موازٍ: مرّةً بلا
    // مزوّدِ الأسماء (المسحُ الكامل) ومرّةً به (فهرسُ القاعدة + فهرسُ
    // أسماءِ الخريطة). ونفسُ الاستعلامِ في الحالتين.
    final q3 = queries.first.$2;
    final slowUs = _timeMedian(
        () => landingSearchResults(q3, patientMap: map, phoneMode: false));
    final fastUs = _timeMedian(() => landingSearchResults(q3,
        patientMap: map,
        phoneMode: false,
        normNamesOf: repos.patients.containsNormNames));
    stdout.writeln('\nج) م307 — بعد الوصل، على «$q3»:');
    stdout.writeln('  ${'المسحُ الكامل (كما كان)'.padRight(34)}'
        '${_ms(slowUs)} مث'.padLeft(12));
    stdout.writeln('  ${'فهرسُ القاعدة + فهرسُ الأسماء'.padRight(34)}'
        '${_ms(fastUs)} مث'.padLeft(12));
    stdout.writeln('  ${'⇒ التسريع'.padRight(34)}'
        '×${(slowUs / fastUs).toStringAsFixed(1)}'.padLeft(12));

    stdout.writeln(bar);

    // حارسٌ واحدٌ: الفهرسُ معمورٌ فعلاً، وإلا فكلُّ ما فوقه بلا معنى.
    expect(nFts, greaterThan(0),
        reason: '🔴 فهرسُ FTS فارغٌ ⇒ المسبارُ يقيس العدم');

    db.close();
    tmp.deleteSync(recursive: true);
  }, timeout: const Timeout(Duration(minutes: 30)));
}
