/// م485 — اختبارُ المصدرِ الهجينِ.
///
/// 1. الشهرُ الساخنُ: يُحسَب حياً.
/// 2. الشهرُ الباردُ مع لقطةٍ: من اللقطةِ.
/// 3. الشهرُ الباردُ بلا لقطةٍ: «جارٍ التحديثُ».
/// 4. التراجعُ (مطفأٌ): حيٌّ دائماً.
/// 5. مطابقةٌ ذهبيةٌ: الهجينُ == الحيُّ لكلِّ شهرٍ وسنةٍ على بياناتٍ كاملة.
/// 6. بعدَ إخلاءِ الأشهرِ الباردةِ: الأرقامُ نفسُها من اللقطاتِ.
/// 7. سنةٌ بلا لقطاتٍ: «جارٍ التحديثُ» بلا انهيار.
/// 8. سنواتُ اللقطاتِ تُضمُّ إلى السنواتِ المحليةِ.
library;

import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/features/finance/profits_logic.dart';
import 'package:dental_clinic_flutter/features/finance/profits_source.dart';
import 'package:dental_clinic_flutter/features/finance/rollups_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

typedef _JMap = Map<String, Object?>;

/// صفوفٌ محليةٌ كاملةٌ: 3 سجلاتٍ لكلِّ شهرٍ من [year] (كاش/تحويل).
List<_JMap> _rowsForYear(String year) {
  final rows = <_JMap>[];
  for (var i = 0; i < 12; i++) {
    final m = '$year-${'${i + 1}'.padLeft(2, '0')}';
    for (var k = 0; k < 3; k++) {
      rows.add({
        'id': 'r-$m-$k',
        'date': '$m-${(k + 1).toString().padLeft(2, '0')}',
        'payment': k == 0 ? 'كاش' : 'تحويل',
        'amount': 100 + i * 10 + k,
        'clinic': 'عيادة أ',
        'service': 'حشو',
        'isDebt': 0,
        'isPros': 0,
        'isDebtPayment': 0,
      });
    }
  }
  return rows;
}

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

    /// يختم لقطةً لشهرٍ في القاعدة.
    void seal(String month, MonthlyReport report) {
      final rollup = MonthlyRollup(
        scope: 'all',
        month: month,
        report: report,
        fingerprint: {'row_count': 1},
        logicVersion: kProfitsLogicVersion,
        computedAt: DateTime.now().toIso8601String(),
        deviceId: 'test',
      );
      db.execute(
        'INSERT OR REPLACE INTO monthly_rollups (scope, month, payload) '
        'VALUES (?, ?, ?)',
        ['all', month, jsonEncode(rollup.toJson())],
      );
    }

    test('٥ — مطابقةٌ ذهبيةٌ: الهجينُ == الحيُّ', () {
      final year = '${DateTime.now().year}';
      final rows = _rowsForYear(year);
      final golden = yearReport(
        year,
        records: rows,
        prosthetics: const [],
        debts: const [],
        doctorPct: 50,
      );

      // لقطةٌ لكلِّ شهرٍ محسوبةٌ من الصفوفِ الكاملةِ نفسِها.
      for (var i = 0; i < 12; i++) {
        final m = '$year-${'${i + 1}'.padLeft(2, '0')}';
        seal(m,
            getMonthlyReport(rows, const [], const [], m, 50));
      }

      final hy = yearReportHybrid(
        db,
        year,
        liveComputer: (m) =>
            getMonthlyReport(rows, const [], const [], m, 50),
        rollupsEnabled: true,
      );
      expect(hy.report, isNotNull);
      expect(hy.report!.revenue, golden.revenue, reason: 'إيرادُ السنة');
      expect(hy.report!.doctor, golden.doctor, reason: 'ربحُ الطبيبِ');
      expect(hy.report!.clinic, golden.clinic, reason: 'ربحُ العيادةِ');
      expect(hy.report!.lab, golden.lab, reason: 'المختبراتُ');

      // ولكلِّ شهرٍ على حدة.
      for (final mr in golden.months) {
        final hr = monthReportHybrid(
          db,
          mr.month,
          liveComputer: () =>
              getMonthlyReport(rows, const [], const [], mr.month, 50),
          rollupsEnabled: true,
        );
        expect(hr.report, isNotNull);
        expect(hr.report!.grandTotal, mr.revenue,
            reason: 'شهرُ ${mr.month} — قرشاً بقرشٍ');
      }
    });

    test('٦ — بعدَ إخلاءِ الأشهرِ الباردةِ: الأرقامُ هي هي', () {
      // سنةٌ ماضيةٌ كاملةٌ ⇒ كلُّ أشهرِها باردةٌ مهما كان شهرُ التشغيل.
      final year = '${DateTime.now().year - 1}';
      final rows = _rowsForYear(year);
      final golden = yearReport(
        year,
        records: rows,
        prosthetics: const [],
        debts: const [],
        doctorPct: 50,
      );
      for (var i = 0; i < 12; i++) {
        final m = '$year-${'${i + 1}'.padLeft(2, '0')}';
        seal(m,
            getMonthlyReport(rows, const [], const [], m, 50));
      }

      // نحاكي الإخلاءَ: نحذفُ صفوفَ الأشهرِ الباردةِ (أقدمَ من النافذةِ).
      final now = DateTime.now();
      final cutoff = DateTime(now.year, now.month - kHotWindowMonths, 1);
      String monthOf(_JMap r) => '${r['date']}'.substring(0, 7);
      final evicted = [
        for (final r in rows)
          if (!DateTime.parse('${monthOf(r)}-01').isBefore(cutoff)) r,
      ];
      expect(evicted.length, lessThan(rows.length),
          reason: 'يجب أن يكونَ قد أُخليَ شهرٌ باردٌ واحدٌ على الأقل');

      final hy = yearReportHybrid(
        db,
        year,
        liveComputer: (m) =>
            getMonthlyReport(evicted, const [], const [], m, 50),
        rollupsEnabled: true,
      );
      expect(hy.report, isNotNull);
      expect(hy.report!.revenue, golden.revenue,
          reason: 'اللقطةُ حَفِظت الرقمَ رغمَ الإخلاءِ');
      expect(hy.report!.doctor, golden.doctor);
      expect(hy.report!.clinic, golden.clinic);
    });

    test('٧ — سنةٌ بلا لقطاتٍ: جارٍ التحديثُ بلا انهيار', () {
      final hy = yearReportHybrid(
        db,
        '2020', // كلُّ أشهرِها باردةٌ بلا لقطاتٍ.
        liveComputer: (_) => _dummyReport(0),
        rollupsEnabled: true,
      );
      expect(hy.status, HybridStatus.updating);
      expect(hy.report, isNull);
    });

    test('٨ — سنواتُ اللقطاتِ تُضمُّ إلى السنواتِ المحليةِ', () {
      seal('2001-05', _dummyReport(1));
      final ys = profitYearsHybrid(db, localYears: const ['2019']);
      expect(ys, contains('2001'));
      expect(ys, contains('2019'));
      expect(ys, contains('${DateTime.now().year}'));
      for (var i = 0; i + 1 < ys.length; i++) {
        expect(ys[i].compareTo(ys[i + 1]) >= 0, isTrue,
            reason: 'ترتيبٌ تنازليّ');
      }
    });
  });
}
