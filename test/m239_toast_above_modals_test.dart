/// اختبارات م239 — الإشعارُ يظهر **فوقَ** النوافذ لا خلفَها.
///
/// البلاغ (المالك 2026-08-28): «الإشعارات بكل التطبيق… بزيارة جديدة عم
/// يطلع خلف النافذة… بكل التطبيق الإشعارات خلف النوافذ شو السبب؟».
///
/// السبب: الـ`SnackBar` يرسمه الـ`Scaffold` الذي يخدمه أقربُ
/// `ScaffoldMessenger` — وهو **تحتَ** المسار المشروط (ورقةٌ سفلية/حوار) في
/// مكدّس الملّاح. والحلُّ طبقةٌ في الـOverlay الجذريّ.
///
/// **كيف نُثبت الفوقيّةَ إثباتاً لا يُخدَع**: الوجودُ في شجرة الودجات لا
/// يُثبت شيئاً — فالودجةُ الخلفيةُ موجودةٌ أيضاً. فنُثبتها بـ**لمسةٍ تصل**:
/// نعرض إشعاراً بزرِّ إجراءٍ من داخل النافذة، ثم نلمس الزرَّ فوقَ مساحةٍ
/// تحتلُّها النافذةُ نفسُها. إن كان الإشعارُ خلفَها فاللمسةُ تصيب النافذةَ
/// ولا يعمل النداءُ الراجع — وهو ما كان يحدث قبل م239.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/core/widgets/app_toast.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  tearDown(hideAppToast);

  /// نافذةٌ طويلةٌ تحتلُّ أسفلَ الشاشة — حيث يُرسم الإشعارُ بالضبط.
  Widget tallPanel(String label) => SizedBox(
        height: 600,
        width: double.infinity,
        child: ColoredBox(
          color: const Color(0xFFFFFFFF),
          child: Center(child: Text(label)),
        ),
      );

  Future<void> pumpHost(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(
            body: Builder(
              builder: (ctx) => Center(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    TextButton(
                      onPressed: () => showModalBottomSheet<void>(
                        context: ctx,
                        builder: (_) => tallPanel('ورقةٌ سفلية'),
                      ),
                      child: const Text('افتح الورقة'),
                    ),
                    TextButton(
                      onPressed: () => showDialog<void>(
                        context: ctx,
                        builder: (_) => Dialog(child: tallPanel('حوار')),
                      ),
                      child: const Text('افتح الحوار'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// يعرض إشعاراً بزرٍّ من **داخل** النافذة المفتوحة، ثم يلمس الزرَّ.
  /// يعيد true إن وصلت اللمسةُ فعلاً.
  Future<bool> tapReachesAction(WidgetTester tester, String inside) async {
    var tapped = false;
    final ctx = tester.element(find.text(inside));
    showAppToast(
      ctx,
      'رقم الهاتف صيغته غير صحيحة',
      duration: const Duration(seconds: 30),
      actionLabel: 'تراجع',
      onAction: () => tapped = true,
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('app-toast')), findsOneWidget);
    await tester.tap(find.byKey(const Key('app-toast-action')));
    await tester.pumpAndSettle();
    return tapped;
  }

  testWidgets('م239: الإشعارُ فوقَ ورقةٍ سفليةٍ — اللمسةُ تصل', (tester) async {
    await pumpHost(tester);
    await tester.tap(find.text('افتح الورقة'));
    await tester.pumpAndSettle();
    expect(find.text('ورقةٌ سفلية'), findsOneWidget);

    expect(
      await tapReachesAction(tester, 'ورقةٌ سفلية'),
      isTrue,
      reason: 'خلفَ الورقةِ لا تصل اللمسةُ — وهذا كان العَرَض',
    );
  });

  testWidgets('م239: الإشعارُ فوقَ حوارٍ — اللمسةُ تصل', (tester) async {
    await pumpHost(tester);
    await tester.tap(find.text('افتح الحوار'));
    await tester.pumpAndSettle();
    expect(find.text('حوار'), findsOneWidget);

    expect(await tapReachesAction(tester, 'حوار'), isTrue);
  });

  testWidgets('م239: الإشعارُ يبقى معروضاً بعد إغلاق النافذة', (tester) async {
    await pumpHost(tester);
    await tester.tap(find.text('افتح الورقة'));
    await tester.pumpAndSettle();
    showAppToast(tester.element(find.text('ورقةٌ سفلية')), 'حُفظ',
        duration: const Duration(seconds: 30));
    await tester.pumpAndSettle();
    Navigator.of(tester.element(find.text('افتح الورقة'))).pop();
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('app-toast')),
      findsOneWidget,
      reason: 'الطبقةُ في الـOverlay الجذريِّ لا في مسارِ النافذة',
    );
    hideAppToast();
    await tester.pumpAndSettle();
  });

  testWidgets('م239: الطلبُ الجديد يُزيح القديم — طبقةٌ واحدةٌ دائماً',
      (tester) async {
    await pumpHost(tester);
    final ctx = tester.element(find.text('افتح الورقة'));
    showAppToast(ctx, 'الأول', duration: const Duration(seconds: 30));
    await tester.pumpAndSettle();
    showAppToast(ctx, 'الثاني', duration: const Duration(seconds: 30));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('app-toast')), findsOneWidget);
    expect(find.text('الأول'), findsNothing);
    expect(find.text('الثاني'), findsOneWidget);
    hideAppToast();
    await tester.pumpAndSettle();
  });

  testWidgets('م239: يختفي بانقضاء مدته', (tester) async {
    await pumpHost(tester);
    showAppToast(tester.element(find.text('افتح الورقة')), 'مؤقّت',
        duration: const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('app-toast')), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('app-toast')), findsNothing);
  });

  testWidgets('م239: بلا زرٍّ لا يحجب اللمسَ عمّا تحتَه', (tester) async {
    await pumpHost(tester);
    showAppToast(tester.element(find.text('افتح الورقة')), 'مجرّدُ خبر',
        duration: const Duration(seconds: 30));
    await tester.pumpAndSettle();
    // الزرُّ غائبٌ، والطبقةُ شفّافةٌ للمس — فالنافذةُ تُفتح رغم وجودها.
    expect(find.byKey(const Key('app-toast-action')), findsNothing);
    await tester.tap(find.text('افتح الورقة'));
    await tester.pumpAndSettle();
    expect(find.text('ورقةٌ سفلية'), findsOneWidget);
    hideAppToast();
    await tester.pumpAndSettle();
  });

  testWidgets('م239: المِقبضُ المحتجَزُ يعمل بعد زوال السياق', (tester) async {
    await pumpHost(tester);
    await tester.tap(find.text('افتح الورقة'));
    await tester.pumpAndSettle();
    // احتجزه من داخل النافذة، ثم أغلقها، ثم اعرض — نمطُ ما بعد await.
    final handle = captureAppToast(tester.element(find.text('ورقةٌ سفلية')));
    Navigator.of(tester.element(find.text('افتح الورقة'))).pop();
    await tester.pumpAndSettle();
    handle.show('انتهى الرفع', duration: const Duration(seconds: 30));
    await tester.pumpAndSettle();
    expect(find.text('انتهى الرفع'), findsOneWidget);
    handle.hide();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('app-toast')), findsNothing);
  });

  testWidgets('م239: رسالةٌ فارغةٌ لا تعرض شيئاً', (tester) async {
    await pumpHost(tester);
    showAppToast(tester.element(find.text('افتح الورقة')), '');
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('app-toast')), findsNothing);
  });

  // ── حارسٌ معماريّ ────────────────────────────────────────────────────
  //
  // العَرَضُ الذي أبلغ عنه المالكُ كان في **كلِّ التطبيق** لأن كلَّ شاشةٍ
  // نادت `ScaffoldMessenger` بنفسها — 73 موضعاً في 40 ملفاً. فإصلاحُ
  // الطبقة وحدَها لا يكفي: أيُّ موضعٍ جديدٍ يعود للنمط القديم يُرجع
  // العَرَضَ في شاشته وحدَها، ويصعب اكتشافه لأن التنبيهَ **يظهر في
  // الشجرة** ولا يُسقط شيئاً — فقط لا يُرى.
  //
  // وقد ثبت بشاهدٍ سالبٍ مستقلٍّ أن النمطَ القديم يفشل توكيدَ «اللمسةُ
  // تصل» أعلاه: الزرُّ موجودٌ في الشجرة واللمسةُ لا تصل إليه.
  test('م239: صفرُ نداءاتٍ للنمط القديم في lib — لا عودةَ للعَرَض', () {
    final offenders = <String>[];
    final rx = RegExp(r'ScaffoldMessenger|showSnackBar|SnackBarAction');
    for (final f in Directory('lib').listSync(recursive: true)) {
      if (f is! File || !f.path.endsWith('.dart')) continue;
      // الطبقةُ نفسُها تشرح العلّةَ في تعليقاتها — وهي المستثناةُ الوحيدة.
      final rel = f.path.replaceAll('\\', '/');
      if (rel.endsWith('core/widgets/app_toast.dart')) continue;
      final lines = f.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        if (rx.hasMatch(lines[i])) {
          offenders.add('$rel:${i + 1}');
        }
      }
    }
    expect(
      offenders,
      isEmpty,
      reason: 'استعمل showAppToast/captureAppToast — الإشعارُ يجب أن يُرسم '
          'في الـOverlay لا في Scaffold يقع تحتَ النوافذ.\nالمواضع: '
          '${offenders.join(', ')}',
    );
  });
}
