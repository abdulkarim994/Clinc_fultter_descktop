// م196 — اختبارات مقارنة الإصدارات وقرار إشعار التحديث.
//
//  تحرس:
//   ١) المقارنة **دلالية** لا نصية: 1.2.10 أحدث من 1.2.9 (المقارنة النصية
//      تقلبها). وتتحمّل بادئة v ولواحق البناء وأعداد أجزاء مختلفة.
//   ٢) مصفوفة المالك حرفياً ضد Target = 1.2.6:
//        1.2.4 يظهر · 1.2.5 يظهر · 1.2.6 لا · 1.2.7 لا
//      ثم مع «إرسال لكل النسخ»: الأربع كلها تظهر.
//   ٣) الحالات الحدّية: الإشعار معطَّل · إصدارٌ مستهدف فارغ.

import 'package:flutter_test/flutter_test.dart';

import 'package:dental_clinic_flutter/core/app_version.dart';

void main() {
  group('م196/١ — مقارنة دلالية لا نصية', () {
    test('1.2.10 أحدث من 1.2.9 (المقارنة النصية تخطئ هنا)', () {
      expect(compareAppVersions('1.2.10', '1.2.9'), greaterThan(0));
      expect(compareAppVersions('1.2.9', '1.2.10'), lessThan(0));
      // إثباتُ أن النصية كانت ستُخطئ:
      expect('1.2.10'.compareTo('1.2.9'), lessThan(0));
    });

    test('التساوي بأشكاله: 1.2 = 1.2.0 = v1.2.0 = 1.2.0+14', () {
      expect(compareAppVersions('1.2', '1.2.0'), 0);
      expect(compareAppVersions('v1.2.0', '1.2'), 0);
      expect(compareAppVersions('1.2.0+14', '1.2.0'), 0);
      expect(compareAppVersions('1.2.0-beta', '1.2.0'), 0);
    });

    test('ترتيبٌ عام صحيح', () {
      expect(compareAppVersions('1.0.2199', '1.0.2200'), lessThan(0));
      expect(compareAppVersions('2.0.0', '1.9.9'), greaterThan(0));
      expect(compareAppVersions('1.10.0', '1.9.0'), greaterThan(0));
      expect(compareAppVersions('', '1.0.0'), lessThan(0));
    });

    test('مقاطع غير رقمية لا تُفسد الحكم', () {
      expect(compareAppVersions('v78', 'v79'), lessThan(0));
      expect(compareAppVersions('1.a.3', '1.0.3'), 0);
    });
  });

  group('م196/٢ — مصفوفة المالك: Target = 1.2.6', () {
    const target = '1.2.6';

    bool show(String current, {bool forceAll = false}) => shouldShowUpdate(
      enabled: true,
      target: target,
      current: current,
      forceAll: forceAll,
    );

    test('بلا «إرسال لكل النسخ»: الأقدم فقط', () {
      expect(show('1.2.4'), isTrue, reason: '1.2.4 أقدم ⇒ يظهر');
      expect(show('1.2.5'), isTrue, reason: '1.2.5 أقدم ⇒ يظهر');
      expect(show('1.2.6'), isFalse, reason: 'نفس الإصدار ⇒ لا يظهر');
      expect(show('1.2.7'), isFalse, reason: 'أحدث ⇒ لا يظهر');
    });

    test('مع «إرسال لكل النسخ»: الجميع', () {
      expect(show('1.2.4', forceAll: true), isTrue);
      expect(show('1.2.5', forceAll: true), isTrue);
      expect(show('1.2.6', forceAll: true), isTrue);
      expect(show('1.2.7', forceAll: true), isTrue);
    });
  });

  group('م196/٣ — الحالات الحدّية', () {
    test('الإشعار معطَّل ⇒ لا يظهر مهما كان (وحتى مع force)', () {
      expect(
        shouldShowUpdate(
          enabled: false,
          target: '9.9.9',
          current: '1.0.0',
        ),
        isFalse,
      );
      expect(
        shouldShowUpdate(
          enabled: false,
          target: '9.9.9',
          current: '1.0.0',
          forceAll: true,
        ),
        isFalse,
      );
    });

    test('إصدارٌ مستهدف فارغ ⇒ لا يظهر (لا شيء نقارن به)', () {
      expect(
        shouldShowUpdate(enabled: true, target: '', current: '1.0.0'),
        isFalse,
      );
      expect(
        shouldShowUpdate(
          enabled: true,
          target: '   ',
          current: '1.0.0',
          forceAll: true,
        ),
        isFalse,
      );
    });
  });

  group('م196/٤ — النسخة المثبَّتة', () {
    tearDown(() => setAppVersionForTest(''));

    test('قبل التهيئة تسقط لـkAppStage، وبعد الضبط تُعتمد', () {
      expect(appVersion, isNotEmpty);
      setAppVersionForTest('1.0.2200');
      expect(appVersion, '1.0.2200');
      expect(appVersionIsReal, isTrue);
      expect(appVersionLabel, contains('1.0.2200'));
    });

    test('النسخة الحقيقية تُستعمل في قرار التحديث', () {
      setAppVersionForTest('1.2.5');
      expect(
        shouldShowUpdate(
          enabled: true,
          target: '1.2.6',
          current: appVersion,
        ),
        isTrue,
      );
      setAppVersionForTest('1.2.6');
      expect(
        shouldShowUpdate(
          enabled: true,
          target: '1.2.6',
          current: appVersion,
        ),
        isFalse,
      );
    });
  });
}
