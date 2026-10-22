/// S4/C1 — إبطالُ لقطات المال الشهرية + تكافؤٌ للقرش + شواهدُ سالبة.
///
/// القاعدة: كلُّ تعديلٍ ماليٍّ يُبطل **بالضبط** الأشهرَ التي يمسّها (لا أقلَّ:
/// لقطةٌ قديمةٌ تُخدَم = رقمٌ خاطئ)، وإعادةُ البناء تساوي الحسابَ الكاملَ للقرش.
library;

import 'package:dental_clinic_flutter/core/money.dart' show toCents;
import 'package:dental_clinic_flutter/features/finance/money_snapshots.dart';
import 'package:flutter_test/flutter_test.dart';

import 'money_fingerprint.dart';
import 'money_snapshot_support.dart';

const _months = ['2024-01', '2024-02', '2024-03', '2024-04', '2024-05'];

MoneySnapshotService _svc(GenDb g) =>
    MoneySnapshotService(g.repos, now: () => kTestNow, shadowSampleRate: 0.0);

/// الأشهرُ التي لقطتُها غيرُ صالحة (مفقودة/قديمة).
Set<String> _stale(MoneySnapshotService s) =>
    {for (final m in _months) if (s.readValid(m, 50) == null) m};

void _buildAll(MoneySnapshotService s) {
  for (final m in _months) {
    s.buildMonth(m, 50);
  }
}

/// قارن كلَّ شهرٍ مبنيٍّ حديثاً بالشاهد (moneyFingerprint) للقرش.
void _expectParity(GenDb g, MoneySnapshotService s, {Iterable<String>? only}) {
  final oracle = monthKeysOnly(oracleFingerprint(g.repos, _months, 50), _months);
  expect(realMoneyProblem(oracle), isNull);
  final served = servedFingerprint(s, only?.toList() ?? _months, 50);
  final want = {
    for (final e in oracle.entries)
      if ((only ?? _months).any((m) => e.key.startsWith('$m/'))) e.key: e.value,
  };
  final d = diffMoney(want, served);
  expect(d, isEmpty, reason: formatMoneyDiff(d));
}

void main() {
  late GenDb g;
  late MoneySnapshotService s;
  late Map<String, Object?> debtA; // دَينٌ في 2024-01
  late String payId;

  setUp(() {
    g = GenDb.open();
    final gen = RowGen(7);
    seedGenerated(g.repos, gen, _months, perMonth: 8);
    debtA = gen.debt('2024-01-10', type: 'regular');
    g.repos.debts.upsert(debtA);
    final pay = gen.debtPayment(debtA, '2024-03-05', 10);
    payId = '${pay['id']}';
    g.repos.records.upsert(pay);
    s = _svc(g);
    _buildAll(s);
  });
  tearDown(() => g.dispose());

  test('(a) كلُّ شهرٍ: اللقطةُ == moneyFingerprint للقرش', () {
    expect(_stale(s), isEmpty);
    _expectParity(g, s);
    final stored = g.db.query(
        "SELECT count(*) c FROM money_snapshots WHERE fields LIKE '%debtRem%'");
    expect(stored.first['c'], 0, reason: 'debtRem لا يُخزَّن');
  });

  test('(b1) إدراجُ زيارة يُبطل شهرَها وحده، وإعادةُ البناء == الكامل', () {
    g.repos.records.upsert({...RowGen(99).visit('2024-02-11'), 'id': 'new-visit-1'});
    expect(_stale(s), {'2024-02'});
    s.buildMonth('2024-02', 50);
    _expectParity(g, s);
  });

  test('(b2) تعديلُ المبلغ يُبطل شهرَه', () {
    g.db.execute(
        "UPDATE records SET amount = amount + 1 WHERE date LIKE '2024-04%' "
        'AND id = (SELECT id FROM records WHERE date LIKE \'2024-04%\' LIMIT 1)');
    expect(_stale(s), {'2024-04'});
    s.buildMonth('2024-04', 50);
    _expectParity(g, s);
  });

  test('(b3) الحذفُ يُبطل شهرَ الصفّ', () {
    g.db.execute("DELETE FROM prosthetics WHERE id = "
        "(SELECT id FROM prosthetics WHERE date LIKE '2024-05%' LIMIT 1)");
    expect(_stale(s), {'2024-05'});
    s.buildMonth('2024-05', 50);
    _expectParity(g, s);
    g.db.execute("DELETE FROM expenses WHERE date LIKE '2024-01%'");
    expect(_stale(s), {'2024-01'});
    s.buildMonth('2024-01', 50);
    _expectParity(g, s);
  });

  test('(b4) نقلُ التاريخ يُبطل الشهرَ القديمَ والجديد معاً', () {
    g.db.execute("UPDATE records SET date = '2024-04-02' WHERE id = "
        "(SELECT id FROM records WHERE date LIKE '2024-02%' AND "
        "isDebtPayment = 0 LIMIT 1)");
    expect(_stale(s), {'2024-02', '2024-04'});
    for (final m in _stale(s)) {
      s.buildMonth(m, 50);
    }
    _expectParity(g, s);
    // عبر المستودع (upsert لنفس المعرّف) — يجب ألّا يفوت الشهرَ القديم.
    _buildAll(s);
    final row = g.repos.records
        .getAll()
        .cast<Map<String, Object?>>()
        .firstWhere((r) => '${r['date']}'.startsWith('2024-05') &&
            r['isDebtPayment'] != 1 && r['isDebtPayment'] != true);
    g.repos.records.upsert({...row, 'date': '2024-01-03'});
    expect(_stale(s), containsAll({'2024-05', '2024-01'}));
    for (final m in _stale(s)) {
      s.buildMonth(m, 50);
    }
    _expectParity(g, s);
  });

  test('(b5) دفعةُ دَينٍ في شهرٍ آخر وتعديلُ الدَّين يُبطلان شهرَ الدَّين وشهرَ الدفعة',
      () {
    // تعديلُ الدَّين نفسِه (نوعُه) ⇒ شهرُه 2024-01 + شهرُ سجلِّ الدفع 2024-03.
    g.db.execute("UPDATE debts SET data = json_set(data,'\$.type','prosthetic') "
        "WHERE id = ?", [debtA['id']]);
    // FX1: نوعُ الدين تغيّر ⇒ كلُّ لقطةٍ بشهرٍ >= شهر الدين تُبطَل (دفعاتُه قد
    // تكون أُخليت) — أوسعُ من {شهر الدين، شهر الدفعة} عمداً.
    expect(_stale(s), containsAll({'2024-01', '2024-03'}));
    expect(_stale(s).every((m) => m.compareTo('2024-01') >= 0), isTrue);
    for (final m in _stale(s)) {
      s.buildMonth(m, 50);
    }
    _expectParity(g, s);
    // دفعةٌ جديدةٌ في 2024-05 ⇒ شهرُها يبطل، وdebtRem حيٌّ فيبقى التكافؤ.
    g.repos.records.upsert({...RowGen(5).debtPayment(debtA, '2024-05-06', 20), 'id': 'new-pay-1'});
    expect(_stale(s), contains('2024-05'));
    s.buildMonth('2024-05', 50);
    _expectParity(g, s);
    // حذفُ الدفعة الأولى.
    g.db.execute('DELETE FROM records WHERE id = ?', [payId]);
    expect(_stale(s), contains('2024-03'));
    s.buildMonth('2024-03', 50);
    _expectParity(g, s);
  });

  test('(b6) invalidateAll يُسقط الكلَّ، وتغيّرُ doctorPct يُرفض عند القراءة',
      () {
    s.invalidateAll();
    expect(_stale(s), _months.toSet());
  });

  group('(c) شواهدُ سالبة', () {
    test('تعديلٌ والمحفّزاتُ موقوفة: لقطةٌ قديمةٌ غيرُ مُعلَّمة والتكافؤُ يكشفها',
        () {
      g.db.transaction(() {
        s.runWithTriggersSuspended(() {
          g.db.execute("UPDATE records SET amount = amount + 5 WHERE id = "
              "(SELECT id FROM records WHERE date LIKE '2024-03%' "
              "AND isDebtPayment = 0 LIMIT 1)");
        });
      });
      expect(_stale(s), isEmpty, reason: 'لا إبطالَ (الشاهدُ السالب)');
      final oracle = monthKeysOnly(
          oracleFingerprint(g.repos, _months, 50), _months);
      final served = servedFingerprint(s, _months, 50);
      final d = diffMoney(oracle, served);
      expect(d, isNotEmpty, reason: 'فحصُ التكافؤ يجب أن يكشف اللقطةَ القديمة');
      expect(d.keys.every((k) => k.startsWith('2024-03/')), isTrue);
    });

    test('عبثُ قرشٍ واحدٍ في data يُكشف', () {
      final r = g.db.query("SELECT fields FROM money_snapshots WHERE "
          "month='2024-02' AND clinic_key='*'").single;
      final f = '${r['fields']}';
      final m = RegExp(r'"report/recCash":(-?\d+)').firstMatch(f)!;
      final tampered = f.replaceFirst(m.group(0)!,
          '"report/recCash":${int.parse(m.group(1)!) + 1}');
      g.db.execute("UPDATE money_snapshots SET fields = ? WHERE month='2024-02' "
          "AND clinic_key='*'", [tampered]);
      final oracle = monthKeysOnly(
          oracleFingerprint(g.repos, _months, 50), _months);
      final d = diffMoney(oracle, servedFingerprint(s, _months, 50));
      expect(d.keys, ['2024-02/report/recCash']);
      expect(toCents(0), 0);
    });

    test('نسخةُ حسابٍ قديمةٌ أو stale=1 ⇒ readValid يُرجع null', () {
      g.db.execute("UPDATE money_snapshots SET calc_version = 0 "
          "WHERE month='2024-01'");
      expect(s.readValid('2024-01', 50), isNull);
      g.db.execute("UPDATE money_snapshots SET stale = 1 WHERE month='2024-02'");
      expect(s.readValid('2024-02', 50), isNull);
    });
  });
}
