/// م278 — حراسةُ **أداةِ الحراسة** نفسِها.
///
/// البصمةُ الماليةُ ستكون الشاهدَ على كلِّ بندٍ قادمٍ في الحزمة ي. وشاهدٌ
/// لا يُفحص **أخطرُ من لا شاهد** — لأنه يعطي أماناً كاذباً. فهذه الاختباراتُ
/// تُثبت أربعةَ أشياءَ قبل الاعتماد عليها:
///
///   ١) البصمةُ **تحمل مالاً حقيقياً** في كلِّ فروعها (لا تساويَ أصفار).
///   ٢) البصمةُ **مستقرّة**: نفسُ البيانات ⇒ نفسُ البصمة بالضبط.
///   ٣) 🔴 **الشاهدُ السالب**: قرشٌ واحدٌ يتغيّر ⇒ الفرقُ يظهر **مسمّىً بحقله**.
///   ٤) تكشف **اختفاءَ حقل**، لا تغيُّرَ قيمةٍ فقط.
///
/// 🔴 **وخطأٌ وقع فعلاً في أوّل نسخةٍ من هذا الملف** — يُسجَّل لئلا يتكرّر:
/// بنيتُ البصمةَ على صفوف المولّد **الخام** بلا المرور بالقاعدة. وحقلا
/// `date` و`clinic` في جدول الديون **لا عمودَ لهما** (يعيشان في كتلة JSON)،
/// فخرجت الصفوفُ بلا تاريخٍ وسقطت كلُّ حسابات الديون **صامتةً**. ولم يكشفه
/// إلا الحارسُ في [realMoneyProblem] حين رفض بصمةً بلا ديونٍ مفتوحة —
/// وهو بالضبط سببُ وجوده.
library;

import 'package:dental_clinic_flutter/core/utils/js_compat.dart';
import 'package:flutter_test/flutter_test.dart';

import 'money_db_fixture.dart';
import 'money_fingerprint.dart';

Map<String, int> _fp(MoneyFixture d) => moneyFingerprint(
      records: d.records,
      prosthetics: d.prosthetics,
      debts: d.debts,
      months: d.months,
      clinics: d.clinics,
      doctorPct: 50,
    );

void main() {
  group('م278 — البصمةُ الماليةُ صالحةٌ للحراسة', () {
    late MoneyFixture fx;

    setUpAll(() => fx = buildMoneyFixture());
    tearDownAll(() => fx.dispose());

    test('١ — تحمل مالاً حقيقياً في كلِّ فروعها', () {
      final f = _fp(fx);

      final problem = realMoneyProblem(f);
      expect(problem, isNull,
          reason: 'بصمةٌ بلا مالٍ حقيقيٍّ تمرّ دائماً وتعطي أماناً كاذباً: '
              '$problem');

      // ignore: avoid_print
      print('حقولُ البصمة: ${f.length} · شهور: ${fx.months.length} · '
          'عيادات: ${fx.clinics.length} · '
          'سجلات: ${fx.records.length} · ديون: ${fx.debts.length}');
      expect(f.length, greaterThan(150),
          reason: 'بصمةٌ صغيرةٌ = مساراتٌ ماليةٌ غيرُ محروسة');
    });

    test('٢ — مستقرّة: نفسُ البيانات ⇒ نفسُ البصمة بالضبط', () {
      expect(diffMoney(_fp(fx), _fp(fx)), isEmpty,
          reason: 'بصمةٌ غيرُ مستقرّةٍ تُنتج إنذاراتٍ كاذبةً فتُهمَل');
    });

    test('٣ — 🔴 الشاهدُ السالب: قرشٌ واحدٌ يتغيّر ⇒ الفرقُ يظهر مسمّىً', () {
      final before = _fp(fx);

      // أصغرُ تغييرٍ ممكن: قرشٌ على أوّل صفٍّ نقديٍّ حقيقيّ.
      final target = fx.records.firstWhere(
        (r) =>
            jsNumOr0(r['amount']) > 0 &&
            !jsTruthy(r['isAnalysis']) &&
            !jsTruthy(r['isDebt']),
        orElse: () => throw StateError('لا صفَّ نقديٌّ في العيّنة'),
      );
      final original = jsNumOr0(target['amount']);
      target['amount'] = original + 0.01;

      final after = _fp(fx);
      final diff = diffMoney(before, after);
      target['amount'] = original; // أرجِعْ فوراً — الرفيقاتُ تشترك بالحالة

      // ignore: avoid_print
      print(formatMoneyDiff(diff, max: 6));

      expect(diff, isNotEmpty,
          reason: '🔴 بصمةٌ لا تكشف قرشاً = اختبارٌ لا يحرس شيئاً');
      expect(diff.keys.any((k) => k.contains('/report/')), isTrue,
          reason: 'الفرقُ لم يصل التقريرَ الشهريَّ — البصمةُ لا تغطّيه');
    });

    test('٤ — 🔴 شاهدٌ سالبٌ ثانٍ: قرشٌ على دَينٍ مفتوح يظهر أيضاً', () {
      // الديونُ أكثرُ المسارات حساسيةً وأقلُّها تغطيةً في الاختبارات
      // القديمة — فلها شاهدُها المستقل.
      final before = _fp(fx);
      final d = fx.debts.firstWhere(
        (x) => jsNumOr0(x['remaining']) > 0,
        orElse: () => throw StateError('لا دَينَ مفتوحٌ في العيّنة'),
      );
      final original = jsNumOr0(d['remaining']);
      d['remaining'] = original + 0.01;

      final after = _fp(fx);
      final diff = diffMoney(before, after);
      d['remaining'] = original;

      expect(diff.keys.any((k) => k.contains('/treasury/debtRem')), isTrue,
          reason: 'قرشٌ على دَينٍ مفتوحٍ لم يصل بصمةَ الخزينة');
    });

    test('٥ — تكشف اختفاءَ حقلٍ لا تغيُّرَ قيمةٍ فقط', () {
      final full = _fp(fx);
      final trimmed = Map<String, int>.from(full)
        ..remove(full.keys.firstWhere((k) => k.contains('/treasury/grand')));
      final diff = diffMoney(full, trimmed);
      expect(diff.length, 1);
      expect(diff.values.first, contains('اختفى حقل'),
          reason: 'حقلٌ يختفي تغييرٌ ماليٌّ أخفى من قيمةٍ تتبدّل');
    });
  });
}
