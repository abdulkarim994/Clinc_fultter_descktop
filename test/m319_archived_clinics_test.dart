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
  group('م319/أ — الإعداداتُ تعرض المؤرشفةَ وتديرها', () {
    late String src;
    setUpAll(
        () => src = _live('lib/features/settings/settings_screen.dart'));

    test('🔴 كتلةُ المؤرشفة موصولةٌ بقائمة العيادات فعلاً', () {
      expect(src.contains('Widget _archivedClinicsBlock()'), isTrue);
      expect(src.contains('_archivedClinicsBlock()'), isTrue,
          reason: '🔴 كتلةٌ معرَّفةٌ غيرُ منادَاة = لا شيءَ يراه المالك');
      // والنداءُ داخلَ بناءِ الشاشة لا داخلَ تعريفها وحدَه.
      final calls = '_archivedClinicsBlock()'.allMatches(src).length;
      expect(calls, greaterThanOrEqualTo(2),
          reason: '🔴 تعريفٌ بلا نداء');
    });

    test('وتقرأ المصدرَ نفسَه الذي تعرضه السجلات (لا قائمةً ثانية)', () {
      expect(src.contains('archivedClinicsOf(_readConfig())'), isTrue,
          reason: '🔴 مصدرُ حقيقةٍ ثانٍ للمؤرشفة ⇒ شاشتان تفترقان');
    });

    test('🔴 ولكلِّ مؤرشفةٍ حذفٌ واستعادة', () {
      expect(src.contains("value: 'restore'"), isTrue);
      expect(src.contains('_restoreArchivedClinic('), isTrue);
      // الحذفُ يمرّ بمسارِ الحذف الخطير القائم — لا مسارٌ ثانٍ أضعف.
      final i = src.indexOf('Widget _archivedClinicsBlock()');
      final blk = src.substring(i, i + 3200);
      expect(blk.contains('_confirmDeleteClinic('), isTrue,
          reason: '🔴 حذفٌ بمسارٍ ثانٍ بلا جردٍ ولا تجميدٍ ماليّ');
    });

    test('🔴 والاستعادةُ تفحص حدَّ الخطة — لا بابٌ خلفيٌّ للتجاوز', () {
      final i = src.indexOf('void _restoreArchivedClinic(');
      expect(i, greaterThan(0));
      final fn = src.substring(i, i + 1400);
      expect(fn.contains('cachedMaxClinics()'), isTrue,
          reason: '🔴 استعادةٌ بلا فحصِ حدٍّ = عيادةٌ إضافيةٌ مجاناً — وهو '
              'عينُ ما حذّر منه المالكُ في م318');
      expect(fn.contains('clinics.length >= max'), isTrue);
      // يُنزع الاسمُ من قائمة المؤرشفة وإلا ظهر في القائمتين معاً.
      expect(fn.contains('configRemoveItem'), isTrue);
      expect(fn.contains('kArchivedClinicsKey'), isTrue);
      expect(fn.contains("configAddItem(const ['clinics']"), isTrue);
    });
  });

  group('م319/ب — الوسمُ ظاهرٌ على المنصّتين', () {
    test('الهاتف: شارةُ «مؤرشفة» على بطاقة العيادة', () {
      final phone = _live('lib/features/patients/patients_tab.dart');
      expect(phone.contains('archivedClinicsOf('), isTrue);
      expect(phone.contains("Text('مؤرشفة'"), isTrue,
          reason: '🔴 تُعرض بلا علامةٍ فتبدو عيادةً نشطة — نصفُ البلاغ');
    });

    test('المكتب: الشارةُ نفسُها (قاعدةُ المنصّتين)', () {
      final desk =
          _live('lib/features/desktop/screens/records_desktop.dart');
      expect(desk.contains('archivedClinics'), isTrue);
      expect(desk.contains("Text('مؤرشفة'"), isTrue,
          reason: '🔴 وصل الوسمُ جهازاً ونُسي الآخر (درسُ م230/م317)');
    });
  });

  group('م319/ج — 🔴 الفخُّ: المؤرشفةُ تبقى قابلةً للحذف', () {
    test('لم تُعامَل «قراءة-فقط» في حسمِ الوصول', () {
      // لو أُضيفت المؤرشفةُ إلى `allClinics` أو إلى مجموعةِ الحجب لصمت
      // زرُّ الحذف: `deleteClinicCascade` يرفض القراءة-فقط قبل أيِّ عمل.
      final acc = _live('lib/data/license/clinic_access.dart');
      expect(acc.contains('archivedClinics'), isFalse,
          reason: '🔴 وسمُ المؤرشفة في حسمِ الوصول **يكسر حذفَها** — '
              '`deleteClinicCascade` يبدأ بـ`clinicIsReadOnly` فيعود بصفر');
      final admin =
          _live('lib/features/settings/clinic_admin.dart');
      expect(admin.contains('if (clinicIsReadOnly(repos, cl)) return 0;'),
          isTrue,
          reason: 'الحارسُ الذي يوجب أن يبقى الوسمُ عرضياً لا دلالياً');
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
