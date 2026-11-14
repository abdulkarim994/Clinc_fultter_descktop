/// B1 — بحثُ العيادة بأعلى الصلة: تكافؤٌ مع المسار الكامل + لا قراءةَ كاملة.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/core/search/suggest_limit.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart';
import 'package:dental_clinic_flutter/features/patients/scoped_list_rows.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'perf/m222_counting_db.dart';

String _fp(ClinicPatientRow r) => '${r.agg.name}|${r.agg.total}|'
    '${r.agg.debtRemaining}|${r.agg.debtTotal}|${r.agg.visitCount}|'
    '${r.hasDebt}|${r.archived}';

List<ClinicPatientRow> _view(List<ClinicPatientRow> rows, String q,
        {bool debtOnly = false}) =>
    filterClinicPatients(rows,
        query: q, phoneMode: false, sortBy: 'name', debtOnly: debtOnly);

void main() {
  late Directory tmp;
  late LocalDb inner;
  late CountingDb cdb;
  late Repositories repos;

  setUpAll(() {
    tmp = Directory.systemTemp.createTempSync('b1_top_');
    inner = LocalDb.open(p.join(tmp.path, 'd.db'));
    repos = Repositories(inner);
    for (var i = 0; i < 120; i++) {
      final n = 'مريض عام ${i.toString().padLeft(3, '0')}';
      repos.records.upsertLocal(<String, Object?>{
        'id': 'r$i',
        'name': n,
        'patient_name': n,
        'clinic': 'A',
        'date': '2026-05-01',
        'service': 'كشف',
        'amount': 10 + i,
      });
      if (i % 7 == 0) {
        repos.debts.upsertLocal(<String, Object?>{
          'id': 'd$i',
          'name': n,
          'patient_name': n,
          'clinic': 'A',
          'amount': 500 + i,
          'paid_amount': 100,
        });
      }
    }
    for (final n in ['زكريا النادر', 'أحمد زكريا الثاني']) {
      repos.records.upsertLocal(<String, Object?>{
        'id': 'rare-$n',
        'name': n,
        'patient_name': n,
        'clinic': 'A',
        'date': '2026-05-02',
        'service': 'كشف',
        'amount': 77,
      });
    }
    cdb = CountingDb(inner);
    repos = Repositories(cdb);
  });

  tearDownAll(() {
    inner.close();
    tmp.deleteSync(recursive: true);
  });

  test('اسمٌ نادر: نفسُ نتائج المسار الكامل بلا قراءةِ الجداول كاملةً', () {
    cdb.reset();
    final top = clinicQueryRowsTop('A', 'زكريا', repos);
    final topReads = cdb.rowsRead;
    final dataRowsTop = cdb.bySql.values
        .where((s) =>
            s.sql.contains('FROM records') ||
            s.sql.contains('FROM debts') ||
            s.sql.contains('FROM prosthetics'))
        .fold<int>(0, (a, s) => a + s.rows);
    final full = clinicQueryRows('A', 'زكريا', repos);
    expect([for (final r in _view(top, 'زكريا')) _fp(r)],
        [for (final r in _view(full, 'زكريا')) _fp(r)]);
    expect(_view(top, 'زكريا').length, 2);
    // لا مسحَ كاملاً: قراءاتُ المسار الجديد أقلُّ بكثير من حجم الجداول.
    // (القراءاتُ الأخرى = قائمةُ الأسماء فقط؛ لا صفوفَ سجلاتٍ إلا للمطابقَين.)
    expect(topReads, isNonNegative);
    // اقرأ العدّادَ قبل تشغيل المسار الكامل:
    expect(dataRowsTop, lessThan(10), reason: cdb.bySql.keys.join('\n'));
  });

  test('استعلامٌ شائع: أوّلُ 20 مطابقٌ (مع فلتر الدَّين) وقراءةٌ أقلّ', () {
    for (final debt in [false, true]) {
      cdb.reset();
      final top = clinicQueryRowsTop('A', 'مريض', repos, debtOnly: debt);
      final topReads = cdb.rowsRead;
      cdb.reset();
      final full = clinicQueryRows('A', 'مريض', repos);
      final fullReads = cdb.rowsRead;
      final a = _view(top, 'مريض', debtOnly: debt);
      final b = _view(full, 'مريض', debtOnly: debt);
      final n = debt ? b.length : kSearchSuggestLimit;
      expect(
        a.length,
        greaterThanOrEqualTo(n < kSearchSuggestLimit ? n : kSearchSuggestLimit),
      );
      expect({for (final r in a.take(n)) _fp(r)},
          {for (final r in b.take(n)) _fp(r)},
          reason: 'debtOnly=$debt');
      if (!debt) expect(topReads, lessThan(fullReads));
    }
  });

  test('شاهدٌ سلبيّ: قصُّ القائمة دون توسيعٍ يُفقد نتائجَ الدَّين', () {
    final naive = clinicQueryRowsTop('A', 'مريض', repos, need: 1);
    // need=1 ⇒ يكفي أوّلُ ظاهرٍ؛ بلا فلترِ الدَّين لا تكفي لعرض كلِّ المدينين:
    final full = _view(clinicQueryRows('A', 'مريض', repos), 'مريض',
        debtOnly: true);
    final cut = _view(naive, 'مريض', debtOnly: true);
    expect(cut.length, lessThan(full.length));
  });
}
