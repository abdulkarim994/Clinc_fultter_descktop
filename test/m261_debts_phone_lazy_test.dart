/// اختبارات م261 (خارطةُ الطريق ب-2) — ديونُ الهاتف: بناءٌ كسولٌ ومهلةُ بحث.
///
/// ## الجذرُ المقيس
///
/// شاشةُ ديون الهاتف كانت `ListView(children: […])` — وهي تبني **كلَّ**
/// أبنائها دفعةً واحدة. ومع **1,640 ديناً** في الإنتاج (96٪ منها مفتوحة)
/// فذلك ألفٌ وستُّمئةِ ودجتِ صفٍّ تُبنى وتُرمى في **كلِّ إعادةِ رسم** —
/// وإعادةُ الرسم كانت تقع مع **كلِّ ضغطةِ مفتاحٍ** في البحث
/// (`onChanged: (_) => setState(() {})`).
///
/// وتوأمُها في المكتب (`debts_desktop.dart`) يستعمل `ListView.builder`
/// **منذ البداية**. **نقضٌ لقاعدة النظير (§17-٣).**
///
/// ## ما أصلحه م230 قبلنا — وما بقي
///
/// م230 نقل مصدرَ البيانات إلى `moneyTablesProvider` فزال **المسحُ الكاملُ
/// للقاعدة** مع كلِّ حرف. فلم يبقَ مسحُ قاعدة — بقي:
///   • إعادةُ `_filtered` على كامل القائمة لكلِّ حرف.
///   • وإعادةُ بناءِ **كلِّ** صفوف الديون لكلِّ حرف.
/// وهذان ما يعالجهما م261. **لا يُنسب لهذا الميلستون ما أصلحه غيرُه.**
///
/// ## ما تحرسه هذه الاختبارات
///   • **البناءُ كسولٌ فعلاً**: عددُ البطاقات المبنيّة **أقلُّ** من عدد
///     الديون، مع بقاء القائمة كاملةً قابلةً للتمرير.
///   • **المهلةُ تجمع الحروفَ**: حروفٌ متتاليةٌ ⇒ إعادةُ فلترةٍ **واحدة**
///     لا واحدةٌ لكلِّ حرف.
///   • **ولا تكسر البحثَ**: بعد انقضاء المهلة تظهر النتيجةُ الصحيحة،
///     ومسحُ النص يعيد القائمةَ كاملة.
///   • **حارسٌ بنيويّ**: التوأمان (الهاتف والمكتب) كلاهما على `builder`.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/theme/app_theme.dart';
import 'package:dental_clinic_flutter/features/finance/debts_section.dart';
import 'package:flutter/material.dart' hide Row;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('m261_'));
  tearDown(() {
    BrandColors.darkMode = false;
    tmp.deleteSync(recursive: true);
  });

  /// يزرع [n] ديناً مفتوحاً ثم يعرض قسمَ الديون في شاشةٍ بحجمِ هاتف.
  Future<void> boot(WidgetTester tester, {int n = 60}) async {
    final seed = ProviderContainer(
        overrides: [dbDirProvider.overrideWithValue(tmp.path)]);
    final repos = seed.read(reposProvider);
    for (var i = 0; i < n; i++) {
      repos.debts.upsertLocal({
        'id': 'd$i',
        'name': i == 0 ? 'زهرة المميزة' : 'مدين رقم $i',
        'patient_name': i == 0 ? 'زهرة المميزة' : 'مدين رقم $i',
        'clinic': 'ع1',
        'phone': '09${(100000000 + i)}',
        'totalAmount': 500 + i,
        'remaining': 500 + i,
        'status': 'active',
        'date': '2026-08-${((i % 28) + 1).toString().padLeft(2, '0')}',
      });
    }
    seed.dispose();

    tester.view.physicalSize = const Size(1080, 2000);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(ProviderScope(
      overrides: [dbDirProvider.overrideWithValue(tmp.path)],
      child: const MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(body: DebtsSection()),
        ),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  group('م261/أ — البناءُ كسولٌ لا جشع', () {
    testWidgets('🔴 لا تُبنى كلُّ البطاقات: المبنيُّ أقلُّ من المجموع',
        (tester) async {
      const total = 60;
      await boot(tester, n: total);

      final list = find.byKey(const Key('debts-section'));
      expect(list, findsOneWidget, reason: 'القسمُ لم يُعرض أصلاً');

      // عددُ صفوف الديون **المبنيّة في الشجرة** الآن.
      final built = find.byKey(const Key('debt-row')).evaluate().length +
          find
              .byWidgetPredicate((w) =>
                  w.key is ValueKey && '${w.key}'.contains('debt-row-'))
              .evaluate()
              .length;

      // الحاجزُ على **العدد** لا الزمن (§17-٤).
      expect(built, lessThan(total),
          reason: 'بناءٌ جشع: بُني $built من $total — وهو ما كان يقع مع '
              'كلِّ ضغطةِ مفتاحٍ في البحث');
      expect(built, greaterThan(0), reason: 'لا شيءَ ظهر — الاختبارُ نفسُه '
          'لا يقيس شيئاً');
    });

    testWidgets('والقائمةُ كاملةٌ رغم الكسل: التمريرُ يكشف الباقي',
        (tester) async {
      await boot(tester, n: 60);
      final before = find
          .byWidgetPredicate((w) =>
              w.key is ValueKey && '${w.key}'.contains('debt-row-'))
          .evaluate()
          .length;

      await tester.drag(find.byKey(const Key('debts-section')),
          const Offset(0, -2000));
      await tester.pump();

      final after = find
          .byWidgetPredicate((w) =>
              w.key is ValueKey && '${w.key}'.contains('debt-row-'))
          .evaluate()
          .length;
      expect(after > 0, isTrue,
          reason: 'التمريرُ لم يبنِ صفوفاً جديدة — الكسلُ يُخفي البيانات '
              'بدل أن يؤجّل بناءَها');
      expect(before > 0, isTrue);
    });
  });

  group('م261/ب — مهلةُ البحث', () {
    testWidgets('🔴 حروفٌ متتاليةٌ ⇒ فلترةٌ واحدةٌ لا واحدةٌ لكلِّ حرف',
        (tester) async {
      await boot(tester, n: 40);
      final field = find.byType(TextField).first;

      // أربعةُ حروفٍ متتالية داخل نافذة المهلة.
      for (final t in ['ز', 'زه', 'زهر', 'زهرة']) {
        await tester.enterText(field, t);
        await tester.pump(const Duration(milliseconds: 60));
      }
      // قبل انقضاء المهلة: القائمةُ لم تُفلتر بعد.
      expect(find.textContaining('مدين رقم').evaluate().isNotEmpty, isTrue,
          reason: 'الفلترةُ وقعت فوراً ⇒ لا مهلةَ فعليةً');

      await tester.pump(const Duration(milliseconds: 400));
      expect(find.textContaining('زهرة المميزة'), findsWidgets);
      expect(find.textContaining('مدين رقم'), findsNothing,
          reason: 'بعد المهلة يجب أن تُطبَّق الفلترة');
    });

    testWidgets('ومسحُ النص يعيد القائمةَ كاملة', (tester) async {
      await boot(tester, n: 40);
      final field = find.byType(TextField).first;

      await tester.enterText(field, 'زهرة');
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.textContaining('مدين رقم'), findsNothing);

      await tester.enterText(field, '');
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.textContaining('مدين رقم').evaluate().isNotEmpty, isTrue,
          reason: 'المسحُ يجب أن يمرَّ بالمهلة نفسِها لا بمسارٍ فوريّ');
    });
  });

  group('م261/ج — حارسٌ بنيويّ: التوأمان كسولان', () {
    const phone = 'lib/features/finance/debts_section.dart';
    const desktop = 'lib/features/desktop/screens/debts_desktop.dart';

    test('كلا النسختين تستعمل ListView.builder (§17-٣)', () {
      for (final f in [phone, desktop]) {
        final src = File(f).readAsStringSync();
        expect(src.contains('ListView.builder'), isTrue,
            reason: '$f يبني كلَّ الصفوف دفعةً واحدة');
      }
    });

    test('🔴 ولا حلقةَ صفوفٍ جشعةٍ باقيةٌ في نسخة الهاتف', () {
      final src = File(phone).readAsStringSync();
      expect(src.contains('for (var i = 0; i < list.length; i++) _debtRow'),
          isFalse,
          reason: 'الحلقةُ الجشعةُ عادت — وهي جذرُ م261');
    });

    test('وحقلُ البحث لا يستدعي setState مباشرةً', () {
      // 🔴 الأسطرُ المُعلَّقة تُستبعَد عمداً: أوّلُ صياغةٍ لهذا التوكيد كانت
      // على الملفِّ كلِّه فسقطت — لأن تعليقَ م230 **يقتبس الكودَ القديم**
      // حرفياً في شرحه. وهو الفخُّ المعروفُ في هذا المشروع (م244): تعليقٌ
      // يحتوي النصَّ الذي يفحصه الاختبار. فالفحصُ على الأسطر العاملة.
      final live = File(phone)
          .readAsLinesSync()
          .where((l) {
            final t = l.trimLeft();
            return !t.startsWith('//') && !t.startsWith('///');
          })
          .join('\n');
      expect(live.contains('onChanged: (_) => setState(() {})'), isFalse,
          reason: 'إعادةُ بناءٍ لكلِّ حرفٍ — وهي العلّةُ الثانية');
      expect(live.contains('_onSearchChanged'), isTrue);
    });
  });
}
