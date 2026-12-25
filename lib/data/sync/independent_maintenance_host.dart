/// Explicit adapter from a real same-process runtime to the maintenance
/// coordinator. A host must additionally establish exclusive device DB/process
/// ownership, full route coverage and current account/clinic authorization.
/// No application provider supplies that certification by default.
library;
import 'context.dart';
import 'independent_appointment_maintenance.dart';
import 'independent_runtime_fence.dart';
import 'selective_cache_policy.dart';
import 'sparse_sync.dart';

IndependentMaintenanceLease? acquireRuntimeMaintenanceLease(SyncContext context,{
  required bool Function() hostCertified,
  required bool Function(SparseScope) scopeAuthorized,
}) {
  bool eligible()=>!context.isStaleEpoch && context.replicationAdmitted &&
      context.sparseReplication && context.independentAppointmentCache &&
      context.isOnline() && hostCertified();
  try {
    if(!eligible()) return null;
    final db=context.db;
    final owner=db.getOwnerUid();
    if(owner==null || owner.isEmpty) return null;
    final runtime=IndependentMaintenanceRuntime.of(db);
    final lease=runtime.tryAcquire(owner:owner,hostCertified:eligible);
    if(lease==null) return null;
    bool scopeCurrent(SparseScope scope) {
      try {
        return lease.current && scope.ownerUid==owner && !scope.isControl && scopeAuthorized(scope);
      } catch (_) {return false;}
    }
    return IndependentMaintenanceLease(
      isCurrent:()=>lease.current,isIdle:()=>lease.current,
      isDrained:(scope)=>scopeCurrent(scope) && runtime.isDrained(owner:owner,
        clinic:scope.clinicId!,patient:scope.patientId!,generation:scope.generation!,
        cursor:scope.cursorKey,resume:scope.resumeKey),
      runtimeProtections:(scope)=>scopeCurrent(scope) ? const <CacheProtection>{} : null,
      release:lease.release,
    );
  } catch (_) {return null;}
}
