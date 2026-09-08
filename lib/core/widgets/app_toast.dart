/// م239 — الإشعاراتُ فوقَ النوافذ لا خلفَها.
///
/// **البلاغ** (المالك 2026-08-28): «الإشعارات بكل التطبيق… تنبيه أسفل
/// الشاشة… بزيارة جديدة عم يطلع خلف النافذة… بكل التطبيق الإشعارات خلف
/// النوافذ شو السبب؟».
///
/// **السبب** — وهو سلوكُ Flutter المتوقَّع لا خطأٌ عارض: الـ`SnackBar`
/// يرسمه **الـ`Scaffold`** الذي يخدمه أقربُ `ScaffoldMessenger`. وحين
/// يُطلَب من داخل ورقةٍ سفليةٍ أو حوارٍ (`showModalBottomSheet` /
/// `showDialog`) فذلك الـScaffold يقع **تحتَ** المسار المشروط في مكدّس
/// الملّاح — فيظهر التنبيهُ خلفَ النافذة. وكان في المشروع **73 موضعَ
/// نداءٍ مباشرٍ** في 40 ملفاً بلا أيِّ مساعدٍ مركزيّ، فتكرّر العَرَضُ في
/// كلِّ التطبيق كما وصف المالك بالضبط.
///
/// **الحلّ**: طبقةٌ واحدةٌ تُرسم في **الـOverlay الجذريّ**
/// (`rootOverlay: true`) — وهو فوقَ كلِّ المسارات بما فيها الحوارات
/// والأوراق السفلية — فيظهر التنبيهُ فوقَها دائماً بلا استثناء.
///
/// **لماذا لا يكفي `scaffoldMessengerKey`**: المفتاحُ يحدّد *أيَّ* مُراسِلٍ
/// يستقبل الطلب، لا *أين* يُرسَم. والرسمُ يبقى في الـScaffold تحتَ المسار
/// المشروط — فالعَرَضُ باقٍ. جرّبناه ورفضناه لهذا السبب.
library;

import '../theme/phone_glass_theme.dart';

import 'dart:async';

import 'package:flutter/material.dart';

/// المدةُ الافتراضية — **أربعُ ثوانٍ عمداً**: هي افتراضُ `SnackBar` في
/// Material نفسُه. فم239 يُغيّر **أين** يُرسم التنبيه لا **كم** يبقى؛ وأيُّ
/// تقصيرٍ هنا تغييرُ سلوكٍ لم يطلبه المالك.
const Duration kAppToastDuration = Duration(seconds: 4);

/// طبقةٌ واحدةٌ معروضةٌ في وقتٍ واحد — الطلبُ الجديد يُزيح القديم فوراً
/// (نفسُ سلوك `SnackBar` الافتراضيّ الذي اعتاده المستخدم).
OverlayEntry? _current;

/// يُزيل الطبقةَ المعروضةَ إن وُجدت. آمنٌ للنداء مراراً، وآمنٌ إن كان
/// الـOverlay قد فُكِّك سلفاً (إغلاقُ التطبيق أثناء عرضِ تنبيه) — فلا
/// يُسقط استثناءً على مسارٍ لا يملك من أمره شيئاً.
void hideAppToast() {
  final entry = _current;
  _current = null;
  if (entry == null) return;
  try {
    if (entry.mounted) entry.remove();
  } catch (_) {
    // الـOverlay فُكِّك قبلنا — لا شيءَ يُزال، ولا شيءَ يُبلَّغ.
  }
}

/// يُنشئ الطبقةَ ويُدرجها، ويُسند **عمرَ المؤقّت إلى الودجة نفسِها**.
///
/// 🔴 لماذا لا يعيش المؤقّتُ هنا: `Timer` عامٌّ يبقى معلَّقاً بعد تفكيك
/// الشجرة، فيُسقط `!timersPending` في اختبارات الودجات — وهو ما أسقط 37
/// اختباراً حين كان المؤقّتُ عامّاً. وأخطرُ منه في الإنتاج: مؤقّتٌ يحتجز
/// إغلاقةً بعد زوال شاشتها. فربطُ العمر بـ`dispose` هو الصحيحُ لا الحيلة.
void _insert(
  OverlayState overlay,
  String message,
  Duration duration,
  String? actionLabel,
  VoidCallback? onAction,
) {
  if (message.isEmpty || !overlay.mounted) return;
  hideAppToast();
  late final OverlayEntry entry;
  entry = OverlayEntry(
    builder: (_) => _AppToastLayer(
      message: message,
      duration: duration,
      actionLabel: actionLabel,
      onAction: onAction,
      // لا يُزيل إلا نفسَه: طلبٌ أحدثُ قد أزاحه سلفاً.
      onExpire: () {
        if (_current == entry) hideAppToast();
      },
    ),
  );
  _current = entry;
  overlay.insert(entry);
}

/// يعرض تنبيهاً **فوقَ كلِّ النوافذ**.
///
/// [message] نصُّ التنبيه · [duration] مدةُ البقاء ·
/// [actionLabel] و[onAction] زرُّ إجراءٍ اختياريٌّ يُغلق الطبقةَ قبل تنفيذه.
///
/// يُعامَل بلا أثرٍ إن كان [message] فارغاً، أو إن لم يكن للسياق
/// `Overlay` (سياقٌ مُفكَّكٌ مثلاً) — فلا يُسقط الاستدعاءَ استثناءً.
void showAppToast(
  BuildContext context,
  String message, {
  Duration duration = kAppToastDuration,
  String? actionLabel,
  VoidCallback? onAction,
}) {
  // م276/أ — **رسالةٌ فارغةٌ = لا إشعار.** قاعدةٌ عامةٌ مقصودة، لا حيلةٌ
  // موضعية: صار للمُستدعين طريقٌ للقول «تمّ ولا شيءَ يُقال» — وهو ما
  // يحتاجه إلغاءُ الطباعة (المستخدمُ رجع بإرادته فلا رسالةَ نجاحٍ ولا
  // فشل). وبلا هذه القاعدة كان لا بدَّ من تعديل أكثرَ من عشرين موضعَ
  // عرضٍ يدوياً — ونسيانُ واحدٍ منها يرسم شريطاً فارغاً للمستخدم.
  if (message.trim().isEmpty) return;
  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  if (overlay == null) return;
  _insert(overlay, message, duration, actionLabel, onAction);
}

/// مِقبضٌ محتجَزٌ مسبقاً — نظيرُ `final messenger = ScaffoldMessenger.of(...)`
/// الذي كان يُحتجز قبل `await` لأن السياقَ قد يُفكَّك بعده. يحتجز
/// **الـOverlay الجذريَّ نفسَه** فيبقى صالحاً بلا سياق.
///
/// آمنٌ حين لا Overlay: [show] و[hide] تصيران بلا أثر.
class AppToastHandle {
  AppToastHandle._(this._overlay);

  final OverlayState? _overlay;

  void show(
    String message, {
    Duration duration = kAppToastDuration,
    String? actionLabel,
    VoidCallback? onAction,
  }) {
    final ov = _overlay;
    if (ov == null) return;
    _insert(ov, message, duration, actionLabel, onAction);
  }

  void hide() => hideAppToast();
}

/// يحتجز مِقبضَ التنبيه **قبل** أيِّ `await` — استعمله حيث كان
/// `ScaffoldMessenger.of(context)` يُحتجز في متغيّر.
AppToastHandle captureAppToast(BuildContext context) =>
    AppToastHandle._(Overlay.maybeOf(context, rootOverlay: true));

class _AppToastLayer extends StatefulWidget {
  const _AppToastLayer({
    required this.message,
    required this.duration,
    required this.onExpire,
    this.actionLabel,
    this.onAction,
  });

  final String message;
  final Duration duration;
  final VoidCallback onExpire;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  State<_AppToastLayer> createState() => _AppToastLayerState();
}

class _AppToastLayerState extends State<_AppToastLayer> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer(widget.duration, widget.onExpire);
  }

  @override
  void dispose() {
    // العمرُ ملازمٌ للودجة — فلا مؤقّتَ يبقى بعد الشجرة.
    _timer?.cancel();
    _timer = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final actionLabel = widget.actionLabel;
    final message = widget.message;
    final media = MediaQuery.of(context);
    // فوقَ لوحة المفاتيح إن كانت مفتوحةً (الأوراقُ السفليةُ تُفتح معها
    // غالباً)، وفوقَ الحافة الآمنة دائماً.
    final bottom = media.viewInsets.bottom + media.padding.bottom + 16;
    return Positioned(
      left: 16,
      right: 16,
      bottom: bottom,
      child: IgnorePointer(
        // الزرُّ وحدَه يستقبل اللمس؛ وما عداه لا يحجب ما تحتَه.
        ignoring: actionLabel == null,
        child: Material(
          key: const Key('app-toast'),
          color: GlassColors.of(context).brand900,
          elevation: 8,
          borderRadius: BorderRadius.circular(12),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    message,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      height: 1.35,
                    ),
                  ),
                ),
                if (actionLabel != null) ...[
                  const SizedBox(width: 8),
                  TextButton(
                    key: const Key('app-toast-action'),
                    style: TextButton.styleFrom(
                      foregroundColor: GlassColors.of(context).goldLight,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      minimumSize: const Size(0, 32),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: () {
                      hideAppToast();
                      widget.onAction?.call();
                    },
                    child: Text(
                      actionLabel,
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
