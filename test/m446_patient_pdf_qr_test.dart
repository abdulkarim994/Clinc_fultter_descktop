/// م446 — QR المريض في ترويسة PDF.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/features/patients/file_code_label.dart';
import 'package:dental_clinic_flutter/features/print/reports.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('م446 — QR ملف المريض يُرسم PNG صالحاً بلا شريط نص', () {
    final png = renderFileCodeQrPng('102XJ');
    expect(
      png.length,
      greaterThan(100),
      reason: '🔴 QR المريض لم يُرسم كصورة صالحة',
    );
    // PNG signature.
    expect(png.sublist(0, 8), [137, 80, 78, 71, 13, 10, 26, 10]);
  });

  test(
    'م446 — PDF ملف المريض يقبل QR ويضعه في الترويسة قبل الخط الأسود',
    () async {
      final fonts = PdfFonts(
        regular: await rootBundle.load('assets/fonts/Cairo-Regular.ttf'),
        bold: await rootBundle.load('assets/fonts/Cairo-Bold.ttf'),
        fallback: await rootBundle.load('assets/fonts/Qomra-Regular.ttf'),
      );
      pdfLogoBytes = File('assets/icon/icon-512.png').readAsBytesSync();
      addTearDown(() => pdfLogoBytes = null);
      final bytes = await patientFilePdf(
        fonts,
        centerName: 'د. طبيب الاختبار',
        patientName: 'مريض الاختبار',
        patientFileCode: '102XJ',
        phone: '—',
        visitCount: 1,
        currency: 'د.ل',
        reportDate: '2026-09-20',
        rows: const [
          (
            date: '2026-09-20',
            service: 'حشو',
            teeth: [],
            cross: null,
            payment: 'كاش',
            installment: '',
            paid: 100,
            debt: 0,
          ),
        ],
        totalServices: 100,
        totalPaid: 100,
        totalRemaining: 0,
      );
      expect(
        bytes.length,
        greaterThan(500),
        reason: 'PDF المريض مع QR لم يُبنَ',
      );

      final src = File('lib/features/print/reports.dart').readAsStringSync();
      final f = src.indexOf('Future<Uint8List> patientFilePdf(');
      final header = src.substring(f, src.indexOf('// ── بيانات المريض', f));
      expect(
        header.contains('patientFileCode'),
        isTrue,
        reason: '🔴 رقم الملف لا يصل لمولد PDF',
      );
      expect(
        header.contains('renderFileCodeQrPng'),
        isTrue,
        reason: '🔴 QR المريض لا يُرسم من نفس مولد بطاقة الملف',
      );
      expect(
        header.contains('pw.MemoryImage(qrBytes)'),
        isTrue,
        reason: '🔴 صورة QR غير موجودة في ترويسة PDF',
      );
      expect(
        header.contains('width: 46'),
        isTrue,
        reason: 'حجم QR يجب أن يبقى ضمن مساحة الترويسة المتاحة',
      );
      expect(
        header.indexOf('pw.MemoryImage(qrBytes)') <
            header.indexOf('height: 1.4'),
        isTrue,
        reason: '🔴 QR يجب أن يكون فوق الخط الأسود لا داخل الجدول',
      );
      expect(
        header.contains('if (logo != null)'),
        isTrue,
        reason: 'شعار العيادة يظهر دائماً قرب اسم المركز حتى عند وجود QR',
      );
      final fieldsStart = src.indexOf("('اسم المريض', patientName)", f);
      final phoneStart = fieldsStart < 0
          ? -1
          : src.indexOf("('رقم الهاتف', phone)", fieldsStart);
      final codeStart = phoneStart < 0
          ? -1
          : src.indexOf("('رقم الملف', normalizedFileCode", phoneStart);
      expect(
        fieldsStart >= 0 && phoneStart > fieldsStart && codeStart > phoneStart,
        isTrue,
        reason: 'ترتيب حقول PDF هو اسم المريض ثم الهاتف ثم رقم الملف',
      );
    },
  );
}
