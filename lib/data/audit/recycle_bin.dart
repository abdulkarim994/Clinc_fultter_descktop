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

const _prefix = 'local.trash.v1.';
const trashLabels = {
  'records': 'زيارة',
  'prosthetics': 'تركيبة',
  'debts': 'دين',
  'appointments': 'موعد',
  'patients': 'ملف مريض',
  'xrays': 'أشعة',
  'expenses': 'مصروف',
};

/// Record references to retained tombstones, never duplicate clinical payloads.
/// Capture a whole financial cascade or nothing. Replacements are excluded.
class DeletionBatch {
  DeletionBatch(this.db);
  final LocalDb db;
  final List<Map<String, String>> _refs = [];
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
    });
  }

  final _plans = <String, String>{};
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
    _plans[id] = _plan(db, id)['_hlc'] as String;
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
  bool get hasImages => _items.any((e) => e['table'] == 'xrays');
  int get size => _items.length;
  String get table => _items.last['table'] as String;

  static List<RecycledGroup> page(LocalDb db, {int limit = 20}) {
    final owner = db.getOwnerUid() ?? '';
    final rows = db.query(
      "select key,value from sync_meta where key glob '$_prefix*' and user_id=? order by key desc limit ?",
      [owner, limit],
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
      final row = repo.getByIdIncludingDeleted(item['id'] as String);
      if (row == null ||
          row['_deleted'] != 1 ||
          row['_hlc'] != item['version'] ||
          row['id'] != item['id'] ||
          (!const {'patients', 'xrays'}.contains(repo.tableName) &&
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

  void restore(Repositories repos, {RestoreImage? writeImage}) {
    final db = repos.db;
    db.transaction(() {
      final targets = _targets(repos);
      final payload = jsonDecode(_encoded) as Map;
      for (final e in (payload['plans'] as Map? ?? {}).entries) {
        final p = _plan(db, e.key);
        if (p['_hlc'] != e.value) throw StateError('plan changed');
        repos.settings.set(e.key, jsonDecode(p['value']));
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
        final row = {...t.row, '_deleted': 0}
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
    });
  }
}
