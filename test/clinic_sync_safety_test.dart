import 'dart:async';
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart';
import 'package:dental_clinic_flutter/data/sync/entities.dart';
import 'package:dental_clinic_flutter/data/sync/db_sync.dart';
import 'package:dental_clinic_flutter/data/sync/pull.dart';
import 'package:dental_clinic_flutter/data/sync/push.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'helpers/fake_sync_server.dart';
import 'm2b_sync_engine_test.dart' show Device;

class _Server extends FakeSyncServer {
  Completer<void>? pullGate, pushGate;
  String mode = '';
  @override
  Future<List<ApplyAck>> applyChanges(List<WireOp> ops) async {
    final acks = await super.applyChanges(ops);
    await pushGate?.future;
    if (mode == 'missing') return acks.sublist(1);
    if (mode == 'duplicate') return [acks.first, acks.first];
    if (mode == 'wrong') {
      return [acks.first, ApplyAck(opId: acks.last.opId, id: acks.first.id)];
    }
    return acks;
  }

  @override
  Future<PullPage> pullChanges({
    required int lower,
    int? pageTxid,
    required int pageSeq,
    int? upto,
    required int limit,
  }) async {
    if (pullGate != null) {
      await pullGate!.future;
      return const PullPage(safe: 100, rows: []);
    }
    return super.pullChanges(
      lower: lower,
      pageTxid: pageTxid,
      pageSeq: pageSeq,
      upto: upto,
      limit: limit,
    );
  }
}

void main() {
  late _Server server;
  late Device d;
  setUp(() {
    server = _Server();
    d = Device('safety', server);
    for (final id in ['a', 'b']) {
      d.repos.patients.upsertLocal({'id': id, 'name': 'ريم $id'});
    }
  });
  tearDown(() => d.dispose());
  for (final mode in ['missing', 'duplicate', 'wrong']) {
    test('invalid $mode acknowledgement leaves the batch pending', () async {
      server.mode = mode;
      await expectLater(
        pushOnce(d.ctx),
        throwsA(isA<IncompleteAcknowledgement>()),
      );
      expect(getPendingCount(d.ctx), 2);
      expect(getQuarantinedCount(d.ctx), 0);
      server.mode = '';
      await pushOnce(d.ctx);
      expect(getPendingCount(d.ctx), 0);
    });
  }
  test('large backlog counts all changes but sends only one batch', () async {
    d.db.execute('''
      WITH RECURSIVE ids(i) AS (
        SELECT 1 UNION ALL SELECT i+1 FROM ids WHERE i < 10000
      )
      INSERT INTO patients(id, name, _mod, _dirty, data)
      SELECT 'sample-' || i, 'تجربة', i, 1, json_object('_dirty',1,'name','تجربة') FROM ids
    ''');
    final before = <int>[], after = <int>[];
    for (var i = 0; i < 5; i++) {
      final watch = Stopwatch()..start();
      final oldCount = countDirty(d.db, syncEntities);
      before.add(watch.elapsedMicroseconds);
      watch.reset();
      final newCount = getPendingCount(d.ctx);
      after.add(watch.elapsedMicroseconds);
      expect(oldCount, 10002);
      expect(newCount, oldCount);
    }
    before.sort();
    after.sort();
    printOnFailure(
      'pending count median microseconds: expanded=${before[2]}, SQL=${after[2]}',
    );
    final result = await pushOnce(d.ctx);
    expect(result.pushed, batchLimit);
    expect(result.hasMore, isTrue);
    expect(getPendingCount(d.ctx), 10002 - batchLimit);
  });

  test(
    'a visit imports only the selected registry ID, ignoring late lookups',
    () async {
      final previous = syncFlags.coldNameSearch;
      syncFlags.coldNameSearch = true;
      addTearDown(() => syncFlags.coldNameSearch = previous);
      final peer = Device('registry', server);
      addTearDown(peer.dispose);
      for (final id in ['one', 'two']) {
        peer.repos.patients.upsertLocal({'id': id, 'name': 'ريم سالم'});
      }
      await pushOnce(peer.ctx);
      var current = true;
      final late = d.engine.loadSelectedRegistryRow(
        id: 'two',
        name: 'ريم سالم',
        isCurrent: () => current,
      );
      current = false;
      await late;
      expect(d.repos.patients.getById('two'), isNull);
      await d.engine.loadSelectedRegistryRow(
        id: 'one',
        name: 'ريم سالم',
        isCurrent: () => true,
      );
      expect(d.repos.patients.getById('one'), isNotNull);
      expect(d.repos.patients.getById('two'), isNull);
      expect(getPendingCount(d.ctx), 2);
    },
  );

  test('late pull cannot advance the cursor after timeout', () async {
    server.pullGate = Completer<void>();
    await expectLater(
      pullOnce(d.ctx, requestTimeout: Duration.zero),
      throwsA(isA<TimeoutException>()),
    );
    server.pullGate!.complete();
    await Future<void>.delayed(Duration.zero);
    expect(getMetaValue(d.db, cursorKey), isNull);
  });
  test('late push cannot clear pending work after timeout', () async {
    server.pushGate = Completer<void>();
    await expectLater(
      pushOnce(d.ctx, requestTimeout: Duration.zero),
      throwsA(isA<TimeoutException>()),
    );
    server.pushGate!.complete();
    await Future<void>.delayed(Duration.zero);
    expect(getPendingCount(d.ctx), 2);
  });
  test('foreign changes excluded and quarantined changes retained', () async {
    d.db.execute("UPDATE patients SET owner_uid='foreign' WHERE id='b'");
    d.db.setOwnerUid('mine');
    expect(getPendingCount(d.ctx), 1);
    setMetaJson(d.db, quarantineKey, ['patients:a']);
    expect(getPendingCount(d.ctx), 0);
    retryQuarantined(d.ctx);
    await pushOnce(d.ctx);
    expect(getDirtyRows(d.db, 'patients').single['id'], 'b');
  });
}
