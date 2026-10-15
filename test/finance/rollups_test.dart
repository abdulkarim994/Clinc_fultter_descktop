/// م484 — اختبارُ اللقطاتِ الشهريةِ.
///
/// 1. تسلسلُ MonthlyReport بالقروشِ (لا double).
/// 2. اللقطةُ الصالحةُ تُقبَل، والقديمةُ النسخةِ تُرفَض.
library;

import 'package:dental_clinic_flutter/features/finance/profits_logic.dart';
import 'package:dental_clinic_flutter/features/finance/rollups_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('م484 — اللقطاتُ الشهريةُ', () {
    test('١ — تسلسلٌ بالقروشِ', () {
      final report = MonthlyReport(
        recCount: 10,
        recCash: 10050, // قروشٌ صحيحةٌ
        recXfer: 20000,
        recTotal: 30050,
        recDoctor: 15025,
        recClinic: 15025,
        prosCount: 2,
        prosRevenue: 50000,
        prosLabCost: 10000,
        prosProfit: 40000,
        prosDoctor: 20000,
        prosClinic: 20000,
        doctorTotal: 35025,
        clinicTotal: 35025,
        grandTotal: 70050,
      );

      final json = report.toJson();
      // كلُّ القيمِ أعدادٌ صحيحةٌ (لا كسورَ).
      for (final v in json.values) {
        if (v is num) {
          expect(v % 1, 0, reason: 'القروشُ أعدادٌ صحيحةٌ');
        }
      }

      final restored = MonthlyReport.fromJson(json);
      expect(restored.grandTotal, 70050);
      expect(restored.recCount, 10);
    });

    test('٢ — النسخةُ القديمةُ تُرفَض', () {
      final rollup = MonthlyRollup(
        scope: 'all',
        month: '2024-03',
        report: MonthlyReport(
          recCount: 0, recCash: 0, recXfer: 0, recTotal: 0, recDoctor: 0,
          recClinic: 0, prosCount: 0, prosRevenue: 0, prosLabCost: 0,
          prosProfit: 0, prosDoctor: 0, prosClinic: 0, doctorTotal: 0,
          clinicTotal: 0, grandTotal: 0,
        ),
        fingerprint: {'row_count': 0},
        logicVersion: 999, // نسخةٌ مستقبليةٌ (ليست الحاليةَ)
        computedAt: DateTime.now().toIso8601String(),
        deviceId: 'test',
      );

      expect(rollup.isValid, isFalse,
          reason: 'النسخةُ غيرُ الحاليةِ ⇒ باطلةٌ');
    });
  });
}
