/// م349 — 🔴 **الإشعاراتُ فوق كلِّ شيء — لا خلف الورقة المنبثقة**
///
/// بلاغُ المالك: «الإشعارات عم تطلع ورا الشاشة المنبثقة من الأسفل أو خلف أي
/// تبويب — لازم تظهر فوق كل الشاشات والتبويبات، جميع الإشعارات».
///
/// الجذر: SnackBar يُرسم داخل Scaffold الشاشة الخلفية، والورقةُ طريقٌ فوقه.
///
/// الشاهدُ هنا **نقرةٌ**: بطاقةُ الإشعار تُنقَر وتُغلَق بينما الورقةُ مفتوحة.
/// لو كانت البطاقةُ خلف حاجز الورقة لالتهم الحاجزُ النقرةَ (وأغلق الورقة)
/// ولَبقيت البطاقةُ — فالنقرةُ تُثبت الطبقةَ لا الرسمُ وحدَه.
library;

import 'dart:io';

import 'package:control_panel/toast.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _app(Widget home) => MaterialApp(
  builder: (context, child) => Directionality(
    textDirection: TextDirection.rtl,
    child: child ?? const SizedBox.shrink(),
  ),
  home: home,
);

/// شاشةٌ بزرٍّ يفتح ورقةً منبثقة، وداخلَ الورقة زرٌّ يُطلق إشعاراً.
class _Host extends StatelessWidget {
  const _Host();
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: FilledButton(
          key: const Key('open-sheet'),
          onPressed: () => showModalBottomSheet<void>(
            context: context,
            isScrollControlled: true,
            builder: (sheetCtx) => SizedBox(
              key: const Key('sheet-body'),
              height: 600,
              child: Center(
                child: FilledButton(
                  key: const Key('fire'),
                  onPressed: () => showToast(sheetCtx, 'حُفظت الحدود.'),
                  child: const Text('أطلق إشعاراً'),
                ),
              ),
            ),
          ),
          child: const Text('افتح الورقة'),
        ),
      ),
    );
  }
}

void main() {
  tearDown(dismissAllToasts);

  testWidgets('🔴 الإشعارُ يظهر فوق الورقة المنبثقة ويُنقَر وهي مفتوحة', (
    t,
  ) async {
    await t.pumpWidget(_app(const _Host()));
    await t.tap(find.byKey(const Key('open-sheet')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('sheet-body')), findsOneWidget);

    await t.tap(find.byKey(const Key('fire')));
    await t.pump();
    expect(
      find.byKey(kToastKey),
      findsOneWidget,
      reason: '🔴 لا إشعارَ على الطبقة الجذرية',
    );
    expect(find.text('حُفظت الحدود.'), findsOneWidget);

    // النقرةُ تصل البطاقةَ — لا حاجزَ الورقة.
    await t.tapAt(t.getCenter(find.byKey(kToastKey)));
    await t.pump();
    expect(
      find.byKey(kToastKey),
      findsNothing,
      reason: '🔴 النقرةُ لم تصل البطاقة — فهي خلف الحاجز',
    );
    expect(
      find.byKey(const Key('sheet-body')),
      findsOneWidget,
      reason: 'الورقةُ بقيت مفتوحةً: الحاجزُ لم يلتهم النقرة',
    );
  });

  testWidgets('يزول وحدَه بعد مدّته، ولا يُغلق الورقة', (t) async {
    await t.pumpWidget(_app(const _Host()));
    await t.tap(find.byKey(const Key('open-sheet')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('fire')));
    await t.pump();
    expect(find.byKey(kToastKey), findsOneWidget);
    await t.pump(const Duration(milliseconds: 2300));
    await t.pump();
    expect(find.byKey(kToastKey), findsNothing);
    expect(find.byKey(const Key('sheet-body')), findsOneWidget);
  });

  testWidgets('إشعاراتٌ متعاقبةٌ تتراكم بلا تداخل، والخطأُ أحمر', (t) async {
    await t.pumpWidget(
      _app(
        Builder(
          builder: (ctx) => Scaffold(
            body: Center(
              child: FilledButton(
                key: const Key('two'),
                onPressed: () {
                  showToast(ctx, 'الأولى');
                  showToast(ctx, 'الثانية', error: true);
                },
                child: const Text('اثنان'),
              ),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.byKey(const Key('two')));
    await t.pump();
    expect(find.byKey(kToastKey), findsNWidgets(2));
    final a = t.getRect(
      find.ancestor(of: find.text('الأولى'), matching: find.byKey(kToastKey)),
    );
    final b = t.getRect(
      find.ancestor(of: find.text('الثانية'), matching: find.byKey(kToastKey)),
    );
    expect(a.overlaps(b), isFalse, reason: 'تتراكم عمودياً لا فوق بعضها');
    final errCard = t.widget<Material>(
      find
          .descendant(
            of: find.ancestor(
              of: find.text('الثانية'),
              matching: find.byKey(kToastKey),
            ),
            matching: find.byType(Material),
          )
          .first,
    );
    expect(errCard.color, const Color(0xFFDC2626));
  });

  test('حارسُ مصدر: لا SnackBar في أيِّ شاشةٍ بعد الآن', () {
    final files = Directory(
      'lib',
    ).listSync().whereType<File>().where((f) => f.path.endsWith('.dart'));
    for (final f in files) {
      // الكودُ الحيُّ فقط — لا التعليقاتُ (رأسُ toast.dart يروي الجذرَ القديم).
      final live = f
          .readAsLinesSync()
          .where((l) => !l.trimLeft().startsWith('//'))
          .join('\n');
      expect(
        live.contains('showSnackBar'),
        isFalse,
        reason: '${f.path} ما زال يستعمل SnackBar — يختفي خلف الأوراق',
      );
    }
  });
}
