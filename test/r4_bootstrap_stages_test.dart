/// R4 — التمهيدُ الأول على مرحلتين: الشهرُ الحاليّ أولاً (النواةُ جاهزة)،
/// ثم بقيّةُ الأشهر في الخلفية، والمؤشّرُ لا يُكتب إلا بعد المرحلة 2 وقيمتُه
/// `high_water` النداء الأول.
library;

import 'package:dental_clinic_flutter/data/sync/db_sync.dart'
    show getMetaValue;
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart';
import 'package:dental_clinic_flutter/data/sync/pull.dart'
    show cursorKey, mergePage;
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:dental_clinic_flutter/data/sync/window_bootstrap.dart';
import 'package:flutter_test/flutter_test.dart';

import 'm164_sync_device.dart' show FakeServerBundle, SyncDevice;

String _ymd(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

final _now = DateTime.now();
final _cur = _ymd(DateTime(_now.year, _now.month, 1));
final _m3 = _ymd(DateTime(_now.year, _now.month - 3, 10));
final _m6 = _ymd(DateTime(_now.year, _now.month - 6, 10));
final _old = _ymd(DateTime(_now.year - 2, _now.month, 10));
final _future = _ymd(_now.add(const Duration(days: 20)));

Future<void> _pushAll(SyncDevice d) async {
  for (var i = 0; i < 50; i++) {
    await d.engine.runCycle('push');
    if (d.engine.getEngineStatus().pending == 0) break;
  }
}

Map<String, Object?> _rec(String id, String date, num amount) => {
      'id': id, 'date': date, 'name': 'سالم', 'clinic': 'ع1',
      'payment': 'كاش', 'amount': amount, 'service': 'حشو'
    };

void _seed(SyncDevice a) {
  final r = a.repos;
  r.patients.upsertLocal({'id': 'pt1', 'name': 'سالم'});
  r.records.upsertLocal(_rec('r_cur', _cur, 10));
  r.records.upsertLocal(_rec('r_m3', _m3, 20));
  r.records.upsertLocal(_rec('r_m6', _m6, 30));
  r.records.upsertLocal(_rec('r_old', _old, 40));
  r.records.upsertLocal({..._rec('r_old_dp', _old, 20), 'isDebtPayment': 1, 'debtId': 'd_open'});
  r.debts.upsertLocal({'id': 'd_open', 'type': 'treatment', 'date': _old, 'clinic': 'ع1', 'name': 'قديم', 'total': 200, 'paidAmount': 20, 'remaining': 180, 'status': 'partial', 'installments': [{'id': 'i1', 'amount': 20, 'date': _old}]});
  r.debts.upsertLocal({'id': 'd_paid', 'type': 'treatment', 'date': _old, 'clinic': 'ع1', 'name': 'قديم', 'total': 100, 'paidAmount': 100, 'remaining': 0, 'status': 'paid', 'installments': [{'id': 'i2', 'amount': 100, 'date': _old}]});
  r.appointments.upsertLocal({'id': 'a_future', 'date': _future, 'name': 'سالم', 'time': '10:00'});
}

Set<String> _ids(SyncDevice d) => {
      for (final x in d.repos.records.getAll()) 'records:${(x as Map)['id']}',
      for (final x in d.repos.debts.getAll()) 'debts:${(x as Map)['id']}',
      for (final x in d.repos.appointments.getAll())
        'appointments:${(x as Map)['id']}',
      for (final x in d.repos.patients.getAll()) 'patients:${(x as Map)['id']}',
    };

Future<FakeServerBundle> _bundle() async {
  final b = FakeServerBundle();
  _seed(b.a);
  await _pushAll(b.a);
  syncFlags.fastFirstSync = true;
  b.server.bootstrapCalls.clear();
  return b;
}

/// المرجعُ: التمهيدُ القديمُ بمرحلةٍ واحدة (since = بداية النافذة).
Future<void> _legacySingleStage(SyncDevice d, FakeServerBundle b) async {
  final since = windowSince(_now);
  BootstrapCursor? after;
  int? hw;
  for (var i = 0; i < 1000; i++) {
    final pg = await b.server.bootstrapWindow(
      since: _ymd(since),
      apptSince: _ymd(_now.subtract(const Duration(days: 31))),
      after: after,
      highWater: hw,
    );
    hw ??= pg.highWater;
    if (pg.rows.isNotEmpty) mergePage(d.ctx, pg.rows);
    if (pg.next == null) break;
    after = pg.next;
  }
}

void main() {
  test('النواةُ جاهزةٌ بعد المرحلة 1: الشهرُ الحاليُّ فقط، بلا مؤشّر', () async {
    final b = await _bundle();
    addTearDown(b.dispose);
    final c = b.b;
    Set<String>? atCore;
    Object? curAtCore = 'unset';
    final prog = <BootstrapProgress>[];
    final n = await runWindowBootstrap(c.ctx, onProgress: (p) {
      prog.add(p);
      if (p.coreReady && atCore == null) {
        atCore = _ids(c);
        curAtCore = getMetaValue(c.db, cursorKey);
      }
    });
    expect(n, isNotNull);
    expect(atCore, isNotNull);
    expect(atCore, contains('records:r_cur'));
    expect(atCore, contains('appointments:a_future'));
    expect(atCore, contains('patients:pt1'));
    expect(atCore, contains('debts:d_open')); // ديونٌ مفتوحةٌ تبقى (الصحّة أولاً)
    expect(atCore, contains('records:r_old_dp'));
    expect(atCore, isNot(contains('records:r_m3')));
    expect(atCore, isNot(contains('records:r_m6')));
    expect(atCore, isNot(contains('records:r_old')));
    expect(curAtCore, isNull); // لا مؤشّر بعد المرحلة 1
    // بعد المرحلة 2
    final fin = _ids(c);
    expect(fin, containsAll(['records:r_m3', 'records:r_m6']));
    expect(fin, isNot(contains('records:r_old')));
    expect(int.parse('${getMetaValue(c.db, cursorKey)}'), greaterThan(0));
    // التقدّم
    expect(prog.first.stage, 1);
    expect(prog.last.done, isTrue);
    expect(prog.last.monthsDone, prog.last.monthsTotal);
    expect(prog.where((p) => p.coreReady).first.monthsDone, 1);
    expect(prog.any((p) => p.stage == 2), isTrue);
    // ثلاثُ مراحلَ بالتاريخ: since المرحلة 1 = أولُ الشهر الحاليّ.
    expect(b.server.bootstrapCalls.first.since, _cur);
    expect(b.server.bootstrapCalls.last.since, _ymd(windowSince(_now)));
    // المرحلة 2 تبدأ من records وتثبّت high_water النداء الأول.
    final firstHw = b.server.bootstrapCalls[1].highWater;
    expect(b.server.bootstrapCalls.last.highWater, firstHw);
  });

  test('الحالةُ النهائيةُ مطابقةٌ للتمهيد القديم (صفوفٌ/مؤشّر/فهرس/عتبة)', () async {
    final b1 = await _bundle();
    addTearDown(b1.dispose);
    await runWindowBootstrap(b1.b.ctx);
    final b2 = await _bundle();
    addTearDown(b2.dispose);
    await _legacySingleStage(b2.b, b2);
    expect(_ids(b1.b), _ids(b2.b));
    expect(getMetaValue(b1.b.db, cursorKey),
        '${(await b2.server.bootstrapWindow(since: _cur)).highWater}');
    expect(getMetaValue(b1.b.db, windowFloorKey), '${windowSince(_now).year.toString().padLeft(4, '0')}-${windowSince(_now).month.toString().padLeft(2, '0')}');
    expect(getMetaValue(b1.b.db, 'clinical.evicted.v1'), isNotNull);
  });

  test('صفٌّ كُتب على الخادم أثناء المرحلة 2 يصل بالسحب العادي (بلا فجوة)', () async {
    final b = await _bundle();
    addTearDown(b.dispose);
    final c = b.b;
    var wrote = false;
    await runWindowBootstrap(c.ctx, onProgress: (p) {
      if (p.coreReady && !wrote) {
        wrote = true;
        final src = b.server.rows['records']!['r_cur']!;
        // بلا latency ⇒ ينفَّذ تزامنياً.
        b.server.applyChanges([
          WireOp(
            opId: 'op_mid',
            entity: 'records',
            action: 'upsert',
            row: {
              ...src.payload,
              'id': 'r_mid',
              'amount': 77,
              '_hlc': '${DateTime.now().millisecondsSinceEpoch}:0:ZZ',
            },
            pushedHlc: '',
          )
        ]);
      }
    });
    expect(wrote, isTrue);
    expect(b.server.rows['records']!.containsKey('r_mid'), isTrue);
    await c.sync();
    expect(_ids(c), contains('records:r_mid'));
  });

  test('فشلٌ في المرحلة 2: لا مؤشّر ولا عتبة؛ الصفوفُ تبقى؛ إعادةٌ تنجح', () async {
    final b = await _bundle();
    addTearDown(b.dispose);
    final c = b.b;
    final n = await runWindowBootstrap(c.ctx, onProgress: (p) {
      if (p.coreReady && b.server.failBootstrap == 0) b.server.failBootstrap = 1;
    });
    expect(n, isNull);
    expect(getMetaValue(c.db, cursorKey), isNull);
    expect(getMetaValue(c.db, windowFloorKey), isNull);
    expect(_ids(c), contains('records:r_cur')); // صفوفُ المرحلة 1 باقية
    final n2 = await runWindowBootstrap(c.ctx);
    expect(n2, isNotNull);
    expect(int.parse('${getMetaValue(c.db, cursorKey)}'), greaterThan(0));
    expect(_ids(c), containsAll(['records:r_m3', 'records:r_m6']));
  });
}
