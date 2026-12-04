/// R2 — لقطاتُ المال بين الأجهزة: A يرفع، B (نافذةٌ سريعة) ينزّل بلا جلبٍ خام،
/// الأرقامُ مطابقةٌ للقرش، البائدةُ لا تصل، والدالةُ الغائبةُ = السلوكُ القديم.
library;

import 'package:dental_clinic_flutter/data/sync/feature_flags.dart';
import 'package:dental_clinic_flutter/data/sync/money_coverage.dart';
import 'package:dental_clinic_flutter/data/sync/range_fetch.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:dental_clinic_flutter/features/finance/money_snapshot_sync.dart';
import 'package:dental_clinic_flutter/features/finance/money_snapshots.dart';
import 'package:flutter_test/flutter_test.dart';

import 'm164_sync_device.dart' show FakeServerBundle, SyncDevice;

String _ymd(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

final _now = DateTime.now();
DateTime _mo(int back) => DateTime(_now.year, _now.month - back, 10);
final _d1 = _ymd(_mo(9)), _d2 = _ymd(_mo(11)), _d3 = _ymd(_mo(13));
final _months = [_d1, _d2, _d3].map((d) => d.substring(0, 7)).toList()..sort();
// Fast bootstrap retains the current month: a nonempty clean parity witness.
final _recent = _ymd(_mo(0));
const num _pct = 40;

Future<void> _pushAll(SyncDevice d) async {
  for (var i = 0; i < 50; i++) {
    await d.engine.runCycle('push');
    if (d.engine.getEngineStatus().pending == 0) break;
  }
}

void _seed(SyncDevice a) {
  final r = a.repos;
  r.patients.upsertLocal({'id': 'pt1', 'name': 'سالم'});
  var n = 0;
  for (final d in [_d1, _d2, _d3]) {
    for (final clinic in ['ع1', 'ع2']) {
      n++;
      r.records.upsertLocal({'id': 'r$n', 'date': d, 'name': 'سالم', 'clinic': clinic, 'payment': n.isEven ? 'كاش' : 'تحويل', 'amount': 33.35 + n, 'service': 'حشو'});
    }
    r.prosthetics.upsertLocal({'id': 'p$d', 'date': d, 'name': 'سالم', 'clinic': 'ع1', 'total': 300.10, 'labCost': 100.05, 'paid': 150.20, 'payment': 'كاش'});
    r.expenses.upsertLocal({'id': 'e$d', 'date': d, 'category': 'مواد', 'amount': 12.34, 'payment': 'كاش'});
  }
  r.records.upsertLocal({'id': 'r_new', 'date': _recent, 'name': 'سالم', 'clinic': 'ع1', 'payment': 'كاش', 'amount': 100, 'service': 'حشو'});
  r.debts.upsertLocal({'id': 'd1', 'type': 'treatment', 'date': _d1, 'clinic': 'ع1', 'name': 'سالم', 'total': 200, 'paidAmount': 20.15, 'remaining': 179.85, 'status': 'partial', 'installments': [{'id': 'i1', 'amount': 20.15, 'date': _d1}]});
  r.records.upsertLocal({'id': 'r_dp', 'date': _d1, 'name': 'سالم', 'clinic': 'ع1', 'payment': 'كاش', 'amount': 20.15, 'isDebtPayment': 1, 'debtId': 'd1', 'service': 'دفعة دين'});
}

MoneySnapshotService _svcA(SyncDevice a) =>
    MoneySnapshotService(a.repos, buildOnServe: false, shadowSampleRate: 0);

MoneySnapshotService _svcB(SyncDevice b, FakeEntityRangeFetch f) =>
    MoneySnapshotService(b.repos,
        buildOnServe: false,
        shadowSampleRate: 0,
        rowsPresent: (m) => moneyCoverage(b.ctx, f, (first: m, last: m)).covered);

Future<FakeServerBundle> _bundle() async {
  final b = FakeServerBundle();
  _seed(b.a);
  await _pushAll(b.a);
  await b.a.sync();
  await b.a.sync();
  return b;
}

void main() {
  test('A يرفع، B ينزّل بلا جلبٍ خام ويطابق للقرش، والبائدةُ لا تصل', () async {
    final b = await _bundle();
    addTearDown(b.dispose);
    final svcA = _svcA(b.a);

    // A: الأشهرُ القديمةُ مرشّحةٌ ومستوفيةٌ ⇒ ترفعُها كلَّها.
    final up = await uploadMoneySnapshots(b.a.ctx, svcA, _months, _pct);
    expect(up.uploaded, _months);
    expect(b.server.snapshotStore.keys.where((k) => k.startsWith('*|')).length,
        _months.length);
    final truth = {for (final m in _months) m: svcA.computeLive(m, _pct).money};

    // B: جهازٌ جديدٌ بنافذةٍ سريعة.
    syncFlags.fastFirstSync = true;
    await b.b.sync();
    final fetch = FakeEntityRangeFetch(b.server);
    final svcB = _svcB(b.b, fetch);
    expect(b.b.repos.records.getAll().where((r) => '${(r as Map)['id']}' == 'r1'),
        isEmpty); // القديمُ غيرُ محلي
    for (final m in _months) {
      expect(svcB.serveMonth(m, _pct).source, MoneySource.needsFetch);
    }

    expect(await verifyServerCalcParity(b.b.ctx, svcB,
        [_recent.substring(0, 7)], _pct, isOwner: true), ServerCalcVerdict.trusted);
    final got = await downloadMoneySnapshots(b.b.ctx, svcB, _months, _pct);
    expect(got, _months.toSet());
    expect(fetch.calls, isEmpty); // 🔴 لا جلبَ خاماً
    for (final m in _months) {
      final s = svcB.serveMonth(m, _pct);
      expect(s.source, MoneySource.snapshot);
      expect(s.money!.diff(truth[m]!), isEmpty, reason: m); // للقرش
      expect(s.money!.clinics.length, truth[m]!.clinics.length);
    }
    expect(fetch.calls, isEmpty);

    // 🔴 شاهدٌ سلبي ١: نسخةُ حسابٍ خاطئة تُرفض.
    final bad = svcB.localRowsForUpload(_months.first, _pct)!;
    final wrongV = [
      for (final r in bad)
        ServerSnapshotRow(
            clinicKey: r.clinicKey,
            month: r.month,
            calcVersion: r.calcVersion + 1,
            fields: r.fields,
            usesFallback: r.usesFallback,
            doctorPct: r.doctorPct)
    ];
    svcB.markStale(month: _months.first);
    expect(svcB.acceptServerRows(_months.first, wrongV, _pct), isFalse);
    expect(svcB.readValid(_months.first, _pct), isNull);
    // …والصحيحةُ تُقبل.
    expect(svcB.acceptServerRows(_months.first, bad, _pct), isTrue);
    // شاهدٌ سلبي ٢: حقلٌ عُبث به يُكشف بالمقارنة بالحساب الكامل (للمقارنة أسنان).
    final tampered = MonthMoney(
        {...truth[_months.first]!.main, 'report/recCash': 1},
        truth[_months.first]!.clinics);
    expect(tampered.diff(truth[_months.first]!), isNotEmpty);
    // شاهدٌ سلبي ٣: بصمةٌ غيرُ مطابقة ⇒ الخادمُ يرفض ولا يكتب.
    final before = b.server.snapshotStore.length;
    final fps = await b.server.moneyMonthFingerprints([_months.first]);
    final okWrong = await b.server.upsertMoneySnapshots(
        expectedFp: '${fps!.single.fp}x', month: _months.first, rows: bad);
    expect(okWrong, isFalse);
    expect(b.server.snapshotStore.length, before);
  });

  test('صفٌّ تغيّر في شهرٍ قديم ⇒ لقطتُه بائدةٌ فلا تصل ويرجع الجلبُ الخام',
      () async {
    final b = await _bundle();
    addTearDown(b.dispose);
    final svcA = _svcA(b.a);
    await uploadMoneySnapshots(b.a.ctx, svcA, _months, _pct);

    // تعديلٌ على الخادم في أقدم شهر.
    final changed = _months.first;
    b.a.repos.records.upsertLocal({'id': 'r5', 'date': _d3, 'name': 'سالم', 'clinic': 'ع1', 'payment': 'كاش', 'amount': 999.99, 'service': 'حشو'});
    await _pushAll(b.a);

    syncFlags.fastFirstSync = true;
    await b.b.sync();
    final fetch = FakeEntityRangeFetch(b.server);
    final svcB = _svcB(b.b, fetch);
    expect(await verifyServerCalcParity(b.b.ctx, svcB,
        [_recent.substring(0, 7)], _pct, isOwner: true), ServerCalcVerdict.trusted);
    final got = await downloadMoneySnapshots(b.b.ctx, svcB, _months, _pct);
    expect(got.contains(changed), isFalse);
    expect(got.length, _months.length - 1);
    expect(svcB.serveMonth(changed, _pct).source, MoneySource.needsFetch);

    // الجلبُ الخام للشهر وحدَه، والرقمُ = حساب A الكامل بعد التعديل.
    final r = await ensureMoneyMonthsLoaded(
        b.b.ctx, fetch, (first: changed, last: changed));
    expect(r, RangeLoadResult.loaded);
    expect(fetch.calls, isNotEmpty);
    expect(fetch.calls.every((c) => c.from.startsWith(changed)), isTrue);
    final live = svcB.serveMonth(changed, _pct);
    expect(live.source, MoneySource.live);
    expect(live.money!.diff(svcA.computeLive(changed, _pct).money), isEmpty);
  });

  test('قاعدةُ الرفع: صفٌّ غيرُ مرفوع/غير مسحوب ⇒ لا رفع؛ عضوٌ ⇒ لا رفع',
      () async {
    final b = await _bundle();
    addTearDown(b.dispose);
    final svcA = _svcA(b.a);
    // صفٌّ محليٌّ متسخٌ في شهرٍ قديم ⇒ يُتخطّى ذلك الشهر.
    b.a.repos.records.upsertLocal({'id': 'r_dirty', 'date': _d2, 'name': 'سالم', 'clinic': 'ع1', 'payment': 'كاش', 'amount': 5, 'service': 'حشو'});
    final up = await uploadMoneySnapshots(b.a.ctx, svcA, _months, _pct);
    expect(up.uploaded.contains(_d2.substring(0, 7)), isFalse);
    expect(up.uploaded.length, _months.length - 1);

    // عضو (الخادم يرفض) ⇒ لا شيءَ يُخزَّن.
    b.server.snapshotStore.clear();
    await _pushAll(b.a);
    await b.a.sync();
    b.server.snapshotsCallerIsMember = true;
    final m = await uploadMoneySnapshots(b.a.ctx, svcA, _months, _pct);
    expect(m.uploaded, isEmpty);
    expect(b.server.snapshotStore, isEmpty);

    // المجدوِل: غيرُ المالك لا يسأل الخادمَ أصلاً.
    b.server.snapshotsCallerIsMember = false;
    final calls = b.server.fpCalls;
    final u = MoneySnapshotUploader(
        ctx: b.a.ctx,
        service: svcA,
        pct: () => _pct,
        isOwner: () => false,
        monthsProvider: () => _months);
    await u.run(force: true);
    expect(b.server.fpCalls, calls);
    // والمالكُ يرفع دفعاتٍ ≤ 6 وبحدّ زمني.
    final u2 = MoneySnapshotUploader(
        ctx: b.a.ctx,
        service: svcA,
        pct: () => _pct,
        isOwner: () => true,
        monthsProvider: () => _months);
    final r1 = await u2.run();
    expect(r1.uploaded.length, _months.length);
    final c2 = b.server.fpCalls;
    await u2.run(); // ضمن المهلة ⇒ لا نداء
    expect(b.server.fpCalls, c2);
  });

  test('الدوالُّ غائبةٌ على الخادم ⇒ السلوكُ كما اليوم', () async {
    final b = await _bundle();
    addTearDown(b.dispose);
    final svcA = _svcA(b.a);
    await uploadMoneySnapshots(b.a.ctx, svcA, _months, _pct);
    b.server.snapshotsMissing = true;
    final up = await uploadMoneySnapshots(b.a.ctx, svcA, _months, _pct);
    expect(up.uploaded, isEmpty);

    syncFlags.fastFirstSync = true;
    await b.b.sync();
    final fetch = FakeEntityRangeFetch(b.server);
    final svcB = _svcB(b.b, fetch);
    final got = await downloadMoneySnapshots(b.b.ctx, svcB, _months, _pct);
    expect(got, isEmpty);
    for (final m in _months) {
      expect(svcB.serveMonth(m, _pct).source, MoneySource.needsFetch);
    }
    // المسارُ القديمُ سليم: الجلبُ الخامُ يملأ والرقمُ حيّ.
    await ensureMoneyMonthsLoaded(
        b.b.ctx, fetch, (first: _months.first, last: _months.last));
    for (final m in _months) {
      final s = svcB.serveMonth(m, _pct);
      expect(s.source, MoneySource.live);
      expect(s.money!.diff(svcA.computeLive(m, _pct).money), isEmpty);
    }
  });
}
