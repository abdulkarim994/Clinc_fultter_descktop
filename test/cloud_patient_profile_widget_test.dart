import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/auth/auth_contracts.dart';
import 'package:dental_clinic_flutter/data/cloud/cloud_config.dart';
import 'package:dental_clinic_flutter/data/cloud/r2_client.dart';
import 'package:dental_clinic_flutter/data/license/license_state.dart' show xrayAllowedProvider;
import 'package:dental_clinic_flutter/data/cloud/membership_transport.dart';
import 'package:dental_clinic_flutter/data/cloud/patient_visit_view.dart';
import 'package:dental_clinic_flutter/data/cloud/exact_clinical_notes.dart';
import 'package:dental_clinic_flutter/data/cloud/exact_review_note.dart';
import 'package:dental_clinic_flutter/data/sync/exact_review_note_queue.dart';
import 'package:dental_clinic_flutter/features/records/exact_review_note_action.dart';
import 'package:dental_clinic_flutter/data/sync/exact_clinical_note_queue.dart';
import 'package:dental_clinic_flutter/features/patients/exact_clinical_notes_pane.dart';
import 'package:dental_clinic_flutter/data/cloud/patient_appointment_preflight.dart';
import 'package:dental_clinic_flutter/data/cloud/patient_appointment_edit_preflight.dart';
import 'package:dental_clinic_flutter/data/sync/appointment_note_cas_queue.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/db/active_patient_cache.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:dental_clinic_flutter/features/patients/cloud_patient_profile.dart';
import 'package:dental_clinic_flutter/features/appointments/appointments_tab.dart' show apptRevProvider;
import 'package:dental_clinic_flutter/features/finance/finance_screen.dart' show financeRevProvider;
import 'package:dental_clinic_flutter/features/patients/patient_profile_screen.dart';
import 'package:dental_clinic_flutter/widgets/app_skeleton.dart';
import 'package:dental_clinic_flutter/features/xrays/cold_exact_xray_action.dart';
import 'package:dental_clinic_flutter/features/xrays/xray_store.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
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

typedef _SummaryScope = (String, String, String, String);
typedef _PageScope = (String, String, String?, PatientVisitViewCursor?, int);
typedef _RegistryScope = (String, String, String);

const _expectedSummaryScope = (
  Phase3PatientFixture.owner, Phase3PatientFixture.owner,
  'p', Phase3PatientFixture.clinic,
);
const _PageScope _expectedPageScope = (
  'p', Phase3PatientFixture.owner, Phase3PatientFixture.clinic, null, 20,
);
const _expectedRegistryScope = (
  Phase3PatientFixture.owner, 'p', Phase3PatientFixture.clinic,
);

class _PreviewServer extends FakeSyncServer
    implements PatientExactSummaryTransport, PatientVisitViewTransport,
        PatientSectionViewTransport {
  int summaries = 0;
  int summaryResponses = 0;
  int visits = 0;
  int invalidScopes = 0;
  final summaryScopes = <_SummaryScope>[];
  final visitScopes = <_PageScope>[];
  final sectionScopes = <_PageScope>[];
  final sectionCalls = <PatientViewSection>[];
  final pending = Completer<PatientVisitViewPage>();
  PatientSearchCancellation? visitCancel;

  // App callbacks in a real device binding can run outside the guarded test
  // zone during pumpWidget/tap. flutter_test.expect performs an async-test
  // guard check even when the matcher is correct; a thrown guard error
  // would be caught by the application's ordinary network error handler.
  // Record arguments and enforce scope with plain Dart here, then assert the
  // exact captured arguments in the TEST body after the callback finishes.
  void validateScope(bool matches) {
    if (!matches) {
      invalidScopes++;
      throw StateError('Synthetic preview request scope mismatch');
    }
  }

  void assertScopes() {
    expect(invalidScopes, 0);
    expect(summaryScopes, everyElement(_expectedSummaryScope));
    expect(visitScopes, everyElement(_expectedPageScope));
    expect(sectionScopes, everyElement(_expectedPageScope));
  }

  Map<String, Object?> get diagnostics => {
    'summary_calls': summaries,
    'summary_responses': summaryResponses,
    'visit_calls': visits,
    'section_calls': sectionCalls.length,
    'invalid_scopes': invalidScopes,
  };

  void finishPending() {
    visitCancel?.cancel();
    if (!pending.isCompleted) {
      pending.complete(PatientVisitViewPage(
        rows: const [], next: null, hasUnlinkedNameMatches: false,
      ));
    }
  }

  @override
  Future<PatientExactSummary> fetchPatientExactSummary({
    required String actorId, required String tenantId, required String patientId,
    required String clinicId, required PatientSearchCancellation cancellation,
  }) async {
    summaries++;
    final scope = (actorId, tenantId, patientId, clinicId);
    summaryScopes.add(scope);
    validateScope(scope == _expectedSummaryScope);
    summaryResponses++;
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
    final scope = (patientId, tenantId, clinicId, after, limit);
    visitScopes.add(scope);
    validateScope(scope == _expectedPageScope);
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
    final scope = (patientId, tenantId, clinicId, after, limit);
    sectionScopes.add(scope);
    validateScope(scope == _expectedPageScope);
    return PatientVisitViewPage(rows: const [
      PatientVisitViewRow(id: 'a', txid: 1, deleted: false,
          payload: {'date': '2026-01-01'}),
    ], next: null, hasUnlinkedNameMatches: false);
  }
}

class _AppointmentPreviewServer extends _PreviewServer
    implements PatientAppointmentPreflightTransport {
  int registryReads = 0;
  final registryScopes = <_RegistryScope>[];
  final waiting = Completer<PatientAppointmentRegistryProof>();

  @override
  void assertScopes() {
    super.assertScopes();
    expect(registryScopes, everyElement(_expectedRegistryScope));
  }

  @override
  Map<String, Object?> get diagnostics => {
    ...super.diagnostics,
    'registry_calls': registryReads,
    'registry_completed': waiting.isCompleted,
  };

  @override
  void finishPending() {
    super.finishPending();
    if (registryReads > 0 && !waiting.isCompleted) {
      waiting.completeError(StateError('test registry request closed'));
    }
  }

  @override
  Future<PatientAppointmentRegistryProof> fetchPatientAppointmentRegistry({
    required String actorId, required String patientId,
    required String clinicId, required PatientSearchCancellation cancellation,
  }) {
    registryReads++;
    final scope = (actorId, patientId, clinicId);
    registryScopes.add(scope);
    validateScope(scope == _expectedRegistryScope);
    return waiting.future;
  }
}

class _ReviewNotePreviewServer extends _PreviewServer implements ExactReviewNoteTransport{
  int preflights=0,patches=0;
  bool acknowledgePatch=false;
  final proof=Completer<ExactReviewNoteProof>();
  static const reviewPayload=<String,Object?>{
    'id':'r','patient_id':'p','name':'Synthetic Target','clinic_id':Phase3PatientFixture.clinic,
    'clinic':Phase3PatientFixture.clinic,'service':'مراجعة','amount':0,'payment':'',
    'date':'2026-12-25','notes':'Synthetic old review note','isDebt':0,'isPros':0,
    '_rateSnapshot':{'doctorPct':50}
  };
  @override
  Future<ExactReviewNoteProof> fetchExactReviewNote({
    required String actor,required String patient,required String clinic,
    required String record,required PatientSearchCancellation cancellation,
  }){
    preflights++;
    validateScope((actor,patient,clinic)==_expectedRegistryScope && record=='r');
    return proof.future;
  }
  @override
  Future<ExactReviewNoteAck> patchExactReviewNote(ExactReviewNoteIntent intent)async{
    patches++;
    if (acknowledgePatch) {
      return const ExactReviewNoteAck(conflict:false,serverSeq:4);
    }
    throw StateError('Unexpected review patch');
  }
}

class _ClinicalPreviewServer extends _AppointmentPreviewServer implements ExactClinicalNoteTransport{
  int notePages=0,capabilityChecks=0,creates=0;
  @override
  Future<bool> verifyExactClinicalNoteCapability(String actorId,PatientSearchCancellation cancellation)async{
    capabilityChecks++;validateScope(actorId==Phase3PatientFixture.owner);return true;
  }
  @override
  Future<ExactClinicalNoteAck> applyExactClinicalNote(ExactClinicalNoteIntent intent)async{
    creates++;throw StateError('Widget regression only verifies local save');
  }
  @override
  Future<ExactClinicalNotePage> fetchExactClinicalNotes({
    required String actorId,required String patientId,required String clinicId,
    ExactClinicalNoteCursor? after,required PatientSearchCancellation cancellation,
  })async{
    notePages++;
    validateScope((actorId,patientId,clinicId)==_expectedRegistryScope && after==null);
    return ExactClinicalNotePage(const [
      ExactClinicalNoteRow('synthetic-remote-note-0001','Synthetic remote observation',
        '2026-12-25T00:00:00Z'),
    ],null);
  }
}

class _AppointmentNotePreviewServer extends _AppointmentPreviewServer
    implements PatientAppointmentEditTransport, AppointmentNoteCasTransport {
  int capabilityReads=0;
  int exactReads=0;
  int casCalls=0;
  int noteVersion=5,noteTxid=4;
  String noteHlc='1760000000000:0:synthetic',noteText='synthetic old note';
  static const payload=<String,Object?>{
    'id':'a','patient_id':'p','uid':Phase3PatientFixture.owner,
    'clinic_id':Phase3PatientFixture.clinic,'clinic':Phase3PatientFixture.clinic,
    'name':'Synthetic Target','patient_name':'Synthetic Target',
    'date':'2026-12-26','time':'','status':'pending','booking_kind':'new',
    'notes':'synthetic old note','service':'synthetic',
  };

  @override
  Future<PatientVisitViewPage> fetchPatientSectionView({
    required PatientViewSection section,required String patientId,
    required String tenantId,String? clinicId,PatientVisitViewCursor? after,
    int limit=20,required PatientSearchCancellation cancellation,
  }) async{
    sectionCalls.add(section);
    final scope=(patientId,tenantId,clinicId,after,limit);
    sectionScopes.add(scope);
    validateScope(scope==_expectedPageScope && section==PatientViewSection.appointments);
    final timedPayload = Map<String, Object?>.of(payload)
      ..['id'] = 'timed'
      ..['time'] = '09:00';
    return PatientVisitViewPage(rows:[
      const PatientVisitViewRow(id:'a',txid:4,deleted:false,payload:payload),
      PatientVisitViewRow(id:'timed',txid:5,deleted:false,payload:timedPayload),
    ],next:null,hasUnlinkedNameMatches:false);
  }
  @override
  Future<bool> verifyAppointmentNoteCasProtocol(String actorId,PatientSearchCancellation cancellation) async{
    capabilityReads++;
    validateScope(actorId==Phase3PatientFixture.owner);
    return true;
  }
  @override
  Future<PatientAppointmentEditProof> fetchExactAppointmentForNotes({
    required String actorId,required String patientId,required String clinicId,
    required String appointmentId,required PatientSearchCancellation cancellation,
  }) async{
    exactReads++;
    validateScope((actorId,patientId,clinicId)==_expectedRegistryScope && appointmentId=='a');
    return PatientAppointmentEditProof.decode([{
      'user_id':Phase3PatientFixture.owner,'entity':'appointments','id':'a',
      'clinic_id':Phase3PatientFixture.clinic,'_hlc':noteHlc,
      '_origin':'synthetic','_deleted':false,'server_seq':noteVersion,'txid':noteTxid,
      'payload':{...payload,'notes':noteText},
    }],actorId:actorId,patientId:patientId,clinicId:clinicId,appointmentId:appointmentId);
  }
  @override
  Future<AppointmentNoteCasAck> applyAppointmentNoteCas(AppointmentNoteCasIntent request) async{
    casCalls++;
    throw StateError('Widget test only verifies durable local save, not server dispatch');
  }
}

/// Synthetic-only fixed labels and counters. Never dump the widget tree,
/// request arguments, exception text, patient fields, or DB contents.
Map<String, Object?> _profileDiagnostics(_PreviewServer server) {
  bool has(String key) => find.byKey(Key(key), skipOffstage: false)
      .evaluate().isNotEmpty;
  final panes = find.byType(PatientExactReadOnlyPane, skipOffstage: false)
      .evaluate().toList();
  bool? scopeCurrent;
  if (panes.length == 1) {
    try {
      scopeCurrent = (panes.single.widget as PatientExactReadOnlyPane)
          .isScopeCurrent();
    } catch (_) {
      scopeCurrent = false;
    }
  }
  return {
    ...server.diagnostics,
    'cold_panes': panes.length,
    'cold_scope_current': scopeCurrent,
    'unavailable': has('pp-cloud-unavailable'),
    'stale_account': has('pp-cloud-stale-account'),
    'summary_skeleton': has('pp-cloud-summary-skeleton'),
    'summary_error': has('pp-cloud-summary-error'),
    'money_not_final': has('pp-cloud-money-not-final'),
    'visits_chip': has('pp-cloud-open-visits'),
    'active_pane': has('pp-active-cached-pane'),
  };
}

// Live device bindings can settle a static skeleton before the asynchronous
// fake response has been consumed. Wait for the actual milestone, bounded to
// five seconds, rather than relying on a fixed number of immediate pumps.
Future<void> _waitFor(
  WidgetTester tester,
  bool Function() ready,
  String description, {
  _PreviewServer? server,
}) async {
  for (var i = 0; i < 50 && !ready(); i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  final reached = ready();
  final diagnostic = !reached && server != null
      ? ' | synthetic profile state: ${_profileDiagnostics(server)}' : '';
  expect(reached, isTrue, reason: '$description$diagnostic');
}

Future<void> _waitForWidget(WidgetTester tester, Finder finder, {
  _PreviewServer? server,
}) => _waitFor(tester, () => finder.evaluate().isNotEmpty,
    'Waiting for $finder', server: server);

Future<void> _tapVisible(WidgetTester tester, Finder finder) async {
  await _waitForWidget(tester, finder);
  await tester.ensureVisible(finder);
  await _waitFor(tester, () => finder.hitTestable().evaluate().isNotEmpty,
      'Action is visible and hit-testable: $finder');
  await tester.tap(finder);
}

void main({void Function(Map<String, Object?>)? onQaMetric}) {
  testWidgets('real shared profile cold preview is ephemeral, summary first, visits only on demand',
      (tester) async {
    final fixture=Phase3PatientFixture();
    addTearDown(() {
      fixture.db.close();
      fixture.directory.deleteSync(recursive:true);
    });
    final server=_PreviewServer();
    addTearDown(server.finishPending);
    final overrides=[
      dbDirProvider.overrideWithValue(fixture.directory.path),
      localDbProvider.overrideWithValue(fixture.db),
      reposProvider.overrideWithValue(fixture.repos),
      bookingAlertsRepositoryProvider.overrideWithValue(null),
      authProvider.overrideWith(_Auth.new),
      membershipProvider.overrideWith(_Membership.new),
      cloudConfigProvider.overrideWithValue(const CloudConfig(
        supabaseUrl:'https://preview.invalid',anonKey:'test')),
      transportProvider.overrideWithValue(server),
      onlineProvider.overrideWith((ref) => true),
      patientExactReadOnlyPreviewProvider.overrideWithValue(true),
      patientProfileHistoryFetcherProvider.overrideWithValue((_,_) async {
        throw StateError('Cold preview must not hydrate full history');
      }),
    ];
    final before=fixture.repos.patientReads.revision;
    final firstOpenWatch = Stopwatch()..start();
    await tester.pumpWidget(ProviderScope(
      overrides:overrides,
      child:const MaterialApp(home:PatientProfileScreen(
        patientName:'Unverified display alias',patientId:'p',
        clinic:Phase3PatientFixture.clinic,
      )),
    ));
    await _waitForWidget(tester, find.byKey(const Key('pp-cloud-open-visits')), server: server);
    await _waitForWidget(tester, find.byKey(const Key('pp-cloud-money-not-final')), server: server);
    expect(server.summaries,1);
    expect(server.visits,0);
    expect(server.sectionCalls,isEmpty);
    expect(find.byKey(const Key('pp-cloud-view-only')),findsOneWidget);
    expect(find.byKey(const Key('pp-cloud-money-not-final')),findsOneWidget);
    expect(find.text('المدفوع المرتبط بالمعرّف: 100.50'),findsOneWidget);
    firstOpenWatch.stop();
    onQaMetric?.call({
      'label': 'cold_read_only_first_open',
      'elapsedMicroseconds': firstOpenWatch.elapsedMicroseconds,
      'summaryRequests': server.summaries,
      'visitRequests': server.visits,
      'sectionRequests': server.sectionCalls.length,
    });
    expect(fixture.repos.patients.getById('p'),isNull);
    expect(ActivePatientCache(fixture.db).isActive(
      clinicId:Phase3PatientFixture.clinic,patientId:'p'),isFalse);
    await _tapVisible(tester, find.byKey(const Key('pp-cloud-open-visits')));
    await _waitForWidget(tester, find.byKey(const Key('pp-cloud-visits-skeleton')));
    await _waitFor(tester, () => server.visits == 1, 'Exact visit request');
    expect(server.visits,1);
    expect(tester.widget<AppSkeleton>(
      find.byKey(const Key('pp-cloud-visits-skeleton'))).itemCount,2);
    await _tapVisible(tester, find.text('الملخص'));
    await tester.pump();
    expect(server.visitCancel!.isCancelled,isTrue);
    server.pending.complete(PatientVisitViewPage(rows: const [
      PatientVisitViewRow(id:'r',txid:1,deleted:false,payload:{'service':'synthetic'}),
    ],next:null,hasUnlinkedNameMatches:true));
    await tester.pump();
    expect(find.byKey(const ValueKey('pp-cloud-visit-r')),findsNothing);
    expect(fixture.repos.records.getById('r'),isNull);
    await _tapVisible(tester, find.text('المواعيد'));
    await _waitForWidget(tester, find.byKey(const ValueKey('pp-cloud-visit-a')));
    expect(server.sectionCalls,[PatientViewSection.appointments]);
    expect(server.visits,1);
    expect(fixture.repos.appointments.getById('a'),isNull);
    expect(fixture.repos.patientReads.revision,before);
    server.assertScopes();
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
    addTearDown(server.finishPending);
    final sync=SyncContext(db:fixture.db,repos:fixture.repos,transport:server,
      isOnline:()=>true);
    await tester.pumpWidget(ProviderScope(
      overrides:[
        dbDirProvider.overrideWithValue(fixture.directory.path),
        localDbProvider.overrideWithValue(fixture.db),
        reposProvider.overrideWithValue(fixture.repos),
      bookingAlertsRepositoryProvider.overrideWithValue(null),
        authProvider.overrideWith(_Auth.new),
        membershipProvider.overrideWith(_Membership.new),
        cloudConfigProvider.overrideWithValue(const CloudConfig(
          supabaseUrl:'https://preview.invalid',anonKey:'test')),
        transportProvider.overrideWithValue(server),
      onlineProvider.overrideWith((ref) => true),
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
    await _waitForWidget(tester, find.text('المواعيد'), server: server);
    await _tapVisible(tester, find.text('المواعيد'));
    final add=find.byKey(const Key('pp-cold-appointment-add'));
    await _waitForWidget(tester, add);
    await tester.ensureVisible(add);
    await _tapVisible(tester, add);
    await _waitForWidget(tester, find.byType(DatePickerDialog));
    await tester.pumpAndSettle(const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate, const Duration(seconds: 5));
    expect(find.byType(DatePickerDialog),findsOneWidget);
    expect(server.registryReads,0);
    expect(fixture.repos.patients.getById('p'),isNull);
    expect(fixture.repos.appointments.getAll(),isEmpty);
    await _tapVisible(tester, find.text('OK'));
    await _waitForWidget(tester, find.byKey(const Key('pp-cold-appointment-confirm')));
    await tester.pumpAndSettle(const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate, const Duration(seconds: 5));
    expect(server.registryReads,0);
    expect(fixture.repos.patients.getById('p'),isNull);
    await _tapVisible(tester, find.byKey(const Key('pp-cold-appointment-confirm')));
    await _waitFor(tester, () => server.registryReads == 1, 'Appointment registry preflight', server: server);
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
    await _waitForWidget(tester, find.byKey(const Key('pp-active-cached-pane')), server: server);
    expect(find.byKey(const Key('pp-cloud-view-only')),findsNothing);
    expect(find.byType(CloudPatientProfile),findsOneWidget);
    expect(find.byKey(const Key('pp-active-cached-pane')),findsOneWidget);
    expect(find.byKey(const Key('pp-cold-appointment-local-status')),findsOneWidget);
    expect(find.byKey(const Key('pp-active-finance-incomplete')),findsOneWidget);
    final committed = fixture.repos.appointments.getAll().single;
    expect(find.byKey(ValueKey('pp-active-pending-${committed['id']}')),findsOneWidget);
    expect(add,findsOneWidget);
    expect(tester.widget<FilledButton>(add).onPressed,isNotNull);
    expect(server.registryReads,1);
    expect(server.sectionCalls,[PatientViewSection.appointments]);
    expect(server.visits,0);
    expect(server.summaries,1);
    expect(committed['patient_id'],'p');
    expect(committed['_dirty'],1);
    final marker = ActivePatientCache(fixture.db).activity(
      clinicId: Phase3PatientFixture.clinic, patientId: 'p');
    expect(marker,isNotNull);

    // Repeated appointment in the same active file: opening the local
    // section and form must not hydrate any history or preflight early.
    await _tapVisible(tester, add);
    await _waitForWidget(tester, find.byType(DatePickerDialog));
    await tester.pumpAndSettle(const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate, const Duration(seconds: 5));
    expect(server.registryReads,1);
    expect(fixture.repos.appointments.getAll(),hasLength(1));
    await _tapVisible(tester, find.text('OK'));
    await _waitForWidget(tester,
        find.byKey(const Key('pp-cold-appointment-confirm')));
    await tester.pumpAndSettle(const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate, const Duration(seconds: 5));
    expect(server.registryReads,1);
    expect(fixture.repos.appointments.getAll(),hasLength(1));
    expect(server.sectionCalls,[PatientViewSection.appointments]);
    expect(server.visits,0);
    expect(server.summaries,1);
    await _tapVisible(tester,
        find.byKey(const Key('pp-cold-appointment-confirm')));
    await _waitFor(tester,
        () => fixture.repos.appointments.getAll().length == 2,
        'Second active appointment commit', server: server);
    await tester.pumpAndSettle(const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate, const Duration(seconds: 5));
    expect(server.registryReads,2);
    expect(server.sectionCalls,[PatientViewSection.appointments]);
    expect(server.visits,0);
    expect(server.summaries,1);
    final appointments = fixture.repos.appointments.getAll();
    expect(appointments.map((row) => row['id']).toSet(),hasLength(2));
    expect(appointments.map((row) => row['patient_id']),everyElement('p'));
    expect(appointments.map((row) => row['time']),everyElement(''));
    expect(appointments.map((row) => row['_dirty']),everyElement(1));
    expect(appointments.map((row) => row['status']),everyElement('pending'));
    expect(appointments.map((row) => row['clinic_id']),
        everyElement(Phase3PatientFixture.clinic));
    expect(ActivePatientCache(fixture.db).activity(
      clinicId: Phase3PatientFixture.clinic, patientId: 'p')?['generation'],
      marker?['generation']);
    expect(find.byKey(const Key('pp-active-cached-pane')),findsOneWidget);
    expect(add,findsOneWidget);
    expect(tester.widget<FilledButton>(add).onPressed,isNotNull);
    server.assertScopes();
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(),isNull);
  });


  testWidgets('QA review actual confirmation saves zero-cost exact record and keeps restricted preview', (tester) async {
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
    addTearDown(server.finishPending);
    final sync=SyncContext(db:fixture.db,repos:fixture.repos,transport:server,
      isOnline:()=>true);
    server.pending.complete(PatientVisitViewPage(rows:const [],next:null,
      hasUnlinkedNameMatches:false));
    await tester.pumpWidget(ProviderScope(
      overrides:[
        dbDirProvider.overrideWithValue(fixture.directory.path),
        localDbProvider.overrideWithValue(fixture.db),
        reposProvider.overrideWithValue(fixture.repos),
      bookingAlertsRepositoryProvider.overrideWithValue(null),
        authProvider.overrideWith(_Auth.new),
        membershipProvider.overrideWith(_Membership.new),
        cloudConfigProvider.overrideWithValue(const CloudConfig(
          supabaseUrl:'https://preview.invalid',anonKey:'test')),
        transportProvider.overrideWithValue(server),
      onlineProvider.overrideWith((ref) => true),
        syncContextProvider.overrideWithValue(sync),
        patientExactReadOnlyPreviewProvider.overrideWithValue(true),
        patientProfileHistoryFetcherProvider.overrideWithValue((_,_) async {
          throw StateError('Cold review must not hydrate full history');
        }),
      ],
      child:const MaterialApp(home:PatientProfileScreen(
        patientName:'Synthetic Target',patientId:'p',
        clinic:Phase3PatientFixture.clinic,
      )),
    ));
    await _waitForWidget(tester, find.byKey(const Key('pp-cloud-open-visits')), server: server);
    await _tapVisible(tester, find.byKey(const Key('pp-cloud-open-visits')));
    final add=find.byKey(const Key('pp-cold-review-add'));
    await _waitForWidget(tester, add);
    await tester.ensureVisible(add);
    await _tapVisible(tester, add);
    await _waitForWidget(tester,
        find.byKey(const Key('pp-cold-review-notes')));
    await tester.pumpAndSettle(const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate, const Duration(seconds: 5));
    expect(find.text('القيمة: 0 — لا دفع، لا دين، توثيق زيارة فقط.'),findsOneWidget);
    expect(server.registryReads,0);
    expect(fixture.repos.records.getAll(),isEmpty);
    await tester.enterText(find.byKey(const Key('pp-cold-review-notes')),'synthetic review');
    await tester.pump();
    expect(server.registryReads,0);
    expect(fixture.repos.patients.getById('p'),isNull);
    await _tapVisible(tester, find.byKey(const Key('pp-cold-review-confirm')));
    await _waitFor(tester, () => server.registryReads == 1, 'Review registry preflight', server: server);
    expect(server.registryReads,1);
    expect(fixture.repos.records.getAll(),isEmpty);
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
    await _waitForWidget(tester, find.byKey(const Key('pp-active-cached-pane')), server: server);
    expect(find.byType(CloudPatientProfile),findsOneWidget);
    expect(find.byKey(const Key('pp-cold-review-committed')),findsOneWidget);
    expect(find.byKey(const Key('pp-active-cached-pane')),findsOneWidget);
    expect(find.byKey(const Key('pp-active-finance-incomplete')),findsOneWidget);
    expect(find.byKey(const Key('pp-cold-review-add')),findsOneWidget);
    final record=fixture.repos.records.getAll().single;
    expect(find.byKey(ValueKey('pp-active-pending-${record['id']}')),findsOneWidget);
    expect(server.visits,1);
    expect(server.sectionCalls,isEmpty);
    expect(server.summaries,1);
    expect(record['patient_id'],'p');
    expect(record['amount'],0);
    expect(record['payment'],'');
    expect(record['_dirty'],1);
    expect(record['notes'],'synthetic review');
    expect(fixture.repos.debts.getAll(),isEmpty);
    expect(fixture.repos.prosthetics.getAll(),isEmpty);
    final marker = ActivePatientCache(fixture.db).activity(
      clinicId: Phase3PatientFixture.clinic, patientId: 'p');
    expect(marker, isNotNull);
    // Reopen the same exact active record section and save another review.
    // The form itself must not preflight or load any historical section.
    await _tapVisible(tester, find.byKey(const Key('pp-cold-review-add')));
    await _waitForWidget(tester,
        find.byKey(const Key('pp-cold-review-notes')));
    await tester.pumpAndSettle(const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate, const Duration(seconds: 5));
    expect(server.registryReads, 1);
    expect(fixture.repos.records.getAll(), hasLength(1));
    await tester.enterText(find.byKey(const Key('pp-cold-review-notes')),
        'second synthetic review');
    await _tapVisible(tester,
        find.byKey(const Key('pp-cold-review-confirm')));
    await _waitFor(tester, () => fixture.repos.records.getAll().length == 2,
        'Second active review commit', server: server);
    expect(server.registryReads, 2);
    expect(server.visits, 1);
    expect(server.sectionCalls, isEmpty);
    expect(server.summaries, 1);
    final records = fixture.repos.records.getAll();
    expect(records.map((row) => row['id']).toSet(), hasLength(2));
    expect(records.map((row) => row['patient_id']), everyElement('p'));
    expect(records.map((row) => row['_dirty']), everyElement(1));
    expect(records.map((row) => row['amount']), everyElement(0));
    expect(fixture.repos.debts.getAll(), isEmpty);
    expect(fixture.repos.prosthetics.getAll(), isEmpty);
    expect(ActivePatientCache(fixture.db).activity(
      clinicId: Phase3PatientFixture.clinic, patientId: 'p')?['generation'],
      marker?['generation']);
    await _tapVisible(tester, find.text('الملخص'));
    await tester.pumpAndSettle(const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate, const Duration(seconds: 5));
    expect(find.byKey(const Key('pp-cold-review-committed')),findsOneWidget);
    server.assertScopes();
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(),isNull);
  });

  testWidgets('QA exact image confirmation activates only after durable image save', (tester) async {
    final fixture = Phase3PatientFixture();
    final store = XrayStore(repos:fixture.repos,baseDir:fixture.directory.path,
        uid:Phase3PatientFixture.owner,encryptionKey:'c'*64);
    addTearDown(() {
      store.close();
      fixture.db.close();
      fixture.directory.deleteSync(recursive:true);
    });
    fixture.repos.settings.set('app.config', {
      'clinics':[Phase3PatientFixture.clinic],'bookingSystem':'traditional',
    });
    final server = _AppointmentPreviewServer();
    addTearDown(server.finishPending);
    final sync = SyncContext(db:fixture.db,repos:fixture.repos,
        transport:server,isOnline:()=>true);
    final bytes = Uint8List.fromList(img.encodeJpg(img.Image(width:16,height:16)));
    var pickerCalls = 0;
    var workerChecks = 0;
    var unexpectedWorkerCalls = 0;
    final remote = R2Client(
      workerUrl:'https://worker.synthetic.invalid',accessToken:() async=>'synthetic',
      httpClient:MockClient((request) async {
        if (request.method == 'GET' &&
            request.url.path == '/qa-exact-append/v1' &&
            request.headers['x-tenant-id'] == Phase3PatientFixture.owner) {
          workerChecks++;
          return http.Response(jsonEncode({'protocol':1,'conditional_create':true}),200);
        }
        unexpectedWorkerCalls++;
        return http.Response('',403);
      }),
    );
    await tester.pumpWidget(ProviderScope(
      overrides:[
        dbDirProvider.overrideWithValue(fixture.directory.path),
        localDbProvider.overrideWithValue(fixture.db),
        reposProvider.overrideWithValue(fixture.repos),
        bookingAlertsRepositoryProvider.overrideWithValue(null),
        authProvider.overrideWith(_Auth.new),
        membershipProvider.overrideWith(_Membership.new),
        cloudConfigProvider.overrideWithValue(const CloudConfig(
          supabaseUrl:'https://preview.invalid',anonKey:'test')),
        transportProvider.overrideWithValue(server),
        onlineProvider.overrideWith((ref)=>true),
        syncContextProvider.overrideWithValue(sync),
        patientExactReadOnlyPreviewProvider.overrideWithValue(true),
        exactXrayAppendPreviewProvider.overrideWithValue(true),
        exactXrayPickProvider.overrideWithValue(() async {
          pickerCalls++;
          return ('synthetic.jpg',bytes);
        }),
        xrayAllowedProvider.overrideWithValue(true),
        r2ClientProvider.overrideWithValue(remote),
        xrayStoreProvider.overrideWithValue(store),
        // This widget acceptance is local confirmation only. Separate
        // pipeline tests exercise actual conditional worker transport.
        xrayUploadQueueProvider.overrideWithValue(null),
        patientProfileHistoryFetcherProvider.overrideWithValue((_,_) async {
          throw StateError('Exact image save must not hydrate full history');
        }),
      ],
      child:const MaterialApp(home:PatientProfileScreen(
        patientName:'Synthetic Target',patientId:'p',
        clinic:Phase3PatientFixture.clinic,
      )),
    ));
    await _waitForWidget(tester,find.text('الأشعة'),server:server);
    await _tapVisible(tester,find.text('الأشعة'));
    final add = find.byKey(const Key('pp-cold-xray-add'));
    await _waitForWidget(tester,add);
    expect(workerChecks,0);
    expect(pickerCalls,0);
    expect(server.registryReads,0);
    expect(fixture.repos.xrays.getAll(),isEmpty);
    await _tapVisible(tester,add);
    await _waitForWidget(tester,find.byKey(const Key('pp-cold-xray-confirm')));
    await tester.pumpAndSettle(const Duration(milliseconds:100),
        EnginePhase.sendSemanticsUpdate,const Duration(seconds:5));
    expect(pickerCalls,1);
    expect(workerChecks,0);
    expect(server.registryReads,0);
    expect(fixture.repos.patients.getById('p'),isNull);
    expect(fixture.repos.xrays.getAll(),isEmpty);
    await _tapVisible(tester,find.byKey(const Key('pp-cold-xray-confirm')));
    await _waitFor(tester,()=>server.registryReads==1,
        'Exact image confirmed registry',server:server);
    expect(workerChecks,1);
    expect(fixture.repos.xrays.getAll(),isEmpty);
    expect(ActivePatientCache(fixture.db).isActive(
        clinicId:Phase3PatientFixture.clinic,patientId:'p'),isFalse);
    server.waiting.complete(PatientAppointmentRegistryProof.decode({
      'version':1,'actor':Phase3PatientFixture.owner,
      'tenant':Phase3PatientFixture.owner,'scope':'exact_owner_registry',
      'registry':{
        'entity':'patients','id':'p','clinic_id':Phase3PatientFixture.clinic,
        '_hlc':'1760000000000:0:synthetic','_origin':'synthetic',
        '_deleted':false,'server_seq':4,'txid':3,
        'payload':{'id':'p','name':'Synthetic Target','clinic_id':Phase3PatientFixture.clinic},
      },
    },actorId:Phase3PatientFixture.owner,patientId:'p',clinicId:Phase3PatientFixture.clinic));
    await _waitForWidget(tester,find.byKey(const Key('pp-active-cached-pane')),server:server);
    final image = fixture.repos.xrays.getAll().single;
    expect(image['patient_id'],'p');
    expect(image['clinic_id'],Phase3PatientFixture.clinic);
    expect(image['upload_status'],'pending');
    expect(image['_dirty'],1);
    expect(store.fileBytes(image['id'] as String),isNotEmpty);
    expect(store.localThumbnailBytes(image['id'] as String),isNotEmpty);
    expect(find.byKey(const Key('pp-cold-xray-committed')),findsOneWidget);
    expect(add,findsOneWidget);
    expect(server.summaries,1);
    expect(server.visits,0);
    expect(server.sectionCalls,[PatientViewSection.xrays]);
    expect(server.registryReads,1);
    expect(unexpectedWorkerCalls,0);
    server.assertScopes();
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(),isNull);
  });

  testWidgets('QA existing zero review notes-only confirmation activates durable overlay without dirtying financial row', (tester)async{
    final fixture=Phase3PatientFixture();
    addTearDown((){fixture.db.close();fixture.directory.deleteSync(recursive:true);});
    fixture.repos.settings.set('app.config',{'clinics':[Phase3PatientFixture.clinic]});
    final server=_ReviewNotePreviewServer();
    addTearDown(server.finishPending);
    server.pending.complete(PatientVisitViewPage(rows:const [
      PatientVisitViewRow(id:'r',txid:4,deleted:false,payload:_ReviewNotePreviewServer.reviewPayload),
    ],next:null,hasUnlinkedNameMatches:false));
    final sync=SyncContext(db:fixture.db,repos:fixture.repos,transport:server,isOnline:()=>true);
    await tester.pumpWidget(ProviderScope(overrides:[
      dbDirProvider.overrideWithValue(fixture.directory.path),localDbProvider.overrideWithValue(fixture.db),
      reposProvider.overrideWithValue(fixture.repos),bookingAlertsRepositoryProvider.overrideWithValue(null),
      authProvider.overrideWith(_Auth.new),membershipProvider.overrideWith(_Membership.new),
      cloudConfigProvider.overrideWithValue(const CloudConfig(supabaseUrl:'https://preview.invalid',anonKey:'test')),
      transportProvider.overrideWithValue(server),onlineProvider.overrideWith((ref)=>true),
      syncContextProvider.overrideWithValue(sync),patientExactReadOnlyPreviewProvider.overrideWithValue(true),
      exactReviewNotePreviewProvider.overrideWithValue(true),
      patientProfileHistoryFetcherProvider.overrideWithValue((_,_)async{throw StateError('Review note must not hydrate history');}),
    ],child:const MaterialApp(home:PatientProfileScreen(patientName:'Synthetic Target',
      patientId:'p',clinic:Phase3PatientFixture.clinic))));
    await _waitForWidget(tester,find.byKey(const Key('pp-cloud-open-visits')),server:server);
    await _tapVisible(tester,find.byKey(const Key('pp-cloud-open-visits')));
    final edit=find.byKey(const ValueKey('pp-review-note-edit-r'));
    await _waitForWidget(tester,edit,server:server);
    expect(find.byKey(const ValueKey('pp-review-canonical-r')),findsOneWidget);
    expect(find.text('Synthetic old review note'),findsOneWidget);
    await _tapVisible(tester,edit);
    await _waitForWidget(tester,find.byKey(const Key('pp-review-note-text')));
    await tester.pumpAndSettle(const Duration(milliseconds:100),
      EnginePhase.sendSemanticsUpdate,const Duration(seconds:5));
    expect(server.preflights,0);expect(fixture.repos.records.getAll(),isEmpty);
    // No-op confirmation is still not an edit or activation.
    await _tapVisible(tester,find.byKey(const Key('pp-review-note-confirm')));
    await tester.pumpAndSettle(const Duration(milliseconds:100),
      EnginePhase.sendSemanticsUpdate,const Duration(seconds:5));
    expect(server.preflights,0);
    await _tapVisible(tester,edit);
    await _waitForWidget(tester,find.byKey(const Key('pp-review-note-text')));
    await tester.pumpAndSettle(const Duration(milliseconds:100),
      EnginePhase.sendSemanticsUpdate,const Duration(seconds:5));
    await tester.enterText(find.byKey(const Key('pp-review-note-text')),'Synthetic new review note');
    expect(server.preflights,0);expect(fixture.repos.records.getAll(),isEmpty);
    await _tapVisible(tester,find.byKey(const Key('pp-review-note-confirm')));
    await _waitFor(tester,()=>server.preflights==1,'Review exact save preflight',server:server);
    expect(fixture.repos.patients.getById('p'),isNull);
    expect(ActivePatientCache(fixture.db).isActive(clinicId:Phase3PatientFixture.clinic,patientId:'p'),isFalse);
    server.proof.complete(ExactReviewNoteProof.decode({
      'protocol':1,'actor':Phase3PatientFixture.owner,'tenant':Phase3PatientFixture.owner,
      'registry':{'entity':'patients','id':'p','clinic_id':Phase3PatientFixture.clinic,
        '_deleted':false,'_hlc':'1760000000000:0:synthetic','_origin':'synthetic',
        'server_seq':1,'txid':1,'payload':{'id':'p','name':'Synthetic Target',
          'clinic_id':Phase3PatientFixture.clinic}},
      'record':{'user_id':Phase3PatientFixture.owner,'entity':'records','id':'r',
        'clinic_id':Phase3PatientFixture.clinic,'_deleted':false,
        '_hlc':'1760000000000:0:synthetic','_origin':'synthetic','server_seq':3,'txid':4,
        'payload':_ReviewNotePreviewServer.reviewPayload},
    },actor:Phase3PatientFixture.owner,patient:'p',clinic:Phase3PatientFixture.clinic,recordId:'r'));
    await _waitForWidget(tester,find.byKey(const Key('pp-active-cached-pane')),server:server);
    await _waitForWidget(tester,find.byKey(const ValueKey('pp-review-overlay-r')),server:server);
    // The dismissed dialog can still contain its EditableText during the
    // reverse animation, even though the active pane has already appeared.
    await tester.pumpAndSettle(const Duration(milliseconds:100),
      EnginePhase.sendSemanticsUpdate,const Duration(seconds:5));
    expect(find.byKey(const Key('pp-review-note-text')),findsNothing);
    expect(find.text('Synthetic new review note'),findsOneWidget);
    expect(find.byKey(const Key('pp-review-note-committed')),findsOneWidget);
    final record=fixture.repos.records.getById('r')!;
    expect(record['notes'],'Synthetic old review note');
    expect(record['_dirty'],0);expect(record['amount'],0);expect(record['payment'],'');
    expect(ReviewNoteOutbox(fixture.db).read(owner:Phase3PatientFixture.owner,
      patient:'p',clinic:Phase3PatientFixture.clinic,record:'r')!.intent.notes,'Synthetic new review note');
    expect(server.preflights,1);expect(server.patches,0);expect(server.visits,1);
    expect(server.summaries,1);expect(server.sectionCalls,isEmpty);
    expect(fixture.repos.debts.getAll(),isEmpty);
    // The same view shows canonical text after exact server acknowledgement,
    // not only in the editor or in an unresolved overlay.
    server.acknowledgePatch=true;
    expect(await dispatchOneReviewNote(sync), ReviewNoteDispatchState.applied);
    final container=ProviderScope.containerOf(tester.element(
      find.byKey(const Key('pp-active-cached-pane'))),listen:false);
    container.read(financeRevProvider.notifier).state++;
    await tester.pumpAndSettle(const Duration(milliseconds:100),
      EnginePhase.sendSemanticsUpdate,const Duration(seconds:5));
    expect(find.byKey(const ValueKey('pp-review-overlay-r')),findsNothing);
    expect(find.byKey(const ValueKey('pp-review-canonical-r')),findsOneWidget);
    expect(find.text('Synthetic new review note'),findsOneWidget);
    expect(fixture.repos.records.getById('r')!['notes'],'Synthetic new review note');
    expect(fixture.repos.records.getById('r')!['amount'],0);
    expect(server.patches,1);expect(server.visits,1);
    server.assertScopes();
    await tester.pumpWidget(const SizedBox.shrink());expect(tester.takeException(),isNull);
  });

  testWidgets('exact clinical journal is lazy and confirmed note save activates the file', (tester)async{
    final fixture=Phase3PatientFixture();
    addTearDown((){
      fixture.db.close();fixture.directory.deleteSync(recursive:true);
    });
    fixture.repos.settings.set('app.config',{'clinics':[Phase3PatientFixture.clinic]});
    final server=_ClinicalPreviewServer();addTearDown(server.finishPending);
    final sync=SyncContext(db:fixture.db,repos:fixture.repos,transport:server,isOnline:()=>true);
    await tester.pumpWidget(ProviderScope(overrides:[
      dbDirProvider.overrideWithValue(fixture.directory.path),
      localDbProvider.overrideWithValue(fixture.db),
      reposProvider.overrideWithValue(fixture.repos),
      bookingAlertsRepositoryProvider.overrideWithValue(null),
      authProvider.overrideWith(_Auth.new),
      membershipProvider.overrideWith(_Membership.new),
      cloudConfigProvider.overrideWithValue(const CloudConfig(
        supabaseUrl:'https://preview.invalid',anonKey:'test')),
      transportProvider.overrideWithValue(server),
      onlineProvider.overrideWith((ref)=>true),
      syncContextProvider.overrideWithValue(sync),
      patientExactReadOnlyPreviewProvider.overrideWithValue(true),
      exactClinicalNotePreviewProvider.overrideWithValue(true),
      patientProfileHistoryFetcherProvider.overrideWithValue((_,_)async{
        throw StateError('Exact note must not read legacy or full history');
      }),
    ],child:const MaterialApp(home:PatientProfileScreen(
      patientName:'Synthetic Target',patientId:'p',clinic:Phase3PatientFixture.clinic,
    ))));
    final chip=find.byKey(const Key('pp-cloud-open-clinical-notes'));
    await _waitForWidget(tester,chip,server:server);
    expect(server.notePages,0);expect(server.registryReads,0);
    await _tapVisible(tester,chip);
    await _waitForWidget(tester,find.text('Synthetic remote observation'),server:server);
    expect(server.notePages,1);expect(server.capabilityChecks,0);
    expect(fixture.repos.patients.getById('p'),isNull);
    expect(ExactClinicalNoteOutbox(fixture.db).count(clinicalNotePendingPrefix,Phase3PatientFixture.owner),0);
    await _tapVisible(tester,find.byKey(const Key('pp-exact-clinical-note-add')));
    await _waitForWidget(tester,find.byKey(const Key('pp-exact-clinical-note-body')));
    await tester.pumpAndSettle(const Duration(milliseconds:100),
        EnginePhase.sendSemanticsUpdate,const Duration(seconds:5));
    await tester.enterText(find.byKey(const Key('pp-exact-clinical-note-body')),
        'Synthetic newly written note');
    expect(server.capabilityChecks,0);expect(server.registryReads,0);
    expect(fixture.repos.patients.getById('p'),isNull);
    await _tapVisible(tester,find.byKey(const Key('pp-exact-clinical-note-confirm')));
    await _waitFor(tester,()=>server.registryReads==1,'Exact note registry preflight',server:server);
    expect(server.capabilityChecks,1);
    expect(ActivePatientCache(fixture.db).isActive(
        clinicId:Phase3PatientFixture.clinic,patientId:'p'),isFalse);
    server.waiting.complete(PatientAppointmentRegistryProof.decode({
      'version':1,'actor':Phase3PatientFixture.owner,'tenant':Phase3PatientFixture.owner,
      'scope':'exact_owner_registry','registry':{
        'entity':'patients','id':'p','clinic_id':Phase3PatientFixture.clinic,
        '_hlc':'1760000000000:0:synthetic','_origin':'synthetic','_deleted':false,
        'server_seq':4,'txid':3,'payload':{'id':'p','name':'Synthetic Target',
          'clinic_id':Phase3PatientFixture.clinic},
      },
    },actorId:Phase3PatientFixture.owner,patientId:'p',clinicId:Phase3PatientFixture.clinic));
    await _waitForWidget(tester,find.byKey(const Key('pp-active-cached-pane')),server:server);
    await _waitForWidget(tester,find.text('Synthetic newly written note'),server:server);
    expect(find.byKey(const Key('pp-exact-clinical-note-committed')),findsOneWidget);
    final pending=ExactClinicalNoteOutbox(fixture.db).readUnresolved(
      owner:Phase3PatientFixture.owner,clinic:Phase3PatientFixture.clinic,patient:'p');
    expect(pending.single.intent.draft.body,'Synthetic newly written note');
    expect(pending.single.blocked,isFalse);
    expect(server.registryReads,1);expect(server.capabilityChecks,1);expect(server.creates,0);
    expect(server.visits,0);expect(server.sectionCalls,isEmpty);expect(server.summaries,1);
    expect(fixture.repos.records.getAll(),isEmpty);expect(fixture.repos.debts.getAll(),isEmpty);
    server.assertScopes();
    await tester.pumpWidget(const SizedBox.shrink());expect(tester.takeException(),isNull);
  });

  testWidgets('offline exact active reopen shows cached basic and pending pages without raw remote calls',
      (tester) async {
    final fixture = Phase3PatientFixture();
    addTearDown(() {
      fixture.db.close();
      fixture.directory.deleteSync(recursive: true);
    });
    fixture.repos.settings.set('app.config', {
      'clinics': [Phase3PatientFixture.clinic],
      'bookingSystem': 'traditional',
    });
    fixture.repos.patients.upsert({
      'id': 'p', 'patient_id': 'p', 'name': 'Synthetic Target',
      'clinic_id': Phase3PatientFixture.clinic, 'file_code': 'F-local',
      'phone': '000', '_hlc': '1760000000000:0:synthetic', 'server_seq': 4,
    });
    fixture.repos.records.upsertLocal({
      'id': 'local-review', 'patient_id': 'p',
      'patient_name': 'Synthetic Target',
      'clinic': Phase3PatientFixture.clinic,
      'clinic_id': Phase3PatientFixture.clinic,
      'service': 'Local Review', 'date': '2026-12-01', 'amount': 0,
    });
    fixture.repos.appointments.upsertLocal({
      'id': 'local-appointment', 'patient_id': 'p',
      'patient_name': 'Synthetic Target',
      'clinic': Phase3PatientFixture.clinic,
      'clinic_id': Phase3PatientFixture.clinic,
      'service': 'Local Appointment', 'date': '2026-12-30', 'status': 'pending',
    });
    // upsertLocal schedules the ordinary zero-delay HLC persistence task.
    // Drain that fake-clock task before measuring/rendering this fixture.
    await tester.pump(const Duration(milliseconds: 1));
    // Same owner and preflight capability as the online write case, so
    // the offline gate (not a missing server feature) denies actual submit.
    final server = _AppointmentPreviewServer();
    addTearDown(server.finishPending);
    final overrides = [
      dbDirProvider.overrideWithValue(fixture.directory.path),
      localDbProvider.overrideWithValue(fixture.db),
      reposProvider.overrideWithValue(fixture.repos),
      bookingAlertsRepositoryProvider.overrideWithValue(null),
      authProvider.overrideWith(_Auth.new),
      membershipProvider.overrideWith(_Membership.new),
      cloudConfigProvider.overrideWithValue(const CloudConfig(
        supabaseUrl: 'https://preview.invalid', anonKey: 'test')),
      transportProvider.overrideWithValue(server),
      onlineProvider.overrideWith((ref) => false),
      patientExactReadOnlyPreviewProvider.overrideWithValue(true),
      patientProfileHistoryFetcherProvider.overrideWithValue((_,_) async {
        throw StateError('Active view must not hydrate the archive');
      }),
    ];
    Future<void> mount() => tester.pumpWidget(ProviderScope(
      overrides: overrides,
      child: const MaterialApp(home: PatientProfileScreen(
        patientName: 'Synthetic Target', patientId: 'p',
        clinic: Phase3PatientFixture.clinic,
      )),
    ));
    await mount();
    expect(find.byKey(const Key('pp-active-cached-pane')),findsOneWidget);
    expect(find.byKey(const Key('pp-active-offline')),findsOneWidget);
    expect(find.byKey(const Key('pp-cloud-summary-skeleton')),findsNothing);
    expect(find.text('رقم الملف: F-local'),findsOneWidget);
    expect(find.byKey(const Key('pp-active-finance-incomplete')),findsOneWidget);
    await _tapVisible(tester, find.byKey(const ValueKey('pp-active-open-records')));
    await tester.pump();
    expect(find.text('Local Review'),findsOneWidget);
    expect(find.byKey(const Key('pp-cold-review-add')),findsNothing);
    expect(find.byKey(const ValueKey('pp-active-pending-local-review')),findsOneWidget);
    await _tapVisible(tester, find.byKey(const ValueKey('pp-active-open-appointments')));
    await tester.pump();
    expect(find.text('Local Appointment'),findsOneWidget);
    expect(find.byKey(const ValueKey('pp-active-pending-local-appointment')),findsOneWidget);
    expect(find.byKey(const Key('pp-cold-appointment-add')),findsNothing);
    expect(server.registryReads,0);
    expect(server.summaries,0);
    expect(server.visits,0);
    expect(server.sectionCalls,isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    final reopenWatch = Stopwatch()..start();
    await mount();
    await _waitForWidget(tester, find.byKey(const Key('pp-active-cached-pane')), server: server);
    expect(find.byKey(const Key('pp-active-cached-pane')),findsOneWidget);
    reopenWatch.stop();
    onQaMetric?.call({
      'label': 'offline_active_basic_reopen',
      'elapsedMicroseconds': reopenWatch.elapsedMicroseconds,
      'summaryRequests': server.summaries,
      'visitRequests': server.visits,
      'sectionRequests': server.sectionCalls.length,
    });
    await _tapVisible(tester, find.byKey(const ValueKey('pp-active-open-records')));
    await tester.pump();
    expect(find.byKey(const ValueKey('pp-active-pending-local-review')),findsOneWidget);
    expect(server.registryReads,0);
    expect(server.summaries,0);
    expect(server.visits,0);
    expect(server.sectionCalls,isEmpty);
    server.assertScopes();
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(),isNull);
  });


  testWidgets('QA exact appointment notes edit ignores no-op, then activates only after confirmed save', (tester) async {
    final fixture=Phase3PatientFixture();
    addTearDown((){
      fixture.db.close();
      fixture.directory.deleteSync(recursive:true);
    });
    fixture.repos.settings.set('app.config',{
      'clinics':[Phase3PatientFixture.clinic],'bookingSystem':'traditional',
    });
    final server=_AppointmentNotePreviewServer();
    addTearDown(server.finishPending);
    final sync=SyncContext(db:fixture.db,repos:fixture.repos,transport:server,
      isOnline:()=>true);
    await tester.pumpWidget(ProviderScope(
      overrides:[
        dbDirProvider.overrideWithValue(fixture.directory.path),
        localDbProvider.overrideWithValue(fixture.db),
        reposProvider.overrideWithValue(fixture.repos),
        bookingAlertsRepositoryProvider.overrideWithValue(null),
        authProvider.overrideWith(_Auth.new),
        membershipProvider.overrideWith(_Membership.new),
        cloudConfigProvider.overrideWithValue(const CloudConfig(
          supabaseUrl:'https://preview.invalid',anonKey:'test')),
        transportProvider.overrideWithValue(server),
        onlineProvider.overrideWith((ref)=>true),
        syncContextProvider.overrideWithValue(sync),
        patientExactReadOnlyPreviewProvider.overrideWithValue(true),
        patientProfileHistoryFetcherProvider.overrideWithValue((_,_)async{
          throw StateError('Must not hydrate history for note edit');
        }),
      ],
      child:const MaterialApp(home:PatientProfileScreen(
        patientName:'Synthetic Target',patientId:'p',clinic:Phase3PatientFixture.clinic,
      )),
    ));
    await _waitForWidget(tester,find.text('المواعيد'),server:server);
    await _tapVisible(tester,find.text('المواعيد'));
    final action=find.byKey(const ValueKey('pp-cold-edit-note-a'));
    await _waitForWidget(tester,action,server:server);
    expect(find.byKey(const ValueKey('pp-cold-edit-note-timed')),findsNothing);
    await _tapVisible(tester,action);
    final confirm=find.byKey(const Key('pp-cold-edit-note-confirm'));
    await _waitForWidget(tester,confirm);
    expect(server.capabilityReads,0);expect(server.registryReads,0);expect(server.exactReads,0);
    await _tapVisible(tester,confirm);
    await _waitFor(tester,()=>confirm.evaluate().isEmpty,'Close unchanged notes');
    expect(server.capabilityReads,0);
    expect(fixture.repos.appointments.getAll(),isEmpty);
    expect(ActivePatientCache(fixture.db).isActive(
      clinicId:Phase3PatientFixture.clinic,patientId:'p'),isFalse);
    await _tapVisible(tester,action);
    await _waitForWidget(tester,confirm);
    await tester.enterText(find.byKey(const Key('pp-cold-edit-note-text')),'synthetic new note');
    expect(server.registryReads,0);
    await _tapVisible(tester,confirm);
    await _waitFor(tester,()=>server.registryReads==1,'Registry verification',server:server);
    expect(server.capabilityReads,1);
    expect(server.exactReads,0);
    expect(fixture.repos.patients.getById('p'),isNull);
    server.waiting.complete(PatientAppointmentRegistryProof.decode({
      'version':1,'actor':Phase3PatientFixture.owner,'tenant':Phase3PatientFixture.owner,
      'scope':'exact_owner_registry','registry':{
        'entity':'patients','id':'p','clinic_id':Phase3PatientFixture.clinic,
        '_hlc':'1760000000000:0:synthetic','_origin':'synthetic',
        '_deleted':false,'server_seq':4,'txid':3,
        'payload':{'id':'p','name':'Synthetic Target','clinic_id':Phase3PatientFixture.clinic},
      },
    },actorId:Phase3PatientFixture.owner,patientId:'p',clinicId:Phase3PatientFixture.clinic));
    await _waitForWidget(tester,find.byKey(const Key('pp-active-cached-pane')),server:server);
    expect(server.exactReads,1);
    expect(find.byKey(const Key('pp-cold-appointment-note-local-status')),findsOneWidget);
    expect(find.byKey(const ValueKey('pp-active-pending-a')),findsOneWidget);
    final row=fixture.repos.appointments.getAll().single;
    expect(row['id'],'a');expect(row['notes'],'synthetic new note');
    expect(row['time'],'');expect(row['_dirty'],1);
    expect(ActivePatientCache(fixture.db).isActive(
      clinicId:Phase3PatientFixture.clinic,patientId:'p'),isTrue);
    expect(fixture.db.queryFirst('SELECT key FROM sync_meta WHERE key=?',
      [appointmentCasKey(Phase3PatientFixture.owner,'a')]),isNotNull);
    expect(server.casCalls,0);
    expect(server.visits,0);
    expect(server.invalidScopes,0);
    final markerKey=appointmentCasKey(Phase3PatientFixture.owner,'a');
    final marker=fixture.db.queryFirst('SELECT value FROM sync_meta WHERE key=?',[markerKey])!;
    markAppointmentNoteConflict(fixture.db,AppointmentNoteCasIntent.decode(jsonDecode(marker['value'] as String)));
    server.noteVersion=6;server.noteTxid=6;server.noteHlc='1760000000100:0:synthetic';
    server.noteText='synthetic server note';
    final container=ProviderScope.containerOf(tester.element(find.byKey(const Key('pp-active-cached-pane'))),listen:false);
    container.read(apptRevProvider.notifier).state++;
    await tester.pump();
    final compare=find.byKey(const ValueKey('pp-note-conflict-open-a'));
    await _waitForWidget(tester,compare,server:server);
    await _tapVisible(tester,compare);
    final keep=find.byKey(const Key('pp-note-conflict-keep'));
    await _waitForWidget(tester,keep,server:server);
    expect(find.byKey(const Key('pp-note-conflict-local')),findsOneWidget);
    expect(find.text('synthetic new note'),findsOneWidget);
    expect(find.text('synthetic server note'),findsOneWidget);
    final before=fixture.db.queryFirst('SELECT value FROM sync_meta WHERE key=?',[markerKey])!['value'];
    await _tapVisible(tester,keep);
    await _waitFor(tester,()=>keep.evaluate().isEmpty,'Close comparison without save');
    expect(fixture.db.queryFirst('SELECT value FROM sync_meta WHERE key=?',[markerKey])!['value'],before);
    expect(server.casCalls,0);
    await _tapVisible(tester,compare);
    final rebase=find.byKey(const Key('pp-note-conflict-confirm'));
    await _waitForWidget(tester,rebase,server:server);
    await _tapVisible(tester,rebase);
    await _waitFor(tester,()=>confirmedAppointmentNoteConflict(fixture.db,Phase3PatientFixture.owner,'a')==null,
        'Local confirmed rebase',server:server);
    final replacement=AppointmentNoteCasIntent.decode(jsonDecode(fixture.db.queryFirst(
      'SELECT value FROM sync_meta WHERE key=?',[markerKey])!['value'] as String));
    expect(replacement.expectedSeq,6);expect(replacement.notes,'synthetic new note');
    expect(server.casCalls,0);
    // The local transaction schedules HLC persistence on the next macrotask.
    // Let that actual deferred write and the resulting UI revision settle;
    // observing the SQL marker alone can precede the FakeAsync timer.
    await tester.pump(const Duration(milliseconds:100));
    expect(find.byKey(const ValueKey('pp-active-pending-a')),findsOneWidget);
    expect(find.byKey(const Key('pp-note-conflict-status')),findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds:1));
    expect(tester.takeException(),isNull);
  });

}
