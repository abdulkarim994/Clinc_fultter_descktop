import 'dart:async';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/cloud/booking_alerts_transport.dart';
import 'package:dental_clinic_flutter/features/notifications/owner_booking_alerts.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Repository implements BookingAlertsRepository {
  final calls = <List<String>>[];
  List<BookingAlertEvent> events = [];
  Completer<void>? resendGate;
  Object? error;
  int resends = 0;

  @override
  Future<List<BookingAlertEvent>> getOwnerAlerts(
    String entity,
    List<String> bookingIds,
  ) async {
    calls.add(bookingIds);
    if (error != null) throw error!;
    return events;
  }

  @override
  Future<void> resend(String eventId) async {
    resends++;
    await resendGate?.future;
  }

  @override
  Future<BookingAlertPage> getClinicInbox({String? after, int limit = 50}) =>
      throw UnimplementedError();
  @override
  Future<BookingEventDetails> getEventDetails(String eventId) =>
      throw UnimplementedError();
  @override
  Future<BookingReadReceipt> markRead(String eventId, int revision) =>
      throw UnimplementedError();
}

BookingAlertEvent _event({bool read = false}) => BookingAlertEvent(
  eventId: 'event',
  entity: 'appointments',
  bookingId: 'a',
  clinicId: 'clinic',
  revision: 1,
  readBy: read
      ? [
          BookingReadReceipt(
            eventId: 'event',
            revision: 1,
            userId: 'reader',
            label: 'طبيب العيادة',
            readAt: DateTime.utc(2026, 12, 8),
          ),
        ]
      : const [],
);

Widget _app(
  _Repository repo, {
  List<String> ids = const ['a', 'b', 'a'],
  bool enabled = true,
  String? session = 'owner',
  bool compact = false,
}) => ProviderScope(
  overrides: [
    bookingAlertsRepositoryProvider.overrideWithValue(repo),
    ownerBookingAlertsSessionProvider.overrideWithValue(session),
  ],
  child: MaterialApp(
    home: Scaffold(
      body: TickerMode(
        enabled: enabled,
        child: OwnerBookingAlertsScope(
          entity: 'appointments',
          bookingIds: ids,
          child: OwnerBookingAlertStatus(bookingId: 'a', compact: compact),
        ),
      ),
    ),
  ),
);

Future<void> _dispose(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump();
}

void main() {
  testWidgets(
    'one batch for distinct visible IDs; blue only after server receipt',
    (tester) async {
      final repo = _Repository()..events = [_event()];
      await tester.pumpWidget(_app(repo));
      await tester.pumpAndSettle();
      expect(repo.calls, [
        ['a', 'b'],
      ]);
      expect(
        tester.widget<Icon>(find.byIcon(Icons.done_all_rounded)).color,
        Colors.grey.shade500,
      );
      repo.events = [_event(read: true)];
      await tester.pump(const Duration(seconds: 30));
      await tester.pumpAndSettle();
      expect(repo.calls.length, 2);
      expect(
        tester.widget<Icon>(find.byIcon(Icons.done_all_rounded)).color,
        const Color(0xFF1677FF),
      );
      expect(find.byTooltip('قرأه: طبيب العيادة'), findsOneWidget);
      expect(find.byKey(const Key('booking-alert-resend')), findsNothing);
      await _dispose(tester);
    },
  );

  testWidgets('resend disables repeat taps and reloads the batch', (
    tester,
  ) async {
    final repo = _Repository()
      ..events = [_event()]
      ..resendGate = Completer<void>();
    await tester.pumpWidget(_app(repo));
    await tester.pumpAndSettle();
    final button = find.byKey(const Key('booking-alert-resend'));
    await tester.tap(button);
    await tester.pump();
    await tester.tap(button);
    expect(repo.resends, 1);
    repo.resendGate!.complete();
    await tester.pumpAndSettle();
    expect(repo.calls.length, 2);
    expect(find.text('تم طلب إرسال تنبيه جديد'), findsOneWidget);
    await _dispose(tester);
  });

  testWidgets('compact checks show who read and an unread resend panel', (
    tester,
  ) async {
    final repo = _Repository()..events = [_event()];
    await tester.pumpWidget(_app(repo, compact: true));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('booking-alert-status-a')));
    await tester.pumpAndSettle();
    expect(find.text('حالة تنبيه الحجز'), findsOneWidget);
    expect(find.text('لم يقرأه حساب العيادة بعد'), findsOneWidget);
    await tester.tap(find.byKey(const Key('booking-alert-resend')));
    await tester.pumpAndSettle();
    expect(repo.resends, 1);
    await _dispose(tester);
  });

  testWidgets('hidden screens and non-owner sessions do not request status', (
    tester,
  ) async {
    final repo = _Repository();
    await tester.pumpWidget(_app(repo, enabled: false));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(minutes: 1));
    expect(repo.calls, isEmpty);
    await tester.pumpWidget(_app(repo, session: null));
    await tester.pumpAndSettle();
    expect(repo.calls, isEmpty);
    expect(find.byIcon(Icons.done_all_rounded), findsNothing);
    await _dispose(tester);
  });

  testWidgets('large day batches respect the 500-booking server limit', (
    tester,
  ) async {
    final repo = _Repository();
    await tester.pumpWidget(
      _app(repo, ids: [for (var i = 0; i < 1001; i++) '$i']),
    );
    await tester.pumpAndSettle();
    expect(repo.calls.map((ids) => ids.length), [500, 500, 1]);
    expect(repo.calls.expand((ids) => ids).toSet().length, 1001);
    await _dispose(tester);
  });
}
