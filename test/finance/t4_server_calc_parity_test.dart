/// T4 — `compute_money_month` (هجرة 0132): تكافؤٌ للقرش مع حساب التطبيق + بوّابةُ الثقة على الجهاز.
///
/// ⚠ ما يُثبته هذا الاختبار: أنّ **وصفَ منطق SQL** (المنفَّذ مستقلاً في fake_money_compute.dart)
/// يساوي حسابَ التطبيق للقرش على هذه المعطيات. لا يُثبت أنّ نصَّ SQL نفسَه صحيح — لم يُنفَّذ على
/// PostgreSQL (انظر T4_REPORT.md). حارسُ الإنتاج هو بوّابةُ التكافؤ على الجهاز.
library;

import 'package:dental_clinic_flutter/core/money.dart' show toCents;
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/fake_money_compute.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart';
import 'package:dental_clinic_flutter/data/sync/money_coverage.dart';
import 'package:dental_clinic_flutter/data/sync/range_fetch.dart';
import 'package:dental_clinic_flutter/features/finance/money_snapshot_sync.dart';
import 'package:dental_clinic_flutter/features/finance/money_snapshots.dart';
import 'package:flutter_test/flutter_test.dart';

import '../m164_sync_device.dart' show FakeServerBundle, SyncDevice;
import 'money_snapshot_support.dart';

const _months = ['2023-01', '2023-02', '2023-03', '2023-04'];

FakeSyncServer _serverFrom(Repositories r) {
  final s = FakeSyncServer();
  var n = 0;
  void put(String e, List<Object?> rows) {
    s.rows[e] = {
      for (final row in rows.cast<Map<String, Object?>>())
        '${row['id']}': SrvRow(
            payload: Map<String, Object?>.of(row),
            hlc: null,
            deleted: false,
            serverSeq: ++n,
            txid: n),
    };
  }

  put('records', r.records.getAll());
  put('prosthetics', r.prosthetics.getAll());
  put('debts', r.debts.getAll());
  put('expenses', r.expenses.getAll());
  return s;
}

/// صفوفٌ يدويةٌ تستهدف القواعد الدقيقة (أرقامٌ عربية، مرادفاتُ الكاش، تقريبُ النصف…).
void _seedHand(GenDb g) {
  final r = g.repos;
  const clinic = 'الصفوة';
  var n = 0;
  Map<String, Object?> rec(String date, Object amount, String payment,
          {Map<String, Object?> extra = const {}}) =>
      {
        'id': 'hand-${n++}',
        'name': 'مريض',
        'date': date,
        'service': 'حشو',
        'amount': amount,
        'clinic': clinic,
        'payment': payment,
        'isDebt': 0,
        'isPros': 0,
        'isDebtPayment': 0,
        ...extra,
      };
  for (final m in _months) {
    r.records.upsert(rec('$m-03', '١٢٣٫٥٠', ' نقد '));
    r.records.upsert(rec('$m-04', 0.025, 'كاش')); // 2.5 قرشاً: النصفُ بعيداً عن الصفر
    r.records.upsert(rec('$m-05', 0.005, 'نقدي'));
    r.records.upsert(rec('$m-06', '۴۵٫۲۵', 'تحويل'));
    r.records.upsert(rec('$m-07', 80, 'كاش',
        extra: {'service': 'مراجعة'})); // توثيقٌ: يُستثنى من الدخل
    r.records.upsert(rec('$m-08', 60, 'دين')); // طريقةُ «دين»: لا تدخل
  }
  // دَينُ تركيبات + دفعاتٌ بأشكال حقولٍ مختلفة (مفتاحُ _labAmount / _fullAmount / بلا لقطة).
  final d = {
    'id': 'hand-pdebt',
    'name': 'مريض',
    'date': '2023-01-09',
    'clinic': clinic,
    'type': 'prosthetic',
    'total': 900,
    'totalAmount': 900,
    'total_amount': 900,
    'remaining': 900,
    'paid_amount': 0,
    'status': 'unpaid',
    'installments': <Object?>[],
  };
  r.debts.upsert(d);
  r.records.upsert(rec('2023-02-11', 200, 'كاش', extra: {
    'isDebtPayment': 1,
    'debtId': 'hand-pdebt',
    '_docAmount': 70,
    '_fullAmount': 210,
    '_labAmount': 40.55,
    '_rateSnapshot': {'doctorPct': 40},
  }));
  r.records.upsert(rec('2023-03-11', '٣٠٠', 'نقد', extra: {
    'isDebtPayment': 1,
    'debtId': 'hand-pdebt',
    '_docAmount': '١٠٠٫٣٣',
    '_fullAmount': '٣٣٠',
  }));
  r.records.upsert(rec('2023-04-11', 120, 'تحويل', extra: {
    'isDebtPayment': 1,
    'debtId': 'hand-pdebt',
    '_rateSnapshot': {'doctorPct': 45},
  }));
  // تحليلٌ تاريخُه في شهرٍ ويومُ دخلِه في شهرٍ آخر.
  r.records.upsert(rec('2023-01-30', 55.55, 'كاش',
      extra: {'isAnalysis': 1, 'incomeDate': '2023-02-02', 'service': 'تحليل'}));
  // تركيبةٌ بلا لقطةِ نسبةٍ ومصروفٌ بنصٍّ عربيٍّ.
  r.prosthetics.upsert({
    'id': 'hand-pros',
    'name': 'مريض',
    'date': '2023-02-15',
    'clinic': clinic,
    'amount': 0,
    'total': 480.5,
    'labValue': 110.25,
    'doctorShare': 185.13,
    'clinicShare': 185.12,
    'payment': 'نقد',
    'isDebt': 0,
  });
  r.expenses.upsert({
    'id': 'hand-exp',
    'category': 'other',
    'title': 'م',
    'amount': 33.3,
    'date': '2023-02-20',
    'payment': 'كاش'
  });
}

MonthMoney _srv(FakeSyncServer s, String m, num pct,
    {Set<String> dev = const {}}) {
  final rows = fakeComputeMoneyMonth(
      rows: s.rows, month: m, doctorPct: pct, deviations: dev);
  final x = serverRowsToMoney(rows, m);
  expect(x, isNotNull, reason: 'شكلُ ناتج الخادم $m');
  return x!;
}

void main() {
  group('تكافؤُ حساب الخادم (الوصفُ المنفَّذ مستقلاً) مع buildMonth — للقرش', () {
    late GenDb g;
    late FakeSyncServer srv;
    late MoneySnapshotService svc;
    setUpAll(() {
      g = GenDb.open();
      seedGenerated(g.repos, RowGen(11), _months, perMonth: 14);
      _seedHand(g);
      srv = _serverFrom(g.repos);
      svc = MoneySnapshotService(g.repos,
          now: () => kTestNow, shadowSampleRate: 0.0);
    });
    tearDownAll(() => g.dispose());

    test('كلُّ مفتاحٍ وكلُّ عيادةٍ وuses_fallback — عدّة نِسَب', () {
      final nonZero = <String>{};
      var usesTrue = 0;
      for (final pct in [50, 0, 37.5, 100]) {
        for (final m in _months) {
          final local = svc.computeLive(m, pct);
          final server = _srv(srv, m, pct);
          final d = serverCalcDiff(local.money, server);
          expect(d, isEmpty, reason: '$m pct=$pct $d');
          // المقارنةُ الصارمةُ أيضاً (الترتيبُ كاملاً) حين لا تعادلَ إيراد.
          expect(local.money.diff(server), isEmpty, reason: '$m pct=$pct strict');
          final rows = fakeComputeMoneyMonth(
              rows: srv.rows, month: m, doctorPct: pct);
          expect(rows.any((r) => r.usesFallback != local.usesFallback), isFalse,
              reason: '$m uses_fallback');
          if (local.usesFallback) usesTrue++;
          for (final e in local.money.main.entries) {
            if (e.value != 0) nonZero.add(e.key);
          }
          expect(local.money.main.length, 36);
        }
      }
      expect(usesTrue, greaterThan(0));
      // المقارنةُ ليست فارغة: كلُّ المفاتيح ما عدا قلةً غيرُ صفرية في المعطيات.
      expect(nonZero.length, greaterThanOrEqualTo(34),
          reason: 'صفريّة: ${{...(svc.computeLive('2023-02', 50).money.main.keys)}.difference(nonZero)}');
    });

    test('مصروفاتُ الشهر تساوي monthExpenseTotals', () {
      for (final m in _months) {
        expect(_srv(srv, m, 50).main['exp/total'],
            toCents(g.repos.expenses.monthExpenseTotals(m).total));
      }
    });

    test('عضو: عياداتُه فقط وبلا «*»', () {
      final rows = fakeComputeMoneyMonth(
          rows: srv.rows,
          month: '2023-02',
          doctorPct: 50,
          memberClinics: ['الصفوة']);
      expect(rows.any((r) => r.clinicKey == '*'), isFalse);
      expect(rows.every((r) => r.clinicKey == 'c:الصفوة'), isTrue);
      final all = fakeComputeMoneyMonth(
          rows: srv.rows, month: '2023-02', doctorPct: 50);
      final mine = all.firstWhere((r) => r.clinicKey == 'c:الصفوة');
      expect(rows.single.fields, mine.fields);
    });

    test('🔴 شواهدُ سلبية: كسرُ قاعدةٍ واحدةٍ يُكسر التكافؤ', () {
      for (final dev in const [
        'nakdAsTransfer',
        'ignoreIncomeDate',
        'fullAmountIgnored',
        'halfEven',
      ]) {
        var broke = false;
        for (final m in _months) {
          final local = svc.computeLive(m, 50);
          final bad = _srv(srv, m, 50, dev: {dev});
          if (serverCalcDiff(local.money, bad).isNotEmpty) broke = true;
        }
        expect(broke, isTrue, reason: 'الانحرافُ «$dev» لم يُكشف');
      }
    });

    test('شهرٌ فارغٌ: أصفارٌ وبلا عيادات', () {
      final m = _srv(srv, '2019-05', 50);
      expect(m.clinics, isEmpty);
      expect(m.main.values.every((v) => v == 0), isTrue);
    });
  });

  group('uses_fallback: لقطاتٌ كاملة', () {
    test('كلُّ الصفوف بلقطة ودفعاتُ التركيبات بـ_labAmount ⇒ false؛ بدونه ⇒ مسبارُ 0/100 ⇒ true', () {
      for (final withLab in [true, false]) {
        final g = GenDb.open();
        addTearDown(g.dispose);
        final r = g.repos;
        r.debts.upsert({
          'id': 'pd1', 'name': 'م', 'date': '2023-01-02', 'clinic': 'ع1',
          'type': 'prosthetic', 'total': 500, 'remaining': 500,
          'paid_amount': 0, 'status': 'unpaid', 'installments': <Object?>[],
        });
        r.records.upsert({
          'id': 'v1', 'name': 'م', 'date': '2023-01-05', 'service': 'حشو',
          'amount': 100, 'clinic': 'ع1', 'payment': 'كاش', 'isDebt': 0,
          'isPros': 0, 'isDebtPayment': 0, '_rateSnapshot': {'doctorPct': 40},
        });
        r.records.upsert({
          'id': 'v2', 'name': 'م', 'date': '2023-01-06', 'service': 'دفعة',
          'amount': 200, 'clinic': 'ع1', 'payment': 'كاش', 'isDebtPayment': 1,
          'debtId': 'pd1', '_docAmount': 60, '_fullAmount': 200,
          if (withLab) '_labAmount': 30,
          '_rateSnapshot': {'doctorPct': 40},
        });
        final srv = _serverFrom(r);
        final svc = MoneySnapshotService(r, now: () => kTestNow, shadowSampleRate: 0);
        final local = svc.computeLive('2023-01', 50);
        final rows = fakeComputeMoneyMonth(rows: srv.rows, month: '2023-01', doctorPct: 50);
        expect(local.usesFallback, !withLab);
        expect(rows.first.usesFallback, local.usesFallback);
        expect(serverCalcDiff(local.money, serverRowsToMoney(rows, '2023-01')!), isEmpty);
      }
    });
  });

  group('بوّابةُ الثقة على الجهاز (مزامنةٌ حقيقيةٌ بين جهازين)', () {
    final now = DateTime.now();
    String ymd(DateTime d) =>
        '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    DateTime mo(int back) => DateTime(now.year, now.month - back, 10);
    final d1 = ymd(mo(9)), d2 = ymd(mo(11)), d3 = ymd(mo(13));
    final months = [d1, d2, d3].map((d) => d.substring(0, 7)).toList()..sort();
    // T1: الجهازُ الجديدُ يحمل الشهرَ الحاليَّ وحده ⇒ الفحصُ عليه.
    final recent = ymd(DateTime(now.year, now.month, 1));
    const num pct = 40;

    Future<void> pushAll(SyncDevice d) async {
      for (var i = 0; i < 50; i++) {
        await d.engine.runCycle('push');
        if (d.engine.getEngineStatus().pending == 0) break;
      }
    }

    Future<FakeServerBundle> bundle() async {
      final b = FakeServerBundle();
      final r = b.a.repos;
      r.patients.upsertLocal({'id': 'pt1', 'name': 'سالم'});
      var n = 0;
      for (final d in [d1, d2, d3]) {
        for (final clinic in ['ع1', 'ع2']) {
          n++;
          r.records.upsertLocal({'id': 'r$n', 'date': d, 'name': 'سالم', 'clinic': clinic, 'payment': n.isEven ? 'كاش' : 'نقد', 'amount': 33.35 + n, 'service': 'حشو'});
        }
        r.prosthetics.upsertLocal({'id': 'p$d', 'date': d, 'name': 'سالم', 'clinic': 'ع1', 'total': 300.10, 'labValue': 100.05, 'doctorShare': 100, 'clinicShare': 100.05, 'payment': 'كاش'});
        r.expenses.upsertLocal({'id': 'e$d', 'date': d, 'category': 'مواد', 'amount': 12.34, 'payment': 'كاش'});
      }
      r.records.upsertLocal({'id': 'r_new', 'date': recent, 'name': 'سالم', 'clinic': 'ع1', 'payment': 'كاش', 'amount': 100, 'service': 'حشو'});
      // الفحصُ يجري على الشهر الحديث: لا بدّ أن يحوي «نقد» ليُكشف انحرافُ قاعدة الكاش.
      r.records.upsertLocal({'id': 'r_new2', 'date': recent, 'name': 'سالم', 'clinic': 'ع2', 'payment': 'نقد', 'amount': 41.5, 'service': 'حشو'});
      r.debts.upsertLocal({'id': 'd1', 'type': 'treatment', 'date': d1, 'clinic': 'ع1', 'name': 'سالم', 'total': 200, 'paidAmount': 20.15, 'remaining': 179.85, 'status': 'partial', 'installments': [{'id': 'i1', 'amount': 20.15, 'date': d1}]});
      r.records.upsertLocal({'id': 'r_dp', 'date': d1, 'name': 'سالم', 'clinic': 'ع1', 'payment': 'كاش', 'amount': 20.15, 'isDebtPayment': 1, 'debtId': 'd1', 'service': 'دفعة دين'});
      await pushAll(b.a);
      await b.a.sync();
      await b.a.sync();
      return b;
    }

    MoneySnapshotService svcA(SyncDevice a) =>
        MoneySnapshotService(a.repos, buildOnServe: false, shadowSampleRate: 0);
    MoneySnapshotService svcB(SyncDevice b, FakeEntityRangeFetch f) =>
        MoneySnapshotService(b.repos,
            buildOnServe: false,
            shadowSampleRate: 0,
            rowsPresent: (m) =>
                moneyCoverage(b.ctx, f, (first: m, last: m)).covered);

    ServerCalcOptions opts(SyncDevice d, {bool owner = true, bool on = true}) =>
        ServerCalcOptions(
          isOwner: () => owner,
          enabled: () => on,
          verifyMonths: () => [recent.substring(0, 7), ymd(now).substring(0, 7)],
        );

    test('تكافؤٌ ⇒ موثوق ⇒ جهازٌ جديدٌ يحصل على الأشهر القديمة بلا جلبٍ خام ويرفعُها', () async {
      final b = await bundle();
      addTearDown(b.dispose);
      final a = svcA(b.a);
      final truth = {for (final m in months) m: a.computeLive(m, pct).money};

      syncFlags.fastFirstSync = true;
      await b.b.sync();
      final fetch = FakeEntityRangeFetch(b.server);
      final sb = svcB(b.b, fetch);
      for (final m in months) {
        expect(sb.serveMonth(m, pct).source, MoneySource.needsFetch);
      }
      expect(b.server.snapshotStore, isEmpty, reason: 'لا جهازَ رفع لقطةً');

      final got = await downloadMoneySnapshots(b.b.ctx, sb, months, pct,
          serverCalc: opts(b.b));
      expect(got, months.toSet());
      expect(fetch.calls, isEmpty, reason: 'لا جلبَ خاماً');
      expect(serverCalcTrusted(b.b.ctx), isTrue);
      expect(b.server.computeCalls, greaterThanOrEqualTo(months.length));
      for (final m in months) {
        final s = sb.serveMonth(m, pct);
        expect(s.source, MoneySource.snapshot);
        expect(s.money!.diff(truth[m]!), isEmpty, reason: m);
      }
      // رُفعت لقطاتُه بالبصمة الحالية ⇒ جهازٌ ثالثٌ يحصل عليها من get_money_snapshots.
      expect(b.server.snapshotStore.keys.where((k) => k.startsWith('*|')).length,
          months.length);
      final calls = b.server.computeCalls;
      // الحكمُ مخزَّنٌ: لا فحصَ ثانياً.
      expect(await verifyServerCalcParity(b.b.ctx, sb, [recent.substring(0, 7)], pct, isOwner: true),
          ServerCalcVerdict.trusted);
      expect(b.server.computeCalls, calls);
    });

    test('🔴 شاهدٌ سلبي: خادمٌ بقاعدةٍ مكسورة ⇒ غيرُ موثوق ⇒ لا يُستعمل أبداً', () async {
      final b = await bundle();
      addTearDown(b.dispose);
      b.server.computeDeviations = {'nakdAsTransfer'};
      syncFlags.fastFirstSync = true;
      await b.b.sync();
      final fetch = FakeEntityRangeFetch(b.server);
      final sb = svcB(b.b, fetch);
      final got = await downloadMoneySnapshots(b.b.ctx, sb, months, pct,
          serverCalc: opts(b.b));
      expect(got, isEmpty);
      final st = readServerCalcState(b.b.ctx)!;
      expect(st.trusted, isFalse);
      expect(st.diff, isNotEmpty);
      expect(serverCalcTrusted(b.b.ctx), isFalse);
      for (final m in months) {
        expect(sb.serveMonth(m, pct).source, MoneySource.needsFetch);
      }
      expect(b.server.snapshotStore, isEmpty);
      // حتى لو أُصلح الخادمُ لاحقاً: الحكمُ لهذه النسخة ثابتٌ ولا يُعاد النداء.
      b.server.computeDeviations = {};
      final calls = b.server.computeCalls;
      final again = await downloadMoneySnapshots(b.b.ctx, sb, months, pct,
          serverCalc: opts(b.b));
      expect(again, isEmpty);
      expect(b.server.computeCalls, calls);
    });

    test('الدالةُ غائبة / المفتاح مُطفأ / ليس مالكاً ⇒ لا استعمال ولا حكم', () async {
      final b = await bundle();
      addTearDown(b.dispose);
      syncFlags.fastFirstSync = true;
      await b.b.sync();
      final fetch = FakeEntityRangeFetch(b.server);
      final sb = svcB(b.b, fetch);

      b.server.computeMissing = true;
      expect(await downloadMoneySnapshots(b.b.ctx, sb, months, pct, serverCalc: opts(b.b)), isEmpty);
      expect(readServerCalcState(b.b.ctx), isNull);
      b.server.computeMissing = false;

      b.server.computeCalls = 0;
      expect(await downloadMoneySnapshots(b.b.ctx, sb, months, pct, serverCalc: opts(b.b, on: false)), isEmpty);
      expect(await downloadMoneySnapshots(b.b.ctx, sb, months, pct, serverCalc: opts(b.b, owner: false)), isEmpty);
      expect(await downloadMoneySnapshots(b.b.ctx, sb, months, pct), isEmpty);
      expect(b.server.computeCalls, 0);
      expect(readServerCalcState(b.b.ctx), isNull);

      // مطفأٌ افتراضياً حتى تُسرَّع compute_money_month (بلاغ 2026-10-23).
      expect(serverMoneyCalcEnabled({}), isFalse);
      expect(serverMoneyCalcEnabled({'serverMoneyCalc': true}), isTrue);
      expect(serverMoneyCalcEnabled({'serverMoneyCalc': false}), isFalse);
      expect(serverMoneyCalcEnabled({'serverMoneyCalc': 'false'}), isFalse);
    });

    test('لا شهرَ محليٌّ مؤهَّل (جهازٌ بلا بيانات حديثة) ⇒ لا حكمَ ولا استعمال', () async {
      final b = await bundle();
      addTearDown(b.dispose);
      final sb = svcA(b.a);
      final v = await verifyServerCalcParity(b.a.ctx, sb, const ['2001-01'], pct, isOwner: true);
      expect(v, ServerCalcVerdict.noEligibleMonths);
      expect(readServerCalcState(b.a.ctx), isNull);
    });
  });
}
