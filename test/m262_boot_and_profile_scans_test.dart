/// اختبارات م262 (خارطةُ الطريق ب-3 · ب-4 · ب-5 · ب-6) — آخرُ المسوحِ
/// الكاملةِ في مسارات الإقلاع والطلب.
///
/// ## أربعُ علَلٍ مقيسة
///
/// | البند | الموضع | ما كان |
/// |---|---|---|
/// | **ب-3** | `app_shell` تذكيرُ المواعيد | مسحُ **كلِّ** المواعيد في كلِّ إقلاع لأجل يومين |
/// | **ب-4** | كشفُ الحساب | `setState` لكلِّ حرفٍ ⇒ إعادةُ بناء الجدول كاملاً |
/// | **ب-5** | قائمةُ صفِّ دخل اليوم | **أربعُ** قراءاتٍ كاملةٍ عند كلِّ نقرةِ صف |
/// | **ب-6** | ملفُّ المريض | ثلاثةُ مسوحٍ كاملةٍ لأخذ صفوفِ **مريضٍ واحد** |
///
/// و**ب-6 هو شكوى المالك الصريحة**: «عند فتح السجل يحمّل كل شيء».
///
/// ## المبدأُ الحاكم في هذا الميلستون
///
/// لكلِّ موضعٍ **أضيقُ مصدرٍ يكفي**، بهذا الترتيب:
///   ١) قراءةٌ **مفهرسةٌ** بالنطاق أو بالمريض إن كان الترشيحُ عليها أصلاً.
///   ٢) وإلا **المصدرُ المذكَّر** (`moneyTablesProvider`) — قراءةٌ واحدةٌ
///      مشتركةٌ بدل مسحٍ جديد.
///   ٣) و**لا يُضيَّق** ما يحتاج الجدولَ كاملاً بحكم المنطق (وراثةُ الهوية
///      عبر روابط الدين/التركيبة) — التضييقُ هناك **يُسقط صفوفاً**، وهذا
///      خطأٌ أسوأُ من البطء.
///
/// ## ما لم يُنفَّذ — بسببٍ معلَن
///
/// **الرسمُ الكسولُ لجدول كشف الحساب** لم يُنفَّذ: الجدولُ بطاقةٌ واحدةٌ
/// بإطارٍ (201 سطراً) تتقاسم رأسَها وصفوفَها عروضَ أعمدةٍ محسوبة، وتفكيكُها
/// لبانيةٍ كسولةٍ يخاطر بانزياحِ محاذاةٍ **في جدولٍ ماليّ** — وصفوفُه
/// محدودةٌ بمدى التاريخ المختار أصلاً. فشُحنت المهلةُ (وهي علّةُ كلِّ حرف)
/// وأُرجئ الكسلُ إلى بندٍ مستقلٍّ في خارطة الطريق. **لا يُدَّعى إنجازُه.**
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// يُعيد الملفَّ بلا أسطرِ التعليق — فخُّ م244 (تعليقٌ يقتبس الكودَ القديم
/// فيُطابقه الفحص) وقع مرتين في هذا المشروع؛ لا ثالثةَ.
String liveCode(String path) => File(path)
    .readAsLinesSync()
    .where((l) {
      final t = l.trimLeft();
      return !t.startsWith('//') && !t.startsWith('///');
    })
    .join('\n');

void main() {
  group('م262/ب-3 — تذكيرُ المواعيد لا يمسح الجدول', () {
    const f = 'lib/features/shell/app_shell.dart';

    test('🔴 لا `appointments.getAll()` في مسار الإقلاع', () {
      expect(liveCode(f).contains('appointments.getAll()'), isFalse,
          reason: 'مسحُ كلِّ المواعيد في كلِّ تشغيل لأجل نافذةِ يومين');
    });

    test('والقراءةُ صارت مفهرسةً بالنطاق', () {
      expect(liveCode(f).contains('getByDateRange('), isTrue,
          reason: 'الفهرسُ على `date` قائمٌ — استعمالُه هو الإصلاح');
    });
  });

  group('م262/ب-4 — كشفُ الحساب: مهلةُ بحث', () {
    const f = 'lib/features/finance/statement_section.dart';

    test('🔴 لا `setState` فوريٌّ مع كلِّ حرف', () {
      expect(liveCode(f).contains('onChanged: (_) => setState(() {})'),
          isFalse);
      expect(liveCode(f).contains('_onSearchChanged'), isTrue);
    });

    test('والفلترةُ تقرأ النصَّ المُطبَّق لا محتوى الحقل لحظةً', () {
      final live = liveCode(f);
      expect(live.contains('_nameQuery'), isTrue);
      expect(live.contains('nameQuery: _nameCtl.text'), isFalse,
          reason: 'قراءةُ الحقلِ لحظةً تُبطل المهلةَ من حيث لا يُشعر: '
              'يُعاد البناءُ لسببٍ آخرَ فتُطبَّق كتابةٌ لم تنضج بعد');
    });

    test('والمؤقّتُ يُلغى عند الإغلاق (لا تسريبَ ولا مؤقّتٌ معلّق)', () {
      expect(liveCode(f).contains('_searchDebounce?.cancel()'), isTrue,
          reason: 'مؤقّتٌ حيٌّ بعد التخلّص يُسقط اختباراتِ الودجات '
              'بـ!timersPending — درسُ م239');
    });
  });

  group('م262/ب-5 — قائمةُ صفِّ دخل اليوم', () {
    const f = 'lib/features/records/daily_income_screen.dart';

    test('🔴 لا مسحَ كاملاً عند فتح قائمة الصف', () {
      // 🔴 أوّلُ صياغةٍ فحصت `repos.X.getAll()` وحدَها، فبقي الشاهدُ
      // السالبُ **أخضرَ** حين أُعيدت العلّةُ بصيغة
      // `ref.read(reposProvider).records.getAll()` — نفسُ المسح بمسمّى
      // آخر. فالفحصُ الآن على **الكيان + getAll** أياً كان الطريقُ إليه.
      final live = liveCode(f);
      for (final t in [
        'records.getAll()',
        'prosthetics.getAll()',
        'debts.getAll()',
      ]) {
        expect(live.contains(t), isFalse,
            reason: 'أربعُ قراءاتٍ كاملةٍ لكلِّ نقرةِ صف: $t');
      }
    });

    test('والمصدرُ المذكَّر مستعمل', () {
      expect(liveCode(f).contains('moneyTablesProvider'), isTrue);
    });
  });

  group('م262/ب-6 — ملفُّ المريض: أضيقُ مصدرٍ يكفي', () {
    const f = 'lib/features/patients/patient_profile_screen.dart';

    test('🔴 لا مسحَ كاملاً إلا في الموضع المستثنى بقصد', () {
      final live = liveCode(f);
      for (final t in [
        'records.getAll()',
        'prosthetics.getAll()',
        'appointments.getAll()',
      ]) {
        expect(live.contains(t), isFalse,
            reason: 'شكوى المالك حرفياً «فتحُ السجل يحمّل كل شيء»: \$t');
      }
      // 🔴 `debts.getAll()` **يبقى في موضعٍ واحدٍ بقصد**: `_linkedDebtOf`
      // مسارُ «اكتب ثم اقرأ» (م234/م103) — تغذيتُه من الذاكرة تُخفي
      // الدَّينَ المكتوبَ لتوّه. حاولتُ ذلك في هذه الجولة فأسقط حارسَ
      // م234 فوراً، فتراجعتُ. **ما يكتب يقرأ طازجاً (§17-٢).**
      final hits = 'debts.getAll()'.allMatches(live).length;
      expect(hits, 1,
          reason: 'المسموحُ موضعٌ واحدٌ فقط (`_linkedDebtOf`) — '
              'وُجد \$hits');
    });

    test('والقراءاتُ بنطاق المريض حيث يصحّ ذلك', () {
      final live = liveCode(f);
      expect(live.contains('records.getByPatient(name)'), isTrue);
      expect(live.contains('debts.getDebtsByPatient(name)'), isTrue);
      expect(live.contains('appointments.getByPatient(name)'), isTrue);
    });

    test('ولم يُضيَّق ما يحتاج الجدولَ كاملاً (لا تُسقَط صفوف)', () {
      // مسارُ الطباعة يرث الهويةَ عبر روابط الدين/التركيبة، فقد يحمل صفٌّ
      // اسماً آخرَ وينتمي للمريض. تضييقُه بالاسم يُسقط صفوفاً — والصوابُ
      // أن يقرأ من المصدر المذكَّر لا أن يُضيَّق.
      final live = liveCode(f);
      expect(live.contains('records: tbPrint.records'), isTrue,
          reason: 'مسارُ الطباعة يجب أن يبقى على الجداول الكاملة المذكَّرة');
      expect(live.contains('records: repos.records.getByPatient'), isFalse,
          reason: 'تضييقُ مسار الطباعة بالاسم يُسقط الصفوفَ الموروثةَ '
              'بالهوية — خطأٌ أسوأُ من البطء');
    });
  });
}
