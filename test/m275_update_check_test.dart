/// اختبارات م275 — تنبيهُ التحديث: نقلٌ · تحقّقٌ يدويٌّ · وظهورٌ متكرّر.
///
/// ## ثلاثةُ تغييراتٍ طلبها المالك، وواحدٌ منها يشترط الآخر
///
///   ١) نقلُ إعداد التحديث من «الإشعارات» إلى «حول التطبيق».
///   ٢) زرُّ **«التحقق من وجود تحديث»** يسأل الخادمَ ويجيب فوراً.
///   ٣) التنبيهُ يظهر عند **كلِّ فتحةِ تطبيق** بدل مرةٍ واحدةٍ لكلِّ إصدار.
///
/// 🔴 **والثالثُ لا يصحُّ بلا الثاني.** تنبيهٌ متكرّرٌ يُغلَق بنقرةٍ يدرّب
/// المستخدمَ على الإغلاق بلا قراءة — وهي **القناةُ نفسُها** التي تحمل
/// رسائلَ المالك المهمة. فبابُ العودة الإراديّ هو ما يجعل التكرارَ
/// مقبولاً بدل أن يصير ضجيجاً يُتجاهَل.
///
/// ## ولماذا أربعةُ أجوبةٍ لا جوابان
///
/// «يوجد تحديث» و«أنت محدَّث» لا يكفيان أثناء تجريبِ عدّةِ أجهزة:
///   • **نسختُك أحدثُ من المنشورة** — يقع كلَّما ثُبِّت بناءٌ قبل نشر رقمه
///     في اللوحة، وقولُ «أنت على أحدث نسخة» حينها **معلومةٌ خاطئة**.
///   • **تعذّر الاتصال** — لا يُقال «أنت محدَّث» لمن لم نسأل الخادمَ أصلاً.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/core/app_version.dart';
import 'package:flutter_test/flutter_test.dart';

String liveCode(String path) => File(path)
    .readAsLinesSync()
    .where((l) {
      final t = l.trimLeft();
      return !t.startsWith('//') && !t.startsWith('///');
    })
    .join('\n');

void main() {
  group('م275/أ — 🔴 لا كتمَ بعد اليوم: التنبيهُ يعود كلَّ فتحة', () {
    const f = 'lib/features/notifications/notification_center.dart';

    test('🔴 اختفى قفلُ «رأيتُ هذا الإصدار»', () {
      final live = liveCode(f);
      for (final t in [
        '_lastUpdateSeen',
        '_markUpdateSeen',
        'update.last_seen',
      ]) {
        expect(live.contains(t), isFalse,
            reason: 'عاد الكتمُ الدائم ($t): من ضغط «لاحقاً» مرةً لن يرى '
                'التنبيهَ ثانيةً ولو بقي شهراً على نسخةٍ قديمة');
      }
    });

    test('والتكرارُ محدودٌ بالفتحة لا بالشاشة', () {
      // `showPendingNotifications` تُنادى مرةً واحدةً في عمر البوابة
      // (حارس `_notifShown`) — فبلا هذا الحارس يصير التنبيهُ يقفز مع كلِّ
      // إعادةِ بناءٍ للصدفة، وهو إزعاجٌ من نوعٍ آخر.
      final gate = liveCode('lib/features/auth/post_login_gate.dart');
      expect(gate.contains('_notifShown'), isTrue,
          reason: 'بلا حارسِ الجلسة يتكرّر التنبيهُ داخل الفتحة الواحدة');
      expect(gate.contains('showPendingNotifications(context, ref)'), isTrue);
    });
  });

  group('م275/ب — 🔴 أربعةُ أجوبةٍ للتحقق اليدويّ', () {
    // منطقُ التمييز نفسُه، بلا واجهة: ما دام `shouldShowUpdate` يقول «لا»
    // فالسببُ إمّا تساوٍ أو تقدُّمٌ أو إطفاء — والفرقُ بينها **معلومةٌ
    // للمستخدم** لا تفصيلٌ داخليّ.
    bool shows(String target, String current, {bool enabled = true}) =>
        shouldShowUpdate(
            enabled: enabled, target: target, current: current);

    test('أقدمُ ⇒ يوجد تحديث', () {
      expect(shows('1.0.2262', '1.0.2253'), isTrue);
    });

    test('مساوٍ ⇒ «أنت على أحدث نسخة»', () {
      expect(shows('1.0.2262', '1.0.2262'), isFalse);
      expect(compareAppVersions('1.0.2262', '1.0.2262'), 0);
    });

    test('🔴 وأحدثُ ⇒ «نسختك أحدث من المنشورة» لا «أنت محدَّث»', () {
      expect(shows('1.0.2262', '1.0.2270'), isFalse);
      expect(compareAppVersions('1.0.2270', '1.0.2262'), greaterThan(0),
          reason: 'بلا هذا التمييز يُقال للمجرِّب «أنت على أحدث نسخة» '
              'بينما اللوحةُ لم تُحدَّث بعد — معلومةٌ خاطئةٌ تُخفي عنه '
              'أن النشرَ ناقص');
    });

    test('ومطفأٌ من اللوحة ⇒ لا إصدارَ منشور', () {
      expect(shows('1.0.2262', '1.0.2253', enabled: false), isFalse);
      expect(shows('', '1.0.2253'), isFalse);
    });
  });

  group('م275/ج — النقلُ وقع فعلاً', () {
    const settings = 'lib/features/settings/settings_screen.dart';
    const card = 'lib/features/settings/app_update_card.dart';

    test('🔴 المفتاحُ لم يعد في قسم الإشعارات', () {
      final live = liveCode(settings);
      final i = live.indexOf('Widget _notifBody');
      final body = live.substring(i, live.indexOf('Widget ', i + 10));
      expect(body.contains("Key('pref-show-update')"), isFalse,
          reason: 'المفتاحُ ما زال بين تذكيرات المواعيد');
      expect(body.contains("Key('set-apptnotif')"), isTrue,
          reason: 'وتذكيرُ المواعيد يجب أن يبقى مكانَه');
    });

    test('والبطاقةُ موصولةٌ بـ«حول التطبيق»', () {
      final live = liveCode(settings);
      final i = live.indexOf('Widget _aboutBody');
      final body = live.substring(i, i + 4000);
      expect(body.contains('AppUpdateCard()'), isTrue,
          reason: 'ميزةٌ مكتوبةٌ ولا تُعرض = ميزةٌ غيرُ موجودة');
    });

    test('🔴 والزرُّ والمفتاحُ داخلها', () {
      final live = liveCode(card);
      expect(live.contains("Key('check-update')"), isTrue);
      expect(live.contains("Key('check-update-result')"), isTrue);
      expect(live.contains("Key('pref-show-update')"), isTrue);
    });

    test('🔴 ولا بطاقةَ في الوضع المحليّ (لا زرَّ ميتاً)', () {
      final live = liveCode(card);
      expect(
          live.contains(
              'if (ref.watch(cloudConfigProvider) == null) return const SizedBox.shrink();'),
          isTrue,
          reason: 'بلا سحابةٍ لا خادمَ يُسأل — زرٌّ يفشل دائماً أسوأُ من '
              'زرٍّ غائب');
    });

    test('🔴 و«أحدثُ» تُنتَج فعلاً في المسار لا في الاختبار وحدَه', () {
      // 🔴 أوّلُ صياغةٍ فحصت `compareAppVersions` مباشرةً، فبقي الشاهدُ
      // السالبُ أخضرَ حين أُسقط التمييزُ من `checkForUpdate` نفسِها:
      // الدالّةُ سليمةٌ والمسارُ يتجاهلها. فالفحصُ على **المسار**.
      final nc =
          liveCode('lib/features/notifications/notification_center.dart');
      expect(nc.contains('UpdateCheck.ahead'), isTrue,
          reason: 'المسارُ لا يُنتج «نسختك أحدث» إطلاقاً');
      expect(
          nc.contains('compareAppVersions(current, version) > 0'), isTrue,
          reason: 'التمييزُ يجب أن يكون بمقارنةٍ دلالية لا بافتراض');
      final i = nc.indexOf('UpdateCheck.ahead');
      final j = nc.indexOf('UpdateCheck.upToDate');
      expect(i >= 0 && j >= 0 && (j - i).abs() < 120, isTrue,
          reason: 'الحالتان يجب أن تخرجا من نفس نقطة القرار');
    });

    test('ومصدرُ القرار واحدٌ للمسارين', () {
      final nc = liveCode('lib/features/notifications/notification_center.dart');
      expect(nc.contains('Future<UpdateCheck> checkForUpdate('), isTrue);
      expect(
          nc.contains(
              'await checkForUpdate(context, notif, db, silentWhenUpToDate: true);'),
          isTrue,
          reason: 'نسختان من قاعدة القرار تتباعدان مع الوقت — فيقول '
              'الزرُّ شيئاً ويفعل الإقلاعُ غيرَه');
      expect(liveCode(card).contains('checkForUpdate('), isTrue);
    });
  });
}
