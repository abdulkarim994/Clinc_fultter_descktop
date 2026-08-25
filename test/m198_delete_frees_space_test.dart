/// م198 — بلاغ المالك بالرقم: «لاحظت أنه في الحذف المتعدد لا يحذف من الجذر…
/// المساحة قبل وبعد الرفع وبعد الحذف حدثت مساحة إضافية».
///
///  اللقطات: قبل الحذف **21.0م.ب و14 صورة** ⇒ بعد حذف الأربع عشرة كلها
///  **20.7م.ب وصفر صورة**. حذفُ 14 صورة حرّر 0.3م.ب فقط.
///
///  الجذر — وهو عطلٌ من م197، أي من عملي: نصيبُ «الأجهزة الأخرى» كان
///  يُخمَّن `serverUsed − lastReported`، و`serverUsed` يُكتب بالقيمة
///  **المحسوبة محلياً** `max(الأجهزة، حقيقة الصفوف)` بينما `lastReported`
///  مساهمةُ جهازنا وحدها. فالفرقُ بينهما تقديرُ صفوفنا نحن، يُقيَّد باسم
///  غيرنا، ولا ينقص عند الحذف أبداً. القياس على الإنتاج حسمه: الخادم يقول
///  2,023,746 بايت لذلك الحساب والتطبيق يقول 20.7م.ب.
///
///  العلاج: الخادم يصدّر المكوّنات منفصلةً (`device_bytes` و
///  `my_device_bytes`) فيصير نصيبُ الغير **معلوماً** لا مقدَّراً، ويُعاد
///  حسابه من حمولةٍ حيّة في كل جلب ⇒ ينزل مع الحذف.
///
///  ويُحرَس هنا أيضاً: تمريرُ معرّف الجهاز (كان غائباً فكانت كل الأجهزة
///  تتقاسم صفَّ `legacy` الواحد — والجدول كان فارغاً تماماً على الإنتاج).
library;

import 'dart:convert';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart'
    show StorageTransport;
import 'package:dental_clinic_flutter/features/xrays/storage_meter.dart';
import 'package:flutter_test/flutter_test.dart';

/// خادمٌ مزيّف بعقد م198: مساهمةٌ لكل جهاز، وحمولةٌ **مفصَّلة**.
class _Cloud implements StorageTransport {
  _Cloud({required this.quota});
  int quota;

  /// نظير `storage_by_device`.
  final byDevice = <String, int>{};

  /// نظير `storage_recount` (يضبطه الاختبار).
  int rowsBytes = 0;

  /// ما وصل الخادمَ من معرّفات أجهزة — لإثبات أنه يُمرَّر.
  final seenDeviceIds = <String?>[];
  final reports = <int>[];

  /// هل يصرّح بالمكوّنات؟ (false = خادمٌ قديم، لاختبار التراجع)
  bool declareComponents = true;

  int get deviceSum => byDevice.values.fold(0, (a, b) => a + b);
  int get used => deviceSum > rowsBytes ? deviceSum : rowsBytes;

  Map<String, Object?> _payload(String? dev) => {
        'used_bytes': used,
        'file_count': 0,
        'quota_bytes': quota,
        if (declareComponents) ...{
          'rows_bytes': rowsBytes,
          'device_bytes': deviceSum,
          'my_device_bytes': byDevice[dev ?? ''] ?? 0,
        },
      };

  @override
  Future<Map<String, Object?>> getMyStorage({String? deviceId}) async {
    seenDeviceIds.add(deviceId);
    return _payload(deviceId);
  }

  @override
  Future<Map<String, Object?>> reportMyStorage(
    int usedBytes,
    int fileCount, {
    String? deviceId,
  }) async {
    seenDeviceIds.add(deviceId);
    reports.add(usedBytes);
    // مساهمة هذا الجهاز تُستبدل لجهازه وحده.
    byDevice[deviceId ?? 'legacy'] = usedBytes;
    return _payload(deviceId);
  }
}

void _seedRow(LocalDb db, String key, {int? bytes, bool deleted = false}) {
  db.execute(
    'INSERT OR REPLACE INTO xrays'
    '(id, patient_name, file_key, upload_status, created_at, data, '
    ' _deleted, _mod) '
    "VALUES (?, ?, ?, 'uploaded', ?, ?, ?, ?)",
    [
      key,
      'مريض',
      key,
      DateTime.now().toIso8601String(),
      bytes == null ? null : jsonEncode({'bytes': bytes}),
      deleted ? 1 : 0,
      DateTime.now().millisecondsSinceEpoch,
    ],
  );
}

void main() {
  late LocalDb db;
  setUp(() => db = LocalDb.open(':memory:'));
  tearDown(() => db.close());

  group('م198/١ — الحذف يُحرّر المساحة فعلاً (سيناريو اللقطات)', () {
    test('حذفُ كل الصور يُنزل العدّاد إلى صفر لا إلى رقمٍ عالقٍ', () async {
      final cloud = _Cloud(quota: 10 * 1024 * 1024 * 1024);
      final meter = StorageMeter(db, cloud: cloud);

      // 14 صورة، أحجامُها في الصفوف وفي خريطة هذا الجهاز (رفعٌ حقيقي).
      const per = 1536 * 1024; // ~1.5م.ب للصورة كما في اللقطات
      for (var i = 0; i < 14; i++) {
        _seedRow(db, 'k$i', bytes: per);
        meter.addUpload('k$i', per);
      }
      cloud.rowsBytes = 14 * per;
      await meter.reportUp();
      await meter.refreshQuota();
      expect(meter.usedBytes, 14 * per, reason: 'قبل الحذف: 14 صورة');
      expect(meter.fileCount, 14);

      // حذفٌ جماعي: تُسقط الصفوف وتُنقص الخريطة (كما يفعل مسار الحذف).
      for (var i = 0; i < 14; i++) {
        _seedRow(db, 'k$i', bytes: per, deleted: true);
        meter.removeKey('k$i');
      }
      cloud.rowsBytes = 0;
      await meter.reportUp();
      await meter.refreshQuota();

      // العطل المُبلَّغ: كان يبقى ~20.7م.ب بصفر صورة.
      expect(meter.usedBytes, 0,
          reason: 'حذفُ الأربع عشرة يُحرّرها كلها — لا رقمٌ عالق');
      expect(meter.fileCount, 0);
    });

    test('السقّاطة عينها: رقمٌ محسوبٌ محلياً لا يُقيَّد باسم الغير', () async {
      final cloud = _Cloud(quota: 100 * 1024 * 1024);
      final meter = StorageMeter(db, cloud: cloud);
      // صفوفٌ قديمة بلا أحجام ⇒ يقدّرها العميل، والخريطة المحلية شبه فارغة.
      for (var i = 0; i < 14; i++) {
        _seedRow(db, 'old$i');
      }
      meter.addUpload('old0', 300 * 1024); // مصدرُ المتوسط
      _seedRow(db, 'old0', bytes: 300 * 1024);
      final estimated = meter.usedBytes;
      expect(estimated, greaterThan(0), reason: 'تقديرٌ قائم قبل الحذف');

      await meter.reportUp(); // هنا كان يُحقن التقدير في «نصيب الغير»
      // حذفُ الكل.
      for (var i = 0; i < 14; i++) {
        _seedRow(db, 'old$i', deleted: true);
        meter.removeKey('old$i');
      }
      await meter.reportUp();
      expect(meter.usedBytes, 0,
          reason: 'التقديرُ المحلي لا يتحوّل إلى أرضيةٍ دائمة');
    });

    test('حذفٌ جزئي يُنقص بمقدار المحذوف بالضبط', () async {
      final cloud = _Cloud(quota: 100 * 1024 * 1024);
      final meter = StorageMeter(db, cloud: cloud);
      const per = 200 * 1024;
      for (var i = 0; i < 10; i++) {
        _seedRow(db, 'k$i', bytes: per);
        meter.addUpload('k$i', per);
      }
      cloud.rowsBytes = 10 * per;
      await meter.reportUp();
      expect(meter.usedBytes, 10 * per);

      for (var i = 0; i < 3; i++) {
        _seedRow(db, 'k$i', bytes: per, deleted: true);
        meter.removeKey('k$i');
      }
      cloud.rowsBytes = 7 * per;
      await meter.reportUp();
      expect(meter.usedBytes, 7 * per, reason: 'ثلاثٌ حُذفت ⇒ سبعٌ باقية');
    });
  });

  group('م198/٢ — نصيبُ الغير معلومٌ لا مقدَّر', () {
    test('مساهمة جهازٍ آخر تُحترَم ولا تُخلَط بتقديرنا', () async {
      final cloud = _Cloud(quota: 100 * 1024 * 1024);
      cloud.byDevice['other'] = 5 * 1024 * 1024;
      final meter = StorageMeter(db, cloud: cloud);

      const per = 1024 * 1024;
      _seedRow(db, 'mine', bytes: per);
      meter.addUpload('mine', per);
      cloud.rowsBytes = per; // صفوفُنا وحدها معروفةٌ للخادم
      await meter.reportUp();

      expect(cloud.reports.last, per, reason: 'نبلّغ مساهمتنا وحدها');
      expect(meter.usedBytes, 6 * per, reason: 'خمسةٌ لغيرنا + واحدٌ لنا');

      // وحذفُ صورتنا لا يمسّ نصيب الغير ولا يُبقي نصيبَنا.
      _seedRow(db, 'mine', bytes: per, deleted: true);
      meter.removeKey('mine');
      cloud.rowsBytes = 0;
      await meter.reportUp();
      expect(meter.usedBytes, 5 * 1024 * 1024,
          reason: 'نصيبُ الغير باقٍ ونصيبُنا تحرّر');
    });

    test('حسابٌ ممتلئ على جهازٍ نظيف يظهر ممتلئاً (خاصية م136)', () async {
      final cloud = _Cloud(quota: 10 * 1024 * 1024);
      cloud.byDevice['other'] = 10 * 1024 * 1024;
      final meter = StorageMeter(db, cloud: cloud);
      await meter.refreshQuota();
      expect(meter.usedBytes, 10 * 1024 * 1024);
      expect(meter.check(1).allowed, isFalse);
    });

    test('خادمٌ قديم لا يصرّح ⇒ التراجع القديم يعمل بلا انهيار', () async {
      final cloud = _Cloud(quota: 100 * 1024 * 1024)
        ..declareComponents = false;
      final meter = StorageMeter(db, cloud: cloud);
      const per = 512 * 1024;
      _seedRow(db, 'k0', bytes: per);
      meter.addUpload('k0', per);
      cloud.rowsBytes = per;
      await meter.reportUp();
      await meter.refreshQuota();
      expect(meter.usedBytes, per, reason: 'لا تضخيم ولا انهيار');
    });
  });

  group('م198/٣ — معرّف الجهاز يُمرَّر فعلاً', () {
    test('التبليغ والجلب يحملان معرّف هذا الجهاز', () async {
      final cloud = _Cloud(quota: 1024 * 1024);
      final meter = StorageMeter(db, cloud: cloud);
      await meter.refreshQuota();
      await meter.reportUp();
      expect(cloud.seenDeviceIds, isNotEmpty);
      expect(cloud.seenDeviceIds.every((d) => d == db.deviceId), isTrue,
          reason: 'بدونه تكتب كل الأجهزة في صفِّ legacy الواحد');
      expect(db.deviceId, isNotEmpty);
    });

    test('جهازان بمعرّفين مختلفين يتجمّعان ولا يتدهسان', () async {
      final cloud = _Cloud(quota: 100 * 1024 * 1024);
      // الجهاز الآخر بلّغ 3م.ب بمعرّفه.
      await cloud.reportMyStorage(3 * 1024 * 1024, 3, deviceId: 'dev-B');
      final meter = StorageMeter(db, cloud: cloud);
      _seedRow(db, 'mine', bytes: 1024 * 1024);
      meter.addUpload('mine', 1024 * 1024);
      await meter.reportUp();
      expect(cloud.byDevice.length, 2, reason: 'صفّان لا صفٌّ واحد');
      expect(cloud.byDevice['dev-B'], 3 * 1024 * 1024, reason: 'لم يُدهَس');
      expect(cloud.used, 4 * 1024 * 1024);
    });
  });
}
