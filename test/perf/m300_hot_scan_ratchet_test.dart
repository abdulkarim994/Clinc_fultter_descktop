/// م300/ي-13 — **المرحلةُ ٤: الحارسُ الدائم** — مِسنَنةٌ تمنع رجوعَ المسحِ
/// الكامل إلى مساراتِ الرسم.
///
/// ## لماذا حارسٌ بنيويٌّ لا وصيّةٌ في تقرير
///
/// عاد هذا العيبُ في هذا المشروع **مرّاتٍ**، وكلَّ مرّةٍ من بابٍ آخر:
///
///   • م225 — المختبراتُ المكتبية: مسحٌ لكلِّ حرفِ بحث.
///   • م276 — سجلُّ التحاليل: يُبنى في كلِّ إطار.
///   • م291 — ثم مزوّدُه يقرأ الجدولَ كلَّه.
///   • م293 — ثم `_movesTable` **داخلَ نفسِ الشاشة** تمسح الثلاثةَ في كلِّ
///     إطار (فمكسبُ م291 ذهب وبقي أثقلُ جزءٍ خارجَه).
///   • م294 — ثم بان أنّ الفهرسَ نفسَه لا يحتاج القراءةَ أصلاً.
///
/// ⇒ **أربعةُ ميلستوناتٍ على شاشةٍ واحدة.** فالوصايا لا تكفي: يلزم اختبارٌ
/// **يسقط** عند الموضع الجديد.
///
/// ## ولماذا **مِسنَنةٌ** لا منعٌ مطلق
///
/// منعٌ مطلقٌ (`getAll()` = صفرٌ في كلِّ مسارِ رسم) يسقط **اليوم** على خمسةِ
/// مواضعَ قائمةٍ لها أسبابٌ قائمة — فيصير حاجزاً أحمرَ دائماً **يُتجاهَل**،
/// و§17-٤ صريحة: **حاجزٌ يُتجاهل أسوأُ من لا حاجز**.
///
/// فالمِسنَنة: خطٌّ أساسٌ مُقاسٌ لكلِّ ملف، و**لا يُسمح بتجاوزه**. والنقصُ
/// مسموحٌ دائماً — بل **يُطلب** أن يُحدَّث الخطُّ عند النقص، فلا يبقى سقفاً
/// يسمح برجوعِ ما أُصلح.
///
/// ## وثلاثةُ قراراتِ تصميمٍ في الفحص نفسِه
///
/// ١) **القطعُ بعدِّ الأقواس لا بالمسافات البادئة**: التنسيقُ يكسر أيَّ فحصٍ
///    يتّكل على الإزاحة (مصيدةٌ وقعت في م281: المُنسِّقُ يقطع السطرَ بين
///    `ref.watch(` واسمِ المزوّد).
/// ٢) **والتعليقاتُ تُستبعد**: مصيدةٌ موثّقةٌ في هذا المشروع — حارسٌ بقي
///    أخضرَ لأنّ النصَّ الذي يفحصه كان في **تعليقٍ** لا في كود.
/// ٣) **ويُفحص `builder:` و`onChanged:` أيضاً لا `build` وحدَه**: عيبُ م225
///    كان في `onChanged`، وعيبُ `installment_dialog` في `StatefulBuilder`
///    — ولا يمرّان بـ`Widget build` إطلاقاً.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// ══ الخطُّ الأساسُ المقاس (2026-08-31) ══
///
/// 🔴 **لا يُزاد رقمٌ هنا أبداً.** إن سقط الاختبارُ فالعلاجُ في الكود لا في
/// هذا الجدول: انقلْ القراءةَ إلى مزوّدٍ مذكَّرٍ أو مصدرٍ مقصور.
///
/// وسببُ كلِّ بقيّةٍ مكتوبٌ — فلا يُظنّ سهواً:
const _buildBaseline = <String, int>{
  // تفصيلُ حالةِ التركيبات: قراءتان عند فتحِ تفاصيلِ حالةٍ. تحتاج مراجعةً
  // عابرةً للشهور (`allPros`/`allDebts` — م157)، فتقصيرُها يُخفي دفعاتِ
  // ديونِ الشهور السابقة. المخرجُ: مزوّدٌ مذكَّرٌ لا تضييق.
  'features/finance/treasury_tables.dart': 2,
};

/// `builder:` و`StatefulBuilder` — لا تمرّ بـ`Widget build` فتفوت الفحصَ
/// الأول.
const _builderBaseline = <String, int>{
  // حوارُ دفعاتِ الدين: يُعيد قراءةَ السجلات في كلِّ إعادةِ بناءٍ للحوار.
  'features/finance/installment_dialog.dart': 2,
  // شاشةُ الحجوزات المكتبية: قراءةٌ **طازجةٌ بقصدٍ موثَّق** (قرارُ منعِ
  // تعارضٍ يكتب أو لا يكتب — §17-٢: ما يكتب أو يمنع يقرأ طازجاً).
  'features/desktop/screens/appointments_desktop.dart': 1,
};

/// `onChanged`/`onSearch` — بابُ عيبِ م225 (مسحٌ لكلِّ حرف). **صفرٌ اليوم،
/// ويجب أن يبقى صفراً**: لا سببَ مشروعَ لمسحِ جدولٍ بين ضغطةِ حرفٍ وظهورِه.
const _onChangeBaseline = <String, int>{};

/// الشيفرةُ الحيّةُ بلا تعليقات.
List<String> _liveLines(File f) => [
      for (final l in f.readAsLinesSync())
        if (!l.trimLeft().startsWith('//')) l,
    ];

/// يقتطع أجسامَ الدوالِّ/المُغلَقات المطابقةِ لـ[pattern] **بعدِّ الأقواس**.
List<String> _bodies(List<String> lines, RegExp pattern, {int maxLen = 400}) {
  final out = <String>[];
  for (var i = 0; i < lines.length; i++) {
    if (!pattern.hasMatch(lines[i])) continue;
    var depth = 0;
    var started = false;
    final body = <String>[];
    final end = i + maxLen > lines.length ? lines.length : i + maxLen;
    for (var j = i; j < end; j++) {
      body.add(lines[j]);
      depth += lines[j].split('{').length - lines[j].split('}').length;
      if (lines[j].contains('{')) started = true;
      if (started && depth <= 0) break;
    }
    out.add(body.join('\n'));
  }
  return out;
}

int _countIn(File f, RegExp pattern) {
  final lines = _liveLines(f);
  var n = 0;
  for (final b in _bodies(lines, pattern)) {
    n += b.split('.getAll()').length - 1;
  }
  return n;
}

Map<String, int> _scan(RegExp pattern) {
  final out = <String, int>{};
  for (final e in Directory('lib').listSync(recursive: true)) {
    if (e is! File || !e.path.endsWith('.dart')) continue;
    final n = _countIn(e, pattern);
    if (n > 0) out[e.path.replaceFirst('lib/', '')] = n;
  }
  return out;
}

void main() {
  group('م300/ي-13 — مِسنَنةُ المسحِ الكامل في مساراتِ الرسم', () {
    void ratchet(String label, RegExp pattern, Map<String, int> baseline) {
      final now = _scan(pattern);
      final problems = <String>[];

      // ١) موضعٌ **جديد** في ملفٍّ ليس في الخطِّ الأساس.
      for (final e in now.entries) {
        if (!baseline.containsKey(e.key)) {
          problems.add('🆕 موضعٌ جديدٌ في «$label»: ${e.key} (${e.value})');
        } else if (e.value > baseline[e.key]!) {
          problems.add('📈 زيادةٌ في ${e.key}: '
              'كان ${baseline[e.key]} وصار ${e.value}');
        }
      }

      // ٢) وملفٌّ **نقص** ⇒ يُحدَّث الخطُّ الأساسُ فلا يبقى سقفاً يسمح
      //    برجوعِ ما أُصلح. (وهذا سقوطٌ **نافع** — يُصلَح بتحديث الجدول.)
      for (final e in baseline.entries) {
        final cur = now[e.key] ?? 0;
        if (cur < e.value) {
          problems.add('✅📉 ${e.key} نقص من ${e.value} إلى $cur — '
              '**حدّثِ الخطَّ الأساسَ** في m300 (لا تُبقِ سقفاً مرتفعاً)');
        }
      }

      expect(problems, isEmpty,
          reason: '🔴 مِسنَنةُ «$label»:\n  ${problems.join('\n  ')}\n\n'
              'العلاجُ في الكود لا في الجدول: انقلِ القراءةَ إلى مزوّدٍ '
              'مذكَّرٍ (نمطُ م293) أو مصدرٍ مقصور (م280). ولا تُزَد رقمٌ '
              'في الخطِّ الأساس أبداً.');
    }

    test('١ — `Widget build` لا يمسح جدولاً (خارجَ الخطِّ الأساس)', () {
      ratchet('build', RegExp(r'\bWidget\s+build\s*\('), _buildBaseline);
    });

    test('٢ — و`builder:` كذلك (StatefulBuilder وأمثاله)', () {
      // بابٌ يفوت الفحصَ الأول تماماً: `installment_dialog` عيبُه هنا.
      ratchet('builder', RegExp(r'\bbuilder:\s*\('), _builderBaseline);
    });

    test('٣ — 🔴 و`onChanged`/`onSearch` **صفرٌ مطلق**', () {
      // عيبُ م225: مسحٌ كاملٌ بين ضغطةِ حرفٍ وظهورِه. ولا سببَ مشروعَ له —
      // فالخطُّ الأساسُ **فارغٌ** وأيُّ موضعٍ جديدٍ يسقط فوراً.
      ratchet('onChanged', RegExp(r'\bon(Changed|Search)\s*:\s*\('),
          _onChangeBaseline);
    });

    test('٤ — والفحصُ نفسُه يعمل: يمسك مسحاً مزروعاً', () {
      // 🔴 **شاهدُ الأداة**: حارسٌ لا يُختبر قد يكون فحصُه معطّلاً — وهذا
      // وقع في هذا المشروع فعلاً (`m233` بُني فارغاً أوّلاً ثم أُصلح).
      // فيُبنى ملفٌّ مؤقّتٌ فيه العيبُ ويُفحص أنّ العدَّ يراه.
      final tmp = Directory.systemTemp.createTempSync('m300_');
      final f = File('${tmp.path}/fake.dart');
      f.writeAsStringSync('''
class X {
  Widget build(BuildContext c) {
    final rows = repos.records.getAll();
    // getAll() في تعليقٍ لا يُحسب: repos.debts.getAll()
    return Text('\${rows.length}');
  }
}
''');
      expect(_countIn(f, RegExp(r'\bWidget\s+build\s*\(')), 1,
          reason: '🔴 الفحصُ لا يرى المسحَ — أو يحسب التعليقَ. '
              'وحارسٌ لا يرى العيبَ **يُطمئن ولا يحرس** (§17-٤)');

      // وخارجَ `build` لا يُحسب — فلا إنذارٌ كاذبٌ على مساراتٍ باردة.
      f.writeAsStringSync('''
class X {
  void exportAll() {
    final rows = repos.records.getAll();
  }
}
''');
      expect(_countIn(f, RegExp(r'\bWidget\s+build\s*\(')), 0,
          reason: 'مسارٌ باردٌ (تصدير/طباعة) لا يجب أن يُنذر');

      tmp.deleteSync(recursive: true);
    });

    test('٥ — والخطُّ الأساسُ مطابقٌ للمقيس اليوم (لا تضخُّمَ صامت)', () {
      // يمنع أن يُوسَّع الخطُّ الأساسُ «احتياطاً» بملفاتٍ لا عيبَ فيها —
      // فيصير الجدولُ إذناً مفتوحاً بدل أن يكون سقفاً.
      for (final entry in [
        (_buildBaseline, RegExp(r'\bWidget\s+build\s*\(')),
        (_builderBaseline, RegExp(r'\bbuilder:\s*\(')),
        (_onChangeBaseline, RegExp(r'\bon(Changed|Search)\s*:\s*\(')),
      ]) {
        final now = _scan(entry.$2);
        for (final k in entry.$1.keys) {
          expect(now.containsKey(k), isTrue,
              reason: '🔴 «$k» في الخطِّ الأساس ولا عيبَ فيه اليوم ⇒ '
                  'اشطبه، وإلا صار إذناً مفتوحاً لعيبٍ مستقبليّ');
        }
      }
    });
  });
}
