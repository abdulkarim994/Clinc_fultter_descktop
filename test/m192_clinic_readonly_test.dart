// م192/ب — اختبارات العيادات القراءة-فقط عند تخفيض الخطة.
//
//  تحرس القرارات الأربعة:
//   ١) حسم ClinicAccess: متى يسري الوضع ومتى يُتجاهَل (ترقيةٌ تعيد الكتابة
//      تلقائياً) ومتى تُفرض نافذة الاختيار (needsPick).
//   ٢) الصدّ الفعلي في طبقة الكتابة (BaseRepository): الإنشاء والتعديل
//      والحذف تُرفض لعيادةٍ قراءة-فقط — لا إخفاء أزرار فحسب. يغطي الهاتف
//      وسطح المكتب معاً لأن كل الكتابات المحلية تمرّ من هنا.
//   ٣) كتابات المزامنة الواردة (upsert الخام) خارج الصدّ — بيانات الأجهزة
//      الأخرى تهبط دائماً.
//   ٤) اللقطة تقرأ active_clinics من features (وصولها من limits_override).

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/license/clinic_access.dart';
import 'package:dental_clinic_flutter/data/repositories/records_repository.dart';
import 'package:dental_clinic_flutter/features/auth/license_service.dart';

/// يزرع تخبئة ترخيصٍ بحدٍّ وقائمةٍ نشطة، وقائمةَ عياداتٍ في app.config.
void _seed(
  LocalDb db, {
  required int maxClinics,
  List<String>? active,
  required List<String> clinics,
}) {
  final features = <String, Object?>{
    'max_clinics': maxClinics,
    'active_clinics': ?active,
  };
  db.execute(
    "INSERT OR REPLACE INTO metadata(key, value, updated_at) "
    "VALUES ('license.cache', ?, datetime('now'))",
    [jsonEncode({'enforce': true, 'status': 'active', 'features': features})],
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

  group('م192/ب — حسم ClinicAccess', () {
    test('ضمن الحد ⇒ لا قراءة-فقط ولا نافذة', () {
      _seed(db, maxClinics: 5, clinics: ['أ', 'ب', 'ج']);
      final a = clinicAccessOf(db);
      expect(a.overLimit, isFalse);
      expect(a.needsPick, isFalse);
      expect(a.readonlyClinics, isEmpty);
    });

    test('فوق الحد بلا قائمة ⇒ نافذة إلزامية (needsPick)', () {
      _seed(db, maxClinics: 1, clinics: ['أ', 'ب', 'ج']);
      final a = clinicAccessOf(db);
      expect(a.overLimit, isTrue);
      expect(a.needsPick, isTrue);
      // 🔴 م318 — **قرارٌ انعكس ببلاغِ المالك**. كان: «قبل الاختيار لا
      // نعرف مَن النشطة ⇒ لا حجب». وأثرُه الحقيقيُّ أنّ **عطلاً في
      // البيانات يُلغي حدَّ الاشتراك**: إعادةُ تسميةِ عيادةٍ نشطة تُبطل
      // القائمةَ فتصير كلُّ العيادات مكتوبةً على خطةِ واحدة.
      //
      // والقاعدةُ الآن: أوّلُ `max` بترتيبِ الحساب نشطةٌ مؤقتاً ⇒ العددُ
      // المكتوبُ فيه **لا يتجاوز ما دُفع أبداً**، ولا تُشلُّ العيادةُ
      // كلُّها (وحفظُ الاختيار يتطلّب اتصالاً، فالإغلاقُ الكاملُ كان
      // سيصير حجباً بلا مخرج). والبوابةُ ما زالت تحسم — `needsPick` أعلاه.
      expect(a.readonlyClinics, {'ب', 'ج'},
          reason: 'الحدُّ واحد ⇒ عيادةٌ واحدةٌ مكتوبٌ فيها لا ثلاث');
      expect(a.readonlyClinics.length, a.allClinics.length - 1,
          reason: '🔴 المكتوبُ فيه أكثرُ من الحدّ ⇒ عيادةٌ مجانية');
    });

    test('فوق الحد وقائمة صالحة ⇒ الزائد قراءة-فقط', () {
      _seed(db, maxClinics: 1, active: ['ب'], clinics: ['أ', 'ب', 'ج']);
      final a = clinicAccessOf(db);
      expect(a.needsPick, isFalse);
      expect(a.readonlyClinics, {'أ', 'ج'});
      expect(a.isReadonly('ب'), isFalse);
      expect(a.isReadonly('أ'), isTrue);
    });

    test('ترقية تعيد الحد فوق العدد ⇒ القائمة تُتجاهَل وتعود الكتابة', () {
      _seed(db, maxClinics: 5, active: ['ب'], clinics: ['أ', 'ب', 'ج']);
      final a = clinicAccessOf(db);
      expect(a.overLimit, isFalse);
      expect(a.readonlyClinics, isEmpty);
    });

    test('قائمة تشير لعيادة غير موجودة ⇒ غير صالحة ⇒ نافذة', () {
      _seed(db, maxClinics: 1, active: ['محذوفة'], clinics: ['أ', 'ب']);
      expect(clinicAccessOf(db).needsPick, isTrue);
    });

    test('بلا حدٍّ (0/غياب) ⇒ كلفة صفرية ولا قيود', () {
      _seed(db, maxClinics: 0, clinics: ['أ', 'ب']);
      final a = clinicAccessOf(db);
      expect(a.overLimit, isFalse);
      expect(a.readonlyClinics, isEmpty);
    });

    test('بلا تخبئة ترخيص إطلاقاً ⇒ لا قيود (الوضع المحلي)', () {
      final a = clinicAccessOf(db);
      expect(a.overLimit, isFalse);
      expect(a.needsPick, isFalse);
    });
  });

  group('م192/ب — الصدّ في طبقة الكتابة (يغطي الهاتف وسطح المكتب)', () {
    late RecordsRepository records;
    setUp(() {
      records = RecordsRepository(db);
      _seed(db, maxClinics: 1, active: ['النشطة'],
          clinics: ['النشطة', 'المقروءة']);
    });

    test('إنشاء سجل في عيادة قراءة-فقط ⇒ يُرفض', () {
      expect(
        () => records.upsertLocal({
          'id': 'r1',
          'name': 'مريض',
          'clinic': 'المقروءة',
          'isDebt': 0,
        }),
        throwsA(isA<ClinicReadonlyException>()),
      );
      expect(records.getById('r1'), isNull);
    });

    test('الكتابة في العيادة النشطة تمرّ', () {
      records.upsertLocal({
        'id': 'r2',
        'name': 'مريض',
        'clinic': 'النشطة',
        'isDebt': 0,
      });
      expect(records.getById('r2'), isNotNull);
    });

    test('تعديل صفٍّ قائم في عيادة قراءة-فقط ⇒ يُرفض (الفحص على المخزَّن)', () {
      // يهبط الصف عبر مسار المزامنة (يسبق التخفيض) ثم يحاول المستخدم تعديله.
      records.upsert({
        'id': 'r3',
        'name': 'قديم',
        'clinic': 'المقروءة',
        '_hlc': '0001',
      });
      expect(
        () => records.upsertLocal({'id': 'r3', 'name': 'معدَّل'}),
        throwsA(isA<ClinicReadonlyException>()),
      );
      expect('${records.getById('r3')!['name']}', 'قديم');
    });

    test('حذف صفٍّ في عيادة قراءة-فقط ⇒ يُرفض والبيانات باقية', () {
      // م193 — صفٌّ **متزامن** (server_seq موجود): هو البيانات التاريخية
      // المحمية. الصف الذي لم يصله الخادم قط يُطهَّر محلياً — انظر
      // m193_readonly_offline_trap_test.
      records.upsert({
        'id': 'r4',
        'name': 'محفوظ',
        'clinic': 'المقروءة',
        '_hlc': '0001',
        'server_seq': 7,
      });
      expect(() => records.delete('r4'),
          throwsA(isA<ClinicReadonlyException>()));
      final row = records.getById('r4');
      expect(row, isNotNull);
      expect(row!['_deleted'] == 1, isFalse);
    });

    test('مزامنة واردة (upsert خام) لعيادة قراءة-فقط ⇒ تمرّ (بيانات نازلة)',
        () {
      records.upsert({
        'id': 'r5',
        'name': 'من جهاز آخر',
        'clinic': 'المقروءة',
        '_hlc': '0002',
      });
      expect(records.getById('r5'), isNotNull);
    });

    test('صفوف بلا عيادة (كيانات حسابية) لا يمسّها الصدّ', () {
      records.upsertLocal({'id': 'r6', 'name': 'بلا عيادة', 'isDebt': 0});
      expect(records.getById('r6'), isNotNull);
    });

    test('القراءة من عيادة قراءة-فقط تعمل (عرضٌ وبحث بلا قيود)', () {
      records.upsert({
        'id': 'r7',
        'name': 'للعرض',
        'clinic': 'المقروءة',
        '_hlc': '0003',
      });
      final all = records.getAll();
      expect(all.any((r) => '${r['id']}' == 'r7'), isTrue);
    });
  });

  group('م192/ب — اللقطة والخدمة', () {
    test('اللقطة تقرأ active_clinics من features', () {
      const snap = LicenseSnapshot(
        result: LicenseGateResult.allowed,
        status: 'active',
        planCode: 'basic',
        enforce: true,
        expiresAt: null,
        fromCache: false,
        features: {
          'max_clinics': 1,
          'active_clinics': ['أ', ' ب ', ''],
        },
      );
      expect(snap.activeClinics, ['أ', 'ب']);
      expect(snap.maxClinics, 1);
    });
  });
}
