/// S1 — سلامةُ رفع لقطات المال: ديونٌ ناقصة، تحاليلُ incomeDate، تقطيعُ ≤36،
/// وحفظُ بصمات ما رُفع.
library;

import 'package:dental_clinic_flutter/data/sync/db_sync.dart'
    show getMetaValue, setMetaValue;
import 'package:dental_clinic_flutter/features/finance/money_snapshot_serving.dart'
    show localOldMoneyMonths;
import 'package:dental_clinic_flutter/features/finance/money_snapshot_sync.dart';
import 'package:dental_clinic_flutter/features/finance/money_snapshots.dart';
import 'package:flutter_test/flutter_test.dart';

import 'm164_sync_device.dart' show FakeServerBundle, SyncDevice;

String _ymd(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

final _now = DateTime.now();
DateTime _mo(int back) => DateTime(_now.year, _now.month - back, 10);
final _d1 = _ymd(_mo(9)), _d2 = _ymd(_mo(11));
final _m1 = _d1.substring(0, 7), _m2 = _d2.substring(0, 7);
const num _pct = 40;

Future<void> _pushAll(SyncDevice d) async {
  for (var i = 0; i < 50; i++) {
    await d.engine.runCycle('push');
    if (d.engine.getEngineStatus().pending == 0) break;
  }
}

MoneySnapshotService _svc(SyncDevice a) =>
    MoneySnapshotService(a.repos, buildOnServe: false, shadowSampleRate: 0);

Future<FakeServerBundle> _bundle(void Function(SyncDevice a) seed) async {
  final b = FakeServerBundle();
  final r = b.a.repos;
  r.patients.upsertLocal({'id': 'pt1', 'name': 'سالم'});
  for (final d in [_d1, _d2]) {
    r.records.upsertLocal({'id': 'r$d', 'date': d, 'name': 'سالم', 'clinic': 'ع1', 'payment': 'كاش', 'amount': 33.35, 'service': 'حشو'});
  }
  seed(b.a);
  await _pushAll(b.a);
  await b.a.sync();
  await b.a.sync();
  return b;
}

void main() {
  test('أساسٌ: بلا مشاكل يُرفع الشهران', () async {
    final b = await _bundle((_) {});
    addTearDown(b.dispose);
    final up = await uploadMoneySnapshots(b.a.ctx, _svc(b.a), [_m1, _m2], _pct);
    expect(up.uploaded, [_m2, _m1]..sort());
  });

  test('دينٌ ناقصٌ محلياً ⇒ لا رفعَ لشهر دفعته (شاهدٌ سالب) والآخرُ يُرفع',
      () async {
    final b = await _bundle((a) {
      a.repos.debts.upsertLocal({'id': 'dX', 'type': 'prosthetic', 'date': _d1, 'clinic': 'ع1', 'name': 'سالم', 'total': 200, 'paidAmount': 20, 'remaining': 180, 'status': 'partial', 'installments': [{'id': 'i1', 'amount': 20, 'date': _d1}]});
      a.repos.records.upsertLocal({'id': 'rdp', 'date': _d1, 'name': 'سالم', 'clinic': 'ع1', 'payment': 'كاش', 'amount': 20, 'isDebtPayment': 1, 'debtId': 'dX', 'service': 'دفعة دين'});
    });
    addTearDown(b.dispose);
    final svc = _svc(b.a);
    // شاهدٌ موجب: والدينُ حاضرٌ يُرفع الشهران.
    final ok = await uploadMoneySnapshots(b.a.ctx, svc, [_m1, _m2], _pct);
    expect(ok.uploaded, contains(_m1));
    // الآن نُفرغ ما رُفع ونحذف الدينَ محلياً حذفاً فيزيائياً.
    b.server.snapshotStore.clear();
    setMetaValue(b.a.ctx.db, kSnapshotUploadedKey, '{}');
    b.a.repos.db.execute('DELETE FROM debts WHERE id = ?', ['dX']);
    expect(b.a.repos.db.queryFirst('SELECT 1 x FROM debts WHERE id = ?', ['dX']), isNull);
    final up = await uploadMoneySnapshots(b.a.ctx, svc, [_m1, _m2], _pct);
    expect(up.uploaded, isNot(contains(_m1)));
    expect(up.uploaded, contains(_m2));
    expect(up.skipped, greaterThan(0));
  });

  test('تحليلٌ incomeDate في الشهر وتاريخُه في شهرٍ غير محلي ⇒ لا رفع', () async {
    final far = _ymd(_mo(20));
    final b = await _bundle((a) {
      a.repos.records.upsertLocal({'id': 'an1', 'date': far, 'incomeDate': _d1, 'name': 'سالم', 'clinic': 'ع1', 'payment': 'كاش', 'amount': 50, 'service': 'تحليل'});
    });
    addTearDown(b.dispose);
    final svc = MoneySnapshotService(b.a.repos,
        buildOnServe: false,
        shadowSampleRate: 0,
        rowsPresent: (m) => m != far.substring(0, 7));
    final up = await uploadMoneySnapshots(b.a.ctx, svc, [_m1, _m2], _pct);
    expect(up.uploaded, isNot(contains(_m1)), reason: 'شهرُ التاريخ غيرُ محلي');
    // شاهدٌ موجب: لو كان محلياً لرُفع.
    final svc2 = _svc(b.a);
    final up2 = await uploadMoneySnapshots(b.a.ctx, svc2, [_m1, _m2], _pct);
    expect(up2.uploaded, contains(_m1));
  });

  test('تقطيعُ البصمات ≤36 شهراً + حفظُ ما رُفع بين الجلسات', () async {
    final b = await _bundle((_) {});
    addTearDown(b.dispose);
    final many = <String>[
      for (var i = 8; i < 8 + 45; i++) _ymd(_mo(i)).substring(0, 7),
    ];
    final svc = _svc(b.a);
    final r1 = await uploadMoneySnapshots(b.a.ctx, svc, many, _pct, maxMonths: 100);
    expect(b.server.maxSnapshotMonthsPerCall, lessThanOrEqualTo(36));
    expect(b.server.maxSnapshotMonthsPerCall, greaterThan(0));
    expect(r1.uploaded, containsAll([_m1, _m2]));
    expect(getMetaValue(b.a.ctx.db, kSnapshotUploadedKey), isNotNull);
    // جلسةٌ جديدة: لا يُعاد رفعُ ما رُفع بالبصمة نفسها.
    final r2 = await uploadMoneySnapshots(b.a.ctx, _svc(b.a), many, _pct, maxMonths: 100);
    expect(r2.uploaded, isEmpty);
    // شاهدٌ سالب: حذفُ لقطات الخادم ⇒ يُعاد الرفع.
    b.server.snapshotStore.clear();
    final r3 = await uploadMoneySnapshots(b.a.ctx, _svc(b.a), many, _pct, maxMonths: 100);
    expect(r3.uploaded, containsAll([_m1, _m2]));
  });

  test('localOldMoneyMonths (قفزٌ فهرسيّ) = DISTINCT القديم', () async {
    final b = await _bundle((_) {});
    addTearDown(b.dispose);
    final svc = _svc(b.a);
    expect(localOldMoneyMonths(b.a.repos.db, svc), [_m2, _m1]..sort());
  });
}
