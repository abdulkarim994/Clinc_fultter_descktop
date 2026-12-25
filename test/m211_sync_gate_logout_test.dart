/// م211 — إعادةُ التسمية لا تتزامن + الخروجُ منسدٌّ + الشاشةُ الخضراء.
///
///  **الجذور الأربعة المقيسة** (ثلاثة وكلاء قياسٍ على الإنتاج والمصدر):
///
///   ١) خادم: `apply_changes` (SECURITY INVOKER) كانت تقرأ
///      `app_private.config` مباشرةً ودورُ authenticated بلا USAGE ⇒
///      `42501` يقتل أي دفعةٍ فيها مفتاحُ عيادةٍ جديد ⇒ إعادةُ التسمية
///      لا تصل أبداً وتُحجر دفعتُها كاملةً. (علاجُها هجرة 0079 —
///      مُثِّلت قبل الاعتماد وبعده بدور authenticated: الزوجُ يعبر
///      والحارسُ باقٍ.)
///   ٢) عميل: بوابةُ الخروج تعطي المزامنةَ 12ث بينما الدورةُ تملك شرعياً
///      20ث سحباً + 20ث دفعاً وقد تنتظر دورةً جارية ⇒ فشلٌ حتمي.
///   ٣) عميل: `retryFailedAndSync` كان بلا force فيبتلعه التراجعُ الأسّي
///      في اللحظة الوحيدة التي يُحتاج فيها (بعد 8 إخفاقات) — زرٌّ كاذب.
///   ٤) كمبيوتر: `logout()` كان يُنادى **بعد** `runFactoryReset` فيقرأ
///      `localDbProvider` المُبطل فيعيد إنشاءه ⇒ قاعدةٌ مشفرةٌ جديدة
///      بمفتاحٍ حُذف للتو ⇒ شاشةُ «تعذّر فتح قاعدة البيانات» الخضراء في
///      كل خروجٍ مكتبي. (السلوكُ الحيُّ للزر القسري يُثبته الاختبارُ
///      المحدَّث في m2b_sync_engine_test.)
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final screen = File('lib/features/settings/settings_screen.dart')
      .readAsStringSync();
  final engine = File('lib/data/sync/engine.dart').readAsStringSync();
  final migration =
      File('supabase/migrations/0079_clinic_gate_definer_read.sql')
          .readAsStringSync();

  group('م211/١ — هجرة 0079: البوابة خلف SECURITY DEFINER', () {
    test('الدالة المساعدة definer ومحصورةُ المنح', () {
      expect(migration.contains('security definer'), isTrue);
      expect(migration.contains('clinics_enforcement_on'), isTrue);
      expect(
          migration.contains(
              'revoke all on function public.clinics_enforcement_on() from public'),
          isTrue,
          reason: 'أقلُّ امتياز: لا USAGE على app_private لأحد');
      expect(
          migration.contains('grant execute on function '
              'public.clinics_enforcement_on() to authenticated'),
          isTrue);
    });

    test('الترقيعُ محكوم: يفشل صراحةً إن انحرف النصُّ الحي', () {
      // استبدالٌ مشروطٌ بفحوصٍ قبلية وبعدية — لا إعادةُ كتابةٍ عمياء
      // لجسمٍ قد يكون تغيّر (المستودع بلا ملفٍ لـ0078b أصلاً).
      expect(migration.contains("position('app_private' in src)"), isTrue);
      expect(migration.contains("position('app_private' in patched) > 0"),
          isTrue);
      expect(migration.contains('replacement missed target'), isTrue);
      expect(migration.contains('execute patched'), isTrue);
    });
  });

  group('م211/٢ — بوابةُ الخروج تتسع لدورةٍ قسريةٍ كاملة', () {
    test('الميزانية 50 ثانية لا 12', () {
      final i = screen.indexOf('Future<void> _runLogout');
      expect(i, greaterThan(0));
      final body = screen.substring(i, screen.indexOf('_logoutAbortNotice'));
      expect(body.contains('Duration(seconds: 50)'), isTrue,
          reason: 'الدورةُ تملك 20ث سحباً + 20ث دفعاً — 12ث كانت فشلاً حتمياً');
      expect(body.contains('Duration(seconds: 12)'), isFalse);
    });

    test('تصريفُ الرفع مسقوفٌ فلا يعلق حوارُ الكمبيوتر للأبد', () {
      expect(screen.contains('drainNow().timeout'), isTrue);
    });

    test('رسالةُ الفشل تقول السببَ والعدد وتعرض الفعل', () {
      expect(screen.contains('_logoutAbortNotice'), isTrue);
      // م-خروج آمن (قرار المالك 2026-10-22) — نصُّ الرسالة وأعدادُها صارت من
      // المصدر الواحد للبوابة (`account_cleaner.dart`) للهاتف والمكتب معاً:
      // متسخة · محجورة · صور، والفعلُ «إعادة المزامنة» متاحٌ دائماً.
      final cleaner =
          File('lib/features/auth/account_cleaner.dart').readAsStringSync();
      expect(screen.contains('logoutBlockedMessageAr'), isTrue);
      expect(screen.contains('إعادة المزامنة'), isTrue);
      expect(cleaner.contains('بانتظار الرفع'), isTrue);
      expect(cleaner.contains('متوقفة بعد محاولات فاشلة'), isTrue);
      expect(cleaner.contains('لم يتم تسجيل الخروج: لديك تغييرات لم تُرفع'),
          isTrue);
      // الرسالةُ العمياء القديمة ذهبت.
      expect(
          screen.contains(
              'تعذّر إكمال المزامنة/الرفع — لم يتم تسجيل الخروج. حاول مجدداً'),
          isFalse);
    });
  });

  group('م211/٣ — زرُّ إعادة المحاولة صار قسرياً وصادقاً', () {
    test('retryFailedAndSync يمرّر force: true', () {
      final i = engine.indexOf('Future<CycleResult> retryFailedAndSync');
      expect(i, greaterThan(0));
      final end = engine.indexOf('\n  }', engine.indexOf('Future<CycleResult> _retryBatch()',i));
      final body = engine.substring(i, end + 1);
      expect(body.contains("runCycle('retry', force: true)"), isTrue,
          reason: 'بلا force يبتلعه التراجعُ الأسّي بعد الإخفاقات الثمانية');
    });

    test('بطاقةُ الحَجر تُبلغ بالنتيجة الفعلية لا بالنية', () {
      expect(screen.contains('أُعيد إرسال العناصر المتوقفة'), isTrue);
      expect(screen.contains('ما زال الإرسال متعذراً'), isTrue);
      // الإعلانُ غيرُ المشروط القديم ذهب.
      expect(screen.contains("_snack('أُعيدت محاولة العناصر المتوقفة')"),
          isFalse);
    });
  });

  group('م211/٤ — خروجُ الكمبيوتر لا يصنع الشاشةَ الخضراء', () {
    test('الترتيب: logout قبل المسح، وexit بعده، ولا popUntil بعد المسح',
        () {
      final i = screen.indexOf('Future<void> _runLogout');
      final j = screen.indexOf('void _logoutAbortNotice');
      expect(i, greaterThan(0));
      expect(j, greaterThan(i));
      final body = screen.substring(i, j);

      final logoutAt = body.indexOf('authProvider.notifier).logout()');
      final resetAt = body.indexOf('runFactoryReset(ref)');
      final exitAt = body.indexOf('exit(0)');
      expect(logoutAt, greaterThan(0));
      expect(resetAt, greaterThan(0));
      expect(exitAt, greaterThan(0));
      expect(logoutAt, lessThan(resetAt),
          reason: 'logout يقرأ localDbProvider — يجب أن يسبق إبطالَه '
              'وحذفَ المفتاح، وإلا أُنشئت قاعدةٌ بمفتاحٍ محذوف');
      expect(exitAt, greaterThan(resetAt),
          reason: 'بعد المسح لا يُبنى إطارٌ قد يقرأ المزوّدَ المُبطل');
      // ولا تنقّلَ بين المسح والإغلاق: exit(0) يلي المسحَ مباشرةً داخل
      // فرع الكمبيوتر، وpopUntil (مسارُ الهاتف) خارجَه لا يُبلغ.
      // النداءُ الفعلي (navigator.popUntil) لا الكلمةُ — التعليقُ التوثيقي
      // في المصدر يذكرها (فخُّ «التأكيد على النص لا التعليق» من التسليم).
      expect(
          body.substring(resetAt, exitAt).contains('navigator.popUntil'),
          isFalse,
          reason: 'تنقّلٌ بين المسح والإغلاق يعيد بناء الواجهة فيُحيي '
              'القاعدةَ بمفتاحٍ محذوف');
    });

    test('إغلاقُ حوار الحجب مضمونٌ عبر navigator الملتقط لا context', () {
      final i = screen.indexOf('Future<void> _runLogout');
      final j = screen.indexOf('void _logoutAbortNotice');
      final body = screen.substring(i, j);
      // مسارُ الإجهاض يغلق الحوارَ قبل فحص mounted — فلا تعليقَ أبدياً.
      expect(body.contains('if (abort) {'), isTrue);
      final abortIdx = body.indexOf('if (abort) {');
      final popIdx = body.indexOf('navigator.pop()', abortIdx);
      final mountedIdx = body.indexOf('if (mounted)', abortIdx);
      expect(popIdx, greaterThan(abortIdx));
      expect(mountedIdx, greaterThan(popIdx),
          reason: 'pop أولاً ثم mounted — كان العكسُ يترك الحوارَ معلقاً');
    });
  });
}
