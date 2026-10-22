/// m399: explicit merge only for equal, valid, nonempty persisted file codes.
/// Exact IDs are supported; legacy name references must resolve unambiguously.
/// All local writes and the undo journal share one database transaction.
library;

import 'dart:convert';

import '../../core/utils/ar_normalize.dart' show normAr;
import '../../data/license/clinic_access.dart'
    show SubscriptionReadOnlyException, subscriptionReadOnly;
import 'clinic_scope.dart' show JMap;
import 'patient_identity_guard.dart';
import '../../data/sync/merge/config_tombs.dart';

/// الجداولُ التي ترتبط بالمريض باسمه — **مقيسةٌ من `schema_sql.dart`**.
///
/// 🔴 و`xrays` مستثناةٌ من كتابة `name` عمداً: هناك `name` **عنوانُ الصورة**
/// («أ»، «ب») واسمُ المريض في `patient_name` وحدَه. وكتابةُ الاسم في `name`
/// تدهس عنوانَ الصورة — أسقط ذلك `m355_xray_rows_source` فعلاً.
const List<({String entity, bool nameIsPatient})> kPatientLinkedTables = [
  (entity: 'records', nameIsPatient: true),
  (entity: 'prosthetics', nameIsPatient: true),
  (entity: 'debts', nameIsPatient: true),
  (entity: 'appointments', nameIsPatient: true),
  (entity: 'xrays', nameIsPatient: false),
  (entity: 'queue', nameIsPatient: true),
];

String _nameKey(Object? v) => normAr('${v ?? ''}'.trim()).trim();

/// معاينةٌ تُعرض على المالك **قبل** أن يقرّر — كم صفّاً ينتقل، وما الأرقام.
/// م416 — وتسرد المفاتيح الطبية المتعارضة (تُعرض للمراجعة لا تُطمس).
typedef MergePreview = ({
  int rows,
  Map<String, int> perTable,
  String? fromCode,
  String? intoCode,
  bool medicalConflict,
  List<String> conflictingKeys,
  bool bothExist,
});

MergePreview previewMerge(
  dynamic repos, {
  required String from,
  required String into,
}) {
  try {
    final selection = PatientIdentitySelection(
      repos,
      names: [from, into],
      ids: [from, into],
    );
    final a = selection.resolve(from, allowLegacy: true);
    final b = selection.resolve(into, allowLegacy: true);
    final perTable = <String, int>{};
    if (a != null && b != null) {
      final unambiguous =
          selection.patients
                  .where((p) => _nameKey(p['name']) == _nameKey(a['name']))
                  .length ==
              1 &&
          selection.distinctIdentityPhones('${a['name']}').length <= 1;
      for (final t in identityLinkedTables) {
        final n = selection.tables[t]!
            .where(
              (r) => selection.belongs(
                r,
                a,
                '${a['name']}',
                '${a['phone'] ?? ''}',
                unambiguous: unambiguous,
              ),
            )
            .length;
        if (n > 0) perTable[t] = n;
      }
    }
    final conflicts = a != null && b != null
        ? _medicalConflicts(repos, selection, a, b)
        : const <String>[];
    return (
      rows: perTable.values.fold<int>(0, (a, b) => a + b),
      perTable: perTable,
      fromCode: _code(a),
      intoCode: _code(b),
      medicalConflict: conflicts.isNotEmpty,
      conflictingKeys: conflicts,
      bothExist: a != null && b != null,
    );
  } on IdentityDenied {
    return (
      rows: 0,
      perTable: <String, int>{},
      fromCode: null,
      intoCode: null,
      medicalConflict: false,
      conflictingKeys: const <String>[],
      bothExist: false,
    );
  }
}

String? _code(JMap? r) {
  final v = '${r?['file_code'] ?? ''}'.trim();
  return v.isEmpty ? null : v;
}

/// Preview uses precisely the writer's key mapper, including phone changes.
/// An ambiguous ownership plan is a warning, never a false 'no conflict'.
/// م416 — تسرد المفاتيح المتعارضة (تُعرض للمراجعة سريرياً) لا تكتفي بعلمٍ.
List<String> _medicalConflicts(
  dynamic repos,
  PatientIdentitySelection selection,
  JMap a,
  JMap b,
) {
  final found = <String>{};
  final raw = repos.settings.get('app.config');
  final cfg = raw is Map ? raw : const {};
  String? mapped(String key) => selection.mappedMedicalKey(
    key,
    oldName: '${a['name']}',
    oldPhone: selection.linkedPhone(a),
    newName: '${b['name']}',
    newPhone: '${b['phone'] ?? ''}',
  );
  try {
    for (final kind in ['patientMedical', 'treatmentPlans']) {
      final m = cfg[kind];
      if (m is! Map) continue;
      final queued = <String>{};
      for (final k in m.keys) {
        final dest = mapped('$k');
        if (dest == null || dest == k) continue;
        if (m.containsKey(dest) || !queued.add(dest)) found.add('$kind:$k');
      }
    }
    final plans = repos.settings.valuesWithPrefix('tp:') as Map;
    final queued = <String>{};
    for (final rawKey in plans.keys) {
      final key = '$rawKey';
      final cut = key.lastIndexOf(':');
      if (cut <= 3) continue;
      final destKey = mapped(key.substring(3, cut));
      if (destKey == null) continue;
      final dest = 'tp:$destKey${key.substring(cut)}';
      if (dest == key) continue;
      if (plans.containsKey(dest) || !queued.add(dest)) found.add(key);
    }
  } on IdentityDenied {
    found.add('ambiguous');
  }
  return found.toList()..sort();
}

/// نتيجةُ الدمج — وكلُّ رفضٍ له علاجُه المختلف.
enum MergeOutcome {
  done,
  sameFile,
  noSuchFile,
  badKeptCode,
  codeMismatch,
  readOnly,
  failed,

  /// م416 — بصمة المعاينة لا تطابق النسخة الحالية (تغيّر ملفٌّ من جهاز آخر).
  stalePreview,
}

/// 🔴 يدمج [from] في [into] — والرقمُ الباقي [keptCode] **اختيارُ المالك**.
///
/// [keptCode] must normalize to a valid code held by ONE of the two patients
/// (stage-3 general merge). Preview is informational, not authorization; the
/// writer revalidates it.
///
/// م416 — [previewFingerprint]: حين تُمرَّر، تُقارن ببصمة النسخة الحالية داخل
/// المعاملة؛ إن اختلفا (تغيّر ملفٌّ من جهاز آخر بعد المعاينة) يُرفض الدمج
/// بلا كتابة. تركها فارغة يبقي المسار القديم (الكتابة المباشرة بلا معاينة).
({MergeOutcome outcome, String? mergeId, int rows}) mergePatients(
  dynamic repos, {
  required String from,
  required String into,
  required String keptCode,
  String? previewFingerprint,
}) {
  if (from.trim().isEmpty ||
      into.trim().isEmpty ||
      from.trim() == into.trim()) {
    return (outcome: MergeOutcome.sameFile, mergeId: null, rows: 0);
  }
  if (subscriptionReadOnly(repos.db)) {
    return (outcome: MergeOutcome.readOnly, mergeId: null, rows: 0);
  }
  final nested = repos.db.db.autocommit == false;
  try {
    return repos.db.transaction<
          ({MergeOutcome outcome, String? mergeId, int rows})
        >(() {
          if (subscriptionReadOnly(repos.db)) {
            throw const SubscriptionReadOnlyException();
          }
          final selection = PatientIdentitySelection(
            repos,
            names: [from, into],
            ids: [from, into],
          );
          final a = selection.resolve(from, allowLegacy: true);
          final b = selection.resolve(into, allowLegacy: true);
          if (a == null || b == null) {
            return (outcome: MergeOutcome.noSuchFile, mergeId: null, rows: 0);
          }
          if (a['id'] == b['id']) {
            return (outcome: MergeOutcome.sameFile, mergeId: null, rows: 0);
          }
          // م416 — الموافقة مرتبطة بنسخة المعاينة: بصمةٌ قديمة (تغيّر ملفٌّ
          // من جهاز آخر بعد فتح المعاينة) تُرفض بلا كتابة. الفحص داخل
          // المعاملة كي لا يتسرب تغييرٌ بين القراءة والكتابة.
          if (previewFingerprint != null &&
              mergePreviewFingerprint(repos, from: from, into: into) !=
                  previewFingerprint) {
            return (outcome: MergeOutcome.stalePreview, mergeId: null, rows: 0);
          }
          final applied = mergePatientIdentity(
            repos,
            from: '${a['id']}',
            into: '${b['id']}',
            keptCode: keptCode,
          );
          final mergeId =
              'mg-${DateTime.now().microsecondsSinceEpoch}-${from.hashCode.toUnsigned(16)}';
          repos.db.execute(
            'INSERT INTO merge_log(id, created_at, from_name, into_name, kept_code, payload, undone) '
            "VALUES (?, datetime('now'), ?, ?, ?, ?, 0)",
            [
              mergeId,
              a['name'],
              b['name'],
              keptCode,
              jsonEncode(applied.snapshot),
            ],
          );
          return (
            outcome: MergeOutcome.done,
            mergeId: mergeId,
            rows: applied.result.rows,
          );
        })
        as ({MergeOutcome outcome, String? mergeId, int rows});
  } on IdentityDenied catch (e) {
    return (
      outcome: e.codeMismatch
          ? MergeOutcome.codeMismatch
          : MergeOutcome.noSuchFile,
      mergeId: null,
      rows: 0,
    );
  } on SubscriptionReadOnlyException {
    if (nested) rethrow;
    return (outcome: MergeOutcome.readOnly, mergeId: null, rows: 0);
  } catch (_) {
    // Do not swallow a partial-write failure inside a caller's transaction:
    // LocalDb resets pending sync kicks only when that outer scope rolls back.
    if (nested) rethrow;
    return (outcome: MergeOutcome.failed, mergeId: null, rows: 0);
  }
}

/// نتيجةُ فكِّ الدمج.
enum UnmergeOutcome {
  done,
  notFound,
  alreadyUndone,
  conflict,
  readOnly,
  failed,
}

/// Undo uses exact journal IDs after verifying merge-applied ownership.
/// A reused source, changed/chained target or reassigned child is a conflict:
/// no writes, no journal update, no sync kick. Missing applied evidence also
/// fails closed. Subsequent target visits, domain edits and payment audits are
/// preserved; changed clinical keys that cannot be safely separated conflict.
({UnmergeOutcome outcome, int rows}) _unmergePatients(
  dynamic repos, {
  required String mergeId,
}) {
  if (subscriptionReadOnly(repos.db)) {
    throw const SubscriptionReadOnlyException();
  }
  final row =
      repos.db.queryFirst('SELECT * FROM merge_log WHERE id = ?', [mergeId])
          as JMap?;
  if (row == null) return (outcome: UnmergeOutcome.notFound, rows: 0);
  if ('${row['undone'] ?? 0}' == '1') {
    return (outcome: UnmergeOutcome.alreadyUndone, rows: 0);
  }

  try {
    final snap = jsonDecode('${row['payload']}') as Map<String, Object?>;
    if (snap['version'] == 399) {
      return _restoreIdentitySnapshot(repos, mergeId, snap);
    }
    // Legacy journals have no merge-applied identity/ownership evidence.
    // Keep their history readable, but never blindly revive/overwrite files.
    return (outcome: UnmergeOutcome.conflict, rows: 0);
  } catch (_) {
    rethrow;
  }
}

/// Restoration is atomic too. Historical journals lacking applied evidence
/// return conflict. Unexpected failures inside a caller's transaction propagate
/// so its outer rollback clears pending kicks; top-level failures return failed.
({UnmergeOutcome outcome, int rows}) unmergePatients(
  dynamic repos, {
  required String mergeId,
}) {
  if (subscriptionReadOnly(repos.db)) {
    return (outcome: UnmergeOutcome.readOnly, rows: 0);
  }
  final nested = repos.db.db.autocommit == false;
  try {
    return repos.db.transaction<({UnmergeOutcome outcome, int rows})>(
          () => _unmergePatients(repos, mergeId: mergeId),
        )
        as ({UnmergeOutcome outcome, int rows});
  } on SubscriptionReadOnlyException {
    if (nested) rethrow;
    return (outcome: UnmergeOutcome.readOnly, rows: 0);
  } catch (_) {
    if (nested) rethrow;
    return (outcome: UnmergeOutcome.failed, rows: 0);
  }
}

({UnmergeOutcome outcome, int rows}) _restoreIdentitySnapshot(
  dynamic repos,
  String mergeId,
  JMap snap,
) {
  final from = Map<String, Object?>.from(snap['fromRow'] as Map);
  final into = Map<String, Object?>.from(snap['intoRow'] as Map);
  final appliedRegistry = snap['appliedRegistry'];
  final appliedLinked = snap['appliedLinked'];
  // Older journals cannot prove ownership. Refuse instead of guessing.
  if (appliedRegistry is! Map ||
      appliedRegistry['into'] is! Map ||
      appliedLinked is! Map ||
      snap['priorMergeIds'] is! List ||
      snap['configApplied'] is! Map ||
      snap['planApplied'] is! Map) {
    return (outcome: UnmergeOutcome.conflict, rows: 0);
  }
  final fromId = '${from['id']}';
  final intoId = '${into['id']}';
  final currentSource = repos.db.queryFirst(
    'SELECT * FROM patients WHERE id = ?',
    [fromId],
  );
  final currentTarget = repos.patients.getById(intoId) as JMap?;
  final appliedTarget = Map<String, Object?>.from(
    appliedRegistry['into'] as Map,
  );
  if (currentSource == null ||
      // م411 — المصدر يُقارن بحقول الهوية لا بلقطة خام: الACK يمسح `_dirty`
      // ويُلحق `server_seq` على الصف المحذوف، وكلاهما بياناتُ مزامنة لا هوية.
      // المقارنة الصارمة كانت تُسقط التراجع بعد أول مزامنة ناجحة.
      !patientSnapshotEqual(
        patientIdentityFields(
          Map<String, Object?>.from(currentSource),
          registry: true,
        ),
        patientIdentityFields(
          Map<String, Object?>.from(appliedRegistry['from'] as Map),
          registry: true,
        ),
      ) ||
      currentTarget == null ||
      !patientSnapshotEqual(
        patientIdentityFields(currentTarget, registry: true),
        patientIdentityFields(appliedTarget, registry: true),
      )) {
    return (outcome: UnmergeOutcome.conflict, rows: 0);
  }
  // A new incoming merge also changes the target's provenance, even if its
  // name/phone/code stayed the same. Do not undo across that chain.
  final priorMerges = (snap['priorMergeIds'] as List).toSet()..add(mergeId);
  for (final journal in repos.db.query('SELECT id, payload FROM merge_log')) {
    if (priorMerges.contains(journal['id'])) continue;
    final payload = jsonDecode('${journal['payload']}');
    if (payload is! Map) return (outcome: UnmergeOutcome.conflict, rows: 0);
    final ids = [
      if (payload['fromRow'] is Map) (payload['fromRow'] as Map)['id'],
      if (payload['intoRow'] is Map) (payload['intoRow'] as Map)['id'],
    ];
    if (ids.contains(fromId) || ids.contains(intoId)) {
      return (outcome: UnmergeOutcome.conflict, rows: 0);
    }
  }
  final linked = snap['linked'] as Map;
  final selection = PatientIdentitySelection(
    repos,
    names: ['${from['name']}', '${into['name']}'],
    ids: [fromId, intoId],
  );
  // Preflight EVERY live child before any registry/config/child mutation.
  for (final table in identityLinkedTables) {
    if (selection.tables[table]!.any(
      (r) => selection.belongs(
        r,
        from,
        '${from['name']}',
        selection.linkedPhone(from),
        unambiguous: true,
      ),
    )) {
      return (outcome: UnmergeOutcome.conflict, rows: 0);
    }
    for (final original in (linked[table] as List? ?? const [])) {
      final old = original as Map;
      final cur = identityRepo(repos, table).getById('${old['id']}') as JMap?;
      if (cur == null) continue; // Later deletions stay deleted.
      final expected = (appliedLinked[table] as Map?)?['${old['id']}'];
      if (expected is! Map ||
          !patientSnapshotEqual(
            patientIdentityFields(cur, xray: table == 'xrays'),
            expected,
          )) {
        return (outcome: UnmergeOutcome.conflict, rows: 0);
      }
    }
  }
  final cfgBeforeRaw = repos.settings.get('app.config');
  final cfgBefore = cfgBeforeRaw is Map ? cfgBeforeRaw : const {};
  final undo = snap['configUndo'] as Map? ?? const {};
  final appliedConfig = snap['configApplied'] as Map;
  for (final e in undo.entries) {
    final current = cfgBefore[e.key] is Map
        ? cfgBefore[e.key] as Map
        : const {};
    final applied = appliedConfig[e.key] as Map? ?? const {};
    for (final v in (e.value as Map).entries) {
      if (patientSnapshotEqual(v.value, applied[v.key])) continue;
      if (!patientSnapshotEqual(current[v.key], applied[v.key])) {
        return (outcome: UnmergeOutcome.conflict, rows: 0);
      }
    }
  }
  final planUndo = snap['planUndo'] as Map? ?? const {};
  final appliedPlans = snap['planApplied'] as Map;
  for (final e in planUndo.entries) {
    if (patientSnapshotEqual(e.value, appliedPlans[e.key])) continue;
    if (!patientSnapshotEqual(
      repos.settings.get('${e.key}'),
      appliedPlans[e.key],
    )) {
      return (outcome: UnmergeOutcome.conflict, rows: 0);
    }
  }

  // All conflict checks have completed. Restore source, then undo only target
  // fields changed by the merge that still equal the merge-applied value.
  // Subsequent notes, last_visit, audit and unknown domain fields survive.
  repos.patients.upsertLocal(patientDomainFields(from));
  final targetNow = patientDomainFields(currentTarget);
  final targetBefore = patientDomainFields(into);
  final targetApplied = patientDomainFields(appliedTarget);
  var targetChanged = false;
  for (final field in {...targetBefore.keys, ...targetApplied.keys}) {
    if (patientSnapshotEqual(targetBefore[field], targetApplied[field]) ||
        !patientSnapshotEqual(targetNow[field], targetApplied[field])) {
      continue;
    }
    targetNow[field] = targetBefore[field];
    targetChanged = true;
  }
  if (targetChanged) repos.patients.upsertLocal(targetNow);
  var count = 0;
  for (final table in identityLinkedTables) {
    for (final original in (linked[table] as List? ?? const [])) {
      final old = Map<String, Object?>.from(original as Map);
      final repo = identityRepo(repos, table);
      final cur = repo.getById('${old['id']}') as JMap?;
      if (cur == null) continue; // Rows deleted after merge stay deleted.
      final restored = Map<String, Object?>.from(cur);
      // Only undo identity edits and their audit; preserve subsequent payments.
      for (final field in [
        'patient_name',
        if (table != 'xrays') 'name',
        'patient_id',
        'phone',
        'phone2',
      ]) {
        restored[field] = old[field];
      }
      final added =
          ((snap['mergeAudits'] as Map?)?[table] as Map?)?['${old['id']}']
              as List? ??
          const [];
      final addedKeys = added.map(jsonEncode).toSet();
      final prior = old['_audit'] is List ? old['_audit'] as List : const [];
      final oldKeys = prior.map(jsonEncode).toSet();
      final currentAudit = cur['_audit'] is List
          ? cur['_audit'] as List
          : const [];
      final later = currentAudit.where(
        (entry) =>
            !addedKeys.contains(jsonEncode(entry)) &&
            !oldKeys.contains(jsonEncode(entry)),
      );
      final audit = [...prior, ...later];
      restored['_audit'] = audit.isEmpty && old['_audit'] == null
          ? null
          : audit;
      repo.upsertLocal(restored);
      count++;
    }
  }
  final cfgRaw = repos.settings.get('app.config');
  var cfg = cfgRaw is Map
      ? Map<String, Object?>.from(cfgRaw)
      : <String, Object?>{};
  for (final e in undo.entries) {
    final kind = '${e.key}';
    final raw = cfg[kind];
    final out = raw is Map
        ? Map<String, Object?>.from(raw)
        : <String, Object?>{};
    for (final v in (e.value as Map).entries) {
      if (patientSnapshotEqual(
        v.value,
        (appliedConfig[e.key] as Map?)?[v.key],
      )) {
        continue;
      }
      final key = '${v.key}';
      if (v.value == null) {
        out.remove(key);
        cfg = markMapKeyDeleted(cfg, kind, key);
      } else {
        out[key] = v.value;
        cfg = clearMapKeyTomb(cfg, kind, key);
      }
    }
    cfg[kind] = out;
  }
  if (undo.isNotEmpty) repos.settings.set('app.config', cfg);
  for (final e in planUndo.entries) {
    if (patientSnapshotEqual(e.value, appliedPlans[e.key])) continue;
    if (e.value == null) {
      repos.settings.softDelete('${e.key}');
    } else {
      repos.settings.set('${e.key}', e.value);
    }
  }
  repos.db.execute('UPDATE merge_log SET undone = 1 WHERE id = ?', [mergeId]);
  return (outcome: UnmergeOutcome.done, rows: count);
}

/// م416 — بصمة نسخة المعاينة: تُربط بها الموافقة، فأيُّ تغييرٍ جوهري من جهاز
/// آخر (اسم/هاتف/رقم/صفوف/مفاتيح طبية) يبدّلها فيُلغي الموافقة القديمة.
/// تحتوي معرّفات تقنية فقط — لا PII.
String mergePreviewFingerprint(
  dynamic repos, {
  required String from,
  required String into,
}) {
  final pv = previewMerge(repos, from: from, into: into);
  String cell(Object? v) => '${v ?? ''}';
  String rowFp(JMap? r) => r == null
      ? ''
      : [
          cell(r['id']),
          cell(r['name']),
          cell(r['phone']),
          cell(r['phone2']),
          cell(r['file_code']),
          cell(r['_mod']),
        ].join('|');
  final selection = PatientIdentitySelection(
    repos,
    names: [from, into],
    ids: [from, into],
  );
  JMap? a, b;
  try {
    a = selection.resolve(from, allowLegacy: true)?.cast<String, Object?>();
    b = selection.resolve(into, allowLegacy: true)?.cast<String, Object?>();
  } catch (_) {
    a = null;
    b = null;
  }
  return [
    rowFp(a),
    rowFp(b),
    cell(pv.rows),
    cell(pv.fromCode),
    cell(pv.intoCode),
    pv.conflictingKeys.join(','),
    cell(pv.medicalConflict),
  ].join('::');
}

/// عمليّاتُ الدمج على **هذا الجهاز** — أحدثُها أوّلاً.
typedef MergeEntry = ({
  String id,
  String createdAt,
  String fromName,
  String intoName,
  String keptCode,
  bool undone,
});

List<MergeEntry> listMerges(dynamic repos, {bool includeUndone = true}) {
  try {
    final rows =
        repos.db.query(
              'SELECT id, created_at, from_name, into_name, kept_code, undone '
              'FROM merge_log ORDER BY created_at DESC, id DESC',
            )
            as List;
    return [
      for (final r in rows.cast<JMap>())
        if (includeUndone || '${r['undone'] ?? 0}' != '1')
          (
            id: '${r['id']}',
            createdAt: '${r['created_at'] ?? ''}',
            fromName: '${r['from_name'] ?? ''}',
            intoName: '${r['into_name'] ?? ''}',
            keptCode: '${r['kept_code'] ?? ''}',
            undone: '${r['undone'] ?? 0}' == '1',
          ),
    ];
  } catch (_) {
    return const [];
  }
}

/// رسالةٌ لكلِّ نتيجةٍ — **وكلُّ رفضٍ فيه مخرج** (قاعدةُ المشروع).
String mergeOutcomeMessage(MergeOutcome o, {int rows = 0, String into = ''}) {
  switch (o) {
    case MergeOutcome.done:
      return 'تم الدمج — نُقل $rows سجلاً إلى ملف $into. '
          'ولم يتغير أي مبلغ. ويمكنك فك الدمج من نفس الصفحة';
    case MergeOutcome.sameFile:
      return 'الملفان واحد — اختر ملفين مختلفين';
    case MergeOutcome.noSuchFile:
      return 'أحد الملفين غير موجود — قد يكون حُذف أو أُعيدت تسميته. '
          'أعد فتح الصفحة وحاول من جديد';
    case MergeOutcome.codeMismatch:
      return 'الدمج يتطلب رقم ملف صالحاً وغير فارغ ومتطابقاً في الملفين — لم يتغير شيء';
    case MergeOutcome.badKeptCode:
      return 'الرقم الباقي يجب أن يكون رقم أحد الملفين — اختر من القائمة';
    case MergeOutcome.readOnly:
      return 'التطبيق في وضع القراءة لانتهاء الاشتراك — جدّد الاشتراك '
          'ليعود التعديل. والقراءة والتصدير يعملان الآن';
    case MergeOutcome.stalePreview:
      return 'تغيّر أحد الملفين بعد فتح المعاينة (من جهاز آخر غالباً) — '
          'راجع المعاينة من جديد ثم أكّد';
    case MergeOutcome.failed:
      return 'تعذّر الدمج ولم يكتمل — تحقق من مساحة الجهاز ثم أعد المحاولة، '
          'وإن تكرر فأبلغ الدعم';
  }
}

String unmergeOutcomeMessage(UnmergeOutcome o, {int rows = 0}) {
  switch (o) {
    case UnmergeOutcome.done:
      return 'تم فك الدمج — أُعيد $rows سجلاً إلى ملفه الأول. '
          'وما أُضيف بعد الدمج بقي في الملف الذي دمجت إليه';
    case UnmergeOutcome.notFound:
      return 'لم يُعثر على عملية الدمج — فك الدمج يعمل من الجهاز الذي '
          'دمج عليه. جرّب من ذلك الجهاز';
    case UnmergeOutcome.alreadyUndone:
      return 'هذا الدمج مفكوك سابقاً — لا شيء ينتظر';
    case UnmergeOutcome.conflict:
      return 'تعذّر فك الدمج بأمان لأن هوية الملف أو بياناته تغيّرت بعد الدمج — لم يتغير شيء. '
          'راجع الملفات الحالية أو تواصل مع الدعم قبل إعادة المحاولة';
    case UnmergeOutcome.readOnly:
      return 'التطبيق في وضع القراءة لانتهاء الاشتراك — جدّد الاشتراك '
          'ليعود التعديل. والقراءة والتصدير يعملان الآن';
    case UnmergeOutcome.failed:
      return 'تعذّر فك الدمج — تحقق من مساحة الجهاز ثم أعد المحاولة، '
          'وإن تكرر فأبلغ الدعم';
  }
}
