import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:dental_clinic_flutter/data/cloud/booking_alerts_transport.dart';

Map<String, Object?> event({
  String id = 'event-1',
  int revision = 10,
  int seq = 49,
}) => {
  'event_id': id,
  'event_seq': seq,
  'entity': 'appointments',
  'booking_id': 'a1',
  'clinic_id': 'عيادة',
  'revision': revision,
  'delivery_state': 'pending',
  'read_by': <Object?>[],
};

void main() {
  test(
    'bound transport never sends a new account token after account switch',
    () async {
      String jwt(String uid) =>
          'eyJhbGciOiJub25lIn0.${base64Url.encode(utf8.encode(jsonEncode({'sub': uid}))).replaceAll('=', '')}.signature';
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
                'events': [event(), event()],
                'unread': 12,
              }),
            ),
            200,
          );
        }),
      );
      final page = await repo.getClinicInbox(after: '50', limit: 2);
      expect(page.events, hasLength(1));
      expect(page.nextCursor, '49');
      expect(page.unread, 12);
      expect(page.events.single.eventSeq, 49);
      expect(calls, ['/rest/v1/rpc/get_clinic_booking_inbox_v2']);
    },
  );

  test(
    'details and v2 receipt keep opened event and revision after booking changes',
    () async {
      final calls = <String>[];
      final repo = SupabaseBookingAlertsTransport(
        baseUrl: 'https://example.test',
        anonKey: 'anon',
        expectedUserId: 'reader',
        accessToken: () async =>
            'eyJhbGciOiJub25lIn0.${base64Url.encode(utf8.encode(jsonEncode({'sub': 'reader'}))).replaceAll('=', '')}.signature',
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
          // Migration 0147 binds the revision to the immutable event_id
          // on the server; it is no longer a caller-supplied argument.
          expect(fn, 'mark_booking_event_read_v2');
          expect(jsonDecode(r.body), {'p_event_id': 'event-1'});
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'ok': true,
                'event_id': 'event-1',
                'read_at': '2026-12-08T08:00:00Z',
                'delivered_at': '2026-12-08T07:59:00Z',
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
      expect(receipt.eventId, 'event-1');
      expect(receipt.revision, 10);
      expect(receipt.readAt, DateTime.utc(2026, 12, 8, 8));
      expect(calls, [
        'get_booking_event_details',
        'mark_booking_event_read_v2',
      ]);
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
        expect(r.url.path, '/rest/v1/rpc/resend_booking_event');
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
    'v2 pagination continues after a duplicate full page and stops on short page',
    () async {
      final requests = <Object?>[];
      final repo = SupabaseBookingAlertsTransport(
        baseUrl: 'https://example.test',
        anonKey: 'anon',
        accessToken: () async => 'session',
        httpClient: MockClient((r) async {
          final body = jsonDecode(r.body) as Map;
          requests.add(body['p_before_seq']);
          final rows = body['p_before_seq'] == null
              ? [event(), event()]
              : [event(id: 'older-event', seq: 48)];
          return http.Response.bytes(utf8.encode(jsonEncode({'events': rows})), 200);
        }),
      );
      final first = await repo.getClinicInbox(limit: 2);
      expect(first.events, hasLength(1));
      expect(first.nextCursor, '49');
      final second = await repo.getClinicInbox(
        after: first.nextCursor,
        limit: 2,
      );
      expect(second.events.single.eventId, 'older-event');
      expect(second.nextCursor, isNull);
      expect(requests, [null, 49]);
    },
  );

  test('v2 malformed or nonadvancing cursor fails closed', () async {
    var calls = 0;
    final repo = SupabaseBookingAlertsTransport(
      baseUrl: 'https://example.test',
      anonKey: 'anon',
      accessToken: () async => 'session',
      httpClient: MockClient((_) async {
        calls++;
        return http.Response.bytes(
          utf8.encode(jsonEncode({'events': [event(seq: 50)]})),
          200,
        );
      }),
    );
    await expectLater(
      repo.getClinicInbox(after: 'invalid'),
      throwsFormatException,
    );
    expect(calls, 0);
    await expectLater(repo.getClinicInbox(after: '50'), throwsFormatException);
    expect(calls, 1);
  });

  test('v2 parser rejects incomplete and inconsistent page sequences', () {
    BookingAlertPage parse(List<Map<String, Object?>> events) =>
        BookingAlertPage.fromInboxV2(
          {'events': events},
          before: null,
          limit: 2,
        );
    expect(parse([]).nextCursor, isNull);
    expect(() => parse([event()..remove('event_seq')]), throwsFormatException);
    expect(
      () => parse([event(seq: 48), event(id: 'later-event', seq: 49)]),
      throwsFormatException,
    );
    expect(
      () => parse([event(), event(id: 'conflicting-event')]),
      throwsFormatException,
    );
    expect(() => parse([event(), event(seq: 48)]), throwsFormatException);
    expect(
      () => parse([event(), event(id: 'b', seq: 48), event(id: 'c', seq: 47)]),
      throwsFormatException,
    );
  });

  test('v2 read acknowledgement must identify the opened event', () async {
    final repo = SupabaseBookingAlertsTransport(
      baseUrl: 'https://example.test',
      anonKey: 'anon',
      accessToken: () async => 'session',
      httpClient: MockClient(
        (_) async => http.Response(
          '{"ok":true,"event_id":"another-event","read_at":"2026-12-08T08:00:00Z"}',
          200,
        ),
      ),
    );
    await expectLater(repo.markRead('event-1', 10), throwsFormatException);
  });

  test(
    '401 refreshes once; installation identity always comes from session',
    () async {
      var count = 0;
      final repo = SupabaseBookingAlertsTransport(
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
