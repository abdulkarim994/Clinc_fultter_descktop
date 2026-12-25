import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:dental_clinic_flutter/core/widgets/desktop_choice_picker.dart';

void main() {
  testWidgets(
    'Arabic search, keyboard selection, empty results and pagination',
    (t) async {
      t.view.physicalSize = const Size(1100, 650);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      String? picked;
      await t.pumpWidget(
        MaterialApp(
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: Scaffold(
              body: Builder(
                builder: (ctx) => TextButton(
                  onPressed: () async {
                    picked = await showDesktopChoicePicker<String>(
                      ctx,
                      bounds: const Rect.fromLTWH(170, 150, 380, 315),
                      title: 'العيادة',
                      options: [
                        'إبراهيم',
                        ...List.generate(
                          100,
                          (i) => 'عيادة رقم ' + (i + 1).toString(),
                        ),
                      ],
                      label: (s) => s,
                    );
                  },
                  child: const Text('افتح'),
                ),
              ),
            ),
          ),
        ),
      );
      await t.tap(find.text('افتح'));
      await t.pumpAndSettle();
      void insidePanel() {
        final rect = t.getRect(find.byKey(const Key('desktop-choice-popup')));
        expect(rect.left, greaterThanOrEqualTo(170));
        expect(rect.right, lessThanOrEqualTo(550));
        expect(rect.top, greaterThanOrEqualTo(150));
        expect(rect.bottom, lessThanOrEqualTo(465));
      }
      insidePanel();
      await t.tap(find.byKey(const Key('choice-next')));
      await t.pumpAndSettle();
      insidePanel();
      expect(find.text('إبراهيم'), findsNothing);
      await t.enterText(find.byKey(const Key('choice-search')), 'غير موجود');
      await t.pumpAndSettle();
      expect(find.text('لا توجد نتائج'), findsOneWidget);
      await t.enterText(find.byKey(const Key('choice-search')), 'ابراهيم');
      await t.pumpAndSettle();
      expect(find.text('إبراهيم'), findsOneWidget);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(picked, 'إبراهيم');
      await t.tap(find.text('افتح'));
      await t.pumpAndSettle();
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(picked, isNull);
      expect(t.takeException(), isNull);
    },
  );  testWidgets('Reopens at selected page; Enter respects focused page button', (t) async {
    t.view.physicalSize=const Size(1100,650);t.view.devicePixelRatio=1;addTearDown(t.view.reset);
    String? picked='عيادة 90';
    await t.pumpWidget(MaterialApp(home:Scaffold(body:Builder(builder:(ctx)=>TextButton(child:const Text('open'),onPressed:()async{
      picked=await showDesktopChoicePicker<String>(ctx,title:'العيادة',options:List.generate(100,(i)=>'عيادة '+i.toString()),label:(s)=>s,selectedValue:picked);
    })))));
    await t.tap(find.text('open'));await t.pumpAndSettle();expect(find.text('عيادة 90'),findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);await t.pumpAndSettle();expect(picked,'عيادة 90');
    await t.tap(find.text('open'));await t.pumpAndSettle();
    final button=t.element(find.byKey(const Key('choice-prev')));Focus.of(button).requestFocus();await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.enter);await t.pumpAndSettle();expect(find.byKey(const Key('choice-search')),findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);await t.pumpAndSettle();expect(picked,isNull);
  });

}
