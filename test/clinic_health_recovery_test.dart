import 'package:dental_clinic_flutter/data/audit/recycle_bin.dart';
import 'package:dental_clinic_flutter/data/cloud/supabase_transport.dart';
import 'package:dental_clinic_flutter/data/sync/db_sync.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/push.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'm2b_sync_engine_test.dart' show Device;

class _Interrupted extends FakeSyncServer implements RecycleApi {
  bool partial = false, timeout = false;
  final sent = <List<String>>[];

  @override
  Future<List<ApplyAck>> applyChanges(List<WireOp> ops) async {
    sent.add(ops.map((o) => o.opId).toList());
    if (timeout)
      throw TransportException('private', statusCode: 500, code: '57014');
    final result = await super.applyChanges(ops);
    return partial ? result.skip(1).toList() : result;
  }

  @override
  Future<Object?> recycle(Map<String, Object?> request) async {
    switch (request['action']) {
      case 'publish':
        if (timeout)
          throw TransportException('private', statusCode: 500, code: '57014');
        return 'open';
      case 'changes':
        return [];
      default:
        return true;
    }
  }
}

void main() {
  late _Interrupted server;
  late Device a;

  setUp(() {
    server = _Interrupted();
    a = Device('diagnostics', server);
    a.db.setOwnerUid('owner');
  });
  tearDown(() => a.dispose());

  void save(String id) => a.repos.expenses.upsertLocal({
    'id': id,
    'title': 'Sample',
    'amount': 12.34,
    'date': '2026-12-16',
    'category': 'other',
  });

  test(
    'lost receipt replays only the same ids, diagnostics do not replace the edits',
    () async {
      save('one');
      save('two');
      server.partial = true;
      await expectLater(
        pushOnce(a.ctx),
        throwsA(isA<IncompleteAcknowledgement>()),
      );
      expect(getPendingCount(a.ctx), 2);
      expect(getQuarantinedCount(a.ctx), 0);
      expect(
        syncIssues(a.db).every((i) => i.reason.contains('رد ناقص')),
        isTrue,
      );
      expect(syncIssues(a.db), hasLength(2));
      server.partial = false;
      await pushOnce(a.ctx);
      expect(server.sent.first, server.sent.last);
      expect(server.appliedOps.length, 2);
      expect(getPendingCount(a.ctx), 0);
      expect(syncIssues(a.db), isEmpty);
    },
  );

  test(
    'statement timeout narrows the batch and preserves every payroll candidate',
    () async {
      for (var i = 0; i < 6; i++) {
        save('test$i');
      }
      server.timeout = true;
      await expectLater(pushOnce(a.ctx), throwsA(isA<TransportException>()));
      expect(getPendingCount(a.ctx), 6);
      expect(getQuarantinedCount(a.ctx), 0);
      expect(syncIssues(a.db).first.reason, contains('وقتًا'));
      expect(getMetaValue(a.db, issueKey), isNot(contains('private')));
      server.timeout = false;
      await pushOnce(a.ctx);
      expect(server.sent.last, hasLength(3));
      await pushOnce(a.ctx);
      expect(server.appliedOps.length, 6);
      expect(syncIssues(a.db), isEmpty);
      expect(getPendingCount(a.ctx), 0);
    },
  );

  test(
    'pending journal details stay owner scoped and disappear on receipt',
    () async {
      save('receipt-id');
      await pushOnce(a.ctx);
      recycleSingle(a.repos.expenses, 'receipt-id');
      await pushOnce(a.ctx);
      final cloud = RecycleCloud(a.ctx, server);
      server.timeout = true;
      await cloud.sync();
      final details = pendingRecycleIssues(a.db).single;
      expect(details.last, isNotNull);
      expect(details.title, contains('receipt-id'));
      expect(details.reason, contains('وقتًا'));
      expect(details.reason, isNot(contains('private')));
      a.db.setOwnerUid('other');
      expect(pendingRecycleIssues(a.db), isEmpty);
      a.db.setOwnerUid('owner');
      server.timeout = false;
      await cloud.sync();
      expect(pendingRecycleIssues(a.db), isEmpty);
      expect(RecycledGroup.counts(a.db), {'expenses': 1});
      expect(
        a.db.query(
          "SELECT key FROM sync_meta WHERE key GLOB 'local.trash.attempt.*'",
        ),
        isEmpty,
      );
    },
  );
}
