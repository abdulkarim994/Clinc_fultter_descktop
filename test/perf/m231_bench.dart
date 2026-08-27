/// م231 — **قياسُ الشاشات الخمس الباقية قبل أيِّ تعديل.**
///
///  م230 أصلح سبعَ شاشاتٍ مالية. وبقيت شاشاتٌ تقرأ الجداولَ كاملةً، وأخطرُها
///  **شاشةُ إضافةِ السجل** — أكثرُ شاشةٍ تُستعمل في العيادة.
///
///  الجذرُ المعدود (لا مُخمَّن):
///
///   • `add_record_screen.dart:1216` → `onChanged: _refreshNameSuggestions`
///     و`1247` → `onChanged: _refreshPhoneSuggestions`. وكلُّ واحدةٍ تقرأ
///     **ثلاثةَ جداولَ كاملة**. أي **ثلاثةُ مسوحٍ لكلِّ حرفٍ يُكتب** في
///     الاسم، وثلاثةٌ لكلِّ رقمٍ في الهاتف.
///   • `treasury_section.dart` → `_slice()` ثلاثٌ + البناءُ ستٌّ.
///   • `patient_profile_screen.dart` → البناءُ خمسٌ.
///   • `appointments_tab.dart` → البناءُ أربعٌ (منها المواعيد).
///
///  هذا القياسُ يُشغّل **نمطَ النداء الحقيقي** على قاعدةٍ **مشفَّرة** بحجم
///  م222، ولا يعدّل شيئاً. الهدفُ رقمٌ قبل الإصلاح يُقارن به بعده.
library;

import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/records/home_logic.dart';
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
    throw StateError('م231: مفاتيحُ لا أعمدةَ لها في $table: $dropped');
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
  test('م231 — قياسُ الشاشات الباقية على 20 ألف صفٍّ مشفَّر', () {
    final tmp = Directory.systemTemp.createTempSync('m231_');
    final db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'),
        encryptionKey: 'a' * 64);
    final gen = M222Generator(total: 20000).build();
    var n = 0;
    for (final e in gen.rows.entries) {
      n += _seed(db, e.key, e.value.cast<JMap>());
    }
    final repos = Repositories(db);
    final out = StringBuffer();
    void say(String s) {
      out.writeln(s);
      // ignore: avoid_print
      print(s);
    }

    say('صفوفٌ مزروعة: $n  (مشفَّرة)');

    int msOf(void Function() body, {int reps = 1}) {
      final sw = Stopwatch()..start();
      for (var i = 0; i < reps; i++) {
        body();
      }
      sw.stop();
      return sw.elapsedMicroseconds ~/ reps;
    }

    // كلفةُ قراءةٍ واحدةٍ لكلِّ جدول — الأساسُ الذي يُبنى عليه كلُّ ما بعده.
    final tRec = msOf(() => repos.records.getAll());
    final tPro = msOf(() => repos.prosthetics.getAll());
    final tDeb = msOf(() => repos.debts.getAll());
    final tApp = msOf(() => repos.appointments.getAll());
    say('قراءةٌ واحدة (مايكرو): سجلات $tRec · تركيبات $tPro · '
        'ديون $tDeb · مواعيد $tApp');

    // ── ١) إضافةُ السجل: كتابةُ ثمانيةِ أحرفٍ في حقل الاسم ────────────────
    // النمطُ الحقيقي: كلُّ حرفٍ يستدعي `_refreshNameSuggestions` فيقرأ ثلاثة.
    const name = 'عبدالكريم';
    final chars = name.substring(0, 8);
    final before = msOf(() {
      for (var i = 1; i <= chars.length; i++) {
        final q = chars.substring(0, i);
        if (q.trim().length < 2) continue;
        localNameSearch(q,
            selectedClinic: '',
            records: repos.records.getAll(),
            prosthetics: repos.prosthetics.getAll(),
            debts: repos.debts.getAll());
      }
    });
    // وبعد الإصلاح: قراءةٌ واحدةٌ مذكّرةٌ تُعاد استعمالها.
    final rec = repos.records.getAll();
    final pro = repos.prosthetics.getAll();
    final deb = repos.debts.getAll();
    final after = msOf(() {
      for (var i = 1; i <= chars.length; i++) {
        final q = chars.substring(0, i);
        if (q.trim().length < 2) continue;
        localNameSearch(q,
            selectedClinic: '',
            records: rec,
            prosthetics: pro,
            debts: deb);
      }
    });
    say('١) إضافةُ سجل — ثمانيةُ أحرفٍ في الاسم: '
        '${(before / 1000).toStringAsFixed(1)} ← '
        '${(after / 1000).toStringAsFixed(1)} م.ث  '
        '(${(before / after).toStringAsFixed(1)}×) · '
        'قراءات 21 ← 3');

    // ── ٢) الهاتف: عشرةُ أرقام ────────────────────────────────────────────
    const phone = '0912345678';
    final pBefore = msOf(() {
      for (var i = 1; i <= phone.length; i++) {
        phoneFirstSearch(phone.substring(0, i),
            selectedClinic: '',
            records: repos.records.getAll(),
            prosthetics: repos.prosthetics.getAll(),
            debts: repos.debts.getAll());
      }
    });
    final pAfter = msOf(() {
      for (var i = 1; i <= phone.length; i++) {
        phoneFirstSearch(phone.substring(0, i),
            selectedClinic: '', records: rec, prosthetics: pro, debts: deb);
      }
    });
    say('٢) إضافةُ سجل — عشرةُ أرقامٍ في الهاتف: '
        '${(pBefore / 1000).toStringAsFixed(1)} ← '
        '${(pAfter / 1000).toStringAsFixed(1)} م.ث  '
        '(${(pBefore / pAfter).toStringAsFixed(1)}×) · قراءات 30 ← 3');

    // ── ٣) الخزينة: تِسعُ قراءاتٍ لكلِّ بناء ───────────────────────────────
    final trBefore = msOf(() {
      for (var i = 0; i < 3; i++) {
        repos.records.getAll();
        repos.prosthetics.getAll();
        repos.debts.getAll();
      }
    });
    say('٣) الخزينة — تسعُ قراءاتٍ لكلِّ بناء: '
        '${(trBefore / 1000).toStringAsFixed(1)} م.ث ← 0 بعد التذكير');

    // ── ٤) ملفُّ المريض: خمسٌ · تبويبُ المواعيد: أربعٌ ─────────────────────
    final ppBefore = msOf(() {
      repos.records.getAll();
      repos.prosthetics.getAll();
      repos.debts.getAll();
      repos.prosthetics.getAll();
      repos.debts.getAll();
    });
    final atBefore = msOf(() {
      repos.appointments.getAll();
      repos.records.getAll();
      repos.prosthetics.getAll();
      repos.debts.getAll();
    });
    say('٤) ملفُّ المريض — خمسُ قراءات: '
        '${(ppBefore / 1000).toStringAsFixed(1)} م.ث');
    say('٥) تبويبُ المواعيد — أربعُ قراءات: '
        '${(atBefore / 1000).toStringAsFixed(1)} م.ث '
        '(المواعيدُ منها ${(tApp / 1000).toStringAsFixed(1)} — لا تُذكَّر: '
        'كتابةُ الموعد لا تنبض نبضةَ البيانات)');

    // ── برهانُ صحة: نفسُ النتيجةِ من القراءةِ المباشرةِ ومن المذكّرة ───────
    for (final q in ['عب', 'عبد', 'محم', 'أح']) {
      final a = localNameSearch(q,
          selectedClinic: '',
          records: repos.records.getAll(),
          prosthetics: repos.prosthetics.getAll(),
          debts: repos.debts.getAll());
      final b = localNameSearch(q,
          selectedClinic: '', records: rec, prosthetics: pro, debts: deb);
      expect(b.length, a.length, reason: 'عددُ المقترحات لـ«$q»');
      expect(jsonEncode([for (final s in b) s.name]),
          jsonEncode([for (final s in a) s.name]),
          reason: 'أسماءُ المقترحات لـ«$q» — بنفس الترتيب');
    }
    say('برهانُ الصحة: المقترحاتُ من المذكّر = من القراءةِ المباشرة '
        '(أربعُ استعلاماتٍ، عدداً وترتيباً واسماً) ✅');

    File('/agent/workspace/m231_bench.txt').writeAsStringSync(out.toString());
    db.close();
    tmp.deleteSync(recursive: true);
  }, timeout: const Timeout(Duration(minutes: 10)));
}
