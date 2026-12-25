import 'dart:async';

import 'package:dental_clinic_flutter/core/locked_services.dart';
import 'package:dental_clinic_flutter/data/cloud/patient_appointment_preflight.dart';
import 'package:dental_clinic_flutter/data/db/active_patient_cache.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:dental_clinic_flutter/features/patients/archive_store.dart';
import 'package:dental_clinic_flutter/features/records/cold_review_submit.dart';
import 'package:dental_clinic_flutter/features/records/record_saver.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/phase3_patient_fixture.dart';

const actor = Phase3PatientFixture.owner;
const clinic = Phase3PatientFixture.clinic;
const pid = 'exact-review-registry';
const entry = 'unique-review-entry';
const date = '2026-12-25';
const hlc = '1760000000000:0:synthetic-server';
const config = <String, Object?>{
  'clinics': [clinic],
  'doctorPct': 50,
};

PatientAppointmentRegistryProof proof() =>
    PatientAppointmentRegistryProof.decode({
      'version':1,'actor':actor,'tenant':actor,'scope':'exact_owner_registry',
      'registry':{
        'id':pid,'entity':'patients','clinic_id':clinic,
        '_hlc':hlc,'_deleted':false,'_origin':'synthetic',
        'server_seq':4,'txid':3,
        'payload':{
          'id':pid,'name':'اسم اختبار','phone':'0910000000',
          'patient_id':'legacy-alias','clinic':clinic,'clinic_id':clinic,
          'file_code':'123AB','last_visit':'2026-12-01',
        },
      },
    },actorId:actor,patientId:pid,clinicId:clinic);

class _Transport extends FakeSyncServer implements PatientAppointmentPreflightTransport {
  int registryReads=0;
  int historyReads=0;
  final pending=Completer<PatientAppointmentRegistryProof>();

  @override
  Future<PatientAppointmentRegistryProof> fetchPatientAppointmentRegistry({
    required String actorId,required String patientId,required String clinicId,
    required PatientSearchCancellation cancellation,
  }) {
    expect(actorId,actor);
    expect(patientId,pid);
    expect(clinicId,clinic);
    registryReads++;
    return pending.future;
  }
  @override
  Future<List<PullRow>> fetchPatientHistory({String? key,String? name}) async {
    historyReads++;
    throw StateError('No global or patient history read allowed');
  }
}

void main() {
  late Phase3PatientFixture fixture;
  late _Transport transport;
  late SyncContext context;
  late bool allowed;
  late bool online;
  late PatientSearchCancellation cancellation;
  late int kicks;
  const draft=ColdReviewIntent(
    entryId:entry,patientId:pid,clinicId:clinic,actorId:actor,
    date:date,notes:'synthetic observation',
  );

  setUp((){
    fixture=Phase3PatientFixture();
    transport=_Transport();
    allowed=true;
    online=true;
    cancellation=PatientSearchCancellation();
    kicks=0;
    fixture.db.setSyncKicker(()=>kicks++);
    context=SyncContext(db:fixture.db,repos:fixture.repos,transport:transport,
        isOnline:()=>online);
  });

  tearDown((){
    fixture.db.close();
    fixture.directory.deleteSync(recursive:true);
  });

  Future<ColdReviewCommit> save({ColdReviewIntent intent=draft}) =>
      submitColdReview(context:context,intent:intent,mayCommitNow:()=>allowed,
        cancellation:cancellation,currentConfig:()=>config,
        now:()=>DateTime(2026,12,25));

  bool active()=>ActivePatientCache(fixture.db).isActive(
      clinicId:clinic,patientId:pid);
  List<Map<String,Object?>> audit()=>fixture.db.query(
    "SELECT * FROM audit_events WHERE entity_id=? AND action='record.add'",[entry],
  );

  void noWrites(){
    expect(fixture.repos.patients.getById(pid),isNull);
    expect(fixture.repos.records.getById(entry),isNull);
    expect(fixture.repos.debts.getAll(),isEmpty);
    expect(fixture.repos.prosthetics.getAll(),isEmpty);
    expect(active(),isFalse);
    expect(audit(),isEmpty);
    expect(kicks,0);
    expect(transport.historyReads,0);
  }

  test('actual submit only: atomic exact registry + zero review + dirty + active + audit, stable retry',() async {
    // Archive alias cannot safely be attributed to the exact patient.
    final archives=PatientArchiveStore(fixture.repos.settings);
    archives.archive('اسم اختبار',clinic);
    kicks=0;
    expect(transport.registryReads,0);
    noWrites();
    final submitting=save();
    expect(transport.registryReads,1);
    noWrites();
    transport.pending.complete(proof());
    final result=await submitting;
    expect(result.status,ColdReviewCommitStatus.committedLocally);
    expect(result.serverConfirmed,isFalse);
    final reg=fixture.repos.patients.getById(pid)!;
    expect(reg['_dirty'],0);
    expect(reg['_hlc'],hlc);
    expect(reg['last_visit'],'2026-12-01');
    expect(reg['patient_id'],'legacy-alias');
    expect(reg['file_code'],'123AB');
    final review=fixture.repos.records.getById(entry)!;
    expect(review['patient_id'],pid);
    expect(review['service'],kReviewService);
    expect(review['amount'],0);
    expect(review['payment'],'');
    expect(review['isDebt'],0);
    expect(review['isPros'],0);
    expect(review['isDebtPayment']??0,0);
    expect(review['isAnalysis']??0,0);
    expect(review['_dirty'],1);
    expect(review['notes'],'synthetic observation');
    expect(fixture.repos.records.getAll(),hasLength(1));
    expect(fixture.repos.debts.getAll(),isEmpty);
    expect(fixture.repos.prosthetics.getAll(),isEmpty);
    expect(fixture.repos.appointments.getAll(),isEmpty);
    expect(active(),isTrue);
    expect(audit(),hasLength(1));
    expect(audit().single['pushed'],0);
    expect(archives.isArchived('اسم اختبار',clinic),isTrue);
    expect(transport.historyReads,0);
    expect(kicks,1);
    final retry=await save();
    expect(retry.status,ColdReviewCommitStatus.alreadyCommittedLocally);
    expect(transport.registryReads,1);
    expect(audit(),hasLength(1));
    expect(kicks,1);
  });

  test('missing audit insert rolls back review, staged registry and active marker',() async {
    fixture.db.execute('CREATE TRIGGER deny_audit BEFORE INSERT ON audit_events '
        'BEGIN SELECT RAISE(IGNORE); END');
    final saving=save();
    final assertion=expectLater(saving,throwsStateError);
    transport.pending.complete(proof());
    await assertion;
    noWrites();
  });

  test('repository permission denial rolls back staged registry',() async {
    fixture.db.guardMemberWrite=(table,row){
      if(table=='records') throw StateError('synthetic denied');
    };
    final saving=save();
    final assertion=expectLater(saving,throwsStateError);
    transport.pending.complete(proof());
    await assertion;
    noWrites();
  });

  test('stale account or cancelled preflight never writes',() async {
    final saving=save();
    final assertion=expectLater(saving,throwsStateError);
    context.invalidate();
    cancellation.cancel();
    await assertion;
    transport.pending.complete(proof());
    await Future<void>.delayed(Duration.zero);
    noWrites();
  });

  test('permission or date or offline or known closed day rejects before remote read',() async {
    allowed=false;
    await expectLater(save(),throwsStateError);
    allowed=true;
    online=false;
    await expectLater(save(),throwsStateError);
    online=true;
    await expectLater(save(intent:const ColdReviewIntent(
      actorId:actor,entryId:entry,patientId:pid,clinicId:clinic,date:'2026-12-24',
    )),throwsStateError);
    fixture.repos.settings.set('dayclose:$date',{'closedAt':1});
    kicks=0;
    await expectLater(save(),throwsStateError);
    expect(transport.registryReads,0);
    noWrites();
  });

  test('dirty or mismatched cached registry never overwritten',() async {
    fixture.repos.patients.upsert({
      'id':pid,'name':'different newer name','clinic_id':clinic,
      '_hlc':'1760000000001:0:local','_dirty':1,'server_seq':5,
    });
    final saving=save();
    final assertion=expectLater(saving,throwsStateError);
    transport.pending.complete(proof());
    await assertion;
    final reg=fixture.repos.patients.getById(pid)!;
    expect(reg['name'],'different newer name');
    expect(reg['_dirty'],1);
    expect(reg['server_seq'],5);
    expect(fixture.repos.records.getById(entry),isNull);
    expect(active(),isFalse);
    expect(audit(),isEmpty);
    expect(kicks,0);
  });

  test('collision with tombstone refuses rather than resurrects or duplicates',() async {
    fixture.repos.records.upsert({'id':entry,'_deleted':1});
    await expectLater(save(),throwsStateError);
    expect(fixture.repos.records.getById(entry),isNull);
    expect(fixture.repos.records.getByIdIncludingDeleted(entry)?['_deleted'],1);
    expect(transport.registryReads,0);
    expect(active(),isFalse);
  });

  test('fixed-id saver rejects priced/debt/analysis or missing outer transaction',() {
    fixture.repos.patients.upsert({
      'id':pid,'name':'اسم اختبار','clinic_id':clinic,'phone':'0910000000',
      '_hlc':hlc,'_dirty':0,'server_seq':4,
    });
    SaveRecordInput input({num amount=0,bool debt=false,AnalysisInput? analysis}) =>
      SaveRecordInput(name:'اسم اختبار',phone:'0910000000',selectedPatientId:pid,
        date:date,clinic:clinic,service:kReviewService,payment:'',amount:amount,
        isDebt:debt,analysis:analysis);
    expect(()=>saveNewRecord(fixture.repos,config,input(),
      exactDocumentationEntryId:entry),throwsArgumentError);
    for(final invalid in [input(amount:1),input(debt:true),
      input(analysis:const AnalysisInput(name:'test',price:1,payment:'cash'))]){
      expect(()=>fixture.db.transaction(()=>saveNewRecord(fixture.repos,config,
          invalid,exactDocumentationEntryId:entry)),throwsArgumentError);
    }
    expect(fixture.repos.records.getAll(),isEmpty);
    expect(active(),isFalse);
    expect(audit(),isEmpty);
  });

  test('ordinary documentation save retains previous registry and archive behavior',(){
    fixture.repos.patients.upsert({
      'id':pid,'name':'اسم اختبار','phone':'0910000000','clinic_id':clinic,
      'last_visit':'2026-12-01',
    });
    final archives=PatientArchiveStore(fixture.repos.settings);
    archives.archive('اسم اختبار',clinic,'0910000000');
    final result=saveNewRecord(fixture.repos,config, const SaveRecordInput(
      name:'اسم اختبار',phone:'0910000000',selectedPatientId:pid,
      date:date,clinic:clinic,service:kReviewService,payment:'cash',amount:0,
    ));
    expect(result.entryId,isNot(entry));
    expect(fixture.repos.patients.getById(pid)?['last_visit'],date);
    expect(archives.isArchived('اسم اختبار',clinic,'0910000000'),isFalse);
    expect(fixture.repos.records.getById(result.entryId)?['payment'],'');
  });
}
