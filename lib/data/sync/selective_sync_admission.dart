/// Session-scoped admission for the selective owner preview. Merely having a
/// new client/SQL function is not permission to use sparse replication.
library;

import '../db/local_db.dart';
import 'pull.dart' show cursorKey, pullResumeKey;
import 'appointment_note_cas_queue.dart' show appointmentCasPrefix;
import 'review_note_protection.dart' show hasUnresolvedReviewNotes;

const selectiveOwnerPreviewContract = 'owner_single_clinic_preview_v1';
const _markerPrefix = 'sync.selective.admission.v1.';

enum SelectiveSyncMode { undecided, legacy, sparse, blocked }

class SelectiveServerCapability {
  const SelectiveServerCapability({
    required this.ownerUid,
    required this.supported,
    this.serverVerified = true,
  });
  final String ownerUid;
  final bool supported;
  /// A synthesized compatibility response from a missing RPC is not a
  /// verified policy denial, or a diagnostic capability proof.
  final bool serverVerified;
}

abstract interface class SelectiveSyncCapabilityTransport {
  Future<SelectiveServerCapability> selectiveSyncCapability(String ownerUid);
}

class SelectiveSessionAdmission {
  const SelectiveSessionAdmission({
    required this.ownerUid,
    required this.epoch,
    required this.mode,
  });
  final String ownerUid;
  final int epoch;
  final SelectiveSyncMode mode;

  bool applies(String? owner, int currentEpoch) =>
      owner == ownerUid && epoch == currentEpoch;
}

String _marker(String owner) => '$_markerPrefix$owner';

bool hasPriorSelectiveAdmission(LocalDb db, String owner) {
  // Explicitly distinguish absence from a corrupt proof. Any prior marker
  // prohibits automatic global fallback; only the exact contract admits.
  return db.queryFirst('SELECT value FROM sync_meta WHERE key = ?',
      [_marker(owner)]) != null;
}

bool _validPriorAdmission(LocalDb db, String owner) {
  final marker = db.queryFirst(
      'SELECT value,user_id FROM sync_meta WHERE key = ?', [_marker(owner)]);
  return marker?['value'] == selectiveOwnerPreviewContract &&
      marker?['user_id'] == owner;
}

bool _newReplica(LocalDb db, bool Function() pendingClean) {
  if (hasUnresolvedReviewNotes(db)) return false;
  // A positive/global/partially drained legacy cursor and any pre-existing
  // canonical rows indicate an installed replica requiring a real migration
  // plan, not a covert mode switch. Retain the established legacy path.
  if (db.queryFirst(
      'SELECT 1 FROM sync_meta WHERE key IN (?,?,?) LIMIT 1',
      [cursorKey, pullResumeKey, 'sync.window.floor.v1']) != null) {
    return false;
  }
  for (final table in const [
    'patients', 'records', 'prosthetics', 'debts', 'appointments',
    'xrays', 'queue_patients', 'employees', 'expenses',
    'active_patient_cache_activity', 'active_patient_cache_provenance',
    'active_patient_appointment_snapshot', 'active_patient_appointment_suppressed',
  ]) {
    if (db.queryFirst('SELECT 1 FROM $table LIMIT 1') != null) return false;
  }
  if (db.queryFirst("SELECT 1 FROM settings WHERE id = 'app.config' OR _dirty = 1 LIMIT 1") != null ||
      db.queryFirst('SELECT 1 FROM sync_queue LIMIT 1') != null ||
      db.queryFirst("SELECT 1 FROM pending_uploads WHERE IFNULL(status,'pending') NOT IN ('done','uploaded') LIMIT 1") != null ||
      db.queryFirst(
        "SELECT 1 FROM sync_meta WHERE key LIKE ? OR "
        "((key LIKE 'xray.upload.attempt.%' OR key LIKE 'xray.upload.reserved.%' "
        "OR key='dental_xray_pending_deletes' OR key='sync.quarantine') "
        "AND COALESCE(value,'') NOT IN ('','null','[]')) LIMIT 1",
        ['$appointmentCasPrefix%']) != null) {
    return false;
  }
  return pendingClean();
}

/// Only explicit positive server enrollment can admit a fresh, clean device.
/// A definitive unsupported account/older server retains its legacy path.
/// A failed request or an already-selective device whose enrollment is no
/// longer valid must fail closed, not unexpectedly pull a whole account.
/// No canonical row, global cursor, pending intent or attachment is modified.
Future<SelectiveSyncMode> negotiateSelectiveSync({
  required LocalDb db,
  required String ownerUid,
  required SelectiveSyncCapabilityTransport transport,
  required bool Function() isCurrent,
  required bool Function() pendingClean,
  bool clientReady = true,
  Duration timeout = const Duration(seconds: 12),
}) async {
  bool current() => ownerUid.isNotEmpty &&
      db.getOwnerUid() == ownerUid && isCurrent();
  if (!current()) return SelectiveSyncMode.blocked;
  try {
    final prior = hasPriorSelectiveAdmission(db, ownerUid);
    if (prior && (!_validPriorAdmission(db, ownerUid) ||
        db.queryFirst('SELECT 1 FROM sync_meta WHERE key = ?', [cursorKey]) != null)) {
      return SelectiveSyncMode.blocked;
    }
    if (!prior && !_newReplica(db, pendingClean)) {
      return SelectiveSyncMode.legacy;
    }
    final response = await transport.selectiveSyncCapability(ownerUid)
        .timeout(timeout);
    if (!current() || response.ownerUid != ownerUid ||
        (response.supported && !response.serverVerified)) {
      return SelectiveSyncMode.blocked;
    }
    if (!response.supported) {
      return prior ? SelectiveSyncMode.blocked : SelectiveSyncMode.legacy;
    }
    if (!clientReady) return SelectiveSyncMode.blocked;
    // The read-only handshake may finish after local work appeared. Recheck
    // inside the same synchronous write transaction that publishes admission.
    return db.transaction(() {
      if (!current()) return SelectiveSyncMode.blocked;
      if (!prior && !_newReplica(db, pendingClean)) {
        return SelectiveSyncMode.legacy;
      }
      db.execute(
        'INSERT OR REPLACE INTO sync_meta(key,value,user_id,updated_at) '
        "VALUES (?,?,?,datetime('now'))",
        [_marker(ownerUid), selectiveOwnerPreviewContract, ownerUid],
      );
      return SelectiveSyncMode.sparse;
    });
  } catch (_) {
    return SelectiveSyncMode.blocked;
  }
}
