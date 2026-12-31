import 'dart:convert';
import 'dart:typed_data';
import '../sync/merge/config_tombs.dart';

import '../../core/utils/js_compat.dart' show jsTruthy;
import '../../core/utils/uid.dart';
import '../db/local_db.dart';
import '../repositories/base_repository.dart';
import '../repositories/repositories.dart';
import '../sync/db_sync.dart';
import 'audit_trail.dart';
import '../sync/context.dart';
import '../sync/transport.dart';
import '../sync/entities.dart';
import '../sync/pull.dart' show mergePage;
import '../sync/push.dart' show buildOp, SyncIssue, syncFailureLabel;
import '../cloud/r2_client.dart';
import '../license/clinic_access.dart' show subscriptionReadOnly;
part 'recycle_cloud.dart';

const _prefix = 'local.trash.v1.';
const trashLabels = {
  'records': 'زيارة',
  'prosthetics': 'تركيبة',
  'debts': 'دين',
  'appointments': 'موعد',
  'patients': 'ملف مريض',
  'xrays': 'أشعة',
  'expenses': 'مصروف',
  'employees': 'موظف',
};

/// Keep the original values with each version so compaction cannot destroy recovery.
/// Capture a whole financial cascade or nothing. Replacements are excluded.
class DeletionBatch {
  DeletionBatch(this.db);
  final LocalDb db;
  final List<Row> _refs = [];
  bool _complete = true;
  void capture(BaseRepository repo, String id, void Function() remove) {
    final before = repo.getById(id);
    remove();
    final after = repo.getByIdIncludingDeleted(id);
    if (before == null ||
        after == null ||
        after['_deleted'] != 1 ||
        after['_hlc'] == null) {
      _complete = false;
      return;
    }
    _refs.add({
      'table': repo.tableName,
      'id': id,
      'version': '${after['_hlc']}',
      'snapshot': _snapshot(after),
    });
  }

  final _plans = <String, String>{};
  final _planValues = <String, Object?>{};
  final _config = <String, Map<String, Object?>>{};
  final _cleanup = <void Function()>[];
  void afterCommit(void Function() fn) => _cleanup.add(fn);
  void committed() {
    for (final fn in _cleanup) {
      try {
        fn();
      } catch (_) {
        /* durable tombstone and delete queue already committed */
      }
    }
    _cleanup.clear();
  }

  void capturePlan(String id) {
    final plan = _plan(db, id);
    _plans[id] = plan['_hlc'] as String;
    _planValues[id] = jsonDecode(plan['value'] as String);
  }

  void captureSetting(String field, String key, Object? value) {
    (_config[field] ??= {})[key] = value;
  }

  void captureImage(
    BaseRepository repo,
    String id,
    Uint8List? bytes,
    Uint8List? thumb,
  ) {
    if (repo.getById(id) == null) return;
    if (bytes == null || bytes.isEmpty)
      throw StateError('original unavailable');
    capture(repo, id, () => repo.delete(id));
    // Separate payload keeps the list/preview independent of image size.
    final key = 'local.trash.image.${genId()}';
    writeMetaValue(
      db,
      key,
      jsonEncode({
        'full': base64Encode(bytes),
        if (thumb != null) 'thumb': base64Encode(thumb),
      }),
      db.getOwnerUid() ?? '',
    );
    _refs.last['image'] = key;
  }

  void finish() {
    if (!_complete || _refs.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    writeMetaValue(
      db,
      '$_prefix$now.${genId()}',
      jsonEncode({
        'at': now,
        'items': _refs,
        'plans': _plans,
        'planValues': _planValues,
        'config': _config,
      }),
      db.getOwnerUid() ?? '',
    );
  }
}

void recycleSingle(BaseRepository repo, String id) {
  if (!const {'expenses', 'appointments'}.contains(repo.tableName))
    throw ArgumentError('unsupported');
  repo.db.transaction(() {
    final batch = DeletionBatch(repo.db);
    batch.capture(repo, id, () => repo.delete(id));
    batch.finish();
  });
}

Map _plan(LocalDb db, String id) {
  if (!id.startsWith('tp:')) throw StateError('invalid plan');
  final oc = db.ownerClause();
  final row = db.queryFirst(
    'select _hlc,value from settings where id=? and _deleted=1${oc.sql}',
    [id, ...oc.params],
  );
  if (row == null || row['value'] == null) throw StateError('missing plan');
  return row;
}

typedef RestoreImage =
    String Function(Row source, Uint8List bytes, Uint8List? thumbnail);
typedef _Target = ({BaseRepository repo, Row row});

class RecycledGroup {
  RecycledGroup._(this._key, this._encoded, this._owner, this.at, this._items);
  final String _key, _encoded, _owner;
  final DateTime at;
  final List<Map> _items;
  String get key => _key;
  String get category =>
      table == 'records' &&
          _items.last['snapshot'] is Map &&
          jsTruthy(_items.last['snapshot']['isAnalysis'])
      ? 'income'
      : table;
  bool get hasImages => _items.any((e) => e['table'] == 'xrays');
  int get size => _items.length;
  String get table => _items.last['table'] as String;

  // Read only category/count for the overview. Do not materialize every
  // patient, debt and visit snapshot when a selection checkbox changes.
  static const _categorySql = r"""
    CASE WHEN json_valid(g.value) THEN
      CASE WHEN json_extract(g.value,'$.items[#-1].table')='records'
        AND json_extract(g.value,'$.items[#-1].snapshot.isAnalysis') IN (1,'1','true')
        THEN 'income' ELSE json_extract(g.value,'$.items[#-1].table') END
    END
  """;
  static const _pendingSql = """
    NOT EXISTS(SELECT 1 FROM sync_meta r
      WHERE r.key='local.trash.ack.'||g.key AND r.user_id=g.user_id)
  """;

  static Map<String, int> counts(LocalDb db) {
    final rows = db.query(
      "SELECT $_categorySql AS category, count(*) AS n FROM sync_meta g "
      "WHERE g.key GLOB '$_prefix*' AND g.user_id=? GROUP BY category",
      [db.getOwnerUid() ?? ''],
    );
    return {
      for (final r in rows)
        if (r['category'] == 'income' || trashLabels.containsKey(r['category']))
          r['category'] as String: r['n'] as int,
    };
  }

  static List<RecycledGroup> page(
    LocalDb db, {
    int limit = 20,
    String? category,
    bool pendingOnly = false,
  }) {
    final owner = db.getOwnerUid() ?? '';
    final rows = db.query(
      "SELECT g.key,g.value FROM sync_meta g WHERE g.key GLOB '$_prefix*' AND g.user_id=? "
      "${category == null ? '' : 'AND ($_categorySql)=? '}"
      "${pendingOnly ? 'AND $_pendingSql ' : ''}"
      "ORDER BY g.key DESC LIMIT ?",
      [owner, if (category != null) category, limit],
    );
    final result = <RecycledGroup>[];
    for (final r in rows) {
      try {
        final payload = jsonDecode(r['value'] as String);
        final items = (payload['items'] as List).cast<Map>();
        if (items.isEmpty ||
            !items.every(
              (e) =>
                  trashLabels.containsKey(e['table']) &&
                  e['id'] is String &&
                  e['version'] is String,
            ))
          continue;
        result.add(
          RecycledGroup._(
            r['key'] as String,
            r['value'] as String,
            owner,
            DateTime.fromMillisecondsSinceEpoch(payload['at'] as int),
            items,
          ),
        );
      } catch (_) {
        /* never guess an incomplete link */
      }
    }
    return result;
  }

  List<_Target> _targets(Repositories repos) {
    final db = repos.db;
    if ((db.getOwnerUid() ?? '') != _owner ||
        getMetaValue(db, _key) != _encoded)
      throw StateError('scope changed');
    final targets = <_Target>[];
    for (final item in _items) {
      final repo = repos.all.firstWhere((r) => r.tableName == item['table']);
      final stored = repo.getByIdIncludingDeleted(item['id'] as String);
      final snap = item['snapshot'];
      final row = stored == null && snap is Map
          ? Map<String, Object?>.from(snap)
          : stored;
      if (row == null ||
          row['_deleted'] != 1 ||
          row['_hlc'] != item['version'] ||
          row['id'] != item['id'] ||
          (!const {'patients', 'employees', 'xrays'}.contains(repo.tableName) &&
              '${row['date'] ?? ''}'.isEmpty))
        throw StateError('stale delete');
      if (repo.tableName == 'patients') {
        final code = '${row['file_code'] ?? ''}'.trim();
        if (code.isNotEmpty && repos.patients.fileCodeTaken(code))
          throw StateError('file code reused');
      }
      if (repo.tableName == 'xrays' && item['image'] == null)
        throw StateError('missing original');
      if (repo.tableName == 'records' &&
          jsTruthy(row['isDebtPayment']) &&
          !_items.any((d) => d['table'] == 'debts' && d['id'] == row['debtId']))
        throw StateError('incomplete payment');
      if ((repo.tableName == 'records' || repo.tableName == 'prosthetics') &&
          jsTruthy(row['isDebt']) &&
          !jsTruthy(row['isDebtPayment']) &&
          !_items.any((d) => d['table'] == 'debts'))
        throw StateError('incomplete debt');
      targets.add((repo: repo, row: row));
    }
    return targets;
  }

  Row? preview(Repositories repos) {
    try {
      return _targets(repos).last.row;
    } catch (_) {
      return null;
    }
  }

  Set<String> incomeDays(Repositories repos) => {
    for (final t in _targets(repos))
      if (const {
        'records',
        'prosthetics',
        'expenses',
        'debts',
      }.contains(t.repo.tableName))
        '${t.row['incomeDate'] ?? t.row['date']}',
  };

  void purge(Repositories repos, {bool audit = true}) {
    final db = repos.db;
    db.transaction(() {
      if ((db.getOwnerUid() ?? '') != _owner ||
          getMetaValue(db, _key) != _encoded)
        throw StateError('group changed');
      for (final item in _items) {
        final image = item['image'];
        if (image is String && image.startsWith('local.trash.image.'))
          db.execute('DELETE FROM sync_meta WHERE key=? AND user_id=?', [
            image,
            _owner,
          ]);
      }
      db.execute('DELETE FROM sync_meta WHERE key IN (?,?,?) AND user_id=?', [
        _key,
        _ack(_key),
        _attempt(_key),
        _owner,
      ]);
      if (audit)
        recordAudit(
          db,
          action: 'trash.purge',
          entity: table,
          entityId: _items.last['id'] as String,
          detail: {'count': size},
        );
    });
  }

  void restore(Repositories repos, {RestoreImage? writeImage}) {
    final db = repos.db;
    db.transaction(() {
      final targets = _targets(repos);
      final payload = jsonDecode(_encoded) as Map;
      // A second device can have received the journal before a business
      // tombstone. Advance the local clock before issuing any restore writes.
      for (final item in _items) {
        db.hlc.receive(item['version'] as String);
      }
      for (final version in (payload['plans'] as Map? ?? {}).values) {
        db.hlc.receive(version as String);
      }
      for (final e in (payload['plans'] as Map? ?? {}).entries) {
        if (e.key is! String || !(e.key as String).startsWith('tp:'))
          throw StateError('invalid plan');
        final raw = db.queryFirst('SELECT _deleted FROM settings WHERE id=?', [
          e.key,
        ]);
        if (raw == null) {
          final value = payload['planValues']?[e.key];
          if (value == null) throw StateError('missing plan');
          repos.settings.set(e.key, value);
        } else {
          final p = _plan(db, e.key);
          if (p['_hlc'] != e.value) throw StateError('plan changed');
          repos.settings.set(e.key, jsonDecode(p['value']));
        }
      }
      final config = payload['config'] as Map? ?? {};
      if (config.isNotEmpty) {
        var cfg = Map<String, Object?>.from(repos.settings.assembledConfig());
        for (final field in config.entries) {
          if (!const {'patientMedical', 'treatmentPlans'}.contains(field.key))
            throw StateError('invalid setting');
          final values = Map<String, Object?>.from(
            cfg[field.key] as Map? ?? {},
          );
          for (final item in (field.value as Map).entries) {
            if (values.containsKey(item.key))
              throw StateError('medical entry changed');
            values[item.key] = item.value;
            cfg = clearMapKeyTomb(cfg, field.key, item.key);
          }
          cfg[field.key] = values;
        }
        repos.settings.set('app.config', cfg);
      }
      for (final (i, t) in targets.indexed) {
        final row =
            {
                ...t.row,
                '_deleted': 0,
                if (t.repo.tableName != 'xrays')
                  'restoredFromHlc': t.row['_hlc'],
              }
              ..remove('_voidedAt')
              ..remove('_voidedBy')
              ..remove('data');
        if (t.repo.tableName == 'xrays') {
          final key = _items[i]['image'] as String;
          if (writeImage == null || !key.startsWith('local.trash.image.'))
            throw StateError('image store unavailable');
          final data = jsonDecode(
            db.queryFirst(
                  'select value from sync_meta where key=? and user_id=?',
                  [key, _owner],
                )!['value']
                as String,
          );
          final bytes = base64Decode(data['full']);
          final newKey = writeImage(
            t.row,
            bytes,
            data['thumb'] == null ? null : base64Decode(data['thumb']),
          );
          if (newKey == row['id'] ||
              t.repo.getByIdIncludingDeleted(newKey) != null)
            throw StateError('image collision');
          row
            ..remove('server_seq')
            ..remove('_hlc')
            ..addAll({
              'id': newKey,
              'file_key': newKey,
              'bytes': bytes.length,
              'upload_status': 'pending',
              'checksum': null,
            });
          db.execute('delete from sync_meta where key=? and user_id=?', [
            key,
            _owner,
          ]);
        }
        t.repo.upsertLocal(row, inferPatientId: false);
        recordAudit(
          db,
          action: 'trash.restore',
          entity: t.repo.tableName,
          entityId: row['id'] as String,
          detail: {'count': size},
        );
      }
      db.execute(
        'delete from sync_meta where key=? and user_id=? and value=?',
        [_key, _owner, _encoded],
      );
      if (db.db.updatedRows != 1) throw StateError('recovery changed');
      db.execute('delete from sync_meta where key IN (?,?) and user_id=?', [
        _ack(_key),
        _attempt(_key),
        _owner,
      ]);
    });
  }
}

bool hasPendingTrash(LocalDb db) =>
    db.queryFirst(
      "SELECT 1 FROM sync_meta g WHERE key GLOB 'local.trash.v1.*' AND NOT EXISTS(SELECT 1 FROM sync_meta r WHERE r.key='local.trash.ack.'||g.key AND r.user_id=g.user_id) LIMIT 1",
    ) !=
    null;

int trashDays(Map cfg) {
  final n = int.tryParse('${cfg['trashRetentionDays']}') ?? 0;
  return n > 0 && n <= 3650 ? n : 0;
}

void expireLocalTrash(Repositories repos, {DateTime? now}) {
  if (subscriptionReadOnly(repos.db)) return;
  final days = trashDays(repos.settings.assembledConfig());
  if (days == 0) return;
  final cutoff = (now ?? DateTime.now()).subtract(Duration(days: days));
  for (final group in RecycledGroup.page(repos.db, limit: -1)) {
    if (!group.at.isAfter(cutoff)) group.purge(repos);
  }
}
