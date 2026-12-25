/// Read-only, bounded local projection for an already-activated exact cache.
/// Absence of a row is not proof that the server has none. This adapter is
/// neither an edit repository nor an authorization/completeness proof.
library;

import '../../core/locked_services.dart' show kReviewService;
import '../db/local_db.dart';
import '../sync/account_epoch.dart';
import '../sync/independent_runtime_fence.dart';

const activePatientLocalPageSize = 20;

enum ActiveLocalSection { records, prosthetics, debts, appointments, xrays }

class ActiveLocalRevision {
  const ActiveLocalRevision({
    required this.dirty,
    required this.deleted,
    required this.serverSeq,
    required this.hlc,
  });

  final bool dirty, deleted;
  final int? serverSeq;
  final String? hlc;

  /// A local acknowledgement coordinate, NOT a fresh server proof. A dirty
  /// local row or missing version cannot supply even this coordinate.
  bool get hasLocalAcknowledgement =>
      !dirty && serverSeq != null && serverSeq! > 0 &&
      hlc != null && hlc!.isNotEmpty;

  factory ActiveLocalRevision._from(Row row) => ActiveLocalRevision(
    // Unknown legacy flags fail closed rather than claiming confirmation.
    dirty: row['_dirty'] != 0,
    deleted: row['_deleted'] != 0,
    serverSeq: row['server_seq'] is int ? row['server_seq'] as int : null,
    hlc: row['_hlc'] is String ? row['_hlc'] as String : null,
  );
}

class ActiveLocalRow {
  ActiveLocalRow({
    required this.id,
    required this.revision,
    required Row fields,
  }) : fields = Map.unmodifiable(fields);
  final String id;
  final ActiveLocalRevision revision;
  final Row fields;
}

/// Scope-bound stable ID keyset. No local rowid/date cursor that could change
/// on a monetary/clinical edit, and no server cursor masquerading as local.
class ActiveLocalCursor {
  const ActiveLocalCursor._(
      this._reader, this.section, this.afterId);
  final ActivePatientLocalReader _reader;
  final ActiveLocalSection section;
  final String afterId;
}

class ActiveLocalPage {
  ActiveLocalPage(List<ActiveLocalRow> rows, this.next)
      : rows = List.unmodifiable(rows);
  final List<ActiveLocalRow> rows;
  final ActiveLocalCursor? next;

  /// Even a drained local cache may be partial, offline or missing aliases.
  bool get complete => false;

  Iterable<ActiveLocalRow> get visibleRows =>
      rows.where((row) => !row.revision.deleted);
}

/// View-only reader for the explicit owner/clinic/patient/generation. The
/// caller must provide the current membership/account/route permission fence;
/// neither cached activity nor a valid local row alone grants access.
class ActivePatientLocalReader {
  ActivePatientLocalReader._(
    this.db, {
    required this.ownerUid,
    required this.clinicId,
    required this.patientId,
    required this.generation,
    required this.isScopeCurrent,
    required this.financeAllowed,
    required this.xraysAllowed,
    required this.reviewNotesAllowed,
  });

  final LocalDb db;
  final String ownerUid, clinicId, patientId, generation;
  final bool Function() isScopeCurrent;
  final bool financeAllowed, xraysAllowed, reviewNotesAllowed;
  final int _accountEpoch = currentAccountEpoch;
  bool _closed = false;
  IndependentActivityToken? _activity;

  /// A stale reader never revives if permissions return or the same account
  /// signs in again. The host can explicitly release it on route exit.
  void close() {
    _closed = true;
    _activity?.close();
    _activity = null;
  }

  static ActivePatientLocalReader? open({
    required LocalDb db,
    required String ownerUid,
    required String clinicId,
    required String patientId,
    required String generation,
    required bool Function() isScopeCurrent,
    required bool financeAllowed,
    required bool xraysAllowed,
    bool reviewNotesAllowed = false,
  }) {
    if ([ownerUid, clinicId, patientId, generation].any(
        (part) => part.isEmpty || part.trim() != part)) {
      return null;
    }
    final reader = ActivePatientLocalReader._(
      db, ownerUid: ownerUid, clinicId: clinicId, patientId: patientId,
      generation: generation, isScopeCurrent: isScopeCurrent,
      financeAllowed: financeAllowed, xraysAllowed: xraysAllowed,
      reviewNotesAllowed: reviewNotesAllowed,
    );
    if(!reader.current) return null;
    reader._activity=IndependentMaintenanceRuntime.of(db).beginActivity();
    return reader;
  }

  bool _hostCurrent() {
    if (_closed) return false;
    try {
      if (_accountEpoch == currentAccountEpoch &&
          db.getOwnerUid() == ownerUid && isScopeCurrent()) {
        return true;
      }
    } catch (_) {
      // A disposed permission/provider context is no longer valid.
    }
    close();
    return false;
  }

  // Embed this fence in the source-row SQL itself, so another SQLite
  // connection cannot replace the marker/registry between check and read.
  // A shared or legacy clinic-less registry does not authorize this path.
  static const _scopeFence = '''
    EXISTS (
      SELECT 1 FROM active_patient_cache_activity a
      JOIN patients p ON p.id = a.patient_id
       AND p.owner_uid = a.owner_uid AND p.clinic_id = a.clinic_id
       AND p._deleted = 0
      WHERE a.owner_uid = ? AND a.clinic_id = ?
        AND a.patient_id = ? AND a.generation = ?
        AND a.last_mutation_ms > 0
    )
  ''';

  List<Object?> get _scopeArgs =>
      [ownerUid, clinicId, patientId, generation];

  bool get current {
    if (!_hostCurrent()) return false;
    try {
      if (db.queryFirst('SELECT 1 AS present WHERE $_scopeFence',
          _scopeArgs) != null && _hostCurrent()) {
        return true;
      }
    } catch (_) {
      // A missing/migrating local DB is unavailable, not empty.
    }
    close();
    return false;
  }

  bool get independentAppointmentsSuppressed {
    if (!db.keyed || !current) return false;
    try {
      return db.queryFirst('''SELECT 1 FROM active_patient_appointment_suppressed
        WHERE owner_uid=? AND clinic_id=? AND patient_id=? AND generation=?
      ''',_scopeArgs)!=null;
    } catch (_) {return false;}
  }

  /// Registry basics only. No notes, medical JSON, historical amounts, raw
  /// attachments or inferred financial summary from incomplete local rows.
  ActiveLocalRow? readBasic() {
    if (!current) return null;
    try {
      final row = db.queryFirst('''
        SELECT id, name, phone, file_code, _dirty, _deleted, server_seq, _hlc
        FROM patients WHERE id = ? AND +owner_uid = ? AND clinic_id = ?
          AND _deleted = 0 AND $_scopeFence LIMIT 1
      ''', [patientId, ownerUid, clinicId, ..._scopeArgs]);
      if (row == null || !current) return null;
      return _project(row, const ['name', 'phone', 'file_code']);
    } catch (_) {
      return null; // unavailable is never represented as an empty profile
    }
  }

  /// Includes pending live rows and tombstones; display via visibleRows.
  /// This performs one bounded exact local page query, never a network call
  /// or durable cache promotion. Null means scope unavailable, not empty.
  ActiveLocalPage? readPage(
    ActiveLocalSection section, {
    ActiveLocalCursor? cursor,
    int limit = activePatientLocalPageSize,
  }) {
    if (limit < 1 || limit > activePatientLocalPageSize) {
      throw ArgumentError.value(limit, 'limit');
    }
    if (cursor != null &&
        (!identical(cursor._reader, this) || cursor.section != section)) {
      throw ArgumentError('Local page cursor does not match this reader');
    }
    if (!current ||
        (section == ActiveLocalSection.debts && !financeAllowed) ||
        (section == ActiveLocalSection.xrays && !xraysAllowed)) {
      return null;
    }

    if (section == ActiveLocalSection.appointments && db.keyed) {
      return _readAppointmentPage(cursor: cursor, limit: limit);
    }
    final columns = switch (section) {
      ActiveLocalSection.records => [
        'date', 'service', if (financeAllowed) ...['amount', 'payment'],
      ],
      ActiveLocalSection.prosthetics => [
        'date', 'type', if (financeAllowed) 'amount',
      ],
      ActiveLocalSection.debts => [
        'status', 'total_amount', 'paid_amount', 'remaining', 'updated_at',
      ],
      ActiveLocalSection.appointments => [
        'date', 'time', 'service', 'status',
      ],
      ActiveLocalSection.xrays => ['created_at', 'upload_status'],
    };
    // Fixed enum table/column names only. Never read data blobs, thumbnails
    // or patient_name; even selected row IDs are exact patient_id matches.
    // Pin the existing phase-4.1 patient-link index: even without fresh
    // SQLite statistics the query cannot scan another patient's history.
    // A missing migration/index fails closed (null), with no scan fallback.
    // Only the separately authorized review-note preview adds one bounded
    // text projection to the existing exact page; never return the data blob.
    final reviewNotes = section == ActiveLocalSection.records && reviewNotesAllowed;
    final projection = [
      ...columns.map((column) =>
        'CASE WHEN _deleted = 0 THEN $column END AS $column'),
      if (reviewNotes) r'''
        CASE WHEN _deleted = 0 AND service = ? AND json_valid(data) THEN
          CASE WHEN json_type(data, '$.notes') = 'text' THEN
            CASE WHEN length(json_extract(data, '$.notes')) > 2000 THEN
              substr(json_extract(data, '$.notes'), 1, 2000) || '…'
            ELSE json_extract(data, '$.notes') END
          END
        END AS review_note
      ''',
    ].join(', ');
    try {
      final rows = db.query('''
        SELECT id, _dirty, _deleted, server_seq, _hlc, $projection
        FROM ${section.name} INDEXED BY idx_${section.name}_patient_id
        WHERE patient_id = ? AND +owner_uid = ? AND clinic_id = ?
          AND id <> '' AND $_scopeFence
          ${cursor == null ? '' : 'AND id > ?'}
        ORDER BY id LIMIT ?
      ''', [
        if (reviewNotes) kReviewService,
        patientId, ownerUid, clinicId, ..._scopeArgs,
        if (cursor != null) cursor.afterId,
        limit,
      ]);
      if (!current) return null;
      return ActiveLocalPage(
        [for (final row in rows) _project(row,
          [...columns, if (reviewNotes) 'review_note'])],
        rows.length == limit
            ? ActiveLocalCursor._(this, section, rows.last['id'] as String)
            : null,
      );
    } catch (_) {
      return null; // query failure is not a successful empty page
    }
  }

  /// Bound both sources separately before combining. Canonical precedence
  /// includes dirty rows and tombstones; ambiguous canonical IDs block copies.
  ActiveLocalPage? _readAppointmentPage({ActiveLocalCursor? cursor, required int limit}) {
    const section = ActiveLocalSection.appointments;
    final after=cursor?.afterId;
    try {
      final rows=db.query("""
        SELECT * FROM (
          SELECT * FROM (
            SELECT id,_dirty,_deleted,server_seq,_hlc,
              CASE WHEN _deleted=0 THEN date END AS date,
              CASE WHEN _deleted=0 THEN time END AS time,
              CASE WHEN _deleted=0 THEN service END AS service,
              CASE WHEN _deleted=0 THEN status END AS status
            FROM appointments INDEXED BY idx_appointments_patient_id
            WHERE patient_id=? AND +owner_uid=? AND clinic_id=? AND id<>''
              AND $_scopeFence ${after==null?'':'AND id>?'}
            ORDER BY id LIMIT ?
          ) UNION ALL SELECT * FROM (
            SELECT s.row_id AS id,0 AS _dirty,s.deleted AS _deleted,
              s.server_seq,s.hlc AS _hlc,s.date,s.time,s.service,s.status
            FROM active_patient_appointment_snapshot s
            WHERE s.owner_uid=? AND s.clinic_id=? AND s.patient_id=? AND s.generation=?
              AND $_scopeFence
              AND NOT EXISTS (SELECT 1 FROM appointments a WHERE a.id=s.row_id)
              ${after==null?'':'AND s.row_id>?'}
            ORDER BY s.row_id LIMIT ?
          )
        ) ORDER BY id LIMIT ?
      """,[patientId,ownerUid,clinicId,..._scopeArgs,?after,limit,
        ..._scopeArgs,..._scopeArgs,?after,limit,limit]);
      if (!current) return null;
      return ActiveLocalPage([for(final row in rows) _project(row,const ['date','time','service','status'])],
        rows.length==limit ? ActiveLocalCursor._(this,section,rows.last['id'] as String) : null);
    } catch (_) {
      return null;
    }
  }

  static ActiveLocalRow _project(Row row, List<String> fields) => ActiveLocalRow(
    id: row['id'] as String,
    revision: ActiveLocalRevision._from(row),
    fields: {for (final key in fields) if (row[key] != null) key: row[key]},
  );
}
