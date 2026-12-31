import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dental_clinic_flutter/data/cloud/booking_alerts_transport.dart';
import 'package:dental_clinic_flutter/features/notifications/booking_alerts_screen.dart';

class _FakeBookingAlertsRepository implements BookingAlertsRepository {
  _FakeBookingAlertsRepository(this.events);

  final List<BookingAlertEvent> events;
  int markReadCalls = 0;
  int inboxCalls = 0;
  final received = <String>[];
  int resendCalls = 0;
  Completer<void>? detailGate;
  Completer<Set<String>>? receiptGate;

  @override
  Future<BookingAlertPage> getClinicInbox({
    String? after,
    int limit = 50,
  }) async { inboxCalls++; return BookingAlertPage(events: events); }

  @override
  Future<BookingEventDetails> getEventDetails(String eventId) async {
    await detailGate?.future;
    final event = events.singleWhere((item) => item.eventId == eventId);
    return BookingEventDetails(
      event: event,
      booking: const {'name': 'سارة', 'date': '2026-12-08', 'time': '10:00'},
    );
  }

  @override
  Future<BookingReadReceipt> markRead(String eventId, int revision) async {
    markReadCalls++;
    return BookingReadReceipt(
      eventId: eventId,
      revision: revision,
      userId: 'reader',
      label: 'العيادة',
      readAt: DateTime.utc(2026, 12, 8),
    );
  }

  @override
  Stream<void> ownerChanges(String ownerId) => const Stream<void>.empty();
  @override
  Stream<void> clinicInboxChanges() => const Stream<void>.empty();

  @override
  Future<bool> markReceived(String eventId, {String? deliveryId}) async {
    received.add(eventId);
    return true;
  }

  @override
  Future<Set<String>> markReceivedMany(List<String> eventIds) async {
    received.addAll(eventIds);
    return receiptGate?.future ?? eventIds.toSet();
  }

  @override
  Future<bool> getAutoSendEnabled() async => true;

  @override
  Future<void> setAutoSendEnabled(bool enabled) async {}

  @override
  Future<List<BookingAlertEvent>> getOwnerAlerts(
    String entity,
    List<String> bookingIds,
  ) async => events;

  @override
  Future<void> resend(String eventId) async {
    resendCalls++;
  }
}

BookingAlertEvent _event({
  List<BookingReadReceipt> readBy = const [],
  String deliveryState = 'pending',
  String bookingKind = 'new',
  String bookingStatus = 'scheduled',
}) => BookingAlertEvent(
  eventId: 'evt-1',
  entity: 'appointments',
  bookingId: 'booking-1',
  clinicId: 'عيادة 1',
  revision: 2,
  readBy: readBy,
  deliveryState: deliveryState,
  bookingKind: bookingKind,
  bookingStatus: bookingStatus,
);

void main() {
  testWidgets('direct notification opens without an inbox scan', (tester) async {
    const e = BookingAlertEvent(
      eventId: 'direct', entity: 'appointments', bookingId: 'a',
      clinicId: 'A', revision: 1,
    );
    final repo = _FakeBookingAlertsRepository([e]);
    BookingEventDetails? opened;
    await tester.pumpWidget(MaterialApp(home: BookingAlertsInboxScreen(
      repository: repo, initialEventId: 'direct',
      onBookingOpened: (value) => opened = value,
    )));
    await tester.pumpAndSettle();
    expect(repo.inboxCalls, 0);
    expect(repo.markReadCalls, 1);
    expect(opened?.event.eventId, 'direct');
  });
  testWidgets('cancelled detail explains cancellation and treatment', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold(
      body: BookingAlertDetailSheet(details: BookingEventDetails(
        event: BookingAlertEvent(
          eventId: 'cancel', entity: 'appointments', bookingId: 'gone',
          clinicId: 'A', revision: 1, kind: 'booking_cancelled',
        ),
        booking: {'name': 'مريض تجريبي', 'service': 'علاج تجريبي',
          'date': '2027-01-01', 'time': '18:00'},
      )),
    )));
    expect(find.text('تم إلغاء هذا الحجز'), findsOneWidget);
    expect(find.text('علاج تجريبي'), findsOneWidget);
  });

  testWidgets(
    'locking during detail fetch prevents receipt and patient display',
    (tester) async {
      final repo = _FakeBookingAlertsRepository([_event()]);
      repo.detailGate = Completer<void>();
      var allowed = true;
      await tester.pumpWidget(
        MaterialApp(
          home: BookingAlertsInboxScreen(
            repository: repo,
            canOpenBooking: () => allowed,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('booking-alert-evt-1')));
      await tester.pump();
      allowed = false;
      repo.detailGate!.complete();
      await tester.pumpAndSettle();
      expect(repo.markReadCalls, 0);
      expect(find.text('سارة'), findsNothing);
      expect(find.text('تفاصيل الموعد'), findsNothing);
    },
  );

  testWidgets('owner badge is grey when unread and blue when a clinic reads', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: BookingAlertReadBadge(event: null)),
      ),
    );
    expect(find.byIcon(Icons.schedule_rounded), findsOneWidget);
    expect(
      (tester.widget<Icon>(find.byIcon(Icons.schedule_rounded))).color,
      Colors.grey.shade500,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BookingAlertReadBadge(
            event: _event(
              readBy: [
                BookingReadReceipt(
                  eventId: 'evt-1',
                  revision: 2,
                  userId: 'u1',
                  label: 'عيادة 1',
                  readAt: DateTime.utc(2026, 12, 8),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    expect(
      (tester.widget<Icon>(find.byIcon(Icons.done_all_rounded))).color,
      const Color(0xFF34B7F1),
    );
  });

  testWidgets(
    'clinic inbox marks the event read only after opening its details',
    (tester) async {
      final repo = _FakeBookingAlertsRepository([_event()]);
      await tester.pumpWidget(
        MaterialApp(home: BookingAlertsInboxScreen(repository: repo)),
      );
      await tester.pumpAndSettle();
      expect(find.text('موعد جديد'), findsOneWidget);
      expect(repo.markReadCalls, 0);

      await tester.tap(find.byKey(const Key('booking-alert-evt-1')));
      await tester.pumpAndSettle();
      expect(repo.markReadCalls, 1);
      expect(find.text('تفاصيل الموعد'), findsOneWidget);
      expect(find.text('سارة'), findsOneWidget);
    },
  );

  testWidgets(
    'inbox renders before the receipt call finishes and updates its stage',
    (tester) async {
      final repo = _FakeBookingAlertsRepository([
        _event(deliveryState: 'sent', bookingKind: 'review'),
      ]);
      repo.receiptGate = Completer<Set<String>>();
      await tester.pumpWidget(
        MaterialApp(home: BookingAlertsInboxScreen(repository: repo)),
      );
      await tester.pumpAndSettle();
      expect(repo.received, ['evt-1']);
      expect(find.text('موعد متابعة'), findsOneWidget);
      expect(find.textContaining('الحالة: مجدول'), findsOneWidget);
      expect(find.textContaining('تم قبول الإرسال'), findsOneWidget);
      repo.receiptGate!.complete({'evt-1'});
      await tester.pumpAndSettle();
      expect(find.textContaining('تم الاستلام داخل التطبيق'), findsOneWidget);
    },
  );

  testWidgets('unread owner badge offers resend action', (tester) async {
    final repo = _FakeBookingAlertsRepository([_event()]);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BookingAlertReadBadge(
            event: _event(),
            onResend: () => repo.resend('evt-1'),
          ),
        ),
      ),
    );
    expect(find.byKey(const Key('booking-alert-resend')), findsOneWidget);
    await tester.tap(find.byKey(const Key('booking-alert-resend')));
    expect(repo.resendCalls, 1);
  });

  testWidgets(
    'notification tap opens the requested event and records this reader',
    (tester) async {
      final repo = _FakeBookingAlertsRepository([
        _event(
          readBy: [
            BookingReadReceipt(
              eventId: 'evt-1',
              revision: 2,
              userId: 'another-reader',
              label: 'طبيب آخر',
              readAt: DateTime.utc(2026, 12, 8),
            ),
          ],
        ),
      ]);
      await tester.pumpWidget(
        MaterialApp(
          home: BookingAlertsInboxScreen(
            repository: repo,
            initialEventId: 'evt-1',
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('تفاصيل الموعد'), findsOneWidget);
      expect(find.text('سارة'), findsOneWidget);
      expect(repo.markReadCalls, 1);
    },
  );

  testWidgets('inbox acks delivery, shows جديد, and clears it on open', (
    tester,
  ) async {
    final repo = _FakeBookingAlertsRepository([
      BookingAlertEvent(
        eventId: 'evt-1',
        entity: 'appointments',
        bookingId: 'booking-1',
        clinicId: 'c',
        revision: 1,
        status: 'sent',
      ),
    ]);
    await tester.pumpWidget(
      MaterialApp(home: BookingAlertsInboxScreen(repository: repo)),
    );
    await tester.pumpAndSettle();
    expect(repo.received, ['evt-1']); // delivered on reaching the screen
    expect(find.byKey(const Key('booking-alert-new-evt-1')), findsOneWidget);
    await tester.tap(find.byKey(const Key('booking-alert-evt-1')));
    await tester.pumpAndSettle();
    expect(repo.markReadCalls, 1);
    await tester.tap(find.text('تم'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('booking-alert-new-evt-1')), findsNothing);
  });
}
