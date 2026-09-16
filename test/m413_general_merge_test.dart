/// اختبارات م413 — الدمج العام بمعاينة: المالك يختار الرقم الباقي.
///
/// العقد الذي توسّعه هذه المرحلة: الدمج لم يعد مقيّداً بتساوي رقم الملف —
/// بل برقمٍ باقٍ **يختاره المالك** في المعاينة، يطابق أحد الملفين إن كان له
/// رقم. والشروط الثابتة محفوظة: معرّفان صريحان، مراجعة الاسمين والهاتفين،
/// تأكيد الاتجاه، لا دمج تلقائي، قابلية الفك.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/features/patients/patient_merge.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'staff_test_session.dart' show staffAdminSession;

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('m413_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  ProviderContainer container() => ProviderContainer(
    overrides: [staffAdminSession(), dbDirProvider.overrideWithValue(tmp.path)],
  );

  /// يبذر ملفين بمعرّفين صريحين ورقمين (قد يكون أحدهما فارغاً) + صفّ للأول.
  dynamic seedPair(
    ProviderContainer c, {
    required String idA,
    required String idB,
    String? codeA,
    String? codeB,
    String phoneA = '0911111111',
    String phoneB = '0922222222',
  }) {
    final repos = c.read(reposProvider);
    repos.patients.upsertLocal({
      'id': idA,
      'patient_id': idA,
      'name': 'سالم',
      'phone': phoneA,
      'clinic': 'ع1',
      'file_code': ?codeA,
    });
    repos.patients.upsertLocal({
      'id': idB,
      'patient_id': idB,
      'name': 'سالم',
      'phone': phoneB,
      'clinic': 'ع1',
      'file_code': ?codeB,
    });
    repos.records.upsertLocal({
      'id': 'r1',
      'patient_id': idA,
      'name': 'سالم',
      'phone': phoneA,
      'clinic': 'ع1',
      'service': 'حشو',
      'amount': 100,
      'date': '2026-07-01',
      'payment': 'كاش',
    });
    return repos;
  }

  group('م413/أ — الدمج العام برقمين مختلفين', () {
    test('🔴 شاهد سالب: بلا رقم مختار يبقى مرفوضاً بلا كتابة', () {
      final c = container();
      final repos = seedPair(
        c,
        idA: 'p:911111111:سالم',
        idB: 'p:922222222:سالم',
        codeA: '101AB',
        codeB: '202CD',
      );
      // محاولة بلا keptCode صالحٍ من أحد الملفين ⇒ رفض بلا كتابة.
      final res = mergePatients(
        repos,
        from: 'p:911111111:سالم',
        into: 'p:922222222:سالم',
        keptCode: '999ZZ', // لا يطابق أيّ ملف
      );
      expect(
        res.outcome,
        isNot(MergeOutcome.done),
        reason: 'رقمٌ لا يطابق أيّ ملفٍ مرفوض',
      );
      expect(
        '${repos.records.getById('r1')!['patient_id']}',
        'p:911111111:سالم',
        reason: 'لا كتابة عند الرفض',
      );
      c.dispose();
    });

    test('المالك يختار رقم الوجهة ⇒ يندمج، والفكّ يعيد الرقمين', () {
      final c = container();
      final repos = seedPair(
        c,
        idA: 'p:911111111:سالم',
        idB: 'p:922222222:سالم',
        codeA: '101AB',
        codeB: '202CD',
      );
      final merged = mergePatients(
        repos,
        from: 'p:911111111:سالم',
        into: 'p:922222222:سالم',
        keptCode: '202CD', // اختار رقم الوجهة
      );
      expect(
        merged.outcome,
        MergeOutcome.done,
        reason: 'برقمٍ مختارٍ صالحٍ من أحد الملفين يندمج',
      );
      expect(
        '${repos.records.getById('r1')!['patient_id']}',
        'p:922222222:سالم',
        reason: 'الصفّ انتقل إلى الوجهة',
      );
      final dest = repos.patients.getById('p:922222222:سالم')!;
      expect(
        '${dest['file_code']}',
        '202CD',
        reason: 'الرقم الباقي هو المختار',
      );

      // قابلية الفك: يعيد الرقمين والصفّ.
      final undone = unmergePatients(repos, mergeId: merged.mergeId!);
      expect(undone.outcome, UnmergeOutcome.done, reason: 'الفكّ متاح');
      final back = repos.patients.getById('p:911111111:سالم');
      expect(back, isNotNull, reason: 'الملف الذاهب عاد');
      expect('${back!['file_code']}', '101AB', reason: 'رقمه الأصلي عاد');
      expect(
        '${repos.records.getById('r1')!['patient_id']}',
        'p:911111111:سالم',
        reason: 'الصفّ عاد إلى هويته',
      );
      c.dispose();
    });

    test('أو يختار رقم المصدر بدل الوجهة — الاختيار للمالك', () {
      final c = container();
      final repos = seedPair(
        c,
        idA: 'p:911111111:سالم',
        idB: 'p:922222222:سالم',
        codeA: '101AB',
        codeB: '202CD',
      );
      final merged = mergePatients(
        repos,
        from: 'p:911111111:سالم',
        into: 'p:922222222:سالم',
        keptCode: '101AB', // اختار رقم المصدر — حقُّه
      );
      expect(merged.outcome, MergeOutcome.done);
      final dest = repos.patients.getById('p:922222222:سالم')!;
      expect(
        '${dest['file_code']}',
        '101AB',
        reason: 'الرقم الباقي هو ما اختاره المالك ولو كان رقم الذاهب',
      );
      c.dispose();
    });
  });

  group('م413/ب — ملفٌّ بلا رقم', () {
    test('حاملٌ + بلا رقم ⇒ يبقى رقم الحامل تلقائياً', () {
      final c = container();
      final repos = seedPair(
        c,
        idA: 'p:911111111:سالم',
        idB: 'p:922222222:سالم',
        codeA: '101AB',
        codeB: null, // الوجهة بلا رقم
      );
      final merged = mergePatients(
        repos,
        from: 'p:911111111:سالم',
        into: 'p:922222222:سالم',
        keptCode: '101AB',
      );
      expect(
        merged.outcome,
        MergeOutcome.done,
        reason: 'غياب رقم أحدهما لا يمنع الدمج',
      );
      expect(
        '${repos.patients.getById('p:922222222:سالم')!['file_code']}',
        '101AB',
        reason: 'الوجهة ورثت رقم الحامل الوحيد',
      );
      c.dispose();
    });

    test('كلاهما بلا رقم ⇒ يندمجان بلا رقم', () {
      final c = container();
      final repos = seedPair(
        c,
        idA: 'p:911111111:سالم',
        idB: 'p:922222222:سالم',
        codeA: null,
        codeB: null,
      );
      final merged = mergePatients(
        repos,
        from: 'p:911111111:سالم',
        into: 'p:922222222:سالم',
        keptCode: '',
      );
      expect(
        merged.outcome,
        MergeOutcome.done,
        reason: 'بلا أرقامٍ يُدمجان بلا رقم',
      );
      expect(
        '${repos.records.getById('r1')!['patient_id']}',
        'p:922222222:سالم',
      );
      c.dispose();
    });
  });

  group('م413/ج — الشروط الثابتة محفوظة', () {
    test('ملفٌّ محذوف كطرفٍ مرفوض', () {
      final c = container();
      final repos = seedPair(
        c,
        idA: 'p:911111111:سالم',
        idB: 'p:922222222:سالم',
        codeA: '101AB',
        codeB: '202CD',
      );
      repos.patients.delete('p:911111111:سالم');
      final merged = mergePatients(
        repos,
        from: 'p:911111111:سالم',
        into: 'p:922222222:سالم',
        keptCode: '202CD',
      );
      expect(
        merged.outcome,
        isNot(MergeOutcome.done),
        reason: 'طرفٌ محذوف مرفوض',
      );
      c.dispose();
    });

    test('نفس الملفّ مرتين مرفوض', () {
      final c = container();
      final repos = seedPair(
        c,
        idA: 'p:911111111:سالم',
        idB: 'p:922222222:سالم',
        codeA: '101AB',
        codeB: '202CD',
      );
      final merged = mergePatients(
        repos,
        from: 'p:911111111:سالم',
        into: 'p:911111111:سالم',
        keptCode: '101AB',
      );
      expect(merged.outcome, MergeOutcome.sameFile);
      c.dispose();
    });
  });
}
