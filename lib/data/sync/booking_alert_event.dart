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

DateTime? _optTime(Object? v) => v == null ? null : DateTime.parse('$v');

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

/// Per-account receipt of one event (independent delivery/read state).
class BookingRecipientStatus {
  const BookingRecipientStatus({
    required this.userId,
    this.label = '',
    this.deliveredAt,
    this.readAt,
    this.deliveredVia,
  });

  final String userId;
  final String label;
  final DateTime? deliveredAt;
  final DateTime? readAt;
  final String? deliveredVia;

  factory BookingRecipientStatus.fromJson(Map<dynamic, dynamic> json) =>
      BookingRecipientStatus(
        userId: '${json['user_id'] ?? ''}',
        label: '${json['label'] ?? ''}',
        deliveredAt: _optTime(json['delivered_at']),
        readAt: _optTime(json['read_at']),
        deliveredVia: json['delivered_via'] as String?,
      );
}

/// «اسم المريض / نوع العلاج» for the clinic-account inbox. Falls back to the
/// name alone, then the service alone; null when neither is known.
String? bookingSubjectLine(Object? booking) {
  if (booking is! Map) return null;
  String clean(Object? v) => v is String ? v.trim() : '';
  final name = clean(booking['patient_name']).isNotEmpty
      ? clean(booking['patient_name'])
      : clean(booking['name']);
  final service = clean(booking['service']);
  if (name.isNotEmpty && service.isNotEmpty) return '$name / $service';
  if (name.isNotEmpty) return name;
  if (service.isNotEmpty) return service;
  return null;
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
    this.status = '',
    this.eventSeq,
    this.myDeliveredAt,
    this.myReadAt,
    this.recipientsTotal = 0,
    this.deliveredCount = 0,
    this.readCount = 0,
    this.firstDeliveredAt,
    this.firstReadAt,
    this.recipients = const [],
    this.subject,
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

  /// Server-computed WhatsApp-style status: `sent` (✓), `delivered` (grey ✓✓),
  /// `read` (blue ✓✓) or `no_recipients`. Empty on servers without 0147.
  /// It is sticky: once any clinic account received/read an earlier event of
  /// the same booking the owner's checks never go back.
  final String status;
  final int? eventSeq;

  /// This account's own state (clinic inbox only); independent per account.
  final DateTime? myDeliveredAt;
  final DateTime? myReadAt;
  final int recipientsTotal;
  final int deliveredCount;
  final int readCount;

  /// Owner view: earliest delivery/read across the clinic's accounts, plus the
  /// per-account breakdown (who received / who read, and when).
  final DateTime? firstDeliveredAt;
  final DateTime? firstReadAt;
  final List<BookingRecipientStatus> recipients;

  /// Clinic view: «اسم المريض / نوع العلاج» (null when the booking is gone).
  final String? subject;

  bool get isReadByMe => myReadAt != null;

  bool get deliveredAtNone => !isDelivered && !isRead;

  bool get isRead => status == 'read' || readBy.isNotEmpty;
  bool get isDelivered =>
      isRead ||
      status == 'delivered' ||
      deliveryState == 'received' ||
      deliveredCount > 0;

  /// Clinic inbox: this account has not opened the event yet ("جديد").
  bool get isNewForMe => myReadAt == null && readBy.isEmpty && status != '';

  BookingAlertEvent copyWith({
    String? status,
    String? deliveryState,
    List<BookingReadReceipt>? readBy,
    DateTime? myDeliveredAt,
    DateTime? myReadAt,
  }) => BookingAlertEvent(
    firstDeliveredAt: firstDeliveredAt,
    firstReadAt: firstReadAt,
    recipients: recipients,
    subject: subject,
    eventId: eventId,
    entity: entity,
    bookingId: bookingId,
    clinicId: clinicId,
    revision: revision,
    readBy: readBy ?? this.readBy,
    deliveryState: deliveryState ?? this.deliveryState,
    bookingStatus: bookingStatus,
    bookingKind: bookingKind,
    autoSend: autoSend,
    createdAt: createdAt,
    status: status ?? this.status,
    eventSeq: eventSeq,
    myDeliveredAt: myDeliveredAt ?? this.myDeliveredAt,
    myReadAt: myReadAt ?? this.myReadAt,
    recipientsTotal: recipientsTotal,
    deliveredCount: deliveredCount,
    readCount: readCount,
  );

  String get deliveryLabel {
    if (isRead) return 'تمت القراءة';
    if (status == 'delivered') return 'تم التسليم';
    if (status == 'sent') return 'تم الإرسال';
    if (status == 'no_recipients') return 'لا يوجد حساب عيادة نشط';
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
      status: '${json['status'] ?? ''}',
      eventSeq: (json['event_seq'] as num?)?.toInt(),
      myDeliveredAt: _optTime(json['my_delivered_at']),
      myReadAt: _optTime(json['my_read_at']),
      recipientsTotal: (json['recipients_total'] as num?)?.toInt() ?? 0,
      deliveredCount: (json['delivered_count'] as num?)?.toInt() ?? 0,
      readCount: (json['read_count'] as num?)?.toInt() ?? 0,
      firstDeliveredAt: _optTime(json['first_delivered_at']),
      firstReadAt: _optTime(json['first_read_at']),
      recipients: List.unmodifiable([
        for (final r in json['recipients'] as List? ?? const [])
          if (r is Map) BookingRecipientStatus.fromJson(r),
      ]),
      subject: bookingSubjectLine(json['booking']),
    );
  }
}

class BookingAlertPage {
  const BookingAlertPage({required this.events, this.nextCursor, this.unread});

  /// Parse the actual v2 RPC page, where continuation is derived from the
  /// last raw descending event_seq rather than a server next_cursor field.
  factory BookingAlertPage.fromInboxV2(
    Map<String, Object?> json, {
    required int? before,
    required int limit,
  }) {
    final rows = json['events'];
    if (rows is! List || rows.length > limit) {
      throw const FormatException('booking RPC response has invalid events');
    }
    // A duplicate full page must still advance even though the display
    // list is deduplicated. Reject a nonadvancing or unordered cursor rather
    // than repeatedly fetching the same page.
    var previous = before;
    int? lastSeq;
    final seenSeq = <int, String>{};
    final seenIds = <String, int>{};
    final events = <BookingAlertEvent>[];
    for (final row in rows) {
      if (row is! Map) {
        throw const FormatException('invalid booking event');
      }
      final event = BookingAlertEvent.fromJson(row);
      final seq = event.eventSeq;
      if (seq == null ||
          seq <= 0 ||
          row['event_seq'] != seq ||
          (before != null && seq >= before) ||
          (previous != null && seq > previous) ||
          (seenSeq.containsKey(seq) && seenSeq[seq] != event.eventId) ||
          (seenIds.containsKey(event.eventId) &&
              seenIds[event.eventId] != seq)) {
        throw const FormatException('invalid booking inbox page sequence');
      }
      seenSeq[seq] = event.eventId;
      previous = lastSeq = seq;
      if (!seenIds.containsKey(event.eventId)) {
        seenIds[event.eventId] = seq;
        events.add(event);
      }
    }
    return BookingAlertPage(
      events: List.unmodifiable(events),
      nextCursor: rows.length == limit && lastSeq != null ? '$lastSeq' : null,
      unread: (json['unread'] as num?)?.toInt(),
    );
  }

  final List<BookingAlertEvent> events;
  final String? nextCursor;
  final int? unread;
}

class BookingEventDetails {
  const BookingEventDetails({required this.event, required this.booking});
  final BookingAlertEvent event;

  /// Current booking, obtained only after the server checks current membership.
  final Map<String, Object?> booking;
}
