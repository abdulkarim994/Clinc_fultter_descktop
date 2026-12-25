/// Defense in depth for legacy local treasury details. A merged JSON payload
/// can overwrite its displayed clinic_id, so authorize candidate identities
/// against the real SQLite column, not a parsed historical label.
library;

import '../../data/db/local_db.dart';

bool treasuryRowInClinics(Map<String,Object?> row,Set<String> allowed) {
  final id=row['clinic_id'];
  final label=row['clinic'];
  return id is String && allowed.contains(id) &&
      (label==null || label=='' || label==id);
}

/// Only exact IDs already selected by the month/debt-reference query are
/// checked, using an indexed local primary-key lookup in bounded batches.
/// Never load another month's ledger or return a conflicting payload.
List<Map<String,Object?>> treasuryStoredScopeRows(
  LocalDb db,String entity,List<Map<String,Object?>> rows,Set<String>? allowed,
) {
  if(allowed==null) return rows;
  const supported={'records','prosthetics','debts'};
  final owner=db.getOwnerUid();
  if(allowed.isEmpty || !supported.contains(entity) || owner==null || owner.isEmpty) {
    return const [];
  }
  final candidates=rows.where((r)=>treasuryRowInClinics(r,allowed)).toList();
  final ids={for(final r in candidates)
    if(r['id'] is String && (r['id'] as String).isNotEmpty) r['id'] as String}.toList();
  final verified=<String,String>{};
  try {
    for(var i=0;i<ids.length;i+=200) {
      final end=i+200<ids.length?i+200:ids.length;
      final batch=ids.sublist(i,end);
      final marks=List.filled(batch.length,'?').join(',');
      for(final r in db.query(
        'SELECT id,clinic_id FROM $entity WHERE _deleted=0 AND id IN ($marks) AND owner_uid=?',
        [...batch,owner],
      )) {
        final clinic=r['clinic_id'];
        if(r['id'] is String && clinic is String && allowed.contains(clinic)) {
          verified[r['id'] as String]=clinic;
        }
      }
    }
  } catch (_) {
    return const [];
  }
  return [for(final r in candidates)
    if(r['id'] is String && verified[r['id'] as String]==r['clinic_id']) r];
}
