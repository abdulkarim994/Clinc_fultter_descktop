/// R3 — مقارنةُ السنة السابقة بلا جلبٍ خام + كشفُ الحساب لمريضٍ بتاريخه.
library;

import 'dart:convert' show jsonEncode;
import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/money.dart' show toCents;
import 'package:dental_clinic_flutter/data/sync/db_sync.dart'
    show setMetaValue;
import 'package:dental_clinic_flutter/data/sync/engine.dart'
    show PatientHistoryOutcome, SyncEngine;
import 'package:dental_clinic_flutter/data/sync/range_fetch.dart'
    show EntityRangeFetchTransport;
import 'package:dental_clinic_flutter/data/sync/space_maintenance.dart'
    show evictedIndexKey;
import 'package:dental_clinic_flutter/features/appointments/appointments_range.dart'
    show apptRangeFetcherProvider;
import 'package:dental_clinic_flutter/features/finance/money_coverage_registry.dart';
import 'package:dental_clinic_flutter/features/finance/profits_logic.dart';
import 'package:dental_clinic_flutter/features/finance/profits_section.dart';
import 'package:dental_clinic_flutter/features/finance/scoped_money_reads.dart';
import 'package:dental_clinic_flutter/features/finance/statement_logic.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:dental_clinic_flutter/data/sync/pull.dart' show cursorKey;
import 'package:flutter_test/flutter_test.dart';

import 'finance/money_snapshot_support.dart';
import 'staff_test_session.dart' show staffAdminSession;

typedef JMap = Map<String, Object?>;

class _FakeFetcher implements EntityRangeFetchTransport {
  final calls = <String>[];
  @override
  Future<List<Never>> fetchEntityRange(String entity, String from, String to,
      {String? afterDate, String? afterId, int limit = 1000}) async {
    calls.add('$entity|$from|$to');
    return const [];
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _FakeEngine implements SyncEngine {
  final history = <String>[];
  PatientHistoryOutcome outcome =
      const PatientHistoryOutcome(merged: 0, ok: true, capped: false);
  @override
  Future<PatientHistoryOutcome> fetchPatientHistoryOutcome(
      {String? key, String? name}) async {
    history.add('${key ?? ''}|${name ?? ''}');
    return outcome;
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  late Directory tmp;
  late ProviderContainer c;
  final fetcher = _FakeFetcher();
  final engine = _FakeEngine();
  final now = DateTime.now();
  final cy = '${now.year}';
  final py = '${now.year - 1}';
  List<String> monthsOf(String y) =>
      [for (var i = 1; i <= 12; i++) '$y-${i.toString().padLeft(2, '0')}'];

  Future<void> boot() async {
    fetcher.calls.clear();
    engine.history.clear();
    engine.outcome =
        const PatientHistoryOutcome(merged: 0, ok: true, capped: false);
    tmp = Directory.systemTemp.createTempSync('r3_');
    c = ProviderContainer(overrides: [
      staffAdminSession(),
      dbDirProvider.overrideWithValue(tmp.path),
      apptRangeFetcherProvider.overrideWithValue(fetcher),
      syncEngineProvider.overrideWithValue(engine),
      statementPatientDebounceProvider.overrideWithValue(Duration.zero),
    ]);
    final auth = c.read(authServiceProvider);
    await auth.register('doc@clinic.ly', 'secret12');
    await auth.login('doc@clinic.ly', 'secret12', remember: true);
    seedGenerated(
        c.read(reposProvider), RowGen(5), [...monthsOf(py), ...monthsOf(cy)],
        perMonth: 3);
  }

  void evict(List<String> months) {
    final db = c.read(reposProvider).db;
    setMetaValue(db, evictedIndexKey,
        jsonEncode([for (final m in months) 'records|$m']));
  }

  tearDown(() {
    c.dispose();
    tmp.deleteSync(recursive: true);
  });

  Future<void> pumpScreen(WidgetTester t) async {
    t.view.physicalSize = const Size(900, 3000);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(UncontrolledProviderScope(
      container: c,
      child: const MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(body: ProfitsSection(initialView: 'yearly')),
        ),
      ),
    ));
    await t.pump(const Duration(milliseconds: 300));
  }

  bool prevRangeRegistered() => c
      .read(moneyCoverageRegistryProvider)
      .live
      .any((m) => m.first.startsWith(py) || m.last.startsWith(py));

  testWidgets('سنةٌ سابقةٌ ناقصة: لا تسجيلَ مدى لها ولا جلب، والنسبةُ مخفية',
      (t) async {
    await t.runAsync(boot);
    evict(monthsOf(py).sublist(0, 6)); // نصفُ السنة السابقة غيرُ محلي.
    await pumpScreen(t);
    expect(prevRangeRegistered(), isFalse);
    expect(fetcher.calls.where((x) => x.contains('|$py-')), isEmpty);
    expect(find.textContaining('عن السابقة'), findsNothing);
    expect(find.byKey(const Key('prof-year-grand')), findsOneWidget);
  });

  testWidgets('سنةٌ سابقةٌ كاملةٌ محلياً: النسبةُ = الحسابُ القديم للقرش',
      (t) async {
    await t.runAsync(boot);
    // جهازٌ سحب تاريخه كاملاً (المؤشرُ > 0) ⇒ الأشهرُ القديمةُ محليةٌ فعلاً.
    setMetaValue(c.read(reposProvider).db, cursorKey, '1');
    await pumpScreen(t);
    expect(prevRangeRegistered(), isFalse);
    final repos = c.read(reposProvider);
    JMap cfg = const {};
    double pct = 0;
    try {
      cfg = c.read(appConfigProvider);
    } catch (_) {}
    pct = c.read(ratesEnabledProvider)
        ? ((cfg['doctorPct'] as num?) ?? 50).toDouble()
        : 0;
    YearReport rep(String y) => yearReport(y,
        records: repos.records.getAll().cast<JMap>(),
        prosthetics: repos.prosthetics.getAll().cast<JMap>(),
        debts: repos.debts.getAll().cast<JMap>(),
        doctorPct: pct,
        expensesOf: (m) => repos.expenses.monthExpenseTotals(m).total);
    final y = yoyPct(rep(cy).revenue, rep(py).revenue);
    expect(y, isNotNull);
    final want =
        '${y! >= 0 ? '+' : ''}${y.toStringAsFixed(1)}٪ عن السابقة';
    expect(find.text(want), findsWidgets,
        reason: 'النسبةُ تطابق الحسابَ الكامل القديم');
  });

  group('كشف الحساب', () {
    void addPatient(String name, String id) => c
        .read(reposProvider)
        .patients
        .upsertLocal({'id': id, 'name': name, 'phone': '09$id'});

    ({String from, String to, String name}) pk(String name) =>
        (from: '$py-01-01', to: '$py-02-28', name: name);
    void watchTables(({String from, String to, String name}) k) => c.listen(
        statementTablesFilteredProvider(
            (from: k.from, to: k.to, name: k.name, clinics: '')),
        (_, _) {});

    test('اسمٌ مطابقٌ تماماً لمريضٍ واحد: تاريخُه يُجلب وبلا جلب أشهر',
        () async {
      await boot();
      addPatient('زيد', 'p901');
      evict(['$py-01', '$py-02']);
      final key = pk('زيد');
      final reg = c.read(moneyCoverageRegistryProvider);
      watchTables(key);
      final ok = await c.read(statementPatientHistoryProvider(key).future);
      expect(ok, isTrue);
      expect(engine.history, ['|زيد']);
      expect(reg.live, isEmpty, reason: 'لا تسجيلَ مدى أشهرٍ لكشف مريض');
      expect(fetcher.calls, isEmpty);
    });

    test('اسمٌ جزئيٌّ: لا جلبَ للمريض ويُسجَّل مدى الأشهر', () async {
      await boot();
      addPatient('محمد علي', 'p902');
      addPatient('علي', 'p903');
      evict(['$py-01', '$py-02']);
      // «علي» يطابق مريضاً تماماً لكنه جزءٌ من «محمد علي» ⇒ ليس حصرياً.
      for (final n in ['علي', 'محمد', 'مجهول']) {
        final key = pk(n);
        watchTables(key);
        expect(await c.read(statementPatientHistoryProvider(key).future),
            isFalse,
            reason: n);
      }
      expect(engine.history, isEmpty);
      expect(c.read(moneyCoverageRegistryProvider).live, isNotEmpty);
    });

    for (final o in const [
      PatientHistoryOutcome(merged: 0, ok: false, capped: false),
      PatientHistoryOutcome(merged: 5, ok: true, capped: true),
    ]) {
      test('فشلُ الجلب/سقف 2000 (ok=${o.ok}): يرجع لمدى الأشهر', () async {
        await boot();
        addPatient('زيد', 'p904');
        evict(['$py-01', '$py-02']);
        engine.outcome = o;
        final key = pk('زيد');
        watchTables(key);
        expect(await c.read(statementPatientHistoryProvider(key).future),
            isFalse);
        await Future<void>.delayed(Duration.zero);
        expect(c.read(moneyCoverageRegistryProvider).live, isNotEmpty,
            reason: 'فشل ⇒ تحذيرُ الشريط عبر تسجيل المدى');
      });
    }

    test('كشفُ العيادة كلِّها: الجلبُ مسقوفٌ بـ12 شهراً', () async {
      await boot();
      final r = statementFetchRange('2020-01-01', '2026-03-15');
      expect(r.capped, isTrue);
      expect(r.from, '2025-04-01');
      c.listen(
          statementTablesFilteredProvider((
            from: '2020-01-01',
            to: '2026-03-15',
            name: '',
            clinics: ''
          )),
          (_, _) {});
      final live = c.read(moneyCoverageRegistryProvider).live;
      expect(live.single, (first: '2025-04', last: '2026-03'));
      expect(statementFetchRange('2026-01-01', '2026-03-15').capped, isFalse);
    });

    test('تكافؤ الكشف المقصور مع الحساب الكامل للقرش + شاهدٌ سالب', () async {
      await boot();
      final repos = c.read(reposProvider);
      final from = '$py-03-01', to = '$cy-02-28';
      final scoped = statementTables(repos,
          from: from, to: to, scopedDebts: true);
      List<StatementGroup> g(List<JMap> r, List<JMap> p, List<JMap> d,
              String f, String t2) =>
          financialStatement(r, p, d, from: f, to: t2);
      int total(List<StatementGroup> gs) =>
          toCents(statementTotals(gs).grand);
      final a = total(g(scoped.records, scoped.prosthetics, scoped.debts,
          from, to));
      final b = total(g(
          repos.records.getAll().cast<JMap>(),
          repos.prosthetics.getAll().cast<JMap>(),
          repos.debts.getAll().cast<JMap>(),
          from,
          to));
      expect(a, b);
      expect(a, greaterThan(0));
      // شاهدٌ سالب: مدىً مقصوصٌ يومَ نهايته يختلف ⇒ الاختبار يكشف الخلل.
      final broken = statementTables(repos,
          from: from, to: '$cy-01-31', scopedDebts: true);
      final x = total(g(broken.records, broken.prosthetics, broken.debts,
          from, to));
      expect(x, isNot(b));
    });
  });
}
