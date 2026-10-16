/// م478-أ/ب — أدواتُ قياسٍ مشتركةٌ لمسابيرِ النافذةِ الساخنة.
///
/// كانت `tool/probe/hot_window_probe.dart` تستورد هذا الملفَّ ولا وجودَ له
/// (فجوةٌ من م478-أ/ب). يوفّر هنا: مجلداً مؤقتاً، وفتحَ قاعدةٍ مشفّرةٍ موقَّعةٍ
/// بالمالك، وبذرَ مقياسِ م222 بشكلِ العشرِ سنين، وذروةَ RSS.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';

import 'm222_data.dart' hide JMap;

typedef JMap = Map<String, Object?>;

/// مجلدٌ مؤقتٌ للقياس (يُحذَف في `finally`).
Directory m478aTmpDir(String prefix) =>
    Directory.systemTemp.createTempSync(prefix);

/// يفتح قاعدةً مشفَّرةً (مفتاحُ اختبارٍ ثابت) موقَّعةً بمالكٍ واحد.
///
/// يعيد السجلَّ `(db, repos)` — والعنصرُ الثاني يُتجاهَل غالباً.
(LocalDb, Repositories) openEncrypted(String path, String ownerUid) {
  final db = LocalDb.open(path, encryptionKey: 'a' * 64);
  db.setOwnerUid(ownerUid);
  return (db, Repositories(db));
}

/// يبذر `scale` صفّاً من مولّدِ م222 بشكلِ **العشر سنين** (120 شهراً)،
/// مختوماً بالمالك. يطابق نمط `m472_scale_probe` حرفياً لأجل قابلية المقارنة.
void seedM222(LocalDb db, int scale, String ownerUid) {
  final gen = M222Generator(total: scale).build();
  for (final e in gen.rows.entries) {
    for (final r in e.value) {
      r['owner_uid'] = ownerUid;
    }
    m478aSeedRaw(db, e.key, e.value);
  }
  for (final t in ['records', 'prosthetics']) {
    db.db.execute('''
UPDATE $t SET date = printf('%04d-%02d-%02d',
  2017 + ((rowid % 120) / 12),
  1 + ((rowid % 120) % 12),
  1 + (rowid % 28))
''');
  }
}

/// إدخالٌ بـSQL خام — منقولٌ عن `m472_scale_probe.seedRaw`.
int m478aSeedRaw(LocalDb db, String table, List<Map<String, Object?>> rows) {
  if (rows.isEmpty) return 0;
  final info = db.query('PRAGMA table_info($table)');
  final cols = {for (final r in info) '${r['name']}'};
  final union = <String>{};
  for (final r in rows) {
    union.addAll(r.keys);
  }
  final dropped = union.where((k) => !cols.contains(k)).toList();
  if (dropped.isNotEmpty) {
    throw StateError('m478a: مفاتيحُ لا أعمدةَ لها في $table: $dropped');
  }
  final keys = union.toList();
  final ph = List.filled(keys.length, '?').join(', ');
  final stmt = db.db.prepare(
      'INSERT OR REPLACE INTO $table (${keys.join(', ')}) VALUES ($ph)');
  db.db.execute('BEGIN');
  try {
    for (final r in rows) {
      stmt.execute([for (final k in keys) r[k]]);
    }
    db.db.execute('COMMIT');
  } catch (e) {
    db.db.execute('ROLLBACK');
    rethrow;
  } finally {
    stmt.close();
  }
  return rows.length;
}

/// ذروةُ RSS للعملية بالميغابايت (Le>RSS على لينكس ≠ ذاكرةَ هاتف).
double maxRssMb() => ProcessInfo.maxRss / (1024 * 1024);

/// يُعيد قراءةَ كلِّ صفوفِ جدولٍ غيرِ محذوفةٍ (مع عبارةِ المالك).
List<JMap> m478aRawRows(LocalDb db, String table) {
  final oc = db.ownerClause();
  return db
      .query('SELECT * FROM $table WHERE _deleted = 0${oc.sql}', oc.params)
      .cast<JMap>();
}
