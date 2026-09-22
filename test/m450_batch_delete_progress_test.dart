/// م450 — الحذف المتعدد يستعمل مسار الحذف الكامل ويعرض التقدم الحقيقي.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('م450 — الحذف الجماعي: تأكيد العدد، حذف شامل، وتقدم n من N', () {
    final src = File('lib/features/patients/patients_tab.dart').readAsStringSync();
    expect(src.contains(r'حذف ${pts.length} ملفات مرضى نهائياً؟'), isTrue);
    expect(src.contains('deletePatientData('), isTrue,
        reason: '🔴 الحذف الجماعي يجب أن يستخدم نفس حذف الملف الكامل');
    expect(src.contains('xrayStore: store'), isTrue);
    expect(src.contains('queue: queue'), isTrue,
        reason: '🔴 صور R2 يجب أن تدخل طابور الحذف');
    expect(src.contains(r"'جارٍ حذف $_deleteProgress من أصل $_deleteTotal'"), isTrue);
    expect(src.contains('patients-delete-progress'), isTrue);
    expect(src.contains('WidgetsBinding.instance.endOfFrame'), isTrue,
        reason: '🔴 يجب إظهار شريط التقدم في إطار مرئي قبل أول حذف');
    expect(src.contains('Duration(milliseconds: 280)'), isTrue,
        reason: '🔴 يجب أن يبقى التقدم مرئياً بين المرضى');
    expect(src.contains('patients-delete-cancel'), isTrue,
        reason: '🔴 الحذف المتعدد يحتاج زر إلغاء');
    expect(src.contains('patientsRevProvider.notifier).state++'), isTrue,
        reason: '🔴 بعد الحذف يجب إبطال قائمة المرضى كي لا تبقى بطاقات يتيمة');
  });
}
