/// Evidence of local materialization by exact sparse hydration, not of
/// server restoration or eligibility for deletion. The database triggers
/// revoke evidence on any other write, including direct SQL/worker writes.
library;

import '../db/active_patient_cache.dart';
import '../db/local_db.dart';
import 'transport.dart';

/// Only independently proof-supported, exact linked child entities may be
/// tracked. Registry rows are shared across clinics; debts, attachments and
/// queue rows have additional dependency/coverage requirements and cannot
/// acquire this evidence.
const sparseProvenanceEntities = {'records', 'prosthetics', 'appointments'};

/// No entity/table names from outside this fixed allowlist enter SQL.
const _scopeEntities = {
  ...sparseProvenanceEntities, 'patients', 'debts', 'xrays', 'queue_patients',
};

/// Run a scoped row merge inside the caller's transaction and add evidence
/// only for an absent row inserted by this exact scope, or a row already
/// proven to originate from the SAME generation with a matching revision.
/// Any other preexisting row (even clean and acknowledged) stays canonical.
/// No medical or financial payload is stored in the evidence table.
void mergeWithSparseProvenance(
  LocalDb db, {
  required String owner,
  required String clinic,
  required String patientId,
  required String generation,
  required PullRow remote,
  required String Function() merge,
}) {
  if (!db.isInTransaction || db.getOwnerUid() != owner ||
      !_scopeEntities.contains(remote.entity)) {
    throw StateError('Invalid scoped materialization context');
  }
  final table = remote.entity;
  final tracksEvidence = sparseProvenanceEntities.contains(table);
  final columns = tracksEvidence
      ? 'id, owner_uid, patient_id, clinic_id, _dirty, _deleted, server_seq, _hlc'
      : 'id, owner_uid';
  Row? raw() => db.queryFirst(
    'SELECT $columns FROM $table WHERE id = ?', [remote.id],
  );
  final before = raw();
  final beforeOwner = before?['owner_uid'];
  // Never permit the existing global primary-key merge to overwrite a
  // foreign owner's row. Unowned legacy rows are not eligible for evidence.
  final incomingOwner = remote.payload['owner_uid'];
  if ((beforeOwner != null && beforeOwner != '' && beforeOwner != owner) ||
      (incomingOwner != null && incomingOwner != '' && incomingOwner != owner)) {
    throw StateError('Scoped row ownership mismatch');
  }
  if (!tracksEvidence) {
    merge();
    return;
  }

  final marker = ActivePatientCache(db).activity(
    clinicId: clinic, patientId: patientId,
  );
  final registry = db.queryFirst('''
    SELECT id, name FROM patients
    WHERE id = ? AND owner_uid = ? AND _deleted = 0
  ''', [patientId, owner]);
  final exact = marker?['generation'] == generation &&
      registry != null && registry['name'] != patientId &&
      remote.payload['patient_id'] == patientId &&
      remote.clinicId == clinic &&
      (remote.payload['clinic_id'] == null ||
          remote.payload['clinic_id'] == clinic) &&
      (remote.payload['clinic'] == null || remote.payload['clinic'] == '' ||
          remote.payload['clinic'] == clinic) &&
      remote.payload['patient_name'] != patientId &&
      remote.payload['name'] != patientId &&
      remote.hlc != null && remote.hlc!.trim().isNotEmpty &&
      remote.serverSeq > 0 && !remote.deleted;

  final previous = db.queryFirst('''
    SELECT * FROM active_patient_cache_provenance
    WHERE entity = ? AND row_id = ?
  ''', [table, remote.id]);

  bool cleanExact(Row? row) =>
      row != null && row['owner_uid'] == owner &&
      row['id'] == remote.id && row['patient_id'] == patientId &&
      row['clinic_id'] == clinic &&
      row['_dirty'] == 0 && row['_deleted'] == 0;

  final previouslyScoped = before != null && cleanExact(before) && previous != null &&
      previous['owner_uid'] == owner && previous['clinic_id'] == clinic &&
      previous['patient_id'] == patientId &&
      previous['generation'] == generation &&
      previous['server_seq'] == before['server_seq'] &&
      previous['hlc'] == before['_hlc'];
  final newlyMaterialized = before == null;
  final status = merge();

  // A noop write can leave an older marker untouched. Revoke it explicitly
  // if the scope/identity is no longer exact, or if the row was never ours.
  if (!exact || (!newlyMaterialized && !previouslyScoped)) {
    if (previous != null) _invalidate(db, table, remote.id);
    return;
  }
  final after = raw();
  final materialized =
      (newlyMaterialized && status == 'inserted') ||
      (previouslyScoped && (status == 'updated' || status == 'noop'));
  if (!materialized || after == null || !cleanExact(after) ||
      after['server_seq'] != remote.serverSeq ||
      after['_hlc'] != remote.hlc) {
    // A dirty/merged/local-newer row cannot certify this incoming revision.
    // Even an older no-op response revokes the evidence, conservatively.
    _invalidate(db, table, remote.id);
    return;
  }

  db.execute('''
    INSERT OR REPLACE INTO active_patient_cache_provenance
      (owner_uid, clinic_id, patient_id, generation,
       entity, row_id, server_seq, hlc)
    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
  ''', [owner, clinic, patientId, generation,
    table, remote.id, remote.serverSeq, remote.hlc]);
}

void _invalidate(LocalDb db, String table, String id) {
  db.execute('''
    DELETE FROM active_patient_cache_provenance
    WHERE entity = ? AND row_id = ?
  ''', [table, id]);
}
