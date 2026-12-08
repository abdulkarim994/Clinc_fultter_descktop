import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../data/cloud/booking_alerts_transport.dart';
import '../auth/idle_lock.dart' show lockedProvider;
import 'booking_alerts_screen.dart';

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
    );
  }
}
