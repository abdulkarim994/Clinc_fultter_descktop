/// م349 — **إشعاراتٌ فوق كلِّ شيء: الطبقةُ الجذرية لا Scaffold الخلفية**
///
/// ## بلاغُ المالك (2026-09-04)
///
/// «الإشعارات بشاشة التحكم عم تطلع ورا الشاشة المنبثقة من الأسفل أو خلف أي
/// تبويب (لازم تظهر فوق كل الشاشات والتبويبات) — جميع الإشعارات».
///
/// ## الجذرُ المقيس
///
/// كلُّ الرسائل كانت `ScaffoldMessenger.of(context).showSnackBar(...)` — 20
/// موضعاً في 5 ملفات. وSnackBar يُرسم **داخل Scaffold الشاشة الخلفية**، بينما
/// الورقةُ المنبثقة والحواراتُ طرقٌ (routes) فوقه في الـNavigator — فتغطّيه
/// حتماً. ليست رسالةً بعينها هي العطل، بل آليةُ العرض نفسُها.
///
/// ## الحلّ
///
/// مدخلٌ واحد [showToast] يُدرج بطاقةً في **الـOverlay الجذري**
/// (`Overlay.of(context, rootOverlay: true)`) — وهو فوق كلِّ الطرق: الأوراقِ
/// والحواراتِ والتبويبات. تتراكم الرسائلُ المتعاقبةُ عمودياً، وتزول وحدَها
/// أو بنقرة. لا Scaffold ولا SnackBar في أيِّ شاشةٍ بعد الآن.
///
/// المؤقّتُ ملكُ البطاقة نفسِها (initState/dispose) لا ملكُ الدالة — فحين
/// تُطوى الشجرةُ (خروجٌ، اختبار) يُلغى معها ولا يبقى مؤقّتٌ معلّق.
///
/// والشاهدُ (m349_toast_test): بطاقةٌ تظهر **وتُنقَر** فوق ورقةٍ منبثقةٍ مفتوحة
/// — لو كانت خلفها لالتهم حاجزُ الورقة النقرةَ وأغلقها.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import 'brand.dart';

/// مفتاحُ بطاقة الإشعار (للاختبارات).
const Key kToastKey = Key('toast');

/// الإشعاراتُ الظاهرةُ الآن — لتراكمِها بلا تداخل.
final List<OverlayEntry> _live = <OverlayEntry>[];

/// يعرض إشعاراً فوق كلِّ الشاشات والأوراق والحوارات.
///
/// [error] يلوّنه أحمرَ ويُطيل بقاءَه. يعود بلا فعلٍ إن لم يوجد Overlay
/// (سياقٌ ميتٌ) — الإشعارُ تغذيةٌ راجعةٌ لا عملٌ يجب أن يتمّ.
void showToast(
  BuildContext context,
  String message, {
  bool error = false,
  Duration? duration,
}) {
  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  if (overlay == null) return;
  late final OverlayEntry entry;
  entry = OverlayEntry(
    builder: (ctx) => _ToastCard(
      message: message,
      error: error,
      duration: duration ?? Duration(milliseconds: error ? 3600 : 2200),
      index: _live.indexOf(entry),
      onDismiss: () => _remove(entry),
    ),
  );
  _live.add(entry);
  overlay.insert(entry);
  _rebuildAll();
}

/// للاختبارات: إزالةُ كلِّ الإشعارات القائمة.
void dismissAllToasts() {
  for (final e in List<OverlayEntry>.of(_live)) {
    _remove(e);
  }
}

void _remove(OverlayEntry e) {
  if (!_live.remove(e)) return;
  if (e.mounted) e.remove();
  _rebuildAll();
}

void _rebuildAll() {
  for (final e in _live) {
    if (e.mounted) e.markNeedsBuild();
  }
}

class _ToastCard extends StatefulWidget {
  const _ToastCard({
    required this.message,
    required this.error,
    required this.duration,
    required this.index,
    required this.onDismiss,
  });

  final String message;
  final bool error;
  final Duration duration;
  final int index;
  final VoidCallback onDismiss;

  @override
  State<_ToastCard> createState() => _ToastCardState();
}

class _ToastCardState extends State<_ToastCard> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer(widget.duration, widget.onDismiss);
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.viewPaddingOf(context).bottom + 24.0;
    final idx = widget.index < 0 ? 0 : widget.index;
    return Positioned(
      left: 16,
      right: 16,
      bottom: bottom + idx * 64.0,
      child: Directionality(
        textDirection: TextDirection.rtl,
        child: Align(
          alignment: Alignment.bottomCenter,
          child: GestureDetector(
            key: kToastKey,
            behavior: HitTestBehavior.opaque,
            onTap: widget.onDismiss,
            child: Material(
              color: widget.error ? Brand.red : Brand.brand700,
              elevation: 8,
              borderRadius: BorderRadius.circular(12),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 12,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      widget.error
                          ? Icons.error_outline_rounded
                          : Icons.check_circle_outline_rounded,
                      color: Colors.white,
                      size: 20,
                    ),
                    const SizedBox(width: 10),
                    Flexible(
                      child: Text(
                        widget.message,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
