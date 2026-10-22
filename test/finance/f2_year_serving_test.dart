/// F2 — خدمةُ اللقطات لشاشة الأرباح السنوية وقائمة الأرشيف: تكافؤٌ للقرش مع
/// الحساب الكامل، إبطالٌ بالمحفّزات، شاهدٌ سالبٌ للمطابقة الظلية.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/features/archive/archive_screen.dart'
    show archiveMonthsProvider;
import 'package:dental_clinic_flutter/core/money.dart' show toCents;
import 'package:dental_clinic_flutter/features/archive/month_stats.dart'
    show MonthData, groupByMonth, monthData, monthsOf;
import 'package:dental_clinic_flutter/features/finance/finance_screen.dart'
    show financeRevProvider;
import 'package:dental_clinic_flutter/features/finance/money_snapshot_serving.dart';
import 'package:dental_clinic_flutter/features/finance/money_snapshots.dart';
import 'package:dental_clinic_flutter/features/finance/profits_logic.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../staff_test_session.dart' show staffAdminSession;
import 'money_snapshot_support.dart';

typedef JMap = Map<String, Object?>;

const _years = ['2023', '2024'];
final _months = [
  for (final y in _years)
    for (var i = 1; i <= 12; i++) '$y-${i.toString().padLeft(2, '0')}',
];

void main() {
  late Directory tmp;
  late ProviderContainer c;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('f2_');
    c = ProviderContainer(overrides: [
      staffAdminSession(),
      dbDirProvider.overrideWithValue(tmp.path),
    ]);
    final auth = c.read(authServiceProvider);
    await auth.register('doc@clinic.ly', 'secret12');
    await auth.login('doc@clinic.ly', 'secret12', remember: true);
    final repos = c.read(reposProvider);
    final gen = RowGen(11);
    seedGenerated(repos, gen, _months, perMonth: 4);
  });

  tearDown(() {
    c.dispose();
    tmp.deleteSync(recursive: true);
  });

  void bump() => c.read(financeRevProvider.notifier).state++;

  /// الشاهد: المسارُ القديمُ الكاملُ حرفياً.
  ({YearReport rep, List<ClinicProfitRow> rows}) oracle(String year) {
    final repos = c.read(reposProvider);
    final recs = repos.records.getAll().cast<JMap>();
    final pros = repos.prosthetics.getAll().cast<JMap>();
    final debts = repos.debts.getAll().cast<JMap>();
    final rep = yearReport(year,
        records: recs,
        prosthetics: pros,
        debts: debts,
        doctorPct: 50,
        expensesOf: (m) => repos.expenses.monthExpenseTotals(m).total);
    final rows = yearlyClinicRows(year,
        records: recs,
        prosthetics: pros,
        debts: debts,
        clinics: kGenClinics,
        doctorPct: 50);
    return (rep: rep, rows: rows);
  }

  String sig(YearReport r, List<ClinicProfitRow> rows) {
    final b = StringBuffer(
        '${r.revenue}|${r.doctor}|${r.clinic}|${r.expenses}|${r.lab}|${r.analyses}|${r.complete}');
    for (final m in r.months) {
      b.write(
          ';${m.month},${m.revenue},${m.doctor},${m.clinic},${m.expenses},${m.lab},${m.analyses}');
    }
    for (final x in rows) {
      b.write(
          ';${x.name},${x.revenue},${x.doctor},${x.clinicShare},${x.lab}');
    }
    return b.toString();
  }

  YearProfitView? served(String year) =>
      c.read(yearProfitsProvider((year: year, pct: 50)));

  test('تكافؤ السنة للقرش: لقطات == حسابٌ كاملٌ (قبل البناء وبعده)', () {
    final q = c.read(snapshotBuildQueueProvider);
    for (final y in _years) {
      final first = served(y)!;
      expect(first.snapshotMonths, 0, reason: 'لا لقطاتٍ بعد');
      final o = oracle(y);
      expect(sig(first.report, first.clinicRows), sig(o.rep, o.rows));
      expect(o.rep.revenue, isNot(0), reason: 'الشاهد غير فارغ');
    }
    expect(q.pending, 24);
    while (q.pending > 0) {
      q.drain(2);
    }
    expect(q.built, 24);
    final svc = c.read(moneySnapshotServiceProvider);
    for (final y in _years) {
      bump();
      final s = served(y)!;
      expect(s.snapshotMonths, 12, reason: 'كلُّها من اللقطات');
      final o = oracle(y);
      expect(sig(s.report, s.clinicRows), sig(o.rep, o.rows));
    }
    expect(svc.mismatches, 0);
    expect(svc.shadowChecks, greaterThan(0), reason: 'المطابقة الظلية تعمل');
  });

  test('تعديلُ صفٍّ في شهرٍ قديم ينعكس في السنة (إبطالٌ بالمحفّزات)', () {
    final q = c.read(snapshotBuildQueueProvider);
    served('2023');
    while (q.pending > 0) {
      q.drain(5);
    }
    bump();
    expect(served('2023')!.snapshotMonths, 12);
    final before = served('2023')!.report.revenue;

    final repos = c.read(reposProvider);
    final row = repos.records
        .getForMonth('2023-05')
        .cast<JMap>()
        .firstWhere((r) =>
            r['isDebtPayment'] != 1 &&
            r['isAnalysis'] != 1 &&
            r['isDebt'] != 1 &&
            r['service'] != 'مراجعة' &&
            (r['amount'] as num) > 0);
    final oBefore = sig(oracle('2023').rep, oracle('2023').rows);
    repos.records.upsert({...row, 'amount': (row['amount'] as num) + 123.45});
    bump();
    expect(sig(oracle('2023').rep, oracle('2023').rows), isNot(oBefore),
        reason: 'التعديلُ يغيّر الحسابَ الكامل فعلاً');
    bump();
    final s = served('2023')!;
    expect(s.snapshotMonths, 11, reason: 'شهرٌ واحدٌ أُبطل فصار حيّاً');
    final o = oracle('2023');
    expect(sig(s.report, s.clinicRows), sig(o.rep, o.rows));
    expect(s.report.revenue, isNot(before));
    // ويُعاد بناؤه لاحقاً.
    while (q.pending > 0) {
      q.drain(5);
    }
    bump();
    expect(served('2023')!.snapshotMonths, 12);
  });

  test('شاهدٌ سالب: لقطةٌ معبوثٌ بها — الظلُّ يكشف ويرجع للحساب الكامل', () {
    final q = c.read(snapshotBuildQueueProvider);
    served('2024');
    while (q.pending > 0) {
      q.drain(5);
    }
    final repos = c.read(reposProvider);
    final db = repos.db;
    String tamper() {
      final r = db.query(
          "SELECT fields FROM money_snapshots WHERE month='2024-03' AND clinic_key='*'");
      final f = '${r.first['fields']}';
      final t = f.replaceFirstMapped(RegExp(r'"report/grandTotal":(-?\d+)'),
          (m) => '"report/grandTotal":${int.parse(m[1]!) + 1}');
      expect(t, isNot(f));
      db.execute(
          "UPDATE money_snapshots SET fields=? WHERE month='2024-03' AND clinic_key='*'",
          [t]);
      return t;
    }

    // (١) بلا مطابقةٍ ظلية: العبثُ **يُخدَم** (الاختبارُ قادرٌ على الفشل).
    tamper();
    final blind = MoneySnapshotService(repos,
        shadowSampleRate: 0.0, buildOnServe: false);
    final bad = blind.serveYear('2024', 50).report!;
    final o = oracle('2024');
    expect(bad.revenue, isNot(o.rep.revenue),
        reason: 'بلا ظلٍّ يمرّ الرقمُ الخاطئ — هذا هو الخطر');

    // (٢) المزوّد (ظلٌّ كامل): يكتشف ويرجع للحساب الكامل.
    bump();
    final svc = c.read(moneySnapshotServiceProvider);
    final s = served('2024')!;
    expect(svc.mismatches, 1);
    expect(sig(s.report, s.clinicRows), sig(o.rep, o.rows));
    expect(s.snapshotMonths, 11);
    // أُبطلت اللقطةُ ثم تُعاد بناءً سليماً.
    expect(svc.readValid('2024-03', 50), isNull);
    while (q.pending > 0) {
      q.drain(5);
    }
    expect(svc.readValid('2024-03', 50), isNotNull);
    bump();
    final s2 = served('2024')!;
    expect(s2.snapshotMonths, 12);
    expect(sig(s2.report, s2.clinicRows), sig(o.rep, o.rows));
  });

  test('الأرشيف: الأشهرُ والأرقامُ من اللقطات == الحسابُ الكامل', () {
    final repos = c.read(reposProvider);
    final recs = repos.records.getAll().cast<JMap>();
    final pros = repos.prosthetics.getAll().cast<JMap>();
    final debts = repos.debts.getAll().cast<JMap>();
    final rb = groupByMonth(recs), pb = groupByMonth(pros);
    final q = c.read(snapshotBuildQueueProvider);
    for (var round = 0; round < 2; round++) {
      final a = c.read(archiveMonthsProvider);
      expect(a.months, monthsOf(recs, pros));
      for (final m in a.months) {
        final w = monthData(m,
            records: rb[m] ?? const [],
            prosthetics: pb[m] ?? const [],
            debts: debts);
        final g = a.data[m]!;
        // للقرش (اللقطةُ تمرّ بالقروش فتزول ذيولُ الفاصلة العائمة 1e-13).
        List<int> c(MonthData d) => [
              toCents(d.cash),
              toCents(d.xfer),
              toCents(d.prosDoc),
              toCents(d.prosTotal),
              toCents(d.total),
              d.inMem ? 1 : 0
            ];
        expect(c(g), c(w), reason: m);
      }
      while (q.pending > 0) {
        q.drain(5);
      }
      bump();
    }
    expect(c.read(moneySnapshotServiceProvider).snapshotHits, greaterThan(0));
  });

  test('مفتاحُ الإطفاء: الغائبُ مُشغَّل، false صريحٌ مُطفأ، الغريبُ مُطفأ', () {
    expect(moneySnapshotsEnabled(const {}), isTrue);
    expect(moneySnapshotsEnabled(const {'moneySnapshots': true}), isTrue);
    expect(moneySnapshotsEnabled(const {'moneySnapshots': false}), isFalse);
    expect(moneySnapshotsEnabled(const {'moneySnapshots': 'false'}), isFalse);
  });

  test('تفصيل شهر الأرشيف: القراءةُ المقصورة تعطي نفسَ سجلاتِ الحسابِ الكامل والديونَ غيرَ المسدَّدة', () {
    final repos = c.read(reposProvider);
    final svc = c.read(moneySnapshotServiceProvider);
    const m = '2023-07';
    final rows = svc.readRows(m);
    final full = repos.records.getAll().cast<JMap>();
    final want = {
      for (final r in full)
        if ('${r['date']}'.startsWith(m)) '${r['id']}'
    };
    final got = {
      for (final r in rows.records)
        if ('${r['date']}'.startsWith(m)) '${r['id']}'
    };
    expect(got, want);
    final debts = archiveDetailDebts(svc, m, rows.debts);
    final pending = {
      for (final d in repos.debts.getAll().cast<JMap>())
        if (d['status'] != 'paid') '${d['id']}'
    };
    expect({for (final d in debts) '${d['id']}'}.containsAll(pending), isTrue);
  });
}
