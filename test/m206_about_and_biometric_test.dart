/// م206 — «حول التطبيق» يقول الحقَّ، والبصمةُ تُلغى على الكمبيوتر.
///
///  أربعةُ بلاغاتٍ من المالك في بندٍ واحد:
///
///   ١) **تاريخ البناء متجمّد.** `kAppBuildDate` ثابتٌ نصيٌّ يُحدَّث يدوياً
///      فبقي على `2026-07-31` بينما المالك على بناءٍ أحدث بأسابيع — وهي نفسُ
///      علّة `kAppStage` التي عالجها م196 للنسخة وحدها. وترويسةُ الملف
///      تصرّح بغرض الحقل: أن يتأكد المالك أن أجهزته على البناء نفسه. رقمٌ
///      متجمّد يجعل جهازين مختلفين فعلاً يبدوان متطابقين. **العلاج متدرّج:**
///      تعريفُ زمن الترجمة (`--dart-define=BUILD_DATE`، يمرّره كلُّ خطوط
///      البناء) ← زمنُ حزمة التنصيب الحقيقي من نظام التشغيل ← الثابتُ آخراً.
///      والتسميةُ تتبع المصدر: «تاريخ البناء» حين نعرفه، و«تاريخ التنصيب»
///      حين نستدلّ — فلا نسمّي استدلالاً يقيناً.
///
///   ٢) **v78 في قسم الاشتراكات.** م196 أصلح «حول التطبيق» وترك هذا السطرَ
///      يقرأ `kAppStage` مباشرةً — فحقلٌ صحيحٌ وحقلٌ كاذبٌ في التطبيق نفسه.
///
///   ٣) **«عنصراً تحتاج انتباهاً»** تُقلق ولا تُخبر: لا تقول ما العنصر، ولا
///      أن البيانات سليمة، ولا ما على المالك فعله.
///
///   ٤) **البصمة على الكمبيوتر** (قرار المالك: «ألغِها، فقط بالرقم حالياً»).
///      والإنفاذُ في `lock_prefs` لا في الواجهة: إخفاءُ الزر وحده يترك
///      المفتاحَ المخزَّن نافذاً في `idle_lock` (يقبل البصمةَ وحدها وسيلةَ
///      فتحٍ ويعرضها على الغطاء) — ميزةٌ عاملةٌ بلا مقبضٍ يوقفها.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/app_build.dart'
    show kAppBuildDate, kBuildDateDefine;
import 'package:dental_clinic_flutter/core/app_version.dart';
import 'package:dental_clinic_flutter/features/auth/idle_lock.dart' show storeLockPin;
import 'package:dental_clinic_flutter/features/auth/lock_prefs.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('م206/أ — تاريخ البناء: مصدرٌ متدرّج لا ثابتٌ مجمَّد', () {
    tearDown(() {
      setPkgBuiltAtForTest(null);
      setAppVersionForTest('');
    });

    test('لا تعريفَ ولا حزمة ⇒ الثابتُ آخرَ ملاذٍ (سلوكُ الاختبارات محفوظ)',
        () {
      setPkgBuiltAtForTest(null);
      expect(appBuildDateSource, BuildDateSource.frozen);
      expect(appBuildDate, kAppBuildDate);
      expect(appBuildDateLabel, 'تاريخ البناء');
    });

    test('زمنُ الحزمة يُستخدم ويُسمّى «تاريخ التنصيب» لا «البناء»', () {
      setPkgBuiltAtForTest(DateTime(2026, 8, 25, 13, 40));
      expect(appBuildDateSource, BuildDateSource.pkg);
      expect(appBuildDate, '2026-08-25',
          reason: 'تاريخٌ حقيقي من نظام التشغيل بدل الثابت');
      expect(appBuildDate, isNot(kAppBuildDate));
      expect(appBuildDateLabel, 'تاريخ التنصيب',
          reason: 'استدلالٌ لا يقين — فلا يُسمّى بناءً');
    });

    test('الشهرُ واليومُ بخانتين دائماً (لا 2026-8-5)', () {
      setPkgBuiltAtForTest(DateTime(2026, 1, 5));
      expect(appBuildDate, '2026-01-05');
    });

    test('لافتةُ «حول التطبيق» تحمل التاريخَ الحقيقي لا المجمَّد', () {
      setAppVersionForTest('1.0.2234');
      setPkgBuiltAtForTest(DateTime(2026, 8, 25));
      expect(appVersionLabel, '1.0.2234 • 2026-08-25');
      expect(appVersionLabel.contains(kAppBuildDate), isFalse);
    });

    test('تعريفُ الترجمة أسبقُ من زمن الحزمة حين يُمرَّر', () {
      // في هذا التشغيل التعريفُ غائبٌ (لا يمرَّر للاختبارات)، فنتحقق من
      // العقد نفسِه: الأسبقيةُ للتعريف، والقارئُ يعلن مصدرَه صريحاً.
      setPkgBuiltAtForTest(DateTime(2026, 8, 25));
      if (kBuildDateDefine.trim().isEmpty) {
        expect(appBuildDateSource, BuildDateSource.pkg);
      } else {
        expect(appBuildDateSource, BuildDateSource.define);
        expect(appBuildDate, kBuildDateDefine.trim());
      }
      final src = File('lib/core/app_version.dart').readAsStringSync();
      expect(src.contains('BuildDateSource.define => kBuildDateDefine.trim()'),
          isTrue, reason: 'التعريفُ أولُ الفروع');
    });

    test('سكربتا البناء يمرّران BUILD_DATE (وإلا بقي الثابتُ يكذب)', () {
      // السكربتان المسلَّمان للمالك (ويندوز ولينكس/ماك). أما ملفّا
      // `.github/workflows/` فلا يملك تطبيقُ الدفع صلاحيةَ تعديلهما، وقد
      // سُلِّم سطرُهما للمالك نصاً. وغيابُه غيرُ قاتل: الويندوز يسقط إلى
      // زمن حزمة التنصيب الحقيقي — تاريخٌ صادقٌ باسمه الصادق — لا إلى
      // الثابت المجمَّد. فلا يُشترط هنا ما لا يستطيع هذا الفرعُ ضمانَه.
      for (final p in ['tool/build_cloud.sh', 'tool/build_cloud.bat']) {
        final f = File(p);
        if (!f.existsSync()) continue; // مستودعٌ منقوصٌ في بيئةٍ ما
        expect(f.readAsStringSync().contains('BUILD_DATE'), isTrue,
            reason: '$p لا يمرّر تاريخ البناء');
      }
      expect(
        File('lib/core/app_build.dart')
            .readAsStringSync()
            .contains("String.fromEnvironment('BUILD_DATE')"),
        isTrue,
      );
    });
  });

  group('م206/ب — قسم الاشتراكات يقرأ النسخة الحقيقية', () {
    test('لا أثرَ لـ kAppStage، والمصدرُ appVersion نفسُه', () {
      final src =
          File('lib/features/settings/subscription_section.dart')
              .readAsStringSync();
      // النصُّ المعروض لا التعليق: الحقلُ لم يبقَ يقرأ الثابتَ المجمَّد،
      // ولا استيرادَ له من app_build.
      expect(src.contains(r"_kv('إصدار التطبيق', kAppStage)"), isFalse,
          reason: 'م196 أصلح حول التطبيق وترك هذا السطر يكذب');
      expect(src.contains("app_build.dart' show kAppStage"), isFalse);
      expect(src.contains("_kv('إصدار التطبيق', appVersion)"), isTrue);
      // وتاريخُ البناء يُعرض هنا أيضاً بتسميته الصادقة.
      expect(src.contains('_kv(appBuildDateLabel, appBuildDate)'), isTrue);
    });

    test('النسخةُ المعروضة هي المثبَّتة حين تُقرأ', () {
      setAppVersionForTest('1.0.2234');
      expect(appVersion, '1.0.2234');
      expect(appVersionIsReal, isTrue);
      setAppVersionForTest('');
      expect(appVersionIsReal, isFalse, reason: 'وتسقط للثابت بأمان');
    });
  });

  group('م206/ج — بطاقةُ المتوقفة تشرح وتطمئن وتوجّه', () {
    test('الصياغةُ الجديدة: ماذا حدث · لا شيء ضائع · ما تفعله', () {
      final src = File('lib/features/settings/settings_screen.dart')
          .readAsStringSync();
      // النصُّ المعروض لا التعليق الذي يوثّق ما زال.
      expect(src.contains(r"'$quarantined عنصراً تحتاج انتباهاً — '"), isFalse,
          reason: 'صياغةٌ تُقلق ولا تُخبر');
      // تشرح: تعديلٌ محفوظ محلياً لم يصل الخادم وتوقّف الإرسال التلقائي.
      expect(src.contains('محفوظاً على هذا الجهاز لم يصل'), isTrue);
      expect(src.contains('توقّف الإرسال التلقائي'), isTrue);
      // تطمئن صريحاً.
      expect(src.contains('لا شيء ضائع'), isTrue);
      // وتوجّه إلى المقبض القائم — والزرُّ نفسُه باقٍ كما هو.
      expect(src.contains('اضغط «أعد المحاولة»'), isTrue);
      expect(src.contains("Key('quarantine-retry')"), isTrue);
      expect(src.contains('retryFailedAndSync()'), isTrue);
    });
  });

  group('م206/د — البصمة: الهاتفُ نعم، الكمبيوترُ لا', () {
    late Directory tmp;
    late ProviderContainer c;
    setUp(() {
      tmp = Directory.systemTemp.createTempSync('m206_');
      c = ProviderContainer(
        overrides: [dbDirProvider.overrideWithValue(tmp.path)],
      );
    });
    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      c.dispose();
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    test('المنصّة تحكم: أندرويد وiOS نعم، ويندوز وسطح المكتب لا', () {
      for (final p in [TargetPlatform.android, TargetPlatform.iOS]) {
        debugDefaultTargetPlatformOverride = p;
        expect(biometricPlatformSupported(), isTrue, reason: '$p');
      }
      for (final p in [
        TargetPlatform.windows,
        TargetPlatform.linux,
        TargetPlatform.macOS,
      ]) {
        debugDefaultTargetPlatformOverride = p;
        expect(biometricPlatformSupported(), isFalse, reason: '$p');
      }
    });

    test('مفتاحٌ مفعَّلٌ فعلاً يبقى بلا مفعولٍ على الكمبيوتر', () {
      final db = c.read(localDbProvider);
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      storeLockPin(db, '2468');
      setLockOnStart(db, true);
      setBiometricEnabled(db, true);
      expect(biometricEnabled(db), isTrue, reason: 'على الهاتف يعمل');

      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      expect(biometricEnabled(db), isFalse,
          reason: 'الإنفاذُ في القارئ لا في الواجهة — فكلُّ الاستدعاءات تصح');
    });

    test('ولا تُمسّ القيمةُ المخزَّنة: الهاتفُ يستعيدها كما كانت', () {
      final db = c.read(localDbProvider);
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      storeLockPin(db, '2468');
      setLockOnStart(db, true);
      setBiometricEnabled(db, true);
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      expect(biometricEnabled(db), isFalse);
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      expect(biometricEnabled(db), isTrue,
          reason: 'إبطالٌ للقراءة لا حذفٌ للبيانات (قاعدة المالك)');
    });

    test('القفلُ بالرمز لا يتأثر إطلاقاً — هو الوسيلةُ الباقية', () {
      final db = c.read(localDbProvider);
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      expect(lockOnStartEnabled(db), isFalse);
      storeLockPin(db, '2468');
      setLockOnStart(db, true);
      expect(lockOnStartEnabled(db), isTrue,
          reason: 'م206 يلغي البصمة وحدها، والرمزُ كما هو');
    });

    test('عقدُ الواجهة والمنطق: زرُّ البصمة والغطاءُ يمرّان بالحكم نفسه', () {
      final settings = File('lib/features/settings/settings_screen.dart')
          .readAsStringSync();
      expect(settings.contains('if (biometricPlatformSupported())'), isTrue,
          reason: 'الزرُّ يختفي بنفس الدالة التي تُبطل المفعول');
      // ولا قراءةَ مباشرةً لمفتاح البصمة في المنطق تتجاوز القارئَ المحكوم.
      for (final p in [
        'lib/features/auth/idle_lock.dart',
        'lib/features/settings/settings_screen.dart',
      ]) {
        expect(File(p).readAsStringSync().contains('auth.biometric_enabled'),
            isFalse,
            reason: '$p يجب أن يمرّ بـ biometricEnabled لا بالمفتاح الخام');
      }
    });
  });
}
