/// م320/ج — 🔴 **شاهدٌ سالب: تكرارٌ في `active_clinics` = خانةٌ مهدورةٌ
/// وحجبٌ بلا مخرج**
///
/// ## الثابتُ الذي تطلب الحزمةُ صمودَه (`02-AUDIT §ب-1`)
///
/// > «عددُ العيادات التي تقبل الكتابة ≤ `max_clinics` — في **كلِّ** حالةٍ،
/// > بما فيها الحالاتُ التالفة.»
///
/// وهو **يصمد**: برهنتُه على الحالات الأربع كلِّها. لكنّ الحزمةَ تطلب أيضاً
/// تجريبَ حالاتٍ حدّيةٍ بعينها، ومنها نصّاً: «**تكرارٌ في `active_clinics`**».
/// وهذه هي الحالةُ التي تكسر — لا الثابتَ، بل **القاعدةَ المقابلة**:
///
/// > «**حجبٌ بلا مخرجٍ ممنوع** — كلُّ منعٍ يقترن ببابٍ يفتحه المستخدمُ فوراً.»
///
/// ## الآلية
///
/// `remainingSlots` و`needsPick` يحسبان على **طولِ** `effectiveActive` لا على
/// **عددِ عياداتها المتمايزة**:
///
/// ```dart
/// int get remainingSlots => maxClinics - effectiveActive.length;   // 2 - 2 = 0
/// bool get needsPick { ...; return remainingSlots > 0 && inactiveClinics.isNotEmpty; }
/// ```
///
/// فمع `max = 2` و`active = ['أ','أ']`:
///   • `hasValidActive` صادقة (الطولُ 2 ≤ 2 وكلُّها موجودة) ⇒ لا تصحيح.
///   • `effectiveActive.length == 2` ⇒ `remainingSlots == 0`.
///   • ⇒ `needsPick == false` · `canAddClinic == false`.
///   • والمكتوبُ فيه عيادةٌ **واحدة** بينما الخطةُ تسمح باثنتين.
///
/// ⇒ المالكُ يدفع ثمنَ عيادتين، ويكتب في واحدة، **ولا تُعرض له نافذةُ
/// الاختيار أصلاً**. والمخرجُ الوحيد تدخّلٌ خادميّ.
///
/// ## الخطورةُ الحقيقية — بلا تهويل
///
/// `set_active_clinics` و`admin_set_active_clinics` (0068) كلاهما يُطهّر
/// بـ`jsonb_agg(distinct …)` ⇒ **المسارُ المشروعُ لا يُنتج تكراراً**. فالحالةُ
/// تُبلَغ بتحريرِ `limits_override` مباشرةً من اللوحة. ولذلك 🟡 لا 🔴 —
/// **لكنها بالضبط فئةُ «الحالاتِ التالفة» التي أوجبت الحزمةُ صمودَ الثابتِ
/// فيها**، وقاعدةُ «الفشلِ الآمن» تعني ألّا يتحوّل عطلُ بياناتٍ إلى قفلٍ
/// بلا باب.
///
/// **هذا الاختبارُ يجب أن يسقط اليوم.**
/// والإصلاحُ سطرٌ في `clinicAccessOf`: التقاطُ `activeClinics` **مجموعةً**
/// (`toSet().toList()`) — فيصدق `remainingSlots` وتفتح `needsPick` البابَ.
library;

import 'package:dental_clinic_flutter/data/license/clinic_access.dart';
import 'package:flutter_test/flutter_test.dart';

ClinicAccess _access({
  required int max,
  required List<String> all,
  required List<String> active,
}) =>
    ClinicAccess(maxClinics: max, activeClinics: active, allClinics: all);

/// عددُ العيادات التي **تقبل الكتابة** فعلاً (الثابتُ الحاكم).
int _writable(ClinicAccess a) =>
    a.allClinics.toSet().difference(a.readonlyClinics).length;

void main() {
  group('م320/ج — تكرارٌ في القائمة النشطة', () {
    // خطةٌ بعيادتين · ثلاثُ عيادات · والقائمةُ النشطةُ تحمل «أ» **مرّتين**.
    final dup = _access(max: 2, all: ['أ', 'ب', 'ج'], active: ['أ', 'أ']);

    test('الثابتُ الحاكمُ يصمد (تحقّقٌ مضادّ — يجب أن يمرّ)', () {
      expect(_writable(dup) <= dup.maxClinics, isTrue,
          reason: 'لا تجاوزَ للاشتراك — الثابتُ سليمٌ في كلِّ الحالات');
    });

    test('🔴 الخانةُ المدفوعةُ لا تُهدر بتكرارٍ في البيانات', () {
      expect(
        dup.remainingSlots,
        1,
        reason: '🔴 «أ» مكرّرةٌ فتستهلك خانتين وهي عيادةٌ واحدة. '
            '`remainingSlots` يحسب على **الطول** لا على **المتمايز** ⇒ '
            'يُرجع 0 والخطةُ فيها خانةٌ حرّةٌ فعلاً.',
      );

      // 🔴 **وتصحيحٌ لصياغتي الأولى**: كنتُ أتوقّع أن يصير المكتوبُ فيه
      // **عيادتين** — وذلك خطأ. الإصلاحُ الصحيحُ يفتح **الخانة** ولا
      // يُفعّل عيادةً بالتخمين: أيُّ عيادةٍ من «ب» و«ج» يريدها المالك؟
      // القرارُ قرارُه، والصوابُ أن تُعرض عليه لا أن تُختار عنه.
      expect(
        _writable(dup),
        1,
        reason: 'المكتوبُ فيه يبقى «أ» وحدَها حتى يختار المالكُ الثانية — '
            'لا تفعيلَ بالتخمين. والمكسبُ أنّ الخانةَ صارت مرئيةً '
            'والبابُ مفتوحاً (الفحصُ التالي).',
      );
    });

    test('🔴 ولا حجبَ بلا باب: نافذةُ الاختيار يجب أن تُعرض', () {
      expect(
        dup.needsPick,
        isTrue,
        reason: '🔴 هذه هي العلّةُ الحقيقية: عيادتان قراءةً-فقط، وخانةٌ حرّة، '
            'و`needsPick == false` ⇒ **لا نافذةَ اختيارٍ تُعرض أصلاً**، '
            'و`canAddClinic == false` كذلك. فالمالكُ محبوسٌ بلا مخرجٍ في '
            'التطبيق — وهو نقضُ قاعدة «حجبٌ بلا مخرجٍ ممنوع».',
      );
    });

    test('ولا انحدار: قائمةٌ نظيفةٌ تبقى كما هي حرفياً', () {
      final clean = _access(max: 2, all: ['أ', 'ب', 'ج'], active: ['أ', 'ب']);
      expect(clean.remainingSlots, 0);
      expect(_writable(clean), 2);
      expect(clean.readonlyClinics, {'ج'});
      expect(clean.needsPick, isFalse,
          reason: 'الخاناتُ ممتلئةٌ فعلاً ⇒ لا اختيارَ مطلوب');
    });
  });
}
