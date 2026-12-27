/// ============================================================================
///  PUSH — literal port of sync/push.js (dirty rows → apply_changes)
/// ============================================================================
///
///  Contract preserved verbatim:
///   - dirty rows (tombstones included), oldest `_mod` first (causal order)
///   - idempotent ops: op_id = `<entity>:<id>:<hlc>` (server dedupe ledger)
///   - on ack, clear `_dirty` ONLY if the local `_hlc` still matches
///   - failed rows stay dirty; attempts tracked; quarantine after MAX_ATTEMPTS
///     (never auto-deleted; surfaced as "needs attention")
library;

import 'dart:async';
import 'dart:convert';

import '../../core/utils/js_compat.dart';
import '../db/local_db.dart';
import '../cloud/membership_transport.dart' show MembershipRevokedException;
import 'context.dart';
import 'db_sync.dart';
import 'entities.dart';
import 'merge/descriptors.dart' show splitSyncColumns;
import 'merge/shadow_store.dart' show setShadow;
import 'transport.dart';
import '../db/local_tiers.dart';

const batchLimit = 200;

/// م215 — سقفُ حجمٍ للدفعة (بايت). الحدُّ العدديُّ وحده كان يسمح بدفعةٍ
/// تُقاس بالميغابايتات فتتجاوز مهلةَ الدورة ⇒ رميٌ ⇒ عقوبةٌ جماعية.
const batchBytesLimit = 512 * 1024;

const maxAttempts = 8;
const attemptsKey = 'sync.attempts';
const quarantineKey = 'sync.quarantine';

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

/// Ensure a dirty row carries an HLC; stamp + persist one if missing so the
/// pushed op_id is stable and the clocks agree.
String ensureHlc(SyncContext ctx, String entity, Row row) {
  final existing = row['_hlc'];
  if (existing != null && existing != '') return '$existing';
  final hlc = ctx.tick();
  row['_hlc'] = hlc;
  final repo = repoFor(ctx, entity);
  if (repo != null) {
    try {
      repo.upsert({...row, '_hlc': hlc});
    } catch (_) {/* best-effort */}
  }
  return hlc;
}

/// Clear `_dirty` (conditionally) and store `server_seq` after an ack.
void markRowSynced(SyncContext ctx, String entity, String id, int? serverSeq,
    String pushedHlc) {
  if (entity == 'settings') {
    final local = getRowRaw(ctx.db, 'settings', id);
    if (local == null) return;
    if ('${local['_hlc']}' != pushedHlc) return; // re-edited; keep dirty
    ctx.db.execute('UPDATE settings SET _dirty = 0 WHERE id = ?', [id]);
    return;
  }
  final repo = repoFor(ctx, entity);
  if (repo == null) return;
  final local = getRowRaw(ctx.db, entity, id);
  if (local == null) return;
  final stillSame = '${local['_hlc']}' == pushedHlc;
  final updated = <String, Object?>{...local, '_dirty': stillSame ? 0 : 1};
  if (serverSeq != null) updated['server_seq'] = serverSeq;
  try {
    repo.upsert(updated);
    // م84 — تثبيت لقطة الأساس عند تأكيد الدفع: هذا هو **المكان الصحيح** له.
    //
    //  القيمة التي دفعناها وأقرّها الخادم صارت الآن الأساس المشترك الحقيقي
    //  للدمج الثلاثي — الخادم يحملها، وكل جهاز سيراها. وبلا تثبيتها هنا
    //  تبقى اللقطة عالقةً عند ما قبل تعديلنا (v27 يتخطّى تقدّمها على صدى
    //  الدفع عمداً، خوفاً من عطلٍ آخر)، فيُقرأ **تراجعُ جهازٍ آخر** إلى تلك
    //  القيمة القديمة «تغييراً محلياً فقط ⇒ يفوز المحلي»، فيُهمَل التراجع
    //  ويُعاد دفع قيمتنا فوقه: تباعدٌ دائم على حقلٍ ماليّ. (رُصد بالتشغيل:
    //  A=100 ثم B=250 ثم A→100 ⇒ يبقى الخادم 250.)
    //
    //  ولا يُعيد هذا عطل v27 (لقطةٌ تحمل مفتاحاً لا يملكه البعيد فيُقرأ
    //  حذفاً): هناك كانت القيمة **غير مدفوعة**، وهنا مدفوعةٌ ومُقرّة —
    //  فالخادم يحملها فعلاً، وغيابها لاحقاً من دفع جهازٍ آخر حذفٌ حقيقي لا
    //  زائف. والشرط `stillSame` يمنع تثبيت قيمةٍ عُدّل الصف بعدها.
    if (stillSame) {
      setShadow(ctx.db, entity, id, splitSyncColumns(local).domain);
    }
  } catch (_) {/* best-effort */}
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
class IncompleteAcknowledgement implements Exception {
  const IncompleteAcknowledgement();
}

Future<PushResult> pushOnce(SyncContext ctx, {Duration? requestTimeout}) async {
  // م-خروج آمن — سياقٌ من حقبةِ حسابٍ انتهت (خروج/تبديل) لا يدفع ولا يختم
  // ساعاتٍ على صفوف القاعدة الحاضرة.
  if (ctx.isStaleEpoch) {
    return const PushResult(pushed: 0, failed: 0, attempted: 0, hasMore: false);
  }
  final quarantined =
      getMetaJson<List>(ctx.db, quarantineKey, const []).toSet();

  // Rank narrow keys across entities, with one lookahead for the next
  // batch. Only selected IDs are expanded, in one query per entity.
  final keys = _pendingRows(ctx.db, quarantined, countOnly:false);
  if (keys.isEmpty) {
    return const PushResult(pushed: 0, failed: 0, attempted: 0, hasMore: false);
  }
  final totalCandidates = keys.length;
  final ids = <String,List<String>>{};
  for (final key in keys.take(batchLimit)) {
    (ids[key['entity'] as String] ??= []).add(key['id'] as String);
  }
  final selected = <(String,String),Row>{};
  for (final e in ids.entries) {
    final placeholders = List.filled(e.value.length,'?').join(',');
    for (final row in ctx.db.query(
        'SELECT * FROM ${e.key} WHERE id IN ($placeholders)',e.value)) {
      selected[(e.key,row['id'] as String)] = mergeRow(row)!;
    }
  }
  var candidates = [
    for (final key in keys.take(batchLimit))
      (entity:key['entity'] as String,
       row:selected[(key['entity'] as String,key['id'] as String)]!),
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
  for (final c in candidates) {
    ensureHlc(ctx, c.entity, c.row);
    ops.add(buildOp(ctx, c.entity, c.row));
  }

  final attempts = Map<String, Object?>.from(
      getMetaJson<Map>(ctx.db, attemptsKey, const {}));

  var pushed = 0;
  var rejectedRo = 0;
  // م215 — عدّادُ ما لم يطبّقه الخادم (صفُّه أحدث): يبقى قذراً للدورة
  // التالية بلا حجرٍ ولا رفعِ عدّاد.
  var notApplied = 0;
  try {
    final request = ctx.transport.applyChanges(ops);
    final results = await (requestTimeout == null
        ? request : request.timeout(requestTimeout));
    // م-خروج آمن — 🔴 **إقرارٌ متأخر بعد الخروج/التبديل يُسقَط كاملاً.**
    // بين إرسال الدفعة ووصول الإقرار قد تُمسح بياناتُ الحساب ويدخل غيرُه؛
    // فكتابةُ `_dirty=0` أو الظلال أو عدّادِ المحاولات هنا تمسّ قاعدةً لم تعد له.
    // لا فقد: الخادم طبّق العمليات (أو لا)، وما بقي محلياً يبقى متسخاً كما هو.
    if (ctx.isStaleEpoch) {
      return PushResult(
          pushed: 0, failed: 0, attempted: ops.length, hasMore: false);
    }
    final byOp = {for (final o in ops) o.opId: o};
    final seen = <String>{};
    // Validate the whole response before clearing any local changes.
    if (results.length != ops.length || results.any((ack) =>
        !seen.add(ack.opId) || byOp[ack.opId]?.row['id'] != ack.id)) {
      throw const IncompleteAcknowledgement();
    }
    final qSet = getMetaJson<List>(ctx.db, quarantineKey, const [])
        .cast<Object?>()
        .toSet();
    for (final res in results) {
      final op = byOp[res.opId];
      if (op == null) continue;
      // م193 — رفضٌ لكل عملية (عيادة قراءة-فقط): الصف يُحجر فوراً —
      // يبقى محلياً كاملاً (لا حذف)، يخرج من عدّاد «بانتظار» فلا يسدّ
      // المزامنة ولا الخروج، ويُعاد من «حالة المزامنة» بعد ترقية الخطة
      // أو تغيير العيادات النشطة.
      if (res.rejected != null) {
        qSet.add(_keyOf(op.entity, res.id));
        attempts.remove(_keyOf(op.entity, res.id));
        rejectedRo++;
        continue;
      }
      // م215 — **لا يُمسح `_dirty` على كتابةٍ لم تحدث.** كان المسحُ غيرَ
      // مشروط: يقرأ `serverSeq` ويتجاهل `applied`/`skipped` إطلاقاً. فإن
      // غلبت ساعةُ الخادم دفعتَنا (`applied:false`) تبخّر تعديلُ المستخدم
      // بلا أثرٍ ولا إعادةِ إرسالٍ أبداً — أوسعُ بابِ فقدٍ صامتٍ في
      // المحرك (تدقيقُ م214). الآن الصفُّ يبقى قذراً فتحسمه دورةُ السحب
      // التالية **دمجاً حقيقياً** (والدمجُ الحقلي يحفظ حقولَنا التي لم
      // يلمسها الطرفُ الآخر بدل خسارة الصفِّ كلِّه).
      //
      // واستثناءٌ ضروري: `false` يأتي أيضاً من التخطي المتكرر (نفسُ
      // العملية وصلت مرتين — `skipped`)، وهناك قيمتُنا هي القائمةُ فعلاً
      // ودليلُه أن الساعةَ العائدة تطابق ساعتَنا. فذاك نجاحٌ لا فقد.
      final serverHasOurs =
          res.appliedHlc != null && res.appliedHlc == op.pushedHlc;
      if (res.applied == false && !serverHasOurs) {
        // الخادمُ يحمل أحدثَ منا: اتركه قذراً للدورة القادمة، ولا تثبّت
        // الظلَّ (فيبقى أساسُ الدمج الثلاثي صادقاً)، ولا ترفع عدّادَ
        // المحاولات — لا عطلَ هنا بل حسمُ ساعةٍ مشروع، فلا حجرَ عبثياً.
        notApplied++;
        continue;
      }
      markRowSynced(ctx, op.entity, res.id, res.serverSeq, op.pushedHlc);
      attempts.remove(_keyOf(op.entity, res.id));
      pushed++;
    }
    setMetaJson(ctx.db, attemptsKey, attempts);
    if (rejectedRo > 0) {
      setMetaJson(ctx.db, quarantineKey, qSet.toList());
    }
    return PushResult(
      pushed: pushed,
      failed: 0,
      attempted: ops.length,
      hasMore: totalCandidates > candidates.length ||
          // م215 — صفوفٌ لم تُطبَّق تبقى قذرةً: أعلِن أن ثمّة مزيداً كي
          // يركل المحركُ دورةً (سحبٌ يحسمها) بدل انتظار المؤقّت.
          notApplied > 0,
      rejectedReadonly: rejectedRo,
      notApplied: notApplied,
    );
  } on TimeoutException {
    rethrow;
  } on IncompleteAcknowledgement {
    rethrow;
  } on MembershipRevokedException {
    // م-عزل — الخادم أعلن إيقاف العضوية (خطأٌ مطبوع من `_rpc`): لا عدّاد
    // محاولات ولا حجر — الصفوف تبقى قذرةً كما هي، والمحرّك يلتقط الاستثناء
    // بنوعه فيوقف نفسه (بدل لفّه بـ`Exception` نصّي يضيع نوعُه).
    rethrow;
  } catch (e) {
    // م215 — **العطلُ العابر لا يُعاقِب الصفوف.** كان أيُّ استثناءٍ يرفع
    // عدّادَ كلِّ عمليةٍ في الدفعة: انقطاعُ شبكةٍ أو مهلةٌ أو عطلُ خادمٍ
    // مؤقت ⇒ ثمانِ دوراتٍ ⇒ حجرُ مئتَي صفٍّ سليم يتوقف إرسالُها كلياً
    // (وهو ما أصاب المالكَ فعلاً في م211). الحجرُ عقوبةُ **رفضٍ دلالي**
    // متكرر لا عقوبةُ سوءِ اتصال، والصفوفُ تبقى `_dirty=1` أبداً بلا حذف.
    final transient = _isTransient(e);
    final qSet = getMetaJson<List>(ctx.db, quarantineKey, const [])
        .cast<Object?>()
        .toSet();
    // م-خروج آمن — فشلٌ متأخر لحقبةٍ انتهت لا يكتب عدّاداً ولا حجراً.
    if (!transient && !ctx.isStaleEpoch) {
      for (final op in ops) {
        final k = _keyOf(op.entity, op.row['id']);
        final n = (jsNumOr0(attempts[k])).toInt() + 1;
        attempts[k] = n;
        if (n >= maxAttempts) qSet.add(k);
      }
      setMetaJson(ctx.db, attemptsKey, attempts);
      setMetaJson(ctx.db, quarantineKey, qSet.toList());
    }
    throw Exception('push failed: $e');
  }
}

/// م215 — حجمٌ تقريبي لصفٍّ بالبايتات (UTF-8 لتمثيل الحجم الحقيقي على السلك).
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
  final quarantined =
      getMetaJson<List>(ctx.db, quarantineKey, const []).toSet();
  return _pendingRows(ctx.db, quarantined, countOnly: false)
      .take(batchLimit)
      .any((key) => changed.contains((key['entity'], key['id'])));
}

/// Count of rows waiting to sync (dirty, excluding quarantined).
int getPendingCount(SyncContext ctx) {
  final quarantined =
      getMetaJson<List>(ctx.db, quarantineKey, const []).toSet();
  return _pendingRows(ctx.db, quarantined, countOnly:true).single['n'] as int;
}

List<Row> _pendingRows(LocalDb db, Set<Object?> quarantine, {required bool countOnly}) {
  final args = <Object?>[];
  final parts = <String>[];
  for (final table in syncEntities) {
    final owner = db.ownerClause();
    args.addAll(owner.params);
    var filter = '${pendingWhere(db, table)} ${owner.sql}';
    if (quarantine.isNotEmpty) {
      filter += " AND '$table:' || id NOT IN (SELECT value FROM json_each(?))";
      args.add(jsonEncode(quarantine.toList()));
    }
    final fields = countOnly ? 'count(*) n' : "'$table' entity,id,_mod";
    parts.add('SELECT $fields FROM $table WHERE $filter');
  }
  final union=parts.join(' UNION ALL ');
  return db.query(countOnly ? 'SELECT sum(n) n FROM ($union)' :
      'SELECT entity,id FROM ($union) ORDER BY _mod, entity, id LIMIT ${batchLimit+1}',args);
}

/// Count of rows parked in quarantine (needs manual attention).
int getQuarantinedCount(SyncContext ctx) =>
    getMetaJson<List>(ctx.db, quarantineKey, const []).length;

/// Clear quarantine so parked rows are retried on the next cycle.
void retryQuarantined(SyncContext ctx) {
  setMetaJson(ctx.db, quarantineKey, const []);
  setMetaJson(ctx.db, attemptsKey, const {});
}
