// م192/أ — اختبارات مسار الأجهزة في العميل (النسختان: هاتف + سطح مكتب).
//
//  تحرس ثلاثة قرارات:
//   ١) بذرة device_id: قاعدةٌ جديدة تستأنف المعرّف من الملف الجانبي
//      الناجي من المسح المصنعي — فلا معرّف جديد بعد كل خروجٍ مصنعي.
//   ٢) device_id ضمن kNonSensitiveMetaKeys — فمسحُ metadata الانتقائي
//      (سطح المكتب) لا يمحوه.
//   ٣) (أُلغي في م346) كان تسجيلُ الخروج يحرّر مقعد الجهاز على الخادم
//      (release_my_device). قرارُ المالك 2026-09-04: المقاعدُ لا تتحرّر إلا
//      من لوحة التحكم — والحارسُ المعاكس في m346_device_seats_test.dart.

import 'package:flutter_test/flutter_test.dart';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/db/bootstrap.dart' show openBootstrappedDb;
import 'package:dental_clinic_flutter/features/desktop/security/factory_reset.dart'
    show kNonSensitiveMetaKeys;

import 'dart:io';

void main() {
  group('م192/أ — بذرة معرّف التنصيب', () {
    test('قاعدة جديدة مع بذرة ⇒ تعتمد البذرة وتخزّنها في metadata', () {
      final db = openBootstrappedDb(':memory:');
      final local = LocalDb.fromDatabase(db);
      // fromDatabase بلا بذرة — يولّد معرّفاً. الآن قاعدة أخرى ببذرة:
      final db2 = openBootstrappedDb(':memory:');
      addTearDown(db2.close);
      addTearDown(local.db.close);
      // LocalDb.open يحتاج ملفاً — نحاكي المنطق عبر open على ملف مؤقت.
      final dir = Directory.systemTemp.createTempSync('m192a');
      addTearDown(() => dir.deleteSync(recursive: true));
      final seeded = LocalDb.open(
        '${dir.path}/t.db',
        deviceIdSeed: 'dSEEDED123',
      );
      addTearDown(seeded.db.close);
      expect(seeded.deviceId, 'dSEEDED123');
      final row = seeded.db.select(
        "SELECT value FROM metadata WHERE key = 'device_id'",
      );
      expect(row.first['value'], 'dSEEDED123');
    });

    test('معرّف موجود في metadata يغلب البذرة (لا استبدال لجهازٍ حي)', () {
      final dir = Directory.systemTemp.createTempSync('m192b');
      addTearDown(() => dir.deleteSync(recursive: true));
      final first = LocalDb.open('${dir.path}/t.db');
      final original = first.deviceId;
      first.db.close();
      final reopened = LocalDb.open(
        '${dir.path}/t.db',
        deviceIdSeed: 'dSHOULD_NOT_WIN',
      );
      addTearDown(reopened.db.close);
      expect(reopened.deviceId, original);
    });

    test('بذرة فارغة/null ⇒ توليدٌ عشوائي كما كان', () {
      final dir = Directory.systemTemp.createTempSync('m192c');
      addTearDown(() => dir.deleteSync(recursive: true));
      final local = LocalDb.open('${dir.path}/t.db', deviceIdSeed: '  ');
      addTearDown(local.db.close);
      expect(local.deviceId, isNotEmpty);
      expect(local.deviceId.startsWith('d'), isTrue);
    });
  });

  group('م192/أ — المسح المصنعي يبقي معرّف التنصيب', () {
    test('device_id ضمن kNonSensitiveMetaKeys', () {
      expect(kNonSensitiveMetaKeys, contains('device_id'));
    });

    test('مسح metadata الانتقائي (مسار المسح المصنعي) يبقي device_id', () {
      final db = openBootstrappedDb(':memory:');
      addTearDown(db.close);
      final local = LocalDb.fromDatabase(db);
      final id = local.deviceId;
      // نفس عبارة factory_reset حرفياً:
      final keep = kNonSensitiveMetaKeys.map((k) => "'$k'").join(',');
      db.execute('DELETE FROM metadata WHERE key NOT IN ($keep)');
      final row = db.select(
        "SELECT value FROM metadata WHERE key = 'device_id'",
      );
      expect(row, isNotEmpty, reason: 'device_id يجب أن ينجو من المسح');
      expect(row.first['value'], id);
    });
  });
}
