import 'dart:io';
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart'
    show editPatientCascadeDetailed;
import 'package:dental_clinic_flutter/features/patients/profile_actions.dart'
    show deletePatientData;
import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/features/appointments/booking_identity.dart';
import 'package:dental_clinic_flutter/features/expenses/withdrawal.dart';
import 'package:dental_clinic_flutter/features/patients/patients_tab.dart';
import 'package:dental_clinic_flutter/features/records/home_logic.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'staff_test_session.dart';

void main() {
  late ProviderContainer c;
  setUp(() {
    final tmp = Directory.systemTemp.createTempSync('booking-registration-');
    c = ProviderContainer(
      overrides: [
        staffAdminSession(),
        dbDirProvider.overrideWithValue(tmp.path),
      ],
    );
    addTearDown(() {
      c.dispose();
      tmp.deleteSync(recursive: true);
    });
  });
  test(
    'only explicit registration appears before first visit, in its own clinic',
    () {
      final repos = c.read(reposProvider);
      repos.appointments.upsertLocal({
        'id': 'one',
        'name': 'A',
        'clinic': 'C',
        'date': '2026-12-31',
        ...bookingLink(''),
      });
      expect(recentBookingNames(repos, ['C']), isEmpty);
      final pid = registerBooking(repos, repos.appointments.getById('one')!);
      expect(c.read(bookingFilesProvider('C')).single.agg.name, 'A');
      expect(c.read(bookingFilesProvider('D')), isEmpty);
      expect(recentBookingNames(repos, ['C']), ['A']);
      expect(recentBookingNames(repos, ['D']), isEmpty);
      expect(repos.records.getAll(), isEmpty);
      repos.patients.updateLocal(pid, {'last_visit': '2026-12-31'});
      c.read(patientsRevProvider.notifier).state++;
      expect(c.read(bookingFilesProvider('C')), isEmpty);
    },
  );
  test(
    'legacy ledger rows without creation times do not acquire a clock on import',
    () {
      final repos = c.read(reposProvider);
      repos.expenses.upsert({
        'id': 'old',
        'title': 'A',
        'date': '2026-12-31',
        'amount': 12,
        '_activityAt': 1800000000000,
      });
      final row = repos.expenses.getById('old')!;
      expect(row['created_at'], isNull);
      expect(ledgerTimeLabel(ledgerCreationTime(row)), '—');
    },
  );
  testWidgets('overdraft requires approval before one signed withdrawal', (
    t,
  ) async {
    final repos = c.read(reposProvider);
    repos.settings.set('app.config', {'salaryOverdraft': true});
    repos.employees.upsertLocal({
      'id': 'e',
      'name': 'E',
      'active': 1,
      'base_salary': 100,
      'created_at': '2026-12-01',
    });
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (ctx) => TextButton(
              onPressed: () async {
                final approval = await confirmSalaryLimit(
                  ctx,
                  repos,
                  'e',
                  '2026-12-31',
                  100.01,
                );
                if (approval != null) {
                  saveWithdrawal(
                    repos,
                    employeeId: 'e',
                    date: '2026-12-31',
                    amount: 100.01,
                    payment: 'كاش',
                    note: '',
                    approved: approval,
                  );
                }
              },
              child: const Text('سحب'),
            ),
          ),
        ),
      ),
    );
    for (final choice in ['إلغاء', 'موافق']) {
      await t.tap(find.text('سحب'));
      await t.pumpAndSettle();
      expect(find.text('تجاوز حد الراتب'), findsOneWidget);
      expect(repos.expenses.getAll(), isEmpty);
      await t.tap(find.text(choice));
      await t.pumpAndSettle();
    }
    expect(repos.expenses.getAll(), hasLength(1));
    expect(
      salaryView(
        repos,
        false,
        '2026-12',
        repos.employees.getById('e')!,
      ).remaining,
      closeTo(-.01, 1e-8),
    );
  });

  testWidgets(
    'same names require an explicit file choice and preserve its ID',
    (t) async {
      final repos = c.read(reposProvider);
      for (final id in ['code1', 'code2']) {
        repos.patients.upsertLocal({
          'id': id,
          'name': 'A',
          'file_code': id,
          'clinic_id': 'C',
        });
      }
      expect(selectedRegistryId(repos, 'A'), '');
      String? picked;
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => TextButton(
                onPressed: () async {
                  picked = (await chooseBookingFile(ctx, repos, 'A'))?.id;
                },
                child: const Text('اختيار'),
              ),
            ),
          ),
        ),
      );
      await t.tap(find.text('اختيار'));
      await t.pumpAndSettle();
      expect(picked, isNull);
      await t.tap(find.textContaining('code2'));
      await t.pumpAndSettle();
      expect(picked, 'code2');
    },
  );

  for (final op in ['rename', 'delete']) {
    test(
      'free booking is not affected by $op of another patient with same name',
      () {
        final r = c.read(reposProvider);
        r.patients.upsertLocal({
          'id': 'Guest',
          'name': 'Guest',
          'clinic_id': 'C',
        });
        r.appointments.upsertLocal({
          'id': 'appt',
          'name': 'Guest',
          'date': '2026-12-31',
          'clinic': 'C',
          ...bookingLink(''),
        });
        if (op == 'rename') {
          final result = editPatientCascadeDetailed(
            r,
            origName: 'Guest',
            newName: 'Other',
            sourcePatientId: 'Guest',
          );
          expect(result.blocked, isFalse);
          expect(r.patients.getAll().single['name'], 'Other');
        } else {
          deletePatientData(
            r,
            {},
            name: 'Guest',
            db: r.db,
            meter: c.read(storageMeterProvider),
          );
          expect(r.patients.getAll(), isEmpty);
        }
        final appt = r.appointments.getById('appt')!;
        expect(appt['name'], 'Guest');
        expect(appt['patient_id'], '');
        expect(appt['freeBooking'], 1);
      },
    );
  }
}
