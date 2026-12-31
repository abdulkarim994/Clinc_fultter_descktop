/// Independent, session-free booking delivery acknowledgement.
library;

import 'dart:convert';

import 'package:http/http.dart' as http;

const bookingPushCapability = 'data_ack_v1';

bool _uuid(Object? value) =>
    value is String &&
    RegExp(
      r'^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
      caseSensitive: false,
    ).hasMatch(value);

/// Never serialize this object: [secret] lives only until the RPC finishes.
class BookingPushEnvelope {
  const BookingPushEnvelope._(
    this.eventId,
    this.deliveryId,
    this.secret,
    this.entity,
    this.bookingKind,
    this.kind,
  );

  final String eventId;
  final String deliveryId;
  final String secret;
  final String entity;
  final String bookingKind;
  final String kind;

  static BookingPushEnvelope? parse(Map<String, Object?> data) {
    const fields = {
      'type',
      'event_id',
      'delivery_id',
      'ack_secret',
      'entity',
      'booking_kind',
      'kind',
    };
    if (data.keys.any((key) => !fields.contains(key)) ||
        data['type'] != 'booking_alert' ||
        !const {'booking_added', 'booking_cancelled'}.contains(data['kind']) ||
        !_uuid(data['event_id']) ||
        !_uuid(data['delivery_id']) ||
        !const {'appointments', 'queue_patients'}.contains(data['entity']) ||
        !const {'new', 'review'}.contains(data['booking_kind'])) {
      return null;
    }
    final secret = data['ack_secret'];
    // Opaque: do not decode, derive, log or persist it.
    if (secret is! String || secret.isEmpty || secret.length > 4096) {
      return null;
    }
    return BookingPushEnvelope._(
      (data['event_id'] as String).toLowerCase(),
      (data['delivery_id'] as String).toLowerCase(),
      secret,
      data['entity'] as String,
      data['booking_kind'] as String,
      data['kind'] as String,
    );
  }

  @override
  String toString() => 'BookingPushEnvelope(redacted)';
}

/// Transient server result. Only the event ID may enter routing/dedup storage.
class BookingPushDetails {
  const BookingPushDetails({
    required this.eventId,
    required this.entity,
    required this.kind,
    required this.patientName,
    required this.treatment,
    required this.date,
    required this.time,
  });

  final String eventId;
  final String entity;
  final String kind;
  final String patientName;
  final String treatment;
  final String date;
  final String time;

  String get title =>
      kind == 'booking_cancelled' ? 'تم إلغاء الحجز' : 'حجز قادم';

  String get body => bodyAt(DateTime.now());

  String bodyAt(DateTime now) {
    final match = RegExp(
      r'^(\d{1,2}):(\d{2})(?::\d{2}(?:\.\d+)?)?$',
    ).firstMatch(time);
    var clock = time;
    if (match != null) {
      final hour = int.parse(match[1]!);
      final minute = match[2]!;
      if (hour >= 0 && hour <= 23 && int.parse(minute) < 60) {
        clock =
            '${hour % 12 == 0 ? 12 : hour % 12}:$minute ${hour >= 12 ? 'مساءً' : 'صباحًا'}';
      }
    }
    final today =
        '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
    return '$patientName / $treatment${clock.isEmpty ? '' : '، الساعة $clock'}${date.isEmpty || date == today ? '' : '، $date'}';
  }

  @override
  String toString() => 'BookingPushDetails(redacted)';
}

abstract interface class BookingPushAcknowledger {
  Future<BookingPushDetails?> acknowledge(BookingPushEnvelope envelope);
}

/// Uses a fresh HTTP client, not Supabase's authenticated session client.
/// No Authorization header, refresh operation, cookies or redirect forwarding.
class PublicBookingPushAcknowledger implements BookingPushAcknowledger {
  PublicBookingPushAcknowledger({
    required this.baseUrl,
    required this.publishableKey,
    http.Client Function()? clientFactory,
    this.timeout = const Duration(seconds: 12),
  }) : _clientFactory = clientFactory ?? http.Client.new;

  factory PublicBookingPushAcknowledger.fromEnvironment() =>
      PublicBookingPushAcknowledger(
        baseUrl: const String.fromEnvironment('SUPABASE_URL'),
        publishableKey: const String.fromEnvironment('SUPABASE_ANON_KEY'),
      );

  final String baseUrl;
  final String publishableKey;
  final http.Client Function() _clientFactory;
  final Duration timeout;

  @override
  Future<BookingPushDetails?> acknowledge(BookingPushEnvelope envelope) async {
    final base = Uri.tryParse(baseUrl);
    if (base == null ||
        base.scheme != 'https' ||
        base.host.isEmpty ||
        base.userInfo.isNotEmpty ||
        base.hasQuery ||
        base.hasFragment ||
        publishableKey.isEmpty) {
      return null;
    }
    final client = _clientFactory();
    try {
      final request =
          http.Request(
              'POST',
              base.replace(
                path:
                    '${base.path.replaceAll(RegExp(r'/+$'), '')}'
                    '/rest/v1/rpc/ack_booking_push',
              ),
            )
            ..followRedirects = false
            ..headers.addAll({
              'apikey': publishableKey,
              'content-type': 'application/json',
              'accept': 'application/json',
            })
            ..body = jsonEncode({
              'p_delivery_id': envelope.deliveryId,
              'p_secret': envelope.secret,
            });
      final response = await (() async {
        final streamed = await client.send(request);
        final chunks = <int>[];
        await for (final chunk in streamed.stream) {
          if (chunks.length + chunk.length > 65536) return null;
          chunks.addAll(chunk);
        }
        return http.Response.bytes(chunks, streamed.statusCode);
      })().timeout(timeout);
      if (response == null || response.statusCode != 200) {
        return null;
      }
      final value = jsonDecode(utf8.decode(response.bodyBytes));
      if (value is! Map ||
          value['ok'] != true ||
          value['event_id']?.toString().toLowerCase() != envelope.eventId ||
          value['entity'] != envelope.entity ||
          value['kind'] != envelope.kind ||
          value['booking_id'] is! String ||
          (value['booking_id'] as String).isEmpty ||
          value['clinic_id'] is! String ||
          (value['clinic_id'] as String).isEmpty) {
        return null;
      }
      String? text(String key) {
        final v = value[key];
        return v is String && v.length <= 2048 ? v : null;
      }

      final patientName = text('patient_name');
      final treatment = text('treatment');
      final date = text('date');
      final time = text('time');
      if ([patientName, treatment, date, time].contains(null)) return null;
      return BookingPushDetails(
        eventId: envelope.eventId,
        entity: envelope.entity,
        kind: envelope.kind,
        patientName: patientName!,
        treatment: treatment!,
        date: date!,
        time: time!,
      );
    } catch (_) {
      // Do not log HTTP exceptions: they can contain the request secret.
      return null;
    } finally {
      client.close();
    }
  }
}

/// Stable across isolates/restarts (Dart String.hashCode is not).
int bookingPushNotificationId(String eventId) {
  var hash = 0x811c9dc5;
  for (final byte in utf8.encode(eventId.toLowerCase())) {
    hash = ((hash ^ byte) * 0x01000193) & 0xffffffff;
  }
  return hash & 0x7fffffff;
}

abstract interface class BookingPushDisplay {
  Future<bool> wasDisplayed(String eventId);
  Future<void> show(BookingPushDetails details, BookingPushEnvelope envelope);
  Future<void> rememberDisplayed(String eventId);
}

/// Always ack arrival, even when notification permission/dedup prevents display.
/// This receipt means the phone fetched the event, not that a person read it.
Future<bool> handleBookingDataPush({
  required Map<String, Object?> data,
  required BookingPushAcknowledger acknowledger,
  required BookingPushDisplay display,
  bool Function()? mayDisplay,
}) async {
  final envelope = BookingPushEnvelope.parse(data);
  if (envelope == null) return false;
  try {
    final details = await acknowledger.acknowledge(envelope);
    if (details == null) return false;
    if (mayDisplay?.call() == false ||
        await display.wasDisplayed(envelope.eventId) ||
        mayDisplay?.call() == false) {
      return true;
    }
    await display.show(details, envelope);
    if (mayDisplay?.call() != false) {
      await display.rememberDisplayed(envelope.eventId);
    }
    return true;
  } catch (_) {
    return false;
  }
}
