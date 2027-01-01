import 'dart:convert';

import 'package:dental_clinic_flutter/data/cloud/supabase_transport.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/db_sync.dart';
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart';
import 'package:dental_clinic_flutter/data/sync/pull.dart';
import 'package:dental_clinic_flutter/data/sync/recent_bootstrap.dart';
import 'package:dental_clinic_flutter/data/sync/window_bootstrap.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Map<String, Object?> _setting(String key, String value) => {
  'entity': 'settings',
  'id': 'cfg:s:$key',
  'payload': {
    'value': {'v': value},
  },
  '_hlc': '1700000000000:1:server',
  '_deleted': false,
  'txid': 6,
  'server_seq': 8,
};

void main() {
  for (final mode in ['split', 'missing', 'expired', 'legacy', 'dirty']) {
    test(
      'startup logo $mode keeps the cursor behind the full window',
      () async {
        syncFlags.resetForTest();
        syncFlags.fastFirstSync = true;
        syncFlags.tailBoot = true;
        addTearDown(syncFlags.resetForTest);
        final db = LocalDb.open(':memory:');
        addTearDown(db.close);
        db.setOwnerUid('owner');
        final repos = Repositories(db);
        var core = false, imageRequested = false;
        final calls = <String>[];
        final violations = <String>[];
        final transport = SupabaseTransport(
          baseUrl: 'https://synthetic.invalid',
          anonKey: 'test',
          accessToken: () async => 'token',
          httpClient: MockClient((r) async {
            final name = r.url.pathSegments.last;
            calls.add(name);
            final args = jsonDecode(r.body) as Map;
            final logo = _setting('logo', 'synthetic');
            final title = _setting('centerName', 'Test');
            final rows = <Map<String, Object?>>[];
            var deferred = false;
            if (name == 'startup_settings_v11') {
              if (mode == 'legacy') {
                return http.Response(
                  '{"code":"PGRST202","message":"Could not find the function"}',
                  404,
                );
              }
              if (args['p_logo_only'] == true) {
                imageRequested = true;
                if (!core ||
                    args['p_hw'] != 42 ||
                    getMetaValue(db, cursorKey) != null) {
                  violations.add('logo order');
                }
                if (mode == 'expired') return http.Response('{}', 403);
                if (mode != 'missing') rows.add(logo);
              } else {
                deferred = true;
                rows.add(title);
              }
            } else if (name == 'bootstrap_window') {
              if (args['p_phase'] == 1) rows.addAll([title, logo]);
            } else if (name == 'startup_tail_v11' || name == 'pull_tail') {
              if (name == 'startup_tail_v11' &&
                  args['p_logo_hlc'] != logo['_hlc']) {
                violations.add('wrong version');
              }
              return http.Response(jsonEncode([title]), 200);
            } else {
              violations.add(name);
            }
            return http.Response(
              jsonEncode({
                'rows': rows,
                'high_water': 42,
                'next': null,
                'deferred_logo': deferred,
              }),
              200,
            );
          }),
        );
        addTearDown(transport.close);
        final ctx = SyncContext(db: db, repos: repos, transport: transport);
        final work = runWindowBootstrap(
          ctx,
          onProgress: (p) {
            if (p.coreReady && !core) {
              core = true;
              if (mode != 'legacy' && repos.settings.logoDataUrl().isNotEmpty) {
                violations.add('early image');
              }
            }
          },
        );
        if (mode == 'expired') {
          await expectLater(work, throwsA(isA<TransportException>()));
        } else {
          expect(await work, mode == 'missing' ? isNull : equals(2));
        }
        expect(core, isTrue);
        expect(imageRequested, mode != 'legacy');
        expect(violations, isEmpty);
        if (mode == 'missing' || mode == 'expired') {
          expect(getMetaValue(db, cursorKey), isNull);
          expect(getMetaValue(db, windowFloorKey), isNull);
          return;
        }
        expect(getMetaValue(db, cursorKey), '42');
        expect(repos.settings.logoDataUrl(), 'synthetic');
        if (mode == 'dirty') {
          db.execute("UPDATE settings SET _dirty=1 WHERE id='cfg:s:logo'");
        }
        expect(await runTailBootstrap(ctx), 1);
        expect(calls.last, mode == 'dirty' ? 'pull_tail' : 'startup_tail_v11');
        expect(violations, isEmpty);
      },
    );
  }
}
