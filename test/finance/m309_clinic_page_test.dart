/// م309/ي-8 — **مصدرُ ترتيبِ صفحةِ العيادة**: نفسُ أسماءِ الشاشة، بلا خريطة.
///
/// ## ما يُثبت هنا
///
/// أنّ `activityPageNames(clinicOrderRows(عيادة))` تُرجع **عينَ** أوّلِ
/// أسماءٍ تعرضها الشاشةُ اليوم — أي أوّلَ صفحةٍ من `clinicPatients` مرتَّبةً
/// بالفرزِ الافتراضيِّ («الأحدثُ نشاطاً») — **بلا بناءِ خريطةِ المرضى**.
///
/// وبلا هذا العقد **يُمنع الترقيم**: صفحةٌ من ترتيبٍ مختلفٍ = قائمةُ مرضى
/// مختلفةٌ بصمت، وهو أسوأُ من البطء (م299).
///
/// ## 🔴 ولماذا المقارنةُ على **الأسماء** لا البطاقات
///
/// م298: صفحةُ عشرين اسماً أنتجت 56 بطاقةً — لأن التجميعَ بـ(اسمٍ\|عيادة)
/// والاسمُ ينقسم بالهوية (م90). فحدُّ الصفحة **بالأسماء**، وإلا انقسم مريضٌ
/// بين صفحتين.
///
/// ## والحالاتُ التي تُفحص عمداً
///
///   • **مجموعةُ دَينٍ بلا سجل**: الدَّينُ يُنشئ مجموعةً ولا يمسّ النشاط ⇒
///     مفتاحُها صفرٌ فتأتي في الآخر. ولو أُسقطت أسماءُ الديون من المصدر
///     **نقص مريضٌ من القائمة** لا تأخّر ترتيبُه فقط.
///   • **صفٌّ بلا `_activityAt`** (بياناتٌ قديمة) ⇒ يسقط إلى تاريخِ الصفِّ
///     بالمللي — وهو ما يجعل الحسابَ في Dart لا في SQL (فرقُ UTC/المحلي).
///   • **تعادلُ المفاتيح** ⇒ فكُّ تعادلٍ حتميٌّ بالاسم في الطرفين.
library;

import 'package:dental_clinic_flutter/features/patients/patients_logic.dart';
import 'package:flutter_test/flutter_test.dart';

import 'money_db_fixture.dart';

typedef JMap = Map<String, Object?>;

void main() {
  group('م309 — صفحةُ العيادة: نفسُ الأسماء بلا خريطة', () {
    late MoneyFixture fx;

    setUpAll(() => fx = buildMoneyFixture(total: 20000));
    tearDownAll(() => fx.dispose());

    /// الحقيقةُ المرجعية: ما تعرضه الشاشةُ فعلاً — الخريطةُ كاملةً ثم
    /// `clinicPatients` ثم الفرزُ الافتراضيّ.
    List<String> screenNames(String clinic, {int limit = 20}) {
      final r = fx.repos.records.getAll();
      final q = fx.repos.prosthetics.getAll();
      final d = fx.repos.debts.getAll();
      final map = buildPatientMap(r, q, d, collectEntries: false);
      final rows = clinicPatients(clinic,
          patientMap: map,
          records: r.cast<JMap>(),
          prosthetics: q.cast<JMap>(),
          debts: d.cast<JMap>());
      final sorted = filterClinicPatients(rows,
          query: '', phoneMode: false, sortBy: 'activity');
      // أسماءٌ مميّزةٌ بترتيبِ الظهور (البطاقاتُ قد تتكرّر باسمٍ واحد).
      final out = <String>[];
      for (final p in sorted) {
        if (!out.contains(p.agg.name)) out.add(p.agg.name);
        if (out.length == limit) break;
      }
      return out;
    }

    List<String> clinicsOf() => (fx.clinics.toList()..sort());

    test('٠ — العيّنةُ صالحةٌ: عياداتٌ فيها صفوفٌ ومجموعاتُ دَين', () {
      expect(clinicsOf(), isNotEmpty);
      var totalRows = 0;
      for (final c in clinicsOf()) {
        totalRows += fx.repos.patients.clinicOrderRows(c).length;
      }
      expect(totalRows, greaterThan(1000),
          reason: 'صفوفٌ قليلةٌ لا تُثبت ترتيباً');
      // ignore: avoid_print
      print('م309 — ${clinicsOf().length} عيادةً · $totalRows صفَّ ترتيب');
    });

    test('١ — 🔴 نفسُ أسماءِ الصفحةِ الأولى، في كلِّ عيادة', () {
      var checked = 0;
      for (final c in clinicsOf()) {
        final truth = screenNames(c);
        if (truth.isEmpty) continue;
        final got = activityPageNames(
            fx.repos.patients.clinicOrderRows(c),
            limit: truth.length);
        expect(got, truth,
            reason: '🔴 عيادةُ «$c»: صفحةُ الترتيبِ النحيفِ تخالف ما تعرضه '
                'الشاشة ⇒ قائمةُ مرضى مختلفةٌ بصمت');
        checked++;
      }
      expect(checked, greaterThan(0), reason: 'لم تُفحص عيادةٌ واحدة');
      // ignore: avoid_print
      print('م309/١ — $checked عيادةً · تطابقُ الصفحةِ الأولى تامّ');
    });

    test('٢ — 🔴 الشاهدُ السالبُ الأول: بإسقاطِ أسماءِ الديون ينقص مريض',
        () {
      // الدَّينُ يُنشئ مجموعةً. فلو بُني المصدرُ من السجلاتِ والتركيباتِ
      // وحدَها (وهو ما فعله مسبارُ م308/ب) لَسقط مريضٌ من القائمة.
      var foundGap = false;
      for (final c in clinicsOf()) {
        final all = fx.repos.patients.clinicOrderRows(c);
        // مجموعةُ الدَّين بلا نشاطٍ ⇒ مفتاحُها صفر. فالاسمُ الذي **لا يظهر
        // إلا** في صفوفِ الديون هو الشاهد.
        final withActivity = <String>{
          for (final r in all)
            if (activityKeyOf(activityAt: r.activityAt, date: r.date) != 0)
              r.name,
        };
        final debtOnly =
            {for (final r in all) r.name}.difference(withActivity);
        if (debtOnly.isEmpty) continue;
        foundGap = true;
        final full = activityPageNames(all, limit: 100000);
        expect(full, containsAll(debtOnly),
            reason: '🔴 عيادةُ «$c»: اسمٌ لا يظهر إلا في الديون غائبٌ عن '
                'الترتيب ⇒ مريضٌ يختفي من القائمة');
      }
      expect(foundGap, isTrue,
          reason: 'لا اسمَ دَينٍ منفرداً في العيّنة ⇒ الشاهدُ لا يفحص شيئاً');
    });

    test('٣ — 🔴 الشاهدُ السالبُ الثاني: مفتاحٌ يُحسب خطأً يقلب الترتيب', () {
      // لو حُسب النشاطُ بتاريخِ الصفِّ وحدَه (بإهمالِ `_activityAt`) لاختلف
      // الترتيب. ولو مرّ هذا أخضرَ لكان الاختبارُ الأولُ لا يحرس المفتاح.
      var differs = false;
      for (final c in clinicsOf()) {
        final all = fx.repos.patients.clinicOrderRows(c);
        if (all.isEmpty) continue;
        final good = activityPageNames(all);
        final broken = activityPageNames([
          for (final r in all) (name: r.name, date: r.date, activityAt: null),
        ]);
        if (good.join('|') != broken.join('|')) differs = true;
      }
      expect(differs, isTrue,
          reason: '🔴 إهمالُ `_activityAt` لم يقلب ترتيباً ⇒ إمّا أنّ الحقلَ '
              'غائبٌ عن العيّنة أو أنّ المفتاحَ لا يُقرأ فعلاً');
    });

    test('٤ — الترتيبُ حتميٌّ: نفسُ الصفحةِ في خمسِ تشغيلات', () {
      final c = clinicsOf().first;
      final rows = fx.repos.patients.clinicOrderRows(c);
      final first = activityPageNames(rows).join('|');
      for (var i = 0; i < 5; i++) {
        expect(activityPageNames(rows).join('|'), first,
            reason: '🔴 ترتيبٌ غيرُ حتميّ ⇒ صفحةٌ تتغيّر بلا سببٍ في '
                'البيانات');
      }
    });

    test('٥ — حدُّ الصفحةِ بالأسماء: لا اسمَ مكرَّرٌ ولا فراغ', () {
      for (final c in clinicsOf()) {
        final got = activityPageNames(fx.repos.patients.clinicOrderRows(c));
        expect(got.toSet().length, got.length,
            reason: 'اسمٌ مكرَّرٌ في الصفحة (عيادة «$c»)');
        expect(got.where((n) => n.trim().isEmpty), isEmpty,
            reason: 'اسمٌ فارغٌ في الصفحة (عيادة «$c»)');
        expect(got.length, lessThanOrEqualTo(20));
      }
    });
  });
}
