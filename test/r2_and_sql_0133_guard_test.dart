import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show md5;
import 'package:dental_clinic_flutter/app/providers.dart'
    show dbDirProvider, reposProvider;
import 'package:dental_clinic_flutter/data/cloud/r2_client.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/xrays/xray_pipeline.dart';
import 'package:dental_clinic_flutter/features/xrays/xray_store.dart';
import 'package:dental_clinic_flutter/features/xrays/xray_viewer.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;

Uint8List _makeTestImage({int width = 800, int height = 600, bool png = false}) {
  final im = img.Image(width: width, height: height);
  img.fill(im, color: img.ColorRgb8(40, 110, 170));
  return Uint8List.fromList(
    png ? img.encodePng(im) : img.encodeJpg(im, quality: 85),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SQL 0133 / 0133b & Rollbacks 0110..0115 / 0133', () {
    late String sql0133;
    late String sql0133b;
    late String rb0133;

    setUpAll(() {
      sql0133 = File(
        'supabase/migrations/0133_speed_scale_audit_fixes.sql',
      ).readAsStringSync().replaceAll('\r\n', '\n');
      sql0133b = File(
        'supabase/migrations/0133b_speed_scale_partition_indexes.sql',
      ).readAsStringSync().replaceAll('\r\n', '\n');
      rb0133 = File(
        'supabase/rollback/0133_speed_scale_audit_fixes.sql',
      ).readAsStringSync().replaceAll('\r\n', '\n');
    });

    test('parent ON ONLY indexes in 0133 match CONCURRENTLY + ATTACH in 0133b/0133c', () {
      final sql0133c = File(
        'supabase/migrations/0133c_speed_scale_partition_indexes_tx.sql',
      ).readAsStringSync();
      for (final idx in const [
        'idx_sync_rows_user_entity_date_c',
        'idx_sync_rows_records_incomedate_c',
        'idx_sync_rows_pat_file_prefix_c',
      ]) {
        expect(sql0133, contains('create index if not exists $idx'));
        expect(sql0133, contains('on only public.sync_rows'));
        expect(sql0133b, contains(idx));
        expect(sql0133c, contains(idx));
        expect(rb0133, contains('drop index if exists public.$idx'));
      }
      expect(sql0133, isNot(contains('idx_sync_rows_member_pull')));
      expect(sql0133b, isNot(contains('idx_sync_rows_member_pull')));
      expect(rb0133, isNot(contains('idx_sync_rows_member_pull')));
      expect(sql0133, contains('text_pattern_ops'));
      expect(sql0133, contains('collate "C"'));
      expect(sql0133b, contains('create index concurrently if not exists'));
      expect(sql0133b, contains('alter index public.%I attach partition public.%I'));
      expect(sql0133b, contains('reindex index concurrently'));
      expect(sql0133b, contains('idx_sync_rows_pat_name_trgm'));
      expect(sql0133c, contains('alter index public.%I attach partition public.%I'));
    });

    test('all app_private.m_* helpers harden search_path (no Security Advisor warnings)', () {
      for (final fn in const [
        'app_private.m_ws(text)',
        'app_private.m_truthy(jsonb)',
        'app_private.m_js(jsonb)',
        'app_private.m_n0(jsonb)',
        'app_private.m_round(float8)',
        'app_private.m_c(float8)',
        'app_private.m_cash(jsonb)',
        'app_private.m_pct(jsonb, float8)',
        'app_private.m_full(jsonb)',
        'app_private.m_pay_lab(jsonb, float8)',
        'app_private.m_pay_doc(jsonb, float8)',
        'app_private.m_pay_clin(jsonb, float8)',
        'app_private.m_pd_doc(jsonb)',
        'app_private.m_exp_amt(jsonb)',
        'app_private.m_next_month(text)',
      ]) {
        expect(
          sql0133,
          contains(
            'alter function $fn set search_path = public, app_private, pg_temp;',
          ),
        );
      }
    });

    test('compute_money_month is single-pass and preserves contracts & security', () {
      final start = sql0133.indexOf(
        'create or replace function public.compute_money_month',
      );
      expect(start, greaterThan(0));
      final fnBody = sql0133.substring(start);
      final end = fnBody.indexOf(r'$fn$;');
      final bodyOnly = fnBody.substring(0, end);

      // لا استدعاء مكرر لـ money_month_core من داخل compute_money_month
      expect(bodyOnly.contains('money_month_core('), isFalse);
      expect(bodyOnly, contains('collate "C"'));
      expect(bodyOnly, contains("'مراجعة'"));
      expect(bodyOnly, contains("'isAnalysis'"));
      expect(bodyOnly, contains('security definer'));
      expect(
        sql0133,
        contains(
          'revoke all on function public.compute_money_month(text, numeric) from public, anon;',
        ),
      );
      expect(
        sql0133,
        contains(
          'grant execute on function public.compute_money_month(text, numeric) to authenticated;',
        ),
      );
    });

    test('norm_name collapses ASCII spaces & search_patients_v2 preserves signature + similarity DESC', () {
      expect(sql0133, contains("' +', ' ', 'g'"));
      expect(sql0133, contains('create or replace function public.search_patients_v2('));
      expect(sql0133, contains('p_after_bucket integer default null'));
      expect(sql0133, contains('p_after_key text default null'));
      expect(sql0133, contains('p_after_id text default null'));
      expect(sql0133, contains('~>=~ v_cq'));
      expect(sql0133, contains('~<=~ v_hi_c'));
      expect(sql0133, contains('order by similarity('));
      expect(
        sql0133,
        contains(
          'order by similarity(public.norm_name(s.payload ->> \'name\'), v_nq) desc,\n'
          '             public.norm_name(s.payload ->> \'name\') collate "C",\n'
          '             s.id collate "C"',
        ),
      );
      expect(sql0133, contains('order by a.r_bucket, a.r_sort_key collate "C", a.h_id collate "C"'));
    });

    test('pull_changes_v2, bootstrap_window deduplicated UNION & file_code reserve, apply_changes O(N), S4/S5 hardening', () {
      expect(sql0133, contains("interval '180 days'"));
      expect(sql0133, contains("'seq_horizon'"));
      expect(sql0133, contains('v_phase > 13'));
      expect(sql0133, contains('raw_ids as ('));
      expect(sql0133, contains("'thumbnail_data'"));
      expect(sql0133, contains("v_results_arr   jsonb[] := '{}'::jsonb[]"));
      expect(sql0133, contains('returning server_seq, _hlc into v_fin_seq, v_fin_hlc'));
      expect(sql0133, contains('grant execute on function public.apply_changes(jsonb) to service_role'));
      expect(sql0133, contains('alter function public.hlc_clamp_future(text) stable'));
      expect(sql0133, contains('money_month_snapshots_user_id_fkey'));
      final maxFcStart = sql0133.indexOf('into v_maxfc');
      final maxFcEnd = sql0133.indexOf('end if;', maxFcStart);
      expect(sql0133.substring(maxFcStart, maxFcEnd), isNot(contains('_deleted')));
      expect(rb0133, contains('v_phase in (0, 1, 2)'));
      expect(rb0133, isNot(contains('max_file_seq')));
    });

    test('Owner policies #3 & #4: purge_expired ephemeral-only & verify_license 7-day grace fallback', () {
      final purgeStart = sql0133.indexOf('create or replace function public.purge_expired');
      final purgeEnd = sql0133.indexOf(r'$function$;', purgeStart);
      final purgeBody = sql0133.substring(purgeStart, purgeEnd);
      expect(
        purgeBody,
        contains("entity in ('appointments', 'queue', 'queue_patients')"),
      );
      expect(
        sql0133,
        contains("coalesce((v_lic_cfg->>'grace_days')::int, 7)"),
      );
      expect(sql0133, contains("'session_epoch'"));
      expect(sql0133, contains("'hw_seat'"));
      expect(sql0133, contains("'max_devices'"));
    });

    test('rollback files 0110..0115 & 0133 exist with balanced transactions & IF EXISTS', () {
      for (final path in const [
        'supabase/rollback/0110_search_patients_v2.sql',
        'supabase/rollback/0111_restore_contains_search_and_harden.sql',
        'supabase/rollback/0112_search_debts.sql',
        'supabase/rollback/0113_fetch_entity_range.sql',
        'supabase/rollback/0114_scale_indexes.sql',
        'supabase/rollback/0115_fetch_entity_month_range.sql',
        'supabase/rollback/0133_speed_scale_audit_fixes.sql',
      ]) {
        final content = File(path).readAsStringSync();
        expect(content.toLowerCase(), contains('begin;'), reason: path);
        expect(content.toLowerCase(), contains('commit;'), reason: path);
      }
      expect(
        File('supabase/rollback/0110_search_patients_v2.sql').readAsStringSync(),
        contains('drop function if exists public.search_patients_v2'),
      );
      expect(
        File('supabase/rollback/0112_search_debts.sql').readAsStringSync(),
        contains('drop function if exists public.search_debts'),
      );
      expect(
        File('supabase/rollback/0113_fetch_entity_range.sql').readAsStringSync(),
        contains('drop function if exists public.fetch_entity_range'),
      );
      expect(
        File('supabase/rollback/0114_scale_indexes.sql').readAsStringSync(),
        contains('drop index if exists public.idx_sync_rows_user_entity_date'),
      );
    });
  });

  group('Cloudflare Worker (dental-xray-worker.js)', () {
    test('supports ?v=thumb PUT/GET routing, legacy fallback, ETag, and stale auth grace', () {
      final js = File('supabase/worker/dental-xray-worker.js').readAsStringSync();
      expect(js, contains('X-Xray-Variant'));
      expect(js, contains(r'${tenantId}/thumb/${relKey}'));
      expect(js, contains(r'${tenantId}/full/${relKey}'));
      expect(js, contains(r'${tenantId}/${relKey}'));
      expect(js, contains('X-Thumb-Source'));
      expect(js, contains('"fallback"'));
      expect(js, contains('"X-Bytes-Length"'));
      expect(js, contains('ETag'));
      expect(js, contains('AUTH_STALE_GRACE_MS'));
      expect(js, contains('allowStaleReadOnly'));
      expect(js, contains('"X-Auth-Cache": "stale"'));
      expect(js, contains('authCache.delete(fp)'));
    });
  });

  group('R2Client, XrayStore, XrayPipeline & XrayThumbRestorer', () {
    late Directory tmp;
    late LocalDb db;
    late Repositories repos;
    late XrayStore store;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('r2_0133_');
      db = LocalDb.open(':memory:');
      repos = Repositories(db);
      store = XrayStore(repos: repos, baseDir: tmp.path, uid: 'u1');
    });

    tearDown(() {
      store.close();
      db.db.close();
      tmp.deleteSync(recursive: true);
    });

    test('XrayStore caps _thumbCache at 48 entries & compressXray produces <=240px thumb', () {
      final large = _makeTestImage(width: 900, height: 600);
      final compressed = compressXray(large);
      final decodedThumb = img.decodeImage(compressed.thumb)!;
      expect(decodedThumb.width, lessThanOrEqualTo(240));
      expect(decodedThumb.height, lessThanOrEqualTo(240));

      final tiny = _makeTestImage(width: 32, height: 24);
      for (var i = 0; i < 60; i++) {
        store.writeThumbBytes('xray/u1/pat/$i.jpg', tiny);
      }
      // كل المصغّرات الـ60 ما زالت مقروءة من الخزنة رغم سقف المخبأ 48
      expect(store.localThumbnailBytes('xray/u1/pat/0.jpg'), isNotNull);
      expect(store.localThumbnailBytes('xray/u1/pat/59.jpg'), isNotNull);

      final storeSrc = File('lib/features/xrays/xray_store.dart').readAsStringSync();
      expect(storeSrc, contains('_thumbCacheCap = 48'));
    });

    test('R2Client uploadFull/uploadThumb/safeSegment & XrayPipeline verifies PUT size/etag without re-download', () async {
      expect(safeR2Segment('..bad/name?.jpg', 'img.jpg'), '_bad_name_.jpg');
      expect(matchesR2FileName('100_a_b.jpg', '100_a b.jpg'), isTrue);

      final imageBytes = _makeTestImage(width: 600, height: 400);
      final expectedEtag = md5.convert(imageBytes).toString();
      var getImageCalls = 0;
      var thumbPutCalls = 0;
      var fullPutCalls = 0;
      final storedObjects = <String, Uint8List>{};

      final client = R2Client(
        workerUrl: 'https://worker.test',
        accessToken: () async => 'jwt',
        delay: (_) async {},
        httpClient: MockClient((req) async {
          if (req.method == 'PUT' && req.url.path == '/upload') {
            final isThumb = req.url.queryParameters['v'] == 'thumb' ||
                req.headers['X-Xray-Variant'] == 'thumb';
            final file = req.headers['X-File-Name'] ?? 'file.jpg';
            final pat = req.headers['X-Patient-Name'] ?? 'anon';
            final key = isThumb ? 'u1/thumb/$pat/$file' : 'u1/full/$pat/$file';
            storedObjects[key] = Uint8List.fromList(req.bodyBytes);
            if (isThumb) {
              thumbPutCalls++;
            } else {
              fullPutCalls++;
            }
            return http.Response(
              jsonEncode({
                'ok': true,
                'variant': isThumb ? 'thumb' : 'full',
                'key': key,
                'size': req.bodyBytes.length,
                'etag': md5.convert(req.bodyBytes).toString(),
              }),
              200,
              headers: {
                'etag': md5.convert(req.bodyBytes).toString(),
                'x-bytes-length': '${req.bodyBytes.length}',
              },
            );
          }
          if (req.method == 'HEAD' && req.url.path.startsWith('/image/')) {
            final key = Uri.decodeComponent(req.url.path.replaceFirst('/image/', ''));
            final bytes = storedObjects[key];
            if (bytes == null) return http.Response('', 404);
            return http.Response(
              '',
              200,
              headers: {'content-length': '${bytes.length}'},
            );
          }
          if (req.method == 'GET' && req.url.path.startsWith('/image/')) {
            getImageCalls++;
            return http.Response('unexpected download', 500);
          }
          return http.Response('not found', 404);
        }),
      );

      final res = store.ingest('أحمد', 'scan 1.jpg', imageBytes);
      final pipe = XrayPipeline(
        db: db,
        repos: repos,
        store: store,
        remote: client,
      );
      final out = await pipe.drainUploads();
      expect(out.uploaded, 1);
      expect(fullPutCalls, 1);
      expect(thumbPutCalls, 1);
      expect(getImageCalls, 0, reason: 'يجب عدم إعادة تنزيل النسخة الكاملة للتحقق');

      final row = repos.xrays.getByPatient('أحمد').single;
      final newKey = '${row['id']}';
      expect(newKey, startsWith('u1/full/'));
      expect(store.fileBytes(newKey), isNotNull);
      expect(store.localThumbnailBytes(newKey), isNotNull,
          reason: 'المصغّرة .thumb.jpg نُقلت مع إعادة التخطيط');
      expect(store.localThumbnailBytes(res.key), isNull,
          reason: 'المفتاح المؤقت القديم حُذف');

      // فشل التحقق عند تعارض ETag
      final badClient = R2Client(
        workerUrl: 'https://worker.test',
        accessToken: () async => 'jwt',
        delay: (_) async {},
        httpClient: MockClient((req) async {
          if (req.method == 'PUT') {
            return http.Response(
              jsonEncode({
                'ok': true,
                'key': 'u1/full/p/bad.jpg',
                'size': req.bodyBytes.length,
                'etag': expectedEtag == '0' * 32 ? '1' * 32 : '0' * 32,
              }),
              200,
            );
          }
          if (req.method == 'HEAD') {
            return http.Response('', 200, headers: {'content-length': '${imageBytes.length}'});
          }
          return http.Response('', 404);
        }),
      );
      store.ingest('سالم', 'bad.jpg', imageBytes);
      final badPipe = XrayPipeline(
        db: db,
        repos: repos,
        store: store,
        remote: badClient,
      );
      final badOut = await badPipe.drainUploads();
      expect(badOut.kept, 1);
    });

    test('XrayThumbRestorer bounds maxConcurrent=3 & downscales fallback full bytes to <=240px', () async {
      final largeFull = _makeTestImage(width: 800, height: 600);
      var active = 0;
      var maxActiveSeen = 0;
      final gates = <String, Completer<void>>{};

      final r2 = R2Client(
        workerUrl: 'https://worker.test',
        accessToken: () async => 'jwt',
        httpClient: MockClient((req) async {
          final key = Uri.decodeComponent(req.url.path.replaceFirst('/image/', ''));
          active++;
          if (active > maxActiveSeen) maxActiveSeen = active;
          final gate = gates[key];
          if (gate != null) await gate.future;
          active--;
          return http.Response.bytes(
            largeFull,
            200,
            headers: {
              'content-type': 'image/jpeg',
              'x-thumb-source': 'fallback',
            },
          );
        }),
      );

      final restorer = XrayThumbRestorer(
        store: store,
        remote: r2,
      );
      expect(restorer.maxConcurrent, 3);

      for (var i = 0; i < 6; i++) {
        final k = 'u1/p/img_$i.jpg';
        gates[k] = Completer<void>();
        restorer.request(k, online: true);
      }
      await pumpEventQueue();
      expect(maxActiveSeen, 3, reason: 'سقف التزامن في XrayThumbRestorer هو 3');

      for (final g in gates.values) {
        g.complete();
      }
      for (var spin = 0; spin < 60; spin++) {
        final ready = [
          for (var i = 0; i < 6; i++)
            store.localThumbnailBytes('u1/p/img_$i.jpg') != null,
        ].every((b) => b);
        if (ready) break;
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }

      for (var i = 0; i < 6; i++) {
        final k = 'u1/p/img_$i.jpg';
        final savedThumb = store.localThumbnailBytes(k);
        final savedFull = store.fileBytes(k);
        expect(savedThumb, isNotNull);
        expect(savedFull, isNotNull);
        expect(savedThumb!.length, lessThan(savedFull!.length));
        final decoded = img.decodeImage(savedThumb)!;
        expect(decoded.width, lessThanOrEqualTo(240));
        expect(decoded.height, lessThanOrEqualTo(240));
      }
    });
  });

  group('XrayViewerScreen lazy full-res fetch & UI guards', () {
    testWidgets('shows cached thumb immediately, fetches full-res lazily, and retries on failure', (t) async {
      final thumbBytes = _makeTestImage(width: 120, height: 90, png: true);
      final fullBytes = _makeTestImage(width: 640, height: 480, png: true);
      Uint8List? vaultFull;
      var shouldFail = true;
      var fetchAttempts = 0;
      final fetchGate = Completer<void>();

      await t.pumpWidget(
        MaterialApp(
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: XrayViewerScreen(
              keys_: const ['k1'],
              startIndex: 0,
              bytesOf: (_) => thumbBytes,
              fullBytesOf: (_) => vaultFull,
              fetchFull: (k) async {
                fetchAttempts++;
                if (fetchAttempts == 1) await fetchGate.future;
                if (shouldFail) throw Exception('offline');
                vaultFull = fullBytes;
                return fullBytes;
              },
              nameOf: (_) => 'صورة أشعة',
            ),
          ),
        ),
      );

      // المصغّرة ظاهرة فوراً مع شارة التحميل
      expect(find.byType(Image), findsOneWidget);
      expect(find.byKey(const Key('xv-full-loading')), findsOneWidget);

      // إخفاق الجلب ⇒ زر إعادة المحاولة
      fetchGate.complete();
      await t.pumpAndSettle();
      expect(find.byKey(const Key('xv-full-loading')), findsNothing);
      expect(find.byKey(const Key('xv-full-retry')), findsOneWidget);

      // إعادة المحاولة تنجح وتزيل الشارة
      shouldFail = false;
      await t.tap(find.byKey(const Key('xv-full-retry')));
      await t.pumpAndSettle();
      expect(fetchAttempts, 2);
      expect(vaultFull, isNotNull);
      expect(find.byKey(const Key('xv-full-retry')), findsNothing);
      expect(find.byKey(const Key('xv-full-loading')), findsNothing);
    });

    test('xray_section & xray_explorer_screen virtualize grid + set cacheWidth + no debug prints', () {
      final section = File('lib/features/xrays/xray_section.dart').readAsStringSync();
      final explorer = File('lib/features/xrays/xray_explorer_screen.dart').readAsStringSync();
      expect(section, contains('GridView.builder'));
      expect(section, contains('cacheWidth:'));
      expect(explorer, contains('cacheWidth:'));
      expect(explorer, contains("Key('xe-thumb-failed-\$key')"));
      expect(explorer, contains("Key('xe-thumb-loading-\$key')"));

      for (final p in const [
        'lib/data/cloud/r2_client.dart',
        'lib/features/xrays/xray_pipeline.dart',
        'lib/features/xrays/xray_store.dart',
        'lib/features/xrays/xray_section.dart',
        'lib/features/xrays/xray_explorer_screen.dart',
        'lib/features/xrays/xray_viewer.dart',
      ]) {
        final src = File(p).readAsStringSync();
        expect(RegExp(r'\b(print|debugPrint)\s*\(').hasMatch(src), isFalse, reason: p);
      }
    });
  });

  group('Riverpod store container smoke check', () {
    test('provider container initializes XrayStore cleanly', () {
      final tmp = Directory.systemTemp.createTempSync('r2_prov_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final c = ProviderContainer(
        overrides: [dbDirProvider.overrideWithValue(tmp.path)],
      );
      addTearDown(c.dispose);
      expect(c.read(reposProvider).xrays, isNotNull);
    });
  });
}
