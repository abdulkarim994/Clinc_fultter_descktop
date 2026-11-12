/// فكّ صورةٍ من الذاكرة بعرض العرض لا بعرض الملف.
///
/// `Image.memory` بلا `cacheWidth` يفكّ JPEG بحجمه الأصلي. مصغّرةٌ خاطئة
/// (نسخة أشعة كاملة بعدّة آلاف بكسل) في بلاطة 52px كانت تُحجز عشرات
/// الميغابايت على هاتف ضعيف. `cacheWidth` يفكّها بعرض الشاشة.
library;

import 'dart:typed_data';

import 'package:flutter/material.dart';

class BoundedMemoryImage extends StatelessWidget {
  const BoundedMemoryImage(
    this.bytes, {
    super.key,
    this.logicalWidth,
    this.fit = BoxFit.contain,
    this.gaplessPlayback = false,
    this.filterQuality = FilterQuality.low,
    this.maxDecodePx = 2048,
    this.errorBuilder,
  });

  final Uint8List bytes;

  /// عرضٌ منطقي معروف (بلاطة 52). غيابه ⇒ عرض القيود الفعلي.
  final double? logicalWidth;
  final BoxFit fit;
  final bool gaplessPlayback;
  final FilterQuality filterQuality;

  /// سقف البكسلات المفكوكة. العارض المكبر يبقى ضمنه فلا تُفكّ 12 ميغابكسل.
  final int maxDecodePx;
  final ImageErrorWidgetBuilder? errorBuilder;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final dpr = MediaQuery.devicePixelRatioOf(context);
      final logical = logicalWidth ??
          (constraints.maxWidth.isFinite && constraints.maxWidth > 0
              ? constraints.maxWidth
              : null);
      final raw = logical == null ? maxDecodePx : (logical * dpr).round();
      final cacheWidth = raw.clamp(1, maxDecodePx);
      return Image.memory(
        bytes,
        fit: fit,
        gaplessPlayback: gaplessPlayback,
        filterQuality: filterQuality,
        cacheWidth: cacheWidth,
        errorBuilder: errorBuilder,
      );
    });
  }
}
