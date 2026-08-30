/// اختبارات م276/ح — ثقلُ شاشة «التحاليل الثلاثية» على قاعدةٍ كبيرة.
///
/// ## البلاغ
///
/// «حساب ibabd981@gmail.com عليه ٢٠ ألف سجل صح؟ التحاليل الثلاثية وقت
/// أفتحها أحسّ بثقلٍ كبير».
///
/// ## القياسُ: خرقٌ مزدوجٌ لقاعدة §17-١
///
/// `build` كانت تنادي `records.getAll()` — **٨٥١٥ صفاً** عند المالك —
/// ثم تُرشّحها وتفرزها، وتُعيد ذلك كلَّه:
///   • عند كلِّ فتحةٍ للشاشة،
///   • ومع **كلِّ حرفٍ** في حقل البحث (`onChanged` ⇐ `setState`)،
///   • ومع كلِّ نقرةِ فلتر.
///
/// 🔴 والفرزُ `O(n log n)` هو ما يُحسّ «ثقلاً»: يقع بين ضغطةِ الحرف
/// وظهورِه على الشاشة، فيبدو التطبيقُ لزجاً لا بطيءَ الفتح فحسب.
///
/// ## §17-٤ — نعدّ ولا نوقّت
///
/// الزمنُ يرفرف على آلةٍ مشتركة. فالمحروسُ: **من أين تأتي الصفوف**
/// (مزوّدٌ مذكَّرٌ لا `getAll` في `build`)، و**كم مرّةً يُبنى المصدر**،
/// وأنّ الترشيح لا يُلغي التذكير.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/features/finance/analyses_registry.dart'
    show analysesRegistryRows, analysesRegistryRowsProvider;
import 'package:dental_clinic_flutter/features/finance/finance_screen.dart'
    show financeRevProvider;
import 'package:dental_clinic_flutter/features/settings/analyses3.dart'
    show kTriAnalysesName;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'staff_test_session.dart' show staffAdminSession;

String liveCode(String path) => File(path)
    .readAsLinesSync()
    .where((l) {
      final t = l.trimLeft();
      return !t.startsWith('//') && !t.startsWith('///');
    })
    .join('\n');

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('m276h_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  group('م276/ح — 🔴 المصدرُ مذكَّرٌ: يُبنى لكلِّ نبضةِ بيانات لا لكلِّ إطار', () {
    test('🔴 قراءتان متتاليتان بلا نبضة ⇒ **نفسُ الكائن** حرفياً', () {
      final c = ProviderContainer(overrides: [
        staffAdminSession(),
        dbDirProvider.overrideWithValue(tmp.path),
      ]);
      addTearDown(c.dispose);
      final a = c.read(analysesRegistryRowsProvider);
      final b = c.read(analysesRegistryRowsProvider);
      expect(identical(a, b), isTrue,
          reason: 'قائمةٌ جديدةٌ لكلِّ قراءةٍ تعني `getAll()` وفرزاً جديدين — '
              'وهو العطلُ نفسُه بلبوس مزوّد');
    });

    test('ونبضةُ البيانات تُبطله فيُعاد بناؤه', () {
      final c = ProviderContainer(overrides: [
        staffAdminSession(),
        dbDirProvider.overrideWithValue(tmp.path),
      ]);
      addTearDown(c.dispose);
      final a = c.read(analysesRegistryRowsProvider);
      c.read(financeRevProvider.notifier).state++;
      final b = c.read(analysesRegistryRowsProvider);
      expect(identical(a, b), isFalse,
          reason: 'تذكيرٌ لا يُبطَل يعرض صفوفاً قديمةً بعد إضافة تحليل — '
              'وهذا أسوأُ من البطء');
    });
  });

  group('م276/ح — 🔴 الحرّاسُ البنيويّون على الشاشة', () {
    const f = 'lib/features/finance/analyses_registry.dart';

    String buildBody() {
      final live = liveCode(f);
      final i = live.indexOf('Widget build(BuildContext context) {',
          live.indexOf('_AnalysesRegistryCardState'));
      expect(i, greaterThan(0));
      return live.substring(i, i + 2500);
    }

    test('🔴 لا `getAll()` في `build` (§17-١)', () {
      expect(buildBody().contains('getAll()'), isFalse,
          reason: 'قراءةُ جدولٍ كاملٍ في `build` تتكرّر مع كلِّ إطار — '
              'القاعدةُ التي كُتبت بعد م225…م231 ولا تُنقض');
      expect(buildBody().contains('ref.watch(analysesRegistryRowsProvider)'),
          isTrue);
    });

    test('🔴 والبحثُ مؤجَّلٌ: لا إعادةَ بناءٍ لكلِّ حرف', () {
      final live = liveCode(f);
      expect(live.contains('onChanged: _onSearchChanged'), isTrue,
          reason: 'عاد `setState` المباشر على كلِّ حرف');
      expect(live.contains('Duration(milliseconds: 280)'), isTrue,
          reason: 'نفسُ مهلة م263 — سلوكٌ واحدٌ في شاشتَي البحث');
      expect(live.contains('_searchDebounce?.cancel();'), isTrue);
    });

    test('🔴 والمؤقّتُ يُلغى عند التخلّص', () {
      // شاهدٌ سالب حيّ: مؤقّتٌ ناجٍ ينادي `setState` على حالةٍ ميتة.
      final live = liveCode(f);
      final i = live.indexOf('void dispose()');
      expect(i, greaterThan(0));
      final body = live.substring(i, i + 200);
      expect(body.contains('_searchDebounce?.cancel();'), isTrue,
          reason: 'مؤقّتٌ بلا إلغاءٍ يرمي بعد إغلاق الشاشة');
    });

    test('والترشيحُ يقرأ النصَّ المؤجَّل لا المتحكِّمَ مباشرةً', () {
      final live = liveCode(f);
      expect(live.contains('query: _query,'), isTrue);
      expect(live.contains('query: _searchCtl.text'), isFalse,
          reason: 'قراءةُ المتحكّم مباشرةً تُبطل التأجيل من حيث لا يُشعَر');
    });
  });

  group('م276/ح — والدالّةُ النقيّةُ لم تتغيّر سلوكياً', () {
    final recs = <Map<String, Object?>>[
      {'id': 'a', 'isAnalysis': 1, 'analysisName': kTriAnalysesName,
        'date': '2026-01-01'},
      {'id': 'b', 'isAnalysis': 1, 'date': '2026-03-01'},
      {'id': 'c', 'date': '2026-02-01'}, // ليس تحليلاً
      {'id': 'a', 'isAnalysis': 1, 'date': '2026-05-01'}, // معرّفٌ مكرَّر
      {'id': '', 'isAnalysis': 1, 'date': '2026-06-01'}, // بلا معرّف
    ];

    test('التحاليلُ وحدَها · بلا تكرار · الأحدثُ أوّلاً', () {
      final out = analysesRegistryRows(recs);
      expect(out.map((r) => r['id']).toList(), ['b', 'a'],
          reason: 'تغيّر الترشيحُ أو الفرزُ — والشاشةُ تعرض أرقاماً مالية');
    });
  });
}
