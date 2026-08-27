/// م234 — **قياسُ المسارات الأربعة التي أبلغ عنها المالك.**
///
///  بلاغُه: تبويبُ السجل يفتح ببطء · بطاقةُ المريض تفتح ببطء · **البحثُ في
///  السجل وداخل كلِّ عيادةٍ بطيءٌ جداً** · وفتحُ ملفِّ المريض من الضغطِ
///  المستمرِّ يأخذ وقتاً.
///
///  لا تعديلَ في هذا الملف — قياسٌ فقط، ليكون الرقمُ قبل أيِّ إصلاح.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'm222_counting_db.dart';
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
    throw StateError('م234: مفاتيحُ لا أعمدةَ لها في $table: $dropped');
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
  test('م234 — المسارات الأربعة على 20 ألف صفٍّ مشفَّرة', () {
    final tmp = Directory.systemTemp.createTempSync('m234_');
    final real = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'),
        encryptionKey: 'a' * 64);
    final gen = M222Generator(total: 20000).build();
    for (final e in gen.rows.entries) {
      _seed(real, e.key, e.value.cast<JMap>());
    }
    final cdb = CountingDb(real);
    final repos = Repositories(cdb);
    final out = StringBuffer();
    void say(String s) {
      out.writeln(s);
      // ignore: avoid_print
      print(s);
    }

    ({int us, int q, int rows}) meas(void Function() body) {
      cdb.reset();
      final sw = Stopwatch()..start();
      body();
      sw.stop();
      return (us: sw.elapsedMicroseconds, q: cdb.queries, rows: cdb.rowsRead);
    }

    String f(({int us, int q, int rows}) m) =>
        '${(m.us / 1000).toStringAsFixed(1)} م.ث · استعلامات ${m.q} · '
        'صفوف ${m.rows}';

    final recMemo = repos.records.getAll().cast<JMap>();
    final debMemo = repos.debts.getAll().cast<JMap>();

    // اسمٌ حقيقيٌّ من البيانات المولَّدة.
    final anyRec = repos.records.getAll().first;
    final patient = '${anyRec['patient_name'] ?? anyRec['name']}';
    final clinic = '${anyRec['clinic'] ?? ''}';
    say('مريضُ الاختبار: «$patient» · عيادة «$clinic»');
    say('');

    // ── ١) تبويبُ السجل: بناءٌ واحد ────────────────────────────────────────
    // `PatientsTab.build` تقرأ ثلاثةَ جداولَ لـ`clinicCards` ورابعاً
    // لـ`triHasVisibleHistory`. و`patientMapProvider` مذكّرٌ فلا يُحسب.
    final tab = meas(() {
      clinicCards(
        clinics: [clinic],
        month: '2026-08',
        records: repos.records.getAll(),
        prosthetics: repos.prosthetics.getAll(),
        debts: repos.debts.getAll(),
      );
      repos.records.getAll(); // triHasVisibleHistory
    });
    say('١) تبويبُ السجل — بناءٌ واحد: ${f(tab)}');

    // ── ٢) البحثُ في السجل: ثمانيةُ أحرف ─────────────────────────────────
    // كلُّ حرفٍ يضبط `patientSearchProvider` فيُعاد بناءُ التبويب كاملاً.
    final landing = meas(() {
      for (var i = 1; i <= 8; i++) {
        clinicCards(
          clinics: [clinic],
          month: '2026-08',
          records: repos.records.getAll(),
          prosthetics: repos.prosthetics.getAll(),
          debts: repos.debts.getAll(),
        );
        repos.records.getAll();
      }
    });
    say('٢) البحثُ في السجل — ثمانيةُ أحرف: ${f(landing)}');

    // ── ٣) البحثُ داخل عيادة: ثمانيةُ أحرف ───────────────────────────────
    // `onChanged: (_) => setState(() {})` ⇒ بناءٌ كاملٌ لكلِّ حرف،
    // و`clinicPatients` تقرأ ثلاثةَ جداول.
    final pmap = buildPatientMap(
      repos.records.getAll(),
      repos.prosthetics.getAll(),
      repos.debts.getAll(),
    );
    final inClinic = meas(() {
      for (var i = 1; i <= 8; i++) {
        clinicPatients(
          clinic,
          patientMap: pmap,
          records: repos.records.getAll(),
          prosthetics: repos.prosthetics.getAll(),
          debts: repos.debts.getAll(),
          archivedKeys: const <String>{},
        );
      }
    });
    say('٣) البحثُ داخل عيادة — ثمانيةُ أحرف: ${f(inClinic)}');

    // ── ٤) فتحُ ملفِّ المريض ───────────────────────────────────────────────
    //
    // **أخطرُ ما وجدتُه**: صفوفُ الملف الثلاثةُ (`_records`/`_pros`/`_debts`)
    // **خواصُّ لا حقول**، وكلُّ استعمالٍ لها يُعيد التنفيذَ كاملاً:
    //   `_records` ← `_byIdentity(_recordsRaw)` ← `_identityNow()`
    //   و`_identityNow()` تبني `[.._recordsRaw, .._prosRaw, .._debtsRaw]`
    //   و**`_prosRaw` مسحٌ كاملٌ لجدول التركيبات**.
    // وعددُ الاستعمالات في الملف: `_records` خمسٌ · `_pros` خمسٌ ·
    // `_debts` أربعٌ = **أربعةَ عشرَ** استعمالاً.
    List<JMap> recordsRaw() => [
          for (final r in repos.records.getByPatient(patient))
            if ('${r['clinic'] ?? ''}' == clinic) r,
        ];
    final prosMemo = repos.prosthetics.getAll().cast<JMap>();
    // ⚠ **نسختانِ صريحتان.** في نسختي الأولى عدّلتُ `prosRaw` لتقرأ من
    //   القائمة المذكّرة، **فلوّثتُ رقمَ «قبل»** وصار يقيس ما بعد الإصلاح
    //   ويُظهر «0.7×» بلا معنى. فالفصلُ الآن صريحٌ لا ضمنيّ.
    List<JMap> prosRawBefore() => [
          for (final r in repos.prosthetics.getAll())
            if ('${r['patient_name'] ?? r['name'] ?? ''}' == patient &&
                '${r['clinic'] ?? ''}' == clinic)
              r,
        ];
    List<JMap> prosRawAfter() => [
          for (final r in prosMemo)
            if ('${r['patient_name'] ?? r['name'] ?? ''}' == patient &&
                '${r['clinic'] ?? ''}' == clinic)
              r,
        ];
    List<JMap> debtsRaw() => [
          for (final d in repos.debts.getDebtsByPatient(patient))
            if ('${d['clinic'] ?? ''}' == clinic) d,
        ];

    // استعمالٌ واحدٌ من الخواصّ الثلاثة (كما `_byIdentity` تفعل).
    void oneUseBefore() {
      final rows = [...recordsRaw(), ...prosRawBefore(), ...debtsRaw()];
      rows.length;
    }

    void oneUse() {
      final rows = [...recordsRaw(), ...prosRawAfter(), ...debtsRaw()];
      rows.length;
    }

    final one = meas(oneUseBefore);
    say('٤أ) استعمالٌ **واحدٌ** من صفوف الملف: ${f(one)}');

    final fourteen = meas(() {
      for (var i = 0; i < 14; i++) {
        oneUseBefore();
      }
    });
    say('٤ب) **أربعةَ عشرَ** استعمالاً (بناءٌ واحدٌ للملف): ${f(fourteen)}');

    // وللمقارنة: لو حُسبت مرةً واحدةً وأُعيد استعمالُها.
    final memo = meas(() {
      final r = recordsRaw();
      final pr = prosRawAfter();
      final d = debtsRaw();
      for (var i = 0; i < 14; i++) {
        (r.length + pr.length + d.length);
      }
    });
    say('٤ج) لو حُسبت مرةً واحدة: ${f(memo)}   '
        '⇒ **${(fourteen.us / memo.us).toStringAsFixed(1)}×**');

    // ── ٥) الضغطُ المستمرُّ من الرئيسية ثم فتحُ الملف ──────────────────────
    // نفسُ كلفةِ (٤ب) لأن الملفَّ هو ما يُفتح — يُضاف إليها بناءُ الرئيسية.
    say('');
    say('٥) الضغطُ المستمرُّ ثم فتحُ الملف = كلفةُ (٤ب) نفسُها، '
        'مضافاً إليها بناءُ الشاشة التي منها الفتح.');

    // ── بعد م234: نفسُ الأنماطِ من مصدرٍ مذكّر ─────────────────────────────
    say('');
    final tabAfter = meas(() {
      clinicCards(
        clinics: [clinic],
        month: '2026-08',
        records: recMemo,
        prosthetics: prosMemo,
        debts: debMemo,
      );
      recMemo.length; // triHasVisibleHistory
    });
    say('بعد ١) تبويبُ السجل — بناءٌ واحد: ${f(tabAfter)}');

    final landingAfter = meas(() {
      for (var i = 1; i <= 8; i++) {
        clinicCards(
          clinics: [clinic],
          month: '2026-08',
          records: recMemo,
          prosthetics: prosMemo,
          debts: debMemo,
        );
        recMemo.length;
      }
    });
    say('بعد ٢) البحثُ في السجل — ثمانيةُ أحرف: ${f(landingAfter)}   '
        '⇒ **${(landing.us / landingAfter.us).toStringAsFixed(1)}×**');

    final inClinicAfter = meas(() {
      for (var i = 1; i <= 8; i++) {
        clinicPatients(
          clinic,
          patientMap: pmap,
          records: recMemo,
          prosthetics: prosMemo,
          debts: debMemo,
          archivedKeys: const <String>{},
        );
      }
    });
    say('بعد ٣) البحثُ داخل عيادة — ثمانيةُ أحرف: ${f(inClinicAfter)}   '
        '⇒ **${(inClinic.us / inClinicAfter.us).toStringAsFixed(1)}×**');

    final profileAfter = meas(() {
      for (var i = 0; i < 14; i++) {
        oneUse();
      }
    });
    say('بعد ٤) فتحُ الملف — أربعةَ عشرَ استعمالاً: ${f(profileAfter)}   '
        '⇒ **${(fourteen.us / profileAfter.us).toStringAsFixed(1)}×**');

    // ── برهانُ التطابق: نفسُ الصفوف من المذكّر ومن القراءةِ المباشرة ───────
    final direct = clinicPatients(clinic,
        patientMap: pmap,
        records: repos.records.getAll(),
        prosthetics: repos.prosthetics.getAll(),
        debts: repos.debts.getAll(),
        archivedKeys: const <String>{});
    final memoRows = clinicPatients(clinic,
        patientMap: pmap,
        records: recMemo,
        prosthetics: prosMemo,
        debts: debMemo,
        archivedKeys: const <String>{});
    if (direct.length != memoRows.length) {
      throw StateError('م234: اختلافُ عددِ الصفوف '
          '${direct.length} ≠ ${memoRows.length}');
    }
    for (var i = 0; i < direct.length; i++) {
      final a = direct[i].agg;
      final b = memoRows[i].agg;
      if (a.name != b.name ||
          a.total != b.total ||
          a.grossTotal != b.grossTotal ||
          a.debtTotal != b.debtTotal ||
          a.debtRemaining != b.debtRemaining ||
          a.labTotal != b.labTotal ||
          a.visitCount != b.visitCount ||
          direct[i].hasDebt != memoRows[i].hasDebt ||
          direct[i].phones != memoRows[i].phones) {
        throw StateError('م234: اختلافٌ في الصف $i (${a.name})');
      }
    }
    say('');
    say('برهانُ التطابق: ${direct.length} صفَّ عيادةٍ — الاسمُ والإجماليُّ '
        'والإجماليُّ الخامُ والدينُ والمتبقّي ومجموعُ المخبر وعددُ الزيارات '
        'والهواتفُ — مطابقةٌ صفاً بصفٍّ وبنفس الترتيب ✅');

    File('/agent/workspace/m234_bench.txt').writeAsStringSync(out.toString());
    real.close();
    tmp.deleteSync(recursive: true);
  }, timeout: const Timeout(Duration(minutes: 15)));
}
