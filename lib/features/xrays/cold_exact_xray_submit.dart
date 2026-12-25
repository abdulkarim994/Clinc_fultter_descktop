import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;

import '../../data/audit/audit_trail.dart' show recordAudit;
import '../../data/cloud/patient_appointment_preflight.dart';
import '../../data/cloud/patient_visit_view.dart';
import '../../data/db/active_patient_cache.dart';
import '../../data/db/local_db.dart';
import '../../data/sync/conflict.dart' show mergeRemoteRow;
import '../../data/sync/context.dart';
import '../../data/sync/independent_runtime_fence.dart';
import '../../data/sync/pull.dart' show reconstruct;
import '../../data/sync/transport.dart';
import 'storage_meter.dart';
import 'xray_store.dart';

class ColdExactXrayIntent {
  const ColdExactXrayIntent({
    required this.mutationId,
    required this.actorId,
    required this.patientId,
    required this.clinicId,
    required this.fileName,
  });
  final String mutationId, actorId, patientId, clinicId, fileName;

  String get temporaryKey => 'xray/$actorId/qa-exact/$mutationId.jpg';

  void validate() {
    if (!RegExp(r'^[a-z0-9][a-z0-9-]{15,37}$').hasMatch(mutationId) ||
        !RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(actorId) ||
        patientId.trim().isEmpty || patientId.trim() != patientId ||
        clinicId.trim().isEmpty || clinicId.trim() != clinicId ||
        fileName.trim().isEmpty || fileName.length > 255) {
      throw const FormatException('Invalid exact X-ray intent');
    }
  }
}

class ColdExactXrayCommit {
  const ColdExactXrayCommit(this.temporaryKey, {required this.alreadySaved});
  final String temporaryKey;
  final bool alreadySaved;
  bool get serverConfirmed => false;
}

/// Actual-save only. The image is prepared in memory off the UI isolate;
/// exact registry proof, local owner/clinic permission and cached storage
/// quota are checked before creating the pending original. The ordinary
/// verified X-ray upload pipeline retains the exact patient_id when it later
/// remaps the temporary key. No historical files or records are downloaded.
Future<ColdExactXrayCommit> submitColdExactXray({
  required SyncContext context,
  required XrayStore store,
  required StorageMeter meter,
  required ColdExactXrayIntent intent,
  required Uint8List bytes,
  required bool Function() mayCommitNow,
  required PatientSearchCancellation cancellation,
}) async {
  intent.validate();
  if (bytes.isEmpty || bytes.length > maxXrayFileSizeMb * 1024 * 1024) {
    throw const FormatException('Invalid X-ray image size');
  }
  final db = context.db;
  final maintenanceWork=IndependentMaintenanceRuntime.of(db).beginActivity();
  try {
  bool current() => !context.isStaleEpoch &&
      !cancellation.isCancelled && db.getOwnerUid() == intent.actorId &&
      store.uid == intent.actorId && identical(store.repos.db, db) &&
      mayCommitNow();
  void requireCurrent() {
    if (!current()) throw StateError('Exact X-ray scope changed');
  }
  requireCurrent();
  final selected = Uint8List.fromList(bytes);
  final rawDigest = sha256.convert(selected).toString();
  final id = intent.temporaryKey;
  final receiptKey = 'qa.exact.xray.receipt.v1.${jsonEncode([intent.actorId, intent.mutationId])}';
  final receiptValue = jsonEncode({
    'patient': intent.patientId,
    'clinic': intent.clinicId,
    'key': id,
    'digest': rawDigest,
    'fileName': intent.fileName,
  });
  ColdExactXrayCommit? prior() {
    final row = db.queryFirst(
      'SELECT value,user_id FROM sync_meta WHERE key=?', [receiptKey],
    );
    if (row == null) return null;
    if (row['user_id'] != intent.actorId || row['value'] != receiptValue) {
      throw StateError('X-ray operation already used');
    }
    // A successful upload may already have replaced the temporary row. The
    // transaction receipt is proof of local creation, not server confirmation.
    return ColdExactXrayCommit(id, alreadySaved: true);
  }
  final previous = prior();
  if (previous != null) return previous;
  if (!context.isOnline()) {
    throw StateError('Online exact registry verification required');
  }
  final transport = context.transport;
  if (transport is! PatientAppointmentPreflightTransport) {
    throw UnsupportedError('Exact registry verification unavailable');
  }
  final proof = await fetchPatientViewWithRetry<PatientAppointmentRegistryProof>(
    cancellation: cancellation, isCurrent: current,
    fetch: (request) => (transport as PatientAppointmentPreflightTransport).fetchPatientAppointmentRegistry(
      actorId: intent.actorId, patientId: intent.patientId,
      clinicId: intent.clinicId, cancellation: request,
    ),
  );
  requireCurrent();
  if (proof == null || proof.actorId != intent.actorId ||
      proof.clinicId != intent.clinicId || proof.row.entity != 'patients' ||
      proof.row.id != intent.patientId || proof.row.deleted ||
      proof.row.clinicId != intent.clinicId) {
    throw StateError('Exact X-ray registry proof mismatch');
  }
  final image = await store.prepareExactXray(selected);
  requireCurrent();
  if (image.full.length > 5 * 1024 * 1024 ||
      !meter.check(image.full.length).allowed) {
    throw StateError('Storage quota unavailable');
  }
  // Recheck the same stable intent after asynchronous preparation.
  final duplicate = prior();
  if (duplicate != null) return duplicate;
  return store.withNewExactImage(id, image, () => db.transaction(() {
    requireCurrent();
    if (!meter.check(image.full.length).allowed || prior() != null) {
      throw StateError('Storage or receipt changed before exact image save');
    }
    Row? raw(String table, String key) => db.queryFirst(
        'SELECT * FROM $table WHERE id=? LIMIT 1', [key]);
    final server = proof.row;
    bool verified(Row row) => row['owner_uid'] == intent.actorId &&
        row['clinic_id'] == intent.clinicId && row['_dirty'] == 0 &&
        row['_deleted'] == 0 && row['_hlc'] == server.hlc &&
        row['server_seq'] == server.serverSeq;
    final local = raw('patients', intent.patientId);
    if (local != null && !verified(local)) {
      throw StateError('Local registry changed before exact image save');
    }
    if (local == null) {
      mergeRemoteRow(context, 'patients',
          reconstruct(server)..['owner_uid'] = intent.actorId);
    }
    final registry = raw('patients', intent.patientId);
    if (registry == null || !verified(registry)) {
      throw StateError('Verified registry unavailable');
    }
    final name = '${parseRowDataInPlace(registry)['name'] ?? ''}';
    if (name.trim().isEmpty || name != server.payload['name']) {
      throw StateError('Verified registry identity changed');
    }
    if (raw('xrays', id) != null) throw StateError('Image id collision');
    context.repos.xrays.addXray(
      name, id,
      thumbnailData: image.thumbDataUrl,
      clinicId: intent.clinicId, patientId: intent.patientId,
      bytes: image.full.length, checksum: image.checksum,
      name: xrayDisplayName(intent.fileName),
    );
    final row = raw('xrays', id);
    if (row == null || row['owner_uid'] != intent.actorId ||
        row['patient_id'] != intent.patientId || row['clinic_id'] != intent.clinicId ||
        row['_dirty'] != 1 || row['_deleted'] != 0 ||
        row['upload_status'] != 'pending' || row['checksum'] != image.checksum ||
        !ActivePatientCache(db).isActive(
            clinicId: intent.clinicId, patientId: intent.patientId)) {
      throw StateError('Exact pending image was not committed safely');
    }
    int audits() => db.queryFirst(
      "SELECT count(*) AS n FROM audit_events WHERE actor_uid=? "
      "AND entity='xrays' AND entity_id=? AND action='xray.add'",
      [intent.actorId, id],
    )?['n'] as int? ?? 0;
    final before = audits();
    recordAudit(db, action: 'xray.add', entity: 'xrays', entityId: id,
        detail: {'bytes': image.full.length});
    if (audits() != before + 1) throw StateError('Exact image audit missing');
    db.execute('INSERT INTO sync_meta(key,value,user_id) VALUES (?,?,?)',
        [receiptKey, receiptValue, intent.actorId]);
    requireCurrent();
    return ColdExactXrayCommit(id, alreadySaved: false);
  }));
  } finally {
    maintenanceWork.close();
  }
}
