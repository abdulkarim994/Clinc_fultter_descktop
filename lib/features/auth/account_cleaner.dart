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

import 'package:path/path.dart' as p;

import '../../data/db/blob_vault.dart' show closeVaultsIn;
import '../../data/db/local_db.dart';
import '../../data/db/schema_sql.dart' show MigrationFlags;
import '../../data/sync/db_sync.dart' show getDirtyRows, getMetaJson;
import '../../data/sync/entities.dart' show syncEntities;
import '../../data/sync/error_push.dart' show kErrorPushMarkerKey;
import '../../data/sync/push.dart' show quarantineKey;
import '../../data/sync/sparse_write_conflicts.dart'
    show sparseWriteConflictPrefix,sparseWriteConflictMarkerKey;
import '../../data/sync/review_note_protection.dart';
import '../../data/sync/exact_clinical_note_queue.dart'
    show clinicalNotePendingPrefix, clinicalNoteBlockedPrefix, clinicalNoteReceiptPrefix;
import '../../data/sync/appointment_note_cas_queue.dart'
    show appointmentCasPrefix, appointmentCasReceiptPrefix, appointmentCasKey;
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

/// Remove local rows and pending writes that a clinic account can no longer
/// access after an epoch/assignment change. Owner accounts are deliberately
/// untouched. Appointments and queue remain available only for assigned
/// clinics. Sensitive projections are refetched under the new server flags.
void purgeClinicPermissionData(
  LocalDb db, {
  required String dataDir,
  required Membership membership,
}) {
  if (!membership.isClinicScoped) return;
  final allowed = membership.clinics.map((c) => c.trim()).toSet();
  final tables = accountTablesOf(db).toSet();
  db.transaction(() {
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
    // Reset cursors, section/range coverage, quarantine and shadow rows so the
    // next sync repopulates precisely the server-authorized projection.
    db.execute(
      "DELETE FROM sync_meta WHERE key NOT LIKE 'membership.%' "
      "AND key NOT LIKE 'auth.%' AND key NOT LIKE ? AND key NOT LIKE ? "
      "AND key NOT LIKE ? AND key NOT LIKE 'sync.selective.admission.v1.%' "
      "AND key NOT LIKE ? AND key NOT LIKE ? AND key NOT LIKE ? "
      "AND key NOT LIKE ? AND key NOT LIKE ? AND key NOT LIKE ? AND key <> ?",
      ['$appointmentCasPrefix%', '$appointmentCasReceiptPrefix%',
        '$sparseWriteConflictPrefix%', '$clinicalNotePendingPrefix%',
        '$clinicalNoteBlockedPrefix%', '$clinicalNoteReceiptPrefix%',
        '$reviewNotePendingPrefix%', '$reviewNoteBlockedPrefix%', '$reviewNoteReceiptPrefix%',
        kErrorPushMarkerKey],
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

  final PendingCounts pending;

  String get message => switchBlockedMessageAr(pending);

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
  final countedCas = <String>{};
  final sparseMarkers = {
    for (final marker in db.query(
        'SELECT key,user_id FROM sync_meta WHERE key LIKE ?',
        ['$sparseWriteConflictPrefix%'])) marker['key']: marker['user_id'],
  };
  final countedSparse = <Object?>{};
  for (final entity in syncEntities) {
    // getDirtyRows لا يُسقط الشواهد ويقرأ علم الكتلة قبل الترقية — فلا يفوته
    // صفٌّ متسخ في أي كيان (نفس مصدر الدفع حرفياً).
    for (final row in getDirtyRows(db, entity)) {
      if (!include(row)) continue;
      if (entity == 'appointments') {
        countedCas.add(appointmentCasKey('${row['owner_uid'] ?? ''}','${row['id']}'));
      }
      final marker = sparseWriteConflictMarkerKey(
          '${row['owner_uid'] ?? db.getOwnerUid() ?? ''}', entity, '${row['id']}');
      final sparseBlocked = sparseMarkers.containsKey(marker);
      if (sparseBlocked) countedSparse.add(marker);
      if (sparseBlocked || q.contains('$entity:${row['id']}')) {
        quarantined++;
      } else {
        dirty++;
      }
    }
  }
  // A remote merge or membership projection can remove the dirty row while
  // a specialized CAS intent is still pending. Never certify a clean account
  // or discard that unsent intent solely because its canonical row changed.
  for (final marker in db.query(
    'SELECT key,user_id FROM sync_meta WHERE key LIKE ?', ['$appointmentCasPrefix%'],
  )) {
    if (!include({'owner_uid':marker['user_id']}) ||
        countedCas.contains(marker['key'])) {
      continue;
    }
    quarantined++;
  }
  // The marker is a durable unresolved intent, even if some other local
  // projection removed the dirty row. Never certify a clean account then.
  for (final marker in sparseMarkers.entries) {
    if (!countedSparse.contains(marker.key) &&
        include({'owner_uid':marker.value})) {
      quarantined++;
    }
  }
  // Unsent note bodies are durable local-only writes, even if a membership
  // projection removed the canonical registry. They must block clean sign-out.
  for(final prefix in [clinicalNotePendingPrefix,clinicalNoteBlockedPrefix]){
    for(final item in db.query('SELECT user_id FROM sync_meta WHERE key LIKE ?',['$prefix%'])){
      if(include({'owner_uid':item['user_id']})){
        if(prefix==clinicalNotePendingPrefix){
          dirty++;
        }else{
          quarantined++;
        }
      }
    }
  }
  // Review overlays are actual unacknowledged clinical writes even though
  // canonical financial records remain clean. Never silently wipe them.
  for(final prefix in [reviewNotePendingPrefix,reviewNoteBlockedPrefix]){
    for(final item in db.query('SELECT user_id FROM sync_meta WHERE key LIKE ?',['$prefix%'])){
      if(include({'owner_uid':item['user_id']})){
        if(prefix==reviewNotePendingPrefix){dirty++;}else{quarantined++;}
      }
    }
    // Unexpected metadata location has unknown owner: fail closed.
    quarantined+=db.queryFirst('SELECT count(*) n FROM metadata WHERE key LIKE ?',
      ['$prefix%'])?['n'] as int? ??0;
  }
  var uploads = 0;
  try {
    // صورٌ لم تُرفع (نفس شرط `getPendingUploads` بلا عبارة المالك — المالك
    // يُفحص بـ[include] نفسه كي يتّسق العدّان).
    for (final r in db.query(
      'SELECT owner_uid FROM xrays '
      "WHERE IFNULL(_deleted, 0) = 0 AND upload_status = 'pending'",
    )) {
      if (include(r)) uploads++;
    }
  } catch (_) {
    /* جدولٌ غائب في نسخةٍ أقدم */
  }
  try {
    // طابور الرفع القديم (عهد Vue) — لا يكتبه تطبيق Flutter، لكن ما بقي فيه
    // غير مرفوع يُعدّ احتياطاً. بلا عمود مالك — يُعامَل كصفٍّ بلا مالك.
    if (include(const {'owner_uid': null})) {
      final r = db.queryFirst(
        'SELECT COUNT(*) AS n FROM pending_uploads '
        "WHERE IFNULL(status, 'pending') NOT IN ('uploaded', 'done')",
      );
      uploads += ((r?['n'] as num?) ?? 0).toInt();
    }
  } catch (_) {
    /* اختياري */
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
  if (name.isEmpty || name == 'metadata') return false;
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
    final tables = accountTablesOf(db);
    db.transaction(() {
      for (final t in tables) {
        try {
          if (t == 'sync_meta') {
            // علامة رفع سجل الأعطال جهازيةٌ (الملف نفسه يبقى) — ما عداها
            // مؤشرٌ وحجرٌ ومحاولاتٌ وظلال تخصّ الحساب.
            db.execute('DELETE FROM sync_meta WHERE key <> ?', [
              kErrorPushMarkerKey,
            ]);
          } else {
            db.execute('DELETE FROM "$t"');
          }
          cleared.add(t);
        } catch (e) {
          errors.add('table $t: $e');
        }
      }
      final keep = kDeviceMetaKeys.toList();
      db.execute(
        'DELETE FROM metadata WHERE key NOT IN '
        '(${List.filled(keep.length, '?').join(', ')})',
        keep,
      );
      cleared.add('metadata');
    });
  } catch (e) {
    errors.add('tables: $e');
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
