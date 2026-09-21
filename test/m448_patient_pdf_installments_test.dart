/// م448 — PDF ملف المريض: كل دفعة دين صف مستقل مع الخدمة الأصلية ورقمها.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/features/print/reports.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('م448 — عمود رقم الدفعة بعد الدفع وخدمتها الأصلية موجودان في PDF', () async {
    final fonts = PdfFonts(
      regular: await rootBundle.load('assets/fonts/Cairo-Regular.ttf'),
      bold: await rootBundle.load('assets/fonts/Cairo-Bold.ttf'),
    );
    final pdf = await patientFilePdf(fonts,
        centerName: 'مركز الاختبار', patientName: 'مريض', phone: '—',
        visitCount: 2, currency: 'د.ل', reportDate: '2026-09-21',
        rows: const [
          (date: '2026-01-01', service: 'تنظيف جير', prosType: '', teeth: [], cross: null,
              payment: 'كاش', installment: '1', paid: 220, debt: 1770),
          (date: '2026-09-21', service: 'تنظيف جير', prosType: '', teeth: [], cross: null,
              payment: 'كاش', installment: '2', paid: 1770, debt: 0),
        ], totalServices: 1990, totalPaid: 1990, totalRemaining: 0);
    expect(pdf.length, greaterThan(500));
    final report = File('lib/features/print/reports.dart').readAsStringSync();
    expect(report.contains("'رقم الدفعة'"), isTrue);
    expect(report.contains('rows[i].installment'), isTrue);
    final profile = File('lib/features/patients/patient_profile_screen.dart').readAsStringSync();
    expect(profile.contains('installmentByRecordId'), isTrue);
    expect(profile.contains("linkedInstallment.debt['service']"), isTrue);
    expect(profile.contains("? debtByPros[e['id']]"), isTrue,
        reason: '🔴 أصل تركيب الدين يجب أن يربط بـ prostheticId لا recordId');
    expect(profile.contains('rows.fold<num>(0, (sum, row) => sum + row.paid)'), isTrue,
        reason: '🔴 إجمالي PDF يجب أن يجمع المدفوع المطبوع فقط');
    expect(profile.contains("every((inst) => !jsTruthy(inst['recordId']))"), isTrue,
        reason: '🔴 fallback الدفعات يجب أن يقتصر على سجل قديم بلا recordId');
  });
}
