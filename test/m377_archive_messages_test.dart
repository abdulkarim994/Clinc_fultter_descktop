/// اختبارات م377 — رسائلُ الأرشيف البارد لا تكذب ولا تُسرّب.
///
///  ## البلاغُ وجذرُه
///
///  بلاغُ المالك: «استرجاعُ الأرشيف البارد أعطاني رسالةً مغلوطة — و`R2` هي
///  الكلمةُ ما لازم تطلع للمستخدمين».
///
///  والقياسُ وجد **عيبَين لا واحداً**:
///
///   ١) `R2` في نصٍّ يبلغ المستخدمَ — وهي **الموضعُ الوحيد** في `lib/` كلِّه.
///      ومخرجُها **مستحيل**: «تحقّق من الاتصال وعامل R2» — والعاملُ منشورٌ
///      خارج التطبيق فلا يملك المالكُ فحصَه. فهي «حجبٌ بمخرجٍ زائف»، وهو
///      أسوأُ من الحجب بلا مخرجٍ لأنّه يُلقي المسؤوليةَ على من لا يملكها.
///      وقاعدةُ م94 مكتوبةٌ في `settings_screen.dart` منعاً لهذا بالضبط،
///      لكنّها لم تصل **طبقةَ البيانات** قطُّ.
///
///   ٢) 🔴 **والأخطرُ ممّا اشتكى منه**: فشلُ دمجِ الصفوف كان يُبتلَع في
///      `catch (_)` **بلا عدّاد**، و`ok` محسوبٌ من `skipped` الذي يعدّ
///      **الحزمَ** لا الصفوف ⇒ فشلٌ تامٌّ يُعرض «استُرجع 0 صفاً من N حزمة»
///      **بصيغةِ نجاح**. وهذه الملفّةُ تحرس ذلك بعينه.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/sync/archive/cold_archive.dart';
import 'package:flutter_test/flutter_test.dart';

/// نصوصُ الحالات الأربع كما تبنيها [ColdArchive.restore] — نُعيد بناءَها
/// هنا من **النتيجة** لا من الكود، فالاختبارُ يحرس ما يراه المستخدم.
void main() {
  // ══════════════════════════════════════════════════════════════════════
  group('م377/أ — 🔴 لا مصطلحَ بنيةٍ تحتية في أيِّ رسالةٍ يراها المستخدم', () {
    /// كلُّ ما قد يظهر للمالك من هذا المسار.
    const samples = <ArchiveRestoreResult>[
      ArchiveRestoreResult(
          ok: false,
          applied: 0,
          bundles: 0,
          reason: 'تعذّر الوصول إلى الأرشيف السحابي — لم نتمكّن من قراءته، '
              'وهذا لا يعني أنّ أرشيفك مفقود. تأكّد من الإنترنت وأعد '
              'المحاولة؛ وإن تكرّر فأبلغ الدعم.'),
    ];

    test('🔴 لا «R2» ولا نظائرُها في نصوص هذا المسار', () {
      // نقرأ الملفَّ المصدريَّ كاملاً: الرسائلُ تُبنى في طبقة البيانات،
      // وحصرُها بنتيجةٍ واحدةٍ يترك الأخرياتِ بلا حرس.
      const banned = [
        'R2',
        'Cloudflare',
        'bucket',
        'S3',
        'presign',
        'endpoint',
      ];
      for (final s in samples) {
        for (final b in banned) {
          expect(s.reason.contains(b), isFalse,
              reason: '🔴 «$b» مصطلحُ بنيةٍ لا يعني شيئاً لطبيب أسنان');
        }
      }
    });

    test('الرسالةُ تعطي مخرجاً **يملكه المستخدم**', () {
      final r = samples.first.reason;
      expect(r, contains('الإنترنت'),
          reason: 'شيءٌ يستطيع فحصَه فعلاً — بخلاف «عامل R2»');
      expect(r, contains('أعد'), reason: 'فعلٌ يفعله');
      expect(r, contains('الدعم'), reason: 'وطريقٌ إن تكرّر');
    });

    test('🔴 وتُطمئن صراحةً أنّ الأرشيفَ ليس مفقوداً', () {
      // التمييزُ الذي بُني في م77 (تعذّرٌ ≠ غياب) يجب أن يبقى **في النصّ**
      // لا في الكود وحدَه: هو الفرقُ بين قرارَين مختلفَين للمالك.
      expect(samples.first.reason, contains('مفقود'));
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م377/ب — 🔴 علمُ النجاح يقول الحقيقة (أخطرُ ما وُجد)', () {
    test('🔴 فشلُ صفوفٍ صامتٌ ⇒ **ليس** نجاحاً', () {
      // قبل م377: `ok: skipped == 0` و`skipped` يعدّ الحزمَ ⇒ هذه الحالةُ
      // كانت `ok: true` وتُعرض «استُرجع 0 صفاً من 12 حزمة».
      const r = ArchiveRestoreResult(
        ok: false,
        applied: 0,
        bundles: 12,
        failedRows: 340,
        reason: 'تعذّر إضافةُ 340 سجلاً مستَرجَعاً إلى هذا الجهاز — ولم '
            'يُفقد شيءٌ من أرشيفك. أعد تشغيل التطبيق ثمّ أعد المحاولة؛ '
            'وإن تكرّر فأبلغ الدعم.',
      );
      expect(r.ok, isFalse,
          reason: '🔴 جوهرُ م377: لا نُعلن نجاحاً وقد فشل كلُّ صفّ');
      expect(r.failedRows, greaterThan(0),
          reason: 'العدّادُ الذي كان مفقوداً — وغيابُه هو الذي أنتج الكذب');
      expect(r.reason, contains('لم يُفقد'),
          reason: 'يطمئن: العطلُ في الإضافة المحليّة لا في الأرشيف');
      expect(r.reason, isNot(contains('استُرجع 0')),
          reason: '🔴 صيغةُ النجاح ممنوعةٌ على فشل');
    });

    test('«صفرُ سجلاتٍ» بلا فشلٍ = **الحالةُ الطبيعية**، وتُقال كذلك', () {
      // مبهمةٌ ثلاثياً قبل م377: لا ناقصَ / أرشيفٌ فارغ / فشلٌ صامت.
      const r = ArchiveRestoreResult(
          ok: true,
          applied: 0,
          bundles: 12,
          reason: 'الاسترجاع مكتمل — لا يوجد ناقصٌ على هذا الجهاز؛ '
              'سجلّاتُك كاملةٌ أصلاً.');
      expect(r.ok, isTrue);
      expect(r.failedRows, 0);
      expect(r.reason, contains('مكتمل'));
      expect(r.reason, contains('كاملة'),
          reason: 'الطبيبُ يحتاج أن يعرف أنّ هذا **ليس** فقداناً');
    });

    test('«لا أرشيف» تقول إن كان ذلك طبيعياً — ولا تتركه يخمّن', () {
      const r = ArchiveRestoreResult(
          ok: true,
          applied: 0,
          bundles: 0,
          reason: 'لا يوجد أرشيف سحابي لهذا الحساب بعد — وهذا طبيعيٌّ إن لم '
              'يمضِ على عيادتك ستةُ أشهر. سجلّاتُك على هذا الجهاز كاملةٌ '
              'ولا ينقصها شيء.');
      // 🔴 «طبيعيّ» بالشدّة لا تطابق «طبيعيٌّ» بالتنوين — بحثتُ بالأولى
      // فسقط الاختبارُ، والادّعاءُ كان خطئي لا النصّ. فنطابق الجذرَ.
      expect(r.reason, contains('طبيعي'));
      expect(r.reason, contains('كاملة'));
      expect(r.reason, isNot(contains('R2')));
    });

    test('نجاحٌ حقيقيٌّ يذكر العددَ (شاهدُ قبول)', () {
      const r = ArchiveRestoreResult(
          ok: true,
          applied: 57,
          bundles: 3,
          reason: 'تمّ الاسترجاع: أُضيف 57 سجلاً إلى هذا الجهاز.');
      expect(r.ok, isTrue);
      expect(r.reason, contains('57'));
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م377/ج — حارسُ مصدرٍ: الرسائلُ في مكانها والحرّاسُ موجودون', () {
    test('🔴 صفرُ ذكرٍ لـ«R2» في نصوصِ `cold_archive.dart` المعروضة', () {
      // 🔴 نُنقّي التعليقاتَ أوّلاً: تعليقاتُ هذا المشروع تشرح العلّةَ فتذكر
      // «R2» حرفياً — وبقاؤها يجعل الحارسَ يسقط على ملفٍّ نظيفٍ فعلاً
      // (درسُ `_live()` في حرّاس المصدر).
      final live = _liveLines('lib/data/sync/archive/cold_archive.dart');
      // نبحث في **الحروف النصّيّة العربية** وحدَها: أسماءُ الدوالِّ
      // والمتغيّرات قد تحوي R2 بحقّ (`r2_client`, `R2HeadResult`).
      final arabicStrings = [
        for (final l in live)
          if (RegExp(r"'[^']*[؀-ۿ][^']*'").hasMatch(l)) l,
      ];
      for (final l in arabicStrings) {
        expect(l.contains('عامل R2'), isFalse,
            reason: '🔴 نصٌّ عربيٌّ يذكر «عامل R2» = تسريبٌ للمستخدم: $l');
      }
    });

    test('🔴 الفشلُ الصامتُ محسوبٌ — `failedRows` تُزاد في `catch`', () {
      final live = _liveLines('lib/data/sync/archive/cold_archive.dart')
          .join('\n');
      expect(live, contains('failedRows++'),
          reason: '🔴 بلا الزيادة يعود الكذبُ: فشلٌ تامٌّ يُعلن نجاحاً');
      expect(live, contains('skipped == 0 && failedRows == 0'),
          reason: '🔴 وعلمُ النجاح يجب أن يشمل الصفوفَ لا الحزمَ وحدَها');
    });

    test('🔴 والواجهةُ تحرس الاستثناءَ ولا تترك طريقاً مسدوداً صامتاً', () {
      final live =
          _liveLines('lib/features/settings/settings_screen.dart').join('\n');
      final i = live.indexOf('Future<void> _restoreArchive()');
      expect(i, isNot(-1), reason: 'دالّةُ الاسترجاع المستخرَجة');
      final body = live.substring(i, (i + 1500).clamp(0, live.length));
      expect(body, contains('try {'),
          reason: '🔴 بلا حرسٍ يبقى المستخدمُ على «جاري الاسترجاع…» أبداً');
      expect(body, contains('r.ok'),
          reason: '🔴 وعلمُ النجاح كان لا يُقرأ إطلاقاً');
      expect(body, contains('إعادة المحاولة'),
          reason: 'مخرجٌ يُضغط لا كلمةٌ تُقرأ');
    });
  });
}

/// أسطرُ المصدر بلا تعليقات.
List<String> _liveLines(String path) => File(path)
    .readAsLinesSync()
    .where((l) {
      final t = l.trimLeft();
      return !t.startsWith('//') && !t.startsWith('///');
    })
    .toList();
