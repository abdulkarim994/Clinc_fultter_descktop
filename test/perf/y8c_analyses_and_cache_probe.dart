/// ي-8/ج — مسبارُ **قرارَين** بعد أن أبطل سؤالُ الإنتاج الطريقَ الأول (م290).
///
/// ## القرارُ الأول — شاشةُ التحاليل
///
/// `analysesRegistryRowsProvider` يقرأ **`moneyTablesProvider.records`** أي
/// **كلَّ** السجلات، ثم يُرشّح في Dart إلى صفوف التحاليل. وعلى قاعدةِ المالك:
/// **1,010 صفَّ تحليلٍ من 8,693** = 11.6%. فتُقرأ ثمانيةُ أضعافِ ما يُعرض.
///
/// ## القرارُ الثاني — شاشةُ السجلات: هل يُعاد كتابةُ التجميع في SQL؟
///
/// 🔴 **الميلُ الأوّليُّ كان «نعم»، والفحصُ يقول «لا»**: `PatientAgg` تجمع
/// **14 حقلاً ماليّاً** بدلالاتٍ دقيقةٍ يحرسها الكودُ اليوم:
///
///   • مطابقةُ الديون **«الأوّلُ يفوز»** (م267/د-10 — و`[]=` بدل
///     `putIfAbsent` يغيّر رقماً ماليّاً **صامتاً** حين يشير دَينان لصفٍّ واحد).
///   • **انقسامُ الهوية** (م90) حين تنقسم مجموعةُ (اسم\|عيادة) على هاتفين.
///   • **الخامُ يتقدّم على القانوني** في العرض والمقارنةُ بالقانوني (م189).
///
/// وكتابةُ هذا في SQL تُنشئ **مصدرَ حقيقةٍ ثانياً لأرقامٍ مالية** — وهو
/// **بعينه** سببُ رفضِ «ترقيةِ الحقول أعمدةً» في ي-2 (م284). فنقضُه هنا نقضٌ
/// لقاعدةٍ أسقطت بنداً كاملاً قبل أسبوع.
///
/// **فالبديلُ**: لا يُعاد حسابُ المال، بل **تُذكَّر نتيجةُ نفسِ الدالة**. أي
/// المجاميعُ 1,524 صفّاً تُحفظ، وتُقرأ عند الفتح بدل 11,500 صفّاً — والدالةُ
/// تبقى **المصدرَ الوحيد**، فلا تباعُدَ ممكنٌ بنيوياً. وهذا المسبارُ يقيس
/// **سقفَ** هذا البديل: كلفةُ قراءةِ 1,524 مقابل 11,500.
///
///     flutter test --no-pub test/perf/y8c_analyses_and_cache_probe.dart
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/finance/analyses_registry.dart';
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../finance/money_db_fixture.dart' show seedRawRows;
import 'm222_data.dart' hide JMap;

typedef JMap = Map<String, Object?>;

const _ownerUid = 'y8c-probe-owner';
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
  test('ي-8/ج — التحاليلُ المرشَّحةُ في SQL، وسقفُ تذكيرِ المجاميع', () {
    final tmp = Directory.systemTemp.createTempSync('y8c_probe_');
    final db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'),
        encryptionKey: 'a' * 64);
    db.setOwnerUid(_ownerUid);
    final repos = Repositories(db);

    final gen = M222Generator(total: 20000).build();
    for (final e in gen.rows.entries) {
      for (final r in e.value) {
        r['owner_uid'] = _ownerUid;
      }
      seedRawRows(db, e.key, e.value.cast<JMap>());
    }

    // 🔴 نِسبةُ الإنتاج المقيسة: 1,010 من 8,693 = 11.6% صفوفَ تحليل.
    // ولا يُقاس على ما يولّده المولّدُ من نسبةٍ — فقد قلبت العيّنةُ الحكمَ
    // أربعَ مرّاتٍ في هذا المشروع. فتُحقن النسبةُ الحقيقية.
    final ids = db
        .query('SELECT id FROM records WHERE _deleted = 0')
        .map((r) => '${r['id']}')
        .toList();
    final target = (ids.length * 0.116).round();
    final st = db.db.prepare(
        "UPDATE records SET data = json_set(IFNULL(data,'{}'), "
        "'\$.isAnalysis', json('true'), '\$.analysisName', ?, "
        "'\$.analysisOf', ?) WHERE id = ?");
    db.db.execute('BEGIN');
    for (var i = 0; i < target; i++) {
      st.execute(['تحليلٌ مخبريّ', ids[(i * 7) % ids.length], ids[i]]);
    }
    db.db.execute('COMMIT');
    st.close();
    db.db.execute('ANALYZE');

    final nAnal = db
        .query("SELECT COUNT(*) c FROM records "
            "WHERE json_extract(data,'\$.isAnalysis') IS NOT NULL")
        .first['c'];
    final nAll = db
        .query('SELECT COUNT(*) c FROM records WHERE _deleted = 0')
        .first['c'];

    // ── أ) التحاليل: المسارُ القائم مقابل الترشيحِ في SQL ─────────────────
    final current = _timeMedian(() {
      final all = repos.records.getAll();
      analysesRegistryRows(all);
    });

    const analSql = '''
SELECT * FROM records
WHERE _deleted = 0 AND json_extract(data, '\$.isAnalysis') IS NOT NULL
''';
    final scoped = _timeMedian(() {
      final rows = db.query(analSql);
      for (final r in rows) {
        parseRowDataInPlace(r);
      }
      analysesRegistryRows(rows.cast<JMap>());
    });

    // 🔴 وحارسُ الصحّة: نفسُ الصفوفِ بنفسِ العدد لا «أسرعُ وأنقص».
    final fromFull = analysesRegistryRows(repos.records.getAll());
    final scopedRows = db.query(analSql);
    for (final r in scopedRows) {
      parseRowDataInPlace(r);
    }
    final fromScoped = analysesRegistryRows(scopedRows.cast<JMap>());

    // ── ب) سقفُ تذكيرِ المجاميع ───────────────────────────────────────────
    final recs = repos.records.getAll().cast<JMap>();
    final pros = repos.prosthetics.getAll().cast<JMap>();
    final dbts = repos.debts.getAll().cast<JMap>();
    final readThree = _timeMedian(() {
      repos.records.getAll();
      repos.prosthetics.getAll();
      repos.debts.getAll();
    });
    final map = buildPatientMap(recs, pros, dbts, collectEntries: false);

    // كلفةُ قراءةِ صفوفٍ بعددِ المرضى (سقفُ التذكير): تُحاكى بقراءةِ
    // جدولِ المرضى نفسِه — فهو بحجمِ ما سيُحفظ تقريباً.
    final readPatients =
        _timeMedian(() => db.query('SELECT * FROM patients WHERE _deleted = 0'));
    final nPat =
        db.query('SELECT COUNT(*) c FROM patients WHERE _deleted = 0').first['c'];

    final bar = '═' * 76;
    stdout.writeln('\n$bar');
    stdout.writeln('ي-8/ج · سجلات $nAll · منها تحاليل $nAnal '
        '(${(nAnal as int) * 100 ~/ (nAll as int)}%) · مرضى ${map.length}');
    stdout.writeln('─' * 76);
    stdout.writeln('أ) التحاليل — المسارُ القائم (قراءةُ الكلّ) : ${_ms(current)} مث');
    stdout.writeln('   الترشيحُ في SQL                        : ${_ms(scoped)} مث '
        '⇒ ×${(current / scoped).toStringAsFixed(1)}');
    stdout.writeln('   وحارسُ الصحّة: صفوفٌ من الكلّ ${fromFull.length} · '
        'من المرشَّح ${fromScoped.length} ⇒ '
        '${fromFull.length == fromScoped.length ? "متطابقٌ ✅" : "مختلفٌ ❌"}');
    stdout.writeln('─' * 76);
    stdout.writeln('ب) قراءةُ الجداول الثلاثة                 : ${_ms(readThree)} مث');
    stdout.writeln('   قراءةُ جدولٍ بحجمِ المجاميع ($nPat صفّاً)  : '
        '${_ms(readPatients)} مث ⇒ ×${(readThree / readPatients).toStringAsFixed(1)}');
    stdout.writeln('   (سقفُ «تذكيرِ المجاميع» — لا خطةَ تنفيذ)');
    stdout.writeln(bar);

    expect(fromScoped.length, fromFull.length,
        reason: '🔴 الترشيحُ في SQL يفقد صفوفاً ⇒ لا يُشحن');
    expect(fromFull, isNotEmpty, reason: 'بلا تحاليلَ لا معنى للقياس');

    db.close();
    tmp.deleteSync(recursive: true);
  }, timeout: const Timeout(Duration(minutes: 30)));
}
