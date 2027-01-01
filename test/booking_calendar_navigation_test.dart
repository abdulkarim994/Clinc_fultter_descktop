import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:dental_clinic_flutter/features/appointments/appointments_tab.dart';
import 'package:dental_clinic_flutter/core/utils/js_compat.dart'
    show getCurrentDate;
import 'package:dental_clinic_flutter/features/notifications/clinic_delivery_acker.dart';
import 'package:dental_clinic_flutter/features/notifications/owner_booking_alerts.dart';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/cloud/booking_alerts_transport.dart';
import 'package:dental_clinic_flutter/data/cloud/membership_transport.dart';
import 'package:dental_clinic_flutter/features/auth/auth_service.dart';
import 'package:dental_clinic_flutter/features/auth/idle_lock.dart';
import 'package:dental_clinic_flutter/features/notifications/booking_alerts_screen.dart';
import 'package:dental_clinic_flutter/features/shell/app_shell.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Auth extends AuthController {
  @override
  AuthState build() => const SignedIn(
    AuthUser(uid: 'clinic-user', email: 'clinic@example.test'),
  );
}

class _Membership extends MembershipController {
  @override
  MembershipState build() => const MembershipState(
    membership: Membership(
      tenantId: 'owner',
      role: 'clinic',
      clinics: ['A'],
      active: true,
      leaseDays: 7,
      lastRenewedAt: null,
      epoch: 1,
      isOwner: false,
    ),
  );
}

class _Alerts implements BookingAlertsRepository {
  bool cancelled = false;
  static const event = BookingAlertEvent(
    eventId: 'event',
    entity: 'appointments',
    bookingId: 'a',
    clinicId: 'A',
    revision: 1,
  );
  @override
  Future<BookingAlertPage> getClinicInbox({
    String? after,
    int limit = 50,
  }) async => const BookingAlertPage(events: [event]);
  @override
  Future<BookingEventDetails> getEventDetails(String eventId) async {
    expect(eventId, event.eventId);
    return BookingEventDetails(
      event: event,
      booking: {
        'id': 'a',
        'date': getCurrentDate(),
        'status': cancelled ? 'cancelled' : 'pending',
        'name': 'test booking',
        'clinic': 'A',
      },
    );
  }

  @override
  Stream<void> clinicInboxChanges() => const Stream.empty();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  for (final desktop in [false, true]) {
    for (final cancel in [false, true]) {
      testWidgets('Direct open desktop=$desktop cancellation=$cancel', (
        tester,
      ) async {
        tester.view.physicalSize = desktop
            ? const Size(1440, 900)
            : const Size(385, 810);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        debugDefaultTargetPlatformOverride = desktop
            ? TargetPlatform.windows
            : TargetPlatform.android;
        addTearDown(() {
          debugDefaultTargetPlatformOverride = null;
        });
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );

        final dir = Directory.systemTemp.createTempSync('booking_route_lock_');
        final alerts = _Alerts()..cancelled = cancel;
        final container = ProviderContainer(
          overrides: [
            dbDirProvider.overrideWithValue(dir.path),
            authProvider.overrideWith(_Auth.new),
            membershipProvider.overrideWith(_Membership.new),
            bookingAlertsRepositoryProvider.overrideWithValue(alerts),
          ],
        );

        container.read(lockedProvider.notifier).state = false;
        container.read(apptViewTabProvider.notifier).state = 2;
        addTearDown(() {
          container.dispose();
          dir.deleteSync(recursive: true);
        });
        final repos = container.read(reposProvider);
        // Five appointments share a narrow column. The requested row is far
        // enough down the list that a phone does not lay it out initially.
        for (int n = 0; n < 40; n++) {
          repos.appointments.upsert({
            'id': n == 39 ? 'a' : 'row$n',
            'date': getCurrentDate(),
            'time':
                '${(8 + n ~/ 5).toString().padLeft(2, '0')}:${(10 + n % 5)}',
            'clinic': 'A',
            'clinic_id': 'A',
            'status': cancel ? 'cancelled' : 'pending',
            'archivedOn': cancel ? getCurrentDate() : '',
            'name': 'test booking $n',
            'patient_name': 'test booking $n',
          });
        }
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const MaterialApp(home: AppShellScreen()),
          ),
        );
        await tester.pump();
        container.read(bookingOpenRequestProvider.notifier).state = (
          uid: 'clinic-user',
          id: 'event',
        );
        for (int i = 0; i < 15; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(find.byType(BookingAlertsInboxScreen), findsNothing);
        expect(find.text('اختر العيادة'), findsNothing);
        expect(container.read(centerNameProvider), 'A');
        expect(container.read(newBookingBadgeProvider), contains('a'));
        if (!desktop) {
          expect(container.read(apptViewTabProvider), cancel ? 1 : 0);
          final card = find.byKey(Key(cancel ? 'appt-undone-a' : 'appt-row-a'));
          expect(card, findsOneWidget);
          expect(tester.getCenter(card).dy, inInclusiveRange(0.0, 810.0));
        } else {
          expect(
            find.byKey(const Key('appt-week-focused-card')),
            findsOneWidget,
          );
        }
        await tester.pumpWidget(const SizedBox.shrink());
        debugDefaultTargetPlatformOverride = null;
      });
    }
  }
}
