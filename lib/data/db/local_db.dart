/// ============================================================================
///  LocalDb — the native SQL surface (mirror of services/sqlite-native.service)
/// ============================================================================
///
///  The Vue app routed every read/write through a small set of primitives
///  (query / queryFirst / execute / upsertRecord / bulkUpsert / softDelete /
///  ownerClause ...). This class is their literal Dart twin over
///  `package:sqlite3` (synchronous — the same execution model as
///  better-sqlite3 on the desktop build).
///
///  It also owns the cross-cutting state the JS services kept at module level:
///    • the account-isolation owner uid (defense-in-depth scoping)
///    • the persistent device id (metadata table — the JS twin mirrored
///      localStorage into the same metadata store)
///    • the HLC clock instance + its persistence into `metadata`
///    • the row <-> storage converters (parseRowData / prepareForStorage)
///    • the sync kick hook (wired by the sync engine in M2)
library;

import 'dart:convert';

import 'package:sqlite3/sqlite3.dart' as sq;

import '../../core/money.dart' show toCents;
import '../../core/utils/js_compat.dart';
import '../../core/utils/uid.dart' show secureSuffix;
import '../sync/hlc.dart';
import 'bootstrap.dart';

/// A database row / record travelling through repositories and the sync
/// engine — the Dart twin of the plain JS object.
typedef Row = Map<String, Object?>;

typedef OwnerClause = ({String sql, List<Object?> params});

/// Kick hook — the delta sync engine registers itself here (M2). Mirrors the
/// lazy `import('sync/engine').kickSync()` in base.repository.js.
typedef SyncKick = void Function();

class LocalDb {
  LocalDb._(this.db, this.deviceId) {
    // Keep SUM in SQLite. Convert legacy third-decimal expenses with the
    // same signed decimal rule used for payments and server summaries.
    db.createFunction(
      functionName: 'clinic_minor_v3',
      argumentCount: const sq.AllowedArgumentCount(1),
      deterministic: true,
      function: (args) => toCents(args.first),
    );
  }

  /// م268/د-8ب — مخبأُ الإعدادات المُركَّبة، **على القاعدة لا على المستودع**.
  ///
  /// `SettingsRepository` يُنشأ في مواضعَ عدّةٍ بلا حاويةٍ مشتركة
  /// (`clinic_access` و`archive_store` وغيرُهما ينشئانه عند الطلب)، فمخبأٌ
  /// داخل المستودع يضيع مع كلِّ نسخةٍ جديدة. والقاعدةُ كائنٌ واحدٌ لكلِّ
  /// جهاز، فهي الموضعُ الطبيعيّ.
  ///
  /// والصلاحيةُ تُقرَّر ببصمةٍ **مشتقّةٍ من جدول الإعدادات نفسِه** لا
  /// بإبطالٍ يدويّ — انظر `SettingsRepository.assembledConfig`.
  Map<String, Object?>? cfgCache;
  String? cfgStamp;

  /// م472/P4 — مخبأُ **عرض الأشعة القديم** (صفوفُ الإعدادات النائمة
  /// `cfg:s:xrayMeta…`/`cfg:l:patientXrays…`) بالبصمة نفسِها.
  ///
  /// يُقرأ في ردمِ الأشعة عند الدخول، و`applyAutoSync` يُستدعى في **كلِّ
  /// بناءٍ للصدفة** (تنقّلُ تبويبٍ مثلاً) — فكان تركيبُ العرض القديم يقع من
  /// الصفر في كلِّ مرّة، فوق صفوفٍ تنمو لكلِّ صورة. والبصمةُ مشتقّةٌ من جدول
  /// الإعدادات، فتُكلّفه صفراً حتى تتغيّر الإعدادات فعلاً — ويبقى صحيحاً
  /// لأنها تلتقط أيَّ كتابةٍ مهما كان بابُها (نمطُ م268 نفسُه).
  Map<String, Object?>? retiredXrayCache;
  String? retiredXrayStamp;

  /// Open (creating + migrating if needed) the clinic database at [path] and
  /// load the device id + HLC snapshot. Mirrors sqlite-core init order.
  factory LocalDb.open(
    String path, {
    bool phoneIdentityEnabled = false,
    String? encryptionKey,
    String? deviceIdSeed,
  }) {
    final db = openBootstrappedDb(
      path,
      phoneIdentityEnabled: phoneIdentityEnabled,
      encryptionKey: encryptionKey,
    );
    final deviceId = _loadOrCreateDeviceId(db, seed: deviceIdSeed);
    final local = LocalDb._(db, deviceId);
    local._restoreHlc();
    return local;
  }

  /// Wrap an already-open (bootstrapped) handle — used by tests.
  factory LocalDb.fromDatabase(sq.Database db) {
    final deviceId = _loadOrCreateDeviceId(db);
    final local = LocalDb._(db, deviceId);
    local._restoreHlc();
    return local;
  }

  final sq.Database db;

  /// Stable per-install device id (suffix of every HLC this device mints).
  final String deviceId;

  /// This database's hybrid logical clock (persisted into `metadata`).
  final Hlc hlc = Hlc();

  SyncKick? _syncKick;

  /// The sync engine registers its kick here (no-op until M2 wires it).
  void setSyncKicker(SyncKick? kick) => _syncKick = kick;

  // دفعة صفر/ج — عمق المعاملة والركلة المؤجَّلة.
  //
  // مسارات المال متعددة الكتابات (حفظ زيارة بدين، دفع قسط، حذف تعاقبي)
  // كانت سلاسل upsert مستقلة بلا معاملة: انهيار في المنتصف يترك حالة نصفية
  // (دين بلا سجل دفعته، دخل شهر مختل) بلا مسار إصلاح. `transaction` تغلّفها
  // ذرّياً عبر SAVEPOINT المتداخلة، وتؤجّل ركلة المزامنة إلى ما بعد الالتزام
  // فتصير ركلةً واحدة للعملية كلها لا ركلةً لكل صف.
  int _txDepth = 0;
  bool _kickPending = false;
  bool _bookingKick = false;
  bool get bookingKick => _bookingKick;

  /// حالة للقراءة فقط: نجاح نقطة حفظ داخلية ليس التزاماً نهائياً.
  bool get isInTransaction => _txDepth > 0;

  /// Kick the delta sync engine after a local write (best-effort, never throws).
  /// أثناء معاملة: تؤجَّل الركلة إلى الالتزام النهائي.
  void kickSync({bool booking = false}) {
    _bookingKick = _bookingKick || booking;
    if (_txDepth > 0) {
      _kickPending = true;
      return;
    }
    try {
      _syncKick?.call();
    } catch (_) {
      /* ignore */
    } finally {
      _bookingKick = false;
    }
  }

  /// ينفّذ [body] ذرّياً. المعاملات تتداخل بأمان عبر SAVEPOINT، فيمكن أن
  /// يستدعي مسارٌ مغلَّف آخرَ مغلَّفاً (أو bulkUpsert) دون تعارض. الفشل يُرجع
  /// الحالة إلى ما قبل الغلاف الخارجي كاملاً. ركلة المزامنة تُطلق مرة واحدة
  /// بعد نجاح الغلاف الخارجي فقط.
  T transaction<T>(T Function() body) {
    final outer = _txDepth == 0;
    final sp = 'sp_${_txDepth}_${DateTime.now().microsecondsSinceEpoch}';
    if (outer) {
      db.execute('BEGIN IMMEDIATE');
    } else {
      db.execute('SAVEPOINT $sp');
    }
    final priorBookingKick = _bookingKick;
    final priorKick = _kickPending;
    _txDepth++;
    try {
      final result = body();
      if (outer) {
        db.execute('COMMIT');
      } else {
        db.execute('RELEASE $sp');
      }
      // COMMIT itself can fail (deferred constraints or full storage).
      // Leave the transaction exactly once, after COMMIT or in the catch.
      _txDepth--;
      if (outer && _kickPending) {
        _kickPending = false;
        kickSync();
      }
      return result;
    } catch (e) {
      _txDepth--;
      _bookingKick = priorBookingKick;
      _kickPending = priorKick;
      if (outer) {
        if (!db.autocommit) db.execute('ROLLBACK');
      } else if (!db.autocommit) {
        db.execute('ROLLBACK TO $sp');
        db.execute('RELEASE $sp');
      }
      rethrow;
    }
  }

  // ── Account-isolation owner scope (mirror of setOwnerUid/ownerClause) ─────
  static final Expando<Map<String, int>> _tableStamps =
      Expando<Map<String, int>>('localDbTableStamps');

  static Object _stampTarget(LocalDb db) {
    try {
      return db.db;
    } catch (_) {
      return db;
    }
  }

  /// Record a mutation to [table] so per-table read caches (like settings)
  /// invalidate only when that table changes rather than on global DB writes.
  static void onTableMutated(LocalDb db, String table) {
    final target = _stampTarget(db);
    final map = _tableStamps[target] ??= <String, int>{};
    map[table] = (map[table] ?? 0) + 1;
  }

  /// Monotonic mutation counter for [table] on [db]'s underlying connection.
  static int tableMutationStamp(LocalDb db, String table) {
    final map = _tableStamps[_stampTarget(db)];
    return map?[table] ?? 0;
  }

  static final RegExp _writeVerbRe = RegExp(
    r'^\s*(INSERT|UPDATE|DELETE|REPLACE)\b',
    caseSensitive: false,
  );
  static final RegExp _settingsTableRe = RegExp(
    r'\bsettings\b',
    caseSensitive: false,
  );

  String? _ownerUid;

  /// Account-scoped local mutation policy, installed by the membership session.
  /// Server-origin upserts bypass it; repositories invoke it before dirtying.
  void Function(String table, Row? row)? guardMemberWrite;

  void setOwnerUid(String? uid) {
    final next = (uid == null || uid.isEmpty) ? null : uid;
    if (_ownerUid != next) {
      _ownerUid = next;
      onTableMutated(this, 'settings');
    }
  }

  String? getOwnerUid() => _ownerUid;

  /// Owner predicate + params. When an owner is active we accept rows that
  /// belong to this uid OR are unstamped legacy rows (owner_uid IS NULL).
  ///
  /// م469 — 🔴 **`+` الأحادية مقصودة**: تمنع SQLite من اختيار
  /// `idx_*_owner` لهذا الشرط. كلُّ صفوف قاعدة الجهاز لحسابٍ واحد (الخروج
  /// يحذف صفوف الحساب الآخر — `onboarding_service`)، ففهرسُ الحساب لا يصفّي
  /// شيئاً؛ ومع ذلك كان المخطِّطُ يختاره بدل فهرس التاريخ فتنقلب القراءةُ
  /// «المقصورة على شهر» إلى مسحٍ للجدول كلِّه (`MULTI-INDEX OR`). مقيسٌ على
  /// 300 ألف سجلّ بمحرّك SQLCipher: قراءةُ الشهر 411←80 مث · مجموعُ الشهر
  /// 288←52 · بحثُ المرضى FTS **21,174←1 مث**. والدلالةُ لم تتغيّر حرفاً —
  /// `+x` تساوي `x` قيمةً وتُسقط الفهرسَ فقط. انظر [ownerPredicate].
  OwnerClause ownerClause([String prefix = 'AND']) {
    if (_ownerUid == null) return (sql: '', params: const []);
    return (sql: ' $prefix ${ownerPredicate()}', params: [_ownerUid]);
  }

  /// م469 — نصُّ شرط الحساب الوحيد في المشروع (بلا بادئة AND). [alias]
  /// لاسم الجدول في الاستعلامات المركّبة (مثل `p.` في وصل فهرس البحث).
  /// كلُّ موضعٍ يكتب شرطَ الحساب بنفسه يجب أن يمرَّ من هنا — ويحرسه
  /// `test/m469_phase0_scale_test.dart`.
  static String ownerPredicate([String alias = '']) =>
      '(+${alias}owner_uid = ? OR +${alias}owner_uid IS NULL)';

  // ── Primitives ─────────────────────────────────────────────────────────────

  List<Row> query(String sql, [List<Object?> params = const []]) {
    final rs = db.select(sql, params.map(_bindable).toList());
    return [for (final r in rs) Map<String, Object?>.from(r)];
  }

  Row? queryFirst(String sql, [List<Object?> params = const []]) {
    final rows = query(sql, params);
    return rows.isEmpty ? null : rows.first;
  }

  void execute(String sql, [List<Object?> params = const []]) {
    if (params.isEmpty) {
      db.execute(sql);
    } else {
      db.execute(sql, params.map(_bindable).toList());
    }
    if (_writeVerbRe.hasMatch(sql) && _settingsTableRe.hasMatch(sql)) {
      onTableMutated(this, 'settings');
    }
  }

  static ({String sql, List<String> updCols}) _buildUpsertSql(
    String table,
    List<String> cols,
  ) {
    final placeholders = List.filled(cols.length, '?').join(', ');
    final updCols = <String>[
      for (final c in cols)
        if (c != 'id') c,
    ];
    final updates = updCols.isEmpty
        ? 'DO NOTHING'
        : 'DO UPDATE SET ${updCols.map((c) => '$c = ?').join(', ')}';
    // Suppress SQLite's datetime('now') default on a cache refill. Missing
    // creation times stay unknown, and partial updates keep the old value.
    final unknownClock =
        const {'expenses', 'records', 'debts', 'prosthetics'}.contains(table) &&
        !cols.contains('created_at');
    final sql =
        "INSERT INTO $table (${cols.join(', ')}${unknownClock ? ', created_at' : ''}) "
        "VALUES ($placeholders${unknownClock ? ', NULL' : ''}) "
        'ON CONFLICT(id) $updates';
    return (sql: sql, updCols: updCols);
  }

  /// Insert-or-update one record — literal port of native.upsertRecord():
  /// only columns present on the record participate, and the conflict target
  /// is the `id` primary key.
  void upsertRecord(String table, Row record, List<String> columns) {
    final cols = columns.where(record.containsKey).toList();
    if (cols.isEmpty) return;
    final built = _buildUpsertSql(table, cols);
    final params = <Object?>[
      for (final c in cols) record[c],
      for (final c in built.updCols) record[c],
    ];
    execute(built.sql, params);
    onTableMutated(this, table);
  }

  /// Bulk insert-or-update inside one transaction (native.bulkUpsert twin).
  /// يعيد استخدام `transaction` كي يتداخل بأمان إن نُودي من داخل معاملة أكبر.
  void bulkUpsert(String table, List<Row> records, List<String> columns) {
    if (records.isEmpty) return;
    transaction(() {
      final stmts =
          <
            String,
            ({
              sq.PreparedStatement stmt,
              List<String> cols,
              List<String> updCols,
            })
          >{};
      try {
        for (final r in records) {
          final cols = columns.where(r.containsKey).toList();
          if (cols.isEmpty) continue;
          final key = cols.join('\x00');
          final cached = stmts.putIfAbsent(key, () {
            final built = _buildUpsertSql(table, cols);
            return (
              stmt: db.prepare(built.sql),
              cols: cols,
              updCols: built.updCols,
            );
          });
          final params = <Object?>[
            for (final c in cached.cols) _bindable(r[c]),
            for (final c in cached.updCols) _bindable(r[c]),
          ];
          cached.stmt.execute(params);
        }
        onTableMutated(this, table);
      } finally {
        for (final entry in stmts.values) {
          entry.stmt.close();
        }
      }
    });
  }

  /// Legacy soft delete (no tombstone stamping — kept only as the fallback the
  /// base repository uses when the row can't be read back).
  void softDelete(String table, String id) {
    final oc = ownerClause();
    execute(
      "UPDATE $table SET _deleted = 1, updated_at = datetime('now') "
      'WHERE id = ?${oc.sql}',
      [id, ...oc.params],
    );
    onTableMutated(this, table);
  }

  /// Account-scoped read of one live row by id.
  Row? getById(String table, String id) {
    final oc = ownerClause();
    return queryFirst(
      'SELECT * FROM $table WHERE id = ? AND _deleted = 0${oc.sql}',
      [id, ...oc.params],
    );
  }

  /// Rows modified after [timestamp] (account-scoped; includes tombstones —
  /// identical to the JS original).
  List<Row> getModifiedSince(String table, int timestamp) {
    final oc = ownerClause();
    return query(
      'SELECT * FROM $table WHERE _mod > ?${oc.sql} ORDER BY _mod ASC',
      [timestamp, ...oc.params],
    );
  }

  final List<void Function()> _beforeClose = [];

  /// Connection-owned read functions may hold native prepared statements.
  /// Release those before closing the handle (especially important on Windows).
  void beforeClose(void Function() release) => _beforeClose.add(release);

  void close() {
    for (final release in _beforeClose) {
      release();
    }
    _beforeClose.clear();
    db.close();
  }

  // ── HLC persistence into metadata (hlcPersistence.js equivalent) ──────────

  static const _hlcMetaKey = 'hlc_state';

  void _restoreHlc() {
    final row = queryFirst('SELECT value FROM metadata WHERE key = ?', const [
      _hlcMetaKey,
    ]);
    final raw = row?['value'];
    if (raw is String && raw.isNotEmpty) {
      try {
        final m = jsonDecode(raw) as Map<String, dynamic>;
        hlc.restore((
          ms: (m['ms'] as num?)?.toInt() ?? 0,
          counter: (m['counter'] as num?)?.toInt() ?? 0,
        ));
      } catch (_) {
        /* fresh install / corrupt snapshot — harmless */
      }
    }
    hlc.setPersister((s) {
      try {
        execute(
          'INSERT OR REPLACE INTO metadata(key, value, updated_at) '
          "VALUES (?, ?, datetime('now'))",
          [
            _hlcMetaKey,
            jsonEncode({'ms': s.ms, 'counter': s.counter}),
          ],
        );
      } catch (_) {
        /* best-effort */
      }
    });
  }

  // ── Device id (device.service.js equivalent, metadata-backed) ─────────────

  static const _deviceMetaKey = 'device_id';

  static String _loadOrCreateDeviceId(sq.Database db, {String? seed}) {
    final rs = db.select('SELECT value FROM metadata WHERE key = ?', const [
      _deviceMetaKey,
    ]);
    if (rs.isNotEmpty) {
      final v = rs.first['value'];
      if (v is String && v.isNotEmpty) return v;
    }
    // م192/أ — بذرة من ملفٍ جانبي ناجٍ من المسح المصنعي: قاعدةٌ جديدة على
    // الجهاز نفسه تستأنف معرّفَ التنصيب القديم، فلا يتسجّل الجهاز الفيزيائي
    // صفاً جديداً على الخادم بعد كل خروجٍ مصنعي (علة عدّ الأجهزة الجذرية).
    final sd = seed?.trim() ?? '';
    if (sd.isNotEmpty) {
      db.execute(
        'INSERT OR REPLACE INTO metadata(key, value, updated_at) '
        "VALUES (?, ?, datetime('now'))",
        [_deviceMetaKey, sd],
      );
      return sd;
    }
    // م335 — المصدرُ الآمنُ المشترك (`Random.secure`) لا `Random()` عارياً.
    final id = 'd${jsNow().toRadixString(36)}${secureSuffix()}';
    db.execute(
      'INSERT OR REPLACE INTO metadata(key, value, updated_at) '
      "VALUES (?, ?, datetime('now'))",
      [_deviceMetaKey, id],
    );
    return id;
  }
}

/// Convert a Dart value into a SQLite-bindable one, matching how the JS bridge
/// stored values: nested objects/arrays are JSON-encoded, booleans become 0/1.
Object? _bindable(Object? v) {
  if (v is bool) return v ? 1 : 0;
  if (v is Map || v is List) return jsonEncode(v);
  return v;
}

// ── Row <-> storage converters (db-adapter.service.js twins) ────────────────

/// Merge the `data` JSON blob back over the columns — literal port of
/// parseRowData(): blob fields OVERWRITE column fields on clash, the raw
/// `data` string is kept, and `_deleted` is stripped from the result.
Row? parseRowData(Row? row) {
  if (row == null) return null;
  return parseRowDataInPlace(Map<String, Object?>.from(row));
}

/// م266/د — نفسُ العمل **بلا النسخة الثانية**.
///
/// `LocalDb.query` يُخصّص خريطةً جديدةً لكلِّ صفٍّ أصلاً، ثم كان
/// `parseRowData` يُخصّص ثانيةً فوقها. أي **تخصيصان لكلِّ صف**: مئتا ألفِ
/// خريطةٍ لقراءةِ مئةِ ألفِ صف. والقياس عند 100 ألف: `SELECT *` الخام
/// **882 مث** بينما `getAll()` **1,357 مث** — أي **475 مث** كلُّها عملُ
/// دارت فوق الاستعلام.
///
/// 🔴 يُستعمل **فقط** حيث تكون الخريطةُ مملوكةً للمُستدعي وطازجةً من
/// `query` — أي لم يرَها أحدٌ بعد. وأيُّ استعمالٍ على خريطةٍ مشتركةٍ
/// يعدّلها في مكانها، وهو ما يمنعه [parseRowData] بالنسخ الدفاعيّ.
Row parseRowDataInPlace(Row row) {
  final data = row['data'];
  if (data is String) {
    try {
      final parsed = jsonDecode(data);
      if (parsed is Map<String, dynamic>) {
        row.addAll(parsed);
      }
    } catch (_) {
      /* keep raw */
    }
  }
  row.remove('_deleted');
  return row;
}

/// Split a record into known columns + a serialized `data` blob of the rest,
/// stamping `_mod` / `updated_at` — literal port of prepareForStorage().
Row prepareForStorage(Row record, List<String> knownColumns) {
  final row = <String, Object?>{};
  final extra = <String, Object?>{};
  for (final e in record.entries) {
    if (knownColumns.contains(e.key)) {
      row[e.key] = e.value;
    } else {
      extra[e.key] = e.value;
    }
  }
  if (extra.isNotEmpty) {
    row['data'] = jsonEncode(extra);
  }
  row['_mod'] = jsNow();
  row['updated_at'] = jsIsoNow();
  return row;
}
