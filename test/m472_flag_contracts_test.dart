/// م472/P3 — **قفلُ عقدِ الأعلام**: القراءاتُ المقصورةُ الخمسُ مفعّلةٌ
/// افتراضياً (إذنُ المالك) مع مخرجِ طوارئَ لحظيّ.
///
/// أيُّ انقلابٍ صامتٍ في افتراضيٍّ (ترقيةٌ/دمجٌ خاطئ) يعني إمّا عودةَ
/// المسحِ الكامل (موتَ الأداء) وإمّا تغييرَ مسارِ مالٍ — فالعقدُ مقفلٌ هنا:
/// غائبٌ ⇒ مشتغل · صريحٌ يُحترم · غريبٌ ⇒ مطفأ (لا نثق بما لا نفهم).
library;

import 'package:dental_clinic_flutter/features/finance/money_tables.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('عقدُ الأعلام الخمسة: الغيابُ تشغيلٌ والمخرجُ يعمل', () {
    final flags = <String, bool Function(Map<String, Object?>)>{
      'scopedMonthReads': scopedMonthReadsEnabled,
      'scopedDebtReads': scopedDebtReadsEnabled,
      'scopedDayReads': scopedDayReadsEnabled,
      'dbNameSearch': dbNameSearchEnabled,
      'patientsPage': patientsPageEnabled,
    };
    for (final e in flags.entries) {
      test('${e.key}: غائبٌ ⇒ مشتغل (الأجهزةُ القائمةُ بلا مفتاح)', () {
        expect(e.value(const {}), isTrue);
      });
      test('${e.key}: صريحٌ يُحترم (ومنه مخرجُ الطوارئ)', () {
        expect(e.value({e.key: true}), isTrue);
        expect(e.value(const {'unrelated': false}), isTrue,
            reason: 'مفتاحٌ آخر لا يطفئ هذا العلم');
      });
      test('${e.key}: false الصريحُ يطفئ لحظياً بلا تحديثِ نسخة', () {
        expect(e.value({e.key: false}), isFalse);
      });
      test('${e.key}: نوعٌ غريب ⇒ مطفأ (عند الشكِّ السلوكُ القديم)', () {
        expect(e.value({e.key: 'yes'}), isFalse);
        expect(e.value({e.key: 1}), isFalse);
      });
    }
  });
}
