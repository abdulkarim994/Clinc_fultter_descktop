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
    expect(helper.contains('showAppToast'), isTrue,
        reason: 'المساعد يجب أن يعرض عبر الإشعار الداكن (showAppToast)');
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
