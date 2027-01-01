import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/utils/js_compat.dart' show getCurrentDate;
import '../../data/cloud/booking_alerts_transport.dart';
import '../../data/sync/range_fetch.dart' show loadEntityRange;
import '../auth/idle_lock.dart' show lockedProvider;
import '../appointments/appointments_range.dart' show apptRangeFetcherProvider;
import '../appointments/appointments_tab.dart'
    show
        apptGoDayProvider,
        apptGoFocusProvider,
        apptClinicProvider,
        apptRevProvider;
import '../queue/queue_screen.dart'
    show queueGoFocusIdProvider, queueViewProvider;
import '../shell/app_shell.dart' show activeTabProvider;
import 'booking_alerts_screen.dart';
import 'booking_alert_target.dart';
import 'owner_booking_alerts.dart' show newBookingBadgeProvider;

/// Keeps push entry points under both the session and local-lock boundary.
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
    bool current() =>
        context.mounted && bookingAlertsSessionAllowed(ref, userId, epoch);
    void detail(BookingEventDetails details) {
      if (!current()) return;
      showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        isScrollControlled: true,
        builder: (_) => BookingAlertDetailSheet(details: details),
      );
    }

    return BookingAlertsInboxScreen(
      repository: repository,
      initialEventId: initialEventId,
      canOpenBooking: current,
      onBookingOpened: (details) async {
        final event = details.event;
        final id = event.bookingId;
        final rawDay =
            '${details.booking['date'] ?? details.booking['appointment_date'] ?? ''}';
        if (id.isEmpty || rawDay.length < 10) {
          detail(details);
          return;
        }
        final day = rawDay.substring(0, 10);
        final repos = ref.read(reposProvider);
        if (event.entity == 'appointments') {
          // A push may beat normal sync. Hydrate this day through the existing
          // merge pipeline (never turn a server snapshot into a local write).
          await loadEntityRange(
            ref.read(syncContextProvider),
            ref.read(apptRangeFetcherProvider),
            entity: 'appointments',
            from: day,
            to: day,
            pageLimit: 200,
            maxPages: 2,
            current: current,
          );
          if (!current()) return;
          final row = repos.appointments.getById(id);
          if (row == null || row['_deleted'] == 1) {
            // Cancelled/deleted bookings may already have left the local
            // retention window. Say so plainly rather than open an empty list.
            detail(details);
            return;
          }
          ref.read(apptRevProvider.notifier).state++;
          ref.read(newBookingBadgeProvider.notifier).state = {
            ...ref.read(newBookingBadgeProvider),
            id,
          };
          ref.read(apptClinicProvider.notifier).state = event.clinicId;
          ref.read(apptGoFocusProvider.notifier).state = {
            'id': id,
            'list': bookingAlertList(row, getCurrentDate()),
          };
          ref.read(apptGoDayProvider.notifier).state = day;
          ref.read(activeTabProvider.notifier).state = 'calendar';
        } else {
          final row = repos.queue.getById(id);
          if (row == null || row['_deleted'] == 1) {
            detail(details);
            return;
          }
          final controller = ref.read(queueViewProvider.notifier);
          controller.openClinic(event.clinicId);
          controller.setDate(day);
          controller.setPeriod(
            bookingAlertList(row, getCurrentDate()) == 'archive'
                ? 'archive'
                : '${row['period'] ?? 'morning'}',
          );
          ref.read(queueGoFocusIdProvider.notifier).state = id;
          ref.read(activeTabProvider.notifier).state = 'calendar';
        }
        if (context.mounted && current()) {
          Navigator.of(context).popUntil((route) => route.isFirst);
        }
      },
    );
  }
}
