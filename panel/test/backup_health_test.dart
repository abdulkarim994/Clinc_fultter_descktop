import 'package:control_panel/dashboard_screen.dart';
import 'package:control_panel/stats_models.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

BackupHealth sample(String now, {bool checked = false, bool mirror = false}) =>
    MonitorSnapshot.fromJson({
      'backup': {
        'now': now,
        'latest': {
          'at': '2026-12-28T12:29:00Z',
          'expires_at': '2027-03-28T12:25:46Z',
          'format': mirror ? 2 : 1,
          'objects': mirror,
          'checked': checked,
        },
        'drill': {
          'at': '2026-12-28T12:32:00Z',
          'source_at': checked
              ? '2026-12-28T12:29:00Z'
              : '2026-12-27T10:42:00Z',
          'elapsed_ms': 4728,
          'unresolved_links': checked ? 0 : 99,
        },
      },
    }, fromFallback: true).backup;

Future<void> showCard(WidgetTester tester, BackupHealth h) => tester.pumpWidget(
  MaterialApp(
    home: Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        body: SingleChildScrollView(
          child: SizedBox(width: 300, child: BackupHealthCard(h)),
        ),
      ),
    ),
  ),
);

void main() {
  testWidgets('فحص موثّق مع نتيجة روابط غير معروفة', (tester) async {
    final h = BackupHealth.fromJson({
      'now': '2026-12-29T11:08:00Z',
      'drill': {
        'at': '2026-12-29T11:07:17Z',
        'source_at': '2026-12-28T12:29:00Z',
        'elapsed_ms': 3389,
        'unresolved_links': null,
      },
    });
    await showCard(tester, h);
    expect(find.textContaining('3389'), findsOneWidget);
    expect(find.textContaining('لم تصل نتيجة'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('تعتمد صلاحية النسخة على وقت الخادم وتتحمل الحقول المفقودة', () {
    expect(sample('2026-12-29T12:29:00Z').overdue, isFalse);
    expect(sample('2026-12-29T12:29:01Z').overdue, isTrue);
    expect(sample('2027-03-28T12:25:46Z').expired, isTrue);
    expect(sample('invalid').hasCheck, isFalse);
    expect(sample('2026-12-28T12:28:59Z').hasArchive, isFalse);
    expect(
      MonitorSnapshot.fromJson({'backup': false}).backup.hasArchive,
      isFalse,
    );
    expect(
      BackupHealth.fromJson({
        'drill': {'elapsed_ms': -1},
      }).elapsedMs,
      isNull,
    );
  });

  testWidgets('لا تعتبر غياب الحالة نجاحًا أو فشلًا', (tester) async {
    await showCard(tester, MonitorSnapshot.fromJson({}).backup);
    expect(find.textContaining('لا تتوفر معلومات'), findsOneWidget);
    expect(find.textContaining('آخر فحص'), findsNothing);
  });

  testWidgets('تظهر النسخة غير المفحوصة منفصلة عن فحص نسخة أمس', (
    tester,
  ) async {
    await showCard(tester, sample('2026-12-30T00:00:00Z'));
    for (final message in [
      'أكثر من يوم',
      'لم تُفحص',
      'للنسخة المؤرخة',
      '99',
      'جزئية',
      'لا تشمل',
      '4728',
    ]) {
      expect(find.textContaining(message), findsOneWidget);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('توضح انتهاء مدة الاحتفاظ رغم نجاح الفحص', (tester) async {
    await showCard(
      tester,
      sample('2027-04-01T00:00:00Z', checked: true, mirror: true),
    );
    expect(find.textContaining('انتهت صلاحية'), findsOneWidget);
    expect(find.textContaining('تشمل ملفات الصور'), findsOneWidget);
    expect(find.textContaining('لم تُفحص'), findsNothing);
    expect(find.textContaining('تحتاج مراجعة'), findsNothing);
    expect(find.textContaining('للنسخة المؤرخة'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
