/// ============================================================================
///  م472/P2 → P7 — **النافذةُ المحلية الآمنة**: معاينةٌ · إخلاءٌ محكومٌ · استرجاع.
/// ============================================================================
///
/// ## ما تغيّر في P7 ولماذا (دروسُ الفرع غير المدموج + تدقيقُ main)
/// الإصدارُ السابق (`evictColdSafe`) كان يقرّر «البرودة» بـ`_mod` (وقتِ آخر لمسة)
/// لا بتاريخ العمل؛ ويمسّ الأشعةَ والمواعيدَ (موعدٌ قادمٌ أُنشئ قديماً يُحذف،
/// والأشعةُ لا تعود بالشهر لأن `fetch_entity_month` يطابق `payload->>'date'`
/// وحدَه)؛ ولا يحمي سجلاً مرتبطاً بدَين؛ ويكتب الفهرسَ **خارج** معاملة الحذف
/// (حذفٌ بلا سجلٍّ عند الفشل)؛ والاسترجاعُ يشطب شهراً مقطوعاً بالسقف؛ والمفتاحُ
/// `localEvict` **مفعّلٌ عند الغياب**. فاستُبدل بما يلي — **والمفتاحُ مطفأٌ افتراضياً**:
///
/// ## القواعد (كلُّها شروطٌ مجتمعةٌ — غيابُ أيٍّ منها = لا حذف)
///  ١) **الجدولُ الوحيد: `records`.** الديونُ والتركيباتُ والمرضى والإعداداتُ
///     والمصروفاتُ والمواعيدُ والأشعةُ **لا تُمسّ بنيوياً** (ليست في [kSpaceTables]).
///  ٢) **البرودةُ بتاريخ السجل** (`date` بصيغة `YYYY-MM-DD`) أقدمَ من أوّلِ شهرِ
///     النافذة (`localWindowMonths` — افتراضي 6، أدنى 3). **لا بـ`_mod`.**
///     تاريخٌ فارغٌ أو غيرُ صالح ⇒ **يبقى** (لا يُحذف ولا يُسجَّل).
///  ٣) **يبقى دائماً**: `_dirty=1` (عموداً أو داخلَ الكتلة) · المحجورُ
///     (`sync.quarantine`) · ما لا `server_seq` له (لا دليلَ أنّ الخادمَ يملكه) ·
///     أصلُ الدين ودفعاتُه (`isDebt` · `isDebtPayment` · `debtId` · `_debtId`) ·
///     كلُّ سجلٍّ يشير إليه **أيُّ دينٍ حيّ** (`recordId` أو قسطٌ) · ما `incomeDate`
///     له داخلَ النافذة · كتلةٌ فاسدة · شهرٌ محليٌّ يبلغ [kMaxEvictableMonthRows].
///  ٤) **حرسُ البقاء** (من م472): يبقى لكلِّ (اسم، عيادة، هاتف، معرّف) أحدثُ صفّ —
///     فلا يختفي مريضٌ من قائمة العيادة ولا تنقلب هوية.
///  ٥) **متى يجري**: مفتاحٌ صريحٌ `localEvict == true` يُقرأ من **مسار الإعدادات
///     الحقيقي** (`settings.assembledConfig()` — ما يقرؤه `appConfigProvider`) ·
///     بعد مزامنةٍ ناجحةٍ **مكتملةٍ** في هذه الجلسة (سحبٌ مستنزَف، لا معلّق،
///     مؤشّرٌ موجب) · متصلٌ · المحرّكُ خامل · أفقُ أرشيف الخادم صفر.
///     **ولا مستدعيَ له في الإقلاع/الفتح** — زرُّ بطاقة الصيانة وحدَه (ويحرسه
///     اختبارُ مسحِ المصدر).
///  ٦) **دفعاتٌ ذرّية**: كلُّ دفعةٍ معاملةٌ واحدة: إعادةُ فحصِ الأهلية ← تسجيلُ
///     (كيان، شهر) في **الفهرس نفسِه الذي يقرؤه الاسترجاعُ والتغطية**
///     (`sync_meta` · `clinical.evicted.v1`) ← الحذف ← تطابقُ العدد. أيُّ فشلٍ
///     يُرجع الدفعةَ كلَّها (فهرساً وحذفاً).
///  ٧) **الإرجاع** ([restoreAllEvicted]): لكلِّ (كيان، شهر) في الفهرس يُجلب الشهرُ
///     (`fetch_entity_month`) ويُدمج بالمسار نفسه، ويُشطب من الفهرس **فقط** إن
///     نجح الجلبُ والدمجُ ولم يبلغ السقف (بلوغُه = ربما مقطوع ⇒ يبقى).
///
/// ## التوافقُ مع تغطية المال (P5)
/// `money_coverage.dart` يعدّ كلَّ (كيان، شهر) في `clinical.evicted.v1`
/// **غيرَ مغطّى** ويشطبه بعد جلبٍ ناجح. فصيغةُ الفهرس (`entity|YYYY-MM` في قائمة
/// JSON) و[evictedIndex] و[evictedIndexKey] **بقيت كما هي حرفياً**.
library;

import 'dart:convert';

import '../db/local_db.dart';
import 'context.dart' show SyncContext;
import 'cold_history_cache.dart';
import 'db_sync.dart' show getMetaJson, getMetaValue;
import 'engine.dart' show SyncEngine;
import 'pull.dart' show archiveHorizonKey, mergePageInBatches;
import 'push.dart' show quarantineKey;
import 'review_note_protection.dart' show hasUnresolvedReviewNotes;
import 'tier_lifecycle.dart' show localEvictEnabled;
import 'transport.dart' show MonthFetchTransport, PullRow;

/// مفتاحُ فهرس الأشهر المُخلاة في `sync_meta` (محليٌّ للجهاز — لا يُزامَن).
/// يقرؤه الاسترجاعُ وتغطيةُ المال (P5). الصيغة: قائمةُ JSON بعناصر `entity|YYYY-MM`.
const String evictedIndexKey = 'clinical.evicted.v1';

/// الجداولُ التي **يُخلّيها** P7 — السجلاتُ وحدَها.
const List<String> kSpaceTables = ['records'];

/// مفتاحُ النافذة في `app.config` (بالأشهر) وحدودُه.
const String kLocalWindowMonthsKey = 'localWindowMonths';
const int kLocalWindowMonthsDefault = 6;
const int kLocalWindowMonthsMin = 3;
const int kLocalWindowMonthsMax = 60;

/// سقفُ جلبِ شهرٍ واحد (توأمُ `limit` الافتراضي لـ`fetch_entity_month`).
const int kRestoreMonthLimit = 5000;

/// شهرٌ محليٌّ يبلغ هذا العددَ من السجلات **لا يُخلى** (هامشٌ تحت سقف الجلب،
/// فيعود كاملاً بنداءٍ واحد).
const int kMaxEvictableMonthRows = 4000;

/// (كيان، شهر) مُخلى — للاسترجاع.
typedef EvictedMonth = ({String entity, String month});

/// نافذةُ الجهاز بالأشهر: افتراضي 6 · أدنى 3 · أعلى 60 · غيرُ الصالح ⇒ الافتراضي.
int localWindowMonths(Map<String, Object?>? config) {
  final v = config?[kLocalWindowMonthsKey];
  final n = v is num ? v.toInt() : int.tryParse('${v ?? ''}');
  if (n == null) return kLocalWindowMonthsDefault;
  if (n < kLocalWindowMonthsMin) return kLocalWindowMonthsMin;
  if (n > kLocalWindowMonthsMax) return kLocalWindowMonthsMax;
  return n;
}

/// أوّلُ يومٍ من شهرِ بدءِ النافذة (`YYYY-MM-01`) — ما قبله باردٌ.
/// أشهرٌ كاملةٌ فقط: لا يُخلى نصفُ شهر.
String localWindowCutoff(DateTime now, int months) {
  var y = now.year;
  var m = now.month - months;
  while (m < 1) {
    m += 12;
    y--;
  }
  return '${y.toString().padLeft(4, '0')}-${m.toString().padLeft(2, '0')}-01';
}

/// شرطُ الأهلية المشترك (المعاينةُ والاختيارُ وإعادةُ الفحص داخل الدفعة تقرأ
/// **الشرطَ نفسَه**). يُعيد CTE باسم `elig` (أعمدة: rid · id · date · m · nm ·
/// cl · ph · pid · act). [onlyIds] يقصره على معرّفاتٍ بعينها (إعادةُ الفحص).
({String sql, List<Object?> params}) _eligCte(
  LocalDb db, {
  required String cutoff,
  List<String>? onlyIds,
}) {
  final oc = db.ownerClause();
  final quarantine = jsonEncode([
    for (final k in getMetaJson<List>(db, quarantineKey, const [])) '$k',
  ]);
  const ok = 'CASE WHEN data IS NOT NULL AND json_valid(data)';
  const head = '''
WITH linked AS (
  SELECT rid FROM (
    SELECT CASE WHEN d.data IS NOT NULL AND json_valid(d.data)
                THEN json_extract(d.data, '\$.recordId') END AS rid
      FROM debts d
     WHERE d._deleted = 0
    UNION
    SELECT CASE WHEN j.type = 'object'
                THEN json_extract(j.value, '\$.recordId') END AS rid
      FROM debts d,
           json_each(CASE WHEN d.data IS NOT NULL AND json_valid(d.data)
                           AND json_type(d.data, '\$.installments') = 'array'
                          THEN d.data ELSE '{}' END, '\$.installments') j
     WHERE d._deleted = 0
  ) WHERE rid IS NOT NULL AND rid <> ''
),
big AS (
  SELECT substr(date, 1, 7) AS bm FROM records
   WHERE date IS NOT NULL
   GROUP BY substr(date, 1, 7)
  HAVING COUNT(*) >= ?
),
q AS (SELECT value AS k FROM json_each(?)),
elig AS (
  SELECT rowid AS rid, id, date, substr(date, 1, 7) AS m,
         IFNULL($ok THEN json_extract(data, '\$.name') END, '') AS nm,
         IFNULL(clinic, '') AS cl,
         IFNULL($ok THEN json_extract(data, '\$.phone') END, '') AS ph,
         IFNULL(patient_id, '') AS pid,
         COALESCE($ok THEN json_extract(data, '\$._activityAt') END, 0) AS act
    FROM records
   WHERE _deleted = 0
     AND IFNULL(_dirty, 0) = 0
     AND server_seq IS NOT NULL AND server_seq > 0
     AND date IS NOT NULL
     AND date GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]*'
     AND date < ?
     AND COALESCE(isDebt, 0) = 0
     AND COALESCE(isDebtPayment, 0) = 0
     AND IFNULL(debtId, '') = ''
     AND (CASE
            WHEN data IS NULL THEN 1
            WHEN json_valid(data) THEN (
                  COALESCE(json_extract(data, '\$._dirty'), 0) = 0
              AND COALESCE(json_extract(data, '\$.isDebt'), 0) = 0
              AND COALESCE(json_extract(data, '\$.isDebtPayment'), 0) = 0
              AND IFNULL(json_extract(data, '\$.debtId'), '') = ''
              AND IFNULL(json_extract(data, '\$._debtId'), '') = ''
              AND IFNULL(json_extract(data, '\$.incomeDate'), '') < ?)
            ELSE 0
          END) = 1
     AND id NOT IN (SELECT rid FROM linked)
     AND ('records:' || id) NOT IN (SELECT k FROM q)
     AND substr(date, 1, 7) NOT IN (SELECT bm FROM big)''';
  final ids = onlyIds ?? const <String>[];
  final idSql = onlyIds == null
      ? ''
      : '\n     AND id IN (${List.filled(ids.length, '?').join(', ')})';
  return (
    sql: '$head$idSql${oc.sql}\n)\n',
    params: [
      kMaxEvictableMonthRows,
      quarantine,
      cutoff,
      cutoff,
      ...ids,
      ...oc.params,
    ],
  );
}

/// المرشّحون بعد حرس البقاء (`rn > 1`) — أقدمُ أولاً.
const String _rankedTail = '''
, ranked AS (
  SELECT id, date, m, ROW_NUMBER() OVER (
           PARTITION BY nm, cl, ph, pid
           ORDER BY act DESC, date DESC, rid DESC) AS rn
    FROM elig
)
''';

/// معاينةُ الإخلاء: عددُ السجلات القابلة للنقل الآن لكلِّ جدول.
/// **غيرُ مُدمِّرة** (قراءةُ عدٍّ فقط) — تقرأ **الشرطَ نفسَه** الذي يحذف به الإخلاء.
Map<String, int> previewLocalWindow(LocalDb db, {int? months, DateTime? now}) {
  final cutoff = localWindowCutoff(
      now ?? DateTime.now(), months ?? kLocalWindowMonthsDefault);
  try {
    final q = _eligCte(db, cutoff: cutoff);
    final c = db.queryFirst(
        '${q.sql}${_rankedTail}SELECT COUNT(*) AS c FROM ranked WHERE rn > 1',
        q.params)?['c'];
    return {'records': (c as num?)?.toInt() ?? 0};
  } catch (_) {
    return const {'records': 0};
  }
}

/// نتيجةُ إخلاء.
typedef EvictReport = ({
  int freed,
  Map<String, int> perTable,
  List<EvictedMonth> months,
  /// '' نُفِّذ كاملاً · disabled · not_synced · offline · busy · horizon · error
  String stopped,
});

const EvictReport kEvictNone =
    (freed: 0, perTable: {}, months: [], stopped: 'disabled');

EvictReport _stop(String why) =>
    (freed: 0, perTable: const {}, months: const [], stopped: why);

/// المفتاحُ يُقرأ من **مسار الإعدادات الحقيقي** — ما يقرؤه `appConfigProvider`
/// (`settings.get('app.config')` ⇒ `assembledConfig()`). عطلٌ ⇒ `{}` ⇒ إطفاء.
Map<String, Object?> _config(SyncContext ctx) {
  try {
    return ctx.repos.settings.assembledConfig();
  } catch (_) {
    return const {};
  }
}

/// 🔴 **الإخلاءُ المحكوم** — لا يُنادى إلا من زرِّ بطاقة الصيانة
/// (عبر [syncThenEvictLocalWindow]).
///
/// [syncedThisSession]: هل اكتملت مزامنةٌ ناجحةٌ مستنزَفةٌ بلا معلّقٍ في هذه
/// الجلسة (يحسمها المستدعي من نتيجة المحرّك — لا من وسمٍ محفوظٍ في القاعدة).
/// [engineIdle]: يُسأل قبل كلِّ دفعة (افتراضياً: خامل).
Future<EvictReport> evictLocalWindow(
  SyncContext ctx, {
  required bool syncedThisSession,
  bool Function()? engineIdle,
  DateTime? now,
  int batchSize = 400,
}) async {
  final db = ctx.db;
  // ١) المفتاحُ من مسار الإعدادات الحقيقي (صفوفُ `settings` ⇒ `app.config`).
  final cfg = _config(ctx);
  if (!localEvictEnabled(cfg)) return kEvictNone;
  // ٢) مزامنةٌ مكتملةٌ في هذه الجلسة.
  if (!syncedThisSession) return _stop('not_synced');
  if (hasUnresolvedReviewNotes(db)) return _stop('pending');

  bool online() {
    try {
      return ctx.isOnline();
    } catch (_) {
      return false;
    }
  }

  bool idle() {
    try {
      return engineIdle == null || engineIdle();
    } catch (_) {
      return false;
    }
  }

  // ٣) متصل · ٤) المحرّكُ خامل.
  if (!online()) return _stop('offline');
  if (!idle()) return _stop('busy');
  // ٥) بوابةُ المتانة: الخادمُ لم يؤرشف شيئاً (وإلا فالمُزاحُ قد لا يعود).
  final horizon =
      int.tryParse('${getMetaValue(db, archiveHorizonKey) ?? ''}') ?? 0;
  if (horizon > 0) return _stop('horizon');

  final cutoff = localWindowCutoff(now ?? DateTime.now(), localWindowMonths(cfg));

  // ٦) المرشّحون مرّةً واحدة (بحرس البقاء) — ثم دفعاتٌ ذرّيةٌ تُعيد الفحص.
  List<String> candidates;
  try {
    final q = _eligCte(db, cutoff: cutoff);
    candidates = [
      for (final r in db.query(
          '${q.sql}${_rankedTail}SELECT id FROM ranked WHERE rn > 1 '
          'ORDER BY date ASC, id ASC',
          q.params))
        '${r['id']}',
    ];
  } catch (_) {
    return _stop('error');
  }

  final monthsSet = <String>{};
  var total = 0;
  var stopped = '';
  final size = batchSize < 1 ? 1 : batchSize;
  for (var i = 0; i < candidates.length; i += size) {
    if (i > 0) {
      // نُسلّم الخيطَ بين الدفعات (لا تجميدَ للواجهة) ونُعيد فحصَ البوابات.
      await Future<void>.delayed(Duration.zero);
      if (!online()) {
        stopped = 'offline';
        break;
      }
      if (!idle()) {
        stopped = 'busy';
        break;
      }
    }
    final end = i + size > candidates.length ? candidates.length : i + size;
    final part = candidates.sublist(i, end);
    try {
      total += db.transaction(() => _evictBatch(db,
          cutoff: cutoff, ids: part, monthsOut: monthsSet));
    } catch (_) {
      // الدفعةُ رُجعت كاملةً (فهرسٌ وحذفٌ معاً) — نتوقّف بلا ضرر.
      stopped = 'error';
      break;
    }
  }
  return (
    freed: total,
    perTable: {'records': total},
    months: [
      for (final m in monthsSet.toList()..sort())
        (entity: 'records', month: m),
    ],
    stopped: stopped,
  );
}

/// دفعةٌ واحدةٌ **داخلَ معاملة**: إعادةُ فحصٍ ← فهرسٌ ← حذفٌ ← تطابقُ العدد.
/// أيُّ رميٍ هنا يُرجع المعاملةَ كلَّها.
int _evictBatch(
  LocalDb db, {
  required String cutoff,
  required List<String> ids,
  required Set<String> monthsOut,
}) {
  if (hasUnresolvedReviewNotes(db)) throw StateError('Review note pending');
  // إعادةُ الفحص: صفٌّ تغيّر منذ الاختيار (عُدّل، رُبط بدين، حُجر…) يسقط هنا.
  final q = _eligCte(db, cutoff: cutoff, onlyIds: ids);
  final rows = db.query('${q.sql}SELECT id, m FROM elig', q.params);
  if (rows.isEmpty) return 0;
  final keep = <String>[];
  final months = <String>{};
  for (final r in rows) {
    final m = '${r['m'] ?? ''}';
    if (m.length != 7) continue; // دفاعٌ في العمق — لا حذفَ بلا شهرٍ صالح
    keep.add('${r['id']}');
    months.add(m);
  }
  if (keep.isEmpty) return 0;
  // الفهرسُ **قبل** الحذف وفي المعاملة نفسِها — كتابةٌ صارمةٌ ترمي عند الفشل.
  _addToIndexStrict(db, [for (final m in months) (entity: 'records', month: m)]);
  db.execute(
    'DELETE FROM records WHERE id IN (${List.filled(keep.length, '?').join(', ')}) '
    'AND _deleted = 0 AND IFNULL(_dirty, 0) = 0',
    keep,
  );
  final deleted =
      ((db.queryFirst('SELECT changes() AS n')?['n']) as num?)?.toInt() ?? -1;
  if (deleted != keep.length) {
    throw StateError('local-evict: expected ${keep.length} deleted $deleted');
  }
  invalidateColdHistoryAfterEvictionInTx(db);
  monthsOut.addAll(months);
  return deleted;
}

/// 🔴 **المدخلُ الوحيدُ من الواجهة**: مزامنةٌ حتى الاكتمال، ثم الإخلاءُ إن اكتملت.
///
/// المفتاحُ يُفحص **قبل** المزامنة (لا عملَ بلا داعٍ حين يكون مطفأً).
Future<EvictReport> syncThenEvictLocalWindow(
  SyncEngine engine, {
  DateTime? now,
  int maxCycles = 12,
}) async {
  final ctx = engine.ctx;
  if (!localEvictEnabled(_config(ctx))) return kEvictNone;
  try {
    if (!ctx.isOnline()) return _stop('offline');
  } catch (_) {
    return _stop('offline');
  }
  final synced = await syncedToCompletion(engine, maxCycles: maxCycles);
  return evictLocalWindow(
    ctx,
    syncedThisSession: synced,
    engineIdle: () => engine.getEngineStatus().phase != 'running',
    now: now,
  );
}

/// «مزامنةٌ مكتملة» = دوراتٌ يدويةٌ متتالية **كلُّها ناجحة** حتى دورةٍ لا تدمج
/// شيئاً (السحبُ مستنزَف) ولا يبقى بعدها معلّق، والمؤشّرُ موجبٌ (نافذةُ السحب
/// الأولى استُنزفت — م292/م301). أيُّ دورةٍ فاشلةٍ ⇒ `false` فوراً (لا إعادةَ
/// تُخفي الفشل). بلوغُ [maxCycles] بلا استقرار ⇒ `false`.
Future<bool> syncedToCompletion(SyncEngine engine, {int maxCycles = 12}) async {
  try {
    for (var i = 0; i < maxCycles; i++) {
      final r = await engine.syncNow();
      if (!r.ok) return false;
      final st = engine.getEngineStatus();
      if (r.merged == 0 && st.pending == 0 && (st.cursor ?? 0) > 0) {
        return true;
      }
    }
  } catch (_) {/* فشلٌ = غيرُ مكتملة */}
  return false;
}

// ── الفهرس (`clinical.evicted.v1`) ──────────────────────────────────────────

List<String> _parseIndex(Object? raw, {required bool strict}) {
  final s = '${raw ?? ''}';
  if (s.isEmpty || s == 'null') return <String>[];
  try {
    return [for (final e in (jsonDecode(s) as List)) '$e'];
  } catch (e) {
    if (strict) rethrow; // فهرسٌ فاسد ⇒ لا نكتب فوقه (لا نُضيّع ما فيه)
    return <String>[];
  }
}

/// يقرأ فهرس الأشهر المُخلاة (بلا تكرار). عطلٌ ⇒ فارغ.
List<EvictedMonth> evictedIndex(LocalDb db) {
  final out = <String, EvictedMonth>{};
  for (final s in _parseIndex(getMetaValue(db, evictedIndexKey), strict: false)) {
    final i = s.indexOf('|');
    if (i > 0 && i < s.length - 1) {
      out[s] = (entity: s.substring(0, i), month: s.substring(i + 1));
    }
  }
  return out.values.toList();
}

/// كتابةٌ **صارمة** (ترمي) — تُستعمل داخل معاملة الحذف حصراً.
void _writeIndexStrict(LocalDb db, List<String> items) {
  db.execute(
    'INSERT OR REPLACE INTO sync_meta(key, value, user_id, updated_at) '
    "VALUES (?, ?, '', datetime('now'))",
    [evictedIndexKey, jsonEncode(items)],
  );
}

void _addToIndexStrict(LocalDb db, Iterable<EvictedMonth> add) {
  final row =
      db.queryFirst('SELECT value FROM sync_meta WHERE key = ?', [evictedIndexKey]);
  final cur = _parseIndex(row?['value'], strict: true);
  var changed = false;
  for (final e in add) {
    final k = '${e.entity}|${e.month}';
    if (!cur.contains(k)) {
      cur.add(k);
      changed = true;
    }
  }
  if (changed) _writeIndexStrict(db, cur);
}

/// H5 — إضافةٌ صارمةٌ للفهرس **داخل معاملةٍ يملكها المنادي** (المُخلي التلقائي).
void addEvictedIndexInTx(LocalDb db, Iterable<EvictedMonth> add) =>
    _addToIndexStrict(db, add);

/// يشطب من الفهرس ما ثبت رجوعُه — بقراءةٍ **حديثة** (لا يكتب فوق شهرٍ أُضيف
/// أو شُطب أثناء الجلب).
void _removeFromIndex(LocalDb db, Set<String> drop) {
  if (drop.isEmpty) return;
  db.transaction(() {
    final row = db
        .queryFirst('SELECT value FROM sync_meta WHERE key = ?', [evictedIndexKey]);
    final cur = _parseIndex(row?['value'], strict: true);
    final kept = [for (final k in cur) if (!drop.contains(k)) k];
    if (kept.length != cur.length) _writeIndexStrict(db, kept);
  });
}

/// 🔴 **«استرجاع الكل»**: يجلب كلَّ (كيان، شهر) في الفهرس من الخادم ويُدمجه بالمسار
/// نفسِه (`mergePage`)، ثم يشطب من الفهرس **ما ثبت رجوعُه فقط**:
/// جلبٌ بلا رمي · صفوفٌ غيرُ فارغة · دمجٌ بلا رمي · **دون السقف** ([limit]).
/// **صفرُ ضياع**: ما لم يثبت (شبكة · شهرٌ فارغ · ربما مقطوع) يبقى ويُعاد لاحقاً.
/// يعيد عددَ الصفوف المدموجة.
Future<int> restoreAllEvicted({
  required SyncContext ctx,
  required MonthFetchTransport transport,
  int limit = kRestoreMonthLimit,
  void Function(int done, int total)? onProgress,
}) async {
  if (ctx.isStaleEpoch) return 0;
  final idx = evictedIndex(ctx.db);
  if (idx.isEmpty) return 0;
  final done = <String>{};
  var restored = 0;
  var n = 0;
  for (final e in idx) {
    n++;
    List<PullRow> rows;
    try {
      rows = await transport.fetchEntityMonth(e.entity, e.month, limit: limit);
    } catch (_) {
      if (ctx.isStaleEpoch) return restored;
      onProgress?.call(n, idx.length);
      continue; // تعذّر ⇒ يبقى
    }
    if (ctx.isStaleEpoch) return restored;
    // فارغٌ: لا إثباتَ للرجوع ⇒ يبقى (كما في م472). بلوغُ السقف ⇒ ربما مقطوع ⇒ يبقى.
    if (rows.isNotEmpty) {
      try {
        restored += await mergePageInBatches(ctx, rows);
        if (ctx.isStaleEpoch) return restored;
        if (rows.length < limit) done.add('${e.entity}|${e.month}');
      } catch (_) {/* دمجٌ فاشل ⇒ يبقى */}
    }
    onProgress?.call(n, idx.length);
  }
  if (ctx.isStaleEpoch) return restored;
  try {
    _removeFromIndex(ctx.db, done);
  } catch (_) {/* فهرسٌ لم يُحدَّث ⇒ يُعاد الجلبُ لاحقاً (آمن) */}
  return restored;
}
