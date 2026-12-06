import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/data/cloud/debts_cloud_fake.dart';
import 'package:dental_clinic_flutter/data/cloud/debts_cloud_transport.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart'
    show PatientSearchCancellation;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Map<String, Object?> _row({String id = 'debt-1', String pid = 'P2'}) => {
  'id': id,
  'patient_name': 'أحمد علي',
  'patient_id': pid,
  'file_code': 'ملف-٢١',
  'clinic_id': 'عيادة أ',
  'date': '2026-12-06',
  'total_amount': '١٬٢٠٠٫٥',
  'paid_amount': '۲۰۰٫۵',
  'remaining': 1000,
  'status': 'partial',
  'type': 'regular',
};

http.Response _json(Object? value, [int status = 200]) =>
    http.Response.bytes(utf8.encode(jsonEncode(value)), status);

SupabaseDebtsCloudSearch _transport(
  http.Client client, {
  Future<String?> Function()? token,
  Future<String?> Function()? refresh,
  Duration timeout = const Duration(seconds: 30),
}) => SupabaseDebtsCloudSearch(
  baseUrl: 'https://debts.invalid',
  anonKey: 'test-key',
  accessToken: token ?? () async => 'token',
  onUnauthorized: refresh,
  httpClient: client,
  timeout: timeout,
);

FakeServerDebt _debt(String id, String pid) => FakeServerDebt(
  id: id,
  payload: {
    'name': 'أحمد علي',
    'patient_id': pid,
    'date': '2026-12-06',
    'totalAmount': 100,
  },
);

String _function(String sql) {
  // Historical SQL is CRLF in Windows checkouts; compare SQL text, not EOLs.
  sql = sql.replaceAll('\r\n', '\n');
  final start = sql.indexOf('create or replace function public.search_debts(');
  expect(start, greaterThanOrEqualTo(0));
  final end = sql.indexOf('to authenticated;', start);
  expect(end, greaterThan(start));
  return sql.substring(start, end + 'to authenticated;'.length);
}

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

// In-memory HTTP seam: proves request signal delivery, not sockets or SQL abort.
class _HoldingClient extends http.BaseClient {
  _HoldingClient({this.honorAbort = true});
  final bool honorAbort;
  final sent = <_PendingRequest>[];
  final queue = StreamController<_PendingRequest>();
  late final iterator = StreamIterator(queue.stream);
  bool closed = false;

  Future<_PendingRequest> next() async {
    expect(await iterator.moveNext(), isTrue);
    return iterator.current;
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    request.finalize();
    final pending = _PendingRequest(request);
    sent.add(pending);
    queue.add(pending);
    final trigger = request is http.Abortable ? request.abortTrigger : null;
    if (!honorAbort || trigger == null) return pending.response.future;
    return Future.any([
      pending.response.future,
      trigger.then<http.StreamedResponse>((_) {
        pending.aborted.complete();
        throw http.RequestAbortedException(request.url);
      }),
    ]);
  }

  @override
  void close() => closed = true;
}

class _LegacyOverrideFake extends FakeDebtsCloudSearch {
  final result = Completer<List<DebtCloudRow>>();
  int legacyCalls = 0;
  DebtsCloudQuery? legacyQuery;

  @override
  Future<List<DebtCloudRow>> searchDebts(DebtsCloudQuery query) {
    legacyCalls++;
    legacyQuery = query;
    return result.future;
  }
}

class _DelegatingLegacyFake extends FakeDebtsCloudSearch {
  _DelegatingLegacyFake() : super(debts: [_debt('base-row', 'P2')]);
  int legacyCalls = 0;

  @override
  Future<List<DebtCloudRow>> searchDebts(DebtsCloudQuery query) {
    legacyCalls++;
    return super.searchDebts(query);
  }
}

Future<List<DebtCloudRow>> _cancelSearch(
  Object transport,
  PatientSearchCancellation cancellation,
) => (transport as CancellableDebtsCloudSearchTransport).searchDebtsCancellable(
  const DebtsCloudQuery(q: 'أحمد', limit: 21),
  cancellation,
);

void main() {
  group('actual debt HTTP boundary decodes atomically', () {
    final malformed = <String, Object?>{
      'map payload': <String, Object?>{},
      'null payload': null,
      'null row': [null],
      'scalar row': ['not a row'],
      'mixed page': [_row(), false],
      'malformed sentinel': [
        for (var i = 0; i < 20; i++) _row(id: 'd$i'),
        null,
      ],
      'missing debt id': [_row()..remove('id')],
      'blank debt id': [_row()..['id'] = ' \t '],
      'numeric debt id': [_row()..['id'] = 7],
      'nontext patient id': [_row()..['patient_id'] = 7],
      'nontext patient name': [_row()..['patient_name'] = <Object?>[]],
      'nontext file code': [_row()..['file_code'] = <String, Object?>{}],
      'nontext date': [_row()..['date'] = 123],
      'nontext status': [_row()..['status'] = true],
    };
    for (final entry in malformed.entries) {
      test('${entry.key} throws rather than empty/partial success', () async {
        final t = _transport(MockClient((_) async => _json(entry.value)));
        await expectLater(
          t.searchDebts(const DebtsCloudQuery(limit: 21)),
          throwsA(isA<FormatException>()),
        );
      });
    }

    test('[] is legitimate empty success', () async {
      final t = _transport(MockClient((_) async => _json([])));
      expect(await t.searchDebts(const DebtsCloudQuery()), isEmpty);
    });

    test(
      'legacy blank/missing patient IDs survive with numeric semantics',
      () async {
        final t = _transport(
          MockClient(
            (_) async => _json([
              _row(pid: '')..['extra_column'] = true,
              _row(id: 'debt-2')..remove('patient_id'),
            ]),
          ),
        );
        final rows = await t.searchDebts(const DebtsCloudQuery());
        expect(rows.map((r) => r.id), ['debt-1', 'debt-2']);
        expect(rows.map((r) => r.patientId), ['', '']);
        expect(rows.first.total, 1200.5);
        expect(rows.first.paid, 200.5);
        expect(rows.first.remaining, 1000);
        expect(rows.first.patientName, 'أحمد علي');
        expect(rows.first.fileCode, 'ملف-٢١');
      },
    );

    test('broken JSON and malformed UTF8 are not empty success', () async {
      for (final bytes in [
        utf8.encode('['),
        <int>[0xff, 0xfe],
      ]) {
        final t = _transport(
          MockClient((_) async => http.Response.bytes(bytes, 200)),
        );
        await expectLater(
          t.searchDebts(const DebtsCloudQuery()),
          throwsA(isA<FormatException>()),
        );
      }
    });
  });

  test(
    'POST preserves all eight params, UTF8, date/id cursor and headers',
    () async {
      final requests = <http.Request>[];
      final t = _transport(
        MockClient((request) async {
          requests.add(request);
          return _json([_row()]);
        }),
      );
      final rows = await t.searchDebts(
        const DebtsCloudQuery(
          q: '  أحمد  ',
          from: '2026-12-01',
          to: '2026-12-06',
          status: 'open',
          clinic: 'عيادة أ',
          afterDate: '',
          afterId: 'دين-٢٠',
          limit: 21,
        ),
      );
      expect(rows.single.clinic, 'عيادة أ');
      final request = requests.single;
      expect(request.method, 'POST');
      expect(
        request.url.toString(),
        'https://debts.invalid/rest/v1/rpc/search_debts',
      );
      expect(request.headers['apikey'], 'test-key');
      expect(request.headers['Authorization'], 'Bearer token');
      expect(jsonDecode(utf8.decode(request.bodyBytes)), {
        'p_q': 'أحمد',
        'p_from': '2026-12-01',
        'p_to': '2026-12-06',
        'p_status': 'open',
        'p_clinic': 'عيادة أ',
        'p_after_date': '',
        'p_after_id': 'دين-٢٠',
        'p_limit': 21,
      });
      await t.searchDebts(const DebtsCloudQuery());
      final firstPage = jsonDecode(utf8.decode(requests.last.bodyBytes)) as Map;
      expect(firstPage['p_after_date'], isNull);
      expect(firstPage['p_after_id'], isNull);
    },
  );

  group('fake file-code projection follows exact patient identity', () {
    test('missing P2 must not borrow same-name P1 code', () async {
      final fake = FakeDebtsCloudSearch(
        debts: [_debt('d2', 'P2'), _debt('legacy', '')],
        patients: [
          {'id': 'P1', 'name': 'أحمد علي', 'file_code': 'F1'},
        ],
      );
      final rows = await fake.searchDebts(const DebtsCloudQuery(q: 'أحمد'));
      expect(rows.map((r) => r.id), ['d2', 'legacy']);
      expect(rows.map((r) => r.patientId), ['P2', '']);
      expect(rows.map((r) => r.fileCode), [null, null]);
    });

    test(
      'exact P2 wins regardless of same names or patient insertion order',
      () async {
        for (final reverse in [false, true]) {
          final patients = [
            {'id': 'P1', 'name': 'أحمد علي', 'file_code': 'F1'},
            {'id': 'P2', 'name': 'renamed registry entry', 'file_code': 'F2'},
          ];
          final fake = FakeDebtsCloudSearch(
            debts: [_debt('d2', 'P2')],
            patients: reverse ? patients.reversed.toList() : patients,
          );
          expect(
            (await fake.searchDebts(const DebtsCloudQuery())).single.fileCode,
            'F2',
          );
        }
      },
    );

    test('duplicate code holders retain distinct IDs and debts', () async {
      final fake = FakeDebtsCloudSearch(
        debts: [_debt('d1', 'P1'), _debt('d2', 'P2')],
        patients: [
          {'id': 'P1', 'name': 'أحمد علي', 'file_code': 'SAME'},
          {'id': 'P2', 'name': 'أحمد علي', 'file_code': 'SAME'},
        ],
      );
      final rows = await fake.searchDebts(const DebtsCloudQuery());
      expect(rows.map((r) => r.id), ['d1', 'd2']);
      expect(rows.map((r) => r.patientId), ['P1', 'P2']);
      expect(rows.map((r) => r.fileCode), ['SAME', 'SAME']);
    });

    test(
      'deleted exact patient cannot supply a code or trigger name fallback',
      () async {
        final fake = FakeDebtsCloudSearch(
          debts: [_debt('d2', 'P2')],
          patients: [
            {
              'id': 'P2',
              'name': 'أحمد علي',
              'file_code': 'OLD',
              '_deleted': true,
            },
            {'id': 'P1', 'name': 'أحمد علي', 'file_code': 'F1'},
          ],
        );
        expect(
          (await fake.searchDebts(const DebtsCloudQuery())).single.fileCode,
          isNull,
        );
      },
    );
  });

  group('request-scoped cancellation', () {
    for (final cancellable in [false, true]) {
      for (final stalledBody in [false, true]) {
        testWidgets(
          '${cancellable ? 'cancellable' : 'legacy'} timeout aborts only its '
          'stalled ${stalledBody ? 'body' : 'headers'} request',
          (tester) async {
            final client = _HoldingClient();
            final t = _transport(
              client,
              timeout: const Duration(milliseconds: 100),
            );
            final cancellation = PatientSearchCancellation();
            final first = cancellable
                ? _cancelSearch(t, cancellation)
                : t.searchDebts(const DebtsCloudQuery());
            final failure = expectLater(
              first,
              throwsA(isA<TimeoutException>()),
            );
            await tester.pump();
            expect(client.sent, hasLength(1));
            final firstRequest = client.sent.single;
            final body = stalledBody ? StreamController<List<int>>() : null;
            if (body != null) {
              firstRequest.response.complete(
                http.StreamedResponse(body.stream, 200),
              );
              await tester.pump();
            }

            await tester.pump(const Duration(milliseconds: 50));
            final otherCancellation = PatientSearchCancellation();
            final second = _cancelSearch(t, otherCancellation);
            await tester.pump();
            expect(client.sent, hasLength(2));
            final secondRequest = client.sent.last;
            await tester.pump(const Duration(milliseconds: 50));
            await failure;
            final timedOutRequestAborted = firstRequest.aborted.isCompleted;

            // The later request is still inside its own deadline and usable.
            secondRequest.reply([_row(id: 'survives-timeout')]);
            await tester.pump();
            expect((await second).single.id, 'survives-timeout');
            expect(secondRequest.aborted.isCompleted, isFalse);
            expect(cancellation.isCancelled, isFalse);
            expect(otherCancellation.isCancelled, isFalse);
            expect(client.closed, isFalse);

            // Release the in-memory stalled work regardless of abort support.
            if (body != null) {
              body.add(utf8.encode('[]'));
              final closed = body.close();
              await tester.pump();
              await closed;
            } else {
              firstRequest.reply([]);
              await tester.pump();
            }
            expect(
              timedOutRequestAborted,
              isTrue,
              reason: 'Timeout must signal only its request-owned abort',
            );
          },
        );
      }
    }

    test(
      'one abort leaves concurrent and subsequent debt requests usable',
      () async {
        final client = _HoldingClient();
        final t = _transport(client);
        final a = PatientSearchCancellation();
        final b = PatientSearchCancellation();
        final first = _cancelSearch(t, a);
        final firstFailure = expectLater(
          first,
          throwsA(isA<http.RequestAbortedException>()),
        );
        final firstRequest = await client.next();
        final second = _cancelSearch(t, b);
        final secondRequest = await client.next();
        expect(firstRequest.request, isA<http.AbortableRequest>());
        expect(secondRequest.request, isA<http.AbortableRequest>());
        a.cancel();
        await firstRequest.aborted.future;
        await firstFailure;
        expect(secondRequest.aborted.isCompleted, isFalse);
        secondRequest.reply([_row(id: 'second')]);
        expect((await second).single.id, 'second');
        final third = t.searchDebts(const DebtsCloudQuery());
        (await client.next()).reply([_row(id: 'third')]);
        expect((await third).single.id, 'third');
        expect(client.closed, isFalse);
        expect(client.sent, hasLength(3));
      },
    );

    test(
      'cancel before obsolete 401 prevents refresh even if abort unsupported',
      () async {
        final client = _HoldingClient(honorAbort: false);
        var refreshes = 0;
        final t = _transport(
          client,
          refresh: () async {
            refreshes++;
            return 'fresh';
          },
        );
        final cancellation = PatientSearchCancellation();
        final result = _cancelSearch(t, cancellation);
        final failure = expectLater(
          result,
          throwsA(isA<http.RequestAbortedException>()),
        );
        final request = await client.next();
        cancellation.cancel();
        request.reply({'message': 'expired'}, 401);
        await failure;
        expect(refreshes, 0);
        expect(client.sent, hasLength(1));
        expect(client.closed, isFalse);
      },
    );

    test('cancel while refresh waits prevents obsolete retry', () async {
      final client = _HoldingClient();
      final fresh = Completer<String?>();
      final refreshing = Completer<void>();
      var refreshes = 0;
      final t = _transport(
        client,
        refresh: () {
          refreshes++;
          refreshing.complete();
          return fresh.future;
        },
      );
      final cancellation = PatientSearchCancellation();
      final result = _cancelSearch(t, cancellation);
      final failure = expectLater(
        result,
        throwsA(isA<http.RequestAbortedException>()),
      );
      (await client.next()).reply({'message': 'expired'}, 401);
      await refreshing.future;
      cancellation.cancel();
      fresh.complete('fresh');
      await failure;
      expect(refreshes, 1);
      expect(client.sent, hasLength(1));
      expect(client.closed, isFalse);
    });

    test('cancel while access-token waits sends nothing', () async {
      final client = _HoldingClient();
      final token = Completer<String?>();
      final t = _transport(client, token: () => token.future);
      final cancellation = PatientSearchCancellation();
      final result = _cancelSearch(t, cancellation);
      final failure = expectLater(
        result,
        throwsA(isA<http.RequestAbortedException>()),
      );
      cancellation.cancel();
      token.complete('obsolete-token');
      await failure;
      expect(client.sent, isEmpty);
    });

    test(
      'pre-cancelled request never invokes token or refresh callbacks',
      () async {
        final client = _HoldingClient();
        var tokens = 0;
        var refreshes = 0;
        final t = _transport(
          client,
          token: () async {
            tokens++;
            return 'token';
          },
          refresh: () async {
            refreshes++;
            return 'fresh';
          },
        );
        final cancellation = PatientSearchCancellation()..cancel();
        await expectLater(
          _cancelSearch(t, cancellation),
          throwsA(isA<http.RequestAbortedException>()),
        );
        expect(tokens, 0);
        expect(refreshes, 0);
        expect(client.sent, isEmpty);
      },
    );

    test(
      'fake gate supports cancellation without affecting a second request',
      () async {
        final fake = FakeDebtsCloudSearch(debts: [_debt('d', 'P2')]);
        final gate = Completer<void>();
        fake.gate = gate;
        final cancellation = PatientSearchCancellation();
        final result = _cancelSearch(fake, cancellation);
        final failure = expectLater(result, throwsA(anything));
        final second = fake.searchDebts(const DebtsCloudQuery());
        cancellation.cancel();
        await failure;
        gate.complete();
        expect((await second).single.id, 'd');
      },
    );

    test(
      'inherited fake capability preserves a legacy-only override',
      () async {
        final fake = _LegacyOverrideFake();
        const query = DebtsCloudQuery(q: 'override', afterId: 'cursor');
        final result = fake.searchDebtsCancellable(
          query,
          PatientSearchCancellation(),
        );
        fake.result.complete([DebtCloudRow.fromJson(_row(id: 'override-row'))]);
        expect((await result).map((r) => r.id), ['override-row']);
        expect(fake.legacyCalls, 1);
        expect(identical(fake.legacyQuery, query), isTrue);
        expect(
          fake.calls,
          0,
          reason: 'Do not bypass the virtual legacy override',
        );
      },
    );

    test('legacy-only override still races cancellation while gated', () async {
      final fake = _LegacyOverrideFake();
      final cancellation = PatientSearchCancellation();
      final result = _cancelSearch(fake, cancellation);
      final failure = expectLater(result, throwsA(isA<StateError>()));
      cancellation.cancel();
      await failure;
      expect(fake.legacyCalls, 1);
      expect(fake.result.isCompleted, isFalse);
      fake.result.complete([DebtCloudRow.fromJson(_row(id: 'too-late'))]);
      expect(
        (await fake.searchDebts(const DebtsCloudQuery())).single.id,
        'too-late',
      );
      expect(fake.legacyCalls, 2);
    });

    test(
      'legacy override calling super does not recurse or get bypassed',
      () async {
        final fake = _DelegatingLegacyFake();
        final rows = await _cancelSearch(fake, PatientSearchCancellation());
        expect(rows.map((r) => r.id), ['base-row']);
        expect(fake.legacyCalls, 1);
        expect(fake.calls, 1);
      },
    );
  });

  test(
    'legacy API retries 401 once with identical params and fresh token',
    () async {
      final requests = <http.Request>[];
      var refreshes = 0;
      final t = _transport(
        MockClient((request) async {
          requests.add(request);
          return requests.length == 1 ? _json({}, 401) : _json([_row()]);
        }),
        refresh: () async {
          refreshes++;
          return 'fresh';
        },
      );
      expect(
        (await t.searchDebts(const DebtsCloudQuery(q: 'أحمد'))).single.id,
        'debt-1',
      );
      expect(refreshes, 1);
      expect(requests, hasLength(2));
      expect(requests.first.bodyBytes, requests.last.bodyBytes);
      expect(requests.last.headers['Authorization'], 'Bearer fresh');
    },
  );

  test(
    'new SQL changes only projection; rollback exactly restores latest 0124',
    () {
      final previous = _function(
        File(
          'supabase/migrations/0124_isolation_other_functions.sql',
        ).readAsStringSync(),
      );
      final forward = _function(
        File(
          'supabase/migrations/0136_debt_file_code_exact_identity.sql',
        ).readAsStringSync(),
      );
      final rollback = _function(
        File(
          'supabase/rollback/0136_debt_file_code_exact_identity.sql',
        ).readAsStringSync(),
      );
      const oldProjection = '''and (p.id = s.pid
           or btrim(coalesce(p.payload->>'name', '')) = btrim(s.nm))
    order by (p.id = s.pid) desc, p.id''';
      const exactProjection = "and s.pid <> ''\n      and p.id = s.pid";
      expect(previous, contains(oldProjection));
      expect(forward, previous.replaceFirst(oldProjection, exactProjection));
      expect(rollback, previous);
      final witness = File(
        'supabase/witnesses/witness_0136_debt_file_code_exact_identity.sql',
      ).readAsStringSync();
      expect(witness, contains('NOT EXECUTED'));
      expect(witness, contains("set_config('role', 'authenticated', true)"));
      expect(witness, contains('public.search_debts('));
      expect(witness, contains('rollback;'));
    },
  );
}
