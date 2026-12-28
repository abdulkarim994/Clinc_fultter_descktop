/// Thin, read-only canonical local search. Legacy activity names have no proven
/// registry identity and deliberately remain the rich-card caller's concern.
library;

import 'dart:convert';
import 'package:sqlite3/sqlite3.dart' show AllowedArgumentCount;

import '../../core/search/normalize.dart';
import '../db/local_db.dart';
import '../sync/transport.dart';
import 'patients_repository.dart';
import 'repositories.dart' show Repositories;

// One callback per candidate, with a query compiled once per statement.
// No patient names, query strings or phone numbers stay on the connection.
class _SearchRank {
  _SearchRank(String text)
    : name = normalizeSearchName(text),
      phone = isPhoneLikeQuery(text) ? normalizeSearchPhone(text) : '',
      code = normalizeLocalFileCodePrefix(text) {
    if (name.runes.length >= 3) similar = SearchTrigrams(name);
  }

  final String name, phone, code;
  SearchTrigrams? similar;

  String? key(List<Object?> args) {
    final nn = normalizeSearchName('${args[0] ?? ''}');
    if (name.isNotEmpty && nn == name) return '0$nn';
    final fc = normalizeLocalFileCodePrefix('${args[1] ?? ''}');
    if (code.isNotEmpty && fc == code) return '0$nn';
    var partialPhone = false;
    if (phone.isNotEmpty) {
      final a = normalizeSearchPhone(args[2]);
      final b = normalizeSearchPhone(args[3]);
      if (a == phone || b == phone) return '0$nn';
      partialPhone = a.contains(phone) || b.contains(phone);
    }
    if ((name.isNotEmpty && (nn.startsWith(name) || nn.contains(' $name'))) ||
        (code.isNotEmpty && fc.startsWith(code))) {
      return '1$nn';
    }
    if ((name.isNotEmpty && nn.contains(name)) || partialPhone) return '2$nn';
    final score = similar?.similarity(nn) ?? 0.0;
    if (score < 0.3) return null;
    final inverse = 1000000 - (score * 1000000).round().clamp(0, 1000000);
    return '3${inverse.toString().padLeft(7, '0')}:$nn';
  }
}

class _RankBinding {
  _RankBinding(LocalDb db) {
    db.db.createFunction(
      functionName: 'p4_rank_local',
      argumentCount: const AllowedArgumentCount(4),
      deterministic: false,
      function: (args) => current!.key(args),
    );
  }
  _SearchRank? current;
}

final _rankBindings = Expando<_RankBinding>('patient-search-rank');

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
    _RankBinding? binding;
    _SearchRank? previous;
    try {
      final db = repos.db;
      binding = _rankBindings[db.db] ??= _RankBinding(db);
      previous = binding.current;
      final rank = _SearchRank(query);
      binding.current = rank;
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
          '''CASE WHEN trim(p.clinic_id) <> ''
          AND (i.selected IS NULL OR trim(p.clinic_id) = i.selected)
          AND (i.permits IS NULL OR trim(p.clinic_id) IN (SELECT value FROM json_each(i.permits)))
        THEN trim(p.clinic_id) ELSE (
        SELECT c FROM (
          ${links.join(' UNION ALL ')}
        ) WHERE c <> ''
          AND (i.selected IS NULL OR c = i.selected)
          AND (i.permits IS NULL OR c IN (SELECT value FROM json_each(i.permits)))
        ORDER BY priority, c LIMIT 1
      ) END''';
      final cursorSql = after == null
          ? ''
          : ' AND (bucket, sort_key, id) > (?, ?, ?)';
      // Only a phone-like query needs secondary numbers from the JSON.
      // Materialize just the opaque sort key and ID, never a list of visits.
      final phones = rank.phone.isEmpty
          ? 'NULL,NULL'
          : """
          p.phone,CASE WHEN json_valid(p.data) THEN
            CASE WHEN json_type(p.data, '\$.phone2') IN ('text', 'integer', 'real')
              THEN json_extract(p.data, '\$.phone2') END END""";
      final rows = db.query(
        '''
        WITH input(selected, permits) AS (VALUES (?, ?)),
        matches AS MATERIALIZED (
          SELECT p.id,p4_rank_local(p.name,p.file_code,$phones) AS k
          FROM patients p WHERE p._deleted = 0 AND trim(p.id) <> ''$owner
        ), eligible AS MATERIALIZED (
          SELECT p.id,p.name,coalesce(p.file_code,'') AS file_code,
            coalesce($effectiveClinic, '') AS clinic_id,
            CAST(substr(m.k,1,1) AS INTEGER) AS bucket,
            substr(m.k,2) AS sort_key
          FROM matches m JOIN patients p ON p.id=m.id CROSS JOIN input i
          WHERE m.k IS NOT NULL
        )
        SELECT id, name, file_code, clinic_id, bucket, sort_key
        FROM eligible CROSS JOIN input i
        WHERE ((i.selected IS NULL AND i.permits IS NULL) OR clinic_id <> '')$cursorSql
        ORDER BY bucket, sort_key COLLATE BINARY, id COLLATE BINARY LIMIT ?
      ''',
        [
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
        detail: 'local patient search: ${error.runtimeType}',
      );
    } finally {
      binding?.current = previous;
    }
  }
}
