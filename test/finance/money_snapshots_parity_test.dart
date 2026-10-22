/// S4 — تكافؤُ لقطات المال الشهرية **للقرش** مع الحساب الكامل.
///
/// الشاهدُ: `moneyFingerprint` (حقلاً بحقل) على صفوفِ القاعدة كاملةً. المقارَن:
/// أرقامٌ تُخدَم من اللقطة (+ `debtRem` حيّاً). ثم التجميعُ السنويُّ = Σ ١٢ شهراً.
library;

import 'package:dental_clinic_flutter/core/money.dart' show toCents;
import 'package:dental_clinic_flutter/features/archive/month_stats.dart' show monthData;
import 'package:dental_clinic_flutter/features/finance/money_snapshots.dart';
import 'package:dental_clinic_flutter/features/finance/profits_logic.dart' hide JMap;
import 'package:flutter_test/flutter_test.dart';

import 'money_db_fixture.dart' hide JMap;
import 'money_fingerprint.dart';
import 'money_snapshot_support.dart';

MoneySnapshotService _svc(dynamic repos,
        {double shadow = 0.0,
        bool Function()? enabled,
        bool Function(String)? present}) =>
    MoneySnapshotService(repos,
        now: () => kTestNow,
        shadowSampleRate: shadow,
        enabled: enabled,
        rowsPresent: present);

void main() {
  test('أعلامُ المفتاح: غائبٌ=تشغيل · false=إطفاء · نوعٌ غريب=إطفاء', () {
    expect(moneySnapshotsEnabled({}), isTrue);
    expect(moneySnapshotsEnabled({'moneySnapshots': true}), isTrue);
    expect(moneySnapshotsEnabled({'moneySnapshots': false}), isFalse);
    expect(moneySnapshotsEnabled({'moneySnapshots': 'false'}), isFalse);
    expect(moneySnapshotsEnabled({'moneySnapshots': 0}), isFalse);
  });

  group('تكافؤُ الفيكستشر (م278) — كلُّ شهرٍ للقرش', () {
    late MoneyFixture fx;
    setUpAll(() => fx = buildMoneyFixture());
    tearDownAll(() => fx.dispose());

    test('اللقطةُ == الحسابُ الكامل لكلِّ شهرٍ وكلِّ حقل (debtRem حيّ)', () {
      final s = _svc(fx.repos);
      final years = {for (final m in fx.months) int.parse(m.substring(0, 4))};
      final months = monthsOfYears(years);
      for (final m in months) {
        s.buildMonth(m, 50);
      }
      final oracle = monthKeysOnly(
          moneyFingerprint(
              records: fx.records,
              prosthetics: fx.prosthetics,
              debts: fx.debts,
              months: months,
              clinics: fx.clinics,
              doctorPct: 50),
          months);
      // مصروفاتُ الشهر خارجَ البصمة: تُضاف بنفس مفتاح اللقطة.
      for (final m in months) {
        oracle['$m/exp/total'] =
            toCents(fx.repos.expenses.monthExpenseTotals(m).total);
      }
      expect(realMoneyProblem(oracle), isNull,
          reason: 'الشاهدُ يجب أن يحمل مالاً حقيقياً');
      final served = servedFingerprint(s, months, 50);
      expect(s.snapshotHits, months.length, reason: 'كلُّها من اللقطة');
      final d = diffMoney(oracle, served);
      expect(d, isEmpty, reason: formatMoneyDiff(d));
      // ‼ debtRem لم يُخزَّن أبداً
      final stored = fx.db.query(
          "SELECT count(*) c FROM money_snapshots WHERE fields LIKE '%debtRem%'");
      expect(stored.first['c'], 0);
      expect(oracle.entries.where((e) => e.key.endsWith('/treasury/debtRem')
          && e.value > 0), isNotEmpty,
          reason: 'debtRem الحيّ غيرُ صفريّ ⇒ الاختبارُ يحرسه فعلاً');
    });

    test('السنةُ = Σ ١٢ شهراً: yearReport/yearlyClinicRows مطابقان تماماً، '
        'وyearTotals ضمن قرشٍ واحد (موثَّق)', () {
      final s = _svc(fx.repos);
      final years = {for (final m in fx.months) m.substring(0, 4)};
      for (final y in years) {
        final yr = int.parse(y);
        for (final m in monthsOfYears([yr])) {
          s.buildMonth(m, 50);
        }
        final served = s.serveYear(y, 50);
        expect(served.needsFetch, isFalse);
        final ref = yearReport(y,
            records: fx.records,
            prosthetics: fx.prosthetics,
            debts: fx.debts,
            doctorPct: 50,
            expensesOf: (m) => fx.repos.expenses.monthExpenseTotals(m).total);
        final r = served.report!;
        expect(toCents(r.revenue), toCents(ref.revenue));
        expect(toCents(r.doctor), toCents(ref.doctor));
        expect(toCents(r.clinic), toCents(ref.clinic));
        expect(toCents(r.expenses), toCents(ref.expenses));
        expect(toCents(r.lab), toCents(ref.lab));
        expect(toCents(r.analyses), toCents(ref.analyses));
        for (var i = 0; i < 12; i++) {
          expect(r.months[i].month, ref.months[i].month);
          expect(toCents(r.months[i].revenue), toCents(ref.months[i].revenue));
          expect(toCents(r.months[i].doctor), toCents(ref.months[i].doctor));
          expect(toCents(r.months[i].clinic), toCents(ref.months[i].clinic));
          expect(toCents(r.months[i].lab), toCents(ref.months[i].lab));
          expect(
              toCents(r.months[i].analyses), toCents(ref.months[i].analyses));
          expect(
              toCents(r.months[i].expenses), toCents(ref.months[i].expenses));
        }
        final cref = yearlyClinicRows(y,
            records: fx.records,
            prosthetics: fx.prosthetics,
            debts: fx.debts,
            clinics: fx.clinics,
            doctorPct: 50);
        expect(served.clinicRows.length, cref.length);
        for (var i = 0; i < cref.length; i++) {
          expect(served.clinicRows[i].name, cref[i].name);
          expect(toCents(served.clinicRows[i].revenue), toCents(cref[i].revenue));
          expect(toCents(served.clinicRows[i].doctor), toCents(cref[i].doctor));
          expect(toCents(served.clinicRows[i].clinicShare),
              toCents(cref[i].clinicShare));
          expect(toCents(served.clinicRows[i].lab), toCents(cref[i].lab));
        }
        // yearTotals الكلاسيكيّ: فرقٌ مسموحٌ ≤ ١ قرش (جمعٌ عشريّ) — يُطبع.
        final yt = yearTotals(y,
            records: fx.records, prosthetics: fx.prosthetics, debts: fx.debts);
        final t = served.totals!;
        for (final p in <(String, int, num)>[
          ('cash', t.cash, yt.cash),
          ('xfer', t.xfer, yt.xfer),
          ('prosDoc', t.prosDoc, yt.prosDoc),
          ('prosCash', t.prosCash, yt.prosCash),
          ('prosXfer', t.prosXfer, yt.prosXfer),
        ]) {
          final delta = p.$2 - toCents(p.$3);
          // ignore: avoid_print
          if (delta != 0) print('yearTotals ${p.$1} $y: Σأشهر−كلاسيكي = $delta قرش');
          expect(delta.abs(), lessThanOrEqualTo(1), reason: 'yearTotals ${p.$1}');
        }
      }
    });

    test('أرشيفُ الشهر من اللقطة == monthData', () {
      final s = _svc(fx.repos);
      for (final m in fx.months) {
        s.buildMonth(m, 50);
        final a = s.archiveMonth(m, 50)!;
        final ref = monthDataOf(fx, m);
        expect(toCents(a.cash), toCents(ref.cash));
        expect(toCents(a.xfer), toCents(ref.xfer));
        expect(toCents(a.prosDoc), toCents(ref.prosDoc));
        expect(toCents(a.prosTotal), toCents(ref.prosTotal));
        expect(toCents(a.total), toCents(ref.total));
        expect(a.inMem, ref.inMem);
      }
    });
  });

  group('تكافؤُ مجموعةٍ مولَّدةٍ متعدّدةِ السنوات', () {
    late GenDb g;
    final months = monthsOfYears([2023, 2024, 2025]);
    setUpAll(() {
      g = GenDb.open();
      seedGenerated(g.repos, RowGen(42), months, perMonth: 14);
    });
    tearDownAll(() => g.dispose());

    for (final pct in [50, 37.5]) {
      test('كلُّ الأشهر (36) للقرش — النسبةُ الحيّة $pct', () {
        final s = _svc(g.repos);
        for (final m in months) {
          s.buildMonth(m, pct);
        }
        final oracle =
            monthKeysOnly(oracleFingerprint(g.repos, months, pct), months);
        expect(realMoneyProblem(oracle), isNull);
        final served = servedFingerprint(s, months, pct);
        final d = diffMoney(oracle, served);
        expect(d, isEmpty, reason: formatMoneyDiff(d));
        expect(oracle.keys.where((k) => k.contains('/exp/total')).length, 36);
        expect(oracle['2024-03/exp/total'], greaterThan(0));
      });
    }

    test('السنةُ == yearReport للسنوات الثلاث (مع صفوفٍ مجمَّدة)', () {
      final s = _svc(g.repos);
      List<ClinicProfitRow> frozen(String m) => m.endsWith('-05')
          ? [const ClinicProfitRow('محذوفة', 123.45, 60.12, 63.33)]
          : const [];
      final rec = g.repos.records.getAll().cast<JMap>();
      final pro = g.repos.prosthetics.getAll().cast<JMap>();
      final deb = g.repos.debts.getAll().cast<JMap>();
      for (final y in ['2023', '2024', '2025']) {
        final served = s.serveYear(y, 50, frozenRowsOf: frozen);
        final ref = yearReport(y,
            records: rec,
            prosthetics: pro,
            debts: deb,
            doctorPct: 50,
            frozenRowsOf: frozen,
            expensesOf: (m) => g.repos.expenses.monthExpenseTotals(m).total);
        final r = served.report!;
        expect([
          toCents(r.revenue), toCents(r.doctor), toCents(r.clinic),
          toCents(r.expenses), toCents(r.lab), toCents(r.analyses),
        ], [
          toCents(ref.revenue), toCents(ref.doctor), toCents(ref.clinic),
          toCents(ref.expenses), toCents(ref.lab), toCents(ref.analyses),
        ]);
        final cref = yearlyClinicRows(y,
            records: rec,
            prosthetics: pro,
            debts: deb,
            clinics: kGenClinics,
            doctorPct: 50,
            frozenRowsOf: frozen);
        expect([
          for (final c in served.clinicRows)
            '${c.name}|${toCents(c.revenue)}|${toCents(c.doctor)}|${toCents(c.clinicShare)}|${toCents(c.lab)}'
        ], [
          for (final c in cref)
            '${c.name}|${toCents(c.revenue)}|${toCents(c.doctor)}|${toCents(c.clinicShare)}|${toCents(c.lab)}'
        ]);
      }
    });

    test('تحاليلُ يومِ دخلها في شهرٍ آخر محسوبةٌ في شهر الدخل (للقرش)', () {
      final s = _svc(g.repos);
      for (final m in months) {
        s.buildMonth(m, 50);
      }
      final rec = g.repos.records.getAll().cast<JMap>();
      for (final m in months) {
        final snap = s.readValid(m, 50)!;
        expect(snap.main['yr/analyses'],
            toCents(analysesRevenue(rec, period: m)),
            reason: m);
      }
    });

    test('حقولُ النسبة الحيّة: لقطةٌ مبنيّةٌ بنسبةٍ تُرفض بنسبةٍ أخرى إن اعتمد عليها',
        () {
      final s = _svc(g.repos);
      for (final m in months) {
        s.buildMonth(m, 50);
      }
      // هذه المجموعةُ فيها صفوفٌ بلا لقطة نسبةٍ ⇒ كلُّ شهرٍ يعتمد.
      for (final m in months.take(6)) {
        expect(s.readValid(m, 50), isNotNull);
        expect(s.readValid(m, 51), isNull, reason: m);
      }
    });

    test('شهرٌ كلُّ صفوفه بلقطة نسبةٍ: لا يعتمد على النسبة الحيّة', () {
      final g2 = GenDb.open();
      addTearDown(g2.dispose);
      final gen = RowGen(7);
      for (var i = 0; i < 6; i++) {
        final v = gen.visit('2024-02-10');
        v['_rateSnapshot'] = {'doctorPct': 40};
        g2.repos.records.upsert(v);
      }
      final s = _svc(g2.repos);
      s.buildMonth('2024-02', 50);
      expect(s.readValid('2024-02', 50), isNotNull);
      expect(s.readValid('2024-02', 12), isNotNull,
          reason: 'لا اعتمادَ ⇒ تغيّرُ النسبة لا يُبطلها');
      final oracle =
          monthKeysOnly(oracleFingerprint(g2.repos, ['2024-02'], 12), ['2024-02']);
      expect(diffMoney(oracle, servedFingerprint(s, ['2024-02'], 12)), isEmpty);
    });
  });

  group('الخدمة: نافذةٌ · جلبٌ · إطفاءٌ · ظلّ', () {
    late GenDb g;
    final months = monthsOfYears([2024]);
    setUp(() {
      g = GenDb.open();
      seedGenerated(g.repos, RowGen(5), months, perMonth: 6);
    });
    tearDown(() => g.dispose());

    test('أشهرُ النافذة (الحديثة) حيّةٌ دائماً ولا تُخزَّن', () {
      final recent = MoneySnapshotService(g.repos, now: () => DateTime(2024, 8, 3));
      // نافذةُ 6 أشهر ⇒ أولُ شهرٍ داخلها 2024-02.
      expect(recent.windowStartMonth(), '2024-02');
      expect(recent.isOldMonth('2024-01'), isTrue);
      expect(recent.isOldMonth('2024-02'), isFalse);
      recent.serveMonth('2024-07', 50);
      expect(recent.builds, 0);
      expect(g.db.query('SELECT 1 FROM money_snapshots'), isEmpty);
      recent.serveMonth('2024-01', 50);
      expect(recent.builds, 1);
      expect(g.db.query("SELECT DISTINCT month m FROM money_snapshots").single['m'],
          '2024-01');
    });

    test('لقطةٌ قديمةٌ وصفوفٌ غيرُ محلية ⇒ needsFetch لا رقمٌ جزئيّ', () {
      var present = true;
      final s = _svc(g.repos, present: (_) => present);
      s.buildMonth('2024-03', 50);
      expect(s.serveMonth('2024-03', 50).source, MoneySource.snapshot);
      s.markStale(month: '2024-03');
      present = false;
      final r = s.serveMonth('2024-03', 50);
      expect(r.needsFetch, isTrue);
      expect(r.money, isNull);
      final y = s.serveYear('2024', 50);
      expect(y.needsFetch, isTrue);
      expect(y.report, isNull);
      expect(y.needsFetchMonths, contains('2024-03'));
      // لقطةٌ صالحةٌ والصفوفُ غائبة ⇒ تُخدَم اللقطة (لا حاجةَ للصفوف).
      present = true;
      s.buildMonth('2024-03', 50);
      present = false;
      expect(s.serveMonth('2024-03', 50).source, MoneySource.snapshot);
    });

    test('مفتاحُ الإطفاء: حسابٌ كاملٌ دائماً ولا قراءةَ/كتابةَ للقطات', () {
      final s = _svc(g.repos);
      s.buildMonth('2024-03', 50);
      final off = _svc(g.repos, enabled: () => false);
      // نغيّر الصفوفَ بلا إبطال (نوقف المحفّزات) فتُظهر اللقطةُ القديمةُ فرقاً:
      g.db.execute("UPDATE money_snapshot_ctl SET v=1 WHERE k='suspend'");
      final rid = g.repos.records
          .getAll()
          .firstWhere((r) => '${r['date']}'.startsWith('2024-03') && r['isDebtPayment'] != 1 && r['isAnalysis'] != 1 && r['payment'] != 'دين')['id'];
      g.repos.records.update('$rid', {'amount': 99999.5});
      g.db.execute("UPDATE money_snapshot_ctl SET v=0 WHERE k='suspend'");
      final stale = s.serveMonth('2024-03', 50); // لقطةٌ فاسدةٌ تُخدَم (لا ظلّ)
      final full = off.serveMonth('2024-03', 50);
      expect(full.source, MoneySource.live);
      expect(stale.money!.diff(full.money!), isNotEmpty);
      final oracle = monthKeysOnly(oracleFingerprint(g.repos, ['2024-03'], 50), ['2024-03']);
      expect(diffMoney(oracle, servedFingerprint(off, ['2024-03'], 50)), isEmpty);
      expect(off.snapshotHits, 0);
    });

    test('الظلُّ: عبثُ قرشٍ واحدٍ يُكتشف ⇒ recordError + إبطال + حسابٌ كامل', () {
      final seen = <Map<String, String>>[];
      final s = MoneySnapshotService(g.repos,
          now: () => kTestNow,
          shadowSampleRate: 1.0,
          onMismatch: (m, d) => seen.add(d));
      s.buildMonth('2024-04', 50);
      final row = g.db.query(
          "SELECT fields FROM money_snapshots WHERE clinic_key='*' AND month='2024-04'");
      expect(row, hasLength(1));
      // +1 قرش على recCash
      final tampered = '${row.first['fields']}'.replaceFirstMapped(
          RegExp(r'"report/recCash":(\d+)'),
          (m) => '"report/recCash":${int.parse(m.group(1)!) + 1}');
      g.db.execute(
          "UPDATE money_snapshots SET fields=? WHERE clinic_key='*' AND month='2024-04'",
          [tampered]);
      final r = s.serveMonth('2024-04', 50);
      expect(seen, hasLength(1));
      expect(seen.single.keys, ['report/recCash'],
          reason: 'يسمّي الحقلَ المعبوثَ به بالضبط');
      expect(r.source, MoneySource.live);
      final oracle = monthKeysOnly(oracleFingerprint(g.repos, ['2024-04'], 50), ['2024-04']);
      final mine = <String, int>{
        for (final e in r.money!.main.entries)
          if (!e.key.startsWith('yt/') && !e.key.startsWith('yr/') && !e.key.startsWith('exp/'))
            '2024-04/${e.key}': e.value
      };
      for (final e in mine.entries) {
        expect(oracle[e.key], e.value, reason: e.key);
      }
      // أُبطلت، وأعاد التقديمُ التالي البناءَ سليماً.
      expect(s.readValid('2024-04', 50), isNull);
      expect(s.serveMonth('2024-04', 50).money!.diff(r.money!), isEmpty);
      expect(s.mismatches, 1);
    });

    test('runWithTriggersSuspended: يرفض خارج معاملة، ويمنع الإبطال داخلها فقط', () {
      final s = _svc(g.repos);
      s.buildMonth('2024-05', 50);
      expect(() => s.runWithTriggersSuspended(() {}), throwsStateError);
      g.db.transaction(() {
        s.runWithTriggersSuspended(() {
          g.db.execute("DELETE FROM records WHERE date LIKE '2024-05%'");
        });
      });
      expect(s.readValid('2024-05', 50), isNotNull,
          reason: 'حذفُ الإخلاء لا يُبطل اللقطةَ التي بُنيت للتوّ');
      expect(
          g.db.query("SELECT v FROM money_snapshot_ctl WHERE k='suspend'").single['v'],
          0);
      // وبعدها الإبطالُ يعمل.
      g.repos.records.upsert(RowGen(1).visit('2024-05-10'));
      expect(s.readValid('2024-05', 50), isNull);
    });

    test('رفعُ calc_version يُسقط كلَّ اللقطات', () {
      final s = _svc(g.repos);
      s.buildMonth('2024-06', 50);
      expect(s.readValid('2024-06', 50), isNotNull);
      g.db.execute('UPDATE money_snapshots SET calc_version = calc_version - 1');
      expect(s.readValid('2024-06', 50), isNull);
    });

    test('الإقلاعُ يُصفّر توقيفاً عالقاً (محاكاةُ انهيار)', () {
      g.db.execute("UPDATE money_snapshot_ctl SET v=1 WHERE k='suspend'");
      for (final stmt in _bootStmts()) {
        g.db.execute(stmt);
      }
      expect(
          g.db.query("SELECT v FROM money_snapshot_ctl WHERE k='suspend'").single['v'],
          0);
    });
  });
}

List<String> _bootStmts() => [
      "INSERT OR REPLACE INTO money_snapshot_ctl(k, v) VALUES ('suspend', 0);",
    ];

({bool inMem, num cash, num xfer, num prosDoc, num prosTotal, num total})
    monthDataOf(MoneyFixture fx, String m) {
  final md = monthData(m,
      records: fx.records, prosthetics: fx.prosthetics, debts: fx.debts);
  return (
    inMem: md.inMem,
    cash: md.cash,
    xfer: md.xfer,
    prosDoc: md.prosDoc,
    prosTotal: md.prosTotal,
    total: md.total
  );
}
