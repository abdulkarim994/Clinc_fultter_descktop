/// H5 — المُخلي التلقائي للنافذة المحلية: ما يُخلى وما لا يُخلى أبداً، لقطةٌ
/// مطابقةٌ للقرش قبل الحذف، مفتاحُ الإطفاء في منتصف التشغيل، وشواهدُ سالبة.
library;

import 'dart:convert';

import 'package:dental_clinic_flutter/data/sync/local_window.dart';
import 'package:dental_clinic_flutter/data/sync/cold_history_cache.dart';
import 'package:dental_clinic_flutter/data/sync/db_sync.dart' show getMetaValue,setMetaValue;
import 'package:dental_clinic_flutter/data/sync/space_maintenance.dart'
    show evictedIndex;
import 'package:dental_clinic_flutter/features/finance/money_snapshots.dart';
import 'package:flutter_test/flutter_test.dart';

import 'finance/money_fingerprint.dart';
import 'finance/money_snapshot_support.dart';

final DateTime _now = DateTime(2031, 1, 15, 12); // نافذة: من 2030-07
const _old = ['2030-01', '2030-02'];
const _recent = '2030-10';
const _all = ['2030-01', '2030-02', '2030-10'];

class _Rig {
  _Rig(this.g);
  final GenDb g;
  // الإخلاءُ مطفأٌ افتراضياً — الاختبارُ يشغّله صراحةً.
  final cfg = <String, Object?>{'localWindow': true};
  bool syncOk = true;
  int pending = 0;
  bool fullHist = true;
  late String dirtyId, linkedRec, openPay, paidPay, openDebtId, paidDebtId;
  late String dirtyPros;
  int oldBefore = 0;
  int totalOldLeft() => _old.fold<int>(0, (a, m) => a + count('records', m));

  LocalWindowEvictor evictor({int chunk = 500, void Function(String, String)? hook}) =>
      LocalWindowEvictor(
        g.repos,
        snapshots: MoneySnapshotPortAdapter.factoryFor(g.repos),
        config: () => cfg,
        lastSyncOk: () => syncOk,
        pendingPush: () => pending,
        fullHistory: () => fullHist,
        now: () => _now,
        bootAt: _now.subtract(const Duration(minutes: 10)),
        chunk: chunk,
        beforeChunk: hook,
      );

  int count(String t, String month, {bool all = false}) =>
      (g.db.query("SELECT COUNT(*) c FROM $t WHERE substr(date,1,7)=? "
              '${all ? '' : 'AND _deleted=0'}', [month]).first['c'] as num)
          .toInt();

  bool has(String t, String id) =>
      g.db.query('SELECT 1 FROM $t WHERE id=?', [id]).isNotEmpty;

  /// الشاهدُ: كلُّ المحميِّ ما زال موجوداً.
  bool protectedIntact() =>
      has('records', dirtyId) &&
      has('prosthetics', dirtyPros) &&
      has('records', linkedRec) &&
      has('records', openPay) &&
      has('debts', openDebtId) &&
      has('debts', paidDebtId);
}

_Rig _build() {
  final g = GenDb.open();
  final rig = _Rig(g);
  final gen = RowGen(11);
  for (final m in [..._old, _recent]) {
    for (var i = 0; i < 7; i++) {
      g.repos.records.upsert(gen.visit(gen.day(m)));
    }
    for (var i = 0; i < 3; i++) {
      g.repos.prosthetics.upsert(gen.pros(gen.day(m)));
    }
    g.repos.expenses.upsert(gen.expense(gen.day(m)));
  }
  // دينٌ مفتوحٌ (قسطٌ جزئيٌّ فقط) في 2030-01 + سجلٌّ مرتبطٌ + دفعة.
  final linked = gen.visit('2030-01-05');
  rig.linkedRec = '${linked['id']}';
  g.repos.records.upsert(linked);
  final open = gen.debt('2030-01-05', type: 'regular');
  open['total'] = 500;
  open['totalAmount'] = 500;
  open['total_amount'] = 500;
  open['recordId'] = rig.linkedRec;
  rig.openDebtId = '${open['id']}';
  final pay1 = gen.debtPayment(open, '2030-02-03', 100);
  rig.openPay = '${pay1['id']}';
  g.repos.records.upsert(pay1);
  open['installments'] = [
    {'amount': 100, 'recordId': rig.openPay, 'date': '2030-02-03'}
  ];
  g.repos.debts.upsert(open);
  // دينٌ مسدَّدٌ بالأقساط (أقدمُ من النافذة) — دفعتُه قابلةٌ للإخلاء.
  final paid = gen.debt('2030-01-07', type: 'regular');
  paid['total'] = 300;
  paid['totalAmount'] = 300;
  paid['total_amount'] = 300;
  rig.paidDebtId = '${paid['id']}';
  final pay2 = gen.debtPayment(paid, '2030-02-04', 300);
  rig.paidPay = '${pay2['id']}';
  g.repos.records.upsert(pay2);
  paid['installments'] = [
    {'amount': 300, 'recordId': rig.paidPay, 'date': '2030-02-04'}
  ];
  g.repos.debts.upsert(paid);
  // نظيفٌ ومملوكٌ للخادم …
  for (final t in ['records', 'prosthetics', 'expenses']) {
    g.db.db.execute('UPDATE $t SET _dirty = 0, server_seq = 5');
  }
  // … إلا صفَّين متّسخين.
  rig.dirtyId = g.db
      .query("SELECT id FROM records WHERE substr(date,1,7)='2030-01' "
          'AND id NOT IN (?,?,?) LIMIT 1',
          [rig.linkedRec, rig.openPay, rig.paidPay]).first['id'] as String;
  g.db.db.execute('UPDATE records SET _dirty=1 WHERE id=?', [rig.dirtyId]);
  rig.dirtyPros = g.db
      .query("SELECT id FROM prosthetics WHERE substr(date,1,7)='2030-02' LIMIT 1")
      .first['id'] as String;
  g.db.db.execute('UPDATE prosthetics SET _dirty=1 WHERE id=?', [rig.dirtyPros]);
  rig.oldBefore = rig.totalOldLeft();
  return rig;
}

void main() {
  late _Rig rig;
  setUp(() => rig = _build());
  tearDown(() => rig.g.dispose());

  test('يُخلي الأشهر القديمة ويُبقي المحميّ؛ اللقطةُ == الكامل للقرش', () async {
    // الشاهدُ الكاملُ قبل أي حذف.
    final oracle = monthKeysOnly(oracleFingerprint(rig.g.repos, _all, 50), _all);
    expect(realMoneyProblem(oracle), isNull);
    final recentBefore = rig.count('records', _recent);
    setMetaValue(rig.g.db,'cold_hist.synthetic','proof');
    setMetaValue(rig.g.db,'sync.unrelated','keep');
    final rep = await rig.evictor().onIdle();
    expect(getMetaValue(rig.g.db,'cold_hist.synthetic'),isNull);
    expect(coldHistoryEvictionGeneration(rig.g.db),greaterThan(0));
    expect(getMetaValue(rig.g.db,'sync.unrelated'),'keep');
    expect(rep.stopped, '');
    expect(rep.months, _old);
    expect(rep.snapshotsBuilt, 2);
    // لقطةٌ لكلِّ شهرٍ مُخلى (وللعيادات) صالحة.
    final svc = MoneySnapshotService(rig.g.repos,
        windowMonths: 6, now: () => _now, shadowSampleRate: 0.0);
    for (final m in _old) {
      expect(svc.readValid(m, 50), isNotNull, reason: m);
    }
    // محذوف: غيرُ المحميّ.
    expect(rig.has('records', rig.paidPay), isFalse);
    expect(rig.totalOldLeft(), lessThan(rig.oldBefore));
    // محميّ.
    expect(rig.protectedIntact(), isTrue);
    expect(rig.count('records', _recent), recentBefore);
    expect(rig.count('prosthetics', _recent), 3);
    expect(rig.count('expenses', _recent), 1);
    // الفهرسُ (تغطيةٌ ⇒ غيرُ مغطّى) وقائمةُ المُخلي.
    final idx = {for (final e in evictedIndex(rig.g.db)) '${e.entity}|${e.month}'};
    expect(idx, containsAll(['records|2030-01', 'prosthetics|2030-02', 'expenses|2030-01']));
    expect(windowEvictedMonths(rig.g.db), _old);
    // الأرباحُ بعد الإخلاء == قبله للقرش (تُخدم من اللقطة؛ المتبقّي حيّ).
    final after = servedFingerprint(svc, _all, 50);
    final d = diffMoney(oracle, after);
    expect(d, isEmpty, reason: formatMoneyDiff(d));
  });

  test('لا قيمةَ تُخدم إلا من اللقطة بعد الإخلاء (شاهدٌ سالب: لقطةٌ عُبث بها)', () async {
    final oracle = monthKeysOnly(oracleFingerprint(rig.g.repos, _all, 50), _all);
    await rig.evictor().onIdle();
    final svc = MoneySnapshotService(rig.g.repos,
        windowMonths: 6, now: () => _now, shadowSampleRate: 0.0);
    final snap = svc.readValid('2030-01', 50)!;
    final tampered = Map<String, int>.from(snap.main)
      ..['report/grandTotal'] = snap.main['report/grandTotal']! + 1;
    svc.storeSnapshot('2030-01', MonthMoney(tampered, snap.clinics),
        usesFallback: false, doctorPct: 50);
    final d = diffMoney(oracle, servedFingerprint(svc, _all, 50));
    expect(d, isNotEmpty, reason: 'التعديلُ بقرشٍ يجب أن يُكشف');
  });

  test('شاهدٌ سالب: حذفُ صفٍّ متّسخٍ يكشفه فحصُ المحميّ', () async {
    await rig.evictor().onIdle();
    expect(rig.protectedIntact(), isTrue);
    rig.g.db.db.execute('DELETE FROM records WHERE id=?', [rig.dirtyId]);
    expect(rig.protectedIntact(), isFalse);
  });

  test('الشروطُ الفاشلة ⇒ لا حذف (معلّق · مزامنة · مفتاح · إقلاع · تاريخ)', () async {
    final before = rig.snapshotOfCounts();
    rig.pending = 1;
    expect((await rig.evictor().onIdle()).stopped, 'pending');
    rig.pending = 0;
    rig.syncOk = false;
    expect((await rig.evictor().onIdle()).stopped, 'not_synced');
    rig.syncOk = true;
    rig.cfg['localWindow'] = false;
    expect((await rig.evictor().onIdle()).stopped, 'disabled');
    rig.cfg['localWindow'] = 'off'; // نوعٌ غريبٌ ⇒ مطفأ
    expect((await rig.evictor().onIdle()).stopped, 'disabled');
    // الغيابُ صار مطفأً (قرار المالك) ⇒ نعيد التشغيلَ الصريح لفحص الشرط التالي.
    rig.cfg
      ..clear()
      ..['localWindow'] = true;
    rig.fullHist = false;
    expect((await rig.evictor().onIdle()).stopped, 'no_history');
    rig.fullHist = true;
    final boot = LocalWindowEvictor(rig.g.repos,
        snapshots: MoneySnapshotPortAdapter.factoryFor(rig.g.repos),
        config: () => rig.cfg,
        lastSyncOk: () => true,
        pendingPush: () => 0,
        fullHistory: () => true,
        now: () => _now,
        bootAt: _now.subtract(const Duration(seconds: 5)));
    expect((await boot.onIdle()).stopped, 'boot');
    // صفٌّ في sync_queue ⇒ لا حذف.
    rig.g.db.db.execute(
        "INSERT INTO sync_queue(action,table_name,record_id,status) VALUES('upsert','records','x','pending')");
    expect((await rig.evictor().onIdle()).stopped, 'pending');
    expect(rig.snapshotOfCounts(), before);
  });

  test('مفتاحُ الإطفاء في منتصف التشغيل يوقف ويُرجع الشهرَ الجاري كاملاً', () async {
    var chunks = 0;
    final ev = rig.evictor(chunk: 2, hook: (t, m) {
      chunks++;
      if (chunks == 2) rig.cfg['localWindow'] = false; // في وسط الشهر الأول
    });
    final before = rig.snapshotOfCounts();
    final rep = await ev.onIdle();
    expect(rep.stopped, 'disabled');
    expect(rep.months, isEmpty);
    expect(rig.snapshotOfCounts(), before, reason: 'الشهرُ الجاري تراجعَ كاملاً');
    expect(evictedIndex(rig.g.db), isEmpty);
    expect(windowEvictedMonths(rig.g.db), isEmpty);
    // المحفّزاتُ لم تبقَ موقوفة.
    expect(
        rig.g.db.query("SELECT v FROM money_snapshot_ctl WHERE k='suspend'")
            .first['v'],
        0);
  });

  test('الشهرُ المثبَّت (جُلب حديثاً) لا يُخلى 24 ساعة ثم يُخلى', () async {
    final jan = rig.count('records', '2030-01');
    pinMonthsFromEviction(rig.g.db, 'records', ['2030-01'], now: _now);
    final rep = await rig.evictor().onIdle();
    expect(rep.months, ['2030-02']);
    expect(rig.has('records', rig.paidPay), isFalse); // paidPay في 2030-02
    expect(rig.count('records', '2030-01'), jan); // المثبَّت لم يُمسّ
  });

  test('الدينُ المفتوحُ يصير مسدَّداً ⇒ سجلاتُه تُخلى لاحقاً؛ وإلا تبقى', () async {
    await rig.evictor().onIdle();
    expect(rig.has('records', rig.linkedRec), isTrue);
    // نُغلق الدين بقسطٍ يكمله، ونُفرغ الفهرس ليُعاد الفحص.
    final row = rig.g.db.query('SELECT data FROM debts WHERE id=?',
        [rig.openDebtId]).first['data'] as String;
    final m = jsonDecode(row) as Map<String, Object?>;
    m['installments'] = [
      {'amount': 500, 'recordId': rig.openPay}
    ];
    rig.g.db.db.execute('UPDATE debts SET data=? WHERE id=?',
        [jsonEncode(m), rig.openDebtId]);
    rig.g.db.db.execute(
        "DELETE FROM sync_meta WHERE key IN ('clinical.evicted.v1','window.evicted.v1')");
    final svcX = MoneySnapshotService(rig.g.repos);
    svcX.markStale();
    await rig.evictor().onIdle();
    expect(rig.has('records', rig.linkedRec), isFalse);
  });

  test('تقليم conflict_log (90 يوماً) والشواهد المحلية (30 يوماً)', () async {
    final db = rig.g.db.db;
    db.execute("INSERT INTO conflict_log(entity,entity_id,created_at) VALUES('records','a',datetime('now','-120 days'))");
    db.execute("INSERT INTO conflict_log(entity,entity_id,created_at) VALUES('records','b',datetime('now','-10 days'))");
    db.execute("INSERT INTO records(id,date,_deleted,_dirty,server_seq,updated_at) VALUES('tomb-old','2030-10-01',1,0,3,'2020-01-01 00:00:00')");
    db.execute("INSERT INTO records(id,date,_deleted,_dirty,server_seq,updated_at) VALUES('tomb-dirty','2030-10-01',1,1,3,'2020-01-01 00:00:00')");
    db.execute("INSERT INTO records(id,date,_deleted,_dirty,server_seq,updated_at) VALUES('tomb-new','2030-10-01',1,0,3,'${_now.toIso8601String().substring(0, 19).replaceFirst('T', ' ')}')");
    await rig.evictor().onIdle();
    final c = rig.g.db.query('SELECT entity_id FROM conflict_log');
    expect([for (final r in c) r['entity_id']], ['b']);
    expect(rig.has('records', 'tomb-old'), isFalse);
    expect(rig.has('records', 'tomb-dirty'), isTrue);
    expect(rig.has('records', 'tomb-new'), isTrue);
  });

  test('الإخلاءُ مشغَّلٌ افتراضياً (قرار المالك) وfalse يطفئه', () {
    expect(localWindowEnabled(<String, Object?>{}), isTrue);
    expect(localWindowEnabled(null), isFalse);
    expect(localWindowEnabled({'localWindow': false}), isFalse);
    expect(localWindowEnabled({'localWindow': 'true'}), isFalse);
    expect(localWindowEnabled({'localWindow': true}), isTrue);
  });
}

extension on _Rig {
  Map<String, int> snapshotOfCounts() => {
        for (final t in ['records', 'prosthetics', 'expenses', 'debts'])
          t: (g.db.query('SELECT COUNT(*) c FROM $t').first['c'] as num).toInt(),
        'snaps': (g.db.query('SELECT COUNT(*) c FROM money_snapshots')
                .first['c'] as num)
            .toInt(),
      };

}
