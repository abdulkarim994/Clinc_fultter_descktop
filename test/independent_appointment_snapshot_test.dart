import 'dart:io';
import 'package:dental_clinic_flutter/data/db/active_patient_cache.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/active_patient_local_reader.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/db_sync.dart';
import 'package:dental_clinic_flutter/data/sync/independent_appointment_cleanup.dart';
import 'package:dental_clinic_flutter/data/sync/independent_appointment_snapshot.dart';
import 'package:dental_clinic_flutter/data/sync/independent_maintenance_host.dart';
import 'package:dental_clinic_flutter/data/sync/independent_runtime_fence.dart';
import 'package:dental_clinic_flutter/data/sync/selective_cache_policy.dart';
import 'package:dental_clinic_flutter/data/sync/selective_cache_proof.dart';
import 'package:dental_clinic_flutter/data/sync/sparse_sync.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'support/synthetic_selective_cache_eviction.dart';

const clinic='qa-synthetic-clinic',patient='qa-independent-patient',name='Synthetic QA';
PullRow appointment(String id,int seq,{bool deleted=false})=>PullRow(entity:'appointments',id:id,
  clinicId:clinic,txid:seq,serverSeq:seq,hlc:'1700000000000:$seq:qa',deleted:deleted,
  payload:{'id':id,'patient_id':patient,'patient_name':name,'clinic_id':clinic,'clinic':clinic,
    'date':'2026-12-31','service':'Synthetic display','time':'09:00','status':'pending',
    'notes':'Must not enter independent projection'});

void main() {
  late Directory dir;
  late String path;
  late LocalDb db;
  late Repositories repos;
  late SyncContext context;
  late SyntheticEvictionServer server;
  late SparseScope scope;
  late IndependentAppointmentCleanup cleanup;
  late DateTime now;
  late bool online,idle,certified,drained;
  late Set<CacheProtection>? protections;
  SparseScope currentScope()=>SparseScope.patient(ownerUid:qaEvictionOwner,
    clinicId:clinic,patientId:patient,generation:ActivePatientCache(db).activity(
      clinicId:clinic,patientId:patient)!['generation'] as String);
  AppointmentSnapshotScope snapshotScope()=> (owner:scope.ownerUid,clinic:clinic,
    patient:patient,generation:scope.generation!);
  void open() {
    db=LocalDb.open(path,encryptionKey:'c'*64)..setOwnerUid(qaEvictionOwner);
    repos=Repositories(db);
    context=SyncContext(db:db,repos:repos,transport:server,sparseReplication:true,
      independentAppointmentCache:true,isOnline:()=>online);
    cleanup=IndependentAppointmentCleanup(context:context,
      hostCertified:()=>certified,isIdle:()=>idle,isDrained:(_)=>drained,
      readProof:({required owner,required clinic,required rows})=>requestSelectiveCacheProof(
        owner:owner,clinic:clinic,rows:rows,rpc:server.revisionProof));
  }
  Future<void> hydrate() async {
    final target=scope;
    final result=await pullSparseScope(context,target,
      isScopeCurrent:()=>target.generation==currentScope().generation,maxPages:8,pageSize:20);
    drained=result.complete;
    expect(drained,isTrue);
  }
  ActivePatientLocalReader reader()=>ActivePatientLocalReader.open(db:db,ownerUid:qaEvictionOwner,
      clinicId:clinic,patientId:patient,generation:scope.generation!,isScopeCurrent:()=>true,
      financeAllowed:true,xraysAllowed:true)!;
  Future<IndependentCleanupResult> clean()=>cleanup.clean(scope,now:now,runtimeProtections:()=>protections);

  setUp(() async {
    dir=Directory.systemTemp.createTempSync('qa_independent_cache_');
    path=p.join(dir.path,'synthetic.db');
    server=SyntheticEvictionServer();
    online=idle=certified=true;drained=false;protections={};
    open();
    repos.patients.upsertLocal({'id':patient,'patient_id':patient,'name':name,'clinic_id':clinic});
    db.execute('UPDATE patients SET _dirty=0,server_seq=1,_hlc=? WHERE id=?', ['1700000000000:1:qa',patient]);
    scope=currentScope();
    server.source.addAll([for(var i=0;i<22;i++) appointment('a${i.toString().padLeft(2,'0')}',i+10)]);
    await hydrate();
    now=DateTime.now().add(const Duration(days:31));
  });
  tearDown(() {context.invalidate();db.close();dir.deleteSync(recursive:true);});

  test('encrypted restart and local reader 20/2 without canonical duplicates',() {
    expect(db.keyed,isTrue);
    expect(db.query('SELECT id FROM appointments'),isEmpty);
    expect(db.query('SELECT row_id FROM active_patient_appointment_snapshot'),hasLength(22));
    context.invalidate();db.close();open();
    final r=reader();
    final first=r.readPage(ActiveLocalSection.appointments)!;
    expect(first.visibleRows,hasLength(20));
    expect(first.rows.first.fields['service'],'Synthetic display');
    expect(first.rows.first.revision.hasLocalAcknowledgement,isTrue);
    final next=r.readPage(ActiveLocalSection.appointments,cursor:first.next)!;
    expect(next.visibleRows,hasLength(2));
    expect(next.next,isNull);
    expect(db.query('SELECT id FROM appointments'),isEmpty);
    r.close();
  });

  test('cleanup physically removes only snapshots, stays suppressed, real edit restores from zero',() async {
    repos.appointments.upsert({'id':'canonical-other','patient_id':'other','patient_name':'Other QA','clinic_id':clinic});
    expect(await clean(),(status:IndependentCleanupStatus.removed,removed:22));
    expect(db.query('SELECT row_id FROM active_patient_appointment_snapshot'),isEmpty);
    expect(repos.appointments.getById('canonical-other'),isNotNull);
    expect(repos.patients.getById(patient),isNotNull);
    expect(server.mutationCalls,0);
    final reopened=reader();
    expect(reopened.independentAppointmentsSuppressed,isTrue);
    expect(reopened.readPage(ActiveLocalSection.appointments)!.rows,isEmpty);
    reopened.close();
    final prior=scope;
    ActivePatientCache(db).recordView(clinicId:clinic,patientId:patient);
    expect(currentScope().generation,prior.generation);
    server.safe=200;server.source.add(appointment('new-server',110));
    await hydrate();
    expect(db.query('SELECT row_id FROM active_patient_appointment_snapshot'),isEmpty);
    expect(repos.appointments.getById('new-server'),isNull);
    repos.appointments.upsertLocal({'id':'local-pending','patient_id':patient,'patient_name':name,
      'clinic_id':clinic,'date':'2026-12-31'});
    scope=currentScope();
    expect(scope.generation,isNot(prior.generation));
    expect(getMetaValue(db,prior.cursorKey),isNull);
    expect(getMetaValue(db,scope.cursorKey),isNull);
    await hydrate();
    expect(server.lowers.last,0);
    expect(db.query('SELECT row_id FROM active_patient_appointment_snapshot'),hasLength(23));
    expect(repos.appointments.getById('local-pending')?['_dirty'],1);
    expect(server.mutationCalls,0);
  });

  test('pending canonical edit wins and stale projection cannot cover it',() async {
    repos.appointments.upsertLocal({'id':'a00','patient_id':patient,'patient_name':name,
      'clinic_id':clinic,'date':'2026-12-30','service':'Local pending'});
    expect(db.query("SELECT row_id FROM active_patient_appointment_snapshot WHERE row_id='a00'"),isEmpty);
    final r=reader();
    final first=r.readPage(ActiveLocalSection.appointments)!;
    expect(first.rows.first.id,'a00');
    expect(first.rows.first.revision.dirty,isTrue);
    expect(first.rows.first.fields['service'],'Local pending');
    expect((await clean()).status,IndependentCleanupStatus.blocked);
    expect(repos.appointments.getById('a00')?['_dirty'],1);
    r.close();
  });

  test('tombstone blocks cleanup and stale response cannot resurrect',() async {
    server.safe=200;server.source[0]=appointment('a00',110,deleted:true);
    await hydrate();
    db.transaction(()=>consumeIndependentAppointment(db,snapshotScope(),appointment('a00',10)));
    final r=reader();
    final first=r.readPage(ActiveLocalSection.appointments)!;
    expect(first.rows.first.revision.deleted,isTrue);
    expect(first.visibleRows.any((row)=>row.id=='a00'),isFalse);
    expect((await clean()).status,IndependentCleanupStatus.blocked);
    expect(server.proofCalls,0);
    r.close();
  });

  test('open, offline, uncertified, upload, conflict and missing proof retain snapshots',() async {
    protections={CacheProtection.open};
    expect((await clean()).status,IndependentCleanupStatus.blocked);
    protections={};online=false;
    expect((await clean()).status,IndependentCleanupStatus.blocked);
    online=true;certified=false;
    expect((await clean()).status,IndependentCleanupStatus.blocked);
    certified=true;
    db.execute("INSERT INTO pending_uploads(id,file_key) VALUES('qa','qa-key')");
    expect((await clean()).status,IndependentCleanupStatus.blocked);
    db.execute("DELETE FROM pending_uploads WHERE id='qa'");
    db.execute("INSERT INTO sync_meta(key,value) VALUES('sync.sparse.write.conflict.v1.qa','{}')");
    expect((await clean()).status,IndependentCleanupStatus.blocked);
    db.execute("DELETE FROM sync_meta WHERE key='sync.sparse.write.conflict.v1.qa'");
    server.source.removeLast();
    expect((await clean()).status,IndependentCleanupStatus.unconfirmed);
    server.source.add(appointment('a21',31));
    server.duringProof=() async {context.invalidate();};
    expect((await clean()).status,IndependentCleanupStatus.changed);
    expect(db.query('SELECT row_id FROM active_patient_appointment_snapshot'),hasLength(22));
    expect(server.mutationCalls,0);
  });

  test('runtime lease needs host certification, and actual reader/work revokes permanently',() {
    final runtime=IndependentMaintenanceRuntime.of(db);
    expect(acquireRuntimeMaintenanceLease(context,hostCertified:()=>false,scopeAuthorized:(_)=>true),isNull);
    final openReader=reader();
    expect(acquireRuntimeMaintenanceLease(context,hostCertified:()=>true,scopeAuthorized:(_)=>true),isNull);
    openReader.close();
    final lease=acquireRuntimeMaintenanceLease(context,hostCertified:()=>true,scopeAuthorized:(_)=>true)!;
    // This proof was produced by the actual sparse hydration setup, not by
    // constructing a fake completed marker from a raw cursor value.
    expect(lease.isDrained(scope),isTrue);
    final during=reader();
    expect(lease.isCurrent(),isFalse);
    during.close();
    expect(lease.isCurrent(),isFalse);
    expect(acquireRuntimeMaintenanceLease(context,hostCertified:()=>true,scopeAuthorized:(_)=>true),isNull);
    lease.release();
    final second=acquireRuntimeMaintenanceLease(context,hostCertified:()=>true,scopeAuthorized:(_)=>true)!;
    final work=runtime.beginActivity();work.close();
    expect(second.isCurrent(),isFalse);
    second.release();
    final third=acquireRuntimeMaintenanceLease(context,hostCertified:()=>true,scopeAuthorized:(_)=>false)!;
    expect(third.runtimeProtections(scope),isNull);
    expect(third.isDrained(scope),isFalse);
    context.invalidate();
    expect(third.isCurrent(),isFalse);
    third.release();
  });

  test('actual incomplete incremental pull and repair erase prior drain evidence',() async {
    final runtime=IndependentMaintenanceRuntime.of(db);
    bool drained()=>runtime.isDrained(owner:scope.ownerUid,clinic:scope.clinicId!,patient:scope.patientId!,
      generation:scope.generation!,cursor:scope.cursorKey,resume:scope.resumeKey);
    expect(drained(),isTrue);
    server.safe=200;server.source.add(appointment('new-server',110));
    final partial=await pullSparseScope(context,scope,isScopeCurrent:()=>true,maxPages:1,pageSize:1);
    expect(partial.complete,isFalse);
    expect(drained(),isFalse);
    await hydrate();
    expect(drained(),isTrue);
    resetSparseReadPositions(db);
    db.execute('INSERT INTO sync_meta(key,value,user_id) VALUES(?,?,?)',[scope.cursorKey,'200',qaEvictionOwner]);
    expect(drained(),isFalse,reason:'a raw recreated cursor is not a runtime completion witness');
  });

  test('profile opened and closed during network proof invalidates actual lease',() async {
    final lease=acquireRuntimeMaintenanceLease(context,hostCertified:()=>true,scopeAuthorized:(_)=>true)!;
    final guarded=IndependentAppointmentCleanup(context:context,hostCertified:lease.isCurrent,
      isIdle:lease.isIdle,isDrained:lease.isDrained,
      readProof:({required owner,required clinic,required rows}) {
        final during=reader();during.close();
        return requestSelectiveCacheProof(owner:owner,clinic:clinic,rows:rows,rpc:server.revisionProof);
      });
    final result=await guarded.clean(scope,now:now,runtimeProtections:()=>lease.runtimeProtections(scope));
    expect(result.status,IndependentCleanupStatus.changed);
    expect(db.query('SELECT row_id FROM active_patient_appointment_snapshot'),hasLength(22));
    lease.release();
  });

  test('unrelated same-connection write then reversal during proof still invalidates cleanup',() async {
    server.duringProof=() async {
      db.execute("INSERT INTO metadata(key,value) VALUES('qa.unrelated','synthetic')");
      db.execute("DELETE FROM metadata WHERE key='qa.unrelated'");
    };
    expect((await clean()).status,IndependentCleanupStatus.changed);
    expect(db.query('SELECT row_id FROM active_patient_appointment_snapshot'),hasLength(22));
  });

  test('different connection commit during proof invalidates cleanup',() async {
    final other=LocalDb.open(path,encryptionKey:'c'*64);
    try {
      server.duringProof=() async {
        other.execute("INSERT INTO metadata(key,value) VALUES('qa.other.connection','synthetic')");
        other.execute("DELETE FROM metadata WHERE key='qa.other.connection'");
      };
      expect((await clean()).status,IndependentCleanupStatus.changed);
      expect(db.query('SELECT row_id FROM active_patient_appointment_snapshot'),hasLength(22));
    } finally {other.close();}
  });

  test('partial physical deletion abort rolls back all snapshots and suppression',() async {
    db.execute("""CREATE TRIGGER qa_abort_snap BEFORE DELETE ON active_patient_appointment_snapshot
      WHEN OLD.row_id='a01' BEGIN SELECT RAISE(ABORT,'synthetic'); END""");
    expect((await clean()).status,IndependentCleanupStatus.rolledBack);
    expect(db.query('SELECT row_id FROM active_patient_appointment_snapshot'),hasLength(22));
    expect(appointmentSnapshotSuppressed(db,snapshotScope()),isFalse);
  });
}
