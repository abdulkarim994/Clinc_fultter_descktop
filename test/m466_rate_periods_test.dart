import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/rates/rate_period_actions.dart';
import 'package:dental_clinic_flutter/data/rates/rate_snapshot.dart';
import 'package:dental_clinic_flutter/features/records/record_saver.dart'
    hide JMap;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'staff_test_session.dart' show staffAdminSession;

void main() {
  test('استبدال نطاق يحفظ الجزء السابق واللاحق من قاعدة النسبة', () {
    final rules = replaceRatePeriodRule(
      [
        {
          'id': 'old',
          'clinic': 'ع1',
          'treatmentId': 'حشو',
          'isPros': false,
          'doctorPct': 40,
          'from': '2026-01-01',
          'through': '',
        },
      ],
      {
        'id': 'new',
        'clinic': 'ع1',
        'treatmentId': 'حشو',
        'isPros': false,
        'doctorPct': 25,
        'from': '2026-03-01',
        'through': '2026-03-31',
      },
    );
    expect(rules, hasLength(3));
    final cfg = <String, Object?>{
      'ratesEnabled': true,
      clinicRatePeriodsKey: rules,
    };
    expect(
      resolveDoctorPct(
        cfg,
        clinic: 'ع1',
        service: 'حشو',
        effectiveDate: '2026-02-28',
      ),
      40,
    );
    expect(
      resolveDoctorPct(
        cfg,
        clinic: 'ع1',
        service: 'حشو',
        effectiveDate: '2026-03-15',
      ),
      25,
    );
    expect(
      resolveDoctorPct(
        cfg,
        clinic: 'ع1',
        service: 'حشو',
        effectiveDate: '2026-04-01',
      ),
      40,
    );
    expect(
      resolveDoctorPct(
        cfg,
        clinic: 'ع2',
        service: 'حشو',
        effectiveDate: '2026-03-15',
      ),
      50,
    );
    expect(
      buildRateSnapshot(
        cfg,
        clinic: 'ع1',
        service: 'حشو',
        effectiveDate: '2026-03-15',
      )['doctorPct'],
      25,
      reason: 'العمليات الجديدة تُجمّد نسبة الجدول حسب تاريخها',
    );
  });

  test('إعادة الحساب تغيّر لقطة السجل المحفوظ داخل النطاق فقط', () async {
    final tmp = Directory.systemTemp.createTempSync('m466_rates_');
    final container = ProviderContainer(
      overrides: [
        staffAdminSession(),
        dbDirProvider.overrideWithValue(tmp.path),
      ],
    );
    addTearDown(() {
      container.dispose();
      tmp.deleteSync(recursive: true);
    });
    final auth = container.read(authServiceProvider);
    await auth.register('rates@clinic.ly', 'secret12');
    await auth.login('rates@clinic.ly', 'secret12', remember: true);
    final repos = container.read(reposProvider);
    final cfg = <String, Object?>{
      'centerName': 'مركز',
      'clinics': ['ع1'],
      'services': ['حشو'],
      'payments': ['كاش'],
      'ratesEnabled': true,
      'clinicRates': {
        'clinics': {
          'ع1': {
            'treatments': {'حشو': 50},
          },
        },
      },
    };
    repos.settings.set('app.config', cfg);
    for (final (name, date) in [
      ('قبل', '2026-08-31'),
      ('داخل', '2026-09-15'),
      ('بعد', '2026-10-01'),
    ]) {
      saveNewRecord(
        repos,
        cfg,
        SaveRecordInput(
          name: name,
          date: date,
          amount: 1000,
          clinic: 'ع1',
          service: 'حشو',
          payment: 'كاش',
        ),
      );
    }
    final before = repos.records.getAll().singleWhere(
      (r) => r['name'] == 'داخل',
    );
    expect((before['_rateSnapshot'] as Map)['doctorPct'], 50);

    final changed = applyRateRulesToSavedRows(repos, [
      {
        'id': 'r1',
        'clinic': 'ع1',
        'treatmentId': 'حشو',
        'isPros': false,
        'doctorPct': 25,
        'from': '2026-09-01',
        'through': '2026-09-30',
      },
    ]);
    expect(changed, 1);
    final after = repos.records.getById('${before['id']}')!;
    expect((after['_rateSnapshot'] as Map)['doctorPct'], 25);
    final outside = [
      ...repos.records.getByDateRange('2026-08-01', '2026-08-31'),
      ...repos.records.getByDateRange('2026-10-01', '2026-10-31'),
    ];
    expect(outside, hasLength(2));
    expect(
      outside.every((r) => (r['_rateSnapshot'] as Map)['doctorPct'] == 50),
      isTrue,
      reason: 'لا يتغير أي سجل خارج الفترة المختارة',
    );
    expect(repos.records.getMonthlyTotals('2026-09', 50)!.doctorShare, 250);
  });
}
