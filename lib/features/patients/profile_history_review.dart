import 'dart:convert';

import 'package:flutter/material.dart';
import '../../core/search/normalize.dart';
import '../../core/utils/ar_normalize.dart' show normAr;
import '../../data/audit/audit_trail.dart' show recordAudit;
import '../../data/repositories/legacy_history_search_repository.dart';
import '../../data/repositories/repositories.dart';
import 'patient_profile_reads.dart';

typedef ReviewEntry = ({
  String key,
  String entity,
  String id,
  String date,
  bool undone,
});

String _kind(String entity) => switch (entity) {
  'records' => 'زيارة',
  'prosthetics' => 'تركيبة',
  'appointments' => 'موعد',
  'xrays' => 'صورة أشعة',
  _ => 'سجل',
};

String _caption(LegacyHistoryCard card) => [
  _kind(card.table),
  if (card.service.trim().isNotEmpty) card.service,
  if (card.date.isNotEmpty) card.date,
].join(' · ');

/// Owner-only, explicit correction of one local history row. A name match
/// creates a candidate, never a patient association.
class ProfileHistoryReview {
  ProfileHistoryReview(this.repos, this.scope, this.authorized)
    : legacy = LegacyHistorySearchRepository(repos);
  final Repositories repos;
  final PatientReadScope scope;
  final bool Function() authorized;
  final LegacyHistorySearchRepository legacy;
  String get _prefix =>
      'profile.link.v1:${Uri.encodeComponent(scope.ownerUid)}:${Uri.encodeComponent(scope.clinic)}:${Uri.encodeComponent(scope.patientId)}:';

  Map<String, Object?> _check() {
    if (!authorized() ||
        !scope.exactRegistry ||
        scope.clinic.trim().isEmpty ||
        repos.db.getOwnerUid() != scope.ownerUid) {
      throw StateError('Review unavailable');
    }
    final current = PatientReadScope(
      databaseIdentity: scope.databaseIdentity,
      ownerUid: scope.ownerUid,
      patientId: scope.patientId,
      name: scope.name,
      clinic: scope.clinic,
      identity: scope.identity,
      revision: repos.patientReads.revision,
      exactRegistry: true,
    );
    assertPatientProfileReadScope(repos, current);
    final target = repos.patients.getById(scope.patientId)!;
    if (target['owner_uid'] != scope.ownerUid ||
        target['id'] != scope.patientId ||
        normalizeSearchName('${target['name']}') !=
            normalizeSearchName(scope.name)) {
      throw StateError('Patient changed');
    }
    return target;
  }

  LegacyHistoryPage candidates({LegacyHistoryCursor? after}) {
    _check();
    return legacy.searchPage(
      scope.name,
      clinic: scope.clinic,
      allowedClinics: {scope.clinic},
      exactName: true,
      profileReview: true,
      after: after,
    );
  }

  // The journal contains IDs and concurrency tokens only, never notes.
  List<ReviewEntry> journal({String? before}) {
    _check();
    final rows = repos.db.query(
      "SELECT key,value FROM sync_meta WHERE user_id=? AND key>=? AND key<? "
      "${before == null ? '' : 'AND key<?'} ORDER BY key DESC LIMIT 20",
      [
        scope.ownerUid,
        _prefix,
        '${_prefix.substring(0, _prefix.length - 1)};',
        ?before,
      ],
    );
    return [
      for (final row in rows)
        _entry(row['key'] as String, jsonDecode(row['value'] as String)),
    ];
  }

  ReviewEntry _entry(String key, Map data) => (
    key: key,
    entity: data['table'] as String,
    id: data['id'] as String,
    date: data['date'] as String? ?? '',
    undone: data['undo'] != null,
  );

  BaseRepository _repo(String entity) => switch (entity) {
    'records' => repos.records,
    'prosthetics' => repos.prosthetics,
    'appointments' => repos.appointments,
    'xrays' => repos.xrays,
    _ => throw StateError('Unsupported history source'),
  };

  Map<String, Object?> _row(String entity, String id) {
    final row = _repo(entity).getById(id);
    // Legacy JSON overlays physical columns. Reject a mismatch even on undo.
    final stored = repos.db.queryFirst(
      'SELECT patient_id,patient_name,clinic_id,_hlc FROM $entity '
      'WHERE id=? AND owner_uid=? AND _deleted=0',
      [id, scope.ownerUid],
    );
    if (row == null ||
        stored == null ||
        row['_hlc'] != stored['_hlc'] ||
        row['patient_id'] != stored['patient_id'] ||
        row['patient_name'] != stored['patient_name'] ||
        stored['patient_name'] != scope.name ||
        ('${stored['clinic_id'] ?? ''}'.isNotEmpty &&
            stored['clinic_id'] != scope.clinic) ||
        (entity == 'appointments' &&
            !const {null, '', 0, false}.contains(row['isBreak'])) ||
        row['id'] != id ||
        row['owner_uid'] != scope.ownerUid ||
        (row['clinic'] ?? row['clinic_id']) != scope.clinic ||
        (entity != 'xrays' &&
            (row['name'] ?? row['patient_name']) != scope.name)) {
      throw StateError('History row changed');
    }
    return row;
  }

  // A visit referenced by a payment cannot move independently of its debt.
  bool _dependent(String entity, String id) =>
      (entity == 'records' || entity == 'prosthetics') &&
      repos.db.queryFirst(
            """
    SELECT 1 FROM debts d WHERE d._deleted=0 AND d.owner_uid=?
    AND CASE WHEN json_valid(d.data) THEN
      ? IN (json_extract(d.data,'\$.recordId'),json_extract(d.data,'\$.record_id'),
            json_extract(d.data,'\$.prostheticId'),json_extract(d.data,'\$.prosthetic_id'))
      OR EXISTS (SELECT 1 FROM json_each(d.data,'\$.installments') i
        WHERE CASE WHEN i.type='object' THEN ? IN (
          json_extract(i.value,'\$.recordId'),json_extract(i.value,'\$.record_id'),
          json_extract(i.value,'\$.prostheticId'),json_extract(i.value,'\$.prosthetic_id'))
        ELSE 0 END)
      ELSE 1 END LIMIT 1
    """,
            [scope.ownerUid, id, id],
          ) !=
          null;

  void link(LegacyHistoryCard card) => repos.db.transaction(() {
    final target = _check();
    if (legacy.readSelected(
              card,
              profileReview: true,
              allowedClinics: {scope.clinic},
              clinic: scope.clinic,
            ) ==
            null ||
        card.name != scope.name ||
        card.clinic != scope.clinic) {
      throw StateError('Refresh candidates');
    }
    final row = _row(card.table, card.storageId);
    Set<String> phones(Map r) => {
      for (final key in ['phone', 'phone2'])
        if (normalizeSearchPhone(r[key]).isNotEmpty)
          normalizeSearchPhone(r[key]),
    };
    final sourcePhones = phones(row), targetPhones = phones(target);
    final code = '${row['file_code'] ?? row['fileCode'] ?? ''}'.trim();
    final previous = row['patient_id'];
    final nameKey = normAr(card.name);
    // A phone alias is valid only with matching independent evidence.
    final verifiedAlias = sourcePhones
        .intersection(targetPhones)
        .any((phone) => previous == 'p:$phone:$nameKey');
    if ((sourcePhones.isNotEmpty &&
            targetPhones.isNotEmpty &&
            sourcePhones.intersection(targetPhones).isEmpty) ||
        (code.isNotEmpty && code != target['file_code']) ||
        (previous != null &&
            previous != '' &&
            previous != card.name &&
            previous != 'n:$nameKey' &&
            previous != 'n:${normalizeSearchName(card.name)}' &&
            !verifiedAlias) ||
        [
          'isDebt',
          'isDebtPayment',
          'isAnalysis',
          'debtId',
          'analysisOf',
          'prostheticId',
        ].any((k) => !const {null, '', 0, false}.contains(row[k])) ||
        _dependent(card.table, card.storageId)) {
      throw StateError('Conflicting identity or dependent history');
    }
    _repo(card.table).upsertLocal(
      {...row, 'patient_id': scope.patientId}..remove('data'),
      base: row,
      inferPatientId: false,
    );
    final saved = _row(card.table, card.storageId);
    if (saved['patient_id'] != scope.patientId || saved['_hlc'] == null) {
      throw StateError('Link failed');
    }
    final stamp = DateTime.now().microsecondsSinceEpoch;
    repos.db.execute('INSERT INTO sync_meta(key,value,user_id) VALUES(?,?,?)', [
      '$_prefix$stamp:${saved['_hlc']}',
      jsonEncode({
        'table': card.table,
        'id': card.storageId,
        'date': card.date,
        'prior': previous,
        'hlc': saved['_hlc'],
      }),
      scope.ownerUid,
    ]);
    _finish('history.link', card.table, card.storageId);
  });

  void _finish(String action, String entity, String id) {
    if (repos.db.db.updatedRows != 1) throw StateError('Journal write failed');
    recordAudit(
      repos.db,
      action: action,
      entity: entity,
      entityId: entity == 'xrays' ? null : id,
    );
  }

  void undo(String key) => repos.db.transaction(() {
    _check();
    if (!key.startsWith(_prefix)) throw StateError('Wrong review scope');
    final data =
        jsonDecode(
              repos.db.query(
                    'SELECT value FROM sync_meta WHERE key=? AND user_id=?',
                    [key, scope.ownerUid],
                  ).single['value']
                  as String,
            )
            as Map;
    final entry = _entry(key, data);
    final row = _row(entry.entity, entry.id);
    if (entry.undone ||
        _dependent(entry.entity, entry.id) ||
        row['patient_id'] != scope.patientId ||
        row['_hlc'] != data['hlc'] ||
        (data['prior'] != null &&
            repos.db.queryFirst('SELECT 1 FROM patients WHERE id=?', [
                  data['prior'],
                ]) !=
                null)) {
      throw StateError('A later edit prevents undo');
    }
    _repo(entry.entity).upsertLocal(
      {...row, 'patient_id': data['prior']}..remove('data'),
      base: row,
      inferPatientId: false,
    );
    final restored = _row(entry.entity, entry.id);
    if (restored['patient_id'] != data['prior'] || restored['_hlc'] == null) {
      throw StateError('Undo failed');
    }
    data['undo'] = restored['_hlc'];
    repos.db.execute('UPDATE sync_meta SET value=? WHERE key=? AND user_id=?', [
      jsonEncode(data),
      key,
      scope.ownerUid,
    ]);
    _finish('history.undo', entry.entity, entry.id);
  });
}

Future<void> showHistoryReview(
  BuildContext context,
  ProfileHistoryReview review,
  VoidCallback changed,
) async {
  final cursors = <LegacyHistoryCursor?>[null];
  final journalPages = <String?>[null];
  String? error;
  var history = false;
  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, refresh) {
        late final LegacyHistoryPage candidates;
        late final List<ReviewEntry> entries;
        late final Map<String, Object?> target;
        late final int confirmed;
        try {
          target = review._check();
          candidates = history
              ? const LegacyHistoryPage([])
              : review.candidates(after: cursors.last);
          entries = history
              ? review.journal(before: journalPages.last)
              : const [];
          confirmed =
              review.repos.db
                      .query(
                        """SELECT sum(n) AS n FROM (
        SELECT count(*) n FROM records WHERE _deleted=0 AND owner_uid=? AND patient_id=?
          AND coalesce(nullif(clinic,''),clinic_id)=?
        UNION ALL SELECT count(*) FROM prosthetics WHERE _deleted=0 AND owner_uid=? AND patient_id=?
          AND coalesce(json_extract(data,'\$.clinic'),clinic_id)=?
        UNION ALL SELECT count(*) FROM appointments WHERE _deleted=0 AND owner_uid=? AND patient_id=?
          AND coalesce(nullif(clinic,''),clinic_id)=?
        UNION ALL SELECT count(*) FROM xrays WHERE _deleted=0 AND owner_uid=? AND patient_id=?
          AND coalesce(json_extract(data,'\$.clinic'),clinic_id)=?)""",
                        [
                          for (int i = 0; i < 4; i++) ...[
                            review.scope.ownerUid,
                            review.scope.patientId,
                            review.scope.clinic,
                          ],
                        ],
                      )
                      .single['n']
                  as int;
        } catch (_) {
          return AlertDialog(
            title: const Text('تعذّر التحقق من صلاحية الملف'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('إغلاق'),
              ),
            ],
          );
        }
        final description = [
          review.scope.name,
          review.scope.clinic,
          if ('${target['file_code'] ?? ''}'.isNotEmpty)
            'ملف ${target['file_code']}',
          if ('${target['phone'] ?? ''}'.isNotEmpty) '${target['phone']}',
        ].join(' · ');
        Future<void> run(String label, VoidCallback action) async {
          final ok = await showDialog<bool>(
            context: ctx,
            builder: (d) => AlertDialog(
              title: Text(label),
              content: Text(
                '$description\nتأكد من هوية صاحب السجل من مصدر مستقل قبل التأكيد.',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(d),
                  child: const Text('إلغاء'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(d, true),
                  child: const Text('تأكيد'),
                ),
              ],
            ),
          );
          if (!ctx.mounted || ok != true) return;
          try {
            action();
            changed();
            error = null;
            journalPages.length = 1;
            cursors.length = 1;
            history = true;
          } catch (_) {
            error =
                'تعذّر التغيير. راجع الهاتف والروابط المالية وأي تعديل أحدث.';
          }
          if (ctx.mounted) refresh(() {});
        }

        return AlertDialog(
          title: const Text('مراجعة السجلات المحلية'),
          content: SizedBox(
            width: 480,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(description),
                  Text('مرتبطة بمعرّف الملف · $confirmed'),
                  TextButton(
                    onPressed: () => refresh(() {
                      history = !history;
                      error = null;
                    }),
                    child: Text(
                      history
                          ? 'عرض السجلات غير المرتبطة'
                          : 'سجل الربط والتراجع',
                    ),
                  ),
                  if (error != null)
                    Text(
                      error!,
                      style: TextStyle(color: Theme.of(ctx).colorScheme.error),
                    ),
                  if (!history && candidates.cards.isEmpty)
                    const Text(
                      'لا توجد سجلات محلية بالاسم نفسه تحتاج للمراجعة',
                    ),
                  if (history && entries.isEmpty)
                    const Text('لا توجد عمليات ربط على هذا الجهاز'),
                  for (final c in candidates.cards)
                    ListTile(
                      title: Text(_caption(c)),
                      subtitle: Text(
                        c.phone.isEmpty ? 'لا يوجد هاتف' : c.phone,
                      ),
                      trailing: TextButton(
                        onPressed: () => run(
                          'ربط ${_caption(c)}؟\n${c.phone.isEmpty ? 'بلا هاتف' : c.phone}',
                          () => review.link(c),
                        ),
                        child: const Text('ربط'),
                      ),
                    ),
                  for (final e in entries)
                    ListTile(
                      title: Text(_kind(e.entity)),
                      subtitle: e.date.isEmpty ? null : Text(e.date),
                      trailing: e.undone
                          ? const Text('تم التراجع')
                          : TextButton(
                              onPressed: () => run(
                                'التراجع عن ربط ${_kind(e.entity)} ${e.date}؟',
                                () => review.undo(e.key),
                              ),
                              child: const Text('تراجع'),
                            ),
                    ),
                  Wrap(
                    children: [
                      if (history
                          ? journalPages.length > 1
                          : cursors.length > 1)
                        TextButton(
                          onPressed: () => refresh(() {
                            if (history) {
                              journalPages.removeLast();
                            } else {
                              cursors.removeLast();
                            }
                          }),
                          child: const Text('السابق'),
                        ),
                      if (history ? entries.length == 20 : candidates.hasMore)
                        TextButton(
                          onPressed: () => refresh(() {
                            if (history) {
                              journalPages.add(entries.last.key);
                            } else {
                              cursors.add(candidates.cards.last.cursor);
                            }
                          }),
                          child: const Text('التالي'),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('إغلاق'),
            ),
          ],
        );
      },
    ),
  );
}
