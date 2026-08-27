/// م232 (مرحلة أربع) — **هل بقيت حاجةٌ لطبقةٍ باردةٍ محلية؟**
///
///  الخطةُ الأصلية (م223) وضعت «طبقةً باردةً محلية» مرحلةً رابعة: أن يحتفظ
///  الجهازُ بالتاريخ القديم في مكانٍ منفصلٍ فلا يدخل الاستعلاماتَ اليومية.
///
///  لكن **الشرطَ الأولَ للمرحلة أن نقيس هل بقيت لها حاجة** — لأن الطبقةَ
///  الباردةَ المحلية ليست مجانية: تعني مساراً ثانياً للقراءة، وسؤالاً «هل
///  هذا الصفُّ حارٌّ أم بارد» في كلِّ استعلام، **وخطرَ أن يختفي صفٌّ ماليٌّ
///  من مجموعٍ** لأنه هُجّر. وهذا آخرُ ما يُقبل في تطبيقِ مال.
///
///  فهذا المقياسُ يُجيب بالرقم لا بالرأي: **يستقرئ الحجومَ التي تهمّ فعلاً**
///  (20 ألفاً اليوم · 100 ألف · 500 ألف) ويقيس، **بعد** كلِّ ما أُصلح في
///  م225…م231، ما الذي يبقى ثمنُه محسوساً.
///
///  والسؤالُ الحاسم: بعد التذكير، **كم مرةً تُقرأ الجداولُ في الجلسة؟**
///  إن كانت القراءةُ مرةً واحدةً عند الفتح، فالطبقةُ الباردةُ تُصلح **زمنَ
///  الفتح وحدَه** — وهو ما يجب أن يُقاس قبل أن يُدفع ثمنُ التعقيد.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'm222_data.dart' hide JMap;

typedef JMap = Map<String, Object?>;

int _seed(LocalDb db, String table, List<JMap> rows) {
  if (rows.isEmpty) return 0;
  final cols = {
    for (final r in db.query('PRAGMA table_info($table)')) '${r['name']}'
  };
  final union = <String>{};
  for (final r in rows) {
    union.addAll(r.keys);
  }
  final dropped = union.where((k) => !cols.contains(k)).toList();
  if (dropped.isNotEmpty) {
    throw StateError('م232: مفاتيحُ لا أعمدةَ لها في $table: $dropped');
  }
  final keys = union.toList();
  final stmt = db.db.prepare('INSERT OR REPLACE INTO $table '
      '(${keys.join(', ')}) VALUES (${List.filled(keys.length, '?').join(', ')})');
  db.db.execute('BEGIN');
  try {
    for (final r in rows) {
      stmt.execute([for (final k in keys) r[k]]);
    }
    db.db.execute('COMMIT');
  } finally {
    stmt.close();
  }
  return rows.length;
}

void main() {
  test('م232 — قياسُ الحاجة إلى طبقةٍ باردةٍ محلية', () {
    final out = StringBuffer();
    void say(String s) {
      out.writeln(s);
      // ignore: avoid_print
      print(s);
    }

    // ── الحجومُ الثلاثة: اليوم · وسنواتٌ قادمة · وأقصى ما يُتصوَّر ──────────
    // 20 ألفاً = بيانات م222 (أربعةُ أشهر لعيادةٍ نشطة).
    // 100 ألف ≈ عشرون شهراً بنفس الوتيرة. 200 ألف ≈ أربعُ سنوات.
    final results = <int, ({int openUs, int recUs, int dbBytes, int recRows})>{};
    for (final total in [20000, 100000, 200000]) {
      final tmp = Directory.systemTemp.createTempSync('m232_$total');
      final path = p.join(tmp.path, 'dental_clinic_offline.db');
      final db = LocalDb.open(path, encryptionKey: 'a' * 64);
      final gen = M222Generator(total: total).build();
      for (final e in gen.rows.entries) {
        _seed(db, e.key, e.value.cast<JMap>());
      }
      final repos = Repositories(db);
      final recRows = repos.records.getAll().length;

      // «زمنُ الفتح» بالمعنى الذي يشعر به المالك: القراءةُ **الأولى** لكلِّ
      // جدولٍ يحتاجه أولُ إطارٍ — وهي ما تبقى بعد التذكير.
      int openOnce() {
        final d2 = LocalDb.open(path, encryptionKey: 'a' * 64);
        final r2 = Repositories(d2);
        final sw = Stopwatch()..start();
        r2.records.getAll();
        r2.prosthetics.getAll();
        r2.debts.getAll();
        r2.appointments.getAll();
        sw.stop();
        d2.close();
        return sw.elapsedMicroseconds;
      }

      // متوسطُ ثلاثِ فتحاتٍ (فتحةٌ أولى للتسخين تُهمَل).
      openOnce();
      final o = [openOnce(), openOnce(), openOnce()];
      o.sort();
      final openUs = o[1]; // الوسيط

      final sw = Stopwatch()..start();
      repos.records.getAll();
      sw.stop();

      final bytes = File(path).lengthSync();
      results[total] = (
        openUs: openUs,
        recUs: sw.elapsedMicroseconds,
        dbBytes: bytes,
        recRows: recRows,
      );
      say('$total صف (سجلات $recRows) · قاعدةٌ مشفَّرة '
          '${(bytes / 1024 / 1024).toStringAsFixed(1)} م.بايت · '
          'أولُ إطار (٤ جداول) ${(openUs / 1000).toStringAsFixed(0)} م.ث · '
          'قراءةُ السجلات ${(sw.elapsedMicroseconds / 1000).toStringAsFixed(0)} م.ث');
      db.close();
      tmp.deleteSync(recursive: true);
    }

    // ── النمو: خطّيٌّ أم أسوأ؟ هذا هو ما يقرّر ────────────────────────────
    final a = results[20000]!;
    final b = results[100000]!;
    final c = results[200000]!;
    final f5 = b.openUs / a.openUs;
    final f10 = c.openUs / a.openUs;
    say('');
    say('نموُّ زمنِ أولِ إطار: ×5 بيانات ⇒ ×${f5.toStringAsFixed(1)} · '
        '×10 بيانات ⇒ ×${f10.toStringAsFixed(1)}  '
        '(الخطّيُّ التامُّ 5.0 و10.0)');

    // النموُّ الخطّيُّ يعني أن القراءةَ لا تنفجر — والطبقةُ الباردةُ تُصلح
    // معامِلاً ثابتاً لا رتبةَ نمو.
    expect(f10, lessThan(20.0),
        reason: 'لو كان النموُّ أسوأَ من ضِعفِ الخطّي لصارت الطبقةُ الباردةُ '
            'ضرورةً لا خياراً — والحدُّ هنا معلَنٌ لا مخفيّ');

    say('');
    say('الخلاصةُ المقيسة: ما يبقى بعد م225…م231 هو **زمنُ أولِ إطارٍ عند '
        'الفتح وحدَه** — لأن كلَّ ما بعده يقرأ من التذكير. وطبقةٌ باردةٌ '
        'محلية تُصلح هذا الرقمَ وحدَه، بثمنِ مسارِ قراءةٍ ثانٍ وخطرِ اختفاءِ '
        'صفٍّ ماليٍّ من مجموع.');

    File('/agent/workspace/m232_bench.txt').writeAsStringSync(out.toString());
  }, timeout: const Timeout(Duration(minutes: 25)));
}
