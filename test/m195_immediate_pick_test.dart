// م195 — اختبارات: الكود يحدّد كل شيء، والاختيار يُفرض فوراً.
//
//  تحرس:
//   ١) تحذير المساحة بعد تفعيلٍ **ناجح** يصل اللقطة (لا يمنع التفعيل).
//      كان الحارس القديم يرفض الكود نفسه فيحبس المستخدم بلا مخرج.
//   ٢) حالة بلاغ المالك مباشرةً: 5 عيادات ثم كودُ خطةٍ بعيادةٍ واحدة ⇒
//      needsPick يصير true **فور** خزن الحمولة الجديدة — بلا إعادة تشغيل.
//   ٣) ترقيةٌ تفتح خانات ⇒ needsPick أيضاً (فتظهر الشاشة فوراً).
//   ٤) لا تغيّر في الحدّ ⇒ لا نافذة (لا إزعاج بلا سبب).

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/license/clinic_access.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart'
    show LicenseTransport;
import 'package:dental_clinic_flutter/features/auth/license_service.dart';

class _Cloud implements LicenseTransport {
  _Cloud(this.activatePayload);
  Map<String, Object?> activatePayload;
  @override
  Future<Map<String, Object?>> verifyLicense(Map<String, Object?> d) async =>
      activatePayload;
  @override
  Future<Map<String, Object?>> activateCode(
    String c,
    Map<String, Object?> d,
  ) async => activatePayload;
  @override
  Future<Map<String, Object?>> getMySubscription() async => const {};
  @override
  Future<List<Map<String, Object?>>> listPublicPlans() async => const [];
  @override
  Future<Map<String, Object?>> setActiveClinics(List<String> c) async =>
      const {};
  @override
  Future<bool> releaseDevice(String id) async => true;
}

/// حمولة خادمٍ بعد تفعيلٍ ناجح.
Map<String, Object?> _activated({
  required int maxClinics,
  List<String>? active,
  Map<String, Object?>? storageOver,
}) => {
  'enforce': true,
  'status': 'active',
  'plan_code': 'basic_1',
  'features': {
    'max_clinics': maxClinics,
    'active_clinics': ?active,
  },
  'expires_at': null,
  'server_time': DateTime.now().toUtc().toIso8601String(),
  'session_epoch': 0,
  'grace_days': 3,
  'storage_over_after': ?storageOver,
};

void _seedClinics(LocalDb db, List<String> clinics) {
  db.execute(
    "INSERT OR REPLACE INTO settings(id, value, _deleted, _dirty) "
    "VALUES ('app.config', ?, 0, 0)",
    [jsonEncode({'clinics': clinics})],
  );
}

void main() {
  late LocalDb db;
  setUp(() => db = LocalDb.open(':memory:'));
  tearDown(() => db.db.close());

  group('م195/١ — تحذير المساحة لا يمنع التفعيل', () {
    test('تفعيلٌ ناجح مع تجاوزٍ ⇒ اللقطة مسموحة وتحمل التحذير', () async {
      _seedClinics(db, ['أ']);
      final svc = LicenseService(
        db,
        cloud: _Cloud(_activated(
          maxClinics: 1,
          active: ['أ'],
          storageOver: {'used': 2208993, 'quota': 1048576, 'over': 1160417},
        )),
      );
      final snap = await svc.activate('DENT-TEST');
      expect(snap.allowed, isTrue, reason: 'التفعيل ينجح — لا يُرفض');
      final over = snap.storageOverAfter;
      expect(over, isNotNull);
      expect(over!['used'], 2208993);
      expect(over['over'], 1160417);
    });

    test('تفعيلٌ بلا تجاوز ⇒ لا تحذير', () async {
      _seedClinics(db, ['أ']);
      final svc = LicenseService(
        db,
        cloud: _Cloud(_activated(maxClinics: 1, active: ['أ'])),
      );
      final snap = await svc.activate('DENT-TEST');
      expect(snap.allowed, isTrue);
      expect(snap.storageOverAfter, isNull);
    });
  });

  group('م195/٢ — الاختيار يُفرض فور التفعيل (بلا إعادة تشغيل)', () {
    test('بلاغ المالك: 5 عيادات + كود خطة عيادةٍ واحدة ⇒ needsPick فوراً',
        () async {
      const all = ['أ', 'ب', 'ج', 'د', 'هـ'];
      _seedClinics(db, all);
      // قبل التفعيل: خطة 5 وكل شيء نشط ⇒ لا نافذة.
      final before = LicenseService(
        db,
        cloud: _Cloud(_activated(maxClinics: 5)),
      );
      await before.evaluate();
      expect(clinicAccessOf(db).needsPick, isFalse);

      // تفعيلُ كودِ خطةٍ بعيادةٍ واحدة — الحمولة تُخزَّن لحظتَها.
      final svc = LicenseService(
        db,
        cloud: _Cloud(_activated(maxClinics: 1)),
      );
      final snap = await svc.activate('DENT-ONE');
      expect(snap.allowed, isTrue);
      expect(snap.maxClinics, 1);

      // **فوراً** — بلا إعادة تشغيل ولا إغلاق: الاختيار مطلوب.
      final access = clinicAccessOf(db);
      expect(access.maxClinics, 1);
      expect(access.needsPick, isTrue);
      expect(access.overLimit, isTrue);
    });

    test('ترقيةٌ تفتح خانات ⇒ needsPick فوراً كذلك', () async {
      const all = ['أ', 'ب', 'ج', 'د', 'هـ'];
      _seedClinics(db, all);
      // الوضع: خطة 1 والنشطة «أ».
      await LicenseService(
        db,
        cloud: _Cloud(_activated(maxClinics: 1, active: ['أ'])),
      ).evaluate();
      expect(clinicAccessOf(db).needsPick, isFalse);

      // كودُ ترقيةٍ إلى 3.
      final snap = await LicenseService(
        db,
        cloud: _Cloud(_activated(maxClinics: 3, active: ['أ'])),
      ).activate('DENT-UP');
      expect(snap.allowed, isTrue);

      final access = clinicAccessOf(db);
      expect(access.remainingSlots, 2);
      expect(access.needsPick, isTrue);
    });

    test('تجديدٌ بنفس الحدّ ⇒ لا نافذة (لا إزعاج بلا سبب)', () async {
      const all = ['أ', 'ب'];
      _seedClinics(db, all);
      await LicenseService(
        db,
        cloud: _Cloud(_activated(maxClinics: 2)),
      ).evaluate();
      final snap = await LicenseService(
        db,
        cloud: _Cloud(_activated(maxClinics: 2)),
      ).activate('DENT-RENEW');
      expect(snap.allowed, isTrue);
      expect(clinicAccessOf(db).needsPick, isFalse);
    });
  });
}
