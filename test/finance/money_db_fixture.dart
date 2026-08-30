/// قاعدةٌ مزروعةٌ حقيقيةٌ للاختبارات المالية.
///
/// 🔴 **لماذا لا تكفي صفوفُ المولّد الخام** (درسٌ من م278): حقولٌ إلزاميةٌ
/// مثل `date` و`clinic` في جدول الديون **لا عمودَ لها** — تعيش داخل كتلة
/// `data` JSON. فقراءةُ صفوف المولّد مباشرةً تُعطي صفوفاً **بلا تاريخ**،
/// فتسقط كلُّ حساباتِ الديون صامتةً ويبدو أنّ «لا ديونَ مفتوحة».
///
/// المسارُ الحقيقيُّ يمرّ بالقاعدة: `SELECT` ← `parseRowDataInPlace` يدمج
/// الكتلةَ فوق الأعمدة. فأيُّ اختبارٍ ماليٍّ يجب أن يمرّ بنفس المسار، وإلا
/// كان يختبر شكلاً لا وجودَ له في الإنتاج.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:path/path.dart' as p;

import '../perf/m222_data.dart' hide JMap;

typedef JMap = Map<String, Object?>;

/// قاعدةٌ مزروعةٌ + صفوفُها كما تقرأها الشاشاتُ فعلاً.
class MoneyFixture {
  MoneyFixture._(this._tmp, this.db, this.repos, this.records,
      this.prosthetics, this.debts, this.months, this.clinics);

  final Directory _tmp;
  final LocalDb db;
  final Repositories repos;

  /// صفوفٌ **مفكوكةٌ** كما يُرجعها `getAll()` في الإنتاج.
  final List<JMap> records;
  final List<JMap> prosthetics;
  final List<JMap> debts;

  final List<String> months;
  final List<String> clinics;

  void dispose() {
    db.close();
    _tmp.deleteSync(recursive: true);
  }
}

const _ownerUid = 'money-fixture-owner';

/// إدخالٌ بـSQL خام بمفاتيحِ **اتحادِ** كلِّ الصفوف.
///
/// ⚠ صفوفُ السجلات غيرُ متجانسةِ الشكل (الزيارةُ المدفوعة بلا `debtId`،
/// ودفعةُ الدَّين معه). فأخذُ مفاتيحِ الصفِّ الأول يُسقط أعمدةً صامتاً
/// ويكسر كلَّ وصلةِ دَين.
int seedRawRows(LocalDb db, String table, List<JMap> rows) {
  if (rows.isEmpty) return 0;
  final info = db.query('PRAGMA table_info($table)');
  final cols = {for (final r in info) '${r['name']}'};
  final union = <String>{};
  for (final r in rows) {
    union.addAll(r.keys);
  }
  final dropped = union.where((k) => !cols.contains(k)).toList();
  if (dropped.isNotEmpty) {
    throw StateError('مفاتيحُ لا أعمدةَ لها في $table: $dropped');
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
  } catch (_) {
    db.db.execute('ROLLBACK');
    rethrow;
  } finally {
    stmt.close();
  }
  return rows.length;
}

/// يبني قاعدةً مشفَّرةً كالإنتاج، يزرع فيها [total] صفاً، ويقرأ الصفوفَ
/// **بنفس مسار الشاشات**.
MoneyFixture buildMoneyFixture({int total = 6000}) {
  final tmp = Directory.systemTemp.createTempSync('money_fx_');
  final db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'),
      encryptionKey: 'a' * 64);
  db.setOwnerUid(_ownerUid);
  final repos = Repositories(db);

  final gen = M222Generator(total: total).build();
  for (final e in gen.rows.entries) {
    for (final r in e.value) {
      r['owner_uid'] = _ownerUid;
    }
    seedRawRows(db, e.key, e.value.cast<JMap>());
  }
  db.db.execute('ANALYZE');

  // 🔴 القراءةُ عبر المستودعات — نفسُ ما تفعله الشاشة، بفكِّ كتلة JSON.
  final records = repos.records.getAll().cast<JMap>();
  final prosthetics = repos.prosthetics.getAll().cast<JMap>();
  final debts = repos.debts.getAll().cast<JMap>();

  final months = <String>{
    for (final r in [...records, ...prosthetics, ...debts])
      if ('${r['date'] ?? ''}'.length >= 7) '${r['date']}'.substring(0, 7),
  }.toList()
    ..sort();

  return MoneyFixture._(tmp, db, repos, records, prosthetics, debts, months,
      kM222Clinics);
}
