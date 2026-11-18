/// م444/ب — النص المقصوص يُكشف بإشعار داكن في المالية كلها وإضافي.
///
/// بلاغ المالك (20-09): «نفس الموضوع في كامل المالية (الخزينة + الأرباح +
/// كشف الحساب + الديون) + تبويب الإضافي — أي اسم غير مكتمل ضغطة بسيطة
/// يظهر كاملاً بنفس الأسلوب». فالضغط على أي نصٍّ مقصوص (ellipsis) يُظهر
/// النص الكامل عبر showAppToast — توأم م444 في دفتر اليوم.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/core/widgets/full_text_toast.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('م444/ب — المساعد المشترك موجود ويطبَّق على شاشات المالية وإضافي', () {
    // المساعد المشترك موجود.
    final helper =
        File('lib/core/widgets/full_text_toast.dart').readAsStringSync().replaceAll('\r\n', '\n');
    // م444/ج — الإشعار يلاصق النص عبر CompositedTransformTarget/Follower
    // (وليس localToGlobal من سياق جدول خارجي — كان يترسّى بعيداً كما في
    // لقطة المالك). LayerLink يجعله يتبع النص نفسه أثناء التمرير.
    expect(helper.contains('InlineTextToast'), isTrue,
        reason: '🔴 م444/ج — النص يحتاج ودجة مرساة خاصة');
    expect(helper.contains('CompositedTransformTarget'), isTrue,
        reason: '🔴 م444/ج — المرساة يجب أن تكون النص نفسه');
    expect(helper.contains('CompositedTransformFollower'), isTrue,
        reason: '🔴 م444/ج — الإشعار يجب أن يتبع النص نفسه');
    expect(helper.contains('targetAnchor: Alignment.bottomRight'), isTrue,
        reason: '🔴 م444/ج — الإشعار يبدأ أسفل الاسم في RTL');
    expect(helper.contains('offset: const Offset(0, 6)'), isTrue,
        reason: '🔴 م444/ج — الفاصل أسفل الاسم 6px فقط');
    expect(helper.contains('showAppToast('), isFalse,
        reason: '🔴 م444/ج — showAppToast عاد: الإشعار أسفل الشاشة مرفوض');
    // localToGlobal قد يرد في التعليق التاريخي فقط؛ جسم الامتداد نفسه لا
    // يحسب إحداثيات شاشة، بل يبني InlineTextToast المرتبط بـLayerLink.
    final extensionBody = helper.substring(helper.indexOf('extension FullTextOnTap'));
    expect(extensionBody.contains('localToGlobal'), isFalse,
        reason: '🔴 م444/ج — حساب الشاشة القديم عاد إلى امتداد النص');
    expect(helper.contains('withFullTextOnTap'), isTrue);
    // المساعد يلفّ المقصوصَ القائم ولا يبني نصاً بنفسه: جسم الامتداد (بعد
    // الرأس التوثيقي) بلا Text( — يضيف GestureDetector فوق الودجة فقط.
    final body = helper.substring(helper.indexOf('extension FullTextOnTap'));
    expect(body.contains('Text('), isFalse,
        reason: 'المساعد لا يبني نصاً — يلفّ الودجة القائمة');

    // م444/هـ — النطاق المصحح بقرار المالك: المالية + **جدول المختبر**
    // فقط. بطاقتا «إضافي» وجملهُما تنقلان للشاشات بالنقرة ولا تعرضان
    // إشعاراً أبداً.
    for (final f in [
      'lib/features/finance/treasury_tables.dart', // الخزينة
      'lib/features/finance/profits_tables.dart', // الأرباح
      'lib/features/finance/statement_section.dart', // كشف الحساب
      'lib/features/finance/debts_section.dart', // الديون
      'lib/features/finance/analyses_registry.dart', // سجل التحاليل
      'lib/features/labs/labs_tab.dart', // جدول المختبر: مريض/عيادة/تركيب
    ]) {
      final src = File(f).readAsStringSync().replaceAll('\r\n', '\n');
      expect(src.contains('full_text_toast.dart'), isTrue,
          reason: '🔴 $f لا يستورد المساعد');
      expect(src.contains('.withFullTextOnTap('), isTrue,
          reason: '🔴 $f بلا كشف نص مقصوص بالضغط');
    }
    final additional =
        File('lib/features/additional/additional_tab.dart').readAsStringSync().replaceAll('\r\n', '\n');
    expect(additional.contains('full_text_toast.dart'), isFalse,
        reason: '🔴 م444/هـ — تبويب إضافي لا يجب أن يعرض إشعاراً');
    expect(additional.contains('.withFullTextOnTap('), isFalse,
        reason: '🔴 م444/هـ — عنوان/وصف إضافي لا يكشفان بإشعار');
    // جدول المختبر تحديداً: الاسم والعيادة ونوع التركيب (الحقول داخل الصف)
    // وحدها تكشف النص الكامل؛ اسم المختبر في بطاقة التنقل لا يُلفّ.
    final labs = File('lib/features/labs/labs_tab.dart').readAsStringSync().replaceAll('\r\n', '\n');
    final labRow = labs.substring(labs.indexOf('for (final r in rows)'));
    expect(labRow.contains('.withFullTextOnTap(context, r.name)'), isTrue);
    expect(labRow.contains('.withFullTextOnTap(context, r.clinic)'), isTrue);
    expect(labRow.contains('.withFullTextOnTap(context, r.prosType)'), isTrue);
    // والخزينة تحديداً: الاسم المقصوص في الجدول الرئيسي يلفّ بالكشف —
    // الاستيراد وحده لا يكفي (وقع فعلاً: حُذف الاستعمال وبقي الملف أخضر).
    // نقرأ خلية الاسم بالجدول الرئيسي (التي تحمل maxLines+ellipsis) لا
    // أي ذكرٍ للاسم في الملف.
    final treasury =
        File('lib/features/finance/treasury_tables.dart').readAsStringSync().replaceAll('\r\n', '\n');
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

  testWidgets('م444/ج — الإشعار يلاصق الاسم من أسفله (لا أسفل الشاشة)',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.only(top: 80, right: 40),
            child: Align(
              alignment: Alignment.topRight,
              child: Builder(
                builder: (context) => Text(
                  'ادريس سل…',
                  key: const Key('truncated-name'),
                ).withFullTextOnTap(context, 'ادريس سلطان محمد'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('truncated-name')));
    await tester.pump();
    final anchor = tester.getRect(find.byKey(const Key('truncated-name')));
    final toast = tester.getRect(find.byKey(const Key('inline-toast')));
    expect(toast.top, closeTo(anchor.bottom + 6, 2),
        reason: '🔴 م444/ج — الإشعار ليس أسفل الاسم مباشرةً');
    expect(toast.top, lessThan(200),
        reason: '🔴 م444/ج — الإشعار هبط إلى أسفل الشاشة');
  });
}
