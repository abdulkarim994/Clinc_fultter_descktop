import 'dart:async';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/cloud/booking_alerts_transport.dart';
import 'package:dental_clinic_flutter/features/notifications/owner_booking_alerts.dart';
import 'package:dental_clinic_flutter/features/notifications/booking_alerts_screen.dart'
    show BookingAlertReadBadge;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Repository implements BookingAlertsRepository {
  final calls = <List<String>>[];
  final changes = StreamController<void>.broadcast();
  List<BookingAlertEvent> events = [];
  Completer<List<BookingAlertEvent>>? loadGate;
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
    final gate = loadGate;
    if (gate != null) {
      loadGate = null;
      return gate.future;
    }
    return events;
  }

  @override
  Stream<void> ownerChanges(String ownerId) => changes.stream;

  @override
  Stream<void> clinicInboxChanges() => const Stream<void>.empty();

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
  @override
  Future<bool> markReceived(String eventId, {String? deliveryId}) async => true;
  @override
  Future<Set<String>> markReceivedMany(List<String> eventIds) async =>
      eventIds.toSet();
  @override
  Future<bool> getAutoSendEnabled() async => true;
  @override
  Future<void> setAutoSendEnabled(bool enabled) async {}
}

BookingAlertEvent _event({
  bool read = false,
  String deliveryState = 'pending',
}) => BookingAlertEvent(
  eventId: 'event',
  entity: 'appointments',
  bookingId: 'a',
  clinicId: 'clinic',
  revision: 1,
  deliveryState: deliveryState,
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
  bool online = true,
  bool toggleOnline = false,
}) => ProviderScope(
  overrides: [
    bookingAlertsRepositoryProvider.overrideWithValue(repo),
    ownerBookingAlertsSessionProvider.overrideWithValue(session),
    onlineProvider.overrideWith((ref) => online),
  ],
  child: MaterialApp(
    home: Scaffold(
      body: Consumer(
        builder: (context, ref, _) => Column(
          children: [
            if (toggleOnline)
              TextButton(
                key: const Key('go-offline'),
                onPressed: () =>
                    ref.read(onlineProvider.notifier).state = false,
                child: const Text('offline'),
              ),
            Expanded(
              child: TickerMode(
                enabled: enabled,
                child: OwnerBookingAlertsScope(
                  entity: 'appointments',
                  bookingIds: ids,
                  child: OwnerBookingAlertStatus(
                    bookingId: 'a',
                    compact: compact,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  ),
);

Future<void> _dispose(WidgetTester tester, _Repository repo) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump();
  await repo.changes.close();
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
        tester.widget<Icon>(find.byIcon(Icons.done_rounded)).color,
        Colors.grey.shade500,
      );
      repo.events = [_event(read: true)];
      await tester.pump(const Duration(seconds: 30));
      await tester.pumpAndSettle();
      expect(repo.calls.length, 2);
      expect(
        tester.widget<Icon>(find.byIcon(Icons.done_all_rounded)).color,
        const Color(0xFF34B7F1),
      );
      expect(find.byTooltip('قرأه: طبيب العيادة'), findsOneWidget);
      expect(find.byKey(const Key('booking-alert-resend')), findsNothing);
      await _dispose(tester, repo);
    },
  );

  testWidgets(
    'owner read changes update immediately and retain the badge while refreshing',
    (tester) async {
      final repo = _Repository()..events = [_event()];
      await tester.pumpWidget(_app(repo));
      await tester.pumpAndSettle();
      final refresh = Completer<List<BookingAlertEvent>>();
      repo.loadGate = refresh;
      repo.events = [_event(read: true)];
      repo.changes.add(null);
      await tester.pump();
      await tester.pump();
      expect(find.byIcon(Icons.done_rounded), findsOneWidget);
      expect(
        tester.widget<Icon>(find.byIcon(Icons.done_rounded)).color,
        Colors.grey.shade500,
      );
      refresh.complete(repo.events);
      await tester.pumpAndSettle();
      expect(
        tester.widget<Icon>(find.byIcon(Icons.done_all_rounded)).color,
        const Color(0xFF34B7F1),
      );
      await _dispose(tester, repo);
    },
  );

  testWidgets('successful owner creation shows a gray check immediately', (
    tester,
  ) async {
    final repo = _Repository();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          bookingAlertsRepositoryProvider.overrideWithValue(repo),
          ownerBookingAlertsSessionProvider.overrideWithValue('owner'),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => OwnerBookingAlertsScope(
                entity: 'appointments',
                bookingIds: const ['a'],
                child: Column(
                  children: [
                    TextButton(
                      onPressed: () => markOwnerBookingCreated(
                        ref,
                        entity: 'appointments',
                        bookingId: 'a',
                      ),
                      child: const Text('create'),
                    ),
                    TextButton(
                      onPressed: () => clearOwnerBookingCreated(
                        ref,
                        entity: 'appointments',
                        bookingId: 'a',
                      ),
                      child: const Text('delete'),
                    ),
                    const OwnerBookingAlertStatus(bookingId: 'a'),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.done_all_rounded), findsNothing);
    await tester.tap(find.text('create'));
    await tester.pump();
    expect(find.byIcon(Icons.schedule_rounded), findsOneWidget);
    expect(
      tester.widget<Icon>(find.byIcon(Icons.schedule_rounded)).color,
      Colors.grey.shade500,
    );
    await tester.tap(find.text('delete'));
    await tester.pump();
    expect(find.byIcon(Icons.schedule_rounded), findsNothing);
    await _dispose(tester, repo);
  });

  receiptDialogTests();

  testWidgets(
    'a partial refresh and late grey snapshots never erase a read check',
    (tester) async {
      final repo = _Repository()..events = [_event(read: true)];
      await tester.pumpWidget(_app(repo, compact: true));
      await tester.pumpAndSettle();
      for (final page in <List<BookingAlertEvent>>[
        [],
        [_event()],
        [_event(deliveryState: 'received')],
      ]) {
        repo.events = page;
        repo.changes.add(null);
        await tester.pump();
        await tester.pumpAndSettle();
        expect(
          tester.widget<Icon>(find.byIcon(Icons.done_all_rounded)).color,
          const Color(0xFF34B7F1),
        );
      }
      expect(repo.calls.length, 4);
      repo.events = [
        const BookingAlertEvent(
          eventId: 'new',
          entity: 'appointments',
          bookingId: 'a',
          clinicId: 'clinic',
          revision: 2,
          bookingStatus: 'cancelled',
          status: 'sent',
        ),
      ];
      repo.changes.add(null);
      await tester.pump();
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.done_rounded), findsOneWidget);
      await _dispose(tester, repo);
    },
  );

  testWidgets('offline preserves the last confirmed blue receipt', (
    tester,
  ) async {
    final repo = _Repository()..events = [_event(read: true)];
    await tester.pumpWidget(_app(repo, toggleOnline: true, compact: true));
    await tester.pumpAndSettle();
    expect(
      tester.widget<Icon>(find.byIcon(Icons.done_all_rounded)).color,
      const Color(0xFF34B7F1),
    );

    await tester.tap(find.byKey(const Key('go-offline')));
    await tester.pumpAndSettle();
    expect(
      tester.widget<Icon>(find.byIcon(Icons.done_all_rounded)).color,
      const Color(0xFF34B7F1),
    );
    await tester.tap(find.byKey(const Key('booking-alert-status-a')));
    expect(repo.calls.length, 1);
    await _dispose(tester, repo);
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
    await _dispose(tester, repo);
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
    await _dispose(tester, repo);
  });

  testWidgets(
    'checks stay on screen when the window is covered or loses focus',
    (tester) async {
      final repo = _Repository()..events = [_event(deliveryState: 'received')];
      await tester.pumpWidget(_app(repo, compact: true));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.done_all_rounded), findsOneWidget);
      // A dialog/route covering the schedule disables tickers: the receipts must
      // not be cleared (this was the "checks disappear" bug).
      await tester.pumpWidget(_app(repo, compact: true, enabled: false));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.done_all_rounded), findsOneWidget);
      // Desktop focus loss only pauses polling.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(find.byIcon(Icons.done_all_rounded), findsOneWidget);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      await _dispose(tester, repo);
    },
  );

  testWidgets('server status drives sent, delivered and read icons', (
    tester,
  ) async {
    Future<void> show(BookingAlertEvent e) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: BookingAlertReadBadge(event: e, compact: true)),
        ),
      );
    }

    BookingAlertEvent ev(String status) => BookingAlertEvent(
      eventId: 'e',
      entity: 'appointments',
      bookingId: 'a',
      clinicId: 'c',
      revision: 1,
      status: status,
    );
    Icon icon() => tester.widget<Icon>(find.byType(Icon));
    await show(ev('sent'));
    expect(icon().icon, Icons.done_rounded);
    await show(ev('delivered'));
    expect(icon().icon, Icons.done_all_rounded);
    expect(icon().color, Colors.grey.shade600);
    await show(ev('read'));
    expect(icon().icon, Icons.done_all_rounded);
    expect(icon().color, const Color(0xFF34B7F1));
  });

  test('v2 json: sticky read status and per-account fields parse', () {
    final e = BookingAlertEvent.fromJson({
      'event_id': 'e1',
      'event_seq': 7,
      'entity': 'appointments',
      'booking_id': 'b',
      'clinic_id': 'c',
      'revision': 2,
      'status': 'read',
      'recipients_total': 2,
      'delivered_count': 2,
      'read_count': 1,
      'read_by': [],
      'my_delivered_at': '2026-12-22T10:00:00Z',
      'my_read_at': null,
    });
    expect(e.isRead, isTrue);
    expect(e.isDelivered, isTrue);
    expect(e.eventSeq, 7);
    expect(e.myDeliveredAt, isNotNull);
    expect(e.isNewForMe, isTrue); // read by the other account, still new for me
  });
}

void receiptDialogTests() {
  testWidgets('resend disables repeat taps and reloads the batch', (
    tester,
  ) async {
    final repo = _Repository()
      ..events = [_event()]
      ..resendGate = Completer<void>();
    await tester.pumpWidget(_app(repo));
    await tester.pumpAndSettle();
    final button = find.byKey(const Key('booking-alert-resend'));
    expect(button, findsNothing);
    await tester.tap(find.byKey(const Key('booking-alert-status-a')));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.byType(BottomSheet), findsNothing);
    final before = repo.calls.length;
    await tester.tap(button);
    await tester.pump();
    expect(find.text('جارٍ إرسال التنبيه…'), findsOneWidget);
    await tester.tap(button);
    expect(repo.resends, 1);
    repo.resendGate!.complete();
    await tester.pumpAndSettle();
    expect(repo.calls.length, before + 1);
    expect(find.text('تم طلب إعادة إرسال التنبيه'), findsOneWidget);
    await _dispose(tester, repo);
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
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.text('بانتظار إرسال التنبيه'), findsOneWidget);
    await tester.tap(find.byKey(const Key('booking-alert-resend')));
    await tester.pumpAndSettle();
    expect(repo.resends, 1);
    await _dispose(tester, repo);
  });

  testWidgets('open compact status updates when clinic reads the alert', (
    tester,
  ) async {
    final repo = _Repository()..events = [_event()];
    await tester.pumpWidget(_app(repo, compact: true));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('booking-alert-status-a')));
    await tester.pumpAndSettle();
    expect(find.text('بانتظار إرسال التنبيه'), findsOneWidget);

    repo.events = [_event(read: true, deliveryState: 'received')];
    repo.changes.add(null);
    await tester.pump();
    await tester.pumpAndSettle();
    expect(find.text('قرأه: طبيب العيادة'), findsOneWidget);
    expect(find.byKey(const Key('booking-alert-resend')), findsNothing);
    repo.events = [];
    Navigator.of(tester.element(find.byType(AlertDialog))).pop();
    await tester.pumpAndSettle();
    expect(
      tester.widget<Icon>(find.byIcon(Icons.done_all_rounded)).color,
      const Color(0xFF34B7F1),
    );
    await _dispose(tester, repo);
  });

  testWidgets(
    'a delivered receipt survives leaving the day and returning offline',
    (tester) async {
      final repo = _Repository()
        ..events = [_event().copyWith(status: 'delivered')];
      await tester.pumpWidget(_app(repo, compact: true, toggleOnline: true));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.done_all_rounded));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.byKey(const Key('booking-alert-resend')), findsOneWidget);
      Navigator.of(tester.element(find.byType(AlertDialog))).pop();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('go-offline')));
      await tester.pumpAndSettle();
      repo.error = StateError('offline');
      await tester.pumpWidget(
        _app(repo, ids: [], compact: true, toggleOnline: true),
      );
      await tester.pumpAndSettle();
      await tester.pumpWidget(_app(repo, compact: true, toggleOnline: true));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.done_all_rounded), findsOneWidget);
      await tester.pumpWidget(
        _app(repo, compact: true, session: 'other', online: false),
      );
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.done_all_rounded), findsNothing);
      await _dispose(tester, repo);
    },
  );
}
