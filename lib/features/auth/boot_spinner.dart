library;

import 'package:flutter/material.dart';

/// مراحلُ الإقلاع — كلٌّ منها **حقيقةٌ تُقاس**، لا شعورٌ زمنيّ.
enum BootPhase {
  /// ما قبل أوّل نداء.
  start,

  /// بعد فحص الحدِّ الأدنى للنسخة (م273).
  version,

  /// بعد فحص الترخيص (م135).
  license,

  /// بعد بوابة العيادات (م192/ب).
  clinics,

  /// بعد معرفة أنّ الحسابَ قائمٌ ونحن نحضر إعداداته.
  settings,

  /// اكتمل الإعدادُ وفتحت الشاشة.
  ready,
}

/// دوّارُ الإقلاع: حلقةٌ ذهبية محدَّدة (أو غيرُ محدَّدة عند `value == null`)،
/// وفي وسطها النسبةُ المئوية حين تكون محدَّدة.
class BootSpinner extends StatelessWidget {
  const BootSpinner({
    super.key,
    this.value,
    this.size = 44,
    this.strokeWidth = 3,
    this.color,
    this.backgroundColor,
    this.centerText,
  });

  /// 0..1 = محدَّد (يعرض النسبة)، `null` = دورانٌ غيرُ محدَّد.
  final double? value;
  final double size;
  final double strokeWidth;
  final Color? color;
  final Color? backgroundColor;

  /// نصُّ المركز — افتراضاً النسبةُ المئوية عند التحديد.
  final String? centerText;

  @override
  Widget build(BuildContext context) {
    final v = value;
    return RepaintBoundary(
      child: SizedBox(
        width: size,
        height: size,
        child: Stack(
          alignment: Alignment.center,
          children: [
            SizedBox(
              width: size,
              height: size,
              child: CircularProgressIndicator(
                // 🔴 محدَّد ⇔ نسبةٌ حقيقية. ولا نُظهر `0` في أوّل وهلة (يبدو
                // كعطل): عند الصفر نعرض دوراناً غيرَ محدَّد حتى تتحقّق مرحلة.
                value: (v != null && v > 0) ? v.clamp(0.0, 1.0) : null,
                strokeWidth: strokeWidth,
                strokeCap: StrokeCap.round,
                color: color,
                backgroundColor: backgroundColor,
              ),
            ),
            if (v != null && v > 0)
              Text(
                centerText ?? '${(v * 100).round()}٪',
                key: const Key('boot-spinner-percent'),
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: size * 0.24,
                  fontWeight: FontWeight.w800,
                  height: 1,
                  color: color,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
