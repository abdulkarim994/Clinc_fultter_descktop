/// ============================================================================
///  Tombstone compaction runner — literal port of sync/merge/compaction.js
/// ============================================================================
///
///  Thin, defensive I/O wrapper around the PURE `compactRowDomain`:
///   - horizon comes from the server as `sync.compaction.horizon` meta
///   - default horizon 0 ⇒ NO-OP (a missing/older server can never trigger an
///     unsafe prune)
///   - only field-merge-enabled entities with id-array strategies are touched
///   - only rows that actually changed are rewritten.
library;

import '../../db/local_db.dart' show Row, parseRowData;
import '../context.dart';
import '../db_sync.dart';
import '../entities.dart';
import '../feature_flags.dart';
import 'descriptors.dart';
import 'merge_engine.dart' show deepEqual;
import 'tombstones.dart';

/// Server_seq compaction horizon metadata key (same sequence space as
/// per-item tombstone `_birthSeq`, distinct from `sync.compaction.horizon`
/// which historically carried `cursor_txid`).
const String compactionSeqHorizonKey = 'sync.compaction.seq_horizon';

/// Read the all-devices-safe compaction horizon (0 ⇒ never prune).
///
/// Only reads [compactionSeqHorizonKey] (backed by `server_seq`, the same unit
/// as `_birthSeq`). Does not compare `server_seq` tombstones against
/// `cursor_txid` stored in [compactionHorizonKey].
int getCompactionHorizon(SyncContext ctx) {
  final v =
      num.tryParse('${getMetaValue(ctx.db, compactionSeqHorizonKey) ?? ''}');
  return (v != null && v.isFinite && v > 0) ? v.toInt() : 0;
}

/// Only entities whose strategy contains id-arrays can hold item tombstones.
Iterable<String> _entitiesWithArrays() =>
    syncEntities.where(entityStrategies.containsKey);

/// م218 — سقفُ الصفوف النظيفة المفحوصة لكل كيانٍ في الدورة الواحدة.
/// التقليمُ صيانةٌ لا عملٌ حرج: صفحةٌ في كل دورةٍ تُنجز التنظيفَ تدريجياً
/// بلا أن تُثقل دورةَ المزامنة على جهازٍ بعشرات الآلاف من الصفوف.
const compactionCleanScanCap = 200;

/// م218 — الصفوفُ المرشَّحة للتقليم: القذرةُ **كلُّها** (كما كان) ثم صفحةٌ
/// من الصفوف الحيّة الأخرى. والشواهدُ الواصلةُ بالسحب تسكن هذه الثانية —
/// وهي التي لم تكن تُقلَّم أبداً.
List<Row> _rowsToScan(SyncContext ctx, String entity) {
  final dirty = getDirtyRows(ctx.db, entity);
  final seen = {for (final r in dirty) '${r['id']}'};
  final out = <Row>[...dirty];
  try {
    final oc = ctx.db.ownerClause();
    final clean = ctx.db.query(
      'SELECT * FROM $entity WHERE _deleted = 0 '
      'AND IFNULL(_dirty, 0) = 0${oc.sql} '
      // الأقدمُ تعديلاً أولاً: أطولُ عمراً ⇒ أكثرُ شواهدَ متراكمة.
      'ORDER BY IFNULL(_mod, 0) ASC LIMIT ?',
      [...oc.params, compactionCleanScanCap],
    );
    for (final raw in clean) {
      final row = parseRowData(raw) ?? raw;
      if (seen.add('${row['id']}')) out.add(row);
    }
  } catch (_) {/* أفضل جهد — التقليمُ لا يُسقط دورةَ مزامنةٍ أبداً */}
  return out;
}

class CompactionReport {
  const CompactionReport(
      {required this.horizon, required this.scanned, required this.compacted});

  final int horizon;
  final int scanned;
  final int compacted;
}

/// Compact all eligible rows. Safe to call after every pull.
CompactionReport runCompaction(SyncContext ctx, {int? horizon}) {
  final h = horizon ?? getCompactionHorizon(ctx);
  if (h <= 0) {
    return const CompactionReport(horizon: 0, scanned: 0, compacted: 0);
  }

  var scanned = 0;
  var compacted = 0;
  for (final entity in _entitiesWithArrays()) {
    if (!isFieldMergeEnabled(entity)) continue; // engine off ⇒ no tombstones
    final repo = repoFor(ctx, entity);
    if (repo == null) continue;
    // م218 — **الصفوفُ القذرةُ لا تكفي.** كان الماسحُ يقرأ `getDirtyRows`
    // وحدَها بحجّة أن «الشاهدةَ المدموجةَ حديثاً تُكتب في المسار المتسخ»
    // — وهذا غيرُ صحيح: الصفوفُ التي تحمل شواهدَ عناصرَ تصل من **السحب**
    // بحالة `inserted/updated` أي `_dirty = 0`، فلا يراها الماسحُ أبداً
    // (تدقيقُ م214: 28% من أقساط الديون شواهدُ بلا سقف، ونموٌّ رتيبٌ
    // داخل كل صف). الآن: القذرةُ أولاً ثم صفحةٌ من الحيّة بسقفٍ لكل دورة
    // كي لا تتضخم كلفةُ الدورة على جهازٍ بعشرات الآلاف.
    final rows = _rowsToScan(ctx, entity);
    for (final row in rows) {
      scanned++;
      final next = compactRowDomain(entity, row, h);
      // compactRowDomain returns the SAME reference when nothing pruned.
      if (!identical(next, row) && !deepEqual(next, row)) {
        try {
          repo.upsert(Map<String, Object?>.from(next as Map));
          compacted++;
        } catch (_) {/* best-effort */}
      }
    }
  }
  return CompactionReport(horizon: h, scanned: scanned, compacted: compacted);
}
