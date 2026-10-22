/// FX1 — سلامةُ الإخلاء واللقطات: مواعيدُ السجلات · سحوبُ الرواتب · بقاءُ
/// المرضى في القائمة · نبضُ الشاشات · الفشلُ المغلق · محفّزاتُ الديون.
library;

import 'dart:convert';

import 'package:dental_clinic_flutter/data/sync/local_window.dart';
import 'package:dental_clinic_flutter/features/finance/money_snapshots.dart';
import 'package:flutter_test/flutter_test.dart';

import 'finance/money_snapshot_support.dart';

final DateTime _now = DateTime(2031, 1, 15, 12); // نافذة: من 2030-07

class _R {
  _R() : g = GenDb.open();
  final GenDb g;
  final gen = RowGen(5);
  // الإخلاءُ مطفأٌ افتراضياً — الاختبارُ يشغّله صراحةً.
  final cfg = <String, Object?>{'localWindow': true};
  bool restore = true;
  final evictedMonths = <String>[];

  LocalWindowEvictor ev() => LocalWindowEvictor(g.repos,
        snapshots: MoneySnapshotPortAdapter.factoryFor(g.repos),
      config: () => cfg,
      lastSyncOk: () => true,
      pendingPush: () => 0,
      fullHistory: () => true,
      now: () => _now,
      bootAt: _now.subtract(const Duration(minutes: 10)),
      canRestore: () => restore,
      onMonthEvicted: evictedMonths.add);

  void clean() {
    for (final t in ['records', 'prosthetics', 'expenses']) {
      g.db.db.execute('UPDATE $t SET _dirty = 0, server_seq = 5');
    }
  }

  bool has(String t, String id) =>
      g.db.query('SELECT 1 FROM $t WHERE id=?', [id]).isNotEmpty;

  MoneySnapshotService svc({bool Function(String)? present}) =>
      MoneySnapshotService(g.repos,
          windowMonths: 6,
          now: () => _now,
          shadowSampleRate: 0.0,
          rowsPresent: present);
}

void main() {
  late _R r;
  setUp(() => r = _R());
  tearDown(() => r.g.dispose());

  test('1) سجلٌّ/تركيبةٌ بموعدٍ حديثٍ/مستقبليٍّ لا يُخلى؛ موعدٌ قديمٌ يُخلى', () async {
    final futureRec = r.gen.visit('2030-01-10')..['appointment'] = '2031-02-01';
    final recentRec = r.gen.visit('2030-01-11')..['appointment'] = '2030-12-20';
    final oldApptRec = r.gen.visit('2030-01-12')..['appointment'] = '2030-03-01';
    final plain = r.gen.visit('2030-01-13');
    final futurePros = r.gen.pros('2030-01-14')..['appointment'] = '2031-03-01';
    for (final x in [futureRec, recentRec, oldApptRec, plain]) {
      r.g.repos.records.upsert(x);
    }
    r.g.repos.prosthetics.upsert(futurePros);
    r.clean();
    final rep = await r.ev().onIdle();
    expect(rep.stopped, '');
    expect(r.has('records', '${futureRec['id']}'), isTrue);
    expect(r.has('records', '${recentRec['id']}'), isTrue);
    expect(r.has('prosthetics', '${futurePros['id']}'), isTrue);
    expect(r.has('records', '${oldApptRec['id']}'), isFalse);
    expect(r.has('records', '${plain['id']}'), isFalse);
  });

  test('2) سحوبُ الرواتب وأيُّ مصروفٍ بموظفٍ لا يُخلى؛ العاديُّ يُخلى', () async {
    final sal = r.gen.expense('2030-01-05')
      ..['category'] = 'salary_withdrawal'
      ..['employee_id'] = 'emp1';
    final emp = r.gen.expense('2030-01-06')..['employee_id'] = 'emp2';
    final normal = r.gen.expense('2030-01-07');
    r.g.repos.records.upsert(r.gen.visit('2030-01-08'));
    for (final x in [sal, emp, normal]) {
      r.g.repos.expenses.upsert(x);
    }
    r.clean();
    final before = r.g.repos.expenses.salaryWithdrawnThrough('2030-12', 'emp1');
    expect(before, greaterThan(0));
    await r.ev().onIdle();
    expect(r.has('expenses', '${sal['id']}'), isTrue);
    expect(r.has('expenses', '${emp['id']}'), isTrue);
    expect(r.has('expenses', '${normal['id']}'), isFalse);
    expect(r.g.repos.expenses.salaryWithdrawnThrough('2030-12', 'emp1'), before);
  });

  test('3) مريضٌ كلُّ صفوفه أُخليت يبقى في patient_activity (والشاهد السالب)', () async {
    final v = r.gen.visit('2030-01-09')
      ..['name'] = 'مريض-فريد'
      ..['clinic'] = 'عيادة1';
    r.g.repos.records.upsert(v);
    r.clean();
    Map<String, Object?>? pa() => r.g.db.queryFirst(
        "SELECT * FROM patient_activity WHERE name = 'مريض-فريد'");
    expect(pa(), isNotNull);
    await r.ev().onIdle();
    expect(r.has('records', '${v['id']}'), isFalse);
    expect(pa(), isNotNull, reason: 'الاسمُ يبقى في القائمة');
    expect(pa()!['stale'], 0);
    expect(pa()!['creators'], greaterThan(0));
    // شاهدٌ سالب: حذفٌ عاديٌّ (بلا توقيف) يُعلّم المفتاح stale.
    final v2 = r.gen.visit('2030-01-09')
      ..['name'] = 'مريض-ثانٍ'
      ..['clinic'] = 'عيادة1';
    r.g.repos.records.upsert(v2);
    r.g.db.db.execute('DELETE FROM records WHERE id=?', ['${v2['id']}']);
    expect(
        r.g.db.queryFirst(
            "SELECT stale FROM patient_activity WHERE name='مريض-ثانٍ'")!['stale'],
        1);
  });

  test('4) نبضٌ بعد كلِّ شهرٍ مُخلى', () async {
    r.g.repos.records.upsert(r.gen.visit('2030-01-09'));
    r.g.repos.records.upsert(r.gen.visit('2030-02-09'));
    r.clean();
    await r.ev().onIdle();
    expect(r.evictedMonths, ['2030-01', '2030-02']);
  });

  test('5) فشلٌ مغلق: بلا قناةِ جلبٍ لا إخلاء؛ شهرٌ مُخلى لا يُبنى ولا يُخدم حيّاً', () async {
    r.g.repos.records.upsert(r.gen.visit('2030-01-09'));
    r.g.repos.records.upsert(r.gen.visit('2030-01-10'));
    r.clean();
    r.restore = false;
    expect((await r.ev().onIdle()).stopped, 'no_fetcher');
    expect(r.g.db.query('SELECT 1 FROM records').length, 2);
    r.restore = true;
    await r.ev().onIdle();
    final s = r.svc(); // rowsPresent == null ⇒ سابقاً «نعم»
    expect(s.monthIsEvicted('2030-01'), isTrue);
    expect(() => s.buildMonth('2030-01', 50), throwsStateError);
    // لقطةٌ مبطَلةٌ لشهرٍ مُخلى ⇒ يلزم جلب (لا حسابَ حيٌّ من صفوفٍ جزئية).
    s.markStale(month: '2030-01');
    expect(s.serveMonth('2030-01', 50).source, MoneySource.needsFetch);
  });

  test('6) تغيّرُ نوعِ دينٍ/حذفُه يُبطل كلَّ لقطةٍ بشهرٍ >= شهر الدين', () {
    final d = r.gen.debt('2030-02-05', type: 'regular');
    r.g.repos.debts.upsert(d);
    final s = r.svc();
    MonthMoney mm() => s.computeLive('2030-03', 50).money;
    for (final m in ['2030-01', '2030-02', '2030-03', '2030-04']) {
      s.storeSnapshot(m, mm(), usesFallback: false, doctorPct: 50);
    }
    int stale(String m) => r.g.db.queryFirst(
        "SELECT stale FROM money_snapshots WHERE month=? AND clinic_key='*'",
        [m])!['stale'] as int;
    expect([for (final m in ['2030-01', '2030-02', '2030-03', '2030-04']) stale(m)],
        [0, 0, 0, 0]);
    final m = jsonDecode(r.g.db
        .query('SELECT data FROM debts WHERE id=?', ['${d['id']}'])
        .first['data'] as String) as Map<String, Object?>;
    m['type'] = 'prosthetic';
    r.g.db.db.execute('UPDATE debts SET data=? WHERE id=?',
        [jsonEncode(m), '${d['id']}']);
    expect([for (final m in ['2030-01', '2030-02', '2030-03', '2030-04']) stale(m)],
        [0, 1, 1, 1]);
    // حذفٌ صلب.
    for (final m in ['2030-02', '2030-03', '2030-04']) {
      s.storeSnapshot(m, mm(), usesFallback: false, doctorPct: 50);
    }
    r.g.db.db.execute('DELETE FROM debts WHERE id=?', ['${d['id']}']);
    expect([for (final m in ['2030-01', '2030-02', '2030-03', '2030-04']) stale(m)],
        [0, 1, 1, 1]);
  });

  test('7) محفّزٌ ناقصٌ ⇒ readValid يرفض كلَّ لقطة', () {
    final s = r.svc();
    s.storeSnapshot('2030-01', s.computeLive('2030-01', 50).money,
        usesFallback: false, doctorPct: 50);
    expect(r.svc().readValid('2030-01', 50), isNotNull);
    r.g.db.db.execute('DROP TRIGGER trg_ms_exp_ad');
    expect(r.svc().readValid('2030-01', 50), isNull);
  });

  test('8) نسبةُ الطبيب: النِّسب مطفأة ⇒ 0؛ وإلا القيمة/50', () {
    expect(moneyDoctorPctOf({'doctorPct': 40}, false), 0);
    expect(moneyDoctorPctOf({'doctorPct': 40}, true), 40);
    expect(moneyDoctorPctOf({}, true), 50);
  });
}
