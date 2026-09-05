/// اختبارات م371 — تحذيرُ قرب انتهاء الاشتراك.
///
///  ما تحرسه هذه الملفّة **قرارُ مالكٍ لا تفصيلُ واجهة**: أن يعرف صاحبُ
///  العيادة أنّ التطبيقَ سيصير بوضع القراءة **قبل** أن يصير، كي يحصّل
///  ديونَه المستحقّة — فالمالُ الذي يدخل الدرجَ بعد الانتهاء لا يُسجَّل.
///
///  🔴 **قنابلُ التاريخ**: كلُّ التواريخ هنا **مشتقّةٌ من `DateTime.now()`**
///  بإزاحةٍ صريحة — لا يومَ مثبَّتاً واحداً. فملفٌّ يعتمد على «5 أيلول»
///  ينفجر بلا تغييرِ كودٍ بعد أسبوع، وقد وقع ذلك في هذا المشروع فعلاً.
library;

import 'package:dental_clinic_flutter/app/providers.dart'
    show cloudConfigProvider;
import 'package:dental_clinic_flutter/data/cloud/cloud_config.dart'
    show CloudConfig;
import 'package:dental_clinic_flutter/data/license/license_state.dart'
    show licenseDaysLeftProvider;
import 'package:dental_clinic_flutter/features/shell/subscription_banner.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // ══════════════════════════════════════════════════════════════════════
  group('م371/أ — عتبةُ التحذير: العددُ يُترجَم إلى عتبةٍ واحدةٍ لا لبسَ فيها',
      () {
    test('البعيدُ لا يُحذَّر — ولا حتى بيومٍ واحدٍ فوق العتبة', () {
      expect(subsWarnBucketFor(null), isNull,
          reason: 'خطةٌ بلا انتهاءٍ معروفٍ: لا تحذير');
      expect(subsWarnBucketFor(365), isNull);
      expect(subsWarnBucketFor(30), isNull);
      expect(subsWarnBucketFor(kSubsWarnDays + 1), isNull,
          reason: 'ثمانيةُ أيامٍ خارجُ العتبة — وإلا لأزعجنا المستخدمَ شهراً');
    });

    test('السبعةُ الأخيرةُ تُترجَم إلى أصغرِ عتبةٍ تشملها', () {
      expect(subsWarnBucketFor(7), 7);
      expect(subsWarnBucketFor(5), 7, reason: 'خمسةٌ يشملها 7 ولا يشملها 3');
      expect(subsWarnBucketFor(4), 7);
      expect(subsWarnBucketFor(3), 3);
      expect(subsWarnBucketFor(2), 3);
      expect(subsWarnBucketFor(1), 1);
      expect(subsWarnBucketFor(0), 1, reason: 'ينتهي اليومَ = أقصى إلحاحٍ قبله');
    });

    test('المنتهي عتبتُه صفرٌ — مهما بَعُد الانتهاء', () {
      expect(subsWarnBucketFor(-1), 0);
      expect(subsWarnBucketFor(-90), 0,
          reason: 'انتهى منذ ثلاثة أشهرٍ: ما زال «منتهياً» لا «بعيداً»');
    });

    test('العتباتُ متصاعدةٌ فعلاً — فلا تحذيرٌ يتكرّر ولا يتراجع', () {
      // الشرطُ الذي يعتمده `maybeShowSubscriptionWarning`: العتبةُ الجديدةُ
      // تُعرض فقط إن كانت **أصغرَ** من آخرِ ما عُرض. فلو لم تكن السلسلةُ
      // متنازلةً لظهر تحذيرٌ مرتين أو لصمت في اللحظة الحرجة.
      final seen = <int>[];
      for (final d in [7, 6, 5, 4, 3, 2, 1, 0, -1]) {
        final b = subsWarnBucketFor(d);
        if (b != null && (seen.isEmpty || b < seen.last)) seen.add(b);
      }
      expect(seen, [7, 3, 1, 0],
          reason: 'أربعُ تحذيراتٍ لا أكثرَ ولا أقلّ، بهذا الترتيب');
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م371/ب — النصُّ يقول ما العمل، ولا يَعِد بما لا يقع', () {
    test('نصُّ الشريط يتبدّل بالعدد وبنوع الاشتراك', () {
      expect(subsBannerText(daysLeft: 5, trial: false), contains('5'));
      expect(subsBannerText(daysLeft: 5, trial: false), contains('اشتراكك'));
      expect(subsBannerText(daysLeft: 5, trial: true),
          contains('فترتك التجريبية'),
          reason: 'التجربةُ ليست اشتراكاً — والنصُّ لا يخلط');
      expect(subsBannerText(daysLeft: 1, trial: false), contains('غداً'));
      expect(subsBannerText(daysLeft: 0, trial: false), contains('اليوم'));
      expect(subsBannerText(daysLeft: null, trial: false), isEmpty,
          reason: 'بلا انتهاءٍ معروفٍ لا نصَّ — ولا شريط');
    });

    test('🔴 نصُّ المنتهي يذكر وضعَ القراءة صريحاً', () {
      final t = subsBannerText(daysLeft: -1, trial: false);
      expect(t, contains('القراءة'));
      expect(t, contains('انتهى'));
    });

    test('🔴 الحوارُ يذكر دفعةَ الدَّين — وهي الخسارةُ الماليةُ الوحيدة', () {
      // هذا **جوهرُ** الميزة لا زينتُها: التحذيرُ بلا ذكرِ الديون تحذيرٌ
      // ناقصٌ، فصاحبُ العيادة لن يعرف *ماذا* يفعل قبل الانتهاء.
      for (final d in [7, 3, 1, 0, -1]) {
        expect(subsDialogBody(daysLeft: d), contains('دَين'),
            reason: 'أيامٌ باقيةٌ = $d');
      }
    });

    test('الحوارُ يعطي مخرجاً — لا حجبٌ بلا طريق', () {
      final body = subsDialogBody(daysLeft: -1);
      expect(body, contains('الإعدادات'));
      expect(body, contains('الاشتراك'));
      expect(body, contains('تجديد'),
          reason: 'قاعدةُ المالك: كلُّ حارسٍ يمنع يجب أن يقول ما العمل');
    });

    test('الحوارُ يَحفظ ما وعد به القرارُ: التصديرُ وحفظُ الصور يبقيان', () {
      final body = subsDialogBody(daysLeft: -1);
      expect(body, contains('التصدير'));
      expect(body, contains('السجلات'));
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م371/ج — تواريخُ حقيقيةٌ مشتقّةٌ من الساعة (حارسُ قنابل التاريخ)', () {
    /// نحسب كما يحسب `licenseDaysLeftProvider` حرفياً — وهي الصيغةُ نفسُها
    /// التي يعرضها قسمُ الاشتراك في الإعدادات (`inDays` يقصّ الكسر).
    int? daysLeftFor(DateTime? expires) =>
        expires?.difference(DateTime.now()).inDays;

    test('اشتراكٌ ينتهي بعد خمسةِ أيامٍ ⇒ عتبةُ السبعة', () {
      final exp = DateTime.now().add(const Duration(days: 5, hours: 1));
      expect(subsWarnBucketFor(daysLeftFor(exp)), 7);
    });

    test('اشتراكٌ ينتهي بعد يومَين ⇒ عتبةُ الثلاثة', () {
      final exp = DateTime.now().add(const Duration(days: 2, hours: 1));
      expect(subsWarnBucketFor(daysLeftFor(exp)), 3);
    });

    test('اشتراكٌ انتهى أمسِ ⇒ عتبةُ الصفر ونصُّ وضع القراءة', () {
      final exp = DateTime.now().subtract(const Duration(days: 1, hours: 1));
      final d = daysLeftFor(exp);
      expect(subsWarnBucketFor(d), 0);
      expect(subsBannerText(daysLeft: d, trial: false), contains('القراءة'));
    });

    test('اشتراكٌ بعيدٌ (سنة) ⇒ لا عتبةَ ولا نصّ', () {
      final exp = DateTime.now().add(const Duration(days: 365));
      final d = daysLeftFor(exp);
      expect(subsWarnBucketFor(d), isNull);
      expect(d! > kSubsWarnDays, isTrue,
          reason: 'الشريطُ يقرّر بهذا الشرط بعينه');
    });

    test('بلا تاريخِ انتهاءٍ (خطةٌ بلا حدّ) ⇒ صامتٌ تماماً', () {
      expect(daysLeftFor(null), isNull);
      expect(subsWarnBucketFor(null), isNull);
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م371/د — الشريطُ نفسُه: يظهر حين يجب ويغيب حين يجب', () {
    const cloud = CloudConfig(supabaseUrl: 'https://x.co', anonKey: 'k');

    /// يبني الشريطَ وحدَه داخل صدفةٍ صغيرة. الشريطُ لا يلمس القاعدةَ في
    /// `build` — فلا حاجةَ إلى قاعدةٍ مؤقّتة.
    Future<void> pumpBanner(
      WidgetTester tester, {
      required CloudConfig? cfg,
      required int? days,
    }) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            cloudConfigProvider.overrideWithValue(cfg),
            licenseDaysLeftProvider.overrideWithValue(days),
          ],
          child: const MaterialApp(
            home: Directionality(
              textDirection: TextDirection.rtl,
              child: Scaffold(
                body: Column(children: [SubscriptionBanner()]),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    final banner = find.byKey(const Key('subs-warn-banner'));

    testWidgets('اشتراكٌ بعيدٌ ⇒ لا شريطَ يزعج', (tester) async {
      await pumpBanner(tester, cfg: cloud, days: 30);
      expect(banner, findsNothing);
    });

    testWidgets('حدُّ العتبةِ بعينه: 8 يغيب و7 يظهر', (tester) async {
      await pumpBanner(tester, cfg: cloud, days: kSubsWarnDays + 1);
      expect(banner, findsNothing, reason: 'ثمانيةٌ خارج العتبة');
      await pumpBanner(tester, cfg: cloud, days: kSubsWarnDays);
      expect(banner, findsOneWidget, reason: 'سبعةٌ داخل العتبة');
    });

    testWidgets('منتهٍ ⇒ شريطٌ يذكر وضعَ القراءة', (tester) async {
      await pumpBanner(tester, cfg: cloud, days: -3);
      expect(banner, findsOneWidget);
      expect(tester.widget<Text>(banner).data, contains('القراءة'));
    });

    testWidgets('🔴 الوضعُ المحليّ (لا سحابة) ⇒ صامتٌ ولو انتهى', (tester) async {
      // عيادةٌ بلا اتصالٍ سحابيٍّ لا اشتراكَ لها أصلاً — وشريطُ اشتراكٍ
      // يظهر لها بلاغُ عطلٍ مضمون.
      await pumpBanner(tester, cfg: null, days: -3);
      expect(banner, findsNothing);
    });

    testWidgets('بلا تاريخِ انتهاءٍ ⇒ صامت', (tester) async {
      await pumpBanner(tester, cfg: cloud, days: null);
      expect(banner, findsNothing);
    });

    testWidgets('النقرُ يفتح حواراً فيه مخرجٌ للتجديد', (tester) async {
      await pumpBanner(tester, cfg: cloud, days: 2);
      await tester.tap(banner);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const Key('subs-warn-dialog')), findsOneWidget);
      expect(find.textContaining('تجديد'), findsWidgets,
          reason: 'حجبٌ بلا مخرجٍ ممنوع — ولو كان تحذيراً مسبقاً');
    });
  });
}
