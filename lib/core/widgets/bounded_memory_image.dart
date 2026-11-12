/// فكّ صورةٍ من الذاكرة داخل صندوق العرض، بالضلع الأطول لا بالعرض وحده.
///
/// `cacheWidth` وحده يترك صورةً طولية (عرضها تحت السقف وارتفاعها آلاف
/// البكسلات) تُفكّ بكامل ارتفاعها. [ResizeImagePolicy.fit] يُبقي النسبة
/// ويحصر الضلعين داخل السقف، و`allowUpscaling: false` لا يكبّر مصغّرةً صغيرة.
library;

import 'dart:typed_data';

import 'package:flutter/material.dart';

class BoundedMemoryImage extends StatelessWidget {
  const BoundedMemoryImage(
    this.bytes, {
    super.key,
    this.logicalWidth,
    this.logicalHeight,
    this.fit = BoxFit.contain,
    this.gaplessPlayback = false,
    this.filterQuality = FilterQuality.low,
    this.maxDecodePx = 2048,
    this.errorBuilder,
  });

  final Uint8List bytes;

  /// عرضٌ منطقي معروف (بلاطة 52). غيابه ⇒ عرض القيود الفعلي.
  final double? logicalWidth;

  /// ارتفاعٌ منطقي معروف. غيابه ⇒ ارتفاع القيود، أو [maxDecodePx] إن كان مفتوحاً.
  final double? logicalHeight;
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
      int bound(double? logical, double constraint) {
        final source = logical ??
            (constraint.isFinite && constraint > 0 ? constraint : null);
        final raw = source == null ? maxDecodePx : (source * dpr).round();
        return raw.clamp(1, maxDecodePx);
      }

      final cacheWidth = bound(logicalWidth, constraints.maxWidth);
      final cacheHeight = bound(logicalHeight, constraints.maxHeight);
      return Image(
        image: ResizeImage(
          MemoryImage(bytes),
          width: cacheWidth,
          height: cacheHeight,
          policy: ResizeImagePolicy.fit,
        ),
        fit: fit,
        gaplessPlayback: gaplessPlayback,
        filterQuality: filterQuality,
        errorBuilder: errorBuilder,
      );
    });
  }
}
