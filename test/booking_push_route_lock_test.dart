import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/cloud/booking_alerts_transport.dart';
import 'package:dental_clinic_flutter/data/cloud/membership_transport.dart';
import 'package:dental_clinic_flutter/data/push/android_booking_push.dart';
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

class _Push extends AndroidBookingPushManager {
  void Function(String)? opened;
  @override
  bool get isSupported => true;
  @override
  Future<bool> registerForClinicAccount({
    required String userId,
    required SupabaseBookingAlertsTransport transport,
    required void Function(String eventId) onOpened,
  }) async {
    opened = onOpened;
    return true;
  }

  @override
  Future<void> unregisterForCurrentSession() async => opened = null;
}

class _Alerts implements BookingAlertsRepository {
  int reads = 0;
  int details = 0;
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
    details++;
    return const BookingEventDetails(
      event: event,
      booking: {'name': 'private patient'},
    );
  }

  @override
  Future<BookingReadReceipt> markRead(String eventId, int revision) async {
    reads++;
    return BookingReadReceipt(
      eventId: eventId,
      revision: revision,
      userId: 'clinic-user',
      label: 'reader',
      readAt: DateTime.utc(2026),
    );
  }

  @override
  Stream<void> ownerChanges(String ownerId) => const Stream<void>.empty();
  @override
  Stream<void> clinicInboxChanges() => const Stream<void>.empty();

  @override
  Future<bool> markReceived(String eventId, {String? deliveryId}) async => true;

  @override
  Future<Set<String>> markReceivedMany(List<String> eventIds) async =>
      eventIds.toSet();

  @override
  Future<bool> getAutoSendEnabled() async => true;

  @override
  Future<void> setAutoSendEnabled(bool enabled) async {}

  @override
  Future<List<BookingAlertEvent>> getOwnerAlerts(
    String entity,
    List<String> bookingIds,
  ) async => [];
  @override
  Future<void> resend(String eventId) async {}
}

void main() {
  testWidgets(
    'push tap waits for PIN unlock and relock closes booking details',
    (tester) async {
      final dir = Directory.systemTemp.createTempSync('booking_route_lock_');
      final push = _Push();
      final alerts = _Alerts();
      final container = ProviderContainer(
        overrides: [
          dbDirProvider.overrideWithValue(dir.path),
          authProvider.overrideWith(_Auth.new),
          membershipProvider.overrideWith(_Membership.new),
          androidBookingPushManagerProvider.overrideWithValue(push),
          bookingAlertsTransportProvider.overrideWithValue(
            SupabaseBookingAlertsTransport(
              baseUrl: 'https://unused.test',
              anonKey: 'anon',
              accessToken: () async => null,
            ),
          ),
          bookingAlertsRepositoryProvider.overrideWithValue(alerts),
          appConfigProvider.overrideWithValue(const {
            'clinics': ['A'],
            'bookingSystem': 'traditional',
          }),
        ],
      );
      container.read(lockedProvider.notifier).state = true;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: AppShellScreen()),
        ),
      );
      await tester.pump();
      expect(push.opened, isNotNull);
      push.opened!('event');
      await tester.pump();
      expect(find.byType(BookingAlertsInboxScreen), findsNothing);
      expect(alerts.details, 0);
      expect(alerts.reads, 0);
      container.read(lockedProvider.notifier).state = false;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
      expect(find.text('private patient'), findsOneWidget);
      expect(alerts.reads, 1);
      container.read(lockedProvider.notifier).state = true;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(BookingAlertsInboxScreen), findsNothing);
      expect(find.text('private patient'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
      dir.deleteSync(recursive: true);
    },
  );
}
