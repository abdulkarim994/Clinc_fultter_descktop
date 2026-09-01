/// م210 — عيادةُ القراءة-فقط لا تُعاد تسميتُها ولا تُحذف.
///
///  **بلاغُ المالك (بلقطة شاشة):** حوارُ «نطاق تعديل الاسم» على عيادةٍ
///  محميّة يعرض ثلاثةَ أزرار — إلغاء · الجديدة فقط · كامل السجل (معطَّل).
///  ووجودُ «الجديدة فقط» يعطي المستخدمَ **صلاحيةَ كتابةٍ في عيادةٍ وضعُها
///  قراءة فقط**.
///
///  **الجذرُ المقيس بقراءة المصدر:** الحوارُ كان يعرف الحمايةَ ويستعملها
///  في موضعٍ واحد (تعطيلِ «كامل السجل»)؛ أما طبقةُ المنطق فكانت **بلا
///  حارسٍ إطلاقاً**: `renameClinicNewOnly` و`renameClinicCascade`
///  و`deleteClinicCascade` لا تسأل عن الحماية قطّ. فالإصلاحُ الحقيقي في
///  المنطق، والحوارُ إخبارٌ بعده لا بديلٌ عنه.
///
///  ولذلك تُثبت هذه الاختباراتُ الجذرَ: **استدعاءٌ مباشر** للدوالِّ الثلاث
///  (بلا واجهةٍ ولا زر) يجب أن يُرفض، وألّا يترك أثراً في صفوف الإعدادات.
library;

import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/license/clinic_access.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/auth/license_service.dart'
    show LicenseService;
import 'package:dental_clinic_flutter/features/settings/clinic_admin.dart';
import 'package:dental_clinic_flutter/features/settings/clinic_write_guard.dart';
import 'package:dental_clinic_flutter/features/settings/settings_actions.dart'
    show renameClinicCascade;
import 'package:dental_clinic_flutter/features/xrays/storage_meter.dart';
import 'package:flutter_test/flutter_test.dart';

/// يزرع تخبئةَ ترخيصٍ بحدٍّ وقائمةٍ نشطة، وقائمةَ العيادات — نسخةُ م192.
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
  late Repositories repos;

  setUp(() {
    db = LocalDb.open(':memory:');
    repos = Repositories(db);
  });
  tearDown(() => db.db.close());

  /// «ب» نشطة و«أ» زائدةٌ عن الحد ⇒ «أ» قراءة-فقط.
  void seedProtected() =>
      _seed(db, maxClinics: 1, active: ['ب'], clinics: ['أ', 'ب']);

  group('م210/١ — الحارسُ في طبقة المنطق، لا في الزر', () {
    test('الحارسُ يقرأ من مصدر الحماية نفسِه (لا نسخةً ثانية للقاعدة)', () {
      seedProtected();
      expect(clinicAccessOf(db).readonlyClinics, contains('أ'));
      expect(clinicIsReadOnly(repos, 'أ'), isTrue);
      expect(clinicIsReadOnly(repos, ' أ '), isTrue,
          reason: 'مطابقةٌ بالتشذيب كقاعدة م204');
      expect(clinicIsReadOnly(repos, 'ب'), isFalse);
      expect(clinicIsReadOnly(repos, ''), isFalse);
    });

    test('«الجديدة فقط» يُرفض — وهذا هو البلاغُ نفسُه', () {
      seedProtected();
      expect(renameClinicNewOnly(repos, 'أ', 'أ الجديدة'), isFalse);

      // ولا أثرَ في القائمة: لا شاهدةَ قبرٍ ولا اسمٌ جديد ولا أرشفة.
      final cfg = repos.settings.get('app.config') as Map;
      expect([for (final c in cfg['clinics'] as List) '$c'], ['أ', 'ب']);
      expect(archivedClinicsOf(Map<String, Object?>.from(cfg)), isEmpty);
    });

    test('«كامل السجل» يُرفض بلا إعادة ختمِ صفٍّ واحد', () {
      // الصفُّ يُزرع **قبل** التخفيض: طبقةُ الكتابة (م192) ترفض إدراج صفٍّ
      // في عيادةٍ محميّة أصلاً — وهي حارسُ الصفوف. أما ما نختبره هنا فهو
      // الثغرةُ الأخرى: كتاباتُ قائمة الإعدادات والكنسُ الجماعي.
      _seed(db, maxClinics: 5, clinics: ['أ', 'ب']);
      repos.records.upsertLocal({'id': 'r1', 'clinic': 'أ', 'name': 'مريض'});
      final before = repos.records.getById('r1');
      seedProtected();

      expect(renameClinicCascade(repos, 'أ', 'أ الجديدة'), 0);

      final after = repos.records.getById('r1');
      expect(after?['clinic'], 'أ');
      expect(after?['_hlc'], before?['_hlc'],
          reason: 'لا ختمَ جديد ⇒ لا مزامنةَ كاذبة');
    });

    test('الحذفُ يُرفض ولا يُجمِّد ماليةً ولا يمسّ صفاً', () {
      _seed(db, maxClinics: 5, clinics: ['أ', 'ب']);
      repos.records.upsertLocal(
          {'id': 'r1', 'clinic': 'أ', 'name': 'مريض', 'price': 100});
      seedProtected();

      final touched = deleteClinicCascade(repos,
          clinic: 'أ', db: db, meter: StorageMeter(db));
      expect(touched, 0);

      expect(repos.records.getById('r1')?['_deleted'] ?? 0, isNot(1));
      final cfg =
          Map<String, Object?>.from(repos.settings.get('app.config') as Map);
      expect(frozenClinicsFinanceOf(cfg), isEmpty,
          reason: 'التجميدُ أولُ خطوةٍ في الحذف — فغيابُه يثبت الرفضَ مبكراً');
      expect([for (final c in cfg['clinics'] as List) '$c'], ['أ', 'ب']);
    });
  });

  group('م210/٢ — غيرُ المحميّة لم يتغيّر سلوكُها', () {
    test('العيادةُ النشطة تُعاد تسميتُها بالخيارين كما كانت', () {
      seedProtected();
      repos.records.upsertLocal({'id': 'r1', 'clinic': 'ب', 'name': 'مريض'});

      expect(renameClinicCascade(repos, 'ب', 'ب المحدثة'), 1);
      expect(repos.records.getById('r1')?['clinic'], 'ب المحدثة');

      // 🔴 م318 — وإعادةُ التسمية **عمليةٌ من شقّين**: كنسُ الصفوف
      // والإعدادات، ثم حملُ الاسم إلى `active_clinics`. والشاشةُ تفعلهما
      // معاً (`_carryActiveClinicRename`).
      //
      // وبلا الشقِّ الثاني تبقى القائمةُ النشطةُ على الاسم القديم فتبطل —
      // وهو **بلاغُ المالك نفسُه**: «بصير عيادتين نشطات بدل وحدة». وكان
      // ذلك يفتح الحدَّ كلَّه؛ وبعد الفشلِ الآمن صار يُعيد الحسمَ إلى
      // أوّلِ `max` بالترتيب ⇒ «ب المحدثة» ليست النشطةَ فتُرفض تسميتُها.
      //
      // فيُستدعى الشقُّ الثاني هنا كما تفعل الشاشةُ حرفياً.
      expect(LicenseService(db).renameActiveClinic('ب', 'ب المحدثة'), isTrue);

      expect(renameClinicNewOnly(repos, 'ب المحدثة', 'ب الأحدث'), isTrue);
      final cfg =
          Map<String, Object?>.from(repos.settings.get('app.config') as Map);
      expect([for (final c in cfg['clinics'] as List) '$c'],
          contains('ب الأحدث'));
      expect(archivedClinicsOf(cfg), contains('ب المحدثة'));
    });

    test('بلا تخفيضٍ أصلاً: لا حمايةَ ولا تغيير في السلوك', () {
      _seed(db, maxClinics: 5, clinics: ['أ', 'ب']);
      expect(clinicIsReadOnly(repos, 'أ'), isFalse);
      expect(renameClinicNewOnly(repos, 'أ', 'أ الجديدة'), isTrue);
    });

    test('فوق الحد بلا قائمةٍ نشطة (needsPick): لا عيادةَ محميّة بعد', () {
      _seed(db, maxClinics: 1, clinics: ['أ', 'ب']);
      expect(clinicAccessOf(db).needsPick, isTrue);
      expect(clinicIsReadOnly(repos, 'أ'), isFalse,
          reason: 'البوابةُ تحسم قبل أن يُعرف مَن النشطة — لا نخترع حمايةً');
    });
  });

  group('م210/٣ — الواجهة: إخبارٌ بزرٍّ واحد في المنصّتين', () {
    late String src;
    setUp(() => src = File(
            'lib/features/settings/settings_screen.dart')
        .readAsStringSync());

    test('حوارُ التنبيه موجودٌ بنصِّ المالك وزرِّ إغلاقٍ وحيد', () {
      // م212 — الودجةُ خرجت من شاشة الإعدادات إلى ملفٍّ مشترك
      // (readonly_notice.dart) حين احتاجتها مداخلُ الحجز أيضاً؛
      // والشاشةُ تستدعيها عبر _readOnlyClinicNotice كما كانت.
      final notice = File('lib/features/settings/readonly_notice.dart')
          .readAsStringSync();
      expect(notice.contains("Key('clinic-readonly-notice')"), isTrue);
      expect(notice.contains("Key('clinic-readonly-close')"), isTrue);
      expect(notice.contains("child: const Text('إغلاق')"), isTrue);
      expect(src.contains('showReadOnlyClinicNotice(context)'), isTrue,
          reason: 'الإعداداتُ تستهلك المفردةَ المشتركة لا نسخةً محلية');

      // النصُّ المعروض مفردةٌ واحدة يقرؤها الهاتفُ والكمبيوتر.
      final guard = File('lib/features/settings/clinic_write_guard.dart')
          .readAsStringSync();
      expect(guard.contains('هذه العيادة بوضع القراءة فقط'), isTrue);
      expect(guard.contains('لا يمكن تعديل اسم العيادة'), isTrue);
      expect(guard.contains('يمكنك عرض سجلاتها فقط'), isTrue);
    });

    test('حوارُ نطاق التعديل لم يعد يعرض خياراً لعيادةٍ محميّة', () {
      // الخروجُ المبكر قبل بناء الحوار — لا زرَّ «الجديدة فقط» تراه أصلاً.
      expect(src.contains('_readOnlyClinicNotice();'), isTrue);
      expect(src.contains('كامل السجل (قراءة فقط)'), isFalse,
          reason: 'الزرُّ المعطَّل ذهب مع الحوار كلِّه');
      expect(src.contains('فالمتاح «الجديدة فقط»'), isFalse,
          reason: 'صياغةُ م204 التي تَعِد بالكتابة أُزيلت');
    });

    test('مدخلا التسمية والحذف معطَّلان على المحميّة', () {
      expect(src.contains("enabled: !ro"), isTrue);
      expect(src.contains('تعديل الاسم — غير متاح'), isTrue);
      expect(src.contains('حذف العيادة — غير متاح'), isTrue);
    });

    test('الشاشةُ مشتركة: لا مسارَ تسميةٍ ثانٍ في نسخة الكمبيوتر', () {
      final deskHits = Directory('lib/features/desktop')
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))
          .where((f) {
        final s = f.readAsStringSync();
        return s.contains('renameClinicCascade') ||
            s.contains('renameClinicNewOnly') ||
            s.contains('deleteClinicCascade');
      }).toList();
      expect(deskHits, isEmpty,
          reason: 'الكمبيوتر يستهلك شاشةَ الإعدادات نفسَها — إصلاحٌ واحد');
    });
  });
}
