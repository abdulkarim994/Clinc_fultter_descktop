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

  /// Private `clinic-inbox:<uid>` broadcast: a new booking event reached this
  /// clinic account. Emits once per event so the inbox can refresh and ack.
  Stream<void> clinicInboxChanges();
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

  // Only actual INSERTs into the delivery outbox signal a tray notification.
  // Broadcast reconnects and calendar invalidations must never alert.
  final _signals = StreamController<Map<String, dynamic>>.broadcast();
  Stream<Map<String, dynamic>> get traySignals => _signals.stream;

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
  Stream<void> ownerChanges(String ownerId) =>
      ownerUpdates(ownerId).map<void>((_) {});

  /// A clinic edit sends an empty object. Receipt broadcasts identify the
  /// booking, and only need the small receipt query, never a full sync.
  Stream<bool> ownerUpdates(String ownerId) {
    if (ownerId.isEmpty ||
        expectedUserId == null ||
        expectedUserId != ownerId) {
      return const Stream<bool>.empty();
    }
    return _broadcastStream(
      topic: 'owner-booking-alerts:$ownerId',
      event: 'booking_alert_changed',
    );
  }

  @override
  Stream<void> clinicInboxChanges() {
    final uid = expectedUserId;
    if (uid == null || uid.isEmpty) return const Stream<void>.empty();
    return _broadcastStream(
      topic: 'clinic-inbox:$uid',
      event: 'booking_alert_new',
    ).map<void>((_) {});
  }

  /// How often the realtime socket token is re-validated. Supabase access
  /// tokens live ~1h; a private channel whose JWT expired silently stops
  /// delivering, which looked like "notifications arrive late".
  static const realtimeTokenRefresh = Duration(minutes: 10);

  Stream<bool> _broadcastStream({
    required String topic,
    required String event,
  }) {
    late final StreamController<bool> controller;
    RealtimeChannel? channel;
    late SupabaseClient client;
    var renewing = false;
    Timer? renew;
    String? lastToken;
    var cancelled = false;
    Timer? retry;
    Future<void> connect() async {
      try {
        // This app's authenticated transport owns the access token. Set it
        // explicitly before joining the private channel so its RLS
        // identity matches the same user as the RPC calls.
        final token = await accessToken();
        if (cancelled || controller.isClosed) return;
        _validateSessionToken(token);
        lastToken = token;
        client = Supabase.instance.client;
        await client.realtime.setAuth(token);
        if (cancelled || controller.isClosed) return;
        channel = client.channel(
          topic,
          opts: const RealtimeChannelConfig(private: true),
        );
        if (event == 'booking_alert_new') {
          channel!.onBroadcast(
            event: 'booking_tray_v9',
            callback: (payload) {
              if (!cancelled && !controller.isClosed) {
                final body = payload['payload'];
                _signals.add(
                  body is Map ? Map<String, dynamic>.from(body) : payload,
                );
              }
            },
          );
        }
        channel!
            .onBroadcast(
              event: event,
              callback: (data) {
                if (cancelled || controller.isClosed) return;
                final payload = data['payload'];
                final value = payload is Map ? payload : data;
                controller.add(value['booking_id'] == null);
              },
            )
            .subscribe((status, error) {
              if (status == RealtimeSubscribeStatus.subscribed &&
                  !cancelled &&
                  !controller.isClosed) {
                controller.add(true);
              }
            });
        // Renew the realtime JWT before it expires and tell the consumer to
        // re-read once, so nothing missed while the socket was stale is lost.
        renew = Timer.periodic(realtimeTokenRefresh, (_) async {
          if (renewing || cancelled) return;
          renewing = true;
          try {
            final fresh = await accessToken();
            if (cancelled || controller.isClosed) return;
            _validateSessionToken(fresh);
            if (fresh != lastToken) {
              await client.realtime.setAuth(fresh);
              lastToken = fresh;
              if (!cancelled && !controller.isClosed) controller.add(true);
            }
          } catch (_) {
            // Transient: the next tick retries; RPC polling still works.
          } finally {
            renewing = false;
          }
        });
      } catch (error, stack) {
        if (!cancelled && !controller.isClosed) {
          controller.addError(error, stack);
          final previous = channel;
          channel = null;
          if (previous != null) {
            try {
              await client.removeChannel(previous);
            } catch (_) {}
          }
          if (!cancelled) retry = Timer(const Duration(seconds: 5), connect);
        }
      }
    }

    controller = StreamController<bool>(
      onListen: connect,
      onCancel: () async {
        cancelled = true;
        retry?.cancel();
        renew?.cancel();
        final current = channel;
        channel = null;
        if (current != null) {
          try {
            await client.removeChannel(current);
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
    final lim = limit.clamp(1, 100);
    // `after` is the opaque cursor from the previous page: the last event_seq.
    final before = after == null ? null : int.tryParse(after);
    if (after != null && (before == null || before <= 0)) {
      throw const FormatException('invalid booking cursor');
    }
    final data = await _rpc('get_clinic_booking_inbox_v2', {
      'p_before_seq': before,
      'p_limit': lim,
    });
    final raw = data['events'];
    final events = _events(raw);
    // Advance by the raw page boundary, even if event IDs were repeated.
    // A missing or non-decreasing sequence must never restart page one.
    String? next;
    if (raw is List && raw.length >= lim) {
      final seq = (raw.last as Map)['event_seq'];
      if (raw.length > lim ||
          seq is! int ||
          seq <= 0 ||
          (before != null && seq >= before)) {
        throw const FormatException('invalid booking page boundary');
      }
      next = '$seq';
    }
    return BookingAlertPage(
      events: events,
      nextCursor: next,
      unread: (data['unread'] as num?)?.toInt(),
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
      trayEligible: data['tray_eligible'] != false,
      event: BookingAlertEvent.fromJson(data['event'] as Map),
      booking: Map.unmodifiable(
        Map<String, Object?>.from(data['booking'] as Map),
      ),
    );
  }

  Future<Set<String>> readBatch(List<String> eventIds) async {
    if (eventIds.isEmpty) return {};
    final result = await _rpc('read_booking_batch_v9', {'p_events': eventIds});
    final ack = result['read'];
    if (ack is! List ||
        ack.any((id) => id is! String || !eventIds.contains(id))) {
      throw const FormatException('invalid booking read acknowledgement');
    }
    return ack.cast<String>().toSet();
  }

  @override
  Future<BookingReadReceipt> markRead(String eventId, int revision) async {
    final data = await _rpc('mark_booking_event_read_v2', {
      'p_event_id': eventId,
    });
    if (data['ok'] != true || data['event_id'] != eventId) {
      throw const FormatException('missing or mismatched read acknowledgement');
    }
    return BookingReadReceipt(
      eventId: eventId,
      revision: revision,
      userId: expectedUserId ?? '',
      label: '',
      readAt: DateTime.parse('${data['read_at']}'),
    );
  }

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
    // The server accepts at most 200 ids per call; stay well below it.
    for (var start = 0; start < ids.length; start += 100) {
      final batch = ids.sublist(start, (start + 100).clamp(0, ids.length));
      final data = await _rpc('ack_booking_events_delivered', {
        'p_event_ids': batch,
        'p_via': 'realtime',
      });
      final acked = data['acked'];
      if (acked is! List || acked.any((id) => id is! String)) {
        throw const FormatException('received event acknowledgement missing');
      }
      confirmed.addAll(acked.cast<String>().where(batch.toSet().contains));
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
      (await _rpc('get_owner_booking_alerts_v2', {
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

  Future<BookingAlertPage> daySignals() async {
    final data = await _rpc('booking_signals_v10', const {});
    return BookingAlertPage(events: _events(data['events']));
  }

  Future<void> registerNoticeDevice(String id, String token, String key) async {
    final data = await _rpc('register_booking_device_v10', {
      'p_installation_id': id,
      'p_token': token,
      'p_notice_key': key,
    });
    if (data['ok'] != true) {
      throw const FormatException('device registration failed');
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
