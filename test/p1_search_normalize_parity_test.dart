/// البحث الموحّد — **تكافؤُ تطبيع Dart مع `norm_name`/`norm_phone` الخادميّتين**.
///
/// ## لماذا شرطٌ لا زينة
/// الدلاءُ (تامّ/بادئة/احتواء) والـkeyset كلُّها مبنيّةٌ على الاسم المطبَّع.
/// تطبيعٌ يفترق بحرفٍ بين الطبقتين ⇒ «تامّ» عند العميل «احتواءٌ» عند الخادم،
/// ومفتاحُ صفحةٍ لا يطابق ما أعاده الخادم ⇒ نتائجُ تتكرّر أو تضيع.
///
/// ## ما يُحرَس
///  1. جدولُ حالاتٍ عدائية: أ/إ/آ/ا · ى/ي · ة/ه · التطويل · التشكيل · فراغاتٌ
///     طرفيةٌ وداخلية · لاتينيةٌ بحالة أحرف · أرقامٌ عربيةٌ للهاتف.
///  2. 🔴 **مفسِّرٌ لسلسلة REPLACE في ملف الهجرة 0110 نفسِه**: تُقرأ أزواجُ
///     (من، إلى) من نصِّ `norm_name` وتُطبَّق بترتيبها ثم TRIM/LOWER ثم
///     التطويل — والناتجُ يجب أن يساوي `normalizeSearchName` على كلِّ حالة.
///     فإضافةُ حرفٍ إلى SQL وحدَها (أو إلى Dart وحدَها) تُسقط الاختبار.
///  3. الشاهدُ السالب: مفسِّرٌ «أُسقطت منه خطوةُ التطويل» يجب أن **يفترق** عن
///     المطبِّع — يُثبت أنّ المقارنةَ في (2) تمسك الافتراقَ فعلاً لا تمرّ دائماً.
///     وكذلك `String.trim()` (يقصّ \n) يفترق عن TRIM الخادميّ (فراغاتٌ فقط).
///
/// والشاهدُ الخادميُّ المقابل (قراءةٌ فقط، على المعزول) في ذيل ملف 0110.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/core/search/normalize.dart';
import 'package:flutter_test/flutter_test.dart';

/// (المُدخَل، المتوقَّع حرفياً من `public.norm_name`).
const _nameCases = <(String, String)>[
  ('أحمد', 'احمد'),
  ('إحمد', 'احمد'),
  ('آحمد', 'احمد'),
  ('احمد', 'احمد'),
  ('ٱحمد', 'احمد'),
  ('مصطفى', 'مصطفي'), // ى ⇒ ي
  ('مصطفي', 'مصطفي'),
  ('فاطمة', 'فاطمه'), // ة ⇒ ه
  ('فاطمه', 'فاطمه'),
  ('هيئة', 'هييه'), // ئ ⇒ ي
  ('مؤمن', 'مومن'), // ؤ ⇒ و
  ('محـــمد', 'محمد'), // تطويل
  ('مُحَمَّد', 'محمد'), // تشكيل
  ('عبدُالله ٰ', 'عبدالله'), // ضمّة + ألفٌ خنجرية (بعد القصّ: «ٰ» تُنزع)
  ('  أحمد  ', 'احمد'), // فراغان طرفيان
  ('أحمد  علي', 'احمد علي'), // طيّ الفراغات الداخلية (0133 + normalizeSearchName)
  ('Ahmed ALI', 'ahmed ali'),
  ('ـأحمد', 'احمد'), // تطويلٌ بادئ
  ('ـ أحمد', 'احمد'), // trim بعد إزالة التطويل في 0133
  ('ليلى 0912', 'ليلي 0912'), // الأرقامُ كما كُتبت
  ('سارة ٣', 'ساره ٣'), // الأرقامُ العربيةُ في الاسم لا تُطوى (تُطابَق كما كُتبت)
  ('', ''),
];

/// (المُدخَل، المتوقَّع من `public.norm_phone` بنسخة م417).
const _phoneCases = <(String, String)>[
  ('٠٩١٢٣٤٥٦٧٨', '912345678'),
  ('۰۹۱۲۳۴۵۶۷۸', '912345678'),
  ('+218 91-234 5678', '912345678'),
  ('00218912345678', '912345678'),
  ('(091) 234.567/8', '912345678'),
  ('0912345678', '912345678'),
  ('', ''),
];

/// يستخرج سلسلةَ REPLACE من نصِّ `norm_name` في ملف الهجرة 0133.
List<(String, String)> _sqlPairs(String sql) {
  final start = sql.indexOf('create or replace function public.norm_name');
  expect(start, greaterThan(-1), reason: 'norm_name غائبةٌ عن 0133');
  final bodyStart = sql.indexOf('REPLACE(', start);
  final bodyEnd = sql.indexOf(r'$body$', bodyStart);
  final body = sql.substring(bodyStart, bodyEnd);
  expect(body, contains('LOWER(TRIM('),
      reason: 'البنية: btrim(regexp_replace(REPLACE(LOWER(TRIM(<السلسلة>)),التطويل), \' +\', \' \', \'g\'))');
  return [
    for (final m in RegExp(r",'([^']*)','([^']*)'\)").allMatches(body))
      (m.group(1)!, m.group(2)!),
  ];
}

/// مفسِّرُ SQL (0133): السلسلةُ الداخلية ⇒ TRIM ⇒ LOWER ⇒ التطويل ⇒ طيُّ الفراغات ⇒ btrim.
String _interpret(List<(String, String)> pairs, String input,
    {bool dropLast = false}) {
  var x = input;
  for (final (a, b) in pairs.take(pairs.length - 1)) {
    x = x.replaceAll(a, b);
  }
  x = sqlTrim(x).toLowerCase();
  if (!dropLast) {
    final (a, b) = pairs.last;
    x = x.replaceAll(a, b);
    x = sqlTrim(x.replaceAll(RegExp(' +'), ' '));
  }
  return x;
}

void main() {
  late List<(String, String)> pairs;

  setUpAll(() {
    pairs = _sqlPairs(
      File('supabase/migrations/0133_speed_scale_audit_fixes.sql')
          .readAsStringSync(),
    );
  });

  group('١ — جدولُ الحالات', () {
    for (final (input, want) in _nameCases) {
      test('الاسم «$input» ⇒ «$want»', () {
        expect(normalizeSearchName(input), want);
      });
    }
    for (final (input, want) in _phoneCases) {
      test('الهاتف «$input» ⇒ «$want»', () {
        expect(normalizeSearchPhone(input), want);
      });
    }

    test('شكلُ الاستعلام الرقميّ (is_phone)', () {
      // التطبيعُ ينزع الأصفار البادئة (091 ⇒ 91) فالثلاثةُ أرقامٍ تُحسب بعده —
      // توأمُ `norm_phone` على الخادم: ٠٩١ لا تكفي، و٠٩١٢ ⇒ 912 تكفي.
      expect(isPhoneLikeQuery('٠٩١'), isFalse);
      expect(isPhoneLikeQuery('٠٩١٢'), isTrue);
      expect(isPhoneLikeQuery('091-2'), isTrue);
      expect(isPhoneLikeQuery('09'), isFalse, reason: 'أقلُّ من 3 أرقام');
      expect(isPhoneLikeQuery('0'), isFalse);
      expect(isPhoneLikeQuery('777XJ'), isFalse, reason: 'رقمُ ملفٍّ لا هاتف');
      expect(isPhoneLikeQuery('أحمد 091'), isFalse);
    });

    test('تهريبُ LIKE: \\ أوّلاً ثم % ثم _', () {
      expect(escapeLikePattern(r'a\b%c_d'), r'a\\b\%c\_d');
    });
  });

  group('٢ — 🔴 سلسلةُ SQL في 0110 == المطبِّع في Dart', () {
    test('البنية: 22 تشكيلاً + 8 طيّات + التطويل', () {
      expect(pairs.length, 31);
      expect(pairs.take(22).every((p) => p.$2.isEmpty), isTrue);
      expect(pairs.last, ('ـ', ''));
      final stripped = {for (final p in pairs.take(22)) p.$1.runes.single};
      expect(stripped, {
        for (var c = 0x064B; c <= 0x065F; c++) c,
        0x0670,
      });
    });

    test('كلُّ حالةٍ في الجدول: المفسِّر == normalizeSearchName', () {
      for (final (input, want) in _nameCases) {
        expect(_interpret(pairs, input), want, reason: 'SQL: «$input»');
        expect(_interpret(pairs, input), normalizeSearchName(input),
            reason: 'افتراقٌ بين الطبقتين على «$input»');
      }
    });

    test('ومدخلاتٌ عشوائيةٌ حتميّة (بذرةٌ ثابتة) من أبجديةٍ عدائية', () {
      const alphabet = [
        'أ', 'إ', 'آ', 'ٱ', 'ا', 'ة', 'ه', 'ى', 'ي', 'ئ', 'ؤ', 'و', 'ـ', //
        'َ', 'ُ', 'ِ', 'ّ', 'ْ', 'ٰ', 'ً', ' ', 'A', 'b', '1', '٣', 'م',
      ];
      var seed = 20261022;
      int next() => seed = (seed * 1103515245 + 12345) & 0x7fffffff;
      for (var n = 0; n < 400; n++) {
        final len = next() % 9;
        final s = StringBuffer();
        for (var i = 0; i < len; i++) {
          s.write(alphabet[next() % alphabet.length]);
        }
        final input = s.toString();
        expect(_interpret(pairs, input), normalizeSearchName(input),
            reason: 'افتراقٌ على «$input»');
      }
    });
  });

  group('٣ — الشاهدُ السالب: المقارنةُ تمسك الافتراق', () {
    test('مفسِّرٌ بلا خطوة التطويل يفترق عن المطبِّع', () {
      expect(_interpret(pairs, 'محـمد', dropLast: true),
          isNot(normalizeSearchName('محـمد')));
    });

    test('String.trim() ليس TRIM الخادميّ: \\n حول الاسم يبقى في الطبقتين', () {
      const input = '\nأحمد';
      expect(normalizeSearchName(input), '\nاحمد');
      expect(_interpret(pairs, input), '\nاحمد');
      expect(input.trim(), isNot(contains('\n')),
          reason: 'لو استُعمل trim() لافترق العميلُ عن الخادم هنا');
    });
  });
}
