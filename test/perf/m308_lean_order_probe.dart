/// م308/ي-8ب — **سقفُ الترقيمِ بمسحٍ نحيفٍ للترتيب**: يُقاس قبل أن يُبنى.
///
/// ## لماذا هذا المسبار
///
/// م308 أسقط مصدرَ ترتيبِ ي-8 (جدولُ المرضى): عمودٌ يتقادم · صفٌّ لكلِّ
/// اسمٍ لا لكلِّ عيادة · والفرزُ الافتراضيُّ لا عمودَ له · والدَّينُ يُنشئ
/// مجموعةً. ⇒ فالرقمُ ×9.9 يقيس ترقيماً يُنتج **قائمةً غيرَ المعروضة**.
///
/// والطريقُ الباقي: **مسحٌ نحيفٌ بالأعمدة** (بلا فكِّ كتلةِ JSON) يحسب
/// مفاتيحَ الترتيب **بنفسِ دوالِّ Dart حرفياً** — فلا مصدرَ حقيقةٍ ثانياً —
/// ثم تُقرأ الصفوفُ الكاملةُ **لصفحةٍ واحدةٍ فقط**.
///
/// 🔴 **وحقيقةٌ خامسةٌ ظهرت عند أوّلِ تشغيل**: `records` **لا عمودَ `name`
/// فيه** — عمودُه `patient_name`، و`buildPatientMap` يجمع بـ`r['name']`
/// أي **من كتلةِ JSON**. فحتى «المسحُ النحيف» يلزمه `json_extract` للاسم
/// **وللنشاط** ⇒ يمسّ الكتلةَ لا يتجنّبها. والسقفُ **أدنى من ×9.9 حتماً**
/// لأن المسحَ يبقى على كلِّ الصفوف. فإن كان المكسبُ هامشياً **يُسقَط البندُ** كما
/// أُسقط ي-1/ب وي-2 — ولا يُبنى مسارُ قراءةٍ ثانٍ لقائمةٍ يراها المالكُ
/// كلَّ يوم بلا مقابلٍ يستحقّه.
///
///     flutter test --no-pub test/perf/m308_lean_order_probe.dart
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
  test('م308/ب — سقفُ المسحِ النحيفِ للترتيب', () {
    final tmp = Directory.systemTemp.createTempSync('m308_');
    final db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'),
        encryptionKey: 'a' * 64);
    const uid = 'm308-owner';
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

    final clinic = '${db.query("SELECT clinic, COUNT(*) c FROM records "
            "WHERE _deleted = 0 AND IFNULL(clinic,'') <> '' "
            'GROUP BY clinic ORDER BY c DESC LIMIT 1').first['clinic']}';

    // ── أ) المسارُ القائم: الجداولُ الثلاثةُ ثم الخريطةُ ثم صفوفُ العيادة ──
    final fullPath = _timeMedian(() {
      final r = repos.records.getAll();
      final q = repos.prosthetics.getAll();
      final d = repos.debts.getAll();
      final m = buildPatientMap(r, q, d, collectEntries: false);
      clinicPatients(clinic,
          patientMap: m,
          records: r.cast<JMap>(),
          prosthetics: q.cast<JMap>(),
          debts: d.cast<JMap>());
    });

    // ── ب) المسحُ النحيف: أعمدةٌ فقط، ثم مفاتيحُ الترتيب بدوالِّ Dart ─────
    //
    // 🔴 لا `SELECT *`: أعمدةٌ محدَّدةٌ + استخراجُ `_activityAt` وحدَه من
    // الكتلة. فلا فكَّ كتلةٍ كاملةً ولا بناءَ مجمِّعات.
    var leanRows = 0;
    var pagedNames = 0;
    final leanScan = _timeMedian(() {
      final rows = <(String, num)>[];
      // 🔴 وحقيقةٌ سادسة: `prosthetics` **لا عمودَ `clinic` فيه** (عمودُه
      // `clinic_id`)، و`records` عمودُه `clinic`. فحتى مرشِّحُ العيادة
      // يختلف بين الجدولين، ويُقرأ من الكتلة في أحدهما.
      for (final (t, cl) in [
        ('records', 'clinic'),
        ('prosthetics', "json_extract(data, '\$.clinic')"),
      ]) {
        for (final r in db.query(
            "SELECT json_extract(data, '\$.name') name, date, _mod, "
            "json_extract(data, '\$._activityAt') a "
            'FROM $t WHERE _deleted = 0 AND $cl = ?',
            [clinic])) {
          // نفسُ صيغةِ Dart حرفياً: `_activityAt` وإلا تاريخُ الصفِّ بالمللي.
          final act = (r['a'] as num?) ?? 0;
          final d = '${r['date'] ?? ''}';
          final key = act != 0
              ? act
              : (d.isEmpty
                  ? 0
                  : (DateTime.tryParse(d)?.millisecondsSinceEpoch ?? 0));
          rows.add(('${r['name'] ?? ''}'.trim(), key));
        }
      }
      leanRows = rows.length;
      // أقصى مفتاحٍ لكلِّ اسم (نظيرُ `agg.lastActivity`).
      final byName = <String, num>{};
      for (final (nm, k) in rows) {
        if (nm.isEmpty) continue;
        if (k > (byName[nm] ?? 0)) byName[nm] = k;
      }
      final names = byName.keys.toList()
        ..sort((a, b) => byName[b]!.compareTo(byName[a]!));
      pagedNames = names.take(20).length;
    });

    // ── ج) ثم قراءةُ صفوفِ صفحةٍ واحدةٍ كاملةً وبناؤها ────────────────────
    final pageBuild = _timeMedian(() {
      final rows = <(String, num)>[];
      for (final (t, cl) in [
        ('records', 'clinic'),
        ('prosthetics', "json_extract(data, '\$.clinic')"),
      ]) {
        for (final r in db.query(
            "SELECT json_extract(data, '\$.name') name, "
            "json_extract(data, '\$._activityAt') a "
            'FROM $t WHERE _deleted = 0 AND $cl = ?',
            [clinic])) {
          final act = (r['a'] as num?) ?? 0;
          rows.add(('${r['name'] ?? ''}'.trim(), act));
        }
      }
      final byName = <String, num>{};
      for (final (nm, k) in rows) {
        if (nm.isEmpty) continue;
        if (k > (byName[nm] ?? 0)) byName[nm] = k;
      }
      final page = (byName.keys.toList()
            ..sort((a, b) => byName[b]!.compareTo(byName[a]!)))
          .take(20)
          .toList();
      // صفوفُ هؤلاء وحدَهم — بالفهرس على الاسم.
      final marks = List.filled(page.length, '?').join(',');
      final recs = [
        for (final r in db.query(
            'SELECT * FROM records WHERE _deleted = 0 '
            "AND json_extract(data, '\$.name') IN ($marks)",
            page))
          parseRowDataInPlace(r).cast<String, Object?>()
      ];
      final pros = [
        for (final r in db.query(
            'SELECT * FROM prosthetics WHERE _deleted = 0 '
            "AND json_extract(data, '\$.name') IN ($marks)",
            page))
          parseRowDataInPlace(r).cast<String, Object?>()
      ];
      final dbts = [
        for (final r in db.query(
            'SELECT * FROM debts WHERE _deleted = 0 AND patient_name IN ($marks)',
            page))
          parseRowDataInPlace(r).cast<String, Object?>()
      ];
      final m = buildPatientMap(recs, pros, dbts, collectEntries: false);
      clinicPatients(clinic,
          patientMap: m, records: recs, prosthetics: pros, debts: dbts);
    });

    final bar = '═' * 78;
    stdout.writeln('\n$bar');
    stdout.writeln('م308/ب · عيادةُ «$clinic» · $leanRows صفّاً فيها · '
        'صفحةُ $pagedNames اسماً');
    stdout.writeln('─' * 78);
    stdout.writeln('  ${'أ) المسارُ القائم (كما يفتح اليوم)'.padRight(40)}'
        '${_ms(fullPath)} مث'.padLeft(12));
    stdout.writeln('  ${'ب) المسحُ النحيفُ للترتيب وحدَه'.padRight(40)}'
        '${_ms(leanScan)} مث'.padLeft(12));
    stdout.writeln('  ${'ج) نحيفٌ + قراءةُ صفحةٍ + بناؤها'.padRight(40)}'
        '${_ms(pageBuild)} مث'.padLeft(12));
    stdout.writeln('─' * 78);
    stdout.writeln('  ${'⇒ السقفُ الواقعيُّ (أ ÷ ج)'.padRight(40)}'
        '×${(fullPath / pageBuild).toStringAsFixed(1)}'.padLeft(12));
    stdout.writeln('─' * 78);
    stdout.writeln('🔴 والثمنُ: مسارُ قراءةٍ ثانٍ لقائمةٍ يراها المالكُ كلَّ '
        'يوم، وشاراتُها ماليةٌ');
    stdout.writeln('   ⇒ لا يُشحن إلا بإثباتِ شاراتٍ حقلاً بحقلٍ + شاهدٍ '
        'سالبٍ يصرخ.');
    stdout.writeln(bar);

    expect(leanRows, greaterThan(0), reason: 'عيادةٌ فارغةٌ ⇒ لا قياس');
    expect(pagedNames, greaterThan(0));

    db.close();
    tmp.deleteSync(recursive: true);
  }, timeout: const Timeout(Duration(minutes: 30)));
}
