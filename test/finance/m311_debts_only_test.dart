/// م311/ي-9ب — **شاشتا الديون تقرآن الديونَ وحدَها**.
///
/// جردُ م303 كشف أنّ اثنتي عشرةَ شاشةً ما زالت تقرأ الجداولَ الثلاثةَ
/// كاملةً عند الفتح. وأوضحُها هدراً: **شاشتا الديون** — تراقبان المصدرَ
/// الكاملَ ولا تستعملان إلا `.debts`.
///
/// ## 🔴 وما يجب أن يبقى صحيحاً
///
///   ١) **نفسُ الصفوفِ ونفسُ الترتيب** — فلا رقمَ يتغيّر ولا سطرٌ يتبدّل
///      مكانُه. (المزوّدان يناديان `getAll()` نفسَها.)
///   ٢) **قرارُ المالك «الديونُ لا تُبرَّد أبداً» قائم**: الجدولُ كاملٌ.
///   ٣) و**لا تُقرأ** السجلاتُ ولا التركيباتُ في هاتين الشاشتين — وهو
///      **الغرضُ كلُّه**، فيُحرس بنيوياً وإلا عاد الهدرُ من بابٍ خلفيّ.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart' show reposProvider;
import 'package:dental_clinic_flutter/features/finance/money_tables.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'money_db_fixture.dart';

typedef JMap = Map<String, Object?>;

/// نصُّ الملفِّ بلا أسطرِ التعليق — فلا يُحسب ذكرٌ في شرح.
String _live(String path) => File(path)
    .readAsLinesSync()
    .where((l) {
      final t = l.trimLeft();
      return !t.startsWith('//') && !t.startsWith('///');
    })
    .join('\n');

void main() {
  group('م311 — شاشتا الديون: الديونُ وحدَها', () {
    late MoneyFixture fx;

    setUpAll(() => fx = buildMoneyFixture(total: 20000));
    tearDownAll(() => fx.dispose());

    test('١ — 🔴 نفسُ الصفوفِ ونفسُ الترتيبِ حرفاً', () {
      final container = ProviderContainer(overrides: [
        reposProvider.overrideWithValue(fx.repos),
      ]);
      addTearDown(container.dispose);

      final only = container.read(debtsOnlyProvider);
      // E2 — الآن الديونُ **المفتوحةُ** فقط (غيرُ المسدَّدة) بنفس ترتيب getAll.
      final full = [
        for (final d in container.read(moneyTablesProvider).debts)
          if (d['status'] != 'paid') d,
      ];

      expect(only.length, full.length,
          reason: '🔴 عددُ الديون اختلف ⇒ الجدولُ لم يُقرأ كاملاً');
      expect(only.length, greaterThan(50),
          reason: 'عيّنةٌ صغيرةٌ لا تُثبت شيئاً');
      for (var i = 0; i < full.length; i++) {
        expect('${only[i]['id']}', '${full[i]['id']}',
            reason: '🔴 الصفُّ $i مختلفٌ ⇒ الترتيبُ تبدّل');
      }
      // ignore: avoid_print
      print('م311/١ — ${only.length} دَيناً · نفسُ الصفوفِ والترتيب');
    });

    test('٢ — 🔴 قرارُ المالك محفوظ: الجدولُ **كاملٌ** لا مقصور', () {
      final container = ProviderContainer(overrides: [
        reposProvider.overrideWithValue(fx.repos),
      ]);
      addTearDown(container.dispose);
      final only = container.read(debtsOnlyProvider);
      final inDb = fx.db
          .query("SELECT COUNT(*) c FROM debts WHERE _deleted = 0 "
              "AND IFNULL(status,'') <> 'paid'")
          .first['c'] as int;
      expect(only.length, inDb,
          reason: '🔴 نقص دَينٌ مفتوح');
    });

    test('٣ — 🔴 الحارسُ البنيويّ: لا الشاشتان تقرآن جدولاً آخر', () {
      // الغرضُ كلُّه أن تختفي قراءةُ السجلاتِ والتركيبات. فلو عاد أحدُهما
      // من بابٍ خلفيٍّ (مصدرٌ كاملٌ في البناء) بطل البند بلا أن يسقط رقم.
      for (final f in const [
        'lib/features/finance/debts_section.dart',
        'lib/features/desktop/screens/debts_desktop.dart',
      ]) {
        final live = _live(f);
        expect(live.contains('debtsOnlyProvider'), isTrue,
            reason: '$f لا يقرأ من مصدرِ الديون');
        expect(live.contains('ref.watch(moneyTablesProvider)'), isFalse,
            reason: '🔴 $f عاد يراقب المصدرَ الكاملَ في مسارِ الفتح ⇒ '
                'السجلاتُ والتركيباتُ تُقرأ من جديد');
      }
    });

    test('٤ — والمزوّدُ معرَّفٌ في الملفِّ المشترك لا في شاشة (م230)', () {
      for (final f in const [
        'lib/features/finance/debts_section.dart',
        'lib/features/desktop/screens/debts_desktop.dart',
      ]) {
        expect(_live(f).contains('final debtsOnlyProvider'), isFalse,
            reason: '🔴 المزوّدُ يُعرَّف مرّةً واحدةً في `money_tables.dart`');
      }
      expect(
          _live('lib/features/finance/money_tables.dart')
              .contains('final debtsOnlyProvider'),
          isTrue);
    });
  });
}
