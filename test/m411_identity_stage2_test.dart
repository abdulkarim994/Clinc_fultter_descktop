/// اختبارات م411 — المرحلة الثانية: فصل النقل عن التسمية، ثبات رقم الملف،
/// عقد التراجع بعد ACK، ومسح سلامة الهوية الخفيف.
///
/// كل شاهد سالب يُثبت الجذر بالتجربة قبل الإصلاح، ثم يُقلَب أخضر به.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/features/patients/patient_identity_guard.dart';
import 'package:dental_clinic_flutter/features/patients/patient_merge.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'staff_test_session.dart' show staffAdminSession;

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('m411_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  ProviderContainer container() => ProviderContainer(
    overrides: [staffAdminSession(), dbDirProvider.overrideWithValue(tmp.path)],
  );

  /// يبذر ملفّين بنفس الاسم: أصل ذو هاتف (A) وسميّ بلا هاتف (B).
  /// ثم يعيد (repos, idA, idB).
  (dynamic, String, String) seedTwoSameName(ProviderContainer c) {
    final repos = c.read(reposProvider);
    repos.patients.upsertLocal({
      'id': 'p:911111111:خالد',
      'patient_id': 'p:911111111:خالد',
      'name': 'خالد',
      'phone': '0911111111',
      'clinic': 'ع1',
    });
    repos.patients.upsertLocal({
      'id': 'n:خالد',
      'patient_id': 'n:خالد',
      'name': 'خالد',
      'clinic': 'ع1',
    });
    return (repos, 'p:911111111:خالد', 'n:خالد');
  }

  group('م411/أ — فصل النقل عن التسمية', () {
    test('🔴 شاهد سالب: حلّ recordId لا يقبل أباً من جدولٍ خاطئ', () {
      final c = container();
      final repos = c.read(reposProvider);
      // مريضان بنفس الاسم؛ A له هاتف و B بلا هاتف.
      repos.patients.upsertLocal({
        'id': 'p:911111111:خالد',
        'patient_id': 'p:911111111:خالد',
        'name': 'خالد',
        'phone': '0911111111',
        'clinic': 'ع1',
      });
      repos.patients.upsertLocal({
        'id': 'n:خالد',
        'patient_id': 'n:خالد',
        'name': 'خالد',
        'clinic': 'ع1',
      });
      // 🔴 مصيدة الجذر: صفٌّ **بلا patient_id** يحمل recordId يساوي id
      // تركيبةٍ لـ B — ID مشتركٌ شرعيٌّ في SQLite بين جدولين. حلّالُ
      // الهاتف الموروث «أول أبٍ يفوز» كان يبحث في الجداول كلها فيرث هاتفَ
      // سجلّ B (لا هاتف له) فيعامل قيدَ A كأنه «بلا رقم». الجذر عولج في
      // م410 بربط recordId بجدول records وحده — وهذا الشاهد يمنع انتكاسه.
      repos.prosthetics.upsertLocal({
        'id': 'shared-1',
        'patient_id': 'n:خالد',
        'name': 'خالد',
        'clinic': 'ع1',
        'service': 'تركيبة',
        'total': 300,
        'date': '2026-07-01',
      });
      // قيدٌ يتيم الهوية: بلا patient_id وبلا هاتف، يرتبط بـ recordId فقط.
      repos.records.upsertLocal({
        'id': 'orphan-rec',
        'name': 'خالد',
        'clinic': 'ع1',
        'recordId': 'shared-1',
        'service': 'حشو',
        'amount': 100,
        'date': '2026-07-01',
        'payment': 'كاش',
      });
      final sel = PatientIdentitySelection(repos);
      final orphan = repos.records.getById('orphan-rec')!;
      // recordId يُحلّ عبر records فقط. records لا يحوي shared-1 (هو في
      // prosthetics) ⇒ الرابط غير محسوم ⇒ الهاتف الموروث فارغ، لا هاتف B
      // ولا أي اختيارٍ خاطئ. العيب كان سيرث عبر أول جدولٍ يصادف الـ id.
      expect(
        sel.linkedPhone(orphan),
        isEmpty,
        reason: 'recordId لا يرث هاتفاً من prosthetics — جدول الرابط محدد',
      );
      // والأب الحقيقي (سجلّ records يحمل shared-1) يُحلّ صحيحاً.
      repos.records.upsertLocal({
        'id': 'shared-1',
        'patient_id': 'p:911111111:خالد',
        'name': 'خالد',
        'phone': '0911111111',
        'clinic': 'ع1',
        'service': 'حشو',
        'amount': 100,
        'date': '2026-07-01',
        'payment': 'كاش',
      });
      final sel2 = PatientIdentitySelection(repos);
      final orphan2 = repos.records.getById('orphan-rec')!;
      expect(
        sel2.linkedPhone(orphan2),
        '911111111',
        reason: 'حين يوجد الأب في records فعلاً يرث هاتفه القانوني',
      );
      c.dispose();
    });

    test('نقل صفّ مفرد بمعاينة: يُعرض قبل التنفيذ ولا يكتب إلا بتأكيد', () {
      final c = container();
      final (repos, idA, idB) = seedTwoSameName(c);
      repos.debts.upsertLocal({
        'id': 'd2',
        'patient_id': idA,
        'name': 'خالد',
        'phone': '0911111111',
        'clinic': 'ع1',
        'totalAmount': 300,
        'paidAmount': 0,
        'remaining': 300,
        'status': 'open',
      });

      // المعاينة يجب أن تُحصي الصفوف دون كتابة.
      final preview = previewReassignRows(
        repos,
        sourcePatientId: idA,
        destinationPatientId: idB,
      );
      expect(preview['debts'], 1, reason: 'صفٌّ واحد سيُنقل');
      expect(
        '${repos.debts.getById('d2')!['patient_id']}',
        idA,
        reason: 'المعاينة لا تكتب',
      );
      final moved = reassignRows(
        repos,
        sourcePatientId: idA,
        destinationPatientId: idB,
        tables: const ['debts'],
        ids: const {
          'debts': ['d2'],
        },
      );
      expect(moved, isTrue);
      expect('${repos.debts.getById('d2')!['patient_id']}', idB);
      c.dispose();
    });
  });

  group('م411/ب — ثبات رقم الملف التاريخي', () {
    test('🔴 شاهد سالب: إعادة التسمية تُبقي file_code على الصف المتجدد', () {
      final c = container();
      final repos = c.read(reposProvider);
      repos.patients.upsertLocal({
        'id': 'p:922222222:سالم',
        'patient_id': 'p:922222222:سالم',
        'name': 'سالم',
        'phone': '0922222222',
        'clinic': 'ع1',
        'file_code': '101AB',
      });
      final res = renamePatientIdentity(
        repos,
        origName: 'سالم',
        newName: 'سالم المبارك',
        sourcePatientId: 'p:922222222:سالم',
        sourcePhone: '0922222222',
      );
      expect(res.blocked, isFalse);
      final renamed = repos.patients.getById(res.destinationPatientId);
      expect(renamed, isNotNull);
      // رقم الملف التاريخي حقٌّ للهوية، لا يُمحى بإعادة التسمية.
      expect(
        '${renamed!['file_code']}',
        '101AB',
        reason: 'رقم الملف يجب أن يتبع الهوية عبر إعادة التسمية',
      );
      c.dispose();
    });
  });

  group('م411/ج — عقد التراجع بعد المزامنة', () {
    test('🔴 شاهد سالب: بعد مسح _dirty (ACK) يبقى التراجع ممكناً', () {
      final c = container();
      final repos = c.read(reposProvider);
      repos.patients.upsertLocal({
        'id': 'p:933333333:منى',
        'patient_id': 'p:933333333:منى',
        'name': 'منى',
        'phone': '0933333333',
        'clinic': 'ع1',
        'file_code': '700CD',
      });
      repos.patients.upsertLocal({
        'id': 'p:944444444:منى',
        'patient_id': 'p:944444444:منى',
        'name': 'منى',
        'phone': '0944444444',
        'clinic': 'ع1',
        'file_code': '700CD',
      });
      repos.records.upsertLocal({
        'id': 'r1',
        'patient_id': 'p:933333333:منى',
        'name': 'منى',
        'phone': '0933333333',
        'clinic': 'ع1',
        'service': 'حشو',
        'amount': 100,
        'date': '2026-07-01',
        'payment': 'كاش',
      });

      final merged = mergePatients(
        repos,
        from: 'p:933333333:منى',
        into: 'p:944444444:منى',
        keptCode: '700CD',
      );
      expect(merged.outcome, MergeOutcome.done);
      final mergeId = merged.mergeId!;

      // محاكاة ACK: الخادم استلم الصفوف المدموجة ⇒ امُسح _dirty.
      for (final t in const ['patients', 'records']) {
        repos.db.execute('UPDATE $t SET _dirty = 0', []);
      }

      // التراجع يجب ألّا يتحسس حالة _dirty؛ الدليل هو لقطة merge_log.
      final undone = unmergePatients(repos, mergeId: mergeId);
      expect(
        undone.outcome,
        UnmergeOutcome.done,
        reason: 'ACK لا يبطل التراجع: الدليل لقطة الدمج لا علم _dirty',
      );
      expect(
        '${repos.records.getById('r1')!['patient_id']}',
        'p:933333333:منى',
        reason: 'الصف عاد إلى هويته الأصلية',
      );
      c.dispose();
    });
  });

  group('م411/د — مسح سلامة الهوية الخفيف', () {
    test('يُحصي الصفوف اليتيمة بلا كتابة ويُبلّغ صفراً على قاعدة سليمة', () {
      final c = container();
      final repos = c.read(reposProvider);
      // صفٌّ سليم مربوط بمعرّف موجود.
      repos.patients.upsertLocal({
        'id': 'p:955555555:هبة',
        'patient_id': 'p:955555555:هبة',
        'name': 'هبة',
        'phone': '0955555555',
        'clinic': 'ع1',
      });
      repos.records.upsertLocal({
        'id': 'ok1',
        'patient_id': 'p:955555555:هبة',
        'name': 'هبة',
        'clinic': 'ع1',
        'service': 'حشو',
        'amount': 50,
        'date': '2026-07-02',
        'payment': 'كاش',
      });
      // صفٌّ يتيم: patient_id لا يطابق أي ملف.
      repos.records.upsertLocal({
        'id': 'orphan1',
        'patient_id': 'p:999999999:شبح',
        'name': 'شبح',
        'clinic': 'ع1',
        'service': 'حشو',
        'amount': 75,
        'date': '2026-07-03',
        'payment': 'كاش',
      });

      final report = scanPatientIdentityIntegrity(repos);
      expect(report['ok'], 1, reason: 'صفٌّ سليم واحد');
      expect(report['orphaned'], 1, reason: 'صفٌّ يتيم واحد');
      expect(report['written'], 0, reason: 'المسح قراءة محضة');
      c.dispose();
    });
  });
}
