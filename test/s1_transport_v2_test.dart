/// S1/S6 — نقلُ v2 مع رجوعٍ آمنٍ للقديم + `bootstrapWindow` (حقيقيٌّ ومزيَّف).
///
/// يحرس: (١) v2 أولاً ثم القديمة عند «function does not exist» وحفظُ الاختيار
/// للجلسة؛ (٢) خطأٌ آخر لا يُعدّ غياباً (لا رجوعَ صامت)؛ (٣) ترقيمُ ملفّ المريض
/// بلا اقتطاع؛ (٤) محوّل النطاق (p_to حصريّ)؛ (٥) نظيرُ bootstrap_window المزيَّف
/// بدلالة الخادم: ديونٌ مفتوحةٌ + مرتبطاتُها + مستقبلٌ + سجلّ المرضى، والمسدَّدُ القديمُ خارجاً.
library;

import 'dart:convert';

import 'package:dental_clinic_flutter/data/cloud/supabase_range_fetch.dart';
import 'package:dental_clinic_flutter/data/cloud/supabase_transport.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

http.Response _json(Object body, [int code = 200]) => http.Response.bytes(
    utf8.encode(jsonEncode(body)), code,
    headers: {'content-type': 'application/json; charset=utf-8'});

http.Response _missing(String fn) => _json({
      'code': 'PGRST202',
      'message':
          'Could not find the function public.$fn(p_limit) in the schema cache',
    }, 404);

SupabaseTransport _t(MockClient c, {bool useV2 = true}) => SupabaseTransport(
    baseUrl: 'https://x.test',
    anonKey: 'k',
    accessToken: () async => 't',
    httpClient: c,
    useV2: useV2);

Map<String, Object?> _row(String e, String id, int txid, [Map? p]) => {
      'entity': e,
      'id': id,
      'payload': p ?? {'date': '2026-01-01'},
      '_deleted': false,
      'server_seq': txid,
      'txid': txid,
    };

void main() {
  group('pull_changes_v2 مع الرجوع', () {
    test('v2 أولاً ويُقرأ بالعقد نفسه', () async {
      final calls = <String>[];
      final t = _t(MockClient((r) async {
        calls.add(r.url.pathSegments.last);
        return _json({
          'rows': [_row('records', 'a', 5)],
          'safe': 9
        });
      }));
      final p = await t.pullChanges(lower: 0, pageSeq: 0, limit: 10);
      expect(calls, ['pull_changes_v2']);
      expect(p.rows.single.id, 'a');
      expect(p.safe, 9);
    });

    test('غياب v2 ⇒ القديمة، ويُحفظ الاختيار للجلسة (لا إعادة محاولة)', () async {
      final calls = <String>[];
      final t = _t(MockClient((r) async {
        final fn = r.url.pathSegments.last;
        calls.add(fn);
        if (fn == 'pull_changes_v2') return _missing(fn);
        return _json({'rows': [], 'safe': 3});
      }));
      final a = await t.pullChanges(lower: 0, pageSeq: 0, limit: 10);
      final b = await t.pullChanges(lower: 0, pageSeq: 0, limit: 10);
      expect(a.safe, 3);
      expect(b.safe, 3);
      expect(calls, ['pull_changes_v2', 'pull_changes', 'pull_changes']);
      expect(t.missingServerFunctions, contains('pull_changes_v2'));
    });

    test('صيغةُ Postgres 42883 تُعدّ غياباً أيضاً', () {
      expect(
          isMissingRpcFunction(TransportException(
              'function public.pull_changes_v2(bigint) does not exist',
              statusCode: 404)),
          isTrue);
    });

    test('شاهدٌ سالب: خطأ 500 ليس غياباً — يُرمى ولا يُعلَّم ولا يُنادى القديم', () async {
      final calls = <String>[];
      final t = _t(MockClient((r) async {
        calls.add(r.url.pathSegments.last);
        return _json({'message': 'boom'}, 500);
      }));
      await expectLater(
          t.pullChanges(lower: 0, pageSeq: 0, limit: 10),
          throwsA(isA<TransportException>()));
      expect(calls, ['pull_changes_v2']);
      expect(t.missingServerFunctions, isEmpty);
    });

    test('useV2=false ⇒ القديمة فقط', () async {
      final calls = <String>[];
      final t = _t(
          MockClient((r) async {
            calls.add(r.url.pathSegments.last);
            return _json({'rows': [], 'safe': 1});
          }),
          useV2: false);
      await t.pullChanges(lower: 0, pageSeq: 0, limit: 10);
      expect(calls, ['pull_changes']);
    });
  });

  group('ملفّ المريض v2', () {
    test('retry a statement timeout on the exact page once', () async {
      final calls = <String>[];
      final t = _t(MockClient((r) async {
        calls.add(r.body);
        if (calls.length == 1) return _json({'code': '57014'}, 500);
        return _json({
          'rows': [_row('records', 'r', 1)],
          'has_more': false,
          'next': null,
        });
      }));
      expect((await t.fetchPatientHistory(key: 'p')).single.id, 'r');
      expect(calls, [calls.first, calls.first]);
    });

    test('an expired patient read cannot retry', () async {
      var calls = 0;
      final t = _t(MockClient((r) async {
        calls++;
        return _json({'code': '57014'}, 500);
      }));
      await expectLater(
        t.readHistoryBatches(
          key: 'p',
          current: () => calls == 0,
          accept: (_) async => fail('expired page committed'),
        ),
        throwsA(isA<TransportException>()),
      );
      expect(calls, 1);
    });

    test('صفحتان بمؤشّرٍ ثم تمام — بلا اقتطاع', () async {
      final bodies = <Map>[];
      final t = _t(MockClient((r) async {
        final b = jsonDecode(r.body) as Map;
        bodies.add(b);
        if (b['p_after_txid'] == null) {
          return _json({
            'rows': [_row('records', 'r1', 1), _row('debts', 'd1', 2)],
            'has_more': true,
            'next': {'txid': 2, 'entity': 'debts', 'id': 'd1'}
          });
        }
        return _json({
          'rows': [_row('records', 'r2', 3)],
          'has_more': false,
          'next': null
        });
      }));
      final rows = await t.fetchPatientHistory(key: 'p1', name: 'x');
      expect(rows.map((e) => e.id), ['r1', 'd1', 'r2']);
      expect(bodies[1]['p_after_txid'], 2);
      expect(bodies[1]['p_after_entity'], 'debts');
      expect(bodies[1]['p_after_id'], 'd1');
    });

    test('v2 غائبة ⇒ القديمة (SETOF) وتُحفظ', () async {
      final calls = <String>[];
      final t = _t(MockClient((r) async {
        final fn = r.url.pathSegments.last;
        calls.add(fn);
        if (fn.endsWith('_v2')) return _missing(fn);
        return _json([_row('records', 'old', 1)]);
      }));
      expect((await t.fetchPatientHistory(key: 'p')).single.id, 'old');
      await t.fetchPatientHistory(key: 'p');
      expect(calls, [
        'fetch_patient_history_v2',
        'fetch_patient_history',
        'fetch_patient_history'
      ]);
    });

    test('فشلٌ في منتصف الترقيم ⇒ خطأ (لا نتيجةٌ جزئيةٌ تبدو كاملة)', () async {
      var n = 0;
      final t = _t(MockClient((r) async {
        if (n++ == 0) {
          return _json({
            'rows': [_row('records', 'r1', 1)],
            'has_more': true,
            'next': {'txid': 1, 'entity': 'records', 'id': 'r1'}
          });
        }
        return _json({'message': 'down'}, 503);
      }));
      await expectLater(t.fetchPatientHistory(key: 'p'),
          throwsA(isA<TransportException>()));
    });
  });

  group('محوّل النطاق', () {
    test('تعاد صفحة الكشف ذاتها مرة واحدة عند انتهاء مهلة SQL فقط', () async {
      final calls = <http.Request>[];
      final client = MockClient((request) async {
        calls.add(request);
        if (calls.length == 1) return _json({'code': '57014'}, 500);
        if (calls.length == 2) {
          return _json({'rows': [_row('records', 'x', 1)]});
        }
        return _json({'code': '42501'}, 403);
      });
      final fetcher = SupabaseEntityRangeFetch(_t(client), httpClient: client);
      addTearDown(fetcher.close);
      Future<List<PullRow>> read() => fetcher.fetchEntityRange(
          'records', '2026-02-01', '2026-02-08',
          afterDate: '2026-02-02', afterId: 'a');
      expect((await read()).single.id, 'x');
      expect(calls.length, 2);
      expect(calls.first.body, calls.last.body);
      await expectLater(read(), throwsA(isA<TransportException>()));
      expect(calls.length, 3);
      expect(calls.every((r) => r.url.path.endsWith('fetch_entity_range_v2')), isTrue);
    });


    test('v2 بـp_to حصريّ (يوماً بعد) وتُقرأ rows', () async {
      Map? sent;
      String? fn;
      final a = SupabaseEntityRangeFetch(
          _t(MockClient((r) async {
            fn = r.url.pathSegments.last;
            sent = jsonDecode(r.body) as Map;
            return _json({
              'rows': [_row('records', 'x', 1)],
              'has_more': false,
              'next': null
            });
          })),
          httpClient: MockClient((r) async {
            fn = r.url.pathSegments.last;
            sent = jsonDecode(r.body) as Map;
            return _json({
              'rows': [_row('records', 'x', 1)],
              'has_more': false,
              'next': null
            });
          }));
      final rows = await a.fetchEntityRange('records', '2026-01-01', '2026-01-31');
      expect(fn, 'fetch_entity_range_v2');
      expect(sent!['p_to'], '2026-02-01');
      expect(sent!['p_include_deleted'], true);
      expect(rows.single.id, 'x');
    });

    test('غياب v2 ⇒ fetch_entity_range بـp_to الشامل الأصليّ', () async {
      final calls = <String>[];
      Map? last;
      final a = SupabaseEntityRangeFetch(
          _t(MockClient((r) async => _json([]))),
          httpClient: MockClient((r) async {
            final f = r.url.pathSegments.last;
            calls.add(f);
            last = jsonDecode(r.body) as Map;
            if (f.endsWith('_v2')) return _missing(f);
            return _json([_row('records', 'o', 1)]);
          }));
      expect((await a.fetchEntityRange('records', '2026-01-01', '2026-01-31'))
          .single
          .id, 'o');
      await a.fetchEntityRange('records', '2026-01-01', '2026-01-31');
      expect(calls,
          ['fetch_entity_range_v2', 'fetch_entity_range', 'fetch_entity_range']);
      expect(last!['p_to'], '2026-01-31');
    });
  });

  group('bootstrapWindow (SupabaseTransport)', () {
    test('preserves the SQL cancellation code on a failed page', () async {
      final t = _t(MockClient((r) async =>
          _json({'code': '57014', 'message': 'cancelled'}, 500)));
      await expectLater(t.bootstrapWindow(since: '2026-01-01'), throwsA(
          isA<TransportException>().having((e) => e.code, 'SQL state', '57014')));
    });

    test('rejects partial or nonadvancing bootstrap pages', () async {
      for (final data in [
        {'high_water': 1},
        {'rows': [], 'high_water': 1, 'has_more': true},
        {'rows': [null], 'high_water': 1},
        {'rows': [], 'high_water': 1, 'next': {'phase': 1}},
        {'rows': [], 'high_water': 2},
      ]) {
        final t = _t(MockClient((r) async => _json(data)));
        await expectLater(t.bootstrapWindow(since: '2026-01-01',
            after: const BootstrapCursor(phase: 1), highWater: 1),
            throwsFormatException);
      }
    });

    test('يحلّل الصفحة والمؤشّر ويمرّر high_water', () async {
      Map? sent;
      final t = _t(MockClient((r) async {
        sent = jsonDecode(r.body) as Map;
        return _json({
          'rows': [_row('patients', 'p1', 1)],
          'has_more': true,
          'next': {'phase': 3, 'a': '2026-01-01', 'b': 'r9'},
          'high_water': 77,
          'max_txid': 70,
          'max_server_seq': 12
        });
      }));
      final pg = await t.bootstrapWindow(
          since: '2026-04-01',
          after: const BootstrapCursor(phase: 3, a: 'a', b: 'b'),
          highWater: 77);
      expect(sent!['p_since'], '2026-04-01');
      expect(sent!['p_phase'], 3);
      expect(sent!['p_hw'], 77);
      expect(pg.next!.phase, 3);
      expect(pg.next!.a, '2026-01-01');
      expect(pg.hasMore, isTrue);
      expect(pg.highWater, 77);
      expect(pg.maxTxid, 70);
    });

    test('غياب الدالة ⇒ BootstrapWindowUnavailable ويُحفظ (نداءٌ واحد)', () async {
      var n = 0;
      final t = _t(MockClient((r) async {
        n++;
        return _missing('bootstrap_window');
      }));
      for (var i = 0; i < 2; i++) {
        await expectLater(t.bootstrapWindow(since: '2026-01-01'),
            throwsA(isA<BootstrapWindowUnavailable>()));
      }
      expect(n, 1);
    });

    test('خطأٌ آخر يُرمى كما هو (ليس «غير متاح»)', () async {
      final t = _t(MockClient((r) async => _json({'message': 'x'}, 500)));
      await expectLater(t.bootstrapWindow(since: '2026-01-01'),
          throwsA(isA<TransportException>()));
    });
  });

  group('FakeSyncServer.bootstrapWindow', () {
    FakeSyncServer seed() {
      final s = FakeSyncServer();
      var tx = 0;
      void put(String e, String id, Map<String, Object?> p,
          {bool deleted = false}) {
        tx++;
        (s.rows[e] ??= {})[id] = SrvRow(
            payload: p, hlc: 'h$tx', deleted: deleted, serverSeq: tx, txid: tx);
      }

      put('patients', 'p1', {'name': 'A'});
      put('patients', 'p2', {'name': 'B'});
      put('settings', 'app.config', {'v': 1});
      put('records', 'r_new', {'date': '2026-05-10', 'patient_id': 'p1'});
      put('records', 'r_old', {'date': '2020-01-01', 'patient_id': 'p1'});
      put('records', 'r_old_dead',
          {'date': '2026-05-11'}, deleted: true);
      put('records', 'r_old_linked',
          {'date': '2020-02-02', 'debtId': 'd_open'});
      put('records', 'r_old_paid_link',
          {'date': '2020-03-03', 'debtId': 'd_paid'});
      put('debts', 'd_open',
          {'date': '2020-02-01', 'status': 'partial', 'remaining': 50,
           'prostheticId': 'pr_old'});
      put('debts', 'd_paid',
          {'date': '2020-03-01', 'status': 'paid', 'remaining': 0});
      put('prosthetics', 'pr_old', {'date': '2020-01-15'});
      put('prosthetics', 'pr_other', {'date': '2020-01-16'});
      put('appointments', 'a_future', {'date': '2027-01-01'});
      put('appointments', 'a_old', {'date': '2021-01-01'});
      return s;
    }

    Future<List<PullRow>> drain(FakeSyncServer s, int limit,
        {int? hwOut}) async {
      final out = <PullRow>[];
      BootstrapCursor? cur;
      int? hw;
      var guard = 0;
      do {
        final pg = await s.bootstrapWindow(
            since: '2026-04-01', after: cur, highWater: hw, limit: limit);
        hw ??= pg.highWater;
        expect(pg.highWater, hw);
        out.addAll(pg.rows);
        cur = pg.next;
        expect(++guard, lessThan(100));
      } while (cur != null);
      return out;
    }

    test('النافذة: الجديد + المفتوح القديم ومرتبطاته + المستقبل + السجلّ', () async {
      final ids = (await drain(seed(), 1000)).map((r) => '${r.entity}:${r.id}').toSet();
      expect(ids, {
        'patients:p1', 'patients:p2', 'settings:app.config',
        'records:r_new', 'debts:d_open', 'records:r_old_linked',
        'prosthetics:pr_old', 'appointments:a_future',
      });
      // المسدَّد القديم وسجلّه، والقديم غير المرتبط، والشاهد: خارجاً.
      expect(ids, isNot(contains('debts:d_paid')));
      expect(ids, isNot(contains('records:r_old_paid_link')));
      expect(ids, isNot(contains('records:r_old')));
      expect(ids, isNot(contains('records:r_old_dead')));
      expect(ids, isNot(contains('appointments:a_old')));
      expect(ids, isNot(contains('prosthetics:pr_other')));
    });

    test('الترقيم بحجم 1 يُنتج المجموعة نفسها بلا تكرار', () async {
      final a = (await drain(seed(), 1000)).map((r) => '${r.entity}:${r.id}').toList();
      final b = (await drain(seed(), 1)).map((r) => '${r.entity}:${r.id}').toList();
      expect(b.toSet(), a.toSet());
      expect(b.length, a.length);
    });

    test('high_water ثابتٌ ويُحسب أول صفحةٍ؛ max_txid معلوماتيّ', () async {
      final s = seed();
      final first = await s.bootstrapWindow(since: '2026-04-01', limit: 2);
      expect(first.maxTxid, 14);
      expect(first.highWater, 15);
      final second = await s.bootstrapWindow(
          since: '2026-04-01',
          after: first.next,
          highWater: first.highWater,
          limit: 2);
      expect(second.highWater, first.highWater);
      expect(second.maxTxid, isNull);
    });

    test('غياب الدالة وفشلٌ مُحقَن', () async {
      final s = seed()..bootstrapMissing = true;
      await expectLater(s.bootstrapWindow(since: '2026-04-01'),
          throwsA(isA<BootstrapWindowUnavailable>()));
      final f = seed()..failBootstrap = 1;
      await expectLater(f.bootstrapWindow(since: '2026-04-01'), throwsA(anything));
      expect((await f.bootstrapWindow(since: '2026-04-01')).rows, isNotEmpty);
    });

    test('debtIsOpen: شاهدٌ سالب — دينٌ بلا status لا يُعدّ مسدَّداً', () {
      expect(FakeSyncServer.debtIsOpen({}), isTrue);
      expect(FakeSyncServer.debtIsOpen({'status': 'paid', 'remaining': 0}), isFalse);
      expect(FakeSyncServer.debtIsOpen({'status': 'paid', 'remaining': 5}), isTrue);
    });
  });
}
