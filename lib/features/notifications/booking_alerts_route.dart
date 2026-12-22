import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../data/cloud/booking_alerts_transport.dart';
import '../auth/idle_lock.dart' show lockedProvider;
import '../appointments/appointments_tab.dart'
    show apptGoDayProvider, apptGoFocusProvider;
import '../shell/app_shell.dart' show activeTabProvider;
import 'booking_alerts_screen.dart';
import 'owner_booking_alerts.dart' show newBookingBadgeProvider;

/// Keeps both toolbar and push entry points under the local lock boundary.
class BookingAlertsRoute extends ConsumerWidget {
  const BookingAlertsRoute({
    super.key,
    required this.repository,
    required this.userId,
    required this.epoch,
    this.initialEventId,
  });

  final BookingAlertsRepository repository;
  final String? userId;
  final int? epoch;
  final String? initialEventId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.listen<bool>(lockedProvider, (_, locked) {
      if (locked) Navigator.of(context).popUntil((route) => route.isFirst);
    });
    return BookingAlertsInboxScreen(
      repository: repository,
      initialEventId: initialEventId,
      canOpenBooking: () => bookingAlertsSessionAllowed(ref, userId, epoch),
      // WhatsApp-style: opening an appointment alert lands on that booking in
      // the bookings list, marked «جديد» until acknowledged on the card.
      onBookingOpened: (details) {
        final id = details.event.bookingId;
        final day = '${details.booking['date'] ?? details.booking['appointment_date'] ?? ''}';
        if (details.event.entity != 'appointments' || id.isEmpty || day.length < 10) {
          showModalBottomSheet<void>(
            context: context,
            showDragHandle: true,
            isScrollControlled: true,
            builder: (_) => BookingAlertDetailSheet(details: details),
          );
          return;
        }
        ref.read(newBookingBadgeProvider.notifier).state = {
          ...ref.read(newBookingBadgeProvider),
          id,
        };
        ref.read(apptGoFocusProvider.notifier).state = {'id': id};
        ref.read(apptGoDayProvider.notifier).state = day.substring(0, 10);
        ref.read(activeTabProvider.notifier).state = 'calendar';
        Navigator.of(context).popUntil((route) => route.isFirst);
      },
    );
  }
}
