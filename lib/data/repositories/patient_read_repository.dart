import 'dart:convert';
import '../../core/utils/ar_normalize.dart';
import '../../core/utils/js_compat.dart' show jsTruthy;
import '../cloud/membership_transport.dart';
import '../db/local_db.dart';
import '../db/visit_indexes.dart';
import '../db/patient_read_functions.dart';
import 'patient_card_sources.dart';
import 'patient_read_models.dart';

export 'patient_card_sources.dart';
export 'patient_read_models.dart';

/// Evidence of actual executed reads, not diagnostic copies of a query. No
/// history payload is retained by instrumentation or the repository.
class PatientReadQuery {
  PatientReadQuery(
    this.sql,
    List<Object?> parameters,
    this.rows,
    this.bytes,
    this.microseconds,
    this.projectedRows,
    this.projectedBytes,
    this.rootRows,
    this.closureRows,
  ) : parameters = List.unmodifiable(parameters);
  final String sql;
  final List<Object?> parameters;
  final int rows, bytes, microseconds;
  final int projectedRows, projectedBytes;
  final int rootRows, closureRows;
}

class PatientReadRepository {
  PatientReadRepository(this.db, {this.onQuery}) {
    registerPatientReadFunctions(db);
  }
  final LocalDb db;
  final void Function(PatientReadQuery)? onQuery;
  Object get databaseIdentity => db.db;

  String _clinicValueSql(String alias, String fallback) =>
      '''
    CASE WHEN json_valid($alias.data) THEN
      CASE WHEN json_type($alias.data, '\$.clinic') IS NOT NULL
        THEN json_extract($alias.data, '\$.clinic')
        ELSE $fallback
      END
    ELSE $fallback END
  ''';

  String _clinicTruthySql(String alias, String fallback) =>
      '''
    CASE WHEN json_valid($alias.data) THEN
      CASE WHEN json_type($alias.data, '\$.clinic') IS NOT NULL THEN
        CASE json_type($alias.data, '\$.clinic')
          WHEN 'null' THEN 0
          WHEN 'false' THEN 0
          WHEN 'integer' THEN CASE
            WHEN json_extract($alias.data, '\$.clinic') = 0 THEN 0 ELSE 1 END
          WHEN 'real' THEN CASE
            WHEN json_extract($alias.data, '\$.clinic') = 0 THEN 0 ELSE 1 END
          WHEN 'text' THEN CASE
            WHEN length(json_extract($alias.data, '\$.clinic')) = 0 THEN 0
            ELSE 1 END
          ELSE 1
        END
      ELSE
          CASE WHEN $fallback IS NULL THEN 0
            WHEN typeof($fallback) IN ('integer', 'real')
              AND $fallback = 0 THEN 0
            WHEN typeof($fallback) = 'text'
              AND length($fallback) = 0 THEN 0
          ELSE 1
        END
      END
    ELSE
      CASE WHEN $fallback IS NULL THEN 0
        WHEN typeof($fallback) IN ('integer', 'real')
          AND $fallback = 0 THEN 0
        WHEN typeof($fallback) = 'text'
          AND length($fallback) = 0 THEN 0
        ELSE 1
      END
    END
  ''';

  /// Returns the first legacy profile clinic without loading visit lists.
  /// Source order (debts, records, prosthetics), then exact/raw aliases, and
  /// each repository's historic row order are preserved. Falsy JSON clinic
  /// overrides are filtered before LIMIT, as in the former Dart loop.
  String? firstProfileClinic({
    required String patientId,
    required String rawAlias,
  }) {
    final allowedClinics = _membership(allowUnownedLocal: true);
    final aliases = <String>{
      if (patientId.trim().isNotEmpty) patientId.trim(),
      if (rawAlias.trim().isNotEmpty) rawAlias.trim(),
    };
    if (aliases.isEmpty) return null;
    final owner = db.ownerClause();
    final sources = <(String, String)>[
      ('debts', 'source.updated_at DESC'),
      ('records', 'source.date DESC'),
      ('prosthetics', 'source.date DESC'),
    ];

    for (final (table, order) in sources) {
      final columnClinic = switch (table) {
        'records' => 'source.clinic',
        'prosthetics' => 'source.clinic_id',
        _ => 'NULL',
      };
      final clinicValue = _clinicValueSql('source', columnClinic);
      final clinicTruthy = _clinicTruthySql('source', columnClinic);
      for (final alias in aliases) {
        final memberSql = allowedClinics == null
            ? ''
            : allowedClinics.isEmpty
            ? ' AND 0'
            : ' AND $clinicValue IN (${List.filled(allowedClinics.length, '?').join(',')})';
        final row = _query(
          'SELECT $clinicValue AS profile_clinic FROM $table AS source '
          'WHERE source._deleted = 0 AND source.patient_id = ? '
          'AND ($clinicTruthy)$memberSql${owner.sql} '
          'ORDER BY $order LIMIT 1',
          [alias, ...?allowedClinics, ...owner.params],
        ).firstOrNull;
        if (row == null) continue;
        final clinic = row['profile_clinic'];
        if (jsTruthy(clinic)) return '$clinic';
      }
    }
    return null;
  }

  /// A synchronous read snapshot fence, including direct SQL and external
  /// connection changes. Sessions in later tasks can use this opaque value.
  Object get revision => (
    db.getOwnerUid(),
    _query('PRAGMA data_version').single.values.first,
    _query('SELECT total_changes() AS n').single['n'],
  );

  List<Row> _query(String sql, [List<Object?> params = const []]) {
    final timer = Stopwatch()..start();
    final List<Row> rows;
    if (sql.startsWith('WITH RECURSIVE')) {
      rows = selectPatientRead(db, sql, params);
    } else {
      rows = db.query(sql, params);
    }
    timer.stop();
    if (onQuery case final observer?) {
      var projectedRows = 0, projectedBytes = 0;
      for (final row in rows) {
        if (row['folded'] case final String folded) {
          final metrics = jsonDecode(folded) as Map;
          projectedRows += metrics['projectedRows'] as int;
          projectedBytes += metrics['projectedBytes'] as int;
        }
      }
      observer(
        PatientReadQuery(
          sql,
          params,
          rows.length,
          utf8.encode(jsonEncode(rows)).length,
          timer.elapsedMicroseconds,
          projectedRows,
          projectedBytes,
          rows.isEmpty ? 0 : (rows.first['root_stats'] as int? ?? 0),
          rows.isEmpty ? 0 : (rows.first['closure_stats'] as int? ?? 0),
        ),
      );
    }
    return rows;
  }

  Set<String>? _membership({bool allowUnownedLocal = false}) {
    final ownerUid = db.getOwnerUid();
    if (ownerUid == null && !allowUnownedLocal) {
      throw StateError('Patient reads require an active owner');
    }
    final values = {
      for (final r in _query(
        "SELECT key, value FROM sync_meta WHERE key IN ('membership.scope_hold','membership.cache', 'membership.revoked', 'membership.last_renewed_ms')",
      ))
        r['key']: r['value'],
    };
    if (values['membership.scope_hold'] == '1' || values['membership.revoked'] == '1') {
      throw StateError('Membership revoked');
    }
    final raw = values['membership.cache'];
    if (ownerUid == null) {
      if (raw == null || raw == '') return null;
      throw StateError('Patient reads require an active owner');
    }
    if (raw == null || raw == '') return null; // Existing local/owner mode.
    final cached = jsonDecode(raw as String);
    final m = Membership.parse(cached);
    final renewed = int.tryParse(
      '${values['membership.last_renewed_ms'] ?? ''}',
    );
    if (!m.active ||
        membershipLeaseExpired(
          membership: m,
          lastRenewed: renewed == null
              ? null
              : DateTime.fromMillisecondsSinceEpoch(renewed),
          now: DateTime.now(),
        )) {
      throw StateError('Membership unavailable');
    }
    if (!m.permitsPatientActor(ownerUid, cached)) {
      throw StateError('Membership owner changed');
    }
    return m.isClinicScoped ? m.clinics.toSet() : null;
  }

  static const _fields = [
    'id',
    'name',
    'clinic',
    'phone',
    'phone2',
    'patient_id',
    'patient_name',
    'amount',
    'total',
    'totalAmount',
    'paidAmount',
    'remaining',
    'type',
    'status',
    'labValue',
    'labPaid',
    'date',
    '_mod',
    '_activityAt',
    'service',
    'isDebt',
    'isDebtPayment',
    'isAnalysis',
    '_t',
    'debtId',
    'recordId',
    'prostheticId',
    'analysisOf',
  ];
  static const _trimInitials = [
    (9, 10),
    (10, 11),
    (11, 12),
    (12, 13),
    (13, 14),
    (32, 33),
    (133, 134),
    (160, 161),
    (5760, 5761),
    (8192, 8193),
    (8193, 8194),
    (8194, 8195),
    (8195, 8196),
    (8196, 8197),
    (8197, 8198),
    (8198, 8199),
    (8199, 8200),
    (8200, 8201),
    (8201, 8202),
    (8202, 8203),
    (8232, 8233),
    (8233, 8234),
    (8239, 8240),
    (8287, 8288),
    (12288, 12289),
    (65279, 65280),
  ];
  static final _trimCharsSql =
      'char(${_trimInitials.map((pair) => pair.$1).join(',')})';
  final Map<String, Set<String>> _columns = {};

  /// Alternative card read: narrow fields, not aggregate result rows. The
  /// caller must not mistake these projections for editable/full history.
  /// All rows are operation-local; no projection is cached across revisions.
  PatientCardSources readCardSources(List<String> names) {
    final allowed = _membership();
    final wanted = names
        .map((n) => n.trim())
        .where((n) => n.isNotEmpty)
        .toSet();
    if (wanted.isEmpty) return const PatientCardSources([], [], []);
    final records = _cardRows('records', wanted, allowed);
    final prosthetics = _cardRows('prosthetics', wanted, allowed);
    final debts = _cardRows(
      'debts',
      wanted,
      allowed,
      recordIds: records.map((r) => r['id']).toList(),
      prostheticIds: prosthetics.map((r) => r['id']).toList(),
    );
    return PatientCardSources(records, prosthetics, debts);
  }

  /// Identity-only parent lookup, owner/member fenced on every call. A payload
  /// ID overriding the storage ID must not redirect a link to another row.
  Row? readCardParent(String table, String id) {
    if (!const {'records', 'prosthetics', 'debts'}.contains(table)) {
      throw ArgumentError.value(table, 'table');
    }
    final allowed = _membership();
    final rows = _cardRows(table, const {}, allowed, storageId: id);
    for (final row in rows) {
      if ('${row['id']}' == id) return row;
    }
    return null;
  }

  List<Row> _cardRows(
    String table,
    Set<String> names,
    Set<String>? allowed, {
    List<Object?> recordIds = const [],
    List<Object?> prostheticIds = const [],
    String? storageId,
  }) {
    final columns = _columns.putIfAbsent(
      table,
      () => {
        for (final r in _query('PRAGMA table_info($table)'))
          r['name'] as String,
      },
    );
    final params = <Object?>[];
    final oc = db.ownerClause();
    String live() {
      params.addAll(oc.params);
      return '_deleted = 0${oc.sql}';
    }

    final selectors = <String>[];
    final nameIndex = switch (table) {
      'records' => 'idx_records_jname',
      'prosthetics' => 'idx_pros_jname',
      _ => 'idx_debts_jname',
    };
    if (storageId != null) {
      final fence = live();
      params.add(storageId);
      selectors.add('SELECT rowid FROM $table WHERE $fence AND id = ?');
    } else {
      final fence = live();
      params.add(jsonEncode(names.toList()));
      selectors.add(
        '''SELECT rowid FROM $table INDEXED BY $nameIndex WHERE $fence
        AND json_extract(data, '\$.name') IN (SELECT value FROM json_each(?))''',
      );
      final ranges = [
        for (final name in names) (name, _prefixUpperBound(name)),
        for (final (cp, next) in _trimInitials)
          (String.fromCharCode(cp), String.fromCharCode(next)),
      ];
      final trimFence = live();
      params.addAll([
        jsonEncode([
          for (final (lo, hi) in ranges) {'lo': lo, 'hi': hi},
        ]),
        jsonEncode(names.toList()),
      ]);
      selectors.add('''SELECT t.rowid FROM $table t
        WHERE $trimFence AND t.rowid IN (
          SELECT t1.rowid FROM json_each(?) ranges CROSS JOIN $table t1 INDEXED BY $nameIndex
          WHERE json_extract(t1.data, '\$.name') >= json_extract(ranges.value, '\$.lo')
            AND (json_extract(ranges.value, '\$.hi') IS NULL OR
              json_extract(t1.data, '\$.name') < json_extract(ranges.value, '\$.hi'))
            AND trim(json_extract(t1.data, '\$.name'), $_trimCharsSql)
              IN (SELECT value FROM json_each(?)))''');
      if (columns.contains('name') || names.any(_mayMatchNonTextName)) {
        final fallbackFence = live();
        params.add(jsonEncode(names.toList()));
        selectors.add('''SELECT rowid FROM $table WHERE $fallbackFence
          AND pr_trim(pr_text(${_fieldToken(table, table, 'name')}))
            IN (SELECT value FROM json_each(?))''');
      }
      if (table == 'debts') {
        for (final (field, ids) in [
          ('recordId', recordIds),
          ('prostheticId', prostheticIds),
        ]) {
          if (ids.isEmpty) continue;
          final linkFence = live();
          params.add(jsonEncode(ids));
          selectors.add(
            '''SELECT rowid FROM $table WHERE $linkFence
            AND json_extract(data, '\$.$field') IN (SELECT value FROM json_each(?))''',
          );
          if (ids.contains(null)) {
            final nullFence = live();
            selectors.add('''SELECT rowid FROM $table WHERE $nullFence
              AND json_extract(data, '\$.$field') IS NULL''');
          }
        }
      }
    }
    String value(String field) {
      final fallback = columns.contains(field) ? 's.$field' : 'NULL';
      return "CASE WHEN json_type(j, '\$.$field') IS NOT NULL "
          "THEN json(j -> '\$.$field') ELSE $fallback END";
    }

    final membershipFilter = allowed == null
        ? ''
        : "WHERE pr_trim(pr_text(${value('clinic')})) IN (SELECT value FROM json_each(?))";
    if (allowed != null) params.add(jsonEncode(allowed.toList()));
    final sql =
        '''WITH ids AS (${selectors.join(' UNION ')}),
      s AS MATERIALIZED (
        SELECT t.*, jsonb(CASE WHEN json_valid(t.data) THEN t.data ELSE '{}' END) j
        FROM $table t JOIN ids ON t.rowid = ids.rowid)
      SELECT json_object(
        ${_fields.map((f) => "'$f', ${value(f)}").join(',')},
        '_hasReport', CASE WHEN json_type(j, '\$._hasReport') NOT IN ('null')
          THEN json(j -> '\$._hasReport')
          WHEN json_type(j, '\$.report') = 'array' THEN json_array_length(j, '\$.report') > 0
          WHEN json_type(j, '\$.report') = 'object' AND json_type(j, '\$.report.entries') = 'array'
            THEN json_array_length(j, '\$.report.entries') > 0 ELSE 0 END) projection
      FROM s $membershipFilter''';
    // ids is sorted by UNION rowid; retain explicit source order even when the
    // planner changes join direction. No source JSON escapes the query.
    final orderedProjection = sql.replaceFirst(
      'SELECT t.*, jsonb',
      'SELECT t.rowid source_seq, t.*, jsonb',
    );
    final orderedSql = '$orderedProjection ORDER BY source_seq';
    return [
      for (final row in _query(orderedSql, params))
        (jsonDecode(row['projection'] as String) as Map)
            .cast<String, Object?>(),
    ];
  }

  // Project only keys and attributes used for visit visibility, ordering and
  // debt links. Preserve the JSON-over-column precedence of _source, including
  // explicit JSON null. No reports, notes or attachments enter this relation.
  String _profileRoots(
    PatientReadScope scope,
    Set<String>? allowed,
    List<Object?> params, {
    required bool phones,
  }) {
    params.addAll([
      scope.patientId,
      scope.exactRegistry ? null : scope.patientId.trim().split(':').last,
      scope.ownerUid,
      allowed == null ? null : jsonEncode(allowed.toList()),
    ]);
    final parts = <String>[];
    for (final (kind, table) in ['records', 'prosthetics', 'debts'].indexed) {
      final a = 'root$kind';
      final eligible = _eligible(a, table, memberScoped: allowed != null);
      String token(String field) => _fieldToken(a, table, field);
      final String projection;
      if (phones) {
        final links = [
          'debtId',
          'recordId',
          'prostheticId',
          'analysisOf',
        ].map((f) => "pr_id(${token(f)}) NOT IN ('', 'null')").join(' OR ');
        projection = '''pr_own(${token('phone')}, ${token('patient_id')}) own,
          CASE WHEN $links THEN 1 ELSE 0 END linked''';
      } else {
        final fields = [
          'id',
          'name',
          'clinic',
          'isDebt',
          'isAnalysis',
          'date',
          '_activityAt',
          'recordId',
          'prostheticId',
          'isDebtPayment',
          'debtId',
        ];
        projection =
            "json_object(${fields.map((f) => "'$f', json(${token(f)})").join(',')}) payload";
      }
      parts.add(
        '''SELECT $kind kind, $a.rowid seq, $projection
        FROM $table AS $a WHERE $eligible AND (
          $a.patient_id = (SELECT pid FROM request)
          OR ($a.patient_name = (SELECT alias FROM request)
            AND NOT EXISTS (SELECT 1 FROM patients linked WHERE linked.id = $a.patient_id)))''',
      );
    }
    return '''WITH RECURSIVE request(pid, alias, owner_uid, allowed) AS
        (VALUES (?, ?, ?, ?)), roots AS MATERIALIZED (${parts.join(' UNION ALL ')})''';
  }

  bool _maySplit(PatientReadScope scope, Set<String>? allowed) {
    final params = <Object?>[];
    final roots = _profileRoots(scope, allowed, params, phones: true);
    // A missing phone may be inherited from a different patient. Always
    // follow the full visibility-checked graph when there is any doubt.
    final result = _query(
      '''$roots SELECT
        (count(DISTINCT nullif(own,'')) > 1 OR
        coalesce(max(own = '' AND linked),0)) AS possible FROM roots''',
      params,
    );
    return result.single['possible'] != 0;
  }

  // SQLite expands nested recursive phone walks while preparing a statement.
  // Keep the two walks in separate statements. Only a split identity needs
  // the compact [kind,rowid,phone] projection between them. Never cache rows.
  String? _profilePhones(PatientReadScope scope, Set<String>? allowed) {
    if (scope.identity.isEmpty || !_maySplit(scope, allowed)) return null;
    final params = <Object?>[];
    final identity = _identity(
      allowed,
      params,
      profile: scope,
      phonesOnly: true,
    );
    params.addAll([scope.clinic, scope.clinic]);
    final result = _query('''$identity,
      candidates AS MATERIALIZED (
        SELECT kind, seq, iph FROM resolved WHERE is_root = 1
        AND (? = '' OR payload -> '\$.clinic' = json_quote(?))
      )
      SELECT CASE WHEN count(DISTINCT nullif(iph, '')) >= 2
        THEN (SELECT json_group_array(json_array(kind, seq, iph)) FROM candidates)
        ELSE NULL END phones FROM candidates''', params);
    return result.single['phones'] as String?;
  }

  PatientProfileSummary readProfileSummary(PatientReadScope scope) {
    if (!identical(scope.databaseIdentity, databaseIdentity) ||
        scope.ownerUid != db.getOwnerUid() ||
        scope.revision != revision) {
      throw StateError('Stale patient read scope');
    }
    final allowed = _membership();
    if (scope.clinic.isNotEmpty &&
        allowed != null &&
        !allowed.contains(scope.clinic.trim())) {
      throw StateError('Patient clinic is not permitted');
    }
    final oc = db.ownerClause();
    final registry = _query(
      'SELECT * FROM patients WHERE id = ? AND _deleted = 0${oc.sql}',
      [scope.patientId, ...oc.params],
    );
    final patient = registry.isEmpty ? null : parseRowData(registry.single);
    if (patient == null || scope.patientId.isEmpty) {
      throw StateError('Patient no longer exists');
    }
    final storedName = '${patient['name'] ?? ''}';
    final idName = scope.patientId.contains(':')
        ? scope.patientId.substring(scope.patientId.lastIndexOf(':') + 1)
        : scope.name;
    if (normAr(storedName).trim() != normAr(idName).trim() &&
        normAr(storedName).trim() != normAr(scope.name).trim()) {
      throw StateError('Patient identity no longer matches');
    }
    final params = <Object?>[];
    final phones = _profilePhones(scope, allowed);
    final identity = _identity(
      allowed,
      params,
      profile: scope,
      profilePhones: phones,
    );
    final alias = scope.patientId.trim().split(':').last;
    params.addAll([
      scope.patientId,
      alias,
      scope.clinic,
      scope.clinic,
      scope.identity,
      scope.identity,
    ]);
    final domain =
        "SELECT l.* FROM local_resolved l CROSS JOIN effective e WHERE nm = pr_trim(?) AND (e.ident = '' OR (e.ident = 'none' AND second_iph = '') OR e.ident = 'p:' || second_iph)";
    params.add(jsonEncode(storedName));
    params.addAll([jsonEncode(scope.name), jsonEncode(scope.name)]);
    final rows = _query('''$identity,
      raw_scope AS MATERIALIZED (SELECT * FROM resolved WHERE is_root = 1
        AND (stored_pid = ? OR stored_name = ?)
        AND (? = '' OR payload -> '\$.clinic' = json_quote(?))),
      effective AS MATERIALIZED (SELECT CASE WHEN count(DISTINCT nullif(iph, '')) >= 2
        AND ? <> '' THEN ? ELSE '' END ident FROM raw_scope),
      eligible AS MATERIALIZED (SELECT r.* FROM raw_scope r CROSS JOIN effective e
        WHERE e.ident = '' OR (e.ident = 'none' AND iph = '') OR e.ident = 'p:' || iph)
      ${phones == null ? ", local_resolved AS MATERIALIZED (SELECT *, '' second_iph FROM eligible)" : _resolve('eligible', 'local_', 'second_iph')}
       ${_money(domain, memberScoped: allowed != null)},
      treatment_debts AS MATERIALIZED (SELECT * FROM eligible WHERE kind = 2 AND payload -> '\$.name' = ?),
      tr AS MATERIALIZED (SELECT record_key, min(seq), payload -> '\$.paidAmount' paid FROM treatment_debts GROUP BY record_key),
      tp AS MATERIALIZED (SELECT pros_key, min(seq), payload -> '\$.paidAmount' paid FROM treatment_debts GROUP BY pros_key),
      summary_feed AS MATERIALIZED (
        SELECT * FROM feed
        UNION ALL SELECT l.*, 0 is_pros, NULL debt_paid, NULL debt_id, 0 matched
          FROM local_resolved l WHERE NOT EXISTS (SELECT 1 FROM domain d WHERE d.kind = l.kind AND d.seq = l.seq)),
        result AS (SELECT pr_fold(
            ${patientReadFoldProjection('f.payload')},
           f.kind, coalesce(f.is_pros, 0), f.debt_paid, f.matched,
           EXISTS (SELECT 1 FROM domain d WHERE d.kind = f.kind AND d.seq = f.seq), 1,
           (f.kind = 0 OR f.payload -> '\$.name' = ?),
           CASE WHEN f.kind = 1 THEN p.paid ELSE r.paid END,
           length(CAST(f.payload AS BLOB))
           ORDER BY f.kind, f.seq) folded
        FROM summary_feed f LEFT JOIN tr r ON r.record_key = f.id_key
          LEFT JOIN tp p ON p.pros_key = f.id_key)
       SELECT result.*, effective.ident, root_stats.root_stats,
         closure_stats.closure_stats FROM result CROSS JOIN effective
         CROSS JOIN root_stats CROSS JOIN closure_stats''', params);
    if (scope.revision != revision || scope.ownerUid != db.getOwnerUid()) {
      throw StateError('Patient scope changed during read');
    }
    final r = (jsonDecode(rows.single['folded'] as String) as Map)
        .cast<String, Object?>();
    var phone = r['headerPhone'] as String;
    if (phone.isEmpty) {
      phone = '${patient['phone'] ?? ''}';
      if (phone == 'null') phone = '';
    }
    return PatientProfileSummary(
      totals: _totals(r),
      analysisTotal: patientReadNum(r['analysisTotal']),
      visitCount: r['visitCount'] as int,
      visibleVisitCount: r['visibleVisitCount'] as int,
      headerPhone: phone,
      effectiveIdentity: rows.single['ident'] as String,
      treatments: [
        for (final t in r['treatments'] as List)
          PatientTreatmentSummary(
            service: t['service'] as String,
            isPros: t['isPros'] as bool,
            paidTotal: patientReadNum(t['paidTotal']),
            grossTotal: patientReadNum(t['grossTotal']),
            count: t['count'] as int,
            colorIdx: t['colorIdx'] as int,
          ),
      ],
    );
  }

  /// Returns the next bounded slice of visible record/prosthetic visits.
  /// Ordering keys are generated by the same Dart semantics as
  /// `byDateNewestFirst`, then use a stable source separator (`r` before `p`).
  /// An explicit registry selection never falls back to a display name. JSON
  /// identities from older stores may not override a conflicting physical ID.
  String _exactWhere(String table) {
    final col = table == 'records' ? "nullif(clinic,'')," : '';
    return """patient_id = ? AND _deleted=0 AND owner_uid=?
      AND CASE WHEN json_valid(data) THEN
        coalesce(nullif(json_extract(data,'\$.patient_id'),''),patient_id)=patient_id
        AND coalesce(json_extract(data,'\$.id'),id)=id ELSE 1 END
      AND coalesce(CASE WHEN json_valid(data) THEN nullif(json_extract(data,'\$.clinic'),'') END,
        ${col}clinic_id,'') = ?""";
  }

  List<Object?> _exactParams(PatientReadScope s) => [
    s.patientId,
    s.ownerUid,
    s.clinic,
  ];

  /// Project flags and sort keys only. Hydrate a maximum of one page of
  /// actual records, even for a patient with years of treatment notes.
  PatientVisitPage _exactVisits(
    PatientReadScope scope,
    PatientVisitCursor? cursor,
    int limit,
  ) {
    final params = <Object?>[];
    final parts = <String>[];
    for (final table in ['records', 'prosthetics']) {
      final kind = table == 'records' ? 'r' : 'p';
      params.addAll(_exactParams(scope));
      final after = cursor == null
          ? ''
          : ' AND ($visitEpochSql,$visitActivitySql,id) '
                "${kind.compareTo(cursor.kind) < 0 ? '<=' : '<'} (?,?,?)";
      if (cursor != null) {
        params.addAll([cursor.dateKey, cursor.activityKey, cursor.id]);
      }
      // The source kind is constant in each seek. Keep the tied ID only
      // when this source sorts after the previous cursor's source.
      params.add(limit + 1);
      parts.add("""SELECT id,kind,seq,d,a FROM (SELECT id,'$kind' kind,rowid seq,
        $visitEpochSql d,$visitActivitySql a
        FROM $table WHERE ${_exactWhere(table)}
        AND ${visitVisibilitySql(table)} $after
        ORDER BY d DESC,a DESC,id DESC LIMIT ?)""");
    }
    params.add(limit + 1);
    final keys = _query("""WITH v AS (${parts.join(' UNION ALL ')})
      SELECT id,kind,seq,d,a FROM v
      ORDER BY d DESC,a DESC,id DESC,kind DESC LIMIT ?""", params);
    final more = keys.length > limit;
    final selected = keys.take(limit);
    final rows = <(String, String), Row>{};
    for (final table in ['records', 'prosthetics']) {
      final kind = table == 'records' ? 'r' : 'p';
      final seqs = selected
          .where((k) => k['kind'] == kind)
          .map((k) => k['seq'])
          .toList();
      if (seqs.isEmpty) continue;
      for (final raw in _query(
        'SELECT * FROM $table NOT INDEXED WHERE rowid IN (SELECT value FROM json_each(?)) AND ${_exactWhere(table)}',
        [jsonEncode(seqs), ..._exactParams(scope)],
      )) {
        final id = raw['id'] as String;
        rows[(kind, id)] = parseRowDataInPlace(raw)..['_kind'] = kind;
      }
    }
    if (scope.revision != revision || rows.length != selected.length) {
      throw StateError('Profile changed while reading visits');
    }
    final last = more ? keys[limit - 1] : null;
    return PatientVisitPage(
      items: [
        for (final k in selected)
          rows[(k['kind'] as String, k['id'] as String)]!,
      ],
      hasMore: more,
      cursor: last == null
          ? null
          : PatientVisitCursor(
              dateKey: last['d'] as num,
              activityKey: last['a'] as num,
              id: last['id'] as String,
              kind: last['kind'] as String,
              scope: scope,
            ),
    );
  }

  /// One row for the collapsed header. Keep payment rows out of revenue and
  /// count an unlinked debt once. Use integer cents for each monetary component.
  ({int count, int unpaid, int gross, int paid, int remaining, bool dirty})
  readExactHeader(PatientReadScope scope) {
    _checkVisitScope(scope, requireRevision: true);
    final parts = <String>[];
    for (final table in ['records', 'prosthetics']) {
      parts.add("""SELECT id,'$table' kind,_dirty,
        round(100*coalesce(nullif(json_extract(data,'\$.amount'),0),nullif(amount,0),
              json_extract(data,'\$.total'),0)) gross,
        coalesce(json_extract(data,'\$.isDebt'),${table == 'records' ? 'isDebt,' : ''}0) NOT IN (0,'') debt,
        coalesce(json_extract(data,'\$.isDebtPayment'),${table == 'records' ? 'isDebtPayment,' : ''}0) NOT IN (0,'') payment,
        coalesce(json_extract(data,'\$.isAnalysis'),0) NOT IN (0,'') analysis
        FROM $table WHERE ${_exactWhere(table)}""");
    }
    final row = _query(
      """WITH entries AS MATERIALIZED (${parts.join(' UNION ALL ')}),
      debt_rows AS MATERIALIZED (
        SELECT id,_dirty,status, json_extract(data,'\$.recordId') rid,
          json_extract(data,'\$.prostheticId') pid,
          round(100*coalesce(nullif(json_extract(data,'\$.totalAmount'),0),nullif(total_amount,0),
            json_extract(data,'\$.total'),0)) gross,
          round(100*coalesce(json_extract(data,'\$.paidAmount'),paid_amount,0)) paid,
          round(100*coalesce(json_extract(data,'\$.remaining'),remaining,0)) remaining
        FROM debts WHERE ${_exactWhere('debts')}),
      links AS MATERIALIZED (
        SELECT e.id,e.kind,min(d.id) did FROM entries e JOIN debt_rows d ON
         ((e.kind='records' AND d.rid=e.id) OR (e.kind='prosthetics' AND d.pid=e.id))
        WHERE e.debt AND NOT e.payment GROUP BY e.id,e.kind),
      money AS (
        SELECT e.gross,coalesce(d.paid,e.gross) paid FROM entries e
          LEFT JOIN links l ON e.id=l.id AND e.kind=l.kind
          LEFT JOIN debt_rows d ON l.did=d.id WHERE NOT e.payment
        UNION ALL SELECT gross,paid FROM debt_rows d WHERE NOT EXISTS
          (SELECT 1 FROM links l WHERE l.did=d.id))
      SELECT coalesce(sum(gross),0) gross,coalesce(sum(paid),0) paid,
        (SELECT count(*) FROM entries WHERE NOT debt AND NOT analysis) n,
        (SELECT count(*) FROM debt_rows WHERE status IS NOT 'paid') unpaid,
        (SELECT coalesce(sum(remaining),0) FROM debt_rows) remaining,
        (EXISTS(SELECT 1 FROM entries WHERE _dirty=1) OR
          EXISTS(SELECT 1 FROM debt_rows WHERE _dirty=1)) dirty FROM money""",
      [for (var i = 0; i < 3; i++) ..._exactParams(scope)],
    ).single;
    int n(String name) => (row[name] as num).toInt();
    return (
      count: n('n'),
      unpaid: n('unpaid'),
      gross: n('gross'),
      paid: n('paid'),
      remaining: n('remaining'),
      dirty: n('dirty') == 1,
    );
  }

  PatientVisitPage readVisitPage(
    PatientReadScope scope, {
    PatientVisitCursor? cursor,
    int limit = 20,
  }) {
    if (limit < 1) {
      throw ArgumentError.value(limit, 'limit', 'must be positive');
    }
    if (cursor != null && !_sameVisitScope(cursor.scope, scope)) {
      throw StateError('Patient visit cursor belongs to another scope');
    }
    final startRevision = revision;
    final allowed = _checkVisitScope(scope, requireRevision: true);
    if (cursor != null && cursor.scopeRevision != startRevision) {
      throw StateError('Stale patient visit cursor');
    }

    if (scope.exactRegistry) return _exactVisits(scope, cursor, limit);
    final params = <Object?>[];
    final profileCte = _visitScopeCte(scope, allowed, params);
    final seek = cursor == null
        ? ''
        : '''WHERE date_key < ?
          OR (date_key = ? AND activity_key < ?)
          OR (date_key = ? AND activity_key = ?
              AND id_sort < pr_visit_sort_text(?))
          OR (date_key = ? AND activity_key = ?
              AND id_sort = pr_visit_sort_text(?) AND kind_rank > ?)''';
    if (cursor != null) {
      final rank = cursor.kind == 'r' ? 0 : 1;
      params.addAll([
        cursor.dateKey,
        cursor.dateKey,
        cursor.activityKey,
        cursor.dateKey,
        cursor.activityKey,
        cursor.id,
        cursor.dateKey,
        cursor.activityKey,
        cursor.id,
        rank,
      ]);
    }
    params.addAll([limit + 1, limit, limit, limit]);

    final rows = _query('''$profileCte,
      visits AS MATERIALIZED (
        SELECT kind, seq,
          pr_typed_text(json_extract(payload, '\$.id'),
            json_type(payload, '\$.id')) id_text,
          pr_visit_date(json_extract(payload, '\$.date'),
            json_type(payload, '\$.date')) date_key,
          pr_visit_activity(json_extract(payload, '\$._activityAt'),
            json_type(payload, '\$._activityAt'),
            json_extract(payload, '\$.date'),
            json_type(payload, '\$.date')) activity_key,
          pr_visit_sort_text(pr_typed_text(json_extract(payload, '\$.id'),
            json_type(payload, '\$.id'))) id_sort,
          CASE kind WHEN 0 THEN 0 ELSE 1 END kind_rank
        FROM scoped
        WHERE kind < 2 AND ${_visibleVisitSql('payload')}
      ),
      candidates AS MATERIALIZED (
        SELECT * FROM visits $seek
        ORDER BY date_key DESC, activity_key DESC, id_sort DESC, kind_rank ASC
        LIMIT ?
      )
      SELECT c.ordinal, c.kind, c.seq, c.date_key, c.activity_key,
        c.id_text,
        CASE WHEN c.ordinal <= ? THEN
          CASE c.kind WHEN 0 THEN json_object(${_jsonObjectFields('r', 'records')})
            ELSE json_object(${_jsonObjectFields('p', 'prosthetics')}) END
          ELSE NULL END row_json
      FROM (
        SELECT candidates.*, row_number() OVER (
          ORDER BY date_key DESC, activity_key DESC, id_sort DESC,
            kind_rank ASC) ordinal FROM candidates
      ) c
      LEFT JOIN records r ON c.kind = 0 AND r.rowid = c.seq AND c.ordinal <= ?
      LEFT JOIN prosthetics p ON c.kind = 1 AND p.rowid = c.seq AND c.ordinal <= ?
      ORDER BY c.ordinal''', params);

    if (scope.ownerUid != db.getOwnerUid() || startRevision != revision) {
      throw StateError('Patient scope changed during visit read');
    }
    final hasMore = rows.length > limit;
    final items = <Row>[];
    for (final row in rows.take(limit)) {
      final decoded = (jsonDecode(row['row_json'] as String) as Map)
          .cast<String, Object?>();
      final item = parseRowDataInPlace(decoded);
      item['_kind'] = row['kind'] == 0 ? 'r' : 'p';
      items.add(item);
    }
    final nextCursor = hasMore && rows.length >= limit
        ? PatientVisitCursor(
            dateKey: rows[limit - 1]['date_key'] as num,
            activityKey: rows[limit - 1]['activity_key'] as num,
            id: rows[limit - 1]['id_text'] as String,
            kind: rows[limit - 1]['kind'] == 0 ? 'r' : 'p',
            scope: scope,
          )
        : null;
    return PatientVisitPage(items: items, cursor: nextCursor, hasMore: hasMore);
  }

  /// Reads debt/report context only for one bounded page of visible visit keys
  /// (at most 20). Debts and installment payment rows stay inside the same
  /// live scope.
  Map<PatientVisitKey, PatientVisitContext> readVisitContexts(
    PatientReadScope scope,
    List<PatientVisitKey> keys,
  ) {
    if (keys.length > 20) {
      throw ArgumentError.value(keys.length, 'keys', 'at most 20 visit keys');
    }
    for (final key in keys) {
      if (key.kind != 'r' && key.kind != 'p') {
        throw ArgumentError.value(key.kind, 'kind', 'expected r or p');
      }
    }
    if (keys.isEmpty) return const {};

    final startRevision = revision;
    final allowed = _checkVisitScope(scope, requireRevision: true);
    final params = <Object?>[];
    final cte = _visitScopeCte(scope, allowed, params, requested: keys);
    params.add(
      jsonEncode([
        for (final key in keys.toSet()) {'kind': key.kind, 'id': key.id},
      ]),
    );
    final linkRows = _query('''$cte,
      requested AS MATERIALIZED (
        SELECT s.kind, s.seq, s.id_text, s.id_key, s.payload,
          pr_typed_truth(json_extract(s.payload, '\$.isDebtPayment'),
            json_type(s.payload, '\$.isDebtPayment')) is_payment,
          pr_typed_text(json_extract(s.payload, '\$.debtId'),
            json_type(s.payload, '\$.debtId')) payment_id
        FROM scoped s JOIN json_each(?) requested_key
          ON json_extract(requested_key.value, '\$.kind') =
               CASE s.kind WHEN 0 THEN 'r' ELSE 'p' END
          AND json_extract(requested_key.value, '\$.id') = s.id_text
        WHERE s.kind < 2 AND ${_visibleVisitSql('s.payload')}
      ),
      context_links AS MATERIALIZED (
        SELECT v.kind, v.seq, v.id_text, v.is_payment, v.payment_id,
          CASE WHEN v.kind = 0 THEN (
            SELECT d.seq FROM scoped d WHERE d.kind = 2
              AND pr_typed_key(json_extract(d.payload, '\$.recordId'),
                json_type(d.payload, '\$.recordId')) = v.id_key
            ORDER BY d.seq LIMIT 1
          ) ELSE (
            SELECT d.seq FROM scoped d WHERE d.kind = 2
              AND pr_typed_key(json_extract(d.payload, '\$.prostheticId'),
                json_type(d.payload, '\$.prostheticId')) = v.id_key
            ORDER BY d.seq LIMIT 1
          ) END linked_seq,
          CASE WHEN v.kind = 0 AND v.is_payment = 1 AND v.payment_id <> ''
            THEN (SELECT d.seq FROM scoped d WHERE d.kind = 2
              AND pr_typed_text(json_extract(d.payload, '\$.id'),
                json_type(d.payload, '\$.id')) = v.payment_id
              ORDER BY d.seq LIMIT 1)
            ELSE NULL END payment_seq
        FROM requested v
      )
      SELECT * FROM context_links ORDER BY kind, seq''', params);

    final debtSeqs = <int>{
      for (final row in linkRows) ...[
        if (row['linked_seq'] is int) row['linked_seq'] as int,
        if (row['payment_seq'] is int) row['payment_seq'] as int,
      ],
    };
    final debts = _hydrateScopedDebts(debtSeqs, allowed);

    final paymentDebtBySeq = <int, Row>{
      for (final row in linkRows)
        if (row['payment_seq'] is int &&
            debts.containsKey(row['payment_seq'] as int))
          row['payment_seq'] as int: debts[row['payment_seq'] as int]!,
    };
    final needFallbackRecords = <String>{};
    for (final debt in paymentDebtBySeq.values) {
      for (final installment in _activeInstallments(debt)) {
        if (_installmentMillis(installment['createdAt']) == 0 ||
            _installmentMillis(installment['date']) == 0) {
          final recordId = installment['recordId'];
          if (jsTruthy(recordId)) needFallbackRecords.add('$recordId');
        }
      }
    }
    final fallbackRecords = needFallbackRecords.isEmpty
        ? const <String, Row>{}
        : _readScopedInstallmentRecords(scope, allowed, needFallbackRecords);

    if (scope.ownerUid != db.getOwnerUid() || startRevision != revision) {
      throw StateError('Patient scope changed during visit context read');
    }
    final result = <PatientVisitKey, PatientVisitContext>{};
    for (final row in linkRows) {
      final kind = row['kind'] == 0 ? 'r' : 'p';
      final key = PatientVisitKey(kind: kind, id: row['id_text'] as String);
      final paymentSeq = row['payment_seq'];
      final paymentDebt = paymentSeq is int ? debts[paymentSeq] : null;
      final isPayment = row['is_payment'] == 1 && row['payment_id'] != '';
      final seq = isPayment
          ? _installmentSequence(
              paymentDebt,
              row['id_text'] as String,
              fallbackRecords,
            )
          : null;
      result[key] = PatientVisitContext(
        linkedDebt: row['linked_seq'] is int
            ? debts[row['linked_seq'] as int]
            : null,
        paymentDebt: paymentDebt,
        installmentLabel: seq == null ? '' : 'دفعة $seq',
      );
    }
    return Map.unmodifiable(result);
  }

  /// Re-reads the current eligible visit immediately before an action. Unlike
  /// a page read, this deliberately does not require the caller's old revision;
  /// it applies the present owner/member/clinic/identity fences and returns a
  /// fresh row, or null if the visit is no longer eligible.
  Row? readVisit(PatientReadScope scope, PatientVisitKey key) {
    if (key.kind != 'r' && key.kind != 'p') {
      throw ArgumentError.value(key.kind, 'kind', 'expected r or p');
    }
    final startRevision = revision;
    final allowed = _checkVisitScope(scope, requireRevision: false);
    final params = <Object?>[];
    final cte = _visitScopeCte(scope, allowed, params, requested: [key]);
    params.addAll([key.kind == 'r' ? 0 : 1, key.id]);
    final rows = _query('''$cte,
      selected AS MATERIALIZED (
        SELECT s.kind, s.seq FROM scoped s
        WHERE s.kind = ? AND s.id_text = ?
          AND ${_visibleVisitSql('s.payload')}
        ORDER BY s.seq LIMIT 1
      )
      SELECT CASE selected.kind WHEN 0 THEN
        json_object(${_jsonObjectFields('r', 'records')})
        ELSE json_object(${_jsonObjectFields('p', 'prosthetics')})
        END row_json, selected.kind
      FROM selected
      LEFT JOIN records r ON selected.kind = 0 AND r.rowid = selected.seq
        AND r._deleted = 0
      LEFT JOIN prosthetics p ON selected.kind = 1 AND p.rowid = selected.seq
        AND p._deleted = 0''', params);
    if (scope.ownerUid != db.getOwnerUid() || startRevision != revision) {
      throw StateError('Patient scope changed during fresh visit read');
    }
    if (rows.isEmpty) return null;
    final item = parseRowDataInPlace(
      (jsonDecode(rows.single['row_json'] as String) as Map)
          .cast<String, Object?>(),
    );
    item['_kind'] = key.kind;
    return item;
  }

  Set<String>? _checkVisitScope(
    PatientReadScope scope, {
    required bool requireRevision,
  }) {
    if (!identical(scope.databaseIdentity, databaseIdentity) ||
        scope.ownerUid != db.getOwnerUid() ||
        (requireRevision && scope.revision != revision)) {
      throw StateError('Stale patient read scope');
    }
    final allowed = _membership();
    if (scope.clinic.isNotEmpty &&
        allowed != null &&
        !allowed.contains(scope.clinic.trim())) {
      throw StateError('Patient clinic is not permitted');
    }
    if (scope.patientId.isEmpty) throw StateError('Patient no longer exists');
    final owner = db.ownerClause();
    final registryRows = _query(
      'SELECT * FROM patients WHERE id = ? AND _deleted = 0${owner.sql}',
      [scope.patientId, ...owner.params],
    );
    final patient = registryRows.isEmpty
        ? null
        : parseRowData(registryRows.single);
    if (patient == null) throw StateError('Patient no longer exists');
    final storedName = '${patient['name'] ?? ''}';
    final idName = scope.patientId.contains(':')
        ? scope.patientId.substring(scope.patientId.lastIndexOf(':') + 1)
        : scope.name;
    if (normAr(storedName).trim() != normAr(idName).trim() &&
        normAr(storedName).trim() != normAr(scope.name).trim()) {
      throw StateError('Patient identity no longer matches');
    }
    return allowed;
  }

  bool _sameVisitScope(PatientReadScope a, PatientReadScope b) =>
      identical(a.databaseIdentity, b.databaseIdentity) &&
      a.ownerUid == b.ownerUid &&
      a.patientId == b.patientId &&
      a.exactRegistry == b.exactRegistry &&
      a.name == b.name &&
      a.clinic == b.clinic &&
      a.identity == b.identity &&
      a.revision == b.revision;

  String _visitScopeCte(
    PatientReadScope scope,
    Set<String>? allowed,
    List<Object?> params, {
    List<PatientVisitKey>? requested,
  }) {
    if (scope.exactRegistry) {
      final parts = <String>[];
      for (final (kind, table) in ['records', 'prosthetics', 'debts'].indexed) {
        params.addAll(_exactParams(scope));
        final narrow = requested != null && kind < 2;
        if (narrow) {
          params.add(
            jsonEncode([
              for (final k in requested)
                if (k.kind == (kind == 0 ? 'r' : 'p')) k.id,
            ]),
          );
        }
        // Current writes split scalar fields into columns. Historical rows
        // may still have them inside the JSON. Preserve explicit JSON values.
        final payload = kind == 0
            ? r"""json_insert(coalesce(data,'{}'),'$.id',id,'$.date',date,
                '$.amount',amount,'$.isDebt',isDebt,'$.isDebtPayment',isDebtPayment,
                '$.debtId',debtId)"""
            : r"""json_insert(coalesce(data,'{}'),'$.id',id)""";
        // Probe the primary key for at most 20 IDs, then validate every
        // selected row. SQLite otherwise prefers scanning all visits for
        // patient_id and testing each one for membership in the short list.
        final source = narrow ? '$table NOT INDEXED' : table;
        final subset = narrow
            ? 'AND rowid IN (SELECT rowid FROM $table WHERE id IN '
                '(SELECT value FROM json_each(?)))'
            : '';
        parts.add(
          """SELECT $kind kind,rowid seq,id id_text,pr_typed_key(id,'text') id_key,
          $payload payload FROM $source WHERE ${_exactWhere(table)} $subset""",
        );
      }
      return "WITH scoped AS MATERIALIZED (${parts.join(' UNION ALL ')})";
    }
    final phones = _profilePhones(scope, allowed);
    if (phones == null) {
      final roots = _profileRoots(scope, allowed, params, phones: false);
      params.addAll([scope.clinic, scope.clinic, scope.name]);
      return '''$roots, scoped AS MATERIALIZED (
        SELECT kind, seq, payload,
          pr_typed_text(json_extract(payload, '\$.id'), json_type(payload, '\$.id')) id_text,
          pr_typed_key(json_extract(payload, '\$.id'), json_type(payload, '\$.id')) id_key
        FROM roots WHERE (? = '' OR payload -> '\$.clinic' = json_quote(?))
          AND trim(pr_typed_text(json_extract(payload, '\$.name'),
                json_type(payload, '\$.name')), $_trimCharsSql) = pr_trim(?)
      )''';
    }
    final identity = _identity(
      allowed,
      params,
      profile: scope,
      profilePhones: phones,
    );
    final alias = scope.patientId.trim().split(':').last;
    params.addAll([
      scope.patientId,
      alias,
      scope.clinic,
      scope.clinic,
      scope.identity,
      scope.identity,
      scope.name,
    ]);
    final localResolve = _resolve('eligible', 'local_', 'second_iph');
    return '''$identity,
      raw_scope AS MATERIALIZED (
        SELECT * FROM resolved WHERE is_root = 1
          AND (stored_pid = ? OR stored_name = ?)
          AND (? = '' OR payload -> '\$.clinic' = json_quote(?))
      ),
      identity_stats AS MATERIALIZED (
        SELECT count(DISTINCT nullif(iph, '')) phone_count FROM raw_scope
      ),
      effective AS MATERIALIZED (
        SELECT CASE WHEN phone_count >= 2 AND ? <> '' THEN ? ELSE '' END ident,
          phone_count FROM identity_stats
      ),
      eligible AS MATERIALIZED (
        SELECT r.* FROM raw_scope r CROSS JOIN effective e
        WHERE e.ident = '' OR (e.ident = 'none' AND iph = '')
          OR e.ident = 'p:' || iph
      )$localResolve,
      scoped AS MATERIALIZED (
        SELECT l.*, e.ident effective_identity, e.phone_count,
          pr_typed_text(json_extract(l.payload, '\$.id'),
            json_type(l.payload, '\$.id')) id_text
        FROM local_resolved l CROSS JOIN effective e
        WHERE l.nm = pr_trim(?)
          AND (e.ident = '' OR (e.ident = 'none' AND second_iph = '')
            OR e.ident = 'p:' || second_iph)
      )''';
  }

  String _visibleVisitSql(String payload) =>
      "pr_typed_truth(json_extract($payload, '\$.isDebt'), "
      "json_type($payload, '\$.isDebt')) = 0 AND "
      "pr_typed_truth(json_extract($payload, '\$.isAnalysis'), "
      "json_type($payload, '\$.isAnalysis')) = 0";

  String _jsonObjectFields(String alias, String table) {
    final columns = _columns.putIfAbsent(
      table,
      () => {
        for (final row in _query('PRAGMA table_info($table)'))
          row['name'] as String,
      },
    );
    return columns
        .map(
          (column) => "'${column.replaceAll("'", "''")}', $alias.\"$column\"",
        )
        .join(', ');
  }

  Map<int, Row> _hydrateScopedDebts(Set<int> seqs, Set<String>? allowed) {
    if (seqs.isEmpty) return const {};
    final owner = db.ownerClause();
    final params = <Object?>[jsonEncode(seqs.toList()), ...owner.params];
    final memberSql = allowed == null
        ? ''
        : " AND pr_in_set(pr_trim(pr_text(${_fieldToken('d', 'debts', 'clinic')})), ?) = 1";
    if (allowed != null) params.add(jsonEncode(allowed.toList()));
    final rows = _query('''SELECT d.rowid seq,
      json_object(${_jsonObjectFields('d', 'debts')}) row_json
      FROM debts d WHERE d.rowid IN (SELECT value FROM json_each(?))
        AND d._deleted = 0${owner.sql}$memberSql''', params);
    return {
      for (final row in rows)
        row['seq'] as int: parseRowDataInPlace(
          (jsonDecode(row['row_json'] as String) as Map)
              .cast<String, Object?>(),
        ),
    };
  }

  List<Map<String, Object?>> _activeInstallments(Row? debt) {
    final raw = debt?['installments'];
    if (raw is! List) return const [];
    return [
      for (final value in raw)
        if (value is Map && !jsTruthy(value['_deleted']))
          Map<String, Object?>.from(value),
    ];
  }

  num _installmentMillis(Object? value) {
    final number = num.tryParse('$value');
    if (number != null && number > 0) return number;
    if (value is String && value.isNotEmpty) {
      return DateTime.tryParse(value)?.millisecondsSinceEpoch ?? 0;
    }
    return 0;
  }

  num _installmentEntryKey(
    Map<String, Object?> installment,
    Map<String, Row> records,
  ) {
    final created = _installmentMillis(installment['createdAt']);
    if (created > 0) return created;
    final record = records['${installment['recordId'] ?? ''}'];
    if (record != null) {
      final activity = _installmentMillis(record['_activityAt']);
      if (activity > 0) return activity;
      final modified = _installmentMillis(record['_mod']);
      if (modified > 0) return modified;
    }
    return _installmentMillis(installment['date']);
  }

  int _installmentSequence(
    Row? debt,
    String recordId,
    Map<String, Row> records,
  ) {
    final active = _activeInstallments(debt);
    if (active.isEmpty) return 1;
    final sorted = [...active]
      ..sort((a, b) {
        final aDate = _installmentMillis(a['date']);
        final bDate = _installmentMillis(b['date']);
        final aKey = aDate > 0 ? aDate : _installmentEntryKey(a, records);
        final bKey = bDate > 0 ? bDate : _installmentEntryKey(b, records);
        if (aKey != bKey) return aKey.compareTo(bKey);
        final aEntry = _installmentEntryKey(a, records);
        final bEntry = _installmentEntryKey(b, records);
        if (aEntry != bEntry) return aEntry.compareTo(bEntry);
        return '${a['id'] ?? ''}'.compareTo('${b['id'] ?? ''}');
      });
    for (var i = 0; i < sorted.length; i++) {
      final installment = sorted[i];
      if ('${installment['recordId'] ?? ''}' == recordId ||
          '${installment['id'] ?? ''}' == recordId) {
        return i + 1;
      }
    }
    return sorted.length;
  }

  Map<String, Row> _readScopedInstallmentRecords(
    PatientReadScope scope,
    Set<String>? allowed,
    Set<String> ids,
  ) {
    final params = <Object?>[];
    final cte = _visitScopeCte(
      scope,
      allowed,
      params,
      requested: [for (final id in ids) PatientVisitKey(kind: 'r', id: id)],
    );
    params.add(jsonEncode(ids.toList()));
    final rows = _query('''$cte
      SELECT seq, id_text, payload FROM scoped
      WHERE kind = 0 AND id_text IN (SELECT value FROM json_each(?))
      ORDER BY seq''', params);
    final byId = <String, Row>{};
    for (final row in rows) {
      byId[row['id_text'] as String] =
          (jsonDecode(row['payload'] as String) as Map).cast<String, Object?>();
    }
    return byId;
  }

  /// Only schema names are cached, never rows or patient identities.
  String _source(
    String table,
    int kind,
    List<Object?> params, {
    required bool selectNames,
    bool phonesOnly = false,
  }) {
    final columns = _columns.putIfAbsent(
      table,
      () => {
        for (final r in _query('PRAGMA table_info($table)'))
          r['name'] as String,
      },
    );
    String value(String field) {
      final type = "json_type(j, '\$.$field')";
      final extracted = "json_extract(j, '\$.$field')";
      final fallback = columns.contains(field) ? field : 'NULL';
      return "CASE WHEN $type IS NOT NULL THEN CASE "
          "WHEN $type IN ('array', 'object') THEN json($extracted) "
          "WHEN $type = 'true' THEN json('true') "
          "WHEN $type = 'false' THEN json('false') "
          "WHEN $type = 'null' THEN json('null') "
          "ELSE json_quote($extracted) END ELSE $fallback END";
    }

    // Invalid/non-object JSON follows parseRowData: retain column values. The
    // source JSONB remains entirely within SQLite and never enters a callback.
    final identityFields = {
      'id',
      'name',
      'clinic',
      'phone',
      'phone2',
      'patient_id',
      '_t',
      'isDebt',
      'isDebtPayment',
      'debtId',
      'recordId',
      'prostheticId',
      'analysisOf',
    };
    if (phonesOnly) {
      return '''SELECT $kind kind, seq, id storage_id,
        patient_id stored_pid, patient_name stored_name,
        json_object(${identityFields.map((f) => "'$f', ${value(f)}").join(',')}) payload,
        is_root, is_lookup FROM ${table}_json''';
    }
    final selected = selectNames
        ? 'is_root = 1'
        : '''EXISTS (SELECT 1 FROM request
            WHERE patient_id = pid OR patient_name = alias)''';
    return '''SELECT $kind kind, seq, id storage_id,
      patient_id stored_pid, patient_name stored_name,
      CASE WHEN $kind = 2 OR $selected THEN json_object(${_fields.map((f) => "'$f', ${value(f)}").join(',')},
        '_hasReport', CASE WHEN json_type(j, '\$._hasReport') NOT IN ('null')
          THEN json(j -> '\$._hasReport')
          ELSE CASE WHEN json_type(j, '\$.report') = 'array'
            THEN json_array_length(j, '\$.report') > 0
          WHEN json_type(j, '\$.report.entries') = 'array'
            AND json_type(j, '\$.report') = 'object'
             THEN json_array_length(j, '\$.report.entries') > 0 ELSE 0 END END)
        ELSE json_object(${identityFields.map((f) => "'$f', ${value(f)}").join(',')}) END payload,
      is_root, is_lookup
      FROM ${table}_json''';
  }

  String _fieldToken(String alias, String table, String field) {
    final columns = _columns.putIfAbsent(
      table,
      () => {
        for (final r in _query('PRAGMA table_info($table)'))
          r['name'] as String,
      },
    );
    final fallback = columns.contains(field) ? '$alias.$field' : 'NULL';
    return "CASE WHEN json_type($alias.data, '\$.$field') IS NOT NULL "
        "THEN json($alias.data -> '\$.$field') ELSE json_quote($fallback) END";
  }

  String? _prefixUpperBound(String prefix) {
    final codePoints = prefix.runes.toList();
    for (var i = codePoints.length - 1; i >= 0; i--) {
      final cp = codePoints[i];
      if (cp >= 0x10ffff) continue;
      codePoints.length = i + 1;
      codePoints[i] = cp == 0xd7ff ? 0xe000 : cp + 1;
      return String.fromCharCodes(codePoints);
    }
    return null;
  }

  bool _mayMatchNonTextName(String name) =>
      num.tryParse(name) != null ||
      name == 'true' ||
      name == 'false' ||
      name.startsWith('[') ||
      name.startsWith('{');

  String _eligible(String alias, String table, {required bool memberScoped}) {
    final owner =
        '''$alias._deleted = 0
      AND (+$alias.owner_uid = (SELECT owner_uid FROM request)
        OR +$alias.owner_uid IS NULL)''';
    if (!memberScoped) return owner;
    return '''$owner AND pr_in_set(
      pr_trim(${_fieldToken(alias, table, 'clinic')}),
      (SELECT allowed FROM request))''';
  }

  /// Root rows are selected through the existing JSON-name indexes. Exact
  /// strings use the expression unchanged; trimmed text uses bounded prefix
  /// ranges. Only unusual requested names that can match JSON non-text values
  /// enable a separate compatibility scan. Only owner/member-eligible typed
  /// ancestors are materialized for identity; no owner-wide history relation
  /// is built.
  String _identity(
    Set<String>? allowed,
    List<Object?> params, {
    PatientReadScope? profile,
    Set<String>? names,
    bool phonesOnly = false,
    String? profilePhones,
  }) {
    final nameRanges = names == null
        ? null
        : jsonEncode([
            // A lower/upper range is an indexable superset for names whose
            // only difference is Dart-trimmed whitespace at the end.
            for (final name in names.map((n) => n.trim()).toSet())
              if (name.isNotEmpty)
                {'lower': name, 'upper': ?_prefixUpperBound(name)},
            // Leading trim characters use disjoint bounded ranges, matching
            // rowsByTrimmedName without wrapping the indexed expression.
            for (final (cp, nextCp) in _trimInitials)
              {
                'lower': String.fromCharCode(cp),
                'upper': String.fromCharCode(nextCp),
              },
          ]);
    params.addAll([
      names == null ? null : jsonEncode(names.toList()),
      profile?.patientId,
      profile?.exactRegistry == true
          ? null
          : profile?.patientId.trim().split(':').last,
      db.getOwnerUid(),
      allowed == null ? null : jsonEncode(allowed.toList()),
      nameRanges,
    ]);

    final roots = <String>[];
    for (final (kind, table) in [
      (0, 'records'),
      (1, 'prosthetics'),
      (2, 'debts'),
    ]) {
      final alias = 'root$kind';
      final selected = names == null
          ? '''(SELECT names FROM request) IS NULL AND
              ($alias.patient_id = (SELECT pid FROM request) OR
               ($alias.patient_name = (SELECT alias FROM request) AND NOT EXISTS
                (SELECT 1 FROM patients linked WHERE linked.id = $alias.patient_id)))'''
          : '''(SELECT names FROM request) IS NOT NULL AND
              pr_trim(pr_text(${_fieldToken(alias, table, 'name')}))
                IN (SELECT value FROM json_each((SELECT names FROM request)))''';
      final nameIndex = switch (table) {
        'records' => 'idx_records_jname_read',
        'prosthetics' => 'idx_pros_jname_read',
        _ => 'idx_debts_jname_read',
      };
      final index = names == null ? '' : ' INDEXED BY $nameIndex';
      if (names == null) {
        roots.add(
          'SELECT $kind kind, $alias.rowid seq FROM $table AS $alias '
          'WHERE ${_eligible(alias, table, memberScoped: allowed != null)} AND $selected',
        );
      } else {
        // Keep the exact raw-name seek on the stored expression index. Bounded
        // prefix ranges cover both trailing variants and names beginning with
        // Unicode trim characters; a residual trim checks equivalence without
        // normalizing or scanning the full name index.
        final nameExpr = "json_extract($alias.data, '\$.name')";
        final eligible = _eligible(alias, table, memberScoped: allowed != null);
        final indexed =
            '''SELECT $kind kind, $alias.rowid seq
          FROM $table AS $alias$index
          WHERE $eligible AND json_type($alias.data, '\$.name') = 'text'
            AND $nameExpr IN
            (SELECT value FROM json_each((SELECT names FROM request)))''';
        final trimmed =
            '''SELECT $kind kind, $alias.rowid seq
          FROM json_each((SELECT name_ranges FROM request)) nr
          CROSS JOIN $table AS $alias$index
          WHERE $eligible AND typeof($nameExpr) = 'text'
            AND $nameExpr >= json_extract(nr.value, '\$.lower')
            AND $nameExpr < json_extract(nr.value, '\$.upper')
            AND trim($nameExpr, $_trimCharsSql) IN
              (SELECT value FROM json_each((SELECT names FROM request)))''';
        final unboundedPrefix =
            names.any((name) => _prefixUpperBound(name.trim()) == null)
            ? '''UNION SELECT $kind kind, $alias.rowid seq
          FROM json_each((SELECT name_ranges FROM request)) nr
          CROSS JOIN $table AS $alias$index
          WHERE $eligible AND typeof($nameExpr) = 'text'
            AND json_type(nr.value, '\$.upper') IS NULL
            AND $nameExpr >= json_extract(nr.value, '\$.lower')
            AND trim($nameExpr, $_trimCharsSql) IN
              (SELECT value FROM json_each((SELECT names FROM request)))'''
            : '';
        final hasNameColumn = _columns
            .putIfAbsent(
              table,
              () => {
                for (final r in _query('PRAGMA table_info($table)'))
                  r['name'] as String,
              },
            )
            .contains('name');
        var alternatives = '$indexed UNION $trimmed $unboundedPrefix';
        if (hasNameColumn) {
          // Only a missing JSON member may fall back to a legacy `name`
          // column. Explicit JSON null is authoritative and must not be
          // replaced by a column value; a valid non-object JSON blob has no
          // member and follows the same fallback rule when that column exists.
          final fallback =
              '''SELECT $kind kind, $alias.rowid seq
            FROM $table AS $alias
            WHERE ${_eligible(alias, table, memberScoped: allowed != null)}
              AND json_type($alias.data, '\$.name') IS NULL
              AND trim($alias.name, $_trimCharsSql) IN
                (SELECT value FROM json_each((SELECT names FROM request)))''';
          alternatives += ' UNION $fallback';
        }
        if (names.any(_mayMatchNonTextName)) {
          // JSON numbers, booleans, arrays, and objects have legacy Dart
          // stringification semantics that cannot use a text expression seek.
          // Keep this exceptional compatibility branch out of ordinary names.
          // Missing and explicit-null members are excluded above; malformed
          // JSON is rejected by the name expression indexes at storage time.
          final nonText =
              '''SELECT $kind kind, $alias.rowid seq FROM $table AS $alias
            WHERE ${_eligible(alias, table, memberScoped: allowed != null)}
              AND json_type($alias.data, '\$.name') NOT IN ('text', 'null')
              AND pr_trim(pr_text(${_fieldToken(alias, table, 'name')}))
                IN (SELECT value FROM json_each((SELECT names FROM request)))''';
          alternatives += ' UNION $nonText';
        }
        roots.add('SELECT kind, seq FROM ($alternatives)');
      }
    }

    const targets = {
      'debtId': ('debts', 2),
      'recordId': ('records', 0),
      'prostheticId': ('prosthetics', 1),
      'analysisOf': ('records', 0),
    };
    final walk = <String>[];
    if (profile == null || phonesOnly) {
      for (final (kind, currentTable) in [
        (0, 'records'),
        (1, 'prosthetics'),
        (2, 'debts'),
      ]) {
        for (final link in targets.entries) {
          final (parentTable, parentKind) = link.value;
          final current = 'cur$kind${link.key}';
          final parent = 'par$kind${link.key}';
          final key = 'pr_id(${_fieldToken(current, currentTable, link.key)})';
          final parentKey = 'pr_id(${_fieldToken(parent, parentTable, 'id')})';
          walk.add(
            '''SELECT $parentKind, $parent.rowid
            FROM closure c
            JOIN $currentTable AS $current ON $current.rowid = c.seq
            JOIN $parentTable AS $parent ON $parent.id = $key
            WHERE c.kind = $kind AND $key NOT IN ('', 'null')
              AND $parentKey = $key AND ${_eligible(parent, parentTable, memberScoped: allowed != null)}''',
          );
        }
      }
    }

    String payloadValue(String field) => "json_extract(payload, '\$.$field')";
    String payloadType(String field) => "json_type(payload, '\$.$field')";
    String typedText(String field) =>
        'pr_typed_text(${payloadValue(field)}, ${payloadType(field)})';
    String typedKey(String field) =>
        'pr_typed_key(${payloadValue(field)}, ${payloadType(field)})';
    String typedTruth(String field) =>
        'pr_typed_truth(${payloadValue(field)}, ${payloadType(field)})';

    final raw = [
      for (final (kind, table) in [
        (0, 'records'),
        (1, 'prosthetics'),
        (2, 'debts'),
      ])
        '''${table}_json AS MATERIALIZED (
          SELECT t.rowid seq, ${_columnsFor(table)},
            jsonb(CASE WHEN json_valid(t.data) THEN t.data ELSE '{}' END) j,
            ids.is_root, ids.is_lookup
          FROM $table t JOIN source_ids ids
            ON ids.kind = $kind AND ids.seq = t.rowid)''',
    ].join(',');
    final sources = [
      for (final (kind, table) in [
        (0, 'records'),
        (1, 'prosthetics'),
        (2, 'debts'),
      ])
        _source(
          table,
          kind,
          params,
          selectNames: names != null,
          phonesOnly: phonesOnly,
        ),
    ].join(' UNION ALL ');

    final String resolved;
    if (profile == null || phonesOnly) {
      resolved =
          "identity_anchor AS (SELECT 1) ${_resolve('projected', '', 'iph', roots: 'is_root = 1')}";
    } else if (profilePhones == null) {
      resolved = "resolved AS MATERIALIZED (SELECT *, '' iph FROM projected)";
    } else {
      params.add(profilePhones);
      resolved = '''phones AS MATERIALIZED (
        SELECT json_extract(value, '\$[0]') k, json_extract(value, '\$[1]') s,
          json_extract(value, '\$[2]') iph FROM json_each(?)
        ), resolved AS MATERIALIZED (
          SELECT p.*, h.iph FROM projected p JOIN phones h ON h.k=p.kind AND h.s=p.seq
        )''';
    }
    return '''WITH RECURSIVE request(names, pid, alias, owner_uid, allowed, name_ranges)
      AS (VALUES (?, ?, ?, ?, ?, ?)),
    root_ids(kind, seq) AS MATERIALIZED (${roots.join(' UNION ALL ')}),
    closure(kind, seq) AS (
      SELECT kind, seq FROM root_ids
      ${walk.isEmpty ? '' : 'UNION ${walk.join(' UNION ')}'}
    ),
    source_ids(kind, seq, is_root, is_lookup) AS MATERIALIZED (
      SELECT kind, seq, max(is_root), max(is_lookup) FROM (
        SELECT kind, seq, 1 is_root, 0 is_lookup FROM root_ids
        UNION ALL SELECT kind, seq, 0, 0 FROM closure
      ) GROUP BY kind, seq
    ),
    $raw,
    source(kind, seq, storage_id, stored_pid, stored_name, payload, is_root, is_lookup)
      AS MATERIALIZED ($sources),
     metadata AS MATERIALIZED (
       SELECT *,
          trim(${typedText('name')}, $_trimCharsSql) nm,
         ${typedText('name')} raw_name,
          trim(${typedText('clinic')}, $_trimCharsSql) cl,
         ${typedText('clinic')} raw_clinic,
         pr_typed_id(${payloadValue('id')}, ${payloadType('id')}) text_id,
         ${typedKey('id')} id_key,
         pr_typed_own(${payloadValue('phone')}, ${payloadType('phone')},
           ${payloadValue('patient_id')}, ${payloadType('patient_id')}) own,
         ${typedKey('recordId')} record_key,
         ${typedKey('prostheticId')} pros_key,
         ${typedTruth('isDebt')} debt,
         ${typedTruth('isDebtPayment')} payment,
         ${typedText('debtId')} debtId,
         ${typedText('recordId')} recordId,
         ${typedText('prostheticId')} prostheticId,
         ${typedText('analysisOf')} analysisOf
       FROM source),
     projected AS MATERIALIZED (SELECT * FROM metadata),
    $resolved,
    root_stats AS MATERIALIZED (SELECT count(*) root_stats FROM root_ids),
    closure_stats AS MATERIALIZED (SELECT count(*) closure_stats FROM closure)''';
  }

  String _columnsFor(String table) {
    final columns = _columns.putIfAbsent(
      table,
      () => {
        for (final r in _query('PRAGMA table_info($table)'))
          r['name'] as String,
      },
    );
    return {
      'id',
      'patient_id',
      'patient_name',
      ..._fields.where(columns.contains),
    }.join(',');
  }

  /// Explicit DFS with shared descendant visited state, an unseeded root and
  /// a fresh visited set per top-level branch, as in IdentityIndex.phoneOf.
  String _resolve(
    String source,
    String prefix,
    String phone, {
    String roots = '1',
  }) =>
      ''' ,
    ${prefix}targets AS MATERIALIZED (
      SELECT kind, text_id, max(seq) seq FROM $source GROUP BY kind, text_id),
    ${prefix}links AS MATERIALIZED (
       SELECT kind, seq, 1 priority, 2 tk, debtId tid FROM $source WHERE own = ''
       UNION ALL SELECT kind, seq, 2, 0, recordId FROM $source WHERE own = ''
       UNION ALL SELECT kind, seq, 3, 1, prostheticId FROM $source WHERE own = ''
       UNION ALL SELECT kind, seq, 4, 0, analysisOf FROM $source WHERE own = ''),
    ${prefix}edges AS MATERIALIZED (
      SELECT l.kind, l.seq, l.priority, p.kind pk, p.seq ps, p.own
      FROM ${prefix}links l JOIN ${prefix}targets t ON t.kind = l.tk AND t.text_id = l.tid
      JOIN $source p ON p.kind = t.kind AND p.seq = t.seq
      WHERE l.tid NOT IN ('', 'null') AND NOT (l.kind = p.kind AND l.seq = p.seq)),
    ${prefix}walk(rk, rs, kind, seq, priority, stack, seen, found) AS (
      SELECT kind, seq, kind, seq, 1, '[]', ',', '' FROM $source WHERE own = '' AND ($roots)
      UNION ALL
      SELECT w.rk, w.rs,
        CASE WHEN w.priority = 5 THEN json_extract(w.stack, '\$[#-1][0]') WHEN e.pk IS NOT NULL AND (json_array_length(w.stack) = 0 OR instr(w.seen, ',' || e.pk || ':' || e.ps || ',') = 0) THEN e.pk ELSE w.kind END,
        CASE WHEN w.priority = 5 THEN json_extract(w.stack, '\$[#-1][1]') WHEN e.pk IS NOT NULL AND (json_array_length(w.stack) = 0 OR instr(w.seen, ',' || e.pk || ':' || e.ps || ',') = 0) THEN e.ps ELSE w.seq END,
        CASE WHEN w.priority = 5 THEN json_extract(w.stack, '\$[#-1][2]') WHEN e.pk IS NOT NULL AND (json_array_length(w.stack) = 0 OR instr(w.seen, ',' || e.pk || ':' || e.ps || ',') = 0) THEN 1 ELSE w.priority + 1 END,
        CASE WHEN w.priority = 5 THEN json_remove(w.stack, '\$[#-1]') WHEN e.pk IS NOT NULL AND (json_array_length(w.stack) = 0 OR instr(w.seen, ',' || e.pk || ':' || e.ps || ',') = 0) THEN json_insert(w.stack, '\$[#]', json_array(w.kind, w.seq, w.priority + 1)) ELSE w.stack END,
        CASE WHEN e.pk IS NOT NULL AND (json_array_length(w.stack) = 0 OR instr(w.seen, ',' || e.pk || ':' || e.ps || ',') = 0) THEN (CASE WHEN json_array_length(w.stack) = 0 THEN ',' ELSE w.seen END) || e.pk || ':' || e.ps || ',' ELSE w.seen END,
        CASE WHEN e.pk IS NOT NULL AND (json_array_length(w.stack) = 0 OR instr(w.seen, ',' || e.pk || ':' || e.ps || ',') = 0) THEN e.own ELSE '' END
      FROM ${prefix}walk w LEFT JOIN ${prefix}edges e ON e.kind = w.kind AND e.seq = w.seq AND e.priority = w.priority
      WHERE w.found = '' AND (w.priority < 5 OR json_array_length(w.stack) > 0)),
    ${prefix}found AS MATERIALIZED (SELECT rk, rs, found FROM ${prefix}walk WHERE found <> ''),
    ${prefix}resolved AS MATERIALIZED (
      SELECT p.*, coalesce(nullif(p.own, ''), f.found, '') $phone FROM $source p
      LEFT JOIN ${prefix}found f ON f.rk = p.kind AND f.rs = p.seq)''';

  String _money(String domain, {required bool memberScoped}) =>
      ''',
    domain AS MATERIALIZED ($domain),
    debt_lookup AS MATERIALIZED (
      SELECT v.kind, v.id_key,
        CASE WHEN v.kind = 0 THEN (
          SELECT d0.rowid FROM debts d0 INDEXED BY idx_debts_jrecord
          WHERE json_extract(d0.data, '\$.recordId') IS json_extract(v.payload, '\$.id')
            AND json_type(d0.data, '\$.recordId') IS NOT NULL
            AND ((json_type(d0.data, '\$.recordId') IN ('integer', 'real')
                  AND json_type(v.payload, '\$.id') IN ('integer', 'real'))
              OR json_type(d0.data, '\$.recordId') = json_type(v.payload, '\$.id'))
            AND pr_typed_key(json_extract(d0.data, '\$.recordId'),
                  json_type(d0.data, '\$.recordId')) = v.id_key
            AND ${_eligible('d0', 'debts', memberScoped: memberScoped)}
          ORDER BY d0.rowid LIMIT 1)
        ELSE (
          SELECT d0.rowid FROM debts d0 INDEXED BY idx_debts_jpros
          WHERE json_extract(d0.data, '\$.prostheticId') IS json_extract(v.payload, '\$.id')
            AND json_type(d0.data, '\$.prostheticId') IS NOT NULL
            AND ((json_type(d0.data, '\$.prostheticId') IN ('integer', 'real')
                  AND json_type(v.payload, '\$.id') IN ('integer', 'real'))
              OR json_type(d0.data, '\$.prostheticId') = json_type(v.payload, '\$.id'))
            AND pr_typed_key(json_extract(d0.data, '\$.prostheticId'),
                  json_type(d0.data, '\$.prostheticId')) = v.id_key
            AND ${_eligible('d0', 'debts', memberScoped: memberScoped)}
          ORDER BY d0.rowid LIMIT 1) END debt_seq
      FROM (SELECT kind, id_key, payload FROM domain
        WHERE kind < 2 AND id_key IS NOT NULL GROUP BY kind, id_key) v),
    debt_values AS MATERIALIZED (
      SELECT l.kind, l.id_key,
        pr_typed_id(CASE WHEN json_type(d.data, '\$.id') IS NOT NULL
          THEN json_extract(d.data, '\$.id') ELSE d.id END,
          coalesce(json_type(d.data, '\$.id'), 'text')) debt_id,
        d.data -> '\$.paidAmount' paid
      FROM debt_lookup l JOIN debts d ON d.rowid = l.debt_seq
      WHERE l.debt_seq IS NOT NULL),
    rd AS MATERIALIZED (SELECT id_key record_key, debt_id text_id, paid
      FROM debt_values WHERE kind = 0),
    pd AS MATERIALIZED (SELECT id_key pros_key, debt_id text_id, paid
      FROM debt_values WHERE kind = 1),
    pros_ids AS MATERIALIZED (SELECT DISTINCT text_id FROM domain WHERE kind = 1),
    entries AS MATERIALIZED (
      SELECT v.*, (v.payload -> '\$._t' = '"p"' OR pi.text_id IS NOT NULL) is_pros,
        CASE WHEN v.payload -> '\$._t' = '"p"' OR pi.text_id IS NOT NULL THEN p.paid ELSE r.paid END debt_paid,
        CASE WHEN v.payload -> '\$._t' = '"p"' OR pi.text_id IS NOT NULL THEN p.text_id ELSE r.text_id END debt_id
      FROM domain v LEFT JOIN pros_ids pi ON pi.text_id = v.text_id
        LEFT JOIN rd r ON r.record_key = v.id_key
        LEFT JOIN pd p ON p.pros_key = v.id_key WHERE v.kind < 2),
    matched AS MATERIALIZED (SELECT DISTINCT debt_id FROM entries
      WHERE nm <> '' AND debt AND NOT payment),
    feed AS MATERIALIZED (
      SELECT *, 0 matched FROM entries
      UNION ALL SELECT *, 0 is_pros, NULL debt_paid, NULL debt_id,
        EXISTS (SELECT 1 FROM matched m WHERE m.debt_id = d.text_id) matched FROM domain d WHERE kind = 2)''';

  PatientReadTotals _totals(Map<String, Object?> r) => PatientReadTotals(
    total: patientReadNum(r['total']),
    grossTotal: patientReadNum(r['grossTotal']),
    debtTotal: patientReadNum(r['debtTotal']),
    debtRemaining: patientReadNum(r['debtRemaining']),
    labTotal: patientReadNum(r['labTotal']),
    labPaid: patientReadNum(r['labPaid']),
  );

  List<PatientCardRead> readCards({
    required List<String> names,
    required Set<String> clinics,
  }) {
    final allowed = _membership();
    final wanted = <String>{
      for (final name in names)
        if (name.trim().isNotEmpty) ...{name, name.trim()},
    };
    if (wanted.isEmpty) return const [];
    ensurePatientCardRootIndexes(db);
    final params = <Object?>[];
    final identity = _identity(allowed, params, names: wanted);
    params.addAll([jsonEncode(wanted.toList()), jsonEncode(clinics.toList())]);
    final rows = _query(
      '''$identity${_money('SELECT * FROM resolved WHERE is_root = 1', memberScoped: allowed != null)},
      splits AS MATERIALIZED (SELECT nm, cl, count(DISTINCT nullif(iph, '')) phones FROM resolved
        WHERE is_root = 1 AND nm IN (SELECT value FROM request, json_each(names)) GROUP BY nm, cl),
      selected AS MATERIALIZED (
        SELECT f.*,
          CASE WHEN s.phones >= 2 THEN CASE WHEN iph = '' THEN 'none' ELSE 'p:' || iph END ELSE '' END ident,
          json_set(f.payload, '\$._badge',
            f.payload -> '\$.name' = json_quote(nm) AND raw_clinic = cl
              AND (f.payload -> '\$.status' IS NULL OR f.payload -> '\$.status' <> '"paid"')) fold_payload
        FROM feed f JOIN splits s USING(nm, cl)
        WHERE is_root = 1 AND nm IN (SELECT value FROM json_each(?))
          AND (json_array_length(?) = 0 OR cl IN (SELECT value FROM json_each(?)))),
      cards AS MATERIALIZED (
        SELECT nm, cl, ident,
          min(kind * 1000000000000 + seq) source_order,
          pr_fold(${patientReadFoldProjection('fold_payload')},
            kind, coalesce(is_pros, 0), debt_paid, matched, 1, 0, 0, NULL,
            length(CAST(fold_payload AS BLOB)) ORDER BY kind, seq) folded
        FROM selected GROUP BY nm, cl, ident),
      phone_groups AS MATERIALIZED (
        SELECT raw_name, CASE WHEN iph = '' THEN 'none' ELSE 'p:' || iph END ident, pr_phones(payload -> '\$.phone', payload -> '\$.phone2' ORDER BY kind, seq) phones
           FROM resolved WHERE is_root = 1 AND raw_name IN (SELECT value FROM request, json_each(names)) GROUP BY raw_name, iph
        UNION ALL SELECT raw_name, '', pr_phones(payload -> '\$.phone', payload -> '\$.phone2' ORDER BY kind, seq)
           FROM resolved WHERE is_root = 1 AND raw_name IN (SELECT value FROM request, json_each(names)) GROUP BY raw_name)
       SELECT c.*, p.phones, root_stats.root_stats, closure_stats.closure_stats
       FROM cards c LEFT JOIN phone_groups p ON p.raw_name = c.nm AND p.ident = c.ident
       CROSS JOIN root_stats CROSS JOIN closure_stats ORDER BY source_order''',
      [...params, jsonEncode(clinics.toList())],
    );
    final oc = db.ownerClause();
    final registered = {
      for (final r in _query(
        'SELECT DISTINCT name FROM patients WHERE _deleted = 0 AND name IN (SELECT value FROM json_each(?))${oc.sql}',
        [jsonEncode(wanted.toList()), ...oc.params],
      ))
        '${r['name'] ?? ''}'.trim(),
    };
    final archives = {
      for (final r in _query(
        'SELECT id FROM settings WHERE id LIKE ? AND _deleted = 0${oc.sql}',
        ['patient.archived:%', ...oc.params],
      ))
        '${r['id']}',
    };
    final out = <PatientCardRead>[];
    for (final row in rows) {
      final r = (jsonDecode(row['folded'] as String) as Map)
          .cast<String, Object?>();
      final name = row['nm'] as String,
          clinic = row['cl'] as String,
          ident = row['ident'] as String;
      if (r['creator'] != true &&
          !(registered.contains(name) && r['hasDebtRow'] == true)) {
        continue;
      }
      final phone = r['phone'] != ''
          ? r['phone'] as String
          : (ident.startsWith('p:') ? ident.substring(2) : '');
      final base = clinic.isEmpty ? name : '$name|$clinic';
      out.add(
        PatientCardRead(
          name: name,
          clinic: clinic,
          identity: ident,
          phone: phone,
          totals: _totals(r),
          visitCount: r['visitCount'] as int,
          lastDate: r['lastDate'] as String,
          lastMod: patientReadNum(r['lastMod']),
          lastActivity: patientReadNum(r['lastActivity']),
          sawActivity: r['sawActivity'] as bool,
          firstClinic: r['firstClinic'] as String?,
          anyPros: r['anyPros'] as bool,
          anyReport: r['anyReport'] as bool,
          services: (r['services'] as List).cast<String>().toSet(),
          allPhones: (r['allPhones'] as List).cast<String>().toSet(),
          hasDebt: r['hasDebt'] as bool,
          phones: row['phones'] == null || row['phones'] == ''
              ? (ident.isEmpty ? '' : phone)
              : row['phones'] as String,
          archived:
              archives.contains(
                'patient.archived:$base${phone.isEmpty ? '' : '|$phone'}',
              ) ||
              (ident.isEmpty && archives.contains('patient.archived:$base')),
        ),
      );
    }
    return List.unmodifiable(out);
  }
}
