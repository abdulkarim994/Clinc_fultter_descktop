/// اختبارات م273 (خارطةُ الطريق و-3) — الحدُّ الأدنى المُلزِم للنسخة.
///
/// ## لماذا حجبٌ لا تنبيه
///
/// `shouldShowUpdate` (م196) إشعارٌ **يُغلَق بنقرة**. وهو كافٍ لإصدارٍ فيه
/// تحسينات، وغيرُ كافٍ حين تتغيّر صيغةُ بياناتٍ أو تُسدُّ ثغرةٌ أمنية:
/// نسخةٌ قديمةٌ تظلّ تكتب على الخادم بصيغةٍ لم تعد مفهومة، والعطلُ يظهر
/// عند **غير صاحبها**.
///
/// والقناةُ هي نفسُها (`app_update` في إعدادات الخادم) بحقلٍ إضافيّ
/// `min_version` — فلا بنيةَ جديدةً ولا نشرَ خادمٍ إضافيّ.
///
/// ## 🔴 والقاعدةُ الحاكمة: **الفشلُ يفتح لا يُغلق**
///
/// حجبُ الاستعمال أخطرُ من عدمِه — **عيادةٌ لا تفتح تطبيقَها لا تعمل**.
/// فكلُّ شكٍّ يُفسَّر لصالح المستخدم، وهذا ما تحرسه أكثرُ اختبارات هذا
/// الملف: الغيابُ · الفراغُ · الشكلُ الفاسد · وتعذُّرُ الاتصال — كلُّها
/// **تمرّ**. والحجبُ لا يقع إلا بردٍّ صريحٍ مفهومٍ من الخادم.
///
/// و`enabled` **لا يُشترط** عمداً: هو مفتاحُ الإشعار، وخلطُهما يجعل
/// إطفاءَ تنبيهٍ مزعجٍ يرفع حاجزَ أمانٍ بلا قصد.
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
  group('م273/أ — 🔴 الفشلُ يفتح: كلُّ شكٍّ يمرّ', () {
    test('لا حقلَ أصلاً · فارغٌ · مسافاتٌ ⇒ لا حجب', () {
      for (final u in <Map<String, Object?>>[
        {},
        {'min_version': ''},
        {'min_version': '   '},
        {'min_version': null},
        {'enabled': true, 'version': '9.9.9'}, // إشعارٌ بلا حدٍّ أدنى
      ]) {
        expect(blockedByMinVersion(update: u, current: '1.0.2261'), isFalse,
            reason: 'حُجب المستخدمُ بلا أمرٍ صريح: $u');
      }
    });

    test('🔴 وشكلٌ فاسدٌ لا يُفهم ⇒ لا حجب', () {
      for (final v in ['نسخة', 'abc', '--', '.', 'v']) {
        expect(
            blockedByMinVersion(
                update: {'min_version': v}, current: '1.0.2261'),
            isFalse,
            reason: 'قيمةٌ لا تُفهم «$v» حجبت المستخدم — خطأُ إعدادٍ على '
                'الخادم يجب ألا يُقفل العيادات');
      }
    });

    test('🔴 ونسخةٌ محليةٌ لا تُفهم ⇒ لا حجب', () {
      expect(
          blockedByMinVersion(
              update: {'min_version': '2.0.0'}, current: 'غير معروف'),
          isFalse,
          reason: 'لا يُعاقَب المستخدمُ على شكلٍ لم نفهمه نحن');
    });
  });

  group('م273/ب — والحجبُ يقع حين يجب', () {
    test('🔴 أقدمُ من الحدِّ ⇒ حجب', () {
      expect(
          blockedByMinVersion(
              update: {'min_version': '1.0.2300'}, current: '1.0.2261'),
          isTrue);
      expect(
          blockedByMinVersion(
              update: {'min_version': '2.0'}, current: '1.9.9999'),
          isTrue,
          reason: 'المقارنةُ دلاليةٌ لا نصّية: 1.9.9999 أقدمُ من 2.0');
    });

    test('ومساويةٌ أو أحدثُ ⇒ مرور', () {
      expect(
          blockedByMinVersion(
              update: {'min_version': '1.0.2261'}, current: '1.0.2261'),
          isFalse,
          reason: 'الحدُّ **أدنى مدعوم** لا «أقلُّ من» — المساوي مسموح');
      expect(
          blockedByMinVersion(
              update: {'min_version': '1.0.2261'}, current: '1.0.2262'),
          isFalse);
      expect(
          blockedByMinVersion(
              update: {'min_version': '1.2'}, current: '1.2.0'),
          isFalse,
          reason: '«1.2» و«1.2.0» نسخةٌ واحدة');
    });

    test('🔴 و`enabled: false` لا يرفع الحاجز', () {
      expect(
          blockedByMinVersion(
              update: {'enabled': false, 'min_version': '1.0.2300'},
              current: '1.0.2261'),
          isTrue,
          reason: '`enabled` مفتاحُ **الإشعار**. لو حكم الحجبَ أيضاً لصار '
              'إطفاءُ تنبيهٍ مزعجٍ يرفع حاجزَ أمانٍ بلا قصد');
    });
  });

  group('م273/ج — حرّاسٌ بنيويّون على البوابة', () {
    const gate = 'lib/features/auth/post_login_gate.dart';

    test('🔴 الفحصُ يسبق كلَّ شيءٍ في القرار', () {
      final live = liveCode(gate);
      final iMin = live.indexOf('_checkMinVersion()');
      final iLic = live.indexOf('_checkLicense()');
      expect(iMin >= 0 && iLic >= 0, isTrue);
      expect(iMin, lessThan(iLic),
          reason: 'نسخةٌ قديمةٌ يجب أن تُحجب **قبل** أن تعمل ثم تُصلَح');
    });

    test('🔴 وتعذُّرُ الجلب يمرّ ولا يحجب', () {
      final live = liveCode(gate);
      // `catch` في مسار الجلب يجب أن يُرجع «مرور» صراحةً.
      final i = live.indexOf('Future<bool> _checkMinVersion()');
      final body = live.substring(i, i + 900);
      expect(body.contains('} catch (_) {'), isTrue);
      expect(
          RegExp(r'\}\s*catch \(_\) \{\s*return true;').hasMatch(body),
          isTrue,
          reason: 'الفشلُ لا يُرجع «مرور» صراحةً — انقطاعُ نتٍ لحظيٌّ قد '
              'يُقفل عيادةً بلا سبب');
    });

    test('والوضعُ المحليُّ (بلا سحابة) بلا حدٍّ أصلاً', () {
      final live = liveCode(gate);
      expect(live.contains('if (t is! NotificationsTransport) return true;'),
          isTrue,
          reason: 'حسابٌ محليٌّ لا خادمَ له — لا مصدرَ للحدِّ فلا حجب');
    });

    test('وللجدارِ مخرجٌ واحدٌ: التحديثُ ثم إعادةُ المحاولة — لا تجاوز', () {
      final live = liveCode(gate);
      expect(live.contains("Key('must-update-card')"), isTrue);
      expect(live.contains("Key('must-update-retry')"), isTrue);
      expect(live.contains("Key('must-update-download')"), isTrue);
      // ولا زرَّ «لاحقاً» ولا إغلاق.
      expect(live.contains("'لاحقاً'"), isFalse);
    });
  });
}
