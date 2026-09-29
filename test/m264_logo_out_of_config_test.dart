/// اختبارات م264 (خارطةُ الطريق د-8أ) — الشعارُ يخرج من كتلة الإعدادات.
///
/// ## الجذرُ المقيس — على بيانات الإنتاج لا على تقدير
///
/// خارطةُ الطريق كتبت في د-8 أن صفَّ الإعدادات بلغ 1.9 م.ب **بسبب خطط
/// العلاج والسجلات الطبية**. والاستعلامُ على الإنتاج يقول غيرَ ذلك تماماً:
///
/// | المفتاح داخل `app.config` | البايتات |
/// |---|---|
/// | **`logo`** | **1,915,659** |
/// | `xrayMeta` | 2,074 |
/// | `patientXrays` | 1,269 |
/// | `patientMedical` | 622 |
/// | **`treatmentPlans`** | **113** |
///
/// أي أن الشعارَ **99.7٪** من الصف، وخططُ العلاج **113 بايتاً**. فالبندُ
/// كما كُتب كان يستهدف الشيءَ الخطأ. وفوق ذلك الشعارُ مخزَّنٌ **مرتين**:
/// أرشيفُ `app.config` (1.9 م.ب) وورقةُ `cfg:s:logo` (1.0 م.ب) — 87٪ من
/// كلِّ بايتات الإعدادات في المشروع.
///
/// وكلُّ نداءِ `assembledConfig()` كان يدفع ذلك ثلاثَ مرات: قراءةُ الأرشيف
/// وتحليلُه · **استنساخُه بإعادة ترميزٍ كامل** داخل `assembleConfig` ·
/// ثم قراءةُ ورقة الشعار وتحليلُها. المقيس: **152 مث مقابل 31 مث**.
/// و18 موضعَ استدعاءٍ خارج المزوّد المذكَّر.
///
/// ## الإصلاح — استثناءُ قراءةٍ لا هجرةُ بيانات
///
/// الشعارُ يبقى صفَّ إعدادٍ مُزامَناً كما هو: **لا يُحذف ولا يُنقل ولا
/// يفقده أحد**. المتغيّرُ أنه لم يعد يُحمَل في كلِّ قراءةِ إعداد — يُقرأ
/// من `logoDataUrl()` في المواضع الثلاثة التي تحتاجه فعلاً.
/// والحذفُ داخل SQLite بـ`json_remove` لا في دارت: الحذفُ في دارت يوجب
/// تحليلَ النصِّ كاملاً أولاً، وهو الثمنُ عينُه.
library;

// م355/ج — «xrayMeta» تقاعدت من الإعدادات (تُستثنى من التركيب)؛ عيّنةُ الأوراق هنا «sampleMeta» — مفتاحٌ محايدٌ بنفس الشكل.

import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/settings/config_rows.dart'
    show kLogoLeafKey;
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

  /// شعارٌ بحجم الإنتاج تقريباً (~1.9 م.ب بعد الترميز).
  final bigLogo = 'data:image/png;base64,'
      '${base64Encode(List<int>.generate(1400000, (i) => i % 251))}';

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('m264_');
    c = ProviderContainer(
        overrides: [dbDirProvider.overrideWithValue(tmp.path)]);
  });

  tearDown(() {
    c.dispose();
    tmp.deleteSync(recursive: true);
  });

  void seed({bool logo = true, int leaves = 300}) {
    final s = c.read(reposProvider).settings;
    s.set('app.config', {
      'centerName': 'مركز الاختبار',
      'clinics': ['ع1', 'ع2'],
      'services': ['حشو', 'قلع'],
      'payments': ['كاش', 'تحويل'],
      if (logo) 'logo': bigLogo,
    });
    for (var i = 0; i < leaves; i++) {
      s.configSetLeaf(['sampleMeta', 'x$i'], {'w': 1200, 'h': 900, 'n': 'ص$i'});
    }
  }

  group('م264/أ — الشعارُ لا يُفقد (الصحّةُ قبل السرعة)', () {
    test('🔴 يُحفظ ويُقرأ كاملاً بايتاً ببايت', () {
      seed();
      final s = c.read(reposProvider).settings;
      expect(s.logoDataUrl(), bigLogo,
          reason: 'الشعارُ هويةُ العيادة على كلِّ ورقةٍ تُطبع — فقدانُه '
              'خطأٌ لا يُقايَض بأيِّ سرعة');
      expect(s.logoDataUrl().length, greaterThan(1800000));
    });

    test('والمزوّدُ يعطيه، ويُبطَل بنبضة الإعدادات', () {
      seed();
      expect(c.read(clinicLogoProvider), bigLogo);
      final s = c.read(reposProvider).settings;
      s.set('app.config', {...s.assembledConfig(), 'logo': 'data:image/png;base64,QQ=='});
      c.read(configRevProvider.notifier).state++;
      expect(c.read(clinicLogoProvider), 'data:image/png;base64,QQ==',
          reason: 'تبديلُ الشعار يجب أن يظهر فوراً كما كان قبل م264');
    });

    test('🔴 ومسحُ الشعارِ لا يُبعثه من الأرشيف', () {
      // 🔴 أوّلُ صياغةٍ لهذا الاختبار كانت **فارغةً من معناها**: زرعتُ
      // بـ`set` ثم توقّعتُ أرشيفاً — و`set` بعد v30 **لا يكتب الكتلةَ
      // القديمة إطلاقاً**، فلم يكن ثمَّ أرشيفٌ ليُبعث منه شيء، وبقي
      // الشاهدُ السالبُ أخضرَ. فالأرشيفُ يُزرع هنا صراحةً.
      final s = c.read(reposProvider).settings;
      s.setBaseline('app.config', {'centerName': 'قديم', 'logo': bigLogo});
      s.configSetLeaf(['logo'], bigLogo); // الورقةُ الحيّة
      expect(s.logoDataUrl(), bigLogo, reason: 'نقطةُ البدء');

      s.set('app.config', {...s.assembledConfig(), 'logo': ''});
      expect(s.logoDataUrl(), '',
          reason: 'الأرشيفُ ما زال يحمل الشعارَ القديم — الارتدادُ إليه '
              'بعد مسحٍ صريحٍ يُعيد شعاراً حذفه المستخدم');
    });

    test('وجهازٌ لم يكتب شعاراً بعد v30 قطُّ يقرؤه من الأرشيف', () {
      // لا ورقةَ `cfg:s:logo` إطلاقاً — فقط الكتلةُ القديمة.
      final s = c.read(reposProvider).settings;
      s.setBaseline('app.config', {'centerName': 'قديم', 'logo': bigLogo});
      expect(
          c
              .read(reposProvider)
              .settings
              .db
              .queryFirst('SELECT 1 FROM settings WHERE id = ?',
                  [kLogoLeafKey]),
          isNull,
          reason: 'الاختبارُ نفسُه لا يقيس شيئاً لو وُجدت الورقة');
      expect(s.logoDataUrl(), bigLogo,
          reason: 'الارتدادُ للأرشيف هو ما يمنع اختفاءَ شعارِ الأجهزة القديمة');
    });
  });

  group('م264/ب — بقيةُ الإعدادات لم تتغيّر بحرف', () {
    test('التركيبةُ متطابقةٌ تماماً عدا مفتاحِ الشعار', () {
      seed();
      final asm = c.read(reposProvider).settings.assembledConfig();
      expect(asm['centerName'], 'مركز الاختبار');
      expect(asm['clinics'], ['ع1', 'ع2']);
      expect(asm['services'], ['حشو', 'قلع']);
      expect(asm['payments'], ['كاش', 'تحويل']);
      expect((asm['sampleMeta'] as Map).length, 300,
          reason: 'أوراقُ الإعدادات الأخرى تُقرأ كما كانت');
      expect(asm.containsKey('logo'), isFalse,
          reason: 'الشعارُ خرج من التركيبة بقصد — بابُه `logoDataUrl()`');
    });

    test('🔴 ولا يُكسر مسارُ الحفظ: تعديلُ إعدادٍ آخرَ لا يمسّ الشعار', () {
      seed();
      final s = c.read(reposProvider).settings;
      s.set('app.config', {...s.assembledConfig(), 'centerName': 'اسمٌ جديد'});
      expect(s.assembledConfig()['centerName'], 'اسمٌ جديد');
      expect(s.logoDataUrl(), bigLogo,
          reason: 'الحفظُ يقارن قبلَ/بعد، والشعارُ غائبٌ عن الطرفين — '
              'فلو لم يُترك وشأنَه لمُحي مع أوّل تعديلِ إعداد');
    });
  });

  group('م264/ج — المكسبُ مقيسٌ بالعدد لا بالإحساس (§17-٤)', () {
    test('🔴 التركيبةُ لا تلمس بايتاتِ الشعار إطلاقاً', () {
      seed();
      final s = c.read(reposProvider).settings;
      // الحاجزُ على **حجمِ الناتج** لا على الزمن: لو تسرّب الشعارُ إلى
      // التركيبة لتضخّم الناتجُ ميغابايتاً وظهر هنا فوراً — وهو حاجزٌ
      // حتميٌّ لا يتأثر بحِمل الجهاز.
      final bytes = jsonEncode(s.assembledConfig()).length;
      expect(bytes, lessThan(60000),
          reason: 'ناتجُ التركيب $bytes بايتاً — الشعارُ عاد إليها');
      expect(bytes, greaterThan(1000), reason: 'التركيبةُ فارغةٌ فلا تقيس شيئاً');
    });

    test('وقراءةُ الشعارِ وحدَها ما زالت تُعيد الميغابايت (لا نصفَ إصلاح)',
        () {
      seed();
      expect(jsonEncode(c.read(reposProvider).settings.logoDataUrl()).length,
          greaterThan(1800000));
    });
  });

  group('م264/د — حارسٌ بنيويّ: لا عودةَ للشعار في كتلة الإعدادات', () {
    test('🔴 لا موضعَ يقرأ الشعارَ من `appConfig`', () {
      final hits = <String>[];
      for (final f in Directory('lib')
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))) {
        final live = liveCode(f.path);
        if (RegExp(r"""(appConfig|cfg)\w*\s*(as Map)?\)?\[\s*'logo'\s*\](?!\s*=)""")
            .hasMatch(live)) {
          hits.add(f.path);
        }
      }
      expect(hits, isEmpty,
          reason: 'قراءةُ الشعار من كتلة الإعدادات تُعيد ثمنَ الميغابايت '
              'إلى كلِّ نداء: $hits');
    });

    test('والاستثناءُ يقع داخل SQLite لا بعد التحليل', () {
      final live = liveCode('lib/data/repositories/settings_repository.dart');
      expect(live.contains('json_remove(value'), isTrue,
          reason: 'حذفُ الشعار في دارت يوجب تحليلَ 1.9 م.ب أولاً — '
              'أي دفعُ الثمن كاملاً ثم رميُ الناتج');
      expect(live.contains('exclude: const {kLogoLeafKey}'), isTrue,
          reason: 'ورقةُ الشعار يجب أن تُستبعد من الاستعلام نفسِه');
    });
  });
}
