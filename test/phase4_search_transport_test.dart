import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/data/cloud/supabase_transport.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:http/testing.dart';

Map<String, Object?> _row({String id = 'patient', int bucket = 0}) => {
  'id': id,
  'name': 'أحمد',
  'file_code': 'F-٢١',
  'clinic_id': 'العيادة',
  'bucket': bucket,
  'sort_key': '0000123:أحمد:opaque',
};

http.Response _json(Object? value, [int status = 200]) =>
    http.Response.bytes(utf8.encode(jsonEncode(value)), status);

SupabaseTransport _transport(
  http.Client client, {
  Future<String?> Function()? token,
  Future<String?> Function()? refresh,
  Duration timeout = const Duration(seconds: 30),
}) => SupabaseTransport(
  baseUrl: 'https://search.invalid',
  anonKey: 'test-key',
  accessToken: token ?? () async => 'token',
  onUnauthorized: refresh,
  httpClient: client,
  timeout: timeout,
);

// Unlike MockClient, this seam observes and honours per-request abort triggers.
// It proves signal delivery/isolation, not socket or PostgreSQL termination.
class _PendingRequest {
  _PendingRequest(this.request);
  final http.BaseRequest request;
  final response = Completer<http.StreamedResponse>();
  final aborted = Completer<void>();

  void reply(Object? value, [int status = 200]) {
    response.complete(
      http.StreamedResponse(
        Stream.value(utf8.encode(jsonEncode(value))),
        status,
      ),
    );
  }
}

class _AbortAwareClient extends http.BaseClient {
  final sent = <_PendingRequest>[];
  final _queued = <_PendingRequest>[];
  Completer<_PendingRequest>? _waiting;
  bool closed = false;

  Future<_PendingRequest> next() {
    if (_queued.isNotEmpty) return Future.value(_queued.removeAt(0));
    expect(_waiting, isNull);
    final waiting = _waiting = Completer<_PendingRequest>();
    return waiting.future;
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    request.finalize();
    final pending = _PendingRequest(request);
    sent.add(pending);
    final waiting = _waiting;
    if (waiting == null) {
      _queued.add(pending);
    } else {
      _waiting = null;
      waiting.complete(pending);
    }
    final trigger = request is http.Abortable ? request.abortTrigger : null;
    if (trigger == null) return pending.response.future;
    return Future.any([
      pending.response.future,
      trigger.then<http.StreamedResponse>((_) {
        pending.aborted.complete();
        throw http.RequestAbortedException(request.url);
      }),
    ]);
  }

  @override
  void close() {
    closed = true;
  }
}

// The widget binding installs a synthetic HTTP 400 client suite-wide. Inherit
// Dart's native factory explicitly for this localhost-only integration witness.
class _NativeHttpOverrides extends HttpOverrides {}

// Records the real IO client's outcome without implementing any abort behavior.
class _ObservedIOClient extends http.BaseClient {
  final _inner = IOClient(_NativeHttpOverrides().createHttpClient(null));
  final sendFailed = Completer<Object>();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    try {
      return await _inner.send(request);
    } catch (error) {
      if (!sendFailed.isCompleted) sendFailed.complete(error);
      rethrow;
    }
  }

  @override
  void close() => _inner.close();
}

// Deliberately overrides only the legacy API, like existing custom fixtures.
class _LegacySearchFake extends FakeSyncServer {
  final calls = <({String query, PatientSearchCursor? after, int limit})>[];
  Completer<PatientSearchResult>? gate;
  void Function()? onSearch;

  @override
  Future<PatientSearchResult> searchPatientsV2({
    required String query,
    PatientSearchCursor? after,
    int limit = 21,
  }) {
    calls.add((query: query, after: after, limit: limit));
    onSearch?.call();
    return gate?.future ??
        Future.value(
          const PatientSearchResult.ok([
            PatientSearchRow(
              id: 'override-A',
              name: 'Same',
              bucket: 0,
              sortKey: 'same',
            ),
            PatientSearchRow(
              id: 'override-B',
              name: 'Same',
              bucket: 0,
              sortKey: 'same',
            ),
          ]),
        );
  }
}

void main() {
  test('thin directory passes bounded scope/cursor and returns only thin rows',
      () async {
    final transport = _transport(MockClient((request) async {
      expect(request.url.path, '/rest/v1/rpc/list_thin_patients_v1');
      expect(jsonDecode(request.body), {
        'p_clinic': 'العيادة',
        'p_allowed_clinics': ['العيادة'],
        'p_after_name': 'أحمد',
        'p_after_id': 'p1',
        'p_limit': 20,
      });
      return _json([_row(id: 'p2')]);
    }));
    final result = await transport.listThinPatients(
      clinic: 'العيادة',
      allowedClinics: {'العيادة'},
      after: const PatientSearchCursor(bucket: 0, sortKey: 'أحمد', id: 'p1'),
      limit: 20,
      cancellation: PatientSearchCancellation(),
    );
    expect(result.ok, isTrue);
    expect(result.rows.single.id, 'p2');
    expect(result.rows.single.name, 'أحمد');
  });

  test('scoped ranked search preserves cursor and proven server clinic', () async {
    final transport = _transport(MockClient((request) async {
      expect(request.url.path, '/rest/v1/rpc/search_patients_scoped_v3');
      expect(jsonDecode(request.body), {
        'p_q': 'أحمد',
        'p_after_bucket': 2,
        'p_after_key': 'opaque',
        'p_after_id': 'old',
        'p_limit': 21,
        'p_clinic': 'العيادة',
        'p_allowed_clinics': ['العيادة'],
      });
      return _json([_row(id: 'linked-exact-id', bucket: 2)]);
    }));
    final result = await transport.searchPatientsScopedV3(
      query: 'أحمد',
      clinic: 'العيادة',
      allowedClinics: {'العيادة'},
      after: const PatientSearchCursor(bucket: 2, sortKey: 'opaque', id: 'old'),
      limit: 21,
      cancellation: PatientSearchCancellation(),
    );
    expect(result.ok, isTrue);
    expect(result.rows.single.id, 'linked-exact-id');
    expect(result.rows.single.clinicId, 'العيادة');
  });

  test('exact debt directory requests only bounded thin identity rows', () async {
    final transport = _transport(MockClient((request) async {
      expect(request.url.path, '/rest/v1/rpc/list_patients_exact_debt_v1');
      expect(jsonDecode(request.body), {
        'p_clinic': 'العيادة',
        'p_allowed_clinics': ['العيادة'],
        'p_after_name': 'أحمد',
        'p_after_id': 'p1',
        'p_limit': 20,
      });
      return _json([_row(id: 'p2')]);
    }));
    final result = await transport.listExactDebtPatients(
      clinic: 'العيادة',
      allowedClinics: {'العيادة'},
      after: const PatientSearchCursor(bucket: 0, sortKey: 'أحمد', id: 'p1'),
      limit: 20,
      cancellation: PatientSearchCancellation(),
    );
    expect(result.ok, isTrue);
    expect(result.rows.single.id, 'p2');
  });

  group('atomic search response decoding', () {
    final malformed = <String, Object?>{
      'null payload': null,
      'object payload': <String, Object?>{},
      'null row': [null],
      'scalar row': ['bad'],
      'mixed array': [_row(), false],
      'missing id': [_row()..remove('id')],
      'blank id': [_row()..['id'] = ' \t '],
      'numeric id': [_row()..['id'] = 123],
      'missing bucket': [_row()..remove('bucket')],
      'string bucket': [_row()..['bucket'] = '1'],
      'fractional bucket': [_row()..['bucket'] = 1.5],
      'negative bucket': [_row()..['bucket'] = -1],
      'large bucket': [_row()..['bucket'] = 4],
      'missing key': [_row()..remove('sort_key')],
      'null key': [_row()..['sort_key'] = null],
      'numeric key': [_row()..['sort_key'] = 4],
      'numeric name': [_row()..['name'] = 4],
      'object file code': [_row()..['file_code'] = <String, Object?>{}],
      'list clinic': [_row()..['clinic_id'] = <Object?>[]],
      'malformed sentinel': [
        for (var i = 0; i < 20; i++) _row(id: 'p$i'),
        null,
      ],
      'oversized page': [for (var i = 0; i < 22; i++) _row(id: 'p$i')],
    };
    for (final entry in malformed.entries) {
      test('${entry.key} fails without throwing or partial rows', () async {
        final t = _transport(MockClient((_) async => _json(entry.value)));
        final result = await t.searchPatientsV2(query: 'أحمد');
        expect(result.failure, PatientSearchFailure.unreachable);
        expect(result.rows, isEmpty);
      });
    }

    test('valid empty is success, not a protocol failure', () async {
      final t = _transport(MockClient((_) async => _json([])));
      final result = await t.searchPatientsV2(query: 'أحمد');
      expect(result.ok, isTrue);
      expect(result.rows, isEmpty);
    });

    test(
      'all four buckets, empty key/display fields and additions survive',
      () async {
        final t = _transport(
          MockClient(
            (_) async => _json([
              for (var bucket = 0; bucket <= 3; bucket++)
                _row(id: 'p$bucket', bucket: bucket)
                  ..['name'] = ''
                  ..['sort_key'] = ''
                  ..['file_code'] = null
                  ..remove('clinic_id')
                  ..['additive_field'] = true,
            ]),
          ),
        );
        final result = await t.searchPatientsV2(query: 'أحمد');
        expect(result.ok, isTrue);
        expect(result.rows.map((r) => r.bucket), [0, 1, 2, 3]);
        expect(result.rows.every((r) => r.sortKey.isEmpty), isTrue);
        expect(
          result.rows.every((r) => r.fileCode.isEmpty && r.clinicId.isEmpty),
          isTrue,
        );
      },
    );

    test('broken JSON and malformed UTF8 are failures', () async {
      for (final bytes in [
        utf8.encode('['),
        <int>[0xff, 0xfe],
      ]) {
        final t = _transport(
          MockClient((_) async => http.Response.bytes(bytes, 200)),
        );
        expect((await t.searchPatientsV2(query: 'أحمد')).ok, isFalse);
      }
    });
  });

  test(
    'wire preserves five RPC params, 21 limit, UTF8 and opaque cursor',
    () async {
      final requests = <http.Request>[];
      final t = _transport(
        MockClient((request) async {
          requests.add(request);
          return _json([_row(bucket: 3)]);
        }),
      );
      final first = await t.searchPatientsV2(query: '  أحمد  ');
      expect(first.ok, isTrue);
      final r = first.rows.single;
      expect(
        [r.id, r.name, r.fileCode, r.clinicId, r.sortKey],
        ['patient', 'أحمد', 'F-٢١', 'العيادة', '0000123:أحمد:opaque'],
      );
      await t.searchPatientsV2(
        query: '  أحمد  ',
        after: PatientSearchCursor(
          bucket: r.bucket,
          sortKey: r.sortKey,
          id: r.id,
        ),
      );
      expect(requests, hasLength(2));
      for (final request in requests) {
        expect(request.method, 'POST');
        expect(
          request.url.toString(),
          'https://search.invalid/rest/v1/rpc/search_patients_v2',
        );
        expect(request.headers['apikey'], 'test-key');
        expect(request.headers['Authorization'], 'Bearer token');
      }
      expect(jsonDecode(utf8.decode(requests.first.bodyBytes)), {
        'p_q': '  أحمد  ',
        'p_after_bucket': null,
        'p_after_key': null,
        'p_after_id': null,
        'p_limit': 21,
      });
      expect(jsonDecode(utf8.decode(requests.last.bodyBytes)), {
        'p_q': '  أحمد  ',
        'p_after_bucket': 3,
        'p_after_key': '0000123:أحمد:opaque',
        'p_after_id': 'patient',
        'p_limit': 21,
      });
    },
  );

  test(
    'fake uses UTF8 C ordering for keys and ids across keyset pages',
    () async {
      final fake = FakeSyncServer();
      // UTF8/C: U+E000 precedes U+1F600; UTF16 String.compareTo reverses them.
      fake.rows['patients'] = {
        for (final (id, name) in [
          ('emoji-key', '😀'),
          ('bmp-key', '\uE000'),
          ('😀', 'same'),
          ('\uE000', 'same'),
        ])
          id: SrvRow(
            payload: {'name': name, 'file_code': 'XY'},
            hlc: null,
            deleted: false,
            serverSeq: 1,
            txid: 1,
          ),
      };
      final ids = <String>[];
      PatientSearchCursor? after;
      for (var i = 0; i < 5; i++) {
        final page = await fake.searchPatientsV2(
          query: 'XY',
          after: after,
          limit: 1,
        );
        expect(page.ok, isTrue);
        if (page.rows.isEmpty) break;
        final r = page.rows.single;
        ids.add(r.id);
        after = PatientSearchCursor(
          bucket: r.bucket,
          sortKey: r.sortKey,
          id: r.id,
        );
      }
      expect(ids, ['\uE000', '😀', 'bmp-key', 'emoji-key']);
    },
  );

  test('invalid limit or cursor fails before token or network work', () async {
    var tokenReads = 0;
    var sends = 0;
    final t = _transport(
      MockClient((_) async {
        sends++;
        return _json([]);
      }),
      token: () async {
        tokenReads++;
        return 'token';
      },
    );
    for (final limit in [0, -1, 51, 1000000]) {
      expect((await t.searchPatientsV2(query: 'AB', limit: limit)).ok, isFalse);
    }
    for (final after in [
      const PatientSearchCursor(bucket: -1, sortKey: '', id: 'id'),
      const PatientSearchCursor(bucket: 4, sortKey: '', id: 'id'),
      const PatientSearchCursor(bucket: 0, sortKey: '', id: '  '),
    ]) {
      expect((await t.searchPatientsV2(query: 'AB', after: after)).ok, isFalse);
    }
    expect(tokenReads, 0);
    expect(sends, 0);
  });

  group('request-scoped cancellation', () {
    test(
      'installed IOClient aborts its send to a held localhost server',
      () async {
        HttpServer? server;
        StreamSubscription<HttpRequest>? listener;
        final client = _ObservedIOClient();
        final received = Completer<HttpRequest>();
        const deadline = Duration(seconds: 5);
        try {
          server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          listener = server.listen((request) async {
            // Observe cleanup errors without sending headers/body to the client.
            unawaited(
              request.response.done.then<void>((_) {}, onError: (Object _) {}),
            );
            try {
              await request.drain<void>();
              if (!received.isCompleted) received.complete(request);
            } catch (error, stack) {
              if (!received.isCompleted) received.completeError(error, stack);
            }
          });
          final t = SupabaseTransport(
            baseUrl: 'http://127.0.0.1:${server.port}',
            anonKey: 'local-test-key',
            accessToken: () async => 'local-token',
            httpClient: client,
          );
          final cancellation = PatientSearchCancellation();
          final result = t.searchPatientsV2Cancellable(
            query: 'AA',
            cancellation: cancellation,
          );
          final request = await received.future.timeout(deadline);
          expect(request.uri.path, '/rest/v1/rpc/search_patients_v2');
          cancellation.cancel();
          expect((await result.timeout(deadline)).ok, isFalse);
          // This is the native send outcome, independent of our Future.any guard.
          expect(
            await client.sendFailed.future.timeout(deadline),
            isA<http.RequestAbortedException>(),
          );
        } finally {
          client.close();
          await server?.close(force: true);
          await listener?.cancel();
        }
      },
    );

    test(
      'A aborts while B and unrelated RPC continue on shared client',
      () async {
        final client = _AbortAwareClient();
        final t = _transport(client);
        expect(t, isA<CancellablePatientSearchTransport>());
        final aCancellation = PatientSearchCancellation();
        final bCancellation = PatientSearchCancellation();
        final a = t.searchPatientsV2Cancellable(
          query: 'AA',
          cancellation: aCancellation,
        );
        final aRequest = await client.next();
        final b = t.searchPatientsV2Cancellable(
          query: 'BB',
          cancellation: bCancellation,
        );
        final bRequest = await client.next();
        final unrelated = t.purgeExpired(retainDays: 7);
        final otherRequest = await client.next();
        expect(aRequest.request, isA<http.AbortableRequest>());
        expect(bRequest.request, isA<http.AbortableRequest>());
        expect(otherRequest.request, isNot(isA<http.AbortableRequest>()));

        aCancellation.cancel();
        aCancellation.cancel();
        await aRequest.aborted.future;
        expect((await a).ok, isFalse);
        expect(bRequest.aborted.isCompleted, isFalse);
        expect(otherRequest.aborted.isCompleted, isFalse);
        expect(client.closed, isFalse);
        bRequest.reply([_row(id: 'B')]);
        otherRequest.reply({'purged': 7});
        expect((await b).rows.single.id, 'B');
        expect(await unrelated, 7);
        expect(client.closed, isFalse);
      },
    );

    test('pre-cancelled search does not even acquire a token', () async {
      var tokenReads = 0;
      final client = _AbortAwareClient();
      final t = _transport(
        client,
        token: () async {
          tokenReads++;
          return 'token';
        },
      );
      final cancellation = PatientSearchCancellation()..cancel();
      expect(
        (await t.searchPatientsV2Cancellable(
          query: 'AA',
          cancellation: cancellation,
        )).ok,
        isFalse,
      );
      expect(tokenReads, 0);
      expect(client.sent, isEmpty);
    });

    test(
      'cancellation while token is pending prevents later dispatch',
      () async {
        final client = _AbortAwareClient();
        final token = Completer<String?>();
        final tokenRead = Completer<void>();
        final t = _transport(
          client,
          token: () {
            tokenRead.complete();
            return token.future;
          },
        );
        final cancellation = PatientSearchCancellation();
        final result = t.searchPatientsV2Cancellable(
          query: 'AA',
          cancellation: cancellation,
        );
        await tokenRead.future;
        cancellation.cancel();
        token.complete('late-token');
        expect((await result).ok, isFalse);
        expect(client.sent, isEmpty);
      },
    );

    test('cancelled 401 never starts an obsolete refresh or retry', () async {
      final client = _AbortAwareClient();
      var refreshes = 0;
      final t = _transport(
        client,
        refresh: () async {
          refreshes++;
          return 'fresh';
        },
      );
      final cancellation = PatientSearchCancellation();
      final result = t.searchPatientsV2Cancellable(
        query: 'AA',
        cancellation: cancellation,
      );
      final pending = await client.next();
      pending.reply({'message': 'expired'}, 401);
      cancellation.cancel();
      expect((await result).ok, isFalse);
      expect(refreshes, 0);
      expect(client.sent, hasLength(1));
    });

    test(
      'cancelling during shared refresh does not cancel it or retry A',
      () async {
        final client = _AbortAwareClient();
        final refresh = Completer<String?>();
        final refreshStarted = Completer<void>();
        final t = _transport(
          client,
          refresh: () {
            if (!refreshStarted.isCompleted) refreshStarted.complete();
            return refresh.future;
          },
        );
        final cancellation = PatientSearchCancellation();
        final a = t.searchPatientsV2Cancellable(
          query: 'AA',
          cancellation: cancellation,
        );
        (await client.next()).reply({'message': 'expired'}, 401);
        await refreshStarted.future;
        // A separate non-search RPC uses the same auth refresh Future.
        final unrelated = t.purgeExpired(retainDays: 7);
        (await client.next()).reply({'message': 'expired'}, 401);
        cancellation.cancel();
        refresh.complete('fresh');
        final retry = await client.next();
        expect(retry.request.url.pathSegments.last, 'purge_expired');
        retry.reply({'purged': 9});
        expect((await a).ok, isFalse);
        expect(await unrelated, 9);
        expect(
          client.sent.where(
            (p) => p.request.url.pathSegments.last == 'search_patients_v2',
          ),
          hasLength(1),
        );
        expect(client.closed, isFalse);
      },
    );

    test(
      'ordinary API retains one refresh/retry with identical wire params',
      () async {
        final client = _AbortAwareClient();
        var refreshes = 0;
        final t = _transport(
          client,
          refresh: () async {
            refreshes++;
            return 'fresh';
          },
        );
        final result = t.searchPatientsV2(
          query: 'AA',
          after: const PatientSearchCursor(
            bucket: 3,
            sortKey: '0000345:opaque:مفتاح',
            id: 'exact-id',
          ),
        );
        final first = await client.next();
        first.reply({'message': 'expired'}, 401);
        final retry = await client.next();
        expect(retry.request, isA<http.AbortableRequest>());
        expect(
          (retry.request as http.Request).bodyBytes,
          (first.request as http.Request).bodyBytes,
        );
        expect(retry.request.headers['Authorization'], 'Bearer fresh');
        retry.reply({'message': 'still expired'}, 401);
        expect((await result).ok, isFalse);
        expect(refreshes, 1);
        expect(client.sent, hasLength(2));
      },
    );

    testWidgets('timeout signals scoped abort, including stalled body', (
      tester,
    ) async {
      final client = _AbortAwareClient();
      final t = _transport(client, timeout: const Duration(seconds: 2));
      final result = t.searchPatientsV2(query: 'AA');
      await tester.pump();
      final pending = await client.next();
      final body = StreamController<List<int>>();
      pending.response.complete(http.StreamedResponse(body.stream, 200));
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      expect((await result).ok, isFalse);
      expect(pending.aborted.isCompleted, isTrue);
      expect(client.closed, isFalse);
      await body.close();
    });

    test(
      'fake optional capability honours cancellation before a reply',
      () async {
        final fake = FakeSyncServer();
        expect(fake, isA<CancellablePatientSearchTransport>());
        final cancellation = PatientSearchCancellation()..cancel();
        final result = await fake.searchPatientsV2Cancellable(
          query: 'AA',
          cancellation: cancellation,
        );
        expect(result.ok, isFalse);
        expect(fake.searchCalls, 0);
      },
    );

    test(
      'fake cancellable API preserves a legacy-only subclass override',
      () async {
        final fake = _LegacySearchFake();
        const after = PatientSearchCursor(
          bucket: 0,
          sortKey: 'opaque:key',
          id: 'before',
        );
        final result = await fake.searchPatientsV2Cancellable(
          query: 'custom query',
          after: after,
          limit: 9,
          cancellation: PatientSearchCancellation(),
        );
        expect(result.ok, isTrue);
        expect(result.rows.map((row) => row.id), ['override-A', 'override-B']);
        expect(fake.calls, [(query: 'custom query', after: after, limit: 9)]);
        expect(
          fake.searchCalls,
          0,
          reason: 'override must not run the base row scan',
        );
      },
    );

    test(
      'fake cancellation settles before a legacy override completes',
      () async {
        final fake = _LegacySearchFake();
        final gate = fake.gate = Completer<PatientSearchResult>();
        final cancellation = PatientSearchCancellation();
        final result = fake.searchPatientsV2Cancellable(
          query: 'custom query',
          cancellation: cancellation,
        );
        expect(fake.calls, hasLength(1));
        cancellation.cancel();
        final cancelled = await result;
        expect(cancelled.ok, isFalse);
        expect(cancelled.rows, isEmpty);
        expect(
          gate.isCompleted,
          isFalse,
          reason: 'do not cancel shared/legacy source work',
        );
        gate.complete(
          const PatientSearchResult.ok([
            PatientSearchRow(
              id: 'obsolete',
              name: 'Old',
              bucket: 0,
              sortKey: 'old',
            ),
          ]),
        );
        await gate.future;
        expect(cancelled.rows, isEmpty);
        fake.gate = null;
        final current = await fake.searchPatientsV2Cancellable(
          query: 'current query',
          cancellation: PatientSearchCancellation(),
        );
        expect(current.rows.map((row) => row.id), ['override-A', 'override-B']);
        expect(fake.calls, hasLength(2));
      },
    );

    test(
      'fake rechecks cancellation when legacy override races a reply',
      () async {
        final fake = _LegacySearchFake();
        final cancellation = PatientSearchCancellation();
        fake.onSearch = cancellation.cancel;
        final result = await fake.searchPatientsV2Cancellable(
          query: 'custom query',
          cancellation: cancellation,
        );
        expect(fake.calls, hasLength(1));
        expect(result.ok, isFalse);
        expect(result.rows, isEmpty);
      },
    );

    test('fake cancellable wrapper contains legacy override errors', () async {
      final fake = _LegacySearchFake();
      fake.onSearch = () => throw StateError('legacy fixture failure');
      final result = await fake.searchPatientsV2Cancellable(
        query: 'custom query',
        cancellation: PatientSearchCancellation(),
      );
      expect(fake.calls, hasLength(1));
      expect(result.failure, PatientSearchFailure.unreachable);
      expect(result.rows, isEmpty);
    });

    test(
      'fake keeps a cancelled legacy Future observed for late errors',
      () async {
        final fake = _LegacySearchFake();
        final gate = fake.gate = Completer<PatientSearchResult>();
        final cancellation = PatientSearchCancellation();
        final result = fake.searchPatientsV2Cancellable(
          query: 'custom query',
          cancellation: cancellation,
        );
        expect(fake.calls, hasLength(1));
        cancellation.cancel();
        expect((await result).ok, isFalse);
        gate.completeError(StateError('late obsolete error'));
        // The test zone reports an uncaught error if the source lost its handler.
        await Future<void>.value();
      },
    );
  });
}
