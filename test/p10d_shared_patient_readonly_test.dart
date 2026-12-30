/// المرحلة 10 (د) — مريضٌ تابع لعيادةٍ أخرى = للعرض فقط (قرار المالك أ/ب).
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/cloud/membership_transport.dart';
import 'package:dental_clinic_flutter/features/patients/shared_patient_readonly.dart';
import 'package:flutter_test/flutter_test.dart';

Membership _member(String role, List<String> clinics) => Membership(
      tenantId: 'tenant-1',
      role: role,
      clinics: clinics,
      active: true,
      leaseDays: 7,
      lastRenewedAt: null,
      epoch: 0,
      isOwner: false,
    );

void main() {
  final a = _member('clinic', ['عيادة A']);

  group('منطق القراءة-فقط', () {
    test('مريضُ عيادةٍ أخرى (clinic_id) ⇒ للعرض فقط لعضو A', () {
      expect(isPatientReadOnlyForMember({'id': 'p1', 'clinic_id': 'عيادة B'}, a),
          isTrue);
      // مفتاح clinic (بدل clinic_id) ويُشذَّب.
      expect(isPatientReadOnlyForMember({'id': 'p1', 'clinic': ' عيادة B '}, a),
          isTrue);
    });

    test('شاهدٌ سالب: مريضُ عيادة العضو نفسِها قابلٌ للتعديل', () {
      expect(isPatientReadOnlyForMember({'id': 'p2', 'clinic_id': 'عيادة A'}, a),
          isFalse);
      expect(isPatientReadOnlyForMember({'id': 'p2', 'clinic_id': ' عيادة A '}, a),
          isFalse);
    });

    test('عضو بعدة عيادات: أيٌّ منها يكفي', () {
      final ab = _member('clinic', ['عيادة A', 'عيادة B']);
      expect(isPatientReadOnlyForMember({'clinic_id': 'عيادة B'}, ab), isFalse);
      expect(isPatientReadOnlyForMember({'clinic_id': 'عيادة C'}, ab), isTrue);
    });

    test('شواهد سالبة: المالك/المدير/بلا عضوية/صفٌّ مجهول ⇒ لا قيد', () {
      final other = {'clinic_id': 'عيادة B'};
      expect(isPatientReadOnlyForMember(other, null), isFalse);
      expect(isPatientReadOnlyForMember(other, _member('admin', const [])), isFalse);
      expect(
        isPatientReadOnlyForMember(
          other,
          const Membership(
            tenantId: '',
            role: 'owner',
            clinics: [],
            active: true,
            leaseDays: 7,
            lastRenewedAt: null,
            epoch: 0,
            isOwner: true,
          ),
        ),
        isFalse,
      );
      expect(isPatientReadOnlyForMember(null, a), isFalse);
    });

    test('صفٌّ بلا عيادة لعضو clinic ⇒ للعرض فقط (الخادم يرفضه)', () {
      expect(isPatientReadOnlyForMember({'id': 'p3'}, a), isTrue);
    });

    test('نصُّ الشريط حرفيّاً', () {
      expect(kSharedPatientBannerAr,
          'هذا المريض تابع لعيادة أخرى — بياناته للعرض فقط');
    });
  });

  group('حارسٌ مصدريّ — شاشة الملف (هاتف وسطح مكتب: شاشةٌ واحدة)', () {
    final src =
        File('lib/features/patients/patient_profile_screen.dart').readAsStringSync();

    String body(String sig) {
      final i = src.indexOf(sig);
      expect(i, greaterThan(0), reason: sig);
      return src.substring(i, i + 400);
    }

    test('كلُّ مسار كتابةٍ على صفّ المريض محروس', () {
      expect(body('Future<void> _editPatientData({bool focusPhone = false}) =>'),contains('_editPatientDataImpl(focusPhone: focusPhone)'));
      expect(body('Future<void> _deletePatient() =>'),contains('_deletePatientImpl()'));
      for (final sig in [
        'Future<void> _editPatientDataImpl({bool focusPhone = false}) async {',
        'Future<void> _deletePatientImpl() async {',
        'void _editFileCodeManually() {',
        'void _assignFileCode() {',
      ]) {
        expect(body(sig), contains('_blockSharedWrite()'), reason: sig);
      }
    });

    test('الشريط مُدرَج وتعديل/حذف الورقة مشروطان', () {
      expect(src, contains('const SharedPatientBanner()'));
      expect(src, contains('if (!_sharedReadOnly)'));
      // إضافة الزيارات لم تُحجَب: «حجز موعد» يبقى بشرط الصلاحية وحدها.
      expect(src, contains("if (staffAllowed('records.add'))"));
    });
  });
}
