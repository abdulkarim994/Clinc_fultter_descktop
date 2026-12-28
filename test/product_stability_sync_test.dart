import 'dart:async';
import 'dart:convert';

import 'package:dental_clinic_flutter/data/cloud/supabase_transport.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/db_sync.dart';
import 'package:dental_clinic_flutter/data/sync/engine.dart';
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart';
import 'package:dental_clinic_flutter/data/sync/merge/shadow_store.dart';
import 'package:dental_clinic_flutter/data/sync/pull.dart';
import 'package:dental_clinic_flutter/data/sync/patient_retention.dart';
import 'package:dental_clinic_flutter/data/sync/push.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

import 'helpers/fake_sync_server.dart';
import 'm2b_sync_engine_test.dart' show Device;

class _Server extends FakeSyncServer {
  final requests = <List<WireOp>>[];
  Future<void> Function()? beforeReply;
  Object? error;
  @override
  Future<List<ApplyAck>> applyChanges(List<WireOp> ops) async {
    requests.add(ops);
    final failure = error;
    final results = failure == null
        ? await super.applyChanges(ops)
        : <ApplyAck>[];
    await beforeReply?.call();
    if (failure != null) throw failure;
    return results;
  }
}

void main() {
  late _Server server;
  late Device d;
  void edit([String id = 'a', String name = 'اسم تجريبي']) {
    d.repos.patients.upsertLocal({'id': id, 'name': name});
  }

  setUp(() {
    syncFlags.resetForTest();
    server = _Server();
    d = Device('stability', server);
  });
  tearDown(() async {
    await d.engine.stopEngine(emitStatus: false);
    d.dispose();
    syncFlags.resetForTest();
  });

  test(
    'an old edit is reclaimable only after the exact acknowledgement and lease',
    () async {
      d.db.setOwnerUid('account');
      d.repos.records.upsertLocal({
        'id': 'old',
        'patient_id': 'p',
        'name': 'test',
        'amount': 2,
        'date': '2019-01-01',
      });
      final future = DateTime.now().add(const Duration(days: 3));
      server.beforeReply = () async => throw TimeoutException('reply lost');
      await expectLater(pushOnce(d.ctx), throwsA(isA<TimeoutException>()));
      expect(expiredCopies(d.db, 'records', '2019-01', future), isEmpty);
      server.beforeReply = null;
      await pushOnce(d.ctx);
      expect(expiredCopies(d.db, 'records', '2019-01', future), {'old'});
      expect(editedPatients(d.db, '2019-01'), contains('p'));
      expect(editedPatients(d.db, '2999-01'), isEmpty);
    },
  );

  test(
    'payment survives offline restart and replay after lost reply',
    () async {
      final path = p.join(d.tmp.path, 'offline.db');
      SyncContext open() {
        final db = LocalDb.open(path);
        return SyncContext(db: db, repos: Repositories(db), transport: server);
      }

      final first = open();
      first.isOnline = () => false;
      first.repos.records.upsertLocal({
        'id': 'payment',
        'patient_id': 'a',
        'amount': 235,
        'payment': 'cash',
        'isDebtPayment': 1,
        'date': '2026-12-20',
      });
      expect((await SyncEngine(first).runCycle('offline')).status, 'offline');
      expect(server.requests, isEmpty);
      first.db.close();
      final second = open();
      server.beforeReply = () async => throw TimeoutException('reply lost');
      await expectLater(pushOnce(second), throwsA(isA<TimeoutException>()));
      expect(getPendingCount(second), 1);
      second.db.close();
      server.beforeReply = null;
      final third = open();
      addTearDown(third.db.close);
      expect((await pushOnce(third)).pushed, 1);
      expect(getPendingCount(third), 0);
      expect(
        server.requests.first.single.opId,
        server.requests.last.single.opId,
      );
      expect(server.appliedOps, hasLength(1));
      expect(server.rows['records'], hasLength(1));
      await pullOnce(d.ctx);
      expect(d.repos.records.count(), 1);
      expect(d.repos.records.getById('payment')?['amount'], 235);
    },
  );

  test(
    'settings without a version get one durable operation before upload',
    () async {
      d.db.execute(
        "INSERT INTO settings(id,value,_dirty) VALUES('clinic.name','1',1)",
      );
      server.beforeReply = () async => throw TimeoutException('lost');
      await expectLater(pushOnce(d.ctx), throwsA(isA<TimeoutException>()));
      server.beforeReply = null;
      await pushOnce(d.ctx);
      expect(
        server.requests.first.single.opId,
        server.requests.last.single.opId,
      );
      expect(server.appliedOps, hasLength(1));
      expect(getPendingCount(d.ctx), 0);
      expect(getRowRaw(d.db, 'settings', 'clinic.name')?['server_seq'], 1);
    },
  );

  test('an unsaved operation version cannot reach the server', () async {
    d.db.execute(
      "INSERT INTO settings(id,value,_dirty) VALUES('clinic.name','1',1)",
    );
    d.db.execute("""CREATE TRIGGER no_version BEFORE UPDATE OF _hlc ON settings
      BEGIN SELECT RAISE(ABORT,'test'); END""");
    await expectLater(pushOnce(d.ctx), throwsA(anything));
    expect(server.requests, isEmpty);
    expect(getPendingCount(d.ctx), 1);
  });

  test(
    'failed second shadow rolls back the batch and replay is safe',
    () async {
      edit();
      edit('b');
      d.db.execute(
        """CREATE TRIGGER no_shadow BEFORE INSERT ON sync_meta
      WHEN NEW.key = 'shadow:patients:b' BEGIN SELECT RAISE(ABORT,'test'); END""",
      );
      await expectLater(pushOnce(d.ctx), throwsA(anything));
      expect(getPendingCount(d.ctx), 2);
      expect(getShadow(d.db, 'patients', 'a'), isNull);
      expect(getMetaJson<Map>(d.db, attemptsKey, {}), isEmpty);
      d.db.execute('DROP TRIGGER no_shadow');
      expect((await pushOnce(d.ctx)).pushed, 2);
      expect(server.appliedOps, hasLength(2));
      expect(getPendingCount(d.ctx), 0);
    },
  );

  test('a late rejection cannot block a new edit', () async {
    edit();
    server.rejectOps['a'] = 'clinic_forbidden';
    server.beforeReply = () async => edit('a', 'تعديل جديد');
    final result = await pushOnce(d.ctx);
    expect(result.rejectedReadonly, 0);
    expect(result.hasMore, isTrue);
    expect(getQuarantinedCount(d.ctx), 0);
    expect(getPendingCount(d.ctx), 1);
    server.rejectOps.clear();
    server.beforeReply = null;
    expect((await pushOnce(d.ctx)).pushed, 1);
    expect(server.rows['patients']!['a']!.payload['name'], 'تعديل جديد');
  });

  test('a late transport error does not charge the next edit', () async {
    edit();
    server.error = Exception('invalid batch');
    server.beforeReply = () async => edit('a', 'تعديل جديد');
    await expectLater(pushOnce(d.ctx), throwsA(anything));
    expect(getMetaJson<Map>(d.db, attemptsKey, {}), isEmpty);
    expect(getPendingCount(d.ctx), 1);
  });

  test('a late success does not dirty or roll back a newer replica', () async {
    edit();
    server.beforeReply = () async {
      d.repos.patients.upsert({
        'id': 'a',
        'name': 'نسخة أحدث',
        '_hlc': d.ctx.tick(),
        '_dirty': 0,
        'server_seq': 42,
      });
    };
    final result = await pushOnce(d.ctx);
    expect(getRowRaw(d.db, 'patients', 'a')?['server_seq'], 42);
    expect(getPendingCount(d.ctx), 0);
    expect(result.pushed, 0);
  });

  test('changed owner fences the in-flight response', () async {
    d.db.setOwnerUid('first');
    edit();
    server.beforeReply = () async => d.db.setOwnerUid('second');
    final result = await pushOnce(d.ctx);
    d.db.setOwnerUid('first');
    expect(getPendingCount(d.ctx), 1);
    expect(result.pushed, 0);
    expect(getShadow(d.db, 'patients', 'a'), isNull);
  });

  for (final status in [401, 500, 503]) {
    test('HTTP $status does not quarantine valid local data', () async {
      edit();
      server.error = TransportException('unavailable', statusCode: status);
      for (var i = 0; i < maxAttempts; i++) {
        await expectLater(pushOnce(d.ctx), throwsA(anything));
      }
      expect(getPendingCount(d.ctx), 1);
      expect(getQuarantinedCount(d.ctx), 0);
      expect(getMetaJson<Map>(d.db, attemptsKey, {}), isEmpty);
    });
  }

  for (final extra in [
    <String, Object?>{},
    {'entity': 'records', 'applied': true, 'server_seq': 1},
    {'applied': true, 'skipped': true, 'server_seq': 1},
    {'server_seq': 0},
    {'server_seq': 1.5},
  ]) {
    test('invalid RPC receipt keeps work pending $extra', () async {
      edit();
      final remote = SupabaseTransport(
        baseUrl: 'https://test.invalid',
        anonKey: 'test',
        accessToken: () async => 'test',
        httpClient: MockClient((request) async {
          final op = jsonDecode(request.body)['ops'].single;
          return http.Response(
            jsonEncode({
              'results': [
                {'id': 'a', 'op_id': op['op_id'], ...extra},
              ],
            }),
            200,
          );
        }),
      );
      addTearDown(remote.close);
      final ctx = SyncContext(db: d.db, repos: d.repos, transport: remote);
      await expectLater(pushOnce(ctx), throwsA(anything));
      expect(getPendingCount(ctx), 1);
      expect(getMetaJson<Map>(d.db, attemptsKey, {}), isEmpty);
    });
  }

  test('last completed sync cannot advance while edits are rejected', () async {
    edit();
    server.rejectOps['a'] = 'readonly';
    setMetaValue(d.db, lastSyncKey, '123');
    await d.sync();
    expect(getQuarantinedCount(d.ctx), 1);
    expect(d.engine.getEngineStatus().lastSyncTs, 123);
    await d.engine.syncNow();
    expect(d.engine.getEngineStatus().lastSyncTs, 123);
    server.rejectOps.clear();
    await d.engine.retryFailedAndSync();
    expect(d.engine.getEngineStatus().lastSyncTs, greaterThan(123));
  });

  test(
    'retry during a rejection waits for that batch and sends exactly once',
    () async {
      edit();
      server.rejectOps['a'] = 'readonly';
      final entered = Completer<void>(), release = Completer<void>();
      server.beforeReply = () async {
        server.beforeReply = null;
        entered.complete();
        await release.future;
      };
      final active = d.sync();
      await entered.future.timeout(const Duration(seconds: 5));
      final retry = d.engine.retryFailedAndSync();
      final duplicate = d.engine.retryFailedAndSync();
      server.rejectOps.clear();
      release.complete();
      await Future.wait([active, retry, duplicate]);
      expect(server.requests, hasLength(2));
      expect(getQuarantinedCount(d.ctx), 0);
      expect(getPendingCount(d.ctx), 0);
      expect(server.appliedOps, hasLength(1));
    },
  );

  test('a failed COMMIT must not corrupt the next transaction or kick', () {
    d.db.execute('PRAGMA foreign_keys = ON');
    d.db.execute('CREATE TABLE parent_test(id INTEGER PRIMARY KEY)');
    d.db.execute('''CREATE TABLE child_test(parent INTEGER REFERENCES
        parent_test(id) DEFERRABLE INITIALLY DEFERRED)''');
    var kicks = 0;
    d.db.setSyncKicker(() => kicks++);
    expect(
      () => d.db.transaction(() {
        d.db.execute('INSERT INTO child_test VALUES (1)');
        d.db.kickSync();
      }),
      throwsA(anything),
    );
    expect(d.db.query('SELECT * FROM child_test'), isEmpty);
    expect(kicks, 0);
    d.db.transaction(() {
      expect(d.db.isInTransaction, isTrue);
      d.db.kickSync();
      expect(kicks, 0);
      d.db.execute('INSERT INTO parent_test VALUES (1)');
    });
    expect(kicks, 1);
  });

  test('quarantine clear rolls back if the second write fails', () {
    setMetaJson(d.db, quarantineKey, ['patients:a']);
    setMetaJson(d.db, attemptsKey, {'patients:a': 8});
    d.db.execute("""CREATE TRIGGER no_clear BEFORE INSERT ON sync_meta
      WHEN NEW.key = 'sync.attempts' BEGIN SELECT RAISE(ABORT,'test'); END""");
    expect(() => retryQuarantined(d.ctx), throwsA(anything));
    expect(getQuarantinedCount(d.ctx), 1);
    expect(getMetaJson<Map>(d.db, attemptsKey, {})['patients:a'], 8);
  });

  test(
    'failed pull during retry preserves rejected work until actual send',
    () async {
      edit();
      setMetaJson(d.db, quarantineKey, ['patients:a']);
      server.failPulls = 20;
      final cycle = await d.engine.retryFailedAndSync();
      expect(cycle.ok, isFalse);
      expect(server.requests, isEmpty);
      expect(getQuarantinedCount(d.ctx), 1);
      server.failPulls = 0;
      await d.engine.retryFailedAndSync();
      expect(server.appliedOps, hasLength(1));
    },
  );

  test(
    'seven old failures cannot quarantine a newly corrected version',
    () async {
      edit();
      server.error = Exception('invalid value');
      for (var i = 1; i < maxAttempts; i++) {
        await expectLater(pushOnce(d.ctx), throwsA(isA<Exception>()));
      }
      edit('a', 'تصحيح');
      await expectLater(pushOnce(d.ctx), throwsA(isA<Exception>()));
      expect(getPendingCount(d.ctx), 1);
      expect(getMetaJson<Map>(d.db, attemptsKey, {})['patients:a'], 1);
      server.error = null;
      await pushOnce(d.ctx);
      expect(getPendingCount(d.ctx), 0);
      expect(getMetaJson<Map>(d.db, attemptsKey, {}), isEmpty);
    },
  );

  test('an edit during a successful upload gets its own next batch', () async {
    edit();
    server.beforeReply = () async => edit('a', 'تعديل أثناء الإرسال');
    final old = await pushOnce(d.ctx);
    expect(old.pushed, 0);
    expect(old.hasMore, isTrue);
    expect(getPendingCount(d.ctx), 1);
    server.beforeReply = null;
    expect((await pushOnce(d.ctx)).pushed, 1);
    expect(server.appliedOps, hasLength(2));
    expect(
      server.rows['patients']!['a']!.payload['name'],
      'تعديل أثناء الإرسال',
    );
    expect(getPendingCount(d.ctx), 0);
  });

  test(
    'legacy flags are promoted without rewriting the patient or edit date',
    () async {
      d.db.execute(
        """INSERT INTO patients(id,name,_dirty,_mod,updated_at,data)
       VALUES('a','تجريبي',1,3,'2025-01-01',?)""",
        [
          jsonEncode({
            '_dirty': 1,
            '_hlc': null,
            'server_seq': null,
            'extra': {'value': 17},
          }),
        ],
      );
      expect((await pushOnce(d.ctx)).pushed, 1);
      final raw = getRowRaw(d.db, 'patients', 'a')!;
      expect(raw['extra'], {'value': 17});
      expect(raw['updated_at'], '2025-01-01');
      expect(raw['_mod'], 3);
      expect(raw['_dirty'], 0);
      expect(raw['server_seq'], 1);
      expect(getPendingCount(d.ctx), 0);
      expect((await pushOnce(d.ctx)).attempted, 0);
    },
  );

  test('a silently ignored update must not be credited as sent', () async {
    edit();
    d.db.execute("""CREATE TRIGGER ignore_receipt BEFORE UPDATE ON patients
      WHEN NEW._dirty = 0 BEGIN SELECT RAISE(IGNORE); END""");
    await expectLater(pushOnce(d.ctx), throwsStateError);
    expect(getShadow(d.db, 'patients', 'a'), isNull);
    expect(getPendingCount(d.ctx), 1);
    expect(getMetaJson<Map>(d.db, attemptsKey, {}), isEmpty);
    d.db.execute('DROP TRIGGER ignore_receipt');
    expect((await pushOnce(d.ctx)).pushed, 1);
    expect(server.appliedOps, hasLength(1));
  });

  for (final mode in ['applied', 'skipped', 'legacy']) {
    test('valid Supabase receipt resolves one pending row ($mode)', () async {
      edit();
      final remote = SupabaseTransport(
        baseUrl: 'https://test.invalid',
        anonKey: 'test',
        accessToken: () async => 'test',
        httpClient: MockClient((request) async {
          final op = jsonDecode(request.body)['ops'].single;
          expect(request.url.path, '/rest/v1/rpc/apply_changes');
          return http.Response(
            jsonEncode({
              'results': [
                {
                  'id': 'a',
                  'op_id': op['op_id'],
                  'entity': 'patients',
                  'server_seq': 15,
                  if (mode != 'legacy') mode: true,
                  if (mode != 'legacy') 'applied_hlc': op['row']['_hlc'],
                },
              ],
            }),
            200,
          );
        }),
      );
      addTearDown(remote.close);
      final ctx = SyncContext(db: d.db, repos: d.repos, transport: remote);
      expect((await pushOnce(ctx)).pushed, 1);
      expect(getPendingCount(ctx), 0);
      expect(getRowRaw(d.db, 'patients', 'a')?['server_seq'], 15);
    });
  }
}
