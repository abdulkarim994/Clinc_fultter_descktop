import 'dart:convert';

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

  void finish() {
    if (!_complete || _refs.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    writeMetaValue(
      db,
      '$_prefix$now.${genId()}',
      jsonEncode({'at': now, 'items': _refs}),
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
    if (repo.tableName == 'appointments') {
      recordAudit(
        repo.db,
        action: 'appointment.delete',
        entity: repo.tableName,
        entityId: id,
      );
    }
  });
}

typedef _Target = ({BaseRepository repo, Row row});

class RecycledGroup {
  RecycledGroup._(this._key, this._encoded, this._owner, this.at, this._items);
  final String _key, _encoded, _owner;
  final DateTime at;
  final List<Map> _items;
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
          '${row['date'] ?? ''}'.isEmpty)
        throw StateError('stale delete');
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
      if (t.repo.tableName != 'appointments')
        '${t.row['incomeDate'] ?? t.row['date']}',
  };

  void restore(Repositories repos) {
    final db = repos.db;
    db.transaction(() {
      final targets = _targets(repos);
      for (final t in targets) {
        final row = {...t.row, '_deleted': 0}
          ..remove('_voidedAt')
          ..remove('_voidedBy')
          ..remove('data');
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
