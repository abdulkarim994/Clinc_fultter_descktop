import 'package:dental_clinic_flutter/data/sync/booking_alert_event.dart';
import 'package:dental_clinic_flutter/features/notifications/booking_alert_target.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('notification follows current schedule/upcoming/archive list', () {
    expect(bookingAlertList({'date': '2026-12-31'}, '2026-12-31'), 'schedule');
    expect(bookingAlertList({'date': '2027-01-01'}, '2026-12-31'), 'upcoming');
    for (final status in ['cancelled', 'completed', 'no_show']) {
      expect(
        bookingAlertList({
          'date': '2027-01-01',
          'status': status,
        }, '2026-12-31'),
        'archive',
      );
    }
    expect(
      bookingAlertList({
        'date': '2026-12-31',
        'state': 'cancelled',
      }, '2026-12-31'),
      'archive',
    );
  });
  test(
    'cancellation cause survives receipt changes and old servers default added',
    () {
      Map<String, Object?> json() => {
        'event_id': 'event',
        'entity': 'appointments',
        'booking_id': 'a',
        'clinic_id': 'A',
        'revision': 1,
      };
      expect(BookingAlertEvent.fromJson(json()).kind, 'booking_added');
      final event = BookingAlertEvent.fromJson({
        ...json(),
        'kind': 'booking_cancelled',
      });
      expect(event.copyWith(status: 'read').isCancellation, isTrue);
    },
  );
}
