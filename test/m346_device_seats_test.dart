/// م346 — 🔴 **مقاعدُ الأجهزة بهوية الجهاز الفيزيائيّ — والتحريرُ من اللوحة فقط**
///
/// ## بلاغُ المالك (2026-09-04)
///
/// «لو ثبتت التطبيق على جهازين ورجعت حذفته وثبته أو سجلت خروج من واحد ورجعت
/// دخلت من جديد عم يحسب حساب جهاز تالت … تعتبر نفس الأجهزة ولا قبل غيرها
/// حتى يتم إعادة التعيين من لوحة التحكم».
///
/// ## القياسُ قبل التغيير
///
/// * هويةُ المقعد = `device_id` لكلِّ تنصيب (يموت مع الحذف).
/// * `AuthController.logout` ينادي `release_my_device` فيتحرّر المقعد.
/// * الخادمُ يستصلح الخامل بعد 30 يوماً.
/// * شاهدُ الخادم (witness_0090.sql) **سقط** قبل الهجرة عند «إعادةُ التثبيت
///   استهلكت مقعداً — block=true count=2» ومرّ بعدها.
///
/// ## ما يحرسه هذا الملف (جانبُ العميل)
///
/// §أ `HardwareId.seatId`: حتميّ، مقيَّدٌ بالحساب، ولا شيءَ بلا بصمة.
/// §ب حمولةُ `verify_license` تحمل `hw_id` حين تتوافر البصمة، وتُسقطه حين لا.
/// §ج الخروجُ **لا** ينادي `releaseDevice` (شاهدٌ تشغيليٌّ + حارسُ مصدر).
/// §د القناةُ الأصلية: الاسمان في `MainActivity.kt` يطابقان ثوابتَ Dart،
///    والنصُّ الإرشاديُّ لا يعِد بـ«إزالة جهاز» من داخل التطبيق.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/device/hardware_id.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart'
    show FakeSyncServer;
import 'package:dental_clinic_flutter/data/sync/transport.dart'
    show LicenseTransport, SyncTransport;
import 'package:dental_clinic_flutter/features/auth/license_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'staff_test_session.dart' show staffAdminSession;

/// مزوّرُ رخصةٍ يلتقط حمولةَ الجهاز ويعدّ نداءات التحرير.
class _Cloud extends FakeSyncServer implements LicenseTransport {
  Map<String, Object?>? lastDevice;
  final released = <String>[];

  @override
  Future<Map<String, Object?>> verifyLicense(Map<String, Object?> d) async {
    lastDevice = Map<String, Object?>.from(d);
    return {'enforce': false, 'status': 'active'};
  }

  @override
  Future<Map<String, Object?>> activateCode(
    String c,
    Map<String, Object?> d,
  ) async => {'enforce': false, 'status': 'active'};

  @override
  Future<Map<String, Object?>> getMySubscription() async => const {};

  @override
  Future<List<Map<String, Object?>>> listPublicPlans() async => const [];

  @override
  Future<Map<String, Object?>> setActiveClinics(List<String> c) async =>
      const {};

  @override
  Future<bool> releaseDevice(String id) async {
    released.add(id);
    return true;
  }
}

String _src(String rel) => File(rel).readAsStringSync();

void main() {
  tearDown(() => HardwareId.debugOverride(null));

  group('م346/أ — هويةُ المقعد', () {
    test('🔴 حتميّةٌ ومقيَّدةٌ بالحساب', () {
      final a = HardwareId.seatId('u-1', raw: 'RAW-DEVICE');
      final b = HardwareId.seatId('u-1', raw: 'RAW-DEVICE');
      final other = HardwareId.seatId('u-2', raw: 'RAW-DEVICE');
      expect(a, isNotNull);
      expect(a, b, reason: 'نفسُ (البصمة، الحساب) ⇒ نفسُ المقعد دائماً');
      expect(a, isNot(other), reason: 'حسابٌ آخر على الجهاز نفسِه ⇒ مقعدٌ آخر');
      expect(a!.length, 25);
      expect(a.startsWith('h'), isTrue);
      expect(
        a.contains('RAW'),
        isFalse,
        reason: 'البصمةُ الخام لا تُغادر الجهاز',
      );
    });

    test('🔴 بلا بصمةٍ ⇒ لا هوية (لا قيمةٌ مُختلَقة)', () {
      expect(HardwareId.seatId('u-1', raw: ''), isNull);
      expect(HardwareId.seatId('u-1', raw: '   '), isNull);
      HardwareId.debugOverride(null);
      expect(HardwareId.seatId('u-1'), isNull);
    });

    test('حسابٌ فارغٌ يُعامَل كـanon — لا تتبدّل الهويةُ بين null و""', () {
      expect(
        HardwareId.seatId(null, raw: 'R'),
        HardwareId.seatId('', raw: 'R'),
      );
      expect(
        HardwareId.seatId(null, raw: 'R'),
        HardwareId.seatId('anon', raw: 'R'),
      );
    });
  });

  group('م346/ب — حمولةُ verify_license', () {
    late LocalDb db;
    setUp(() => db = LocalDb.open(':memory:'));
    tearDown(() => db.close());

    test('🔴 مع بصمةٍ: hw_id = seatId(الحساب) بجوار device_id', () async {
      HardwareId.debugOverride('RAW-PHONE');
      db.setOwnerUid('owner-9');
      final cloud = _Cloud();
      await LicenseService(db, cloud: cloud).evaluate();
      final d = cloud.lastDevice!;
      expect(d['device_id'], db.deviceId, reason: 'معرّفُ التنصيب يبقى كما هو');
      expect(
        d['hw_id'],
        HardwareId.seatId('owner-9'),
        reason: '🔴 لا hw_id في الحمولة — الخادمُ لا يستطيع مطابقةَ المقعد',
      );
      expect('${d['hw_id']}', isNot(contains('RAW')));
    });

    test('بلا بصمةٍ: المفتاحُ يُحذف (فشلٌ آمن — لا قيمةٌ فارغة)', () async {
      HardwareId.debugOverride(null);
      final cloud = _Cloud();
      await LicenseService(db, cloud: cloud).evaluate();
      expect(cloud.lastDevice!.containsKey('hw_id'), isFalse);
    });
  });

  group('م346/ج — الخروجُ لا يحرّر المقعد', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('m346_'));
    tearDown(() => tmp.deleteSync(recursive: true));

    test('🔴 تشغيلياً: logout لا ينادي releaseDevice', () async {
      final cloud = _Cloud();
      final c = ProviderContainer(
        overrides: [
          staffAdminSession(),
          dbDirProvider.overrideWithValue(tmp.path),
          transportProvider.overrideWithValue(cloud as SyncTransport),
        ],
      );
      addTearDown(c.dispose);
      final auth = c.read(authServiceProvider);
      await auth.register('doc@clinic.ly', 'secret12');
      await auth.login('doc@clinic.ly', 'secret12', remember: true);
      await c.read(authProvider.notifier).logout();
      expect(
        cloud.released,
        isEmpty,
        reason: '🔴 الخروجُ حرّر المقعد — فيأخذه جهازٌ آخر خلافاً لقرار المالك',
      );
    });

    test('حارسُ مصدر: جسمُ logout في AuthController خالٍ من releaseDevice', () {
      final s = _src('lib/app/providers.dart').replaceAll('\r\n', '\n');
      final start = s.indexOf('Future<void> logout() {');
      expect(start, greaterThan(0));
      final end = s.indexOf('Future<PendingCounts> syncThenCountPending', start);
      final body = s.substring(start, end);
      expect(body.contains('_endSession() async'), isTrue);
      expect(body.contains('releaseDevice('), isFalse);
      expect(body.contains('م346'), isTrue, reason: 'السببُ موثَّقٌ في موضعه');
    });
  });

  group('م346/د — القناةُ الأصلية والنصُّ', () {
    test(
      '🔴 MainActivity.kt يخدم القناةَ بالاسمَين الحرفيَّين ويقرأ ANDROID_ID',
      () {
        final kt = _src(
          'android/app/src/main/kotlin/com/dental/clinic/MainActivity.kt',
        );
        expect(kt, contains('"$kDeviceChannel"'));
        expect(kt, contains('"$kAndroidIdMethod"'));
        expect(kt, contains('Settings.Secure.ANDROID_ID'));
        expect(kt, contains('configureFlutterEngine'));
      },
    );

    test('شاشةُ «تجاوزت حدّ الأجهزة» لا تعِد بإزالة جهازٍ من داخل التطبيق', () {
      final gate = _src('lib/features/auth/post_login_gate.dart');
      expect(
        gate.contains('أزِل جهازاً'),
        isFalse,
        reason: 'لا ميزةَ كهذه في التطبيق — والمقاعدُ من الإدارة وحدها',
      );
      // (العبارةُ مقسومةٌ على سطرَين في المصدر — نفحص جزءَها المتّصل.)
      expect(gate, contains('الإدارة إعادة تعيين أجهزتك'));
    });

    test('هجرةُ 0090 موجودةٌ وتحمل القرارات الثلاثة', () {
      final sql = _src('supabase/migrations/0090_device_seats_hw_id.sql');
      expect(sql, contains('add column if not exists hw_id'));
      expect(sql, contains("'device_seat_reused'"));
      expect(
        sql.contains('device_idle_days\')::int'),
        isFalse,
        reason: 'لا استصلاحَ آلياً — الإعدادُ لم يعد يُقرأ',
      );
      final rel = sql.substring(
        sql.indexOf('function public.release_my_device'),
      );
      final relBody = rel.substring(0, rel.indexOf(r'$function$;'));
      expect(
        relBody.contains('update public.devices'),
        isFalse,
        reason: 'release_my_device بلا أثر',
      );
    });
  });
}
