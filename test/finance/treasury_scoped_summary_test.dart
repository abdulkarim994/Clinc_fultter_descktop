import 'dart:async';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/cloud/treasury_summary_transport.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:dental_clinic_flutter/features/finance/money_tables.dart';
import 'package:dental_clinic_flutter/features/finance/treasury_month_summary.dart';
import 'package:dental_clinic_flutter/features/finance/treasury_scoped_summary.dart';
import 'package:dental_clinic_flutter/features/finance/treasury_section.dart';
import 'package:dental_clinic_flutter/features/desktop/screens/treasury_desktop.dart';
import 'package:dental_clinic_flutter/features/desktop/desktop_prefs.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'money_snapshot_support.dart';
import '../staff_test_session.dart';

const actor='member-a', tenant='tenant-a', clinic='A', month='2027-01';

Map<String,Object?> payload()=> {
  'version':1,'month':month,'actor':actor,'tenant':tenant,'allScope':false,
  'clinic':clinic,'expenseScope':'assigned_only',
  'clinicCash':10025,'clinicXfer':3550,'prosCash':10015,'prosXfer':20025,
  'analCash':2729,'analXfer':1271,'expCash':725,'expXfer':514,
  'clinics':{'A':43615},
};
TreasuryMonthTotals? parse(Object? p)=>TreasuryMonthTotals.parseScoped(
  p,month:month,actor:actor,tenant:tenant,clinic:clinic);

class _Transport implements ScopedTreasurySummaryFetchTransport,SyncTransport {
  int calls=0;
  final reply=Completer<Object?>();
  @override
  Future<Object?> fetchScopedTreasuryMonthSummary(String m,String c) {
    calls++;
    expect(m,month);
    expect(c,clinic);
    return reply.future;
  }
  @override
  dynamic noSuchMethod(Invocation invocation)=>super.noSuchMethod(invocation);
}
void main(){
  test('scoped treasury rollout is off by default',(){
    final c=ProviderContainer(overrides:[
      treasurySparseModeProvider.overrideWithValue(false),
    ]);
    addTearDown(c.dispose);
    expect(c.read(scopedTreasuryRolloutProvider),isFalse);
    expect(c.read(treasuryClinicScopedModeProvider),isFalse);
    expect(c.read(scopedTreasuryRequestProvider(month)),isNull);
  });

  test('scope identity, exact cents and expense allocation are mandatory',(){
    final totals=parse(payload())!;
    expect(totals.clinicTotal(clinic),436.15);
    expect(totals.amount('prosCash'),100.15);
    expect(totals.expenseTotal,12.39);
    for(final invalid in [
      null,
      {...payload(),'allScope':true},
      {...payload(),'actor':'owner-a'},
      {...payload(),'tenant':'another-tenant'},
      {...payload(),'clinic':'B'},
      {...payload(),'expenseScope':'allocated'},
      {...payload(),'clinics':{'A':43615,'B':12345}},
      {...payload(),'clinics':{'A':43616}},
      {...payload(),'prosCash':10015.5},
      {...payload(),'month':'2027-02'},
      {...payload()}..remove('expCash'),
    ]) {
      expect(parse(invalid),isNull);
    }
    // Owner parser cannot consume the scoped response either.
    expect(TreasuryMonthTotals.parse(payload(),month:month,owner:actor),isNull);
  });

  test('scoped reply is rejected when an unsent write arrives during await',() async {
    final g=GenDb.open();
    g.db.setOwnerUid(actor);
    final tr=_Transport();
    final c=ProviderContainer(overrides:[
      syncContextProvider.overrideWithValue(SyncContext(db:g.db,repos:g.repos,transport:tr)),
      scopedTreasuryRequestProvider(month).overrideWithValue((
        transport:tr,actor:actor,tenant:tenant,clinic:clinic,
        membershipEpoch:1,permissionEpoch:1,db:g.db,
      )),
    ]);
    addTearDown((){c.dispose();g.dispose();});
    final p=scopedTreasuryMonthProvider(month);
    final sub=c.listen(p,(_,_) {});
    addTearDown(sub.close);
    final waiting=c.read(p.future);
    g.db.execute("INSERT INTO sync_queue(action,table_name,record_id,status) VALUES('delete','debts','old','pending')");
    tr.reply.complete(payload());
    expect(await waiting,isNull);
    expect(tr.calls,1);
  });

  for(final desktop in [false,true]){
    testWidgets('${desktop?'desktop':'mobile'} scoped master never loads owner history or shows net', (tester) async {
      tester.view.physicalSize=desktop?const Size(1600,1000):const Size(440,850);
      tester.view.devicePixelRatio=1.0;
      addTearDown(tester.view.reset);
      final g=GenDb.open();
      g.db.setOwnerUid(actor);
      final tr=_Transport();
      var rawReads=0;
      final c=ProviderContainer(overrides:[
        staffAdminSession(),
        reposProvider.overrideWithValue(g.repos),
        localDbProvider.overrideWithValue(g.db),
        syncContextProvider.overrideWithValue(SyncContext(db:g.db,repos:g.repos,transport:tr)),
        selectedMonthProvider.overrideWith((ref)=>month),
        treasuryClinicScopedModeProvider.overrideWithValue(true),
        scopedTreasuryRequestProvider(month).overrideWithValue((
          transport:tr,actor:actor,tenant:tenant,clinic:clinic,
          membershipEpoch:1,permissionEpoch:1,db:g.db,
        )),
        monthMoneyTablesProvider(month).overrideWith((ref){
          rawReads++;
          throw StateError('owner history not authorized');
        }),
      ]);
      addTearDown((){c.dispose();g.dispose();});
      await tester.pumpWidget(UncontrolledProviderScope(container:c,child:MaterialApp(
        home:Scaffold(body:desktop?const DesktopTreasuryScreen():const TreasurySection()),
      )));
      expect(find.byType(TreasurySummarySkeleton),findsOneWidget);
      tr.reply.complete(payload());
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('treasury-scoped-summary')),findsOneWidget);
      expect(find.byKey(const Key('tr2-tot-scoped-gross')),findsOneWidget);
      expect(find.byKey(const Key('tr2-tot-net')),findsNothing);
      expect(find.byKey(const Key('tr2-row-A')),findsNothing);
      expect(rawReads,0);
      expect(tr.calls,1);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(),isNull);
    });
  }
  for(final desktop in [false,true]){
    testWidgets('${desktop?'desktop':'phone'} sparse mode unavailable never falls back to raw incomplete sums', (tester) async {
      var rawReads=0;
      final c=ProviderContainer(overrides:[
        selectedMonthProvider.overrideWith((ref)=>month),
        treasurySparseModeProvider.overrideWithValue(true),
        treasuryClinicScopedModeProvider.overrideWithValue(false),
        treasuryServerRequestProvider(month).overrideWithValue(null),
        appConfigProvider.overrideWithValue(const {}),
        desktopPrefsProvider.overrideWithValue(const {}),
        monthMoneyTablesProvider(month).overrideWith((ref){
          rawReads++;
          throw StateError('incomplete sparse month');
        }),
      ]);
      addTearDown(c.dispose);
      await tester.pumpWidget(UncontrolledProviderScope(container:c,child:MaterialApp(
        home:Scaffold(body:desktop?const DesktopTreasuryScreen():const TreasurySection()),
      )));
      expect(find.byKey(const Key('treasury-sparse-unavailable')),findsOneWidget);
      expect(rawReads,0);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(),isNull);
    });
  }

}
