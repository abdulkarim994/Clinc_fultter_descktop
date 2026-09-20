/// م444/ب — النص المقصوص يُكشف بإشعار داكن في المالية كلها وإضافي.
///
/// بلاغ المالك (20-09): «نفس الموضوع في كامل المالية (الخزينة + الأرباح +
/// كشف الحساب + الديون) + تبويب الإضافي — أي اسم غير مكتمل ضغطة بسيطة
/// يظهر كاملاً بنفس الأسلوب». فالضغط على أي نصٍّ مقصوص (ellipsis) يُظهر
/// النص الكامل عبر showAppToast — توأم م444 في دفتر اليوم.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('م444/ب — المساعد المشترك موجود ويطبَّق على شاشات المالية وإضافي', () {
    // المساعد المشترك موجود.
    final helper =
        File('lib/core/widgets/full_text_toast.dart').readAsStringSync();
    // م444/ج — الإشعار يلاصق العنصر (showInlineToast الموضعي) لا أسفل
    // الشاشة (showAppToast الثابت) — بلاغ المالك بعد 2357.
    expect(helper.contains('showInlineToast'), isTrue,
        reason: '🔴 م444/ج — المساعد يجب أن يلاصق العنصر (showInlineToast)');
    // المرساة بموضع العنصر: Positioned بـ top/right محسوبَين منها — فإسقاطهما
    // يعيد الإشعار لموضع ثابت (بلاغ المالك). نقيسهما لا وجود Positioned وحده.
    expect(helper.contains('Positioned(\n          top: top,'), isTrue,
        reason: '🔴 م444/ج — الإشعار يجب أن يُوضَع بمرساة العنصر (top/right)');
    expect(helper.contains('localToGlobal'), isTrue,
        reason: '🔴 م444/ج — المرساة تُقرأ من موضع العنصر نفسه');
    expect(helper.contains('showAppToast('), isFalse,
        reason: '🔴 م444/ج — showAppToast عاد: الإشعار أسفل الشاشة مرفوض');
    expect(helper.contains('withFullTextOnTap'), isTrue);
    // المساعد يلفّ المقصوصَ القائم ولا يبني نصاً بنفسه: جسم الامتداد (بعد
    // الرأس التوثيقي) بلا Text( — يضيف GestureDetector فوق الودجة فقط.
    final body = helper.substring(helper.indexOf('extension FullTextOnTap'));
    expect(body.contains('Text('), isFalse,
        reason: 'المساعد لا يبني نصاً — يلفّ الودجة القائمة');

    // ويطبَّق على كل الشاشات المطلوبة (بلاغ المالك حرفياً):
    for (final f in [
      'lib/features/finance/treasury_tables.dart', // الخزينة
      'lib/features/finance/profits_tables.dart', // الأرباح
      'lib/features/finance/statement_section.dart', // كشف الحساب
      'lib/features/finance/debts_section.dart', // الديون
      'lib/features/finance/analyses_registry.dart', // سجل التحاليل
      'lib/features/additional/additional_tab.dart', // تبويب إضافي
    ]) {
      final src = File(f).readAsStringSync();
      expect(src.contains('full_text_toast.dart'), isTrue,
          reason: '🔴 $f لا يستورد المساعد');
      expect(src.contains('.withFullTextOnTap('), isTrue,
          reason: '🔴 $f بلا كشف نص مقصوص بالضغط');
    }
    // والخزينة تحديداً: الاسم المقصوص في الجدول الرئيسي يلفّ بالكشف —
    // الاستيراد وحده لا يكفي (وقع فعلاً: حُذف الاستعمال وبقي الملف أخضر).
    // نقرأ خلية الاسم بالجدول الرئيسي (التي تحمل maxLines+ellipsis) لا
    // أي ذكرٍ للاسم في الملف.
    final treasury =
        File('lib/features/finance/treasury_tables.dart').readAsStringSync();
    // نمط خلية الاسم في الجدول الرئيسي: ellipsis ثم .withFullTextOnTap بعده.
    final mainNameIdx = treasury.indexOf(
        "r['title'] ?? ''}',\n                        maxLines: 1,");
    expect(mainNameIdx, greaterThan(0),
        reason: 'خلية اسم الجدول الرئيسي غير موجودة');
    final mainNameBlock =
        treasury.substring(mainNameIdx, mainNameIdx + 700);
    expect(mainNameBlock.contains('.withFullTextOnTap('), isTrue,
        reason: '🔴 اسم صف الخزينة بلا كشف بالضغط — الإشعار لا يعمل عليه');
  });
}
