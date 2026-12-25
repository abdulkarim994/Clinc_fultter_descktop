/// م-مرحلة5 — **تغطيةُ بيانات المال + جلبُ الناقص من السحابة**.
///
/// جهازان على خادمٍ مزيّفٍ واحد (`FakeServerBundle`) وقناةُ النطاق المزيّفة
/// (`FakeEntityRangeFetch` — دلالةُ `fetch_entity_range` حرفياً):
///   • A يكتب تاريخاً كاملاً (يناير + فبراير) ويرفعه.
///   • B لم يسحب قطّ (لا مؤشر) ⇒ **غيرُ مغطّى** (شاهدٌ سلبي).
///   • B يجلب فبراير ⇒ مغطّى، **وتقريرُ فبراير عليه = تقريرُ A بالقرش**،
///     بما فيه دفعةُ دينِ تركيبةٍ دينُها من يناير.
///   • 🔴 شاهدٌ سلبي للديون المُشار إليها: جلبُ «شهرِ فبراير وحدَه» بلا
///     الديون السابقة يُصنِّف تلك الدفعةَ دفعةً عادية ⇒ التقريرُ يختلف.
///   • بلا اتصال ⇒ `offline` بلا نداء، ويبقى غيرَ مغطّى.
///   • التاريخُ الكامل (مؤشرُ السحب) ⇒ مغطّى بلا نداء؛ والإخلاءُ يُبطله.
///   • التعذّرُ لا يُسجِّل شهراً، والوضعُ المحليُّ (بلا قناة) مغطّى دائماً.
///
/// لا أزمنةَ في التوقّعات، والتواريخُ ثابتةٌ في 2025.
library;

import 'dart:convert' show jsonEncode;

import 'package:dental_clinic_flutter/core/money.dart' show toCents;
import 'package:dental_clinic_flutter/data/sync/db_sync.dart'
    show setMetaValue;
import 'package:dental_clinic_flutter/data/sync/money_coverage.dart';
import 'package:dental_clinic_flutter/data/sync/range_fetch.dart';
import 'package:dental_clinic_flutter/data/sync/space_maintenance.dart'
    show evictedIndex, evictedIndexKey;
import 'package:dental_clinic_flutter/features/finance/analyses_filter.dart';
import 'package:dental_clinic_flutter/features/finance/money_tables.dart';
import 'package:dental_clinic_flutter/features/finance/money_coverage_banner.dart';
import 'package:dental_clinic_flutter/features/finance/money_coverage_registry.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../m164_sync_device.dart' show FakeServerBundle, SyncDevice;
import 'money_fingerprint.dart';

const _jan = '2025-01';
const _feb = '2025-02';
const MoneyMonths _febOnly = (first: _feb, last: _feb);
const MoneyMonths _janOnly = (first: _jan, last: _jan);

Future<void> _pushAll(SyncDevice d) async {
  for (var i = 0; i < 50; i++) {
    await d.engine.runCycle('push');
    if (d.engine.getEngineStatus().pending == 0) break;
  }
}

// ملاحظة (اكتُشفت بأول تشغيل حقيقي): المدفوعُ والمتبقي والحالةُ في الدَّين **تُشتقّ
// من مصفوفة installments وحدَها** (merge/recompute.dart). دَينٌ بمدفوعٍ بلا دفعاتٍ
// يُصفَّر عند الدمج الثاني — فبياناتُ الاختبار تحمل الدفعاتِ كما يكتبها التطبيق.
void _seed(SyncDevice a) {
  final r = a.repos;
  for (final row in <JMap>[
    {'id': 'r1', 'date': '$_jan-10', 'name': 'سالم', 'clinic': 'ع1', 'payment': 'كاش', 'amount': 100, 'service': 'حشو'},
    {'id': 'r2', 'date': '$_feb-05', 'name': 'سالم', 'clinic': 'ع1', 'payment': 'نقد', 'amount': 200, 'service': 'حشو'},
    {'id': 'r4', 'date': '$_feb-07', 'name': 'منى', 'clinic': 'ع1', 'payment': 'تحويل', 'amount': 300, 'service': 'حشو'},
    // 🔴 دفعةُ دينِ تركيبةٍ في فبراير — دينُها (d1) مؤرَّخٌ في يناير.
    {'id': 'rp', 'date': '$_feb-10', 'name': 'سالم', 'clinic': 'ع1', 'payment': 'كاش', 'amount': 300, 'isDebtPayment': 1, 'debtId': 'd1', 'service': 'تركيبات (دفعة)'},
    {'id': 'rd', 'date': '$_feb-15', 'name': 'منى', 'clinic': 'ع1', 'payment': 'تحويل', 'amount': 50, 'isDebtPayment': 1, 'debtId': 'd2', 'service': 'دفعة دين'},
  ]) {
    r.records.upsertLocal(row);
  }
  r.prosthetics.upsertLocal({'id': 'p1', 'date': '$_jan-12', 'name': 'سالم', 'clinic': 'ع1', 'payment': 'دين', 'total': 1000, 'isDebt': 1, 'labValue': 400, 'prosType': 'جسر'});
  r.prosthetics.upsertLocal({'id': 'p2', 'date': '$_feb-20', 'name': 'منى', 'clinic': 'ع1', 'payment': 'كاش', 'total': 500, 'isDebt': 0, 'labValue': 100, 'doctorShare': 200, 'clinicShare': 200, 'prosType': 'تاج'});
  r.debts.upsertLocal({'id': 'd1', 'type': 'prosthetic', 'prostheticId': 'p1', 'date': '$_jan-12', 'clinic': 'ع1', 'name': 'سالم', 'total': 1000, 'paidAmount': 300, 'remaining': 700, 'status': 'partial', 'installments': [{'id': 'i1', 'amount': 300, 'date': '$_feb-10'}]});
  r.debts.upsertLocal({'id': 'd2', 'type': 'treatment', 'date': '$_feb-01', 'clinic': 'ع1', 'name': 'منى', 'total': 200, 'paidAmount': 50, 'remaining': 150, 'status': 'partial', 'installments': [{'id': 'i2', 'amount': 50, 'date': '$_feb-15'}]});
  r.debts.upsertLocal({'id': 'unrelated-old', 'date': '2024-01-01', 'type': 'treatment', 'total': 50});
  r.expenses.upsertLocal({'id': 'e1', 'date': '$_feb-03', 'category': 'other', 'title': 'بند', 'amount': 30, 'payment': 'كاش'});
}

/// بصمةُ فبراير وحدَه (حقولُ الشهر — لا السنة، فـB لا يملك يناير بالضرورة).
Map<String, int> _febFp(SyncDevice d) {
  final f = moneyFingerprint(
    records: d.repos.records.getAll().cast<JMap>(),
    prosthetics: d.repos.prosthetics.getAll().cast<JMap>(),
    debts: d.repos.debts.getAll().cast<JMap>(),
    months: const [_feb],
    clinics: const ['ع1'],
    doctorPct: 50,
  );
  return {
    for (final e in f.entries)
      if (e.key.startsWith('$_feb/')) e.key: e.value,
  };
}

Future<FakeServerBundle> _seeded() async {
  final b = FakeServerBundle();
  _seed(b.a);
  await _pushAll(b.a);
  return b;
}

void main() {
  group('أمديةُ الأشهر', () {
    test('نصفُ مفتوح ومغلق وفاسد', () {
      expect(moneyMonthsOfHalfOpen('2025-02', '2025-03'),
          (first: '2025-02', last: '2025-02'));
      expect(moneyMonthsOfHalfOpen('2024-01', '2026-01'),
          (first: '2024-01', last: '2025-12'));
      expect(moneyMonthsOfHalfOpen('2025-02-10', '2025-03-01'),
          (first: '2025-02', last: '2025-02'));
      expect(moneyMonthsOfHalfOpen('2025-02-10', '2025-03-02'),
          (first: '2025-02', last: '2025-03'));
      expect(moneyMonthsOfHalfOpen('', ''), isNull);
      expect(moneyMonthsOfHalfOpen('2025-13', '2026-01'), isNull);
      expect(moneyMonthsOfClosed('2025-02-01', '2025-03-15'),
          (first: '2025-02', last: '2025-03'));
      expect(moneyMonthsOfClosed('', '2025-03-15'), isNull);
      expect(monthsIn((first: '2024-11', last: '2025-02')),
          ['2024-11', '2024-12', '2025-01', '2025-02']);
      expect(monthEndYmd('2024-02'), '2024-02-29');
      expect(monthEndYmd('2025-12'), '2025-12-31');
    });
  });

  group('التغطية والجلب', () {
    test('🔴 جهازٌ بلا تاريخٍ كامل: فبراير غيرُ مغطّى (شاهدٌ سلبي)', () async {
      final b = await _seeded();
      addTearDown(b.dispose);
      final fetch = FakeEntityRangeFetch(b.server);
      expect(hasFullHistory(b.b.ctx), isFalse);
      final cov = moneyCoverage(b.b.ctx, fetch, _febOnly);
      expect(cov.covered, isFalse);
      expect(cov.missing, containsAll(['records|$_feb', 'debts|$_feb']));
      // والمصدرُ المحليُّ (بلا قناة) هو الحقيقة كلُّها ⇒ مغطّى.
      expect(moneyCoverage(b.b.ctx, null, _febOnly).covered, isTrue);
      expect(fetch.calls, isEmpty, reason: 'الفحصُ لا يسأل الخادم');
    });

    test('جلبُ الناقص يدمج الصفوف، وتقريرُ فبراير = تقريرُ الجهاز الكامل بالقرش',
        () async {
      final b = await _seeded();
      addTearDown(b.dispose);
      final fetch = FakeEntityRangeFetch(b.server);

      final r = await ensureMoneyMonthsLoaded(b.b.ctx, fetch, _febOnly);
      expect(r, RangeLoadResult.loaded);
      expect(moneyCoverage(b.b.ctx, fetch, _febOnly).covered, isTrue);

      // الصفوفُ دُمجت محلياً (لا تكرار: معرّفٌ واحدٌ لكلِّ صفّ).
      final ids = {for (final x in b.b.repos.records.getAll()) '${x['id']}'};
      expect(ids, {'r2', 'r4', 'rp', 'rd'});
      expect(b.b.repos.records.getAll().length, 4);
      // Exact missing debt only; unrelated historical debt is never loaded.
      expect({for (final d in b.b.repos.debts.getAll()) '${d['id']}'},
          containsAll(['d1', 'd2']));
      expect(fetch.calls.where((c) => c.entity == 'debts' && c.from == ''),
          isEmpty);
      expect(fetch.debtReferenceCalls.single.debtIds, ['d1']);
      expect(b.b.repos.debts.getByIds(['unrelated-old']), isEmpty);

      final full = _febFp(b.a);
      final got = _febFp(b.b);
      expect(full['$_feb/report/grandTotal'], greaterThan(0));
      expect(diffMoney(full, got), isEmpty,
          reason: formatMoneyDiff(diffMoney(full, got)));
      // والمصروفات (للصافي) كذلك.
      expect(toCents(b.b.repos.expenses.monthExpenseTotals(_feb).total),
          toCents(b.a.repos.expenses.monthExpenseTotals(_feb).total));

      // مغطّى الآن ⇒ لا نداءَ جديد.
      final n = fetch.calls.length;
      final refs = fetch.debtReferenceCalls.length;
      expect(await ensureMoneyMonthsLoaded(b.b.ctx, fetch, _febOnly),
          RangeLoadResult.loaded);
      expect(fetch.calls.length, n);
      expect(fetch.debtReferenceCalls.length, refs);
    });

    test('🔴 جلبُ «الشهر وحده» بلا ديونه السابقة يُفسد التصنيف (الشاهد يميّز)',
        () async {
      final b = await _seeded();
      addTearDown(b.dispose);
      final naive = SyncDevice('N', b.server);
      addTearDown(naive.dispose);
      final fetch = FakeEntityRangeFetch(b.server);
      for (final e in kMoneyEntities) {
        final r = await loadEntityRange(naive.ctx, fetch,
            entity: e, from: '$_feb-01', to: '$_feb-28');
        expect(r.result, RangeLoadResult.loaded);
      }
      final full = _febFp(b.a);
      final got = _febFp(naive);
      expect(diffMoney(full, got), isNotEmpty,
          reason: 'دفعةُ دينِ التركيبة تُحسب دفعةً عادية بلا دينها');
      // ونظامُ التغطية يرفض اعتبارَه مغطّى: إشارةُ دينٍ ناقصة.
      markMoneyMonthsFetched(naive.ctx, 'records', const [_feb]);
      markMoneyMonthsFetched(naive.ctx, 'prosthetics', const [_feb]);
      markMoneyMonthsFetched(naive.ctx, 'debts', const [_feb]);
      markMoneyMonthsFetched(naive.ctx, 'expenses', const [_feb]);
      final cov = moneyCoverage(naive.ctx, fetch, _febOnly);
      expect(cov.missing, isEmpty);
      expect(cov.debtRefsMissing, isTrue);
      expect(cov.covered, isFalse);
    });

    test('cross-month analysis income is fetched before certifying coverage', () async {
      final b = await _seeded();
      addTearDown(b.dispose);
      b.a.repos.records.upsertLocal({
        'id': 'analysis-old', 'date': '2024-12-31', 'incomeDate': '2025-02-02',
        'isAnalysis': 1, 'amount': 45.15, 'payment': 'نقد',
      });
      b.a.repos.records.upsertLocal({
        'id': 'unrelated-old-record', 'date': '2024-12-31',
        'incomeDate': '2025-02-02', 'amount': 500, 'payment': 'كاش',
      });
      await _pushAll(b.a);
      final fetch = FakeEntityRangeFetch(b.server);
      final results = await Future.wait([
        ensureMoneyMonthsLoaded(b.b.ctx, fetch, _febOnly),
        ensureMoneyMonthsLoaded(b.b.ctx, fetch, _febOnly),
      ]);
      expect(results, [RangeLoadResult.loaded, RangeLoadResult.loaded]);
      expect(fetch.incomeCalls, [_feb]);
      expect(b.b.repos.records.getByIds(['analysis-old']), hasLength(1));
      expect(b.b.repos.records.getByIds(['unrelated-old-record']), isEmpty);
      final rows = moneyRecordsForRange(b.b.repos, _feb, '2025-03');
      final totals = monthAnalysesTotals(rows, month: _feb);
      expect(toCents(totals.cash), 4515);
      expect(moneyCoverage(b.b.ctx, fetch, _febOnly).covered, isTrue);
      await ensureMoneyMonthsLoaded(b.b.ctx, fetch, _febOnly);
      expect(fetch.incomeCalls, [_feb], reason: 'no repeated read while covered');
    });

    test('بلا اتصال: offline بلا نداء، ويبقى غيرَ مغطّى', () async {
      final b = await _seeded();
      addTearDown(b.dispose);
      final fetch = FakeEntityRangeFetch(b.server);
      b.b.ctx.isOnline = () => false;
      expect(await ensureMoneyMonthsLoaded(b.b.ctx, fetch, _febOnly),
          RangeLoadResult.offline);
      expect(fetch.calls, isEmpty);
      expect(moneyCoverage(b.b.ctx, fetch, _febOnly).covered, isFalse);
      expect(b.b.repos.records.getAll(), isEmpty);
      // وعند عودة الاتصال يُجلب.
      b.b.ctx.isOnline = () => true;
      expect(await ensureMoneyMonthsLoaded(b.b.ctx, fetch, _febOnly),
          RangeLoadResult.loaded);
      expect(moneyCoverage(b.b.ctx, fetch, _febOnly).covered, isTrue);
    });

    test('التعذّرُ لا يُسجّل شهراً (لا اكتمالَ مُدّعى)', () async {
      final b = await _seeded();
      addTearDown(b.dispose);
      final fetch = FakeEntityRangeFetch(b.server)..failNext = true;
      expect(await ensureMoneyMonthsLoaded(b.b.ctx, fetch, _febOnly),
          RangeLoadResult.failed);
      final cov = moneyCoverage(b.b.ctx, fetch, _febOnly);
      expect(cov.covered, isFalse);
      expect(cov.missing, contains('records|$_feb'));
    });

    test('التاريخُ الكامل (مؤشرُ السحب) يغطّي بلا نداء — والإخلاءُ يُبطله',
        () async {
      final b = await _seeded();
      addTearDown(b.dispose);
      final fetch = FakeEntityRangeFetch(b.server);
      // شاهدٌ سلبي قبل السحب.
      expect(moneyCoverage(b.b.ctx, fetch, _janOnly).covered, isFalse);
      await b.b.sync();
      expect(hasFullHistory(b.b.ctx), isTrue);
      expect(moneyCoverage(b.b.ctx, fetch, _janOnly).covered, isTrue);
      expect(moneyCoverage(b.b.ctx, fetch, (first: '2019-01', last: '2025-12'))
              .covered,
          isTrue);
      expect(fetch.calls, isEmpty);

      // شهرٌ أُخليت سجلاتُه محلياً ⇒ غيرُ مغطّى رغم المؤشر.
      setMetaValue(b.b.db, evictedIndexKey, jsonEncode(['records|$_jan']));
      final cov = moneyCoverage(b.b.ctx, fetch, _janOnly);
      expect(cov.covered, isFalse);
      expect(cov.missing, ['records|$_jan']);
      expect(await ensureMoneyMonthsLoaded(b.b.ctx, fetch, _janOnly),
          RangeLoadResult.loaded);
      expect(fetch.calls.map((c) => c.entity).toSet(), {'records'},
          reason: 'السجلاتُ المُخلاة وحدَها تُجلب');
      expect(evictedIndex(b.b.db), isEmpty,
          reason: 'الشهرُ المسترجَعُ يُشطب من فهرس الإخلاء');
      expect(moneyCoverage(b.b.ctx, fetch, _janOnly).covered, isTrue);
    });
  });

  group('السجلّ واللافتة', () {
    test('السجلّ يُعدّ الإعلانات ويُشعر مرّةً مجمَّعةً بعد microtask', () async {
      final reg = MoneyCoverageRegistry();
      addTearDown(reg.dispose);
      var calls = 0;
      reg.addListener(() => calls++);
      reg.acquire(_febOnly);
      reg.acquire(_febOnly);
      reg.release(_febOnly);
      expect(calls, 0, reason: 'لا إشعارَ متزامن (لا setState أثناء بناء)');
      await Future<void>.delayed(Duration.zero);
      expect(calls, 1);
      expect(reg.live, [_febOnly]);
      reg.release(_febOnly);
      expect(reg.live, isEmpty);
    });

    test('raw treasury rows cannot be satisfied by a financial snapshot', () {
      final reg = MoneyCoverageRegistry();
      addTearDown(reg.dispose);
      reg.acquire(_febOnly);
      expect(reg.requiresRawMonth(_feb), isFalse);
      reg.acquire(_febOnly, raw: true);
      reg.acquire(_febOnly, raw: true);
      expect(reg.requiresRawMonth(_feb), isTrue);
      expect(reg.requiresRawMonth(_jan), isFalse);
      reg.release(_febOnly, raw: true);
      expect(reg.requiresRawMonth(_feb), isTrue);
      reg.release(_febOnly, raw: true);
      expect(reg.requiresRawMonth(_feb), isFalse);
      expect(reg.live, [_febOnly]);
    });

    test('التجميع: الجلبُ يسبق الفشلَ يسبق النقص', () {
      expect(
          aggregateMoneyCoverage(
              anyLoading: true, anyFailed: true, anyOffline: true),
          MoneyCoverageView.fetching);
      expect(
          aggregateMoneyCoverage(
              anyLoading: false, anyFailed: true, anyOffline: true),
          MoneyCoverageView.failed);
      expect(
          aggregateMoneyCoverage(
              anyLoading: false, anyFailed: false, anyOffline: true),
          MoneyCoverageView.incomplete);
      expect(
          aggregateMoneyCoverage(
              anyLoading: false, anyFailed: false, anyOffline: false),
          MoneyCoverageView.complete);
    });

    testWidgets('نصوصُ اللافتة: جلبٌ · غيرُ مكتمل · لا شيء عند الاكتمال',
        (tester) async {
      Future<void> show(MoneyCoverageView v) => tester.pumpWidget(MaterialApp(
            home: Scaffold(body: MoneyCoverageBannerView(view: v)),
          ));
      await show(MoneyCoverageView.incomplete);
      expect(find.text(kMoneyIncompleteText), findsOneWidget);
      await show(MoneyCoverageView.fetching);
      expect(find.text(kMoneyFetchingText), findsOneWidget);
      expect(find.text(kMoneyFetchingHint), findsOneWidget);
      await show(MoneyCoverageView.failed);
      expect(find.text(kMoneyFailedText), findsOneWidget);
      expect(find.byKey(const Key('money-coverage-retry')), findsNothing,
          reason: 'بلا onRetry لا زرّ');
      await show(MoneyCoverageView.complete);
      expect(find.text(kMoneyIncompleteText), findsNothing);
      expect(find.text(kMoneyFetchingText), findsNothing);
    });
  });
}
