/// Exact preview upload only. It never uses legacy patient names to find or
/// adopt cloud objects and never accepts an inconclusive remote response.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;

import '../../data/cloud/r2_client.dart';
import '../../data/db/local_db.dart';
import '../../data/license/clinic_access.dart';
import '../../data/repositories/repositories.dart';
import '../../data/sync/account_epoch.dart' show currentAccountEpoch;
import 'storage_meter.dart';
import 'xray_store.dart';

Future<bool> reconcileExactXray({
  required String id,
  required LocalDb db,
  required Repositories repos,
  required XrayStore store,
  required XrayRemote remote,
  required StorageMeter? meter,
  required void Function(String) markSuperseded,
  void Function(String, String, String)? remap,
}) async {
  final owner = db.getOwnerUid();
  final epoch = currentAccountEpoch;
  if (remote is! R2Client || owner == null || owner.isEmpty ||
      store.uid != owner) {
    return false;
  }
  final parts = id.split('/');
  if (parts.length != 4 || parts[0] != 'xray' ||
      parts[1] != owner || parts[2] != 'qa-exact' ||
      !RegExp(r'^[a-z0-9][a-z0-9-]{15,37}\.jpg$').hasMatch(parts[3])) {
    return false;
  }
  Row? row() => db.queryFirst('SELECT * FROM xrays WHERE id=?', [id]);
  final initial = row();
  if (initial == null) return false;
  final pid = initial['patient_id'];
  final clinic = initial['clinic_id'];
  final hlc = initial['_hlc'];
  if (pid is! String || pid.isEmpty || clinic is! String || clinic.isEmpty ||
      hlc is! String || hlc.isEmpty) {
    return false;
  }

  bool current() {
    try {
      final access = clinicAccessOf(db);
      final pending = row();
      return currentAccountEpoch == epoch && db.getOwnerUid() == owner &&
          !access.subscriptionExpired && !access.isReadonly(clinic) &&
          pending != null && pending['owner_uid'] == owner &&
          pending['patient_id'] == pid && pending['clinic_id'] == clinic &&
          pending['_deleted'] == 0 && pending['_hlc'] == hlc &&
          pending['upload_status'] == 'pending' && pending['server_seq'] == null &&
          pending['checksum'] == initial['checksum'] &&
          db.queryFirst('''
            SELECT 1 FROM patients WHERE id=? AND owner_uid=?
              AND clinic_id=? AND _deleted=0
          ''', [pid, owner, clinic]) != null;
    } catch (_) {
      return false;
    }
  }
  if (!current()) return false;
  String digest(Uint8List value) => sha256.convert(value).toString();
  final original = store.fileBytes(id);
  final thumb = store.localThumbnailBytes(id);
  final parsed = parseRowDataInPlace(Map<String, Object?>.from(initial));
  if (original == null || original.isEmpty || thumb == null || thumb.isEmpty ||
      original.length > 5 * 1024 * 1024 ||
      parsed['bytes'] != original.length ||
      initial['checksum'] != digest(original)) {
    return false;
  }
  final fullDigest = digest(original);
  final thumbDigest = digest(thumb);
  // No name is involved in this coordinate or its deduplication.
  final exactToken = jsonEncode(['qa-exact-xray-v1', clinic, pid]);
  final operation = parts[3].substring(0, parts[3].length - 4);
  final fileName = 'qa-exact-v1-$operation-$fullDigest.jpg';
  final rel = '${patientRef(exactToken)}/$fileName';
  final fullKey = '$owner/full/$rel';
  final thumbKey = '$owner/thumb/$rel';
  if (!await remote.supportsExactAppend(owner) || !current()) return false;

  Future<bool> ensureObject(Uint8List bytes, String hash, {
    required bool isThumb,
  }) async {
    bool matches(R2HeadResult result) => result.ok &&
        result.size == bytes.length && result.sha256 == hash;
    final prior = await remote.headObject(fullKey, thumb: isThumb);
    if (!current()) return false;
    if (matches(prior)) return true;
    // A conflicting or unknown object must never be overwritten.
    if (!prior.notFound || prior.ok) return false;
    if (meter != null && !meter.check(bytes.length).allowed) return false;
    await remote.putExactAppend(
      bytes: bytes, owner: owner, exactPatientToken: exactToken,
      fileName: fileName, expectedKey: isThumb ? thumbKey : fullKey,
      expectedSha256: hash, thumb: isThumb,
    );
    if (!current()) return false;
    // Both successful PUT and raced 412 require actual object proof.
    final confirmed = await remote.headObject(fullKey, thumb: isThumb);
    return current() && matches(confirmed);
  }
  if (!await ensureObject(original, fullDigest, isThumb: false) ||
      !current()) {
    return false;
  }
  meter?.addUpload(fullKey, original.length); // idempotent exact coordinate
  if (!await ensureObject(thumb, thumbDigest, isThumb: true) ||
      !current()) {
    return false;
  }

  // Keep the original pending pair until cloned copies and the atomic
  // pending->uploaded metadata transaction have completed. A process kill
  // before the commit leaves a recoverable pending pair under the old key.
  if (db.queryFirst('SELECT 1 FROM xrays WHERE id=?', [fullKey]) != null) {
    return false;
  }
  final oldFull = store.fileBytes(fullKey);
  final oldThumb = store.localThumbnailBytes(fullKey);
  if ((oldFull != null && digest(oldFull) != fullDigest) ||
      (oldThumb != null && digest(oldThumb) != thumbDigest)) {
    return false;
  }
  if (oldFull == null) store.writeFileBytes(fullKey, original);
  if (oldThumb == null) store.writeThumbBytes(fullKey, thumb);
  if (digest(store.fileBytes(fullKey) ?? Uint8List(0)) != fullDigest ||
      digest(store.localThumbnailBytes(fullKey) ?? Uint8List(0)) != thumbDigest) {
    return false;
  }
  db.transaction(() {
    if (!current() || db.queryFirst('SELECT 1 FROM xrays WHERE id=?', [fullKey]) != null) {
      throw StateError('Exact X-ray scope or final row changed');
    }
    repos.xrays.upsertLocal({
      'id': fullKey, 'patient_name': parsed['patient_name'],
      'file_key': fullKey, 'thumbnail_data': parsed['thumbnail_data'],
      'upload_status': 'uploaded', 'checksum': fullDigest,
      'created_at': parsed['created_at'], 'clinic_id': clinic,
      'patient_id': pid, 'bytes': original.length,
      if ('${parsed['name'] ?? ''}'.trim().isNotEmpty) 'name': parsed['name'],
    }, activatePatient: false);
    final finalRow = db.queryFirst('SELECT * FROM xrays WHERE id=?', [fullKey]);
    if (finalRow == null || finalRow['owner_uid'] != owner ||
        finalRow['clinic_id'] != clinic || finalRow['patient_id'] != pid ||
        finalRow['upload_status'] != 'uploaded' ||
        finalRow['_dirty'] != 1 || finalRow['checksum'] != fullDigest) {
      throw StateError('Exact X-ray final row failed verification');
    }
    // Internal upload remap is not a new clinical edit: do not renew the
    // patient's mutation retention clock as the queue is draining.
    // Temporary QA metadata never has a server acknowledgement. Retire it
    // locally without sending a meaningless cloud tombstone. A previously
    // acknowledged temporary row fails the current() fence and is retained
    // for explicit repair rather than silently hiding a remote record.
    repos.xrays.upsert({...parsed, '_deleted': 1, '_dirty': 0});

    final tombstone = row();
    if (tombstone == null || tombstone['_deleted'] != 1 ||
        tombstone['_dirty'] != 0 || tombstone['server_seq'] != null ||
        tombstone['owner_uid'] != owner) {
      throw StateError('Exact temporary image not retired');
    }
    markSuperseded(id);
  });
  // Keep both final copies and both temporary copies. SQL server metadata
  // acknowledgement is separate from R2 object acknowledgement; no cleanup
  // is authorized here. A later exact verified cleanup may reclaim duplicates.
  try {
    remap?.call(id, fullKey, '${parsed['patient_name'] ?? ''}');
  } catch (_) {/* projection notification only */}
  return true;
}
