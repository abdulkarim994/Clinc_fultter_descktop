// م194 — اختبارات إبطال الجلسة وفترة السماح ومنطق الخانات.
//
//  تحرس ثلاثة أعطالٍ مقيسة:
//   ١) فترة السماح: القيمة تُقرأ من حمولة الخادم (grace_days) وتُحترم؛ صفرٌ
//      يعني لا سماح؛ وغيابها ⇒ الافتراض المحافظ (يوم) لا المتساهل (٧).
//      + سقف الصلابة: ضِعف السماح يحجب حتى لو enforce=false في التخبئة.
//   ٢) إبطال الجلسة: حقبةٌ أعلى مما يعرفه الجهاز ⇒ sessionRevoked — ولو
//      بعد أيام أوفلاين (أول اتصالٍ يكشف).
//   ٣) الخانات: الحدّ الحالي هو المرجع دائماً — لا حدٌّ قديمٌ عالق.
//      سلاسل الخطط صعوداً وهبوطاً وذهاباً وإياباً.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/license/clinic_access.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart'
    show LicenseTransport;
import 'package:dental_clinic_flutter/features/auth/license_service.dart';

class _Cloud implements LicenseTransport {
  _Cloud(this.payload, {this.fail = false});
  Map<String, Object?> payload;
  bool fail;
  int calls = 0;
  @override
  Future<Map<String, Object?>> verifyLicense(Map<String, Object?> d) async {
    calls++;
    if (fail) throw Exception('offline');
    return payload;
  }

  @override
  Future<Map<String, Object?>> activateCode(String c, Map<String, Object?> d)
      async => payload;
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

Map<String, Object?> _payload({
  int? graceDays,
  int epoch = 0,
  String status = 'active',
  bool enforce = true,
  DateTime? serverTime,
}) => {
  'enforce': enforce,
  'status': status,
  'plan_code': 'pro',
  'features': const {'max_clinics': 5},
  'expires_at': null,
  'server_time': (serverTime ?? DateTime.now().toUtc()).toIso8601String(),
  'session_epoch': epoch,
  'grace_days': ?graceDays,
};

/// يزرع عيادات الحساب وحدَّ الخطة والقائمة النشطة في التخبئة والإعدادات.
void _seedClinics(
  LocalDb db, {
  required int maxClinics,
  List<String>? active,
  required List<String> clinics,
}) {
  db.execute(
    "INSERT OR REPLACE INTO metadata(key, value, updated_at) "
    "VALUES ('license.cache', ?, datetime('now'))",
    [
      jsonEncode({
        'enforce': true,
        'status': 'active',
        'features': {
          'max_clinics': maxClinics,
          'active_clinics': ?active,
        },
      })
    ],
  );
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

  group('م194/١ — فترة السماح تُقرأ من الخادم وتُحترم', () {
    test('السماح 3 أيام: 2 يوماً يمرّ و4 أيام يُحجب', () async {
      // تحققٌ ناجح أولاً (يختم وقت التخبئة).
      var now = DateTime(2026, 8, 1, 12);
      final svc = LicenseService(
        db,
        cloud: _Cloud(_payload(graceDays: 3, serverTime: now)),
        now: () => now,
      );
      expect((await svc.evaluate()).allowed, isTrue);

      // أوفلاين بعد يومين ⇒ مسموح (ضمن السماح).
      final offline = LicenseService(
        db,
        cloud: _Cloud(const {}, fail: true),
        now: () => now.add(const Duration(days: 2)),
      );
      expect((await offline.evaluate()).allowed, isTrue);

      // أوفلاين بعد 4 أيام ⇒ محجوب (تجاوز السماح 3).
      final late4 = LicenseService(
        db,
        cloud: _Cloud(const {}, fail: true),
        now: () => now.add(const Duration(days: 4)),
      );
      final r = await late4.evaluate();
      expect(r.result, LicenseGateResult.offlineExpired);
    });

    test('بلاغ المالك: السماح 3 أيام و5 أيام أوفلاين ⇒ يُحجب (كان يمرّ)',
        () async {
      final now = DateTime(2026, 8, 1, 12);
      final svc = LicenseService(
        db,
        cloud: _Cloud(_payload(graceDays: 3, serverTime: now)),
        now: () => now,
      );
      await svc.evaluate();
      final after5 = LicenseService(
        db,
        cloud: _Cloud(const {}, fail: true),
        now: () => now.add(const Duration(days: 5)),
      );
      expect((await after5.evaluate()).result,
          LicenseGateResult.offlineExpired);
    });

    test('سماح صفر ⇒ لا سماح إطلاقاً (يوم واحد يحجب)', () async {
      final now = DateTime(2026, 8, 1, 12);
      await LicenseService(
        db,
        cloud: _Cloud(_payload(graceDays: 0, serverTime: now)),
        now: () => now,
      ).evaluate();
      final next = LicenseService(
        db,
        cloud: _Cloud(const {}, fail: true),
        now: () => now.add(const Duration(days: 1, hours: 1)),
      );
      expect((await next.evaluate()).result,
          LicenseGateResult.offlineExpired);
    });

    test('Custom duration expires exactly at the boundary and a new server value supersedes it', () async {
      final day = DateTime.utc(2026, 4, 1);
      var now = day;
      final cloud = _Cloud(_payload(graceDays: 23, serverTime: day));
      final service = LicenseService(db, cloud: cloud, now: () => now);
      expect((await service.evaluate()).allowed, isTrue);
      cloud.fail = true;
      now = day.add(const Duration(days: 23, milliseconds: -1));
      expect((await service.evaluate()).allowed, isTrue);
      now = day.add(const Duration(days: 23));
      expect((await service.evaluate()).result, LicenseGateResult.offlineExpired);
      cloud
        ..fail = false
        ..payload = _payload(graceDays: 0, serverTime: now);
      expect((await service.evaluate()).allowed, isTrue);
      cloud.fail = true;
      expect((await service.evaluate()).result, LicenseGateResult.offlineExpired);
    });

    test('غياب grace_days ⇒ الافتراض المحافظ يوم (لا سبعة)', () {
      expect(kDefaultGraceDays, 1);
    });

    test('سقف الصلابة: تخبئة enforce=false لا تصلح رخصةً أبدية', () async {
      final now = DateTime(2026, 8, 1, 12);
      // إجبارٌ مطفأ في الحمولة، وسماحٌ يوم ⇒ السقف يومان.
      await LicenseService(
        db,
        cloud: _Cloud(_payload(graceDays: 1, enforce: false, serverTime: now)),
        now: () => now,
      ).evaluate();
      final far = LicenseService(
        db,
        cloud: _Cloud(const {}, fail: true),
        now: () => now.add(const Duration(days: 10)),
      );
      expect((await far.evaluate()).result, LicenseGateResult.offlineExpired,
          reason: 'ضِعف السماح سقفٌ قاطع مهما قالت التخبئة');
    });
  });

  group('م194/٢ — إبطال الجلسة بالحقبة', () {
    test('حقبةٌ أعلى مما نعرف ⇒ sessionRevoked', () async {
      final now = DateTime(2026, 8, 1, 12);
      // أول تحقق: نتبنّى الحقبة 1 بلا حكم.
      final cloud = _Cloud(_payload(graceDays: 7, epoch: 1, serverTime: now));
      final svc = LicenseService(db, cloud: cloud, now: () => now);
      expect((await svc.evaluate()).allowed, isTrue);

      // الإدارة أبطلت ⇒ الحقبة 2 على الخادم.
      cloud.payload = _payload(graceDays: 7, epoch: 2, serverTime: now);
      final r = await LicenseService(db, cloud: cloud, now: () => now)
          .evaluate();
      expect(r.result, LicenseGateResult.sessionRevoked);
    });

    test('إبطالٌ وقع أثناء الأوفلاين ⇒ يُكتشف عند أول اتصال', () async {
      final now = DateTime(2026, 8, 1, 12);
      final cloud = _Cloud(_payload(graceDays: 30, epoch: 5, serverTime: now));
      await LicenseService(db, cloud: cloud, now: () => now).evaluate();

      // أوفلاين ثلاثة أيام (ضمن السماح 30) ⇒ يعمل.
      final off = LicenseService(
        db,
        cloud: _Cloud(const {}, fail: true),
        now: () => now.add(const Duration(days: 3)),
      );
      expect((await off.evaluate()).allowed, isTrue);

      // عاد الاتصال والحقبة ارتفعت أثناء غيابه ⇒ خروج.
      cloud.payload = _payload(graceDays: 30, epoch: 6, serverTime: now);
      final back = LicenseService(
        db,
        cloud: cloud,
        now: () => now.add(const Duration(days: 3, hours: 1)),
      );
      expect((await back.evaluate()).result,
          LicenseGateResult.sessionRevoked);
    });

    test('نفس الحقبة ⇒ لا إبطال (لا خروجٌ زائف)', () async {
      final now = DateTime(2026, 8, 1, 12);
      final cloud = _Cloud(_payload(graceDays: 7, epoch: 3, serverTime: now));
      await LicenseService(db, cloud: cloud, now: () => now).evaluate();
      final again = await LicenseService(db, cloud: cloud, now: () => now)
          .evaluate();
      expect(again.allowed, isTrue);
    });

    test('خادمٌ لا يرسل الحقبة ⇒ لا حكم (توافقٌ خلفي)', () async {
      final now = DateTime(2026, 8, 1, 12);
      final p = _payload(graceDays: 7, serverTime: now)..remove('session_epoch');
      final r = await LicenseService(db, cloud: _Cloud(p), now: () => now)
          .evaluate();
      expect(r.allowed, isTrue);
    });
  });

  group('م194/٣ — الخانات: الحدّ الحالي هو المرجع دائماً', () {
    test('5 عيادات وخطة 5 ⇒ كلها نشطة ولا خانات ولا نافذة', () {
      _seedClinics(db, maxClinics: 5,
          clinics: ['أ', 'ب', 'ج', 'د', 'هـ']);
      final a = clinicAccessOf(db);
      expect(a.effectiveActive.length, 5);
      expect(a.remainingSlots, 0);
      expect(a.needsPick, isFalse);
      expect(a.readonlyClinics, isEmpty);
    });

    test('5 عيادات وخطة 3 بلا اختيار ⇒ نافذة إلزامية', () {
      _seedClinics(db, maxClinics: 3,
          clinics: ['أ', 'ب', 'ج', 'د', 'هـ']);
      expect(clinicAccessOf(db).needsPick, isTrue);
    });

    test('5 عيادات وخطة 3 مع اختيار 3 ⇒ لا نافذة والزائد قراءة-فقط', () {
      _seedClinics(db, maxClinics: 3, active: ['أ', 'ب', 'ج'],
          clinics: ['أ', 'ب', 'ج', 'د', 'هـ']);
      final a = clinicAccessOf(db);
      expect(a.needsPick, isFalse);
      expect(a.remainingSlots, 0);
      expect(a.readonlyClinics, {'د', 'هـ'});
    });

    test('بلاغ المالك: 1 ← 3 مع نشطةٍ واحدة ⇒ نافذة تُفتح وخانتان حرّتان',
        () {
      // خُفِّض إلى 1 فاختار «أ»، ثم رُقّي إلى 3: يجب ألا يبقى عالقاً.
      _seedClinics(db, maxClinics: 3, active: ['أ'],
          clinics: ['أ', 'ب', 'ج', 'د', 'هـ']);
      final a = clinicAccessOf(db);
      expect(a.remainingSlots, 2, reason: '3 − 1 نشطة = خانتان');
      expect(a.needsPick, isTrue, reason: 'خاناتٌ حرّة وعياداتٌ تنتظر');
      expect(a.inactiveClinics, ['ب', 'ج', 'د', 'هـ']);
    });

    test('1 ← 5 مع نشطةٍ واحدة ⇒ أربع خانات حرّة', () {
      _seedClinics(db, maxClinics: 5, active: ['أ'],
          clinics: ['أ', 'ب', 'ج', 'د', 'هـ']);
      final a = clinicAccessOf(db);
      expect(a.remainingSlots, 4);
      expect(a.needsPick, isTrue);
    });

    test('عيادتان وخطة 3 ⇒ خانةٌ حرّة وإمكانية إضافة', () {
      _seedClinics(db, maxClinics: 3, clinics: ['أ', 'ب']);
      final a = clinicAccessOf(db);
      expect(a.effectiveActive.length, 2);
      expect(a.remainingSlots, 1);
      expect(a.canAddClinic, isTrue);
      expect(a.needsPick, isFalse,
          reason: 'لا عيادةَ غير نشطة تنتظر — الإضافة اختيارٌ لا إلزام');
    });

    test('صفر عيادات وخطة 5 ⇒ خمس خانات وإمكانية إضافة', () {
      _seedClinics(db, maxClinics: 5, clinics: const []);
      final a = clinicAccessOf(db);
      expect(a.remainingSlots, 5);
      expect(a.canAddClinic, isTrue);
    });

    test('الوصول للحد ⇒ لا إضافة بعده', () {
      _seedClinics(db, maxClinics: 2, clinics: ['أ', 'ب']);
      final a = clinicAccessOf(db);
      expect(a.remainingSlots, 0);
      expect(a.canAddClinic, isFalse);
    });

    test('سلسلة 1 ← 5 ← 1 ← 3 لا تُخلّف حداً عالقاً', () {
      const all = ['أ', 'ب', 'ج', 'د', 'هـ'];
      // خطة 1 واختيار «أ».
      _seedClinics(db, maxClinics: 1, active: ['أ'], clinics: all);
      expect(clinicAccessOf(db).remainingSlots, 0);
      // ترقية إلى 5 — القائمة القديمة لا تحبسه.
      _seedClinics(db, maxClinics: 5, active: ['أ'], clinics: all);
      var a = clinicAccessOf(db);
      expect(a.remainingSlots, 4);
      expect(a.needsPick, isTrue);
      // تخفيض إلى 1 مجدداً.
      _seedClinics(db, maxClinics: 1, active: ['أ'], clinics: all);
      a = clinicAccessOf(db);
      expect(a.remainingSlots, 0);
      expect(a.readonlyClinics.length, 4);
      // ثم 3: يفتح خانتين فوراً.
      _seedClinics(db, maxClinics: 3, active: ['أ'], clinics: all);
      a = clinicAccessOf(db);
      expect(a.remainingSlots, 2);
      expect(a.needsPick, isTrue);
    });

    test('بلا حدّ (0) ⇒ لا قيود ولا خانات ولا نافذة', () {
      _seedClinics(db, maxClinics: 0, clinics: ['أ', 'ب', 'ج']);
      final a = clinicAccessOf(db);
      expect(a.needsPick, isFalse);
      expect(a.canAddClinic, isTrue);
      expect(a.readonlyClinics, isEmpty);
    });
  });
}
