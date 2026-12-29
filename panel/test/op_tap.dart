/// مساعدٌ مشترك لنقر بنود ورقة المستخدم في اللوحة.
///
///  القائمة تطول مع كل ميلستون (العيادات النشطة · المساحة الإضافية · حالة
///  الجلسات · المساحة الحقيقية)، و`ensureVisible` وحده يوقف بعض الأهداف على
///  حافة القصّ حيث تُهمَل النقرة. القياس الدقيق بدل السحب الأعمى: إن كان
///  مركز الهدف داخل 48px من حافتي الورقة نسحب الفرق وحده — فلا يتأثر بندٌ
///  علويّ ولا سفلي. وُضع هنا لتشترك فيه كل ملفات الاختبار بدل نسخه.
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> tapOp(WidgetTester t, String key) async {
  await t.dragUntilVisible(
    find.byKey(Key(key)),
    find.byKey(const Key('user-sheet')),
    const Offset(0, -220),
  );
  await t.ensureVisible(find.byKey(Key(key)));
  await t.pumpAndSettle();
  final sheet = t.getRect(find.byKey(const Key('user-sheet')));
  final c = t.getCenter(find.byKey(Key(key)));
  final overBottom = c.dy - (sheet.bottom - 48);
  final overTop = (sheet.top + 48) - c.dy;
  if (overBottom > 0) {
    await t.drag(
      find.byKey(const Key('user-sheet')),
      Offset(0, -(overBottom + 12)),
    );
    await t.pumpAndSettle();
  } else if (overTop > 0) {
    await t.drag(find.byKey(const Key('user-sheet')), Offset(0, overTop + 12));
    await t.pumpAndSettle();
  }
  await t.tap(find.byKey(Key(key)), warnIfMissed: false);
  await t.pumpAndSettle();
}
