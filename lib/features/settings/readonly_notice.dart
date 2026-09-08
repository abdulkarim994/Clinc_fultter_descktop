/// م212 — تنبيهُ العيادة المحميّة: **ودجةٌ واحدة** لكل المداخل.
///
///  وُلد الحوارُ في م210 داخل شاشة الإعدادات (مدخلا التسمية والحذف)، ثم
///  احتاجته في م212 مداخلُ الحجز (الدور والتقليدي، هاتفاً وكمبيوتر) —
///  فخرج إلى ملفٍّ مشترك بدل نسخةٍ في كل شاشة (درسُ م205: حين يكون
///  السلوكُ واحداً فالمفردةُ ملفٌّ واحد). النصُّ نفسُه من
///  `clinic_write_guard.dart` — مصدرُ حقيقةٍ واحدٌ للنص والحكم معاً.
///
///  ══ م372 — سببان لا سببٌ واحد ══
///
///  صار الصدُّ يقع لسببين مختلفَين، **ومخرجُ كلٍّ منهما مختلف**:
///    • **عيادةٌ فوق حدِّ الخطة** ⇒ «راجع مزوّد الخدمة» (ليس بيد المستخدم).
///    • **اشتراكٌ منتهٍ** ⇒ «جدِّد بكودٍ» (بيده الآن).
///  فإشعارٌ واحدٌ يقول «راجع مزوّد الخدمة» لمن ينقصه تجديدٌ يفعله بنفسه
///  **حجبٌ بلا مخرجٍ عملياً** — والقاعدة تمنعه.
///
///  🔴 **ولا توقيعَ جديداً**: يقرأ السببَ بـ`Consumer` **داخل** الحوار، فسياقُ
///  `showDialog` واقعٌ تحت `ProviderScope` أصلاً. فالمداخلُ الأربعةَ عشرَ
///  تنادي `showReadOnlyClinicNotice(context)` كما كانت حرفياً — ولا موضعَ
///  يُنسى ولا نسختان تتباعدان.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart' show subscriptionReadOnlyProvider;
import '../../core/theme/phone_glass_theme.dart';
import '../../data/license/clinic_access.dart'
    show kSubscriptionReadOnlyMessage;
import 'clinic_write_guard.dart' show kReadOnlyClinicBody, kReadOnlyClinicTitle;

/// م372 — عنوانُ حالةِ انتهاء الاشتراك (مقابلُ [kReadOnlyClinicTitle]).
const String kReadOnlySubsTitle = 'انتهى الاشتراك — وضع القراءة';

/// م373 — **الفحصُ الاستباقيُّ الموحَّد**: هل الكتابةُ ممنوعةٌ على الحساب الآن؟
///
/// يُظهر الإشعارَ ويعيد `true` حين تُمنع، فيصير كلُّ مدخلِ كتابةٍ سطراً واحداً:
/// ```dart
/// if (blockedByReadOnly(context, ref)) return;
/// ```
///
/// **ولماذا استباقيٌّ والحارسُ المركزيُّ يمنع أصلاً؟** لأنّ الحارسَ يرمي
/// استثناءً، وحدُّ الأخطاء العامُّ **يسجّله ويبتلعه** ⇒ المستخدمُ يضغط الزرَّ
/// **فلا يحدث شيء**. وذلك «حجبٌ بلا مخرج» بعينه: لا يعرف لماذا امتنع ولا ما
/// العمل. فالحارسُ المركزيُّ **حدُّ أمانٍ** يمنع التباينَ مع الخادم، وهذا
/// **مسارُ التجربة** الذي يشرح ويدلّ على التجديد.
///
/// (والدالّةُ مقصودةٌ في هذا الملفّ لا في كلِّ شاشة: النصُّ والحكمُ من مصدرٍ
/// واحد — درسُ م205/م212.)
bool blockedByReadOnly(BuildContext context, WidgetRef ref) {
  if (!ref.read(subscriptionReadOnlyProvider)) return false;
  showReadOnlyClinicNotice(context);
  return true;
}

/// إخبارٌ لا خيار: عنوانُ المالك ونصُّه وزرٌّ وحيد «إغلاق».
void showReadOnlyClinicNotice(BuildContext context) {
  showDialog<void>(
    context: context,
    builder: (dCtx) => Consumer(
      builder: (cCtx, ref, _) {
        // انتهاءُ الاشتراك يسبق حدَّ العيادات في الترتيب: فهو يشمل الحسابَ
        // كلَّه، ولا معنى لإخبار المستخدم عن عيادةٍ بعينها وكلُّها مصدودة.
        final subs = ref.watch(subscriptionReadOnlyProvider);
        return AlertDialog(
          key: const Key('clinic-readonly-notice'),
          title: Text(subs ? kReadOnlySubsTitle : kReadOnlyClinicTitle,
              style: TextStyle(fontSize: 14, color: GlassColors.of(context).red)),
          content: SingleChildScrollView(
            child: Text(subs ? kSubscriptionReadOnlyMessage : kReadOnlyClinicBody,
                style: const TextStyle(fontSize: 12.5, height: 1.7)),
          ),
          actions: [
            TextButton(
              key: const Key('clinic-readonly-close'),
              onPressed: () => Navigator.pop(dCtx),
              child: const Text('إغلاق'),
            ),
          ],
        );
      },
    ),
  );
}
