import 'dart:convert' show utf8;

import 'package:crypto/crypto.dart' show sha256;
import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/clinic_stabilization_flags.dart';
import 'package:dental_clinic_flutter/core/auth/auth_contracts.dart';
import 'package:dental_clinic_flutter/data/cloud/cloud_config.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/selective_sync_admission.dart';
import 'package:dental_clinic_flutter/data/sync/sparse_sync.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:dental_clinic_flutter/features/patients/cloud_patient_profile.dart';
import 'package:dental_clinic_flutter/features/patients/exact_clinical_notes_pane.dart';
import 'package:dental_clinic_flutter/features/xrays/cold_exact_xray_action.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const owner='synthetic-owner';
const otherOwner='synthetic-other-owner';

class _PreviewAuth extends AuthController {
  _PreviewAuth(this.uid);
  final String? uid;
  @override
  AuthState build()=>uid==null?const SignedOut():SignedIn(AuthUser(uid:uid!,email:'synthetic@example.invalid'));
  void switchTo(String? next)=>state=next==null?const SignedOut():SignedIn(
      AuthUser(uid:next,email:'synthetic@example.invalid'));
}

class _CapabilityServer extends FakeSyncServer implements SelectiveSyncCapabilityTransport {
  int requests=0;
  @override
  Future<SelectiveServerCapability> selectiveSyncCapability(String ownerUid) async {
    requests++;
    // Representative unsupported account (e.g. multiple clinics).
    return SelectiveServerCapability(ownerUid:ownerUid,supported:false);
  }
}

class _ScopedFixture extends FakeSyncServer implements SparseSyncTransport {
  @override
  Future<PullPage> pullSparseScope({required int lower,required int? pageTxid,
      required int pageSeq,required int? upto,required int limit,
      String? patientId,String? clinicId}) async => const PullPage(rows:[],safe:100);
}

void main(){
  test('default flags request no preview, independent cache, or sparse fixture',(){
    const flags=ClinicStabilizationBuildFlags();
    expect(flags.exactProfileRequested,isFalse);
    expect(flags.clinicalNotesRequested,isFalse);
    expect(flags.exactXrayRequested,isFalse);
    expect(flags.independentAppointmentsAllowed(negotiatedSparse:true,encrypted:true),isFalse);
    expect(flags.sparseFixtureAllowed(syntheticScopedTransport:true),isFalse);
  });

  test('umbrella requests every guarded surface, never an unnegotiated sparse fixture',(){
    const raw=ClinicStabilizationBuildFlags(preview:true,previewOwnerUid:owner,
        unnegotiatedSparseFixture:true);
    expect(raw.exactProfileRequested,isFalse,reason:'raw umbrella is inert');
    final flags=raw.forSignedInOwner(owner);
    expect(flags.exactProfileRequested,isTrue);
    expect(flags.clinicalNotesRequested,isTrue);
    expect(flags.exactXrayRequested,isTrue);
    expect(flags.independentAppointmentsAllowed(negotiatedSparse:false,encrypted:true),isFalse);
    expect(flags.independentAppointmentsAllowed(negotiatedSparse:true,encrypted:false),isFalse);
    expect(flags.independentAppointmentsAllowed(negotiatedSparse:true,encrypted:true),isTrue);
    expect(flags.sparseFixtureAllowed(syntheticScopedTransport:false),isFalse);
    expect(flags.sparseFixtureAllowed(syntheticScopedTransport:true),isFalse);
  });

  test('unset or mismatched UID never activates combined preview even with old flags',(){
    const missing=ClinicStabilizationBuildFlags(preview:true,exactProfile:true,
        clinicalNotes:true,exactXray:true,independentAppointments:true,unnegotiatedSparseFixture:true);
    const targeted=ClinicStabilizationBuildFlags(preview:true,previewOwnerUid:owner,
        exactProfile:true,clinicalNotes:true,exactXray:true,independentAppointments:true);
    for(final flags in [missing.forSignedInOwner(owner),targeted.forSignedInOwner(otherOwner),
        targeted.forSignedInOwner(null)]) {
      expect(flags.exactProfileRequested,isFalse);expect(flags.clinicalNotesRequested,isFalse);
      expect(flags.exactXrayRequested,isFalse);
      expect(flags.independentAppointmentsAllowed(negotiatedSparse:true,encrypted:true),isFalse);
      expect(flags.sparseFixtureAllowed(syntheticScopedTransport:true),isFalse);
    }
    const developer=ClinicStabilizationBuildFlags(exactProfile:true,clinicalNotes:true,exactXray:true);
    expect(developer.forSignedInOwner(null).exactProfileRequested,isTrue);
  });

  test('SHA256 selector is exact lowercase, exclusive and never retains plaintext UID',(){
    final digest=sha256.convert(utf8.encode(owner)).toString();
    final raw=ClinicStabilizationBuildFlags(preview:true,previewOwnerUidSha256:digest);
    expect(raw.hasPreviewOwner,isTrue);expect(raw.exactProfileRequested,isFalse);
    final matched=raw.forSignedInOwner(owner);
    expect(matched.exactProfileRequested,isTrue);
    expect(matched.clinicalNotesRequested,isTrue);expect(matched.exactXrayRequested,isTrue);
    expect(matched.previewOwnerUid,isEmpty);
    expect(raw.forSignedInOwner(otherOwner).exactProfileRequested,isFalse);
    expect(raw.forSignedInOwner(' $owner').exactProfileRequested,isFalse);
    expect(raw.forSignedInOwner(null).exactProfileRequested,isFalse);
    for(final invalid in [
      ClinicStabilizationBuildFlags(preview:true,previewOwnerUidSha256:digest.toUpperCase()),
      ClinicStabilizationBuildFlags(preview:true,previewOwnerUidSha256:'$digest\n'),
      const ClinicStabilizationBuildFlags(preview:true,previewOwnerUidSha256:'invalid'),
      ClinicStabilizationBuildFlags(preview:true,previewOwnerUid:owner,previewOwnerUidSha256:digest),
      const ClinicStabilizationBuildFlags(preview:true,previewOwnerUid:owner,previewOwnerUidSha256:'invalid'),
    ]) {
      expect(invalid.hasPreviewOwner,isFalse);
      expect(invalid.forSignedInOwner(owner).exactProfileRequested,isFalse);
    }
  });

  late LocalDb db;
  ProviderContainer create(ClinicStabilizationBuildFlags flags,SyncTransport transport,
      {String? actor=owner,String localOwner=owner}) {
    db=LocalDb.open(':memory:',encryptionKey:'c'*64)..setOwnerUid(localOwner);
    final container=ProviderContainer(overrides:[
      localDbProvider.overrideWithValue(db),
      reposProvider.overrideWithValue(Repositories(db)),
      cloudConfigProvider.overrideWithValue(const CloudConfig(supabaseUrl:'https://synthetic.invalid',anonKey:'test')),
      transportProvider.overrideWithValue(transport),
      authProvider.overrideWith(()=>_PreviewAuth(actor)),
      clinicStabilizationBuildFlagsProvider.overrideWithValue(flags),
    ]);
    addTearDown((){container.dispose();db.close();});
    return container;
  }
  void setMode(ProviderContainer c,SelectiveSyncMode mode) {
    c.read(selectiveSessionAdmissionProvider.notifier).state=SelectiveSessionAdmission(
      ownerUid:owner,epoch:c.read(accountEpochProvider),mode:mode);
  }

  test('combined preview leaves unsupported cloud account legacy and exact routes requested',()async{
    final server=_CapabilityServer();
    final c=create(const ClinicStabilizationBuildFlags(preview:true,previewOwnerUid:owner,unnegotiatedSparseFixture:true),server);
    expect(c.read(selectiveSyncModeProvider),SelectiveSyncMode.undecided);
    expect(c.read(syncContextProvider).replicationAdmitted,isFalse);
    expect(c.read(selectiveProfileReadyProvider),isTrue);
    final mode=await negotiateSelectiveSync(db:db,ownerUid:owner,transport:server,
        isCurrent:()=>true,pendingClean:()=>true,clientReady:c.read(selectiveProfileReadyProvider));
    expect(mode,SelectiveSyncMode.legacy);
    expect(server.requests,1);
    setMode(c,mode);
    expect(c.read(syncContextProvider).replicationAdmitted,isTrue);
    expect(c.read(syncContextProvider).sparseReplication,isFalse);
    expect(c.read(syncContextProvider).independentAppointmentCache,isFalse);
    expect(c.read(patientExactReadOnlyPreviewProvider),isTrue);
    expect(c.read(exactClinicalNotePreviewProvider),isTrue);
    expect(c.read(exactXrayAppendPreviewProvider),isTrue);
  });

  test('independent cache requires current negotiated admission; sparse always restricts profile',(){
    final c=create(const ClinicStabilizationBuildFlags(preview:true,previewOwnerUid:owner),_CapabilityServer());
    expect(c.read(syncContextProvider).independentAppointmentCache,isFalse);
    setMode(c,SelectiveSyncMode.sparse);
    expect(c.read(syncContextProvider).independentAppointmentCache,db.keyed);
    expect(c.read(patientExactReadOnlyPreviewProvider),isTrue);
    setMode(c,SelectiveSyncMode.blocked);
    expect(c.read(syncContextProvider).replicationAdmitted,isFalse);
    expect(c.read(syncContextProvider).independentAppointmentCache,isFalse);
  });

  test('same APK mismatched signed-in account stays normal; switching exact owner toggles preview',()async{
    final server=_CapabilityServer();
    final c=create(const ClinicStabilizationBuildFlags(preview:true,previewOwnerUid:owner,
        exactProfile:true,clinicalNotes:true,exactXray:true),server,actor:otherOwner,localOwner:otherOwner);
    expect(c.read(selectiveProfileReadyProvider),isFalse);
    expect(c.read(patientExactReadOnlyPreviewProvider),isFalse);
    expect(c.read(exactClinicalNotePreviewProvider),isFalse);
    expect(c.read(exactXrayAppendPreviewProvider),isFalse);
    final mode=await negotiateSelectiveSync(db:db,ownerUid:otherOwner,transport:server,
        isCurrent:()=>true,pendingClean:()=>true,clientReady:c.read(selectiveProfileReadyProvider));
    expect(mode,SelectiveSyncMode.legacy);
    c.read(selectiveSessionAdmissionProvider.notifier).state=SelectiveSessionAdmission(
      ownerUid:otherOwner,epoch:c.read(accountEpochProvider),mode:mode);
    expect(c.read(selectiveSyncModeProvider),SelectiveSyncMode.legacy);
    expect(c.read(syncContextProvider).independentAppointmentCache,isFalse);
    expect(c.read(exactClinicalNotePreviewProvider),isFalse);
    expect(c.read(exactXrayAppendPreviewProvider),isFalse);
    final auth=c.read(authProvider.notifier) as _PreviewAuth;
    auth.switchTo(owner); // local owner still differs: fail closed.
    expect(c.read(patientExactReadOnlyPreviewProvider),isFalse);
    db.setOwnerUid(owner);
    c.read(accountEpochProvider.notifier).state++;
    expect(c.read(patientExactReadOnlyPreviewProvider),isTrue);
    expect(c.read(exactClinicalNotePreviewProvider),isTrue);
    expect(c.read(exactXrayAppendPreviewProvider),isTrue);
    auth.switchTo(null);
    expect(c.read(patientExactReadOnlyPreviewProvider),isFalse);
    expect(c.read(exactClinicalNotePreviewProvider),isFalse);
    expect(c.read(exactXrayAppendPreviewProvider),isFalse);
  });

  test('digest build selector still requires both signed-in UID and local owner match',(){
    final digest=sha256.convert(utf8.encode(owner)).toString();
    final c=create(ClinicStabilizationBuildFlags(preview:true,previewOwnerUidSha256:digest),
        _CapabilityServer(),actor:owner,localOwner:otherOwner);
    expect(c.read(selectiveProfileReadyProvider),isFalse);
    expect(c.read(patientExactReadOnlyPreviewProvider),isFalse);
    db.setOwnerUid(owner);c.read(accountEpochProvider.notifier).state++;
    expect(c.read(selectiveProfileReadyProvider),isTrue);
    expect(c.read(patientExactReadOnlyPreviewProvider),isTrue);
    expect(c.read(exactClinicalNotePreviewProvider),isTrue);
    expect(c.read(exactXrayAppendPreviewProvider),isTrue);
    final auth=c.read(authProvider.notifier) as _PreviewAuth;
    auth.switchTo(otherOwner);
    expect(c.read(selectiveProfileReadyProvider),isFalse);
    expect(c.read(patientExactReadOnlyPreviewProvider),isFalse);
  });

  test('diagnostic requires matching umbrella UID and blocks actual sync admission',(){
    final c=create(const ClinicStabilizationBuildFlags(preview:true,previewOwnerUid:owner,
        multiClinicStartupDiagnostic:true),_CapabilityServer());
    expect(c.read(multiClinicStartupDiagnosticProvider),isTrue);
    expect(c.read(selectiveProfileReadyProvider),isFalse);
    expect(c.read(selectiveSyncModeProvider),SelectiveSyncMode.blocked);
    expect(c.read(syncContextProvider).replicationAdmitted,isFalse);
    expect(c.read(syncContextProvider).independentAppointmentCache,isFalse);
    final auth=c.read(authProvider.notifier) as _PreviewAuth;
    auth.switchTo(otherOwner);
    expect(c.read(multiClinicStartupDiagnosticProvider),isFalse);
    expect(c.read(patientExactReadOnlyPreviewProvider),isFalse);
    expect(c.read(selectiveSyncModeProvider),SelectiveSyncMode.undecided);
  });

  test('missing build UID does not enable any umbrella runtime preview',(){
    final c=create(const ClinicStabilizationBuildFlags(preview:true),_CapabilityServer());
    expect(c.read(selectiveProfileReadyProvider),isFalse);
    expect(c.read(patientExactReadOnlyPreviewProvider),isFalse);
    expect(c.read(exactClinicalNotePreviewProvider),isFalse);
    expect(c.read(exactXrayAppendPreviewProvider),isFalse);
  });

  test('old sparse flag cannot bypass any capability-capable transport',(){
    final c=create(const ClinicStabilizationBuildFlags(unnegotiatedSparseFixture:true),_CapabilityServer());
    expect(c.read(selectiveSyncModeProvider),SelectiveSyncMode.undecided);
    expect(c.read(syncContextProvider).replicationAdmitted,isFalse);
    // Even a manually simulated sparse state never exposes the legacy editor.
    setMode(c,SelectiveSyncMode.sparse);
    expect(c.read(patientExactReadOnlyPreviewProvider),isTrue);
    expect(c.read(syncContextProvider).independentAppointmentCache,isFalse);
  });

  test('old sparse fixture is isolated and not a negotiated encrypted cache admission',(){
    final c=create(const ClinicStabilizationBuildFlags(unnegotiatedSparseFixture:true,
        independentAppointments:true),_ScopedFixture());
    expect(c.read(selectiveSyncModeProvider),SelectiveSyncMode.sparse);
    expect(c.read(patientExactReadOnlyPreviewProvider),isTrue);
    expect(c.read(syncContextProvider).independentAppointmentCache,isFalse);
  });
}
