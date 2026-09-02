/// م310/ي-8 — **بصمةُ صفوفِ الصفحة**: كلُّ حقلٍ يراه المالكُ مطابقٌ.
///
/// ## الشرطُ الذي يحرسه هذا الملف
///
/// صفحةُ القائمة تُبنى من **صفوفِ أسمائها وحدَها** لا من الجداول كاملةً.
/// فلو نقص صفٌّ من الجلب لتغيّرت **شارةٌ أو رقمٌ** على بطاقةِ مريضٍ —
/// بلا خطأٍ ولا شاشةٍ فارغةٍ تُنبّه. وهذا الملفُّ يقارن **بطاقةً ببطاقةٍ
/// وحقلاً بحقل** مع المسارِ الكامل.
///
/// والحقولُ المقارَنةُ ليست الشاراتِ وحدَها بل **مجمِّعُ المالِ كلُّه**:
/// الإجماليُّ والمقبوضُ والدَّينُ والمتبقّي وقيمةُ المعمل — لأن البطاقةَ
/// تعرضها والفرزُ يستعملها.
///
/// ## ⚠️ وتصحيحُ ادّعاءٍ كتبتُه أوّلاً
///
/// قلتُ إنّ الجلبَ المقصورَ بالعيادةِ **يقلب** قرارَ انقسامِ الهوية (م90)،
/// وبنيتُ شاهداً سالباً يُثبته — **فلم يسقط**. والسببُ في الكود:
/// `groupPhones` مفتاحُه `clinicScopedKey(اسم، عيادة)` ⇒ **القرارُ لكلِّ
/// عيادةٍ على حدة**.
///
/// والاعتمادُ العابرُ للعيادات حقيقيٌّ لكن في موضعٍ آخر: `IdentityIndex`
/// يحلّ الهاتفَ **بالمشي على الروابط**، وقد يقع الأصلُ في عيادةٍ أخرى.
/// فالجلبُ بلا مرشِّحِ عيادةٍ **احتياطٌ مبرَّرٌ بالبنية** — ولم أستطع بناءَ
/// حالةٍ تُسقطه على هذه العيّنة، **فلا أسمّيه شاهداً**.
library;

import 'package:dental_clinic_flutter/features/finance/money_tables.dart'
    show patientsPageEnabled;
import 'package:dental_clinic_flutter/features/patients/archive_store.dart'
    show PatientArchiveStore;
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart';
import 'package:flutter_test/flutter_test.dart';

import 'money_db_fixture.dart';

typedef JMap = Map<String, Object?>;

/// بصمةُ بطاقةٍ واحدة — كلُّ ما يظهر أو يُفرز به.
Map<String, String> _card(ClinicPatientRow r) => {
      'name': r.agg.name,
      'clinic': r.agg.clinic,
      'hasDebt': '${r.hasDebt}',
      'hasPros': '${r.hasPros}',
      'hasReport': '${r.hasReport}',
      'archived': '${r.archived}',
      'phones': r.phones,
      'total': '${(r.agg.total * 100).round()}',
      'grossTotal': '${(r.agg.grossTotal * 100).round()}',
      'debtTotal': '${(r.agg.debtTotal * 100).round()}',
      'debtRemaining': '${(r.agg.debtRemaining * 100).round()}',
      'labTotal': '${(r.agg.labTotal * 100).round()}',
      'labPaid': '${(r.agg.labPaid * 100).round()}',
      'visitCount': '${r.agg.visitCount}',
      'lastDate': r.agg.lastDate,
      'lastActivity': '${r.agg.lastActivity}',
    };

void main() {
  group('م310 — بطاقاتُ الصفحة = بطاقاتُ القائمة الكاملة', () {
    late MoneyFixture fx;

    setUpAll(() {
      fx = buildMoneyFixture(total: 20000);
      // 🔴 مريضٌ في عيادتين — الحالةُ التي تكسر الجلبَ المقصورَ بالعيادة.
      final c = fx.clinics.take(2).toList();
      if (c.length == 2) {
        seedRawRows(fx.db, 'records', [
          for (final (i, cl) in c.indexed)
            {
              'id': 'm310-two-$i',
              'owner_uid': 'money-fixture-owner',
              'patient_name': 'مريضُ العيادتين',
              'date': '2026-08-1${i + 1}',
              'service': 'حشوة',
              'amount': 100 + i,
              'clinic': cl,
              '_deleted': 0,
              'data': '{"name":"مريضُ العيادتين","clinic":"$cl",'
                  '"payment":"كاش","phone":"09100000$i",'
                  '"_activityAt":${900000000 + i}}',
            },
        ]);
      }
    });
    tearDownAll(() => fx.dispose());

    /// م323 — 🔴 **مفاتيحُ الأرشفة الحقيقية** لا مجموعةٌ فارغةٌ ضمنية.
    ///
    /// كان الطرفان (المرجعُ ومسارُ الصفحة) ينادِيان `clinicPatients` **بلا**
    /// `archivedKeys` ⇒ `archived == false` على كليهما ⇒ الحارسُ يقارن
    /// حقلاً **مُجمَّداً** فيتطابق الطرفان **على الخطأ**. وهي العلّةُ التي
    /// شُحنت فعلاً في 2283/2284 (§3/٤) وسكت عنها هذا الحارسُ بالضبط.
    Set<String> archived() => PatientArchiveStore(fx.repos.settings).archivedKeys();

    /// المسارُ الكامل — ما تعرضه الشاشةُ اليوم.
    List<ClinicPatientRow> fullRows(String clinic) {
      final r = fx.repos.records.getAll();
      final q = fx.repos.prosthetics.getAll();
      final d = fx.repos.debts.getAll();
      final map = buildPatientMap(r, q, d, collectEntries: false);
      return clinicPatients(clinic,
          patientMap: map,
          records: r.cast<JMap>(),
          prosthetics: q.cast<JMap>(),
          debts: d.cast<JMap>(),
          archivedKeys: archived());
    }

    /// مسارُ الصفحة — **نفسُ منطقِ المزوّد حرفاً بحرف**.
    List<ClinicPatientRow> pageRows(String clinic, {List<String>? names}) {
      final page =
          names ?? activityPageNames(fx.repos.patients.clinicOrderRows(clinic));
      if (page.isEmpty) return const [];
      final recs = fx.repos.records.getByBlobNames(page).cast<JMap>();
      final pros = fx.repos.prosthetics.getByBlobNames(page).cast<JMap>();
      final dbts = fx.repos.debts.getByBlobNames(page).cast<JMap>();
      final map = buildPatientMap(recs, pros, dbts, collectEntries: false);
      return clinicPatients(clinic,
          patientMap: map,
          records: recs,
          prosthetics: pros,
          debts: dbts,
          archivedKeys: archived());
    }

    test('٠ — العيّنةُ فيها ما يُقارَن', () {
      var cards = 0;
      for (final c in fx.clinics) {
        cards += fullRows(c).length;
      }
      expect(cards, greaterThan(100), reason: 'بطاقاتٌ قليلةٌ لا تُثبت شيئاً');
      // ignore: avoid_print
      print('م310 — ${fx.clinics.length} عيادةً · $cards بطاقةً في المسار '
          'الكامل');
    });

    test('١ — 🔴 كلُّ بطاقةٍ في الصفحة مطابقةٌ حقلاً بحقل', () {
      var compared = 0;
      for (final c in fx.clinics) {
        final full = {for (final r in fullRows(c)) '${r.agg.name}|${r.agg.clinic}|${r.agg.identity}': r};
        final page = pageRows(c);
        expect(page, isNotEmpty, reason: 'صفحةٌ فارغةٌ في عيادةِ «$c»');
        for (final r in page) {
          final k = '${r.agg.name}|${r.agg.clinic}|${r.agg.identity}';
          final ref = full[k];
          expect(ref, isNotNull,
              reason: '🔴 بطاقةٌ في الصفحة لا نظيرَ لها في القائمة: «$k» '
                  '⇒ مريضٌ ظهر زوراً أو انقسمت هويتُه');
          expect(_card(r), _card(ref!),
              reason: '🔴 اختلف حقلٌ على بطاقةِ «$k» — شارةٌ أو رقمٌ يراه '
                  'المالكُ تغيّر بصمت');
          compared++;
        }
      }
      expect(compared, greaterThan(20));
      // ignore: avoid_print
      print('م310/١ — $compared بطاقةً قُورنت · 16 حقلاً لكلٍّ · تطابقٌ تامّ');
    });

    test('٢ — 🔴 مريضُ العيادتين: نفسُ الانقسامِ ونفسُ الشارات', () {
      var seen = 0;
      for (final c in fx.clinics) {
        final full = fullRows(c).where((r) => r.agg.name == 'مريضُ العيادتين');
        final page = pageRows(c, names: ['مريضُ العيادتين'])
            .where((r) => r.agg.name == 'مريضُ العيادتين');
        expect(page.map(_card).toList(), full.map(_card).toList(),
            reason: '🔴 عيادةُ «$c»: بطاقةُ مريضِ العيادتين اختلفت ⇒ قرارُ '
                'انقسامِ الهوية (م90) انقلب بالجلبِ المقصور');
        seen += full.length;
      }
      expect(seen, greaterThan(0),
          reason: 'لم يُزرع مريضُ العيادتين ⇒ الحالةُ غيرُ مُختبَرة');
    });

    test('٣ — الجلبُ **عابرٌ للعيادات** بنيوياً (وتصحيحُ ادّعاءٍ لي)', () {
      // 🔴 **ادّعيتُ أوّلاً** أنّ الجلبَ المقصورَ بالعيادةِ يقلب قرارَ
      // انقسامِ الهوية (م90)، وكتبتُ شاهداً سالباً يُثبته — **فلم يسقط**.
      // وقراءةُ الكود تُفسّر لماذا: `groupPhones` مفتاحُه
      // `clinicScopedKey(اسم، عيادة)` ⇒ **قرارُ الانقسام لكلِّ عيادةٍ على
      // حدة**، فصفوفُ عيادةٍ أخرى لا تدخله.
      //
      // والاعتمادُ الحقيقيُّ العابرُ للعيادات في موضعٍ آخر: `IdentityIndex`
      // يحلّ هاتفَ الصفِّ **بالمشي على الروابط** (`debtId` · `analysisOf` …)
      // وقد يقع الأصلُ في عيادةٍ أخرى. فالجلبُ العابرُ **احتياطٌ مبرَّرٌ
      // بالبنية**، ولم أستطع بناءَ حالةٍ تُسقطه على هذه العيّنة.
      //
      // ⇒ فلا أدّعي شاهداً لا يصرخ. وهذا الاختبارُ **بنيويٌّ**: يُثبت أنّ
      // الجلبَ يعبر العياداتِ فعلاً، ويبقى نصُّ السبب مكتوباً بلا تهويل.
      const nm = 'مريضُ العيادتين';
      final fetched = fx.repos.records.getByBlobNames([nm]);
      final clinics = {
        for (final r in fetched) '${r['clinic'] ?? ''}',
      }..removeWhere((c) => c.isEmpty);
      expect(clinics.length, greaterThan(1),
          reason: '🔴 الجلبُ لم يعبر العيادات ⇒ حلّالُ الهوية قد يفقد أصلاً '
              'مرتبطاً في عيادةٍ أخرى');
      // ignore: avoid_print
      print('م310/٣ — «$nm» جُلب من ${clinics.length} عيادةً: '
          '${clinics.join(" · ")}');
    });

    group('٤ — المفتاحُ مُشغَّلٌ بإذن المالك', () {
      for (final c in <(String, Object?, bool)>[
        ('غائبٌ ⇒ **مُشغَّل** (إذنُ المالك 2026-09-01)', null, true),
        ('true ⇒ مُشغَّل', true, true),
        ('false ⇒ مطفأ', false, false),
        ("نصُّ 'true' ⇒ مطفأ", 'true', false),
        ('الرقمُ 1 ⇒ مطفأ', 1, false),
      ]) {
        test(c.$1, () {
          expect(
              patientsPageEnabled(
                  c.$2 == null ? const {} : {'patientsPage': c.$2}),
              c.$3);
        });
      }
    });
  });
}
