/// اختبارات م416 — معاينة الدمج الواعية.
///
/// الجذران المقيسان على المصدر:
///  ١) تعارض المعلومات الطبية كان يُطمس: نص «تبقى معلومات المُبقى» بلا عرض
///     للتعارض سريرياً. التدقيق يطلب: يُعرض للمراجعة.
///  ٢) الموافقة لم تكن مرتبطة بنسخة المعاينة: تغييرٌ جوهري من جهاز آخر قبل
///     التأكيد كان يبقي الزر مفعّلاً على نسخةٍ قديمة.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/features/patients/patient_merge.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'staff_test_session.dart' show staffAdminSession;

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('m416_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  ProviderContainer container() => ProviderContainer(
    overrides: [staffAdminSession(), dbDirProvider.overrideWithValue(tmp.path)],
  );

  dynamic seedPairWithMedical(ProviderContainer c) {
    final repos = c.read(reposProvider);
    for (final e in const [
      ('p:911111111:سالم', '0911111111', '101AB'),
      ('p:922222222:سالم', '0922222222', '202CD'),
    ]) {
      repos.patients.upsertLocal({
        'id': e.$1,
        'patient_id': e.$1,
        'name': 'سالم',
        'phone': e.$2,
        'clinic': 'ع1',
        'file_code': e.$3,
      });
    }
    // معلومات طبية متعارضة: مفتاح المصدر بالهاتف، ومفتاح الوجهة بنفس الاسم —
    // الدمج يوجّه مفتاح المصدر إلى مفتاح الوجهة المحجوز ⇒ تعارضٌ حقيقي.
    repos.settings.set('app.config', {
      'clinics': ['ع1'],
      'patientMedical': {
        'سالم|ع1|0911111111': {'allergies': 'بنسلين'}, // ملف المصدر
        'سالم|ع1|0922222222': {'allergies': 'لا شيء'}, // ملف الوجهة
      },
      'treatmentPlans': <String, Object?>{},
    });
    return repos;
  }

  group('م416/أ — تعارض المعلومات الطبية يُعرض للمراجعة', () {
    test('المعاينة تُبلّغ التعارض وتسرد الحقول المتعارضة لا تطمسها', () {
      final c = container();
      final repos = seedPairWithMedical(c);
      final pv = previewMerge(
        repos,
        from: 'p:911111111:سالم',
        into: 'p:922222222:سالم',
      );
      expect(pv.medicalConflict, isTrue, reason: 'تعارضٌ موجود فعلاً');
      // 🔴 الجذر: المعاينة يجب أن تسرد ما سيتعارض (أسماء الحقول/المفاتيح)
      // ليعرضه المالك سريرياً — لا نصٌّ عامٌّ يطمسه.
      expect(
        pv.conflictingKeys,
        isNotNull,
        reason: 'المعاينة تسرد المفاتيح المتعارضة — لا تطمسها',
      );
      expect(
        pv.conflictingKeys,
        isNotEmpty,
        reason: 'مفتاحٌ واحد على الأقل متعارض (patientMedical:سالم)',
      );
      c.dispose();
    });
  });

  group('م416/ب — الموافقة مرتبطة بنسخة المعاينة', () {
    test('بصمة المعاينة تتغير بتغيير ملفٍّ من جهاز آخر', () {
      final c = container();
      final repos = seedPairWithMedical(c);
      final fp1 = mergePreviewFingerprint(
        repos,
        from: 'p:911111111:سالم',
        into: 'p:922222222:سالم',
      );
      expect(fp1, isNotEmpty, reason: 'بصمةٌ تُحسب من نسخة المعاينة');
      // جهاز آخر يغيّر اسم الوجهة — تغييرٌ جوهري.
      final b = Map<String, Object?>.from(
        repos.patients.getById('p:922222222:سالم')!,
      );
      repos.patients.upsertLocal({...b, 'name': 'سالم المعدّل'});
      final fp2 = mergePreviewFingerprint(
        repos,
        from: 'p:911111111:سالم',
        into: 'p:922222222:سالم',
      );
      expect(
        fp2,
        isNot(equals(fp1)),
        reason: '🔴 تغييرٌ جوهري يجب أن يبدّل البصمة فيلغي الموافقة القديمة',
      );
      c.dispose();
    });

    test(
      '🔴 شاهد سالب: الكاتب يرفض موافقةً بصمتها لا تطابق النسخة الحالية',
      () {
        final c = container();
        final repos = seedPairWithMedical(c);
        final staleFp = mergePreviewFingerprint(
          repos,
          from: 'p:911111111:سالم',
          into: 'p:922222222:سالم',
        );
        // جهاز آخر يغيّر الوجهة قبل أن تصل الموافقة.
        final b = Map<String, Object?>.from(
          repos.patients.getById('p:922222222:سالم')!,
        );
        repos.patients.upsertLocal({...b, 'phone': '0999999999'});
        final out = mergePatients(
          repos,
          from: 'p:911111111:سالم',
          into: 'p:922222222:سالم',
          keptCode: '202CD',
          previewFingerprint: staleFp, // بصمة قديمة — يجب أن تُرفض
        );
        expect(
          out.outcome,
          isNot(MergeOutcome.done),
          reason: '🔴 موافقةٌ على نسخةٍ قديمة يجب أن تُرفض',
        );
        expect(
          '${repos.records.getAll().isEmpty}',
          'true',
          reason: 'لا كتابة عند رفض البصمة',
        );
        c.dispose();
      },
    );
  });
}
