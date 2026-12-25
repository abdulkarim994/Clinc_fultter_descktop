import 'dart:async';
import 'dart:convert';

import 'package:dental_clinic_flutter/data/cloud/membership_transport.dart';
import 'package:dental_clinic_flutter/data/cloud/patient_appointment_edit_preflight.dart';
import 'package:dental_clinic_flutter/data/cloud/patient_appointment_preflight.dart';
import 'package:dental_clinic_flutter/data/cloud/supabase_transport.dart';
import 'package:dental_clinic_flutter/data/db/active_patient_cache.dart';
import 'package:dental_clinic_flutter/data/sync/appointment_note_cas_queue.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/push.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:dental_clinic_flutter/features/appointments/cold_appointment_note_edit.dart';
import 'package:dental_clinic_flutter/features/appointments/appointment_note_conflict_resolution.dart';
import 'package:dental_clinic_flutter/features/auth/account_cleaner.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/phase3_patient_fixture.dart';

const owner=Phase3PatientFixture.owner;
const clinic=Phase3PatientFixture.clinic;
const patient='exact-p';
const appt='exact-a';
const baseHlc='1760000000000:0:server';
const old='old note';
const next='new note';
const draft=ColdAppointmentNoteEdit(
  actorId:owner,clinicId:clinic,patientId:patient,appointmentId:appt,
  mutationId:'edit-1',displayedTxid:4,oldNotes:old,newNotes:next,
);

PatientAppointmentRegistryProof registryProof()=>PatientAppointmentRegistryProof.decode({
  'version':1,'actor':owner,'tenant':owner,'scope':'exact_owner_registry',
  'registry':{'id':patient,'entity':'patients','clinic_id':clinic,'_hlc':baseHlc,
    '_origin':'server','_deleted':false,'server_seq':2,'txid':1,
    'payload':{'name':'Synthetic','phone':'','clinic_id':clinic,'id':patient}},
},actorId:owner,patientId:patient,clinicId:clinic);

class _CasServer extends FakeSyncServer implements
    PatientAppointmentPreflightTransport,PatientAppointmentEditTransport,AppointmentNoteCasTransport {
  int capabilityReads=0,registryReads=0,appointmentReads=0,casCalls=0,legacyCalls=0;
  bool protocol=true,loseFirstAck=false,denyCas=false;
  int version=5,txid=4;
  String hlc=baseHlc;
  String notes=old;
  String date='2026-12-25';
  AppointmentNoteCasIntent? accepted;

  @override
  Future<bool> verifyAppointmentNoteCasProtocol(String actorId,
      PatientSearchCancellation cancellation) async {
    capabilityReads++;
    expect(actorId,owner);
    return protocol;
  }

  @override
  Future<PatientAppointmentRegistryProof> fetchPatientAppointmentRegistry({
    required String actorId,required String patientId,required String clinicId,
    required PatientSearchCancellation cancellation,
  }) async{
    registryReads++;
    return registryProof();
  }

  @override
  Future<PatientAppointmentEditProof> fetchExactAppointmentForNotes({
    required String actorId,required String patientId,required String clinicId,
    required String appointmentId,required PatientSearchCancellation cancellation,
  }) async{
    appointmentReads++;
    return PatientAppointmentEditProof.decode([{
      'user_id':owner,'entity':'appointments','id':appt,'clinic_id':clinic,
      '_hlc':hlc,'_origin':'server','_deleted':false,'server_seq':version,'txid':txid,
      'payload':{'id':appt,'uid':owner,'patient_id':patient,'clinic_id':clinic,
        'clinic':clinic,'name':'Synthetic','patient_name':'Synthetic',
        'date':date,'time':'','status':'pending','booking_kind':'new','notes':notes,
        'service':'synthetic'},
    }],actorId:owner,patientId:patient,clinicId:clinic,appointmentId:appt);
  }

  @override
  Future<AppointmentNoteCasAck> applyAppointmentNoteCas(AppointmentNoteCasIntent request) async{
    casCalls++;
    if(denyCas)return const AppointmentNoteCasAck(conflict:true);
    if(accepted?.mutationId==request.mutationId){
      return AppointmentNoteCasAck(conflict:false,serverSeq:version);
    }
    if(request.expectedSeq!=version || request.expectedHlc!=hlc){
      return const AppointmentNoteCasAck(conflict:true);
    }
    accepted=request;
    notes=request.notes;
    hlc=request.newHlc;
    version++;
    if(loseFirstAck){loseFirstAck=false;throw TimeoutException('synthetic timeout');}
    return AppointmentNoteCasAck(conflict:false,serverSeq:version);
  }

  @override
  Future<List<ApplyAck>> applyChanges(List<WireOp> ops) async {
    legacyCalls++;
    expect(ops.where((o)=>o.entity=='appointments'),isEmpty,
        reason:'specialized notes must never fall through to full-row LWW');
    return super.applyChanges(ops);
  }
}

void main(){
  late Phase3PatientFixture fixture;
  late _CasServer server;
  late SyncContext ctx;
  late PatientSearchCancellation cancellation;
  late bool allowed;
  setUp((){
    fixture=Phase3PatientFixture();
    server=_CasServer();
    ctx=SyncContext(db:fixture.db,repos:fixture.repos,transport:server,isOnline:()=>true);
    cancellation=PatientSearchCancellation();
    allowed=true;
  });
  tearDown((){
    fixture.db.close();
    fixture.directory.deleteSync(recursive:true);
  });
  Future<ColdAppointmentNoteCommit> edit({ColdAppointmentNoteEdit intent=draft})=>
      submitColdAppointmentNoteEdit(context:ctx,intent:intent,
        mayCommitNow:()=>allowed,cancellation:cancellation);
  Map<String,Object?>? marker()=>fixture.db.queryFirst(
    'SELECT * FROM sync_meta WHERE key=?',[appointmentCasKey(owner,appt)]);
  bool active()=>ActivePatientCache(fixture.db).isActive(clinicId:clinic,patientId:patient);


  Future<AppointmentNoteRebasePreview> compare()=>prepareAppointmentNoteRebase(
      context:ctx,owner:owner,patientId:patient,clinicId:clinic,appointmentId:appt,
      mayCommitNow:()=>allowed,cancellation:cancellation);
  Future<ColdAppointmentNoteCommit> rebase(AppointmentNoteRebasePreview preview)=>
      confirmAppointmentNoteRebase(context:ctx,preview:preview,newMutationId:'edit-rebased',
          mayCommitNow:()=>allowed,cancellation:cancellation);
  Future<void> conflict() async {
    await edit();
    server.notes='other device note';server.hlc='1760000000100:0:remote';
    server.version++;server.txid++;
    expect((await pushOnce(ctx)).pushed,0);
    expect(confirmedAppointmentNoteConflict(fixture.db,owner,appt),isNotNull);
  }

  test('confirmed notes-only conflict can be compared, kept, then explicitly rebased',() async {
    await conflict();
    final firstMarker=marker()!['value'];
    final oldReceipt=fixture.db.queryFirst('SELECT value FROM sync_meta WHERE key=?',
        [appointmentCasReceiptKey(owner,draft.mutationId)])!['value'];
    final preview=await compare();
    expect(preview.localNotes,next);expect(preview.serverNotes,'other device note');
    expect(marker()!['value'],firstMarker);
    expect(server.casCalls,1);
    // A generic retry cannot silently rebase the confirmed conflict.
    retryQuarantined(ctx);await pushOnce(ctx);
    expect(server.casCalls,1);expect(getQuarantinedCount(ctx),1);
    // Generic metadata uses the legacy device-wide empty owner. Preserve
    // unrelated quarantined entries when rebasing this authenticated record.
    fixture.db.execute('UPDATE sync_meta SET value=?,user_id=? WHERE key=?',
        [jsonEncode(['appointments:$appt','records:unrelated']),'',quarantineKey]);
    expect((await rebase(preview)).serverConfirmed,isFalse);
    final quarantine=fixture.db.queryFirst('SELECT value,user_id FROM sync_meta WHERE key=?',[quarantineKey])!;
    expect(jsonDecode(quarantine['value'] as String),['records:unrelated']);
    expect(quarantine['user_id'],'');
    final pending=AppointmentNoteCasIntent.decode(jsonDecode(marker()!['value'] as String));
    expect(pending.mutationId,'edit-rebased');expect(pending.expectedSeq,6);
    expect(pending.expectedTxid,5);expect(pending.notes,next);
    expect(confirmedAppointmentNoteConflict(fixture.db,owner,appt),isNull);
    expect(fixture.db.queryFirst('SELECT value FROM sync_meta WHERE key=?',
        [appointmentCasReceiptKey(owner,draft.mutationId)])!['value'],oldReceipt);
    expect(fixture.repos.appointments.getById(appt)?['_dirty'],1);
    expect((await pushOnce(ctx)).pushed,1);expect(server.legacyCalls,0);
    expect(server.notes,next);expect(server.version,7);
  });

  test('an explicitly foreign quarantine owner fails closed and retains old intent',() async {
    await conflict();final preview=await compare();final saved=marker()!['value'];
    fixture.db.execute('UPDATE sync_meta SET user_id=? WHERE key=?',['other-owner',quarantineKey]);
    await expectLater(rebase(preview),throwsStateError);
    expect(marker()!['value'],saved);
    expect(fixture.repos.appointments.getById(appt)?['notes'],next);
    expect(fixture.repos.appointments.getById(appt)?['_dirty'],1);
    expect(fixture.db.queryFirst('SELECT key FROM sync_meta WHERE key=?',
        [appointmentCasReceiptKey(owner,'edit-rebased')]),isNull);
  });

  test('unknown/timeout result does not permit a rebase',() async {
    await edit();server.loseFirstAck=true;await pushOnce(ctx);
    await expectLater(compare(),throwsStateError);
    expect(fixture.repos.appointments.getById(appt)?['notes'],next);
    expect(confirmedAppointmentNoteConflict(fixture.db,owner,appt),isNull);
  });

  test('new remote revision before confirmation keeps original pending operation',() async {
    await conflict();final preview=await compare();final saved=marker()!['value'];
    server.notes='newer note';server.version++;server.txid++;server.hlc='1760000000200:0:remote';
    await expectLater(rebase(preview),throwsStateError);
    expect(marker()!['value'],saved);expect(server.casCalls,1);
    expect(fixture.repos.appointments.getById(appt)?['notes'],next);
  });

  test('different schedule or revoked permission retains pending and reveals no comparison',() async {
    await conflict();final saved=marker()!['value'];
    server.date='2026-12-26';
    await expectLater(compare(),throwsStateError);
    server.date='2026-12-25';allowed=false;
    await expectLater(compare(),throwsStateError);
    expect(marker()!['value'],saved);expect(server.casCalls,1);
  });

  test('real HTTP transport exact PK read, capability handshake, specialized CAS only',() async{
    final paths=<String>[];
    const unusual='appointment:one';
    final transport=SupabaseTransport(
      baseUrl:'https://synthetic.invalid',anonKey:'test',
      accessToken:()async=>'token',
      httpClient:MockClient((request) async{
        paths.add(request.url.path);
        Object response;
        if(request.url.path.endsWith('qa_appointment_note_cas_capability_v1')){
          response={'protocol':1,'actor':owner,'mutation':'exact_appointment_note_cas'};
        }else if(request.url.path.endsWith('member_sync_rows')){
          expect(request.method,'GET');
          expect(request.body,isEmpty);
          final filters=request.url.queryParameters;
          expect(filters['user_id'],'eq."$owner"');
          expect(filters['id'],'eq."$unusual"');
          expect(filters['entity'],'eq.appointments');
          expect(filters['payload->>patient_id'],'eq."$patient"');
          expect(filters['limit'],'2');
          response=[{'user_id':owner,'entity':'appointments','id':unusual,
            'clinic_id':clinic,'_hlc':baseHlc,'_origin':'server','_deleted':false,
            'server_seq':5,'txid':4,'payload':{'patient_id':patient,'uid':owner,
              'status':'pending','booking_kind':'new','date':'2026-12-25','time':'','notes':old}}];
        }else{
          expect(request.url.path.endsWith('qa_patch_appointment_note_v1'),isTrue);
          final payload=jsonDecode(request.body) as Map;
          expect(payload['p_protocol'],1);
          expect(payload['p_expected_seq'],5);
          expect(payload['p_notes'],next);
          response={'protocol':1,'state':'applied','mutation_id':'edit-http',
            'appointment_id':unusual,'server_seq':6,
            'applied_hlc':'1760000000001:0:local'};
        }
        return http.Response.bytes(utf8.encode(jsonEncode(response)),200);
      }),
    );
    final cancel=PatientSearchCancellation();
    expect(await transport.verifyAppointmentNoteCasProtocol(owner,cancel),isTrue);
    final proof=await transport.fetchExactAppointmentForNotes(actorId:owner,
      patientId:patient,clinicId:clinic,appointmentId:unusual,cancellation:cancel);
    expect(proof.row.serverSeq,5);
    final ack=await transport.applyAppointmentNoteCas(const AppointmentNoteCasIntent(
      ownerUid:owner,mutationId:'edit-http',patientId:patient,clinicId:clinic,
      appointmentId:unusual,expectedSeq:5,expectedTxid:4,expectedHlc:baseHlc,
      newHlc:'1760000000001:0:local',origin:'local',notes:next,
    ));
    expect(ack.serverSeq,6);
    expect(paths,hasLength(3));
    expect(paths.any((path)=>path.endsWith('apply_changes')),isFalse);
  });

  test('actual edit materializes clean header, patches one existing appointment and queues atomically',() async{
    final result=await edit();
    expect(result.status,ColdAppointmentNoteStatus.committedLocally);
    expect(result.serverConfirmed,isFalse);
    expect(server.capabilityReads,1);
    expect(server.registryReads,1);
    expect(server.appointmentReads,1);
    expect(fixture.repos.patients.getById(patient)?['_dirty'],0);
    final row=fixture.repos.appointments.getAll().single;
    expect(row['id'],appt);expect(row['notes'],next);
    expect(row['_dirty'],1);expect(row['time'],'');
    expect(row['date'],'2026-12-25');expect(row['status'],'pending');
    expect(active(),isTrue);expect(marker(),isNotNull);
    expect(fixture.db.query("SELECT * FROM audit_events WHERE action='appointment.note.edit'"),hasLength(1));
    final duplicate=await edit();
    expect(duplicate.status,ColdAppointmentNoteStatus.alreadyCommittedLocally);
    expect(server.registryReads,1);
  });

  test('concurrent server schedule change rejects stale CAS and retains dirty note with no LWW push',() async{
    await edit();
    server.date='2026-12-26';server.notes='other note';server.hlc='1760000000100:0:remote';
    server.version++;server.txid++;
    final result=await pushOnce(ctx);
    expect(result.pushed,0);expect(result.failed,1);
    expect(server.casCalls,1);expect(server.legacyCalls,0);
    expect(server.notes,'other note');expect(server.date,'2026-12-26');
    expect(fixture.repos.appointments.getById(appt)?['_dirty'],1);
    expect(fixture.repos.appointments.getById(appt)?['notes'],next);
    expect(jsonDecode(marker()!['value'] as String)['notes'],next);
    await pushOnce(ctx);
    expect(server.legacyCalls,0);
  });

  test('lost acknowledgment retries CAS idempotently without duplicate write',() async{
    await edit();
    server.loseFirstAck=true;
    expect((await pushOnce(ctx)).pushed,0);
    expect(server.notes,next);expect(server.version,6);expect(marker(),isNotNull);
    expect((await pushOnce(ctx)).pushed,1);
    expect(server.version,6);expect(server.casCalls,2);expect(server.legacyCalls,0);
    expect(marker(),isNull);
    expect(fixture.repos.appointments.getById(appt)?['_dirty'],0);
    expect(fixture.repos.appointments.getById(appt)?['server_seq'],6);
    expect((await edit()).status,ColdAppointmentNoteStatus.alreadyCommittedLocally);
  });

  test('unsupported protocol, stale displayed revision and unchanged note never activate',() async{
    server.protocol=false;
    await expectLater(edit(),throwsUnsupportedError);
    expect(server.registryReads,0);expect(active(),isFalse);
    server.protocol=true;server.txid=6;
    await expectLater(edit(),throwsStateError);
    expect(active(),isFalse);
    expect(fixture.repos.appointments.getAll(),isEmpty);
    await expectLater(edit(intent:const ColdAppointmentNoteEdit(
      actorId:owner,clinicId:clinic,patientId:patient,appointmentId:appt,
      mutationId:'unchanged',displayedTxid:4,oldNotes:old,newNotes:old,
    )),throwsFormatException);
    expect(marker(),isNull);
  });

  test('audit denial rolls back registry, appointment, dirty activity and CAS intent',() async{
    fixture.db.execute('CREATE TRIGGER ignore_audit BEFORE INSERT ON audit_events '
        'BEGIN SELECT RAISE(IGNORE); END');
    await expectLater(edit(),throwsStateError);
    expect(fixture.repos.patients.getById(patient),isNull);
    expect(fixture.repos.appointments.getById(appt),isNull);
    expect(active(),isFalse);expect(marker(),isNull);
  });

  test('downgrade/reset retains specialized intent, orphan pending counts and no ordinary fallback',() async{
    await edit();
    purgeClinicPermissionData(fixture.db,dataDir:fixture.directory.path,
      membership:const Membership(tenantId:owner,role:'clinic',clinics:[clinic],
        active:true,leaseDays:7,lastRenewedAt:null,epoch:2,isOwner:false));
    expect(marker(),isNotNull);
    expect(fixture.repos.appointments.getById(appt)?['_dirty'],1);
    server.denyCas=true;
    await pushOnce(ctx);
    expect(server.legacyCalls,0);expect(marker(),isNotNull);
    // Simulate a later projection discarding the row; the intent still blocks
    // clean sign-out instead of disappearing.
    fixture.db.execute('DELETE FROM appointments WHERE id=?',[appt]);
    expect(countAccountPending(fixture.db).isClean,isFalse);
  });

  test('old-account specialized row cannot become a generic operation in a new account',() async{
    await edit();
    fixture.db.setOwnerUid('other-owner');
    final other=SyncContext(db:fixture.db,repos:fixture.repos,transport:server,isOnline:()=>true);
    await pushOnce(other);
    expect(server.legacyCalls,0);expect(server.casCalls,0);expect(marker(),isNotNull);
  });
}
