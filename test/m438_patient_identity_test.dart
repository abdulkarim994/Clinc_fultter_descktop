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

  testWidgets(
      '🔴 الملف يفتح بالمعرّف المطبَّع رغم اختلاف تشكيل الاسم المعروض — رقم الملف والمجاميع لا تصفر',
      (t) async {
    final repos = c.read(reposProvider);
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

    // 🔴 مسار الفتح: المعروضُ بصيغةٍ خام مختلفة التشكيل («إدريس» بألف
    // ممدودة) لكن **نفس المعرّف الدقيق** — توأم مسار الدفتر الذي يمرّر
    // patient_id الخام من السجل واسمَ الصف المعروض.
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: const MaterialApp(
          home: PatientProfileScreen(
            patientName: 'إدريس سلطان', // تشكيلٌ مختلف عن المخزّن
            patientId: 'n:ادريس سلطان',
            clinic: 'كاريزما',
          ),
        ),
      ),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));

    expect(t.takeException(), isNull);
    // 🔴 رقم الملف يجب أن يظهر — كان يختفي لأن patient==null بفشل التطابق
    // الحرفي بين «إدريس» (الوسيط) و«ادريس» (المخزّن). النص يحمل علامة
    // اتجاه LTR (\u202A…\u202C) حول الرمز — نطابق بالمحتوى لا الحرفية.
    expect(
      find.byWidgetPredicate(
        (w) => w is Text && (w.data ?? '').contains('102XJ'),
      ),
      findsOneWidget,
      reason: '🔴 رقم الملف اختفى — _patientRow رفضت الصف بفشل التطابق الحرفي',
    );
    // والمجاميع من سجلاته الحقيقية (300+250) لا 0. بطاقة الملخص مطوية
    // افتراضياً (م65) — نوسّعها بزرّها ثم نقرأ الإجمالي. والإجمالي يُعرض
    // عبر تنسيق الأرقام (formatNumber قد يفصل الآلاف) — نطابق بالنص المنسّق.
    final toggle = find.byKey(const Key('pp-summary-toggle'));
    if (toggle.evaluate().isNotEmpty) {
      await t.tap(toggle);
      await t.pump(const Duration(milliseconds: 400));
    }
    // الإجمالي = 550 من سجلّيه الحقيقيين — نبحث نصاً يحمل «550» بعد التوسيع.
    final totalFound = find
        .byWidgetPredicate(
          (w) => w is Text && (w.data ?? '').replaceAll(RegExp(r'[٬,\s]'), '').contains('550'),
        )
        .evaluate()
        .isNotEmpty;
    expect(totalFound, isTrue,
        reason: '🔴 الإجمالي صار 0 — التجميعة سقطت إلى PatientAgg(name) الفارغة');
  });
}
