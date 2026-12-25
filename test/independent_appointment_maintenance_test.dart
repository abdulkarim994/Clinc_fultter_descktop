import 'dart:io';
import 'package:dental_clinic_flutter/data/db/active_patient_cache.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/independent_appointment_maintenance.dart';
import 'package:dental_clinic_flutter/data/sync/independent_appointment_snapshot.dart';
import 'package:dental_clinic_flutter/data/sync/selective_cache_policy.dart';
import 'package:dental_clinic_flutter/data/sync/selective_cache_proof.dart';
import 'package:dental_clinic_flutter/data/sync/sparse_sync.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'support/synthetic_selective_cache_eviction.dart';

const clinic='qa-maintenance-clinic';
const _keyPrefix='sync.independent.maintenance.v1.';

void main() {
  late Directory dir;
  late String path;
  late LocalDb db;
  late Repositories repos;
  late SyncContext context;
  late SyntheticEvictionServer server;
  late DateTime now;
  late bool valid,idle,online,certified,drained;
  late int acquired,released;
  late Map<String,Set<CacheProtection>?> protections;
  late List<String> proofOrder;
  late IndependentAppointmentMaintenance coordinator;

  void open() {
    db=LocalDb.open(path,encryptionKey:'c'*64)..setOwnerUid(qaEvictionOwner);
    repos=Repositories(db);
    context=SyncContext(db:db,repos:repos,transport:server,sparseReplication:true,
      independentAppointmentCache:true,isOnline:()=>online);
  }
  IndependentAppointmentMaintenance make({bool enabled=true,int maxScopes=1,int target=1})=>
      IndependentAppointmentMaintenance(context:context,enabled:enabled,maxScopes:maxScopes,targetBytes:target,
        clock:()=>now,acquireLease:(){
          acquired++;
          if(!certified) return null;
          return IndependentMaintenanceLease(isCurrent:()=>valid,isIdle:()=>idle,
            isDrained:(_)=>drained,runtimeProtections:(scope)=>protections.containsKey(scope.patientId)
              ? protections[scope.patientId] : const <CacheProtection>{},
            release:(){released++;});
        },readProof:({required owner,required clinic,required rows}) {
          proofOrder.add(rows.single.id);
          return requestSelectiveCacheProof(owner:owner,clinic:clinic,rows:rows,rpc:server.revisionProof);
        });

  void seed(String patient,int age,{int? viewAge,int seq=10}) {
    repos.patients.upsertLocal({'id':patient,'patient_id':patient,'name':'Synthetic $patient','clinic_id':clinic});
    db.execute('UPDATE patients SET _dirty=0,server_seq=1,_hlc=? WHERE id=?',['1700000000000:1:qa',patient]);
    db.execute('''UPDATE active_patient_cache_activity SET last_mutation_ms=?,last_view_ms=?
      WHERE owner_uid=? AND clinic_id=? AND patient_id=?''',[
        now.subtract(Duration(days:age)).millisecondsSinceEpoch,
        viewAge==null?null:now.subtract(Duration(days:viewAge)).millisecondsSinceEpoch,
        qaEvictionOwner,clinic,patient]);
    final generation=ActivePatientCache(db).activity(clinicId:clinic,patientId:patient)!['generation'] as String;
    final scope=SparseScope.patient(ownerUid:qaEvictionOwner,clinicId:clinic,patientId:patient,generation:generation);
    final row=PullRow(entity:'appointments',id:'row-$patient',clinicId:clinic,txid:seq,
      serverSeq:seq,hlc:'1700000000000:$seq:qa',deleted:false,
      payload:{'id':'row-$patient','patient_id':patient,'clinic_id':clinic,'clinic':clinic,
        'date':'2026-12-31','service':'Synthetic'});
    server.source.add(row);
    db.transaction(()=>consumeIndependentAppointment(db,
      (owner:qaEvictionOwner,clinic:clinic,patient:patient,generation:generation),row));
    db.execute("INSERT INTO sync_meta(key,value,user_id) VALUES(?,?,?)",[scope.cursorKey,'100',qaEvictionOwner]);
  }
  Set<String> ids()=>db.query('SELECT row_id FROM active_patient_appointment_snapshot')
    .map((r)=>r['row_id'] as String).toSet();
  Row? state()=>db.queryFirst('SELECT value FROM sync_meta WHERE key LIKE ?',['$_keyPrefix%']);

  setUp(() {
    dir=Directory.systemTemp.createTempSync('qa_maintenance_');path=p.join(dir.path,'qa.db');
    server=SyntheticEvictionServer();now=DateTime.utc(2026,12,25);
    valid=idle=online=certified=drained=true;acquired=released=0;protections={};proofOrder=[];
    open();coordinator=make();
  });
  tearDown(() {coordinator.stop();context.invalidate();db.close();dir.deleteSync(recursive:true);});

  test('disabled/uncertified/unknown host, no deadline or proof recorded',() async {
    seed('old',40);
    coordinator=make(enabled:false);
    expect((await coordinator.runDue()).status,IndependentMaintenanceStatus.disabled);
    expect(acquired,0);expect(state(),isNull);
    coordinator=make();certified=false;
    expect((await coordinator.runDue()).status,IndependentMaintenanceStatus.unavailable);
    expect(state(),isNull);expect(server.proofCalls,0);
    certified=true;protections['old']=null;
    final result=await coordinator.runDue();
    expect(result.blocked,1);expect(result.removed,0);
    expect(ids(),{'row-old'});expect(server.proofCalls,0);
    expect(released,1);
  });

  test('oldest real mutation first; durable bounded continuation and 24h stamp survive restart',() async {
    seed('old-viewed',45,viewAge:1,seq:10);
    seed('less-old',40,viewAge:39,seq:11);
    seed('recent',2,viewAge:2,seq:12);
    final first=await coordinator.runDue();
    expect(first.status,IndependentMaintenanceStatus.partial);
    expect(first.attempted,1);expect(first.removed,1);
    expect(proofOrder,['row-old-viewed']);expect(ids(),{'row-less-old','row-recent'});
    expect(state(),isNotNull);
    context.invalidate();db.close();open();coordinator=make();
    final resumed=await coordinator.runDue();
    expect(resumed.status,IndependentMaintenanceStatus.completed);
    expect(resumed.removed,1);expect(proofOrder,['row-old-viewed','row-less-old']);
    expect(ids(),{'row-recent'});expect(server.mutationCalls,0);
    expect(resumed.storage?.targetBytes,1); // pressure never evicts a young row
    expect((await coordinator.runDue()).status,IndependentMaintenanceStatus.notDue);
    now=now.add(const Duration(hours:23));
    expect((await coordinator.runDue()).status,IndependentMaintenanceStatus.notDue);
    now=now.add(const Duration(hours:1));
    expect((await coordinator.runDue()).status,IndependentMaintenanceStatus.completed);
    expect(ids(),{'row-recent'});expect(server.proofCalls,2);
  });

  test('old protected scope does not starve later scope and next sweep revisits it',() async {
    seed('open',45,seq:10);seed('safe',40,seq:11);
    protections['open']={CacheProtection.open};
    expect((await coordinator.runDue()).blocked,1);
    expect((await coordinator.runDue()).removed,1);
    expect(ids(),{'row-open'});expect(proofOrder,['row-safe']);
    protections.clear();now=now.add(const Duration(days:1));
    expect((await coordinator.runDue()).removed,1);
    expect(ids(),isEmpty);expect(server.mutationCalls,0);
  });

  test('host invalidation after proof leaves snapshots and continuation unadvanced',() async {
    seed('race',45);server.duringProof=() async {valid=false;};
    final result=await coordinator.runDue();
    expect(result.status,IndependentMaintenanceStatus.partial);
    expect(result.removed,0);expect(ids(),{'row-race'});
    expect(state()?['value'],contains('"after":null'));
    expect(state()?['value'],contains('"completed":null'));
    expect(released,1);
    valid=true;server.duringProof=null;
    expect((await coordinator.runDue()).removed,1);
    expect(ids(),isEmpty);
  });

  test('stop invalidates delayed proof even while runtime callbacks stay true',() async {
    seed('retiring',45);server.duringProof=() async {coordinator.stop();};
    final result=await coordinator.runDue();
    expect(result.status,IndependentMaintenanceStatus.partial);
    expect(result.removed,0);expect(ids(),{'row-retiring'});
    expect(state()?['value'],contains('"completed":null'));
    expect(released,1);
  });

  test('equal mutation ages prefer least recently viewed without extending expiry',() async {
    seed('actively-viewed',45,viewAge:1,seq:10);
    seed('least-viewed',45,viewAge:44,seq:11);
    expect((await coordinator.runDue()).removed,1);
    expect(proofOrder,['row-least-viewed']);
    expect((await coordinator.runDue()).removed,1);
    expect(proofOrder,['row-least-viewed','row-actively-viewed']);
  });

  test('pending or blocked clinical note outbox also protects independent snapshots',() async {
    seed('protected-note',45);
    for(final prefix in const [
      'qa.exact.clinical.note.pending.v1.',
      'qa.exact.clinical.note.blocked.v1.',
    ]) {
      final key='${prefix}synthetic';
      db.execute('INSERT INTO sync_meta(key,value,user_id) VALUES(?,?,?)',
        [key,'unparsed durable intent',qaEvictionOwner]);
      final result=await coordinator.runDue();
      expect(result.blocked,1);
      expect(result.removed,0);
      expect(ids(),{'row-protected-note'});
      expect(server.proofCalls,0);
      // Only the synthetic fixture removes its own test guard, not cleanup.
      db.execute('DELETE FROM sync_meta WHERE key=?',[key]);
      now=now.add(const Duration(hours:24));
    }
    expect((await coordinator.runDue()).removed,1);
    expect(server.mutationCalls,0);
  });

  test('durable queue/upload guards, backward clock and invalid metadata are fail-closed',() async {
    seed('blocked',45);
    db.execute("INSERT INTO pending_uploads(id,file_key) VALUES('qa','qa-key')");
    final first=await coordinator.runDue();expect(first.blocked,1);expect(ids(),{'row-blocked'});
    expect(server.proofCalls,0);
    now=now.subtract(const Duration(days:1));
    expect((await coordinator.runDue()).status,IndependentMaintenanceStatus.unavailable);
    now=now.add(const Duration(days:2));
    db.execute('UPDATE sync_meta SET value=? WHERE key LIKE ?',['not-json','$_keyPrefix%']);
    expect((await coordinator.runDue()).status,IndependentMaintenanceStatus.unavailable);
    expect(ids(),{'row-blocked'});expect(server.mutationCalls,0);
  });
}
