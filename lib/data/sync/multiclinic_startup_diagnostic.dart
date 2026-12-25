/// Bounded, non-mutating control proof for a UID-bound diagnostic build.
/// Never selective admission, no normal app shell, and no schema changes,
/// global pull, local repository merge, cursor, or write.
library;

import '../cloud/membership_transport.dart';
import 'selective_sync_admission.dart';
import 'sparse_sync.dart';
import 'transport.dart';

const ownerMultiClinicControlDiagnosticVersion = 1;
const _controlPageSize = 32;
const _maxControlPages = 2;
const _maxClinicCount = 20;

enum MultiClinicStartupDiagnosticStatus {
  verifiedControlPolicyDenied, unexpectedPolicySupport, notMultiClinic,
  ownerPermissionDenied, capabilityUnavailable, configurationIncomplete,
  controlUnsupported, incompleteControl, invalidResponse, interrupted, requestFailed,
}

/// Only fixed status/numerical counters survive the probe. No clinic names,
/// identifiers, payloads, or exception text leave the function.
class MultiClinicStartupDiagnosticResult {
  const MultiClinicStartupDiagnosticResult({required this.status,
      required this.requests,required this.elapsedMs,this.clinicCount=0,
      this.controlRows=0});
  final MultiClinicStartupDiagnosticStatus status;
  final int requests,elapsedMs,clinicCount,controlRows;
  int get version => ownerMultiClinicControlDiagnosticVersion;
  bool get admitted => false;
}
class _Interrupted implements Exception { const _Interrupted(); }
class _ProbeConfig {
  const _ProbeConfig(this.center,this.clinics);
  final String center;
  final Set<String> clinics;
}

bool _sameSet(Set<String> a,Set<String> b)=>a.length==b.length && a.containsAll(b);

_ProbeConfig? _config(Map<String,Object?> value) {
  final names=value['clinics'];
  final count=value['clinic_count'];
  final center=value['center_name'];
  final step=value['setup_step'];
  if (value['configured']!=true || names is! List || count is! int ||
      count<1 || count>_maxClinicCount || names.length!=count || center is! String ||
      center.trim().isEmpty || center.trim()!=center || center=='DENTSHINE' ||
      center=='طب الأسنان الرقمي' || (step!=3 && step!='3')) {
    return null;
  }
  final clinics=<String>{};
  for (final name in names) {
    if (name is! String || name.isEmpty || name.trim()!=name || !clinics.add(name)) {
      return null;
    }
  }
  return _ProbeConfig(center,clinics);
}

bool _owner(Membership m,String uid)=>m.isOwner && m.active &&
    m.tenantId==uid && m.role=='owner' && m.clinics.isEmpty && m.permissions.patientsRecords;

bool _sameOwner(Membership a,Membership b,String uid)=>_owner(b,uid) &&
    a.epoch==b.epoch && a.permissionEpoch==b.permissionEpoch &&
    a.permissions.toJson().entries.every((entry)=>b.permissions.toJson()[entry.key]==entry.value);

/// At most seven existing RPC reads: membership twice, policy once, config
/// twice, and at most two 32-row control pages. No patient-scoped or global
/// request exists here. Timeout/failure never selects a fallback path.
Future<MultiClinicStartupDiagnosticResult> runMultiClinicStartupDiagnostic({
  required String ownerUid,
  required SyncTransport transport,
  required MembershipTransport? membership,
  required bool Function() isCurrent,
  Duration requestTimeout=const Duration(seconds:5),
}) async {
  final stopwatch=Stopwatch()..start();
  const maxTimeout=Duration(seconds:5);
  final boundedTimeout=requestTimeout>maxTimeout?maxTimeout:requestTimeout;
  var requests=0,clinicCount=0,controlRows=0;
  bool current(){
    try{return ownerUid.isNotEmpty && isCurrent();}catch(_){return false;}
  }
  MultiClinicStartupDiagnosticResult done(MultiClinicStartupDiagnosticStatus status,{bool showCounts=false}) =>
      MultiClinicStartupDiagnosticResult(status:status,requests:requests,
        elapsedMs:stopwatch.elapsedMilliseconds,clinicCount:showCounts?clinicCount:0,
        controlRows:showCounts?controlRows:0);
  Future<T> read<T>(Future<T> Function() request)async{
    if(!current())throw const _Interrupted();
    requests++;
    final result=await request().timeout(boundedTimeout);
    if(!current())throw const _Interrupted();
    return result;
  }
  if(!current())return done(MultiClinicStartupDiagnosticStatus.interrupted);
  if(boundedTimeout<=Duration.zero)return done(MultiClinicStartupDiagnosticStatus.invalidResponse);
  if(membership==null || transport is! SelectiveSyncCapabilityTransport ||
      transport is! AccountProbeTransport || transport is! SparseSyncTransport) {
    return done(MultiClinicStartupDiagnosticStatus.capabilityUnavailable);
  }
  try{
    final actor=await read(membership.myMembership);
    if(!_owner(actor,ownerUid))return done(MultiClinicStartupDiagnosticStatus.ownerPermissionDenied);
    final capability=await read(()=>(transport as SelectiveSyncCapabilityTransport)
        .selectiveSyncCapability(ownerUid));
    if(!capability.serverVerified || capability.ownerUid!=ownerUid) {
      return done(MultiClinicStartupDiagnosticStatus.capabilityUnavailable);
    }
    final account=transport as AccountProbeTransport;
    final config=_config(await read(account.accountConfigProbe));
    if(config==null)return done(MultiClinicStartupDiagnosticStatus.configurationIncomplete);
    clinicCount=config.clinics.length;
    if(clinicCount<2)return done(MultiClinicStartupDiagnosticStatus.notMultiClinic,showCounts:true);
    if(capability.supported) {
      return done(MultiClinicStartupDiagnosticStatus.unexpectedPolicySupport,showCounts:true);
    }
    final scope=SparseScope.control(ownerUid:ownerUid);
    final scoped=transport as SparseSyncTransport;
    int? safe,pageTxid;
    var pageSeq=0;
    var drained=false;
    final seen=<String>{};
    final splitClinics=<String>{};
    String? splitCenter;
    bool setupComplete=false,bookingKnown=false,pendingSetup=false;
    for(var i=0;i<_maxControlPages;i++) {
      final page=await read(()=>scoped.pullSparseScope(lower:0,pageTxid:pageTxid,
          pageSeq:pageSeq,upto:safe,limit:_controlPageSize));
      safe??=page.safe;
      if(page.safe!=safe || page.safe<=0 || page.rows.length>_controlPageSize) {
        return done(MultiClinicStartupDiagnosticStatus.invalidResponse);
      }
      for(final row in page.rows) {
        final previousTxid=pageTxid;
        if(!scope.accepts(row) || row.id.isEmpty || !seen.add(row.id) ||
            row.txid<0 || row.txid>=page.safe || row.serverSeq<=0 ||
            row.hlc==null || row.hlc!.isEmpty ||
            (row.clinicId!=null && row.clinicId!='') ||
            (previousTxid!=null && (row.txid<previousTxid ||
                (row.txid==previousTxid && row.serverSeq<=pageSeq)))) {
          return done(MultiClinicStartupDiagnosticStatus.invalidResponse);
        }
        pageTxid=row.txid;pageSeq=row.serverSeq;controlRows++;
        if(row.deleted)continue;
        final value=row.payload['value'];
        final v=value is Map ? value['v'] : null;
        if(row.id.startsWith('cfg:l:clinics:') && v is String) {
          if(v.trim()!=v || !splitClinics.add(v)) {
            return done(MultiClinicStartupDiagnosticStatus.invalidResponse);
          }
        }else if(row.id=='cfg:s:centerName'){
          splitCenter=v is String?v:null;
        }else if(row.id=='cfg:s:setupStep'){
          setupComplete=v==3;
        }else if(row.id=='cfg:s:bookingSystem'){
          bookingKnown=v=='traditional'||v=='queue';
        }else if(row.id.startsWith('cfg:s:setup') && row.id.endsWith('Pending') && v==true){
          pendingSetup=true;
        }
      }
      if(page.rows.length<_controlPageSize){drained=true;break;}
    }
    if(!drained || !_sameSet(splitClinics,config.clinics) || splitCenter!=config.center ||
        !setupComplete || pendingSetup || !bookingKnown) {
      return done(MultiClinicStartupDiagnosticStatus.incompleteControl,showCounts:true);
    }
    final rechecked=_config(await read(account.accountConfigProbe));
    final finalActor=await read(membership.myMembership);
    if(!_sameOwner(actor,finalActor,ownerUid)) {
      return done(MultiClinicStartupDiagnosticStatus.ownerPermissionDenied);
    }
    if(rechecked==null || rechecked.center!=config.center ||
        !_sameSet(rechecked.clinics,config.clinics)) {
      return done(MultiClinicStartupDiagnosticStatus.incompleteControl);
    }
    return done(MultiClinicStartupDiagnosticStatus.verifiedControlPolicyDenied,showCounts:true);
  }on _Interrupted{
    return done(MultiClinicStartupDiagnosticStatus.interrupted);
  }on MembershipRevokedException{
    return done(MultiClinicStartupDiagnosticStatus.ownerPermissionDenied);
  }on SparseControlUnsupportedException{
    return done(current()?MultiClinicStartupDiagnosticStatus.controlUnsupported:
        MultiClinicStartupDiagnosticStatus.interrupted);
  }on FormatException{
    return done(MultiClinicStartupDiagnosticStatus.invalidResponse);
  }catch(_){
    return done(current()?MultiClinicStartupDiagnosticStatus.requestFailed:
        MultiClinicStartupDiagnosticStatus.interrupted);
  }
}
