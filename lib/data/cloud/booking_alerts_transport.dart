library;

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../sync/booking_alert_event.dart';

export '../sync/booking_alert_event.dart';

class BookingAlertsException implements Exception {
  const BookingAlertsException(
    this.code, {
    this.statusCode,
    this.retryAfterSeconds,
  });
  final String code;
  final int? statusCode;
  final int? retryAfterSeconds;

  String get message => switch (code) {
    'unauthorized' ||
    'not_authenticated' => 'انتهت الجلسة — سجّل الدخول مجددًا',
    'membership_revoked' => 'تم إيقاف حساب العيادة',
    'forbidden' || 'forbidden_not_owner' => 'لا يملك الحساب صلاحية هذا الإجراء',
    'event_unavailable' => 'الحجز غير متاح لهذا الحساب الآن',
    'revision_mismatch' => 'نسخة التنبيه غير صحيحة — افتح التنبيه مجددًا',
    'already_read' => 'تمت قراءة هذا التنبيه',
    'resend_cooldown' => 'انتظر قليلًا قبل إعادة التنبيه',
    'no_active_recipients' => 'لا يوجد حساب عيادة نشط لهذا التنبيه',
    'offline' => 'تعذر الاتصال — حاول عند عودة الإنترنت',
    _ => 'تعذر تحميل تنبيهات الحجوزات — حاول مجددًا',
  };

  @override
  String toString() => message;
}

abstract interface class BookingAlertsRepository {
  Stream<void> ownerChanges(String ownerId);
  Future<BookingAlertPage> getClinicInbox({String? after, int limit = 50});
  Future<BookingEventDetails> getEventDetails(String eventId);
  Future<BookingReadReceipt> markRead(String eventId, int revision);
  Future<bool> markReceived(String eventId, {String? deliveryId});
  Future<Set<String>> markReceivedMany(List<String> eventIds);
  Future<List<BookingAlertEvent>> getOwnerAlerts(
    String entity,
    List<String> bookingIds,
  );
  Future<void> resend(String eventId);
  Future<bool> getAutoSendEnabled();
  Future<void> setAutoSendEnabled(bool enabled);
}

/// Uses the app's token callback; never the Supabase SDK's separate session.
class SupabaseBookingAlertsTransport implements BookingAlertsRepository {
  SupabaseBookingAlertsTransport({
    required this.baseUrl,
    required this.anonKey,
    required this.accessToken,
    this.expectedUserId,
    this.onUnauthorized,
    http.Client? httpClient,
    this.timeout = const Duration(seconds: 20),
  }) : _http = httpClient ?? http.Client();

  final String baseUrl;
  final String anonKey;
  final Future<String?> Function() accessToken;

  /// Bound to the account that owns this transport, including refresh retries.
  final String? expectedUserId;
  final Future<String?> Function()? onUnauthorized;
  final Duration timeout;
  final http.Client _http;

  void _validateSessionToken(String? token) {
    if (token == null || token.isEmpty) {
      throw const BookingAlertsException('unauthorized');
    }
    if (expectedUserId == null) return;
    try {
      final parts = token.split('.');
      if (parts.length != 3 ||
          (jsonDecode(
                    utf8.decode(
                      base64Url.decode(base64Url.normalize(parts[1])),
                    ),
                  )
                  as Map)['sub'] !=
              expectedUserId) {
        throw const BookingAlertsException('unauthorized');
      }
    } on FormatException {
      throw const BookingAlertsException('unauthorized');
    } on TypeError {
      throw const BookingAlertsException('unauthorized');
    }
  }

  Future<Map<String, Object?>> _rpc(
    String fn,
    Map<String, Object?> body,
  ) async {
    Future<http.Response> call(String? token) {
      _validateSessionToken(token);
      return _http
          .post(
            Uri.parse(
              '${baseUrl.replaceFirst(RegExp(r'/$'), '')}/rest/v1/rpc/$fn',
            ),
            headers: {
              'apikey': anonKey,
              'Authorization': 'Bearer $token',
              'Content-Type': 'application/json',
            },
            body: jsonEncode(body),
          )
          .timeout(timeout);
    }

    http.Response response;
    try {
      response = await call(await accessToken());
      if (response.statusCode == 401 && onUnauthorized != null) {
        response = await call(await onUnauthorized!());
      }
    } on TimeoutException {
      throw const BookingAlertsException('offline');
    } on http.ClientException {
      throw const BookingAlertsException('offline');
    }
    Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(response.bodyBytes));
    } on FormatException {
      if (response.statusCode < 400) rethrow;
    }
    if (response.statusCode >= 400 ||
        decoded is Map && decoded['error'] != null) {
      final data = decoded is Map ? decoded : const {};
      throw BookingAlertsException(
        '${data['error'] ?? (response.statusCode == 401 ? 'unauthorized' : data['message'] ?? data['code'] ?? 'rpc_error')}',
        statusCode: response.statusCode,
        retryAfterSeconds: (data['retry_after_seconds'] as num?)?.toInt(),
      );
    }
    if (decoded is! Map) {
      throw const FormatException('booking RPC response is not an object');
    }
    return Map<String, Object?>.from(decoded);
  }

  List<BookingAlertEvent> _events(Object? raw) {
    if (raw is! List) {
      throw const FormatException('booking RPC response has no events');
    }
    final seen = <String>{};
    return List.unmodifiable(
      [
        for (final row in raw)
          if (row is Map)
            BookingAlertEvent.fromJson(row)
          else
            throw const FormatException('invalid booking event'),
      ].where((event) => seen.add(event.eventId)),
    );
  }

  @override
  Stream<void> ownerChanges(String ownerId) {
    if (ownerId.isEmpty ||
        expectedUserId == null ||
        expectedUserId != ownerId) {
      return const Stream<void>.empty();
    }
    late final StreamController<void> controller;
    RealtimeChannel? channel;
    var cancelled = false;
    controller = StreamController<void>(
      onListen: () async {
        try {
          // This app's authenticated transport owns the access token. Set it
          // explicitly before joining the private owner channel so the
          // channel's RLS identity matches the same user as the RPC calls.
          final token = await accessToken();
          if (cancelled || controller.isClosed) return;
          _validateSessionToken(token);
          final client = Supabase.instance.client;
          await client.realtime.setAuth(token);
          if (cancelled || controller.isClosed) return;
          channel = client.channel(
            'owner-booking-alerts:$ownerId',
            opts: const RealtimeChannelConfig(private: true),
          );
          channel!
              .onBroadcast(
                event: 'booking_alert_changed',
                callback: (_) {
                  if (!controller.isClosed) controller.add(null);
                },
              )
              .subscribe();
        } catch (error, stack) {
          if (!controller.isClosed) controller.addError(error, stack);
        }
      },
      onCancel: () async {
        cancelled = true;
        final current = channel;
        channel = null;
        if (current != null) {
          try {
            await Supabase.instance.client.removeChannel(current);
          } catch (_) {
            // Removing a channel is best-effort during logout/disposal.
          }
        }
        await controller.close();
      },
    );
    return controller.stream;
  }

  @override
  Future<BookingAlertPage> getClinicInbox({
    String? after,
    int limit = 50,
  }) async {
    final data = await _rpc('get_clinic_booking_inbox', {
      'p_after': after,
      'p_limit': limit.clamp(1, 100),
    });
    return BookingAlertPage(
      events: _events(data['events']),
      nextCursor: data['next_cursor'] as String?,
    );
  }

  @override
  Future<BookingEventDetails> getEventDetails(String eventId) async {
    final data = await _rpc('get_booking_event_details', {
      'p_event_id': eventId,
    });
    if (data['event'] is! Map || data['booking'] is! Map) {
      throw const FormatException('booking details missing');
    }
    return BookingEventDetails(
      event: BookingAlertEvent.fromJson(data['event'] as Map),
      booking: Map.unmodifiable(
        Map<String, Object?>.from(data['booking'] as Map),
      ),
    );
  }

  @override
  Future<BookingReadReceipt> markRead(String eventId, int revision) async =>
      BookingReadReceipt.fromJson(
        await _rpc('mark_booking_event_read', {
          'p_event_id': eventId,
          'p_revision': revision,
        }),
      );

  @override
  Future<bool> markReceived(String eventId, {String? deliveryId}) async {
    final data = await _rpc('mark_booking_push_received', {
      'p_event_id': eventId,
      'p_delivery_id': deliveryId,
    });
    return data['received'] == true;
  }

  @override
  Future<Set<String>> markReceivedMany(List<String> eventIds) async {
    final ids = eventIds.where((id) => id.isNotEmpty).toSet().toList();
    if (ids.isEmpty) return const {};
    final confirmed = <String>{};
    // Keep every RPC below the server's hard batch bound. Inbox pages are
    // smaller, but callers may coalesce several pages before acknowledging.
    for (var start = 0; start < ids.length; start += 100) {
      final batch = ids.sublist(start, (start + 100).clamp(0, ids.length));
      final data = await _rpc('mark_booking_push_received_batch', {
        'p_event_ids': batch,
      });
      final received = data['received_event_ids'];
      if (received is! List || received.any((id) => id is! String)) {
        throw const FormatException('received event acknowledgement missing');
      }
      confirmed.addAll(received.cast<String>().where(batch.toSet().contains));
    }
    return Set.unmodifiable(confirmed);
  }

  @override
  Future<List<BookingAlertEvent>> getOwnerAlerts(
    String entity,
    List<String> bookingIds,
  ) async {
    if (bookingIds.isEmpty) return const [];
    return _events(
      (await _rpc('get_owner_booking_alerts', {
        'p_entity': entity,
        'p_booking_ids': bookingIds.toSet().toList(),
      }))['events'],
    );
  }

  @override
  Future<void> resend(String eventId) async {
    final data = await _rpc('resend_booking_event', {'p_event_id': eventId});
    if (data['ok'] != true) {
      throw const FormatException('resend acknowledgement missing');
    }
  }

  @override
  Future<bool> getAutoSendEnabled() async =>
      (await _rpc('get_booking_alert_preferences', {}))['auto_send'] == true;

  @override
  Future<void> setAutoSendEnabled(bool enabled) async {
    final data = await _rpc('set_booking_alert_auto_send', {
      'p_enabled': enabled,
    });
    if (data['ok'] != true) {
      throw const FormatException(
        'booking alert preference acknowledgement missing',
      );
    }
  }

  Future<void> registerInstallation(
    String installationId,
    String token, {
    String platform = 'android',
  }) async {
    final data = await _rpc('register_push_installation', {
      'p_installation_id': installationId,
      'p_token': token,
      'p_platform': platform,
    });
    if (data['ok'] != true) {
      throw const FormatException('registration acknowledgement missing');
    }
  }

  Future<void> unregisterInstallation(String installationId) async {
    final data = await _rpc('unregister_push_installation', {
      'p_installation_id': installationId,
    });
    if (data['ok'] != true) {
      throw const FormatException('unregister acknowledgement missing');
    }
  }
}
