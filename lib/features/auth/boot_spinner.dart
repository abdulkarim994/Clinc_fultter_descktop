/// م472-إقلاع — **دائرةُ إقلاعٍ ذاتُ تقدّمٍ حقيقيّ** بدل دوّارٍ أعمى لاغ.
///
/// ## المشكلتان المُصلَحتان
/// 1. **اللاغ**: كانت حلقةُ البوابة تُرسم داخل الطبقةِ نفسِها التي يُرسم فيها
///    نقشُ الذهب ملءَ الشاشة ⇒ كلُّ إطارٍ من الدوران يُعيد رسمَ النقش كلِّه
///    (حلقتان متداخلتان من المسارات) فيتعثّر الدوران. الحلُّ هنا **بنيويّ**:
///    الدوّارُ في `RepaintBoundary` مستقِلٍّ فلا يُلوِّث طبقةَ النقش.
/// 2. **الانتظارُ الأعمى**: كانت الدائرةُ غيرَ محدَّدة (`value: null`) وتدور
///    بلا معنًى. صارت **محدَّدةً** على مراحلِ الإقلاع الحقيقيّة، والرقمُ داخلها
///    هو نسبةُ ما أُنجز فعلاً — لا مؤقّتاً ولا تخميناً.
///
/// ## وما يُعرض
/// • **نسبةٌ مئوية** = `bootPhaseFraction` لآخرِ مرحلةٍ **تحقّقت فعلاً**.
/// • و**عددُ السجلات المُدمَجة** يُعرض تحت الدائرة (مادةُ `syncActivityProvider`
///   المقيسة) فيرى المستخدمُ أنّ العملَ يتقدّم لا أنّ الجهازَ توقّف.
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

/// نسبةُ المرحلة (0..1). رتيبةٌ صعوداً: كلُّ مرحلةٍ ≥ ما قبلها، و`ready = 1`.
double bootPhaseFraction(BootPhase p) => switch (p) {
  BootPhase.start => 0,
  BootPhase.version => 0.20,
  BootPhase.license => 0.40,
  BootPhase.clinics => 0.55,
  BootPhase.settings => 0.70,
  BootPhase.ready => 1,
};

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
