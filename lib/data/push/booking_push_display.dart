library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'booking_push_ack.dart';

/// The bounded ledger contains event UUIDs only, never patient data or secrets.
/// Native stable (tag,id) notification identity also protects against concurrent
/// foreground/background ledger reads. A bounded ledger is not an audit log.
class BookingPushNotificationDisplay implements BookingPushDisplay {
  BookingPushNotificationDisplay({
    required this.showNotification,
    this.storage = const FlutterSecureStorage(),
  });

  static const _key = 'booking-push.displayed-event-ids.v1';
  final FlutterSecureStorage storage;
  final Future<void> Function(
    String eventId,
    int notificationId, {
    required String title,
    required String body,
    required String kind,
  })
  showNotification;

  Future<List<String>> _read() async {
    final raw = await storage.read(key: _key);
    if (raw == null) return [];
    try {
      final ids = jsonDecode(raw);
      if (ids is List) {
        return ids
            .whereType<String>()
            .where((id) => RegExp(r'^[a-f0-9-]{36}$').hasMatch(id))
            .toList();
      }
    } on FormatException {
      // Discard a malformed ledger; it contains no authoritative state.
    }
    return [];
  }

  @override
  Future<bool> wasDisplayed(String eventId) async =>
      (await _read()).contains(eventId);

  @override
  Future<void> show(BookingPushDetails details, BookingPushEnvelope envelope) =>
      showNotification(
        details.eventId,
        bookingPushNotificationId(details.eventId),
        title: details.title,
        kind: details.kind,
        body: details.body,
      );

  @override
  Future<void> rememberDisplayed(String eventId) async {
    final ids = (await _read())..remove(eventId);
    ids.add(eventId);
    await storage.write(
      key: _key,
      value: jsonEncode(
        ids.skip(ids.length > 256 ? ids.length - 256 : 0).toList(),
      ),
    );
  }
}
