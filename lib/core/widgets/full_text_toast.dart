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

import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/theme/phone_glass_theme.dart';

/// م444/ج — ودجة مرساة النص المقصوص.
///
/// `CompositedTransformTarget/Follower` هو الفرق الحاسم عن محاولة م444/ج
/// الأولى: محاولة `localToGlobal` أخذت سياق Build خارجي من الجدول، فكان
/// الإشعار يترسّى أسفل الجدول بدل الاسم. LayerLink يربط الإشعار بـ**ودجة
/// النص المنضوغة نفسها** ويتبعه أثناء التمرير.
class InlineTextToast extends StatefulWidget {
  const InlineTextToast({super.key, required this.message, required this.child});

  final String message;
  final Widget child;

  @override
  State<InlineTextToast> createState() => _InlineTextToastState();
}

class _InlineTextToastState extends State<InlineTextToast> {
  final LayerLink _link = LayerLink();
  OverlayEntry? _entry;
  Timer? _timer;

  void _dismiss() {
    final e = _entry;
    _entry = null;
    e?.remove();
  }

  void _show() {
    if (widget.message.trim().isEmpty) return;
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return;
    _dismiss();
    late final OverlayEntry entry;
    entry = OverlayEntry(
      builder: (_) => Stack(
        children: [
          // اللمسة خارج المربع تغلقه ولا تحجب النقرات عند غيابه.
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: _dismiss,
              child: const SizedBox.expand(),
            ),
          ),
          // 🔴 المرساة الحقيقية: topRight للتابع على bottomRight للنص (RTL)
          // مع 6px فقط — لا حساب شاشة ولا سياق جدول خارجي.
          CompositedTransformFollower(
            link: _link,
            showWhenUnlinked: false,
            targetAnchor: Alignment.bottomRight,
            followerAnchor: Alignment.topRight,
            offset: const Offset(0, 6),
            child: GestureDetector(
              onTap: _dismiss,
              child: Material(
                key: const Key('inline-toast'),
                color: GlassColors.of(context).brand900,
                elevation: 8,
                borderRadius: BorderRadius.circular(10),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 280),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 9),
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
      ),
    );
    _entry = entry;
    overlay.insert(entry);
    // عمر الإشعار ملازم للـState — Timer قابل للإلغاء في dispose، لا
    // Future.delayed يبقى معلّقاً ويسقط !timersPending في اختبارات الودجات.
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 2000), () {
      if (mounted && _entry == entry) _dismiss();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _timer = null;
    _dismiss();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => CompositedTransformTarget(
        link: _link,
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTap: _show,
          child: widget.child,
        ),
      );
}

extension FullTextOnTap on Widget {
  /// يجعل الودجة تُظهر [fullText] كاملاً بإشعار داكن **يلاصقها من أسفلها**
  /// عند الضغط — لا أسفل الشاشة (م444/ج، بلاغ المالك).
  Widget withFullTextOnTap(BuildContext context, String fullText) {
    if (fullText.trim().isEmpty) return this;
    return InlineTextToast(message: fullText, child: this);
  }
}
