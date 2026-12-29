/// Local unresolved history discovery. Storage witnesses are NOT patient IDs.
library;

import 'dart:convert';

import '../../core/search/normalize.dart';
import '../db/local_db.dart';
import 'patients_repository.dart' show registerPatientSearchFunctions;
import 'repositories.dart' show Repositories;

typedef LegacyHistoryCursor = ({int bucket, String name, String table, String id});

class LegacyHistoryCard {
  const LegacyHistoryCard({
    required this.table, required this.storageId, required this.sourceRowid,
    required this.name, required this.clinic, required this.phone,
    this.date='',this.service='', required this.cursor, required this.revision,
  });
  final String table, storageId, name, clinic, phone,date,service;
  final int sourceRowid;
  final LegacyHistoryCursor cursor;
  final Object revision;
}

class LegacyHistoryPage {
  const LegacyHistoryPage(this.cards, {this.hasMore = false});
  final List<LegacyHistoryCard> cards;
  final bool hasMore;
}

class LegacyHistorySource {
  const LegacyHistorySource({required this.service, required this.date, required this.notes});
  final String service, date, notes;
}

class LegacyHistorySearchRepository {
  LegacyHistorySearchRepository(this.repos);
  final Repositories repos;
  LocalDb get _db => repos.db;

  /// Deliberately conservative: even unrelated writes retire an old witness.
  /// Includes direct SQL and writes from a second connection, without a cache.
  Object get revision => (
    _db.getOwnerUid(),
    _db.query('PRAGMA data_version').single.values.first,
    _db.query('SELECT total_changes() AS n').single['n'],
  );

  // Missing JSON members may use the actual table column. Explicit null,
  // blank, or non-text clinic/name values MUST NOT fall through to a column.
  String _text(String field, String fallback, {bool numeric = false}) => '''
    CASE WHEN json_valid(h.data) THEN
      CASE WHEN json_type(h.data, '\$.$field') IS NOT NULL THEN
        CASE WHEN json_type(h.data, '\$.$field') IN (${numeric ? "'text','integer','real'" : "'text'"})
          THEN CAST(json_extract(h.data, '\$.$field') AS TEXT) ELSE '' END
      ELSE coalesce($fallback, '') END
    ELSE coalesce($fallback, '') END''';

  String _clinic(String table) => _text('clinic', switch (table) {
    'records' => 'h.clinic',
    'appointments' => "coalesce(nullif(h.clinic,''), h.clinic_id)",
    _ => 'h.clinic_id',
  });

  String _eligible(String table, List<Object?> args, Set<String>? allowed,
      String? clinic, bool profileReview) {
    final owner = _db.getOwnerUid();
    final effectiveClinic = _clinic(table);
    final clauses = <String>[
      'h._deleted = 0', "trim(h.id) <> ''",
      // Never permit a payload ID to redirect a storage witness.
      "(NOT json_valid(h.data) OR json_type(h.data, '\$.id') IS NULL OR "
        "(json_type(h.data, '\$.id') = 'text' AND json_extract(h.data, '\$.id') = h.id))",
      // Only exact stored links are considered. Tombstones are not revived as
      // unresolved history. No name, phone, alias parsing or file-code inference.
      '''NOT EXISTS (SELECT 1 FROM patients p WHERE
        (h.patient_id IS NOT NULL AND h.patient_id <> '' AND p.id = h.patient_id)
        OR (json_valid(h.data) AND json_type(h.data, '\$.patient_id') = 'text'
          AND json_extract(h.data, '\$.patient_id') <> ''
          AND p.id = json_extract(h.data, '\$.patient_id')))''',
    ];
    if (profileReview) {
      if (owner == null || owner.isEmpty || clinic == null ||
          clinic.trim().isEmpty || allowed?.contains(clinic) != true) {
        return '0';
      }
      // Manual reassignment requires explicit ownership and agreement between
      // stored columns and payload. Never inherit an unowned legacy row.
      clauses.addAll([
        'h.owner_uid = ?',
        "(nullif(trim(h.clinic_id),'') IS NULL OR trim(h.clinic_id) = ?)",
        "(h.data IS NULL OR (json_valid(h.data) AND json_type(h.data) = 'object'))",
        if (table == 'appointments') ...[
          "(nullif(trim(h.clinic),'') IS NULL OR trim(h.clinic) = ?)",
          "coalesce(json_extract(h.data, '\$.isBreak'), 0) IN (0,'')",
        ],
      ]);
      args.addAll([owner, clinic, if (table == 'appointments') clinic]);
    } else if (owner != null) {
      clauses.add(LocalDb.ownerPredicate('h.'));
      args.add(owner);
    }
    if (allowed != null) {
      clauses.add('trim($effectiveClinic) IN (SELECT value FROM json_each(?))');
      args.add(jsonEncode(allowed.toList()));
    }
    if (clinic != null && clinic.trim().isNotEmpty) {
      clauses.add('trim($effectiveClinic) = ?');
      args.add(clinic.trim());
    }
    if (table == 'records') {
      // JS truthiness, including truthy strings such as 'false' and objects.
      clauses.add('''CASE WHEN json_valid(h.data) AND json_type(h.data, '\$.isDebtPayment') IS NOT NULL THEN
        CASE json_type(h.data, '\$.isDebtPayment')
          WHEN 'null' THEN 0 WHEN 'false' THEN 0
          WHEN 'integer' THEN json_extract(h.data, '\$.isDebtPayment') <> 0
          WHEN 'real' THEN json_extract(h.data, '\$.isDebtPayment') <> 0
          WHEN 'text' THEN json_extract(h.data, '\$.isDebtPayment') <> ''
          ELSE 1 END
        ELSE CASE WHEN h.isDebtPayment IS NULL THEN 0
          WHEN typeof(h.isDebtPayment) = 'text' THEN h.isDebtPayment <> ''
          ELSE h.isDebtPayment <> 0 END END = 0''');
    }
    return clauses.join(' AND ');
  }

  String _projection(String table) => '''SELECT '$table' AS source_table,
    ${switch(table) {
      'xrays' => "substr(${_text('name', "''")},1,60)",
      'appointments' => "trim(${_text('service', 'h.service')} || ' ' || coalesce(h.time,''))",
      'prosthetics' => _text('type', 'h.type'),
      _ => _text('service', 'h.service'),
    }} AS service,
    ${table == 'xrays' ? "substr(coalesce(h.created_at,''),1,10)" : _text('date', 'h.date')} AS date,
    h.id AS storage_id, h.rowid AS source_rowid,
    ${table == 'xrays' ? "coalesce(h.patient_name,'')" : _text('name', 'h.patient_name')} AS name,
    ${_clinic(table)} AS clinic,
    ${_text('phone', "''", numeric: true)} AS phone,
    ${_text('phone2', "''", numeric: true)} AS phone2''';

  LegacyHistoryPage searchPage(String query, {
    Set<String>? allowedClinics, String? clinic,
    LegacyHistoryCursor? after, int limit = 20, bool exactName=false, bool profileReview = false,
  }) {
    if ((profileReview && !exactName) || query.trim().isEmpty || (allowedClinics?.isEmpty ?? false)) {
      return const LegacyHistoryPage([]);
    }
    registerPatientSearchFunctions(_db);
    final start = revision;
    final args = <Object?>[];
    String exact(){
      if(!exactName)return '';
      args.add(query);
      return ' AND h.patient_name=?';
    }
    final sources = [
      for (final table in ['records', 'prosthetics', if (profileReview) ...['appointments', 'xrays']])
        '${_projection(table)} FROM $table h WHERE ${_eligible(table, args, allowedClinics, clinic, profileReview)}${exact()}',
    ];
    final size = limit.clamp(1, 20);
    args.addAll([normalizeSearchName(query), normalizeSearchPhone(query), isPhoneLikeQuery(query) ? 1 : 0]);
    if (after != null) args.addAll([after.bucket, after.name, after.table, after.id]);
    args.add(size + 1);
    // LIMIT bounds projections, not SQLite's internal scalar scans. No source
    // JSON, finance, history lists, or rich card folds leave this query.
    final rows = _db.query('''WITH sources AS (${sources.join(' UNION ALL ')}),
      input(nq,dq,phone_mode) AS (VALUES(?,?,?)),
      normalized AS (SELECT *, p4_search_name(name) nn FROM sources),
      ranked AS (SELECT n.*,
        CASE WHEN nn = i.nq OR (i.phone_mode AND
          (p4_search_phone(phone) = i.dq OR p4_search_phone(phone2) = i.dq)) THEN 0
        WHEN instr(nn,i.nq) = 1 THEN 1
        WHEN instr(nn,i.nq) > 0 OR (i.phone_mode AND
          (instr(p4_search_phone(phone),i.dq) > 0 OR instr(p4_search_phone(phone2),i.dq) > 0)) THEN 2
        ELSE -1 END bucket FROM normalized n CROSS JOIN input i WHERE trim(name) <> '')
      SELECT source_table, storage_id, source_rowid, name, clinic, phone, date, service, nn, bucket
      FROM ranked WHERE bucket >= 0
        ${after == null ? '' : 'AND (bucket,nn,source_table,storage_id) > (?,?,?,?)'}
      ORDER BY bucket, nn COLLATE BINARY, source_table COLLATE BINARY, storage_id COLLATE BINARY LIMIT ?''', args);
    if (start != revision) return const LegacyHistoryPage([]);
    return LegacyHistoryPage(List.unmodifiable([
      for (final r in rows.take(size)) LegacyHistoryCard(
        table: r['source_table'] as String, storageId: r['storage_id'] as String,
        sourceRowid: r['source_rowid'] as int, name: r['name'] as String,
        date:r['date'] as String, service:r['service'] as String,
        clinic: r['clinic'] as String, phone: r['phone'] as String,
        cursor: (bucket: r['bucket'] as int, name: r['nn'] as String,
          table: r['source_table'] as String, id: r['storage_id'] as String),
        revision: start,
      ),
    ]), hasMore: rows.length > size);
  }

  /// Called only after explicit selection with a fresh, matching live UI scope.
  /// Materializes scalar facts for exactly one authorized source, never totals.
  LegacyHistorySource? readSelected(LegacyHistoryCard card, {
    required Set<String>? allowedClinics, required String? clinic,
    bool profileReview = false,
  }) {
    if ((!const {'records', 'prosthetics'}.contains(card.table) &&
         !(profileReview && const {'appointments', 'xrays'}.contains(card.table))) ||
        card.revision != revision) {
      return null;
    }
    final args = <Object?>[];
    final eligible = _eligible(card.table, args, allowedClinics, clinic, profileReview);
    args.addAll([card.storageId, card.sourceRowid]);
    final rows = _db.query('''${_projection(card.table)},
      ${_text('notes', "''")} AS notes
      FROM ${card.table} h WHERE $eligible AND h.id = ? AND h.rowid = ? LIMIT 1''', args);
    if (card.revision != revision || rows.isEmpty) return null;
    final row = rows.single;
    if (row['name'] != card.name || row['clinic'] != card.clinic || row['phone'] != card.phone) return null;
    return LegacyHistorySource(service: row['service'] as String,
      date: row['date'] as String, notes: row['notes'] as String);
  }
}
