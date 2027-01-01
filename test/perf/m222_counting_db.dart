/// م222 — وكيلٌ يَعدّ كلَّ استعلامٍ يمرّ من طبقة المستودعات.
///
///  لماذا `implements` لا `extends`: بانيا `LocalDb` الوحيدان مصنعان
///  (`open` و`fromDatabase`) والباني المولِّدُ خاصٌّ (`LocalDb._`) — فلا
///  سبيلَ لوريثٍ يستدعي `super`. والوكيلُ يكفي: كلُّ الأعضاء العامّة أساليبُ
///  نسخٍ عاديةٌ، و`Repositories(LocalDb)` يقبل أيَّ نوعٍ مطابقٍ للواجهة.
///
///  **ولا سطرَ واحدٍ تغيّر في `lib/`** — وهذا شرطُ المالك.
library;

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/sync/hlc.dart' show Hlc;
import 'package:sqlite3/sqlite3.dart' as sq;

class SqlStat {
  SqlStat(this.sql);
  final String sql;
  int calls = 0;
  int rows = 0;
  int micros = 0;
}

class CountingDb implements LocalDb {
  CountingDb(this._inner);
  final LocalDb _inner;

  @override
  void Function(String table, Row? row)? get guardMemberWrite =>
      _inner.guardMemberWrite;
  @override
  set guardMemberWrite(void Function(String table, Row? row)? guard) =>
      _inner.guardMemberWrite = guard;

  /// عدّاداتٌ تُصفَّر بين قياسٍ وآخر.
  int queries = 0;
  int rowsRead = 0;
  int writes = 0;
  final Map<String, SqlStat> bySql = {};
  bool trackSql = true;

  // م268 — مخبأُ الإعدادات يعيش على القاعدة، فالغلافُ يُمرّره إلى الداخل
  // بدل أن يحمل نسخةً ثانيةً: وإلا لرأى المستودعُ مخبأً ورأت القاعدةُ
  // مخبأً آخر، فيُقاس ما لا يقع في الإنتاج.
  @override
  Map<String, Object?>? get cfgCache => _inner.cfgCache;
  @override
  set cfgCache(Map<String, Object?>? v) => _inner.cfgCache = v;
  @override
  String? get cfgStamp => _inner.cfgStamp;
  @override
  set cfgStamp(String? v) => _inner.cfgStamp = v;

  // م472/P4 — نفسُ المبدأ لمخبأ «عرض الأشعة القديم»: يُمرَّر إلى الداخل.
  @override
  Map<String, Object?>? get retiredXrayCache => _inner.retiredXrayCache;
  @override
  set retiredXrayCache(Map<String, Object?>? v) => _inner.retiredXrayCache = v;
  @override
  String? get retiredXrayStamp => _inner.retiredXrayStamp;
  @override
  set retiredXrayStamp(String? v) => _inner.retiredXrayStamp = v;

  void reset() {
    queries = 0;
    rowsRead = 0;
    writes = 0;
    bySql.clear();
  }

  /// أولُ 120 محرفاً من الاستعلام — مفتاحُ تجميعٍ مقروء.
  static String _key(String sql) {
    final one = sql.replaceAll(RegExp(r'\s+'), ' ').trim();
    return one.length <= 120 ? one : one.substring(0, 120);
  }

  @override
  List<Row> query(String sql, [List<Object?> params = const []]) {
    final sw = Stopwatch()..start();
    final out = _inner.query(sql, params);
    sw.stop();
    queries++;
    rowsRead += out.length;
    if (trackSql) {
      final s = bySql.putIfAbsent(_key(sql), () => SqlStat(_key(sql)));
      s.calls++;
      s.rows += out.length;
      s.micros += sw.elapsedMicroseconds;
    }
    return out;
  }

  @override
  Row? queryFirst(String sql, [List<Object?> params = const []]) {
    final sw = Stopwatch()..start();
    final out = _inner.queryFirst(sql, params);
    sw.stop();
    queries++;
    if (out != null) rowsRead += 1;
    if (trackSql) {
      final s = bySql.putIfAbsent(_key(sql), () => SqlStat(_key(sql)));
      s.calls++;
      s.rows += out == null ? 0 : 1;
      s.micros += sw.elapsedMicroseconds;
    }
    return out;
  }

  @override
  Row? getById(String table, String id) {
    queries++;
    final out = _inner.getById(table, id);
    if (out != null) rowsRead += 1;
    if (trackSql) {
      final k = 'getById($table)';
      final s = bySql.putIfAbsent(k, () => SqlStat(k));
      s.calls++;
      s.rows += out == null ? 0 : 1;
    }
    return out;
  }

  @override
  void execute(String sql, [List<Object?> params = const []]) {
    writes++;
    _inner.execute(sql, params);
  }

  @override
  void upsertRecord(String table, Row record, List<String> columns) {
    writes++;
    _inner.upsertRecord(table, record, columns);
  }

  @override
  void bulkUpsert(String table, List<Row> records, List<String> columns) {
    writes += records.length;
    _inner.bulkUpsert(table, records, columns);
  }

  @override
  void softDelete(String table, String id) {
    writes++;
    _inner.softDelete(table, id);
  }

  @override
  List<Row> getModifiedSince(String table, int timestamp) {
    queries++;
    final out = _inner.getModifiedSince(table, timestamp);
    rowsRead += out.length;
    return out;
  }

  // ── تمريرٌ محض ───────────────────────────────────────────────────────────

  @override
  sq.Database get db => _inner.db;
  @override
  String get deviceId => _inner.deviceId;
  @override
  Hlc get hlc => _inner.hlc;
  @override
  void setSyncKicker(SyncKick? kick) => _inner.setSyncKicker(kick);
  @override
  bool get bookingKick => _inner.bookingKick;
  @override
  void kickSync({bool booking = false}) => _inner.kickSync(booking: booking);
  @override
  T transaction<T>(T Function() body) => _inner.transaction(body);
  @override
  bool get isInTransaction => _inner.isInTransaction;
  @override
  void setOwnerUid(String? uid) => _inner.setOwnerUid(uid);
  @override
  String? getOwnerUid() => _inner.getOwnerUid();
  @override
  OwnerClause ownerClause([String prefix = 'AND']) =>
      _inner.ownerClause(prefix);
  @override
  void beforeClose(void Function() release) => _inner.beforeClose(release);
  @override
  void close() => _inner.close();
}
