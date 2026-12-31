import 'dart:convert';
import 'dart:io';
import 'package:dental_clinic_flutter/data/audit/recycle_bin.dart';
import 'package:dental_clinic_flutter/data/cloud/supabase_transport.dart';
import 'package:dental_clinic_flutter/data/sync/db_sync.dart';
import 'package:dental_clinic_flutter/data/sync/push.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:dental_clinic_flutter/features/auth/account_cleaner.dart';
import 'package:dental_clinic_flutter/features/expenses/withdrawal.dart';
import 'package:dental_clinic_flutter/features/finance/extra_revenue.dart';
import 'package:dental_clinic_flutter/features/records/home_logic.dart';
import 'package:flutter_test/flutter_test.dart';
import 'helpers/fake_sync_server.dart';
import 'm2b_sync_engine_test.dart' show Device;

class _Replica extends FakeSyncServer implements RecycleApi {
  final history = <Map<String, Object?>>[];
  bool reject = false;
  bool refuseRestore = false;
  @override
  Future<List<ApplyAck>> applyChanges(List<WireOp> ops) async {
    if (reject && ops.any((op) => op.row['name'] == 'invalid')) {
      throw TransportException(
        'invalid field: confidential',
        statusCode: 400,
        code: '22001',
      );
    }
    return super.applyChanges(ops);
  }

  @override
  Future<Object?> recycle(Map<String, Object?> request) async {
    expect(request['actor'], 'a');
    final key = request['key'];
    void change(String state) => history.add({
      'state': state,
      'group_id': key,
      'revision': history.length + 1,
      'manifest': request['manifest'],
    });
    switch (request['action']) {
      case 'changes':
        return history.skip(request['after'] as int).toList();
      case 'publish':
        change('open');
        return 'open';
      case 'purge':
        change('purged');
        return 'purged';
      case 'restore':
        if (refuseRestore) return 'changed';
        change('restored');
        final ops = (request['ops'] as List).cast<Map>();
        return {
          'results': [
            for (final op in ops)
              {
                'op_id': op['op_id'],
                'id': op['row']['id'],
                'applied': true,
                'server_seq': 100,
              },
          ],
        };
      default:
        return true;
    }
  }
}

void main() {
  late _Replica api;
  late Device a, b;
  setUp(() {
    api = _Replica();
    a = Device('primary', api);
    b = Device('secondary', api);
    a.db.setOwnerUid('a');
    b.db.setOwnerUid('a');
  });
  tearDown(() {
    a.dispose();
    b.dispose();
  });
  test(
    'cent boundary, debt and one treasury entry per salary withdrawal',
    () async {
      final r = a.repos;
      r.employees.upsertLocal({
        'id': 'e',
        'name': 'Test',
        'active': 1,
        'base_salary': 100,
        'created_at': '2026-12-01',
      });
      bool draw(double v) => saveWithdrawal(
        r,
        employeeId: 'e',
        date: '2026-12-12',
        amount: v,
        payment: 'كاش',
        note: '',
      );
      expect(draw(99.99), isFalse);
      expect(
        () => draw(.02),
        throwsA(
          isA<WithdrawalDenied>().having(
            (e) => RegExp('[0-9]').hasMatch(e.message),
            'leaks balance',
            false,
          ),
        ),
      );
      expect(draw(.01), isFalse);
      expect(
        () => draw(.01),
        throwsA(
          isA<WithdrawalDenied>().having(
            (e) => e.message,
            'exhausted',
            contains('بالكامل'),
          ),
        ),
      );
      r.settings.set('app.config', {'salaryOverdraft': true});
      expect(draw(2.25), isTrue);
      expect(r.expenses.salaryWithdrawalsAll('e').count, 3);
      expect(r.expenses.monthExpenseTotals('2026-12').total, 102.25);
      expect(
        salaryView(r, false, '2026-12', r.employees.getById('e')!).remaining,
        -2.25,
      );
      await a.sync();
      await b.sync();
      await a.sync();
      expect(b.repos.expenses.monthExpenseTotals('2026-12').cash, 102.25);
      expect(
        (b.repos.settings.get('app.config') as Map)['salaryOverdraft'],
        true,
      );
      r.employees.setActive('e', false);
      expect(() => draw(1), throwsA(isA<WithdrawalDenied>()));
    },
  );
  test(
    'receipt classes are independent of rename, archival and price changes',
    () async {
      const type = RevenueType('x', 'OPG', 20, true);
      final config = withRevenueType({}, type);
      a.repos.settings.set('app.config', config);
      await a.sync();
      await b.sync();
      a.repos.settings.set(
        'app.config',
        withRevenueType(config, type.status(false, remove: true)),
        configBase: config,
      );
      await a.sync();
      await b.sync();
      expect(
        revenueTypes(b.repos.settings.assembledConfig()).containsKey('x'),
        isFalse,
      );
      final rows = todayLedgerRows(
        [
          for (final kind in ['pharmacy', 'imaging', 'analysis'])
            {
              'isAnalysis': 1,
              'extraRevenueKind': kind,
              'id': kind,
              'date': '2026-12-12',
              'amount': 20,
              'analysisName': kind,
              'extraRevenueTypeId': kind,
            },
        ],
        [],
        [],
        day: '2026-12-12',
      );
      expect(
        filterLedgerRows(rows, revenueGroups: {revenueFilters[1]}).single.id,
        'pharmacy',
      );
      expect(
        filterLedgerRows(
          rows,
          revenueGroups: {revenueFilters[0], revenueFilters[1]},
        ).length,
        2,
      );
      expect(rows.length, 3);
    },
  );
  test(
    'rejected revision retains reason locally, other writes resolve and edit self-heals',
    () async {
      api.reject = true;
      a.repos.patients.upsertLocal({'id': 'a', 'name': 'invalid'});
      a.repos.patients.upsertLocal({'id': 'b', 'name': 'ok'});
      for (var i = 0; i < maxAttempts; i++) {
        await expectLater(pushOnce(a.ctx), throwsA(isA<TransportException>()));
      }
      expect(getQuarantinedCount(a.ctx), 1);
      expect((await pushOnce(a.ctx)).pushed, 1);
      final issue = syncIssues(a.db).single;
      expect(issue.last, isNotNull);
      expect(issue.title, contains('#a'));
      expect(issue.reason, contains('حقوله'));
      expect(getMetaValue(a.db, issueKey), isNot(contains('confidential')));
      a.repos.patients.upsertLocal({'id': 'a', 'name': 'fixed'});
      expect((await pushOnce(a.ctx)).pushed, 1);
      expect(syncIssues(a.db), isEmpty);
      expect(getQuarantinedCount(a.ctx), 0);
    },
  );
  test(
    'outbox survives a different login, including its HLC, image files and draft',
    () {
      final db = a.db;
      a.repos.patients.upsertLocal({'id': 'p', 'name': 'synthetic'});
      final hlc = getRowRaw(db, 'patients', 'p')!['_hlc'];
      writeMetaValue(db, signOutOwnerKey, 'a', 'a');
      writeMetaValue(db, 'local.form.v1.test', 'draft', 'a');
      db.execute(
        "insert into pending_uploads(id,file_key) values('1','photo')",
      );
      final images = Directory('${a.tmp.path}/xray_images')..createSync();
      final file = File('${images.path}/photo.jpg')
        ..writeAsBytesSync([1, 2, 3]);
      parkSignedOutWork(db, 'a', a.tmp.path);
      expect(wipeAccountLocalData(db, dataDir: a.tmp.path).clean, isTrue);
      db.setOwnerUid('b');
      resumeSignedOutWork(db, 'b', a.tmp.path);
      expect(countAccountPending(db).isClean, isTrue);
      expect(getMetaValue(db, 'local.form.v1.test'), isNull);
      expect(file.existsSync(), isFalse);
      expect(() => resumeSignedOutWork(db, 'a', a.tmp.path), throwsStateError);
      db.setOwnerUid('a');
      resumeSignedOutWork(db, 'a', a.tmp.path);
      expect(getRowRaw(db, 'patients', 'p')!['_hlc'], hlc);
      expect(getMetaValue(db, 'local.form.v1.test'), 'draft');
      expect(file.readAsBytesSync(), [1, 2, 3]);
      expect(countAccountPending(db).uploads, 1);
      expect(getPendingCount(a.ctx), 1);
    },
  );
  test(
    'second device without tombstones restores an atomic group exactly once',
    () async {
      a.repos.expenses.upsertLocal({
        'id': 'cost',
        'title': 'tools',
        'amount': 26.25,
        'date': '2026-11-01',
        'category': 'other',
      });
      await pushOnce(a.ctx);
      recycleSingle(a.repos.expenses, 'cost');
      expect(hasPendingTrash(a.db), isTrue);
      await pushOnce(a.ctx);
      final primary = RecycleCloud(a.ctx, api),
          secondary = RecycleCloud(b.ctx, api);
      await primary.sync();
      await secondary.sync();
      expect(hasPendingTrash(a.db), isFalse);
      final item = RecycledGroup.page(b.db).single;
      expect(item.preview(b.repos)?['title'], 'tools');
      api.refuseRestore = true;
      await expectLater(
        secondary.restore(item, allowed: () => true),
        throwsStateError,
      );
      expect(b.repos.expenses.monthTotal('2026-11'), 0);
      expect(RecycledGroup.page(b.db), hasLength(1));
      api.refuseRestore = false;
      await secondary.restore(item, allowed: () => true);
      expect(b.repos.expenses.monthTotal('2026-11'), 26.25);
      expect(getPendingCount(b.ctx), 0);
      expect(RecycledGroup.page(b.db), isEmpty);
      await primary.sync();
      expect(RecycledGroup.page(a.db), isEmpty);
      expect(jsonEncode(api.history.last), contains('restored'));
    },
  );
  test(
    'manual retention then expiry drops recovery only and retains dirty tombstone',
    () {
      a.repos.expenses.upsertLocal({
        'id': 'x',
        'date': '2026-12-02',
        'amount': 11,
      });
      recycleSingle(a.repos.expenses, 'x');
      final now = DateTime.now().add(const Duration(days: 40));
      expireLocalTrash(a.repos, now: now);
      expect(RecycledGroup.page(a.db), hasLength(1));
      a.repos.settings.set('app.config', {'trashRetentionDays': 30});
      expireLocalTrash(a.repos, now: now);
      expect(RecycledGroup.page(a.db), isEmpty);
      expect(getRowRaw(a.db, 'expenses', 'x')!['_deleted'], 1);
    },
  );
}
