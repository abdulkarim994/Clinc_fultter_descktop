/// ي-7 — **مسبارُ جذرٍ قبل أوّل سطر**: هل الهويةُ فعلاً هي كلفةُ بناء
/// خريطة المرضى؟
///
/// ## لماذا هذا المسبار
///
/// قياسُ ي-0 أعطى: خريطةُ المرضى **1,359.8 مث** عند 100 ألف صف، منها
/// **448.8 مث (33%) في بناء الصفوف** — وهو الجزءُ الذي **لا يعالجه ي-1**
/// (تقصيرُ القراءة) **ولا ي-2** (تنحيفُ الأعمدة، وقد أُسقط في م284).
///
/// فصار ي-7 «التالي بلا منافس». **لكنّ ذلك استنتاجٌ من الاستبعاد لا من
/// القياس**: أنّ البناءَ هو الثقل **لا يعني** أنّ الهويةَ هي الثقلَ داخله.
///
/// ودرسُ م284 طازج: فرضيةُ بندٍ مكتوبةٌ في الخارطة كانت **خاطئةً في هذا
/// الكود**، ولم يكشفها إلا القياس. فلا يُبدأ ي-7 قبل أن يُقاس **داخلُ**
/// الـ448 مث:
///
///   ١) بناءُ `IdentityIndex` (خريطةُ معرّف ← صف من ثلاثة جداول).
///   ٢) نداءاتُ `phoneOf` — المشيُ التعاوديُّ على الروابط.
///   ٣) بقيةُ التجميع (المجاميعُ والفرزُ وبناءُ `PatientAgg`).
///
/// 🔴 **وإن ثبت أنّ الهويةَ ليست الثقلَ ⇒ يُعاد تشكيلُ ي-7 أو يُسقَط**،
/// كما أُسقط ي-2. وذاك نجاحٌ لا فشل.
///
///     flutter test --no-pub test/perf/y7_identity_probe.dart
library;

import 'dart:io';

import 'package:dental_clinic_flutter/core/utils/ar_normalize.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../finance/money_db_fixture.dart' show seedRawRows;
import 'm222_data.dart' hide JMap;

typedef JMap = Map<String, Object?>;

const _ownerUid = 'y7-probe-owner';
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
  test('ي-7 — أين تذهب كلفةُ بناء خريطة المرضى', () {
    final tmp = Directory.systemTemp.createTempSync('y7_probe_');
    final db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'),
        encryptionKey: 'a' * 64);
    db.setOwnerUid(_ownerUid);
    final repos = Repositories(db);

    final gen = M222Generator(total: 100000).build();
    for (final e in gen.rows.entries) {
      for (final r in e.value) {
        r['owner_uid'] = _ownerUid;
      }
      seedRawRows(db, e.key, e.value.cast<JMap>());
    }
    db.db.execute('ANALYZE');

    // 🔴 **حقنُ هواتفَ واقعية — وإلا كان القياسُ كاذباً.**
    //
    // مولّدُ م222 يضع الهاتفَ على **جدول المرضى وحدَه**، فصفوفُ السجلات
    // والتركيبات والديون تخرج **بلا هاتفٍ إطلاقاً**. وحينها `phoneOf`
    // يقصُر فوراً بلا مشيٍ على الروابط ⇒ **كلفةُ الهوية تظهر أصغرَ من
    // حقيقتها بنيوياً**. وهو نفسُ خطأِ «قياسٍ على عيّنةٍ لا تشبه الواقع»
    // الذي بخَس ي-2 حتى حُقنت تقاريرُ الأسنان (م284).
    //
    // فالواقعُ: أكثرُ الصفوف يحمل هاتفَ صاحبه، **وبعضُها لا يحمله فيرث**
    // هويتَه عبر `debtId`/`recordId` — وهذه وحدَها تُكلّف المشيَ التعاوديّ.
    // فنحقن الهاتفَ في 85% ونترك 15% ترث.
    final phones = <String, String>{};
    for (final row in db.query('SELECT id, phone FROM patients')) {
      phones['${row['id']}'] = '${row['phone'] ?? ''}';
    }
    for (final t in ['records', 'prosthetics', 'debts']) {
      db.db.execute('''
UPDATE $t SET data = json_set(IFNULL(data,'{}'), '\$.phone',
  (SELECT p.phone FROM patients p
    WHERE p.name = json_extract($t.data, '\$.name') LIMIT 1))
WHERE (rowid % 100) < 85
  AND (SELECT p.phone FROM patients p
        WHERE p.name = json_extract($t.data, '\$.name') LIMIT 1) IS NOT NULL
''');
    }
    db.db.execute('ANALYZE');

    // تُقرأ مرّةً — القياسُ للبناء لا للقراءة (القراءةُ قِيست في ي-0/ي-1).
    final recs = repos.records.getAll().cast<JMap>();
    final pros = repos.prosthetics.getAll().cast<JMap>();
    final dbts = repos.debts.getAll().cast<JMap>();
    final allRows = [...recs, ...pros, ...dbts];

    // ── ١) بناءُ الفهرس وحدَه ──────────────────────────────────────────
    final idxOnly = _timeMedian(() => IdentityIndex(recs, pros, dbts));

    // ── ٢) نداءاتُ `phoneOf` لكلِّ صفٍّ (الفهرسُ مبنيٌّ خارجَ الساعة) ────
    final idx = IdentityIndex(recs, pros, dbts);
    final phoneAll = _timeMedian(() {
      for (final r in allRows) {
        idx.phoneOf(r);
      }
    });

    // ── ٣) البناءُ الكامل ─────────────────────────────────────────────
    final buildFull = _timeMedian(() => buildPatientMap(recs, pros, dbts));

    // ── ٤) والبناءُ **بلا انقسامِ السميّين** — أي بلا الحاجة إلى الهوية
    //      إطلاقاً (`splitSameName: false` مسارٌ قائمٌ في الكود).
    //      الفرقُ بين ٣ و ٤ = **كلفةُ الهوية داخلَ البناء الحقيقيّ**.
    final buildNoSplit = _timeMedian(
        () => buildPatientMap(recs, pros, dbts, splitSameName: false));

    // ── ٥) وبلا نسخِ صفوفِ المريض (ما تحتاجه القائمةُ فعلاً) ───────────
    final buildListMode = _timeMedian(
        () => buildPatientMap(recs, pros, dbts, collectEntries: false));

    // كم صفاً يحتاج **وراثةَ** الهوية فعلاً (لا هاتفَ خاصٌّ به)؟
    var inherited = 0;
    var ownPhone = 0;
    var noPhone = 0;
    for (final r in allRows) {
      final own = rowIdentityPhone(r);
      if (own.isNotEmpty) {
        ownPhone++;
      } else if (idx.phoneOf(r).isNotEmpty) {
        inherited++;
      } else {
        noPhone++;
      }
    }

    final bar = '═' * 76;
    stdout.writeln('\n$bar');
    stdout.writeln('ي-7 · ${allRows.length} صفاً '
        '(سجلات ${recs.length} · تركيبات ${pros.length} · ديون ${dbts.length})');
    stdout.writeln('─' * 76);
    stdout.writeln('١) بناءُ IdentityIndex وحدَه        : ${_ms(idxOnly)} مث');
    stdout.writeln('٢) phoneOf لكلِّ الصفوف              : ${_ms(phoneAll)} مث');
    stdout.writeln('٣) buildPatientMap الكامل           : ${_ms(buildFull)} مث');
    stdout.writeln('٤) بلا انقسامِ السميّين (بلا هوية)   : ${_ms(buildNoSplit)} مث');
    stdout.writeln('٥) وضعُ القائمة (بلا نسخِ الصفوف)    : ${_ms(buildListMode)} مث');
    stdout.writeln('─' * 76);
    final identityShare = buildFull - buildNoSplit;
    stdout.writeln('⇒ كلفةُ الهوية داخلَ البناء (٣−٤)   : ${_ms(identityShare)} مث '
        '= ${(identityShare * 100 / buildFull).toStringAsFixed(0)}% من البناء');
    stdout.writeln('⇒ مكسبُ وضعِ القائمة (٣−٥)          : '
        '${_ms(buildFull - buildListMode)} مث '
        '= ${((buildFull - buildListMode) * 100 / buildFull).toStringAsFixed(0)}%');
    stdout.writeln('─' * 76);
    stdout.writeln('صفوفٌ بهاتفٍ خاصٍّ بها  : $ownPhone');
    stdout.writeln('صفوفٌ **ترث** الهوية   : $inherited  ← هذه وحدَها تحتاج المشيَ');
    stdout.writeln('صفوفٌ بلا هاتفٍ إطلاقاً : $noPhone');
    stdout.writeln(bar);

    // ── ٦) 🔴 **هل الهويةُ مخزَّنةٌ سلفاً؟** ──────────────────────────
    //
    // قبل بناء عمودٍ جديدٍ وترحيلٍ وتعبئةٍ رجعية: صفوفُ الأولاد تحمل
    // `patient_id` (يُسَكُّ `p:<هاتف>:<اسم>` وتُعبّئه هجرةُ phaseA2). فإن
    // كان مشتقُّه يطابق **الهويةَ المحلولةَ بالمشي** فالبندُ ي-7 **منجَزٌ
    // في الغالب** ولم يبقَ إلا أن يُثق به بدل المشي — وذلك **بلا أيِّ
    // تغييرٍ في شكل التخزين**، فيسقط قيدُ التقادم كلُّه.
    var pidMatches = 0, pidMissing = 0, pidDiffers = 0;
    final samples = <String>[];
    for (final r in allRows) {
      final walked = idx.phoneOf(r);
      final pid = '${r['patient_id'] ?? ''}';
      String fromPid = '';
      if (pid.startsWith('p:')) {
        final cut = pid.indexOf(':', 2);
        fromPid = normPhone(cut < 0 ? pid.substring(2) : pid.substring(2, cut));
      }
      if (!pid.startsWith('p:')) {
        pidMissing++;
      } else if (fromPid == walked) {
        pidMatches++;
      } else {
        pidDiffers++;
        if (samples.length < 4) {
          samples.add('${r['id']}: pid=«$fromPid» walked=«$walked»');
        }
      }
    }
    stdout.writeln('─' * 76);
    stdout.writeln('٦) هل الهويةُ مخزَّنةٌ سلفاً في patient_id؟');
    stdout.writeln('   يطابق المشيَ      : $pidMatches');
    stdout.writeln('   لا يحمل p: أصلاً  : $pidMissing');
    stdout.writeln('   يخالف المشيَ      : $pidDiffers');
    for (final x in samples) {
      stdout.writeln('     • $x');
    }

    // لا بوّابةَ أداءٍ هنا — مسبارُ قرارٍ لا حارس.
    expect(buildFull, greaterThan(0));

    db.close();
    tmp.deleteSync(recursive: true);
  }, timeout: const Timeout(Duration(minutes: 30)));
}
