/// Read-only request/response adapter for the bounded server revision proof.
/// No automatic cleanup caller exists yet; a successful response alone cannot
/// prove complete local inventory, safe restoration, or absence of local edits.
library;

import 'selective_cache_policy.dart';

const selectiveCacheProofRpc = 'selective_cache_revision_proof';
const selectiveCacheProofMaxRows = 100;
const _proofEntities = {'patients', 'records', 'prosthetics', 'appointments'};

/// No fallback to legacy row fetches, cached results, or inferred owner fields.
Future<List<CacheRowRevision>?> requestSelectiveCacheProof({
  required String owner,
  required String clinic,
  required List<CacheRowRevision> rows,
  required Future<Object?> Function(String, Map<String, Object?>) rpc,
}) async {
  if (owner.trim().isEmpty ||
      clinic.trim().isEmpty ||
      clinic.length > 256 ||
      rows.isEmpty ||
      rows.length > selectiveCacheProofMaxRows) {
    return null;
  }

  final expected = <(String, String)>{};
  for (final row in rows) {
    if (row.owner != owner ||
        row.clinic != clinic ||
        row.id.trim().isEmpty ||
        row.id.length > 256 ||
        !_proofEntities.contains(row.entity) ||
        !expected.add((row.entity, row.id))) {
      return null;
    }
  }

  final raw = await rpc(selectiveCacheProofRpc, {
    'p_owner': owner,
    'p_clinic': clinic,
    'p_rows': [
      for (final row in rows) {'entity': row.entity, 'id': row.id},
    ],
  });
  if (raw is! List || raw.length != expected.length) return null;
  final proofs = <CacheRowRevision>[];
  for (final item in raw) {
    if (item is! Map ||
        item.length != 7 ||
        item['owner_uid'] != owner ||
        item['clinic_id'] != clinic ||
        item['entity'] is! String ||
        item['id'] is! String ||
        item['server_seq'] is! int ||
        item['server_seq'] <= 0 ||
        item['_hlc'] is! String ||
        (item['_hlc'] as String).trim().isEmpty ||
        item['_deleted'] != false) {
      return null;
    }
    final entity = item['entity'] as String;
    final id = item['id'] as String;
    if (!expected.remove((entity, id))) return null;
    proofs.add((
      owner: owner,
      clinic: clinic,
      entity: entity,
      id: id,
      serverSeq: item['server_seq'] as int,
      hlc: item['_hlc'] as String,
      deleted: false,
    ));
  }
  return expected.isEmpty ? List.unmodifiable(proofs) : null;
}
