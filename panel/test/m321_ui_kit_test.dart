// م321 — حرّاسُ إعادةِ ترتيبِ واجهةِ اللوحة.
//
// شكوى المالك: «الدنيا فايتة ببعضها بكل القوائم … بدي إياها منظّمة
// (مثلاً الإيميلات تكون بشكل أوضح، كم عيادة لديه وكم مسموح بالخطة
//  والخطة المطبَّقة والحدّ يلي فيها بكل شي)».
//
// 🔴 وهذه شكوى **معلومةٍ ناقصةٍ** قبل أن تكون شكوى تباعُد. «كم مسموح»
//    لم يكن معروضاً أصلاً في القائمة — كان يتطلّب فتحَ كلِّ حسابٍ على حدة.
//    فالحارسُ يحرس **وجودَ الرقمين معاً** لا جمالَ المسافات.
//
// كلُّ اختبارٍ هنا مصحوبٌ بشاهدٍ سالبٍ **يُصرَّف ويفشل** على السلوك القديم.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:control_panel/ui_kit.dart';
import 'package:control_panel/user_models.dart';

Widget _wrap(Widget child) => MaterialApp(
  home: Directionality(
    textDirection: TextDirection.rtl,
    child: Scaffold(body: SingleChildScrollView(child: child)),
  ),
);

void main() {
  group('م321/أ — حالةُ الحدّ لا تُخترَع', () {
    test('لا سقفَ معلومٌ ⇒ unknown لا ok', () {
      // الشاهدُ السالب: لو ردّت الدالةُ ok عند null لأخبرنا المالكَ أن
      // حسابَه «ضمن الحدّ» ونحن لا نعرف الحدَّ أصلاً — طمأنينةٌ مكذوبة.
      expect(limitStateOf(9999, null), LimitState.unknown);
      expect(limitStateOf(9999, 0), LimitState.unknown);
      expect(limitStateOf(9999, -1), LimitState.unknown);
    });

    test('العتباتُ الأربع بحدودها الدقيقة', () {
      expect(limitStateOf(0, 10), LimitState.ok);
      expect(limitStateOf(7, 10), LimitState.ok);
      expect(limitStateOf(8, 10), LimitState.near); // 80٪ بالضبط ⇒ اقتراب
      expect(limitStateOf(10, 10), LimitState.full);
      expect(limitStateOf(11, 10), LimitState.over);
    });

    test('🔴 المتجاوزُ لونُه غيرُ الممتلئِ غيرُ المطمئنّ', () {
      // شاهدٌ سالب: لو وحّدنا لونَ full و over لاختفى الفرقُ بين
      // «وصل سقفَه» و«تعدّاه» — وهما قراران إداريّان مختلفان.
      final c = {
        for (final s in LimitState.values) s: limitColor(s).toARGB32(),
      };
      expect(c[LimitState.over], isNot(c[LimitState.full]));
      expect(c[LimitState.full], isNot(c[LimitState.ok]));
      expect(c[LimitState.near], isNot(c[LimitState.ok]));
    });
  });

  group('م321/ب — الرقمان معاً: مستعمَل ومسموح', () {
    testWidgets('الشريطُ يطبع الاثنين لا المستعمَلَ وحدَه', (t) async {
      await t.pumpWidget(
        _wrap(
          const LimitBar(
            label: 'العيادات',
            icon: Icons.store_rounded,
            used: 2,
            allowed: 1,
          ),
        ),
      );
      // الشاهدُ السالب: العرضُ القديمُ كان «العيادات: 2» فقط. هذا الاختبار
      // يفشل عليه لأن «1» لا تظهر في أيِّ مكان.
      expect(find.textContaining('2'), findsWidgets);
      expect(find.textContaining('1'), findsWidgets);
    });

    testWidgets('الرقاقةُ المضغوطةُ تحمل نفسَ الرقمين', (t) async {
      await t.pumpWidget(
        _wrap(
          const LimitChip(
            label: 'عيادات',
            icon: Icons.store_rounded,
            used: 3,
            allowed: 2,
          ),
        ),
      );
      // 🔴 جوهرُ المبدّل: الضغطُ يقلّص **الشكلَ** لا **المعلومة**.
      expect(find.text('3/2'), findsOneWidget);
    });

    testWidgets('بلا سقفٍ ⇒ رقمٌ واحدٌ بلا شرطةٍ كاذبة', (t) async {
      await t.pumpWidget(
        _wrap(
          const LimitChip(
            label: 'مرضى',
            icon: Icons.people_alt_rounded,
            used: 412,
            allowed: null,
          ),
        ),
      );
      expect(find.text('412'), findsOneWidget);
      expect(find.textContaining('/'), findsNothing);
    });
  });

  group('م321/ج — البريدُ أوضح', () {
    testWidgets('يُعرَض LTR وقابلاً للتحديد وعلى سطرين لا سطر', (t) async {
      const long = 'averyveryverylongclinicowner.address@somelongdomain.com';
      await t.pumpWidget(
        _wrap(const SizedBox(width: 220, child: EmailText(long))),
      );

      final w = t.widget<SelectableText>(find.byType(SelectableText));
      // الشاهدُ السالب: العرضُ القديمُ كان Text بسطرٍ واحدٍ غيرِ قابلٍ للنسخ،
      // فيفشل هذا على `byType(SelectableText)` وعلى maxLines == 2.
      expect(w.textDirection, TextDirection.ltr);
      expect(w.maxLines, 2);
      await t.pump();
    });
  });

  group('م321/د — الحدُّ الفعليُّ يُقرأ من التجاوزات لا من الخطة', () {
    UserRow row(Map<String, dynamic> feats) => UserRow.fromJson({
      'user_id': 'u1',
      'email': 'a@b.c',
      // 🔴 شكلُ السلك: الحدودُ **داخل `subscription`** لا في جذر الصفّ،
      // واسمُها `features` بينما الخادمُ يملؤها من
      // `effective_features(user)` — أي الخطةُ **مدموجةً** بتجاوزاتِ الحساب.
      // فالاسمُ خادعٌ: ما تقرؤه اللوحةُ هو الحدُّ **المطبَّق** لا حدُّ الخطة،
      // وهذا هو سببُ وجودِ شارةِ «حدودٌ معدَّلة» في البطاقة.
      'subscription': {'plan_code': 'pro', 'features': feats},
    });

    test('التجاوزُ يفوز على الخطة', () {
      expect(row({'max_clinics': 5}).maxClinics, 5);
    });

    test('🔴 غيابُ المفتاح ⇒ null لا صفر', () {
      // شاهدٌ سالب: لو رجّعنا 0 لصار كلُّ حسابٍ بلا مفتاحٍ «متجاوزاً»
      // زُوراً، ولامتلأت شارةُ الخطر بإنذاراتٍ كاذبة — وحارسٌ يصرخ كاذباً
      // يُدرَّب المستعملُ على تجاهله.
      expect(row(const {}).maxClinics, isNull);
      expect(limitStateOf(3, row(const {}).maxClinics), LimitState.unknown);
    });

    test('الميغابايت تُترجَم إلى بايتاتٍ لا تُقارَن كما هي', () {
      expect(row({'storage_mb': 2}).storageLimitBytes, 2 * 1024 * 1024);
    });
  });
}
