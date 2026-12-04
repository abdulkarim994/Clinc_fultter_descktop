import 'package:dental_clinic_flutter/data/rates/rate_snapshot.dart'
    show ratesFeatureEnabled;
import 'package:dental_clinic_flutter/features/finance/money_snapshots.dart';
import 'package:dental_clinic_flutter/features/finance/profits_logic.dart';
import 'package:flutter_test/flutter_test.dart';

const _month = '2026-12';

JMap _record({String clinic = 'clinic-a', num amount = 100, num? frozenPct}) =>
    {
      'id': 'record-$clinic',
      'date': '$_month-01',
      'service': 'حشو',
      'clinic': clinic,
      'payment': 'كاش',
      'amount': amount,
      if (frozenPct != null) '_rateSnapshot': {'doctorPct': frozenPct},
    };

void main() {
  group('moneyDoctorPctOf', () {
    for (final c in <({String name, JMap cfg, num expected})>[
      (name: 'numeric zero', cfg: {'doctorPct': 0}, expected: 0),
      (name: 'string zero', cfg: {'doctorPct': '0'}, expected: 0),
      (name: 'Arabic zero', cfg: {'doctorPct': '٠'}, expected: 0),
      (name: '100 percent', cfg: {'doctorPct': 100}, expected: 100),
      (name: 'below bounds', cfg: {'doctorPct': -1}, expected: 0),
      (name: 'above bounds', cfg: {'doctorPct': 101}, expected: 100),
      (name: 'fractional rate', cfg: {'doctorPct': 37.5}, expected: 37.5),
      (name: 'Arabic rate', cfg: {'doctorPct': '٤٠٫٥'}, expected: 40.5),
      (name: 'absent rate', cfg: {}, expected: 50),
      (name: 'null rate', cfg: {'doctorPct': null}, expected: 50),
      (name: 'empty rate', cfg: {'doctorPct': ''}, expected: 50),
      (name: 'blank rate', cfg: {'doctorPct': ' \t '}, expected: 50),
      (name: 'invalid rate', cfg: {'doctorPct': 'invalid'}, expected: 50),
      (name: 'NaN rate', cfg: {'doctorPct': double.nan}, expected: 50),
      (
        name: 'infinite rate',
        cfg: {'doctorPct': double.infinity},
        expected: 50,
      ),
    ]) {
      for (final ratesOn in [true, false]) {
        test('${c.name}, ratesOn=$ratesOn governs the config flag', () {
          for (final configFlag in <bool?>[null, true, false]) {
            final cfg = Map<String, Object?>.unmodifiable({
              ...c.cfg,
              'ratesEnabled': ?configFlag,
            });

            expect(
              moneyDoctorPctOf(cfg, ratesOn),
              ratesOn ? c.expected : 0,
              reason: 'ratesEnabled=$configFlag must not override ratesOn',
            );
          }
        });
      }
    }
  });

  group('zero fallback and frozen historical rates', () {
    for (final cfg in <JMap>[
      {'ratesEnabled': true, 'doctorPct': 0},
      {'ratesEnabled': false, 'doctorPct': 100},
    ]) {
      for (final frozenPct in <num?>[null, 40]) {
        test('config=$cfg, frozenPct=$frozenPct', () {
          final doctorPct = moneyDoctorPctOf(cfg, ratesFeatureEnabled(cfg));
          final records = [_record(frozenPct: frozenPct)];
          final expectedDoctor = frozenPct ?? 0;

          final report = getMonthlyReport(records, [], [], _month, doctorPct);
          final money = computeMonthMoney(
            month: _month,
            records: records,
            prosthetics: [],
            debts: [],
            doctorPct: doctorPct,
            expensesCents: 0,
          );

          expect(report.recCount, 1);
          expect(report.grandTotal, 100);
          expect(report.recDoctor, expectedDoctor);
          expect(report.doctorTotal, expectedDoctor);
          expect(report.clinicTotal, 100 - expectedDoctor);
          expect(money.main['report/grandTotal'], 10000);
          expect(money.main['report/recDoctor'], expectedDoctor * 100);
          expect(money.main['report/doctorTotal'], expectedDoctor * 100);
          expect(
            money.main['report/clinicTotal'],
            (100 - expectedDoctor) * 100,
          );
          expect(money.clinics.single.doctor, expectedDoctor * 100);
        });
      }
    }
  });

  test(
    'historical whole-unit rounding: clinic shares sum to 2, combined month doctor share is 1',
    () {
      final cfg = <String, Object?>{'doctorPct': 50};
      final doctorPct = moneyDoctorPctOf(cfg, ratesFeatureEnabled(cfg));
      final records = [
        _record(clinic: 'clinic-a', amount: 1),
        _record(clinic: 'clinic-b', amount: 1),
      ];

      final report = getMonthlyReport(records, [], [], _month, doctorPct);
      final rows = monthlyClinicRows(
        _month,
        records: records,
        prosthetics: [],
        debts: [],
        clinics: [],
        doctorPct: doctorPct,
      );
      final money = computeMonthMoney(
        month: _month,
        records: records,
        prosthetics: [],
        debts: [],
        doctorPct: doctorPct,
        expensesCents: 0,
      );

      // Historical policy: each clinic rounds 0.5 to 1; the combined 1 stays 1.
      // This difference is intentional, not a reconciliation to be fixed here.
      expect(rows, hasLength(2));
      expect(rows.map((r) => r.doctor), everyElement(1));
      expect(rows.fold<num>(0, (sum, r) => sum + r.doctor), 2);
      expect(report.recTotal, 2);
      expect(report.recDoctor, 1);
      expect(report.doctorTotal, 1);
      expect(report.clinicTotal, 1);
      expect(money.clinics, hasLength(2));
      expect(money.clinics.map((r) => r.doctor), everyElement(100));
      expect(money.clinics.fold<int>(0, (sum, r) => sum + r.doctor), 200);
      expect(money.main['report/doctorTotal'], 100);
      expect(money.main['report/clinicTotal'], 100);
      expect(money.main['report/grandTotal'], 200);
    },
  );
}
