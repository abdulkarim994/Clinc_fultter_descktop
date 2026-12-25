/// Thin, read-only canonical local search. Legacy activity names have no proven
/// registry identity and deliberately remain the rich-card caller's concern.
library;

import 'dart:convert';

import '../../core/search/normalize.dart';
import '../db/local_db.dart';
import '../sync/transport.dart';
import 'patients_repository.dart';
import 'repositories.dart' show Repositories;

class LocalPatientSearchRepository {
  LocalPatientSearchRepository(this.repos);

  final Repositories repos;

  /// Returns at most [limit] rows (clamped to 1..50), including any caller's
  /// lookahead. Continue after the last consumed (bucket, sortKey, id), not the
  /// lookahead. There is no hidden result cache or arbitrary candidate ceiling.
  ///
  /// LIMIT bounds returned projections, NOT SQLite's internal normalization,
  /// similarity scans or authorization probes. No history is materialized.
  PatientSearchResult searchPage(
    String query, {
    PatientSearchCursor? after,
    int limit = 21,
    String? clinic,
    Set<String>? allowedClinics,
  }) {
    final selected = clinic?.trim();
    final permits = allowedClinics == null
        ? null
        : (allowedClinics
              .map((c) => c.trim())
              .where((c) => c.isNotEmpty)
              .toSet()
              .toList()
            ..sort());
    if (query.trim().isEmpty ||
        (permits != null && permits.isEmpty) ||
        (selected != null &&
            selected.isNotEmpty &&
            permits != null &&
            !permits.contains(selected))) {
      return const PatientSearchResult.ok([]);
    }
    try {
      final db = repos.db;
      registerPatientSearchFunctions(db);
      final uid = db.getOwnerUid();
      final owner = uid == null ? '' : ' AND ${LocalDb.ownerPredicate('p.')}';
      final childOwner = uid == null
          ? ''
          : ' AND ${LocalDb.ownerPredicate('h.')}';
      // Registry clinic is first-seen only. A shared patient can instead use a
      // live, owner-visible exact-ID clinical link in a permitted clinic.
      // Never infer a link from activity/name/phone or an ambiguous legacy alias.
      final links = <String>[];
      for (final (table, fallback) in [
        ('records', 'h.clinic'),
        ('prosthetics', 'h.clinic_id'),
        ('debts', 'NULL'),
      ]) {
        final value = '''CASE WHEN json_valid(h.data) THEN
          CASE WHEN json_type(h.data, '\$.clinic') IS NOT NULL
            THEN CASE WHEN json_type(h.data, '\$.clinic') = 'text'
              THEN json_extract(h.data, '\$.clinic') END
            ELSE $fallback END ELSE $fallback END''';
        links.add(
          'SELECT trim($value) AS c, 1 AS priority FROM $table h '
          'WHERE h.patient_id = p.id AND h._deleted = 0$childOwner',
        );
      }
      final effectiveClinic =
          '''(
        SELECT c FROM (
          SELECT trim(p.clinic_id) AS c, 0 AS priority
          UNION ALL ${links.join(' UNION ALL ')}
        ) WHERE c <> ''
          AND (i.selected IS NULL OR c = i.selected)
          AND (i.permits IS NULL OR c IN (SELECT value FROM json_each(i.permits)))
        ORDER BY priority, c LIMIT 1
      )''';
      final cursorSql = after == null
          ? ''
          : ' AND (bucket, sort_key, id) > (?, ?, ?)';
      final rows = db.query(
        '''
        WITH input(nq, dq, cq, phone_mode, selected, permits) AS (
          VALUES (?, ?, ?, ?, ?, ?)
        ), normalized AS (
          SELECT p.id, p.name, coalesce(p.file_code, '') AS file_code,
            coalesce($effectiveClinic, '') AS clinic_id,
            p4_search_name(p.name) AS nn,
            p4_search_phone(p.phone) AS np,
            p4_search_phone(CASE WHEN json_valid(p.data) THEN
              CASE WHEN json_type(p.data, '\$.phone2') IN ('text', 'integer', 'real')
                THEN json_extract(p.data, '\$.phone2') END END) AS np2,
            p4_search_code(coalesce(p.file_code, '')) AS fc
          FROM patients p CROSS JOIN input i
          WHERE p._deleted = 0 AND trim(p.id) <> ''$owner
        ), ranked AS (
          SELECT n.id, n.name, n.file_code, n.clinic_id, n.nn,
            CASE
              WHEN (i.nq <> '' AND n.nn = i.nq)
                OR (i.phone_mode AND (n.np = i.dq OR n.np2 = i.dq))
                OR (i.cq <> '' AND n.fc = i.cq) THEN 0
              WHEN (i.nq <> '' AND (instr(n.nn, i.nq) = 1
                  OR instr(' ' || n.nn, ' ' || i.nq) > 0))
                OR (i.cq <> '' AND instr(n.fc, i.cq) = 1) THEN 1
              WHEN (i.nq <> '' AND (instr(n.nn, i.nq) > 0
                  OR p4_search_tokens(n.nn, i.nq) = 1))
                OR (i.phone_mode AND (instr(n.np, i.dq) > 0
                  OR instr(n.np2, i.dq) > 0)) THEN 2
              WHEN length(i.nq) >= 3 AND p4_search_similarity(n.nn, i.nq) >= 0.3 THEN 3
              ELSE -1 END AS bucket
          FROM normalized n CROSS JOIN input i
          WHERE (i.selected IS NULL AND i.permits IS NULL) OR n.clinic_id <> ''
        ), keyed AS (
          SELECT r.id, r.name, r.file_code, r.clinic_id, r.bucket,
            CASE WHEN r.bucket = 3 THEN p4_search_simkey(r.nn, i.nq)
              WHEN r.bucket = 1 THEN (CASE
                WHEN instr(r.nn, i.nq) = 1
                  OR (i.cq <> '' AND instr(p4_search_code(r.file_code), i.cq) = 1)
                    THEN '0:' ELSE '1:' END) || r.nn
              WHEN r.bucket = 2 THEN (CASE
                WHEN p4_search_tokens(r.nn, i.nq) = 1 THEN '0:' ELSE '1:' END) || r.nn
              ELSE r.nn END AS sort_key
          FROM ranked r CROSS JOIN input i WHERE r.bucket >= 0
        )
        SELECT id, name, file_code, clinic_id, bucket, sort_key
        FROM keyed WHERE 1 = 1$cursorSql
        ORDER BY bucket, sort_key COLLATE BINARY, id COLLATE BINARY LIMIT ?
      ''',
        [
          normalizeSearchName(query),
          normalizeSearchPhone(query),
          normalizeLocalFileCodePrefix(query),
          isPhoneLikeQuery(query) ? 1 : 0,
          selected == null || selected.isEmpty ? null : selected,
          permits == null ? null : jsonEncode(permits),
          if (uid != null) ...[uid, uid, uid, uid],
          if (after != null) ...[after.bucket, after.sortKey, after.id],
          limit.clamp(1, 50),
        ],
      );
      return PatientSearchResult.ok([
        for (final row in rows)
          PatientSearchRow(
            id: row['id'] as String,
            name: row['name'] as String,
            fileCode: row['file_code'] as String,
            clinicId: row['clinic_id'] as String,
            bucket: row['bucket'] as int,
            sortKey: row['sort_key'] as String,
          ),
      ]);
    } catch (error) {
      return PatientSearchResult.failed(
        PatientSearchFailure.unreachable,
        detail: 'local patient search: $error',
      );
    }
  }
}
