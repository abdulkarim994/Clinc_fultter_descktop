import '../../core/locked_services.dart' show kReviewService;
import '../../core/utils/js_compat.dart' show jsTruthy;
import '../../data/cloud/patient_appointment_preflight.dart';
import '../../data/cloud/patient_visit_view.dart';
import '../../data/db/active_patient_cache.dart';
import '../../data/db/local_db.dart';
import '../../data/sync/conflict.dart' show mergeRemoteRow;
import '../../data/sync/context.dart';
import '../../data/sync/independent_runtime_fence.dart';
import '../../data/sync/pull.dart' show reconstruct;
import '../../data/sync/transport.dart';
import 'record_saver.dart';

/// QA-only, exact-owner append of today's zero-cost review. No payment,
/// analysis, debt, historical date, image, treatment plan or report can enter
/// this interface. Generate entryId once on confirmed save and reuse on retry.
class ColdReviewIntent {
  const ColdReviewIntent({
    required this.entryId,
    required this.patientId,
    required this.clinicId,
    required this.actorId,
    required this.date,
    this.notes = '',
  });

  final String entryId;
  final String patientId;
  final String clinicId;
  final String actorId;
  final String date;
  final String notes;

  void validate() {
    bool exact(String value) => value.isNotEmpty && value == value.trim();
    if (!exact(entryId) || entryId.length > 128 ||
        !exact(patientId) || !exact(clinicId) || !exact(actorId) ||
        !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(date) ||
        notes.length > 2000 || notes != notes.trim()) {
      throw const FormatException('Invalid cold documentation intent');
    }
  }
}

enum ColdReviewCommitStatus { committedLocally, alreadyCommittedLocally }

class ColdReviewCommit {
  const ColdReviewCommit(this.entryId, this.status);
  final String entryId;
  final ColdReviewCommitStatus status;
  bool get serverConfirmed => false;
}

String _text(Object? value) => '${value ?? ''}';

/// Actual-save boundary, never form-open. Caller supplies live owner, staff
/// records.add, license, and configured writable-clinic permission checks.
/// The preflight endpoint is the existing owner-only immutable registry read;
/// no appointment is created and no history is fetched by that endpoint.
Future<ColdReviewCommit> submitColdReview({
  required SyncContext context,
  required ColdReviewIntent intent,
  required bool Function() mayCommitNow,
  required PatientSearchCancellation cancellation,
  required Map<String, Object?> Function() currentConfig,
  DateTime Function()? now,
}) async {
  intent.validate();
  final db = context.db;
  final maintenanceWork=IndependentMaintenanceRuntime.of(db).beginActivity();
  try {
  bool current() => !context.isStaleEpoch &&
      !cancellation.isCancelled &&
      db.getOwnerUid() == intent.actorId &&
      mayCommitNow();

  void requireCurrent() {
    if (!current()) throw StateError('Review scope or permission changed');
  }

  Row? raw(String table, String id) =>
      db.queryFirst('SELECT * FROM $table WHERE id=? LIMIT 1', [id]);

  int auditCount() {
    final result = db.queryFirst(
      "SELECT count(*) AS n FROM audit_events WHERE actor_uid=? "
      "AND entity='records' AND entity_id=? AND action='record.add'",
      [intent.actorId, intent.entryId],
    );
    return result?['n'] as int? ?? 0;
  }

  bool active() => ActivePatientCache(db).isActive(
      clinicId: intent.clinicId, patientId: intent.patientId);

  bool matchesReview(Row row) {
    if (_text(row['owner_uid']) != intent.actorId ||
        jsTruthy(row['_deleted']) ||
        _text(row['clinic_id']) != intent.clinicId ||
        _text(row['patient_id']) != intent.patientId) {
      return false;
    }
    final parsed = parseRowDataInPlace(Map<String, Object?>.from(row));
    final amount = parsed['amount'];
    return amount is num && amount == 0 &&
        _text(parsed['service']) == kReviewService &&
        _text(parsed['date']) == intent.date &&
        _text(parsed['notes']) == intent.notes &&
        _text(parsed['payment']).isEmpty &&
        _text(parsed['incomeDate']).isEmpty &&
        !jsTruthy(parsed['isDebt']) && !jsTruthy(parsed['isPros']) &&
        !jsTruthy(parsed['isAnalysis']) && !jsTruthy(parsed['isDebtPayment']) &&
        _text(parsed['debtId']).isEmpty;
  }

  ColdReviewCommit? previouslyCommitted() {
    final existing = raw('records', intent.entryId);
    if (existing == null) return null;
    if (!matchesReview(existing) || !active() || auditCount() != 1) {
      throw StateError('Review id belongs to a different or unverifiable operation');
    }
    return ColdReviewCommit(
      intent.entryId, ColdReviewCommitStatus.alreadyCommittedLocally,
    );
  }

  void validateNewReview() {
    final date = (now ?? DateTime.now)();
    String two(int n) => n.toString().padLeft(2, '0');
    if (intent.date != '${date.year}-${two(date.month)}-${two(date.day)}') {
      throw StateError('Cold review supports today only');
    }
    // The ordinary workflow asks for confirmation on a closed day. Since this
    // minimal QA operation cannot prove the global close state, refuse a known
    // closed local day rather than silently bypass the established guard.
    if (context.repos.settings.get('dayclose:${intent.date}') is Map) {
      throw StateError('The local day is closed; use the normal record workflow');
    }
    final config = currentConfig();
    final clinics = config['clinics'];
    if (clinics is! List || !clinics.contains(intent.clinicId)) {
      throw StateError('Clinic is not configured for review');
    }
  }

  requireCurrent();
  final previous = previouslyCommitted();
  if (previous != null) return previous;
  validateNewReview();
  if (!context.isOnline()) {
    throw StateError('Online exact registry verification required for first save');
  }
  final transport = context.transport;
  if (transport is! PatientAppointmentPreflightTransport) {
    throw UnsupportedError('Exact registry verification unavailable');
  }

  final proof = await fetchPatientViewWithRetry<PatientAppointmentRegistryProof>(
    cancellation: cancellation,
    isCurrent: current,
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
    throw StateError('Review registry proof does not match scope');
  }

  return db.transaction(() {
    requireCurrent();
    final duplicate = previouslyCommitted();
    if (duplicate != null) return duplicate;
    validateNewReview();
    if (auditCount() != 0 ||
        raw('prosthetics', intent.entryId) != null ||
        raw('debts', intent.entryId) != null) {
      throw StateError('Review id already exists');
    }
    final server = proof.row;
    bool isVerifiedRegistry(Row row) =>
        _text(row['owner_uid']) == intent.actorId &&
        !jsTruthy(row['_deleted']) && !jsTruthy(row['_dirty']) &&
        _text(row['clinic_id']) == intent.clinicId &&
        _text(row['_hlc']) == server.hlc &&
        row['server_seq'] == server.serverSeq;

    final local = raw('patients', intent.patientId);
    if (local != null && !isVerifiedRegistry(local)) {
      // Do not overwrite even a clean-but-different revision or tombstone.
      throw StateError('Local registry has changed; review not saved');
    }
    if (local == null) {
      mergeRemoteRow(
        context, 'patients',
        reconstruct(server)..['owner_uid'] = intent.actorId,
      );
    }
    final stored = raw('patients', intent.patientId);
    if (stored == null || !isVerifiedRegistry(stored)) {
      throw StateError('Exact registry could not be verified locally');
    }
    final registry = parseRowDataInPlace(Map<String, Object?>.from(stored));
    final name = _text(registry['name']);
    final phone = _text(registry['phone']);
    final phone2 = registry['phone2'];
    if (name.trim().isEmpty || name != _text(server.payload['name']) ||
        phone != _text(server.payload['phone']) ||
        (phone2 != null && phone2 is! String) ||
        _text(phone2) != _text(server.payload['phone2'])) {
      throw StateError('Review registry identity differs from server row');
    }
    requireCurrent();
    final saved = saveNewRecord(
      context.repos, currentConfig(),
      SaveRecordInput(
        selectedPatientId: intent.patientId,
        name: name, phone: phone, phone2: _text(phone2),
        expectedFileCode: _text(registry['file_code']),
        date: intent.date, clinic: intent.clinicId,
        service: kReviewService, amount: 0, payment: '',
        notes: intent.notes,
      ),
      exactDocumentationEntryId: intent.entryId,
    );
    final record = raw('records', intent.entryId);
    final retainedRegistry = raw('patients', intent.patientId);
    // recordAudit is normally best-effort. For this new atomic entry point,
    // require an actual audit row; missing audit rolls back the whole save.
    if (saved.entryId != intent.entryId || saved.patientId != intent.patientId ||
        saved.debtId != null || saved.isPros ||
        record == null || !jsTruthy(record['_dirty']) ||
        !matchesReview(record) || !active() || auditCount() != 1 ||
        retainedRegistry == null || !isVerifiedRegistry(retainedRegistry)) {
      throw StateError('Review commit, audit or exact registry proof missing');
    }
    requireCurrent();
    return ColdReviewCommit(
      intent.entryId, ColdReviewCommitStatus.committedLocally,
    );
  });
  } finally {
    maintenanceWork.close();
  }
}
