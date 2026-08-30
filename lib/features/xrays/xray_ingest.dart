/// ============================================================================
///  م276/هـ — إدخالُ صور الأشعة **ينجو من الخروج من الشاشة**
/// ============================================================================
///
///  ## البلاغ
///
///  «عند رفع صور ولحظة اختيار موافق يبدأ التطبيق برفعهم لو كنت بملف
///  المريض… لكن بمجرد الخروج يتوقف رفع الصور، برجع ما بلاقي ولا صورة
///  مرفوعة. لازم بمجرد اختيار الصور من الهاتف — حتى لو أغلقت التطبيق
///  ورجعت دخلت — يرجع يرفعهم».
///
///  ## الجذرُ المقيس: العمليةُ كانت تعيش في عمر الشاشة
///
///  `_ingestBytes` كانت دالّةَ `State`، وفيها ثلاثةُ مقاتلَ لكلِّ مَن يخرج:
///
///   ١) **`if (!mounted) return;`** بعد تحديث الحصّة من الخادم — خروجٌ
///      أثناء نداءِ شبكةٍ يُلغي الدفعةَ **قبل إدخال صورةٍ واحدة**. وهذا
///      يُفسّر «ما بلاقي ولا صورة» حرفياً: لا شيءَ كُتب أصلاً.
///   ٢) **`setState` بعد `dispose`** داخل `_writeConfig` — يرمي، والاستثناءُ
///      يقطع الدالّةَ **قبل** `drainUploads()`. فحتى لو كُتبت المفاتيح، لا
///      يبدأ رفعٌ ولا تظهر رسالة.
///   ٣) `mounted` ثالثةٌ قبل الرسالة — أخفُّها (رسالةٌ ضائعة).
///
///  ## والعلاجُ: مَن يحمل العملَ يجب أن يعمّر أطولَ من الشاشة
///
///  الأدواتُ كلُّها (المخزن · العدّاد · الأنبوب · المستودعات) مملوكةٌ
///  لحاوية المزوّدات — **عمرُها عمرُ التطبيق لا عمرُ الشاشة**. فتُلتقط
///  مراجعُها **قبل أوّل `await`** وتُسلَّم إلى هذه الدالّة الحرّة التي
///  **لا تعرف `BuildContext` ولا `mounted`**، فتمضي إلى آخرها سواءٌ بقي
///  المستخدمُ أم خرج.
///
///  🔴 والشاشةُ لا تُحرَم شيئاً: تُرجَع لها حصيلةٌ تعرضها **إن كانت حيّة**.
///  فصار `mounted` سؤالاً عن **العرض** لا عن **العمل** — وهذا هو الفرقُ
///  كلُّه.
///
///  ## وما بعد إغلاق التطبيق
///
///  الصمودُ عبر الإغلاق كان قائماً أصلاً ولم يكن يُبلَغ إليه: كلُّ صفٍّ
///  مُدخَلٍ يُختم `upload_status='pending'` في القاعدة، وأربعةُ محفّزاتٍ
///  تصرّفه لاحقاً (البدءُ بعد الدخول · مؤقتُ الثلاثين ثانية · حافةُ عودة
///  الاتصال · الزرُّ اليدوي). العلّةُ كانت أنّ الإدخالَ نفسَه لم يكن يقع.
library;

import 'dart:typed_data';

import '../../data/repositories/repositories.dart' show Repositories;
import '../../data/sync/context.dart' show SyncContext;
import 'storage_meter.dart' show StorageMeter;
import 'xray_pipeline.dart' show XrayPipeline;
import 'xray_store.dart';

/// حصيلةُ دفعةِ إدخال — بياناتٌ صِرفةٌ تعرضها الشاشةُ إن بقيت حيّة.
class XrayIngestOutcome {
  const XrayIngestOutcome({
    required this.failed,
    required this.skippedFull,
    required this.anyQueued,
    required this.quotaBlocked,
    required this.ingested,
  });

  /// صورٌ رمت أثناء الإدخال (تلفُ ملفٍّ · صيغةٌ غيرُ مدعومة).
  final int failed;

  /// صورٌ رُفضت لامتلاء الحصّة (أُدخلت ثم تُروجع عنها كاملاً).
  final int skippedFull;

  /// بقي شيءٌ في الطابور ⇒ «سيُرفع تلقائياً عند الاتصال».
  final bool anyQueued;

  /// الحصّةُ ممتلئةٌ أصلاً ⇒ لم تُدخل أيُّ صورة.
  final bool quotaBlocked;

  /// عددُ ما دخل المعرضَ فعلاً.
  final int ingested;
}

/// يُدخل دفعةَ صورٍ ويُصرّف الرفعَ — **بلا شاشةٍ وبلا `mounted`**.
///
/// كلُّ ما تحتاجه يُمرَّر إليها ملتقَطاً قبل أوّل `await` في المُنادي، فلا
/// تلمس `ref` بعد أن تموت الشاشةُ ولا تسأل عن حياتها أصلاً.
///
/// [onConfigChanged] نبضةُ واجهةٍ اختيارية — تُنادى بعد كتابة المفاتيح.
/// تُمرَّر من مُشعِرٍ **مملوكٍ للحاوية** لا من الشاشة.
Future<XrayIngestOutcome> ingestXrayBatch({
  required XrayStore store,
  required Repositories repos,
  required StorageMeter meter,
  required SyncContext sync,
  required XrayPipeline? pipeline,
  required Map<String, Object?> config,
  required String patientName,
  required List<(String, Uint8List)> picked,
  String phone = '',
  String clinic = '',
  void Function()? onConfigChanged,
}) async {
  if (picked.isEmpty) {
    return const XrayIngestOutcome(
        failed: 0,
        skippedFull: 0,
        anyQueued: false,
        quotaBlocked: false,
        ingested: 0);
  }

  // م134 — تحديثُ الحصّة من الخادم ثم المنعُ عند الامتلاء الكامل (100٪
  // وحدَها؛ 80/90 تحذيرٌ في الإعدادات لا منعٌ هنا).
  //
  // 🔴 وهنا كان المقتلُ الأوّل: `if (!mounted) return;` بعد هذا النداء —
  // فمن خرج أثناء نداءِ الشبكة أُلغيت دفعتُه كاملةً قبل أن تُكتب صورة.
  if (sync.isOnline()) {
    try {
      await meter.refreshQuota();
    } catch (_) {/* حصّةٌ قديمةٌ خيرٌ من دفعةٍ ضائعة */}
  }
  if (meter.check(0).usedBytes >= meter.quotaBytes) {
    return const XrayIngestOutcome(
        failed: 0,
        skippedFull: 0,
        anyQueued: false,
        quotaBlocked: true,
        ingested: 0);
  }

  var cfg = Map<String, Object?>.from(config);
  var failed = 0;
  var skippedFull = 0;
  var ingested = 0;
  // م191/أ — الحجزُ بالحجم **بعد** الضغط: تُدخَل الصورةُ أوّلاً فيُعرَف
  // حجمُها الحقيقيُّ يقيناً، ومن تجاوز الحصّةَ يُتراجَع عنه بحذف ما أُدخل.
  final baseUsed = meter.usedBytes;
  final quota = meter.quotaBytes;
  var pending = 0;
  for (final (name, bytes) in picked) {
    try {
      // م217 — الضغطُ في عزلة فلا يتجمّد خيطُ الواجهة.
      final r = await store.ingestAsync(patientName, name, bytes,
          clinic: clinic, phone: phone);
      if (baseUsed + pending + r.storedBytes > quota) {
        store.deleteXray(r.key); // تراجعٌ كامل — لم يدخل المعرضَ أصلاً
        skippedFull++;
        continue;
      }
      cfg = addXrayKeyToConfig(cfg, patientName, r.key, name,
          clinic: clinic, phone: phone);
      pending += r.storedBytes;
      ingested++;
    } catch (_) {
      failed++;
    }
  }

  // 🔴 والمقتلُ الثاني: `_writeConfig` كانت تنادي `setState` بعد الكتابة،
  // فترمي لو ماتت الشاشةُ **فيُقطع ما بعدها** — أي التصريف. هنا الكتابةُ
  // كتابةٌ، والنبضةُ نداءٌ اختياريٌّ لا يملك أن يُسقط الدفعة.
  repos.settings.set('app.config', cfg);
  try {
    onConfigChanged?.call();
  } catch (_) {/* نبضةُ واجهةٍ لا تُسقط عملاً مكتملاً */}

  // متصلٌ ⇒ تصريفٌ فوريّ؛ وما بقي معلّقاً يبقى `pending` في القاعدة
  // فتلتقطه محفّزاتُ الطابور الأربعة لاحقاً — حتى بعد إغلاق التطبيق.
  var anyQueued = true;
  if (pipeline != null && sync.isOnline()) {
    try {
      final r = await pipeline.drainUploads();
      anyQueued = r.kept > 0;
    } catch (_) {/* يبقى معلقاً — أفضلُ جهد */}
  }

  return XrayIngestOutcome(
    failed: failed,
    skippedFull: skippedFull,
    anyQueued: anyQueued,
    quotaBlocked: false,
    ingested: ingested,
  );
}
