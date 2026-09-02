/// م326 — 🔴 **الاسمُ المؤرشفُ الفارغُ لا يُعرض. والحسمُ بالقياس.**
///
/// ## بلاغُ المالك (بلقطتين، 2026-09-02، على بناء 2289)
///
/// «تغييرُ اسم العيادة لَلآنَ بأرشف الاسمَ القديم وأنا ما عاد بيدي خيارُ
/// أرشفةِ عيادة… تغييرُ اسم العيادة بنقل تلقائياً الجديد للاسم الجديد…
/// القديم توثيقٌ تاريخيٌّ فقط.»
///
/// وفي شاشة السجلات **أربعُ بطاقاتٍ شبحية** موسومةٍ «مؤرشفة»، كلُّها
/// ٠ مريض · ٠ زيارة · ٠ د.ل.
///
/// ## لماذا لم يكفِ م324
///
/// م324 يمنع **ولادةَ** أسماءٍ مؤرشفةٍ جديدة (الاكتساحُ صار كاملاً)، وحذف
/// قسمَ «العيادات المؤرشفة» من الإعدادات. لكنّ **المولودَ سابقاً باقٍ**،
/// وحذفُ قسمِ الإعدادات لا يُخفيه: بطاقاتُ السجلات على المنصّتين تقرأ
/// `archivedClinicsOf` **مباشرةً** لا ذلك القسم.
///
/// ## 🔴 ولماذا لا نقلَ تلقائياً للأربعة
///
/// `archivedClinics` قائمةُ أسماءٍ **مسطّحة لا تحفظ من صار مَن**. فلا شيءَ
/// في البيانات يربط «د.ملاذ رجب» بـ«د.ملاذ رجب 2»، والمطابقةُ بالتشابه قد
/// تنقل **رقماً مالياً** بين عيادتين — وهو الخطُّ الأحمر: «لا يتغيّر رقمٌ
/// ماليٌّ بقرش». ⇒ فالقاعدةُ **تقيس ولا تخمّن**.
///
/// ## القاعدةُ التي يحرسها هذا الملف
///
///     يُعرض الاسمُ المؤرشفُ إن حمل صفّاً واحداً على الأقل في **أيٍّ**
///     من الكيانات الستّة — ويختفي إن كان فارغاً.
///
/// وهو **عرضٌ بحت**: لا حذفَ ولا هجرةَ هادمة. الاسمُ باقٍ في `config`،
/// فالتغييرُ قابلٌ للرجوع بسطرٍ واحد ولا يمسّ صفّاً ولا مجموعاً.
///
/// ## الشاهدُ السالبُ الذي كان يسقط قبل الإصلاح
///
/// §ج يفحص أنّ مواضعَ العرض الأربعةَ **لم تعد** تنادي `archivedClinicsOf`
/// مباشرةً. وهذا بالضبط ما كان الكودُ يفعله قبل هذا الملف ⇒ الشاهدُ كان
/// **يسقط حتماً**، وهو ما يجعله شاهداً لا زينة.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/settings/clinic_admin.dart'
    show archivedClinicsWithHistory, clinicNamesWithRows, kArchivedClinicsKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

typedef JMap = Map<String, Object?>;

/// أسماءٌ مأخوذةٌ من لقطة المالك حرفياً — فالشاهدُ يحرس حالتَه لا حالةً
/// متخيّلة.
const _ghostA = 'د.ملاذ رجب';
const _ghostB = 'د.عبدالكريم الابراهيم';
const _ghostC = 'د.عبدالكريم الابراهيم gf';
const _liveOld = 'عيادةٌ قديمةٌ لها تاريخ';

JMap _cfg() => <String, Object?>{
      'clinics': ['د.ملاذ رجب 2', 'الصفوة'],
      kArchivedClinicsKey: [_ghostA, _ghostB, _ghostC, _liveOld],
    };

// ══════════════════════════════════════════════════════════════════════════
//  §أ — المنطقُ الخالص: لا قاعدةَ ولا واجهة
// ══════════════════════════════════════════════════════════════════════════

void main() {
  group('م326/أ — الترشيحُ منطقٌ خالص', () {
    test('🔴 الفارغةُ تختفي وذاتُ التاريخ تبقى', () {
      final shown = archivedClinicsWithHistory(_cfg(), {_liveOld, 'الصفوة'});
      expect(shown, [_liveOld],
          reason: '🔴 الأشباحُ الثلاثةُ بلا صفٍّ واحد ⇒ لا تُعرض. '
              'والرابعُ له تاريخٌ ⇒ يبقى — وإخفاؤه فقدُ تاريخٍ لا تنظيف.');
    });

    test('فحصٌ مضادٌّ: بلا ترشيحٍ تظهر الأربعةُ كلُّها (فالحارسُ يقيس شيئاً)',
        () {
      final shownAll = archivedClinicsWithHistory(
          _cfg(), {_ghostA, _ghostB, _ghostC, _liveOld});
      expect(shownAll.length, 4,
          reason: '🔴 لو أرجعت الدالّةُ فراغاً دائماً لمرّ الفحصُ الأوّلُ '
              'لسببٍ خاطئ. هذا يُثبت أنها تعرض ما له تاريخٌ فعلاً.');
    });

    test('والتشذيبُ محسوب: مسافةٌ خفيةٌ لا تُخفي اسماً له تاريخ', () {
      final cfg = <String, Object?>{
        kArchivedClinicsKey: ['  $_liveOld  '],
      };
      expect(archivedClinicsWithHistory(cfg, {_liveOld}).length, 1,
          reason: '🔴 `archivedClinicsOf` تُشذّب أصلاً — فلو قارنّا بلا '
              'تشذيبٍ على الطرفين لاختفى اسمٌ له سجلات.');
    });
  });

  // ════════════════════════════════════════════════════════════════════════
  //  §ب — الكياناتُ الستّة: قاعدةٌ حقيقية
  // ════════════════════════════════════════════════════════════════════════
  //
  //  🔴 ولماذا ستّةٌ لا ثلاثة: لو عُدَّ المالُ وحدَه (سجلات · تركيبات ·
  //  ديون) لاختفى اسمٌ يحمل **مواعيدَ أو أشعّةً أو صفوفَ دورٍ** حقيقية.
  //  وهي الكياناتُ الستّةُ عينُها التي يكنسها `renameClinicCascade` —
  //  مصدرٌ واحدٌ للحقيقة: ما يُكنس عند التسمية هو ما يُعدّ عند العرض.

  group('م326/ب — كلُّ كيانٍ من الستّة يُثبت تاريخاً وحدَه', () {
    late Directory tmp;
    late LocalDb db;
    late Repositories repos;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('m326_');
      db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'));
      repos = Repositories(db);
    });

    tearDown(() {
      db.close();
      tmp.deleteSync(recursive: true);
    });

    test('🔴 صفٌّ واحدٌ في أيِّ كيانٍ يكفي — والستّةُ مفحوصةٌ واحداً واحداً',
        () {
      final cases = <String, void Function(String)>{
        'سجلات': (c) => repos.records.upsertLocal(
            {'id': 'r1', 'name': 'أ', 'clinic': c, 'date': '2026-06-01'}),
        'تركيبات': (c) => repos.prosthetics
            .upsertLocal({'id': 'p1', 'name': 'أ', 'clinic': c}),
        'ديون': (c) =>
            repos.debts.upsertLocal({'id': 'd1', 'name': 'أ', 'clinic': c}),
        'مواعيد': (c) => repos.appointments.upsertLocal(
            {'id': 'a1', 'name': 'أ', 'clinic': c, 'date': '2026-07-01'}),
        'أشعة': (c) =>
            repos.xrays.upsertLocal({'id': 'x1', 'name': 'أ', 'clinic': c}),
        'دور': (c) =>
            repos.queue.upsertLocal({'id': 'q1', 'name': 'أ', 'clinic': c}),
      };

      // قاعدةٌ نظيفةٌ لكلِّ كيان — وإلا أثبت الأوّلُ الباقين.
      void freshDb() {
        db.close();
        tmp.deleteSync(recursive: true);
        tmp = Directory.systemTemp.createTempSync('m326_');
        db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'));
        repos = Repositories(db);
      }

      for (final e in cases.entries) {
        freshDb();

        expect(clinicNamesWithRows(repos).contains(_liveOld), isFalse,
            reason: 'شرطٌ مسبق: القاعدةُ فارغةٌ قبل «${e.key}»');

        e.value(_liveOld);

        expect(clinicNamesWithRows(repos).contains(_liveOld), isTrue,
            reason: '🔴 صفٌّ في «${e.key}» تاريخٌ حقيقيّ — وإخفاءُ اسمِه '
                'يُغيّب بياناتِ مريضٍ عن كلِّ شاشة.');
      }
    });

    test('والاسمُ الفارغُ يبقى فارغاً مهما كثُرت صفوفُ غيرِه', () {
      repos.records.upsertLocal(
          {'id': 'r9', 'name': 'ب', 'clinic': 'الصفوة', 'date': '2026-06-02'});
      final names = clinicNamesWithRows(repos);
      expect(names.contains('الصفوة'), isTrue);
      expect(names.contains(_ghostA), isFalse,
          reason: '🔴 لو رجّعت الدالّةُ كلَّ الأسماء لظلّت الأشباحُ ظاهرة.');
    });
  });

  // ════════════════════════════════════════════════════════════════════════
  //  §ج — 🔴 الشاهدُ السالب: مواضعُ العرض لم تعد تقرأ القائمةَ الخام
  // ════════════════════════════════════════════════════════════════════════

  group('م326/ج — مواضعُ العرض تمرّ بالمزوّد المرشَّح', () {
    /// أسطرُ الكودِ الحيِّ فقط — التعليقاتُ العربيةُ تحوي الأسماءَ حرفياً،
    /// وحارسٌ لا يُسقطها يُعطي نتيجةً كاذبة (درسُ `liveCode()`).
    List<String> live(String path) => File(path)
        .readAsLinesSync()
        .where((l) {
          final t = l.trimLeft();
          return !t.startsWith('//') && !t.startsWith('///');
        })
        .toList();

    const displayFiles = [
      'lib/features/patients/patients_tab.dart',
      'lib/features/desktop/screens/records_desktop.dart',
    ];

    test('🔴 لا نداءَ مباشرٍ لـ`archivedClinicsOf` في شاشتَي السجلات', () {
      final bad = <String>[];
      for (final f in displayFiles) {
        final L = live(f);
        for (var i = 0; i < L.length; i++) {
          if (L[i].contains('archivedClinicsOf')) {
            bad.add('$f:${i + 1}  ${L[i].trim()}');
          }
        }
      }
      expect(bad, isEmpty,
          reason: '🔴 القائمةُ الخامُّ تُظهر الأشباحَ الفارغة. استعمل '
              '`archivedClinicsShownProvider`.\n${bad.join("\n")}');
    });

    test('وفحصٌ مضادّ: المزوّدُ المرشَّحُ مستعملٌ فعلاً في الملفّين', () {
      for (final f in displayFiles) {
        expect(live(f).join('\n').contains('archivedClinicsShownProvider'),
            isTrue,
            reason: '🔴 حارسٌ يمرّ لأنّ الملفَّ لا يعرض المؤرشفةَ إطلاقاً '
                '= حارسُ زينة. إن نُقل العرضُ فحدِّث القائمة.');
      }
    });

    test('والخزينةُ تُترك عمداً — ترشيحُها بالنشاطِ الشهريِّ أضيقُ أصلاً', () {
      final t = live('lib/features/finance/treasury_section.dart').join('\n');
      expect(t.contains('archivedClinicsOf'), isTrue,
          reason: 'قرارٌ صريح: الخزينةُ تعرض المؤرشفةَ ذاتَ النشاط في '
              '**الشهر المعروض** — شرطٌ أضيقُ من «لها تاريخٌ ما». '
              'فتغييرُها هنا توسيعٌ لا تضييق. إن تغيّر القرارُ فحدِّث '
              'هذا الشاهدَ عمداً لا سهواً.');
    });
  });
}
