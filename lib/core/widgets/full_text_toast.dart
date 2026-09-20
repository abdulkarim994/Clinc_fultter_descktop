/// م444/ج — إشعار النص المقصوص **ملاصقٌ للعنصر** لا أسفل الشاشة.
///
/// ## لماذا ملفٌّ جديد
///
///  بلاغ المالك (20-09 بعد 2357): «عم يطلع إشعار أسفل الشاشة — بدي إياه
///  مثل إشعار هذه الزيارة نفسه تماماً، أسفل الاسم بقليل جداً». فـ
///  `showAppToast` ثابتُ الموضع (Positioned bottom في الـOverlay الجذري)
///  فيناسب التنبيهات العامة لا كشفَ نصٍّ مقصوصٍ بعينه. هنا الإشعار يظهر
///  **أسفل العنصر المنضوغ مباشرةً** بنمط التطبيق الداكن.
library;

import 'package:flutter/material.dart';

import '../../core/theme/phone_glass_theme.dart';

/// يُظهر مربعاً داكناً صغيراً يلاصق [context] من أسفله بالنص [message].
/// يُزال بلمسةٍ خارجه أو بعد [duration]. بلا أثر إن كان النص فارغاً.
void showInlineToast(BuildContext context, String message,
    {Duration duration = const Duration(milliseconds: 2000)}) {
  if (message.trim().isEmpty) return;
  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  if (overlay == null) return;
  final box = context.findRenderObject() as RenderBox?;
  if (box == null || !box.hasSize) return;
  final topLeft = box.localToGlobal(Offset.zero);
  final size = box.size;

  late OverlayEntry entry;
  entry = OverlayEntry(
    builder: (_) => _InlineToastLayer(
      message: message,
      anchor: Rect.fromLTWH(topLeft.dx, topLeft.dy, size.width, size.height),
      onDismiss: () {
        if (entry.mounted) entry.remove();
      },
      duration: duration,
    ),
  );
  overlay.insert(entry);
}

class _InlineToastLayer extends StatefulWidget {
  const _InlineToastLayer({
    required this.message,
    required this.anchor,
    required this.onDismiss,
    required this.duration,
  });

  final String message;
  final Rect anchor;
  final VoidCallback onDismiss;
  final Duration duration;

  @override
  State<_InlineToastLayer> createState() => _InlineToastLayerState();
}

class _InlineToastLayerState extends State<_InlineToastLayer> {
  @override
  void initState() {
    super.initState();
    // العمر ملازم للودجة — يُلغى معها فلا يبقى مؤقّت بعد التفكيك (درس
    // app_toast: المؤقّت العامّ أسقط 37 اختباراً حين كان عامّاً).
    Future.delayed(widget.duration, () {
      if (mounted) widget.onDismiss();
    });
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final a = widget.anchor;
    // أسفل العنصر مباشرةً بقليل (6px) — وملاصقاً لحافته اليمنى في RTL.
    // إن ضاق أسفلها (قرب قاع الشاشة) يظهر فوقها.
    final below = a.bottom + 6;
    final fitsBelow = below + 60 < media.size.height - media.padding.bottom;
    final top = fitsBelow ? below : a.top - 6 - 60;
    // يمتدّ من يمين العنصر يساراً (RTL) بحد أقصى 280 ولا يخرج عن الشاشة.
    final right =
        (media.size.width - a.right).clamp(8.0, media.size.width - 40);
    return Stack(
      children: [
        // طبقة شفافة تلتقط اللمس الخارجي فيُغلق.
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTap: widget.onDismiss,
            child: const SizedBox.expand(),
          ),
        ),
        Positioned(
          top: top,
          right: right,
          child: GestureDetector(
            onTap: widget.onDismiss,
            child: Material(
              key: const Key('inline-toast'),
              color: GlassColors.of(context).brand900,
              elevation: 8,
              borderRadius: BorderRadius.circular(10),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 280),
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                  child: Text(
                    widget.message,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      height: 1.3,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

extension FullTextOnTap on Widget {
  /// يجعل الودجة تُظهر [fullText] كاملاً بإشعار داكن **يلاصقها من أسفلها**
  /// عند الضغط — لا أسفل الشاشة (م444/ج، بلاغ المالك).
  Widget withFullTextOnTap(BuildContext context, String fullText) {
    if (fullText.trim().isEmpty) return this;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: () => showInlineToast(context, fullText),
      child: this,
    );
  }
}
