import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/cloud/scoped_calendar_page.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/features/appointments/appointments_tab.dart';
import 'package:dental_clinic_flutter/features/appointments/sparse_calendar_preview.dart';
import 'package:dental_clinic_flutter/features/appointments/owner_clinic_read_preview.dart';
import 'package:dental_clinic_flutter/features/desktop/screens/appointments_desktop.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _CalendarFake implements ScopedCalendarTransport {
  final calls = <ScopedCalendarRequest>[];
  @override
  Future<ScopedCalendarPage> fetchScopedCalendarPage(ScopedCalendarRequest request) async {
    calls.add(request);
    final next = request.after != null;
    final n = next ? 1 : 20;
    final rows = [for (var i=0;i<n;i++) {
      'id': 'a${(next ? 20 : i).toString().padLeft(3,'0')}',
      'date': request.from, 'clinic_id': request.clinic,
      'patient_name': request.multiClinic ? '${request.clinic} synthetic ${next ? 20 : i}' :
          next ? 'Synthetic next page' : 'Synthetic first $i',
      'service': 'QA', 'time':'09:00','status':'pending',
    }];
    return ScopedCalendarPage.decode({
      'protocol':1,'actor':request.owner,'clinic':request.clinic,
      'from':request.from,'to':request.to,'scope':'exact_assigned_server_rows',
      'rows':rows,'has_more':!next,
      'next':next ? null : {'id':rows.last['id'],'date':request.from},
    },request);
  }
}

void main() {
  for (final desktop in [false,true]) {
    testWidgets('${desktop ? 'Desktop' : 'Phone'} multi-clinic legacy QA calendar explicitly selects one clinic',
        (tester) async {
      final db = LocalDb.open(':memory:')..setOwnerUid('synthetic-owner');
      final fake = _CalendarFake();
      addTearDown(db.close);
      final changes = db.queryFirst('SELECT total_changes() AS n')?['n'];
      await tester.pumpWidget(ProviderScope(overrides: [
        localDbProvider.overrideWithValue(db),
        appConfigProvider.overrideWithValue(const {'clinics':['QA A','QA B']}),
        sparseReplicationProvider.overrideWithValue(false),
        multiClinicOwnerReadOnlyPreviewProvider.overrideWithValue(true),
        scopedCalendarTransportProvider.overrideWithValue(fake),
      ],child: MaterialApp(home: Scaffold(body: desktop
          ? const DesktopAppointmentsScreen()
          : const AppointmentsTab(initialDay:'2026-12-28')))));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('sparse-calendar-choose-clinic')), findsOneWidget);
      expect(fake.calls,isEmpty);
      final selector = find.byKey(const Key('sparse-calendar-clinic-selector'));
      await tester.tap(selector);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey(('calendar-clinic','QA A'))).last);
      await tester.pumpAndSettle();
      expect(find.text('QA A synthetic 0'), findsOneWidget);
      expect(fake.calls.single.clinic,'QA A');
      expect(fake.calls.single.rpcName,scopedCalendarMultiClinicRpc);
      expect(fake.calls.single.after,isNull);
      await tester.tap(find.text('الصفحة التالية (20)'));
      await tester.pumpAndSettle();
      expect(fake.calls.last.after?.id,'a019');
      await tester.tap(selector);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey(('calendar-clinic','QA B'))).last);
      await tester.pumpAndSettle();
      expect(find.text('QA A synthetic 20'),findsNothing);
      expect(find.text('QA B synthetic 0'),findsOneWidget);
      expect(fake.calls.last.clinic,'QA B');
      expect(fake.calls.last.after,isNull);
      expect(fake.calls.length,3);
      expect(db.query('SELECT * FROM sync_queue'),isEmpty);
      expect(db.queryFirst('SELECT total_changes() AS n')?['n'],changes);
      await tester.pumpWidget(const SizedBox());
    });
  }

  for (final desktop in [false,true]) {
    testWidgets('${desktop ? 'Desktop' : 'Phone'} sparse calendar reads bounded pages without canonical pruning', (tester) async {
      final db = LocalDb.open(':memory:')..setOwnerUid('synthetic-owner');
      final fake = _CalendarFake();
      db.execute("""INSERT INTO appointments(id,owner_uid,clinic_id,patient_name,date,status,data)
        VALUES('old-canonical','synthetic-owner','QA','Synthetic canonical','2020-01-01','completed','{"archivedOn":"2020-01-01"}')""");
      final changes = db.queryFirst('SELECT total_changes() AS n')?['n'];
      addTearDown(db.close);
      await tester.pumpWidget(ProviderScope(overrides: [
        localDbProvider.overrideWithValue(db),
        appConfigProvider.overrideWithValue(const {'clinics':['QA']}),
        sparseReplicationProvider.overrideWithValue(true),
        scopedCalendarTransportProvider.overrideWithValue(fake),
      ],child: MaterialApp(home: Scaffold(body: desktop
          ? const DesktopAppointmentsScreen()
          : const AppointmentsTab(initialDay:'2026-12-28')))));
      for (var i=0;i<20 && find.text('Synthetic first 0').evaluate().isEmpty;i++) {
        await tester.pump(const Duration(milliseconds:50));
      }
      expect(find.byKey(const Key('sparse-calendar-preview')), findsOneWidget);
      expect(find.text('Synthetic first 0'), findsOneWidget);
      expect(fake.calls, hasLength(1));
      expect(fake.calls.single.owner,'synthetic-owner');
      expect(fake.calls.single.clinic,'QA');
      expect(fake.calls.single.parameters['p_limit'],20);
      expect(fake.calls.single.after,isNull);
      await tester.tap(find.text('الصفحة التالية (20)'));
      for (var i=0;i<20 && find.text('Synthetic next page').evaluate().isEmpty;i++) {
        await tester.pump(const Duration(milliseconds:50));
      }
      expect(find.text('Synthetic next page'), findsOneWidget);
      expect(fake.calls, hasLength(2));
      expect(fake.calls.last.after?.id,'a019');
      expect(db.query('SELECT id FROM appointments'),[{'id':'old-canonical'}]);
      expect(db.query('SELECT * FROM sync_queue'),isEmpty);
      expect(db.queryFirst('SELECT total_changes() AS n')?['n'],changes);
      await tester.pumpWidget(const SizedBox());
    });
  }
}
