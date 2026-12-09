/// Server event identity is independent of the current mutable booking row.
library;

String _requiredText(Map<dynamic, dynamic> json, String key) {
  final value = json[key];
  if (value is! String || value.isEmpty) {
    throw FormatException('booking alert missing $key');
  }
  return value;
}

int _revision(Map<dynamic, dynamic> json) {
  final raw = json['revision'];
  final value = raw is int ? raw : int.tryParse('$raw');
  if (value == null || value <= 0) {
    throw const FormatException('invalid booking event revision');
  }
  return value;
}

class BookingReadReceipt {
  const BookingReadReceipt({
    required this.eventId,
    required this.revision,
    required this.userId,
    required this.label,
    required this.readAt,
  });

  final String eventId;
  final int revision;
  final String userId;
  final String label;
  final DateTime readAt;

  factory BookingReadReceipt.fromJson(Map<dynamic, dynamic> json) =>
      BookingReadReceipt(
        eventId: _requiredText(json, 'event_id'),
        revision: _revision(json),
        userId: _requiredText(json, 'user_id'),
        label: '${json['label'] ?? ''}',
        readAt: DateTime.parse(_requiredText(json, 'read_at')),
      );
}

class BookingAlertEvent {
  const BookingAlertEvent({
    required this.eventId,
    required this.entity,
    required this.bookingId,
    required this.clinicId,
    required this.revision,
    this.readBy = const [],
    this.deliveryState = 'pending',
    this.bookingStatus = '',
    this.bookingKind = 'new',
    this.autoSend = true,
    this.createdAt,
  });

  final String eventId;
  final String entity;
  final String bookingId;
  final String clinicId;
  final int revision;
  final List<BookingReadReceipt> readBy;

  /// `sent` is FCM acceptance; `received` means an authenticated app receipt.
  final String deliveryState;
  final String bookingStatus;
  final String bookingKind;
  final bool autoSend;
  final DateTime? createdAt;
  bool get isRead => readBy.isNotEmpty;

  String get deliveryLabel {
    if (isRead) return 'تمت القراءة';
    return switch (deliveryState) {
      'received' => 'تم الاستلام داخل التطبيق',
      'sent' => 'تم قبول الإرسال',
      'leased' => 'يرجى الانتظار — جارٍ الإرسال',
      'failed' || 'no_token' => 'تعذر الإرسال',
      'disabled' => 'الإرسال التلقائي متوقف',
      _ => 'بانتظار إرسال التنبيه',
    };
  }

  factory BookingAlertEvent.fromJson(Map<dynamic, dynamic> json) {
    final entity = _requiredText(json, 'entity');
    if (entity != 'appointments' && entity != 'queue_patients') {
      throw const FormatException('invalid booking entity');
    }
    final receipts = json['read_by'];
    if (receipts != null && receipts is! List) {
      throw const FormatException('invalid booking receipts');
    }
    return BookingAlertEvent(
      eventId: _requiredText(json, 'event_id'),
      entity: entity,
      bookingId: _requiredText(json, 'booking_id'),
      clinicId: _requiredText(json, 'clinic_id'),
      revision: _revision(json),
      readBy: List.unmodifiable([
        for (final receipt in receipts as List? ?? const [])
          if (receipt is Map)
            BookingReadReceipt.fromJson(receipt)
          else
            throw const FormatException('invalid booking receipt'),
      ]),
      deliveryState: '${json['delivery_state'] ?? 'pending'}',
      bookingStatus: '${json['booking_status'] ?? ''}',
      bookingKind: '${json['booking_kind'] ?? 'new'}',
      autoSend: json['auto_send'] != false,
      createdAt: json['created_at'] == null
          ? null
          : DateTime.parse('${json['created_at']}'),
    );
  }
}

class BookingAlertPage {
  const BookingAlertPage({required this.events, this.nextCursor});
  final List<BookingAlertEvent> events;
  final String? nextCursor;
}

class BookingEventDetails {
  const BookingEventDetails({required this.event, required this.booking});
  final BookingAlertEvent event;

  /// Current booking, obtained only after the server checks current membership.
  final Map<String, Object?> booking;
}
