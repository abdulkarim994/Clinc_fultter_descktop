part of 'recycle_bin.dart';

abstract interface class RecycleApi {
  Future<Object?> recycle(Map<String, Object?> request);
}

String _ack(String key) => 'local.trash.ack.$key';
Row _snapshot(Row row) => Map.of(row)
  ..remove('data')
  ..remove('thumbnail_data')
  ..remove('owner_uid')
  ..remove('_dirty');

const _cursor = 'local.trash.cursor';
const _chunk = 256 * 1024;

class _Prepared {
  _Prepared(this.ops);
  final List<WireOp> ops;
}

/// Runs outside the normal push batch. Neither a large scan nor a failed
/// image transfer can acknowledge or stall unrelated financial operations.
class RecycleCloud {
  RecycleCloud(this.ctx, this.api) : actor = ctx.db.getOwnerUid() ?? '';
  final SyncContext ctx;
  final RecycleApi api;
  final String actor;
  LocalDb get db => ctx.db;
  void guard() {
    if (actor.isEmpty || ctx.isStaleEpoch || db.getOwnerUid() != actor)
      throw StateError('changed account');
  }

  Future<Object?> _call(String action, [Row fields = const {}]) async {
    guard();
    final result = await api.recycle({
      'actor': actor,
      'action': action,
      ...fields,
    });
    guard();
    return result;
  }

  Future<void>? _flight;
  Future<void> sync() => _flight ??= _run().whenComplete(() => _flight = null);
  Future<void> _run() async {
    guard();
    if (!ctx.isOnline()) return;
    if (!subscriptionReadOnly(db)) {
      final pending = db.query(
        "SELECT key FROM sync_meta g WHERE user_id=? AND key GLOB 'local.trash.v1.*' AND NOT EXISTS(SELECT 1 FROM sync_meta s WHERE s.key='local.trash.ack.'||g.key AND s.user_id=g.user_id)",
        [actor],
      );
      if (pending.isNotEmpty) {
        final keys = pending.map((r) => r['key']).toSet();
        for (final group in RecycledGroup.page(db, limit: -1)) {
          if (!keys.contains(group.key)) continue;
          try {
            await publish(group);
          } catch (_) {
            guard();
          } // no receipt: retry on next cycle
        }
      }
      await _call('expire');
    }
    while (true) {
      final cursor = int.tryParse('${getMetaValue(db, _cursor)}') ?? 0;
      final changes = await _call('changes', {'after': cursor}) as List;
      if (changes.isEmpty) break;
      db.transaction(() {
        var last = cursor;
        for (final change in changes.cast<Map>()) {
          final key = change['group_id'] as String;
          final rev = change['revision'] as int;
          if (!key.startsWith(_prefix) || rev <= last)
            throw StateError('invalid revision');
          last = rev;
          if (change['state'] == 'open') {
            final manifest = change['manifest'] as Map;
            if ((manifest['items'] as List).isEmpty)
              throw StateError('empty batch');
            // Keep locally cached originals. Only the manifest travels on reads.
            writeMetaValue(db, key, jsonEncode(manifest), actor);
            writeMetaValue(db, _ack(key), '1', actor);
          } else if (const {'purged', 'restored'}.contains(change['state'])) {
            final stored = getMetaValue(db, key);
            if (stored != null) {
              final obj = jsonDecode(stored as String);
              RecycledGroup._(
                key,
                stored,
                actor,
                DateTime.fromMillisecondsSinceEpoch(obj['at']),
                (obj['items'] as List).cast<Map>(),
              ).purge(ctx.repos, audit: false);
            }
          } else {
            throw StateError('invalid state');
          }
        }
        writeMetaValue(db, _cursor, '$last', actor);
      });
      if (changes.length < 20) break;
    }
  }

  Future<bool> publish(RecycledGroup group) async {
    guard();
    if (group._owner != actor || getMetaValue(db, group.key) != group._encoded)
      return false;
    if (getMetaValue(db, _ack(group.key)) == '1') return true;
    final targets = group._targets(ctx.repos);
    final doc = jsonDecode(group._encoded) as Map;
    for (final (index, t) in targets.indexed) {
      final item = doc['items'][index];
      if (isDirty(
        getRowRaw(db, t.repo.tableName, t.row['id'] as String, strict: true),
      ))
        return false;
      item['snapshot'] ??= _snapshot(t.row);
      final key = item['image'];
      if (key == null) continue;
      final raw =
          db.queryFirst(
                'SELECT value FROM sync_meta WHERE key=? AND user_id=?',
                [key, actor],
              )!['value']
              as String;
      final bytes = utf8.encode(raw);
      item['parts'] = (bytes.length / _chunk).ceil();
      for (var i = 0; i < bytes.length; i += _chunk) {
        final reply = await _call('stage', {
          'key': group.key,
          'media': key,
          'part': i ~/ _chunk,
          'data': base64Encode(
            bytes.sublist(i, (i + _chunk).clamp(0, bytes.length)),
          ),
        });
        if (reply == 'open') break;
        if (reply != true) return false;
      }
    }
    for (final key in (doc['plans'] as Map? ?? {}).keys) {
      (doc['planValues'] ??= {})[key] ??= jsonDecode(
        _plan(db, key)['value'] as String,
      );
    }
    final status = await _call('publish', {'key': group.key, 'manifest': doc});
    if (status != 'open') return false;
    if (getMetaValue(db, group.key) != group._encoded) return false;
    writeMetaValue(db, _ack(group.key), '1', actor);
    return true;
  }

  Future<void> purge(RecycledGroup group) async {
    guard();
    if (group._owner != actor) throw StateError('wrong owner');
    final state = await _call('purge', {'key': group.key});
    if (state != 'purged') throw StateError('group changed');
    if (getMetaValue(db, group.key) != null) group.purge(ctx.repos);
  }

  // Compute precisely the ordinary repository writes (including plan leaves)
  // in a rolled-back savepoint. No local live rows until the whole server
  // transaction, every original HLC and every acknowledgement has succeeded.
  List<WireOp> _prepare(RecycledGroup group, Map<String, String> images) {
    guard();
    return db.transaction(() {
      Map<(String, String), Row> pending() {
        final out = <(String, String), Row>{};
        for (final table in syncEntities) {
          final scope = db.ownerClause();
          for (final row in db.query(
            'SELECT * FROM "$table" WHERE (${pendingWhere(db, table)}) ${scope.sql}',
            scope.params,
          )) {
            out[(table, row['id'] as String)] = mergeRow(row)!;
          }
        }
        return out;
      }

      final before = pending();
      try {
        db.transaction<void>(() {
          group.restore(
            ctx.repos,
            writeImage: (row, bytes, thumb) => images[row['id']]!,
          );
          final ops = <WireOp>[];
          for (final e in pending().entries) {
            if (before[e.key]?['_hlc'] == e.value['_hlc']) continue;
            if (before.containsKey(e.key))
              throw StateError('overlapping local edit');
            if (e.key.$1 == 'xrays') e.value['upload_status'] = 'uploaded';
            ops.add(buildOp(ctx, e.key.$1, e.value));
          }
          throw _Prepared(ops);
        });
      } on _Prepared catch (done) {
        return done.ops;
      }
      throw StateError('missing restore plan');
    });
  }

  Future<void> restore(
    RecycledGroup group, {
    required bool Function() allowed,
    XrayRemote? remote,
  }) async {
    guard();
    if (!allowed() || !await publish(group))
      throw StateError('awaiting delete receipt');
    final images = <String, String>{};
    for (final item in group._items.where((it) => it['table'] == 'xrays')) {
      if (!allowed() || remote == null) throw StateError('storage unavailable');
      final key = item['image'] as String;
      if (!key.startsWith('local.trash.image.'))
        throw StateError('invalid image');
      var raw = getMetaValue(db, key) as String?;
      if (raw == null) {
        final parts = item['parts'] as int;
        final buf = BytesBuilder(copy: false);
        for (var i = 0; i < parts; i++) {
          final part =
              await _call('read', {'key': group.key, 'media': key, 'part': i})
                  as String;
          buf.add(base64Decode(part.replaceAll(RegExp(r'\s'), '')));
        }
        raw = utf8.decode(buf.takeBytes());
        writeMetaValue(db, key, raw, actor);
      }
      final bytes = base64Decode(jsonDecode(raw)['full']);
      final row = group
          ._targets(ctx.repos)
          .firstWhere(
            (t) => t.row['id'] == item['id'] && t.repo.tableName == 'xrays',
          )
          .row;
      final patient = '${row['patient_name']}';
      final name = '${key.split('.').last}_restored.jpg';
      if (!allowed()) throw StateError('stale restore');
      final id = await remote.upload(
        bytes,
        'xray/$actor/$patient/$name',
        patientName: patient,
        fileName: name,
      );
      guard();
      if (id.isEmpty) throw StateError('missing media receipt');
      images[item['id']] = id;
    }
    if (!allowed()) throw StateError('stale restore');
    final ops = _prepare(group, images);
    if (ops.isEmpty) throw StateError('empty restore');
    final result = await _call('restore', {
      'key': group.key,
      'ops': [for (final op in ops) op.toWire()],
    });
    if (result is! Map || result['results'] is! List)
      throw StateError('stale group');
    final acks = {for (final a in result['results'] as List) a['op_id']: a};
    final page = <PullRow>[];
    for (final op in ops) {
      final a = acks.remove(op.opId);
      if (a == null ||
          a['id'] != op.row['id'] ||
          a['applied'] != true ||
          a['server_seq'] is! int)
        throw StateError('missing receipt');
      page.add(
        PullRow(
          entity: op.entity,
          id: a['id'],
          payload: op.row,
          deleted: op.action == 'delete',
          hlc: a['applied_hlc'] ?? op.pushedHlc,
          origin: ctx.deviceId,
          serverSeq: a['server_seq'],
          txid: 0,
        ),
      );
    }
    if (acks.isNotEmpty) throw StateError('unexpected receipt');
    db.transaction(() {
      if (mergePage(ctx, page) != page.length)
        throw StateError('merge incomplete');
      if (getMetaValue(db, group.key) != null)
        group.purge(ctx.repos, audit: false);
      for (final r in page) {
        recordAudit(
          db,
          action: 'trash.restore',
          entity: r.entity,
          entityId: r.id,
          detail: {'count': group.size},
        );
      }
    });
  }
}
