/// اختبار م418 — حذف المريض: الصور تُحذف فعلياً + رقم المحذوف يُحرَّر.
///
/// الجذران المقيسان على المصدر:
///  ١) deletePatientData يحذف صف الأشعة (repos.xrays.delete = شاهد قبر) لكنه
///     لا يحذف ملف الصورة من قرص الجهاز — ذلك يحدث في XrayStore.deleteXray
///     الذي لا يُستدعى من مسار حذف المريض. فتبقى الصور رغم أن التنبيه يعد
///     بشمولها.
///  ٢) fileCodeTaken يقرأ بلا شرط _deleted=0 — فيحجز رقم ملفٍّ محذوفٍ للأبد
///     فلا يُضاف ملف جديد برقمه.
library;

import 'dart:io';
import 'package:dental_clinic_flutter/data/audit/recycle_bin.dart';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/file_code.dart'
    show SetFileCodeOutcome;
import 'package:dental_clinic_flutter/features/patients/profile_actions.dart'
    show deletePatientData;
import 'package:dental_clinic_flutter/features/xrays/storage_meter.dart'
    show StorageMeter;
import 'package:dental_clinic_flutter/features/xrays/xray_store.dart'
    show XrayStore;
import 'package:image/image.dart' as img;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'staff_test_session.dart' show staffAdminSession;

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('m418_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  ProviderContainer container() => ProviderContainer(
    overrides: [staffAdminSession(), dbDirProvider.overrideWithValue(tmp.path)],
  );

  group('م418/أ — حذف المريض يحذف ملف الصورة الفعلي', () {
    test('🔴 شاهد سالب: الملف يجب أن يُحذف من القرص مع الصف', () async {
      final c = container();
      addTearDown(c.dispose);
      final repos = c.read(reposProvider);
      final db = repos.db;
      final meter = StorageMeter(db);
      // مخزن صور حقيقي على قرص الاختبار المؤقت.
      final store = XrayStore(repos: repos, baseDir: tmp.path, uid: 'test-uid');
      // مريض + صورة أشعة مرتبطة به.
      repos.patients.upsertLocal({
        'id': 'p:911111111:سالم',
        'patient_id': 'p:911111111:سالم',
        'name': 'سالم',
        'phone': '0911111111',
        'clinic': 'ع1',
      });
      // صورة PNG حقيقية صغيرة — compressXray يقرأها (توأم m142/m4c).
      final im = img.Image(width: 60, height: 40);
      img.fill(im, color: img.ColorRgb8(200, 30, 30));
      final bytes = img.encodePng(im);
      // phone يختم patient_id الهوياتي على الصف (م-عزل الهوية).
      final added = store.ingest(
        'سالم',
        'x1.png',
        bytes,
        clinic: 'ع1',
        phone: '0911111111',
      );
      final xkey = added.key;
      final original = store.fileBytes(xkey);
      repos.settings.set('app.config', {
        'patientMedical': {
          'سالم': {'note': 'test'},
        },
      });
      expect(xkey, isNotEmpty, reason: 'الصورة أُدخلت بمفتاح');
      // الملف الفعلي موجود على القرص قبل الحذف.
      final vaultDir = Directory('${tmp.path}/xray_images');
      final fileBefore =
          vaultDir.existsSync() &&
          vaultDir.listSync().any((f) => f.path.contains('x1.png'));
      expect(fileBefore, isTrue, reason: 'الصورة كُتبت على القرص');

      // حذف المريض — يجب أن يحذف الملف الفعلي أيضاً.
      deletePatientData(
        repos,
        repos.settings.assembledConfig(),
        name: 'سالم',
        patientId: 'p:911111111:سالم',
        clinic: 'ع1',
        db: db,
        meter: meter,
        xrayStore: store, // م418 — يحذف ملف الصورة الفعلي مع صفها
      );
      expect(repos.xrays.getAll(), isEmpty, reason: 'صف الأشعة حُذف');
      // 🔴 الجذر: ملف الصورة يجب أن يُمحى من القرص لا أن يبقى.
      final remains =
          vaultDir.existsSync() &&
          vaultDir
              .listSync()
              .where((f) => f.path.contains('x1.png'))
              .isNotEmpty;
      expect(
        remains,
        isFalse,
        reason:
            '🔴 ملف الصورة بقي على القرص بعد حذف المريض — التنبيه يعد '
            'بشمول الصور لكنها لا تُحذف بالحقيقة',
      );
      final trash = RecycledGroup.page(db).single;
      expect(trash.table, 'patients');
      expect(trash.hasImages, true);
      expect(() => trash.restore(repos), throwsStateError);
      expect(repos.patients.getAll(), isEmpty);
      trash.restore(
        repos,
        writeImage: (source, bytes, thumb) {
          expect(bytes, original);
          const key = 'xray/test-uid/new/restored.jpg';
          store.writeFileBytes(key, bytes);
          return key;
        },
      );
      expect(repos.patients.getAll().single['name'], 'سالم');
      expect(repos.xrays.getAll().single['id'], isNot(xkey));
      expect(
        repos.xrays.getPendingUploads().single['upload_status'],
        'pending',
      );
      expect(repos.settings.assembledConfig()['patientMedical'], {
        'سالم': {'note': 'test'},
      });
      expect(() => trash.restore(repos), throwsStateError);
      expect(
        db.query("select * from sync_meta where key glob 'local.trash.*'"),
        isEmpty,
      );
    });
  });

  group('م418/ب — رقم الملف المحذوف يُحرَّر لملف جديد', () {
    test('🔴 شاهد سالب: fileCodeTaken يستثني المحذوف', () {
      final c = container();
      addTearDown(c.dispose);
      final repos = c.read(reposProvider);
      repos.patients.upsertLocal({
        'id': 'p:911111111:سالم',
        'patient_id': 'p:911111111:سالم',
        'name': 'سالم',
        'phone': '0911111111',
        'clinic': 'ع1',
        'file_code': '102AB',
      });
      repos.patients.delete('p:911111111:سالم');
      expect(
        repos.patients.getById('p:911111111:سالم'),
        isNull,
        reason: 'الملف حُذف',
      );
      // م418 — «حرّر مع تحذير صريح»: الرقم المحذوف حرٌّ للبحث (fileCodeTaken
      // يستثني المحذوف)، والكتابة تعيد freedFromDeleted ليعرض التحذير.
      expect(
        repos.patients.fileCodeTaken('102AB'),
        isFalse,
        reason: '🔴 رقم الملف المحذوف يُحرَّر للبحث — يمكن إضافة ملف جديد به',
      );
      // والكتابة تُبلّغ «حرِّر من محذوف» ليعرض المنادي التحذير الصريح.
      repos.patients.upsertLocal({
        'id': 'p:922222222:هبة',
        'patient_id': 'p:922222222:هبة',
        'name': 'هبة',
        'phone': '0922222222',
        'clinic': 'ع1',
      });
      final out = repos.patients.setFileCodeManually(
        'p:922222222:هبة',
        '102AB',
      );
      expect(
        out,
        SetFileCodeOutcome.freedFromDeleted,
        reason: 'الكتابة نجحت لكنها تُبلّغ التحرير من محذوف — يُعرض التحذير',
      );
      expect(
        '${repos.patients.getById('p:922222222:هبة')!['file_code']}',
        '102AB',
        reason: 'الملف الجديد كتب الرقم المحرَّر فعلاً',
      );
    });
  });
}
