/// ي-2 — **مسبارُ قرارٍ قبل أوّل سطر**: كم تكلف القراءةُ النحيفةُ للديون فعلاً؟
///
/// ## 🔴 تصحيحٌ لرقمٍ نشرتُه في م282
///
/// قِستُ هناك أنّ «قراءةً نحيفةً للديون» تكلف **33.9 مث بدل 159 (×4.7)**.
/// وذلك الإسقاطُ كان **ناقصاً**: اقتصر على الأعمدة الحقيقية
/// (`id · patient_name · total_amount · paid_amount · remaining · status`)
/// — بينما الحساباتُ المالية تقرأ من صفِّ الدين أيضاً:
///
///     date · type · clinic · prostheticId · recordId · name · phone ·
///     service · installments · total · totalAmount · paidAmount · createdAt
///
/// وهذه كلُّها **تعيش داخل كتلة `data` JSON** لا كأعمدة (جدولُ `debts` بلا
/// عمود `date` أصلاً — اكتشافُ م279). ⇒ فرقمُ ×4.7 **حدٌّ أعلى لا مكسبٌ
/// حقيقيّ**، ونشرُه بلا هذا التحفّظ كان خطأً مني.
///
/// ## فالسؤالُ الصحيح
///
/// ثلاثةُ مساراتٍ تُقاس هنا، وكلُّها تُنتج **نفسَ الحقول التي يحتاجها
/// الحساب** — فالمقارنةُ عادلة:
///
///   ١) **الكامل**: `SELECT *` + `parseRowDataInPlace` (الحالُ اليوم).
///   ٢) **json_extract**: القاعدةُ تستخرج الحقولَ المطلوبةَ بنفسها، فلا
///      تُنقل كتلةُ JSON إلى Dart ولا تُفكّ فيها.
///   ٣) **الأعمدةُ وحدَها** (الإسقاطُ الناقص) — يُقاس **للمقارنة فقط**، وهو
///      ما نشرتُه خطأً في م282.
///
///     flutter test --no-pub test/perf/y2_lean_probe.dart
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../finance/money_db_fixture.dart' show seedRawRows;
import 'm222_data.dart' hide JMap;

typedef JMap = Map<String, Object?>;

const _ownerUid = 'y2-probe-owner';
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

/// الحقولُ التي تقرأها المساراتُ المالية من صفِّ الدين، مستخرَجةً من
/// الأعمدة الحقيقية وما في كتلة JSON — **بلا نقصان**.
const _leanSql = '''
SELECT id, patient_name, total_amount, paid_amount, remaining, status,
       json_extract(data, '\$.date')          AS date,
       json_extract(data, '\$.type')          AS type,
       json_extract(data, '\$.clinic')        AS clinic,
       json_extract(data, '\$.prostheticId')  AS prostheticId,
       json_extract(data, '\$.recordId')      AS recordId,
       json_extract(data, '\$.name')          AS name,
       json_extract(data, '\$.phone')         AS phone,
       json_extract(data, '\$.service')       AS service,
       json_extract(data, '\$.total')         AS total,
       json_extract(data, '\$.totalAmount')   AS totalAmount,
       json_extract(data, '\$.paidAmount')    AS paidAmount,
       json_extract(data, '\$.createdAt')     AS createdAt
FROM debts WHERE _deleted = 0
''';

const _colsOnlySql = 'SELECT id, patient_name, total_amount, paid_amount, '
    'remaining, status FROM debts WHERE _deleted = 0';

void main() {
  test('ي-2 — كم تكلف القراءةُ النحيفةُ للديون فعلاً', () {
    final tmp = Directory.systemTemp.createTempSync('y2_probe_');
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
    final nDebts =
        db.query('SELECT COUNT(*) c FROM debts WHERE _deleted = 0').first['c'];

    final full = _timeMedian(() => repos.debts.getAll());
    final lean = _timeMedian(() => db.query(_leanSql));
    final colsOnly = _timeMedian(() => db.query(_colsOnlySql));

    // 🔴 **وحارسُ الصحّة قبل أيِّ رقمِ سرعة**: القراءةُ النحيفةُ لا تُقبل
    // إن فقدت حقلاً أو غيّرت قيمة. فتُقارَن **صفاً بصفٍّ وحقلاً بحقل**
    // مع المسار الكامل — ولو نقص حقلٌ واحدٌ سقط البند كلُّه.
    const checked = [
      'id', 'patient_name', 'total_amount', 'paid_amount', 'remaining',
      'status', 'date', 'type', 'clinic', 'prostheticId', 'recordId',
      'name', 'phone', 'service', 'total', 'totalAmount', 'paidAmount',
    ];
    final fullRows = {
      for (final r in repos.debts.getAll()) '${r['id']}': r,
    };
    final leanRows = {
      for (final r in db.query(_leanSql)) '${r['id']}': r,
    };
    expect(leanRows.length, fullRows.length, reason: 'عددُ الصفوف اختلف');
    final mismatches = <String>[];
    for (final e in fullRows.entries) {
      final l = leanRows[e.key];
      if (l == null) {
        mismatches.add('صفٌّ مفقود: ${e.key}');
        continue;
      }
      for (final k in checked) {
        final a = e.value[k];
        final b = l[k];
        // المقارنةُ نصّيةٌ متسامحةٌ مع نوعِ الرقم (5 مقابل 5.0) وحدَه.
        final same = a == b ||
            (a is num && b is num && a.toDouble() == b.toDouble()) ||
            (a == null && b == null) ||
            '$a' == '$b';
        if (!same) mismatches.add('${e.key}/$k: «$a» ≠ «$b»');
      }
    }

    // ── البديلُ الثالث: **ترقيةُ الحقول أعمدةً** ─────────────────────
    //
    // وصفُ ي-1 في الخارطة يقول «حقولاً **مرقّاةً أعمدةً أصلاً**» — وهو
    // صحيحٌ لجدول السجلات، **وغيرُ صحيحٍ للديون**: حقولُها الساخنةُ في
    // كتلة JSON. فهذا يقيس السقفَ الحقيقيَّ لو رُقّيت أعمدةً (ترحيلٌ +
    // تعبئةٌ رجعية) — أي «هل يستحقُّ تغييرُ شكلِ التخزين؟».
    //
    // ⚠️ وترقيةُ الأعمدة **تغييرُ شكلِ تخزين**، فموضعُها **قبل** أن تتعبّأ
    // القاعدةُ ببياناتِ سنةٍ حقيقية — لا بعدها.
    for (final c in ['d_date', 'd_type', 'd_clinic', 'd_pros_id']) {
      db.db.execute('ALTER TABLE debts ADD COLUMN $c TEXT;');
    }
    db.db.execute('''
UPDATE debts SET
  d_date     = json_extract(data, '\$.date'),
  d_type     = json_extract(data, '\$.type'),
  d_clinic   = json_extract(data, '\$.clinic'),
  d_pros_id  = json_extract(data, '\$.prostheticId')
''');
    db.db.execute('ANALYZE');
    const promotedSql = 'SELECT id, patient_name, total_amount, paid_amount, '
        'remaining, status, d_date, d_type, d_clinic, d_pros_id '
        'FROM debts WHERE _deleted = 0';
    final promoted = _timeMedian(() => db.query(promotedSql));

    final bar = '═' * 74;
    stdout.writeln('\n$bar');
    stdout.writeln('ي-2 · مسبارُ الديون · $nDebts صفَّ دَين');
    stdout.writeln('─' * 74);
    stdout.writeln('الكامل (SELECT * + فكُّ JSON)      : ${_ms(full)} مث');
    stdout.writeln('النحيف بـjson_extract (كلُّ الحقول): ${_ms(lean)} مث '
        '⇒ ×${(full / lean).toStringAsFixed(1)}');
    stdout.writeln('الأعمدةُ وحدَها (إسقاطٌ **ناقص**)   : ${_ms(colsOnly)} مث '
        '⇒ ×${(full / colsOnly).toStringAsFixed(1)}  ← ما نشرتُه خطأً في م282');
    stdout.writeln('النحيف بأعمدةٍ **مرقّاة** (ترحيل)  : ${_ms(promoted)} مث '
        '⇒ ×${(full / promoted).toStringAsFixed(1)}');
    stdout.writeln('─' * 74);
    stdout.writeln(mismatches.isEmpty
        ? '✅ تطابقٌ تامٌّ: ${fullRows.length} صفاً × ${checked.length} حقلاً'
        : '❌ ${mismatches.length} اختلافاً — أوّلُها:\n  '
            '${mismatches.take(6).join('\n  ')}');
    stdout.writeln(bar);

    expect(mismatches, isEmpty,
        reason: '🔴 القراءةُ النحيفةُ تفقد حقلاً أو تغيّر قيمةً ⇒ لا تُشحن');
  }, timeout: const Timeout(Duration(minutes: 30)));
}
