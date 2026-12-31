/// ============================================================================
///  منظّف الحساب المحلي (AccountCleaner) — بوابة «لا خروج مع تغييرات معلّقة»
///  ومسحٌ كاملٌ قابلٌ للاستئناف لبيانات الحساب على هذا الجهاز
/// ============================================================================
///
///  قرار المالك (2026-10-22): **الخروج وتبديل الحساب ممنوعان ما دامت على
///  الجهاز تغييرات لم تُرفع بعد.** والسبب: الصفُّ المتسخ (`_dirty=1`) لا نسخة
///  له على الخادم، فحذفُه عند الخروج أو التبديل فقدٌ نهائي لعمل العيادة.
///
///  هذا الملف **محايدٌ عن Riverpod** عمداً (قاعدة + مجلد فقط) فيُختبر مباشرةً،
///  ويستعمله الهاتف وسطح المكتب من مصدرٍ واحد:
///
///    • [countAccountPending] — العدّ الصادق لما لم يُرفع: الصفوف المتسخة في
///      كل الكيانات المتزامنة (بمنطق `getDirtyRows` نفسه، فيشمل أعلام الكتلة
///      قبل الترقية)، والمحجورة منها، وصور الأشعة بانتظار الرفع.
///    • [wipeAccountLocalData] — مسحٌ كامل: كل جداول الحساب (مكتشفةً من
///      المخطط الحيّ لا من قائمةٍ تتقادم) + فهارس البحث + مفاتيح metadata
///      الخاصة بالحساب + مجلدات الصور والصادرات والمؤقتات. **يرفض** إن وُجد
///      معلّق. ويكتب علامة `account.wipe_pending` قبل المسح ويزيلها بعده،
///      فمسحٌ انقطع (قتلُ العملية، انقطاع الكهرباء) يُستأنف عند الإقلاع.
///
///  ⚠ ما **يبقى** عمداً: هوية الجهاز (`device_id` والملف الجانبي)، ساعة HLC،
///  تفضيلات العرض (السمة، الخط، اللغة، الزجاج)، أعلام الهجرات (كي لا تُعاد
///  هجراتٌ على قاعدةٍ فارغة بلا معنى)، إعداد السحابة (`cloud_config.json` —
///  عنوان الخادم لا بيانات حساب)، وسجل الأعطال المنقّى من PHI.
///  ولا يُمسّ أي شيء على Supabase إطلاقاً — المسح محليٌّ بحت.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../../data/db/blob_vault.dart' show closeVaultsIn;
import '../../data/db/local_db.dart';
import '../../data/db/schema_sql.dart' show MigrationFlags;
import '../../data/sync/db_sync.dart' show pendingWhere, getMetaJson;
import '../../data/sync/entities.dart' show syncEntities;
import '../../data/sync/error_push.dart' show kErrorPushMarkerKey;
import '../../data/sync/push.dart' show quarantineKey;
import '../../data/cloud/membership_transport.dart' show Membership;

/// علامة «مسحٌ جارٍ» في metadata — تُكتب قبل المسح وتُزال بعد اكتماله.
const kWipePendingKey = 'account.wipe_pending';

/// مفاتيح metadata **الجهازية** التي تنجو من مسح الحساب (كل ما عداها يُمحى).
const Set<String> kDeviceMetaKeys = {
  // هوية التنصيب وساعته — مسحهما يخلق «جهازاً جديداً» على الخادم (م192/أ)
  // ويُرجِع الساعة فتخسر تعديلاتٌ لاحقة سباقَ LWW.
  'device_id',
  'hlc_state',
  // تفضيلات العرض المحلية (غير حساسة — نفس روح kNonSensitiveMetaKeys).
  'dental_theme',
  'dental_font_size',
  'dental_lang',
  'dental_phone_glass',
  // أعلام الهجرات لمرةٍ واحدة (migrations.dart) — ليست بيانات حساب.
  MigrationFlags.phase1b,
  MigrationFlags.phase1bRest,
  MigrationFlags.phase2a,
  MigrationFlags.phase41,
  MigrationFlags.phaseA,
  MigrationFlags.phaseH,
  MigrationFlags.phase42,
  MigrationFlags.phase43,
  MigrationFlags.phase382,
  'phaseA2_identity_backfill',
  'phaseA2_ambiguous_count',
  // العلامة نفسها تنجو من المسح حتى يُتمّه صاحبه.
  kWipePendingKey,
};

/// مجلدات الحساب تحت مجلد البيانات: خزنة صور الأشعة ومصغّراتها، الصادرات،
/// والمؤقتات/المخابئ (نفس قائمة الخروج المصنعي لسطح المكتب).
const List<String> kAccountDirs = ['xray_images', 'exports', 'tmp', 'cache'];

/// A projection reset may remove downloaded copies, never unsent mutations.
/// Check inside the write transaction so another connection cannot dirty a
/// row between the eligibility check and the eviction.
class PendingScopeChange implements Exception {
  const PendingScopeChange();
}

void _protectPending(LocalDb db, Set<String> clinics) {
  final allowed = clinics.where((c) => c.isNotEmpty).toList();
  final marks = List.filled(allowed.length, '?').join(',');
  const booking = {'appointments', 'queue_patients'};
  for (final entity in syncEntities) {
    final keep = booking.contains(entity) && allowed.isNotEmpty;
    final scope = keep
        ? " AND (COALESCE(_deleted,0) <> 0 OR COALESCE(TRIM(clinic),'') NOT IN ($marks))"
        : '';
    if (db.queryFirst(
          'SELECT 1 FROM "$entity" WHERE (_dirty=1 OR (${pendingWhere(db, entity)}))$scope LIMIT 1',
          keep ? allowed : const [],
        ) != null) {
      throw const PendingScopeChange();
    }
  }
  // A legacy outbox item is retained only if its actual destination row
  // will also be retained. Never rely on a clinic label in the payload.
  for (final item in db.query(
    "SELECT table_name, record_id, action FROM sync_queue "
    "WHERE COALESCE(status,'pending') NOT IN ('uploaded','done','synced') "
    "AND (COALESCE(record_id,'') <> '' OR COALESCE(data,'') <> '')",
  )) {
    final table = item['table_name'];
    if (!booking.contains(table) || allowed.isEmpty ||
        const {'delete','remove'}.contains(item['action']) ||
        db.queryFirst(
          'SELECT 1 FROM "$table" WHERE id=? AND COALESCE(_deleted,0)=0 '
          'AND TRIM(clinic) IN ($marks)',
          [item['record_id'], ...allowed],
        ) == null) {
      throw const PendingScopeChange();
    }
  }
  if (db.queryFirst("SELECT 1 FROM xrays WHERE IFNULL(_deleted,0)=0 "
          "AND upload_status='pending' LIMIT 1") != null ||
      db.queryFirst("SELECT 1 FROM pending_uploads WHERE "
          "COALESCE(status,'pending') NOT IN ('uploaded','done') LIMIT 1") != null) {
    throw const PendingScopeChange();
  }
}

/// Re-fetch sensitive projections only after proving local work is safe.
void purgeClinicPermissionData(
  LocalDb db, {
  required String dataDir,
  required Membership membership,
}) {
  if (!membership.isClinicScoped) return;
  final allowed = membership.clinics.map((c) => c.trim()).toSet();
  final tables = accountTablesOf(db).toSet();
  db.transaction(() {
    _protectPending(db, allowed);
    // Refetch every sensitive projection: a newly hidden finance field may be
    // embedded in records/prosthetics JSON, FTS, audit/conflict logs or snapshots.
    // Keeping a partially redacted old row would merge hidden keys back in.
    for (final table in tables) {
      if (const {
        'sync_meta',
        'sync_queue',
        'appointments',
        'queue_patients',
        'settings',
      }.contains(table)) {
        continue;
      }
      db.execute('DELETE FROM "$table"');
    }
    for (final table in const ['appointments', 'queue_patients']) {
      final marks = List.filled(allowed.length, '?').join(',');
      db.execute(
        allowed.isEmpty
            ? 'DELETE FROM "$table"'
            : 'DELETE FROM "$table" WHERE COALESCE(TRIM(clinic), \'\') NOT IN ($marks)',
        allowed.toList(),
      );
    }
    // Preserve only minimal booking configuration. The refreshed server probe
    // supplies permitted fields; staff, rates and medical maps are not retained.
    // `app.config` is an older aggregate row still used by some installations
    // to render the clinic picker before the first sync, so keep a sanitized
    // copy of its booking-only fields and evict every other settings row.
    final appConfig = db.queryFirst('SELECT value FROM settings WHERE id = ?', [
      'app.config',
    ]);
    db.execute(
      "DELETE FROM settings WHERE id <> 'app.config' "
      "AND id <> 'cfg:s:bookingSystem' "
      "AND id NOT LIKE 'cfg:l:clinics:%'",
    );
    final rawConfig = appConfig?['value'];
    if (rawConfig is String) {
      try {
        final decoded = jsonDecode(rawConfig);
        if (decoded is Map) {
          final minimal = <String, Object?>{
            if (decoded['clinics'] is List) 'clinics': decoded['clinics'],
            if (decoded['bookingSystem'] != null)
              'bookingSystem': decoded['bookingSystem'],
          };
          final encoded = jsonEncode(minimal);
          db.execute(
            'UPDATE settings SET value = ?, data = ?, _dirty = 0, '
            '_deleted = 0 WHERE id = ?',
            [encoded, encoded, 'app.config'],
          );
        }
      } catch (_) {
        // A malformed legacy aggregate is safer removed than retained.
        db.execute("DELETE FROM settings WHERE id = 'app.config'");
      }
    }
    db.execute(
      "DELETE FROM sync_queue WHERE table_name NOT IN ('appointments','queue_patients') "
      "OR action IN ('delete','remove') "
      "OR (table_name='appointments' AND record_id NOT IN (SELECT id FROM appointments)) "
      "OR (table_name='queue_patients' AND record_id NOT IN (SELECT id FROM queue_patients))",
    );
    // Retain merge baselines only for assignments still on the device.
    for (final table in const ['appointments','queue_patients']) {
      db.execute(
        "DELETE FROM sync_meta WHERE substr(key,1,length(?))=? "
        "AND NOT EXISTS (SELECT 1 FROM $table WHERE id=substr(sync_meta.key,length(?)+1))",
        List.filled(3, 'shadow:$table:'),
      );
    }
    // Reset cursors, section/range coverage and other shadow rows so the
    // next sync repopulates precisely the server-authorized projection.
    db.execute(
      "DELETE FROM sync_meta WHERE key NOT LIKE 'membership.%' "
      "AND key NOT LIKE 'auth.%' AND key <> ? "
      "AND key NOT IN ('sync.attempts','sync.attemptVersions','sync.quarantine') "
      "AND key NOT LIKE 'shadow:appointments:%' "
      "AND key NOT LIKE 'shadow:queue_patients:%'",
      [kErrorPushMarkerKey],
    );
    db.execute(
      "DELETE FROM metadata WHERE key LIKE 'sync.%' OR key LIKE 'xray.%' "
      "OR key LIKE 'dental_xray%' OR key LIKE 'dental_deleted_xray%' "
      "OR key LIKE 'dental_superseded_xray%' OR key LIKE 'patient.%' "
      "OR key LIKE 'finance.%' OR key LIKE 'money.%'",
    );
  });
  db.cfgCache = null;
  db.cfgStamp = null;
  db.retiredXrayCache = null;
  db.retiredXrayStamp = null;
  // File deletion failures propagate: the controller must keep sections closed
  // and retry cleanup, never grant a new lease over incompletely evicted data.
  for (final sub in kAccountDirs) {
    final path = p.join(dataDir, sub);
    if (sub == 'xray_images') closeVaultsIn(path);
    final dir = Directory(path);
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  }
}
// ── العدّ ───────────────────────────────────────────────────────────────────

/// ما لم يُرفع بعد. كله يمنع الخروج والتبديل.
class PendingCounts {
  const PendingCounts({this.dirty = 0, this.quarantined = 0, this.uploads = 0});

  /// صفوفٌ متسخة تنتظر الدفع (غير محجورة).
  final int dirty;

  /// صفوفٌ متسخة محجورة بعد محاولاتٍ فاشلة أو رفض الخادم (ما زالت محلية فقط).
  final int quarantined;

  /// صور أشعة لم تُرفع إلى التخزين السحابي بعد.
  final int uploads;

  int get total => dirty + quarantined + uploads;
  bool get isClean => total == 0;

  /// وصفٌ عربي مختصر بالأعداد (للرسائل).
  String describeAr() {
    final parts = <String>[
      if (dirty > 0) '$dirty ${dirty == 1 ? 'تعديل' : 'تعديلات'} بانتظار الرفع',
      if (quarantined > 0) '$quarantined متوقفة بعد محاولات فاشلة',
      if (uploads > 0)
        '$uploads ${uploads == 1 ? 'صورة أشعة' : 'صور أشعة'} بانتظار الرفع',
    ];
    return parts.join('، ');
  }

  @override
  String toString() =>
      'PendingCounts(dirty:$dirty quarantined:$quarantined uploads:$uploads)';
}

/// رسالة منع الخروج (هاتف وسطح مكتب).
String logoutBlockedMessageAr(PendingCounts p) =>
    'لم يتم تسجيل الخروج: لديك تغييرات لم تُرفع بعد إلى السحابة '
    '(${p.describeAr()}). بياناتك محفوظة على هذا الجهاز ولم يُحذف شيء. '
    'اتصل بالإنترنت واضغط «إعادة المزامنة» ثم أعد تسجيل الخروج.';

/// رسالة منع دخول حسابٍ آخر فوق تغييراتٍ معلّقة لحسابٍ سابق.
String switchBlockedMessageAr(PendingCounts p) =>
    'لا يمكن الدخول بحساب آخر على هذا الجهاز الآن: الحساب السابق لديه '
    'تغييرات لم تُرفع بعد (${p.describeAr()}). سجّل الدخول بالحساب السابق '
    'أولاً واتركه يُكمل المزامنة، ثم سجّل الخروج منه وادخل بالحساب الجديد. '
    'لم يُحذف أي شيء.';

/// يُرمى من مسار الدخول حين تمنع البوابة تبديل الحساب. نصّه رسالةٌ عربية
/// جاهزة للعرض (شاشة الدخول تعرض `'$e'`).
class AccountSwitchBlocked implements Exception {
  const AccountSwitchBlocked(this.pending);
  const AccountSwitchBlocked.incomplete() : pending = const PendingCounts();

  final PendingCounts pending;

  String get message => pending.isClean
      ? 'تعذر إكمال تنظيف بيانات الحساب السابق على هذا الجهاز. أعد المحاولة.'
      : switchBlockedMessageAr(pending);

  @override
  String toString() => message;
}

Set<String> _quarantineSet(LocalDb db) => {
  for (final k in getMetaJson<List>(db, quarantineKey, const [])) '$k',
};

PendingCounts _count(LocalDb db, bool Function(Row row) include) {
  final q = _quarantineSet(db);
  var dirty = 0;
  var quarantined = 0;
  for (final entity in syncEntities) {
    // Use the push engine's predicate, including deletions. A failed read
    // must abort the wipe instead of treating an unreadable table as empty.
    for (final row in db.query(
      'SELECT id, owner_uid FROM $entity WHERE ${pendingWhere(db, entity)}',
    )) {
      if (!include(row)) continue;
      if (q.contains('$entity:${row['id']}')) {
        quarantined++;
      } else {
        dirty++;
      }
    }
  }
  for(final row in db.query(
    "SELECT user_id AS owner_uid FROM sync_meta g WHERE key GLOB 'local.trash.v1.*' AND NOT EXISTS(SELECT 1 FROM sync_meta r WHERE r.key='local.trash.ack.'||g.key AND r.user_id=g.user_id)")){
    if(include(row))dirty++;
  }
  // Older clients also left queued work without a live dirty row.
  // A placeholder row without a payload or identifier is not a mutation.
  for (final item in db.query(
    "SELECT user_id AS owner_uid FROM sync_queue "
    "WHERE COALESCE(status,'pending') NOT IN ('uploaded','done','synced') "
    "AND (COALESCE(record_id,'') <> '' OR COALESCE(data,'') <> '')",
  )) {
    if (include(item)) dirty++;
  }
  var uploads = 0;
  for (final r in db.query(
    "SELECT owner_uid FROM xrays WHERE IFNULL(_deleted, 0)=0 AND upload_status='pending'",
  )) {
    if (include(r)) uploads++;
  }
  if (include(const {'owner_uid': null})) {
    final r = db.queryFirst(
      "SELECT COUNT(*) AS n FROM pending_uploads "
      "WHERE IFNULL(status, 'pending') NOT IN ('uploaded', 'done')",
    );
    uploads += (r!['n'] as num).toInt();
  }
  return PendingCounts(
    dirty: dirty,
    quarantined: quarantined,
    uploads: uploads,
  );
}

/// كل ما لم يُرفع على هذا الجهاز (أياً كان مالكه).
PendingCounts countAccountPending(LocalDb db) => _count(db, (_) => true);

/// ما لم يُرفع **ولا يخصّ** [uid]: صفوفٌ متسخة بمالكٍ آخر، وبلا مالك إن
/// [includeOwnerless] (دخولٌ جديد بلا استمرارية جلسة). يحرس مسار «آخر حساب
/// مجهول» فلا يُدفع عملُ حسابٍ آخر تحت هذا الحساب ولا يُحذف.
PendingCounts countForeignPending(
  LocalDb db,
  String uid, {
  bool includeOwnerless = true,
}) {
  return _count(db, (row) {
    final o = '${row['owner_uid'] ?? ''}';
    if (o.isEmpty) return includeOwnerless;
    return o != uid;
  });
}

// ── المسح ───────────────────────────────────────────────────────────────────

/// نتيجة المسح — تُفحص في الاختبار وتُسجَّل عند النقص.
class AccountWipeReport {
  const AccountWipeReport({
    this.tablesCleared = const [],
    this.dirsDeleted = const [],
    this.errors = const [],
    this.pending = const PendingCounts(),
  });

  final List<String> tablesCleared;
  final List<String> dirsDeleted;
  final List<String> errors;

  /// غير فارغ ⇒ المسح **رُفض** ولم يُلمس شيء.
  final PendingCounts pending;

  bool get blocked => !pending.isClean;
  bool get clean => !blocked && errors.isEmpty;
}

bool hasPendingAccountWipe(LocalDb db) {
  try {
    return db.queryFirst('SELECT 1 AS x FROM metadata WHERE key = ?', [
          kWipePendingKey,
        ]) !=
        null;
  } catch (_) {
    return false;
  }
}

void markAccountWipePending(LocalDb db) {
  db.execute(
    'INSERT OR REPLACE INTO metadata(key, value, updated_at) '
    "VALUES (?, ?, datetime('now'))",
    [kWipePendingKey, '${DateTime.now().millisecondsSinceEpoch}'],
  );
}

void clearAccountWipeMarker(LocalDb db) {
  try {
    db.execute('DELETE FROM metadata WHERE key = ?', [kWipePendingKey]);
  } catch (_) {
    /* best-effort */
  }
}

/// جداول بيانات الحساب في القاعدة الحيّة: كل جدولٍ عادي أو افتراضي (FTS)
/// عدا `metadata` (تُعالَج انتقائياً) وجداول SQLite الداخلية وجداول الظلّ
/// للجداول الافتراضية (حذفُها مباشرةً يُفسد الفهرس — يُفرَّغ عبر جدوله).
///
/// الاكتشاف من `sqlite_master` لا من قائمةٍ ثابتة **عمداً**: أي جدول حسابٍ
/// تضيفه مرحلةٌ لاحقة يدخل المسح تلقائياً بلا أن يتذكّره أحد — وهذا بالضبط
/// ما فات `wipeAllAccountData` (audit_events · merge_log · فهارس البحث).
List<String> accountTablesOf(LocalDb db) {
  final rows = db.query(
    "SELECT name, sql FROM sqlite_master WHERE type = 'table' ORDER BY name",
  );
  final virtuals = <String>{
    for (final r in rows)
      if ('${r['sql'] ?? ''}'.toUpperCase().contains('VIRTUAL TABLE'))
        '${r['name']}',
  };
  return [
    for (final r in rows)
      if (_isAccountTable('${r['name']}', virtuals)) '${r['name']}',
  ];
}

bool _isAccountTable(String name, Set<String> virtuals) {
  if (name.isEmpty || name == 'metadata'||name==_sealed) return false;
  if (name.startsWith('sqlite_')) return false;
  for (final v in virtuals) {
    if (name != v && name.startsWith('${v}_')) return false; // جدول ظلّ
  }
  return true;
}

/// يمسح بيانات الحساب المحلية كاملةً — **ويرفض** إن وُجد معلّق
/// ([requireClean] وهو الافتراض؛ لا يُعطَّل إلا في الاختبار لإثبات الحارس).
///
/// الترتيب: العدّ ⇒ العلامة ⇒ الجداول (معاملةٌ واحدة) ⇒ المخابئ ⇒ الملفات
/// ⇒ إزالة العلامة (إن [clearMarkerWhenDone] ولم يقع خطأ). أي خطأ يُبقي
/// العلامة فيُعاد المسح عند الإقلاع التالي. متزامنٌ بلا `await` — فلا يتخلّله
/// ردُّ شبكةٍ متأخر.
AccountWipeReport wipeAccountLocalData(
  LocalDb db, {
  required String dataDir,
  bool requireClean = true,
  bool clearMarkerWhenDone = true,
}) {
  if (requireClean) {
    final pending = countAccountPending(db);
    if (!pending.isClean) return AccountWipeReport(pending: pending);
  }
  final errors = <String>[];
  final cleared = <String>[];
  final dirs = <String>[];

  markAccountWipePending(db);

  // ── ١) الجداول — معاملةٌ واحدة: إما كلّها أو لا شيء ──
  try {
    final pending = db.transaction<PendingCounts?>(() {
      // BEGIN IMMEDIATE also excludes a writer on a second connection.
      // A mutation may have committed since the initial check.
      if (requireClean) {
        final pending = countAccountPending(db);
        if (!pending.isClean) return pending;
      }
      final tables = accountTablesOf(db);
      // Both AFTER DELETE triggers search an UNINDEXED pid in the two
      // optional FTS tables. Empty those derived tables first, otherwise
      // each deleted patient scans a shrinking copy of the entire registry.
      const derived = {'patients_fts', 'patients_tri'};
      for (final t in [
        ...tables.where(derived.contains),
        ...tables.where((name) => !derived.contains(name)),
      ]) {
        if (t == 'sync_meta') {
          // Keep only the device-level error-upload watermark.
          db.execute('DELETE FROM sync_meta WHERE key <> ?', [
            kErrorPushMarkerKey,
          ]);
        } else {
          final name = t.replaceAll('"', '""');
          db.execute('DELETE FROM "$name"');
        }
        cleared.add(t);
      }
      final keep = kDeviceMetaKeys.toList();
      db.execute(
        'DELETE FROM metadata WHERE key NOT IN '
        '(${List.filled(keep.length, '?').join(', ')})',
        keep,
      );
      cleared.add('metadata');
      return null;
    });
    if (pending != null) {
      clearAccountWipeMarker(db);
      return AccountWipeReport(pending: pending);
    }
  } catch (e) {
    // COMMIT failed or one table could not be cleared. Roll back all
    // derived and source rows together and leave the file vault intact.
    return AccountWipeReport(errors: ['tables: ${e.runtimeType}']);
  }

  // ── ٢) مخابئ الذاكرة على القاعدة (الإعدادات المركّبة وعرض الأشعة) ──
  db.cfgCache = null;
  db.cfgStamp = null;
  db.retiredXrayCache = null;
  db.retiredXrayStamp = null;

  // ── ٣) الملفات: خزنة الصور (تُغلق مقابضها أولاً — ويندوز لا يحذف ملفاً
  // مفتوحاً)، الصادرات، المؤقتات، المخابئ ──
  for (final sub in kAccountDirs) {
    final path = p.join(dataDir, sub);
    try {
      if (sub == 'xray_images') closeVaultsIn(path);
      final d = Directory(path);
      if (d.existsSync()) {
        d.deleteSync(recursive: true);
        dirs.add(sub);
      }
    } catch (e) {
      errors.add('dir $sub: $e');
    }
  }

  // ── ٤) تفريغ WAL كي لا تبقى صفحاتٌ ممسوحة في ملفه (تحوّط) ──
  try {
    db.execute('PRAGMA wal_checkpoint(TRUNCATE)');
  } catch (_) {
    /* قاعدة في الذاكرة أو بلا WAL */
  }

  if (errors.isEmpty && clearMarkerWhenDone) clearAccountWipeMarker(db);
  return AccountWipeReport(
    tablesCleared: cleared,
    dirsDeleted: dirs,
    errors: errors,
  );
}

/// إقلاعٌ وجد علامة مسحٍ انقطع ⇒ يُتمّه قبل فتح بيانات الحساب. يعيد `null`
/// إن لم تكن علامة. وإن وُجد معلّقٌ (لا يُفترض — العلامة لا تُكتب إلا بعد
/// بوابةٍ نظيفة) تُزال العلامة **ولا يُحذف شيء**: البيانات أولى من الإتمام.
AccountWipeReport? resumePendingAccountWipe(
  LocalDb db, {
  required String dataDir,
}) {
  if (!hasPendingAccountWipe(db)) return null;
  final report = wipeAccountLocalData(db, dataDir: dataDir);
  if (report.blocked) clearAccountWipeMarker(db);
  return report;
}


// Stored in the same SQLCipher database, outside every active sync query.
// Only an explicit logout can arm a switch. An ambiguous legacy owner, an I/O
// error or an unknown schema fails closed without dropping the original work.
const _sealed='signed_out_outbox_v1';
const signOutOwnerKey='local.signed_out_actor';
void _ensureVault(LocalDb db)=>db.execute('CREATE TABLE IF NOT EXISTS $_sealed(actor TEXT NOT NULL,kind TEXT NOT NULL, payload BLOB NOT NULL)');

void parkSignedOutWork(LocalDb db,String actor,String dataDir){
  if(actor.isEmpty||db.queryFirst('SELECT value FROM sync_meta WHERE key=?',[signOutOwnerKey])?['value']!=actor)throw StateError('invalid session');
  db.transaction((){
    _ensureVault(db);
    if(db.queryFirst('SELECT 1 FROM $_sealed WHERE actor=?',[actor])!=null) throw StateError('unfinished recovery');
    void put(String kind,Object data)=>db.execute('INSERT INTO $_sealed VALUES(?,?,?)',[actor,kind,data]);
    void save(String table,Row row){
      put(table,jsonEncode(row.map((k,v)=>MapEntry(k,v is Uint8List?{'bytes':base64Encode(v)}:v))));
    }
    final uploads=countAccountPending(db).uploads;
    for(final table in syncEntities){
      final predicate='(${pendingWhere(db,table)})'+(table=='xrays'?" OR (upload_status='pending' AND IFNULL(_deleted,0)=0)":'');
      for(final row in db.query('SELECT * FROM "$table" WHERE $predicate')){
        if(row['owner_uid']!=actor)throw StateError('owner mismatch');
        save(table,row);
        final shadow=db.queryFirst('SELECT * FROM sync_meta WHERE key=?',['shadow:$table:${row['id']}']);
        if(shadow!=null)save('sync_meta',shadow);
      }
      db.execute('DELETE FROM "$table" WHERE $predicate');
    }
    for(final table in ['sync_queue','pending_uploads','audit_events']){
      final filter=table=='audit_events'?'pushed=0':"COALESCE(status,'pending') NOT IN ('done','synced','uploaded')";
      for(final row in db.query('SELECT * FROM $table WHERE $filter')){
        final owner=row['user_id']??row['actor_uid'];
        if(owner!=null && owner!=''&&owner!=actor)throw StateError('queue mismatch');
        save(table,row);
      }
      db.execute('DELETE FROM $table WHERE $filter');
    }
    const filter="key IN ('sync.attempts','sync.attemptVersions','sync.quarantine','sync.failures.v2') OR key GLOB 'local.trash.*' OR key GLOB 'local.form.*' OR key GLOB 'local.visit.*' OR key GLOB 'local.revenue.*' OR key GLOB 'xray.upload.*' OR key IN ('dental_deleted_xray_keys','dental_xray_pending_deletes')";
    for(final row in db.query("SELECT * FROM sync_meta WHERE $filter")){
      if(row['user_id']!=''&&row['user_id']!=null&&row['user_id']!=actor)throw StateError('metadata owner mismatch');
      save('sync_meta',row);
    }
    db.execute('DELETE FROM sync_meta WHERE $filter');
    if(uploads>0){
      final dir=Directory(p.join(dataDir,'xray_images'));
      closeVaultsIn(dir.path);
      if(!dir.existsSync())throw StateError('missing image directory');
      for(final file in dir.listSync(followLinks:false)){
        if(file is! File)throw StateError('unrecognized image path');
        put('file:${p.basename(file.path)}',base64Encode(file.readAsBytesSync()));
      }
    }
    markAccountWipePending(db);
  });
}

void resumeSignedOutWork(LocalDb db,String actor,String dataDir){
  if(actor.isEmpty||db.getOwnerUid()!=actor)throw StateError('session mismatch');
  db.transaction((){
    final reentering = db.queryFirst(
      'SELECT value FROM sync_meta WHERE key=?',[signOutOwnerKey],
    )?['value'] == actor;
    db.execute('DELETE FROM sync_meta WHERE key=?',[signOutOwnerKey]);
    // Keep the diagnostic history while probing immediately after signing
    // back in. The operation ids and version fences are unchanged.
    void rearm() => db.execute(
      "UPDATE sync_meta SET value='[]' WHERE key='sync.quarantine' AND (user_id=? OR user_id IS NULL OR user_id='')",
      [actor],
    );
    if (reentering) rearm();
    if(db.queryFirst("SELECT 1 FROM sqlite_master WHERE type='table' AND name=?",[_sealed])==null)return;
    final allowed={...syncEntities,'sync_queue','pending_uploads','sync_meta','audit_events'};
    final columns=<String,Set<String>>{};
    for(final entry in db.query('SELECT rowid,kind FROM $_sealed WHERE actor=? ORDER BY rowid',[actor])){
      final table=entry['kind'] as String;
      final raw=db.queryFirst('SELECT payload FROM $_sealed WHERE rowid=? AND actor=?',[entry['rowid'],actor])!['payload'];
      if(table.startsWith('file:')){
        final name=table.substring(5);
        if(name!=p.basename(name)||name=='.'||name=='..'||name.isEmpty)throw StateError('invalid image');
        final dir=Directory(p.join(dataDir,'xray_images'))..createSync(recursive:true);
        File(p.join(dir.path,name)).writeAsBytesSync(base64Decode(raw as String),flush:true);
        continue;
      }
      if(!allowed.contains(table))throw StateError('unsupported table');
      final row=(jsonDecode(raw as String) as Map).cast<String,Object?>();
      if(syncEntities.contains(table)&&row['owner_uid']!=actor)throw StateError('foreign edit');
      final schema=columns.putIfAbsent(table,()=>db.query('PRAGMA table_info("$table")').map((r)=>r['name'] as String).toSet());
      if(!schema.containsAll(row.keys))throw StateError('schema mismatch');
      final names=row.keys.map((name)=>'"$name"').join(',');
      db.execute('INSERT INTO "$table" ($names) VALUES (${List.filled(row.length,'?').join(',')})',
        [for(final v in row.values)v is Map?base64Decode(v['bytes'] as String):v]);
      if(db.db.updatedRows!=1)throw StateError('restore failed');
    }
    db.execute('DELETE FROM $_sealed WHERE actor=?',[actor]);
    if (db.db.updatedRows > 0) rearm();
  });
}
