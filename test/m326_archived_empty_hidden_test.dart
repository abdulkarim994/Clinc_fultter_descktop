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
/// ## م329 — والحسمُ صار استعلامَ وجودٍ
///
/// صيغتي الأولى هنا (`clinicNamesWithRows`) قرأت الجداولَ الستّةَ كاملةً
/// عند كلِّ نبضة — **11.4 ثانية** عند عشر سنوات (مقيسٌ في م328). صارت
/// `clinicHasRows(db, name)`: `LIMIT 1` لكلِّ (اسم، كيان). الدلالةُ نفسُها،
/// والشواهدُ أدناه أُعيدت على الدالّة الجديدة **بالبنية نفسِها** — والشاهدُ
/// السعويُّ في `m329_bounded_hot_paths_test.dart`.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/settings/clinic_admin.dart'
    show clinicHasRows;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

typedef JMap = Map<String, Object?>;

/// أسماءٌ مأخوذةٌ من لقطة المالك حرفياً — فالشاهدُ يحرس حالتَه لا حالةً
/// متخيّلة.
const _ghostA = 'د.ملاذ رجب';
const _ghostB = 'د.عبدالكريم الابراهيم';
const _liveOld = 'عيادةٌ قديمةٌ لها تاريخ';

class _Db {
  _Db() : tmp = Directory.systemTemp.createTempSync('m326_') {
    db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'));
    repos = Repositories(db);
  }
  final Directory tmp;
  late final LocalDb db;
  late final Repositories repos;
  void dispose() {
    db.close();
    tmp.deleteSync(recursive: true);
  }
}

void main() {
  // ══════════════════════════════════════════════════════════════════════════
  //  §أ — الدلالة: الفارغُ لا يُعرض وذو التاريخ يُعرض
  // ══════════════════════════════════════════════════════════════════════════

  group('م326/أ — الفارغُ يختفي وذو التاريخ يبقى', () {
    late _Db fx;
    setUp(() => fx = _Db());
    tearDown(() => fx.dispose());

    test('🔴 قاعدةٌ فارغةٌ ⇒ لا اسمٌ مؤرشفٌ له تاريخ', () {
      expect(
        clinicHasRows(fx.db, _ghostA),
        isFalse,
        reason: '🔴 الأشباحُ بلا صفٍّ واحد ⇒ لا تُعرض',
      );
      expect(clinicHasRows(fx.db, _ghostB), isFalse);
    });

    test('فحصٌ مضادٌّ: صفٌّ واحدٌ يُثبت التاريخ (فالحارسُ يقيس شيئاً)', () {
      fx.repos.xrays.upsertLocal({
        'id': 'x1',
        'name': 'قديم',
        'clinic': _liveOld,
        'date': '2025-01-05',
      });
      expect(
        clinicHasRows(fx.db, _liveOld),
        isTrue,
        reason:
            '🔴 لو أرجعت الدالّةُ false دائماً لمرّ الفحصُ الأوّلُ لسببٍ '
            'خاطئ. وإخفاءُ اسمٍ له صفٌّ فقدُ تاريخٍ لا تنظيف.',
      );
      expect(
        clinicHasRows(fx.db, _ghostA),
        isFalse,
        reason: 'والشبحُ يبقى شبحاً مهما كثُرت صفوفُ غيرِه',
      );
    });

    test('والتشذيبُ محسوب: مسافةٌ خفيةٌ حول الاسم لا تُخفي تاريخاً', () {
      fx.repos.records.upsertLocal({
        'id': 'r1',
        'name': 'أ',
        'clinic': _liveOld,
        'date': '2026-06-01',
        'amount': 100,
      });
      expect(
        clinicHasRows(fx.db, '  $_liveOld  '),
        isTrue,
        reason:
            '🔴 `archivedClinicsOf` تُشذّب أصلاً — فلو قارنّا بلا '
            'تشذيبٍ لاختفى اسمٌ له سجلات.',
      );
      expect(clinicHasRows(fx.db, ''), isFalse, reason: 'الفراغُ ليس اسماً');
    });

    test('والمحذوفُ لا يُحسب تاريخاً (شاهدُ حذفٍ ≠ صفٌّ حيّ)', () {
      fx.repos.records.upsertLocal({
        'id': 'r-del',
        'name': 'أ',
        'clinic': _liveOld,
        'date': '2026-06-01',
        'amount': 100,
      });
      fx.repos.records.delete('r-del');
      expect(
        clinicHasRows(fx.db, _liveOld),
        isFalse,
        reason:
            '🔴 اسمٌ كلُّ صفوفه محذوفةٌ = فارغٌ — وإلا عادت الأشباحُ '
            'من بابِ شواهدِ الحذف.',
      );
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
    test(
      '🔴 صفٌّ واحدٌ في أيِّ كيانٍ يكفي — والستّةُ مفحوصةٌ واحداً واحداً',
      () {
        final cases = <String, void Function(Repositories, String)>{
          'سجلات': (r, c) => r.records.upsertLocal({
            'id': 'r1',
            'name': 'أ',
            'clinic': c,
            'date': '2026-06-01',
          }),
          'تركيبات': (r, c) =>
              r.prosthetics.upsertLocal({'id': 'p1', 'name': 'أ', 'clinic': c}),
          'ديون': (r, c) =>
              r.debts.upsertLocal({'id': 'd1', 'name': 'أ', 'clinic': c}),
          'مواعيد': (r, c) => r.appointments.upsertLocal({
            'id': 'a1',
            'name': 'أ',
            'clinic': c,
            'date': '2026-07-01',
          }),
          'أشعة': (r, c) =>
              r.xrays.upsertLocal({'id': 'x1', 'name': 'أ', 'clinic': c}),
          'دور': (r, c) =>
              r.queue.upsertLocal({'id': 'q1', 'name': 'أ', 'clinic': c}),
        };

        for (final e in cases.entries) {
          // قاعدةٌ نظيفةٌ لكلِّ كيان — وإلا أثبت الأوّلُ الباقين.
          final fx = _Db();
          try {
            expect(
              clinicHasRows(fx.db, _liveOld),
              isFalse,
              reason: 'شرطٌ مسبق: القاعدةُ فارغةٌ قبل «${e.key}»',
            );
            e.value(fx.repos, _liveOld);
            expect(
              clinicHasRows(fx.db, _liveOld),
              isTrue,
              reason:
                  '🔴 صفٌّ في «${e.key}» تاريخٌ حقيقيّ — وإخفاءُ اسمِه '
                  'يُغيّب بياناتِ مريضٍ عن كلِّ شاشة.',
            );
          } finally {
            fx.dispose();
          }
        }
      },
    );

    test(
      'والأشعةُ والتركيباتُ تُحسَمان من JSON — عمودُ clinic_id ليس حقيقة',
      () {
        // 🔴 `prepareForStorage` يكتب في `data` **ما ليس عموداً معروفاً فقط**:
        // فالسجلاتُ (عمودُ `clinic`) لا تحمل العيادةَ في JSON قطّ، والأشعةُ
        // والتركيباتُ (لا عمودَ `clinic` عندهما) تحملها في JSON **وحدَه**.
        // و`clinic_id` لا يملؤه مرادفٌ عند الكتابة العامّة، فقد يكون فارغاً
        // أو قديماً بعد إعادة تسمية — والحسمُ من JSON لا يتأثّر به.
        final fx = _Db();
        try {
          fx.repos.xrays.upsertLocal({
            'id': 'x-json',
            'name': 'أ',
            'clinic': _liveOld,
            'date': '2025-01-05',
          });
          fx.db.execute(
            "UPDATE xrays SET clinic_id = 'اسمٌ قديمٌ لم يُحدَّث' WHERE id = ?",
            ['x-json'],
          );
          expect(
            clinicHasRows(fx.db, _liveOld),
            isTrue,
            reason: '🔴 العيادةُ في JSON هي الحقيقة — عمودٌ قديمٌ لا يُخفيها',
          );
          expect(
            clinicHasRows(fx.db, 'اسمٌ قديمٌ لم يُحدَّث'),
            isFalse,
            reason: '🔴 ولا يُحيي عمودٌ قديمٌ اسماً انتقلت صفوفُه عنه',
          );
        } finally {
          fx.dispose();
        }
      },
    );
  });

  // ════════════════════════════════════════════════════════════════════════
  //  §ج — 🔴 الشاهدُ السالب: مواضعُ العرض لم تعد تقرأ القائمةَ الخام
  // ════════════════════════════════════════════════════════════════════════

  group('م326/ج — مواضعُ العرض تمرّ بالمزوّد المرشَّح', () {
    /// أسطرُ الكودِ الحيِّ فقط — التعليقاتُ العربيةُ تحوي الأسماءَ حرفياً،
    /// وحارسٌ لا يُسقطها يُعطي نتيجةً كاذبة (درسُ `liveCode()`).
    List<String> live(String path) => File(path).readAsLinesSync().where((l) {
      final t = l.trimLeft();
      return !t.startsWith('//') && !t.startsWith('///');
    }).toList();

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
      expect(
        bad,
        isEmpty,
        reason:
            '🔴 القائمةُ الخامُّ تُظهر الأشباحَ الفارغة. استعمل '
            '`archivedClinicsShownProvider`.\n${bad.join("\n")}',
      );
    });

    test('وفحصٌ مضادّ: المزوّدُ المرشَّحُ مستعملٌ فعلاً في الملفّين', () {
      for (final f in displayFiles) {
        expect(
          live(f).join('\n').contains('archivedClinicsShownProvider'),
          isTrue,
          reason:
              '🔴 حارسٌ يمرّ لأنّ الملفَّ لا يعرض المؤرشفةَ إطلاقاً '
              '= حارسُ زينة. إن نُقل العرضُ فحدِّث القائمة.',
        );
      }
    });

    test('والخزينةُ تُترك عمداً — ترشيحُها بالنشاطِ الشهريِّ أضيقُ أصلاً', () {
      final t = live('lib/features/finance/treasury_section.dart').join('\n');
      expect(
        t.contains('archivedClinicsOf'),
        isTrue,
        reason:
            'قرارٌ صريح: الخزينةُ تعرض المؤرشفةَ ذاتَ النشاط في '
            '**الشهر المعروض** — شرطٌ أضيقُ من «لها تاريخٌ ما». '
            'فتغييرُها هنا توسيعٌ لا تضييق. إن تغيّر القرارُ فحدِّث '
            'هذا الشاهدَ عمداً لا سهواً.',
      );
    });
  });
}
