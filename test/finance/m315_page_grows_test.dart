/// م315/م316 — 🔴 **الترقيمُ والطيُّ لا يُخفيان شيئاً**.
///
/// ## البلاغُ الذي وُلد منه هذا الملف
///
/// المالكُ على نسخة 2283: «عم يعرض 20 اسم بس» — في عيادةٍ فيها **55**.
/// م310 أثبت أنّ **صفحةً** تُساوي القائمةَ حقلاً بحقل، ولم يُثبت أنّ صفحةً
/// **تكفي** — فشُحن الترقيمُ بلا بابٍ إلى ما بعدها.
///
/// ⇒ **الدرسُ**: تكافؤُ الصفحةِ مع نظيرِها في القائمة **ليس** تكافؤَ الشاشة
/// مع الشاشة. ويلزم شاهدٌ على **الوصول**: هل يبلغ المالكُ آخرَ مريضٍ؟
///
/// وهذا الملفُّ يحرس ثلاثةً:
///
///   ١) **رفعُ الحدِّ يبلغ كلَّ مريض** — وبنفسِ بطاقاتِ المسارِ الكامل.
///   ٢) **العدُّ المعروضُ صادق**: `totalNames` = أسماءُ العيادة كلُّها، فلا
///      تقول الشاشةُ للمالك إنّ عيادتَه أصغرُ ممّا هي.
///   ٣) و**طيُّ سجلِّ التحاليل (م316) لا يمسّ قرشاً**: المجموعُ والعددُ
///      يُحسبان على كلِّ الصفوف لا المرسومةِ منها.
library;

import 'dart:io' as io;

import 'package:dental_clinic_flutter/app/providers.dart' show reposProvider;
import 'package:dental_clinic_flutter/core/utils/js_compat.dart'
    show jsNumOr0;
import 'package:dental_clinic_flutter/features/finance/analyses_registry.dart'
    show analysesRegistryRows, kAnalysesDrawStep;
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart';
import 'package:dental_clinic_flutter/features/patients/patients_tab.dart'
    show clinicPageRowsProvider, kClinicPageSize;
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
      r.phones,
      (r.agg.total * 100).round(),
      (r.agg.grossTotal * 100).round(),
      (r.agg.debtTotal * 100).round(),
      (r.agg.debtRemaining * 100).round(),
      (r.agg.labTotal * 100).round(),
      (r.agg.labPaid * 100).round(),
      r.agg.visitCount,
      r.agg.lastDate,
    ].join('|');

void main() {
  group('م315 — الصفحةُ تنمو حتى تبلغ آخرَ مريض', () {
    late MoneyFixture fx;

    setUpAll(() => fx = buildMoneyFixture(total: 20000));
    tearDownAll(() => fx.dispose());

    ProviderContainer boot() {
      final c = ProviderContainer(
          overrides: [reposProvider.overrideWithValue(fx.repos)]);
      addTearDown(c.dispose);
      return c;
    }

    List<ClinicPatientRow> fullRows(String clinic) {
      final r = fx.repos.records.getAll();
      final q = fx.repos.prosthetics.getAll();
      final d = fx.repos.debts.getAll();
      return clinicPatients(clinic,
          patientMap: buildPatientMap(r, q, d, collectEntries: false),
          records: r.cast<JMap>(),
          prosthetics: q.cast<JMap>(),
          debts: d.cast<JMap>());
    }

    test('٠ — العيّنةُ فيها عيادةٌ أكبرُ من صفحةٍ واحدة', () {
      final c = boot();
      var biggest = 0;
      for (final cl in fx.clinics) {
        final t = c
            .read(clinicPageRowsProvider((clinic: cl, limit: kClinicPageSize)))
            .totalNames;
        if (t > biggest) biggest = t;
      }
      expect(biggest, greaterThan(kClinicPageSize),
          reason: '🔴 كلُّ العياداتِ تسعُ في صفحةٍ ⇒ البلاغُ غيرُ مُختبَرٍ '
              'أصلاً، والحارسُ لا يحرس شيئاً');
      // ignore: avoid_print
      print('م315/٠ — أكبرُ عيادةٍ فيها $biggest اسماً · الصفحةُ '
          '$kClinicPageSize');
    });

    test('١ — 🔴 الحدُّ الأوّلُ **لا يكفي**: مرضى تحتَه لا يُرَون', () {
      final c = boot();
      var anyHidden = false;
      for (final cl in fx.clinics) {
        final p =
            c.read(clinicPageRowsProvider((clinic: cl, limit: kClinicPageSize)));
        if (p.rows.length < fullRows(cl).length) anyHidden = true;
      }
      expect(anyHidden, isTrue,
          reason: '🔴 لو لم يُخفِ الحدُّ الأوّلُ أحداً لكان بلاغُ المالك '
              'مستحيلاً ⇒ العيّنةُ لا تُعيد إنتاج العطل');
    });

    test('٢ — 🔴 ورفعُ الحدِّ يبلغ **كلَّ** بطاقةٍ في القائمة الكاملة', () {
      final c = boot();
      for (final cl in fx.clinics) {
        final full = fullRows(cl);
        // حدٌّ يتجاوز كلَّ الأسماء — وهو ما تبلغه الشاشةُ بالتمرير خطوةً خطوة.
        final page = c.read(clinicPageRowsProvider((clinic: cl, limit: 1 << 30)));
        expect(page.rows.map(_card).toSet(), full.map(_card).toSet(),
            reason: '🔴 عيادةُ «$cl»: الصفحةُ الموسَّعةُ لا تساوي القائمةَ '
                'الكاملةَ ⇒ مريضٌ يبقى محجوباً مهما مرّر المالك');
      }
    });

    test('٣ — والنموُّ **تراكميّ**: ما ظهر لا يختفي عند الخطوة التالية', () {
      final c = boot();
      final cl = fx.clinics.first;
      var prev = <String>{};
      for (var lim = kClinicPageSize; lim <= kClinicPageSize * 4;
          lim += kClinicPageSize) {
        final now =
            c.read(clinicPageRowsProvider((clinic: cl, limit: lim))).rows
                .map(_card)
                .toSet();
        expect(prev.difference(now), isEmpty,
            reason: '🔴 بطاقةٌ ظهرت عند حدٍّ ثم اختفت عند حدٍّ أوسع — '
                'القائمةُ ترتجف تحت إصبع المالك');
        prev = now;
      }
    });

    test('٤ — 🔴 العدُّ المعروضُ صادقٌ: أسماءُ العيادة كلُّها', () {
      final c = boot();
      for (final cl in fx.clinics) {
        final p =
            c.read(clinicPageRowsProvider((clinic: cl, limit: kClinicPageSize)));
        final expected =
            {for (final r in fx.repos.patients.clinicOrderRows(cl)) r.name}
                .length;
        expect(p.totalNames, expected,
            reason: '🔴 عيادةُ «$cl»: العددُ المعروضُ لا يساوي أسماءَها ⇒ '
                'الشاشةُ تكذب على المالك بحجمِ عيادته');
      }
    });
  });

  group('م316 — طيُّ سجلِّ التحاليل: عرضٌ لا ترشيح', () {
    late MoneyFixture fx;

    setUpAll(() => fx = buildMoneyFixture(total: 20000));
    tearDownAll(() => fx.dispose());

    test('٠ — السجلُّ أطولُ من دفعةٍ واحدةٍ (وإلا لا شيءَ يُحرس)', () {
      final rows = analysesRegistryRows(
          fx.repos.records.getAll().cast<Map<String, Object?>>());
      expect(rows.length, greaterThan(kAnalysesDrawStep));
      // ignore: avoid_print
      print('م316/٠ — ${rows.length} بنداً · الدفعةُ $kAnalysesDrawStep');
    });

    test('١ — 🔴 المجموعُ والعددُ على **كلِّ** الصفوف لا المرسومة', () {
      final rows = analysesRegistryRows(
          fx.repos.records.getAll().cast<Map<String, Object?>>());
      num sumAll = 0;
      for (final r in rows) {
        sumAll += jsNumOr0(r['amount']);
      }
      num sumDrawn = 0;
      for (final r in rows.take(kAnalysesDrawStep)) {
        sumDrawn += jsNumOr0(r['amount']);
      }
      // شاهدٌ سالبٌ: لو حُسب المجموعُ على المرسومِ وحدَه **لتغيّر الرقم**.
      expect(sumDrawn, isNot(sumAll),
          reason: '🔴 المرسومُ يساوي الكلَّ ⇒ الشاهدُ لا يصرخ لو أخطأنا');
      // والحارسُ البنيويّ: المجموعُ في الشاشة يُحسب من `rows` كاملةً.
      final live = _live('lib/features/finance/analyses_registry.dart');
      expect(live.contains('for (final r in rows) {'), isTrue,
          reason: '🔴 حلقةُ المجموع لم تعد على `rows` الكاملة');
      expect(live.contains('for (var i = 0; i < drawn; i++)'), isTrue,
          reason: '🔴 حلقةُ الرسم لم تعد مقصورةً على المرسوم');
      expect(live.contains("Text('المجموع (\${rows.length} بند)'"), isTrue,
          reason: '🔴 عددُ البنود صار على المرسوم ⇒ رقمٌ يراه المالكُ نقص');
    });

    test('٢ — والطباعةُ تبقى على السجلِّ كلِّه', () {
      final live = _live('lib/features/finance/analyses_registry.dart');
      expect(live.contains('_print(visible, cur)'), isTrue,
          reason: '🔴 الطباعةُ صارت تطبع المرسومَ وحدَه');
    });
  });
}

/// نصُّ الملفِّ بلا أسطرِ التعليق — فلا يُحسب ذكرٌ في شرح.
String _live(String path) => _fileLines(path)
    .where((l) {
      final t = l.trimLeft();
      return !t.startsWith('//') && !t.startsWith('///');
    })
    .join('\n');

List<String> _fileLines(String path) => io.File(path).readAsLinesSync();
