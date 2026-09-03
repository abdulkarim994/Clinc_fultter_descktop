/// اختبارات م276 — بلاغاتٌ ميدانيةٌ من المالك بعد تجريبٍ حقيقيّ.
///
/// هذا الملفُّ يغطي ثلاثةً من ستةِ بلاغات، وهي الثلاثةُ التي **لا تمسّ
/// المال ولا المزامنة** (البقيةُ لها ملفّاتُها لأنها تحتاج قواعدَ بياناتٍ
/// وإثباتَ تساوٍ ماليٍّ حقلاً بحقل):
///
///   أ) الطباعةُ تفتح **مشاركةً تلقائيةً** حين يُغلق المستخدمُ المعاينة.
///   ب) خيارُ «الحمل» يبقى معروضاً — ومحفوظاً — لمريضٍ **ذكر**.
///   ج) **الملاحظاتُ الطبيةُ تُطبع** في ورقةٍ تخرج من العيادة.
///
/// ## والثلاثةُ تجمعها قاعدةٌ واحدة: ما يخرج من الجهاز لا يخرج بالصدفة
///
/// (أ) و(ج) تسريبٌ: ورقةٌ فيها بياناتُ مريضٍ تُدفَع إلى ورقةِ مشاركةٍ لم
/// تُطلَب، وملاحظةٌ كُتبت للطبيب تُطبع لمن سيقرأ الورقة. و(ب) عكسُه: حقلٌ
/// **يختفي من الشاشة ويبقى في البيانات** — فيقول الملفُّ شيئاً والطبيبُ
/// يرى غيرَه.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/features/print/reports.dart'
    show medicalPrintRows;
import 'package:dental_clinic_flutter/features/records/medical_info_dialog.dart'
    show
        conditionsForGender,
        kFemaleOnlyConditions,
        medConditions,
        pruneConditionsFor;
import 'package:flutter_test/flutter_test.dart';

/// م244 — الحرّاسُ البنيويّون يقرأون **الشيفرةَ الحيّة** وحدَها: تعليقٌ
/// يذكر السطرَ الملغى كان يُبقي الحارسَ أخضرَ إلى الأبد.
String liveCode(String path) => File(path)
    .readAsLinesSync()
    .where((l) {
      final t = l.trimLeft();
      return !t.startsWith('//') && !t.startsWith('///');
    })
    .join('\n');

void main() {
  group('م276/أ — 🔴 الإلغاءُ ليس فشلاً: لا مشاركةَ لم تُطلب', () {
    const f = 'lib/features/print/print_service.dart';

    test('🔴 التمييزُ موجودٌ: استثناءٌ ≠ `false`', () {
      final live = liveCode(f);
      // العطلُ الأصليّ: `layoutPdf` تعيد `false` في حالتين مختلفتين —
      // تعذُّرُ الطباعة **وإلغاءُ المستخدم** — وم200 عاملهما سواءً
      // فتراجعَ إلى المشاركة في الحالتين.
      expect(live.contains('var printerFailed = false;'), isTrue,
          reason: 'بلا رايةٍ تفصل الاستثناءَ عن الرفض، يعود الإلغاءُ '
              'يُفسَّر فشلاً فتُفتح مشاركةُ ملفِّ مريضٍ بلا طلب');
      expect(live.contains('printerFailed = true;'), isTrue,
          reason: 'الرايةُ تُرفع في `catch` وحدَه — لا في المسار العاديّ');
    });

    test('🔴 والرايةُ تُرفع داخل `catch` فقط', () {
      final live = liveCode(f);
      final i = live.indexOf('var printerFailed');
      final body = live.substring(i, i + 600);
      final iCatch = body.indexOf('} catch (_) {');
      final iSet = body.indexOf('printerFailed = true;');
      expect(iCatch >= 0 && iSet > iCatch, isTrue,
          reason: 'رفعُها خارج `catch` يُعيد العطلَ حرفياً: كلُّ إغلاقٍ '
              'للمعاينة يصير «فشلَ الطابعة» فتُفتح المشاركة');
    });

    test('🔴 والإلغاءُ يخرج **قبل** المشاركة والحفظ', () {
      final live = liveCode(f);
      final iRet = live.indexOf('if (!printerFailed) {');
      final iShare = live.indexOf('Printing.sharePdf');
      final iSave = live.indexOf("Directory(p.join(dbDir, 'exports'))");
      expect(iRet >= 0, isTrue);
      expect(iRet, lessThan(iShare),
          reason: 'خروجٌ بعد المشاركة لا يمنعها — ترتيبُ السطور هو الإصلاح');
      expect(iRet, lessThan(iSave),
          reason: 'ولا يُكتب ملفُّ مريضٍ على القرص لمن ألغى الطباعة');
    });

    test('وتعذُّرُ الطابعة يبقى له تراجعُه (لم نكسر م200)', () {
      final live = liveCode(f);
      expect(live.contains('final shared = await Printing.sharePdf'), isTrue);
      expect(live.contains("if (shared) return 'فُتحت المشاركة'"), isTrue,
          reason: 'من لا طابعةَ لديه يجب أن يبقى قادراً على إخراج الورقة — '
              'الإصلاحُ يميّز النيّة، لا يحذف المخرج');
      expect(live.contains("return 'حُفظ في \${f.path}'"), isTrue);
    });

    test('🔴 والصمتُ صامتٌ فعلاً: رسالةٌ فارغةٌ لا تُظهر شيئاً', () {
      // الدالّةُ تُرجع `''` عند الإلغاء. ولو أظهر التوستُ الفراغَ لظهرت
      // للمستخدم فقاعةٌ خاليةٌ بعد كلِّ إغلاقِ معاينة — عطلٌ بديلٌ لا حلّ.
      // والحارسُ في `showAppToast` لا في مواضع النداء العشرين.
      final toast = liveCode('lib/core/widgets/app_toast.dart');
      expect(toast.contains('if (message.trim().isEmpty) return;'), isTrue,
          reason: 'بلا هذا الحارس تظهر فقاعةٌ فارغةٌ عند كلِّ إلغاء');
      final t = liveCode('lib/features/print/print_service.dart');
      final i = t.indexOf('if (!printerFailed) {');
      expect(t.substring(i, i + 120).contains("return '';"), isTrue,
          reason: 'أيُّ نصٍّ هنا يعني رسالةً لمن لم يفعل شيئاً خاطئاً');
    });
  });

  group('م276/ب — 🔴 «الحمل» لا تُعرض ولا تبقى محفوظةً لذكر', () {
    test('الذكرُ لا يرى الخيار', () {
      final shown = conditionsForGender('ذكر');
      expect(shown.contains('حمل'), isFalse,
          reason: 'بلاغُ المالك حرفياً: عند اختيار ذكر يجب أن يختفي الحمل');
      // ولا يسقط معه غيرُه: الفارقُ **عنصرٌ واحدٌ بالضبط**.
      expect(shown.length, medConditions.length - 1,
          reason: 'إخفاءٌ زائدٌ يحجب عن الطبيب حالاتٍ يحتاجها');
      for (final c in medConditions) {
        if (c != 'حمل') expect(shown.contains(c), isTrue, reason: 'سقط: $c');
      }
    });

    test('والأنثى ترى الكلّ — ومن لم يُحدَّد جنسُه أيضاً', () {
      expect(conditionsForGender('أنثى'), medConditions);
      expect(conditionsForGender(''), medConditions,
          reason: 'قبل أن نعرف لمن هو الملف، لا نُخفي خياراً — الإخفاءُ '
              'بلا معرفةٍ يمنع تسجيلَ حالةٍ قائمة');
    });

    test('🔴 ولا تبقى محفوظةً خفيةً بعد التبديل', () {
      // 🔴 هذا هو الشقُّ الخطر: من حدّد «حمل» ثم بدّل الجنسَ إلى ذكر
      // كانت تختفي من الشاشة **وتبقى في البيانات** — فتُطبع في الورقة
      // ويقرأها الطبيبُ في المطبوع ولا يجدها في الحوار.
      final after = pruneConditionsFor('ذكر', {'حمل', 'السكري'});
      expect(after, {'السكري'},
          reason: 'حالةٌ محفوظةٌ لا تُرى = ملفٌّ يقول غيرَ ما يعرضه');
      expect(pruneConditionsFor('أنثى', {'حمل', 'السكري'}),
          {'حمل', 'السكري'});
      expect(pruneConditionsFor('', {'حمل'}), {'حمل'},
          reason: 'لا نمسح بياناتِ مريضٍ لم يُحدَّد جنسُه بعد');
    });

    test('🔴 والتنقيةُ موصولةٌ بزرِّ الجنس لا معرَّفةٌ وحدَها', () {
      // شاهدٌ سالب: حذفُ النداء من `onTap` يُبقي الدالّةَ سليمةً
      // والاختبارَ أعلاه أخضرَ — والعطلُ عائد. فالفحصُ على **الوصل**.
      final live = liveCode('lib/features/records/medical_info_dialog.dart');
      final i = live.indexOf("onTap: () => setState(() {");
      expect(i >= 0, isTrue, reason: 'زرُّ الجنس تغيّر شكلُه');
      final body = live.substring(i, i + 260);
      expect(body.contains('pruneConditionsFor(gender, conditions)'), isTrue,
          reason: 'الدالّةُ معرَّفةٌ ولا تُنادى ⇒ الحالةُ تبقى محفوظةً خفية');
      // م345 — القائمةُ صارت من الإعدادات (وسيطٌ ثانٍ)، والمقصدُ باقٍ:
      // الرقائقُ تُبنى عبر المرشِّح بالجنس لا من ثابتٍ مباشرةً.
      final chips = live.indexOf('for (final c in conditionsForGender(');
      expect(chips >= 0, isTrue,
          reason: 'قائمةُ الرقائق ما زالت تُبنى من الثابت بلا نظرٍ للجنس');
      expect(live.substring(chips, chips + 120).contains('gender'), isTrue,
          reason: 'المرشِّحُ يُنادى بلا الجنس ⇒ لا نظرَ للجنس');
    });

    test('والقائمةُ المخفيةُ مُعلَنةٌ صراحةً — لا نصٌّ مبثوث', () {
      expect(kFemaleOnlyConditions, contains('حمل'));
      expect(kFemaleOnlyConditions.every(medConditions.contains), isTrue,
          reason: 'إخفاءُ اسمٍ غيرِ موجودٍ في القائمة خطأٌ صامت');
    });
  });

  group('م276/ج — 🔴 الملاحظاتُ الطبيةُ لا تُطبع', () {
    const med = {
      'gender': 'ذكر',
      'age': '40',
      'conditions': ['السكري'],
      'diagnosis': 'التهاب لبّ',
      'notes': 'المريض قلق — يُفضّل تخديرٌ إضافيّ',
    };

    test('🔴 لا سطرَ «ملاحظات» ولا نصُّها في المطبوع', () {
      final rows = medicalPrintRows(med);
      expect(rows.map((r) => r.$1), isNot(contains('ملاحظات')),
          reason: 'قرارُ المالك: «الملاحظات الطبية لا تطبعها»');
      expect(rows.any((r) => r.$2.contains('قلق')), isFalse,
          reason: 'نصُّ الملاحظة نفسُه تسرّب إلى الورقة تحت تسميةٍ أخرى');
    });

    test('والتشخيصُ والحالاتُ تبقى — لم نُفرغ القسم', () {
      final rows = medicalPrintRows(med);
      expect(rows, hasLength(2));
      expect(rows[0], ('الأمراض العامة', 'السكري'));
      expect(rows[1], ('التشخيص', 'التهاب لبّ'),
          reason: 'التشخيصُ معلومةٌ سريريةٌ مقصودةٌ للمشاركة — حذفُه '
              'إفراطٌ يُفقد الورقةَ قيمتَها');
    });

    test('وملفٌّ بلا شيءٍ سوى ملاحظةٍ ⇒ لا قسمَ طبيَّ أصلاً', () {
      // 🔴 لو بقيت الملاحظةُ تُحسب في «هل يوجد قسمٌ طبي؟» لظهر جدولٌ
      // فارغٌ في الورقة: إطارٌ بلا صفوف.
      expect(medicalPrintRows({'notes': 'سرّ'}), isEmpty);
      expect(medicalPrintRows(null), isEmpty);
      expect(medicalPrintRows(const {}), isEmpty);
    });

    test('🔴 والمطبوعُ يستهلك هذه الدالّةَ لا نسخةً ثانيةً منها', () {
      // شاهدٌ سالب: دالّةٌ نقيّةٌ سليمةٌ لا تنفع إن بقي الجدولُ يُبنى
      // بسطورٍ محليّةٍ فيها `medNotes`.
      final live = liveCode('lib/features/print/reports.dart');
      expect(live.contains('medNotes'), isFalse,
          reason: 'بقيت نسخةٌ محليةٌ تقرأ الملاحظات ⇒ العطلُ حيّ');
      expect(live.contains('_pfFormTable2(medRows)'), isTrue,
          reason: 'الجدولُ يجب أن يُبنى من مصدرِ الحقيقة الوحيد');
      expect(live.contains("('ملاحظات', "), isFalse,
          reason: 'عاد سطرُ الملاحظات إلى مطبوعٍ ما');
    });
  });
}
