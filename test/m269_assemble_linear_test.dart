/// اختبارات م269 (خارطةُ الطريق د-8ب/ب) — تركيبُ الإعدادات يصير خطّياً.
///
/// ## الجذرُ المقيس
///
/// `_setPath` كان ينسخ الخريطةَ الوسيطةَ **بلا شرط** لكلِّ ورقةٍ تُكتب:
/// `Map<String, Object?>.from(nxt)`. فكتابةُ الورقة رقم *ن* تحت `xrayMeta`
/// تنسخ *ن-1* مدخلاً ⇒ **O(ن²)**.
///
/// | أوراقُ الإعدادات | قبل | بعد |
/// |---|---|---|
/// | 1,000 | 61 مث | **18 مث** |
/// | 6,000 | **2,144 مث** | **21.5 مث** |
/// | 20,000 | — | **42 مث** |
///
/// المنحنى انتقل من ن² إلى ن: ستةُ أضعافِ البيانات كانت تكلّف 35 ضعفاً،
/// وصارت تكلّف 1.2 ضعف.
///
/// ## ولماذا كان النسخُ بلا فائدة
///
/// `out` استنساخٌ عميقٌ خاصٌّ بالنداء (`jsonDecode(jsonEncode(blob))`)،
/// وكلُّ خريطةٍ تحته إمّا منه أو أنشأناها نحن — فلا مرجعَ لها خارج الدالة.
/// فالنسخُ يقع الآن مرةً واحدةً لكلِّ عقدةٍ لا مرةً لكلِّ ورقة.
///
/// ## ما تحرسه هذه الاختبارات
///
/// **النتيجةُ لا تتغيّر بحرف** — والحراسةُ على الحالات التي يمكن أن
/// يكسرها ترْكُ النسخ: مسارٌ ثلاثيُّ العمق · عقدةٌ وسيطةٌ قيمتُها ليست
/// خريطةً فتُستبدل · ورقةٌ تدهس قيمةً من الكتلة القديمة · شواهدُ قبورٍ ·
/// قوائمُ بترتيبٍ صريح · وعلامةُ «قائمةٌ فارغة».
library;

// م355/ج — «xrayMeta» تقاعدت من الإعدادات (تُستثنى من التركيب)؛ عيّنةُ الأوراق هنا «sampleMeta» — مفتاحٌ محايدٌ بنفس الشكل.

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

String liveCode(String path) => File(path)
    .readAsLinesSync()
    .where((l) {
      final t = l.trimLeft();
      return !t.startsWith('//') && !t.startsWith('///');
    })
    .join('\n');

void main() {
  late Directory tmp;
  late ProviderContainer c;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('m269_');
    c = ProviderContainer(
        overrides: [dbDirProvider.overrideWithValue(tmp.path)]);
  });

  tearDown(() {
    c.dispose();
    tmp.deleteSync(recursive: true);
  });

  group('م269/أ — 🔴 النتيجةُ لم تتغيّر بحرف', () {
    test('مسارٌ ثلاثيُّ العمق يُبنى كاملاً', () {
      final s = c.read(reposProvider).settings;
      s.configSetLeaf(['أ', 'ب', 'ج'], 'قيمة');
      s.configSetLeaf(['أ', 'ب', 'د'], 7);
      s.configSetLeaf(['أ', 'هـ'], true);
      final cfg = s.assembledConfig();
      expect(((cfg['أ'] as Map)['ب'] as Map)['ج'], 'قيمة');
      expect(((cfg['أ'] as Map)['ب'] as Map)['د'], 7);
      expect((cfg['أ'] as Map)['هـ'], true);
    });

    test('🔴 عقدةٌ وسيطةٌ ليست خريطةً تُستبدل بخريطة', () {
      // لو تُرك النسخُ بلا الشرط الصحيح لبقيت القيمةُ القديمة (نصٌّ/قائمة)
      // مكانَها فضاعت الورقةُ الجديدةُ صامتةً.
      final s = c.read(reposProvider).settings;
      s.setBaseline('app.config', {'عقدة': 'نصٌّ لا خريطة', 'ق': [1, 2, 3]});
      s.configSetLeaf(['عقدة', 'ورقة'], 'وصلت');
      s.configSetLeaf(['ق', 'ورقة'], 'وصلت أيضاً');
      final cfg = s.assembledConfig();
      expect((cfg['عقدة'] as Map)['ورقة'], 'وصلت');
      expect((cfg['ق'] as Map)['ورقة'], 'وصلت أيضاً');
    });

    test('وورقةٌ تدهس قيمةً من الكتلة القديمة', () {
      final s = c.read(reposProvider).settings;
      s.setBaseline('app.config', {
        'centerName': 'القديم',
        'sampleMeta': {'x1': 'من الكتلة', 'x2': 'يبقى'},
      });
      s.configSetLeaf(['sampleMeta', 'x1'], 'من الورقة');
      s.configSetLeaf(['centerName'], 'الجديد');
      final cfg = s.assembledConfig();
      expect((cfg['sampleMeta'] as Map)['x1'], 'من الورقة');
      expect((cfg['sampleMeta'] as Map)['x2'], 'يبقى',
          reason: 'قيمةٌ من الكتلة لم تُلمس يجب أن تنجو');
      expect(cfg['centerName'], 'الجديد');
    });

    test('وشاهدُ القبر يُزيل مدخلَه وتبقى الخريطةُ الحاوية', () {
      final s = c.read(reposProvider).settings;
      s.configSetLeaf(['sampleMeta', 'a'], 1);
      s.configSetLeaf(['sampleMeta', 'b'], 2);
      s.configRemoveLeaf(['sampleMeta', 'a']);
      final m = c.read(reposProvider).settings.assembledConfig()['sampleMeta']
          as Map;
      expect(m.containsKey('a'), isFalse);
      expect(m['b'], 2);
    });

    test('والقوائمُ تحتفظ بترتيبها الصريح', () {
      final s = c.read(reposProvider).settings;
      s.configAddItem(['services'], 'ثالث', order: 3);
      s.configAddItem(['services'], 'أوّل', order: 1);
      s.configAddItem(['services'], 'ثانٍ', order: 2);
      expect(s.assembledConfig()['services'], ['أوّل', 'ثانٍ', 'ثالث']);
    });

    test('وقائمةٌ فارغةٌ بقرار المستخدم تبقى فارغةً لا تختفي', () {
      // المسارُ الحقيقيُّ الذي يُنتج العلامة: حفظُ إعداداتٍ فيها قائمةٌ
      // أُفرغت — `diffConfigToRows` هو من يكتب `__empty__`.
      final s = c.read(reposProvider).settings;
      s.set('app.config', {'payments': ['كاش', 'تحويل']});
      s.set('app.config', {...s.assembledConfig(), 'payments': <String>[]});
      final cfg = s.assembledConfig();
      expect(cfg['payments'], isA<List>());
      expect((cfg['payments'] as List), isEmpty);
    });
  });

  group('م269/ب — الحاجزُ على المنحنى لا على الزمن (§17-٤)', () {
    test('🔴 مضاعفةُ الأوراق تُضاعف العملَ ولا تُربّعه', () {
      // الحاجزُ **نسبةٌ** لا رقمٌ مطلق: النسبةُ لا تتأثر بسرعة الجهاز،
      // والرقمُ المطلقُ يجعل الاختبارَ هشّاً على عتادٍ بطيء.
      int build(int n) {
        final t = Directory.systemTemp.createTempSync('m269b_');
        final cc = ProviderContainer(
            overrides: [dbDirProvider.overrideWithValue(t.path)]);
        final s = cc.read(reposProvider).settings;
        for (var i = 0; i < n; i++) {
          s.configSetLeaf(['sampleMeta', 'x$i'], {'w': 1, 'n': 'ص$i'});
        }
        // إبطالُ المخبوء قبل كلِّ قياس — وإلا قِيست إصابةٌ لا بناء.
        final sw = Stopwatch()..start();
        for (var i = 0; i < 3; i++) {
          s.db.execute('UPDATE settings SET _mod = _mod + 1 '
              "WHERE id = 'cfg:s:sampleMeta.x0'");
          s.assembledConfig();
        }
        sw.stop();
        expect((s.assembledConfig()['sampleMeta'] as Map).length, n);
        cc.dispose();
        t.deleteSync(recursive: true);
        return sw.elapsedMicroseconds ~/ 3;
      }

      final small = build(1000);
      final big = build(4000); // ×4 أوراقاً
      final ratio = big / (small == 0 ? 1 : small);
      // خطّيٌّ ⇒ ~4. تربيعيٌّ ⇒ ~16. الحدُّ 8 يفصل بينهما بهامشٍ واسع.
      expect(ratio, lessThan(8),
          reason: 'أربعةُ أضعافِ الأوراق كلّفت ${ratio.toStringAsFixed(1)} '
              'ضعفاً — المنحنى تربيعيٌّ من جديد (كان 35 ضعفاً لستة)');
    });
  });

  group('م269/ج — حارسٌ بنيويّ', () {
    const f = 'lib/data/settings/config_rows.dart';

    test('🔴 لا نسخَ غيرَ مشروطٍ للعقدة الوسيطة', () {
      final live = liveCode(f);
      expect(live.contains('if (nxt is Map<String, Object?>) {'), isTrue,
          reason: 'عادت العقدةُ تُنسخ لكلِّ ورقة ⇒ منحنى ن²');
      expect(live.contains('      cur = nxt;'), isTrue);
    });
  });
}
