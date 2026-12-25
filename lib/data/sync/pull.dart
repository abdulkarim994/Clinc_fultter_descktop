/// ============================================================================
///  PULL — literal port of sync/pull.js (pull_changes → local repositories)
/// ============================================================================
///
///  ONE global cursor: a COMMIT-safe txid watermark. Each drain pages rows with
///  txid in [cursor, safe) by the (txid, server_seq) keyset — `safe` PINNED
///  from the first page so the window can't shift — and advances the durable
///  cursor to `safe` ONLY after the window is fully drained. A crash mid-drain
///  just re-drains the same window (merge is idempotent via HLC).
library;

import '../../core/error_log.dart' show recordError;
import '../db/local_db.dart';
import 'conflict.dart';
import 'context.dart';
import 'db_sync.dart';
import 'merge/compaction.dart';
import 'merge/tombstones.dart' show compactionHorizonKey;
import 'recovery_reset.dart' show hotReplayKey;
import 'transport.dart';

const cursorKey = 'sync.cursor.txid';

/// ══ م301/ي-10 — 🔴 **علامةُ استئنافٍ داخلَ النافذة المثبَّتة** ══
///
/// ## العطلُ الذي تُصلحه — منحدرٌ بنيويٌّ لا بطءٌ
///
/// كشفه تدقيقُ م292 وأُكِّد بقراءةِ الكود: مؤشّرُ السحب ([cursorKey]) يُكتب في
/// **موضعٍ واحدٍ فقط** — داخلَ فرعِ «الصفحةُ قصيرةٌ ⇒ النافذةُ استُنزفت
/// كاملةً». وكلُّ `pullOnce` مسقوفٌ بـ`cycleTimeoutMs` (**20 ثانية** —
/// `engine.dart`).
///
/// ⇒ فحسابٌ لا يكتمل استنزافُه في عشرين ثانية **لا يتقدّم مؤشرُه أبداً**:
/// الصفوفُ تصل محلياً (الالتزامُ لكلِّ صفحة) لكنّ الدورةَ التالية — كلَّ 30
/// ثانية — **تعيد سحبَ كلِّ شيءٍ من حيث بدأ**. إلى الأبد، حتى يصادف اتصالٌ
/// سريعٌ ما يُنجز الاستنزافَ كلَّه تحت السقف.
///
/// وهذا **ليس فقدَ بيانات** بل **حرقُ نطاقٍ وبطاريةٍ بلا نهاية** + بقاءُ
/// بوابةِ الدخول في «يرجى الانتظار». وحسابُ م222 (41 صفحةً) واقعٌ على الحدّ.
///
/// ## ولماذا **علامةُ استئنافٍ** لا تقديمُ المؤشِّر
///
/// 🔴 دلالةُ [cursorKey] صريحةٌ: **«كلُّ ما دونَه مُطبَّقٌ»**. فكتابتُه بـ`upto`
/// قبل الاستنزاف **كذبٌ يفقد صفوفاً إلى الأبد** — الصفوفُ بين موضعِ التوقّف
/// و`upto` لن تُطلب مرّةً أخرى.
///
/// فالعلامةُ **منفصلةٌ تماماً**: تحفظ موضعَ المفتاح (`txid`/`seq`) داخلَ
/// النافذة المثبَّتة، ويبقى [cursorKey] لا يتقدّم إلا عند الاستنزاف الكامل.
/// أي: **صحّةُ المؤشِّر لا تُمَسّ، والمكرَّرُ وحدَه يُلغى**.
///
/// ⚠️ وتُلغى العلامةُ إن تغيّر أيُّ شرطٍ تعتمد عليه:
///
///   • تغيّر [cursorKey] (تقدّم من مسارٍ آخر) ⇒ النافذةُ ليست نافذتَها.
///   • أو اختلف `upto` المثبَّت ⇒ نافذةٌ أخرى، ولا يُستأنف في غيرِ نافذتِه.
///
/// وفي كلتا الحالتين يُبدأ من أوّل النافذة — ⇒ **أسوأُ أثرِ خطأٍ في العلامة
/// هو السلوكُ القديم**، لا نقصُ صفوف.
const pullResumeKey = 'sync.pull.resume';

/// م301 — موضعُ الاستئناف: النافذةُ (`lower`,`upto`) وموضعُ المفتاح فيها.
class PullResume {
  const PullResume({
    required this.lower,
    required this.upto,
    required this.pageTxid,
    required this.pageSeq,
  });

  final int lower;
  final int upto;
  final int pageTxid;
  final int pageSeq;

  String encode() => '$lower|$upto|$pageTxid|$pageSeq';

  /// يقرأ العلامةَ، و`null` عند أيِّ شكلٍ غيرِ متوقَّع — **فالفسادُ يُهمَل
  /// ولا يُفسَّر**: قيمةٌ نصفُ مقروءةٍ أخطرُ من غائبة.
  static PullResume? decode(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    final p = raw.split('|');
    if (p.length != 4) return null;
    final v = [for (final x in p) int.tryParse(x)];
    if (v.any((x) => x == null)) return null;
    if (v[1]! <= 0 || v[2]! < 0 || v[3]! < 0) return null;
    return PullResume(
        lower: v[0]!, upto: v[1]!, pageTxid: v[2]!, pageSeq: v[3]!);
  }
}

/// م73 — أعلى txid حُذف بالأرشفة الباردة على الخادم. يكتبه السحب ويقرؤه
/// مشغّل الأرشفة لكشف فجوة هذا الجهاز.
const archiveHorizonKey = 'sync.archive.horizon';
const pageSize = 500;

/// Rebuild a local-shaped row from a `sync_rows` record.
Row reconstruct(PullRow sr) {
  return {
    ...sr.payload,
    'id': sr.id,
    'clinic_id': sr.clinicId ?? sr.payload['clinic_id'],
    '_hlc': sr.hlc,
    '_deleted': sr.deleted ? 1 : 0,
    '_origin': sr.origin,
    'server_seq': sr.serverSeq,
    '_entity': sr.entity,
  };
}

/// Good rows have committed, but the page MUST be retried before any cursor or
/// coverage can advance. Keys are bounded server coordinates, never payloads or
/// patient identifiers; they are diagnostics, not a recovery queue.
class IncompleteMergePageException implements Exception {
  IncompleteMergePageException({
    required this.merged,
    required this.failedCount,
    required List<String> failedKeys,
  }) : failedKeys = List.unmodifiable(failedKeys.take(200));

  final int merged;
  final int failedCount;
  final List<String> failedKeys;

  @override
  String toString() => 'IncompleteMergePageException('
      'merged: $merged, failed: $failedCount, keys: $failedKeys)';
}

/// Merge a page atomically where possible, salvaging good rows on failure.
/// A partial salvage throws [IncompleteMergePageException]: later pages wait
/// for repair rather than certifying an incomplete replica.
int mergePage(SyncContext ctx, List<PullRow> rows) {
  // م-خروج آمن — 🔴 نقطةُ الدمج الوحيدة لكلّ صفٍّ واصل (السحب، التمهيدات،
  // البحث البارد، ملفّ المريض): ردٌّ وصل بعد انتهاء حقبة الحساب (خروج أو
  // تبديل) لا يُدمج — وإلا عادت صفوفُ حسابٍ سابق إلى قاعدةٍ مُسحت للتو.
  if (ctx.isStaleEpoch) return 0;
  try {
    ctx.db.execute('BEGIN');
    try {
      var merged = 0;
      for (final sr in rows) {
        if (sr.entity.trim().isEmpty || sr.id.trim().isEmpty) {
          throw const FormatException('Missing merge identifier');
        }
        mergeRemoteRow(ctx, sr.entity, reconstruct(sr));
        ctx.touchedEntities.add(sr.entity);
        merged++;
      }
      ctx.db.execute('COMMIT');
      return merged;
    } catch (_) {
      try {
        ctx.db.execute('ROLLBACK');
      } catch (_) {/* ignore */}
      // fall through to the row-by-row path
    }
  } catch (_) {/* transaction unsupported — row-by-row */}
  // Salvage the entire page, but never let a failed row certify completeness.
  final failed = <String>[];
  var failedCount = 0;
  var merged = 0;
  for (final sr in rows) {
    try {
      if (sr.entity.trim().isEmpty || sr.id.trim().isEmpty) {
        throw const FormatException('Missing merge identifier');
      }
      mergeRemoteRow(ctx, sr.entity, reconstruct(sr));
      ctx.touchedEntities.add(sr.entity);
      merged++;
    } catch (_) {
      failedCount++;
      if (failed.length < 200) {
        failed.add('txid=${sr.txid};seq=${sr.serverSeq}');
      }
    }
  }
  if (failedCount > 0) {
    _rememberUnmergeable(ctx, failed);
    final error = IncompleteMergePageException(
        merged: merged, failedCount: failedCount, failedKeys: failed);
    // SQL exceptions can include bound patient data; log only safe diagnostics.
    recordError(error, StackTrace.current, context: 'sync:merge-page');
    throw error;
  }
  return merged;
}

/// Keep SQLite transactions short enough for input and frames to run between
/// batches. A caller may certify a page only after this future completes.
const int kSyncMergeBatchSize = 25;

class StaleSyncMergeException implements Exception {
  const StaleSyncMergeException(this.merged);
  final int merged;
}

Future<int> mergePageInBatches(SyncContext ctx, List<PullRow> rows) async {
  var merged = 0;
  var failedCount = 0;
  final failedKeys = <String>[];
  for (var start = 0; start < rows.length; start += kSyncMergeBatchSize) {
    await Future<void>.delayed(Duration.zero);
    if (ctx.isStaleEpoch) throw StaleSyncMergeException(merged);
    final end = start + kSyncMergeBatchSize;
    try {
      merged += mergePage(ctx,
          rows.sublist(start, end > rows.length ? rows.length : end));
    } on IncompleteMergePageException catch (e) {
      // Preserve whole-page salvage: later good rows still merge, while no
      // cursor/coverage may advance over any rejected row in this page.
      merged += e.merged;
      failedCount += e.failedCount;
      failedKeys.addAll(e.failedKeys.take(200 - failedKeys.length));
    }
  }
  if (ctx.isStaleEpoch) throw StaleSyncMergeException(merged);
  if (failedCount > 0) {
    throw IncompleteMergePageException(
        merged: merged, failedCount: failedCount, failedKeys: failedKeys);
  }
  return merged;
}

/// Bounded local diagnosis only. Recovery replays the previous durable page,
/// independent of this list (including failures beyond its cap).
const unmergeableKey = 'sync.unmergeable';

void _rememberUnmergeable(SyncContext ctx, List<String> keys) {
  try {
    final cur = getMetaJson<List>(ctx.db, unmergeableKey, const [])
        .cast<Object?>()
        .toSet()
      ..addAll(keys);
    // سقفٌ يمنع نموّاً بلا حدٍّ داخل قيمةٍ واحدة.
    setMetaJson(ctx.db, unmergeableKey, cur.take(200).toList());
  } catch (_) {/* أفضل جهد — لا يُسقط السحب */}
}

class PullResult {
  const PullResult({
    required this.merged,
    required this.batches,
    required this.cursor,
    this.hasMore = false,
  });

  final int merged;
  final int batches;
  final int cursor;

  /// م472-بطء — هل بقي في النافذة صفوفٌ لم تُسحب (توقّفنا عند سقف الدورة)؟
  /// يُغذّي المحرّكَ ليُكمل بدورةٍ تالية بدل استنزافٍ متواصل.
  final bool hasMore;
}

/// Pull every change up to the server's commit-safe watermark and merge it.
///
/// م472-بطء — [budgetMs]/[maxPages] **سقفُ عمل الدورة الواحدة** (0 = بلا سقف):
/// عند بلوغه يُعاد الاستنزاف **جزئياً** (`hasMore=true`) والعلامة محفوظة،
/// فيُكمل النداءُ التالي من الموضع نفسه. هذا هو ما يمنع «إغراق الجهاز»:
/// استنزافٌ متواصل لـ115 ألف صفّ يمنع رسم الإطار؛ ومع السقف نُسلّم الخيط
/// كلَّ دورة فيبقى التطبيق حيّاً، والمزامنة تتقدّم بنفس المعدّل.
Future<PullResult> pullOnce(SyncContext ctx,
    {int budgetMs = 0, int maxPages = 0, Duration? requestTimeout}) async {
  final sw = Stopwatch()..start();
  final lower =
      (num.tryParse('${getMetaValue(ctx.db, cursorKey) ?? ''}') ?? 0).toInt();
  var merged = 0;
  var batches = 0;
  // م469 — معرّفاتُ ما وصل في هذا الاستنزاف لكلِّ كيان؛ مكنسةُ الشفاء
  // تُقصَر عليها بدل مسحِ كلِّ الجداول في كلِّ دورة.
  final touched = <String, Set<String>>{};
  int? pageTxid; // keyset position within the pinned window
  var pageSeq = 0;
  int? upto; // pinned safe watermark for this drain
  // م-خروج آمن — سياقٌ من حقبةٍ منتهية لا يبدأ استنزافاً ولا يكتب علامة.
  if (ctx.isStaleEpoch) {
    return PullResult(merged: 0, batches: 0, cursor: lower);
  }

  // ── م301 — استئنافٌ من موضعِ التوقّف بدل البدءِ من أوّل النافذة ────────
  //
  // بلا هذا: كلُّ انقطاعٍ بسقفِ العشرين ثانية يُعيد سحبَ ما وصل سلفاً —
  // **إلى الأبد** على حسابٍ كبير. ومع هذا: كلُّ دورةٍ تُقدّم العملَ.
  //
  // ⚠️ ولا تُصدَّق العلامةُ إلا إن كانت لـ**نفسِ النافذة**: نفسُ `lower`
  // بالضبط. وإلا أُهملت — فالسلوكُ يعود إلى القديم بلا نقصِ صفّ.
  final resumed = PullResume.decode('${getMetaValue(ctx.db, pullResumeKey) ?? ''}');
  if (resumed != null && resumed.lower == lower) {
    pageTxid = resumed.pageTxid;
    pageSeq = resumed.pageSeq;
    upto = resumed.upto;
  } else if (resumed != null) {
    // نافذةٌ قديمة ⇒ تُشطب فوراً فلا تُربك دورةً لاحقة.
    setMetaValue(ctx.db, pullResumeKey, '');
  }

  for (;;) {
    final request = ctx.transport.pullChanges(
      lower: lower,
      pageTxid: pageTxid,
      pageSeq: pageSeq,
      upto: upto,
      limit: pageSize,
    );
    final page = await (requestTimeout == null
        ? request : request.timeout(requestTimeout));
    // م-خروج آمن — 🔴 صفحةٌ وصلت بعد الخروج/التبديل: لا دمج ولا مؤشّر
    // ولا آفاق ولا علامة استئناف (كلّها تخصّ حساباً مُسح لتوّه). الصفوفُ
    // باقيةٌ على الخادم فتُسحب من جديد عند العودة للحساب.
    if (ctx.isStaleEpoch) {
      return PullResult(merged: merged, batches: batches, cursor: lower);
    }
    final rows = page.rows;
    if (pageTxid != null && rows.isNotEmpty &&
        (rows.last.txid < pageTxid ||
         (rows.last.txid == pageTxid && rows.last.serverSeq <= pageSeq))) {
      throw const FormatException('Non-advancing synchronization page');
    }
    upto ??= page.safe;

    // م65 — أفق الضغط من الخادم: أدنى مؤشر طبّقته **كل** أجهزة الحساب.
    // تخزينه هنا هو ما يُحيي `runCompaction` أدناه — كانت وحدة الضغط شيفرة
    // ميتة لأن هذا المفتاح لا يكتبه أي موضع في المشروع، فلا تُقلَّم شاهدة
    // أبداً وتتراكم داخل كتل الصفوف إلى الأبد.
    //
    // لا يُكتب إلا أفق موجب يتقدّم للأمام: تراجعه (خادم استُعيد من نسخة
    // احتياطية) لا يجوز أن يوسّع نطاق التقليم.
    final h = page.horizon;
    if (h != null && h > 0) {
      final prev = num.tryParse(
              '${getMetaValue(ctx.db, compactionHorizonKey) ?? ''}') ??
          0;
      if (h > prev) setMetaValue(ctx.db, compactionHorizonKey, '$h');
    }

    // PROV — أفق الضغط بوحدة server_seq المتطابقة مع _birthSeq.
    final sh = page.seqHorizon;
    if (sh != null && sh > 0) {
      final prevS = num.tryParse(
              '${getMetaValue(ctx.db, compactionSeqHorizonKey) ?? ''}') ??
          0;
      if (sh > prevS) setMetaValue(ctx.db, compactionSeqHorizonKey, '$sh');
    }

    // م73 — أفق الأرشيف (غير أفق الضغط أعلاه): أعلى txid حُذف بالأرشفة
    // الباردة. يُخزَّن هنا فقط؛ من يقرؤه هو مشغّل الأرشفة الذي يقارنه
    // بمؤشرنا فيكتشف الفجوة ويسترجع تلقائياً — لا نداء شبكة من داخل
    // حلقة السحب الساخنة.
    final ah = page.archiveHorizon;
    if (ah != null && ah > 0) {
      final prevA = num.tryParse(
              '${getMetaValue(ctx.db, archiveHorizonKey) ?? ''}') ??
          0;
      if (ah > prevA) setMetaValue(ctx.db, archiveHorizonKey, '$ah');
    }

    if (rows.isNotEmpty) {
      for (final sr in rows) {
        if (sr.entity.isEmpty || sr.id.isEmpty) continue;
        (touched[sr.entity] ??= <String>{}).add(sr.id);
      }
      try {
        merged += await mergePageInBatches(ctx, rows);
      } on StaleSyncMergeException catch (e) {
        return PullResult(
            merged: merged + e.merged, batches: batches, cursor: lower);
      }
      if (ctx.isStaleEpoch) {
        return PullResult(merged: merged, batches: batches, cursor: lower);
      }
      batches++;
      pageTxid = rows.last.txid;
      pageSeq = rows.last.serverSeq;
      // 🔴 م301 — يُحفظ الموضعُ **بعد** الدمج والالتزام، لا قبله: فلو
      // انقطعت الدورةُ هنا فالصفوفُ مطبَّقةٌ فعلاً والعلامةُ تصفها بصدق.
      // (وحفظُه قبل الدمج يُنتج تخطّياً لصفوفٍ لم تُطبَّق — فقدٌ صامت.)
      setMetaValue(
          ctx.db,
          pullResumeKey,
          PullResume(
            lower: lower,
            upto: upto,
            pageTxid: pageTxid,
            pageSeq: pageSeq,
          ).encode());
    }

    // Short page ⇒ the pinned [cursor, safe) window is fully drained.
    if (rows.length < pageSize) {
      // لا تنتهي نية الإعادة إلا مع تثبيت موضع اكتمال الاستنزاف ذرّياً.
      // SQL مباشر: الكتابة بأفضل جهد قد تُخفي فشلاً وتُسقط نية الإصلاح.
      ctx.db.transaction(() {
        if (upto! > lower) {
          ctx.db.execute(
              'INSERT OR REPLACE INTO sync_meta(key, value) VALUES (?, ?)',
              [cursorKey, '$upto']);
        }
        ctx.db.execute(
            'INSERT OR REPLACE INTO sync_meta(key, value) VALUES (?, ?)',
            [pullResumeKey, '']);
        ctx.db.execute('DELETE FROM sync_meta WHERE key = ?', [hotReplayKey]);
      });
      // م21 — مكنسة شفاء ما بعد السحب: صفوف وصلت قبل تطبيع الدمج (أو من
      // نسخ أقدم على هذا الجهاز) قد تحمل عمود ربط فارغاً؛ تحديثات
      // idempotent محروسة (لا تمس قيمة حاضرة) تشتق patient_name/patient_id
      // من كتلة الـ blob — توأم backfill الهجرات لكن بعد كل سحب لا عند
      // الفتح فقط.
      //
      // م469 — 🔴 كانت تُنادى **كاملةً بعد كلِّ استنزاف** — حتى بلا صفٍّ
      // واحدٍ واصل (فرعُ «الصفحةُ قصيرة» صادقٌ في كلِّ دورة): نحو 13 أمر
      // UPDATE بشروطٍ لا فهرسَ لها (`TRIM(patient_name) = ''`…) ⇒ مسحُ
      // السجلات سبعَ مرّاتٍ وبقيةِ الجداول مرّتين، على خيط الواجهة، كلَّ 30
      // ثانية أثناء العمل. الآن: مقصورةٌ على ما وصل فعلاً في هذا الاستنزاف،
      // ومكنسةٌ كاملةٌ واحدة كلَّ [backfillFullSweepEvery] كشبكة أمان للصفوف
      // القديمة (أو ما دُمج في استنزافٍ انقطع قبل نهايته).
      try {
        runPostPullBackfill(ctx.db, touched);
      } catch (_) {/* best-effort */}
      // Post-drain, best-effort tombstone compaction (self-guards on horizon).
      try {
        runCompaction(ctx);
      } catch (_) {/* best-effort */}
      return PullResult(merged: merged, batches: batches, cursor: upto);
    }

    // م472-بطء — سقفُ عمل الدورة: نُسلّم الخيطَ ليُرسَم الإطار (والمزامنةُ
    // تكمل بالدورة التالية من نفس العلامة). لولا هذا: استنزافٌ متواصل
    // يتجاوز مهلة الدورة (20ث) فتُعلَّق المهلةُ لكن الحلقةَ تُكمل ⇒ سحوبٌ
    // متداخلة تُشبع الجهاز وتُجمّد كل القوائم.
    if ((maxPages > 0 && batches >= maxPages) ||
        (budgetMs > 0 && sw.elapsedMilliseconds >= budgetMs)) {
      try {
        runPostPullBackfill(ctx.db, touched);
      } catch (_) {/* best-effort */}
      return PullResult(
          merged: merged, batches: batches, cursor: upto, hasMore: true);
    }
  }
}

bool _hasColumn(LocalDb db, String table, String column) {
  try {
    return db
        .query('PRAGMA table_info($table)')
        .any((r) => r['name'] == column);
  } catch (_) {
    return false;
  }
}

/// م469 — مفتاحُ آخرِ مكنسةِ شفاءٍ **كاملة** (ميلي ثانية).
const backfillFullSweepKey = 'sync.backfill.full_sweep_ms';

/// م469 — دوريةُ المكنسة الكاملة (شبكةُ أمانٍ لا مسارٌ يومي).
const backfillFullSweepEvery = Duration(days: 7);

/// م469 — ما يجري بعد كلِّ استنزاف: مكنسةٌ كاملةٌ إن حان موعدُها (أو لم
/// تجرِ قطّ على هذا الجهاز)، وإلا فمقصورةٌ على معرّفات [touched] — وإن
/// لم يصل شيءٌ فلا أمرَ واحداً. يعيد `'full'` أو `'scoped'` أو `'none'`.
String runPostPullBackfill(LocalDb db, Map<String, Set<String>> touched,
    {DateTime? now}) {
  final nowMs = (now ?? DateTime.now()).millisecondsSinceEpoch;
  final last =
      int.tryParse('${getMetaValue(db, backfillFullSweepKey) ?? ''}') ?? 0;
  // ساعةٌ رجعت للخلف (last في المستقبل) ⇒ تُعامل كمستحقّة فلا تُحبس للأبد.
  if (last <= 0 ||
      last > nowMs ||
      nowMs - last >= backfillFullSweepEvery.inMilliseconds) {
    backfillPulledRows(db);
    setMetaValue(db, backfillFullSweepKey, '$nowMs');
    return 'full';
  }
  if (touched.values.every((ids) => ids.isEmpty)) return 'none';
  backfillPulledRows(db, onlyIds: touched);
  return 'scoped';
}

/// م21 — تحديثات الشفاء المحروسة (رخيصة؛ آمنة التكرار). تعالج الجداول
/// الستة ذات ربط المريض + مفتاح المرضى + الأعمدة المالية الساخنة للسجلات
/// (احتياطاً لصفوف بالغة القدم كانت حقولها داخل data وقت الدفع).
///
/// م469 — [onlyIds] (كيان ← معرّفات) يقصر كلَّ UPDATE على تلك الصفوف عبر
/// المفتاح الأوّلي (`AND id IN (…)` على دفعات)، فكلفتُه بعدد الواصل لا
/// بحجم التاريخ. غيابُه = السلوكُ الكامل القديم حرفياً.
void backfillPulledRows(LocalDb db, {Map<String, Set<String>>? onlyIds}) {
  void run(String table, String sql) {
    if (onlyIds == null) {
      db.execute(sql);
      return;
    }
    final ids = onlyIds[table];
    if (ids == null || ids.isEmpty) return;
    final list = ids.toList();
    const chunk = 400;
    for (var i = 0; i < list.length; i += chunk) {
      final part = list.sublist(
          i, i + chunk > list.length ? list.length : i + chunk);
      final marks = List.filled(part.length, '?').join(',');
      db.execute('$sql AND id IN ($marks)', part);
    }
  }

  const linked = [
    'records', 'prosthetics', 'debts', 'appointments', 'xrays',
    'queue_patients',
  ];
  for (final t in linked) {
    run(
        t,
        "UPDATE $t SET patient_name = TRIM(json_extract(data,'\$.name')) "
        "WHERE (patient_name IS NULL OR TRIM(patient_name) = '') "
        'AND data IS NOT NULL '
        "AND TRIM(COALESCE(json_extract(data,'\$.name'),'')) <> ''");
    // م469 — 🔴 `queue_patients` **بلا عمود `patient_id`** (ليس في
    // `pidTables`). كان هذا الأمرُ يرمي عليه في كلِّ نداء، والنداءُ محاطٌ
    // بـ`catch` صامت ⇒ كلُّ ما بعده **لم يُنفَّذ قطّ**: `patient_id` للمرضى
    // وأعمدةُ السجلات المالية الساخنة. أمرٌ لا يصحّ على جدولٍ لا يُرسل.
    if (!_hasColumn(db, t, 'patient_id')) continue;
    run(
        t,
        'UPDATE $t SET patient_id = TRIM(patient_name) '
        "WHERE (patient_id IS NULL OR TRIM(patient_id) = '') "
        "AND TRIM(COALESCE(patient_name,'')) <> ''");
  }
  run(
      'patients',
      'UPDATE patients SET patient_id = TRIM(name) '
      "WHERE (patient_id IS NULL OR TRIM(patient_id) = '') "
      "AND TRIM(COALESCE(name,'')) <> ''");
  run(
      'records',
      "UPDATE records SET payment = json_extract(data,'\$.payment') "
      'WHERE payment IS NULL AND data IS NOT NULL '
      "AND json_extract(data,'\$.payment') IS NOT NULL");
  run(
      'records',
      "UPDATE records SET debtId = json_extract(data,'\$.debtId') "
      'WHERE debtId IS NULL AND data IS NOT NULL '
      "AND json_extract(data,'\$.debtId') IS NOT NULL");
  for (final c in ['isDebt', 'isPros', 'isDebtPayment']) {
    run(
        'records',
        "UPDATE records SET $c = COALESCE(json_extract(data,'\$.$c'), 0) "
        'WHERE $c IS NULL');
  }
}

/// Current pull cursor (commit-safe txid watermark applied locally).
int getCursor(SyncContext ctx) =>
    (num.tryParse('${getMetaValue(ctx.db, cursorKey) ?? ''}') ?? 0).toInt();
