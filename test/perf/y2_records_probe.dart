/// ي-2 — المسبارُ الحاسم: **إزالةُ تقرير الأسنان وحدَه** من كتلة القراءة.
///
/// ## ثلاثُ صيغٍ سقطت قبل هذه
///
///   • **أعمدةٌ وحدَها** — سقطت: مسارُ قائمة المرضى يقرأ **23 حقلاً من
///     الكتلة** مقابل 7 أعمدة (`isDebt` · `isAnalysis` · `phone` · `name` ·
///     `type` · `status` · `remaining` …). ففرضيةُ البند «القائمةُ لا تحتاج
///     إلا الأعمدةَ المرقّاة» **خاطئةٌ في هذا الكود**.
///   • **`json_extract` لكلِّ حقل** — سقطت (م283): تكسر `installments as List?`
///     وتُفسد `containsKey`، ومكسبُها ×1.8 فقط.
///   • **ترقيةُ الحقول أعمدةً** — رُفضت: مصدرُ حقيقةٍ ثانٍ لأرقامٍ مالية.
///
/// ## والصيغةُ الرابعة — وهي نظيفةٌ بنيوياً
///
/// `json_remove(data, '$.report')`: **نفسُ الكتلة بنفس مفاتيحها**، ناقصَ
/// أثقلِ حقلٍ فيها. فالمزايا:
///
///   • `parseRowDataInPlace` يعمل كما هو ⇒ **`installments` تبقى قائمةً
///     حقيقية** ولا أسماءَ مستعارةً تُفسد `containsKey`.
///   • الحقولُ الأخرى كلُّها حاضرةٌ بأنواعها.
///   • والفارقُ الوحيد: مفتاحُ `report` غائب — وقائمةُ المرضى **لا تحتاج
///     محتواه** بل **علماً منطقياً** (`anyReport`)، فيُحسب في SQL.
///
/// ## 🔴 ويُقاس على بياناتٍ واقعيةِ الحجم لا على المولّد
///
/// الخارطة (§الحزمة ي §١): الصفُّ الحقيقيُّ **1,320 بايت ×1.78** عن المولَّد،
/// و**23% من الصفوف الحقيقية تحمل تقريرَ أسنان** مقابل **1 من 8,510** في
/// المولّد. فقياسُ هذا البند على المولّد كما هو **يُبخِس المكسبَ بنيوياً** —
/// نفسُ خطأِ «عيّنةِ الحجم لا عيّنةِ العمر» في ي-0، بوجهٍ آخر.
///
/// فهذا المسبارُ **يحقن تقاريرَ أسنانٍ واقعيةً في 23% من الصفوف** ثم يقيس.
///
///     flutter test --no-pub test/perf/y2_records_probe.dart
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../finance/money_db_fixture.dart' show seedRawRows;
import 'm222_data.dart' hide JMap;

typedef JMap = Map<String, Object?>;

const _ownerUid = 'y2-rec-owner';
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

/// تقريرُ أسنانٍ واقعيُّ الحجم: 32 سنّاً بحالاتٍ وملاحظات.
String _dentalReport(Random r) {
  final teeth = <String, Object?>{};
  for (var t = 11; t <= 48; t++) {
    if (t % 10 == 0 || t % 10 > 8) continue;
    if (r.nextDouble() < 0.45) continue;
    teeth['$t'] = {
      'state': ['سليم', 'تسوّس', 'حشوة', 'تاج', 'مفقود'][r.nextInt(5)],
      'surfaces': [
        for (var i = 0; i < r.nextInt(4); i++)
          ['M', 'D', 'B', 'L', 'O'][r.nextInt(5)],
      ],
      'note': r.nextDouble() < 0.3 ? 'ملاحظةٌ سريريةٌ مختصرة' : '',
    };
  }
  return jsonEncode({'teeth': teeth, 'updatedAt': '2026-08-01T10:00:00Z'});
}

void main() {
  test('ي-2 — إزالةُ تقرير الأسنان من كتلة القراءة', () {
    final tmp = Directory.systemTemp.createTempSync('y2_rec_');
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

    // 🔴 حقنُ تقاريرِ أسنانٍ في 23% من الصفوف — نسبةُ الحساب الحقيقي.
    final rnd = Random(2);
    final ids = db
        .query("SELECT id FROM records WHERE _deleted = 0")
        .map((r) => '${r['id']}')
        .toList();
    final target = (ids.length * 0.23).round();
    final stmt = db.db.prepare(
        "UPDATE records SET data = json_set(IFNULL(data,'{}'), '\$.report', "
        "json(?)) WHERE id = ?");
    db.db.execute('BEGIN');
    for (var i = 0; i < target; i++) {
      stmt.execute([_dentalReport(rnd), ids[i]]);
    }
    db.db.execute('COMMIT');
    stmt.close();
    db.db.execute('ANALYZE');

    final avgLen = db
        .query('SELECT AVG(LENGTH(data)) a FROM records WHERE _deleted = 0')
        .first['a'];
    final withRep = db
        .query("SELECT COUNT(*) c FROM records "
            "WHERE json_extract(data,'\$.report') IS NOT NULL")
        .first['c'];

    // ── الصيغتان ───────────────────────────────────────────────────────
    //
    // 🔴 **الأعمدةُ تُقرأ من المخطَّط الحيِّ لا تُعدَّد بيدي.**
    //
    // عدّدتُها بيدي أوّلاً فأسقطتُ أعمدةً أضافتها الترحيلاتُ (`clinic_id` ·
    // `_hlc` · `_dirty` …) — وأمسكها حارسُ التطابق فوراً. وتعديدُ الأعمدة
    // يدوياً في مشروعٍ ترحيلاتُه إضافيةٌ **عيبٌ ينتظر أن يقع**: عمودٌ جديدٌ
    // يُضاف غداً فيسقط من القراءة **صامتاً**.
    final colInfo = db.query('PRAGMA table_info(records)');
    final allCols = [for (final c in colInfo) '${c['name']}'];
    final passthrough = allCols.where((c) => c != 'data').join(', ');
    final slimSql = '''
SELECT $passthrough,
       json_remove(data, '\$.report') AS data,
       (json_extract(data, '\$.report') IS NOT NULL) AS _hasReport
FROM records WHERE _deleted = 0
''';

    final full = _timeMedian(() => repos.records.getAll());
    final slim = _timeMedian(() {
      final rows = db.query(slimSql);
      for (final r in rows) {
        parseRowDataInPlace(r);
      }
    });

    // ── 🔴 وحارسُ الصحّة: كلُّ حقلٍ عدا `report` مطابقٌ حرفياً ──────────
    final fullRows = {for (final r in repos.records.getAll()) '${r['id']}': r};
    final slimRows = <String, JMap>{};
    for (final r in db.query(slimSql)) {
      slimRows['${r['id']}'] = parseRowDataInPlace(r).cast<String, Object?>();
    }
    expect(slimRows.length, fullRows.length);

    final mismatches = <String>[];
    var reportsSeen = 0;
    var listsPreserved = 0;
    for (final e in fullRows.entries) {
      final s = slimRows[e.key]!;
      if (e.value.containsKey('report')) reportsSeen++;
      for (final k in e.value.keys) {
        if (k == 'report' || k == 'data') continue; // المستثنى ونصُّ الكتلة
        final a = e.value[k];
        final b = s[k];
        final same = a == b ||
            (a is num && b is num && a.toDouble() == b.toDouble()) ||
            (a is List && b is List && jsonEncode(a) == jsonEncode(b)) ||
            (a is Map && b is Map && jsonEncode(a) == jsonEncode(b));
        if (!same) mismatches.add('${e.key}/$k: «$a» ≠ «$b»');
      }
      // 🔴 العقدُ الذي كسرته الصيغةُ السابقة: القوائمُ تبقى قوائم.
      if (e.value['installments'] is List) {
        listsPreserved++;
        if (s['installments'] is! List) {
          mismatches.add('${e.key}/installments: لم تبقَ قائمةً');
        }
      }
      // وعلمُ التقرير يطابق وجودَه.
      final flag = s['_hasReport'] == 1 || s['_hasReport'] == true;
      if (flag != e.value.containsKey('report')) {
        mismatches.add('${e.key}/_hasReport: العلمُ لا يطابق وجودَ التقرير');
      }
      // ولا يتسرّب محتوى التقرير.
      if (s.containsKey('report')) {
        mismatches.add('${e.key}: محتوى التقرير تسرّب إلى القراءة النحيفة');
      }
    }

    final bar = '═' * 76;
    stdout.writeln('\n$bar');
    stdout.writeln('ي-2 · السجلات · ${fullRows.length} صفاً · '
        'متوسّطُ الكتلة ${(avgLen as num).toStringAsFixed(0)} بايت · '
        'صفوفٌ بتقرير: $withRep');
    stdout.writeln('─' * 76);
    stdout.writeln('الكامل (SELECT * + فكُّ الكتلة كلِّها) : ${_ms(full)} مث');
    stdout.writeln('بلا تقريرِ الأسنان (json_remove)      : ${_ms(slim)} مث '
        '⇒ ×${(full / slim).toStringAsFixed(1)}');
    stdout.writeln('─' * 76);
    stdout.writeln('قوائمُ `installments` محفوظة: $listsPreserved · '
        'صفوفٌ بتقرير في المسار الكامل: $reportsSeen');
    stdout.writeln(mismatches.isEmpty
        ? '✅ كلُّ حقلٍ عدا `report` مطابقٌ حرفياً — ولا تسرُّبَ للمحتوى'
        : '❌ ${mismatches.length} اختلافاً — أوّلُها:\n  '
            '${mismatches.take(6).join('\n  ')}');
    stdout.writeln(bar);

    expect(mismatches, isEmpty,
        reason: '🔴 الصيغةُ تفقد حقلاً أو تكسر نوعاً ⇒ لا تُشحن');
    expect(reportsSeen, greaterThan(0),
        reason: 'بلا تقاريرَ في العيّنة لا معنى للقياس');

    db.close();
    tmp.deleteSync(recursive: true);
  }, timeout: const Timeout(Duration(minutes: 30)));
}
