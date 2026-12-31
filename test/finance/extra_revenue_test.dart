import 'dart:io';
import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/utils/js_compat.dart';
import 'package:dental_clinic_flutter/data/audit/recycle_bin.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:dental_clinic_flutter/features/finance/extra_revenue.dart';
import 'package:dental_clinic_flutter/features/settings/clinic_admin.dart'
    show freezeClinicFinance;
import 'package:dental_clinic_flutter/features/finance/statement_logic.dart';
import 'package:dental_clinic_flutter/features/finance/scoped_money_reads.dart'
    show statementTables;
import 'package:dental_clinic_flutter/features/finance/revenue_history.dart';
import 'package:dental_clinic_flutter/features/finance/analyses_registry.dart';
import 'package:dental_clinic_flutter/features/finance/analyses_filter.dart';
import 'package:dental_clinic_flutter/features/finance/profits_logic.dart';
import 'package:dental_clinic_flutter/features/finance/treasury_logic.dart';
import 'package:dental_clinic_flutter/features/records/home_logic.dart'
    show
        buildAnalysisIndex,
        incomeByClinicRange,
        todayLedgerRows,
        ledgerTotals,
        filterLedgerRows;
import 'package:dental_clinic_flutter/features/settings/revenue_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import '../helpers/fake_sync_server.dart';
import 'package:dental_clinic_flutter/features/records/visit_draft.dart';
import '../m51_settings_two_device_test.dart' show Device;
import '../staff_test_session.dart';

const opg = RevenueType('opg', 'صور OPG', 120.35, true);
const cbct = RevenueType('cbct', 'صور CBCT', 300, true);
const clinic = 'عيادة 1';
const config = {
  'clinics': [clinic],
  'centerName': 'المركز',
};
RevenueRow make({RevenueRow? old, num price = 120.35}) => revenueRecord(
  original: old,
  type: opg,
  day: '2026-06-05',
  amount: price,
  payment: 'تحويل',
  note: 'طباعة إضافية',
);

class History extends FakeSyncServer implements RevenueHistoryTransport {
  History(this.pages);
  final List<RevenuePage> pages;
  @override
  Future<RevenuePage> revenuePage(String owner, JsonMap? after) async =>
      pages.removeAt(0);
}

void main() {
  const pharmacy = RevenueType('brush', 'فرشاة', 12.35, true, pharmacy: true);

  test(
    'centre receipts do not create clinical identities, repeat income or affect doctor shares',
    () {
      final d = Device('pharmacy', FakeSyncServer());
      addTearDown(d.dispose);
      const day = '2026-06-06';
      RevenueRow sale({int quantity = 3, num price = 12.35}) => revenueRecord(
        day: day,
        type: pharmacy,
        amount: price,
        quantity: quantity,
        payment: 'كاش',
        patientName: 'مرح',
        note: '',
        createdBy: 'staff',
      );
      expect(() => sale(quantity: 0), throwsArgumentError);
      expect(() => sale(price: 0.005), throwsArgumentError);
      expect(() => sale(quantity: 9007199254740991), throwsArgumentError);
      final r = sale();
      expect(revenueClinic(r), isEmpty);
      expect(r['amount'], 37.05);
      expect(r['patient_id'], isNull);
      expect(r['name'], isEmpty);
      d.repos.records.upsertLocal(r, inferPatientId: false);
      final read = statementTables(
        d.repos,
        from: day,
        to: day,
        scopedDebts: true,
        nameQuery: 'مرح',
      );
      expect(read.records, hasLength(1));
      expect(
        filterAnalysesRows(read.records, query: 'مرح', mode: 'all'),
        hasLength(1),
      );
      final pharmacyRows = filterAnalysesRows(
        [r, make()],
        query: '',
        mode: 'all',
        typeId: pharmacyGroup,
      );
      expect(pharmacyRows.single, r);
      final posted = {...r, 'date': '2026-06-02'};
      final range = incomeByClinicRange(
        [posted, posted],
        [],
        from: day,
        to: day,
      );
      expect(range.single.total, 37.05);
      expect(range.single.clinic, 'المركز');
      final ledger = todayLedgerRows([r, r, make()], [], [], day: day);
      expect(ledger, hasLength(1));
      expect(ledger.single.name, 'مرح');
      expect(ledger.single.clinic, 'المركز');
      expect(ledger.single.by, 'staff');
      expect(ledger.single.service, contains('فرشاة'));
      expect(filterLedgerRows(ledger, nameQuery: 'فرشاة'), hasLength(1));
      expect(filterLedgerRows(ledger, clinics: {clinic}), isEmpty);
      expect(filterLedgerRows(ledger, onlyRemaining: true), isEmpty);
      expect(ledgerTotals(ledger).paidBy, {'كاش': 37.05});
      expect(ledgerTotals(ledger).count, 0);
      final report = yearReport(
        '2026',
        records: [r, r],
        prosthetics: [],
        debts: [],
        doctorPct: 50,
        expensesOf: (_) => 0,
      );
      expect(report.doctor, 0);
      expect(report.net, 37.05);
      expect(report.months[5].net, 37.05);
      final edit = revenueRecord(
        original: r,
        type: pharmacy,
        amount: 12.35,
        quantity: 2,
        day: day,
        patientName: 'مرح',
        note: '',
        payment: 'تحويل',
      );
      expect(edit['amount'], 24.70);
      expect(edit['id'], r['id']);
      expect(ledgerTotals(todayLedgerRows([edit], [], [], day: day)).paidBy, {
        'تحويل': 24.70,
      });
    },
  );

  test('statement uses income date once across month boundaries and filters', () {
    final d = Device('statement', FakeSyncServer());
    addTearDown(d.dispose);
    // A historical receipt explicitly tied to a clinic before centre-only entry.
    final receipt = {
      ...make(),
      'date': '2026-05-31',
      'clinic': clinic,
      'clinic_id': clinic,
    }..remove('extraRevenueScope');
    d.repos.records.upsertLocal(receipt, inferPatientId: false);
    List<StatementGroup> read(String from, String to) {
      final t = statementTables(
        d.repos,
        from: from,
        to: to,
        scopedDebts: true,
        clinics: const {clinic},
      );
      return financialStatement(
        t.records,
        t.prosthetics,
        t.debts,
        from: from,
        to: to,
        categories: const {kStatementKindAnalysis},
      );
    }

    final frozen = freezeClinicFinance(d.repos, {}, clinic);
    expect(frozen.keys, ['2026-06']);
    expect(frozen['2026-06']?['analXfer'], 120.35);
    expect(read('2026-05-01', '2026-05-31'), isEmpty);
    expect(
      read('2026-06-01', '2026-06-30').single.patients.single.date,
      '2026-06-05',
    );
    expect(read('2026-05-01', '2026-06-30').single.total, 120.35);
  });

  test(
    'old cash and new transfer reconcile once across months, registry, doctor and year',
    () {
      final legacy = {
        'id': 'old',
        'date': '2026-05-01',
        'isAnalysis': 1,
        'incomeDate': '2026-06-01',
        'amount': 50.10,
        'payment': 'كاش',
      };
      final receipt = make();
      final rows = [
        legacy,
        receipt,
        {...receipt},
      ];
      expect(revenueId(legacy), triRevenueId);
      expect(analysesRegistryRows(rows), hasLength(2));
      expect(monthAnalysesTotals(rows, month: '2026-06'), (
        cash: 50.10,
        transfer: 120.35,
      ));
      final slice = TreasurySlice(
        '2026-06',
        byIncomeDate: true,
        records: rows,
        prosthetics: [],
        debts: [],
      );
      expect(slice.recs, isEmpty);
      expect(analysesTotals(slice).total, 170.45);
      expect(
        currentMonthTotal(analysesRegistryRows(rows), today: '2026-06-29'),
        170.45,
      );
      final y = yearReport(
        '2026',
        records: rows,
        prosthetics: [],
        debts: [],
        doctorPct: 50,
        expensesOf: (_) => 0,
      );
      expect(y.doctor, 0);
      expect(y.months[4].net, 0);
      expect(y.months[5].net, 170.45);
      expect(y.netOff, 170.45);
      expect(y.net, 170.45);
      expect(y.totalReceipts, 170.45);
      expect(y.marginPct, 100);
      final archived = yearReport(
        '2026',
        records: rows,
        prosthetics: [],
        debts: [],
        doctorPct: 50,
        frozenRowsOf: (month) => month == '2026-06'
            ? [const ClinicProfitRow('old', 0, 0, 0, 0, 20.05)]
            : [],
      );
      expect(archived.net, 190.50);
      expect(archived.doctor, 0);
      expect(
        filterAnalysesRows(
          [legacy, receipt],
          query: 'opg',
          mode: 'all',
          typeId: 'opg',
        ),
        [receipt],
      );
      expect(
        filterAnalysesRows([legacy, receipt], query: 'طباعه', mode: 'all'),
        [receipt],
      );
      expect(
        buildAnalysisIndex([
          {...receipt, 'name': 'مريض'},
        ]).byPatDay,
        isEmpty,
      );
    },
  );

  test(
    'price precision, archived types and the original receipt label survive corrections',
    () {
      expect(() => make(price: 1.001), throwsArgumentError);
      const stopped = RevenueType('opg', 'بانوراما', 200, false);
      final cfg = withRevenueType(withRevenueType(config, opg), stopped);
      expect(
        revenueTypeError(cfg, const RevenueType('other', 'بانوراما', 30, true)),
        isNotNull,
      );
      expect(
        revenueTypeError(
          cfg,
          const RevenueType('other', 'التحليل الثلاثي', 30, true),
        ),
        isNotNull,
      );
      RevenueRow change(RevenueRow? old) => revenueRecord(
        original: old,
        type: stopped,
        day: '2026-06-05',
        amount: 100,
        payment: 'كاش',
        note: '',
      );
      expect(() => change(null), throwsArgumentError);
      expect(revenueLabel(change(make())), opg.name);
      expect(
        () => make(old: {'id': 'visit', 'analysisOf': 'visit1'}),
        throwsArgumentError,
      );
    },
  );

  test(
    'two devices merge independent types and one record create/edit/delete',
    () async {
      final server = FakeSyncServer();
      final a = Device('a', server), b = Device('b', server);
      addTearDown(a.dispose);
      addTearDown(b.dispose);
      Future<void> sync() async {
        for (var i = 0; i < 3; i++) {
          await a.sync();
          await b.sync();
        }
      }

      a.repos.settings.set('app.config', config);
      await sync();
      a.repos.settings.set(
        'app.config',
        withRevenueType(a.config, opg),
        configBase: a.config,
      );
      b.repos.settings.set(
        'app.config',
        withRevenueType(b.config, cbct),
        configBase: b.config,
      );
      final row = make();
      final id = row['id'] as String;
      a.repos.records.upsertLocal(row, inferPatientId: false);
      await sync();
      for (final d in [a, b]) {
        expect(revenueTypes(d.config).keys, containsAll(['opg', 'cbct']));
        expect(d.repos.records.getById(id)?['extraRevenueTypeId'], 'opg');
        expect(
          d.repos.records.getById(id)?['extraRevenueNote'],
          'طباعة إضافية',
        );
      }
      final base = b.repos.records.getById(id)!;
      b.repos.records.upsertLocal(
        make(old: base, price: 111.15),
        base: base,
        inferPatientId: false,
      );
      await sync();
      expect(analysesRevenue(a.repos.records.getAll(), period: '2026'), 111.15);
      a.repos.records.delete(id);
      await sync();
      expect(b.repos.records.getById(id), isNull);
      expect(analysesRevenue(b.repos.records.getAll(), period: '2026'), 0);
      a.repos.settings.set(
        'app.config',
        withRevenueType(a.config, pharmacy),
        configBase: a.config,
      );
      final sale = revenueRecord(
        type: pharmacy,
        day: '2026-06-05',
        amount: 12.35,
        quantity: 3,
        patientName: 'مرح',
        payment: 'كاش',
        note: '',
      );
      a.repos.records.upsertLocal(sale, inferPatientId: false);
      await sync();
      expect(revenueTypes(b.config)['brush']!.pharmacy, isTrue);
      final saved = b.repos.records.getById(sale['id'] as String)!;
      expect(revenueClinic(saved), isEmpty);
      expect(revenuePatient(saved), 'مرح');
      expect(saved['amount'], 37.05);
      expect(saved['extraRevenueQuantity'], 3);
      expect(saved['extraRevenueUnitPrice'], 12.35);
      expect(pharmacyReceipt(saved), isTrue);
    },
  );

  test(
    'cold pages reject foreign entities, leave pending edits and old sessions alone',
    () async {
      final a = Device('owner', FakeSyncServer());
      addTearDown(a.dispose);
      a.db.setOwnerUid('owner');
      final old = make();
      a.repos.records.upsertLocal(old, inferPatientId: false);
      final id = old['id'] as String;
      PullRow remote(String key, {String entity = 'records'}) => PullRow(
        entity: entity,
        id: key,
        payload: {...old, 'id': key, 'amount': 999},
        deleted: false,
        serverSeq: 9,
        txid: 1,
      );
      final pages = History([
        (rows: [remote(id)], next: {'id': id}),
        (rows: [remote('other')], next: null),
        (rows: [remote('bad', entity: 'patients')], next: null),
      ]);
      final ctx = SyncContext(db: a.db, repos: a.repos, transport: pages);
      var updates = 0;
      await hydrateRevenueHistory(ctx, 'owner', () => true, () => updates++);
      expect(a.repos.records.getById(id)?['amount'], 120.35);
      expect(a.repos.records.getById('other')?['amount'], 999);
      expect(updates, 1);
      await hydrateRevenueHistory(ctx, 'owner', () => false, () => updates++);
      await expectLater(
        hydrateRevenueHistory(ctx, 'owner', () => true, () => updates++),
        throwsFormatException,
      );
      expect(a.repos.records.getById('bad'), isNull);
    },
  );

  test(
    'receipt drafts stay isolated across logins, employees, visits and edit targets',
    () {
      final d = Device('draft', FakeSyncServer());
      addTearDown(d.dispose);
      final current = VisitDraft.revenue(d.db, 'owner', 'a', null);
      current.write({'amount': '120.35'});
      for (final other in [
        VisitDraft(d.db, 'owner', 'a'),
        VisitDraft.revenue(d.db, 'other', 'a', null),
        VisitDraft.revenue(d.db, 'owner', 'b', null),
        VisitDraft.revenue(d.db, 'owner', 'a', 'receipt'),
      ]) {
        expect(other.load(), isNull);
      }
      final second = VisitDraft.revenue(d.db, 'owner', 'a', null);
      expect(second.load()?['amount'], '120.35');
      second.consume();
      expect(current.consume, throwsArgumentError);
    },
  );

  for (final width in [360.0, 1100.0]) {
    testWidgets('revenue type, save, edit, filter and restore at $width', (
      t,
    ) async {
      t.view.physicalSize = Size(width, 850);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final dir = Directory.systemTemp.createTempSync();
      addTearDown(() => dir.deleteSync(recursive: true));
      final c = ProviderContainer(
        overrides: [
          dbDirProvider.overrideWithValue(dir.path),
          staffAdminSession(),
        ],
      );
      addTearDown(c.dispose);
      final repos = c.read(reposProvider);
      repos.settings.set('app.config', config);
      Future<void> show(Widget child) async {
        await t.pumpWidget(
          UncontrolledProviderScope(
            container: c,
            child: MaterialApp(
              home: Directionality(
                textDirection: TextDirection.rtl,
                child: Scaffold(body: ListView(children: [child])),
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
      }

      Finder key(String k) => find.byKey(Key(k));
      Future<void> tap(String k) async {
        await t.ensureVisible(key(k));
        await t.pumpAndSettle();
        await t.tap(key(k));
        await t.pumpAndSettle();
      }

      await show(
        RevenueSettings(
          onSave: (type) {
            repos.settings.set(
              'app.config',
              withRevenueType(c.read(appConfigProvider), type),
            );
            c.read(configRevProvider.notifier).state++;
          },
        ),
      );
      await tap('group-imaging');
      await tap('add-revenue-type');
      await t.enterText(key('revenue-type-name'), opg.name);
      await t.enterText(key('revenue-type-price'), '١٢٠٫٣٥');
      await tap('save-revenue-type');
      final type = revenueTypes(c.read(appConfigProvider)).values.last;
      expect(type.name, opg.name);
      expect(type.price, 120.35);
      await tap('revenue-groups');
      await tap('group-pharmacy');
      await tap('add-pharmacy-item');
      await t.enterText(key('revenue-type-name'), pharmacy.name);
      await t.enterText(key('revenue-type-price'), '12.35');
      await tap('save-revenue-type');
      expect(
        revenueTypes(c.read(appConfigProvider)).values.last.pharmacy,
        isTrue,
      );
      await show(AnalysesRegistryCard(dense: width < 500));
      await tap('revenue-add');
      await t.enterText(key('anal-reg-edit-price'), '123.456');
      await tap('anal-reg-edit-save');
      expect(repos.records.getAll(), isEmpty);
      await t.enterText(key('anal-reg-edit-price'), '١٢٠٫٣٥');
      await tap('anal-reg-edit-save');
      final row = repos.records.getAll().single;
      expect(row['amount'], 120.35);
      expect(row['date'], getCurrentDate());
      final id = row['id'];
      await tap('revenue-filter-${type.id}');
      await tap('anal-reg-menu-$id');
      await tap('anal-reg-edit-$id');
      await t.enterText(key('anal-reg-edit-price'), '211.17');
      await tap('anal-reg-edit-save');
      expect(repos.records.getAll().single['amount'], 211.17);
      await tap('anal-reg-menu-$id');
      await tap('anal-reg-del-$id');
      await tap('anal-reg-del-confirm');
      expect(repos.records.getAll(), isEmpty);
      RecycledGroup.page(repos.db).single.restore(repos);
      await t.pumpAndSettle();
      expect(repos.records.getAll().single['amount'], 211.17);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }
}
