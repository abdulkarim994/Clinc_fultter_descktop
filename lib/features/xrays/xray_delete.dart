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
import '../../data/repositories/repositories.dart';
import '../../data/sync/context.dart' show SyncContext;
import 'storage_meter.dart' show StorageMeter;
import 'xray_pipeline.dart'
    show XrayUploadQueue, enqueuePendingDelete, markXrayDeleted;
import 'xray_store.dart' show XrayStore, removeXrayKeyFromConfig;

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
}) {
  if (targets.isEmpty) return 0;
  final raw = repos.settings.get('app.config');
  var cfg = raw is Map ? Map<String, Object?>.from(raw) : <String, Object?>{};
  for (final t in targets) {
    // م-عزل الهوية — الحذف عابرٌ لسطلي الهوية والاسم القديم (بالقيمة).
    cfg = removeXrayKeyFromConfig(cfg, t.patient, t.key, phone: t.phone);
  }
  for (final t in targets) {
    store.deleteXray(t.key);
    meter.removeKey(t.key); // تحرير مساحة الحصة (نقصٌ دقيق)
    markXrayDeleted(db, t.key); // حارس المحذوف (لا بعث عبر دمج الإعدادات)
    enqueuePendingDelete(db, t.key); // طابور حذف R2
  }
  repos.settings.set('app.config', cfg);
  unawaited(meter.reportUp());
  // متصل ⇒ تصريف طابور الحذف فوراً (drainNow يشغّل drainDeletes داخلياً)
  // فيُحذف كائن R2 الآن؛ أوفلاين يبقى المفتاح مصفوفاً ويُصرَّف عند عودة
  // الاتصال. لا يُنزع مفتاح مصفوف إلا بعد نجاح R2.
  if (syncCtx.isOnline()) {
    unawaited(queue?.drainNow() ?? Future.value());
  }
  return targets.length;
}
