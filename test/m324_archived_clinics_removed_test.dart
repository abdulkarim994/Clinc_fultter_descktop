/// م319 — 🔴 **الأرشفةُ كانت طريقاً باتجاهٍ واحد**.
///
/// ## بلاغُ المالك (بلقطتين)
///
/// «بعد ما عملنا جدد لازم يطلعوا بالعيادات، ولا كيف بدي أحذفهم أو أعدّل
/// عليهم؟؟ شوف الفرق» — ولقطتاه تُظهران **ثمانَ عياداتٍ في السجلات** و
/// **خمساً في الإعدادات**.
///
/// ## الآلية
///
/// خيارُ «الجديدة فقط» عند إعادة التسمية (م170) يُخرج الاسمَ القديم من
/// `clinics` إلى `archivedClinics` — فيبقى **عرضاً تاريخياً** في السجلات
/// والمالية. وشاشةُ السجلات تعرض `clinics + archivedClinics`، أما شاشةُ
/// الإعدادات فتعرض `clinics` وحدَها ⇒
///
///   ١) **الفرقُ الذي رآه المالك**: أسماءٌ في السجلات لا مقابلَ لها في
///      الإعدادات.
///   ٢) و**لا مدخلَ لإدارتها إطلاقاً**: لا حذفَ ولا استعادة — أرشفةٌ بلا
///      رجعة.
///   ٣) وتُعرض في السجلات **بلا أيِّ علامة** فتبدو عيادةً نشطةً كغيرها
///      (بينما المحميّةُ تحمل «قراءة فقط») ⇒ يعدّها المالكُ من عياداته.
///
/// ## 🔴 وفخٌّ تجنّبتُه بوعي
///
/// كان المغري أن تُعامَل المؤرشفةُ «قراءة-فقط» في `clinicAccessOf` فتُوسم
/// تلقائياً. **وذلك كان سيكسر الحذفَ نفسَه**: `deleteClinicCascade` يبدأ
/// بـ`if (clinicIsReadOnly(...)) return 0` ⇒ فزرُّ «حذفها نهائياً» الذي
/// أضفتُه كان سيصمت بلا أثر. فالوسمُ **عرضيٌّ** والحذفُ يبقى ممكناً.
library;

import 'dart:io' as io;

import 'package:dental_clinic_flutter/features/settings/clinic_admin.dart'
    show archivedClinicsOf, kArchivedClinicsKey;
import 'package:flutter_test/flutter_test.dart';

String _live(String path) => io.File(path)
    .readAsLinesSync()
    .where((l) {
      final t = l.trimLeft();
      return !t.startsWith('//') && !t.startsWith('///');
    })
    .join('\n');

void main() {
  // ══ م324 — 🔴 **قرارُ المالك (2026-09-02): القسمُ أُلغي** ══
  //
  // بلاغُه حرفياً: «خيارٌ بالإعدادات اسمه العيادات المؤرشفة — أحسّه
  // تعقيداً زائداً … الغِ خيار عيادات مؤرشفة». وإعادةُ التسمية صارت فعلاً
  // واحداً ينقل كلَّ شيءٍ للاسم الجديد، فلا اسمَ قديماً يُؤرشَف أصلاً.
  //
  // ⚠️ **ولم أحذف الحارسَ بل قلبتُه**: قاعدةُ المشروع «اتبع النيّة ولا
  // تحذف حارساً سقط» تعني ألّا يُحذف حارسٌ لأنه أزعجك. وهنا **النيّةُ
  // نفسُها تقاعدت بقرارِ المالك**، فالحارسُ يتقاعد معها — ويُستبدَل بحارسٍ
  // يمنع **عودتَها** بلا قرارٍ جديد. (وحارسا §ب و§ج باقيان: الوسمُ
  // والفخُّ ما زالا صحيحين لبياناتٍ قديمةٍ قد تحمل أسماءً مؤرشفة.)
  group('م324/أ — قسمُ «العيادات المؤرشفة» أُزيل من الإعدادات', () {
    late String src;
    setUpAll(() => src = _live('lib/features/settings/settings_screen.dart'));

    test('🔴 لا كتلةَ ولا استعادةَ ولا قراءةَ للقائمة في الإعدادات', () {
      for (final gone in const [
        '_archivedClinicsBlock',
        '_restoreArchivedClinic',
        "archivedClinicsOf(_readConfig())",
      ]) {
        expect(
          src.contains(gone),
          isFalse,
          reason:
              '🔴 «$gone» عاد إلى شاشة الإعدادات — والمالكُ ألغى '
              'القسمَ صراحةً في 2026-09-02. لا يعود إلا بقرارٍ جديد.',
        );
      }
    });

    test('🔴 وإعادةُ التسمية فعلٌ واحدٌ لا خياران', () {
      expect(
        src.contains("Text('تأكيد التعديل')"),
        isTrue,
        reason: 'الحوارُ صار تأكيداً لا اختياراً',
      );
      expect(
        src.contains("Text('الجديدة فقط')"),
        isFalse,
        reason: '🔴 الخيارُ الذي كان يُنشئ الاسمَ المؤرشف — أُزيل',
      );
      expect(
        src.contains("Text('كامل السجل')"),
        isFalse,
        reason: 'ولا زرَّ ثانيَ بجانبه',
      );
    });

    test('ومسارُ المستقبل باقٍ خلف مفتاحه (لا يُحذف عملٌ مُختبَر)', () {
      expect(
        src.contains('_monthAligned'),
        isTrue,
        reason:
            'قولُ المالك: «مستقبلاً رح تضلّ بالاسم القديم» — '
            'المسارُ مبنيٌّ ومُختبَرٌ ويُشغَّل بمفتاحٍ لا بكتابةِ كود',
      );
    });
  });

  group('م319/ب — الوسمُ ظاهرٌ على المنصّتين', () {
    test('الهاتف: شارةُ «مؤرشفة» على بطاقة العيادة', () {
      final phone = _live('lib/features/patients/patients_tab.dart');
      // 🔴 م326 — **صُحِّح هذا الشاهدُ عمداً، ولم يُحذف.**
      //
      // كان يفحص `archivedClinicsOf(` حرفياً، فسقط في CI حين مرّ العرضُ
      // بالمزوّد المرشَّح. والسقوطُ كان **صحيحاً**: مصدرُ الوسم تغيّر.
      // لكنّ القاعدةَ التي يحرسها لم تتغيّر — «المؤرشفةُ لا تُعرض بلا
      // علامة» — فيُحدَّث إلى المصدر الجديد بدل أن يُسكَت.
      expect(
        phone.contains('archivedClinicsShownProvider'),
        isTrue,
        reason:
            '🔴 م326 — المصدرُ صار المزوّدَ المرشَّح: الاسمُ المؤرشفُ '
            '**ذو التاريخ** يُعرض موسوماً، والفارغُ لا يُعرض إطلاقاً.',
      );
      // م412 — dart format جزّأ `Text('مؤرشفة',` على سطرين؛ نطابق النص الدالّ.
      expect(
        phone.contains("'مؤرشفة'"),
        isTrue,
        reason: '🔴 تُعرض بلا علامةٍ فتبدو عيادةً نشطة — نصفُ البلاغ',
      );
    });

    test('المكتب: الشارةُ نفسُها (قاعدةُ المنصّتين)', () {
      final desk = _live('lib/features/desktop/screens/records_desktop.dart');
      expect(desk.contains('archivedClinics'), isTrue);
      // م412 — نفس تسامح كسر السطر على نسخة المكتب.
      expect(
        desk.contains("'مؤرشفة'"),
        isTrue,
        reason: '🔴 وصل الوسمُ جهازاً ونُسي الآخر (درسُ م230/م317)',
      );
    });
  });

  group('م319/ج — 🔴 الفخُّ: المؤرشفةُ تبقى قابلةً للحذف', () {
    test('لم تُعامَل «قراءة-فقط» في حسمِ الوصول', () {
      // لو أُضيفت المؤرشفةُ إلى `allClinics` أو إلى مجموعةِ الحجب لصمت
      // زرُّ الحذف: `deleteClinicCascade` يرفض القراءة-فقط قبل أيِّ عمل.
      final acc = _live('lib/data/license/clinic_access.dart');
      expect(
        acc.contains('archivedClinics'),
        isFalse,
        reason:
            '🔴 وسمُ المؤرشفة في حسمِ الوصول **يكسر حذفَها** — '
            '`deleteClinicCascade` يبدأ بـ`clinicIsReadOnly` فيعود بصفر',
      );
      final admin = _live('lib/features/settings/clinic_admin.dart');
      expect(
        admin.contains('if (clinicIsReadOnly(repos, cl)) return 0;'),
        isTrue,
        reason: 'الحارسُ الذي يوجب أن يبقى الوسمُ عرضياً لا دلالياً',
      );
    });

    test('ودالّةُ القراءةِ نفسُها لم تتغيّر دلالتُها', () {
      final cfg = <String, Object?>{
        kArchivedClinicsKey: ['أ', '  ب  ', '', 'ج'],
      };
      expect(archivedClinicsOf(cfg), ['أ', 'ب', 'ج']);
      expect(archivedClinicsOf(const {}), isEmpty);
    });
  });
}
