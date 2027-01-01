/// ============================================================================
///  PUSH — versioned dirty rows → apply_changes → local receipts
/// ============================================================================
///
///  Delivery contract:
///   - dirty rows (tombstones included), oldest `_mod` first (causal order)
///   - idempotent ops: op_id = `<entity>:<id>:<hlc>` (server dedupe ledger)
///   - on ack, clear `_dirty` ONLY if the local `_hlc` still matches
///   - failed rows stay dirty; attempts tracked; quarantine after MAX_ATTEMPTS
///     (never auto-deleted; surfaced as "needs attention")
library;

import 'dart:async';
import 'dart:convert';

import '../../core/utils/js_compat.dart';
import '../cloud/membership_transport.dart' show MembershipRevokedException;
import '../cloud/supabase_transport.dart' show TransportException;
import '../db/local_db.dart';
import '../license/clinic_access.dart' show subscriptionReadOnly;
import '../db/local_tiers.dart';
import 'context.dart';
import 'db_sync.dart';
import 'entities.dart';
import 'merge/descriptors.dart' show splitSyncColumns;
import 'merge/shadow_store.dart' show setShadow;
import 'transport.dart';
import 'patient_retention.dart' show acknowledgeHistoryEdit;

export 'transport.dart' show IncompleteAcknowledgement;

const batchLimit = 200;

/// م215 — سقفُ حجمٍ للدفعة (بايت). الحدُّ العدديُّ وحده كان يسمح بدفعةٍ
/// تُقاس بالميغابايتات فتتجاوز مهلةَ الدورة ⇒ رميٌ ⇒ عقوبةٌ جماعية.
const batchBytesLimit = 512 * 1024;

const maxAttempts = 8;
const attemptsKey = 'sync.attempts';
// Preserve the original counter map for older readers. A counter without a
// matching version cannot be used against a corrected record.
const _attemptVersionsKey = 'sync.attemptVersions';
const quarantineKey = 'sync.quarantine';
const issueKey = 'sync.failures.v2';

Map<String, Object?> _issues(LocalDb db) =>
    _readQueue(db, issueKey, <String, Object?>{}) as Map<String, Object?>;

String _reason(Object error) {
  if (error is IncompleteAcknowledgement) return 'receipt';
  final raw = error.toString().toLowerCase();
  if (raw.contains('salary_limit')) return 'salary';
  if (raw.contains('employee_unavailable')) return 'employee';
  if (raw.contains('clinic_readonly') || raw.contains('subscription'))
    return 'readonly';
  if (raw.contains('permission') ||
      raw.contains('denied') ||
      raw.contains('forbidden') ||
      raw.contains('membership'))
    return 'permission';
  if (raw.contains('timeout')) return 'timeout';
  if (error is TransportException) {
    if (error.statusCode == 413) return 'size';
    if (error.statusCode == 401) return 'session';
    if (error.code == '42501' || error.statusCode == 403) return 'permission';
    if (error.code == '57014') return 'timeout';
    if (error.code == '23505') return 'duplicate';
    if (error.code == '23503') return 'linked';
    if (error.code?.startsWith('22') == true ||
        error.code?.startsWith('23') == true)
      return 'invalid';
  }
  return _isTransient(error) ? 'network' : 'rejected';
}

const issueLabels = {
  'receipt':
      'وصل رد ناقص من الخادم. سنعيد التحقق بنفس رقم العملية لمنع التكرار.',
  'salary':
      'تجاوز السحب الراتب المتاح بعد تحديث جهاز آخر. راجع السحب في المصروفات.',
  'employee': 'الموظف متوقف أو لم يصل بعد. سنعيد التحقق تلقائيًا.',
  'permission':
      'لا تسمح الصلاحية الحالية بالحفظ. سنحاول مجددًا بعد تحديث الوصول.',
  'readonly':
      'الحساب أو العيادة للقراءة فقط. سيُستأنف الإرسال عند السماح بالكتابة.',
  'size': 'حجم التعديل أكبر من المسموح بإرساله.',
  'session': 'يجري تجديد تسجيل الدخول.',
  'timeout': 'استغرق الخادم وقتًا طويلاً. سيُعاد الإرسال تلقائيًا.',
  'network': 'تعذّر الاتصال بالخادم. سنستأنف تلقائيًا.',
  'duplicate': 'يوجد قيد مماثل. سنعيد مطابقة النسخة المحفوظة.',
  'linked': 'السجل المرتبط لم يصل بعد. سنعيد المحاولة تلقائيًا.',
  'invalid': 'لم يقبل الخادم بيانات هذا السجل. راجع حقوله.',
  'newer': 'توجد نسخة أحدث على الخادم، يجري دمج التعديل.',
  'rejected': 'لم يؤكد الخادم الحفظ، سيُعاد التحقق تلقائيًا.',
  'legacy': 'تعديل قديم لم يُسجّل سبب تعثّره. سنعيد التحقق تلقائيًا.',
};
/// Safe for display and local diagnostics. Never persist the transport body.
String syncFailureLabel(Object error) =>
    issueLabels[_reason(error)] ?? issueLabels['rejected']!;

const _entityLabels = {
  'records': 'زيارة أو إيراد',
  'patients': 'مريض',
  'expenses': 'مصروف',
  'employees': 'موظف',
  'appointments': 'موعد',
  'xrays': 'صورة',
  'settings': 'إعداد',
  'debts': 'دين',
  'prosthetics': 'تركيبة',
  'queue_patients': 'حجز',
};
typedef SyncIssue = ({String title, String reason, int? last});
Row? _outstanding(LocalDb db, String key) {
  final i = key.indexOf(':');
  if (i <= 0) return null;
  final entity = key.substring(0, i);
  if (!syncEntities.contains(entity)) return null;
  final scope = db.ownerClause();
  return db.queryFirst(
    'SELECT * FROM "$entity" WHERE id=? AND (${pendingWhere(db, entity)}) ${scope.sql}',
    [key.substring(i + 1), ...scope.params],
  );
}

List<SyncIssue> syncIssues(LocalDb db) {
  final issues = _issues(db);
  final result = <SyncIssue>[];
  for (final key in {..._quarantine(db), ...issues.keys}) {
    final row = _outstanding(db, key);
    if (row == null) continue;
    final entry = issues[key] as Map?;
    final entity = key.split(':').first;
    final id = '${row['id']}';
    final label = row['category'] == 'salary_withdrawal'
        ? 'سحب راتب'
        : _entityLabels[entity] ?? 'سجل';
    final action = row['_deleted'] == 1
        ? 'حذف'
        : (row['server_seq'] ?? 0) == 0
        ? 'إضافة'
        : 'تعديل';
    final name =
        row['title'] ?? row['name'] ?? row['patient_name'] ?? row['date'] ?? '';
    result.add((
      title:
          '$action $label · $name #${id.length <= 12 ? id : id.substring(id.length - 12)}',
      reason: issueLabels[entry?['reason']] ?? issueLabels['legacy']!,
      last: entry?['at'] as int?,
    ));
  }
  return result;
}

void _failed(Map<String, Object?> issues, WireOp op, String reason) {
  final key = _keyOf(op.entity, op.row['id']);
  final prior = issues[key] as Map?;
  final count = prior?['version'] == op.pushedHlc
      ? (prior!['count'] as int) + 1
      : 1;
  final now = DateTime.now().millisecondsSinceEpoch;
  issues[key] = {
    'reason': reason,
    'at': now,
    'version': op.pushedHlc,
    'count': count,
    'retry': now + 60000 * (1 << ((count - 1).clamp(0, 6))),
  };
}

// A quarantine belongs to an exact local revision. New edits get an immediate
// attempt. Old clients did not store a reason or a deadline: probe them once.
void _releaseDue(LocalDb db) {
  final parked = _quarantine(db);
  final issues = _issues(db);
  if (parked.isEmpty && issues.isEmpty) return;
  final now = DateTime.now().millisecondsSinceEpoch;
  var changed = false;
  for (final key in {...parked, ...issues.keys}) {
    final row = _outstanding(db, key);
    final entry = issues[key] as Map?;
    if (row == null || (entry != null && row['_hlc'] != entry['version'])) {
      parked.remove(key);
      issues.remove(key);
      changed = true;
    } else if (parked.contains(key) && (entry?['retry'] ?? 0) <= now) {
      parked.remove(key);
      changed = true;
    }
  }
  if (changed)
    db.transaction(() {
      writeMetaValue(db, quarantineKey, jsonEncode(parked.toList()));
      writeMetaValue(db, issueKey, jsonEncode(issues));
    });
}

String _keyOf(String entity, Object? id) => '$entity:$id';

Object? _safeParse(String s) {
  try {
    return jsonDecode(s);
  } catch (_) {
    return s;
  }
}

/// م76 — حارس الأنواع عند حدود الشبكة: لا قيمة منطقية تغادر الجهاز.
///
/// العلة التي استدعته: مسار التركيبات كان يكتب `isDebt` منطقيةً خاماً،
/// والحقل ليس عموداً مرقّى في `prosthetics`، فكان يُخزَّن في كتلة `data`
/// منطقياً ثم يُدفع كما هو. على Postgres يُرجع `payload->>'isDebt'` النصّ
/// `'true'` فيرفضه `::int`، **وصفٌّ واحد فاسد يُسقط التقرير الشهري كلّه لا
/// سطراً منه**. (محلياً لا أثر: `json_extract` في SQLite يُطبّع المنطقي
/// إلى 0/1 — لذلك ظلّت العلة غير مرئية من داخل التطبيق.)
///
/// إصلاح موضع الكتابة يعالج المسار المعروف؛ هذا الحارس يُغلق **الفئة**:
/// أي مسار كتابة قائم أو قادم يعجز عن تسريب نوع منطقي إلى الشبكة. وهو
/// المكان الصحيح للحارس لأنه المَخرج الوحيد من الجهاز.
///
/// **النطاق مقصود — المستوى الأعلى من صفوف الكيانات وحده:**
///   • حمولة `settings` مستثناة تماماً: حقل `value` يحمل إعدادات الحساب
///     المحلَّلة وفيها مفاتيح منطقية **مشروعة** (أوضاع عرض وأعلام واجهة)،
///     وتطبيعها يفسد دلالتها ويكسر الدمج البنيوي للإعدادات.
///   • القيم المتداخلة (`report` و`installments` و`_rateSnapshot`) لا تُمسّ:
///     فئة العلة هي الأعلام المسطّحة، والتوغّل في البنى المتداخلة يغيّر
///     دلالةً لم تُطلَب ويخاطر بما لا يعالجه.
///   • `_deleted` غير معنيّ أصلاً: الخادم يشتقّه من نوع العملية لا من
///     الحمولة (عمود على `sync_rows`)، وهو أساساً عدد قادم من SQLite.
Map<String, Object?> normalizeWireFlags(Map<String, Object?> payload) {
  for (final k in payload.keys.toList()) {
    final v = payload[k];
    if (v is bool) payload[k] = v ? 1 : 0;
  }
  return payload;
}

/// Build the wire payload for one dirty row.
WireOp buildOp(SyncContext ctx, String entity, Row row) {
  final id = row['id'];
  final action = jsNumber(row['_deleted']) == 1 ? 'delete' : 'upsert';
  Map<String, Object?> payload;
  if (entity == 'settings') {
    final v = row['value'];
    payload = {
      'id': id,
      'value': v is String ? _safeParse(v) : v,
      'clinic_id': jsOr(row['clinic_id'], ''),
      '_hlc': row['_hlc'],
      '_origin': jsOr(row['_origin'], ctx.deviceId),
    };
  } else {
    payload = Map<String, Object?>.from(row);
    payload.remove('data'); // fields already merged onto the row
    payload.remove('server_seq'); // server owns this; assigned on apply
    // م265/د-1 — كلُّ عمودٍ محليٍّ صِرفٍ يُحذف هنا: `_dirty` وأعمدةُ الطبقات
    // معاً من مصدرٍ واحد. تسرُّبُ علامةِ التبريد إلى السلك يعني أن جهازاً
    // يُخفي عن جهازٍ آخرَ صفاً يجب أن يراه — وربما يُفهم حذفاً يوماً.
    stripLocalOnly(payload);
    // م65 — المصغّرة محلية بحتة متى كان R2 مفعّلاً: الأجهزة الأخرى ترطّبها
    // من العامل عبر `?v=thumb` (مسار _restore القائم). بلا R2 تبقى تسافر
    // لأنها حينها السبيل الوحيد للمعاينة على الجهاز الآخر.
    if (entity == 'xrays' && ctx.hasCloudImages()) {
      payload.remove('thumbnail_data');
    }
    payload['id'] = id;
    payload['_origin'] = jsOr(row['_origin'], ctx.deviceId);
    // م76 — آخر ما يمرّ قبل السلك: لا منطقي يغادر (انظر normalizeWireFlags).
    normalizeWireFlags(payload);
  }
  return WireOp(
    opId: '$entity:$id:${row['_hlc']}',
    entity: entity,
    action: action,
    row: payload,
    pushedHlc: '${row['_hlc']}',
  );
}

/// Read the selected identities again under the receipt transaction. Group by
/// table so a successful batch doesn't need a separate SELECT per operation.
Map<(String, String), Row> _currentRows(
  SyncContext ctx,
  Iterable<(String, String)> keys,
) {
  final ids = <String, List<String>>{};
  for (final (entity, id) in keys) {
    if (!syncEntities.contains(entity)) {
      throw ArgumentError('Unknown sync entity');
    }
    (ids[entity] ??= []).add(id);
  }
  final owner = ctx.db.ownerClause();
  final selected = <(String, String), Row>{};
  for (final e in ids.entries) {
    final placeholders = List.filled(e.value.length, '?').join(',');
    for (final raw in ctx.db.query(
      'SELECT * FROM ${e.key} WHERE id IN ($placeholders) ${owner.sql}',
      [...e.value, ...owner.params],
    )) {
      final row = mergeRow(raw)!;
      if (row['id'] != raw['id']) throw StateError('Invalid sync identity');
      selected[(e.key, raw['id'] as String)] = row;
    }
  }
  return selected;
}

Row? _currentRow(SyncContext ctx, String entity, String id) =>
    _currentRows(ctx, [(entity, id)])[(entity, id)];

Map<(String, String), Row> _loadOperations(SyncContext ctx, List<WireOp> ops) =>
    _currentRows(ctx, ops.map((op) => (op.entity, op.row['id'] as String)));

/// Old installations can have dirty rows without a clock, including settings
/// (which have no BaseRepository). Never send an ID we cannot replay on restart.
String ensureHlc(SyncContext ctx, String entity, Row row) {
  final existing = row['_hlc'];
  if (existing != null && existing != '') return '$existing';
  final id = row['id'] as String;
  final hlc = ctx.tick();
  if (!syncEntities.contains(entity)) {
    throw ArgumentError('Unknown sync entity');
  }
  ctx.db.execute(
    'UPDATE $entity SET _hlc = ?, '
    r"data = CASE WHEN json_valid(data) THEN json_remove(data, '$._hlc') ELSE data END "
    'WHERE id = ?',
    [hlc, id],
  );
  final saved = _currentRow(ctx, entity, id);
  if (!isDirty(saved) || saved?['_hlc'] != hlc) {
    throw StateError('Could not persist operation version');
  }
  row['_hlc'] = hlc;
  return hlc;
}

bool _matches(Row? row, String hlc) => isDirty(row) && row?['_hlc'] == hlc;

void markRowSynced(
  SyncContext ctx,
  String entity,
  String id,
  int? serverSeq,
  String pushedHlc,
) {
  if (ctx.isStaleEpoch) return;
  ctx.db.transaction(() {
    final row = _currentRow(ctx, entity, id);
    if (_matches(row, pushedHlc)) {
      _storeReceipt(ctx, entity, id, serverSeq, row!);
    }
  });
}

/// The caller holds a write transaction and has compared the pending version.
/// The row and three-way merge baseline must either both commit or both roll back.
void _storeReceipt(
  SyncContext ctx,
  String entity,
  String id,
  int? serverSeq,
  Row local,
) {
  if (serverSeq != null && jsNumOr0(local['server_seq']) > serverSeq) {
    throw const IncompleteAcknowledgement();
  }
  // Some imported rows have a second copy of the sync flags in JSON. They
  // shadow real columns in mergeRow. Promote just these flags and preserve
  // timestamps, owner, domain fields and the original edit order.
  final data = local['data'];
  final legacy =
      data is String &&
      (data.contains('"_dirty"') ||
          data.contains('"_hlc"') ||
          data.contains('"server_seq"') ||
          data.contains(r'\u'));
  const clean = r""", data = CASE WHEN json_valid(data) THEN
      json_remove(data, '$._dirty', '$._hlc', '$.server_seq') ELSE data END""";
  ctx.db.execute(
    'UPDATE $entity SET _dirty = 0, _hlc = ?, server_seq = ?'
    '${legacy ? clean : ""} WHERE id = ?',
    [local['_hlc'], serverSeq ?? local['server_seq'], id],
  );
  if (ctx.db.db.updatedRows != 1) {
    throw StateError('Could not persist sync receipt');
  }
  if (entity != 'settings') {
    LocalDb.onTableMutated(ctx.db, entity);
    acknowledgeHistoryEdit(ctx.db, entity, id, serverSeq);
    setShadow(ctx.db, entity, id, splitSyncColumns(local).domain, strict: true);
  }
}

class PushResult {
  const PushResult({
    required this.pushed,
    required this.failed,
    required this.attempted,
    required this.hasMore,
    this.rejectedReadonly = 0,
    this.notApplied = 0,
  });

  final int pushed;
  final int failed;
  final int attempted;
  final bool hasMore;

  /// م193 — عملياتٌ رفضها الخادم لعيادةٍ قراءة-فقط وحُجرت محلياً
  /// (البيانات باقية على الجهاز؛ إعادة المحاولة بعد ترقية الخطة).
  final int rejectedReadonly;

  /// م215 — عملياتٌ قال الخادمُ إنه **لم يطبّقها** (صفُّه أحدثُ من
  /// دفعتنا). صفوفُها تبقى `_dirty=1` بلا رفعِ عدّادِ محاولاتٍ ولا حجر،
  /// فتحسمها دورةُ السحب التالية دمجاً. كانت هذه الحالةُ تُمسح بصمتٍ
  /// وتُعدّ نجاحاً — وهو فقدُ بياناتٍ لا نجاح.
  final int notApplied;
}

/// Drain dirty rows to the server once.
Future<PushResult> pushOnce(SyncContext ctx, {Duration? requestTimeout, bool newBookingsOnly=false}) async {
  // م-خروج آمن — سياقٌ من حقبةِ حسابٍ انتهت (خروج/تبديل) لا يدفع ولا يختم
  // ساعاتٍ على صفوف القاعدة الحاضرة.
  if (ctx.isStaleEpoch || subscriptionReadOnly(ctx.db)) {
    return const PushResult(pushed: 0, failed: 0, attempted: 0, hasMore: false);
  }
  _releaseDue(ctx.db);
  final quarantined = _quarantine(ctx.db);

  // Rank narrow keys across entities, with one lookahead for the next
  // batch. Only selected IDs are expanded, in one query per entity.
  final keys = _pendingRows(ctx.db, quarantined, countOnly: false, newBookingsOnly:newBookingsOnly);
  if (keys.isEmpty) {
    return const PushResult(pushed: 0, failed: 0, attempted: 0, hasMore: false);
  }
  final totalCandidates = keys.length;
  final cap = ctx.pushLimit ?? batchLimit;
  final selected = _currentRows(
    ctx,
    keys.take(cap).map((key) => (key['entity'] as String, key['id'] as String)),
  );
  if (selected.values.any((row) => !isDirty(row))) {
    throw StateError('Invalid pending row');
  }
  var candidates = [
    for (final key in keys.take(cap))
      (
        entity: key['entity'] as String,
        row: selected[(key['entity'] as String, key['id'] as String)]!,
      ),
  ];
  // م215 — الميزانيةُ بالبايتات لا بالعدد وحده. كان القطعُ عند 200 عملية
  // أيّاً كان حجمُها: صفٌّ واحدٌ ثقيل (قِيس على الإنتاج صفُّ إعداداتٍ
  // بـ1.88 م.ب) يجعل الدفعةَ تحتاج نطاقاً لا يتوفر داخل مهلة الدورة
  // (20ث) ⇒ رميٌ ⇒ رفعُ عدّادِ كلِّ الـ200 ⇒ بعد ثماني دوراتٍ تُحجر
  // **مئتا صفٍّ بريء** بذنب واحد. الآن: أوّلُ سقفٍ يُبلَغ يقطع.
  //
  // والصفُّ الأكبرُ من الميزانية وحدَه يُدفع مفرداً (وإلا لم يمرّ أبداً).
  final picked = <({String entity, Row row})>[];
  var budget = 0;
  for (final c in candidates) {
    final size = _approxSize(c.row);
    if (picked.isNotEmpty &&
        (picked.length >= batchLimit || budget + size > batchBytesLimit)) {
      break;
    }
    picked.add(c);
    budget += size;
  }
  candidates = picked;

  final ops = <WireOp>[];
  if (candidates.any((c) => (c.row['_hlc'] ?? '') == '')) {
    ctx.db.transaction(() {
      for (final c in candidates) {
        ensureHlc(ctx, c.entity, c.row);
      }
    });
  }
  for (final c in candidates) {
    ops.add(buildOp(ctx, c.entity, c.row));
  }

  // Only transport errors can count against a row. Disk failures and invalid
  // receipts leave all operations replayable, including accepted server writes.
  final owner = ctx.db.getOwnerUid();
  bool obsolete() => ctx.isStaleEpoch || ctx.db.getOwnerUid() != owner;
  late final List<ApplyAck> results;
  // An RPC is atomic. Bisect a rejected batch before counting a failure
  // against any individual record. Reuse op_id and recheck the login epoch.
  final timer = Stopwatch()..start();
  while (true) {
    try {
      final request = ctx.transport.applyChanges(ops);
      results = await (requestTimeout == null
          ? request
          : request.timeout(requestTimeout - timer.elapsed));
      break;
    } on TimeoutException catch (e) {
      if (!obsolete()) {
        ctx.pushLimit = (ops.length + 1) ~/ 2;
        _recordFailedBatch(ctx, ops, e, transient: true);
      }
      rethrow;
    } on IncompleteAcknowledgement catch (error) {
      if (!obsolete()) _recordFailedBatch(ctx, ops, error, transient: true);
      rethrow;
    } on MembershipRevokedException {
      rethrow;
    } catch (e) {
      if (!obsolete()) {
        final retryable = _isTransient(e);
        if (_reason(e) == 'timeout' || _reason(e) == 'size')
          ctx.pushLimit = (ops.length + 1) ~/ 2;
        if (!retryable && ops.length > 1 && e is TransportException) {
          ops.removeRange((ops.length + 1) ~/ 2, ops.length);
          if (requestTimeout == null || timer.elapsed < requestTimeout)
            continue;
          rethrow;
        }
        _recordFailedBatch(ctx, ops, e, transient: retryable);
      }
      rethrow;
    }
  }
  if (obsolete()) {
    return PushResult(
      pushed: 0,
      failed: 0,
      attempted: ops.length,
      hasMore: false,
    );
  }
  final byOp = {for (final op in ops) op.opId: op};
  final seen = <String>{};
  if (results.length != ops.length ||
      results.any((ack) {
        final op = byOp[ack.opId];
        if (op == null || !seen.add(ack.opId) || op.row['id'] != ack.id) {
          return true;
        }
        if (ack.rejected != null) return ack.applied == true;
        // Legacy servers omit applied. Require a real sequence for every success.
        final accepted = ack.applied != false || ack.appliedHlc == op.pushedHlc;
        return accepted && (ack.serverSeq ?? 0) <= 0;
      })) {
    _recordFailedBatch(
      ctx,
      ops,
      const IncompleteAcknowledgement(),
      transient: true,
    );
    throw const IncompleteAcknowledgement();
  }

  final stamped = <String>{};
  final result = ctx.db.transaction(() {
    final localRows = _loadOperations(ctx, ops);
    final attempts = _attempts(ctx.db);
    final quarantine = _quarantine(ctx.db);
    final issues = _issues(ctx.db);
    final hadIssues = issues.isNotEmpty;
    final initialAttempts = attempts.length;
    var pushed = 0;
    var rejected = 0;
    var notApplied = 0;
    var editedAgain = false;
    for (final res in results) {
      final op = byOp[res.opId]!;
      final local = localRows[(op.entity, res.id)];
      if (!_matches(local, op.pushedHlc)) {
        // A newer local edit still needs sending. A newer clean replica must
        // never be dirtied, have its sequence rolled back, or be quarantined.
        editedAgain = editedAgain || isDirty(local);
        continue;
      }
      final key = _keyOf(op.entity, res.id);
      if (res.rejected != null) {
        _failed(issues, op, _reason(res.rejected!));
        quarantine.add(key);
        attempts.remove(key);
        rejected++;
        continue;
      }
      // A skipped replay is safe only when the server actually holds our HLC.
      if (res.applied == false && res.appliedHlc != op.pushedHlc) {
        _failed(issues, op, 'newer');
        notApplied++;
        continue;
      }
      issues.remove(key);
      _storeReceipt(ctx, op.entity, res.id, res.serverSeq, local!);
      if (op.entity == 'appointments' || op.entity == 'queue_patients') {
        stamped.add(op.entity);
      }
      if (res.ledgerUtc != null &&
          res.ledgerOffset != null &&
          const {
            'expenses',
            'records',
            'prosthetics',
            'debts',
          }.contains(op.entity)) {
        stamped.add(op.entity);
        ctx.db.execute(
          'UPDATE ${op.entity} SET created_at=?, data=json_set('
          "json_remove(COALESCE(data,'{}'), '\$.ledgerPending'), '\$.ledgerUtc', ?, '\$.ledgerOffset', ?) WHERE id=? AND _hlc=?",
          [
            res.ledgerUtc,
            res.ledgerUtc,
            res.ledgerOffset,
            res.id,
            local['_hlc'],
          ],
        );
      }
      attempts.remove(key);
      pushed++;
    }
    if (pushed == ops.length && ctx.pushLimit != null)
      ctx.pushLimit = (cap + 5).clamp(1, batchLimit);
    if (hadIssues || issues.isNotEmpty)
      writeMetaValue(ctx.db, issueKey, jsonEncode(issues));
    if (attempts.length != initialAttempts) {
      final versions = _attemptVersions(ctx.db);
      versions.removeWhere((key, _) => !attempts.containsKey(key));
      _saveAttempts(ctx.db, attempts, versions);
    }
    if (rejected > 0) {
      writeMetaValue(ctx.db, quarantineKey, jsonEncode(quarantine.toList()));
    }
    return PushResult(
      pushed: pushed,
      failed: 0,
      attempted: ops.length,
      hasMore: totalCandidates > ops.length || notApplied > 0 || editedAgain,
      rejectedReadonly: rejected,
      notApplied: notApplied,
    );
  });
  if (stamped.isNotEmpty && !ctx.isStaleEpoch)
    ctx.onLedgerReceipt?.call(stamped);
  return result;
}

// A read error or malformed queue is not an empty queue. Never replace it with
// an empty fallback on the next write.
Object _readQueue(LocalDb db, String key, Object empty) {
  final row = db.queryFirst('SELECT value FROM sync_meta WHERE key = ?', [key]);
  if (row == null) return empty;
  return jsonDecode(row['value'] as String) as Object;
}

Map<String, Object?> _attempts(LocalDb db) =>
    _readQueue(db, attemptsKey, <String, Object?>{}) as Map<String, Object?>;

Map<String, Object?> _attemptVersions(LocalDb db) =>
    _readQueue(db, _attemptVersionsKey, <String, Object?>{})
        as Map<String, Object?>;

void _saveAttempts(
  LocalDb db,
  Map<String, Object?> attempts,
  Map<String, Object?> versions,
) {
  writeMetaValue(db, attemptsKey, jsonEncode(attempts));
  writeMetaValue(db, _attemptVersionsKey, jsonEncode(versions));
}

Set<String> _quarantine(LocalDb db) =>
    (_readQueue(db, quarantineKey, const []) as List).cast<String>().toSet();

void _recordFailedBatch(
  SyncContext ctx,
  List<WireOp> ops,
  Object error, {
  required bool transient,
}) {
  ctx.db.transaction(() {
    final localRows = _loadOperations(ctx, ops);
    final attempts = _attempts(ctx.db);
    final quarantine = _quarantine(ctx.db);
    final versions = _attemptVersions(ctx.db);
    final issues = _issues(ctx.db);
    final oldSize = quarantine.length;
    var changed = false;
    for (final op in ops) {
      final id = op.row['id'] as String;
      if (!_matches(localRows[(op.entity, id)], op.pushedHlc)) continue;
      final key = _keyOf(op.entity, id);
      _failed(issues, op, _reason(error));
      if (transient) continue;
      final count = versions[key] == op.pushedHlc
          ? jsNumOr0(attempts[key]).toInt() + 1
          : 1;
      versions[key] = op.pushedHlc;
      attempts[key] = count;
      changed = true;
      if (count >= maxAttempts) quarantine.add(key);
    }
    if (issues.isNotEmpty) writeMetaValue(ctx.db, issueKey, jsonEncode(issues));
    if (changed) _saveAttempts(ctx.db, attempts, versions);
    if (quarantine.length != oldSize) {
      writeMetaValue(ctx.db, quarantineKey, jsonEncode(quarantine.toList()));
    }
  });
}

int _approxSize(Row row) {
  try {
    return utf8.encode(jsonEncode(row)).length;
  } catch (_) {
    return 1024; // صفٌّ لا يُرمَّز: قدّره وسطاً ولا تُسقط الدفعة
  }
}

/// م215 — أعطالٌ عابرة **لا تُعاقَب عليها الصفوف**: انقطاعُ شبكة، مهلة،
/// عطلُ بوابةٍ أو خادمٍ مؤقت، أو حدُّ معدل الطلبات (429). تُميَّز عن الرفض
/// الدلالي (قيدُ قاعدة، استثناءُ حارسٍ) الذي يستحق العدَّ ثم الحجر.
/// (يُفحص بالنصّ لا بالنوع: هذا الملفُّ محايدُ المنصّة — لا `dart:io` —
/// فيعمل على الويب والاختبارات كما على الجهاز.)
bool _isTransient(Object e) {
  if (e is FormatException) return true;
  if (e is TransportException) {
    final status = e.statusCode ?? 0;
    if (status >= 500 ||
        const {401, 403, 408, 425, 429}.contains(status) ||
        const {'57014', '40001', '40P01', '55P03'}.contains(e.code)) {
      return true;
    }
  }
  final s = e.toString().toLowerCase();
  return s.contains('timeout') ||
      s.contains('timed out') ||
      s.contains('socket') ||
      s.contains('network') ||
      s.contains('connection') ||
      s.contains('failed host lookup') ||
      s.contains('unreachable') ||
      s.contains('handshake') ||
      s.contains('429') ||
      s.contains('too many requests') ||
      s.contains('rate limit') ||
      // بوابةُ Supabase/PostgREST تحت الحمل أو صيانةٌ قصيرة.
      s.contains('502') ||
      s.contains('503') ||
      s.contains('504');
}

/// Only compare keys in the next batch. Later batches get a fresh check.
/// Never merge conflicting rows while deciding whether to discard a cache.
bool pendingBatchOverlaps(SyncContext ctx, Set<(String, String)> changed) {
  if (changed.isEmpty) return false;
  final quarantined = _quarantine(ctx.db);
  return _pendingRows(
    ctx.db,
    quarantined,
    countOnly: false,
  ).take(batchLimit).any((key) => changed.contains((key['entity'], key['id'])));
}

/// Count of rows waiting to sync (dirty, excluding quarantined).
int getPendingCount(SyncContext ctx) {
  final quarantined = _quarantine(ctx.db);
  return _pendingRows(ctx.db, quarantined, countOnly: true).single['n'] as int;
}

List<Row> _pendingRows(
  LocalDb db,
  Set<Object?> quarantine, {
  required bool countOnly,
  bool newBookingsOnly=false,
}) {
  final args = <Object?>[];
  final parts = <String>[];
  for (final table in syncEntities) {
    if (newBookingsOnly && table!='appointments' && table!='queue_patients') continue;
    final owner = db.ownerClause();
    args.addAll(owner.params);
    var filter = '${pendingWhere(db, table)} ${owner.sql}';
    if(newBookingsOnly) filter += ' AND server_seq IS NULL AND _deleted=0';
    if (quarantine.isNotEmpty) {
      filter += " AND '$table:' || id NOT IN (SELECT value FROM json_each(?))";
      args.add(jsonEncode(quarantine.toList()));
    }
    final fields = countOnly ? 'count(*) n' : "'$table' entity,id,_mod";
    parts.add('SELECT $fields FROM $table WHERE $filter');
  }
  final union = parts.join(' UNION ALL ');
  return db.query(
    countOnly
        ? 'SELECT sum(n) n FROM ($union)'
        : 'SELECT entity,id FROM ($union) ORDER BY _mod, entity, id LIMIT ${batchLimit + 1}',
    args,
  );
}

/// Count of rows parked in quarantine (needs manual attention).
int getQuarantinedCount(SyncContext ctx) => _quarantine(ctx.db).length;

/// Clear quarantine so parked rows are retried on the next cycle.
void retryQuarantined(SyncContext ctx) {
  if (ctx.isStaleEpoch) return;
  ctx.db.transaction(() {
    writeMetaValue(ctx.db, quarantineKey, '[]');
    _saveAttempts(ctx.db, const {}, const {});
  });
}
