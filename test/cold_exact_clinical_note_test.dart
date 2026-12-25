import 'dart:async';
import 'dart:io';
import 'package:dental_clinic_flutter/data/cloud/exact_clinical_notes.dart';
import 'package:dental_clinic_flutter/data/cloud/membership_transport.dart';
import 'package:dental_clinic_flutter/data/cloud/patient_appointment_preflight.dart';
import 'package:dental_clinic_flutter/data/db/active_patient_cache.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/exact_clinical_note_queue.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/push.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:dental_clinic_flutter/features/auth/account_cleaner.dart';
import 'package:dental_clinic_flutter/features/patients/cold_exact_clinical_note_submit.dart';
import 'package:flutter_test/flutter_test.dart';

const owner='synthetic-owner', clinic='Synthetic Clinic', patient='exact-patient';
const draft=ExactClinicalNoteDraft(actorId:owner,patientId:patient,clinicId:clinic,
    id:'synthetic-note-0001',body:'Synthetic clinical observation');
PatientAppointmentRegistryProof proof()=>PatientAppointmentRegistryProof.decode({
  'version':1,'actor':owner,'tenant':owner,'scope':'exact_owner_registry',
  'registry':{'id':patient,'entity':'patients','clinic_id':clinic,
    '_hlc':'1760000000000:0:synthetic','_origin':'synthetic','_deleted':false,
    'server_seq':4,'txid':4,'payload':{'id':patient,'name':'Same synthetic name',
      'clinic_id':clinic,'patient_id':'unresolved-legacy-alias'}},
},actorId:owner,patientId:patient,clinicId:clinic);
class _Server extends FakeSyncServer implements ExactClinicalNoteTransport,PatientAppointmentPreflightTransport{
  int capabilities=0,registryReads=0,creates=0,generic=0,pages=0;
  bool loseAck=false,conflict=false;
  Completer<PatientAppointmentRegistryProof>? waitRegistry;
  Completer<ExactClinicalNoteAck>? waitApply;
  final registryCalled=Completer<void>(),applyCalled=Completer<void>();
  final notes=<String,ExactClinicalNoteIntent>{};
  @override
  Future<bool> verifyExactClinicalNoteCapability(String actorId,PatientSearchCancellation cancellation)async{
    capabilities++;expect(actorId,owner);return true;
  }
  @override
  Future<PatientAppointmentRegistryProof> fetchPatientAppointmentRegistry({
    required String actorId,required String patientId,required String clinicId,
    required PatientSearchCancellation cancellation,
  })async{
    registryReads++;expect((actorId,patientId,clinicId),(owner,patient,clinic));
    if(!registryCalled.isCompleted)registryCalled.complete();
    return waitRegistry==null?proof():await waitRegistry!.future;
  }
  @override
  Future<ExactClinicalNoteAck> applyExactClinicalNote(ExactClinicalNoteIntent intent)async{
    creates++;expect(intent.draft.actorId,owner);
    if(!applyCalled.isCompleted)applyCalled.complete();
    if(waitApply!=null)return waitApply!.future;
    if(conflict)return const ExactClinicalNoteAck(conflict:true);
    notes.putIfAbsent(intent.draft.id,()=>intent);
    if(loseAck){loseAck=false;throw TimeoutException('synthetic response lost');}
    return const ExactClinicalNoteAck(conflict:false,createdAt:'2026-12-25T00:00:00Z');
  }
  @override
  Future<ExactClinicalNotePage> fetchExactClinicalNotes({
    required String actorId,required String patientId,required String clinicId,
    ExactClinicalNoteCursor? after,required PatientSearchCancellation cancellation,
  })async{pages++;throw StateError('Saving must not read clinical history');}
  @override
  Future<List<ApplyAck>> applyChanges(List<WireOp> ops)async{
    generic++;throw StateError('Exact notes cannot enter generic SQL push');
  }
}
void main(){
  late Directory directory;
  late LocalDb db;
  late Repositories repos;
  late SyncContext context;
  late _Server server;
  void open(){
    db=LocalDb.open('${directory.path}/synthetic.db',encryptionKey:'c'*64);
    db.setOwnerUid(owner);repos=Repositories(db);
    context=SyncContext(db:db,repos:repos,transport:server,isOnline:()=>true);
  }
  setUp((){directory=Directory.systemTemp.createTempSync('exact_note_');server=_Server();open();});
  tearDown((){db.close();directory.deleteSync(recursive:true);});
  Future<ExactClinicalNoteCommit> save({ExactClinicalNoteDraft input=draft})=>
    submitColdExactClinicalNote(context:context,draft:input,
      mayCommitNow:()=>true,cancellation:PatientSearchCancellation());
  List<ExactClinicalNoteLocalState> pending()=>ExactClinicalNoteOutbox(db)
      .readUnresolved(owner:owner,clinic:clinic,patient:patient);
  bool active()=>ActivePatientCache(db).isActive(clinicId:clinic,patientId:patient);
  test('exact note committed locally, restart/lost ack idempotence and digest-only receipt',()async{
    expect(pending(),isEmpty);expect(active(),isFalse);
    expect(server.capabilities,0);expect(server.registryReads,0);
    final saved=await save();
    expect(saved.serverConfirmed,isFalse);expect(saved.alreadySaved,isFalse);
    expect(server.capabilities,1);expect(server.registryReads,1);
    expect(server.pages,0);expect(active(),isTrue);
    expect(pending().single.intent.draft.body,draft.body);
    expect(pending().single.blocked,isFalse);
    expect(repos.patients.getById(patient)!['patient_id'],'unresolved-legacy-alias');
    expect(repos.records.getAll(),isEmpty);expect(repos.debts.getAll(),isEmpty);
    expect(getPendingCount(context),1);expect(countAccountPending(db).isClean,isFalse);
    expect((await save()).alreadySaved,isTrue);
    const altered=ExactClinicalNoteDraft(actorId:owner,patientId:patient,clinicId:clinic,
        id:'synthetic-note-0001',body:'Different text');
    await expectLater(save(input:altered),throwsStateError);
    server.loseAck=true;
    expect((await pushOnce(context)).failed,1);expect(server.notes.length,1);
    expect(pending(),hasLength(1));
    db.close();open();expect(pending(),hasLength(1));expect(active(),isTrue);
    expect((await pushOnce(context)).pushed,1);expect(server.notes.length,1);expect(server.creates,2);
    expect(server.generic,0);expect(pending(),isEmpty);expect(getPendingCount(context),0);
    expect(ExactClinicalNoteOutbox(db).hasPrior(draft),isTrue);
    final receipt=db.queryFirst('SELECT value FROM sync_meta WHERE key=?',
        [clinicalNoteKey(clinicalNoteReceiptPrefix,draft)]);
    expect(receipt!['value'].toString(),isNot(contains(draft.body)));
    await expectLater(save(input:altered),throwsStateError);
  });
  test('conflict remains blocked through generic retry and permission reset',()async{
    await save();server.conflict=true;
    expect((await pushOnce(context)).failed,1);expect(pending().single.blocked,isTrue);
    expect(getQuarantinedCount(context),1);retryQuarantined(context);
    expect(getQuarantinedCount(context),1);
    purgeClinicPermissionData(db,dataDir:directory.path,
      membership:const Membership(tenantId:owner,role:'clinic',clinics:[clinic],
       active:true,leaseDays:7,lastRenewedAt:null,epoch:2,isOwner:false));
    expect(pending().single.intent.draft.body,draft.body);
    expect(countAccountPending(db).isClean,isFalse);expect(server.generic,0);
  });
  test('stale account before preflight/ack never commits or clears a note cross-owner',()async{
    server.waitRegistry=Completer<PatientAppointmentRegistryProof>();
    final saving=save(),rejection=expectLater(saving,throwsA(anything));
    await server.registryCalled.future;context.invalidate();server.waitRegistry!.complete(proof());
    await rejection;expect(pending(),isEmpty);expect(active(),isFalse);
    expect(repos.patients.getById(patient),isNull);
    context=SyncContext(db:db,repos:repos,transport:server,isOnline:()=>true);
    server.waitRegistry=null;await save();
    server.waitApply=Completer<ExactClinicalNoteAck>();
    final pushing=pushOnce(context);
    await server.applyCalled.future;context.invalidate();
    server.waitApply!.complete(const ExactClinicalNoteAck(conflict:false,createdAt:'2026-12-25T00:00:00Z'));
    await pushing;expect(pending(),hasLength(1));
    db.setOwnerUid('another-owner');
    final other=SyncContext(db:db,repos:repos,transport:server,isOnline:()=>true);
    expect(await dispatchOneExactClinicalNote(other),isNull);expect(server.creates,1);
    expect(pending(),isEmpty);db.setOwnerUid(owner);
    expect(pending(),hasLength(1));expect(server.generic,0);
  });
  test('audit failure rolls back all local note/registry/activation writes',()async{
    db.execute('CREATE TRIGGER fail_note_audit BEFORE INSERT ON audit_events BEGIN SELECT RAISE(IGNORE); END');
    await expectLater(save(),throwsStateError);
    expect(pending(),isEmpty);expect(active(),isFalse);expect(repos.patients.getById(patient),isNull);
    expect(server.creates,0);expect(server.generic,0);
  });
}
