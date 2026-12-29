/// اختبارات شاشة التخزين (المرحلة ٣) — نماذجها ومستويات التحذير وعرضها.
library;

import 'package:control_panel/storage_models.dart';
import 'package:control_panel/storage_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'screens_test.dart' show FakeApi;

Widget _app(Widget home) => MaterialApp(
  builder: (context, child) => Directionality(
    textDirection: TextDirection.rtl,
    child: child ?? const SizedBox.shrink(),
  ),
  home: home,
);

void main() {
  group('نموذج StorageRow', () {
    StorageRow row(int used, int quota) => StorageRow.fromJson({
      'user_id': 'x',
      'email': 'x@x',
      'full_name': 'x',
      'plan_code': 'basic',
      'quota_bytes': quota,
      'used_bytes': used,
      'file_count': 1,
      'measured_at': '2026-08-05T10:00:00Z',
      'daily_rate': 0,
      'days_to_full': null,
      'history': [],
    });

    test('مستويات التحذير عند العتبات 80/90/100 حرفياً', () {
      expect(row(79, 100).warnLevel, 0);
      expect(row(80, 100).warnLevel, 1);
      expect(row(89, 100).warnLevel, 1);
      expect(row(90, 100).warnLevel, 2);
      expect(row(99, 100).warnLevel, 2);
      expect(row(100, 100).warnLevel, 3);
      expect(row(150, 100).warnLevel, 3);
    });

    test('حصة صفرية لا تقسم على صفر والنسبة تُقصّ عند 1', () {
      expect(row(50, 0).ratio, 0);
      expect(row(200, 100).ratio, 1.0);
    });
  });

  group('شاشة التخزين', () {
    testWidgets('تعرض البطاقات بالنِّسَب والنمو وتوقّع الامتلاء', (
      tester,
    ) async {
      final api = FakeApi();
      await tester.pumpWidget(_app(StorageScreen(api: api)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      // بطاقة u1: ‏92.5٪ حمراء + معدل النمو + توقّع الامتلاء.
      expect(find.byKey(const Key('storage-card-u1')), findsOneWidget);
      expect(find.textContaining('92.5٪'), findsOneWidget);
      expect(find.textContaining('100.0 م.ب/يوم'), findsOneWidget);
      expect(find.textContaining('يمتلئ خلال 7'), findsOneWidget);

      // بطاقة u2: لم تُقس بعد — لا نموّ.
      expect(find.byKey(const Key('storage-card-u2')), findsOneWidget);
      expect(find.textContaining('لا نموّ مقيس'), findsOneWidget);

      // الأثقل استهلاكاً أولاً (u1 قبل u2 في القائمة).
      final y1 = tester.getTopLeft(find.byKey(const Key('storage-card-u1'))).dy;
      final y2 = tester.getTopLeft(find.byKey(const Key('storage-card-u2'))).dy;
      expect(y1 < y2, isTrue);
    });
  });
}
