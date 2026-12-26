import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/data/cloud/membership_transport.dart';
import 'package:dental_clinic_flutter/data/cloud/supabase_transport.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/db_sync.dart';
import 'package:dental_clinic_flutter/data/sync/engine.dart';
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

http.Response _json(Object? body, [int status = 200]) =>
    http.Response(jsonEncode(body), status);

Map<String, Object?> _page({bool more = false, Map? next}) => {
  'rows': <Object?>[],
  'has_more': more,
  'next': next,
};

void main() {
  group('patient history failures retain the ability to retry', () {
    late Directory dir;
    late LocalDb db;
    late MockClient client;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('history-failure-');
      db = LocalDb.open('${dir.path}/local.db');
      db.setOwnerUid('synthetic');
      syncFlags.historyOnOpen = true;
    });

    tearDown(() {
      syncFlags.resetForTest();
      client.close();
      db.close();
      dir.deleteSync(recursive: true);
    });

    SyncEngine engineFor(Future<http.Response> Function(http.Request) respond) {
      client = MockClient(respond);
      final transport = SupabaseTransport(
        baseUrl: 'https://synthetic.example',
        anonKey: 'synthetic',
        accessToken: () async => 'synthetic',
        httpClient: client,
      );
      return SyncEngine(
        SyncContext(
          db: db,
          repos: Repositories(db),
          transport: transport,
          isOnline: () => true,
        ),
      );
    }

    test('complete v2 history over the legacy cap stays fresh and merges in pages', () async {
      var requests = 0;
      final engine = engineFor((request) async {
        final start = ++requests * 1000 - 1000;
        final count = requests == 3 ? 1 : 1000;
        final end = start + count;
        if (requests == 3) {
          expect(db.getById('records', 'v1'), isNotNull);
          expect(getMetaValue(db, 'cold_hist.p1'), isNull);
        }
        return _json({
          'rows': [
            for (var i = start + 1; i <= end; i++)
              {
                'entity': 'records',
                'id': 'v$i',
                'payload': {'name': 'test', 'patient_id': 'p1'},
                'txid': i,
                'server_seq': i,
                '_hlc': '0000000000001-00001-test',
              },
          ],
          'has_more': requests < 3,
          'next': {'txid': end, 'entity': 'records', 'id': 'v$end'},
        });
      });
      final first = await engine.fetchPatientHistoryOutcome(key: 'p1');
      expect(first.ok, isTrue);
      expect(first.capped, isFalse);
      expect(db.getById('records','v2001'), isNotNull);
      await engine.fetchPatientHistoryOutcome(key: 'p1');
      expect(requests, 3);
    });

    test('simultaneous history opens share one retry sequence', () async {
      var calls = 0;
      final engine = engineFor((request) async {
        calls++;
        return calls == 1 ? _json({},503) : _json(_page());
      });
      final result = await Future.wait([
        engine.fetchPatientHistoryOutcome(key: 'p1'),
        engine.fetchPatientHistoryOutcome(key: 'p1'),
      ]);
      expect(calls, 2);
      expect(result.every((item)=>item.ok), isTrue);
      expect(engine.isColdHistoryLoading('p1'), isFalse);
    });

    for (final laterPage in [false, true]) {
      test(
        '${laterPage ? 'later-page' : 'first-page'} HTTP failure is not cached',
        () async {
          var recover = false;
          var requests = 0;
          final engine = engineFor((request) async {
            requests++;
            final body = jsonDecode(request.body) as Map;
            if (recover) return _json(_page());
            if (laterPage && body['p_after_txid'] == null) {
              return _json({
                'rows': [
                  {
                    'entity': 'records',
                    'id': 'partial',
                    'payload': {'patient_id': 'p1'},
                    'txid': 1,
                  },
                ],
                'has_more': true,
                'next': {'txid': 1, 'entity': 'records', 'id': 'partial'},
              });
            }
            return _json({'message': 'statement timeout'}, 500);
          });
          final failed = await engine.fetchPatientHistoryOutcome(key: 'p1');
          expect(failed.ok, isFalse);
          expect(failed.merged, 0);
          expect(getMetaValue(db, 'cold_hist.p1'), isNull);

          recover = true;
          final recovered = await engine.fetchPatientHistoryOutcome(key: 'p1');
          expect(recovered.ok, isTrue);
          expect(recovered.capped, isFalse);
          expect(getMetaValue(db, 'cold_hist.p1'), isNotNull);
          expect(requests, laterPage ? 3 : 2);
          await engine.fetchPatientHistoryOutcome(key: 'p1');
          expect(
            requests,
            laterPage ? 3 : 2,
            reason: 'only the successful empty response can be cached',
          );
        },
      );
    }

    test(
      'revoked membership does not mark an empty history complete',
      () async {
        final engine = engineFor(
          (_) async => _json({'error': 'membership_revoked', ..._page()}),
        );
        final result = await engine.fetchPatientHistoryOutcome(key: 'p1');
        expect(result.ok, isFalse);
        expect(getMetaValue(db, 'cold_hist.p1'), isNull);
      },
    );
  });

  group('history transport has explicit failure semantics', () {
    final clients = <MockClient>[];
    tearDown(() {
      for (final client in clients) {
        client.close();
      }
      clients.clear();
    });

    SupabaseTransport transportFor(Object? reply, {bool useV2 = true}) {
      final client = MockClient((_) async => _json(reply));
      clients.add(client);
      return SupabaseTransport(
        baseUrl: 'https://synthetic.example',
        anonKey: 'synthetic',
        accessToken: () async => 'synthetic',
        httpClient: client,
        useV2: useV2,
      );
    }

    test('membership revocation remains distinguishable', () async {
      for (final useV2 in [false, true]) {
        await expectLater(
          transportFor({
            'error': 'membership_revoked',
          }, useV2: useV2).fetchPatientHistory(key: 'p1'),
          throwsA(isA<MembershipRevokedException>()),
        );
      }
    });

    for (final reply in [
      null,
      <Object?>[],
      <String, Object?>{},
      {'rows': <Object?>[]},
      {'rows': <Object?>[], 'has_more': 'false'},
      {
        'rows': <Object?>[null],
        'has_more': false,
      },
      {'rows': <Object?>[], 'has_more': true, 'next': null},
      {
        'rows': <Object?>[],
        'has_more': true,
        'next': {'txid': null, 'entity': 'records', 'id': 'x'},
      },
    ]) {
      test('malformed page cannot become an empty success: $reply', () async {
        await expectLater(
          transportFor(reply).fetchPatientHistory(key: 'p1'),
          throwsA(isA<TransportException>()),
        );
      });
    }

    test('a repeated cursor fails immediately rather than looping', () async {
      var requests = 0;
      final client = MockClient((_) async {
        requests++;
        return _json(
          _page(more: true, next: {'txid': 1, 'entity': 'records', 'id': 'x'}),
        );
      });
      clients.add(client);
      final transport = SupabaseTransport(
        baseUrl: 'https://synthetic.example',
        anonKey: 'synthetic',
        accessToken: () async => 'synthetic',
        httpClient: client,
      );
      await expectLater(
        transport.fetchPatientHistory(key: 'p1'),
        throwsA(isA<TransportException>()),
      );
      expect(requests, 2);
    });

    test('page cap throws rather than accepting a partial history', () async {
      var requests = 0;
      final client = MockClient(
        (_) async => _json(
          _page(
            more: true,
            next: {'txid': ++requests, 'entity': 'records', 'id': 'x'},
          ),
        ),
      );
      clients.add(client);
      final transport = SupabaseTransport(
        baseUrl: 'https://synthetic.example',
        anonKey: 'synthetic',
        accessToken: () async => 'synthetic',
        httpClient: client,
      );
      await expectLater(
        transport.fetchPatientHistory(key: 'p1'),
        throwsA(isA<TransportException>()),
      );
      expect(requests, 200);
    });
  });
}
