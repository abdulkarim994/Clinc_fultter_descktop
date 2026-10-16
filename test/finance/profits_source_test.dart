/// م485 — اختبارُ المصدرِ الهجينِ.
///
/// 1. الشهرُ الساخنُ: يُحسَب حياً.
/// 2. الشهرُ الباردُ مع لقطةٍ: من اللقطةِ.
/// 3. الشهرُ الباردُ بلا لقطةٍ: «جارٍ التحديثُ».
/// 4. التراجعُ (مطفأٌ): حيٌّ دائماً.
library;

import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/features/finance/profits_logic.dart';
import 'package:dental_clinic_flutter/features/finance/profits_source.dart';
import 'package:dental_clinic_flutter/features/finance/rollups_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

MonthlyReport _dummyReport(int total) => MonthlyReport(
      recCount: 1,
      recCash: total,
      recXfer: 0,
      recTotal: total,
      recDoctor: 0,
      recClinic: total,
      prosCount: 0,
      prosRevenue: 0,
      prosLabCost: 0,
      prosProfit: 0,
      prosDoctor: 0,
      prosClinic: 0,
      doctorTotal: 0,
      clinicTotal: total,
      grandTotal: total,
    );

void main() {
  group('م485 — المصدرُ الهجينُ', () {
    late Directory tmp;
    late LocalDb db;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('hybrid_');
      db = LocalDb.open(p.join(tmp.path, 'h.db'), encryptionKey: 'd' * 64);
      db.setOwnerUid('owner-485');
      db.execute('''CREATE TABLE IF NOT EXISTS monthly_rollups (
        scope TEXT NOT NULL, month TEXT NOT NULL, payload TEXT NOT NULL,
        PRIMARY KEY (scope, month))''');
    });

    tearDown(() {
      db.close();
      tmp.deleteSync(recursive: true);
    });

    test('١ — الساخنُ حيٌّ', () {
      final now = DateTime.now();
      final month =
          '${now.year}-${now.month.toString().padLeft(2, '0')}';
      final r = monthReportHybrid(
        db,
        month,
        liveComputer: () => _dummyReport(12345),
        rollupsEnabled: true,
      );
      expect(r.status, HybridStatus.live);
      expect(r.report!.grandTotal, 12345);
    });

    test('٢ — الباردُ مع لقطةٍ: مختومٌ', () {
      // شهرٌ قديمٌ (أقدمُ من 6 أشهرَ).
      final old = DateTime.now().subtract(const Duration(days: 300));
      final month =
          '${old.year}-${old.month.toString().padLeft(2, '0')}';

      // اختم لقطةً.
      final rollup = MonthlyRollup(
        scope: 'all',
        month: month,
        report: _dummyReport(99999),
        fingerprint: {'row_count': 5},
        logicVersion: kProfitsLogicVersion,
        computedAt: DateTime.now().toIso8601String(),
        deviceId: 'test',
      );
      db.execute(
        'INSERT INTO monthly_rollups (scope, month, payload) VALUES (?, ?, ?)',
        ['all', month, jsonEncode(rollup.toJson())],
      );

      final r = monthReportHybrid(
        db,
        month,
        liveComputer: () => _dummyReport(11111), // لن يُستدعى
        rollupsEnabled: true,
      );
      expect(r.status, HybridStatus.sealed);
      expect(r.report!.grandTotal, 99999,
          reason: 'من اللقطةِ لا من الحسابِ الحيِّ');
    });

    test('٣ — الباردُ بلا لقطةٍ: جارٍ التحديثُ', () {
      final old = DateTime.now().subtract(const Duration(days: 300));
      final month =
          '${old.year}-${old.month.toString().padLeft(2, '0')}';

      final r = monthReportHybrid(
        db,
        month,
        liveComputer: () => _dummyReport(11111),
        rollupsEnabled: true,
      );
      expect(r.status, HybridStatus.updating);
      expect(r.report, isNull);
    });

    test('٤ — التراجعُ: مطفأٌ ⇒ حيٌّ', () {
      final old = DateTime.now().subtract(const Duration(days: 300));
      final month =
          '${old.year}-${old.month.toString().padLeft(2, '0')}';

      final r = monthReportHybrid(
        db,
        month,
        liveComputer: () => _dummyReport(77777),
        rollupsEnabled: false,
      );
      expect(r.status, HybridStatus.live);
      expect(r.report!.grandTotal, 77777);
    });
  });
}
