/// T1 — رفعُ اللقطات والأشهر عند الطلب: جهازٌ بنافذةٍ (الشهر الحالي والسابق)
/// يجلب شهراً قديماً خاماً ⇒ يرفعه ⇒ جهازٌ ثانٍ يأخذه من الخادم بلا جلبٍ خام.
library;

import 'package:dental_clinic_flutter/data/cloud/membership_transport.dart'
    show Membership;
import 'package:dental_clinic_flutter/data/sync/db_sync.dart'
    show getMetaValue, setMetaValue;
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart';
import 'package:dental_clinic_flutter/data/sync/local_window.dart';
import 'package:dental_clinic_flutter/data/sync/money_coverage.dart';
import 'package:dental_clinic_flutter/data/sync/range_fetch.dart';
import 'package:dental_clinic_flutter/data/sync/window_bootstrap.dart';
import 'package:dental_clinic_flutter/features/finance/money_snapshot_serving.dart'
    show snapshotUploadAllowed;
import 'package:dental_clinic_flutter/features/finance/money_snapshot_sync.dart';
import 'package:dental_clinic_flutter/features/finance/money_snapshots.dart';
import 'package:flutter_test/flutter_test.dart';

import 'm164_sync_device.dart' show FakeServerBundle, SyncDevice;

String _ymd(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

final _now = DateTime.now();
final _old = _ymd(DateTime(_now.year, _now.month - 9, 10));
final _oldM = _old.substring(0, 7);
final _cur = _ymd(DateTime(_now.year, _now.month, 1));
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
  r.records.upsertLocal({'id': 'r1', 'date': _old, 'name': 'سالم', 'clinic': 'ع1', 'payment': 'كاش', 'amount': 33.35, 'service': 'حشو'});
  r.records.upsertLocal({'id': 'r2', 'date': _old, 'name': 'سالم', 'clinic': 'ع2', 'payment': 'تحويل', 'amount': 44.45, 'service': 'حشو'});
  r.expenses.upsertLocal({'id': 'e1', 'date': _old, 'category': 'مواد', 'amount': 12.34, 'payment': 'كاش'});
  r.records.upsertLocal({'id': 'r_cur', 'date': _cur, 'name': 'سالم', 'clinic': 'ع1', 'payment': 'كاش', 'amount': 10, 'service': 'حشو'});
  r.debts.upsertLocal({'id': 'd_open', 'type': 'treatment', 'date': _old, 'clinic': 'ع1', 'name': 'سالم', 'total': 200, 'paidAmount': 20, 'remaining': 180, 'status': 'partial', 'installments': [{'id': 'i1', 'amount': 20, 'date': _old}]});
}

bool _has(SyncDevice d, String id) =>
    d.repos.records.getAll().any((x) => '${(x as Map)['id']}' == id);

MoneySnapshotService _svc(SyncDevice d, FakeEntityRangeFetch f) =>
    MoneySnapshotService(d.repos,
        buildOnServe: false,
        shadowSampleRate: 0,
        rowsPresent: (m) => moneyCoverage(d.ctx, f, (first: m, last: m)).covered);

Future<FakeServerBundle> _bundle() async {
  final b = FakeServerBundle();
  _seed(b.a);
  await _pushAll(b.a);
  syncFlags.fastFirstSync = true;
  return b;
}

void main() {
  test('أولُ دخول: الشهر الحالي والسابق (+ديونٌ مفتوحةٌ ومرتبطاتها)؛ القديمُ عند الطلب',
      () async {
    final b = await _bundle();
    addTearDown(b.dispose);
    await b.b.sync();
    final previous = _ymd(DateTime(_now.year, _now.month - 1, 1));
    expect(b.server.bootstrapCalls, isNotEmpty);
    expect(b.server.bootstrapCalls.every((c) => c.since == previous), isTrue);
    expect(_has(b.b, 'r_cur'), isTrue);
    expect(_has(b.b, 'r1'), isFalse);
    expect(b.b.repos.debts.getAll().any((x) => (x as Map)['id'] == 'd_open'),
        isTrue);
    final floor = previous.substring(0, 7);
    expect(getMetaValue(b.b.db, windowFloorKey), floor);
    final f = FakeEntityRangeFetch(b.server);
    expect(moneyCoverage(b.b.ctx, f, (first: _oldM, last: _oldM)).covered,
        isFalse);
    expect(moneyCoverage(b.b.ctx, f, (first: floor, last: floor)).covered,
        isTrue);
    // عند الطلب
    await ensureMoneyMonthsLoaded(b.b.ctx, f, (first: _oldM, last: _oldM));
    expect(_has(b.b, 'r1'), isTrue);
    expect(moneyCoverage(b.b.ctx, f, (first: _oldM, last: _oldM)).covered,
        isTrue);
  });

  test('جلبٌ عند الطلب ⇒ يُشطب الفهرسان ⇒ رفعٌ ⇒ الجهازُ الثاني بلا جلبٍ خام',
      () async {
    final b = await _bundle();
    addTearDown(b.dispose);
    await b.b.sync();
    final f = FakeEntityRangeFetch(b.server);
    final svc = _svc(b.b, f);
    // كما في الميدان: أشهرٌ أُخليت بقاعدة الستة تُوسَم في الفهرسين.
    setMetaValue(b.b.db, kWindowEvictedKey, '["$_oldM"]');
    expect(svc.monthIsEvicted(_oldM), isTrue);
    expect(windowEvictedMonths(b.b.db), contains(_oldM));

    var hook = <String>[];
    moneyMonthsFetchedHook = (m) => hook = m;
    addTearDown(() => moneyMonthsFetchedHook = null);
    final r = await ensureMoneyMonthsLoaded(
        b.b.ctx, f, (first: _oldM, last: _oldM));
    expect(r, RangeLoadResult.loaded);
    expect(hook, contains(_oldM)); // مُحفِّزُ الرفع القريب
    expect(f.calls, isNotEmpty);
    // الفهرسان نظيفان + مجلوب
    expect(windowEvictedMonths(b.b.db), isNot(contains(_oldM)));
    expect(getMetaValue(b.b.db, 'clinical.evicted.v1'),
        isNot(contains(_oldM)));
    expect(windowMonthFetched(b.b.db, 'records', _oldM), isTrue);
    expect(svc.monthIsEvicted(_oldM), isFalse);

    // 🔴 شاهدٌ سلبي: علامةٌ قديمةٌ + شهرٌ ناقصٌ فعلاً (صفٌّ مفقودٌ محلياً)
    // ⇒ العدُّ لا يطابق ⇒ لا شفاءَ ولا رفع.
    final saved = getMetaValue(b.b.db, 'window.evicted.v1');
    setMetaValue(b.b.db, 'window.evicted.v1', '["$_oldM"]');
    final gone = b.b.db.query('SELECT * FROM records WHERE id = ?', ['r2']).first;
    b.b.db.execute('DELETE FROM records WHERE id = ?', ['r2']);
    final skip = await uploadMoneySnapshots(b.b.ctx, svc, [_oldM], _pct);
    expect(skip.uploaded, isEmpty);
    expect(moneyUploadLastRunReasons.keys, contains('$_oldM:evicted'));
    expect(b.server.snapshotStore, isEmpty);
    // يُعاد الصفُّ كما كان (الشهرُ كاملٌ مجدداً).
    final cols = gone.keys.toList();
    b.b.db.execute(
        'INSERT INTO records(${cols.join(',')}) VALUES (${List.filled(cols.length, '?').join(',')})',
        [for (final k in cols) gone[k]]);

    // بلاغ 2026-10-23 (ترقية من 2439): العلامةُ القديمةُ باقيةٌ لكنّ الشهرَ كاملٌ
    // بالعدّ ⇒ يُشفى (تُشطب العلامة) ⇒ يُرفع.
    setMetaValue(b.b.db, 'window.evicted.v1', '["$_oldM"]');
    expect(svc.monthIsEvicted(_oldM), isTrue);
    // الرفعُ الفعليّ.
    final up = await uploadMoneySnapshots(b.b.ctx, svc, [_oldM], _pct);
    expect(up.uploaded, [_oldM]);
    expect(windowEvictedMonths(b.b.db), isNot(contains(_oldM)));
    expect('$saved'.isNotEmpty, isTrue);
    expect(b.server.snapshotStore.keys.any((k) => k.startsWith('*|')), isTrue);

    // جهازٌ ثانٍ جديد: من الخادم بلا جلبٍ خام.
    final c = SyncDevice('C', b.server);
    addTearDown(c.dispose);
    await c.sync();
    final fc = FakeEntityRangeFetch(b.server);
    final svcC = _svc(c, fc);
    expect(svcC.serveMonth(_oldM, _pct).source, MoneySource.needsFetch);
    expect(await verifyServerCalcParity(c.ctx, svcC,
        [_cur.substring(0, 7)], _pct, isOwner: true), ServerCalcVerdict.trusted);
    final got = await downloadMoneySnapshots(c.ctx, svcC, [_oldM], _pct);
    expect(got, {_oldM});
    expect(fc.calls, isEmpty);
    final s = svcC.serveMonth(_oldM, _pct);
    expect(s.source, MoneySource.snapshot);
    expect(s.money!.diff(svc.computeLive(_oldM, _pct).money), isEmpty);
  });

  test('المجلوبُ مثبَّتٌ 24 ساعةً ضدّ الإخلاء', () async {
    final b = await _bundle();
    addTearDown(b.dispose);
    await b.b.sync();
    final f = FakeEntityRangeFetch(b.server);
    await ensureMoneyMonthsLoaded(b.b.ctx, f, (first: _oldM, last: _oldM));
    expect(windowMonthFetched(b.b.db, 'records', _oldM), isTrue);
    // لا يُعاد إخلاؤه 24 ساعة (تثبيت)
    final pins = getMetaValue(b.b.db, kWindowPinnedKey);
    expect('$pins', contains('records|$_oldM'));
  });

  test('العضويةُ المجهولة ⇒ يُرفع؛ العضوُ المعروفُ ⇒ لا', () async {
    const owner = Membership(tenantId: 't', role: 'owner', clinics: [], active: true, leaseDays: 30, lastRenewedAt: null, epoch: 1, isOwner: true);
    const member = Membership(tenantId: 't', role: 'clinic', clinics: ['ع1'], active: true, leaseDays: 30, lastRenewedAt: null, epoch: 1, isOwner: false);
    expect(snapshotUploadAllowed(null), isTrue);
    expect(snapshotUploadAllowed(owner), isTrue);
    expect(snapshotUploadAllowed(member), isFalse);

    final b = await _bundle();
    addTearDown(b.dispose);
    await b.b.sync();
    final f = FakeEntityRangeFetch(b.server);
    final svc = _svc(b.b, f);
    await ensureMoneyMonthsLoaded(b.b.ctx, f, (first: _oldM, last: _oldM));
    for (final (m, expectUp) in [(null, true), (member, false)]) {
      b.server.snapshotStore.clear();
      final u = MoneySnapshotUploader(
          ctx: b.b.ctx,
          service: svc,
          pct: () => _pct,
          isOwner: () => snapshotUploadAllowed(m),
          monthsProvider: () => [_oldM]);
      final r = await u.run(force: true);
      expect(r.uploaded.isNotEmpty, expectUp);
      expect(b.server.snapshotStore.isNotEmpty, expectUp);
    }
  });
}
