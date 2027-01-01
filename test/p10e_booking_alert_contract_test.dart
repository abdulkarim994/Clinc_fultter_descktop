import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:dental_clinic_flutter/data/cloud/booking_alerts_transport.dart';

Map<String, Object?> event({String id = 'event-1', int revision = 10}) => {
  'event_id': id,
  'entity': 'appointments',
  'booking_id': 'a1',
  'clinic_id': 'عيادة',
  'revision': revision,
  'delivery_state': 'pending',
  'read_by': <Object?>[],
};

String jwt(String uid) =>
    'eyJhbGciOiJub25lIn0.${base64Url.encode(utf8.encode(jsonEncode({'sub': uid}))).replaceAll('=', '')}.signature';

void main() {
  test(
    'bound transport never sends a new account token after account switch',
    () async {
      var calls = 0;
      final transport = SupabaseBookingAlertsTransport(
        baseUrl: 'https://example.test',
        anonKey: 'anon',
        expectedUserId: 'first-user',
        accessToken: () async => jwt('first-user'),
        onUnauthorized: () async => jwt('second-user'),
        httpClient: MockClient((_) async {
          calls++;
          return http.Response('{}', 401);
        }),
      );
      await expectLater(
        transport.unregisterInstallation('device'),
        throwsA(
          isA<BookingAlertsException>().having(
            (e) => e.code,
            'code',
            'unauthorized',
          ),
        ),
      );
      expect(calls, 1);
    },
  );
  test(
    'event is unread until an explicit receipt and rejects malformed identity',
    () {
      final parsed = BookingAlertEvent.fromJson(event());
      expect(parsed.isRead, isFalse);
      expect(parsed.clinicId, 'عيادة');
      expect(
        () => BookingAlertEvent.fromJson({'event_id': 'x'}),
        throwsFormatException,
      );
      expect(
        () => BookingAlertEvent.fromJson({...event(), 'revision': 0}),
        throwsFormatException,
      );
    },
  );

  test(
    'inbox deduplicates event IDs and preserves server cursor without acknowledging',
    () async {
      final calls = <String>[];
      final repo = SupabaseBookingAlertsTransport(
        baseUrl: 'https://example.test',
        anonKey: 'anon',
        accessToken: () async => 'session',
        httpClient: MockClient((r) async {
          calls.add(r.url.path);
          expect(jsonDecode(r.body), {'p_before_seq': 50, 'p_limit': 2});
          expect(r.headers['authorization'], 'Bearer session');
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'events': [
                  for (int i = 0; i < 2; i++) {...event(), 'event_seq': 49},
                ],
                'unread': 1,
              }),
            ),
            200,
          );
        }),
      );
      final page = await repo.getClinicInbox(after: '50', limit: 2);
      expect(page.events, hasLength(1));
      expect(page.nextCursor, '49');
      expect(page.unread, 1);
      expect(calls, ['/rest/v1/rpc/get_clinic_booking_inbox_v2']);
    },
  );

  test(
    'details and receipt keep opened revision after booking changes',
    () async {
      final calls = <String>[];
      final repo = SupabaseBookingAlertsTransport(
        baseUrl: 'https://example.test',
        anonKey: 'anon',
        expectedUserId: 'reader',
        accessToken: () async => jwt('reader'),
        httpClient: MockClient((r) async {
          final fn = r.url.path.split('/').last;
          calls.add(fn);
          if (fn == 'get_booking_event_details') {
            expect(jsonDecode(r.body), {'p_event_id': 'event-1'});
            return http.Response.bytes(
              utf8.encode(
                jsonEncode({
                  'event': event(),
                  'booking': {'id': 'a1', 'notes': 'changed'},
                }),
              ),
              200,
            );
          }
          expect(fn, 'mark_booking_event_read_v2');
          expect(jsonDecode(r.body), {'p_event_id': 'event-1'});
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'event_id': 'event-1',
                'ok': true,
                'read_at': '2026-12-08T08:00:00Z',
              }),
            ),
            200,
          );
        }),
      );
      final details = await repo.getEventDetails('event-1');
      expect(calls, ['get_booking_event_details']);
      final receipt = await repo.markRead(
        details.event.eventId,
        details.event.revision,
      );
      expect(receipt.userId, 'reader');
      expect(receipt.revision, 10);
    },
  );

  test(
    'inbox rejects a repeating cursor and receipts for another event',
    () async {
      final repo = SupabaseBookingAlertsTransport(
        baseUrl: 'https://example.test',
        anonKey: 'anon',
        accessToken: () async => 'session',
        httpClient: MockClient(
          (r) async => http.Response.bytes(
            utf8.encode(
              jsonEncode(
                r.url.path.endsWith('get_clinic_booking_inbox_v2')
                    ? {
                        'events': [
                          {...event(), 'event_seq': 50},
                        ],
                      }
                    : {
                        'ok': true,
                        'event_id': 'event-2',
                        'read_at': '2026-12-08T08:00:00Z',
                      },
              ),
            ),
            200,
          ),
        ),
      );
      await expectLater(
        repo.getClinicInbox(after: '50', limit: 1),
        throwsFormatException,
      );
      await expectLater(
        repo.getClinicInbox(after: 'bad'),
        throwsFormatException,
      );
      await expectLater(repo.markRead('event-1', 10), throwsFormatException);
    },
  );

  test('owner status and resend use narrow RPCs and typed errors', () async {
    final repo = SupabaseBookingAlertsTransport(
      baseUrl: 'https://example.test',
      anonKey: 'anon',
      accessToken: () async => 'session',
      httpClient: MockClient((r) async {
        if (r.url.path.endsWith('get_owner_booking_alerts_v2')) {
          expect(jsonDecode(r.body), {
            'p_entity': 'queue_patients',
            'p_booking_ids': ['q1'],
          });
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'events': [event()],
              }),
            ),
            200,
          );
        }
        expect(r.url.path.split('/').last, 'resend_booking_event');
        expect(jsonDecode(r.body), {'p_event_id': 'event-1'});
        return http.Response(
          '{"error":"resend_cooldown","retry_after_seconds":60}',
          200,
        );
      }),
    );
    expect(
      await repo.getOwnerAlerts('queue_patients', ['q1', 'q1']),
      hasLength(1),
    );
    await expectLater(
      repo.resend('event-1'),
      throwsA(
        isA<BookingAlertsException>()
            .having((e) => e.code, 'code', 'resend_cooldown')
            .having((e) => e.retryAfterSeconds, 'retry', 60),
      ),
    );
  });

  test(
    '401 refreshes once; installation identity always comes from session',
    () async {
      var count = 0;
      final repo = SupabaseBookingAlertsTransport(
        pushCapabilities: const ['data_ack_v1'],
        baseUrl: 'https://example.test',
        anonKey: 'anon',
        accessToken: () async => 'old',
        onUnauthorized: () async => 'fresh',
        httpClient: MockClient((r) async {
          count++;
          if (count == 1) return http.Response('{}', 401);
          expect(r.headers['authorization'], 'Bearer fresh');
          expect(jsonDecode(r.body), {
            'p_installation_id': 'device',
            'p_token': 'token',
            'p_platform': 'android',
            'p_capabilities': ['data_ack_v1'],
          });
          return http.Response('{"ok":true}', 200);
        }),
      );
      await repo.registerInstallation('device', 'token');
      expect(count, 2);
    },
  );

  test(
    'malformed success, no session and network errors fail closed',
    () async {
      SupabaseBookingAlertsTransport make(
        Future<String?> Function() token,
        http.Client client,
      ) => SupabaseBookingAlertsTransport(
        baseUrl: 'https://example.test',
        anonKey: 'anon',
        accessToken: token,
        httpClient: client,
      );
      await expectLater(
        make(
          () async => null,
          MockClient((_) async => throw StateError('must not call')),
        ).getClinicInbox(),
        throwsA(
          isA<BookingAlertsException>().having(
            (e) => e.code,
            'code',
            'unauthorized',
          ),
        ),
      );
      await expectLater(
        make(
          () async => 'x',
          MockClient((_) async => http.Response('{}', 200)),
        ).getClinicInbox(),
        throwsFormatException,
      );
      await expectLater(
        make(
          () async => 'x',
          MockClient((_) async => throw http.ClientException('offline')),
        ).getClinicInbox(),
        throwsA(
          isA<BookingAlertsException>().having(
            (e) => e.code,
            'code',
            'offline',
          ),
        ),
      );
    },
  );
}
