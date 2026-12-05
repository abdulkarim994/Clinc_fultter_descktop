import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/patients/orphan_groups.dart';
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart';
import 'package:dental_clinic_flutter/features/patients/patient_profile_screen.dart'
    show ProfileRevCache;
import 'package:dental_clinic_flutter/features/patients/archive_store.dart';
import 'package:dental_clinic_flutter/core/utils/js_compat.dart';
import 'package:dental_clinic_flutter/features/print/treatment_tables.dart'
    show formatNumber;
import 'package:path/path.dart' as p;

/// Synthetic encrypted fixtures and adapters around the existing legacy oracle.
class Phase3PatientFixture {
  Phase3PatientFixture() {
    directory = Directory.systemTemp.createTempSync('phase3_oracle_');
    db = LocalDb.open(
      p.join(directory.path, 'synthetic.db'),
      encryptionKey: 'c' * 64,
    );
    db.setOwnerUid(owner);
    repos = Repositories(db);
  }

  static const owner = 'phase3-synthetic-owner';
  static const name = 'Synthetic Target';
  static const clinic = 'Synthetic Clinic A';
  static const parentClinic = 'Synthetic Clinic B';
  static const parentName = 'Synthetic External Parent';

  late final Directory directory;
  late final LocalDb db;
  late final Repositories repos;

  /// Bypass write-time alias normalization to exercise historical storage,
  /// including JSON/column conflicts and typed JSON IDs.
  void insert(
    String table,
    String storageId,
    Map<String, Object?> json, {
    Map<String, Object?> columns = const {},
    String? ownerUid,
    bool deleted = false,
  }) {
    final row = <String, Object?>{
      'id': storageId,
      'owner_uid': ownerUid ?? owner,
      '_deleted': deleted ? 1 : 0,
      'patient_name': name,
      'patient_id': 'synthetic-target',
      ...columns,
      'data': jsonEncode(json),
    };
    db.execute(
      'INSERT INTO $table (${row.keys.join(',')}) VALUES (${List.filled(row.length, '?').join(',')})',
      row.values.toList(),
    );
  }

  List<ClinicPatientRow> oracleCards(
    List<String> names,
    Set<String> clinics, {
    Set<String>? allowed,
  }) {
    bool permitted(JMap r) =>
        allowed == null || allowed.contains('${r['clinic'] ?? ''}'.trim());
    final recs = repos.records.getAll().where(permitted).toList();
    final pros = repos.prosthetics.getAll().where(permitted).toList();
    final debts = repos.debts.getAll().where(permitted).toList();
    final map = dropOrphanPatientGroups(
      buildPatientMap(recs, pros, debts, collectEntries: false),
      records: recs,
      prosthetics: pros,
      debts: debts,
      registeredNames: repos.patients.registeredPatientNames(),
    );
    final selected = names.map((n) => n.trim()).toSet();
    final archive = PatientArchiveStore(repos.settings).archivedKeys();
    final allClinics = map.values.map((p) => p.clinic).toSet();
    return [
      for (final cl in allClinics)
        if (clinics.isEmpty || clinics.contains(cl))
          ...clinicPatients(
            cl,
            patientMap: map,
            records: recs,
            prosthetics: pros,
            debts: debts,
            archivedKeys: archive,
          ).where((p) => selected.contains(p.agg.name)),
    ];
  }

  PatientReadScope scope({
    String identity = '',
    String patientId = 'synthetic-target',
    String? patientName,
    String? patientClinic,
  }) => PatientReadScope(
    databaseIdentity: repos.patientReads.databaseIdentity,
    ownerUid: owner,
    patientId: patientId,
    name: patientName ?? name,
    clinic: patientClinic ?? clinic,
    identity: identity,
    revision: repos.patientReads.revision,
  );

  Map<String, Object?> oracleProfile(
    PatientReadScope scope, {
    Set<String>? allowed,
    bool scopedLazy = false,
  }) {
    bool permitted(JMap r) =>
        allowed == null || allowed.contains('${r['clinic'] ?? ''}'.trim());
    final PhoneResolver idx = scopedLazy
        ? ProfileRevCache(Object(), repos).resolver
        : IdentityIndex(
            repos.records.getAll().where(permitted).toList(),
            repos.prosthetics.getAll().where(permitted).toList(),
            repos.debts.getAll().where(permitted).toList(),
          );
    bool inClinic(JMap r) =>
        permitted(r) && (scope.clinic.isEmpty || r['clinic'] == scope.clinic);
    final rawR = repos.records
        .getByExactPatientId(scope.patientId)
        .where(inClinic)
        .toList();
    final rawP = repos.prosthetics
        .getByExactPatientId(scope.patientId)
        .where(inClinic)
        .toList();
    final rawD = repos.debts
        .getByExactPatientId(scope.patientId)
        .where(inClinic)
        .toList();
    final identity =
        scope.identity.isNotEmpty &&
            distinctIdentityPhones([...rawR, ...rawP, ...rawD], idx).length >= 2
        ? scope.identity
        : '';
    bool mine(JMap r) => rowMatchesIdentity(r, identity, idx);
    final recs = rawR.where(mine).toList(),
        pros = rawP.where(mine).toList(),
        debts = rawD.where(mine).toList();
    final patient = repos.patients.getById(scope.patientId)!;
    final readName = '${patient['name'] ?? scope.name}';
    final agg =
        patientForClinic(
          readName,
          scope.clinic,
          records: recs,
          prosthetics: pros,
          debts: debts,
          identity: identity,
        ) ??
        PatientAgg(readName);
    final treatments = treatmentCards(
      patient: agg,
      patientName: scope.name,
      clinic: scope.clinic,
      prosthetics: pros,
      debts: debts,
      identity: identity,
      idx: idx,
    );
    num analysis = 0;
    for (final r in recs) {
      if (jsTruthy(r['isAnalysis'])) analysis += jsNumOr0(r['amount']);
    }
    var phone = '${patient['phone'] ?? ''}';
    if (phone == 'null') phone = '';
    for (final r in agg.entries) {
      if (jsTruthy(r['phone'])) {
        phone = '${r['phone']}';
        break;
      }
    }
    return {
      ...moneySnapshot(
        agg.total,
        agg.grossTotal,
        agg.debtTotal,
        agg.debtRemaining,
        agg.labTotal,
        agg.labPaid,
      ),
      'analysisTotal': typedNum(analysis),
      'visitCount': agg.visitCount,
      'visibleVisitCount': [...recs, ...pros]
          .where((r) => !jsTruthy(r['isDebt']) && !jsTruthy(r['isAnalysis']))
          .length,
      'headerPhone': phone,
      'effectiveIdentity': identity,
      'treatments': [
        for (final g in treatments)
          {
            'service': g.service,
            'isPros': g.isPros,
            'paidTotal': typedNum(g.paidTotal),
            'grossTotal': typedNum(g.grossTotal),
            'count': g.records.length,
            'colorIdx': g.colorIdx,
          },
      ],
    };
  }

  /// The existing exact-ID screen path: scoped/alias repository reads and its
  /// actual revision-local lazy resolver, not the getAll equivalence oracle.
  /// Each invocation starts a fresh revision cache; rows are read only once,
  /// avoiding charging the baseline for repeated screen getter evaluations.
  Map<String, Object?> optimizedProfile(PatientReadScope scope) =>
      oracleProfile(scope, scopedLazy: true);

  static Object typedNum(num n) => ['$n', '${n.runtimeType}', formatNumber(n)];
  static Map<String, Object?> moneySnapshot(
    num total,
    num gross,
    num debt,
    num remaining,
    num lab,
    num labPaid,
  ) => {
    'total': typedNum(total),
    'grossTotal': typedNum(gross),
    'debtTotal': typedNum(debt),
    'debtRemaining': typedNum(remaining),
    'labTotal': typedNum(lab),
    'labPaid': typedNum(labPaid),
  };

  Map<String, Object?> summarySnapshot(PatientProfileSummary s) => {
    ...moneySnapshot(
      s.totals.total,
      s.totals.grossTotal,
      s.totals.debtTotal,
      s.totals.debtRemaining,
      s.totals.labTotal,
      s.totals.labPaid,
    ),
    'analysisTotal': typedNum(s.analysisTotal),
    'visitCount': s.visitCount,
    'visibleVisitCount': s.visibleVisitCount,
    'headerPhone': s.headerPhone,
    'effectiveIdentity': s.effectiveIdentity,
    'treatments': [
      for (final g in s.treatments)
        {
          'service': g.service,
          'isPros': g.isPros,
          'paidTotal': typedNum(g.paidTotal),
          'grossTotal': typedNum(g.grossTotal),
          'count': g.count,
          'colorIdx': g.colorIdx,
        },
    ],
  };

  List<Map<String, Object?>> cardSnapshot(List<PatientCardRead> cards) => [
    for (final c in cards)
      {
        'name': c.name,
        'clinic': c.clinic,
        'identity': c.identity,
        'phone': c.phone,
        ...moneySnapshot(
          c.totals.total,
          c.totals.grossTotal,
          c.totals.debtTotal,
          c.totals.debtRemaining,
          c.totals.labTotal,
          c.totals.labPaid,
        ),
        'visitCount': c.visitCount,
        'lastDate': c.lastDate,
        'lastMod': typedNum(c.lastMod),
        'lastActivity': typedNum(c.lastActivity),
        'sawActivity': c.sawActivity,
        'firstClinic': c.firstClinic,
        'anyPros': c.anyPros,
        'anyReport': c.anyReport,
        'services': c.services.toList(),
        'allPhones': c.allPhones.toList(),
        'hasDebt': c.hasDebt,
        'hasPros': c.anyPros,
        'hasReport': c.anyReport,
        'phones': c.phones,
        'archived': c.archived,
      },
  ];

  List<Map<String, Object?>> oracleCardSnapshot(List<ClinicPatientRow> rows) =>
      [
        for (final r in rows)
          {
            ...snapshot([r]).single..remove('totalType'),
            ...moneySnapshot(
              r.agg.total,
              r.agg.grossTotal,
              r.agg.debtTotal,
              r.agg.debtRemaining,
              r.agg.labTotal,
              r.agg.labPaid,
            ),
            'lastMod': typedNum(r.agg.lastMod),
            'lastActivity': typedNum(r.agg.lastActivity),
          },
      ];

  /// The page has exactly twenty names. The parent has a different name and
  /// clinic, but is live and belongs to the same owner, so the approved full
  /// identity closure is allowed to see it.
  void seedExternalParent({bool parentHasSelectedName = false}) {
    db.transaction(() {
      repos.patients.upsert({'id': 'synthetic-target', 'name': name});
      for (final (id, phone, amount) in [
        ('target-a', '0911', 10),
        ('target-b', '0922', 20),
        ('target-child', '', 30),
      ]) {
        repos.records.upsert({
          'id': id,
          'name': name,
          'patient_name': name,
          'clinic': clinic,
          'phone': phone,
          'date': '2026-12-05',
          'amount': amount,
          'service': 'Synthetic service',
          if (id == 'target-child') 'debtId': 'outside-parent',
        });
      }
      repos.debts.upsert({
        'id': 'outside-parent',
        'name': parentHasSelectedName ? name : parentName,
        'patient_name': parentHasSelectedName ? name : parentName,
        'clinic': parentClinic,
        'phone': '0911',
        'totalAmount': 0,
        'paidAmount': 0,
        'remaining': 0,
      });
      for (var i = 0; i < 19; i++) {
        final filler = 'Synthetic Filler ${i.toString().padLeft(2, '0')}';
        repos.records.upsert({
          'id': 'filler-$i',
          'name': filler,
          'patient_name': filler,
          'clinic': clinic,
          'date': '2026-12-04',
          'amount': 1,
        });
      }
    });
  }

  List<ClinicPatientRow> fullScopeOracle() {
    final records = repos.records.getAll();
    final prosthetics = repos.prosthetics.getAll();
    final debts = repos.debts.getAll();
    final map = dropOrphanPatientGroups(
      buildPatientMap(records, prosthetics, debts, collectEntries: false),
      records: records,
      prosthetics: prosthetics,
      debts: debts,
      registeredNames: repos.patients.registeredPatientNames(),
    );
    return clinicPatients(
      clinic,
      patientMap: map,
      records: records,
      prosthetics: prosthetics,
      debts: debts,
    ).where((r) => r.agg.name == name).toList();
  }

  List<Map<String, Object?>> snapshot(List<ClinicPatientRow> rows) => [
    for (final r in rows)
      {
        'name': r.agg.name,
        'clinic': r.agg.clinic,
        'identity': r.agg.identity,
        'phone': r.agg.phone,
        'total': r.agg.total,
        'totalType': '${r.agg.total.runtimeType}',
        'grossTotal': r.agg.grossTotal,
        'visitCount': r.agg.visitCount,
        'lastDate': r.agg.lastDate,
        'lastMod': r.agg.lastMod,
        'lastActivity': r.agg.lastActivity,
        'sawActivity': r.agg.sawActivity,
        'firstClinic': r.agg.firstClinic,
        'anyPros': r.agg.anyPros,
        'anyReport': r.agg.anyReport,
        'services': r.agg.services.toList(),
        'allPhones': r.agg.allPhones.toList(),
        'debtTotal': r.agg.debtTotal,
        'debtRemaining': r.agg.debtRemaining,
        'labTotal': r.agg.labTotal,
        'labPaid': r.agg.labPaid,
        'hasDebt': r.hasDebt,
        'hasPros': r.hasPros,
        'hasReport': r.hasReport,
        'phones': r.phones,
        'archived': r.archived,
      },
  ];

  /// Prints actual SQL and plans, without recording any real patient data.
  void printSqlEvidence() {
    final names = repos.patients.clinicActivityPage(clinic, limit: 20);
    final oc = db.ownerClause();
    final marks = List.filled(names.length, '?').join(',');
    for (final table in ['records', 'prosthetics', 'debts']) {
      final sql =
          'SELECT * FROM $table WHERE _deleted = 0 '
          "AND json_extract(data, '\$.name') IN ($marks)${oc.sql} "
          'ORDER BY rowid';
      final params = <Object?>[...names, ...oc.params];
      final rows = db.query(sql, params);
      stdout.writeln(
        jsonEncode({
          'sql': sql,
          'params': params,
          'plan': db.query('EXPLAIN QUERY PLAN $sql', params),
          'returnedRows': rows.length,
          'returnedJsonBytes': utf8.encode(jsonEncode(rows)).length,
          'fullDecodesByLegacyReader': rows.length,
        }),
      );
    }
    final parentSql =
        'SELECT id, owner_uid, _deleted, '
        "json_extract(data, '\$.name') AS name, "
        "json_extract(data, '\$.clinic') AS clinic, "
        "json_extract(data, '\$.phone') AS phone "
        'FROM debts WHERE id = ? AND _deleted = 0${oc.sql}';
    final params = <Object?>['outside-parent', ...oc.params];
    stdout.writeln(
      jsonEncode({
        'sql': parentSql,
        'params': params,
        'plan': db.query('EXPLAIN QUERY PLAN $parentSql', params),
        'rows': db.query(parentSql, params),
      }),
    );
  }

  void dispose() {
    db.close();
    directory.deleteSync(recursive: true);
  }
}
