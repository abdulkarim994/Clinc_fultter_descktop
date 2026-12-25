/// Same-process independent-cache activity registry. It fences actual local
/// readers and asynchronous work; never certifies application/process-wide
/// coverage by itself. Open-work tokens are priority over maintenance: they
/// immediately invalidate an existing lease, not block the user.
library;
import 'dart:collection';
import '../db/local_db.dart';
import 'account_epoch.dart';

class IndependentActivityToken {
  IndependentActivityToken._(this._runtime,this._identity);
  final IndependentMaintenanceRuntime _runtime;
  final Object _identity;
  bool _closed=false;
  void close() {
    if(_closed) return;
    _closed=true;
    _runtime._activities.remove(_identity);
  }
}

class IndependentRuntimeLease {
  IndependentRuntimeLease._(this._runtime,this._identity,this._owner,
    this._epoch,this._revision,this._hostCertified);
  final IndependentMaintenanceRuntime _runtime;
  final Object _identity;
  final String _owner;
  final int _epoch,_revision;
  final bool Function() _hostCertified;
  bool get current {
    try {
      return identical(_runtime._lease,_identity) && _runtime._revision==_revision &&
          _runtime._activities.isEmpty && currentAccountEpoch==_epoch &&
          _runtime.db.getOwnerUid()==_owner && _hostCertified();
    } catch (_) {return false;}
  }
  void release() {
    if(identical(_runtime._lease,_identity)) _runtime._lease=null;
  }
}

typedef _Drained=({String owner,String clinic,String patient,String generation,
  String cursor,String resume,String value,int epoch});

class IndependentMaintenanceRuntime {
  IndependentMaintenanceRuntime._(this.db);
  static final _registry=Expando<IndependentMaintenanceRuntime>('independentMaintenanceRuntime');
  static IndependentMaintenanceRuntime of(LocalDb db)=>_registry[db]??=IndependentMaintenanceRuntime._(db);
  final LocalDb db;
  final _activities=<Object>{};
  final _drained=LinkedHashMap<String,_Drained>();
  Object? _lease;
  int _revision=0;
  static const _drainCap=128;

  /// Global conservative fence: any profile reader or work started in this
  /// process invalidates maintenance. Closing it does not revive an old lease.
  IndependentActivityToken beginActivity() {
    final identity=Object();
    _revision++;
    _activities.add(identity);
    return IndependentActivityToken._(this,identity);
  }

  void invalidate({bool clearDrains=true}) {
    _revision++;
    if(clearDrains) _drained.clear();
  }
  IndependentRuntimeLease? tryAcquire({required String owner,required bool Function() hostCertified}) {
    try {
      if(!db.keyed || db.isInTransaction || owner.isEmpty || db.getOwnerUid()!=owner ||
          _lease!=null || _activities.isNotEmpty || !hostCertified()) {
        return null;
      }
      final identity=Object();
      _lease=identity;
      return IndependentRuntimeLease._(this,identity,owner,currentAccountEpoch,_revision,hostCertified);
    } catch (_) {return null;}
  }

  /// Called before every new scope pull; an incomplete/restarted window
  /// cannot keep the previous completion witness.
  void beginScope(String cursorKey) {_drained.remove(cursorKey);}

  /// Record only after the pinned window's cursor and resume deletion have
  /// committed. Bounded memory; absent/evicted evidence fails closed.
  void recordDrained({required String owner,required String clinic,required String patient,
    required String generation,required String cursor,required String resume,required String value}) {
    if(owner.isEmpty || clinic.isEmpty || patient.isEmpty || generation.isEmpty ||
        db.getOwnerUid()!=owner || (int.tryParse(value)??0)<=0) {
      return;
    }
    _drained.remove(cursor);
    _drained[cursor]=(owner:owner,clinic:clinic,patient:patient,generation:generation,
      cursor:cursor,resume:resume,value:value,epoch:currentAccountEpoch);
    while(_drained.length>_drainCap) {_drained.remove(_drained.keys.first);}
  }

  bool isDrained({required String owner,required String clinic,required String patient,
    required String generation,required String cursor,required String resume}) {
    try {
      final proof=_drained[cursor];
      if(proof==null || proof.epoch!=currentAccountEpoch || db.getOwnerUid()!=owner ||
          proof.owner!=owner || proof.clinic!=clinic || proof.patient!=patient ||
          proof.generation!=generation || proof.resume!=resume) {
        return false;
      }
      final row=db.queryFirst('SELECT value,user_id FROM sync_meta WHERE key=?',[cursor]);
      if(row?['value']!=proof.value || row?['user_id']!=owner ||
          db.queryFirst('SELECT 1 FROM sync_meta WHERE key=?',[resume])!=null) {
        return false;
      }
      return db.queryFirst('''SELECT 1 FROM active_patient_cache_activity a
        JOIN patients p ON p.id=a.patient_id AND p.owner_uid=a.owner_uid
          AND p.clinic_id=a.clinic_id AND p._deleted=0
        WHERE a.owner_uid=? AND a.clinic_id=? AND a.patient_id=? AND a.generation=?
        AND a.last_mutation_ms>0 LIMIT 1''',[owner,clinic,patient,generation])!=null;
    } catch (_) {return false;}
  }
}

/// SQLite's total_changes detects writes on this connection (even ones later
/// reverted); data_version detects commits by a different connection. Missing
/// or malformed counters are unknown and must never certify a cleanup proof.
typedef IndependentWriteWitness=({int changes,int version});
IndependentWriteWitness? captureIndependentWriteWitness(LocalDb db) {
  try {
    final changes=db.queryFirst('SELECT total_changes() AS n')?['n'];
    final version=db.queryFirst('PRAGMA data_version')?['data_version'];
    return changes is int && changes>=0 && version is int && version>0
      ? (changes:changes,version:version) : null;
  } catch (_) {return null;}
}
