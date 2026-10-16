/// اختبارات م379 — النقرُ على اسمٍ في الخزينة يفتح ملفَّ المريض.
///
///  طلبُ المالك: «أضِف إمكانيةَ الضغط على أيِّ اسمٍ بالخزينة يمكّنني من فتح
///  ملفِّ أيِّ مريض». ونفعُه الفوريُّ أكبرُ من ظاهره: مريضٌ انفصل ملفُّه
///  (بلاغُ إعادة التسمية) يبقى **مرئياً في الخزينة** — فهذه أسرعُ طريقٍ
///  للوصول إلى سجلّاته وتصحيح قيمته.
///
///  ## ما تحرسه هذه الملفّة
///   أ) أنّ **عيادةَ الصفّ** تُمرَّر صريحةً — وهي حكمةُ م89 التي لا تُفقد
///      في النقل: استنتاجُ العيادة بمسح الأسماء يتوقّف عند أوّل تطابقٍ
///      فيخطف سميٌّ في عيادةٍ أخرى الوجهةَ.
///   ب) أنّ الدالّةَ **مفردةٌ مشتركة** لا نسختان تتباعدان (درسُ م205/م212).
///   ج) أنّ نقرةَ الصفِّ القائمةَ **لم تُكسر**.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/features/finance/treasury_logic.dart';
import 'package:flutter_test/flutter_test.dart';

String _live(String path) => File(path)
    .readAsLinesSync()
    .where((l) {
      final t = l.trimLeft();
      return !t.startsWith('//') && !t.startsWith('///');
    })
    .join('\n');

void main() {
  // ══════════════════════════════════════════════════════════════════════
  group('م379/أ — عيادةُ الصفِّ صريحةٌ في الصفّ (حكمةُ م89)', () {
    test('🔴 `ProsCaseRow` تحمل عيادتَها', () {
      final r = ProsCaseRow(
        clinic: 'عيادة الفرع',
        id: 'x',
        debtId: '',
        date: '2026-01-01',
        name: 'مريض',
        lab: '',
        work: '',
        units: 0,
        total: 100,
        paid: 100,
        remaining: 0,
        labShare: 0,
      );
      expect(
        r.clinic,
        'عيادة الفرع',
        reason:
            '🔴 بلا هذا الحقلِ يُستنتَج بمسح الأسماء — وهو ما أَوقع '
            'علّةَ م89: سميٌّ في عيادةٍ أخرى يخطف الوجهةَ.',
      );
    });

    test('والافتراضيُّ فارغٌ فلا ينكسر مُنشئٌ قائم', () {
      final r = ProsCaseRow(
        id: 'x',
        debtId: '',
        date: '2026-01-01',
        name: 'مريض',
        lab: '',
        work: '',
        units: 0,
        total: 100,
        paid: 100,
        remaining: 0,
        labShare: 0,
      );
      expect(
        r.clinic,
        isEmpty,
        reason: 'إضافةٌ غيرُ كاسرة — الاختباراتُ القائمةُ تبني بلا عيادة',
      );
    });

    test('🔴 وتُمرَّر فعلاً عند البناء في منطق الخزينة', () {
      // م82 — انتقل المنطقُ المحضُ إلى `core/finance` (اتجاهُ الاعتماد).
      final src = _live('lib/core/finance/treasury_logic.dart');
      final n = RegExp(r'clinic: cli').allMatches(src).length;
      expect(
        n,
        greaterThanOrEqualTo(2),
        reason:
            '🔴 موضعا بناءِ الصفوف كلاهما (حالاتُ الشهر ودفعاتُ '
            'الشهور السابقة) — ونسيانُ أحدهما يترك نصفَ الصفوف بلا عيادة.',
      );
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م379/ب — مفردةٌ واحدةٌ مشتركة، ونقرةُ الصفِّ سليمة', () {
    test('🔴 الخزينةُ تنادي المفردةَ المشتركةَ بعيادة الصفّ', () {
      final src = _live('lib/features/finance/treasury_tables.dart');
      // 🔴 **`lastIndexOf` لا `indexOf`**: أوّلُ ظهورٍ هو **سطرُ الاستيراد**
      // لا موضعُ النداء — وقد سقط اختباري بذلك حرفياً، وهو الفخُّ نفسُه
      // الموثَّقُ في م373. فالاستيرادُ في الأعلى دائماً والنداءُ بعده.
      final i = src.lastIndexOf('openPatientProfileByName');
      expect(
        i,
        isNot(-1),
        reason: '🔴 بلا التوصيل لا تعمل الميزةُ التي طلبها المالك',
      );
      expect(
        i,
        greaterThan(src.indexOf('openPatientProfileByName')),
        reason: 'ظهورٌ ثانٍ = نداءٌ فعليٌّ لا استيرادٌ وحدَه',
      );
      final near = src.substring(i, (i + 400).clamp(0, src.length));
      expect(near, contains('c.name'));
      expect(
        near,
        contains('clinic: c.clinic'),
        reason: '🔴 حكمةُ م89: العيادةُ الصريحةُ لا الاستنتاج',
      );
    });

    test('🔴 ونقرةُ الصفِّ القائمةُ لم تُكسر (تفاصيلُ المعالجة)', () {
      final src = _live('lib/features/finance/treasury_tables.dart');
      expect(
        src,
        contains('_openCase = c'),
        reason:
            '🔴 الاسمُ نقرةٌ **داخلية**: لا تُلغي سلوكَ الصفِّ ولا '
            'تُضاف نقرةٌ ثالثةٌ تُربك المستخدم.',
      );
    });

    test('🔴 وشاشةُ الديون تستعمل المفردةَ نفسَها — لا نسختان', () {
      final src = _live('lib/features/finance/debts_section.dart');
      expect(
        src,
        contains('openPatientProfileByName'),
        reason: 'درسُ م205: حين يكون السلوكُ واحداً فالمفردةُ ملفٌّ واحد',
      );
      // ولا يبقى جسمٌ ثانٍ يتباعد: المسحُ الثلاثيُّ انتقل إلى المشترك.
      expect(
        src.contains('for (final p in repos.prosthetics.getAll())'),
        isFalse,
        reason: '🔴 بقاءُ الجسم القديم = نسختان، وأوّلُ إصلاحٍ يفترقان',
      );
    });

    test('🔴 والمفردةُ تعطي مخرجاً حين تجهل العيادة — لا تصمت', () {
      final src = _live('lib/features/patients/open_patient_profile.dart');
      expect(
        src,
        contains('patientSearchProvider'),
        reason:
            '🔴 نقرةٌ لا يحدث بعدها شيءٌ = حجبٌ بلا مخرج. فتُعبّأ '
            'خانةُ البحث ويُنتقل لتبويب السجلات.',
      );
      expect(src, contains('activeTabProvider'));
    });
  });
}
