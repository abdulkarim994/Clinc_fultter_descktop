import 'dart:convert';

import 'package:control_panel/admin_api.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart';
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart'
    show AuthClientOptions, SupabaseClient;

void main() {
  late SupabaseClient client;
  late SupabaseAdminApi api;
  late int reads, refreshes, writes;
  late bool denied, rejectSave, expired;
  setUp(() async {
    reads = refreshes = writes = 0;
    denied = rejectSave = expired = false;
    client = SupabaseClient(
      'https://panel.example.test',
      'test-only',
      authOptions: const AuthClientOptions(autoRefreshToken: false),
      httpClient: MockClient((request) async {
        Response reply(Object body, int code) => Response(
          jsonEncode(body),
          code,
          request: request,
          headers: {'content-type': 'application/json'},
        );

        if (request.url.path.endsWith('/token')) {
          if (request.url.queryParameters['grant_type'] == 'refresh_token') {
            refreshes++;
          }
          return reply({
            'user': {
              'id': 'local-admin',
              'aud': 'authenticated',
              'created_at': '2026-01-01T00:00:00Z',
            },
            'token_type': 'bearer',
            'access_token': 'session-$refreshes',
            'refresh_token': 'refresh-$refreshes',
            'expires_in': 3600,
          }, 200);
        }
        if (request.url.path.endsWith('/admin_panel_settings')) {
          reads++;
          if (expired) {
            return reply({'code': 'PT401', 'message': 'session_expired'}, 401);
          }
          if (denied) {
            return reply({
              'code': '42501',
              'message': 'admin privilege required',
            }, 403);
          }
          if (refreshes == 0) {
            return reply({
              'code': '42501',
              'message': 'permission denied for function admin_panel_settings',
            }, 401);
          }
          return reply({
            'gate': {'grace_write_days': 7},
            'license': {'grace_days': 0},
            'r2': {'configured': true},
          }, 200);
        }
        if (request.url.path.endsWith('/admin_set_config')) {
          writes++;
          if (rejectSave) {
            return reply({
              'code': '42501',
              'message': 'permission denied for function admin_set_config',
            }, 401);
          }
          return reply({}, 200);
        }
        if (request.url.path.endsWith('/logout')) {
          expect(request.url.queryParameters['scope'], 'local');
          return reply({}, 200);
        }
        throw StateError('Unknown path');
      }),
    );
    api = SupabaseAdminApi(client);
    await api.signIn('admin@example.test', 'test-only');
  });
  tearDown(() async => client.dispose());

  test('A rejected settings read refreshes once, keeping zero days', () async {
    final c = await api.getConfig();
    expect(c.graceDays, 0);
    expect(c.r2Configured, isTrue);
    expect([refreshes, reads], [1, 2]);
  });
  test('Missing administrator role is terminal', () async {
    denied = true;
    await expectLater(api.getConfig(), throwsA(isA<AdminApiException>()));
    expect([refreshes, reads], [0, 1]);
  });
  test('Remote revocation clears only this session without retry', () async {
    expired = true;
    await expectLater(api.getConfig(), throwsA(isA<AdminApiException>()));
    expect(api.hasSession, isFalse);
    expect([refreshes, reads], [0, 1]);
  });
  test('Rejected writes are never replayed', () async {
    rejectSave = true;
    await expectLater(
      api.setConfig('license', {'grace_days': 3}),
      throwsA(isA<AdminApiException>()),
    );
    expect([writes, refreshes], [1, 0]);
  });
  test('A different readback value cannot be shown as saved', () async {
    await expectLater(
      api.setConfig('license', {'grace_days': 3}),
      throwsA(isA<AdminApiException>()),
    );
    expect([writes, reads], [1, 2]);
  });
}
