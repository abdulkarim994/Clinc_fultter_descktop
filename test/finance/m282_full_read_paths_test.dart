/// م282/ي-1 — **ما يبقى على القراءة الكاملة عمداً، ولماذا.**
///
/// ## المشكلةُ التي يحرسها هذا الملف
///
/// بعد م279…م281 صار «تقصيرُ القراءة» هو النمطَ الغالب. والخطرُ التالي أن
/// يأتي وكيلٌ (أو أنا في جولةٍ لاحقة) فيرى مساراً يقرأ الجداولَ كاملةً
/// فيظنّه **سهواً باقياً** ويُقصّره «إكمالاً للبند» — **فيفقد مالاً**.
///
/// فهذه المساراتُ ليست سهواً: كلٌّ منها فُحص وتُرك **بسبب**، والسببُ مكتوبٌ
/// هنا ومحروسٌ باختبار.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String liveCode(String path) => File(path)
    .readAsLinesSync()
    .where((l) {
      final t = l.trimLeft();
      return !t.startsWith('//') && !t.startsWith('///');
    })
    .join('\n');

void main() {
  group('م282 — المساراتُ التي تبقى كاملةً بسبب', () {
    test('١ — 🔴 تجميدُ ماليةِ عيادةٍ قبل حذفها يقرأ **كلَّ** التاريخ', () {
      // `freezeClinicFinance` تُنتج **السجلَّ الماليَّ الدائم** لعيادةٍ
      // تُحذف: لكلِّ شهرٍ فيه نشاطٌ منذ أوّل يوم. وهي:
      //   • تجري **مرّةً واحدةً** على فعلِ حذفٍ صريحٍ — لا في `build`،
      //     فلا كلفةَ أداءٍ متكرّرة أصلاً.
      //   • ونتيجتُها **لا تُحسب مرّةً ثانية**: تُخزَّن في الإعدادات وتُعرض
      //     بعد زوال البيانات. فصفٌّ يسقط منها = **مالٌ يختفي إلى الأبد**.
      // ⇒ تقصيرُها ليس تحسيناً، بل فقدُ سجلٍّ ماليٍّ دائم.
      final code = liveCode('lib/features/settings/clinic_admin.dart');
      final i = code.indexOf('freezeClinicFinance');
      expect(i, greaterThan(0));
      final body = code.substring(i, code.indexOf('\n}', i));
      expect(body.contains('getForMonth') || body.contains('getForRange'),
          isFalse,
          reason: '🔴 تُقصَر قراءةُ تجميدِ العيادة — واللقطةُ دائمةٌ لا '
              'تُحسب ثانيةً، فصفٌّ يسقط = مالٌ يختفي إلى الأبد');
      expect(body.contains('getAll()'), isTrue,
          reason: 'اللقطةُ تحتاج كلَّ التاريخ');
    });

    test('٢ — 🔴 الديونُ تُقرأ كاملةً في المصدر المقصور نفسِه', () {
      // أرضيةُ الزمن المقصودة: قِيس أنها **87–95%** من زمن الشاشة بعد ي-1
      // (159 مث من 183 عند شكل العشر سنين). ومع ذلك تبقى — قاعدةُ المالك:
      // الديونُ لا تُبرَّد أبداً. والحلُّ ليس تقصيرَها بل **القراءةَ
      // النحيفة** (ي-2): قِيس أنها تخفضها إلى 33.9 مث (×4.7) **بلا
      // استثناءِ دَينٍ واحدٍ من الحساب**.
      final code = liveCode('lib/features/finance/money_tables.dart');
      // ⚠️ **التعريفَ لا أوّلَ ذكرٍ للاسم**: `monthMoneyTablesProvider`
      // يذكر الاسمَ قبل تعريفِه، فالبحثُ عن الاسم وحدَه يقتطع الكتلةَ
      // الخطأ ويسقط الحارسُ بلا عيب (وقع فعلاً في م282).
      final i = code.indexOf('final rangeMoneyTablesProvider');
      expect(i, greaterThan(0), reason: 'تعريفُ المزوّد غيرُ موجود');
      final body = code.substring(i, code.indexOf('});', i));
      expect(body.contains('debts.getAll()'), isTrue,
          reason: '🔴 الديونُ لا تُقصَر — قرارُ المالك، ومُثبَتٌ في م279 '
              'أنّ تقصيرَها يُغيّر 98 حقلاً ماليّاً');
    });

    test('٣ — 🔴 المصدرُ الكاملُ باقٍ لمن يحتاج كلَّ المدى', () {
      // شاشاتٌ لا يصحُّ تقصيرُها: الأرشيفُ (كلُّ الشهور) · المواعيدُ ·
      // دفترُ اليوم (يحتسب بـ`incomeDate` لا `date` — م101). فحذفُ
      // `moneyTablesProvider` «تنظيفاً» يكسرها كلَّها.
      final code = liveCode('lib/features/finance/money_tables.dart');
      expect(code.contains('final moneyTablesProvider'), isTrue,
          reason: 'المصدرُ الكاملُ لازمٌ لمن يقرأ كلَّ المدى');
      // وهو أيضاً ما يُعاد عند إطفاء المفتاح — فحذفُه يُلغي زرَّ التراجع.
      expect(code.contains('return ref.watch(moneyTablesProvider);'), isTrue,
          reason: 'إطفاءُ المفتاح يُعيد الكاملَ حرفياً — وهذا زرُّ التراجع');
    });

    test('٤ — دفترُ اليوم لم يُقصَر: يحتسب بيوم وصولِ المال', () {
      // م101: الإيرادُ يُحسب بـ`incomeDate` إن وُجد. و`getForMonth` على
      // `date`. فتقصيرُ دفتر اليوم بالتاريخ **يُخفي مبلغاً وصل في شهرٍ
      // وسُجّل في آخر** — وهو أسوأُ عطلٍ ماليٍّ ممكن: صحيحٌ في الظاهر.
      final code = liveCode('lib/features/records/home_logic.dart');
      expect(code.contains('incomeDate'), isTrue,
          reason: 'أساسُ الاحتساب في دفتر اليوم');
      // والدالّةُ المقصورةُ موثَّقٌ فيها هذا القيدُ صراحةً.
      final repo = File('lib/data/repositories/base_repository.dart')
          .readAsStringSync();
      expect(repo.contains('incomeDate'), isTrue,
          reason: 'قيدُ «لا تُستعمل لدفتر اليوم» يجب أن يبقى موثَّقاً في '
              'الدالّة نفسِها — لا في تقريرٍ يُنسى');
    });
  });
}
