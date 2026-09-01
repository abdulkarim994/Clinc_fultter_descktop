/// م318 — 🔴 **إعادةُ التسمية كانت تُلغي حدَّ الاشتراك**.
///
/// ## بلاغُ المالك
///
/// «مشكلة عند اختيار عيادات نشطة (حسب الاشتراك): لو حوّلتها لاسمٍ ثانٍ
/// بصير عيادتين نشطات بدل وحدة — وهذا خطأ. وحدةٌ لا تصير بوضع القراءة
/// والثانية نشطة فقط ⇒ رح يحصل عيادة إضافية بهيك حالة.»
///
/// ## الآلية بالضبط
///
/// `active_clinics` تعيش في حمولة الترخيص (الخادم + تخبئةٌ محلية)، بينما
/// إعادةُ التسمية تكنس الصفوفَ و`app.config.clinics` **ولا تمسّها**. فتبقى
/// القائمةُ النشطةُ على **الاسم القديم** ⇒ `hasValidActive == false`.
///
/// 🔴 وكان `readonlyClinics` مشروطاً بـ`hasValidActive` فيُرجع **مجموعةً
/// فارغة** ⇒ **لا عيادةَ محميّة** ⇒ عيادتان تُكتبان على خطةٍ تسمح بواحدة.
/// أي أنّ **عطلاً في البيانات كان يُلغي القيدَ نفسَه** — وهو أسوأُ اتجاهٍ
/// يمكن أن يفشل فيه حدُّ اشتراك.
///
/// ## ما يحرسه هذا الملف
///
///   ١) **فشلٌ آمن**: اختيارٌ باطلٌ فوق الحدِّ ⇒ الكلُّ محميٌّ لا مفتوح.
///   ٢) **ومخرجٌ فوريّ**: `needsPick` صادقةٌ في تلك الحالة بالضبط، فلا
///      حجبَ بلا باب (درسُ «الحجبِ القاطع بلا مخرج»).
///   ٣) **ولا انحدار**: مع اختيارٍ صالحٍ النتيجةُ حرفياً كما كانت.
///   ٤) **والتسميةُ تحمل الاختيار**: فلا يُطلب من المالك اختيارٌ جديدٌ
///      لأنه غيّر اسماً — والطولُ لا يزيد بحال.
library;

import 'dart:convert';
import 'dart:io' as io;

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/license/clinic_access.dart';
import 'package:dental_clinic_flutter/features/auth/license_service.dart';
import 'package:flutter_test/flutter_test.dart';

ClinicAccess _access({
  required int max,
  required List<String> all,
  required List<String> active,
}) =>
    ClinicAccess(maxClinics: max, activeClinics: active, allClinics: all);

void main() {
  group('م318/أ — الاختيارُ الباطلُ يُغلق ولا يفتح', () {
    test('🔴 بعد إعادة التسمية: العيادةُ الزائدةُ تبقى محميّة', () {
      // خطةٌ بعيادةٍ واحدة · عيادتان · النشطةُ «أ» ثم أُعيدت تسميتُها «ج».
      final before = _access(max: 1, all: ['أ', 'ب'], active: ['أ']);
      expect(before.readonlyClinics, {'ب'},
          reason: 'الحالةُ السليمةُ قبل التسمية');

      final after = _access(max: 1, all: ['ج', 'ب'], active: ['أ']);
      expect(after.hasValidActive, isFalse,
          reason: 'الاختيارُ صار على اسمٍ لا وجودَ له — وهو أصلُ العطل');
      // 🔴 المطلوب: **واحدةٌ فقط** مكتوبٌ فيها — لا اثنتان ولا صفر.
      expect(after.allClinics.length - after.readonlyClinics.length, 1,
          reason: '🔴 عيادتان نشطتان على خطةٍ تسمح بواحدة ⇒ الحدُّ أُلغي '
              'بعطلِ بيانات (بلاغُ المالك حرفياً)');
      expect(after.readonlyClinics, {'ب'},
          reason: 'وبترتيبِ الحساب يقع الاختيارُ على المُعاد تسميتُها');
      expect(after.isReadonly('ج'), isFalse);
    });

    test('٢ — والمخرجُ فوريٌّ: نافذةُ الاختيار تُطلب في هذه الحالة', () {
      final after = _access(max: 1, all: ['ج', 'ب'], active: ['أ']);
      expect(after.needsPick, isTrue,
          reason: '🔴 حجبٌ بلا بابٍ — وهو الخطأُ الذي أقفل أسرةً أربعةَ أشهر');
    });

    test('٣ — ولا يُنشئ الحجبُ عيادةً ولا يوسّع الحدّ', () {
      final after = _access(max: 1, all: ['ج', 'ب'], active: ['أ']);
      expect(after.canAddClinic, isFalse,
          reason: '🔴 خانةٌ حرّةٌ من عطلٍ = عيادةٌ إضافيةٌ مجاناً');
    });
  });

  group('م318/ب — لا انحدارَ على الحالات السليمة', () {
    test('اختيارٌ صالحٌ فوق الحدّ: النتيجةُ كما كانت حرفياً', () {
      final a = _access(max: 2, all: ['أ', 'ب', 'ج'], active: ['أ', 'ب']);
      expect(a.hasValidActive, isTrue);
      expect(a.readonlyClinics, {'ج'});
      expect(a.needsPick, isFalse);
    });

    test('ضمن الحدّ ⇒ لا حجبَ إطلاقاً (ولو كان الاختيارُ قديماً باطلاً)', () {
      final a = _access(max: 3, all: ['أ', 'ب'], active: ['قديمة']);
      expect(a.overLimit, isFalse);
      expect(a.readonlyClinics, isEmpty,
          reason: '🔴 حجبٌ بلا سببٍ — الحدُّ يتّسع لكلِّ عياداته');
    });

    test('بلا حدٍّ (0) ⇒ لا حجبَ ولا اختيار', () {
      final a = _access(max: 0, all: ['أ', 'ب', 'ج'], active: const []);
      expect(a.readonlyClinics, isEmpty);
      expect(a.needsPick, isFalse);
      expect(a.canAddClinic, isTrue);
    });
  });

  group('م318/ج — التسميةُ تحمل الاختيار', () {
    late LocalDb db;

    setUp(() {
      db = LocalDb.open(':memory:');
      db.execute(
          "INSERT OR REPLACE INTO metadata(key, value, updated_at) "
          "VALUES ('license.cache', ?, datetime('now'))",
          [
            jsonEncode({
              'features': {
                'max_clinics': 1,
                'active_clinics': ['أ'],
              }
            })
          ]);
    });
    tearDown(() => db.close());

    LicenseService svc() => LicenseService(db);

    test('١ — النشطةُ تُعاد تسميتُها فيبقى الحجبُ على الأخرى وحدَها', () {
      expect(svc().renameActiveClinic('أ', 'ج'), isTrue);
      final acc = ClinicAccess(
        maxClinics: 1,
        activeClinics: svc().cachedActiveClinics(),
        allClinics: const ['ج', 'ب'],
      );
      expect(acc.hasValidActive, isTrue,
          reason: '🔴 الاختيارُ لم يتبع الاسم ⇒ يُطلب اختيارٌ بلا داعٍ');
      expect(acc.readonlyClinics, {'ب'});
      expect(acc.needsPick, isFalse);
    });

    test('٢ — 🔴 ولا تزيد الطولَ: استبدالُ اسمٍ باسمٍ لا إضافة', () {
      svc().renameActiveClinic('أ', 'ج');
      expect(svc().cachedActiveClinics(), ['ج']);
    });

    test('٣ — ودمجُ اسمين لا يُكرِّر ولا يفتح خانة', () {
      db.execute(
          "UPDATE metadata SET value = ? WHERE key = 'license.cache'",
          [
            jsonEncode({
              'features': {
                'max_clinics': 2,
                'active_clinics': ['أ', 'ج'],
              }
            })
          ]);
      expect(svc().renameActiveClinic('أ', 'ج'), isTrue);
      expect(svc().cachedActiveClinics(), ['ج'],
          reason: '🔴 تكرارٌ في القائمة يستهلك خانةً وهميّة');
    });

    test('٤ — واسمٌ غيرُ نشطٍ لا يمسّ القائمة', () {
      expect(svc().renameActiveClinic('ب', 'د'), isFalse);
      expect(svc().cachedActiveClinics(), ['أ']);
    });

    test('٥ — ولا تُنشئ قائمةً حيث لا ترخيص', () {
      db.execute("DELETE FROM metadata WHERE key = 'license.cache'");
      expect(svc().renameActiveClinic('أ', 'ج'), isFalse);
      expect(svc().cachedActiveClinics(), isEmpty);
    });
  });

  group('م318/د — الحارسُ البنيويّ: المسارانِ يحملان الاختيار', () {
    test('«كامل السجل» و«الجديدة فقط» كلاهما ينادي الحمل', () {
      final src = ioRead('lib/features/settings/settings_screen.dart');
      final i = src.indexOf('void _applyRenameAll(');
      final j = src.indexOf('void _applyRenameNewOnly(');
      expect(i, greaterThan(0));
      expect(j, greaterThan(0));
      expect(src.substring(i, i + 900).contains('_carryActiveClinicRename'),
          isTrue,
          reason: '🔴 «كامل السجل» لا يحمل الاختيار ⇒ يعود بلاغُ المالك');
      expect(src.substring(j, j + 900).contains('_carryActiveClinicRename'),
          isTrue,
          reason: '🔴 «الجديدة فقط» لا يحمل الاختيار');
    });

    test('وشاشةُ الإعدادات واحدةٌ للجهازين (قاعدةُ المنصّتين)', () {
      // لا نسخةَ إعداداتٍ خاصةٌ بالمكتب تُعيد التسميةَ بمسارٍ ثانٍ.
      expect(
          ioExists('lib/features/desktop/screens/settings_desktop.dart'),
          isFalse,
          reason: '🔴 نسخةٌ ثانيةٌ للإعدادات ⇒ الإصلاحُ قد يصل جهازاً دون '
              'آخر (درسُ م230)');
    });
  });
}

String ioRead(String path) => io.File(path).readAsStringSync();
bool ioExists(String path) => io.File(path).existsSync();
