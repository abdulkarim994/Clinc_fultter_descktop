import 'dart:async';
import 'dart:convert';

import 'package:dental_clinic_flutter/data/push/booking_push_ack.dart';
import 'package:dental_clinic_flutter/data/push/android_booking_push.dart';
import 'package:dental_clinic_flutter/data/push/booking_push_display.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const event = '84e0e550-44ac-4e74-b351-e8e00b97376d';
const delivery = 'a8ca4be0-76d1-4b9d-a85e-44133de79e99';
const payload = <String, Object?>{
  'type': 'booking_alert',
  'kind': 'booking_added',
  'event_id': event,
  'delivery_id': delivery,
  'ack_secret': 'opaque-fixture-not-a-real-secret',
  'entity': 'appointments',
  'booking_kind': 'review',
};
Map<String, Object?> response() => {
  'ok': true,
  'kind': 'booking_added',
  'event_id': event,
  'entity': 'appointments',
  'booking_id': 'fixture-booking-id',
  'clinic_id': 'fixture-clinic-id',
  'patient_name': 'Fixture patient',
  'treatment': 'Fixture treatment',
  'date': '2026-12-31',
  'time': '09:15',
};

PublicBookingPushAcknowledger ackWith(
  Future<http.Response> Function(http.Request) send, {
  Duration timeout = const Duration(seconds: 1),
}) => PublicBookingPushAcknowledger(
  baseUrl: 'https://clinic.invalid/',
  publishableKey: 'fixture-public-api-key',
  clientFactory: () => MockClient(send),
  timeout: timeout,
);

void main() {
  test(
    'both real native notification configurations remain private with event-only identity',
    () {
      for (final kind in ['booking_added', 'booking_cancelled']) {
        final details = bookingPushAndroidDetails(eventId: event, kind: kind);
        expect(details.visibility, NotificationVisibility.private);
        expect(details.tag, event);
        expect(details.onlyAlertOnce, isTrue);
        expect(details.channelId, bookingPushChannelForKind(kind));
        expect(details.sound!.sound, bookingPushSoundForKind(kind));
      }
    },
  );

  test(
    'new and cancelled alerts use distinct channels and shippable sounds',
    () {
      expect(bookingPushChannelForKind('booking_added'), bookingPushChannelId);
      expect(
        bookingPushChannelForKind('booking_cancelled'),
        bookingCancelledPushChannelId,
      );
      expect(bookingPushChannelId, isNot(bookingCancelledPushChannelId));
      expect(bookingPushSoundForKind('booking_added'), 'booking_added');
      expect(bookingPushSoundForKind('booking_cancelled'), 'booking_cancelled');
    },
  );

  test(
    'server details format Arabic unlocked titles/time and date only when not today',
    () {
      BookingPushDetails details(String kind, String time) =>
          BookingPushDetails(
            eventId: event,
            entity: 'appointments',
            kind: kind,
            patientName: 'Fixture patient',
            treatment: 'Fixture treatment',
            date: '2026-12-31',
            time: time,
          );
      expect(details('booking_added', '18:00').title, 'حجز قادم');
      expect(details('booking_cancelled', '18:00').title, 'تم إلغاء الحجز');
      expect(
        details('booking_added', '18:00').bodyAt(DateTime(2026, 12, 31)),
        'Fixture patient / Fixture treatment، الساعة 6:00 مساءً',
      );
      expect(
        details('booking_added', '00:05:00').bodyAt(DateTime(2027, 1, 1)),
        'Fixture patient / Fixture treatment، الساعة 12:05 صباحًا، 2026-12-31',
      );
      expect(
        details('booking_cancelled', '12:30').bodyAt(DateTime(2026, 12, 31)),
        'Fixture patient / Fixture treatment، الساعة 12:30 مساءً',
      );
    },
  );

  test(
    'background/shared handler fetches cancellation details before private display',
    () async {
      final shownKinds = <String>[];
      final shownTitles = <String>[];
      final ack = ackWith(
        (_) async => http.Response(
          jsonEncode({...response(), 'kind': 'booking_cancelled'}),
          200,
        ),
      );
      final display = BookingPushNotificationDisplay(
        storage: _Storage(),
        showNotification:
            (
              eventId,
              id, {
              required title,
              required body,
              required kind,
            }) async {
              shownKinds.add(kind);
              shownTitles.add(title);
            },
      );
      expect(
        await handleBookingDataPush(
          data: {...payload, 'kind': 'booking_cancelled'},
          acknowledger: ack,
          display: display,
        ),
        isTrue,
      );
      expect(shownKinds, ['booking_cancelled']);
      expect(shownTitles, ['تم إلغاء الحجز']);
    },
  );

  test(
    'strict data-only envelope rejects malformed, legacy and patient fields',
    () {
      expect(BookingPushEnvelope.parse(payload), isNotNull);
      for (final patch in <Map<String, Object?>>[
        {'type': 'other'},
        {'kind': 'booking_updated'},
        {'event_id': '../patient'},
        {'delivery_id': 1},
        {'ack_secret': ''},
        {'ack_secret': null},
        {'entity': 'patients'},
        {'booking_kind': 'unknown'},
        {'patient_name': 'Never accept FCM patient details'},
        {'treatment': 'Never accept'},
        {'notification': 'Never accept'},
      ]) {
        expect(BookingPushEnvelope.parse({...payload, ...patch}), isNull);
      }
      expect(BookingPushEnvelope.parse({'event_id': event}), isNull);
      expect(
        BookingPushEnvelope.parse(payload).toString(),
        isNot(contains('opaque')),
      );
    },
  );

  test(
    'public RPC sends only publishable apikey and exact opaque capability',
    () async {
      var calls = 0;
      final ack = ackWith((request) async {
        calls++;
        expect(request.method, 'POST');
        expect(
          request.url.toString(),
          'https://clinic.invalid/rest/v1/rpc/ack_booking_push',
        );
        expect(request.followRedirects, isFalse);
        expect(request.headers['apikey'], 'fixture-public-api-key');
        expect(
          request.headers.keys.map((v) => v.toLowerCase()),
          isNot(contains('authorization')),
        );
        expect(
          request.headers.keys.map((v) => v.toLowerCase()),
          isNot(contains('cookie')),
        );
        expect(jsonDecode(request.body), {
          'p_delivery_id': delivery,
          'p_secret': payload['ack_secret'],
        });
        return http.Response(jsonEncode(response()), 200);
      });
      final details = await ack.acknowledge(
        BookingPushEnvelope.parse(payload)!,
      );
      expect(calls, 1);
      expect(details!.body, contains('Fixture patient'));
      expect(details.body, contains('9:15 صباحًا'));
      expect(details.toString(), isNot(contains('Fixture')));
    },
  );

  test(
    'RPC rejects errors, mismatched IDs/entity and incomplete server details',
    () async {
      for (final patch in <Map<String, Object?>>[
        {'ok': false},
        {'kind': 'booking_cancelled'},
        {'event_id': delivery},
        {'entity': 'queue_patients'},
        {'booking_id': 1},
        {'clinic_id': null},
        {'patient_name': null},
        {'treatment': <String>[]},
        {'date': 1},
        {'time': null},
      ]) {
        final ack = ackWith(
          (_) async =>
              http.Response(jsonEncode({...response(), ...patch}), 200),
        );
        expect(
          await ack.acknowledge(BookingPushEnvelope.parse(payload)!),
          isNull,
        );
      }
      for (final status in [301, 401, 403, 404, 429, 500]) {
        final ack = ackWith(
          (_) async => http.Response(jsonEncode(response()), status),
        );
        expect(
          await ack.acknowledge(BookingPushEnvelope.parse(payload)!),
          isNull,
        );
      }
      for (final body in ['not json', '[]', '{}']) {
        expect(
          await ackWith(
            (_) async => http.Response(body, 200),
          ).acknowledge(BookingPushEnvelope.parse(payload)!),
          isNull,
        );
      }
    },
  );

  test(
    'network failure, expiry and timeout do not display or refresh auth',
    () async {
      for (final ack in [
        ackWith(
          (_) async => throw http.ClientException('fixture network error'),
        ),
        ackWith(
          (_) async => http.Response('{"ok":false,"error":"expired"}', 200),
        ),
        ackWith(
          (_) => Completer<http.Response>().future,
          timeout: const Duration(milliseconds: 1),
        ),
      ]) {
        final display = _Display();
        expect(
          await handleBookingDataPush(
            data: payload,
            acknowledger: ack,
            display: display,
          ),
          isFalse,
        );
        expect(display.shown, isEmpty);
      }
    },
  );

  test(
    'arrival always acks; permission and persistent event dedup gate only display',
    () async {
      var calls = 0;
      final ack = ackWith((_) async {
        calls++;
        return http.Response(jsonEncode(response()), 200);
      });
      final display = _Display();
      expect(
        await handleBookingDataPush(
          data: payload,
          acknowledger: ack,
          display: display,
          mayDisplay: () => false,
        ),
        isTrue,
      );
      expect(display.shown, isEmpty);
      for (var i = 0; i < 3; i++) {
        await handleBookingDataPush(
          data: {...payload, 'delivery_id': i == 0 ? delivery : event},
          acknowledger: ack,
          display: display,
        );
      }
      expect(calls, 4);
      expect(display.shown, [event]);
    },
  );

  test(
    'session invalidation during independent ack suppresses private details',
    () async {
      final gate = Completer<http.Response>();
      var current = true;
      final display = _Display();
      final work = handleBookingDataPush(
        data: payload,
        acknowledger: ackWith((_) => gate.future),
        display: display,
        mayDisplay: () => current,
      );
      current = false;
      gate.complete(http.Response(jsonEncode(response()), 200));
      expect(await work, isTrue);
      expect(display.shown, isEmpty);
    },
  );

  test(
    'stable native event ID and event-only ledger survive display recreation',
    () async {
      final storage = _Storage();
      final ids = <int>[];
      Future<void> show(
        String eventId,
        int notificationId, {
        required String title,
        required String body,
        required String kind,
      }) async {
        ids.add(notificationId);
      }

      final ack = ackWith(
        (_) async => http.Response(jsonEncode(response()), 200),
      );
      for (var restart = 0; restart < 2; restart++) {
        await handleBookingDataPush(
          data: payload,
          acknowledger: ack,
          display: BookingPushNotificationDisplay(
            storage: storage,
            showNotification: show,
          ),
        );
      }
      expect(ids, [bookingPushNotificationId(event)]);
      expect(bookingPushNotificationId(event.toUpperCase()), ids.single);
      expect(bookingPushNotificationId(delivery), isNot(ids.single));
      expect(jsonDecode(storage.raw!), [event]);
      expect(storage.raw, isNot(contains('opaque')));
      expect(storage.raw, isNot(contains('Fixture')));
    },
  );

  test(
    'invalid/missing compile-time config fails closed without HTTP',
    () async {
      var clients = 0;
      for (final url in [
        '',
        'http://clinic.invalid',
        'https://u:p@clinic.invalid',
        'https://clinic.invalid?token=x',
      ]) {
        final ack = PublicBookingPushAcknowledger(
          baseUrl: url,
          publishableKey: 'fixture-public-api-key',
          clientFactory: () {
            clients++;
            throw StateError('must not connect');
          },
        );
        expect(
          await ack.acknowledge(BookingPushEnvelope.parse(payload)!),
          isNull,
        );
      }
      expect(clients, 0);
    },
  );
}

class _Display implements BookingPushDisplay {
  final shown = <String>[];
  final remembered = <String>{};
  @override
  Future<bool> wasDisplayed(String eventId) async =>
      remembered.contains(eventId);
  @override
  Future<void> rememberDisplayed(String eventId) async {
    remembered.add(eventId);
  }

  @override
  Future<void> show(
    BookingPushDetails details,
    BookingPushEnvelope envelope,
  ) async {
    shown.add(details.eventId);
  }
}

class _Storage extends FlutterSecureStorage {
  String? raw;
  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async => raw;
  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    raw = value;
  }
}
