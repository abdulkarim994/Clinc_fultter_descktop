/// م197 — بلاغ المالك: «في كتير صور قديمة لكن مساحة التخزين عم تطلع آخر شي
/// رفعتهم مو كل صور المرفوعة بالحساب».
///
///  الجذر المقيس: عدّاد المساحة كان يقوم على **خريطةٍ محلية للجهاز**
///  (`xray.storage.sizes`) و`report_my_storage` كتابةٌ مطلقة على الخادم.
///  فجهازٌ جديد (أو تنصيبٌ جديد) يبدأ بخريطةٍ فارغة، وأولُ تبليغٍ منه
///  **يدهس** رقم الحساب ويستبدله بمجموع ما رفعه هو وحده — أي «آخر شي
///  رفعته» حرفياً، لا كل صور الحساب. القياس على الإنتاج أكّده: 81 صفَّ
///  أشعة في الحساب مقابل `file_count = 4` و`used_bytes = 724,780`.
///
///  العلاج بشقّين متلازمين:
///   • الخادم: `storage_by_device` يجمع مساهمة كل جهاز، و`storage_recount`
///     يعيد العدّ من **صفوف** الأشعة، والرقم النهائي هو الأكبر بينهما.
///   • العميل: الصفوف تحمل حجمها (`data.bytes`) فتتزامن إلى كل جهاز، وصار
///     `usedBytes = max(قياس الأجهزة، حقيقة الصفوف)`، والتبليغ يرسل
///     **مساهمتنا وحدها** لا مجموع الحساب.
///
///  هذه الاختبارات تحرس الشقّ العميل: أن جهازاً جديداً يرى كل صور الحساب،
///  وأن تبليغه لا يمحو مساهمة غيره، وأن التقدير يتقلّص أمام اليقين.
library;

import 'dart:convert';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/xrays_repository.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart'
    show StorageTransport;
import 'package:dental_clinic_flutter/features/xrays/storage_meter.dart';
import 'package:flutter_test/flutter_test.dart';

/// خادمٌ مزيّف يحاكي عقد م197: يجمع مساهمات الأجهزة ولا يدهسها.
class _Cloud implements StorageTransport {
  _Cloud({required this.quota});
  int quota;

  /// مساهمة كل جهاز على حدة — نظير جدول `storage_by_device`.
  final byDevice = <String, int>{};

  /// إعادة عدّ الصفوف كما يحسبها الخادم (تُضبط في الاختبار).
  int recount = 0;

  /// آخر ما بلّغه جهازنا (لتأكيد أنه مساهمتُه لا مجموع الحساب).
  final reports = <int>[];

  int get deviceSum =>
      byDevice.values.fold(0, (a, b) => a + b);

  int get used => deviceSum > recount ? deviceSum : recount;

  @override
  Future<Map<String, Object?>> getMyStorage({String? deviceId}) async => {
        'used_bytes': used,
        'file_count': 0,
        'quota_bytes': quota,
      };

  @override
  Future<Map<String, Object?>> reportMyStorage(
    int u,
    int f, {
    String? deviceId,
  }) async {
    reports.add(u);
    byDevice['this'] = u; // مساهمتنا وحدها تُستبدل — لا مساهمة الغير
    return {'used_bytes': used, 'file_count': f, 'quota_bytes': quota};
  }
}

/// يزرع صفَّ أشعة كما يصل من المزامنة، مع حجمٍ أو بدونه.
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

  group('م197/١ — حقيقة الصفوف ترى كل صور الحساب', () {
    test('جهازٌ نظيف بخريطةٍ فارغة يرى مجموع صفوف الحساب كله', () {
      // 20 صورةً وصلت من المزامنة، وخريطة هذا الجهاز فارغة تماماً.
      for (var i = 0; i < 20; i++) {
        _seedRow(db, 'k$i', bytes: 200 * 1024);
      }
      final m = StorageMeter(db);
      expect(m.rowsFileCount, 20);
      expect(m.usedBytes, 20 * 200 * 1024,
          reason: 'الخريطة المحلية فارغة — الصفوف وحدها هي التي أنقذت الرقم');
      expect(m.fileCount, 20);
    });

    test('العطل المُبلَّغ حرفياً: آخرُ ما رُفع لا يمحو ما سبق', () {
      // 17 صورةً قديمة في الحساب، ثم رفعنا 3 من هذا الجهاز.
      for (var i = 0; i < 17; i++) {
        _seedRow(db, 'old$i', bytes: 100 * 1024);
      }
      final m = StorageMeter(db);
      for (var i = 0; i < 3; i++) {
        _seedRow(db, 'new$i', bytes: 100 * 1024);
        m.addUpload('new$i', 100 * 1024);
      }
      // قبل م197 كان الرقم = مجموع الخريطة المحلية = 3 صور فقط.
      expect(m.usedBytes, 20 * 100 * 1024,
          reason: 'العشرون كلها — لا الثلاث الأخيرة');
      expect(m.usedBytes, greaterThan(3 * 100 * 1024));
    });

    test('الصف المحذوف لا يُحسب — الحذف ينزل فوراً', () {
      _seedRow(db, 'a', bytes: 500 * 1024);
      _seedRow(db, 'b', bytes: 500 * 1024);
      final m = StorageMeter(db);
      expect(m.usedBytes, 2 * 500 * 1024);
      _seedRow(db, 'b', bytes: 500 * 1024, deleted: true);
      expect(m.usedBytes, 500 * 1024);
      expect(m.rowsFileCount, 1);
    });
  });

  group('م197/٢ — تقدير الصفوف القديمة بمتوسط الحساب', () {
    test('صفوفٌ بلا حجم تُقدَّر بمتوسط ما نعرفه، لا تُهمَل', () {
      // أربعُ صورٍ معروفة بمتوسط 200ك.ب، وستٌّ قديمة بلا حجم.
      for (var i = 0; i < 4; i++) {
        _seedRow(db, 'known$i', bytes: 200 * 1024);
      }
      for (var i = 0; i < 6; i++) {
        _seedRow(db, 'old$i');
      }
      final m = StorageMeter(db);
      final t = m.rowsTruth;
      expect(t.known, 4);
      expect(t.unknown, 6);
      expect(m.unsizedFiles, 6);
      expect(t.exact, 4 * 200 * 1024);
      expect(t.estimated, 6 * 200 * 1024, reason: 'متوسط الحساب نفسه');
      expect(m.usedBytes, 10 * 200 * 1024);
      expect(m.fileCount, 10, reason: 'العدد يشمل القديمة أيضاً');
    });

    test('التقدير يتقلّص أمام اليقين مع كل حجمٍ يُسجَّل', () {
      _seedRow(db, 'known0', bytes: 200 * 1024);
      for (var i = 0; i < 3; i++) {
        _seedRow(db, 'old$i');
      }
      final m = StorageMeter(db);
      expect(m.unsizedFiles, 3);
      final before = m.rowsTruth.estimated;
      XraysRepository(db).setBytes('old0', 200 * 1024);
      expect(m.unsizedFiles, 2);
      expect(m.rowsTruth.estimated, lessThan(before));
      expect(m.rowsTruth.exact, 2 * 200 * 1024);
      expect(m.usedBytes, 4 * 200 * 1024, reason: 'المجموع ثابت — تحوّل يقيناً');
    });

    test('بلا أي حجمٍ معروف لا يُختلق تقدير من الهواء', () {
      for (var i = 0; i < 5; i++) {
        _seedRow(db, 'old$i');
      }
      final m = StorageMeter(db);
      expect(m.rowsTruth.estimated, 0);
      expect(m.rowsTruth.bytes, 0);
      expect(m.rowsFileCount, 5, reason: 'العدد معروف وإن غاب الحجم');
    });
  });

  group('م197/٣ — التبليغ لا يمحو مساهمة الأجهزة الأخرى', () {
    test('نبلّغ مساهمتنا وحدها، فيبقى نصيب الغير على الخادم', () async {
      final cloud = _Cloud(quota: 100 * 1024 * 1024);
      // جهازٌ آخر رفع 5م.ب سابقاً.
      cloud.byDevice['other'] = 5 * 1024 * 1024;
      final m = StorageMeter(db, cloud: cloud);
      await m.refreshQuota();

      // نرفع صورتين من جهازنا (صفٌّ + خريطة).
      for (var i = 0; i < 2; i++) {
        _seedRow(db, 'mine$i', bytes: 1024 * 1024);
        m.addUpload('mine$i', 1024 * 1024);
      }
      await m.reportUp();

      expect(cloud.reports.single, 2 * 1024 * 1024,
          reason: 'مساهمتنا وحدها — تبليغُ المجموع الكامل يضاعف الرقم');
      expect(cloud.byDevice['other'], 5 * 1024 * 1024, reason: 'لم تُمحَ');
      expect(cloud.used, 7 * 1024 * 1024, reason: 'الخادم يجمع الجهازين');
    });

    test('جهازان يبلّغان فلا يتضاعف الحساب', () async {
      final cloud = _Cloud(quota: 100 * 1024 * 1024);
      // صفوفٌ مشتركة: أربعُ صور بمليونٍ لكل منها في الحساب كله.
      for (var i = 0; i < 4; i++) {
        _seedRow(db, 'k$i', bytes: 1024 * 1024);
      }
      cloud.recount = 4 * 1024 * 1024;

      final m = StorageMeter(db, cloud: cloud);
      // جهازنا رفع اثنتين منها فقط.
      m.addUpload('k0', 1024 * 1024);
      m.addUpload('k1', 1024 * 1024);
      await m.reportUp();
      // والجهاز الآخر بلّغ نصيبه.
      cloud.byDevice['other'] = 2 * 1024 * 1024;

      expect(cloud.used, 4 * 1024 * 1024,
          reason: 'أربعٌ لا ثمانٍ — لا احتساب مزدوج');
      await m.refreshQuota();
      expect(m.usedBytes, 4 * 1024 * 1024);
    });

    test('حسابٌ ممتلئ يظهر ممتلئاً على جهازٍ نظيف بلا صفوفٍ بعد', () async {
      final cloud = _Cloud(quota: 10 * 1024 * 1024);
      cloud.byDevice['other'] = 10 * 1024 * 1024;
      final m = StorageMeter(db, cloud: cloud);
      await m.refreshQuota();
      expect(m.usedBytes, 10 * 1024 * 1024);
      expect(m.check(1).allowed, isFalse,
          reason: 'خاصية م136 محفوظة — لا يُفتح الرفع لحسابٍ ممتلئ');
    });
  });

  group('م197/٤ — كتابة الحجم في الصف', () {
    test('setBytes تُدمج ولا تمحو مفاتيح كتلة data القائمة', () {
      db.execute(
        'INSERT INTO xrays(id, patient_name, file_key, upload_status, '
        "created_at, data, _deleted, _mod) VALUES (?,?,?,'uploaded',?,?,0,?)",
        [
          'x1',
          'مريض',
          'x1',
          DateTime.now().toIso8601String(),
          jsonEncode({'note': 'ملاحظة', 'tooth': 36}),
          1,
        ],
      );
      XraysRepository(db).setBytes('x1', 123456);
      final row = db.queryFirst('SELECT data FROM xrays WHERE id = ?', ['x1']);
      final blob = jsonDecode('${row!['data']}') as Map;
      expect(blob['bytes'], 123456);
      expect(blob['note'], 'ملاحظة', reason: 'حقلٌ قائم لم يُفقد');
      expect(blob['tooth'], 36);
    });

    test('addXray تحمل الحجم، وmarkUploaded تصحّحه بحجم ما رُفع فعلاً', () {
      final repo = XraysRepository(db);
      repo.addXray('مريض', 'k1', bytes: 111);
      final m = StorageMeter(db);
      expect(m.rowsTruth.exact, 111);
      repo.markUploaded('k1', checksum: 'abc', bytes: 222);
      expect(m.rowsTruth.exact, 222, reason: 'حجم المرفوع يغلب حجم الالتقاط');
      final row = db.queryFirst(
        'SELECT _dirty FROM xrays WHERE id = ?',
        ['k1'],
      );
      expect(row!['_dirty'], 1, reason: 'يُدفَع فيصل الحجم للخادم');
    });

    test('حجمٌ مكرر لا يُنتج كتابةً ولا نبضةَ مزامنة عبثية', () {
      final repo = XraysRepository(db);
      repo.addXray('مريض', 'k1', bytes: 500);
      db.execute('UPDATE xrays SET _dirty = 0 WHERE id = ?', ['k1']);
      repo.setBytes('k1', 500);
      final row = db.queryFirst(
        'SELECT _dirty FROM xrays WHERE id = ?',
        ['k1'],
      );
      expect(row!['_dirty'], 0, reason: 'لا كتابة ⇒ لا دفعٌ لا داعي له');
      repo.setBytes('k1', 0);
      expect(StorageMeter(db).rowsTruth.exact, 500,
          reason: 'صفرٌ لا يمحو حجماً معروفاً');
    });
  });
}
