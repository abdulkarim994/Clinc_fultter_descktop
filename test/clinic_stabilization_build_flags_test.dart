import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/clinic_stabilization_flags.dart';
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
    const flags=ClinicStabilizationBuildFlags(preview:true,unnegotiatedSparseFixture:true);
    expect(flags.exactProfileRequested,isTrue);
    expect(flags.clinicalNotesRequested,isTrue);
    expect(flags.exactXrayRequested,isTrue);
    expect(flags.independentAppointmentsAllowed(negotiatedSparse:false,encrypted:true),isFalse);
    expect(flags.independentAppointmentsAllowed(negotiatedSparse:true,encrypted:false),isFalse);
    expect(flags.independentAppointmentsAllowed(negotiatedSparse:true,encrypted:true),isTrue);
    expect(flags.sparseFixtureAllowed(syntheticScopedTransport:false),isFalse);
    expect(flags.sparseFixtureAllowed(syntheticScopedTransport:true),isFalse);
  });

  late LocalDb db;
  ProviderContainer create(ClinicStabilizationBuildFlags flags,SyncTransport transport) {
    db=LocalDb.open(':memory:',encryptionKey:'c'*64)..setOwnerUid(owner);
    final container=ProviderContainer(overrides:[
      localDbProvider.overrideWithValue(db),
      reposProvider.overrideWithValue(Repositories(db)),
      cloudConfigProvider.overrideWithValue(const CloudConfig(supabaseUrl:'https://synthetic.invalid',anonKey:'test')),
      transportProvider.overrideWithValue(transport),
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
    final c=create(const ClinicStabilizationBuildFlags(preview:true,unnegotiatedSparseFixture:true),server);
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
    final c=create(const ClinicStabilizationBuildFlags(preview:true),_CapabilityServer());
    expect(c.read(syncContextProvider).independentAppointmentCache,isFalse);
    setMode(c,SelectiveSyncMode.sparse);
    expect(c.read(syncContextProvider).independentAppointmentCache,db.keyed);
    expect(c.read(patientExactReadOnlyPreviewProvider),isTrue);
    setMode(c,SelectiveSyncMode.blocked);
    expect(c.read(syncContextProvider).replicationAdmitted,isFalse);
    expect(c.read(syncContextProvider).independentAppointmentCache,isFalse);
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
