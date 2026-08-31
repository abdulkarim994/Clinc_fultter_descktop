/// م298/ي-8 — **المرحلةُ ٣**: قائمةُ المرضى بلا قراءةِ الجداول الثلاثة.
///
/// ## ما قِيس سابقاً وما تغيّر
///
/// م289 قاس فتحَ شاشة السجلات على حجمِ حسابِ المالك: **~211.6 مث**، منها
/// **84% قراءةٌ** و14% بناءٌ و2% فرز. وأسقط بالقياس فكرتين:
///
///   • «اعرضْ أحدثَ 20 مريضاً وحدَهم» ⇒ **99.8 مث = أبطأُ من بناءِ الكلّ**،
///     لأن تصفيةَ الصفوف تمرُّ عليها كلِّها فتُضاف كلفتُها ولا تُطرح.
///   • و«التجميعُ في SQL» ⇒ مصدرُ حقيقةٍ ثانٍ لـ14 حقلاً ماليّاً ⇒ **رُفض**
///     (نفسُ سببِ رفضِ ترقيةِ الحقول في ي-2/م284).
///
/// 🔴 **والذي تغيّر**: تلك التصفيةُ كانت **في Dart بعد قراءةِ الكلّ**. وبعد
/// م294/م296 صار متاحاً ما لم يكن: **البدءُ من جدولِ المرضى** (1,561 صفّاً ·
/// مفهرسٌ على `last_visit`) ثم قراءةُ صفوفِ أولئك المرضى **بالفهرس**
/// (`idx_records_patient_id` من phase4.1) — فلا يُقرأ صفٌّ لمريضٍ لا يُعرض.
///
/// وهذا **ما طلبه المالكُ نصّاً**: «يحمّل ملفَّ المرضى (الفهرس) لضمان بقاء
/// التطبيق بنفس السرعة».
///
/// ## 🔴 والصحّةُ قبل السرعة — وهي شرطُ الشحن لا زينتُه
///
/// `buildPatientMap` تجمع بمفتاح **(اسم\|عيادة)** وتقسم الهويةَ عند تعدُّد
/// الهواتف (م90). فتغذيتُها بصفوفِ بعضِ المرضى تصحّ **بشرطٍ واحدٍ صريح**:
/// أن تُقرأ **كلُّ** صفوفِ ذلك المريض لا بعضُها — وإلا انقلب قرارُ الانقسام
/// أو نقص مجموعٌ ماليّ. ولذلك يُقرأ بـ`patient_id` (وهو **مفتاحُ الاسم**
/// من phase4.1) لا بعيادةٍ ولا بتاريخ.
///
/// فهذا المسبارُ **يقيس ويُثبت معاً**: كلُّ حقلٍ في `PatientAgg` للمرضى
/// المعروضين يجب أن يطابق قيمتَه من الخريطة الكاملة — **حقلاً بحقل**.
/// وإن اختلف حرفٌ فالتصميمُ يُرفض ولو كان أسرعَ مئةَ ضعف.
///
///     flutter test --no-pub test/perf/m298_patients_page_probe.dart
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

const _ownerUid = 'm298-owner';
const _reps = 5;
const _pageSize = 20;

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

/// بصمةُ كلِّ حقلٍ ماليٍّ ومعروضٍ في [PatientAgg] — **بالقروش الصحيحة**.
///
/// درسُ م281: المقارنةُ بالعشريّات تُنتج فروقاً وهميةً (`332316.8900000001`)
/// لأن جمعَ الفواصل غيرُ تجميعيٍّ وترتيبُ الصفوف يتغيّر.
Map<String, Object> _fingerprint(String key, PatientAgg a) => {
      '$key.total': (a.total * 100).round(),
      '$key.grossTotal': (a.grossTotal * 100).round(),
      '$key.debtTotal': (a.debtTotal * 100).round(),
      '$key.debtRemaining': (a.debtRemaining * 100).round(),
      '$key.labTotal': (a.labTotal * 100).round(),
      '$key.labPaid': (a.labPaid * 100).round(),
      '$key.visitCount': a.visitCount,
      '$key.lastDate': a.lastDate,
      '$key.name': a.name,
      '$key.clinic': a.clinic,
      '$key.identity': a.identity,
      '$key.phone': a.phone,
      '$key.anyPros': a.anyPros,
      '$key.anyReport': a.anyReport,
      '$key.firstClinic': '${a.firstClinic}',
      '$key.services': (a.services.toList()..sort()).join('|'),
      '$key.allPhones': (a.allPhones.toList()..sort()).join('|'),
    };

void main() {
  test('م298 — قائمةُ المرضى: من جدولِ المرضى لا من الجداول الثلاثة', () {
    final tmp = Directory.systemTemp.createTempSync('m298_');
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
    // phase4.1 تضع `patient_id = TRIM(patient_name)` — والزرعُ الخامُّ لا
    // يمرّ بالهجرة، فيُملأ هنا كما تفعل الهجرةُ حرفياً.
    for (final t in ['records', 'prosthetics', 'debts']) {
      db.db.execute('''UPDATE $t SET patient_id = TRIM(
          COALESCE(NULLIF(TRIM(IFNULL(patient_name,'')),''),
                   json_extract(data,'\$.name')))
        WHERE IFNULL(patient_id,'') = '';''');
    }
    db.db.execute('ANALYZE');

    final nRec = db
        .query('SELECT COUNT(*) c FROM records WHERE _deleted = 0')
        .first['c'] as int;
    final nPat = db
        .query('SELECT COUNT(*) c FROM patients WHERE _deleted = 0')
        .first['c'] as int;

    // ── المسارُ القائم: ثلاثُ قراءاتٍ كاملةٍ + بناءٌ كامل ─────────────────
    final current = _timeMedian(() {
      final r = repos.records.getAll().cast<JMap>();
      final s = repos.prosthetics.getAll().cast<JMap>();
      final d = repos.debts.getAll().cast<JMap>();
      buildPatientMap(r, s, d, collectEntries: false);
    });

    final fullMap = buildPatientMap(
      repos.records.getAll().cast<JMap>(),
      repos.prosthetics.getAll().cast<JMap>(),
      repos.debts.getAll().cast<JMap>(),
      collectEntries: false,
    );

    // ── المسارُ المقترح: صفحةُ مرضى ⇒ صفوفُهم بالفهرس ⇒ بناءٌ لهم وحدَهم ──
    //
    // 🔴 ويُقرأ بـ`patient_id` (مفتاحُ الاسم) فتُجلب **كلُّ** صفوفِ المريض
    // عبر عياداته كلِّها — شرطُ صحّةِ قرارِ الانقسام (م90).
    List<String> pageNames() {
      final rows = db.query(
          'SELECT patient_id, name FROM patients WHERE _deleted = 0 '
          'ORDER BY last_visit DESC LIMIT ?',
          [_pageSize]);
      return [
        for (final r in rows)
          '${(r['patient_id'] as String?)?.trim().isNotEmpty == true
              ? r['patient_id']
              : r['name']}',
      ];
    }

    List<JMap> rowsOf(String table, List<String> pids) {
      if (pids.isEmpty) return const [];
      final marks = List.filled(pids.length, '?').join(',');
      final rows = db.query(
          'SELECT * FROM $table WHERE _deleted = 0 '
          'AND TRIM(patient_id) IN ($marks)',
          pids);
      return [for (final r in rows) parseRowDataInPlace(r).cast<String, Object?>()];
    }

    final proposed = _timeMedian(() {
      final pids = pageNames();
      final r = rowsOf('records', pids);
      final s = rowsOf('prosthetics', pids);
      final d = rowsOf('debts', pids);
      buildPatientMap(r, s, d, collectEntries: false);
    });

    // ── 🔴 والصحّة: حقلاً بحقلٍ للمرضى المعروضين ──────────────────────────
    final pids = pageNames();
    final pageMap = buildPatientMap(
      rowsOf('records', pids),
      rowsOf('prosthetics', pids),
      rowsOf('debts', pids),
      collectEntries: false,
    );

    // مفاتيحُ الخريطةِ الجزئيةِ يجب أن تكون **مجموعةً فرعيةً** من الكاملة،
    // وقيمُها مطابقةً حرفياً.
    final diffs = <String>[];
    var compared = 0;
    for (final e in pageMap.entries) {
      final full = fullMap[e.key];
      if (full == null) {
        diffs.add('مفتاحٌ لا وجودَ له في الكاملة: ${e.key}');
        continue;
      }
      final a = _fingerprint(e.key, full);
      final b = _fingerprint(e.key, e.value);
      for (final k in a.keys) {
        if (a[k] != b[k]) diffs.add('$k: كامل=«${a[k]}» صفحة=«${b[k]}»');
      }
      compared++;
    }

    // وكم صفّاً قرأ كلُّ مسار؟ — الرقمُ الذي يقرّر النموَّ مع العمر.
    final rowsReadProposed = rowsOf('records', pids).length +
        rowsOf('prosthetics', pids).length +
        rowsOf('debts', pids).length;
    final rowsReadCurrent = repos.records.getAll().length +
        repos.prosthetics.getAll().length +
        repos.debts.getAll().length;

    final bar = '═' * 76;
    stdout.writeln('\n$bar');
    stdout.writeln('م298 · قائمةُ المرضى · سجلات $nRec · مرضى (جدول) $nPat · '
        'مرضى (خريطة) ${fullMap.length}');
    stdout.writeln('─' * 76);
    stdout.writeln('المسارُ القائم (٣ قراءاتٍ + بناءٌ كامل) : '
        '${_ms(current)} مث · $rowsReadCurrent صفّاً');
    stdout.writeln('المقترحُ (صفحةُ $_pageSize مريضاً بالفهرس) : '
        '${_ms(proposed)} مث · $rowsReadProposed صفّاً '
        '⇒ ×${(current / (proposed == 0 ? 1 : proposed)).toStringAsFixed(1)}');
    stdout.writeln('─' * 76);
    stdout.writeln('مرضى في الصفحة: ${pageMap.length} · قُورنوا: $compared');
    stdout.writeln(diffs.isEmpty
        ? '✅ **صفرُ فرقٍ** — ١٧ حقلاً لكلِّ مريضٍ مطابقٌ حرفياً'
        : '❌ ${diffs.length} فرقاً — أوّلُها:\n  ${diffs.take(8).join('\n  ')}');
    stdout.writeln(bar);

    // ── 🔴 وسؤالُ التغطية: هل يفوت الترقيمُ مريضاً؟ ──────────────────────
    //
    // الخريطةُ الكاملةُ تُنتج مجموعةً لكلِّ (اسم|عيادة) **من صفوف الأولاد**.
    // فلو كان في الأولاد اسمٌ **لا صفَّ له في جدول المرضى** لَما وصلَه
    // الترقيمُ أبداً ⇒ **مريضٌ يختفي من القائمة**. وهذا أخطرُ من بطء.
    final childNames = <String>{
      for (final t in ['records', 'prosthetics', 'debts'])
        for (final r in db.query(
            'SELECT DISTINCT TRIM(patient_id) pid FROM $t WHERE _deleted = 0'))
          if ('${r['pid'] ?? ''}'.isNotEmpty) '${r['pid']}',
    };
    final tableNames = <String>{
      for (final r in db.query(
          'SELECT TRIM(COALESCE(NULLIF(TRIM(IFNULL(patient_id,\'\')),\'\'), name)) k '
          'FROM patients WHERE _deleted = 0'))
        if ('${r['k'] ?? ''}'.isNotEmpty) '${r['k']}',
    };
    final orphanNames = childNames.difference(tableNames);
    stdout.writeln('أسماءٌ في صفوف الأولاد        : ${childNames.length}');
    stdout.writeln('أسماءٌ في جدول المرضى         : ${tableNames.length}');
    stdout.writeln('🔴 أسماءٌ **لا صفَّ لها** في الجدول: ${orphanNames.length}'
        '${orphanNames.isEmpty ? " ✅" : " ⚠️ ستختفي من الترقيم"}');
    stdout.writeln(bar);

    // 🔴 الصحّةُ شرطٌ لا تقرير: فرقٌ واحدٌ ⇒ التصميمُ مرفوضٌ ولو كان أسرع.
    expect(diffs, isEmpty,
        reason: '🔴 التصميمُ يغيّر رقماً ⇒ يُرفض ولو كان أسرعَ مئةَ ضعف');
    expect(compared, greaterThan(0), reason: 'بلا مرضى لا معنى للمقارنة');

    db.close();
    tmp.deleteSync(recursive: true);
  }, timeout: const Timeout(Duration(minutes: 30)));
}
