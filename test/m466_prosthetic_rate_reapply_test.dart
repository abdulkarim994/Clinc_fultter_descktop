import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/rates/rate_period_actions.dart';
import 'package:dental_clinic_flutter/features/finance/debt_actions.dart'
    show cancelDebtInstallment;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'staff_test_session.dart' show staffAdminSession;

void main() {
  test(
    'تغيير نطاق تركيبات يعيد تقسيم دفعة الفترة فقط ويحفظ بقية الدين',
    () async {
      final tmp = Directory.systemTemp.createTempSync('m466_pros_');
      final c = ProviderContainer(
        overrides: [
          staffAdminSession(),
          dbDirProvider.overrideWithValue(tmp.path),
        ],
      );
      addTearDown(() {
        c.dispose();
        tmp.deleteSync(recursive: true);
      });
      final auth = c.read(authServiceProvider);
      await auth.register('pros@clinic.ly', 'secret12');
      await auth.login('pros@clinic.ly', 'secret12', remember: true);
      final repos = c.read(reposProvider);
      final cfg = <String, Object?>{'ratesEnabled': true, 'doctorPct': 40};
      const snap = <String, Object?>{
        'v': 1,
        'clinicId': 'ع1',
        'treatmentId': '__prosthetics__',
        'isPros': true,
        'doctorPct': 40,
        'clinicPct': 60,
      };
      repos.prosthetics.upsertLocal({
        'id': 'p1',
        'date': '2026-09-15',
        'name': 'مريض',
        'patient_name': 'مريض',
        'total': 5000,
        'labValue': 1000,
        'doctorShare': 1600,
        'clinicShare': 2400,
        '_rateSnapshot': snap,
        'isDebt': 1,
        'payment': 'دين',
        'clinic': 'ع1',
        'clinic_id': 'ع1',
        '_t': 'p',
      });
      repos.debts.upsertLocal({
        'id': 'd1',
        'date': '2026-07-10',
        'name': 'مريض',
        'patient_name': 'مريض',
        'type': 'prosthetic',
        'status': 'partial',
        'total': 5000,
        'totalAmount': 5000,
        'labValue': 1000,
        'labPaid': 1000,
        'paidAmount': 3000,
        'remaining': 2000,
        'doctorEarned': 800,
        'clinic': 'ع1',
        'clinic_id': 'ع1',
        'service': 'تركيبات',
        'prostheticId': 'p1',
        'installments': [
          {
            'id': 'i1',
            'amount': 2000,
            'date': '2026-07-10',
            'recordId': 'r1',
            'payment': 'كاش',
          },
          {
            'id': 'i2',
            'amount': 1000,
            'date': '2026-09-15',
            'recordId': 'r2',
            'payment': 'كاش',
          },
        ],
        '_t': 'd',
      });
      for (final (id, date, amount, lab, doctor) in [
        ('r1', '2026-07-10', 2000, 1000, 400),
        ('r2', '2026-09-15', 1000, 0, 400),
      ]) {
        repos.records.upsertLocal({
          'id': id,
          'date': date,
          'name': 'مريض',
          'patient_name': 'مريض',
          'amount': amount,
          '_fullAmount': amount,
          '_labAmount': lab,
          '_docAmount': doctor,
          '_rateSnapshot': snap,
          'clinic': 'ع1',
          'clinic_id': 'ع1',
          'service': 'دفعة تركيبات',
          'payment': 'كاش',
          'isDebt': 0,
          'isPros': 0,
          'isDebtPayment': 1,
          'debtId': 'd1',
          '_t': 'r',
        });
      }

      final changed = applyRateRulesToSavedRows(repos, [
        {
          'id': 'rate-sep',
          'clinic': 'ع1',
          'treatmentId': '__prosthetics__',
          'isPros': true,
          'doctorPct': 25,
          'from': '2026-09-01',
          'through': '2026-09-30',
        },
      ]);
      expect(changed, 2);
      expect(repos.prosthetics.getById('p1')!['doctorShare'], 1000);
      expect(repos.prosthetics.getById('p1')!['clinicShare'], 3000);
      expect(repos.records.getById('r1')!['_docAmount'], 400);
      expect(repos.records.getById('r2')!['_docAmount'], 250);
      expect(repos.debts.getById('d1')!['doctorEarned'], 650);

      expect(cancelDebtInstallment(repos, cfg, 'd1', 'i2'), isTrue);
      expect(repos.records.getById('r2'), isNull);
      expect(repos.debts.getById('d1')!['doctorEarned'], 400);
    },
  );
}
