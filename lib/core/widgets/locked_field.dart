/// ============================================================================
///  م254 — حقلٌ مقفولٌ رماديٌّ يشرح نفسَه بلمسة
/// ============================================================================
///
///  طلبُ المالك (2026-08-29): «طريقة الدفع بلون رمادي + القيمة كمان صفر
///  بلون رمادي بالشاشتين هيك أفضل (عند محاولة الضغط على واحدة يعطي إشعار
///  تبيّن أنها مراجعة وغير قابلة للتعديل)».
///
///  ولماذا هذا **بدل** الإخفاء الذي فعلتُه في م253: الحقلُ الغائبُ يجعل
///  المستخدمَ يشكّ في التطبيق («وين طريقة الدفع؟»)، والحقلُ الرماديُّ
///  الظاهرُ يقول الحقيقةَ في مكانها المعتاد. والإشعارُ عند اللمس يُغني عن
///  أيِّ شرحٍ مكتوبٍ في الشاشة.
///
///  🔴 ولماذا `IgnorePointer` **داخل** `GestureDetector` لا `enabled: false`
///  وحدَه: الحقلُ المعطَّلُ لا يستجيب للمس، فلا سبيلَ لإطلاق الإشعار منه.
///  فالتجاهلُ يُبطل تفاعلَ الحقل، والالتقاطُ فوقه يُمسك اللمسةَ كاملةً
///  (`HitTestBehavior.opaque` — وإلا سقطت اللمسةُ في الفراغ حيث لا ابنَ
///  يبتلعها).
///
///  ومصدرٌ واحدٌ لهذا الشكل: الهاتفُ والمكتبُ يستدعيانه معاً فلا تفترق
///  المنصّتان (§17-٣)، والهويةُ واحدةٌ بلا تكرارِ نمطٍ في ستة مواضع.
library;

import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import 'app_toast.dart' show showAppToast;

/// نصُّ الإشعار الموحَّد لحقول «مراجعة». مصدرٌ واحدٌ: تغييرُ الصياغة
/// يقع في مكانٍ واحدٍ ولا يتفرّق على ستة نداءات.
const String kReviewLockedMsg =
    'هذه زيارةُ «مراجعة» — قيمتها صفرٌ دائماً وغير قابلة للتعديل';

/// حقلٌ رماديٌّ بشكل حقلِ الإدخال المعتاد، يحمل قيمتَه الحقيقيةَ ظاهرةً،
/// ويُطلق [message] عند لمسه.
///
/// [label] اختياريّ: بعضُ التخطيطات تضع المسمّى بنفسها (`labeled(...)`)
/// فيُمرَّر `null` كي لا يتكرر المسمّى مرتين فوق بعضه.
class LockedField extends StatelessWidget {
  const LockedField({
    super.key,
    required this.value,
    this.label,
    this.message = kReviewLockedMsg,
    this.isDense = true,
    this.align = TextAlign.start,
  });

  final String value;
  final String? label;
  final String message;
  final bool isDense;
  final TextAlign align;

  @override
  Widget build(BuildContext context) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => showAppToast(context, message),
        child: IgnorePointer(
          child: InputDecorator(
            decoration: InputDecoration(
              labelText: label,
              isDense: isDense,
              // `enabled: false` هو ما يُرمّد الإطارَ والمسمّى بلوح
              // التطبيق نفسِه — لا لونٌ مكتوبٌ بيدنا يخالف الثيم.
              enabled: false,
            ),
            child: Text(
              value,
              textAlign: align,
              // `mut` خاصّةٌ لا ثابت (تتبع الوضعَ الليليّ) ⇒ لا `const`.
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: BrandColors.mut,
              ),
            ),
          ),
        ),
      );
}
