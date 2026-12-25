/// م355/أ — **ردمُ جدول `xrays` من الإعدادات — محلياً وبتكرارٍ آمن**
///
/// ## لماذا
///
/// معرضُ الأشعة عاش في الإعدادات (`patientXrays` + `xrayMeta`) صفاً لكل
/// صورة، وجدولُ `xrays` كان يحمل كلَّ شيءٍ **إلا الاسم** (0 من 514 صفاً على
/// الخادم فيه `name`)، وفيه فجوةٌ مقيسة: صورٌ في الإعدادات بلا صفٍّ (≤ 26 في
/// 3 حسابات). فقبل أن ينتقل أيُّ قارئٍ إلى الجدول (م355/ب) يجب أن **يكتمل**:
///
/// * صفٌّ بلا اسمٍ وله اسمٌ في `xrayMeta` ⇒ يُكتب الاسمُ في الصف (`setName`
///   ⇒ `_dirty=1` فيتزامن مرةً واحدة، والدمجُ الحقليُّ لكيان `xrays` مفعَّل).
/// * مفتاحٌ في الإعدادات بلا صفٍّ ⇒ يُنشأ صفٌّ من بيانات السطل والـmeta
///   (`upsertLocal` ⇒ يتزامن) بحالة «مرفوعة» — فالصورةُ القديمةُ التي بلا
///   صفٍّ محليٍّ ليست في طابور رفعٍ هنا.
/// * لا يُبعث محذوفٌ: مفتاحٌ في حارس المحذوف/المُستبدَل أو صفٌّ بشاهدةٍ
///   يُتخطّى.
///
/// ## متى
///
/// عند الدخول ([runXrayBackfillIfNeeded]) مرةً لكل (حساب، عددِ مفاتيح
/// الإعدادات) — بصمةٌ في `sync_meta`؛ فتغيّرُ العددِ (صورٌ جديدةٌ من جهازٍ
/// قديمٍ لا يكتب الاسمَ) يعيد الردمَ، وثباتُه يجعله صفراً من الكلفة.
/// الإعادةُ آمنة: الصفُّ الموجودُ باسمه لا يُمسّ.
library;

import 'dart:convert' show jsonDecode;

import '../../core/utils/js_compat.dart' show jsIsoNow, jsNumber;
import '../../data/db/local_db.dart';
import '../../data/repositories/repositories.dart'
    show Repositories, clinicKeyFor, patientKeyFor;
import '../../data/sync/db_sync.dart' show getMetaValue, setMetaValue;
import 'storage_meter.dart' show StorageMeter;
import 'xray_explorer_model.dart' show splitBucket, xrayConfigKeyCount;
import 'xray_pipeline.dart' show xrayDeletionGuardSnapshot;
import '../../data/sync/account_epoch.dart' show currentAccountEpoch;
import 'xray_store.dart' show xrayMetaFor;

/// نتيجةُ ردمٍ: صفوفٌ أُنشئت · أسماءٌ كُتبت · مفاتيحٌ تُخطّيت (محذوفة/متعذّرة).
typedef XrayBackfillResult = ({int created, int named, int skipped});

/// مفتاحُ بصمة الردم في `sync_meta` (لكل حساب).
String xrayBackfillMetaKey(String uid) => 'xrays.rows.backfill.v1:$uid';

XrayBackfillResult backfillXrayRows({
  required LocalDb db,
  required Repositories repos,
  required Map<String, Object?> cfg,
  StorageMeter? meter,
}) {
  final px = cfg['patientXrays'];
  if (px is! Map) return (created: 0, named: 0, skipped: 0);
  final owner = db.getOwnerUid();
  final epoch = currentAccountEpoch;
  // Keep the deletion snapshot and all dependent row checks/updates in a
  // synchronous BEGIN IMMEDIATE transaction. Other SQLite writers cannot
  // mutate the guards between snapshot and row insertion. The sync kick is
  // deferred until commit (LocalDb.transaction), so it cannot re-enter here.
  return db.transaction(() {
    void checkAccount() {
      if (db.getOwnerUid() != owner || currentAccountEpoch != epoch) {
        throw StateError('X-ray backfill account changed');
      }
    }
    checkAccount();
    final deletionGuard = xrayDeletionGuardSnapshot(db);
    var created = 0, named = 0, skipped = 0;
    final seen = <String>{};
    for (final e in px.entries) {
      final list = e.value;
      if (list is! List) continue;
      final (patient, phone) = splitBucket('${e.key}');
      for (final k in list) {
        if (k is! String || k.isEmpty || !seen.add(k)) continue;
        checkAccount();
        if (k.startsWith('data:') || deletionGuard.contains(k)) {
          skipped++;
          continue;
        }
        final meta = xrayMetaFor(cfg, k);
        final metaName = '${meta['name'] ?? ''}'.trim();
        final row = db.queryFirst('SELECT _deleted, data FROM xrays WHERE id = ?', [k]);
        if (row == null) {
          final ts = meta['createdAt'];
          final createdIso = ts is num && ts > 0
              ? DateTime.fromMillisecondsSinceEpoch(ts.toInt(), isUtc: true)
                  .toIso8601String()
              : jsIsoNow();
          final size = meter?.sizeOf(k) ?? 0;
          try {
            repos.xrays.upsertLocal({
              'id': k,
              'patient_name': patient,
              'file_key': k,
              'upload_status': 'uploaded',
              'created_at': createdIso,
              'clinic_id': clinicKeyFor('${meta['clinic'] ?? ''}'),
              'patient_id': patientKeyFor(name: patient, phone: phone) ?? '',
              if (metaName.isNotEmpty) 'name': metaName,
              if (size > 0) 'bytes': size,
            }, activatePatient: false);
            created++;
          } catch (_) {
            skipped++; // عيادةٌ قراءة-فقط مثلاً — لا نُسقط الردمَ كلَّه
          }
          continue;
        }
        if (jsNumber(row['_deleted']) == 1) {
          skipped++; // شاهدةٌ قائمة — لا بعثَ لمحذوف
          continue;
        }
        if (metaName.isEmpty) continue;
        var current = '';
        final raw = row['data'];
        if (raw is String && raw.isNotEmpty) {
          try {
            final d = jsonDecode(raw);
            if (d is Map) current = '${d['name'] ?? ''}'.trim();
          } catch (_) {/* كتلةٌ تالفة ⇒ نكتب الاسمَ فوقها */}
        }
        if (current.isEmpty) {
          repos.xrays.setName(k, metaName, activatePatient: false);
          named++;
        }
      }
    }
    checkAccount();
    return (created: created, named: named, skipped: skipped);
  });
}

/// يُشغَّل عند الدخول؛ `null` = لا حاجةَ (البصمةُ لم تتغيّر).
///
/// م355/ج — المصدرُ **العرضُ القديمُ** من صفوف الإعدادات النائمة
/// (`retiredXrayConfigView`) لا الإعداداتُ المركَّبة (التي لم تعد تحمل
/// المعرض): جهازٌ يقفز من نسخةٍ قديمةٍ مباشرةً إلى ما بعد ج يجد صورَه هنا.
XrayBackfillResult? runXrayBackfillIfNeeded({
  required LocalDb db,
  required Repositories repos,
  required String uid,
  StorageMeter? meter,
}) {
  final owner = db.getOwnerUid();
  final epoch = currentAccountEpoch;
  final key = xrayBackfillMetaKey(uid);
  final cfg = repos.settings.retiredXrayConfigView();
  final fp = '${xrayConfigKeyCount(cfg)}';
  if ('${getMetaValue(db, key) ?? ''}' == fp) return null;
  final r = backfillXrayRows(db: db, repos: repos, cfg: cfg, meter: meter);
  // A sync kick is released at transaction completion. Do not stamp a
  // different account if a caller changed the session before this returns.
  if (db.getOwnerUid() == owner && currentAccountEpoch == epoch) {
    setMetaValue(db, key, fp);
  }
  return r;
}
