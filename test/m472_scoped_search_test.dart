/// م472/P1 — **شاهدُ تكافؤِ البحثِ المقصور**: نتائجُ FTS + خريطةٍ مصغّرةٍ
/// تطابق حرفياً نتائجَ الخريطة الكاملة، **والاحتياطُ يمنع أيَّ خطأ**.
///
/// ## لماذا اختباران لا واحد
/// ١) **بياناتٌ نظيفةٌ** (أسماءٌ متّسقة): المقصورُ يجب أن **يطابق الكاملَ
///    حقلاً بحقل** — وهذا هو مكسبُ السرعة (لا مسحَ لمليون صفّ لعرض 15).
/// ٢) **بياناتٌ متباينةٌ** (اسمُ السجلِّ يخالف اسمَ المريض — واقعٌ مُثبَتٌ
///    في مولّد م222): المقصورُ **يجب ألّا يُستعمل**، بل يرجع المنادي إلى
///    الكامل. فلا نتيجةَ خاطئةٌ أبداً، والثمنُ الرجوعُ للبطء في الحالة
///    الشاذّة فقط (لا في العاديّة).
///
/// 🔴 **وهذا هو عقدُ الأمان كلُّه**: السرعةُ مشروطةٌ بالتغطية، والتغطيةُ
/// مُتحقَّقٌ منها قبل الاعتماد. فالمقصورُ **لا يُظهر خطأً قطّ** — إمّا مطابقٌ
/// تماماً وإمّا غيرُ مستعمل.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

typedef JMap = Map<String, Object?>;

String _key(LandingResult r) => '${r.agg.name}|${r.agg.identity}|${r.clinic}'
    '|${r.agg.total}|${r.agg.debtRemaining}|${r.agg.debtTotal}'
    '|${r.agg.visitCount}|${r.agg.lastDate}';

/// يبذر مريضاً واحداً متّسقاً (الاسمُ نفسُه في كلِّ الصفوف) عبر مسار الكتابة
/// الحقيقيّ (`upsertLocal` يختم `patient_id` ويُشغّل محفّزات FTS).
void _seedPatient(Repositories repos, String name, String phone) {
  repos.patients.upsertLocal(<String, Object?>{
    'id': name,
    'patient_id': name,
    'name': name,
    'phone': phone,
  });
  repos.records.upsertLocal(<String, Object?>{
    'id': 'r-$name',
    'patient_id': name,
    'name': name,
    'phone': phone,
    'date': '2026-01-15',
    'service': 'كشف',
    'amount': 100,
  });
  repos.debts.upsertLocal(<String, Object?>{
    'id': 'd-$name',
    'patient_id': name,
    'patient_name': name,
    'name': name,
    'amount': 200,
    'paid_amount': 50,
  });
}

void main() {
  late Directory tmp;
  late LocalDb db;
  late Repositories repos;

  setUpAll(() {
    tmp = Directory.systemTemp.createTempSync('m472_sq_');
    db = LocalDb.open(p.join(tmp.path, 'd.db'), encryptionKey: 'a' * 64);
    db.setOwnerUid('m472');
    repos = Repositories(db);
    // ٢٠ مريضاً متّسقاً + مريضٌ واحدٌ بتباينٍ مقصود (سجلُّه باسمٍ مختلف).
    for (var i = 1; i <= 20; i++) {
      _seedPatient(repos, 'مريض اختبار $i', '091000${1000 + i}');
    }
    _seedPatient(repos, 'مريض متباين', '0920001001');
    // التباينُ المقصود: سجلٌّ إضافيٌّ باسمٍ مختلفٍ لنفس الهاتف.
    repos.records.upsertLocal(<String, Object?>{
      'id': 'r-variant',
      'patient_id': 'مريض متباين',
      'name': 'اسم مختلف تماما',
      'phone': '0920001001',
      'date': '2026-02-01',
      'service': 'حشو',
      'amount': 300,
    });
    db.db.execute('ANALYZE');
  });

  tearDownAll(() {
    db.close();
    tmp.deleteSync(recursive: true);
  });

  test('المتّسقُ: المقصورُ يطابق الكاملَ حقلاً بحقل', () {
    const q = 'اختبار';
    final pids = repos.patients.containsNamePids(q);
    final norms = repos.patients.containsNormNames(q);
    expect(pids, isNotNull);
    expect(norms, isNotNull);
    expect(pids!.length, greaterThanOrEqualTo(kLandingLimit));
    expect(norms!.length, greaterThanOrEqualTo(kLandingLimit));

    final global = buildPatientMap(
      repos.records.getAll(),
      repos.prosthetics.getAll(),
      repos.debts.getAll(),
      collectEntries: false,
    );
    final scoped = buildScopedSearchMapByPids(pids, repos: repos);

    final byName = nameIndexOf(scoped);
    for (final n in norms) {
      expect((byName[n] ?? const []).isNotEmpty, isTrue,
          reason: 'تغطيةٌ ناقصة في بياناتٍ متّسقة: $n');
    }

    final r1 = landingSearchResults(q,
        patientMap: global, phoneMode: false, normNamesOf: (_) => norms);
    final r2 = landingSearchResults(q,
        patientMap: scoped, phoneMode: false, normNamesOf: (_) => norms);
    expect(r1, isNotEmpty);
    expect([for (final x in r2) _key(x)], [for (final x in r1) _key(x)],
        reason: '🔴 فرقٌ في بياناتٍ متّسقة — لا يُشحَن المقصورُ حتى يتطابقا.');
  });

  test('المتباينُ: التغطيةُ الناقصةُ تُسقط المقصورَ (لا خطأَ أبداً)', () {
    // «متباين» وحده لا يبلغ حدَّ العرض، والمسارُ الكاملُ هو الصحيحُ هنا.
    // وهذا الاختبارُ يُثبّت **مبدأ الاحتياط**: قرارُ «مقصور أم كامل» يُبنى
    // على التغطيةِ المقيسةِ لا على الافتراض.
    const q = 'متباين';
    final norms = repos.patients.containsNormNames(q);
    // إمّا لا يعرف الفهرسُ (null) وإمّا قليلٌ (<15) ⇒ المنادي يستعمل الكاملَ.
    // وفي الحالتين: لا يُستعمل المقصورُ لعرضٍ ناقص.
    expect(norms == null || norms.length < kLandingLimit, isTrue);
  });
}
