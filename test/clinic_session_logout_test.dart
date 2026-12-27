import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/data/cloud/gotrue_client.dart';
import 'package:dental_clinic_flutter/data/cloud/session_store.dart';
import 'package:dental_clinic_flutter/data/cloud/supabase_auth_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class _SlowStorage implements AsyncKv {
  final saving = Completer<void>();
  final commit = Completer<void>();
  String? value;
  @override
  Future<String?> read(String key) async => value;
  @override
  Future<void> write(String key, String value) async {
    if (!saving.isCompleted) saving.complete();
    await commit.future;
    this.value = value;
  }

  @override
  Future<void> delete(String key) async {
    value = null;
  }
}

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('clinic_session_'));
  tearDown(() => dir.deleteSync(recursive: true));

  test(
    'secure session deletion runs after earlier writes and before next login',
    () async {
      final kv = _SlowStorage();
      final store = await SecureSessionStore.load(kv: kv, dbDir: dir.path);
      store.write('old');
      await kv.saving.future;
      final removal = store.clearSession();
      expect(store.read(), isNull);
      kv.commit.complete();
      await removal;
      expect(kv.value, isNull);
      store.write('second');
      final next = store.clearSession();
      store.write('third');
      await next;
      await Future<void>.delayed(Duration.zero);
      expect(kv.value, 'third');
      expect(store.read(), 'third');
    },
  );

  for (final relogin in [false, true]) {
    test(
      'late token renewal cannot resurrect a session, relogin=$relogin',
      () async {
        String data(String uid) => jsonEncode({
          'access_token': 'access-$uid',
          'refresh_token': 'refresh-$uid',
          'expires_in': 7200,
          'user': {'id': uid, 'email': '$uid@example.invalid'},
        });
        final store = FileSessionStore(dir.path)..write(data('old'));
        final renewing = Completer<void>();
        final refresh = Completer<void>();
        final remoteSignOut = Completer<void>();
        final requested = Completer<Uri>();
        final httpClient = MockClient((request) async {
          if (request.method == 'HEAD') return http.Response('', 200);
          if (request.url.path.endsWith('/logout')) {
            requested.complete(request.url);
            await remoteSignOut.future;
            return http.Response('', 204);
          }
          if (request.url.queryParameters['grant_type'] == 'refresh_token') {
            renewing.complete();
            await refresh.future;
            return http.Response(data('old'), 200);
          }
          return http.Response(data('next'), 200);
        });
        final auth = SupabaseAuthService(
          dbDir: dir.path,
          store: store,
          client: GotrueClient(
            baseUrl: 'https://example.invalid',
            anonKey: 'test',
            httpClient: httpClient,
          ),
        );
        addTearDown(auth.dispose);
        final late = auth.forceRefresh();
        await renewing.future;
        await auth.logout().timeout(const Duration(seconds: 1));
        expect((await requested.future).queryParameters['scope'], 'local');
        expect(store.read(), isNull);
        expect(auth.restoreSession(), isNull);
        if (relogin) await auth.login('next@example.invalid', 'secret123');
        refresh.complete();
        expect(await late, isNull);
        remoteSignOut.complete();
        expect(auth.currentAccessToken, relogin ? 'access-next' : isNull);
        expect(auth.restoreSession()?.uid, relogin ? 'next' : isNull);
        expect(store.read(), relogin ? contains('access-next') : isNull);
      },
    );
  }
}
