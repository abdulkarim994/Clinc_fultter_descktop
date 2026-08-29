/// اختبارات م271 (خارطةُ الطريق د-10/ب) — خريطةُ المرضى تتوقف عن نسخِ
/// كلِّ صفٍّ في القاعدة.
///
/// ## الجذرُ المقيس
///
/// `buildPatientMap` كان يُنفّذ لكلِّ صفٍّ:
/// `agg.entries.add({...r, '_s': …, 'amount': …})` — أي **نسخُ خريطةِ
/// الصفِّ كاملةً**. مئةُ ألفِ نسخةِ خريطةٍ لمئةِ ألفِ صف، لتُقرأ منها
/// **ثلاثةُ أشياء فقط** في قائمة المرضى: عيادةُ أوّلِ صف · هل فيه تركيبة ·
/// هل فيه تقرير. (وفي البحث بالهاتف: الهواتف.)
///
/// فصارت تلك الأربعةُ **مجمِّعاتٍ تُحسب أثناء البناء**، و`entries` تُنسخ
/// فقط لمن يطلبها (`collectEntries`) — وهو ملفُّ المريض والطباعة، وكلاهما
/// يبني خريطتَه من **صفوفِ مريضٍ واحدٍ مرشَّحةٍ سلفاً** لا من الجدول كلِّه.
///
/// ## 🔴 والخطرُ أن تُخطئ المجمِّعاتُ فتتغيّر شارةٌ أو نتيجةُ بحث
///
/// فهذا الملفُّ **لا يثق بالتكافؤ بل يقيسه**: يبني الخريطةَ بالمسارين على
/// بياناتٍ واحدةٍ ويقارن **حقلاً بحقل** لكلِّ مريض، ثم يقارن **نتائجَ
/// البحث** و**صفوفَ القائمة** كاملةً. وأيُّ فرقٍ يُسقط الاختبار.
///
/// والتمييزُ الدقيقُ المحروس: `firstClinic` **قابلٌ للعدم** (`null`) لا
/// نصٌّ فارغ — لأن «لا صفوفَ بعد» تختلف عن «أوّلُ صفٍّ بلا عيادة»، وهو
/// فرقٌ كان `entries.isEmpty` يحمله.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/features/finance/money_tables.dart'
    show moneyTablesProvider;
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

typedef JMap = Map<String, Object?>;

String liveCode(String path) => File(path)
    .readAsLinesSync()
    .where((l) {
      final t = l.trimLeft();
      return !t.startsWith('//') && !t.startsWith('///');
    })
    .join('\n');

void main() {
  late Directory tmp;
  late ProviderContainer c;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('m271_');
    c = ProviderContainer(
        overrides: [dbDirProvider.overrideWithValue(tmp.path)]);
    final repos = c.read(reposProvider);

    final recs = <JMap>[];
    for (var i = 0; i < 260; i++) {
      recs.add({
        'id': 'r$i',
        'name': 'مريض ${i % 26}',
        'patient_name': 'مريض ${i % 26}',
        // عيادتان + صفوفٌ بلا عيادةٍ إطلاقاً (تمييزُ `null` عن '').
        'clinic': i % 13 == 0 ? '' : (i.isEven ? 'ع1' : 'ع2'),
        // هاتفان أحياناً، وصفوفٌ بلا هاتف (انقسامُ الهوية م90).
        if (i % 5 != 0) 'phone': '09${100000000 + (i % 26)}',
        if (i % 7 == 0) 'phone2': '092${1000000 + (i % 26)}',
        'service': 'حشو',
        'amount': 100 + (i % 300),
        'payment': i.isEven ? 'كاش' : 'تحويل',
        if (i % 11 == 0) 'isDebt': 1,
        if (i % 9 == 0) 'isAnalysis': 1,
        // تقاريرُ بأشكالها الثلاثة التي يفحصها `_entryHasReport`.
        if (i % 6 == 0) 'report': ['بندٌ'],
        if (i % 6 == 1) 'report': {'entries': ['بندٌ']},
        if (i % 6 == 2) 'report': {'entries': <Object?>[]},
        'date': '2026-0${(i % 9) + 1}-1${i % 9}',
      });
    }
    repos.records.bulkUpsert(recs);

    repos.prosthetics.bulkUpsert([
      for (var i = 0; i < 18; i++)
        {
          'id': 'p$i',
          'name': 'مريض ${i % 26}',
          'patient_name': 'مريض ${i % 26}',
          'clinic': i.isEven ? 'ع1' : 'ع2',
          'phone': '09${100000000 + (i % 26)}',
          'total': 400 + i,
          'labValue': 100,
          'labPaid': 40,
          'date': '2026-04-0${(i % 9) + 1}',
        },
    ]);

    repos.debts.bulkUpsert([
      for (var i = 0; i < 22; i++)
        {
          'id': 'd$i',
          'name': 'مريض ${i % 26}',
          'patient_name': 'مريض ${i % 26}',
          'clinic': i.isEven ? 'ع1' : 'ع2',
          if (i % 4 != 0) 'phone': '09${100000000 + (i % 26)}',
          if (i.isEven) 'recordId': 'r${i * 11}',
          if (i % 3 == 0) 'type': 'prosthetic',
          'totalAmount': 500 + i,
          'paidAmount': 200 + i,
          'remaining': 300,
          'labValue': 90,
          'labPaid': 30,
          'status': 'active',
          'date': '2026-05-0${(i % 9) + 1}',
        },
    ]);
  });

  tearDown(() {
    c.dispose();
    tmp.deleteSync(recursive: true);
  });

  ({Map<String, PatientAgg> fat, Map<String, PatientAgg> lean}) both() {
    final tb = c.read(moneyTablesProvider);
    return (
      fat: buildPatientMap(tb.records, tb.prosthetics, tb.debts),
      lean: buildPatientMap(tb.records, tb.prosthetics, tb.debts,
          collectEntries: false),
    );
  }

  group('م271/أ — 🔴 تكافؤٌ حقلاً بحقلٍ بين المسارين', () {
    test('كلُّ رقمٍ وكلُّ خلاصةٍ لكلِّ مريض', () {
      final m = both();
      expect(m.fat.keys.toSet(), m.lean.keys.toSet(),
          reason: 'اختلف عددُ المرضى أو مفاتيحُهم');
      expect(m.fat.length, greaterThan(20),
          reason: 'العيّنةُ صغيرةٌ فلا تقيس شيئاً');

      var withPros = 0, withReport = 0, withDebt = 0;
      for (final k in m.fat.keys) {
        final a = m.fat[k]!;
        final b = m.lean[k]!;
        expect(b.total, a.total, reason: 'الإجمالي — $k');
        expect(b.grossTotal, a.grossTotal, reason: 'الإجمالي الخام — $k');
        expect(b.visitCount, a.visitCount, reason: 'الزيارات — $k');
        expect(b.debtTotal, a.debtTotal, reason: 'الدَّين — $k');
        expect(b.debtRemaining, a.debtRemaining, reason: 'المتبقّي — $k');
        expect(b.labTotal, a.labTotal, reason: 'المعمل — $k');
        expect(b.labPaid, a.labPaid, reason: 'مدفوعُ المعمل — $k');
        expect(b.lastDate, a.lastDate, reason: 'آخرُ تاريخ — $k');
        expect(b.lastActivity, a.lastActivity, reason: 'آخرُ نشاط — $k');
        expect(b.services, a.services, reason: 'الخدمات — $k');
        expect(b.phone, a.phone, reason: 'الهاتف — $k');
        expect(b.identity, a.identity, reason: 'الهوية — $k');

        // والخلاصاتُ مقابلَ ما كانت تُحسب من الصفوف المنسوخة.
        final fatPros =
            a.entries.any((e) => e['_s'] == 'p' || e['_t'] == 'p');
        final fatReport = a.entries.any((e) {
          final rep = e['report'];
          if (rep is List) return rep.isNotEmpty;
          if (rep is Map) {
            final en = rep['entries'];
            return en is List && en.isNotEmpty;
          }
          return false;
        });
        final fatClinic =
            a.entries.isNotEmpty ? '${a.entries.first['clinic'] ?? ''}' : null;
        final fatPhones = <String>{
          for (final e in a.entries)
            if (e['phone'] != null && '${e['phone']}'.isNotEmpty)
              '${e['phone']}',
          for (final e in a.entries)
            if (e['phone2'] != null && '${e['phone2']}'.isNotEmpty)
              '${e['phone2']}',
        };

        expect(b.anyPros, fatPros, reason: 'شارةُ التركيبة — $k');
        expect(b.anyReport, fatReport, reason: 'شارةُ التقرير — $k');
        expect(b.firstClinic, fatClinic, reason: 'عيادةُ أوّلِ صف — $k');
        expect(b.allPhones, fatPhones, reason: 'الهواتف — $k');

        if (fatPros) withPros++;
        if (fatReport) withReport++;
        if (a.debtRemaining > 0) withDebt++;
      }
      // إثباتٌ على حالاتٍ حقيقيةٍ لا على أصفارٍ متساوية.
      expect(withPros, greaterThan(3), reason: 'لا تركيباتٍ في العيّنة');
      expect(withReport, greaterThan(3), reason: 'لا تقاريرَ في العيّنة');
      expect(withDebt, greaterThan(3), reason: 'لا ديونٍ في العيّنة');
    });

    test('🔴 و`firstClinic` يميّز «لا صفوف» عن «صفٌّ بلا عيادة»', () {
      final m = both();
      final empties =
          m.lean.values.where((p) => p.firstClinic == '').length;
      expect(empties, greaterThan(0),
          reason: 'العيّنةُ لا تحوي صفاً بلا عيادة — التمييزُ غيرُ مُختبَر');
      // ولا أحدَ منها `null`: كلُّ مريضٍ في الخريطة له صفٌّ واحدٌ على الأقل
      // من حلقة السجلات/التركيبات، إلا مَن جاء من الديون وحدَها.
      final debtOnly =
          m.lean.values.where((p) => p.firstClinic == null).length;
      expect(debtOnly, m.fat.values.where((p) => p.entries.isEmpty).length,
          reason: 'عددُ المرضى الذين لا صفوفَ لهم اختلف بين المسارين');
    });
  });

  group('م271/ب — صفوفُ القائمة ونتائجُ البحث متطابقة', () {
    test('🔴 كلُّ صفِّ عيادةٍ متطابقٌ في كلِّ حقلٍ يظهر للمستخدم', () {
      final tb = c.read(moneyTablesProvider);
      final m = both();
      for (final clinic in ['ع1', 'ع2']) {
        List<ClinicPatientRow> rowsOf(Map<String, PatientAgg> pm) =>
            clinicPatients(clinic,
                patientMap: pm,
                records: tb.records,
                prosthetics: tb.prosthetics,
                debts: tb.debts,
                archivedKeys: const <String>{});
        final a = rowsOf(m.fat);
        final b = rowsOf(m.lean);
        expect(b.length, a.length, reason: 'عددُ صفوف $clinic');
        expect(a.isNotEmpty, isTrue);
        for (var i = 0; i < a.length; i++) {
          expect(b[i].agg.name, a[i].agg.name, reason: '$clinic/$i');
          expect(b[i].hasDebt, a[i].hasDebt, reason: '$clinic/$i دين');
          expect(b[i].hasPros, a[i].hasPros, reason: '$clinic/$i تركيبة');
          expect(b[i].hasReport, a[i].hasReport, reason: '$clinic/$i تقرير');
          expect(b[i].phones, a[i].phones, reason: '$clinic/$i هواتف');
          expect(b[i].agg.total, a[i].agg.total, reason: '$clinic/$i إجمالي');
        }
      }
    });

    test('🔴 والبحثُ بالهاتف وبالاسم يعطي النتائجَ نفسَها بالترتيب نفسِه',
        () {
      final m = both();
      // هواتفُ الزرع بالشكل '09' + (100000000 + k) ⇒ '09100000003'.
      for (final q in ['09100000003', '0910000000', 'مريض 3', 'مريض']) {
        for (final phoneMode in [true, false]) {
          List<String> namesOf(Map<String, PatientAgg> pm) => [
                for (final r in landingSearchResults(q,
                    patientMap: pm, phoneMode: phoneMode))
                  '${r.agg.name}|${r.clinic}',
              ];
          expect(namesOf(m.lean), namesOf(m.fat),
              reason: 'اختلفت نتائجُ «$q» (هاتف=$phoneMode)');
        }
      }
      // ولا يكون الاختبارُ على قوائمَ فارغةٍ في الحالتين.
      expect(
          landingSearchResults('مريض',
                  patientMap: m.lean, phoneMode: false)
              .isNotEmpty,
          isTrue);
      expect(
          landingSearchResults('09100000003',
                  patientMap: m.lean, phoneMode: true)
              .isNotEmpty,
          isTrue,
          reason: 'البحثُ بالهاتف لم يجد شيئاً — الاختبارُ لا يمسّ المسار');
    });
  });

  group('م271/ج — المسارُ النحيفُ لا ينسخ فعلاً', () {
    test('🔴 `entries` فارغةٌ في النحيف وممتلئةٌ في السمين', () {
      final m = both();
      expect(m.lean.values.every((p) => p.entries.isEmpty), isTrue,
          reason: 'ما زال ينسخ الصفوفَ — لا توفيرَ إطلاقاً');
      expect(m.fat.values.any((p) => p.entries.isNotEmpty), isTrue,
          reason: 'المسارُ الافتراضيُّ فقد صفوفَه — كسرٌ لملفِّ المريض');
    });

    test('وملفُّ المريض ما زال يحصل على صفوفه (المسارُ الافتراضيّ)', () {
      final tb = c.read(moneyTablesProvider);
      // صفوفُ «مريض 3» كلُّها في ع2 (فهارسُها فرديّة) — لا ع1.
      final agg = patientForClinic('مريض 3', 'ع2',
          identity: '',
          records: tb.records,
          prosthetics: tb.prosthetics,
          debts: tb.debts);
      expect(agg, isNotNull);
      expect(agg!.entries, isNotEmpty,
          reason: 'ملفُّ المريض يعرض الزياراتِ من `entries` — إفراغُها '
              'يُفرغ الملفَّ على المستخدم');
    });
  });

  group('م271/د — حارسٌ بنيويّ', () {
    const f = 'lib/features/patients/patients_logic.dart';

    test('🔴 قائمةُ المرضى لا تقرأ `entries` إطلاقاً', () {
      final live = liveCode(f);
      expect(live.contains('p.entries'), isFalse,
          reason: 'عاد مسارُ القائمة يعتمد على الصفوف المنسوخة');
      expect(live.contains('hasPros: p.anyPros'), isTrue);
      expect(live.contains('hasReport: p.anyReport'), isTrue);
    });

    test('والنسخُ مشروطٌ بطلبٍ صريح', () {
      final live = liveCode(f);
      expect(live.contains('if (collectEntries) {'), isTrue);
    });
  });
}
