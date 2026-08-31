/// ي-8/ب — **المسبارُ الحاسم**: هل تُبنى قائمةُ المرضى في SQL بدل سحبِ
/// كلِّ صفٍّ إلى Dart؟
///
/// ## ما أسقطه المسبارُ الأول (ي-8/أ)
///
/// عند 11,500 صفّاً (حجمُ حسابِ المالك): فتحُ الشاشة **263.3 مث** — منها
/// **68% قراءةٌ** (177.7 مث) و**31% بناءُ الخريطة** (81.1 مث).
///
/// 🔴 و**الفكرةُ البديهيةُ سقطت بالقياس**: بناءُ أحدثِ 20 مريضاً وحدَهم كلّف
/// **99.8 مث** أي **×0.8 — أبطأُ من بناءِ الكلّ**. لأن تصفيةَ الصفوف تمرُّ
/// على الصفوف كلِّها أصلاً، فتُضاف كلفتُها ولا تُطرح. فـ«الترقيمُ» على
/// مستوى التجميع **لا يُجدي**، والمكسبُ ليس في تقليلِ ما نبنيه.
///
/// ## فالفرضيةُ الباقية: المكسبُ في **ألّا نسحب الصفوف أصلاً**
///
/// قائمةُ المرضى **تجميعٌ** (اسمٌ · هاتفٌ · آخرُ زيارةٍ · عدَدٌ · مجاميع).
/// ونحن نسحب 11,500 صفّاً ونفكُّ كتلةَ JSON لكلٍّ منها **ثم** نجمع في Dart.
/// و`GROUP BY` يفعلها داخلَ المحرّك بلا نقلِ صفٍّ واحدٍ إلى Dart.
///
/// 🔴 **وهذا مسبارُ قرارٍ لا اقتراحُ شحن**: إن ثبت المكسبُ فالبندُ يحتاج
/// بعدَه حراسةَ **بصمةِ المال** (م278) حقلاً بحقل، لأن مجاميعَ القائمة
/// **أرقامٌ مالية** — وقاعدةُ المالك: لا يتغيّر رقمٌ ماليٌّ بقرش. وإن لم
/// يثبت، يُعاد تشكيلُ ي-8 أو يُسقَط كما أُسقط ي-2 (م284).
///
///     flutter test --no-pub test/perf/y8_sql_aggregate_probe.dart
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

const _ownerUid = 'y8b-probe-owner';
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
  test('ي-8/ب — التجميعُ في SQL مقابل سحبِ كلِّ صفّ', () {
    final tmp = Directory.systemTemp.createTempSync('y8b_probe_');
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
    db.db.execute('ANALYZE');

    // ── المسارُ القائم ────────────────────────────────────────────────────
    final current = _timeMedian(() {
      final r = repos.records.getAll().cast<JMap>();
      final s = repos.prosthetics.getAll().cast<JMap>();
      final d = repos.debts.getAll().cast<JMap>();
      buildPatientMap(r, s, d);
    });

    // ── والتجميعُ في المحرّك ──────────────────────────────────────────────
    //
    // 🔴 الهويةُ هنا **الهاتفُ من الكتلة** لا عمودٌ مرقّى: مسبارُ ي-7 قاس
    // أنّ 15% من الصفوف **ترث** هويتَها ولا تحملها، فالتجميعُ على
    // `json_extract(...phone)` وحدَه **يفصل الوارثَ عن أصله** — وهذا فرقٌ
    // في **عددِ المرضى** لا في الأداء. فيُقاس ويُعلَن، لا يُخفى.
    const sql = '''
SELECT json_extract(data, '\$.phone')  AS phone,
       json_extract(data, '\$.name')   AS name,
       COUNT(*)                        AS n,
       MAX(date)                       AS lastDate,
       SUM(COALESCE(json_extract(data, '\$.price'), 0))  AS total
FROM records
WHERE _deleted = 0
GROUP BY phone, name
''';
    final sqlOnly = _timeMedian(() => db.query(sql));
    final rowsFromSql = db.query(sql);

    // وكم مريضاً يعطي كلُّ مسار؟
    final map = buildPatientMap(
      repos.records.getAll().cast<JMap>(),
      repos.prosthetics.getAll().cast<JMap>(),
      repos.debts.getAll().cast<JMap>(),
    );

    final bar = '═' * 76;
    stdout.writeln('\n$bar');
    stdout.writeln('ي-8/ب · التجميعُ في SQL · سجلات ${repos.records.getAll().length}');
    stdout.writeln('─' * 76);
    stdout.writeln('المسارُ القائم (قراءةٌ + بناءٌ في Dart) : ${_ms(current)} مث');
    stdout.writeln('التجميعُ في المحرّك (GROUP BY)          : ${_ms(sqlOnly)} مث '
        '⇒ ×${(current / sqlOnly).toStringAsFixed(1)}');
    stdout.writeln('─' * 76);
    stdout.writeln('مرضى بالمسار القائم : ${map.length}');
    stdout.writeln('صفوفٌ من GROUP BY   : ${rowsFromSql.length}');
    stdout.writeln('⚠️  الفارقُ ليس خطأً في القياس بل **فرقٌ دلاليّ**: المسارُ');
    stdout.writeln('    القائمُ يوحّد الوارثَ بأصله ويضمُّ التركيباتَ والديون،');
    stdout.writeln('    وGROUP BY أعلاه على جدولٍ واحدٍ وبالهاتفِ الحرفيِّ فقط.');
    stdout.writeln('    فالمكسبُ الزمنيُّ سقفٌ نظريٌّ لا نتيجةٌ جاهزةُ الشحن.');
    stdout.writeln(bar);

    expect(rowsFromSql, isNotEmpty);
    expect(map, isNotEmpty);

    db.close();
    tmp.deleteSync(recursive: true);
  }, timeout: const Timeout(Duration(minutes: 30)));
}
