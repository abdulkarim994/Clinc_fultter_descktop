/// م216 (Phase 2 من تدقيق م214) — تحسينُ الأداء بلا تغييرِ نتيجة.
///
///  بندان من خطة التدقيق، وكلاهما **تكافؤُ نتائجَ** لا سلوكٌ جديد:
///
///   • **P1-2/أ — البحثُ لا يُعيد قراءةَ ثلاثةِ جداول لكل حرف.**
///     `patientMapProvider` كان يراقب `patientSearchProvider`، فكلُّ ضغطةِ
///     زرٍّ تُبطل الخريطةَ ⇒ ثلاثُ `getAll` كاملة + بناءُ فهرسِ هويةٍ +
///     مرورٌ مزدوج. عيادةٌ بعشرين ألف سجل ⇒ تجميدٌ لكل حرف. حُذف السطر،
///     والتصفيةُ تجري في الودجة على الخريطة الجاهزة.
///
///   • **P1-4 — `date LIKE 'YYYY-MM%'` يُبطل فهرسَ التاريخ.** استُبدل
///     بنطاقٍ `date >= 'YYYY-MM-01' AND date < أولِ الشهر التالي` في كل
///     الاستعلامات الشهرية (السجلات · التركيبات · المصروفات). المقارنةُ
///     النصّية على `YYYY-MM-DD` مطابقةٌ للترتيب الزمني، فالنتائجُ حرفياً
///     نفسُها — وهذه الحزمةُ تُثبت ذلك بالحدود الحرجة (ديسمبر، أولُ يومٍ،
///     آخرُ يومٍ، سنةٌ كبيسة) وتُثبت أن الخطةَ صارت فهرسية.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/core/utils/uid.dart' show genId;
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tmp;
  late LocalDb db;
  late Repositories repos;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('m216_');
    db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'));
    db.setOwnerUid('u1');
    repos = Repositories(db);
  });
  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
  });

  group('م216/١ — حدُّ الشهر: الحسابُ صحيحٌ في الحالات الحرجة', () {
    test('ديسمبر يعبر إلى السنة التالية', () {
      expect(monthUpperBound('2026-12'), '2027-01-01');
    });
    test('شهرٌ عادي', () {
      expect(monthUpperBound('2026-08'), '2026-09-01');
    });
    test('يناير', () => expect(monthUpperBound('2026-01'), '2026-02-01'));
    test('فبراير الكبيسة: الحدُّ أولُ مارس فيدخل 29 شباط', () {
      expect(monthUpperBound('2024-02'), '2024-03-01');
    });
    test('صيغةٌ شاذّة تعيد null ⇒ يسقط المستدعي إلى LIKE القديم', () {
      for (final bad in ['2026', '2026-13', 'شهر', '2026-1', '', '2026/08']) {
        expect(monthUpperBound(bad), isNull, reason: 'مدخل: $bad');
      }
    });
  });

  group('م216/٢ — تكافؤُ النتائج: النطاقُ يعطي ما كان يعطيه LIKE', () {
    /// يزرع صفوفاً على حدود الشهر: آخرُ يومٍ من السابق، أولُ الشهر،
    /// منتصفُه، آخرُه، وأولُ يومٍ من التالي.
    void seedRecords() {
      for (final d in [
        '2026-07-31',
        '2026-08-01',
        '2026-08-15',
        '2026-08-31',
        '2026-09-01',
      ]) {
        repos.records.upsertLocal({
          'id': genId(),
          'patient_name': 'مريض $d',
          'date': d,
          'amount': 100,
          'clinic': 'ع1',
        });
      }
    }

    test('السجلات: الشهرُ يشمل حدَّيه ولا يتعدّاهما', () {
      seedRecords();
      final aug = repos.records.getByMonth('2026-08');
      final days = aug.map((r) => '${r['date']}').toSet();
      expect(days, {'2026-08-01', '2026-08-15', '2026-08-31'});
      expect(days.contains('2026-07-31'), isFalse,
          reason: 'آخرُ يومٍ من الشهر السابق خارج النطاق');
      expect(days.contains('2026-09-01'), isFalse,
          reason: 'أولُ يومٍ من التالي خارج النطاق (الحدُّ حصري)');
    });

    test('ديسمبر: النطاقُ يعبر السنةَ صحيحاً', () {
      for (final d in ['2026-11-30', '2026-12-01', '2026-12-31', '2027-01-01']) {
        repos.records.upsertLocal({
          'id': genId(),
          'patient_name': 'م',
          'date': d,
          'amount': 50,
        });
      }
      final dec = repos.records.getByMonth('2026-12');
      expect(dec.map((r) => '${r['date']}').toSet(),
          {'2026-12-01', '2026-12-31'});
    });

    test('المجاميعُ المالية الشهرية مطابقة (أثقلُ استعلام)', () {
      seedRecords();
      final t = repos.records.getMonthlyTotals('2026-08');
      expect(t, isNotNull);
      // ثلاثةُ صفوفٍ داخل الشهر × 100 = 300، والحدودُ خارجه.
      expect(t!.total, 300);
    });

    test('التركيبات: الشهرُ بحدَّيه', () {
      for (final d in ['2026-07-31', '2026-08-01', '2026-08-31', '2026-09-01']) {
        repos.prosthetics.upsertLocal({
          'id': genId(),
          'patient_name': 'م',
          'date': d,
          'amount': 200,
        });
      }
      expect(repos.prosthetics.getByMonth('2026-08').length, 2);
    });

    test('المصروفات: القائمةُ والمجاميعُ والسحوبات', () {
      final emp = genId();
      for (final d in ['2026-07-31', '2026-08-05', '2026-08-28', '2026-09-01']) {
        repos.expenses.upsertLocal({
          'id': genId(),
          'category': 'salary_withdrawal',
          'employee_id': emp,
          'title': 'سحب',
          'amount': 50,
          'date': d,
        });
      }
      expect(repos.expenses.getByMonth('2026-08').length, 2);
      expect(repos.expenses.categoryTotal('2026-08', 'salary_withdrawal'), 100);
      expect(repos.expenses.salaryWithdrawn('2026-08', emp), 100);
      expect(repos.expenses.salaryWithdrawals('2026-08', emp).length, 2);
      expect(repos.expenses.monthExpenseTotals('2026-08').total, 100);
      // ومرشّحُ الفئة يبقى عاملاً مع النطاق.
      expect(repos.expenses.getByMonth('2026-08', category: 'cleaning'),
          isEmpty);
    });
  });

  group('م216/٣ — الخطةُ صارت فهرسيةً فعلاً (لا مسحَ جدول)', () {
    test('EXPLAIN QUERY PLAN يستعمل فهرسَ التاريخ للنطاق لا لـLIKE', () {
      for (var i = 1; i <= 40; i++) {
        repos.records.upsertLocal({
          'id': genId(),
          'patient_name': 'م$i',
          'date': '2026-08-${i.toString().padLeft(2, '0')}',
          'amount': 10,
        });
      }
      String planOf(String sql, List<Object?> ps) => db
          .query('EXPLAIN QUERY PLAN $sql', ps)
          .map((r) => '${r['detail']}')
          .join(' | ');

      final rangePlan = planOf(
          "SELECT * FROM records WHERE _deleted = 0 "
          "AND date >= ? AND date < ? ORDER BY date DESC",
          ['2026-08-01', '2026-09-01']);
      final likePlan = planOf(
          "SELECT * FROM records WHERE _deleted = 0 "
          "AND date LIKE ? ORDER BY date DESC",
          ['2026-08%']);

      expect(
          rangePlan.toUpperCase(),
          anyOf(contains('IDX_RECORDS_DATE'),
              contains('IDX_RECORDS_LIVE_DATE_COVER')),
          reason: 'النطاقُ يستعمل الفهرس — هذا هو مكسبُ م216');
      expect(likePlan.toUpperCase(), contains('SCAN'),
          reason: 'ونظيرٌ يُثبت أن LIKE كان يمسح الجدول');
    });
  });

  group('م216/٤ — البحثُ لا يُبطل خريطةَ المرضى', () {
    test('patientMapProvider لم يعد يراقب حقلَ البحث', () {
      final src =
          File('lib/features/patients/patients_tab.dart').readAsStringSync();
      final start = src.indexOf('final patientMapProvider');
      expect(start, greaterThan(0));
      final body = src.substring(start, src.indexOf('});', start));
      expect(body.contains('ref.watch(patientSearchProvider)'), isFalse,
          reason: 'الجذر: كلُّ حرفٍ كان يُعيد قراءةَ ثلاثةِ جداولٍ كاملة');
      expect(body.contains('ref.watch(patientsRevProvider)'), isTrue,
          reason: 'النبضةُ الصحيحة باقيةٌ — لا تُفقد كتاباتٌ خارجية');
      // والحقلُ ما زال مستعملاً في التصفية (لم نكسر البحث).
      expect(src.contains('patientSearchProvider'), isTrue);
    });
  });
}
