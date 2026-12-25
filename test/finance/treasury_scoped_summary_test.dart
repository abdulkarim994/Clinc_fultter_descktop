import 'dart:async';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/auth/auth_contracts.dart';
import 'package:dental_clinic_flutter/data/cloud/cloud_config.dart';
import 'package:dental_clinic_flutter/data/cloud/clinic_permissions.dart';
import 'package:dental_clinic_flutter/data/cloud/membership_transport.dart';
import 'package:dental_clinic_flutter/data/sync/range_fetch.dart';
import 'package:dental_clinic_flutter/features/appointments/appointments_range.dart';
import 'package:dental_clinic_flutter/features/auth/idle_lock.dart';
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

class _Transport implements ScopedTreasurySummaryFetchTransport,EntityRangeFetchTransport,TreasurySummaryFetchTransport,SyncTransport {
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
class _Auth extends AuthController {
  @override
  AuthState build()=>const SignedIn(AuthUser(uid:actor,email:'synthetic@example.invalid'));
}
class _Membership extends MembershipController {
  _Membership(this.value);
  final MembershipState value;
  @override
  MembershipState build()=>value;
}

MembershipState member({List<String> clinics=const ['A'],bool owner=false,bool finance=true,bool expired=false})=>
  MembershipState(membership:Membership(
    tenantId:owner?actor:tenant,role:owner?'owner':'clinic',clinics:clinics,
    active:true,leaseDays:7,lastRenewedAt:null,epoch:1,isOwner:owner,
    permissions:ClinicPermissions(finance:finance),
  ),permissionLeaseExpired:expired);

void main(){
  test('deployed scoped capability is enabled by default, but local mode is not a member',(){
    final c=ProviderContainer(overrides:[
      cloudConfigProvider.overrideWithValue(null),
      treasurySparseModeProvider.overrideWithValue(false),
    ]);
    addTearDown(c.dispose);
    expect(c.read(scopedTreasuryRolloutProvider),isTrue);
    expect(c.read(treasuryClinicScopedModeProvider),isFalse);
    expect(c.read(scopedTreasuryRequestProvider(month)),isNull);
  });

  test('real request gates: owner vs single/multiple/expired/denied member and local write',(){
    final g=GenDb.open();
    addTearDown(g.dispose);
    g.db.setOwnerUid(actor);
    final tr=_Transport();
    const oldMonth='2020-01';
    ProviderContainer cFor(MembershipState membership,List<String> allowed,{bool supported=true})=>ProviderContainer(overrides:[
      cloudConfigProvider.overrideWithValue(const CloudConfig(supabaseUrl:'https://test.invalid',anonKey:'test')),
      authProvider.overrideWith(_Auth.new),
      membershipProvider.overrideWith(()=>_Membership(membership)),
      reposProvider.overrideWithValue(g.repos),
      localDbProvider.overrideWithValue(g.db),
      appConfigProvider.overrideWithValue(const {}),
      clinicsProvider.overrideWithValue(allowed),
      treasurySparseModeProvider.overrideWithValue(false),
      onlineProvider.overrideWith((ref)=>true),
      lockedProvider.overrideWith((ref)=>false),
      apptRangeFetcherProvider.overrideWithValue(supported?tr:null),
      apptPushAckBridgeProvider.overrideWithValue(true),
    ]);
    final owner=cFor(member(owner:true),['A']);
    expect(owner.read(treasuryClinicScopedModeProvider),isFalse);
    expect(owner.read(scopedTreasuryRequestProvider(oldMonth)),isNull);
    expect(owner.read(treasuryServerRequestProvider(oldMonth)),isNotNull);
    owner.dispose();
    final single=cFor(member(),['A']);
    expect(single.read(treasuryClinicScopedModeProvider),isTrue);
    expect(single.read(scopedTreasuryRequestProvider(oldMonth))?.clinic,'A');
    expect(single.read(treasuryServerRequestProvider(oldMonth)),isNull);
    expect(single.read(scopedTreasuryLegacyClinicsProvider),{'A'});
    single.dispose();
    final multi=cFor(member(clinics:['A','B']),['A','B']);
    expect(multi.read(scopedTreasuryRequestProvider(oldMonth)),isNull);
    expect(multi.read(scopedTreasuryLegacyClinicsProvider),{'A','B'});
    multi.dispose();
    for(final state in [member(finance:false),member(expired:true)]){
      final denied=cFor(state,['A']);
      expect(denied.read(scopedTreasuryRequestProvider(oldMonth)),isNull);
      expect(denied.read(scopedTreasuryLegacyClinicsProvider),isNull);
      denied.dispose();
    }
    final unsupported=cFor(member(),['A'],supported:false);
    expect(unsupported.read(scopedTreasuryRequestProvider(oldMonth)),isNull);
    expect(unsupported.read(scopedTreasuryLegacyClinicsProvider),{'A'});
    unsupported.dispose();
    g.db.execute("INSERT INTO sync_queue(action,table_name,record_id,status) VALUES('delete','debts','old','pending')");
    final dirty=cFor(member(),['A']);
    expect(dirty.read(scopedTreasuryRequestProvider(oldMonth)),isNull);
    expect(dirty.read(scopedTreasuryLegacyClinicsProvider),{'A'});
    dirty.dispose();
  });

  test('legacy fallback only reads assigned expenses and visible clinic rows',(){
    final g=GenDb.open();
    addTearDown(g.dispose);
    g.db.setOwnerUid(actor);
    for(final r in [
      {'id':'a','date':'2027-01-02','clinic_id':'A','amount':10.15,'payment':'نقد'},
      {'id':'b','date':'2027-01-02','clinic_id':'B','amount':100,'payment':'كاش'},
      {'id':'global','date':'2027-01-02','amount':1000,'payment':'كاش'},
      {'id':'a2','date':'2027-01-03','clinic_id':'A','amount':1.23,'payment':'تحويل'},
      {'id':'old','date':'2026-01-03','clinic_id':'A','amount':10000,'payment':'كاش'},
    ]) {
      g.repos.expenses.upsert(r);
    }
    final e=g.repos.expenses.monthExpenseTotals(month,clinics:{'A'});
    expect(e.total,11.38);
    expect(e.cash,10.15);
    expect(e.xfer,1.23);
    expect(g.repos.expenses.getByMonth(month,clinics:{'A'}).map((e)=>e['id']).toSet(),{'a','a2'});
    expect(g.repos.expenses.monthExpenseTotals(month).total,1111.38);
    g.repos.records.upsert({'id':'a','clinic_id':'A','clinic':'A','date':'2027-01-02'});
    final tb=treasuryTablesInClinics((
      records:[{'id':'a','clinic_id':'A','clinic':'A'},
        {'id':'foreign','clinic_id':'B','clinic':'A'},
        {'id':'unassigned','clinic':'A'},
        {'id':'conflict','clinic_id':'A','clinic':'B'}],
      prosthetics:<Map<String,Object?>>[],debts:<Map<String,Object?>>[],
    ),{'A'},db:g.db);
    expect(tb.records.map((r)=>r['id']).toList(),['a']);
    g.repos.records.upsert({'id':'forged','date':'2027-01-02','clinic_id':'B','clinic':'A'});
    g.db.execute("UPDATE records SET clinic_id='B', data=json_set(coalesce(data,'{}'),'\$.clinic_id','A') WHERE id='forged'");
    expect(g.db.queryFirst("SELECT clinic_id FROM records WHERE id='forged'")!['clinic_id'],'B');
    final forged=g.repos.records.getById('forged')!;
    expect(forged['clinic_id'],'A'); // historical blob overwrites display column
    expect(treasuryStoredScopeRows(g.db,'records',[forged],{'A'}),isEmpty);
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
      g.repos.records.upsert({'id':'a','clinic_id':'A','clinic':'A','date':'2027-01-02','payment':'كاش','amount':10});
      g.repos.records.upsert({'id':'b','clinic_id':'B','clinic':'B','date':'2027-01-02','payment':'كاش','amount':10000});
      final tr=_Transport();
      var rawReads=0;
      final c=ProviderContainer(overrides:[
        staffAdminSession(),
        reposProvider.overrideWithValue(g.repos),
        localDbProvider.overrideWithValue(g.db),
        syncContextProvider.overrideWithValue(SyncContext(db:g.db,repos:g.repos,transport:tr)),
        selectedMonthProvider.overrideWith((ref)=>month),
        treasuryClinicScopedModeProvider.overrideWithValue(true),
        scopedTreasuryLegacyClinicsProvider.overrideWithValue({'A'}),
        treasurySparseModeProvider.overrideWithValue(false),
        appConfigProvider.overrideWithValue(const {'clinics':['A']}),
        clinicsProvider.overrideWithValue(const ['A']),
        currencyProvider.overrideWithValue('د.ل'),
        desktopPrefsProvider.overrideWithValue(const {}),
        apptRangeFetcherProvider.overrideWithValue(null),
        scopedTreasuryRequestProvider(month).overrideWithValue((
          transport:tr,actor:actor,tenant:tenant,clinic:clinic,
          membershipEpoch:1,permissionEpoch:1,db:g.db,
        )),
        monthMoneyTablesProvider(month).overrideWith((ref){
          rawReads++;
          return (records:<Map<String,Object?>>[
            {'id':'a','clinic_id':'A','clinic':'A','date':'2027-01-02','payment':'كاش','amount':10},
            {'id':'b','clinic_id':'B','clinic':'B','date':'2027-01-02','payment':'كاش','amount':10000},
          ],prosthetics:<Map<String,Object?>>[],debts:<Map<String,Object?>>[]);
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
      await tester.ensureVisible(find.byKey(const Key('treasury-scoped-local-details')));
      await tester.tap(find.byKey(const Key('treasury-scoped-local-details')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('tr2-row-A')),findsOneWidget);
      expect(find.byKey(const Key('tr2-row-B')),findsNothing);
      expect(rawReads,1);
      expect(find.byType(ScopedTreasuryLegacyNotice),findsOneWidget);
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
