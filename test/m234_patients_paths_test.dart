/// م234 — **المسارات الأربعة التي أبلغ عنها المالك.**
///
///  بلاغُه: تبويبُ السجل يفتح ببطء · بطاقةُ المريض ببطء · **البحثُ في السجل
///  وداخل كلِّ عيادةٍ بطيءٌ جداً** · وفتحُ الملفِّ من الضغط المستمرِّ يأخذ وقتاً.
///
///  ## المقيس على 20 ألف صفٍّ مشفَّرة — قبل/بعد
///
///  | المسار | قبل | بعد | |
///  |---|---|---|---|
///  | تبويبُ السجل — بناءٌ واحد | 407.7 م.ث · 4 استعلامات · 20,000 صف | 43.4 · **صفر** | 9.4× |
///  | **البحثُ في السجل — ٨ أحرف** | **3,056.8 م.ث** · 32 · 160,000 | 277.0 · **صفر** | **11.0×** |
///  | البحثُ داخل عيادة — ٨ أحرف | 2,374.3 م.ث · 24 · 92,000 | 509.6 · **صفر** | 4.7× |
///  | **فتحُ ملفِّ المريض** | **281.0 م.ث** · **42** · 19,698 | 5.8 · 28 · **98** | **48.4×** |
///
///  ## الأسبابُ الثلاثة
///
///   ١) `patients_tab.dart` — `onChanged` يضبط مزوّدَ البحث فيُعاد بناءُ
///      التبويب، والبناءُ يقرأ **أربعةَ جداول**: ٨ أحرفٍ × ٤ = **٣٢ مسحاً**.
///
///   ٢) `patients_tab.dart` — `onChanged: (_) => setState(() {})` داخل
///      العيادة: **العيبُ نفسُه** الذي أُصلح في الديون وإضافةِ السجل.
///
///   ٣) `patient_profile_screen.dart` — **أخبثُها**: صفوفُ الملفِّ الثلاثة
///      **خواصُّ لا حقول**، وكلُّ استعمالٍ يمرّ على `_byIdentity` ←
///      `_identityNow()` ← `[.._recordsRaw, .._prosRaw, .._debtsRaw]`،
///      و`_prosRaw` **مسحٌ كاملٌ**. والاستعمالاتُ **أربعةَ عشر**.
///      و`_linkedDebtOf` مسحٌ كاملٌ للديون **لكلِّ صفٍّ معروض**.
///
///  ## والمنصّتان معاً — درسُ م230 مُطبَّقٌ هذه المرة
///
///  فحصتُ فوراً نظيرَ المكتب فوجدتُه على المرض نفسِه:
///  `records_desktop.dart` — `_buildRows` ثلاثُ قراءاتٍ تُنادى من البناء،
///  وأربعٌ في البناء. فأُصلحت النسختان معاً في ميلستونٍ واحد.
///
///  ## ما بقي صريحاً — ولم أُصلحه بقصد
///
///  البحثُ داخل العيادة ما زال **509.6 م.ث** لثمانيةِ أحرف: `clinicPatients`
///  تبني 1,286 صفَّ عيادةٍ **ثمانيَ مرات** وهي **لا تعتمد على نصِّ البحث**
///  إطلاقاً (الترشيحُ بعدها). وكتبتُ مزوّداً مذكّراً لها ثم **تراجعتُ**: عقدُ
///  إبطالِ مفاتيحِ الأرشفة لم أتحقّق منه، وإدخالُ ذاكرةٍ لا أعرف متى تُبطَل
///  هو بالضبط الخطأُ الذي وقعتُ فيه في م231. فيبقى بنداً مستقلاً بعد التحقّق.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/utils/uid.dart' show genId;
import 'package:dental_clinic_flutter/features/finance/money_tables.dart'
    show moneyTablesProvider;
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart'
    show buildPatientMap, clinicCards, clinicPatients;
import 'package:dental_clinic_flutter/features/patients/patients_tab.dart'
    show patientMapProvider, patientsRevProvider;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'staff_test_session.dart' show staffAdminSession;

String _bodyOf(String src, String head) {
  final i = src.indexOf(head);
  expect(i, greaterThan(0), reason: 'غيرُ موجود: $head');
  final end = src.indexOf('\n  }', i);
  expect(end, greaterThan(i));
  return src.substring(i, end);
}

void main() {
  // ═══ سلوكيّ: نفسُ الصفوف والأرقام من المصدر المذكّر ═══════════════════
  group('م234/١ — تطابقٌ سلوكيٌّ على قاعدةٍ حقيقية', () {
    late Directory tmp;
    late ProviderContainer c;

    setUp(() async {
      tmp = Directory.systemTemp.createTempSync('m234_');
      c = ProviderContainer(
        overrides: [
          staffAdminSession(),
          dbDirProvider.overrideWithValue(tmp.path),
        ],
      );
      final auth = c.read(authServiceProvider);
      await auth.register('doc@clinic.ly', 'secret12');
      await auth.login('doc@clinic.ly', 'secret12', remember: true);
    });

    tearDown(() {
      c.dispose();
      tmp.deleteSync(recursive: true);
    });

    void seed(String name, String phone, num amount, {num paid = 0}) {
      c.read(reposProvider).records.upsertLocal({
        'id': genId(),
        'patient_name': name,
        'name': name,
        'phone': phone,
        'date': '2026-06-05',
        'amount': amount,
        'paid': paid == 0 ? amount : paid,
        'payment': 'كاش',
        'clinic': 'ع1',
      });
    }

    test('خريطةُ المرضى من المذكّر = من القراءةِ المباشرة', () {
      seed('عبدالكريم', '0912345678', 100);
      seed('محمد حسين', '0925555555', 250);
      seed('عبدالله سالم', '0918888888', 400);

      final repos = c.read(reposProvider);
      final direct = buildPatientMap(
        repos.records.getAll(),
        repos.prosthetics.getAll(),
        repos.debts.getAll(),
      );
      final memo = c.read(patientMapProvider);
      expect(
        memo.keys.toList(),
        direct.keys.toList(),
        reason: 'نفسُ المفاتيح وبنفس الترتيب',
      );
      for (final k in direct.keys) {
        expect(memo[k]!.total, direct[k]!.total, reason: 'إجمالي $k');
        expect(memo[k]!.grossTotal, direct[k]!.grossTotal);
        expect(memo[k]!.debtRemaining, direct[k]!.debtRemaining);
        expect(memo[k]!.visitCount, direct[k]!.visitCount);
      }
      expect(direct, isNotEmpty, reason: 'وإلا كانت المقارنةُ بلا معنى');
    });

    test('صفوفُ العيادة: الأرقامُ مطابقةٌ حقلاً بحقل', () {
      seed('عبدالكريم', '0912345678', 100);
      seed('سالم', '0913333333', 300, paid: 100);

      final repos = c.read(reposProvider);
      final pmap = c.read(patientMapProvider);
      final tb = c.read(moneyTablesProvider);
      final direct = clinicPatients(
        'ع1',
        patientMap: pmap,
        records: repos.records.getAll(),
        prosthetics: repos.prosthetics.getAll(),
        debts: repos.debts.getAll(),
        archivedKeys: const <String>{},
      );
      final memo = clinicPatients(
        'ع1',
        patientMap: pmap,
        records: tb.records,
        prosthetics: tb.prosthetics,
        debts: tb.debts,
        archivedKeys: const <String>{},
      );
      expect(memo.length, direct.length);
      expect(direct, isNotEmpty);
      for (var i = 0; i < direct.length; i++) {
        final a = direct[i].agg;
        final b = memo[i].agg;
        expect(b.name, a.name, reason: 'اسمُ الصف $i');
        expect(b.total, a.total, reason: 'إجمالي ${a.name}');
        expect(b.grossTotal, a.grossTotal);
        expect(b.debtRemaining, a.debtRemaining);
        expect(b.labTotal, a.labTotal);
        expect(b.visitCount, a.visitCount);
        expect(memo[i].hasDebt, direct[i].hasDebt);
        expect(memo[i].phones, direct[i].phones);
      }
    });

    test('بطاقاتُ العيادة: نفسُ المجاميع', () {
      seed('عبدالكريم', '0912345678', 100);
      seed('محمد', '0925555555', 250);
      final repos = c.read(reposProvider);
      final tb = c.read(moneyTablesProvider);
      final direct = clinicCards(
        clinics: const ['ع1'],
        month: '2026-06',
        records: repos.records.getAll(),
        prosthetics: repos.prosthetics.getAll(),
        debts: repos.debts.getAll(),
      );
      final memo = clinicCards(
        clinics: const ['ع1'],
        month: '2026-06',
        records: tb.records,
        prosthetics: tb.prosthetics,
        debts: tb.debts,
      );
      expect(memo.length, direct.length);
      expect(direct, isNotEmpty);
      for (var i = 0; i < direct.length; i++) {
        expect(
          '${memo[i]}',
          '${direct[i]}',
          reason: 'بطاقةُ العيادة $i مطابقةٌ حرفياً',
        );
      }
    });

    test('الكتابةُ تُبطل الخريطةَ فوراً — لا رقمَ متأخّر', () {
      seed('أ', '0911111111', 100);
      final before = c.read(patientMapProvider);
      expect(before.length, 1);
      seed('ب', '0922222222', 50);
      c.read(patientsRevProvider.notifier).state++;
      final after = c.read(patientMapProvider);
      expect(identical(before, after), isFalse);
      expect(after.length, 2);
    });
  });

  // ═══ بنيويّ: النسختان معاً، ولا قراءةَ في مسارٍ يُنفَّذ لكلِّ حرف ═══════
  group('م234/٢ — حارسٌ على النسختين', () {
    test('تبويبُ السجل (النسختان) لا يقرأ جدولاً في بنائه', () {
      final src = File(
        'lib/features/patients/patients_tab.dart',
      ).readAsStringSync();
      // الملفُّ فيه بناءانِ: التبويبُ الرئيسيُّ وشاشةُ العيادة — وكلاهما
      // كان يقرأ لكلِّ حرفٍ يُكتب. فنفحص **كلَّ** بناءٍ فيه لا الأولَ فقط.
      var checked = 0;
      var at = 0;
      while (true) {
        final i = src.indexOf('Widget build(BuildContext context)', at);
        if (i < 0) break;
        final body = src.substring(i, src.indexOf('\n  }', i));
        for (final t in [
          'records.getAll()',
          'prosthetics.getAll()',
          'debts.getAll()',
        ]) {
          expect(
            body.contains(t),
            isFalse,
            reason: 'قراءةٌ كاملةٌ في بناءٍ رقم ${checked + 1}: $t',
          );
        }
        checked++;
        at = i + 10;
      }
      expect(
        checked,
        greaterThanOrEqualTo(2),
        reason: 'التبويبُ الرئيسيُّ وشاشةُ العيادة كلاهما مفحوص',
      );
      expect(src.contains('moneyTablesProvider'), isTrue);
    });

    test('**نظيرُ المكتب** فُحص ولم يُنسَ — درسُ م230', () {
      final src = File(
        'lib/features/desktop/screens/records_desktop.dart',
      ).readAsStringSync();
      final rows = _bodyOf(src, 'List<ClinicPatientRow> _buildRows(');
      for (final t in [
        'records.getAll()',
        'prosthetics.getAll()',
        'debts.getAll()',
      ]) {
        expect(
          rows.contains(t),
          isFalse,
          reason: 'بناءُ صفوفِ المكتب يُنادى من البناء: $t',
        );
      }
      // م263 — المصدرُ المذكَّرُ صار **طبقةً أعلى**: `clinicRowsProvider`
      // (عائلةٌ بمفتاح العيادة) هو مَن يقرأ `moneyTablesProvider` ويُذكِّر
      // الصفوفَ نفسَها. فالمحروسُ هنا **أن يكون المصدرُ مذكَّراً**، لا اسمُ
      // مزوّدٍ بعينه — وأيُّهما وُجد كفى، والقراءةُ الخامُّ ممنوعةٌ فوقُ.
      expect(
        rows.contains('moneyTablesProvider') ||
            rows.contains('clinicRowsProvider'),
        isTrue,
        reason: 'صفوفُ المكتب تُبنى من مصدرٍ غيرِ مذكَّر',
      );
      final build = _bodyOf(src, 'Widget build(BuildContext context)');
      for (final t in [
        'records.getAll()',
        'prosthetics.getAll()',
        'debts.getAll()',
      ]) {
        expect(build.contains(t), isFalse, reason: 'بناءُ المكتب: $t');
      }
    });

    test('**خريطةُ المرضى تُقرأ من المستودع بقصد** — حدٌّ ثانٍ معلَن', () {
      // ربطتُها بالمصدر المشترك فأسقطت الحزمةُ اختبارَي م4: الخريطةُ
      // مذكّرةٌ أصلاً بنبضتها، وربطُها بمصدرٍ قد يكون قُيّم قبلها يجعلها ترث
      // تقييمَه الأقدم فيتّسع فارقُ التقادم. ولا مكسبَ في الربط: قراءاتُها
      // تجري عند تغيّر النبضة فقط لا لكلِّ حرف.
      final src = File(
        'lib/features/patients/patients_tab.dart',
      ).readAsStringSync();
      final prov = src.substring(
        src.indexOf('final patientMapProvider'),
        src.indexOf('});', src.indexOf('final patientMapProvider')),
      );
      expect(
        prov.contains('moneyTablesProvider'),
        isFalse,
        reason: 'لا ترث تقييماً أقدمَ من نبضتها',
      );
      expect(
        prov.contains('patientsRevProvider'),
        isTrue,
        reason: 'لكنها مذكّرةٌ بنبضتها — لا تُقرأ لكلِّ حرف',
      );
    });

    test('**ملفُّ المريض**: المسحُ الكاملُ رُفع من مسارَين حارَّين', () {
      final src = File(
        'lib/features/patients/patient_profile_screen.dart',
      ).readAsStringSync();
      // `_prosRaw` كانت تُنفَّذ 14 مرةً لكلِّ بناء، كلٌّ منها مسحٌ كامل.
      final pros = src.substring(
        src.indexOf('List<JMap> get _prosRaw'),
        src.indexOf('];', src.indexOf('List<JMap> get _prosRaw')),
      );
      expect(
        pros.contains('prosthetics.getAll()'),
        isFalse,
        reason: 'مسحٌ كاملٌ × 14 لكلِّ بناء',
      );
      // م470 — ولا المذكَّرُ الكامل: مجموعةٌ أعمُّ مفهرسةٌ بترتيب الجدول.
      expect(pros.contains('moneyTablesProvider'), isFalse);
      expect(pros.contains('prosByLegacyName('), isTrue);
      // و`_linkedDebtOf` **طازجةٌ بقصد** — حدٌّ معلَنٌ لا سهو.
      //
      // جرّبتُ تغذيتَها من المذكّر فأسقطت الحزمةُ اختبارَ م103:
      // `_openTeethSelector` **يكتب** ثم يقرؤها ليكتب على الدَّين المرتبط،
      // فقرأت نسخةً قديمةً فلم تجد الدَّين فلم تظهر رقاقةُ السنّ. فهذا
      // مسارُ كتابةٍ ثم قراءة — ونفسُ حدِّ م231: ما يكتب يقرأ طازجاً.
      final linked = _bodyOf(src, 'JMap? _linkedDebtOf(JMap rec)');
      expect(
        linked.contains('moneyTablesProvider'),
        isFalse,
        reason: 'مسارُ كتابةٍ ثم قراءةٍ لا يُبنى على ذاكرة',
      );
      // والمكسبُ من الطريق الصحيح: مفتاحٌ صريحٌ ⇒ استعلامٌ مفهرسٌ لا مسح.
      expect(
        linked.contains('debts.getById('),
        isTrue,
        reason: 'المفتاحُ الصريحُ يُقرأ بالفهرس لا بمسحٍ كامل',
      );
      // والمسحُ يبقى للمسار القديم وحدَه، **بعد** فرعِ المفتاح.
      final idx = linked.indexOf('debts.getById(');
      // م470 — والمسارُ القديمُ صار مجموعةً أعمَّ مفهرسة (`_debtsLinkedTo`)،
      // ومسحُها الكاملُ ارتدادٌ لمعرّفٍ لا يصلح مفتاحاً وحدَه.
      expect(
        linked.indexOf('_debtsLinkedTo('),
        greaterThan(idx),
        reason: 'المسحُ للمسار القديم (recordId/prostheticId) فقط',
      );
      // م410: عند وصول معرّف الملف تُقرأ التركيبات باستعلامه المفهرس،
      // ولا يُستعمل فرعُ الاسم إلا لتوافق الاستدعاءات القديمة بلا معرّف.
      expect(
        pros.contains('prosthetics.getByExactPatientId(exact)'),
        isTrue,
        reason: 'صفوفُ التركيبة تُقرأ بمعرّف المريض الدقيق',
      );
      expect(
        pros.indexOf('prosthetics.getByExactPatientId(exact)'),
        lessThan(pros.indexOf("row['patient_name']")),
        reason: 'المسار الدقيق يسبق ملاذ التوافق القديم',
      );
    });
  });
}
