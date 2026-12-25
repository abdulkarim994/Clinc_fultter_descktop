import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/cloud/scoped_day_activity.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/features/desktop/screens/home_desktop.dart';
import 'package:dental_clinic_flutter/features/appointments/owner_clinic_read_preview.dart';
import 'package:dental_clinic_flutter/features/records/daily_income_screen.dart';
import 'package:dental_clinic_flutter/features/records/sparse_day_activity_dashboard.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _ActivityFake implements ScopedDayActivityTransport {
  final calls=<ScopedDayActivityRequest>[];
  @override
  Future<ScopedDayActivity> fetchScopedDayActivity(ScopedDayActivityRequest request) async {
    calls.add(request);
    return ScopedDayActivity.decode({
      'protocol':1,'actor':request.owner,'clinic':request.clinic,'day':request.day,
      'scope':'exact_assigned_live_rows_only','counts':{
        'appointment_rows':request.clinic=='QA B'?42:21,'record_rows':0,'prosthetic_rows':5,
      },
    },request);
  }
}

class _FinanceActivityFake extends _ActivityFake implements ScopedDayFinanceSubsetTransport {
  final financeCalls=<ScopedDayActivityRequest>[];
  @override
  Future<ScopedDayFinanceSubset> fetchScopedDayFinanceSubset(ScopedDayActivityRequest request) async {
    financeCalls.add(request);
    return ScopedDayFinanceSubset.decode({
      'protocol':1,'actor':request.owner,'clinic':request.clinic,'day':request.day,
      'scope':'positive_exact_cents_direct_records_and_assigned_expenses_only',
      'amounts':{'record_cash':request.clinic=='QA B'?2222:1116,'record_transfer':123,'expense_cash':200,'expense_transfer':500},
    },request);
  }
}

void main() {
  for(final desktop in [false,true]) {
    testWidgets('${desktop ? 'Desktop' : 'Phone'} sparse home reads exact counts, not local money', (tester) async {
      final db=LocalDb.open(':memory:')..setOwnerUid('synthetic-owner');
      final transport=_ActivityFake();
      db.execute("""INSERT INTO records(id,owner_uid,clinic_id,patient_name,date,amount)
        VALUES('dirty-local','synthetic-owner','QA','Synthetic local','2020-01-01',12345)""");
      final changes=db.queryFirst('SELECT total_changes() AS n')?['n'];
      addTearDown(db.close);
      await tester.pumpWidget(ProviderScope(overrides:[
        localDbProvider.overrideWithValue(db),
        appConfigProvider.overrideWithValue(const {'clinics':['QA']}),
        sparseReplicationProvider.overrideWithValue(true),
        scopedDayActivityTransportProvider.overrideWithValue(transport),
      ],child:MaterialApp(home:Scaffold(body:desktop ? const DesktopHomeScreen() : const DailyIncomeScreen()))));
      for(var i=0;i<20 && find.byKey(const ValueKey('activity-appointments')).evaluate().isEmpty;i++) {
        await tester.pump(const Duration(milliseconds:50));
      }
      expect(find.byKey(const Key('sparse-day-activity-dashboard')),findsOneWidget);
      expect(find.byKey(const Key('sparse-daily-finance-unavailable')),findsOneWidget);
      expect(tester.widget<Text>(find.byKey(const ValueKey('activity-appointments'))).data,'21');
      expect(tester.widget<Text>(find.byKey(const ValueKey('activity-records'))).data,'0');
      expect(find.text('Synthetic local'),findsNothing);
      expect(transport.calls,hasLength(1));
      final day=transport.calls.single.day;
      expect(transport.calls.single.owner,'synthetic-owner');
      expect(transport.calls.single.clinic,'QA');
      await tester.tap(find.byTooltip('اليوم السابق'));
      for(var i=0;i<20 && transport.calls.length<2;i++) {
        await tester.pump(const Duration(milliseconds:50));
      }
      expect(transport.calls,hasLength(2));
      expect(transport.calls.last.day,isNot(day));
      expect(db.queryFirst('SELECT total_changes() AS n')?['n'],changes);
      expect(db.query('SELECT * FROM sync_queue'),isEmpty);
      await tester.pumpWidget(const SizedBox());
    });
  }
  for(final desktop in [false,true]) {
    testWidgets('${desktop ? 'Desktop' : 'Phone'} sparse partial finance is not a full ledger', (tester) async {
      tester.view.physicalSize=const Size(1200,1200);
      tester.view.devicePixelRatio=1.0;
      addTearDown(tester.view.reset);
      final db=LocalDb.open(':memory:')..setOwnerUid('synthetic-owner');
      final transport=_FinanceActivityFake();
      addTearDown(db.close);
      await tester.pumpWidget(ProviderScope(overrides:[
        localDbProvider.overrideWithValue(db),
        appConfigProvider.overrideWithValue(const {'clinics':['QA']}),
        sparseReplicationProvider.overrideWithValue(true),
        scopedDayActivityTransportProvider.overrideWithValue(transport),
        currencyProvider.overrideWithValue('USD'),
      ],child:MaterialApp(home:Scaffold(body:desktop ? const DesktopHomeScreen() : const DailyIncomeScreen()))));
      for(var i=0;i<20 && find.byKey(const Key('sparse-daily-finance-subset')).evaluate().isEmpty;i++) {
        await tester.pump(const Duration(milliseconds:50));
      }
      expect(find.byKey(const Key('sparse-daily-finance-unavailable')),findsOneWidget);
      expect(find.byKey(const Key('sparse-daily-finance-subset')),findsOneWidget);
      expect(find.byKey(const ValueKey('daily-partial-record-cash')),findsOneWidget);
      expect(find.byKey(const ValueKey('daily-partial-record-transfer')),findsOneWidget);
      expect(find.byKey(const ValueKey('daily-partial-expense-cash')),findsOneWidget);
      expect(find.byKey(const ValueKey('daily-partial-expense-transfer')),findsOneWidget);
      expect(transport.financeCalls,hasLength(1));
      expect(transport.financeCalls.single.owner,'synthetic-owner');
      expect(transport.financeCalls.single.day,transport.calls.single.day);
      expect(db.query('SELECT * FROM sync_queue'),isEmpty);
      await tester.pumpWidget(const SizedBox());
    });
  }
  for(final desktop in [false,true]) {
    testWidgets('${desktop?'Desktop':'Phone'} multi-clinic preview selects one clinic and does not merge or mutate', (tester) async {
      tester.view.physicalSize=const Size(1200,1200);
      tester.view.devicePixelRatio=1;
      addTearDown(tester.view.reset);
      final db=LocalDb.open(':memory:')..setOwnerUid('synthetic-owner');
      final transport=_FinanceActivityFake();
      addTearDown(db.close);
      final changes=db.queryFirst('SELECT total_changes() AS n')?['n'];
      await tester.pumpWidget(ProviderScope(overrides:[
        localDbProvider.overrideWithValue(db),
        appConfigProvider.overrideWithValue(const {'clinics':['QA A','QA B']}),
        sparseReplicationProvider.overrideWithValue(false),
        multiClinicOwnerReadOnlyPreviewProvider.overrideWithValue(true),
        scopedDayActivityTransportProvider.overrideWithValue(transport),
        currencyProvider.overrideWithValue('USD'),
      ],child:MaterialApp(home:Scaffold(body:desktop?const DesktopHomeScreen():const DailyIncomeScreen()))));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('sparse-day-choose-clinic')),findsOneWidget);
      expect(transport.calls,isEmpty);
      expect(transport.financeCalls,isEmpty);
      final selector=find.byKey(const Key('sparse-day-clinic-selector'));
      await tester.tap(selector);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey(('day-clinic','QA A'))).last);
      await tester.pumpAndSettle();
      expect(transport.calls.single.clinic,'QA A');
      expect(transport.calls.single.activityRpcName,scopedDayMultiClinicActivityRpc);
      expect(transport.financeCalls.single.financeRpcName,scopedDayMultiClinicFinanceSubsetRpc);
      final counts=find.byKey(const ValueKey('activity-appointments'));
      expect(tester.widget<Text>(counts).data,'21');
      final cash=find.byKey(const ValueKey('daily-partial-record-cash'));
      final aCash=tester.widget<Text>(cash).data;
      expect(find.byKey(const Key('sparse-daily-finance-unavailable')),findsOneWidget);
      await tester.tap(selector);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey(('day-clinic','QA B'))).last);
      await tester.pumpAndSettle();
      expect(transport.calls.length,2);
      expect(transport.financeCalls.length,2);
      expect(transport.calls.last.clinic,'QA B');
      expect(transport.financeCalls.last.clinic,'QA B');
      expect(tester.widget<Text>(counts).data,'42');
      expect(tester.widget<Text>(cash).data,isNot(aCash));
      expect(find.byKey(const Key('sparse-daily-finance-unavailable')),findsOneWidget);
      expect(db.query('SELECT * FROM sync_queue'),isEmpty);
      expect(db.queryFirst('SELECT total_changes() AS n')?['n'],changes);
      await tester.pumpWidget(const SizedBox());
    });
  }
}
