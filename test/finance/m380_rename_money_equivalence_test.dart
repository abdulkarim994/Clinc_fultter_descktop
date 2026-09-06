/// م380 — 🔴 **شاهدُ تكافؤٍ ماليٍّ لإعادة التسمية الحقيقية.**
///
///  م380 يكتب على صفوفٍ **تحمل مالاً**: يغيّر اسمَ المريض في `records` و
///  `prosthetics` و`debts` (وفي عمود `patient_name` الذي لم يكن يُحدَّث).
///  والقاعدةُ الأولى في هذا المشروع: **لا يتغيّر رقمٌ ماليٌّ بقرش** — وأيُّ
///  تعديلٍ يمسّ المال يلزمه شاهدُ تكافؤٍ على عيّنة م222 (6000 صفّ).
///
///  ## ما يُثبته هذا الشاهد
///
///  إعادةُ التسمية **نقلُ لافتةٍ لا نقلُ مال**: الخزينةُ والأرباحُ والديونُ
///  والإجمالياتُ الشهريةُ والعياديّةُ **تبقى كما هي حرفياً** — لأنّ المبلغَ
///  لم يتحرّك، إنّما تغيّر الاسمُ المكتوبُ عليه.
///
///  🔴 **ولماذا هذا ليس تحصيلَ حاصل**: مسارُ الكتابة يمرّ بـ`upsertLocal`
///  الذي يختم `_dirty` ويشتقّ أعمدةَ الربط ويمرّ بمحفّزات القاعدة. وم380
///  غيّر **مرآةَ `patient_name`** بعينها — والعمودُ مفهرَسٌ وتقرأ منه
///  استعلاماتُ المال (`idx_records_patient`). فكتابةُ 6000 صفٍّ عبر هذا
///  المسار قادرةٌ على إسقاط قيمةٍ أو تكرارِ صفٍّ أو تغييرِ تصنيف. الشاهدُ
///  يقيس ذلك بدل أن يفترض سلامتَه.
library;

import 'package:dental_clinic_flutter/features/patients/patients_logic.dart'
    show editPatientCascade;
import 'package:flutter_test/flutter_test.dart';

import 'money_db_fixture.dart';
import 'money_fingerprint.dart';

Map<String, int> _fp(MoneyFixture d) => moneyFingerprint(
      records: d.records,
      prosthetics: d.prosthetics,
      debts: d.debts,
      months: d.months,
      clinics: d.clinics,
      doctorPct: 50,
    );

void main() {
  group('م380 — إعادةُ التسمية لا تُحرّك قرشاً', () {
    late MoneyFixture fx;

    setUpAll(() => fx = buildMoneyFixture());
    tearDownAll(() => fx.dispose());

    test('🔴 العيّنةُ تحمل مالاً حقيقياً (وإلا فالشاهدُ أمانٌ كاذب)', () {
      final problem = realMoneyProblem(_fp(fx));
      expect(problem, isNull, reason: 'بصمةٌ بلا مالٍ تمرّ دائماً: $problem');
      expect(fx.records.length + fx.prosthetics.length + fx.debts.length,
          greaterThan(1000),
          reason: 'عيّنةٌ صغيرةٌ لا تُمثّل عيادةً حقيقية');
    });

    test('🔴 قبلَ وبعدَ إعادةِ تسميةِ مريضٍ حقيقيّ: **صفرُ فرق**', () {
      final before = _fp(fx);

      // نختار مريضاً **له مالٌ فعليّ** — لا اسماً عشوائياً قد لا يوجد،
      // فالشاهدُ الذي لا يمسّ شيئاً لا يحرس شيئاً.
      final target = fx.records
          .map((r) => '${r['name'] ?? ''}')
          .firstWhere((n) => n.trim().isNotEmpty, orElse: () => '');
      expect(target, isNotEmpty, reason: 'لم أجد مريضاً في العيّنة');
      final clinic = '${fx.records.firstWhere(
            (r) => '${r['name'] ?? ''}' == target,
          )['clinic'] ?? ''}';

      final touched = editPatientCascade(
        fx.repos,
        origName: target,
        newName: '$target — مُعاد التسمية',
        clinic: clinic,
      );
      expect(touched, greaterThan(0),
          reason: '🔴 مسحٌ لم يمسّ صفّاً واحداً لا يختبر شيئاً — وهذا بعينه '
              'ما كان يقع في بلاغ المالك.');

      // نعيد قراءةَ الجداول بعد الكتابة (البصمةُ تُبنى من صفوفٍ حيّة).
      final after = moneyFingerprint(
        records: fx.repos.records.getAll().cast(),
        prosthetics: fx.repos.prosthetics.getAll().cast(),
        debts: fx.repos.debts.getAll().cast(),
        months: fx.months,
        clinics: fx.clinics,
        doctorPct: 50,
      );

      final diff = diffMoney(before, after);
      expect(diff, isEmpty,
          reason: '🔴 **قرشٌ تحرّك بإعادة تسمية**. إعادةُ التسمية نقلُ '
              'لافتةٍ لا نقلُ مال — وأيُّ فرقٍ هنا خطأٌ قاطعٌ لا يُتسامح '
              'معه. الفروق: $diff');
    });

    test('🔴 وبعد التسمية يجد الاستعلامُ الصفوفَ بالاسم الجديد لا القديم', () {
      // الجذرُ الأعمقُ الذي أثبتّه بالتجربة قبل الإصلاح:
      //   حقلُ `name` يتغيّر · وعمودُ `patient_name` يبقى قديماً
      //   ⇒ `getByPatient(الجديد) = 0` و`(القديم) = 1`.
      // فالتسميةُ كانت «نصفَ إعادة»: الخزينةُ ترى الجديدَ والسجلاتُ القديم.
      final repos = fx.repos;
      final src = repos.records.getAll().cast<Map<String, Object?>>();
      final old = src
          .map((r) => '${r['name'] ?? ''}')
          .firstWhere((n) => n.trim().isNotEmpty && !n.contains('مُعاد'),
              orElse: () => '');
      expect(old, isNotEmpty);
      final clinic = '${src.firstWhere(
            (r) => '${r['name'] ?? ''}' == old,
          )['clinic'] ?? ''}';
      final nu = '$old ✦';

      final beforeOld = (repos.records.getByPatient(old) as List).length;
      expect(beforeOld, greaterThan(0), reason: 'الاسمُ القديمُ له صفوف');

      editPatientCascade(repos,
          origName: old, newName: nu, clinic: clinic);

      final afterNew = (repos.records.getByPatient(nu) as List).length;
      final afterOld = (repos.records.getByPatient(old) as List).length;
      expect(afterNew, greaterThan(0),
          reason: '🔴 جوهرُ م380: الاستعلامُ **بالاسم الجديد** يجب أن يجد '
              'الصفوفَ — وهذا ما كان يفشل، فتظهر السجلاتُ فارغةً.');
      expect(afterOld, lessThan(beforeOld),
          reason: '🔴 ولا يبقى الصفُّ منسوباً للاسم القديم أيضاً — وإلا '
              'ظهر المريضُ مرّتين.');
    });
  });
}
