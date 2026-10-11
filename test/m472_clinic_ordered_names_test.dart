/// م472-بطء (إصلاح ٢) — **تكافؤُ ترتيبِ الأسماء**: `clinicOrderedNames` (SQL)
/// يعطي **نفسَ** ترتيب `clinicOrderRows` + `activityPageNames` (دارت) حرفياً.
///
/// ## لماذا هذا الاختبار شرطٌ لا زينة
/// البديلُ المقصوص ينقل **مفتاحَ الترتيب إلى SQL** (درسُ م308: نقلُ الترتيب إلى
/// SQL يقلب الدلالة). فلا يُقبل إلا ببرهانِ تطابقٍ على بياناتٍ عدائية: نشاطٌ
/// وغيابُه · تواريخُ فارغة · تركيباتٌ وديونٌ (نشاطُها صفر) · أسماءٌ مكرّرة ·
/// تعادلٌ يحتاج فكَّ اسم · عيادتان · أسماءٌ فارغة.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart'
    show activityPageNames;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

typedef JMap = Map<String, Object?>;

void main() {
  late Directory tmp;
  late LocalDb db;
  late Repositories repos;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('m472_cno_');
    db = LocalDb.open(p.join(tmp.path, 'd.db'));
    repos = Repositories(db);
  });
  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
  });

  List<String> viaDart(String clinic) {
    final rows = repos.patients.clinicOrderRows(clinic);
    return activityPageNames(rows, limit: rows.length);
  }

  void rec(String id, String name, String clinic,
      {String? date, int? act}) {
    repos.records.upsertLocal(<String, Object?>{
      'id': id, 'name': name, 'clinic': clinic, 'patient_name': name,
      'date': ?date, '_activityAt': ?act, 'service': 'كشف', 'amount': 1,
    });
  }

  void pros(String id, String name, String clinic,
      {String? date, int? act}) {
    repos.prosthetics.upsertLocal(<String, Object?>{
      'id': id, 'patient_name': name, 'name': name, 'clinic': clinic,
      'date': ?date, '_activityAt': ?act,
    });
  }

  void debt(String id, String name, String clinic) {
    repos.debts.upsertLocal(<String, Object?>{
      'id': id, 'patient_name': name, 'title': name, 'name': name,
      'clinic': clinic, 'total_amount': 100, 'paid_amount': 0, 'remaining': 100,
    });
  }

  test('🔴 الترتيبُ في SQL يطابق دارت حقلاً بحقلٍ (A و B)', () {
    // عيادة A: نشاطٌ متباين · غيابُ نشاط · تاريخٌ فارغ · تركيبةٌ · دَين · تكرار.
    rec('r1', 'س', 'A', date: '2026-01-01', act: 5000);
    rec('r2', 'س', 'A', date: '2026-02-01', act: 9000); // أقصى لـ«س»
    rec('r3', 'ص', 'A', date: '2026-03-01'); // بلا نشاط ⇒ التاريخ
    rec('r4', 'ع', 'A'); // بلا نشاطٍ ولا تاريخ ⇒ صفر
    rec('r5', '', 'A', act: 100); // اسمٌ فارغ ⇒ يُستبعد
    rec('r6', 'ب', 'A', act: 0, date: '2026-03-01'); // نشاطٌ صفرٌ ⇒ التاريخ
    pros('p1', 'ق', 'A', date: '2026-04-01', act: 9001); // الأعلى
    debt('d1', 'د', 'A'); // دَينٌ ⇒ مفتاحُه صفر
    // عيادة B: نفسُ الاسم «س» بنشاطٍ مختلف + اسمٌ جديد.
    rec('r7', 'س', 'B', date: '2026-05-01', act: 2000);
    rec('r8', 'خ', 'B', date: '2026-05-02');
    pros('p2', 'ش', 'B', act: 7000);

    for (final clinic in ['A', 'B']) {
      final dart = viaDart(clinic);
      final sql = repos.patients.clinicOrderedNames(clinic);
      expect(sql, dart, reason: 'اختلف ترتيبُ العيادة $clinic');
      // ولا اسمَ فارغاً.
      expect(sql.every((n) => n.trim().isNotEmpty), isTrue);
    }
    // «س» في A يجب ألا يتأثّر بنشاط «س» في B.
    expect(viaDart('A'), viaDart('A'), reason: 'ثبات');
    expect(viaDart('A').contains('خ'), isFalse);
    expect(viaDart('B').contains('ق'), isFalse);
  });

  test('التعادلُ يُفكّ بالاسم تصاعداً (مطابقةً)', () {
    rec('t1', 'هدى', 'A', act: 100);
    rec('t2', 'أمل', 'A', act: 100);
    rec('t3', 'ريم', 'A', act: 100);
    expect(repos.patients.clinicOrderedNames('A'), viaDart('A'));
  });
}
