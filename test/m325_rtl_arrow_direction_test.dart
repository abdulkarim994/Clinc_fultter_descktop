/// م325 — 🔴 **اتجاهُ الأسهم في RTL: انعكاسٌ مزدوجٌ عمّ التطبيقَ كلَّه**
///
/// ## بلاغُ المالك (بلقطة شاشة)
///
/// «الاسم في الكمبيوتر عند التنقّل للأسبوع التالي والسابق سهمين واحد يمين
/// ويسار **مقلوبين** لازم بالعكس… أيضاً بالحجز وبالدور نفس الشي معوكسات.
/// تأكّد من **كل الأسهم** على الكمبيوتر والهاتف يكونوا بالاتجاه الصحيح.»
///
/// ## القاعدةُ التي يحرسها هذا الملف
///
/// أيقوناتُ Material الاتجاهيةُ تحمل `matchTextDirection: true`، فـ**Flutter
/// يعكسها تلقائياً** حين تكون الجهةُ RTL:
///
/// | ما يُكتب | كيف يُرسم في LTR | كيف يُرسم في **RTL** |
/// |---|---|---|
/// | `Icons.chevron_left` | `‹` | **`›`** |
/// | `Icons.chevron_right` | `›` | **`‹`** |
/// | `Icons.arrow_back` | `←` | **`→`** |
///
/// ⇒ **تُكتب الأيقونةُ بالمعنى المنطقيِّ (LTR)، ويتولّى Flutter العكسَ.**
/// فمن يكتب «الاتجاه البصريَّ المطلوب في RTL» يُنتج **انعكاساً مزدوجاً**
/// فيظهر السهمُ مقلوباً — وهو ما وقع في **٢٦ موضعاً**.
///
/// ## البرهانُ الذي حسم الفرضيتين
///
/// اللقطةُ وحدَها **لا تُميّز**: «انعكاسُ الأيقونة» و«انعكاسُ ترتيب الصف»
/// كلاهما يُنتج ما رآه المالك. والشاهدُ الفاصلُ في اللقطة نفسِها:
/// `queue_screen.dart` زرُّ الرجوع يستعمل **`Icons.arrow_back_rounded`** —
/// سهمٌ يشير يساراً بتعريفه — واللقطةُ تُظهره **`→` يميناً**. ولا يُنتج ذلك
/// إلا العكسُ التلقائيُّ للأيقونة؛ فلو كان الترتيبُ هو المعكوس لبقي `←`.
///
/// ## ولماذا حارسٌ نصّيٌّ لا اختبارُ ودجة
///
/// الاتجاهُ خاصّيةُ **رسمٍ** داخل محرّك الخطوط، فلا يقرأه `find.byIcon`
/// ولا يُظهره اختبارُ ودجة إلا بلقطةٍ ذهبية. والحارسُ النصّيُّ يمسك
/// **القرارَ** في مصدره: أيُّ أيقونةٍ اختِيرت لأيِّ نيّة. وهو نمطُ المشروع
/// نفسُه (حارسُ الأعلام · حارسُ الطباعة · حارسُ الإشعارات).
library;

import 'dart:io' as io;

import 'package:flutter_test/flutter_test.dart';

/// أسطرُ الكودِ الحيِّ فقط — التعليقاتُ العربيةُ تحوي أسماءَ الأيقونات
/// حرفياً، وحارسٌ لا يُسقطها يُعطي نتيجةً كاذبة (درسُ `liveCode()`).
List<String> _live(String path) => io.File(path)
    .readAsLinesSync()
    .where((l) {
      final t = l.trimLeft();
      return !t.startsWith('//') && !t.startsWith('///');
    })
    .toList();

List<String> _dartFiles() => io.Directory('lib')
    .listSync(recursive: true)
    .whereType<io.File>()
    .where((f) => f.path.endsWith('.dart'))
    .map((f) => f.path)
    .toList()
  ..sort();

/// نافذةٌ حول سطرٍ — تُستعمل للفحوص الفضفاضة وحدَها.
String _window(List<String> lines, int i, {int r = 7}) =>
    lines.sublist((i - r).clamp(0, lines.length), (i + r + 1).clamp(0, lines.length))
        .join('\n');

/// 🔴 **أقربُ أيقونةِ شيفرون** إلى سطرِ النيّة — لا أيَّ أيقونةٍ في نافذة.
///
/// أوّلُ صياغةٍ لهذا الحارس فحصت النافذةَ كلَّها (±7) فأعطت **إيجابيتين
/// كاذبتين** على ترقيم جدول المكتب: زرَّا «السابقة» و«التالية» متلاصقان،
/// فنافذةُ كلٍّ منهما تحوي أيقونةَ الآخر. والنيّةُ تُقاس بأقربِ أيقونةٍ
/// إليها لا بجيرانها.
///
/// (وهذا الدرسُ عينُه: **حارسٌ يمرّ أو يسقط لسببٍ خاطئ لا يُثبت شيئاً**.)
String? _nearestChevron(List<String> lines, int i, {int r = 6}) {
  for (var d = 0; d <= r; d++) {
    for (final j in {i - d, i + d}) {
      if (j < 0 || j >= lines.length) continue;
      if (lines[j].contains('Icons.chevron_left')) return 'left';
      if (lines[j].contains('Icons.chevron_right')) return 'right';
    }
  }
  return null;
}

void main() {
  group('م325/أ — 🔴 لا انعكاسَ مزدوجٍ في أزواج التنقّل', () {
    // النيّةُ ⇒ الأيقونةُ الصحيحة (بالمعنى المنطقيِّ LTR).
    //   «السابق» = رجوعٌ ⇒ chevron_left   (يُرسم `›` في RTL)
    //   «التالي»  = تقدّمٌ ⇒ chevron_right  (يُرسم `‹` في RTL)
    const prevIntent = [
      "Key('appt-week-prev')", "Key('queue-day-prev')", "Key('xv-prev')",
      "'الأسبوع السابق'", "'السابق'", "'السابقة'",
    ];
    const nextIntent = [
      "Key('appt-week-next')", "Key('queue-day-next')", "Key('xv-next')",
      "'الأسبوع التالي'", "'التالي'", "'التالية'",
    ];

    test('🔴 «السابق» لا يستعمل chevron_right أبداً', () {
      final bad = <String>[];
      for (final f in _dartFiles()) {
        final L = _live(f);
        for (var i = 0; i < L.length; i++) {
          if (!prevIntent.any(L[i].contains)) continue;
          if (_nearestChevron(L, i) == 'right') {
            bad.add('$f:${i + 1}  ${L[i].trim()}');
          }
        }
      }
      expect(bad, isEmpty,
          reason: '🔴 انعكاسٌ مزدوج: «السابق» مع chevron_right يُرسم في RTL '
              'سهماً **يساراً** — وهو عكسُ المعنى. استعمل chevron_left '
              'ويعكسه Flutter إلى `›` تلقائياً.\n${bad.join("\n")}');
    });

    test('🔴 و«التالي» لا يستعمل chevron_left أبداً', () {
      final bad = <String>[];
      for (final f in _dartFiles()) {
        final L = _live(f);
        for (var i = 0; i < L.length; i++) {
          if (!nextIntent.any(L[i].contains)) continue;
          if (_nearestChevron(L, i) == 'left') {
            bad.add('$f:${i + 1}  ${L[i].trim()}');
          }
        }
      }
      expect(bad, isEmpty,
          reason: '🔴 «التالي» مع chevron_left يُرسم في RTL سهماً **يميناً**.'
              ' استعمل chevron_right.\n${bad.join("\n")}');
    });

    test('والأزواجُ الأربعةُ موجودةٌ فعلاً (فحصٌ مضادٌّ: لا حارسَ على فراغ)',
        () {
      var found = 0;
      for (final f in _dartFiles()) {
        final src = _live(f).join('\n');
        for (final k in const [
          "Key('appt-week-prev')",
          "Key('queue-day-prev')",
          "Key('xv-prev')",
          "'السابقة'", // ترقيمُ جدول المكتب
        ]) {
          if (src.contains(k)) found++;
        }
      }
      expect(found, greaterThanOrEqualTo(4),
          reason: '🔴 حارسٌ يمرّ لأنه لم يجد ما يفحصه = حارسُ زينة. '
              'إن نُقلت المفاتيحُ فحدِّث القائمةَ أعلاه.');
    });
  });

  group('م325/ب — 🔴 أزرارُ الرجوع بأيقونةٍ واحدة', () {
    test('لا `arrow_forward_rounded` في lib إطلاقاً', () {
      final bad = <String>[];
      for (final f in _dartFiles()) {
        final L = _live(f);
        for (var i = 0; i < L.length; i++) {
          if (L[i].contains('Icons.arrow_forward')) {
            bad.add('$f:${i + 1}  ${L[i].trim()}');
          }
        }
      }
      expect(bad, isEmpty,
          reason: '🔴 `arrow_forward` يُرسم في RTL سهماً **يساراً** — فزرُّ '
              'رجوعٍ يستعمله يشير إلى الجهة الخطأ. كلُّ أزرار الرجوع في '
              'التطبيق تستعمل `arrow_back_rounded` (يُعكس إلى `→`)، وكان '
              '`treasury_tables.dart` وحدَه شاذّاً.\n${bad.join("\n")}');
    });

    test('و`arrow_back_rounded` مستعملٌ فعلاً (الأيقونةُ المعتمدة)', () {
      var n = 0;
      for (final f in _dartFiles()) {
        n += _live(f).where((l) => l.contains('Icons.arrow_back')).length;
      }
      expect(n, greaterThanOrEqualTo(6),
          reason: 'أزرارُ الرجوع موجودةٌ ومُوحَّدة');
    });
  });

  group('م325/ج — أوّلُ صفحةٍ وآخرُها', () {
    test('🔴 «الأولى» = first_page و«الأخيرة» = last_page', () {
      final L = _live('lib/features/desktop/widgets/desktop_table.dart');
      for (var i = 0; i < L.length; i++) {
        if (L[i].contains("'الأولى'")) {
          expect(_window(L, i, r: 2).contains('Icons.first_page'), isTrue,
              reason: '🔴 «الأولى» بـlast_page تُرسم في RTL `‹|` — '
                  'وهي تشير إلى آخر الصفحات لا أوّلها');
        }
        if (L[i].contains("'الأخيرة'")) {
          expect(_window(L, i, r: 2).contains('Icons.last_page'), isTrue,
              reason: '🔴 «الأخيرة» بـfirst_page مقلوبةٌ للسبب نفسِه');
        }
      }
    });
  });
}
