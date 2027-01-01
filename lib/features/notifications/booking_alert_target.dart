/// Pure list selection for notification links. Event cause is not the same
/// thing as the row's current state (a cancelled row can later be restored).
String bookingAlertList(Map<String, Object?> booking, String today) {
  final status = '${booking['status'] ?? booking['state'] ?? ''}';
  if (const {
    'completed',
    'cancelled',
    'no_show',
    'done',
    'skipped',
  }.contains(status)) {
    return 'archive';
  }
  final day = '${booking['date'] ?? booking['appointment_date'] ?? ''}';
  return day.compareTo(today) > 0 ? 'upcoming' : 'schedule';
}
