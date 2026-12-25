import 'dart:async';
import 'dart:io';
import 'package:dental_clinic_flutter/data/cloud/exact_review_note.dart';
import 'package:dental_clinic_flutter/data/cloud/membership_transport.dart';
import 'package:dental_clinic_flutter/data/db/active_patient_cache.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/exact_review_note_queue.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/push.dart';
import 'package:dental_clinic_flutter/data/sync/space_maintenance.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:dental_clinic_flutter/features/auth/account_cleaner.dart';
import 'package:dental_clinic_flutter/features/records/cold_review_note_edit.dart';
import 'package:flutter_test/flutter_test.dart';

const owner='synthetic-owner',patient='exact-p',clinic='Synthetic Clinic',record='exact-review';
const draft=ExactReviewNoteDraft(actor:owner,patient:patient,clinic:clinic,record:record,
    mutation:'review-note-00000001',oldNotes:'old note',newNotes:'new note',displayedTxid:4);
const payload=<String,Object?>{'id':record,'patient_id':patient,'clinic_id':clinic,'clinic':clinic,
  'name':'Synthetic','service':'مراجعة','amount':0,'payment':'','isDebt':0,'isPros':0,
  'date':'2026-12-25','notes':'old note','_rateSnapshot':{'doctorPct':50},
  '_fmeta':{'date':'1760000000000:0:server'},'unknown':{'keep':true}};
ExactReviewNoteProof proof({Map<String,Object?> reviewPayload=payload})=>ExactReviewNoteProof.decode({
  'protocol':1,'actor':owner,'tenant':owner,
  'registry':{'id':patient,'entity':'patients','clinic_id':clinic,'_deleted':false,
    '_hlc':'1760000000000:0:server','_origin':'server','server_seq':1,'txid':1,
    'payload':{'id':patient,'name':'Synthetic','clinic_id':clinic,'patient_id':'legacy-alias'}},
  'record':{'user_id':owner,'id':record,'entity':'records','clinic_id':clinic,'_deleted':false,
    '_hlc':'1760000000000:0:server','_origin':'server','server_seq':3,'txid':4,'payload':reviewPayload},
},actor:owner,patient:patient,clinic:clinic,recordId:record);
class _Server extends FakeSyncServer implements ExactReviewNoteTransport {
  int preflights=0,casCalls=0,genericCalls=0;
  bool loseAck=false,conflict=false;
  final reached=Completer<void>();
  Completer<ExactReviewNoteAck>? waitAck;
  ExactReviewNoteIntent? accepted;
  @override Future<ExactReviewNoteProof> fetchExactReviewNote({
    required String actor,required String patient,required String clinic,required String record,
    required PatientSearchCancellation cancellation,
  })async{
    preflights++;
    expect((actor,patient,clinic,record),(owner,draft.patient,draft.clinic,draft.record));
    return proof();
  }
  @override Future<ExactReviewNoteAck> patchExactReviewNote(ExactReviewNoteIntent intent)async{
    casCalls++;
    if(!reached.isCompleted)reached.complete();
    if(waitAck!=null)return waitAck!.future;
    if(conflict)return const ExactReviewNoteAck(conflict:true);
    accepted??=intent;
    expect(intent.mutation,accepted!.mutation);
    if(loseAck){loseAck=false;throw TimeoutException('synthetic lost ack');}
    return const ExactReviewNoteAck(conflict:false,serverSeq:4);
  }
  @override Future<List<ApplyAck>> applyChanges(List<WireOp> ops)async{
    genericCalls++;throw StateError('Review overlay must never reach generic dispatch');
  }
}
void main(){
  late Directory tmp;late LocalDb db;late Repositories repos;late SyncContext ctx;late _Server server;
  void open(){
    db=LocalDb.open('${tmp.path}/synthetic.db',encryptionKey:'c'*64);db.setOwnerUid(owner);
    repos=Repositories(db);ctx=SyncContext(db:db,repos:repos,transport:server,isOnline:()=>true);
  }
  setUp((){tmp=Directory.systemTemp.createTempSync('review_note_');server=_Server();open();});
  tearDown((){db.close();tmp.deleteSync(recursive:true);});
  Future<ReviewNoteCommit> save({ExactReviewNoteDraft input=draft})=>submitExactReviewNoteEdit(
      context:ctx,draft:input,cancellation:PatientSearchCancellation(),mayCommitNow:()=>true);
  ReviewNoteOverlay? overlay()=>ReviewNoteOutbox(db).read(owner:owner,patient:patient,clinic:clinic,record:record);
  Map<String,Object?> current()=>repos.records.getById(record)!;
  void moneyInvariant(){
    final row=current();
    for(final key in ['amount','payment','service','date','isDebt','isPros','_rateSnapshot','unknown']){
      expect(row[key],payload[key],reason:'financial/domain field changed: $key');
    }
    expect(repos.debts.getAll(),isEmpty);expect(repos.prosthetics.getAll(),isEmpty);
    expect(repos.records.getAll(),hasLength(1));
  }
  test('exact overlay actual Save leaves canonical clean; lost ack/restart applies only note once',()async{
    expect(server.preflights,0);expect(repos.records.getAll(),isEmpty);
    final result=await save();
    expect(result.serverConfirmed,isFalse);expect(result.alreadySaved,isFalse);
    expect(server.preflights,1);expect(current()['notes'],'old note');
    expect(current()['_dirty'],0);expect(overlay()!.intent.notes,'new note');
    expect(ActivePatientCache(db).isActive(clinicId:clinic,patientId:patient),isTrue);
    expect(getPendingCount(ctx),1);expect(countAccountPending(db).isClean,isFalse);
    expect(hasUnresolvedReviewNotes(db),isTrue);moneyInvariant();
    expect((await save()).alreadySaved,isTrue);expect(server.preflights,1);
    const altered=ExactReviewNoteDraft(actor:owner,patient:patient,clinic:clinic,record:record,
      mutation:'review-note-00000001',oldNotes:'old note',newNotes:'different',displayedTxid:4);
    await expectLater(save(input:altered),throwsStateError);
    server.loseAck=true;expect((await pushOnce(ctx)).failed,1);
    expect(current()['notes'],'old note');expect(overlay(),isNotNull);moneyInvariant();
    db.close();open();expect(overlay()!.intent.notes,'new note');
    expect((await pushOnce(ctx)).pushed,1);expect(server.casCalls,2);
    expect(current()['notes'],'new note');expect(current()['_dirty'],0);
    expect(current()['server_seq'],4);expect(overlay(),isNull);expect(getPendingCount(ctx),0);
    expect(server.genericCalls,0);expect(hasUnresolvedReviewNotes(db),isFalse);moneyInvariant();
    expect((await save()).alreadySaved,isTrue);await expectLater(save(input:altered),throwsStateError);
  });
  test('server success racing newer local canonical version never overwrites or loses overlay',()async{
    await save();server.waitAck=Completer<ExactReviewNoteAck>();
    final pushing=pushOnce(ctx);await server.reached.future;
    repos.records.upsert({...current(),'notes':'newer canonical','_hlc':'1790000000000:0:other','server_seq':20});
    server.waitAck!.complete(const ExactReviewNoteAck(conflict:false,serverSeq:4));
    expect((await pushing).failed,1);
    expect(current()['notes'],'newer canonical');expect(current()['server_seq'],20);
    expect(overlay()!.blocked,isTrue);expect(overlay()!.intent.notes,'new note');
    expect(getQuarantinedCount(ctx),1);expect(countAccountPending(db).isClean,isFalse);
    expect(server.genericCalls,0);moneyInvariant();
  });
  test('semantic conflict, retry/reset/cleanup retain note and protect scoped canonical row',()async{
    await save();server.conflict=true;
    expect((await pushOnce(ctx)).failed,1);expect(overlay()!.blocked,isTrue);
    retryQuarantined(ctx);expect(getQuarantinedCount(ctx),1);
    // A legacy edit on the same record must not slip into generic LWW.
    repos.records.updateLocal(record,{'notes':'legacy local'});
    expect((await pushOnce(ctx)).attempted,0);expect(server.genericCalls,0);
    expect(protectedReviewNoteRecords(db),contains(record));
    repos.settings.set('app.config',{'localEvict':true});
    final evicted=await evictLocalWindow(ctx,syncedThisSession:true);
    expect(evicted.stopped,'pending');expect(evicted.freed,0);
    purgeClinicPermissionData(db,dataDir:tmp.path,membership:const Membership(
      tenantId:owner,role:'clinic',clinics:[clinic],active:true,leaseDays:7,
      lastRenewedAt:null,epoch:2,isOwner:false));
    expect(overlay()!.intent.notes,'new note');expect(countAccountPending(db).isClean,isFalse);
  });
  test('foreign and malformed unknown markers prevent cleanup and generic record push',()async{
    db.execute('INSERT INTO sync_meta(key,value,user_id) VALUES (?,?,?)',[
      '${reviewNotePendingPrefix}malformed','invalid','other-owner']);
    repos.records.upsertLocal({...payload,'id':'ordinary-dirty'});
    expect(protectedReviewNoteRecords(db),isNull);
    expect(hasUnresolvedReviewNotes(db),isTrue);expect(getQuarantinedCount(ctx),greaterThanOrEqualTo(1));
    expect((await pushOnce(ctx)).attempted,0);expect(server.genericCalls,0);
    expect(countAccountPending(db).isClean,isFalse);
  });
  test('active clean displayed sequence/HLC is verified and trim-equivalent notes do not save',()async{
    const noOp=ExactReviewNoteDraft(actor:owner,patient:patient,clinic:clinic,record:record,
      mutation:'review-noop-000001',oldNotes:'old note ',newNotes:'old note',displayedTxid:4);
    await expectLater(save(input:noOp),throwsFormatException);
    expect(server.preflights,0);expect(overlay(),isNull);
    const stale=ExactReviewNoteDraft(actor:owner,patient:patient,clinic:clinic,record:record,
      mutation:'review-stale-00001',oldNotes:'old note',newNotes:'new note',
      displayedSeq:999,displayedHlc:'1760000000000:0:server');
    await expectLater(save(input:stale),throwsStateError);
    expect(overlay(),isNull);expect(repos.records.getAll(),isEmpty);
    const active=ExactReviewNoteDraft(actor:owner,patient:patient,clinic:clinic,record:record,
      mutation:'review-active-0001',oldNotes:'old note',newNotes:'new note',
      displayedSeq:3,displayedHlc:'1760000000000:0:server');
    await save(input:active);
    expect(overlay()!.intent.expectedSeq,3);expect(current()['_dirty'],0);moneyInvariant();
  });
  test('non-zero/linked review cannot enter the exact edit proof',(){
    expect(()=>proof(reviewPayload:{...payload,'amount':12}),throwsFormatException);
    expect(()=>proof(reviewPayload:{...payload,'debtId':'some-debt'}),throwsFormatException);
    expect(()=>proof(reviewPayload:{...payload,'payment':'كاش'}),throwsFormatException);
  });
  test('audit failure rolls back registry, review materialization, overlay and active marker',()async{
    db.execute('CREATE TRIGGER fail_audit BEFORE INSERT ON audit_events BEGIN SELECT RAISE(IGNORE); END');
    await expectLater(save(),throwsStateError);
    expect(repos.patients.getById(patient),isNull);expect(repos.records.getById(record),isNull);
    expect(overlay(),isNull);expect(ActivePatientCache(db).isActive(clinicId:clinic,patientId:patient),isFalse);
  });
}
