// م197 — بطاقة «المساحة الحقيقية» في ورقة المستخدم.
//
//  بلاغ المالك: عدّاد المساحة يُظهر «آخر شي رفعته» لا كل صور الحساب. الجذر
//  أن `report_my_storage` كتابةٌ مطلقة، فجهازٌ جديد بخريطة أحجامٍ فارغة
//  يدهس رقم الحساب بأول تبليغ. القياس على الإنتاج: 81 صفَّ أشعة مقابل
//  `file_count = 4` و`used_bytes = 724,780`.
//
//  اللوحة تُظهر الرقمين معاً — المبلَّغ والمحسوب من الصفوف — وزرُّ إعادة
//  الحساب يثبّت المحسوب. **عدٌّ فقط**: لا حذف ولا لمس لأي ملف. وهذه
//  الاختبارات تحرس ذلك ونصَّ الحكم على الانحراف.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:control_panel/user_detail_sheet.dart';
import 'package:control_panel/user_models.dart';

import 'op_tap.dart';
import 'screens_test.dart' show FakeApi;

Widget _app(Widget home) => MaterialApp(
  builder: (context, child) => Directionality(
    textDirection: TextDirection.rtl,
    child: child ?? const SizedBox.shrink(),
  ),
  home: home,
);

Future<FakeApi> _openSheet(WidgetTester tester) async {
  final api = FakeApi();
  await tester.pumpWidget(
    _app(
      Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showUserDetailSheet(context, api, api.fakeUser()),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  return api;
}

void main() {
  group('م197 — المساحة الحقيقية وإعادة الحساب', () {
    testWidgets('يعرض المبلَّغ والمحسوب معاً ويحكم بالانحراف', (tester) async {
      final api = await _openSheet(tester);
      await tapOp(tester, 'op-storage-truth');

      expect(find.byKey(const Key('storage-truth-dialog')), findsOneWidget);
      // المبلَّغ الهزيل (4 صور) مقابل المحسوب الحقيقي (81 صورة).
      expect(find.byKey(const Key('st-reported')), findsOneWidget);
      expect(find.textContaining('4 صورة'), findsWidgets);
      expect(find.textContaining('81 صورة'), findsWidgets);
      expect(find.byKey(const Key('st-quota')), findsOneWidget);
      // الحكم: انحرافٌ يستحق إعادة الحساب.
      final verdict = tester.widget<Text>(find.byKey(const Key('st-verdict')));
      expect(verdict.data, contains('أقل من الحقيقة'));
      // شفافية التقدير: 81 مُقدَّرة و0 دقيقة (قبل انتشار حقل الحجم).
      final bd = tester.widget<Text>(find.byKey(const Key('st-breakdown')));
      expect(bd.data, contains('0 صورة'));
      expect(bd.data, contains('81 صورة'));
      // التصريح بأن العملية عدٌّ فقط — لا حذف.
      expect(find.textContaining('لا يُحذف'), findsOneWidget);
      expect(api.recountCalls, 0, reason: 'العرض لا يُغيّر شيئاً');
    });

    testWidgets('إعادة الحساب تُثبّت المحسوب ويصير الحكم متوافقاً', (
      tester,
    ) async {
      final api = await _openSheet(tester);
      await tapOp(tester, 'op-storage-truth');

      await tester.tap(find.byKey(const Key('st-recount')));
      await tester.pumpAndSettle();

      expect(api.recountCalls, 1);
      final verdict = tester.widget<Text>(find.byKey(const Key('st-verdict')));
      expect(
        verdict.data,
        contains('متوافقان'),
        reason: 'المبلَّغ صار يساوي المحسوب',
      );
      expect(find.textContaining('أُعيد الحساب'), findsWidgets);
    });

    testWidgets('لا زرَّ حذفٍ ولا خيارَ تفريغٍ في البطاقة', (tester) async {
      await _openSheet(tester);
      await tapOp(tester, 'op-storage-truth');
      // قاعدةُ المالك الثابتة: ممنوع حذف أي ملفٍ أو صورةٍ تلقائياً.
      expect(find.textContaining('حذف الصور'), findsNothing);
      expect(find.textContaining('تفريغ'), findsNothing);
      expect(find.widgetWithText(FilledButton, 'حذف'), findsNothing);
    });
  });

  group('م197 — نموذج StorageTruth', () {
    test('يقرأ حمولة admin_storage_truth بأمان', () {
      final t = StorageTruth.fromJson(const {
        'reported_bytes': 724780,
        'reported_files': 4,
        'real_bytes': 17786880,
        'real_files': 81,
        'exact_files': 0,
        'estimated_files': 81,
        'quota_bytes': 1048576,
      });
      expect(t.reportedFiles, 4);
      expect(t.realFiles, 81);
      expect(t.drifted, isTrue);
    });

    test('حمولةٌ ناقصة لا تُسقط الشاشة', () {
      final t = StorageTruth.fromJson(const {});
      expect(t.reportedBytes, 0);
      expect(t.realBytes, 0);
      expect(t.drifted, isFalse, reason: 'لا انحراف بلا أرقام — لا إنذار كاذب');
    });

    test('تطابقٌ تام ⇒ لا انحراف؛ وفرقٌ في الملفات ⇒ انحراف', () {
      const same = StorageTruth(
        reportedBytes: 1000,
        reportedFiles: 5,
        realBytes: 1000,
        realFiles: 5,
        exactFiles: 5,
        estimatedFiles: 0,
        quotaBytes: 10000,
      );
      expect(same.drifted, isFalse);
      const missingFiles = StorageTruth(
        reportedBytes: 1000,
        reportedFiles: 4,
        realBytes: 1000,
        realFiles: 5,
        exactFiles: 5,
        estimatedFiles: 0,
        quotaBytes: 10000,
      );
      expect(
        missingFiles.drifted,
        isTrue,
        reason: 'صورةٌ لا يعرفها العدّاد انحرافٌ ولو تقارب البايت',
      );
      // فرقٌ ضمن ٥٪ لا يُنذر (ضجيج تبليغٍ عادي).
      const noise = StorageTruth(
        reportedBytes: 980,
        reportedFiles: 5,
        realBytes: 1000,
        realFiles: 5,
        exactFiles: 5,
        estimatedFiles: 0,
        quotaBytes: 10000,
      );
      expect(noise.drifted, isFalse);
    });
  });
}
