/// م317/ي-8ج — 🔴 **صفحةُ المكتب**: عياداتٌ مدموجةٌ بلا بطاقةٍ تُفوَّت.
///
/// ## لماذا هذا الملف
///
/// سأل المالكُ: «كلُّ التحسينات شملت الهاتف والكمبيوتر صح؟» — فكان الجوابُ
/// **لا**: الترقيمُ وبحثُ الأسماء بقيا على الهاتف. والمكتبُ لم يُخفِ مريضاً
/// قطُّ (فلم يقع عليه عطلُ م315) لكنه لم يَنَل المكسبَ كذلك — وقاعدةُ المالك
/// أنّ كلَّ تغييرٍ يصل الجهازين في الميلستون نفسِه.
///
/// ## والفرقُ البنيويُّ الذي يجب أن يُحرس
///
/// المكتبُ يدمج **نطاقاً من العيادات** («كلُّ العيادات»)، والترقيمُ
/// **بالأسماء** والعرضُ **بالبطاقات**. فالسؤالُ الحقيقيُّ ليس «هل الصفحةُ
/// تساوي القائمة» بل:
///
///   🔴 **هل تحوي الصفحةُ كلَّ بطاقةٍ يستحقُّ ترتيبُها الظهورَ فيها؟**
///
/// والحجّةُ نعم (مكتوبةٌ في `clinicsPageRowsProvider`)، وهذا الملفُّ
/// **يُخضعها للاختبار** بدل أن يكتفي بها: يُحسب أوائلُ البطاقات من المسارِ
/// الكامل ثم يُتحقَّق أنّ الصفحةَ تشملها كلَّها.
library;

import 'package:dental_clinic_flutter/app/providers.dart' show reposProvider;
import 'package:dental_clinic_flutter/features/patients/archive_store.dart'
    show PatientArchiveStore;
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart';
import 'package:dental_clinic_flutter/features/patients/patients_tab.dart'
    show clinicsPageKeyOf, clinicsPageRowsProvider, kClinicPageSize;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'money_db_fixture.dart';

typedef JMap = Map<String, Object?>;

String _card(ClinicPatientRow r) => [
      r.agg.name,
      r.agg.clinic,
      r.agg.identity,
      r.hasDebt,
      r.hasPros,
      r.hasReport,
      // م323 — 🔴 **الحقلُ الذي كان غائباً عن البصمة**: تراجعُ وسمِ
      // الأرشفة على مسار صفحة **المكتب** لم يكن يمسكه حارسٌ واحد.
      r.archived,
      r.phones,
      (r.agg.total * 100).round(),
      (r.agg.grossTotal * 100).round(),
      (r.agg.debtTotal * 100).round(),
      (r.agg.debtRemaining * 100).round(),
      (r.agg.labTotal * 100).round(),
      (r.agg.labPaid * 100).round(),
      r.agg.visitCount,
      r.agg.lastDate,
      r.agg.lastActivity,
    ].join('|');

void main() {
  group('م317 — صفحةُ المكتب على نطاقٍ مدموج', () {
    late MoneyFixture fx;
    late List<ClinicPatientRow> fullMerged;

    setUpAll(() {
      fx = buildMoneyFixture(total: 20000);
      final r = fx.repos.records.getAll();
      final q = fx.repos.prosthetics.getAll();
      final d = fx.repos.debts.getAll();
      final map = buildPatientMap(r, q, d, collectEntries: false);
      // نفسُ دمجِ `records_desktop` حرفياً: عيادةً بعد عيادةٍ بترتيبها.
      // م323 — المرجعُ يمرّر `archivedKeys` الحقيقية (كما المزوّد).
      final archivedKeys =
          PatientArchiveStore(fx.repos.settings).archivedKeys();
      fullMerged = <ClinicPatientRow>[
        for (final c in fx.clinics)
          ...clinicPatients(c,
              patientMap: map,
              records: r.cast<JMap>(),
              prosthetics: q.cast<JMap>(),
              debts: d.cast<JMap>(),
              archivedKeys: archivedKeys),
      ];
    });
    tearDownAll(() => fx.dispose());

    ProviderContainer boot() {
      final c = ProviderContainer(
          overrides: [reposProvider.overrideWithValue(fx.repos)]);
      addTearDown(c.dispose);
      return c;
    }

    ({List<ClinicPatientRow> rows, int totalNames}) page(int limit) =>
        boot().read(clinicsPageRowsProvider(
            (clinicsJoined: clinicsPageKeyOf(fx.clinics), offset: 0, limit: limit)));

    test('٠ — النطاقُ فيه عياداتٌ عدّةٌ وبطاقاتٌ كثيرة', () {
      expect(fx.clinics.length, greaterThan(1),
          reason: '🔴 عيادةٌ واحدةٌ لا تختبر الدمجَ — وهو جوهرُ البند');
      expect(fullMerged.length, greaterThan(100));
      // ignore: avoid_print
      print('م317/٠ — ${fx.clinics.length} عيادةً · ${fullMerged.length} '
          'بطاقةً في المسار الكامل');
    });

    test('١ — 🔴 الصفحةُ تحوي **كلَّ** أوائلِ البطاقات (البرهانُ مُختبَراً)',
        () {
      // أوائلُ البطاقات كما يرتّبها المسارُ الكامل: الأحدثُ نشاطاً، وفكُّ
      // التعادلِ بالاسم — نفسُ مقارِنِ `activityPageNames`.
      final ordered = fullMerged.toList()
        ..sort((a, b) {
          final c = b.agg.lastActivity.compareTo(a.agg.lastActivity);
          return c != 0 ? c : a.agg.name.compareTo(b.agg.name);
        });
      for (final limit in const [kClinicPageSize, kClinicPageSize * 3]) {
        final got = page(limit).rows.map(_card).toSet();
        final topCards = ordered.take(limit).map(_card).toList();
        final missing = topCards.where((c) => !got.contains(c)).toList();
        expect(missing, isEmpty,
            reason: '🔴 عند حدِّ $limit سقطت ${missing.length} بطاقةً من '
                'أوائلِ البطاقات ⇒ مريضٌ نشيطٌ لا يراه المالكُ في صدر '
                'قائمته. أوّلُ الساقطات: ${missing.take(2).join(" ‖ ")}');
      }
    });

    test('٢ — 🔴 وكلُّ بطاقةٍ في الصفحة مطابقةٌ حقلاً بحقلٍ للمسار الكامل',
        () {
      final full = {for (final r in fullMerged) _card(r)};
      for (final r in page(kClinicPageSize).rows) {
        expect(full.contains(_card(r)), isTrue,
            reason: '🔴 بطاقةٌ في صفحة المكتب لا نظيرَ لها في القائمة '
                'الكاملة: «${r.agg.name}|${r.agg.clinic}» ⇒ رقمٌ أو شارةٌ '
                'اختلفت بالجلبِ المقصور، أو انقسمت هويةٌ زوراً');
      }
    });

    test('٣ — ورفعُ الحدِّ يبلغ النطاقَ كلَّه', () {
      final all = page(1 << 30);
      expect(all.rows.map(_card).toSet(), fullMerged.map(_card).toSet(),
          reason: '🔴 الصفحةُ الموسَّعةُ لا تساوي النطاقَ المدموج ⇒ بطاقةٌ '
              'محجوبةٌ مهما مرّر المالك');
      // ignore: avoid_print
      print('م317/٣ — ${all.totalNames} اسماً · ${all.rows.length} بطاقةً · '
          'تطابقٌ تامّ');
    });

    test('٤ — والنموُّ تراكميّ: ما ظهر لا يختفي', () {
      var prev = <String>{};
      for (var lim = kClinicPageSize; lim <= kClinicPageSize * 4;
          lim += kClinicPageSize) {
        final now = page(lim).rows.map(_card).toSet();
        expect(prev.difference(now), isEmpty,
            reason: '🔴 بطاقةٌ ظهرت عند حدٍّ ثم اختفت عند حدٍّ أوسع');
        prev = now;
      }
    });

    test('٥ — عيادةٌ واحدةٌ في النطاق: نفسُ سلوكِ الهاتف', () {
      final c = boot();
      final one = fx.clinics.first;
      final p = c.read(clinicsPageRowsProvider(
          (clinicsJoined: clinicsPageKeyOf([one]), offset: 0, limit: 1 << 30)));
      final expected = fullMerged.where((r) => r.agg.clinic == one);
      expect(p.rows.map(_card).toSet(), expected.map(_card).toSet());
    });

    test('٦ — 🔴 ونطاقٌ فارغٌ لا يُفسَّر «كلُّ العيادات»', () {
      final c = boot();
      final p = c.read(clinicsPageRowsProvider(
          (clinicsJoined: clinicsPageKeyOf(const []), offset: 0, limit: kClinicPageSize)));
      expect(p.rows, isEmpty);
      expect(p.totalNames, 0);
    });
  });
}
