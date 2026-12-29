/// ============================================================================
///  Database bootstrap — mirrors the desktop sqlite-core.js init flow
/// ============================================================================
///
///  The Vue desktop core initialises better-sqlite3 synchronously:
///  create-if-missing → base DDL → shared migrations → ready. `package:sqlite3`
///  is also synchronous, so this file is a faithful structural mirror:
///
///    openBootstrappedDb(path) →  sqlite3.open → [schemaSql] → runMigrations()
///
///  The resulting file is byte-compatible with a database produced by the
///  existing app (same DDL strings, same migration pipeline, same
///  `PRAGMA user_version`), which is what enables:
///    • direct adoption of an existing clinic database file, and
///    • the Vue and Flutter apps running side-by-side during rollout.
library;

import 'dart:io' show Platform;

import 'package:sqlite3/sqlite3.dart';

import 'migrations.dart';
import 'db_key.dart' show pragmaKeyLiteral;
import 'schema_sql.dart';

/// [MigrationDb] shim over a raw `package:sqlite3` handle — the Dart twin of
/// the better-sqlite3 shim the desktop adapter injects into migrations.js.
class SqliteMigrationShim implements MigrationDb {
  SqliteMigrationShim(this.db);

  final Database db;

  @override
  void exec(String sql) {
    // Local activity rebuild also runs within a schema upgrade. A nested
    // savepoint lets it roll back without committing the outer migration.
    if (sql == 'BEGIN;') {
      db.execute('SAVEPOINT clinic_activity_rebuild');
    } else if (sql == 'COMMIT;') {
      db.execute('RELEASE clinic_activity_rebuild');
    } else if (sql == 'ROLLBACK;') {
      db.execute('ROLLBACK TO clinic_activity_rebuild; RELEASE clinic_activity_rebuild');
    } else {
      db.execute(sql);
    }
  }

  @override
  bool flagExists(String key) {
    final rows = db.select('SELECT 1 FROM metadata WHERE key = ?', [key]);
    return rows.isNotEmpty;
  }

  @override
  int countUpTo(String table, int cap) {
    final rows = db.select(
        'SELECT COUNT(*) AS n FROM (SELECT 1 FROM $table LIMIT $cap)');
    return (rows.first['n'] as int?) ?? 0;
  }

  @override
  void setFlag(String key) => db.execute(
      "INSERT OR REPLACE INTO metadata(key, value) VALUES (?, '1')", [key]);

  @override
  int getUserVersion() {
    final rows = db.select('PRAGMA user_version');
    if (rows.isEmpty) return 0;
    return (rows.first.values.first as num?)?.toInt() ?? 0;
  }

  @override
  bool triggerExists(String name) => db
      .select("SELECT 1 FROM sqlite_master WHERE type='trigger' AND name = ?",
          [name])
      .isNotEmpty;
}

/// Apply base schema + all shared migrations to an open handle. Idempotent —
/// safe to run on a brand-new file AND on an existing clinic database.
({bool syncColsPromoted}) bootstrapSchema(
  Database db, {
  bool phoneIdentityEnabled = false,
  void Function(String message)? warn,
}) {
  final shim = SqliteMigrationShim(db);
  final version = shim.getUserVersion();
  if (version > kLatestSchemaVersion) {
    throw StateError('A newer client is required to open this database');
  }
  ({bool syncColsPromoted}) migrate() {
    db.execute(schemaSql);
    return runMigrations(
      shim,
      phoneIdentityEnabled: phoneIdentityEnabled,
      warn: warn,
    );
  }
  if (version == kLatestSchemaVersion) return migrate();
  return atomicSchemaUpgrade(db, migrate);
}

/// DDL, data fixes and the version marker are one SQLite commit. Even if
/// the process dies at a statement boundary the previous queue stays intact.
T atomicSchemaUpgrade<T>(Database db, T Function() apply) {
  db.execute('SAVEPOINT clinic_upgrade');
  try {
    final result = apply();
    if (SqliteMigrationShim(db).getUserVersion() != kLatestSchemaVersion) {
      throw StateError('Upgrade incomplete');
    }
    db.execute('RELEASE clinic_upgrade');
    return result;
  } catch (_) {
    try {
      db.execute('ROLLBACK TO clinic_upgrade; RELEASE clinic_upgrade');
    } catch (_) {
      // SQLite may already have rolled back the transaction after an I/O error.
    }
    rethrow;
  }
}

/// م469 — إعداداتُ أداءٍ لقاعدةٍ تكبر عشر سنين (تُطبَّق عند كلِّ فتح).
///
/// * `cache_size = -16384` ⇒ 16 م.ب من الصفحات المفكوكة التشفير بدل
///   الافتراضيّ ~2 م.ب؛ كلُّ صفحةٍ تُطرد تُفكّ ثانيةً عند الحاجة.
/// * `journal_size_limit` ⇒ ملفُّ WAL يُقصّ إلى 64 م.ب بعد كلِّ نقطة
///   تفتيش، فلا يبقى بحجم أكبر معاملةٍ مرّت (مثل VACUUM) إلى الأبد.
/// * `optimize = 0x10002` مع `analysis_limit = 400` ⇒ إحصاءاتُ المخطِّط
///   (`sqlite_stat1`) تُبنى مرّةً وتُجدَّد فقط حين يتغيّر حجمُ جدولٍ كثيراً.
///   مقيسٌ على 300 ألف سجل: 135 مث في أوّل فتحٍ ثم ~2 مث.
///
/// 🔴 وعمداً **لا** `synchronous = NORMAL`: يربح زمنَ الكتابة (وهو 0.4 مث
/// للسجلّ أصلاً) مقابلَ احتمال ضياع آخر المعاملات عند انقطاع الكهرباء —
/// والانقطاعُ مألوفٌ في العيادات. الأمانُ الماليّ مقدَّمٌ هنا على السرعة.
///
/// أفضلُ جهد: فشلُ أيِّ براغما لا يمنع الإقلاع (مكتبةٌ أقدم لا تعرف
/// `analysis_limit` مثلاً).
void tunePerformancePragmas(Database db) {
  final cacheSize = Platform.isAndroid ? -8192 : -16384;
  for (final sql in [
    'PRAGMA busy_timeout = 5000;',
    'PRAGMA temp_store = MEMORY;',
    'PRAGMA synchronous = FULL;',
    'PRAGMA wal_autocheckpoint = 1000;',
    'PRAGMA cache_size = $cacheSize;',
    'PRAGMA journal_size_limit = 67108864;',
    'PRAGMA analysis_limit = 400;',
    'PRAGMA optimize = 0x10002;',
  ]) {
    try {
      db.execute(sql);
    } catch (_) {/* best-effort */}
  }
}

/// Open (creating if missing) and fully bootstrap the database at [path].
Database openBootstrappedDb(
  String path, {
  bool phoneIdentityEnabled = false,
  void Function(String message)? warn,
  /// م83 — مفتاح التشفير بصيغة hex. تمريره يفتح القاعدة عبر SQLCipher؛
  /// وغيابه يُبقي السلوك السادّ **حرفياً** كما كان.
  ///
  /// الترتيب هنا غير قابل للتبديل: `PRAGMA key` **أول أمر بعد الفتح**،
  /// قبل `journal_mode` وقبل أي قراءة. أي أمر يسبقه يُنفَّذ على قاعدة
  /// لم تُفكّ بعد فيفشل — وهي أشهر زلّة في دمج SQLCipher.
  String? encryptionKey,
}) {
  final db = sqlite3.open(path);
  if (encryptionKey != null && encryptionKey.isNotEmpty) {
    // ⚠ الحارس قبل المفتاح لا بعده — وهذا أهم سطر في ملف التشفير كله.
    //
    //  SQLite العادية **تتجاهل البراغما المجهولة صامتةً**: لا خطأ ولا
    //  تحذير. فلو شُحنت مكتبة بلا SQLCipher — إعدادُ بناء خاطئ، أو
    //  `source: system` يلتقط sqlite3.dll الخاصة بويندوز — لمضى التطبيق
    //  يكتب أسماء المرضى وهواتفهم **نصّاً مقروءاً** وهو موقنٌ أنه يشفّر،
    //  وكل اختباراتنا تمرّ لأنها تُشغَّل على بيئة صحيحة. عطلٌ صامت في
    //  إعداد البناء يتحوّل إلى تسريب بيانات صحية.
    //
    //  `PRAGMA cipher_version` هو الفارق القاطع: SQLCipher يعيد نصّ
    //  إصداره، والعادية تعيد **صفر صفوف**. فالفحص هنا يحوّل خطأً صامتاً
    //  إلى إخفاق إقلاع صريح — والإخفاق أرحم من التسريب بما لا يقاس.
    final cipher = db.select('PRAGMA cipher_version');
    if (cipher.isEmpty) {
      try {
        db.close();
      } catch (_) {}
      throw StateError(
        'طُلب تشفير القاعدة لكن مكتبة SQLite المحمَّلة لا تدعم SQLCipher '
        '(PRAGMA cipher_version بلا نتيجة). التطبيق يتوقف عمداً بدل كتابة '
        'بيانات المرضى نصّاً مقروءاً. تحقّق من hooks.user_defines.sqlite3 '
        'في pubspec.yaml — يجب أن يكون source: sqlcipher.',
      );
    }
    db.execute('PRAGMA key = ${pragmaKeyLiteral(encryptionKey)};');
    // م330 — تثبيتُ إعدادات التشفير على قيم الإصدار الرابع (صفحة 4096 ·
    // HMAC_SHA512 · PBKDF2_HMAC_SHA512 · 256000 تكراراً). وهي الافتراضاتُ
    // المعمولُ بها اليوم فلا تتغيّر قاعدةٌ قائمة — والمكسبُ أنّ ترقيةَ
    // المكتبة مستقبلاً لا تُغيّرها بصمتٍ فتصير القاعدةُ غيرَ قابلةٍ للفتح.
    // يجب أن يلي المفتاحَ مباشرةً وقبل أيِّ لمسٍ للملف (journal_mode أدناه).
    db.execute('PRAGMA cipher_compatibility = 4;');
  }
  // ما بعد الفتح داخل حماية: مفتاحٌ خاطئ يُفشل أول أمر يقرأ الصفحات،
  // وبلا هذا يبقى مقبضٌ أصيل مفتوحاً عند كل محاولة — وعلى ويندوز يُبقي
  // ملف القاعدة مقفولاً فتفشل حتى محاولة الإصلاح التالية.
  try {
    try {
      db.execute('PRAGMA busy_timeout = 5000;');
    } catch (_) {}
    db.execute('PRAGMA journal_mode = WAL;');
    db.execute('PRAGMA foreign_keys = ON;');
    bootstrapSchema(
      db,
      phoneIdentityEnabled: phoneIdentityEnabled,
      warn: warn,
    );
    tunePerformancePragmas(db);
  } catch (_) {
    try {
      db.close();
    } catch (_) {}
    rethrow;
  }
  return db;
}
