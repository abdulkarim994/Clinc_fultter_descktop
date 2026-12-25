/// Independent encrypted server-confirmed display projection, never a sync
/// entity or mutation target. No raw notes, attachment or debt payloads.
library;
import 'dart:convert';
import '../db/local_db.dart';
import 'transport.dart';

typedef AppointmentSnapshotScope = ({String owner,String clinic,String patient,String generation});
List<Object?> appointmentSnapshotArgs(AppointmentSnapshotScope scope) =>
    [scope.owner,scope.clinic,scope.patient,scope.generation];
const appointmentSnapshotWhere = 'owner_uid=? AND clinic_id=? AND patient_id=? AND generation=?';

bool appointmentSnapshotScopeCurrent(LocalDb db, AppointmentSnapshotScope scope) =>
    db.keyed && db.getOwnerUid()==scope.owner &&
    db.queryFirst('''SELECT 1 FROM active_patient_cache_activity a
      JOIN patients p ON p.id=a.patient_id AND p.owner_uid=a.owner_uid
        AND p.clinic_id=a.clinic_id AND p._deleted=0
      WHERE a.owner_uid=? AND a.clinic_id=? AND a.patient_id=? AND a.generation=?
        AND a.last_mutation_ms>0 LIMIT 1''',appointmentSnapshotArgs(scope)) != null;
bool appointmentSnapshotSuppressed(LocalDb db, AppointmentSnapshotScope scope) =>
    db.queryFirst('SELECT 1 FROM active_patient_appointment_suppressed WHERE $appointmentSnapshotWhere',
        appointmentSnapshotArgs(scope)) != null;

/// True means independent namespace consumed the authenticated wire row
/// (including suppressed generations). False means an existing canonical row
/// must take the established merge path. Caller holds sparse pull transaction.
bool consumeIndependentAppointment(LocalDb db, AppointmentSnapshotScope scope,
    PullRow remote) {
  if (remote.entity!='appointments') return false;
  if (!db.isInTransaction || !appointmentSnapshotScopeCurrent(db,scope) ||
      remote.payload['patient_id']!=scope.patient || remote.clinicId!=scope.clinic ||
      (remote.payload['clinic_id']!=null && remote.payload['clinic_id']!=scope.clinic) ||
      (remote.payload['clinic']!=null && remote.payload['clinic']!='' && remote.payload['clinic']!=scope.clinic) ||
      (remote.payload['owner_uid']!=null && remote.payload['owner_uid']!=scope.owner) ||
      remote.id.isEmpty || utf8.encode(remote.id).length>256 || remote.serverSeq<=0 ||
      remote.hlc==null || remote.hlc!.trim().isEmpty) {
    throw StateError('Independent appointment scope unavailable');
  }
  if (db.queryFirst('SELECT 1 FROM appointments WHERE id=?',[remote.id])!=null) return false;
  if (appointmentSnapshotSuppressed(db,scope)) return true;
  final args=appointmentSnapshotArgs(scope);
  final previous=db.queryFirst('''SELECT clinic_id,patient_id,generation,server_seq,hlc,deleted
    FROM active_patient_appointment_snapshot WHERE owner_uid=? AND row_id=? LIMIT 1''',
      [scope.owner,remote.id]);
  if (previous!=null) {
    if (previous['clinic_id']!=scope.clinic || previous['patient_id']!=scope.patient ||
        previous['generation']!=scope.generation) {
      throw StateError('Independent appointment scope changed');
    }
    final seq=previous['server_seq'] as int;
    if (seq>remote.serverSeq) return true;
    if (seq==remote.serverSeq) {
      if (previous['hlc']!=remote.hlc || previous['deleted']!=(remote.deleted?1:0)) {
        throw StateError('Independent appointment revision mismatch');
      }
      return true;
    }
  }
  String? display(String key) {
    if (remote.deleted) return null;
    final value=remote.payload[key];
    if (value==null) return null;
    if (value is! String || utf8.encode(value).length>4096) {
      throw StateError('Independent appointment display field invalid');
    }
    return value;
  }
  db.execute('''INSERT INTO active_patient_appointment_snapshot
    (owner_uid,clinic_id,patient_id,generation,row_id,server_seq,hlc,deleted,date,time,service,status)
    VALUES(?,?,?,?,?,?,?,?,?,?,?,?)
    ON CONFLICT(owner_uid,clinic_id,patient_id,generation,row_id) DO UPDATE SET
      server_seq=excluded.server_seq,hlc=excluded.hlc,deleted=excluded.deleted,
      date=excluded.date,time=excluded.time,service=excluded.service,status=excluded.status
  ''',[...args,remote.id,remote.serverSeq,remote.hlc,remote.deleted?1:0,
    display('date'),display('time'),display('service'),display('status')]);
  return true;
}
