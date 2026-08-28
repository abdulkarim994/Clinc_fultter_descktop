/// اختبار م252 — هويةُ DENTSHINE تصمد في أوتلوك لا في جيميل وحدَه.
///
/// بلاغُ المالك (2026-08-29) بلقطتين متقابلتين: في جيميل يظهر الاسمُ
/// `DENTSHINE` كاملاً على شريطٍ أخضرَ داكن، وفي `outlook.live.com` يُقرأ
/// **«DENT PRO»** — أي أن `SHINE` اختفى.
///
/// الجذر — مقيسٌ لا مفترَض: ترويسةُ القالبين كانت
/// `background:linear-gradient(160deg,#17392d,#0e2820)` وحدَه. وأوتلوك لا
/// يدعم التدرّجات، فيُسقط **إعلانَ `background` كلَّه** (لا التدرّجَ فقط)
/// ⇒ يصير خلفُ الترويسة أبيضَ، و`SHINE` مكتوبٌ بـ`#ffffff` ⇒ أبيضُ على
/// أبيضَ لا يُرى. ولا يسقط شيءٌ ولا يُبلَّغ عن خطأ — العطلُ **بصريٌّ صامت**،
/// وهو أخطرُ ما في قوالب البريد.
///
/// العلاج: لونٌ صلبٌ يسبق التدرّجَ في السلسلة نفسِها (فيبقى قائماً حين
/// يسقط التدرّج)، ومعه سمةُ `bgcolor` لمن يجرّد CSS أصلاً. والتدرّجُ يبقى
/// تحسيناً لمن يفهمه — لا يُحذف ولا يُقدَّم عليه.
///
/// ما يحرسه هذا الاختبار:
///   • كلُّ عنصرٍ فيه `linear-gradient` يحمل `background-color` **قبله**.
///   • ويحمل سمةَ `bgcolor` صريحة.
///   • والقالبان **كلاهما** — قاعدةُ النظير §17-٣: هويةٌ واحدةٌ في كلِّ
///     رسالةٍ يراها المستخدم، فلا يُصلَح أحدُهما دون الآخر.
///   • ونصٌّ أبيضُ لا يُكتب إلا داخل عنصرٍ خلفُه مضمونٌ — وهو ما يجعل
///     هذا الحاجزَ ذا معنى بدل أن يكون فحصَ شكلٍ محض.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// قوالبُ بريد المصادقة — تُقرأ من المستودع لا من الخادم.
const _templates = <String>[
  'supabase/templates/confirmation_email.html',
  'supabase/templates/recovery_email.html',
];

/// يلتقط كلَّ وسمِ `<td …>` مع سماته كاملةً.
final _tdRe = RegExp(r'<td\b[^>]*>', caseSensitive: false, dotAll: true);

void main() {
  for (final path in _templates) {
    final name = path.split('/').last;

    test('م252: $name — لا تدرّجَ بلا لونٍ صلبٍ يسبقه', () {
      final html = File(path).readAsStringSync();
      final withGradient = _tdRe
          .allMatches(html)
          .map((m) => m.group(0)!)
          .where((tag) => tag.contains('linear-gradient'))
          .toList();

      expect(
        withGradient,
        isNotEmpty,
        reason: 'الترويسةُ الملوّنة هي هويةُ الرسالة — إن زالت فقد تغيّر '
            'القالبُ جذرياً ويحتاج هذا الحاجزُ مراجعة',
      );

      for (final tag in withGradient) {
        final solid = tag.indexOf('background-color:');
        final grad = tag.indexOf('linear-gradient');

        expect(
          solid,
          greaterThanOrEqualTo(0),
          reason: 'أوتلوك يُسقط إعلانَ background كلَّه حين لا يفهم '
              'التدرّج ⇒ خلفٌ أبيضُ يبتلع النصَّ الأبيض',
        );
        expect(
          solid < grad,
          isTrue,
          reason: 'الترتيبُ هو الإصلاحُ نفسُه: اللونُ الصلبُ يسبق، '
              'فيبقى قائماً حين يسقط الإعلانُ التالي',
        );
        expect(
          RegExp(r'\bbgcolor\s*=', caseSensitive: false).hasMatch(tag),
          isTrue,
          reason: 'عملاءُ بريدٍ يجرّدون CSS كاملاً — السمةُ آخرُ حاجز',
        );
      }
    });

    test('م252: $name — النصُّ الأبيضُ داخلَ خلفيةٍ مضمونةٍ وحدَه', () {
      final html = File(path).readAsStringSync();
      // النصُّ الأبيضُ في هذه القوالب هو «SHINE» في الترويسة وحدَه.
      final whites = RegExp(r'color:\s*#ffffff', caseSensitive: false)
          .allMatches(html)
          .length;
      expect(whites, 1,
          reason: 'أيُّ نصٍّ أبيضَ جديدٍ يحتاج نفسَ ضمانِ الخلفية — '
              'راجعه بدل تعديل هذا الرقم');

      final header = _tdRe
          .allMatches(html)
          .map((m) => m.group(0)!)
          .firstWhere((t) => t.contains('background-color:'),
              orElse: () => '');
      expect(header, isNotEmpty);
      expect(html.contains('DENT<span style="color:#ffffff;">SHINE</span>'),
          isTrue,
          reason: 'شكلُ الاسم جزءٌ من الهوية — DENT ذهبيّ وSHINE أبيض');
    });
  }

  test('م252: القالبان متطابقان في ترويستهما (هويةٌ واحدة)', () {
    String header(String p) {
      final tag = _tdRe
          .allMatches(File(p).readAsStringSync())
          .map((m) => m.group(0)!)
          .firstWhere((t) => t.contains('linear-gradient'));
      return tag;
    }

    expect(
      header(_templates[0]),
      header(_templates[1]),
      reason: 'قاعدةُ النظير §17-٣: إصلاحُ قالبٍ دون توأمِه يُنتج هويتين',
    );
  });
}
