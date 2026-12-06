import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/data/cloud/supabase_transport.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/db_sync.dart';
import 'package:dental_clinic_flutter/data/sync/recent_bootstrap.dart';
import 'package:dental_clinic_flutter/data/sync/tier_lifecycle.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

SupabaseTransport _transport(MockClient client) => SupabaseTransport(
  baseUrl: 'https://synthetic.supabase.co',
  anonKey: 'synthetic-public-key',
  accessToken: () async => 'synthetic-session',
  httpClient: client,
);

http.Response _json(Object data, [int status = 200]) =>
    http.Response(jsonEncode(data), status);

const _row = {
  'entity': 'records',
  'id': 'synthetic-record',
  'payload': {
    'id': 'synthetic-record',
    'name': 'synthetic patient',
    'date': '2026-12-06',
    'amount': 10,
  },
  '_hlc': '1700000000000:1:server',
  '_deleted': false,
  'server_seq': 1,
  'txid': 1,
};

void main() {
  test('a successful empty month is returned as an empty list', () async {
    final client = MockClient((request) async {
      expect(request.url.path, '/rest/v1/rpc/fetch_entity_month');
      expect(jsonDecode(request.body), {
        'p_entity': 'records',
        'p_month': '2026-12',
        'p_limit': 5000,
      });
      return _json([]);
    });
    addTearDown(client.close);
    expect(
      await _transport(client).fetchEntityMonth('records', '2026-12'),
      isEmpty,
    );
  });

  test(
    'a database timeout stays distinguishable from an empty month',
    () async {
      final client = MockClient(
        (_) async => _json({
          'code': '57014',
          'message': 'canceling statement due to statement timeout',
        }, 500),
      );
      addTearDown(client.close);
      await expectLater(
        _transport(client).fetchEntityMonth('records', '2026-12'),
        throwsA(
          isA<TransportException>().having(
            (error) => error.statusCode,
            'statusCode',
            500,
          ),
        ),
      );
    },
  );

  test(
    'a network timeout reaches the caller rather than becoming empty',
    () async {
      final client = MockClient(
        (_) async => throw TimeoutException('synthetic network timeout'),
      );
      addTearDown(client.close);
      await expectLater(
        _transport(client).fetchEntityMonth('records', '2026-12'),
        throwsA(isA<TimeoutException>()),
      );
    },
  );

  test(
    'bootstrap retains successful data and retries after an RPC failure',
    () async {
      final tmp = Directory.systemTemp.createTempSync('month_rpc_failure_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final db = LocalDb.open(p.join(tmp.path, 'replica.db'));
      addTearDown(db.close);
      db.setOwnerUid('synthetic-owner');
      var failNovember = true;
      var requests = 0;
      final client = MockClient((request) async {
        requests++;
        final args = jsonDecode(request.body) as Map;
        if (args['p_entity'] == 'records') {
          if (args['p_month'] == '2026-12') return _json([_row]);
          if (failNovember && args['p_month'] == '2026-11') {
            return _json({'message': 'synthetic statement timeout'}, 500);
          }
        }
        return _json([]);
      });
      addTearDown(client.close);
      final ctx = SyncContext(
        db: db,
        repos: Repositories(db),
        transport: _transport(client),
      );
      final now = DateTime(2026, 12, 6);
      expect(await runRecentBootstrap(ctx, now: now), 1);
      expect(db.query('SELECT id FROM records'), [
        {'id': 'synthetic-record'},
      ]);
      expect(getMetaValue(db, recentBootKey), isNull);
      expect(requests, recentBootstrapPlan(now: now).length);

      failNovember = false;
      requests = 0;
      await runRecentBootstrap(ctx, now: now);
      expect(requests, recentBootstrapPlan(now: now).length);
      expect(getMetaValue(db, recentBootKey), '1');
    },
  );

  test('fetchEvictedMonth still handles transport failures safely', () async {
    final client = MockClient(
      (_) async => _json({'message': 'synthetic statement timeout'}, 500),
    );
    addTearDown(client.close);
    var delivered = 0;
    expect(
      await fetchEvictedMonth(
        transport: _transport(client),
        entity: 'records',
        month: '2026-12',
        onRow: (_) => delivered++,
      ),
      0,
    );
    expect(delivered, 0);
  });
}
