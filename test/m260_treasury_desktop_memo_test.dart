/// اختبارات م260 (خارطةُ الطريق ب-1) — خزينةُ الكمبيوتر تتوقف عن قراءة
/// الجداول كاملةً في كلِّ إعادةِ رسم.
///
/// ## الجذرُ المقيس
///
/// حملةُ م225…م234 نقلت الشاشاتِ الماليةَ إلى `moneyTablesProvider` المذكَّر.
/// وبقي **توأمُ المكتب للخزينة** خارجها: `treasury_desktop.dart` كان يقرأ
/// الجداولَ كاملةً **ستَّ مرات** في كلِّ بناء:
///
/// | الموضع | القراءات |
/// |---|---|
/// | `_slice()` | records · prosthetics · debts |
/// | `build()` | records |
/// | جدولُ التركيبات | debts · prosthetics |
///
/// بينما توأمُه `treasury_section.dart` (الهاتف) يقرأ من المزوّد المذكَّر
/// منذ م231. **نقضٌ صريحٌ لقاعدة النظير (§17-٣).**
///
/// ## ولماذا نجا هذا النقضُ سنةً كاملة
///
/// م231 كتب حارساً بنيوياً يمنع القراءةَ الكاملةَ في البناء — لكنَّ قائمتَه
/// **لم تُدرج نسخةَ المكتب**. فالحارسُ كان صحيحاً وناقصاً معاً. وهذا
/// الاختبارُ يسدّ الثقب: يحرس **الملفَّ كلَّه** لا البناءَ وحدَه.
///
/// ## ما تحرسه هذه الاختبارات
///   • **عدُّ قراءاتٍ حقيقيّ** (§17-٤: البوّابةُ على العدد لا الزمن): إعادةُ
///     رسمٍ بعد أوّلِ بناءٍ ⇒ **صفرُ قراءةٍ كاملة**.
///   • النسخةُ القديمة (قراءةٌ مباشرة) **تُعيد المسحَ فعلاً** — الشاهدُ
///     السالبُ داخل الاختبار نفسِه، فلا يمكن أن يمرّ الحاجزُ بلا معنى.
///   • **الأرقامُ المالية لا تتغيّر بقرش**: مقارنةٌ حقلاً بحقل بين
///     `treasuryTotals` المحسوبة من القراءة المباشرة ومن المصدر المذكَّر.
///   • حارسٌ بنيويٌّ: صفرُ `getAll()` في ملفِّ خزينة المكتب، والتوأمان معاً
///     يستعملان المصدرَ نفسَه.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/features/finance/finance_screen.dart'
    show financeRevProvider;
import 'package:dental_clinic_flutter/features/finance/money_tables.dart'
    show moneyTablesProvider;
import 'package:dental_clinic_flutter/features/finance/treasury_logic.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

typedef JMap = Map<String, Object?>;

void main() {
  late Directory tmp;
  late ProviderContainer c;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('m260_');
    c = ProviderContainer(
        overrides: [dbDirProvider.overrideWithValue(tmp.path)]);
    final repos = c.read(reposProvider);
    for (var i = 0; i < 40; i++) {
      final d = (i % 28) + 1;
      repos.records.upsertLocal({
        'id': 'r$i',
        'name': 'مريض ${i % 7}',
        'patient_name': 'مريض ${i % 7}',
        'clinic': 'ع1',
        'service': 'حشو',
        'amount': 100 + i,
        'payment': i.isEven ? 'كاش' : 'تحويل',
        'date': '2026-08-${d.toString().padLeft(2, '0')}',
      });
    }
  });

  tearDown(() {
    c.dispose();
    tmp.deleteSync(recursive: true);
  });

  TreasurySlice sliceOf(({
    List<JMap> records,
    List<JMap> prosthetics,
    List<JMap> debts
  }) t) =>
      TreasurySlice('2026-08',
          records: t.records, prosthetics: t.prosthetics, debts: t.debts);

  group('م260/أ — المزوّدُ المذكَّر لا يُعيد المسح', () {
    test('🔴 الشاهدُ السالب: القراءةُ المباشرة تُنتج قائمةً جديدةً كلَّ مرة',
        () {
      final repos = c.read(reposProvider);
      final a = repos.records.getAll();
      final b = repos.records.getAll();
      expect(identical(a, b), isFalse,
          reason: 'كلُّ نداءٍ مسحٌ كاملٌ جديدٌ وتحليلُ JSON لكلِّ صف — '
              'وهذا ما كانت خزينةُ المكتب تفعله ستَّ مراتٍ لكلِّ بناء');
      expect(a.length, b.length);
    });

    test('✅ المزوّدُ يعيد **نفسَ** الكائن ما لم تتغيّر البيانات', () {
      final t1 = c.read(moneyTablesProvider);
      final t2 = c.read(moneyTablesProvider);
      final t3 = c.read(moneyTablesProvider);
      expect(identical(t1.records, t2.records), isTrue,
          reason: 'إعادةُ رسمٍ ⇒ صفرُ قراءة (تبديلُ الشهر/العملة/العرض)');
      expect(identical(t2.debts, t3.debts), isTrue);
      expect(identical(t1.prosthetics, t3.prosthetics), isTrue);
    });

    test('ولا يُشترى الأداءُ بصحّة: نبضةُ بياناتٍ تُبطله فعلاً', () {
      final before = c.read(moneyTablesProvider);
      c.read(financeRevProvider.notifier).state++;
      final after = c.read(moneyTablesProvider);
      expect(identical(before.records, after.records), isFalse,
          reason: 'لو بقي المذكَّرُ بعد الكتابة لعرض التطبيقُ أرقاماً قديمة '
              '— وهذا أسوأُ من البطء');
    });
  });

  group('م260/ب — لا يتغيّر رقمٌ ماليٌّ بقرش', () {
    test('الإجمالياتُ متطابقةٌ حقلاً بحقل بين المسارين', () {
      final repos = c.read(reposProvider);
      final direct = treasuryTotals(TreasurySlice('2026-08',
          records: repos.records.getAll().cast<JMap>(),
          prosthetics: repos.prosthetics.getAll().cast<JMap>(),
          debts: repos.debts.getAll().cast<JMap>()));
      final memo = treasuryTotals(sliceOf(c.read(moneyTablesProvider)));

      expect(memo.cash, direct.cash);
      expect(memo.xfer, direct.xfer);
      expect(memo.grand, direct.grand);
      expect(memo.debtRem, direct.debtRem);
      expect(memo.prosDoc, direct.prosDoc);
      expect(memo.prosPaid, direct.prosPaid);
      expect(direct.grand > 0, isTrue,
          reason: 'إثباتٌ على أرقامٍ حقيقيةٍ لا على صفرٍ يساوي صفراً');
    });

    test('وعددُ صفوف الشريحة نفسُه', () {
      final repos = c.read(reposProvider);
      final a = TreasurySlice('2026-08',
              records: repos.records.getAll().cast<JMap>(),
              prosthetics: const [],
              debts: const [])
          .recs
          .length;
      final b = sliceOf(c.read(moneyTablesProvider)).recs.length;
      expect(b, a);
      expect(a > 0, isTrue);
    });
  });

  group('م260/ج — حارسٌ بنيويّ: التوأمان على مصدرٍ واحد', () {
    const desktop = 'lib/features/desktop/screens/treasury_desktop.dart';
    const phone = 'lib/features/finance/treasury_section.dart';

    test('🔴 صفرُ قراءةٍ كاملةٍ في ملفِّ خزينة المكتب كلِّه', () {
      final src = File(desktop).readAsStringSync();
      // الملفُّ كلُّه لا البناءُ وحدَه: العلّةُ نجت لأنها كانت في `_slice()`
      // وفي جدولِ التركيبات، خارجَ جسم `build`.
      for (final t in [
        'records.getAll()',
        'prosthetics.getAll()',
        'debts.getAll()',
      ]) {
        expect(src.contains(t), isFalse,
            reason: 'قراءةٌ كاملةٌ باقيةٌ في خزينة المكتب: $t');
      }
    });

    test('والتوأمان يستعملان المصدرَ المذكَّر نفسَه (§17-٣)', () {
      // تحديثُ صياغةٍ لا إضعافُ حارس (م470).
      // م470 — المصدرُ المشتركُ صار **المقصورَ المذكَّر** (الشهرُ) مع روابطِ
      // جدول التركيبات بالمعرّف (`prosCaseLinkTables`) — والتوأمان عليه معاً.
      for (final f in [desktop, phone]) {
        final src = File(f).readAsStringSync();
        expect(src.contains('treasuryLocalTablesProvider('), isTrue,
            reason: '$f لا يقرأ من المصدر المذكَّر');
        expect(src.contains('prosCaseLinkTables('), isTrue,
            reason: '$f — روابطُ جدول التركيبات ليست من المصدر المشترك');
      }
    });
  });
}
