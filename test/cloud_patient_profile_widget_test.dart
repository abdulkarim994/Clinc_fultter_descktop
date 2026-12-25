import 'dart:async';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/auth/auth_contracts.dart';
import 'package:dental_clinic_flutter/data/cloud/cloud_config.dart';
import 'package:dental_clinic_flutter/data/cloud/membership_transport.dart';
import 'package:dental_clinic_flutter/data/cloud/patient_visit_view.dart';
import 'package:dental_clinic_flutter/data/cloud/patient_appointment_preflight.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/db/active_patient_cache.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:dental_clinic_flutter/features/patients/cloud_patient_profile.dart';
import 'package:dental_clinic_flutter/features/patients/patient_profile_screen.dart';
import 'package:dental_clinic_flutter/widgets/app_skeleton.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/phase3_patient_fixture.dart';

class _Auth extends AuthController {
  @override
  AuthState build() => const SignedIn(AuthUser(
    uid: Phase3PatientFixture.owner, email: 'synthetic@example.invalid',
  ));
}

class _Membership extends MembershipController {
  @override
  MembershipState build() => const MembershipState(membership: Membership(
    tenantId: Phase3PatientFixture.owner, role: 'owner', clinics: [],
    active: true, leaseDays: 7, lastRenewedAt: null, epoch: 1, isOwner: true,
  ));
}

class _PreviewServer extends FakeSyncServer
    implements PatientExactSummaryTransport, PatientVisitViewTransport,
        PatientSectionViewTransport {
  int summaries = 0;
  int visits = 0;
  final sectionCalls = <PatientViewSection>[];
  final pending = Completer<PatientVisitViewPage>();
  PatientSearchCancellation? visitCancel;

  @override
  Future<PatientExactSummary> fetchPatientExactSummary({
    required String actorId, required String tenantId, required String patientId,
    required String clinicId, required PatientSearchCancellation cancellation,
  }) async {
    summaries++;
    expect(actorId,Phase3PatientFixture.owner);
    expect(tenantId,Phase3PatientFixture.owner);
    expect(patientId,'p');
    expect(clinicId,Phase3PatientFixture.clinic);
    return const PatientExactSummary(
      id:'p',name:'Synthetic Target',phone:'',fileCode:'F-1',
      exactVisibleVisitCount:2,exactVisibleRecordCount:2,hasUnlinkedNameMatches:true,
      grossCents:15000,paidCents:10050,remainingCents:4950,
    );
  }

  @override
  Future<PatientVisitViewPage> fetchPatientVisitView({
    required String patientId, required String tenantId, String? clinicId,
    PatientVisitViewCursor? after, int limit=20,
    required PatientSearchCancellation cancellation,
  }) {
    visits++;
    expect(patientId,'p');
    expect(clinicId,Phase3PatientFixture.clinic);
    expect(limit,20);
    visitCancel=cancellation;
    return pending.future;
  }
  @override
  Future<PatientVisitViewPage> fetchPatientSectionView({
    required PatientViewSection section,
    required String patientId,
    required String tenantId,
    String? clinicId,
    PatientVisitViewCursor? after,
    int limit = 20,
    required PatientSearchCancellation cancellation,
  }) async {
    sectionCalls.add(section);
    expect(patientId, 'p');
    expect(limit, 20);
    return PatientVisitViewPage(rows: const [
      PatientVisitViewRow(id: 'a', txid: 1, deleted: false,
          payload: {'date': '2026-01-01'}),
    ], next: null, hasUnlinkedNameMatches: false);
  }

}

class _AppointmentPreviewServer extends _PreviewServer
    implements PatientAppointmentPreflightTransport {
  int registryReads = 0;
  final waiting = Completer<PatientAppointmentRegistryProof>();
  @override
  Future<PatientAppointmentRegistryProof> fetchPatientAppointmentRegistry({
    required String actorId, required String patientId,
    required String clinicId, required PatientSearchCancellation cancellation,
  }) {
    registryReads++;
    expect(actorId,Phase3PatientFixture.owner);
    expect(patientId,'p');
    expect(clinicId,Phase3PatientFixture.clinic);
    return waiting.future;
  }
}

void main() {
  testWidgets('real shared profile cold preview is ephemeral, summary first, visits only on demand',
      (tester) async {
    final fixture=Phase3PatientFixture();
    addTearDown(() {
      fixture.db.close();
      fixture.directory.deleteSync(recursive:true);
    });
    final server=_PreviewServer();
    final overrides=[
      dbDirProvider.overrideWithValue(fixture.directory.path),
      localDbProvider.overrideWithValue(fixture.db),
      reposProvider.overrideWithValue(fixture.repos),
      authProvider.overrideWith(_Auth.new),
      membershipProvider.overrideWith(_Membership.new),
      cloudConfigProvider.overrideWithValue(const CloudConfig(
        supabaseUrl:'https://preview.invalid',anonKey:'test')),
      transportProvider.overrideWithValue(server),
      patientExactReadOnlyPreviewProvider.overrideWithValue(true),
      patientProfileHistoryFetcherProvider.overrideWithValue((_,_) async {
        throw StateError('Cold preview must not hydrate full history');
      }),
    ];
    final before=fixture.repos.patientReads.revision;
    await tester.pumpWidget(ProviderScope(
      overrides:overrides,
      child:const MaterialApp(home:PatientProfileScreen(
        patientName:'Unverified display alias',patientId:'p',
        clinic:Phase3PatientFixture.clinic,
      )),
    ));
    await tester.pump();
    await tester.pump();
    expect(server.summaries,1);
    expect(server.visits,0);
    expect(server.sectionCalls,isEmpty);
    expect(find.byKey(const Key('pp-cloud-view-only')),findsOneWidget);
    expect(find.byKey(const Key('pp-cloud-money-not-final')),findsOneWidget);
    expect(find.text('المدفوع المرتبط بالمعرّف: 100.50'),findsOneWidget);
    expect(fixture.repos.patients.getById('p'),isNull);
    expect(ActivePatientCache(fixture.db).isActive(
      clinicId:Phase3PatientFixture.clinic,patientId:'p'),isFalse);
    await tester.tap(find.byKey(const Key('pp-cloud-open-visits')));
    await tester.pump();
    expect(server.visits,1);
    expect(tester.widget<AppSkeleton>(
      find.byKey(const Key('pp-cloud-visits-skeleton'))).itemCount,2);
    await tester.tap(find.text('الملخص'));
    await tester.pump();
    expect(server.visitCancel!.isCancelled,isTrue);
    server.pending.complete(PatientVisitViewPage(rows: const [
      PatientVisitViewRow(id:'r',txid:1,deleted:false,payload:{'service':'synthetic'}),
    ],next:null,hasUnlinkedNameMatches:true));
    await tester.pump();
    expect(find.byKey(const ValueKey('pp-cloud-visit-r')),findsNothing);
    expect(fixture.repos.records.getById('r'),isNull);
    await tester.tap(find.text('المواعيد'));
    await tester.pump();
    await tester.pump();
    expect(server.sectionCalls,[PatientViewSection.appointments]);
    expect(server.visits,1);
    expect(fixture.repos.appointments.getById('a'),isNull);
    expect(fixture.repos.patientReads.revision,before);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(),isNull);
  });

  testWidgets('QA appointment form only downloads registry on confirmed untimed save', (tester) async {
    final fixture=Phase3PatientFixture();
    addTearDown(() {
      fixture.db.close();
      fixture.directory.deleteSync(recursive:true);
    });
    fixture.repos.settings.set('app.config',{
      'clinics':[Phase3PatientFixture.clinic],
      'bookingSystem':'traditional',
    });
    final server=_AppointmentPreviewServer();
    final sync=SyncContext(db:fixture.db,repos:fixture.repos,transport:server,
      isOnline:()=>true);
    await tester.pumpWidget(ProviderScope(
      overrides:[
        dbDirProvider.overrideWithValue(fixture.directory.path),
        localDbProvider.overrideWithValue(fixture.db),
        reposProvider.overrideWithValue(fixture.repos),
        authProvider.overrideWith(_Auth.new),
        membershipProvider.overrideWith(_Membership.new),
        cloudConfigProvider.overrideWithValue(const CloudConfig(
          supabaseUrl:'https://preview.invalid',anonKey:'test')),
        transportProvider.overrideWithValue(server),
        syncContextProvider.overrideWithValue(sync),
        patientExactReadOnlyPreviewProvider.overrideWithValue(true),
        patientProfileHistoryFetcherProvider.overrideWithValue((_,_) async {
          throw StateError('First committed appointment must not hydrate full history');
        }),
      ],
      child:const MaterialApp(home:PatientProfileScreen(
        patientName:'Synthetic Target',patientId:'p',
        clinic:Phase3PatientFixture.clinic,
      )),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('المواعيد'));
    await tester.pumpAndSettle();
    final add=find.byKey(const Key('pp-cold-appointment-add'));
    await tester.ensureVisible(add);
    await tester.tap(add);
    await tester.pumpAndSettle();
    expect(find.byType(DatePickerDialog),findsOneWidget);
    expect(server.registryReads,0);
    expect(fixture.repos.patients.getById('p'),isNull);
    expect(fixture.repos.appointments.getAll(),isEmpty);
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(server.registryReads,0);
    expect(fixture.repos.patients.getById('p'),isNull);
    await tester.tap(find.byKey(const Key('pp-cold-appointment-confirm')));
    await tester.pump();
    expect(server.registryReads,1);
    expect(fixture.repos.appointments.getAll(),isEmpty);
    expect(ActivePatientCache(fixture.db).isActive(
      clinicId:Phase3PatientFixture.clinic,patientId:'p'),isFalse);
    server.waiting.complete(PatientAppointmentRegistryProof.decode({
      'version':1,'actor':Phase3PatientFixture.owner,
      'tenant':Phase3PatientFixture.owner,'scope':'exact_owner_registry',
      'registry':{
        'entity':'patients','id':'p','clinic_id':Phase3PatientFixture.clinic,
        '_hlc':'1760000000000:0:synthetic','_origin':'synthetic',
        '_deleted':false,'server_seq':4,'txid':3,
        'payload':{
          'id':'p','name':'Synthetic Target','clinic_id':Phase3PatientFixture.clinic,
        },
      },
    },actorId:Phase3PatientFixture.owner,patientId:'p',clinicId:Phase3PatientFixture.clinic));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('pp-cloud-view-only')),findsNothing);
    expect(find.byKey(const Key('pp-cold-appointment-local-status')),findsOneWidget);
    expect(find.byKey(const Key('pp-active-finance-incomplete')),findsOneWidget);
    expect(fixture.repos.appointments.getAll().single['patient_id'],'p');
    expect(fixture.repos.appointments.getAll().single['_dirty'],1);
    expect(ActivePatientCache(fixture.db).isActive(
      clinicId:Phase3PatientFixture.clinic,patientId:'p'),isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(),isNull);
  });

}
