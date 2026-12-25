/// S6 — المزامنةُ الأولى السريعة: نافذةُ 6 أشهر + مؤشّرٌ عند high_water +
/// الأشهرُ القديمة «بعيدة» في التغطية. شاهدٌ سلبيّ: بلا وسمِ الإخلاء/العتبة
/// يُعلَن الشهرُ القديمُ مغطّى زوراً (المؤشّرُ الموجبُ = «تاريخٌ كامل»).
library;

import 'package:dental_clinic_flutter/data/sync/db_sync.dart'
    show getMetaValue, setMetaValue;
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart';
import 'package:dental_clinic_flutter/data/sync/money_coverage.dart';
import 'package:dental_clinic_flutter/data/sync/pull.dart' show cursorKey;
import 'package:dental_clinic_flutter/data/sync/range_fetch.dart';
import 'package:dental_clinic_flutter/data/sync/window_bootstrap.dart';
import 'package:flutter_test/flutter_test.dart';

import 'm164_sync_device.dart' show FakeServerBundle, SyncDevice;

String _ymd(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
String _ym(DateTime d) => _ymd(d).substring(0, 7);

final _now = DateTime.now();
final _recent = _ymd(DateTime(_now.year, _now.month, 1));
final _old = _ymd(DateTime(_now.year - 2, _now.month, 10));
final _oldMonth = _old.substring(0, 7);
final _future = _ymd(_now.add(const Duration(days: 20)));

Future<void> _pushAll(SyncDevice d) async {
  for (var i = 0; i < 50; i++) {
    await d.engine.runCycle('push');
    if (d.engine.getEngineStatus().pending == 0) break;
  }
}

void _seed(SyncDevice a) {
  final r = a.repos;
  r.patients.upsertLocal({'id': 'pt1', 'name': 'سالم'});
  r.patients.upsertLocal({'id': 'pt2', 'name': 'قديم'});
  r.records.upsertLocal({'id': 'r_new', 'date': _recent, 'name': 'سالم', 'clinic': 'ع1', 'payment': 'كاش', 'amount': 100, 'service': 'حشو'});
  r.records.upsertLocal({'id': 'r_old', 'date': _old, 'name': 'قديم', 'clinic': 'ع1', 'payment': 'كاش', 'amount': 50, 'service': 'حشو'});
  r.records.upsertLocal({'id': 'r_old_dp', 'date': _old, 'name': 'قديم', 'clinic': 'ع1', 'payment': 'كاش', 'amount': 20, 'isDebtPayment': 1, 'debtId': 'd_open', 'service': 'دفعة دين'});
  r.debts.upsertLocal({'id': 'd_open', 'type': 'treatment', 'date': _old, 'clinic': 'ع1', 'name': 'قديم', 'total': 200, 'paidAmount': 20, 'remaining': 180, 'status': 'partial', 'installments': [{'id': 'i1', 'amount': 20, 'date': _old}]});
  r.debts.upsertLocal({'id': 'd_paid', 'type': 'treatment', 'date': _old, 'clinic': 'ع1', 'name': 'قديم', 'total': 100, 'paidAmount': 100, 'remaining': 0, 'status': 'paid', 'installments': [{'id': 'i2', 'amount': 100, 'date': _old}]});
  r.appointments.upsertLocal({'id': 'a_future', 'date': _future, 'name': 'سالم', 'time': '10:00'});
}

bool _has(SyncDevice d, String ent, String id) {
  final rows = switch (ent) {
    'records' => d.repos.records.getAll(),
    'debts' => d.repos.debts.getAll(),
    'appointments' => d.repos.appointments.getAll(),
    _ => d.repos.patients.getAll(),
  };
  return rows.any((x) => '${(x as Map)['id']}' == id);
}

Future<FakeServerBundle> _bundle() async {
  final b = FakeServerBundle();
  _seed(b.a);
  await _pushAll(b.a); // A يرفع بلا نافذة
  syncFlags.fastFirstSync = true;
  b.server.bootstrapCalls.clear();
  return b;
}

MoneyMonths get _oldOnly => (first: _oldMonth, last: _oldMonth);

void main() {
  test('جهازٌ جديد: النافذةُ فقط + المؤشّرُ عند high_water + الأشهرُ القديمة بعيدة',
      () async {
    final b = await _bundle();
    addTearDown(b.dispose);
    final c = b.b;
    await c.sync();
    expect(b.server.bootstrapCalls, isNotEmpty);
    expect(_has(c, 'records', 'r_new'), isTrue);
    expect(_has(c, 'appointments', 'a_future'), isTrue);
    expect(_has(c, 'patients', 'pt1'), isTrue);
    expect(_has(c, 'patients', 'pt2'), isTrue); // سجلّ المرضى كاملاً
    expect(_has(c, 'debts', 'd_open'), isTrue); // دينٌ مفتوحٌ قديم
    expect(_has(c, 'records', 'r_old_dp'), isTrue); // مرتبطٌ به
    expect(_has(c, 'records', 'r_old'), isFalse);
    expect(_has(c, 'debts', 'd_paid'), isFalse);
    final cur = int.parse('${getMetaValue(c.db, cursorKey)}');
    expect(cur, greaterThan(0));

    // صفٌّ كُتب على الخادم بعد التمهيد يصل بالسحب العادي.
    b.a.repos.records.upsertLocal({'id': 'r_after', 'date': _recent, 'name': 'سالم', 'clinic': 'ع1', 'payment': 'كاش', 'amount': 7, 'service': 'حشو'});
    await _pushAll(b.a);
    await c.sync();
    expect(_has(c, 'records', 'r_after'), isTrue);
    expect(_has(c, 'records', 'r_old'), isFalse); // لم يُسحب التاريخُ كلُّه

    // التغطية: الشهرُ القديمُ «يحتاج جلباً» لا ناقصٌ مُعلَن مكتملاً.
    final fetch = FakeEntityRangeFetch(b.server);
    expect(hasFullHistory(c.ctx), isTrue);
    final old = moneyCoverage(c.ctx, fetch, _oldOnly);
    expect(old.covered, isFalse);
    expect(old.missing, contains('records|$_oldMonth'));
    // شهرٌ داخل النافذة مغطّى.
    final rm = _recent.substring(0, 7);
    expect(moneyCoverage(c.ctx, fetch, (first: rm, last: rm)).covered, isTrue);
    // شهرٌ أقدمُ من نطاق الفهرس يُغطّيه حدُّ النافذة.
    final ancient = _ym(DateTime(_now.year - 9, 1, 1));
    expect(moneyCoverage(c.ctx, fetch, (first: ancient, last: ancient)).covered,
        isFalse);

    // 🔴 شاهدٌ سلبي: بلا الوسمين يُعلَن الشهرُ القديمُ مغطّى (زوراً).
    setMetaValue(c.db, 'clinical.evicted.v1', '[]');
    setMetaValue(c.db, windowFloorKey, '');
    expect(moneyCoverage(c.ctx, fetch, _oldOnly).covered, isTrue);
  });

  test('fast bootstrap certifies current income month without downloading unrelated old visits', () async {
    final b=FakeServerBundle();
    addTearDown(b.dispose);
    _seed(b.a);
    b.a.repos.records.upsertLocal({
      'id':'anal-old-income','date':_old,'incomeDate':_recent,
      'clinic':'ع1','isAnalysis':true,'payment':'كاش','amount':12.15,
    });
    await _pushAll(b.a);
    syncFlags.fastFirstSync=true;
    await b.b.sync();
    final rm=_recent.substring(0,7);
    final current=(first:rm,last:rm);
    final fetch=FakeEntityRangeFetch(b.server);
    expect(_has(b.b,'records','anal-old-income'),isTrue);
    expect(_has(b.b,'records','r_old'),isFalse);
    expect(b.server.bootIncomeCalls,[rm]);
    expect(moneyCoverage(b.b.ctx,fetch,current).covered,isTrue);
    await ensureMoneyMonthsLoaded(b.b.ctx,fetch,current);
    expect(fetch.incomeCalls,isEmpty);
    expect(fetch.calls,isEmpty);
    // Removing old eviction markers on a later scoped read does not discard
    // the already-verified current-month income proof.
    await ensureMoneyMonthsLoaded(b.b.ctx,fetch,_oldOnly);
    expect(moneyCoverage(b.b.ctx,fetch,current).covered,isTrue);
  });

  test('الدالةُ غائبة ⇒ سحبٌ كاملٌ كما كان (والجلسةُ تتذكّر)', () async {
    final b = await _bundle();
    addTearDown(b.dispose);
    b.server.bootstrapMissing = true;
    await b.b.sync();
    expect(_has(b.b, 'records', 'r_old'), isTrue);
    expect(_has(b.b, 'debts', 'd_paid'), isTrue);
    expect(hasFullHistory(b.b.ctx), isTrue);
    expect(getMetaValue(b.b.db, windowFloorKey), isNull);
    expect(moneyCoverage(b.b.ctx, FakeEntityRangeFetch(b.server), _oldOnly).covered,
        isTrue);
    expect(b.server.bootstrapCalls.length, 1);
  });

  test('العلمُ مطفأ ⇒ لا نداءَ للنافذة', () async {
    final b = await _bundle();
    addTearDown(b.dispose);
    syncFlags.fastFirstSync = false;
    await b.b.sync();
    expect(b.server.bootstrapCalls, isEmpty);
    expect(_has(b.b, 'records', 'r_old'), isTrue);
  });

  test('فشلٌ في المنتصف: لا مؤشّر؛ إعادةٌ تنجح؛ فشلان ⇒ سحبٌ كامل', () async {
    final b = await _bundle();
    addTearDown(b.dispose);
    b.server.failBootstrap = 1;
    final n = await runWindowBootstrap(b.b.ctx);
    expect(n, isNull);
    expect(getMetaValue(b.b.db, cursorKey), isNull);
    expect(getMetaValue(b.b.db, windowFloorKey), isNull);
    final n2 = await runWindowBootstrap(b.b.ctx);
    expect(n2, isNotNull);
    expect(int.parse('${getMetaValue(b.b.db, cursorKey)}'), greaterThan(0));

    final b2 = await _bundle();
    addTearDown(b2.dispose);
    b2.server.failBootstrap = 5;
    await runWindowBootstrap(b2.b.ctx);
    await runWindowBootstrap(b2.b.ctx);
    expect(await runWindowBootstrap(b2.b.ctx), isNull); // تجاوز الحدّ
    final calls = b2.server.bootstrapCalls.length;
    await b2.b.sync(); // سحبٌ كاملٌ
    expect(b2.server.bootstrapCalls.length, calls);
    expect(_has(b2.b, 'records', 'r_old'), isTrue);
  });
}
