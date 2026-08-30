/// م279/ي-1 — القراءةُ المقصورةُ على الشهر: **إثباتُ تساوٍ ماليٍّ حقلاً بحقل**.
///
/// ## الفكرة
///
/// الشاشاتُ الماليةُ اليوم تسحب **الجدولَ كاملاً** ثم تُصفّي الشهرَ في Dart.
/// وقياسُ ي-0 أثبت أنّ القراءةَ هي الثقل: 64% من زمن شاشة الأرباح، و**تنمو
/// مع عمر العيادة**. والصوابُ أن تُطلب صفوفُ الشهر وحدَها من الفهرس.
///
/// ## لماذا لا يتغيّر رقمٌ ماليّ
///
/// كلُّ مرشّحاتِ الشهر تبدأ بـ`'${r['date']}'.startsWith(month)`. فالصفُّ
/// الذي يستبعده `getForMonth` **لا يمكن** أن يدخل أيَّ مجموع. وهذا الملفُّ
/// لا يكتفي بالحجّة — **يُثبتها على 191 حقلاً ماليّاً**.
///
/// ## 🔴 والديونُ تبقى كاملةً — بنيوياً لا سهواً
///
/// جدولُ الديون **لا يُقصَر على الشهر**، لسببين: (١) يُراجَع إليه بالمعرّف
/// لتصنيف صفٍّ (`isProsDebtPay`) فقد يكون الدَّينُ من شهرٍ آخر تماماً،
/// و(٢) قاعدةُ المالك: **الديونُ لا تُبرَّد أبداً** — دَينُ 2024 المفتوحُ
/// عملٌ جارٍ لا بياناتٌ قديمة.
library;


import 'package:flutter_test/flutter_test.dart';

import 'money_db_fixture.dart';
import 'money_fingerprint.dart' hide JMap;

/// المسارُ القديم: الجدولُ كاملاً ثم التصفيةُ في Dart.
Map<String, int> _fullReadFingerprint(MoneyFixture fx) => moneyFingerprint(
      records: fx.records,
      prosthetics: fx.prosthetics,
      debts: fx.debts,
      months: fx.months,
      clinics: fx.clinics,
      doctorPct: 50,
    );

/// المسارُ الجديد: صفوفُ الشهر من الفهرس — **والديونُ كاملة**.
///
/// البصمةُ تُبنى شهراً بشهرٍ ثم تُدمج، لأن كلَّ شهرٍ يُقرأ على حدة —
/// وهو بالضبط ما ستفعله الشاشة.
Map<String, int> _scopedReadFingerprint(MoneyFixture fx) {
  final merged = <String, int>{};
  for (final m in fx.months) {
    final recs = fx.repos.records.getForMonth(m).cast<JMap>();
    final pros = fx.repos.prosthetics.getForMonth(m).cast<JMap>();
    merged.addAll(moneyFingerprint(
      records: recs,
      prosthetics: pros,
      debts: fx.debts, // 🔴 كاملةٌ دائماً
      months: [m],
      clinics: fx.clinics,
      doctorPct: 50,
    ));
  }
  return merged;
}

void main() {
  group('م279 — القراءةُ المقصورةُ على الشهر', () {
    late MoneyFixture fx;

    setUpAll(() => fx = buildMoneyFixture());
    tearDownAll(() => fx.dispose());

    test('١ — 🔴 صفرُ فرقٍ ماليٍّ: القراءةُ المقصورة = القراءةُ الكاملة', () {
      final full = _fullReadFingerprint(fx);
      final scoped = _scopedReadFingerprint(fx);

      // البصمةُ الكاملةُ تحوي حقولَ السنة ودفترَ اليوم (مسارٌ لا يُقصَر)،
      // فتُقارَن الحقولُ الشهريةُ — وهي محلُّ التغيير — بلا نقصان.
      final monthlyFull = {
        for (final e in full.entries)
          if (!e.key.startsWith('today/') && !e.key.contains('/year')) e.key: e.value,
      };
      final monthlyScoped = {
        for (final e in scoped.entries)
          if (!e.key.startsWith('today/') && !e.key.contains('/year')) e.key: e.value,
      };

      // حارسٌ أوّل: المقارنةُ ليست فارغةً ولا تحمل أصفاراً.
      expect(realMoneyProblem(full), isNull);
      expect(monthlyFull.length, greaterThan(100),
          reason: 'مقارنةٌ على حقولٍ قليلةٍ لا تُثبت شيئاً');
      expect(monthlyScoped.length, monthlyFull.length,
          reason: 'اختلافُ عددِ الحقول = مسارٌ ماليٌّ اختفى من أحد الطرفين');

      final diff = diffMoney(monthlyFull, monthlyScoped);
      // ignore: avoid_print
      print('حقولٌ مقارَنة: ${monthlyFull.length}\n'
          '${formatMoneyDiff(diff)}');
      expect(diff, isEmpty,
          reason: '🔴 تغيّر رقمٌ ماليّ — قاعدةُ المالك تمنع الدمج');
    });

    test('٢ — 🔴 الشاهدُ السالب: لو قُصِرت الديونُ على الشهر لتغيّر المال',
        () {
      // العيبُ المُعاد عمداً: تقصيرُ الديون كتقصير السجلات — وهو ما يفعله
      // تنفيذٌ متعجّلٌ «للاتساق». لو مرّ هذا خضراءَ لكان الاختبارُ الأولُ
      // لا يحرس شيئاً.
      final full = _fullReadFingerprint(fx);
      final broken = <String, int>{};
      for (final m in fx.months) {
        broken.addAll(moneyFingerprint(
          records: fx.repos.records.getForMonth(m).cast<JMap>(),
          prosthetics: fx.repos.prosthetics.getForMonth(m).cast<JMap>(),
          // ← العيب: ديونُ الشهر وحدَها
          debts: [
            for (final d in fx.debts)
              if ('${d['date'] ?? ''}'.startsWith(m)) d,
          ],
          months: [m],
          clinics: fx.clinics,
          doctorPct: 50,
        ));
      }
      final keys = full.keys.where(
          (k) => !k.startsWith('today/') && !k.contains('/year'));
      final diff = diffMoney(
        {for (final k in keys) k: full[k]!},
        {for (final k in keys) if (broken.containsKey(k)) k: broken[k]!},
      );
      // ignore: avoid_print
      print('الشاهدُ السالب أسقط ${diff.length} حقلاً ✅');
      expect(diff, isNotEmpty,
          reason: '🔴 شاهدٌ لا يسقط = الاختبارُ الأولُ لا يحرس شيئاً');
    });

    test('٢-ب — 🔴 الديونُ **لا تُقصَر بنيوياً**: لا عمودَ تاريخٍ لها', () {
      // اكتشافٌ من التنفيذ: قاعدةُ المالك «الديونُ لا تُبرَّد أبداً» ليست
      // شرطاً في الكود يمكن أن يُنسى — الجدولُ نفسُه **لا يحمل عمودَ
      // `date`** (التاريخُ يعيش في كتلة JSON). فمحاولةُ تقصيرِ الديون
      // بالفهرس **ترمي خطأً فوراً** ولا تنجح صامتةً بأرقامٍ ناقصة.
      //
      // وهذا حارسٌ أقوى من أيِّ اختبار: العيبُ غيرُ قابلٍ للكتابة.
      expect(() => fx.repos.debts.getForMonth('2026-08'), throwsA(anything),
          reason: 'لو صار للديون عمودُ تاريخٍ يوماً، فهذا الاختبارُ ينبّه '
              'أنّ تقصيرَها صار ممكناً — وأنه ممنوعٌ بقرار المالك');
    });

    test('٣ — المدى نصفُ مفتوحٍ: لا يبتلع الشهرَ التالي ولا يُسقط آخرَ يوم',
        () {
      for (final m in fx.months) {
        final scoped = fx.repos.records.getForMonth(m);
        for (final r in scoped) {
          expect('${r['date']}'.startsWith(m), isTrue,
              reason: 'صفٌّ من خارج الشهر تسرّب: ${r['date']} في $m');
        }
        // ولا صفَّ داخل الشهر سقط.
        final expected = fx.records
            .where((r) => '${r['date'] ?? ''}'.startsWith(m))
            .length;
        expect(scoped.length, expected,
            reason: 'عددُ صفوف $m لا يطابق التصفيةَ في Dart');
      }
    });

    test('٤ — ديسمبر يعبر إلى السنة التالية بلا خطأ', () {
      // حالةُ حدٍّ لا توجد في العيّنة (مداها 4 أشهر) فتُفحص مباشرةً:
      // حدُّ 2026-12 يجب أن يكون 2027-01 لا 2026-13.
      final dec = fx.repos.records.getForMonth('2026-12');
      expect(dec, isEmpty); // لا بيانات — والمهمُّ ألّا يرمي
      // وشهرٌ غيرُ صالحٍ لا يفتح المدى على الجدول كلِّه.
      expect(fx.repos.records.getForMonth('سيئ').length, 0,
          reason: 'شهرٌ فاسدٌ يجب ألّا يسحب الجدول');
    });

    test('٥ — قائمةُ السنوات من القاعدة تطابق حسابَها في Dart', () {
      final fromDb = {
        ...fx.repos.records.distinctYears(),
        ...fx.repos.prosthetics.distinctYears(),
      }.toList()
        ..sort();
      final fromDart = {
        for (final r in [...fx.records, ...fx.prosthetics])
          if ('${r['date'] ?? ''}'.length >= 4)
            '${r['date']}'.substring(0, 4),
      }.toList()
        ..sort();
      expect(fromDb, fromDart);
      expect(fromDb, isNotEmpty);
    });

    test('٦ — الاستعلامُ يستعمل الفهرسَ بحثاً لا مسحاً (الجدولان)', () {
      for (final t in ['records', 'prosthetics']) {
        final plan = fx.db.query(
          'EXPLAIN QUERY PLAN SELECT * FROM $t '
          'WHERE date >= ? AND date < ? AND _deleted = 0',
          ['2026-08', '2026-09'],
        );
        final detail = [for (final r in plan) '${r['detail']}'].join(' | ');
        // ignore: avoid_print
        print('$t → $detail');
        expect(detail.toUpperCase(), contains('USING INDEX'),
            reason: '🔴 $t يُمسح كاملاً — الفهرسُ غائبٌ أو لا يخدم الاستعلام. '
                'وبلا فهرسٍ يختفي كلُّ مكسبِ ي-1 ويبقى الخطرُ وحدَه');
      }
    });

    test('٧ — الأداء: القراءةُ المقصورة تقرأ صفوفاً أقلَّ بكثير', () {
      // §17-٤ «نعدّ ولا نوقّت»: البوّابةُ على **عددِ الصفوف** لا الزمن،
      // فاختبارُ الزمن يرفرف على حاويةٍ مشتركة.
      final m = fx.months[fx.months.length ~/ 2];
      final scoped = fx.repos.records.getForMonth(m).length;
      final all = fx.records.length;
      // ignore: avoid_print
      print('شهر $m: مقصورة $scoped صفاً · كاملة $all صفاً '
          '(÷${(all / scoped).toStringAsFixed(1)})');
      expect(scoped, lessThan(all),
          reason: 'لا مكسبَ إن قرأت المقصورةُ نفسَ العدد');
    });
  });
}
