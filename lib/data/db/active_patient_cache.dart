import 'dart:convert';

import 'local_db.dart';

/// Local-only activity tracking. A marker is not proof that a profile has
/// been fully hydrated or synchronized; eviction must independently verify
/// every row/version and all outstanding changes.
class ActivePatientCache {
  ActivePatientCache(this.db);
  final LocalDb db;

  static const patientTables = {
    'patients', 'records', 'debts', 'appointments', 'xrays', 'prosthetics',
  };

  static String _text(Object? value) => '${value ?? ''}'.trim();

  /// Only call after an actual domain mutation within its database transaction.
  /// Ambiguous/missing clinic scope is recorded separately: never use it as
  /// authorization to read or evict data from a different clinic.
  void recordMutation({
    required String clinicId,
    required String patientId,
    required int atMs,
  }) {
    final owner = db.getOwnerUid();
    final patient = patientId.trim();
    if (owner == null || owner.isEmpty || patient.isEmpty || atMs <= 0) return;
    if (!db.isInTransaction) {
      throw StateError('Patient activity must accompany the mutation transaction');
    }
    final clinic = clinicId.trim();
    final suppression = db.queryFirst('''
      SELECT a.generation FROM active_patient_cache_activity a
      JOIN active_patient_appointment_suppressed s
        ON s.owner_uid=a.owner_uid AND s.clinic_id=a.clinic_id
        AND s.patient_id=a.patient_id AND s.generation=a.generation
      WHERE a.owner_uid=? AND a.clinic_id=? AND a.patient_id=?
    ''', [owner, clinic, patient]);
    if (suppression != null) {
      final prior = suppression['generation'] as String;
      final cursor = 'sync.sparse.v1.${jsonEncode([owner, clinic, patient, prior])}.cursor';
      // Real mutation rotates the old suppressed generation before save.
      db.execute('''UPDATE active_patient_cache_activity
        SET generation=lower(hex(randomblob(16)))
        WHERE owner_uid=? AND clinic_id=? AND patient_id=? AND generation=?
      ''',[owner,clinic,patient,prior]);
      db.execute('DELETE FROM sync_meta WHERE key IN (?,?)',[cursor,'$cursor.resume']);
      db.execute('''DELETE FROM active_patient_appointment_suppressed
        WHERE owner_uid=? AND clinic_id=? AND patient_id=? AND generation=?
      ''',[owner,clinic,patient,prior]);
    }
    db.execute('''
      INSERT INTO active_patient_cache_activity
        (owner_uid, clinic_id, patient_id, last_mutation_ms, generation)
      VALUES (?, ?, ?, ?, lower(hex(randomblob(16))))
      ON CONFLICT(owner_uid, clinic_id, patient_id) DO UPDATE SET
        last_mutation_ms = MAX(last_mutation_ms, excluded.last_mutation_ms)
    ''', [owner, clinicId.trim(), patient, atMs]);
  }

  /// The committed row is the only source of identity. No loose name search:
  /// linked legacy patient_id may be a name, but cannot authorize eviction.
  void recordRowMutation(String table, Row row, int atMs) {
    if (!patientTables.contains(table)) return;
    final owner = db.getOwnerUid();
    if (owner == null || _text(row['owner_uid']) != owner) return;
    final pid = _text(row['patient_id']);
    final clinic = _text(row['clinic_id']).isNotEmpty
        ? _text(row['clinic_id'])
        : _text(row['clinic']);
    // For registry rows the primary id is authoritative. Legacy patient_id
    // fields may be aliases distinct from the actual registry primary key.
    final patient = table == 'patients' ? _text(row['id']) : pid;
    recordMutation(clinicId: clinic, patientId: patient, atMs: atMs);
  }

  /// A read never activates a patient. The timestamp is only retained for an
  /// already-active, exact owner/clinic/patient identity, without extending
  /// the mutation-based retention period.
  void recordView({
    required String clinicId,
    required String patientId,
    int? atMs,
  }) {
    final owner = db.getOwnerUid();
    if (owner == null || owner.isEmpty || patientId.trim().isEmpty) return;
    final now = atMs ?? DateTime.now().millisecondsSinceEpoch;
    if (now <= 0) return;
    db.execute('''
      UPDATE active_patient_cache_activity
      SET last_view_ms = MAX(COALESCE(last_view_ms, 0), ?)
      WHERE owner_uid = ? AND clinic_id = ? AND patient_id = ?
    ''', [now, owner, clinicId.trim(), patientId.trim()]);
  }

  Row? activity({required String clinicId, required String patientId}) {
    final owner = db.getOwnerUid();
    if (owner == null || owner.isEmpty || patientId.trim().isEmpty) return null;
    return db.queryFirst('''
      SELECT last_mutation_ms, last_view_ms, generation
      FROM active_patient_cache_activity
      WHERE owner_uid = ? AND clinic_id = ? AND patient_id = ?
    ''', [owner, clinicId.trim(), patientId.trim()]);
  }

  /// Enumerate only explicitly activated markers of the current owner.
  List<Row> listActive() {
    final owner = db.getOwnerUid();
    if (owner == null || owner.isEmpty) return const [];
    return db.query('''
      SELECT clinic_id, patient_id, last_mutation_ms, last_view_ms, generation
      FROM active_patient_cache_activity
      WHERE owner_uid = ? AND last_mutation_ms > 0
      ORDER BY last_mutation_ms DESC
    ''', [owner]);
  }

  /// Activity only, not a completeness/version guarantee.
  bool isActive({required String clinicId, required String patientId}) =>
      activity(clinicId: clinicId, patientId: patientId) != null;
}
