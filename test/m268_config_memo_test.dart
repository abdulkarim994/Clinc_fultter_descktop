/// اختبارات م268 (خارطةُ الطريق د-8ب) — تركيبُ الإعدادات يُذكَّر ببصمةٍ
/// مشتقّةٍ من البيانات.
///
/// ## الجذرُ المقيس
///
/// `assembledConfig()` يقرأ **كلَّ** صفوف الإعدادات ويبنيها شجرةً في كلِّ
/// نداء، وله **18 موضعَ استدعاءٍ خارج المزوّد المذكَّر**. ومنها موضعٌ
/// مفاجئ: `configAddItem` — أي أن **ربطَ صورةِ أشعةٍ بمريضٍ يستدعي تركيباً
/// كاملاً** لمجرّد معرفة طول قائمة.
///
/// وصفوفُ الإعدادات تنمو **مع النشاط**: على الإنتاج 757 صفَّ `xrayMeta`
/// و265 صفَّ `patientXrays` لـ372 صورة — ~2.7 صفَّ إعدادٍ لكلِّ صورة.
///
/// ## 🔴 والخطرُ هنا ليس البطءَ بل **إعداداتٌ قديمةٌ تُعرض**
///
/// أيُّ مخبوءٍ يُبطَل يدوياً يعتمد على أن **كلَّ** مسارِ كتابةٍ يتذكّر أن
/// يُبطله. وصفوفُ الإعدادات تُكتب من ثلاثة أبوابٍ على الأقل:
///   • `set` / `softDelete` في المستودع،
///   • ومسارُ دمج المزامنة الذي يكتب **بـSQL خامٍ مباشرةً**
///     (`_putSettingServer` · `_putSettingLocal`)،
///   • وأيُّ بابٍ يُضاف غداً.
///
/// فالبصمةُ تُشتقُّ من الجدول نفسِه (`COUNT` · `MAX(_mod)` · `MAX(_hlc)`)
/// فتلتقط الكتابةَ **مهما كان بابُها**. وهذا ما تحرسه الاختباراتُ أدناه:
/// كلُّ بابٍ يُجرَّب فعلاً، بما فيه SQL الخام.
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
    tmp = Directory.systemTemp.createTempSync('m268_');
    c = ProviderContainer(
        overrides: [dbDirProvider.overrideWithValue(tmp.path)]);
    final s = c.read(reposProvider).settings;
    s.set('app.config', {
      'centerName': 'مركز الاختبار',
      'clinics': ['ع1', 'ع2'],
      'services': ['حشو', 'قلع'],
      'payments': ['كاش', 'تحويل'],
    });
    for (var i = 0; i < 200; i++) {
      s.configSetLeaf(['sampleMeta', 'x$i'], {'w': 1200, 'n': 'ص$i'});
    }
  });

  tearDown(() {
    c.dispose();
    tmp.deleteSync(recursive: true);
  });

  group('م268/أ — التذكيرُ حقيقيّ', () {
    test('✅ نداءان متتاليان بلا كتابةٍ ⇒ لا إعادةَ بناء', () {
      final s = c.read(reposProvider).settings;
      final a = s.assembledConfig();
      final b = s.assembledConfig();
      // الخريطةُ العليا نسخةٌ سطحيةٌ دفاعية، فالبرهانُ على **القيم
      // المتداخلة**: بقاؤها نفسَ الكائن يعني أن الشجرةَ لم تُبنَ ثانيةً.
      expect(identical(a['sampleMeta'], b['sampleMeta']), isTrue,
          reason: 'أُعيد بناءُ الشجرة رغم أن شيئاً لم يتغيّر');
      expect(identical(a['clinics'], b['clinics']), isTrue);
      expect((a['sampleMeta'] as Map).length, 200);
    });

    test('🔴 والنسخةُ العليا دفاعيةٌ: تعديلُ المُستدعي لا يُفسد المخبوء', () {
      final s = c.read(reposProvider).settings;
      // 🔴 التعديلُ يجب أن يقع على ناتجِ **إصابةٍ** لا على ناتج أوّل بناء:
      // مسارُ البناء ينسخ عند الخروج أصلاً، فأوّلُ نداءٍ آمنٌ حتى بلا
      // النسخة الدفاعية — وأوّلُ صياغةٍ لهذا الاختبار سقطت في ذلك فبقي
      // الشاهدُ السالبُ أخضرَ.
      s.assembledConfig(); // ملءُ المخبوء
      final a = s.assembledConfig(); // ← إصابة
      a['centerName'] = 'عبثٌ من المُستدعي';
      a.remove('clinics');
      expect(s.assembledConfig()['centerName'], 'مركز الاختبار',
          reason: 'تسرّب تعديلُ المُستدعي إلى المخبوء — كلُّ الشاشات '
              'ستعرض قيمةً لم تُحفظ قط');
      expect(s.assembledConfig()['clinics'], ['ع1', 'ع2']);
    });

    test('ومستودعان مختلفان على القاعدة نفسِها يتشاركان المخبوء', () {
      // `SettingsRepository` يُنشأ عند الطلب في مواضعَ عدّة؛ فلو كان
      // المخبأُ داخله لضاع مع كلِّ نسخة.
      final db = c.read(reposProvider).settings.db;
      final s1 = c.read(reposProvider).settings;
      final one = s1.assembledConfig();
      expect(db.cfgCache, isNotNull);
      final s2 = c.read(reposProvider).settings;
      expect(identical(one['sampleMeta'], s2.assembledConfig()['sampleMeta']),
          isTrue);
    });
  });

  group('م268/ب — 🔴 الإبطالُ من **كلِّ** بابِ كتابة', () {
    test('عبر `set` — إضافةُ مفتاح', () {
      final s = c.read(reposProvider).settings;
      s.assembledConfig();
      s.set('app.config', {...s.assembledConfig(), 'centerName': 'اسمٌ جديد'});
      expect(s.assembledConfig()['centerName'], 'اسمٌ جديد',
          reason: 'إعدادٌ قديمٌ يُعرض بعد الحفظ — أسوأُ من أيِّ بطء');
    });

    test('عبر `configSetLeaf` — ورقةٌ جديدة', () {
      final s = c.read(reposProvider).settings;
      expect((s.assembledConfig()['sampleMeta'] as Map).length, 200);
      s.configSetLeaf(['sampleMeta', 'جديد'], {'w': 1});
      expect((s.assembledConfig()['sampleMeta'] as Map).length, 201);
    });

    test('عبر `softDelete` — شاهدُ قبرٍ يُخفي المفتاح', () {
      final s = c.read(reposProvider).settings;
      expect((s.assembledConfig()['sampleMeta'] as Map).containsKey('x5'),
          isTrue);
      s.configRemoveLeaf(['sampleMeta', 'x5']);
      expect((s.assembledConfig()['sampleMeta'] as Map).containsKey('x5'),
          isFalse,
          reason: 'الحذفُ لم يصل القراءةَ — مفتاحٌ محذوفٌ ما زال يُعرض');
    });

    test('🔴 وعبر SQL خامٍ مباشرةً — بابُ دمج المزامنة', () {
      // هذا هو البابُ الذي يُسقط أيَّ إبطالٍ يدويّ: مسارُ الدمج
      // (`_putSettingServer`) يكتب بـSQL لا عبر `set`.
      final s = c.read(reposProvider).settings;
      s.assembledConfig();
      s.db.execute(
        "INSERT INTO settings (id, value, updated_at, _mod, _hlc, _dirty, _deleted) "
        "VALUES ('cfg:s:centerName', ?, datetime('now'), ?, ?, 0, 0) "
        'ON CONFLICT(id) DO UPDATE SET value = ?, _mod = ?, _hlc = ?',
        [
          '{"v":"وصل من جهازٍ آخر"}', 9999999999999, '9:0:other',
          '{"v":"وصل من جهازٍ آخر"}', 9999999999999, '9:0:other',
        ],
      );
      expect(s.assembledConfig()['centerName'], 'وصل من جهازٍ آخر',
          reason: 'كتابةُ المزامنة لم تُبطل المخبوء ⇒ الجهازُ يعرض إعداداً '
              'قديماً بعد كلِّ مزامنة، وهو عطلٌ صامتٌ تماماً');
    });

    test('🔴 وكتابةٌ لا تُحرّك أيَّ أقصى — العطلُ الذي أسقط أوّلَ تصميم', () {
      // 🔴 **هذا الاختبارُ وُلد من عطلٍ حقيقيٍّ في تصميمي.** أوّلُ بصمةٍ
      // كتبتُها كانت `COUNT` + `MAX(_mod)` + `MAX(_hlc)`. وهي معطوبة:
      // `MAX` لا يتحرّك إلا إذا كان الصفُّ المكتوبُ هو الأقصى. فبعد وصولِ
      // صفٍّ بـ`_mod` مستقبليٍّ من المزامنة (وهو ما يفعله الاختبارُ
      // السابقُ حرفياً بـ9999999999999) **تتجمّد البصمةُ إلى الأبد**
      // وتُعرض إعداداتٌ قديمةٌ بلا نهاية.
      //
      // والصياغةُ الحالية `total_changes()` تتقدّم مع أيِّ كتابةٍ مهما
      // كانت قيمُها — وهذا ما يثبته السيناريو أدناه: قيمٌ **أصغرُ** من
      // كلِّ ما في الجدول، فلا `MAX` يتحرّك.
      final s = c.read(reposProvider).settings;
      void raw(String v, String hlc) => s.db.execute(
            "INSERT INTO settings (id, value, updated_at, _mod, _hlc, "
            "_dirty, _deleted) VALUES ('cfg:s:سريع', ?, datetime('now'), "
            '?, ?, 0, 0) ON CONFLICT(id) DO UPDATE SET value = ?, '
            '_mod = ?, _hlc = ?',
            ['{"v":"$v"}', 777000, hlc, '{"v":"$v"}', 777000, hlc],
          );

      raw('الأولى', '100:0:dev');
      expect(s.assembledConfig()['سريع'], 'الأولى');

      // نفسُ العدد (تحديثٌ لا إدراج) · نفسُ `_mod` · و`_hlc` أصغرُ من كلِّ
      // ما في الجدول ⇒ **لا أقصى يتحرّك إطلاقاً**.
      raw('الثانية', '100:1:dev');
      expect(s.assembledConfig()['سريع'], 'الثانية',
          reason: 'بصمةٌ تعتمد `MAX` تتجمّد هنا فيبقى المخبوءُ صالحاً '
              'ويُعرض إعدادٌ قديمٌ إلى الأبد');
    });
  });

  group('م268/ج — حارسٌ بنيويّ', () {
    const f = 'lib/data/repositories/settings_repository.dart';

    test('🔴 البصمةُ عدّادُ تغييرٍ مستهدفٌ لا `MAX`', () {
      final live = liveCode(f);
      expect(
          live.contains("tableMutationStamp(db, 'settings')") ||
              live.contains('total_changes() t, COUNT(*) n'),
          isTrue,
          reason: 'بصمةٌ مستهدفة على جدول الإعدادات لا تنكسر بكتابة صفوف مرضى');
      expect(live.contains('MAX(_mod)'), isFalse,
          reason: 'أيُّ بصمةٍ تعتمد `MAX` تتجمّد بعد وصولِ صفٍّ بقيمةٍ '
              'مستقبلية — عطلٌ صامتٌ يُعرض إعداداتٍ قديمةً بلا نهاية');
    });

    test('والمخبأُ على القاعدة لا على المستودع', () {
      final live = liveCode(f);
      expect(live.contains('db.cfgCache'), isTrue);
      expect(live.contains('db.cfgStamp'), isTrue);
    });

    test('🔴 ولا يُعاد المخبوءُ بلا نسخةٍ سطحية', () {
      final live = liveCode(f);
      expect(live.contains('return Map<String, Object?>.from(hit);'), isTrue,
          reason: 'إعادةُ الكائن نفسِه تجعل أيَّ مُستدعٍ يُعدّله يُفسد '
              'إعداداتِ التطبيق كلِّه');
    });
  });
}
