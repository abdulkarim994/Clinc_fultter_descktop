import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/cloud/booking_alerts_transport.dart';
import 'package:dental_clinic_flutter/data/cloud/clinic_permissions.dart';
import 'package:dental_clinic_flutter/data/cloud/membership_transport.dart';
import 'package:dental_clinic_flutter/features/notifications/booking_alerts_screen.dart';
import 'package:dental_clinic_flutter/features/appointments/booking_scope.dart';
import 'package:dental_clinic_flutter/features/queue/queue_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class _Clinic extends MembershipController {
  @override
  MembershipState build() => const MembershipState(
    membership: Membership(
      tenantId: 'fixture-owner',
      role: 'clinic',
      clinics: ['عيادة تجريبية'],
      active: true,
      leaseDays: 7,
      lastRenewedAt: null,
      epoch: 1,
      isOwner: false,
      permissions: ClinicPermissions(patientsRecords: true, finance: true),
    ),
  );
}

void main() {
  test('queue rejects a stale foreign clinic and scopes future date hints', () {
    final dir = Directory.systemTemp.createTempSync('clinic-queue-');
    final c = ProviderContainer(overrides: [
      dbDirProvider.overrideWithValue(dir.path),
      membershipProvider.overrideWith(_Clinic.new),
    ]);
    addTearDown(() { c.dispose(); dir.deleteSync(recursive: true); });
    final queue = c.read(reposProvider).queue;
    queue.upsert({'id': 'own', 'clinic': 'عيادة تجريبية',
      'date': '2099-01-01', 'state': 'waiting'});
    queue.upsert({'id': 'other', 'clinic': 'عيادة أخرى',
      'date': '2099-02-01', 'state': 'waiting'});
    c.read(queueViewProvider.notifier).openClinic('عيادة أخرى');
    c.read(queueViewProvider.notifier).setDate('2099-02-01');
    expect(c.read(queueRowsProvider), isEmpty);
    expect(c.read(upcomingDatesProvider), ['2099-01-01']);
    c.read(queueViewProvider.notifier).openClinic('عيادة تجريبية');
    c.read(queueViewProvider.notifier).setDate('2099-01-01');
    expect(c.read(queueRowsProvider).single['id'], 'own');
  });

  test('background push is registered before slow application bootstrap', () {
    final source = File('lib/main.dart').readAsStringSync();
    final binding = source.indexOf('WidgetsFlutterBinding.ensureInitialized();');
    final handler = source.indexOf('registerAndroidBookingPushBackgroundHandler();', binding);
    final database = source.indexOf('AppLifecycleHub.instance.ensureAttached();', binding);
    expect(handler, greaterThan(binding));
    expect(handler, lessThan(database));
  });

  test('clinic booking scope denies foreign and unassigned cached rows', () {
    final rows = <Map<String, Object?>>[
      {'id': 'allowed', 'clinic': 'عيادة تجريبية'},
      {'id': 'foreign', 'clinic': 'عيادة أخرى'},
      {'id': 'unassigned', 'clinic': ''},
    ];
    expect(
      scopeClinicBookingRows(rows, {'عيادة تجريبية'}).map((r) => r['id']),
      ['allowed'],
    );
    expect(scopeClinicBookingRows(rows, {}).isEmpty, isTrue);
    expect(scopeClinicBookingRows(rows, null), same(rows));
  });
  test(
    'membership supplies header and writable clinics before settings sync',
    () {
      final dir = Directory.systemTemp.createTempSync('clinic-bootstrap-');
      final c = ProviderContainer(
        overrides: [
          dbDirProvider.overrideWithValue(dir.path),
          membershipProvider.overrideWith(_Clinic.new),
        ],
      );
      addTearDown(() {
        c.dispose();
        dir.deleteSync(recursive: true);
      });
      expect(c.read(appConfigProvider), isEmpty);
      expect(c.read(centerNameProvider), 'عيادة تجريبية');
      expect(c.read(clinicsProvider), ['عيادة تجريبية']);
      expect(c.read(writableClinicsProvider), ['عيادة تجريبية']);
      expect(c.read(clinicDestinationAllowedProvider('clinics')), isTrue);
      expect(c.read(clinicDestinationAllowedProvider('finance')), isTrue);
      // Read flags must not accidentally grant clinical/financial writes.
      expect(c.read(clinicMutationAllowedProvider), isFalse);
      expect(
        () => guardClinicWrite(
          c.read(membershipProvider).membership!,
          'records',
          {'clinic': 'عيادة تجريبية'},
        ),
        throwsA(isA<ClinicPermissionDeniedException>()),
      );
    },
  );

  test(
    'all inbox callers share one flight including pagination serialization',
    () async {
      var active = 0, maxActive = 0, calls = 0;
      final release = Completer<void>();
      final repo = SupabaseBookingAlertsTransport(
        baseUrl: 'https://example.invalid',
        anonKey: 'fixture',
        accessToken: () async => 'fixture',
        httpClient: MockClient((request) async {
          calls++;
          active++;
          maxActive = active > maxActive ? active : maxActive;
          await release.future;
          active--;
          return http.Response(jsonEncode({'events': []}), 200);
        }),
      );
      final a = repo.getClinicInbox(), b = repo.getClinicInbox();
      final pageTwo = repo.getClinicInbox(after: '10');
      await Future<void>.delayed(Duration.zero);
      expect(calls, 1);
      release.complete();
      await Future.wait([a, b, pageTwo]);
      expect(calls, 2);
      expect(maxActive, 1);
    },
  );

  test('failed inbox has shared exponential cooldown then retries', () async {
    var now = DateTime.utc(2026, 1, 1), calls = 0;
    final repo = SupabaseBookingAlertsTransport(
      baseUrl: 'https://example.invalid',
      anonKey: 'fixture',
      accessToken: () async => 'fixture',
      clock: () => now,
      httpClient: MockClient((request) async {
        calls++;
        return calls < 3
            ? http.Response('{"error":"timeout"}', 500)
            : http.Response('{"events":[]}', 200);
      }),
    );
    Future<void> fails() => expectLater(
      repo.getClinicInbox(),
      throwsA(isA<BookingAlertsException>()),
    );
    await fails();
    for (var i = 0; i < 8; i++) {
      await fails();
    }
    expect(calls, 1);
    now = now.add(const Duration(seconds: 2));
    await fails();
    expect(calls, 2);
    now = now.add(const Duration(seconds: 3));
    await fails();
    expect(calls, 2);
    now = now.add(const Duration(seconds: 1));
    expect((await repo.getClinicInbox()).events, isEmpty);
    expect(calls, 3);
  });

  for (final state in [
    'pending',
    'leased',
    'disabled',
    'failed',
    'sent',
    'received',
  ]) {
    testWidgets('check marks never imply delivery for $state', (t) async {
      final e = BookingAlertEvent(
        eventId: 'fixture-event',
        entity: 'appointments',
        bookingId: 'fixture',
        clinicId: 'عيادة تجريبية',
        revision: 1,
        deliveryState: state,
      );
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(body: BookingAlertReadBadge(event: e, compact: true)),
        ),
      );
      final icon = t.widget<Icon>(find.byType(Icon).first);
      expect(icon.icon, switch (state) {
        'sent' => Icons.done_rounded,
        'received' => Icons.done_all_rounded,
        'failed' => Icons.error_outline_rounded,
        _ => Icons.schedule_rounded,
      });
    });
  }
}
