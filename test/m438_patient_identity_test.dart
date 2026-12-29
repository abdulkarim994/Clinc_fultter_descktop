/// م438 — 🔴 **هوية المريض واحدة من كل نقطة دخول** (بلاغ المالك بلقطتين
/// 19-09): «ادريس سلطان» يفتح من قائمة السجلات ملفّه الصحيح (II2XJ ·
/// 550/550/0 · زيارتان)، ومن دفتر اليوم ملفاً **فارغاً** (رقم ملف فارغ ·
/// 0/0/0) رغم ظهور الزيارتين.
///
/// ## الجذر المقيس
///
///  `_patientRow` في patient_profile_screen كانت تتطلب تطابقَ الاسم
///  **الحرفيّ** مع صفّ المريض المجلوب بالمعرّف:
///      normAr(row['name']).trim() != normAr(name).trim()
///  لكنَّ الصفَّ يُكتب بمفتاح هوية الهاتف `n:<normAr(name)>` أو
///  `p:<هاتف>:<normAr(name)>` — وnormAr يطيّب التشكيل والحالة. فحين يمرّر
///  مسارُ الدفتر معرّفَ الصف المطبَّع (نظيفاً) بينما يبقى `patientName`
///  الوسيطُ بصيغته الخام (بالتشكيل «ى/ئ/ؤ» أو بحالةٍ مختلفة)، يفشل
///  التطابقُ الحرفيّ ⇒ `patient == null` ⇒ رقم الملف فارغ والتجميعة تسقط
///  إلى `PatientAgg(name)` الفارغة (0/0/0) — **بينما الزيارات تظهر** لأن
///  `getByExactPatientId` (م429) يطابق الصيغتين بـ `_patientNameFromId`.
///
///  فالانكسار **عدم تسامح `_patientRow` مع الصيغتين** — عكسُ القارئة
///  المالية التي تتسامح (م429). والإصلاح: مطابقةٌ بـ normAr على الطرفين
///  (المعرّف يحمل الاسمَ المطبَّع في مقطعه الأخير) لا تطابقٌ حرفيّ.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/features/patients/patient_profile_screen.dart';
import 'package:dental_clinic_flutter/features/patients/patient_profile_identity.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory dir;
  late ProviderContainer c;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('m438_');
    c = ProviderContainer(overrides: [dbDirProvider.overrideWithValue(dir.path)]);
    addTearDown(c.dispose);
  });
  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  test('لا يستعير ملف مسجل زيارات ملف آخر له الاسم نفسه', () {
    final repos = c.read(reposProvider);
    for (final phone in ['0911', '0922']) {
      final id = 'p:$phone:سالم';
      repos.patients.upsert({'id': id, 'name': 'سالم', 'phone': phone});
      repos.records.upsert({
        'id': 'visit-$phone',
        'name': 'سالم',
        'patient_name': 'سالم',
        'patient_id': id,
        'clinic': 'A',
        'date': '2026-09-14',
      });
    }
    expect(repos.records.getByExactPatientId('p:0911:سالم').map((r) => r['id']),
        ['visit-0911']);
  });

  test('م438/ب — raw child patient_id القديم يُحلّ إلى patients.id الحقيقي', () {
    final repos = c.read(reposProvider);
    repos.patients.upsert({
      'id': 'n:ادريس سلطان',
      'name': 'ادريس سلطان',
      'clinic_id': 'كاريزما',
      'phone': '',
      'file_code': '102XJ',
    });

    final fromHome = resolvePatientProfileSource(
      repos,
      name: 'ادريس سلطان',
      // هذا ما يحمله سجل قديم: الاسم الخام قبل ردم n:<normAr(name)>.
      patientId: 'ادريس سلطان',
      identity: 'none',
    );
    final fromRecords = resolvePatientProfileSource(
      repos,
      name: 'ادريس سلطان',
      patientId: 'n:ادريس سلطان',
      identity: 'none',
    );

    expect(fromHome.patientId, 'n:ادريس سلطان',
        reason: '🔴 Home مرّر alias الطفل بدلاً من registry patientId');
    expect(fromRecords.patientId, fromHome.patientId,
        reason: '🔴 المصدران لم يُحلّا إلى patientId واحد');
    expect(identityForPatientProfileSource(fromHome), 'none');
  });

  test('م438/ج — الغموض لا يفتح أول ملف بالاسم', () {
    final repos = c.read(reposProvider);
    repos.patients.upsert({
      'id': 'patient-a',
      'name': 'ادريس سلطان',
      'phone': '',
    });
    repos.patients.upsert({
      'id': 'patient-b',
      'name': 'ادريس سلطان',
      'phone': '',
    });
    final source = resolvePatientProfileSource(
      repos,
      name: 'ادريس سلطان',
      patientId: 'n:ادريس سلطان',
      identity: 'none',
    );
    expect(source.patientId, isNull,
        reason: '🔴 اختار أول سميّ بدلاً من رفض الغموض');
  });

  test('م438/د — نقاط Home الهاتف والمكتب تستعمل الحلال المشترك', () {
    final mobile = File('lib/features/records/daily_income_screen.dart')
        .readAsStringSync();
    final desktop = File('lib/features/desktop/screens/home_desktop.dart')
        .readAsStringSync();
    for (final source in [mobile, desktop]) {
      expect(source.contains('resolvePatientProfileTarget('), isTrue,
          reason: '🔴 نقطة الدخول لا تحلّ الهدف المشترك للملف');
      expect(source.contains('patientProfileForTarget(target)'), isTrue,
          reason: '🔴 نقطة الدخول لا تستخدم مُنشئ الشاشة المشترك');
    }
  });

  testWidgets(
      '🔴 الملف يفتح بالمعرّف المطبَّع رغم اختلاف تشكيل الاسم المعروض — رقم الملف والمجاميع لا تصفر',
      (t) async {
    final repos = c.read(reposProvider);
    // Profile reads require a live owner, including in the isolated DB.
    repos.db.setOwnerUid('identity-test-owner');
    // صف المريض بمفتاح هوية الهاتف المطبَّع (normAr يطيّب «إدريس» ←
    // «ادريس» والتشكيل): الاسم المخزّن مطبَّع، والمعرّف n:مطبَّع.
    repos.patients.upsert({
      'id': 'n:ادريس سلطان',
      'name': 'ادريس سلطان',
      'clinic_id': 'كاريزما',
      'phone': '',
      'file_code': '102XJ',
    });
    // وزيارتان تحملان المعرّف المطبَّع نفسه.
    repos.records.upsert({
      'id': 'r1',
      'patient_id': 'n:ادريس سلطان',
      'patient_name': 'ادريس سلطان',
      'name': 'ادريس سلطان',
      'clinic': 'كاريزما',
      'service': 'حشو عصب',
      'amount': 300,
      'payment': 'تحويل',
      'date': '2026-09-19',
      '_mod': 1,
    });
    repos.records.upsert({
      'id': 'r2',
      'patient_id': 'n:ادريس سلطان',
      'patient_name': 'ادريس سلطان',
      'name': 'ادريس سلطان',
      'clinic': 'كاريزما',
      'service': 'حشو عصب',
      'amount': 250,
      'payment': 'تحويل',
      'date': '2026-09-14',
      '_mod': 2,
    });

    // Source A (Home): child row يحمل الاسم الخام legacy كـpatient_id.
    final fromHome = resolvePatientProfileSource(
      repos,
      name: 'إدريس سلطان',
      patientId: 'ادريس سلطان',
      identity: 'none',
    );
    // Source B (Records): بطاقة سجل المرضى تحمل patients.id الحقيقي.
    final fromRecords = resolvePatientProfileSource(
      repos,
      name: 'ادريس سلطان',
      patientId: 'n:ادريس سلطان',
      identity: 'none',
    );
    expect(fromHome.patientId, 'n:ادريس سلطان');
    expect(fromRecords.patientId, fromHome.patientId,
        reason: '🔴 نقطتا الدخول لم تُحلّا إلى patientId واحد');

    Future<List<String>> openAndRead(String exactId) async {
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: MaterialApp(
            home: PatientProfileScreen(
              patientName: 'ادريس سلطان',
              patientId: exactId,
              clinic: 'كاريزما',
            ),
          ),
        ),
      );
      await t.pump();
      await t.pump(const Duration(milliseconds: 500));
      expect(t.takeException(), isNull);
      expect(
        find.byWidgetPredicate(
          (w) => w is Text && (w.data ?? '').contains('102XJ'),
        ),
        findsOneWidget,
        reason: '🔴 رقم الملف اختفى بعد حل patientId',
      );
      expect(find.text('السجلات (2)'), findsOneWidget,
          reason: '🔴 عدد الزيارات اختلف عن صفوف المريض الحقيقي');
      final toggle = find.byKey(const Key('pp-summary-toggle'));
      await t.tap(toggle);
      await t.pump(const Duration(milliseconds: 400));
      return find
          .byType(Text)
          .evaluate()
          .map((e) => ((e.widget as Text).data ?? '')
              .replaceAll(RegExp(r'[٬,\s]'), ''))
          .toList();
    }

    final homeTexts = await openAndRead(fromHome.patientId!);
    expect(homeTexts.where((x) => x.contains('550')).length,
        greaterThanOrEqualTo(2),
        reason: '🔴 Home لم يعرض الإجمالي والمدفوع 550');
    expect(homeTexts.contains('0'), isTrue,
        reason: '🔴 الدين 0 غير موجود في الملخص');

    // نغلق الودجة ثم نفتح من Source B ونقارن النتائج الفعلية.
    await t.pumpWidget(const SizedBox.shrink());
    await t.pump();
    final recordsTexts = await openAndRead(fromRecords.patientId!);
    expect(recordsTexts.where((x) => x.contains('550')).length,
        homeTexts.where((x) => x.contains('550')).length,
        reason: '🔴 المجاميع تختلف بين Home وRecords');
    expect(find.text('السجلات (2)'), findsOneWidget);
  });
}
