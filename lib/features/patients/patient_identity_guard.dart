/// m399: one atomic writer for rename and explicitly verified merge.
/// No name sweep may override an existing exact patient identity.
library;

import 'dart:convert';

import '../../core/file_code.dart' show normalizeFileCode;
import '../../core/utils/ar_normalize.dart' show normAr, normPhone;
import '../../data/repositories/patients_repository.dart' show patientKeyFor;
import '../../data/license/clinic_access.dart'
    show subscriptionReadOnly, SubscriptionReadOnlyException;
import '../../data/sync/merge/config_tombs.dart';
import 'audit_log.dart' show appendAudit;
import 'clinic_scope.dart' show medicalScopedKey;

typedef IdentityMap = Map<String, Object?>;
typedef IdentityCascadeResult = ({
  int touched,
  int rows,
  int skippedNoPhone,
  bool fileCodeMoved,
  bool fileCodeBlocked,
  bool blocked,
  String message,
  String destinationPatientId,
  String destinationIdentity,
});

const identityLinkedTables = [
  'records',
  'prosthetics',
  'debts',
  'appointments',
  'xrays',
  'queue',
];

/// م410 — نوعُ حقل الرابط يحدد جدول أبيه. تساوي ID بين جدولين مشروعٌ في
/// SQLite، لذلك البحث في الجداول كلها و«أول أب يفوز» قد ينقل ملكية مريض آخر.
const identityLinkTargets = <String, String>{
  'debtId': 'debts',
  'recordId': 'records',
  'prostheticId': 'prosthetics',
  'analysisOf': 'records',
};

dynamic identityRepo(dynamic repos, String table) => switch (table) {
  'records' => repos.records,
  'prosthetics' => repos.prosthetics,
  'debts' => repos.debts,
  'appointments' => repos.appointments,
  'xrays' => repos.xrays,
  'queue' => repos.queue,
  _ => throw ArgumentError('Unknown patient table: $table'),
};
String _text(Object? value) => '${value ?? ''}'.trim();

/// Legacy rows sometimes retain an empty `clinic` beside a valid `clinic_id`.
/// Treat blank (including whitespace) as absent everywhere this cascade scopes
/// selection, remaining ownership, and the registry.
String _clinic(IdentityMap row) {
  final clinic = _text(row['clinic']);
  return clinic.isEmpty ? _text(row['clinic_id']) : clinic;
}

String _name(Object? value) => normAr(_text(value)).trim();
String _rowName(IdentityMap row) => _text(row['patient_name'] ?? row['name']);
String _phone(IdentityMap row) {
  final own = normPhone(_text(row['phone']));
  if (own.isNotEmpty) return own;
  final id = _text(row['patient_id'] ?? row['id']);
  return id.startsWith('p:') ? normPhone(id.split(':')[1]) : '';
}

/// Copy arbitrary domain fields, including flattened `data` extras, but never
/// transfer sync bookkeeping to a new row. The repository stamps fresh clocks.
IdentityMap patientDomainFields(Map row) =>
    Map<String, Object?>.from(row)..removeWhere(
      (k, _) => const {
        'data',
        '_hlc',
        '_dirty',
        '_origin',
        '_mod',
        '_deleted',
        'server_seq',
        'owner_uid',
        '_fieldHlc',
        '_field_hlc',
        '_fhlc',
        '_fmeta',
        '_tombs',
      }.contains(k),
    );

/// Identity fields must still match merge-applied ownership before undo.
/// Domain values (amount, notes, audit, last_visit, etc.) are intentionally absent.
IdentityMap patientIdentityFields(
  Map row, {
  bool registry = false,
  bool xray = false,
}) => {
  for (final key in [
    'id',
    'patient_id',
    'patient_name',
    if (!xray) 'name',
    'phone',
    'phone2',
    'clinic',
    'clinic_id',
    'owner_uid',
    if (registry) 'file_code',
    if (!registry) ...['recordId', 'debtId', 'prostheticId', 'analysisOf'],
  ])
    key: row[key],
  // Detect an identity changed away and back without treating a later amount
  // or notes clock as an ownership change.
  '_identityClocks': {
    for (final key in [
      'patient_name',
      if (!xray) 'name',
      'phone',
      'phone2',
      'clinic',
    ])
      key: row['_fmeta'] is Map ? (row['_fmeta'] as Map)[key] : null,
  },
};

bool patientSnapshotEqual(Object? a, Object? b) {
  if (a is Map && b is Map) {
    return a.length == b.length &&
        a.keys.every(
          (k) => b.containsKey(k) && patientSnapshotEqual(a[k], b[k]),
        );
  }
  if (a is List && b is List) {
    return a.length == b.length &&
        List.generate(
          a.length,
          (i) => i,
        ).every((i) => patientSnapshotEqual(a[i], b[i]));
  }
  return a == b;
}

/// [upsertLocal] always stamps sync metadata, so callers must establish a real
/// domain change before invoking it. This intentionally compares only the
/// requested domain patch: bookkeeping is never part of user identity intent.
bool _hasDomainDelta(Map row, Map<String, Object?> changes) => changes.entries
    .any((entry) => !patientSnapshotEqual(row[entry.key], entry.value));

class IdentityDenied implements Exception {
  const IdentityDenied(this.message, {this.codeMismatch = false});
  final String message;
  final bool codeMismatch;
  @override
  String toString() => message;
}

/// Immutable read snapshot used by preview AND the writer (which rebuilds it
/// inside its transaction). Exact IDs win; ambiguous name-only lookup fails.
/// FX2 — القراءةُ المقصورة معطّلةٌ افتراضياً: المطابقةُ في `belongs()` بالاسم
/// **المطبَّع** (همزة/ياء/تاء مربوطة/مسافات) بينما الجلبُ المقصور بالاسم
/// الحرفي ⇒ يفوته صفٌّ مكتوبٌ بتهجئةٍ مغايرة فيبقى يتيماً بعد الدمج/إعادة
/// التسمية. الدمجُ وإعادةُ التسمية **مساراتٌ باردةٌ نادرة** فالقراءةُ
/// الكاملةُ (`getAll`) مقبولةٌ هنا وصحيحةٌ دائماً. (متغيّرٌ لا ثابت: للاختبار.)
bool scopedIdentityReadEnabled = false;

class PatientIdentitySelection {
  /// [names]/[ids] ⇒ **قراءةٌ مقصورةٌ** (S2-B): سجلُّ المرضى والصفوفُ
  /// المرتبطةُ بهذه الأسماء (وما يطابقها بعد التطبيع) والمعرّفات، مع إغلاقِ
  /// الروابط صعوداً ونزولاً — بدل `getAll` لسبعةِ جداول. بلا نطاقٍ أو عند أيِّ
  /// إخفاقٍ ⇒ القراءةُ الكاملةُ القديمةُ حرفياً.
  PatientIdentitySelection(
    this.repos, {
    Iterable<String>? names,
    Iterable<String>? ids,
  }) {
    var scoped = false;
    if (scopedIdentityReadEnabled && (names != null || ids != null)) {
      try {
        _loadScoped(names ?? const [], ids ?? const []);
        scoped = true;
      } catch (_) {
        tables.clear();
      }
    }
    if (!scoped) {
      patients = (repos.patients.getAll() as List).cast<IdentityMap>();
      for (final table in identityLinkedTables) {
        final rows = (identityRepo(repos, table).getAll() as List)
            .cast<IdentityMap>();
        tables[table] = table == 'appointments' || table == 'queue'
            ? rows.where((row) => row['freeBooking'] != 1).toList()
            : rows;
      }
    }
    _scopedMode = scoped;
  }
  final dynamic repos;
  List<IdentityMap> patients = const [];
  final tables = <String, List<IdentityMap>>{};
  bool _scopedMode = false;
  final _pats = <String, IdentityMap>{};
  final _nameSet = <String>{};
  final _idSet = <String>{};
  final _seenNorm = <String>{};
  late final Map<String, Map<String, IdentityMap>> _rowsBy = {
    for (final t in identityLinkedTables) t: <String, IdentityMap>{},
  };

  /// يضمّ إلى القراءةِ المقصورة أسماءً/معرّفاتٍ إضافية (الوجهةُ بعد حسابها).
  /// لا أثرَ في الوضع الكامل (كلُّ شيءٍ محمَّلٌ أصلاً).
  void extend({Iterable<String> names = const [], Iterable<String> ids = const []}) {
    if (!_scopedMode) return;
    _loadScoped(names, ids);
  }
  final _registryProbe = <String, bool>{};

  /// هل في السجلِّ **كاملاً** صفٌّ بهذا المعرّف؟ (في الوضع المقصور: نقطيٌّ
  /// بالمفتاح الأوّلي لا مسح.)
  bool _registryHas(String pid) {
    if (patients.any((p) => _text(p['id']) == pid)) return true;
    if (!_scopedMode) return false;
    return _registryProbe.putIfAbsent(
      pid,
      () => (repos.patients.registryByIds([pid]) as List).isNotEmpty,
    );
  }

  void _loadScoped(Iterable<String> names0, Iterable<String> ids0) {
    final nameSet = _nameSet
      ..addAll([
        for (final n in names0)
          if (_text(n).isNotEmpty) _text(n),
      ]);
    final idSet = _idSet
      ..addAll([
        for (final i in ids0)
          if (_text(i).isNotEmpty) _text(i),
        for (final n in names0)
          if (_text(n).isNotEmpty) _text(n), // المرجعُ قد يكون معرّفاً مبهماً
      ]);
    final pats = _pats;
    void addPats(Iterable rows) {
      for (final r in rows) {
        final m = (r as Map).cast<String, Object?>();
        pats['${m['id']}'] = m;
      }
    }

    final seenNorm = _seenNorm;
    for (var round = 0; round < 6; round++) {
      final before = pats.length + nameSet.length + idSet.length;
      addPats(repos.patients.registryByIds(idSet) as List);
      for (final n in nameSet.toList()) {
        if (seenNorm.add(_name(n))) {
          addPats(repos.patients.registryByNormName(n) as List);
        }
      }
      for (final p in pats.values) {
        final nm = _text(p['name']);
        if (nm.isNotEmpty) nameSet.add(nm);
        idSet.add(_text(p['id']));
      }
      if (pats.length + nameSet.length + idSet.length == before) break;
    }
    patients = pats.values.toList();

    // الصفوفُ بالأسماء (كتلة/عمود) وبالمعرّفات، ثم إغلاقُ الروابط.
    final rowsBy = _rowsBy;
    var frontier = <(String, IdentityMap)>[];
    void absorb(String t, Iterable rows) {
      for (final r in rows) {
        final m = (r as Map).cast<String, Object?>();
        if ((t == 'appointments' || t == 'queue') && m['freeBooking'] == 1) {
          continue;
        }
        final id = _text(m['id']);
        if (id.isEmpty || rowsBy[t]!.containsKey(id)) continue;
        rowsBy[t]![id] = m;
        frontier.add((t, m));
      }
    }

    for (final t in identityLinkedTables) {
      final repo = identityRepo(repos, t);
      final core = t == 'records' || t == 'prosthetics' || t == 'debts';
      absorb(
        t,
        core
            ? repo.getByBlobNames(nameSet) as List
            : repo.getByBlobNames(nameSet, column: 'patient_name') as List,
      );
      for (final id in idSet) {
        absorb(t, repo.getByExactPatientId(id) as List);
      }
    }
    while (frontier.isNotEmpty) {
      final cur = frontier;
      frontier = [];
      // صعوداً: آباءُ الصفوف الجديدة.
      final wantParents = <String, Set<String>>{};
      for (final (_, row) in cur) {
        for (final link in identityLinkTargets.entries) {
          final id = _text(row[link.key]);
          if (id.isNotEmpty && !rowsBy[link.value]!.containsKey(id)) {
            (wantParents[link.value] ??= <String>{}).add(id);
          }
        }
      }
      for (final e in wantParents.entries) {
        absorb(e.key, identityRepo(repos, e.key).getByIds(e.value) as List);
      }
      // نزولاً: أبناءُ الصفوف الجديدة (حقلُ الرابط يساوي معرّفَ الأب).
      final parentIds = <String, Set<String>>{
        for (final t in identityLinkedTables) t: <String>{},
      };
      for (final (t, row) in cur) {
        parentIds[t]!.add(_text(row['id']));
      }
      for (final link in identityLinkTargets.entries) {
        final ids = parentIds[link.value]!;
        if (ids.isEmpty) continue;
        for (final t in const ['records', 'prosthetics', 'debts']) {
          final repo = identityRepo(repos, t);
          if (link.key == 'debtId' && t == 'records') {
            absorb(t, repo.getByBlobNames(ids, column: 'debtId') as List);
          } else {
            absorb(t, repo.getByJsonFieldIn(link.key, ids) as List);
          }
        }
      }
    }
    for (final t in identityLinkedTables) {
      tables[t] = rowsBy[t]!.values.toList();
    }
  }

  IdentityMap? resolve(
    String reference, {
    String? exactId,
    String? phone,
    String identity = '',
    bool allowLegacy = false,
    String clinic = '',
  }) {
    final explicit = _text(exactId);
    if (explicit.isNotEmpty) {
      final rows = patients.where((r) => _text(r['id']) == explicit).toList();
      if (rows.length != 1) {
        throw const IdentityDenied(
          'Source patient ID no longer exists. Reopen the file.',
        );
      }
      return rows.single;
    }
    // Only the explicitly ID-capable merge API may interpret a reference as
    // an opaque ID. Rename's reference is a display name: an unrelated row
    // whose ID happens to spell that name must never shadow the real patient.
    final exact = patients
        .where((r) => _text(r['id']) == reference.trim())
        .toList();
    if (allowLegacy && exact.length == 1) {
      if (_text(exact.single['id']) == _text(exact.single['name']) &&
          patients.where((p) => _text(p['name']) == reference.trim()).length >
              1) {
        throw const IdentityDenied(
          'Ambiguous legacy name. Select an exact modern patient ID.',
        );
      }
      return exact.single;
    }
    final wanted = phone != null
        ? normPhone(phone)
        : identity.startsWith('p:')
        ? normPhone(identity.substring(2).split(':').first)
        : identity == 'none'
        ? ''
        : null;
    final candidates = patients
        .where(
          (r) =>
              _name(r['name']) == _name(reference) &&
              (wanted == null || _phone(r) == wanted),
        )
        .toList();
    if (candidates.length > 1) {
      throw const IdentityDenied(
        'Ambiguous patient name. Select an exact patient ID.',
      );
    }
    if (candidates.isNotEmpty) return candidates.single;
    if (exact.isNotEmpty) {
      throw const IdentityDenied(
        'Display name does not match the patient registry identity. Select an exact patient ID.',
      );
    }
    return null;
  }

  /// Historical (pre-edit) identity phones across ALL six child tables,
  /// including inherited phones, not merely registry rows or the active clinic.
  Set<String> distinctIdentityPhones(String name) => {
    for (final p in patients)
      if (_name(p['name']) == _name(name) && _phone(p).isNotEmpty) _phone(p),
    for (final rows in tables.values)
      for (final row in rows)
        if (_name(_rowName(row)) == _name(name) && linkedPhone(row).isNotEmpty)
          linkedPhone(row),
  };

  /// Shared by preview and the writer; includes actual destination phone
  /// normalization and the no-phone collapse to a clinic-only key.
  String? mappedMedicalKey(
    String key, {
    required String oldName,
    required String oldPhone,
    required String newName,
    required String newPhone,
    String clinic = '',
  }) {
    final parts = key.split('|');
    if (parts.first != oldName || parts.length > 3) return null;
    final sameNames = patients.where((p) => _name(p['name']) == _name(oldName));
    final ambiguous =
        sameNames.length > 1 || distinctIdentityPhones(oldName).length > 1;
    if (parts.length < 3 && ambiguous) return null;
    if (parts.length >= 2 && clinic.isNotEmpty && parts[1] != clinic) {
      return null;
    }
    if (parts.length == 3 && normPhone(parts[2]) != normPhone(oldPhone)) {
      return null;
    }
    if (parts.length == 3 &&
        sameNames.where((p) => _phone(p) == normPhone(oldPhone)).length > 1) {
      throw const IdentityDenied(
        'Medical key ownership is ambiguous between exact patient IDs. Nothing was changed.',
      );
    }
    final keyClinic = parts.length >= 2 ? parts[1] : clinic;
    if (parts.length == 1 && clinic.isEmpty) return newName;
    if (parts.length < 3) {
      return keyClinic.isEmpty ? newName : '$newName|$keyClinic';
    }
    return medicalScopedKey(newName, keyClinic, newPhone);
  }

  String linkedPhone(IdentityMap row, [Set<String>? seen]) {
    final direct = _phone(row);
    if (direct.isNotEmpty) return direct;
    final visited = seen ?? <String>{};
    final inherited = <String>{};
    for (final link in identityLinkTargets.entries) {
      final id = _text(row[link.key]);
      if (id.isEmpty) continue;
      final node = '${link.value}:$id';
      if (!visited.add(node)) return '';
      final parents = tables[link.value]!
          .where((candidate) => _text(candidate['id']) == id)
          .toList();
      if (parents.length != 1) return '';
      final phone = linkedPhone(parents.single, visited);
      if (phone.isEmpty) return '';
      inherited.add(phone);
    }
    return inherited.length == 1 ? inherited.single : '';
  }

  bool belongs(
    IdentityMap row,
    IdentityMap? source,
    String sourceName,
    String sourcePhone, {
    required bool unambiguous,
    Set<String>? seen,
  }) {
    final pid = _text(row['patient_id']);
    final sourceId = _text(source?['id']);
    if (pid.isNotEmpty) {
      if (sourceId.isNotEmpty && pid == sourceId) return true;
      // A real foreign PID is authoritative, even with the same name/phone.
      if (_registryHas(pid)) return false;
      if (pid != _rowName(row)) {
        final canonical = patientKeyFor(name: sourceName, phone: sourcePhone);
        if (pid != canonical) return false;
        if (sourceId.isNotEmpty && sourceId != canonical) return false;
        return true;
      }
    }
    // م410 — نرث الملكية من جدول الرابط المحدد فقط. كل الروابط الموجودة يجب
    // أن تُحلّ إلى مالك واحد؛ رابط مفقود أو دورة أو اختلاف مالكين = غير محسوم.
    final visited = seen ?? <String>{};
    final inherited = <bool>[];
    var hasLink = false;
    for (final link in identityLinkTargets.entries) {
      final id = _text(row[link.key]);
      if (id.isEmpty) continue;
      hasLink = true;
      final node = '${link.value}:$id';
      if (!visited.add(node)) return false;
      final parents = tables[link.value]!
          .where((candidate) => _text(candidate['id']) == id)
          .toList();
      if (parents.length != 1) return false;
      inherited.add(
        belongs(
          parents.single,
          source,
          sourceName,
          sourcePhone,
          unambiguous: unambiguous,
          seen: visited,
        ),
      );
    }
    if (hasLink) {
      return inherited.isNotEmpty && inherited.every((owner) => owner);
    }
    if (_name(_rowName(row)) != _name(sourceName)) return false;
    final ph = linkedPhone(row);
    if (ph.isNotEmpty) {
      // Same name AND phone can still be distinct registry IDs/code holders.
      final candidates = patients.where(
        (p) => _name(p['name']) == _name(sourceName) && _phone(p) == ph,
      );
      if (candidates.length > 1) return false;
      return ph == normPhone(sourcePhone);
    }
    return unambiguous;
  }
}

IdentityCascadeResult _result({
  int rows = 0,
  int touched = 0,
  int skipped = 0,
  bool moved = false,
  String message = '',
  String id = '',
  String phone = '',
}) => (
  rows: rows,
  touched: touched,
  skippedNoPhone: skipped,
  fileCodeMoved: moved,
  fileCodeBlocked: message.isNotEmpty,
  blocked: message.isNotEmpty,
  message: message,
  destinationPatientId: id,
  destinationIdentity: normPhone(phone).isEmpty
      ? 'none'
      : 'p:${normPhone(phone)}',
);

IdentityCascadeResult renamePatientIdentity(
  dynamic repos, {
  required String origName,
  required String newName,
  String phone = '',
  String phone2 = '',
  String clinic = '',
  String identity = '',
  String? sourcePatientId,
  String? sourcePhone,
  String? sourcePhone2,
}) {
  if (subscriptionReadOnly(repos.db)) {
    return _result(message: const SubscriptionReadOnlyException().message);
  }
  final nested = repos.db.db.autocommit == false;
  try {
    return repos.db.transaction<IdentityCascadeResult>(
          () => _apply(
            repos,
            reference: origName,
            newName: newName,
            phone: phone,
            phone2: phone2,
            clinic: clinic,
            identity: identity,
            sourcePatientId: sourcePatientId,
            sourcePhone: sourcePhone,
            sourcePhone2: sourcePhone2,
          ).result,
        )
        as IdentityCascadeResult;
  } on IdentityDenied catch (e) {
    return _result(message: e.message);
  } on SubscriptionReadOnlyException catch (e) {
    if (nested) rethrow;
    return _result(message: e.message);
  }
}

/// Dedicated explicit merge entry point. There is NO unchecked public merge
/// flag/capability. Both persisted codes are revalidated in the writer transaction.
({IdentityCascadeResult result, IdentityMap snapshot}) mergePatientIdentity(
  dynamic repos, {
  required String from,
  required String into,
  required String keptCode,
}) =>
    repos.db.transaction<
          ({IdentityCascadeResult result, IdentityMap snapshot})
        >(() {
          final selection = PatientIdentitySelection(
            repos,
            names: [from, into],
            ids: [from, into],
          );
          final a = selection.resolve(from, allowLegacy: true);
          final b = selection.resolve(into, allowLegacy: true);
          if (a == null || b == null) {
            throw const IdentityDenied('Patient not found.');
          }
          if (a['id'] == b['id']) {
            throw const IdentityDenied('The two files are the same.');
          }
          _equalCodes(a, b, keptCode);
          return _apply(
            repos,
            reference: _text(a['name']),
            newName: _text(b['name']),
            sourcePatientId: _text(a['id']),
            mergeInto: _text(b['id']),
            keptCode: keptCode,
          );
        })
        as ({IdentityCascadeResult result, IdentityMap snapshot});

/// م413 — الدمج العام: الرقم الباقي **يختاره المالك** في المعاينة.
///
/// كان العقد يتطلب رقماً صالحاً **متطابقاً** على الملفين فيرفض أي زوجٍ
/// مختلفَين أو بلا رقم (codeMismatch). بعد التعميم: الرقم المختار يجب أن
/// يكون صالحاً ويطابق رقمَ **أيِّ** ملفٍّ يحمل رقماً. ملفٌ بلا رقم لا يقيّد
/// الاختيار، وكلاهما بلا رقم يُدمجان بلا رقم.
void _equalCodes(IdentityMap a, IdentityMap b, String kept) {
  final ac = normalizeFileCode(_text(a['file_code']));
  final bc = normalizeFileCode(_text(b['file_code']));
  final keptN = normalizeFileCode(kept);
  // بلا رقمٍ على أيٍّ منهما: المختار الفارغ مشروع، أو مطابقةُ الحامل الوحيد.
  if (ac == null && bc == null) {
    if (keptN != null) {
      throw const IdentityDenied(
        'No file code exists on either patient; merge must not invent one.',
        codeMismatch: true,
      );
    }
    return;
  }
  if (keptN == null) {
    throw const IdentityDenied(
      'A valid kept file code must be chosen from one of the two patients.',
      codeMismatch: true,
    );
  }
  if ((ac != null && keptN == ac) || (bc != null && keptN == bc)) return;
  throw const IdentityDenied(
    'The kept file code must match a code already held by one of the patients.',
    codeMismatch: true,
  );
}

({IdentityCascadeResult result, IdentityMap snapshot}) _apply(
  dynamic repos, {
  required String reference,
  required String newName,
  String phone = '',
  String phone2 = '',
  String clinic = '',
  String identity = '',
  String? sourcePatientId,
  String? sourcePhone,
  String? sourcePhone2,
  String? mergeInto,
  String keptCode = '',
}) {
  // Reject before any repository can queue a sync kick, even in a caller's
  // transaction (LocalDb's nested rollback does not restore pending kicks).
  if (subscriptionReadOnly(repos.db)) {
    throw const SubscriptionReadOnlyException();
  }
  final nm = newName.trim(), cl = clinic.trim();
  if (nm.isEmpty) throw const IdentityDenied('Patient name cannot be empty.');
  final s = PatientIdentitySelection(
    repos,
    names: [reference, nm],
    ids: [?sourcePatientId, ?mergeInto],
  );
  final source = s.resolve(
    reference,
    exactId: sourcePatientId,
    phone: sourcePhone,
    identity: identity,
    clinic: cl,
  );
  final oldName = source == null ? reference.trim() : _text(source['name']);
  final sameNames = s.patients
      .where((p) => _name(p['name']) == _name(oldName))
      .toList();
  final oldRows = s.tables.values
      .expand((r) => r)
      .where(
        (r) =>
            _name(_rowName(r)) == _name(oldName) &&
            (cl.isEmpty || _clinic(r) == cl),
      );
  final phones = s.distinctIdentityPhones(oldName);
  if (source != null &&
      sourcePhone != null &&
      normPhone(sourcePhone) != _phone(source)) {
    throw const IdentityDenied(
      'Original phone does not match the selected patient ID.',
    );
  }
  if (source != null &&
      sourcePhone2 != null &&
      normPhone(sourcePhone2) != normPhone(source['phone2'])) {
    throw const IdentityDenied(
      'Second phone changed after the file was opened. Reopen the file.',
    );
  }
  var oldPhone = source == null ? (sourcePhone ?? '') : _text(source['phone']);
  if (oldPhone.isEmpty && identity.startsWith('p:')) {
    oldPhone = identity.substring(2).split(':').first;
  }
  if (oldPhone.isEmpty && source != null) oldPhone = _phone(source);
  if (source == null && oldPhone.isEmpty && identity != 'none') {
    if (phones.length > 1) {
      throw const IdentityDenied(
        'Ambiguous patient phone. Select the original identity.',
      );
    }
    if (phones.length == 1) oldPhone = phones.single;
  }
  if (source == null && sameNames.isNotEmpty) {
    throw const IdentityDenied(
      'Source identity does not match the patient registry.',
    );
  }
  final unambiguous =
      sameNames.length <= 1 && phones.length <= 1 && identity.isEmpty;
  bool mine(IdentityMap r) =>
      s.belongs(r, source, oldName, oldPhone, unambiguous: unambiguous);
  final selected = <String, List<IdentityMap>>{
    for (final t in identityLinkedTables)
      t: s.tables[t]!
          .where((r) => mine(r) && (cl.isEmpty || _clinic(r) == cl))
          .toList(),
  };
  var remains = s.tables.values
      .expand((r) => r)
      .any((r) => mine(r) && cl.isNotEmpty && _clinic(r) != cl);
  final target = mergeInto == null
      ? null
      : s.resolve(mergeInto, exactId: mergeInto);
  if (target != null) _equalCodes(source!, target, keptCode);
  final effPhone = target != null
      ? _text(target['phone'])
      : phone.trim().isNotEmpty
      ? phone.trim()
      : oldPhone;
  final destId = target != null
      ? _text(target['id'])
      : patientKeyFor(name: nm, phone: effPhone);
  if (destId == null || destId.isEmpty) {
    throw const IdentityDenied('Cannot resolve destination patient identity.');
  }
  s.extend(ids: [destId]); // الوجهةُ تُفحَص ضدَّ سجلّها وصفوفها
  if (target == null) {
    // PK محلي عالمي؛ ownerClause يخفي صف الحساب الآخر لكن ON CONFLICT لا
    // يخفيه. ارفض قبل الكتابة كي لا يعاد ختمه للحساب الحالي.
    if (repos.patients.idBelongsToAnotherOwner(destId)) {
      throw const IdentityDenied(
        'وجهة الاسم والهاتف محجوزة لحساب آخر على هذا الجهاز — لم نكتب فوقها. '
        'بدّل للحساب الصحيح أو اختر بيانات مختلفة',
      );
    }
    // م410 — getAll يخفي القبور، بينما upsertLocal يحييها. فحصٌ نقطيٌّ داخل
    // المعاملة يمنع كتابة شخص حي فوق هوية/رقم ملفٍّ محذوف لشخص آخر.
    final occupied = repos.patients.getByIdIncludingDeleted(destId);
    final occupiedDeleted =
        occupied != null &&
        (occupied['_deleted'] == 1 || occupied['_deleted'] == true);
    if (occupiedDeleted && _text(occupied['id']) != _text(source?['id'])) {
      throw const IdentityDenied(
        'وجهة الاسم والهاتف استُخدمت لملف محذوف — لم نكتب فوقه. '
        'راجع الملف المحذوف أو اختر بيانات مختلفة',
      );
    }
    for (final other in s.patients) {
      if (other['id'] == source?['id']) continue;
      if (_text(other['id']) == destId ||
          patientKeyFor(
                name: _text(other['name']),
                phone: _text(other['phone']),
              ) ==
              destId ||
          (_name(other['name']) == _name(nm) &&
              _phone(other) == normPhone(effPhone))) {
        throw const IdentityDenied(
          'Destination already belongs to another patient. Rename is blocked; use explicit merge only for equal valid file codes.',
        );
      }
    }
    // Even a registry-less destination must not absorb existing records.
    for (final r in s.tables.values.expand((r) => r)) {
      if (mine(r)) continue;
      if (_text(r['patient_id']) == destId ||
          (_name(_rowName(r)) == _name(nm) &&
              s.linkedPhone(r) == normPhone(effPhone))) {
        throw const IdentityDenied(
          'Destination has another patient’s records. Rename is blocked.',
        );
      }
    }
  }

  // All configuration moves are planned BEFORE the first mutation. Phone keys
  // are matched against the OLD phone, never the edited phone. Bare legacy keys
  // cannot be assigned to one of multiple same-name patients.
  String? mappedKey(String key) => s.mappedMedicalKey(
    key,
    oldName: oldName,
    oldPhone: oldPhone,
    newName: nm,
    newPhone: effPhone,
    clinic: cl,
  );

  final cfgRaw = repos.settings.get('app.config');
  var cfg = cfgRaw is Map
      ? Map<String, Object?>.from(cfgRaw)
      : <String, Object?>{};
  final planRows = Map<String, Object?>.from(
    repos.settings.valuesWithPrefix('tp:') as Map,
  );
  bool anotherClinicKey(String key) {
    final parts = key.split('|');
    return cl.isNotEmpty &&
        parts.length >= 2 &&
        parts.first == oldName &&
        parts[1] != cl &&
        (parts.length == 2 ||
            (parts.length == 3 && normPhone(parts[2]) == normPhone(oldPhone)));
  }

  if (cl.isNotEmpty) {
    final registryClinic = source == null ? '' : _clinic(source);
    remains = remains || (registryClinic.isNotEmpty && registryClinic != cl);
    for (final kind in const ['patientMedical', 'treatmentPlans']) {
      final map = cfg[kind];
      if (map is Map && map.keys.any((k) => anotherClinicKey('$k'))) {
        remains = true;
      }
    }
    for (final key in planRows.keys) {
      final cut = key.lastIndexOf(':');
      if (cut > 3 && anotherClinicKey(key.substring(3, cut))) remains = true;
    }
  }
  final configUndo = <String, Object?>{};
  var configChanged = false;
  for (final kind in const ['patientMedical', 'treatmentPlans']) {
    final raw = cfg[kind];
    if (raw is! Map) continue;
    final out = Map<String, Object?>.from(raw);
    final undo = <String, Object?>{};
    for (final key in raw.keys.cast<String>()) {
      final mapped = mappedKey(key);
      if (mapped == null || mapped == key) continue;
      if (out.containsKey(mapped) && target == null) {
        throw const IdentityDenied(
          'Destination medical/configuration key already exists. Nothing was changed.',
        );
      }
      undo[key] = raw[key];
      undo[mapped] = raw[mapped];
      out.putIfAbsent(mapped, () => raw[key]);
      if (!(remains && !key.contains('|'))) {
        out.remove(key);
        cfg = markMapKeyDeleted(cfg, kind, key);
      }
      cfg = clearMapKeyTomb(cfg, kind, mapped);
      configChanged = true;
    }
    if (undo.isNotEmpty) configUndo[kind] = undo;
    cfg[kind] = out;
  }

  final planMoves = <String, String>{};
  final planUndo = <String, Object?>{};
  for (final key in planRows.keys) {
    final cut = key.lastIndexOf(':');
    if (cut <= 3) continue;
    final mapped = mappedKey(key.substring(3, cut));
    if (mapped == null) continue;
    final dest = 'tp:$mapped${key.substring(cut)}';
    if (dest == key) continue;
    if (planMoves.containsValue(dest) ||
        (planRows.containsKey(dest) && target == null)) {
      throw const IdentityDenied(
        'Destination treatment stage already exists. Nothing was changed.',
      );
    }
    planMoves[key] = dest;
    planUndo[key] = planRows[key];
    planUndo[dest] = planRows[dest];
  }
  final mergeAudits = <String, Object?>{};
  final snapshot = <String, Object?>{
    'version': 399,
    'fromRow': source,
    'intoRow': target,
    'linked': selected,
    'mergeAudits': mergeAudits,
    'configUndo': configUndo,
    'planUndo': planUndo,
    if (target != null)
      'priorMergeIds': [
        for (final r in repos.db.query('SELECT id FROM merge_log')) r['id'],
      ],
  };

  var count = 0;
  for (final t in identityLinkedTables) {
    for (final row in selected[t]!) {
      final changes = <String, Object?>{
        'patient_name': nm,
        if (t != 'xrays') 'name': nm,
        'patient_id': destId,
        if (target != null || effPhone.isNotEmpty) 'phone': effPhone,
        if (phone2.isNotEmpty &&
            const ['records', 'prosthetics', 'debts'].contains(t))
          'phone2': phone2,
      };
      // Do not turn an exact-ID no-op into a synthetic local edit: that would
      // append audit entries and advance HLC/dirty metadata despite no domain
      // identity change. Each linked row is assessed independently.
      if (!_hasDomainDelta(row, changes)) continue;
      final audit = appendAudit(row, changes);
      final originalAudit =
          (row['_audit'] is List ? row['_audit'] as List : const [])
              .map(jsonEncode)
              .toSet();
      final added = audit
          .where((entry) => !originalAudit.contains(jsonEncode(entry)))
          .toList();
      final tableAudits =
          mergeAudits.putIfAbsent(t, () => <String, Object?>{})
              as Map<String, Object?>;
      tableAudits['${row['id']}'] = added;
      identityRepo(repos, t).upsertLocal({...row, ...changes, '_audit': audit});
      count++;
    }
  }
  if (configChanged) repos.settings.set('app.config', cfg);
  for (final e in planMoves.entries) {
    if (!planRows.containsKey(e.value)) {
      repos.settings.set(e.value, planRows[e.key]);
    }
    final oldPlanKey = e.key.substring(3, e.key.lastIndexOf(':'));
    if (!(remains && !oldPlanKey.contains('|'))) {
      repos.settings.softDelete(e.key);
    }
  }
  if (source != null) {
    // Merge retains all target fields; source-only extras survive too. Full
    // conflicting source metadata remains in the exact-ID undo snapshot.
    final moved = <String, Object?>{
      ...patientDomainFields(source),
      if (target != null) ...patientDomainFields(target),
      'id': destId,
      'name': nm,
      'patient_id': destId,
      if (effPhone.isNotEmpty) 'phone': effPhone,
      if (phone2.isNotEmpty) 'phone2': phone2,
      // م413 — الرقم الباقي هو ما اختاره المالك، ولو كان رقم الذاهب. الوجهة
      // بلا رقم ترث رقم الحامل. واللقطة (intoRow) تحفظ رقم الوجهة الأصلي
      // فيعود عند الفكّ.
      if (target != null)
        'file_code':
            ?normalizeFileCode(keptCode) ??
            normalizeFileCode(_text(target['file_code'])),
    };
    // Registry writes are subject to the same domain-delta rule as children.
    // In particular, an exact-ID request that keeps the same name/phones/key
    // must be fully byte-identical, rather than merely logically unchanged.
    if (_hasDomainDelta(source, moved)) repos.patients.upsertLocal(moved);
    if (_text(source['id']) != destId && !remains) {
      repos.patients.delete(_text(source['id']));
    }
  }
  if (target != null) {
    // Read back persisted identities, not guessed patches: repositories may
    // normalize fields. This is the undo compare-and-swap precondition.
    snapshot['appliedRegistry'] = {
      'from': repos.db.queryFirst('SELECT * FROM patients WHERE id = ?', [
        source!['id'],
      ]),
      'into': repos.patients.getById(destId),
    };
    snapshot['appliedLinked'] = {
      for (final t in identityLinkedTables)
        t: {
          for (final row in selected[t]!)
            '${row['id']}': patientIdentityFields(
              identityRepo(repos, t).getById('${row['id']}') as Map,
              xray: t == 'xrays',
            ),
        },
    };
    snapshot['configApplied'] = {
      for (final e in configUndo.entries)
        e.key: {
          for (final key in (e.value as Map).keys)
            key: (cfg[e.key] as Map)[key],
        },
    };
    snapshot['planApplied'] = {
      for (final key in planUndo.keys) key: repos.settings.get(key),
    };
  }
  final skipped = oldRows
      .where((r) => !mine(r) && s.linkedPhone(r).isEmpty)
      .length;
  return (
    result: _result(
      rows: count,
      touched: count + (configChanged ? 1 : 0),
      skipped: skipped,
      moved:
          source != null &&
          _text(source['file_code']).isNotEmpty &&
          (_text(source['id']) != destId || oldName != nm),
      id: destId,
      phone: effPhone,
    ),
    snapshot: snapshot,
  );
}

/// ══ م411 — نقلُ صفوفَ مُعاينٌ ومُؤكَّد، منفصلٌ عن إعادة التسمية ══
///
/// `renamePatientIdentity` تُعيد تسمية الهوية وتنقل تبعيتها — وهذا سلوكٌ
/// صامتٌ على الملكية لم يطلبه المستخدم. النقلُ (reassign) عمليةٌ مختلفة:
/// تعرض ما سينتقل **قبل** الكتابة، ولا تكتب إلا بمُعرّفاتٍ صريحةٍ مؤكَّدة.

/// معاينةُ النقل: تُحصي الصفوف المنتقلة لكل جدول بلا أي كتابة.
/// يرفض (يرمي) إن كان أحد الطرفين غير موجودٍ أو محذوفاً.
Map<String, int> previewReassignRows(
  dynamic repos, {
  required String sourcePatientId,
  required String destinationPatientId,
}) {
  final src = repos.patients.getById(sourcePatientId);
  final dst = repos.patients.getById(destinationPatientId);
  if (src == null || dst == null) {
    throw const IdentityDenied('أحد طرفي النقل غير موجود أو محذوف.');
  }
  if (sourcePatientId == destinationPatientId) {
    throw const IdentityDenied('الطرفان ملفٌّ واحد — لا نقلَ داخلياً.');
  }
  final counts = <String, int>{};
  for (final t in identityLinkedTables) {
    // S2-B — عدٌّ بالفهرس (idx_*_patient_id) لا getAll لكلِّ جدول.
    var n = 0;
    try {
      final repo = identityRepo(repos, t);
      final oc = repo.db.ownerClause();
      final row = repo.db.queryFirst(
        'SELECT COUNT(*) AS n FROM ${repo.tableName} WHERE _deleted = 0 '
        'AND patient_id = ?${oc.sql}',
        [sourcePatientId, ...oc.params],
      );
      n = (row?['n'] as num?)?.toInt() ?? 0;
    } catch (_) {
      n = 0; // جدولٌ بلا عمود patient_id (الطابور) ⇒ لا صفوفَ بهذا المعرّف
    }
    if (n > 0) counts[t] = n;
  }
  return counts;
}

/// تنفيذُ النقل المؤكَّد: يكتب فقط على الصفوف المسمّاة بمُعرّفاتها.
/// يرمي [IdentityDenied] عند أي تعارض، ولا يكتب شيئاً حينها (ذرّي).
bool reassignRows(
  dynamic repos, {
  required String sourcePatientId,
  required String destinationPatientId,
  required List<String> tables,
  required Map<String, List<String>> ids,
}) {
  if (subscriptionReadOnly(repos.db)) {
    throw const SubscriptionReadOnlyException();
  }
  // Preflight قبل أول كتابة — نفس شروط المعاينة.
  previewReassignRows(
    repos,
    sourcePatientId: sourcePatientId,
    destinationPatientId: destinationPatientId,
  );
  final nested = repos.db.db.autocommit == false;
  try {
    return repos.db.transaction<bool>(() {
          for (final t in tables) {
            if (!identityLinkedTables.contains(t)) {
              throw IdentityDenied('جدولٌ غير مرتبطٍ بالمريض: $t');
            }
            for (final id in ids[t] ?? const <String>[]) {
              final repo = identityRepo(repos, t);
              final row = repo.getById(id);
              if (row == null) {
                throw IdentityDenied('صفٌّ غير موجود في $t: $id');
              }
              if (_text(row['patient_id']) != sourcePatientId) {
                throw IdentityDenied(
                  'الصف $t/$id ليس مملوكاً للمصدر المختار — توقّف بلا كتابة.',
                );
              }
              repo.upsertLocal(<String, Object?>{
                ...Map<String, Object?>.from(row),
                'patient_id': destinationPatientId,
              });
            }
          }
          return true;
        })
        as bool;
  } on IdentityDenied {
    if (nested) rethrow;
    rethrow;
  } on SubscriptionReadOnlyException {
    if (nested) rethrow;
    rethrow;
  }
}

/// ══ م411/د — مسحُ سلامة الهوية الخفيف (قراءة محضة) ══
///
/// يتحقق أنّ كل صفٍّ مرتبطٍ يحمل `patient_id` يطابق ملفاً حياً. الصفوف بلا
/// `patient_id` (قديمة لم تُرقَّ) تُعدّ «موروثة» لا يتيمة — لا تجمع بينهما.
/// لا يكتب شيئاً: `written` دائماً صفر.
Map<String, int> scanPatientIdentityIntegrity(dynamic repos) {
  final liveIds = <String>{
    for (final p in (repos.patients.getAll() as List)) _text(p['id']),
  };
  var ok = 0, orphaned = 0, legacy = 0;
  for (final t in identityLinkedTables) {
    for (final row in (identityRepo(repos, t).getAll() as List)) {
      if (row is! Map || row['freeBooking'] == 1) continue;
      if (row['_deleted'] == 1 || row['_deleted'] == true) continue;
      final pid = _text(row['patient_id']);
      if (pid.isEmpty) {
        legacy++;
      } else if (liveIds.contains(pid)) {
        ok++;
      } else {
        orphaned++;
      }
    }
  }
  return {'ok': ok, 'orphaned': orphaned, 'legacy': legacy, 'written': 0};
}
