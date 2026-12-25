import 'dart:async';

import 'package:dental_clinic_flutter/data/cloud/clinic_permissions.dart';
import 'package:dental_clinic_flutter/data/cloud/membership_transport.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/sync/db_sync.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/multiclinic_startup_diagnostic.dart';
import 'package:dental_clinic_flutter/data/sync/pull.dart';
import 'package:dental_clinic_flutter/data/sync/selective_sync_admission.dart';
import 'package:dental_clinic_flutter/data/sync/sparse_sync.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:flutter_test/flutter_test.dart';

const owner='synthetic-owner';

class _Membership implements MembershipTransport {
  int reads=0,writes=0;
  bool changed=false,ownerAllowed=true;
  @override
  Future<Membership> myMembership()async{
    reads++;
    return Membership(tenantId:owner,role:ownerAllowed?'owner':'clinic',
        clinics:ownerAllowed?[]:['one'],active:true,leaseDays:7,lastRenewedAt:null,
        epoch:1,permissionEpoch:changed && reads>1?2:1,isOwner:ownerAllowed,
        permissions:const ClinicPermissions(patientsRecords:true));
  }
  @override
  Future<Membership> renewMembership()async{writes++;throw StateError('Unexpected membership renewal');}
}

PullRow control(int seq,String id,Object value)=>PullRow(entity:'settings',id:id,
    payload:{'id':id,'value':{'v':value}},hlc:'1700000000000:$seq:server',
    deleted:false,serverSeq:seq,txid:seq);

class _Server extends FakeSyncServer implements SelectiveSyncCapabilityTransport,
    AccountProbeTransport,SparseSyncTransport {
  int capabilities=0,configCalls=0,controls=0,globalPulls=0,pushes=0;
  bool supported=false,verified=true,configChanged=false,controlUnsupported=false;
  String actor=owner;
  int safe=100;
  Completer<void>? hold;
  final controlRows=[control(1,'cfg:s:centerName','Synthetic'),
    control(2,'cfg:l:clinics:one','one'),control(3,'cfg:l:clinics:two','two'),
    control(4,'cfg:s:setupStep',3),control(5,'cfg:s:bookingSystem','traditional')];
  @override
  Future<SelectiveServerCapability> selectiveSyncCapability(String ownerUid)async{
    capabilities++;
    return SelectiveServerCapability(ownerUid:actor,supported:supported,serverVerified:verified);
  }
  @override
  Future<Map<String,Object?>> accountConfigProbe()async{
    configCalls++;
    return {'configured':true,'center_name':'Synthetic','clinic_count':2,
      'clinics':configChanged && configCalls>1?['one','different']:['one','two'],'setup_step':'3'};
  }
  @override
  Future<PullPage> pullSparseScope({required int lower,required int? pageTxid,
      required int pageSeq,required int? upto,required int limit,
      String? patientId,String? clinicId})async{
    controls++;
    if(patientId!=null || clinicId!=null || lower!=0 || limit!=32) {
      throw StateError('Unexpected unbounded diagnostic request');
    }
    await hold?.future;
    if(controlUnsupported)throw const SparseControlUnsupportedException();
    return PullPage(safe:safe,rows:controlRows.where((row)=>pageTxid==null ||
        row.txid>pageTxid || (row.txid==pageTxid && row.serverSeq>pageSeq)).take(limit).toList());
  }
  @override
  Future<PullPage> pullChanges({required int lower,int? pageTxid,required int pageSeq,
      int? upto,required int limit})async{globalPulls++;throw StateError('Unexpected global pull');}
  @override
  Future<List<ApplyAck>> applyChanges(List<WireOp> ops)async{pushes++;throw StateError('Unexpected push');}
}

void main(){
  late _Server server;
  late _Membership membership;
  late LocalDb db;
  bool current=true;
  setUp((){
    server=_Server();membership=_Membership();current=true;
    db=LocalDb.open(':memory:')..setOwnerUid(owner);
    setMetaValue(db,'sync.unrelated','keep');
    db.execute('INSERT INTO records(id,patient_name,_dirty) VALUES(?,?,1)',['pending','Synthetic']);
  });
  tearDown(()=>db.close());
  Future<MultiClinicStartupDiagnosticResult> run()=>runMultiClinicStartupDiagnostic(ownerUid:owner,
      transport:server,membership:membership,isCurrent:()=>current);
  void noWrites(){
    expect(server.globalPulls,0);expect(server.pushes,0);expect(membership.writes,0);
    expect(getMetaValue(db,cursorKey),isNull);
    expect(db.query('SELECT key FROM sync_meta WHERE key LIKE ?', ['sync.sparse.%']),isEmpty);
    expect(hasPriorSelectiveAdmission(db,owner),isFalse);
    expect(getMetaValue(db,'sync.unrelated'),'keep');
    expect(db.query('SELECT id,_dirty FROM records'),[{'id':'pending','_dirty':1}]);
    expect(db.query('SELECT * FROM settings'),isEmpty);
  }
  test('two-clinic exact bounded control proof stays denied and performs no writes',()async{
    final r=await run();
    expect(r.version,1);expect(r.status,MultiClinicStartupDiagnosticStatus.verifiedControlPolicyDenied);
    expect(r.admitted,isFalse);expect(r.requests,6);expect(r.clinicCount,2);expect(r.controlRows,5);
    expect(membership.reads,2);expect(server.controls,1);expect(server.configCalls,2);
    noWrites();
  });
  test('missing RPC is not verified policy denial; no control pull',()async{
    server.verified=false;final r=await run();
    expect(r.status,MultiClinicStartupDiagnosticStatus.capabilityUnavailable);
    expect(server.controls,0);expect(r.admitted,isFalse);noWrites();
  });
  test('unexpected positive v1 policy for two clinics is not admitted',()async{
    server.supported=true;final r=await run();
    expect(r.status,MultiClinicStartupDiagnosticStatus.unexpectedPolicySupport);
    expect(server.controls,0);expect(r.admitted,isFalse);noWrites();
  });
  test('staff or changing owner permission fails closed',()async{
    membership.ownerAllowed=false;final denied=await run();
    expect(denied.status,MultiClinicStartupDiagnosticStatus.ownerPermissionDenied);
    expect(server.controls,0);
    membership=_Membership()..changed=true;
    final changed=await run();expect(changed.status,MultiClinicStartupDiagnosticStatus.ownerPermissionDenied);
    expect(changed.clinicCount,0);expect(changed.admitted,isFalse);noWrites();
  });
  test('invalid broad response and incomplete exact clinic split fail closed',()async{
    server.controlRows.add(control(6,'app.config',{'medical':'not allowed'}));
    final invalid=await run();expect(invalid.status,MultiClinicStartupDiagnosticStatus.invalidResponse);
    server.controlRows.removeLast();server.controlRows.removeAt(2);
    final incomplete=await run();expect(incomplete.status,MultiClinicStartupDiagnosticStatus.incompleteControl);
    expect(incomplete.admitted,isFalse);noWrites();
  });
  test('server control unsupported and changed final configuration are distinct blockers',()async{
    server.controlUnsupported=true;
    expect((await run()).status,MultiClinicStartupDiagnosticStatus.controlUnsupported);
    server.controlUnsupported=false;server.configCalls=0;server.configChanged=true;
    expect((await run()).status,MultiClinicStartupDiagnosticStatus.incompleteControl);
    noWrites();
  });
  test('control diagnostic never exceeds two bounded pages',()async{
    for(var i=6;i<80;i++){server.controlRows.add(control(i,'cfg:l:clinics:extra$i','extra$i'));}
    final r=await run();
    expect(r.status,MultiClinicStartupDiagnosticStatus.incompleteControl);
    expect(r.controlRows,64);expect(server.controls,2);expect(r.requests,5);
    noWrites();
  });
  test('scope change during read discards result and never proceeds to recheck',()async{
    server.hold=Completer<void>();final flight=run();
    while(server.controls==0){await Future<void>.delayed(Duration.zero);}
    current=false;server.hold!.complete();
    final r=await flight;expect(r.status,MultiClinicStartupDiagnosticStatus.interrupted);
    expect(r.admitted,isFalse);expect(server.configCalls,1);expect(membership.reads,1);noWrites();
  });
}
