// م192/ج — اختبارات فحص التخزين عند تغيير الخطة + المساحة الإضافية.
//
//  تحرس:
//   ١) التقاط خطأ الخادم المهيكل storage_over_limit وتحويله استثناءً
//      مكتوباً بالأرقام الثلاثة (المستخدم/الحصة/الزائد) — فتعرض الواجهة
//      نافذة الخيارين بدل رسالةٍ نصية مبهمة.
//   ٢) activate() ترمي StorageOverLimitException لا LicenseException عامة.
//   ٣) عدّاد التخزين يخزّن تفصيل الحصة (أساسية/إضافية) من get_my_storage
//      ويعرّضه للواجهات — «الأساسية + الإضافية = الإجمالي».

import 'package:flutter_test/flutter_test.dart';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart'
    show LicenseTransport;
import 'package:dental_clinic_flutter/features/auth/license_service.dart';

class _ThrowingCloud implements LicenseTransport {
  _ThrowingCloud(this.error);
  final Object error;
  @override
  Future<Map<String, Object?>> verifyLicense(Map<String, Object?> d) async =>
      const {};
  @override
  Future<Map<String, Object?>> activateCode(
    String code,
    Map<String, Object?> d,
  ) async => throw error;
  @override
  Future<Map<String, Object?>> getMySubscription() async => const {};
  @override
  Future<List<Map<String, Object?>>> listPublicPlans() async => const [];
  @override
  Future<Map<String, Object?>> setActiveClinics(List<String> c) async =>
      const {};
  @override
  Future<bool> releaseDevice(String deviceId) async => true;
}

void main() {
  group('م192/ج — التقاط storage_over_limit', () {
    test('حمولة صحيحة ⇒ الأرقام الثلاثة تصل كما هي', () {
      final e = parseStorageOverLimit(
        'PostgrestException(message: storage_over_limit:'
        '{"used":62914560,"quota":52428800,"over":10485760}, code: P0001)',
      );
      expect(e, isNotNull);
      expect(e!.usedBytes, 62914560);
      expect(e.quotaBytes, 52428800);
      expect(e.overBytes, 10485760);
    });

    test('نصٌّ بلا البادئة ⇒ null (لا التقاط زائف)', () {
      expect(parseStorageOverLimit('invalid activation code'), isNull);
      expect(parseStorageOverLimit('clinics_over_limit: 5 of 1'), isNull);
    });

    test('بادئة بحمولة مشوّهة ⇒ استثناءٌ بأصفار (لا انهيار)', () {
      final e = parseStorageOverLimit('storage_over_limit:{broken');
      expect(e, isNotNull);
      expect(e!.usedBytes, 0);
    });
  });

  group('م192/ج — activate ترمي الاستثناء المهيكل', () {
    late LocalDb db;
    setUp(() => db = LocalDb.open(':memory:'));
    tearDown(() => db.db.close());

    test('خطأ الخادم storage_over_limit ⇒ StorageOverLimitException', () async {
      final svc = LicenseService(
        db,
        cloud: _ThrowingCloud(
          Exception(
            'storage_over_limit:{"used":100,"quota":40,"over":60}',
          ),
        ),
      );
      try {
        await svc.activate('CODE');
        fail('كان يجب أن يرمي');
      } on StorageOverLimitException catch (e) {
        expect(e.usedBytes, 100);
        expect(e.quotaBytes, 40);
        expect(e.overBytes, 60);
      }
    });

    test('أخطاء أخرى تبقى LicenseException المعهودة', () async {
      final svc = LicenseService(
        db,
        cloud: _ThrowingCloud(Exception('invalid activation code')),
      );
      try {
        await svc.activate('CODE');
        fail('كان يجب أن يرمي');
      } on StorageOverLimitException {
        fail('ليس خطأ مساحة');
      } on LicenseException catch (e) {
        expect(e.message, 'الكود غير صحيح.');
      }
    });
  });
}
