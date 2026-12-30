/// م352 — **دلالةُ حذف صور الأشعة — دالةٌ واحدةٌ لكلِّ المواضع**
///
/// كانت الدلالةُ الكاملةُ للحذف (إزالةُ المفتاح من `config.patientXrays` +
/// حذفُ الملفَين من الخزنة + تحريرُ الحصة + حارسُ المحذوف + طابورُ حذف R2 +
/// تبليغُ الخادم + تصريفٌ فوريٌّ عند الاتصال) تعيش داخل `xray_section.dart`
/// وحدَه. ومستكشفُ الأشعة (م352) يحذف من موضعٍ ثانٍ — فلو نُسخت لافترقتا
/// يوماً وبقيت صورةٌ في R2 أو عادت من جهازٍ آخر.
///
/// فهي هنا مرةً واحدة، **بلا واجهةٍ ولا Riverpod**: المنادي يلتقط الأدواتَ
/// ويمرّرها (فتصلح للنداء حتى من `dispose` كما في القسم — م191/أ).
library;

import 'dart:async' show unawaited;

import '../../data/db/local_db.dart';
import '../../data/audit/recycle_bin.dart';
import '../../data/license/clinic_access.dart' show subscriptionReadOnly;
import '../../data/repositories/repositories.dart';
import '../../data/sync/context.dart' show SyncContext;
import 'storage_meter.dart' show StorageMeter;
import 'xray_pipeline.dart'
    show XrayUploadQueue, enqueuePendingDelete, markXrayDeleted;
import 'xray_store.dart' show XrayStore;

/// صورةٌ تُحذف: مفتاحُها، واسمُ مريضها وهاتفُه (لتحديد سطلَي الهوية والاسم).
typedef XrayDeleteTarget = ({String key, String patient, Object? phone});

/// يحذف [targets] بالدلالة الكاملة ويعيد عددَها. كتابةُ إعداداتٍ **واحدة**
/// لكلِّ الدفعة (كما كان في القسم). لا يلمس الحالةَ المرئية — المنادي يُنبض
/// `configRevProvider`/`xrayVersionProvider` بعد الإطار.
int applyXrayDeletes({
  required Repositories repos,
  required XrayStore store,
  required LocalDb db,
  required StorageMeter meter,
  required SyncContext syncCtx,
  required XrayUploadQueue? queue,
  required List<XrayDeleteTarget> targets,
  DeletionBatch? group,
}) {
  if (targets.isEmpty || syncCtx.isStaleEpoch || subscriptionReadOnly(db))
    return 0;
  // م355/ج — لا كتابةَ إعداداتٍ بعدُ: المعرضُ في جدول `xrays` (الشاهدةُ على
  // الصف هي الحذفُ المتزامن)، والحارسُ يبقى ضدّ صفٍّ يعود من جهازٍ قديم.
  final batch = group ?? DeletionBatch(db);
  db.transaction(() {
    for (final key in targets.map((e) => e.key).toSet()) {
      if (repos.xrays.getById(key) == null) continue;
      batch.captureImage(
        repos.xrays,
        key,
        store.fileBytes(key),
        store.thumbnailBytes(key),
      );
      markXrayDeleted(db, key);
      enqueuePendingDelete(db, key);
      batch.afterCommit(() {
        store.deleteFile(key);
        store.deleteThumbFile(key);
        store.evictThumbCache(key);
        meter.removeKey(key);
      });
    }
    if (group == null) batch.finish();
  });
  batch.afterCommit(() {
    if (syncCtx.isStaleEpoch) return;
    unawaited(meter.reportUp());
    if (syncCtx.isOnline()) unawaited(queue?.drainNow() ?? Future.value());
  });
  if (group == null) batch.committed();
  return targets.length;
}
