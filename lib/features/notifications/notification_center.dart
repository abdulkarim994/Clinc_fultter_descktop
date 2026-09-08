/// ============================================================================
///  المرحلة هـ — مركز الإشعارات داخل التطبيق (بلا Firebase/دفع)
/// ============================================================================
///
///  عند فتح التطبيق (بعد بوابة ما بعد الدخول ودخولها حالة `done`) نعرض:
///    • الإشعارات غير المقروءة نافذةً تلو نافذة (بالترتيب: الأقدم أولاً)،
///      وبعد إغلاق كلٍّ منها نعلّمه مقروءاً على الخادم — فلا يعود.
///    • ثم — إن توفّر تحديثٌ مفعَّلٌ بنسخةٍ تخالف نسخة التطبيق — نافذةَ
///      تحديثٍ دائمة بزرِّ تحميلٍ اختياريٍّ (يحكمه تفضيلٌ محليٌّ لكل جهاز).
///
///  كلُّ نداءات الشبكة أفضلُ جهدٍ (try/catch): فشلُها لا يُعطّل فتح التطبيق.
///  في الوضع المحلي (ناقلٌ لا يُنفّذ [NotificationsTransport]) لا شيء يحدث.
///
///  التفضيل «إظهار زر تحديث التطبيق» محليٌّ في `sync_meta` بمفتاح المالك —
///  نفس نمط تفضيلات القفل (lock_prefs): لا يغادر الجهاز ولا يدخل حمولة
///  المزامنة، والغياب = مفعَّل (الافتراض إظهار الزر).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app/providers.dart';
import '../../core/app_version.dart'
    show appVersion, compareAppVersions, shouldShowUpdate;
import '../../core/theme/phone_glass_theme.dart';
import '../../core/theme/app_theme.dart' show BrandColors;
import '../../data/db/local_db.dart' show LocalDb;
import '../../data/sync/db_sync.dart' show getMetaValue, setMetaValue;
import '../../data/sync/transport.dart' show NotificationsTransport;
import '../shell/subscription_banner.dart' show maybeShowSubscriptionWarning;

const String _kShowUpdateButtonKey = 'notif.show_update_button';

String _owner(LocalDb db) => db.getOwnerUid() ?? '';

/// هل يُظهَر زرُّ «تحميل التحديث» في نافذة التحديث؟ الغياب ⇒ **نعم**
/// (الافتراض إظهار الزر). تفضيلٌ محليٌّ لكل جهاز.
bool showUpdateButtonPref(LocalDb db) {
  final v = getMetaValue(db, _kShowUpdateButtonKey);
  if (v == null) return true; // الغياب = مفعَّل
  return '$v' == '1';
}

void setShowUpdateButtonPref(LocalDb db, bool enabled) {
  setMetaValue(db, _kShowUpdateButtonKey, enabled ? '1' : '0', _owner(db));
}

/// يقرأ حقلاً نصّياً من خريطة `data` الاختيارية داخل الإشعار.
String _dataString(Map<String, Object?> data, String key) {
  final v = data[key];
  return v is String ? v : (v == null ? '' : '$v');
}

/// يفتح رابطاً خارجيّاً أفضلَ جهدٍ (متصفّح النظام). فشلُ الفتح لا يُعطّل شيئاً.
Future<void> _openUrl(String url) async {
  if (url.trim().isEmpty) return;
  try {
    final uri = Uri.parse(url.trim());
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  } catch (_) {
    /* أفضل جهد — رابطٌ غير صالح أو لا مُطلِق */
  }
}

/// يُعرَض مرةً واحدةً عند فتح التطبيق: تسلسل نوافذ الإشعارات غير المقروءة،
/// ثم نافذة التحديث إن توفّر. أفضلُ جهدٍ بالكامل — لا يرمي أبداً.
Future<void> showPendingNotifications(
  BuildContext context,
  WidgetRef ref,
) async {
  final t = ref.read(transportProvider);
  // الوضع المحلي (ناقلٌ لا يُنفّذ القناة) ⇒ لا شيء.
  if (t is! NotificationsTransport) return;
  final notif = t as NotificationsTransport;
  final db = ref.read(localDbProvider);

  // م371 — **قبل كلِّ شيء**: تحذيرُ قرب انتهاء الاشتراك (٧ ثمّ ٣ ثمّ يوم ثمّ
  // الانتهاء)، مرةً واحدةً لكلِّ عتبة. أُقدِّم على إشعارات الخادم لأنّه
  // محكومٌ بوقتٍ ينقضي: تحصيلُ الديون المستحقّة قبل تحوّل التطبيق إلى وضع
  // القراءة. وحسابُه محليٌّ من `expiresAt` فيعمل أوفلاين وبلا نداءِ خادم.
  await maybeShowSubscriptionWarning(context, ref);
  if (!context.mounted) return;

  // ١) الإشعارات غير المقروءة — بالترتيب (الأقدم أولاً).
  List<Map<String, Object?>> items = const [];
  try {
    items = await notif.getMyNotifications();
  } catch (_) {
    items = const []; // أفضل جهد — فشل الجلب يتخطّى الإشعارات
  }

  for (final n in items) {
    if (!context.mounted) return;
    final id = _dataString(n, 'id');
    final title = _dataString(n, 'title');
    final body = _dataString(n, 'body');
    final dataRaw = n['data'];
    final data = dataRaw is Map
        ? Map<String, Object?>.from(dataRaw)
        : const <String, Object?>{};
    final imageUrl = _dataString(data, 'image_url');
    final actionLabel = _dataString(data, 'action_label');
    final actionUrl = _dataString(data, 'action_url');

    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        key: const Key('notif-dialog'),
        title: Text(title),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (imageUrl.isNotEmpty) ...[
                ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: Image.network(
                    imageUrl,
                    fit: BoxFit.cover,
                    // فشل التحميل لا يكسر النافذة: نطوي الصورة بلطف.
                    errorBuilder: (context, error, stack) =>
                        const SizedBox.shrink(),
                  ),
                ),
                const SizedBox(height: 12),
              ],
              if (body.isNotEmpty)
                Text(body, style: const TextStyle(fontSize: 13, height: 1.5)),
            ],
          ),
        ),
        actions: [
          if (actionLabel.isNotEmpty && actionUrl.isNotEmpty)
            TextButton(
              key: const Key('notif-action'),
              onPressed: () => _openUrl(actionUrl),
              child: Text(actionLabel),
            ),
          FilledButton(
            key: const Key('notif-done'),
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('تم'),
          ),
        ],
      ),
    );

    // بعد إغلاق النافذة: علّم الإشعار مقروءاً (أفضل جهد) فلا يعود.
    if (id.isNotEmpty) {
      try {
        await notif.markNotificationRead(id);
      } catch (_) {
        /* أفضل جهد — يبقى غير مقروءٍ ويظهر في فتحةٍ لاحقة */
      }
    }
  }

  // ٢) تنبيه تحديث التطبيق (بلا تعليم قراءة).
  if (!context.mounted) return;
  // م275 — المنطقُ كلُّه انتقل إلى `checkForUpdate` كي يتشاركه مسارانِ
  // اثنان: الإقلاعُ التلقائيُّ هنا، وزرُّ «التحقق من وجود تحديث» في
  // «حول التطبيق». فلا يبقى نسختان من قاعدةِ القرار تتباعدان مع الوقت.
  await checkForUpdate(context, notif, db, silentWhenUpToDate: true);
}

/// نتيجةُ فحصِ التحديث — يقرؤها زرُّ «التحقق» ليقول للمستخدم شيئاً مفيداً.
enum UpdateCheck {
  /// تحديثٌ متوفّرٌ وعُرضت نافذتُه.
  available,

  /// النسخةُ المثبَّتة **هي** المنشورة.
  upToDate,

  /// النسخةُ المثبَّتة **أحدثُ** من المنشورة (بناءٌ تجريبيٌّ قبل النشر).
  ahead,

  /// الإشعارُ مطفأٌ من اللوحة أو لا إصدارَ منشورٌ أصلاً.
  disabled,

  /// تعذّر الوصولُ إلى الخادم (أوفلاين أو خادمٌ متوقّف).
  offline,
}

/// م275 — فحصُ التحديث ومصدرُ القرار الوحيد.
///
/// ## ما تغيّر في م275 ولماذا
///
/// كان الإشعارُ يُعرض **مرةً واحدةً لكلِّ إصدارٍ ثم لا يعود أبداً**
/// (`_lastUpdateSeen`). فمن ضغط «لاحقاً» مرةً لم يرَ التنبيهَ ثانيةً ولو
/// بقي شهراً على نسخةٍ قديمة — وهذا هو بالضبط ما طلب المالكُ تغييره.
///
/// فصار يُعرض **عند كلِّ فتحةِ تطبيق**. ولا خطرَ إزعاجٍ داخل الجلسة
/// الواحدة: `showPendingNotifications` تُنادى **مرةً واحدةً في عمر
/// البوابة** (حارس `_notifShown`) — فالتكرارُ محدودٌ بعدد مرات الفتح لا
/// بعدد الشاشات.
///
/// 🔴 **ومقابلُ ذلك لازم**: ما دام التنبيهُ يُغلَق بنقرة، فلا بدَّ من
/// طريقٍ للعودة إليه — وهو زرُّ «التحقق من وجود تحديث» في «حول التطبيق».
/// تنبيهٌ يُغلَق بلا بابٍ يعود منه المستخدمُ = ميزةٌ نصفُ مصنوعة.
///
/// [silentWhenUpToDate] — مسارُ الإقلاع لا يقول شيئاً حين لا جديد.
/// وزرُّ «التحقق» يريد جواباً دائماً، فيقرأ القيمةَ المُعادة.
Future<UpdateCheck> checkForUpdate(
  BuildContext context,
  NotificationsTransport notif,
  LocalDb db, {
  bool silentWhenUpToDate = false,
}) async {
  Map<String, Object?> update;
  try {
    update = await notif.getAppUpdate();
  } catch (_) {
    return UpdateCheck.offline;
  }
  if (!context.mounted) return UpdateCheck.offline;

  final enabled = update['enabled'] == true;
  final version = _dataString(update, 'version');
  final url = _dataString(update, 'url');
  final notes = _dataString(update, 'notes');
  final forceAll = update['force_all'] == true;
  final current = appVersion;

  if (!shouldShowUpdate(
    enabled: enabled,
    target: version,
    current: current,
    forceAll: forceAll,
  )) {
    // لماذا نميّز «أحدث» عن «محدَّث»: أثناء التجريب يُثبَّت بناءٌ قبل أن
    // يُنشر رقمُه في اللوحة، فقولُ «أنت على أحدث نسخة» حينها **معلومةٌ
    // خاطئة**. والمستخدمُ يستحق الحقيقة: نسختُك أحدثُ من المنشورة.
    if (!enabled || version.isEmpty) return UpdateCheck.disabled;
    return compareAppVersions(current, version) > 0
        ? UpdateCheck.ahead
        : UpdateCheck.upToDate;
  }

  final showDownload = showUpdateButtonPref(db);
  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      key: const Key('update-dialog'),
      title: const Text('تحديث متوفّر'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'الإصدار $version',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: (GlassColors.active(context) ? GlassColors.of(context).brandText : BrandColors.brand700),
              ),
            ),
            if (notes.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(notes, style: const TextStyle(fontSize: 13, height: 1.5)),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const Key('update-later'),
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('لاحقاً'),
        ),
        if (showDownload)
          FilledButton(
            key: const Key('update-download'),
            onPressed: () => _openUrl(url),
            child: const Text('تحميل التحديث'),
          ),
      ],
    ),
  );
  return UpdateCheck.available;
}


/// م275 — 🔴 **حُذف مفتاحُ «رأيتُ هذا الإصدار»** (`update.last_seen`).
///
/// كان يمنع ظهورَ التنبيه أكثرَ من مرةٍ واحدةٍ لكلِّ إصدارٍ **إلى الأبد**.
/// فمن ضغط «لاحقاً» في أوّل فتحةٍ لم يرَه ثانيةً ولو بقي شهراً على نسخةٍ
/// قديمةٍ فيها إصلاحٌ يحتاجه — وهو ما طلب المالكُ تغييره.
///
/// والصفُّ القديمُ في `metadata` يبقى بلا قارئ: **لا هجرةَ ولا حذف**.
/// صفٌّ واحدٌ خاملٌ أرخصُ من ترحيلٍ يمسّ قاعدةَ كلِّ جهاز، وإن عاد أحدٌ
/// لفكرةِ الكتم يوماً وجد المفتاحَ حيث تركه.
