/// ============================================================================
///  م-مرحلة5 — **تغطيةُ بيانات المال محلياً + جلبُ الناقص من السحابة**
/// ============================================================================
///
/// ## المشكلة
/// كلُّ أرقام المال (الأرباح الشهرية/السنوية · الخزينة · كشف الحساب ·
/// الأرشيف) تُحسب في دارت من SQLite **المحلية وحدَها**. ولا شيءَ كان يكشف أنّ
/// على السحابة صفوفاً ليست هنا. فجهازٌ جديدٌ لم يُكمل سحبَ التاريخ (السحبُ
/// الأوّل أقدمُ-أولاً على دورات — م472/م473)، أو جهازٌ أُخليت منه أشهرٌ قديمة
/// (`evictColdSafe` — م472/P2 يُخلي **السجلات**)، يعرض رقماً **أصغرَ صحيحَ
/// الشكل**. وأسوأُ منه: دَينٌ غائبٌ محلياً يجعل `isProsDebtPay` تُرجع false،
/// فتُصنَّف دفعةُ دينِ تركيبةٍ دفعةً عادية ويتحرّك مالٌ بين حصّة الطبيب
/// والعيادة **صامتاً**. وحارسُ م297 (`rangeCoversYear`) يفحص مدى القراءة
/// لا وجودَ الصفوف، فلا يسقط أبداً.
///
/// ## متى يكون المدى «مغطّى» — لكلِّ (كيان، شهر)
/// الكياناتُ: السجلات · التركيبات · الديون · المصروفات ([kMoneyEntities]).
///   ١) **لا قناةَ جلب** (الوضع المحلي) ⇒ المحليُّ هو الحقيقةُ كلُّها ⇒ مغطّى.
///   ٢) **التاريخُ كاملٌ محلياً** ([hasFullHistory]): مؤشّرُ السحب
///      (`sync.cursor.txid`) موجبٌ ⇒ استُنزفت نافذةُ السحب الأولى `[0, safe)`
///      كاملةً — والمؤشرُ لا يُكتب إلا بعد الاستنزاف التامّ (م292/م301) — أي
///      كلُّ صفٍّ كان على الخادم حينها مطبَّقٌ هنا، وما بعده يصل بالسحب العادي.
///      (على main السحبُ العاديُّ يسحب **كلَّ شيء**؛ فهذا هو «اكتمال البداية».)
///   ٣) أو **جُلب الشهرُ سابقاً** بهذه القناة ([kFetchedMoneyMonthsKey] في
///      `sync_meta` — محليٌّ للجهاز، لا يُزامَن) — والسحبُ العاديُّ يبقيه
///      محدَّثاً بعدها.
///   ✗ وفي كلِّ الأحوال: شهرٌ مسجَّلٌ في فهرس الإخلاء (`clinical.evicted.v1`)
///     لكيانه ⇒ **غيرُ مغطّى** مهما كان المؤشر (الإخلاءُ يحذف بعد السحب).
///
/// ## Linked debt references
/// A payment in the displayed month can link to an older debt and a prosthetic
/// can link to a debt dated in another month. Fetch just those exact missing
/// IDs/links using the member-scoped RPC. Never download an unbounded debt
/// history. A successful exhaustive query can remember an absent reference in
/// this account context; errors must never certify completeness.
///
/// ## العقدُ مع الخادم
/// `fetch_entity_range` (هجرة 0113) عبر [EntityRangeFetchTransport] و
/// [loadEntityRange] من مرحلة المواعيد (`range_fetch.dart`) — **بلا تكرار**؛
/// والشواهدُ مشمولة (حذفٌ على جهازٍ آخر يُطبَّق هنا). وقناةُ النطاق **ترمي
/// عند التعذّر** فيُفرَّق «فارغ» عن «تعذّر» — ولا يُسجَّل شهرٌ لم يُجلب فعلاً.
library;

import 'dart:convert';

import '../../core/utils/js_compat.dart' show jsTruthy;
import 'context.dart' show SyncContext;
import 'db_sync.dart' show getMetaValue, setMetaValue;
import 'pull.dart' show cursorKey, mergePageInBatches;
import 'range_fetch.dart'
    show
        DebtReferenceFetchTransport,
        AnalysisIncomeFetchTransport,
        EntityRangeFetchTransport,
        RangeLoadResult,
        loadEntityRange;
import 'local_window.dart'
    show pinMonthsFromEviction, markWindowMonthsFetched, windowFetchedKeys;
import 'space_maintenance.dart' show evictedIndex, evictedIndexKey;

/// كياناتُ المال التي تُبنى منها الأرقام (والمصروفات للصافي).
const List<String> kMoneyEntities = [
  'records',
  'prosthetics',
  'debts',
  'expenses',
];

/// مفتاح `sync_meta`: قائمةُ JSON بعناصر `entity|YYYY-MM` جُلبت بقناة النطاق.
const String kFetchedMoneyMonthsKey = 'range.fetchedMoneyMonths.v1';

/// مفتاح `sync_meta`: آخرُ شهرٍ (`YYYY-MM`) جُلبت الديونُ **حتى نهايته** بلا
/// حدٍّ أدنى (انظر رأس الملف).
const String kDebtsHistoryUpToKey = 'range.debtsHistoryUpTo.v1';

/// سقفُ سجلِّ الأشهر المجلوبة (الأحدثُ يبقى) — لا ينمو بلا حد.
const int kFetchedMoneyMonthsCap = 2000;

/// صفحةُ الجلب وسقفُ صفحاته لكلِّ كيان. بلوغُ السقف = «ربما مقطوع» ⇒ لا
/// يُسجَّل مغطّى (لا نعلن اكتمالاً لم نتحقّق منه).
const int kMoneyFetchPage = 1000;
const int kMoneyFetchMaxPages = 200;

/// مدى أشهرٍ مغلق `[first..last]` بصيغة `YYYY-MM` — سجلٌّ بنيويُّ المساواة.
typedef MoneyMonths = ({String first, String last});

final _ymRe = RegExp(r'^\d{4}-\d{2}$');

bool _isYm(String s) {
  if (!_ymRe.hasMatch(s)) return false;
  final m = int.parse(s.substring(5, 7));
  return m >= 1 && m <= 12;
}

String _prevMonth(String ym) {
  var y = int.parse(ym.substring(0, 4));
  var m = int.parse(ym.substring(5, 7)) - 1;
  if (m < 1) {
    m = 12;
    y--;
  }
  return '${y.toString().padLeft(4, '0')}-${m.toString().padLeft(2, '0')}';
}

String _nextMonth(String ym) {
  var y = int.parse(ym.substring(0, 4));
  var m = int.parse(ym.substring(5, 7)) + 1;
  if (m > 12) {
    m = 1;
    y++;
  }
  return '${y.toString().padLeft(4, '0')}-${m.toString().padLeft(2, '0')}';
}

/// آخرُ يومٍ في الشهر `YYYY-MM-DD` (لحدِّ `p_to` الشامل).
String monthEndYmd(String ym) {
  final y = int.parse(ym.substring(0, 4));
  final m = int.parse(ym.substring(5, 7));
  final last = DateTime.utc(y, m + 1, 0).day; // اليوم 0 من التالي = آخرُ هذا
  return '$ym-${last.toString().padLeft(2, '0')}';
}

/// أشهرُ مدىً نصفِ مفتوح `[from, toExcl)` (`YYYY-MM` أو `YYYY-MM-DD`)، أو
/// `null` لمدىً فارغٍ/فاسد (مسارٌ قديمٌ لا يمرّر مدىً — لا حكمَ عليه).
MoneyMonths? moneyMonthsOfHalfOpen(String from, String toExcl) {
  if (from.length < 7 || toExcl.length < 7) return null;
  final first = from.substring(0, 7);
  final endM = toExcl.substring(0, 7);
  if (!_isYm(first) || !_isYm(endM)) return null;
  // `toExcl` شهرٌ ⇒ آخرُ شهرٍ داخلَ المدى هو السابق له؛ ويومٌ أوّلُ شهرٍ كذلك.
  final day = toExcl.length >= 10 ? toExcl.substring(8, 10) : '01';
  final last = day == '01' ? _prevMonth(endM) : endM;
  if (last.compareTo(first) < 0) return null;
  return (first: first, last: last);
}

/// أشهرُ مدىً مغلق `[from..to]` (تواريخ `YYYY-MM-DD`)، أو `null`.
/// ⚠️ `from` فارغ («كلُّ ما قبل») لا يُعدَّد بأشهر ⇒ `null` (انظر CHANGES).
MoneyMonths? moneyMonthsOfClosed(String from, String to) {
  if (from.length < 7 || to.length < 7) return null;
  final first = from.substring(0, 7);
  final last = to.substring(0, 7);
  if (!_isYm(first) || !_isYm(last) || last.compareTo(first) < 0) return null;
  return (first: first, last: last);
}

/// كلُّ أشهر [m] بالترتيب.
List<String> monthsIn(MoneyMonths m) {
  final out = <String>[];
  var cur = m.first;
  // سقفٌ دفاعيٌّ (قرنٌ) — لا حلقةَ بلا نهاية على مدخلٍ غريب.
  for (var i = 0; i < 1200 && cur.compareTo(m.last) <= 0; i++) {
    out.add(cur);
    cur = _nextMonth(cur);
  }
  return out;
}

// ── حالةُ الجهاز ─────────────────────────────────────────────────────────

/// هل استُنزفت نافذةُ السحب الأولى كاملةً؟ (انظر رأس الملف، البند ٢).
bool hasFullHistory(SyncContext ctx) {
  if (ctx.sparseReplication) return false;
  try {
    final v = num.tryParse('${getMetaValue(ctx.db, cursorKey) ?? ''}') ?? 0;
    return v > 0;
  } catch (_) {
    return false;
  }
}

List<String> _readList(SyncContext ctx, String key) {
  final raw = '${getMetaValue(ctx.db, key) ?? ''}';
  if (raw.isEmpty || raw == 'null') return <String>[];
  try {
    return [for (final e in (jsonDecode(raw) as List)) '$e'];
  } catch (_) {
    return <String>[];
  }
}

Set<String> _fetchedSet(SyncContext ctx) =>
    _readList(ctx, kFetchedMoneyMonthsKey).toSet();

Set<String> _evictedSet(SyncContext ctx) {
  try {
    return {for (final e in evictedIndex(ctx.db)) '${e.entity}|${e.month}'};
  } catch (_) {
    return const <String>{};
  }
}

/// يسجّل أشهراً مجلوبةً لكيان (بلا تكرار، بسقف — الأحدثُ يبقى).
void markMoneyMonthsFetched(
  SyncContext ctx,
  String entity,
  Iterable<String> months,
) {
  final cur = _readList(ctx, kFetchedMoneyMonthsKey);
  for (final m in months) {
    final k = '$entity|$m';
    cur
      ..remove(k)
      ..add(k);
  }
  final trimmed = cur.length > kFetchedMoneyMonthsCap
      ? cur.sublist(cur.length - kFetchedMoneyMonthsCap)
      : cur;
  setMetaValue(ctx.db, kFetchedMoneyMonthsKey, jsonEncode(trimmed));
}

/// T1 — يُنادى بعد جلبٍ ناجحٍ لأشهرٍ كانت ناقصة (يرفع لقطاتها قريباً).
void Function(List<String> months)? moneyMonthsFetchedHook;

/// أشهرُ الكيان المُخلاة التي استُرجعت الآن تُشطب من فهرس الإخلاء — فلا
/// يُعاد جلبُها في «استرجاع الكل» ولا تبقى «غير مغطّاة» بعد الاسترجاع.
void _clearEvicted(SyncContext ctx, String entity, Iterable<String> months) {
  try {
    final drop = {for (final m in months) '$entity|$m'};
    final cur = [
      for (final e in evictedIndex(ctx.db)) '${e.entity}|${e.month}',
    ];
    final kept = [
      for (final k in cur)
        if (!drop.contains(k)) k,
    ];
    if (kept.length != cur.length) {
      setMetaValue(ctx.db, evictedIndexKey, jsonEncode(kept));
    }
  } catch (_) {
    /* أفضلُ جهد — الفهرسُ يبقى كما هو فيُعاد جلبُه لاحقاً */
  }
}

// ── التغطية ──────────────────────────────────────────────────────────────

/// نتيجةُ فحص التغطية: [missing] عناصرُ `entity|YYYY-MM` الناقصة، و
/// [debtRefsMissing] = إشاراتُ ديونٍ لا تُوجد محلياً (بلا تاريخٍ كامل).
typedef MoneyCoverage = ({
  bool covered,
  List<String> missing,
  bool debtRefsMissing,
});

/// Scope negative lookup proofs to this exact SyncContext, not to a date
/// watermark or another user/permission context. Only absent references are
/// remembered, and the cache is bounded. Normal incremental sync can still
/// supply a formerly absent debt; it is then resolved from local rows.
final _checkedAbsentDebtRefs = Expando<Set<String>>();
const int _debtRefBatch = 100;
const int _debtRefPage = 200;
const int _debtRefMaxPages = 50;
const int _debtRefCacheCap = 2000;

typedef _DebtReferences = ({Set<String> debts, Set<String> prosthetics});

_DebtReferences _missingDebtRefs(
  SyncContext ctx,
  MoneyMonths m, {
  bool ignoreChecked = false,
}) {
  final repos = ctx.repos;
  final from = m.first;
  final toExcl = _nextMonth(m.last);
  final wantIds = <String>{
    for (final r in repos.records.getForRange(from, toExcl))
      if (jsTruthy(r['debtId']) && '${r['debtId']}' != 'null') '${r['debtId']}',
  };
  final haveIds = {
    for (final d in repos.debts.getByIds(wantIds.toList())) '${d['id']}',
  };
  final prosIds = <String>{
    for (final p in repos.prosthetics.getForRange(from, toExcl))
      if (jsTruthy(p['isDebt']) && p['id'] != null) '${p['id']}',
  };
  final linked = {
    for (final d in repos.debts.getByJsonFieldIn(
      'prostheticId',
      prosIds.toList(),
    ))
      '${d['prostheticId']}',
  };
  final checked = ignoreChecked
      ? const <String>{}
      : (_checkedAbsentDebtRefs[ctx] ?? const <String>{});
  return (
    debts: wantIds
        .difference(haveIds)
        .where((id) => !checked.contains('d:$id'))
        .toSet(),
    prosthetics: prosIds
        .difference(linked)
        .where((id) => !checked.contains('p:$id'))
        .toSet(),
  );
}

bool _hasMissingDebtRefs(_DebtReferences refs) =>
    refs.debts.isNotEmpty || refs.prosthetics.isNotEmpty;

Future<RangeLoadResult> _loadDebtReferences(
  SyncContext ctx,
  EntityRangeFetchTransport fetcher,
  MoneyMonths m,
) async {
  final missing = _missingDebtRefs(ctx, m);
  if (!_hasMissingDebtRefs(missing)) return RangeLoadResult.loaded;
  // A deployment missing the exact RPC is incomplete, not an excuse to load
  // every debt from the beginning of the clinic's history.
  if (fetcher is! DebtReferenceFetchTransport) return RangeLoadResult.failed;
  final exact = fetcher as DebtReferenceFetchTransport;
  final tagged = [
    for (final id in missing.debts) (debt: true, id: id),
    for (final id in missing.prosthetics) (debt: false, id: id),
  ];
  final seenLiveDebtIds = <String>{};
  final seenLiveProstheticIds = <String>{};
  for (var i = 0; i < tagged.length; i += _debtRefBatch) {
    if (ctx.isStaleEpoch) return RangeLoadResult.failed;
    if (!ctx.isOnline()) return RangeLoadResult.offline;
    final batch = tagged.skip(i).take(_debtRefBatch);
    final debts = [
      for (final r in batch)
        if (r.debt) r.id,
    ];
    final pros = [
      for (final r in batch)
        if (!r.debt) r.id,
    ];
    String? afterId;
    var exhausted = false;
    final seenIds = <String>{};
    for (var j = 0; j < _debtRefMaxPages; j++) {
      final rows = await exact.fetchDebtReferences(
        debtIds: debts,
        prostheticIds: pros,
        afterId: afterId,
        limit: _debtRefPage,
      );
      if (ctx.isStaleEpoch) return RangeLoadResult.failed;
      if (rows.length > _debtRefPage ||
          rows.any(
            (r) =>
                r.entity != 'debts' ||
                r.id.isEmpty ||
                !seenIds.add(r.id) ||
                (!debts.contains(r.id) &&
                    !pros.contains(r.payload['prostheticId'])),
          )) {
        return RangeLoadResult.failed;
      }
      for (final row in rows) {
        if (row.deleted) continue;
        seenLiveDebtIds.add(row.id);
        final linked = row.payload['prostheticId'];
        if (linked is String && linked.isNotEmpty) {
          seenLiveProstheticIds.add(linked);
        }
      }
      if (rows.isNotEmpty) await mergePageInBatches(ctx, rows);
      if (ctx.isStaleEpoch) return RangeLoadResult.failed;
      if (rows.length < _debtRefPage) {
        exhausted = true;
        break;
      }
      afterId = rows.last.id;
    }
    if (!exhausted) return RangeLoadResult.failed;
  }
  // Certify only absent refs actually requested after exhaustive responses.
  // A returned live row that failed to merge is not an absence certificate.
  final remaining = _missingDebtRefs(ctx, m, ignoreChecked: true);
  if (remaining.debts.intersection(seenLiveDebtIds).isNotEmpty ||
      remaining.prosthetics.intersection(seenLiveProstheticIds).isNotEmpty) {
    return RangeLoadResult.failed;
  }
  final checked = _checkedAbsentDebtRefs[ctx] ??= <String>{};
  for (final id in missing.debts.intersection(remaining.debts)) {
    checked.add('d:$id');
  }
  for (final id in missing.prosthetics.intersection(remaining.prosthetics)) {
    checked.add('p:$id');
  }
  while (checked.length > _debtRefCacheCap) {
    checked.remove(checked.first);
  }
  return _hasMissingDebtRefs(_missingDebtRefs(ctx, m))
      ? RangeLoadResult.failed
      : RangeLoadResult.loaded;
}

// Cross-month analyses may be missing even when their income month is within
// the hot window. Eviction of any clinical-date month invalidates prior proof.
// Keep a bounded proof cache per context (owner/scope), not across sign-ins.
final _incomeCoverage = Expando<({Set<String> evictions, Set<String> months})>();

Set<String> _incomeMonthProofs(SyncContext ctx) {
  final evictions = _evictedSet(ctx).where((k)=>k.startsWith('records|')).toSet();
  final state = _incomeCoverage[ctx];
  // Restoring a clinical-date month removes an eviction marker; it does not
  // invalidate an already-proven effective-income month. Only NEW evictions
  // could have removed a row included in that proof.
  if (state != null && state.evictions.containsAll(evictions)) {
    _incomeCoverage[ctx] = (evictions:evictions,months:state.months);
    return state.months;
  }
  final months = <String>{};
  _incomeCoverage[ctx] = (evictions: evictions, months: months);
  return months;
}

bool _needsIncomeMonth(SyncContext ctx, String month) {
  final floor = '${getMetaValue(ctx.db, 'sync.window.floor.v1') ?? ''}';
  final hasEvictions = _evictedSet(ctx).any((k) => k.startsWith('records|'));
  if (hasFullHistory(ctx) && floor.isEmpty && !hasEvictions) return false;
  return !_incomeMonthProofs(ctx).contains(month);
}

/// Also used after fast bootstrap has committed its eviction watermark:
/// exact effective-income proof of one hot month without loading old visits.
Future<RangeLoadResult> loadMoneyIncomeMonths(
  SyncContext ctx,
  AnalysisIncomeFetchTransport fetcher,
  MoneyMonths m, {
  void Function(int)? onMerged,
}) async {
  const pageSize = 200;
  for (final month in monthsIn(m)) {
    if (!_needsIncomeMonth(ctx, month)) continue;
    final proof = _incomeMonthProofs(ctx);
    String? afterId;
    final seen = <String>{};
    var exhausted = false;
    for (var page = 0; page < kMoneyFetchMaxPages; page++) {
      if (ctx.isStaleEpoch) return RangeLoadResult.failed;
      if (!ctx.isOnline()) return RangeLoadResult.offline;
      final rows = await fetcher.fetchAnalysisIncomeMonth(
        month,
        afterId: afterId,
        limit: pageSize,
      );
      if (ctx.isStaleEpoch) return RangeLoadResult.failed;
      if (rows.length > pageSize ||
          rows.any(
            (r) =>
                r.entity != 'records' ||
                r.id.isEmpty ||
                !seen.add(r.id) ||
                !'${r.payload['incomeDate'] ?? ''}'.startsWith(month),
          )) {
        return RangeLoadResult.failed;
      }
      if (rows.isNotEmpty) {
        final merged=await mergePageInBatches(ctx, rows);
        onMerged?.call(merged);
      }
      if (ctx.isStaleEpoch) return RangeLoadResult.failed;
      if (rows.length < pageSize) {
        exhausted = true;
        break;
      }
      afterId = rows.last.id;
    }
    // A concurrent eviction invalidates this round; don't promise completeness.
    if (!exhausted || !identical(proof, _incomeMonthProofs(ctx))) {
      return RangeLoadResult.failed;
    }
    proof.add(month);
    while (proof.length > kFetchedMoneyMonthsCap) {
      proof.remove(proof.first);
    }
  }
  return RangeLoadResult.loaded;
}

/// 🔴 **هل يغطّي المحليُّ المدى [m] كلَّه؟** (نقيٌّ — قراءاتُ `sync_meta` وقراءةٌ
/// مقصورةٌ واحدة عند غياب التاريخ الكامل). لا يرمي: أيُّ عطلٍ ⇒ «غير مغطّى»
/// (الأمانُ أن نُنبّه لا أن نعلن اكتمالاً).
MoneyCoverage moneyCoverage(
  SyncContext ctx,
  EntityRangeFetchTransport? fetcher,
  MoneyMonths m,
) {
  // A sparse pull cannot keep local month ranges globally fresh, including
  // previously fetched months from a legacy replica. Until month-specific
  // invalidation/reconciliation is wired, use only authoritative server
  // aggregates; report local coverage as unavailable, not zero.
  if (ctx.sparseReplication) {
    return (
      covered: false,
      missing: const <String>['sparse-local-coverage-unavailable'],
      debtRefsMissing: false,
    );
  }
  if (fetcher == null) {
    return (covered: true, missing: const <String>[], debtRefsMissing: false);
  }
  try {
    final full = hasFullHistory(ctx);
    // Read/parse each metadata list once, rather than once per entity/month.
    final fetched = _fetchedSet(ctx);
    final evicted = _evictedSet(ctx);
    // S6 — عتبةُ نافذة المزامنة السريعة: ما قبلها ليس «تاريخاً كاملاً» حتى
    // لو المؤشّرُ موجب (لم يُسحب أصلاً) — يحتاج جلباً ما لم يُجلب.
    final floor = '${getMetaValue(ctx.db, 'sync.window.floor.v1') ?? ''}';
    final wf = windowFetchedKeys(ctx.db).toSet();
    final missing = <String>[];
    for (final e in kMoneyEntities) {
      for (final mm in monthsIn(m)) {
        final k = '$e|$mm';
        final belowFloor = floor.isNotEmpty && mm.compareTo(floor) < 0;
        if (evicted.contains(k) ||
            (!full && !fetched.contains(k)) ||
            (belowFloor && full && !fetched.contains(k) && !wf.contains(k))) {
          missing.add(k);
        }
      }
    }
    var refs = false;
    // A fast bootstrap can advance the cursor without fetching older debts.
    // The cursor certifies the hot window, not every debt it references.
    if (!full || floor.isNotEmpty) {
      refs = _hasMissingDebtRefs(_missingDebtRefs(ctx, m));
    }
    return (
      covered:
          missing.isEmpty &&
          !refs &&
          !(fetcher is AnalysisIncomeFetchTransport &&
              monthsIn(m).any((month) => _needsIncomeMonth(ctx, month))),
      missing: missing,
      debtRefsMissing: refs,
    );
  } catch (_) {
    return (
      covered: false,
      missing: const <String>['?'],
      debtRefsMissing: false,
    );
  }
}

// ── الجلب ────────────────────────────────────────────────────────────────

/// جلبُ كيانٍ لمدى `[fromYmd..toYmd]` شاملاً، بسقف صفحاتٍ يُعامَل بلوغُه
/// «ربما مقطوعاً» ⇒ `failed` (لا تسجيلَ لما لم يُتحقَّق منه).
Future<RangeLoadResult> _fetch(
  SyncContext ctx,
  EntityRangeFetchTransport fetcher,
  String entity,
  String fromYmd,
  String toYmd,
) async {
  final r = await loadEntityRange(
    ctx,
    fetcher,
    entity: entity,
    from: fromYmd,
    to: toYmd,
    pageLimit: kMoneyFetchPage,
    maxPages: kMoneyFetchMaxPages,
  );
  if (r.result == RangeLoadResult.loaded &&
      r.fetched >= kMoneyFetchPage * kMoneyFetchMaxPages) {
    return RangeLoadResult.failed;
  }
  return r.result;
}

/// 🔴 **يضمن تغطيةَ [m]**: مغطّى ⇒ لا نداءَ ويُعيد `loaded`. وإلا — متصلاً —
/// يجلب لكلِّ كيانٍ **الأشهرَ الناقصةَ وحدَها** (مدى لكل امتدادٍ متصلٍ من
/// الأشهر الناقصة)، ويدمج بـ`mergePage` (لا تكرار: المعرّفُ مفتاحٌ ودمجُ
/// HLC محايدُ التكرار)، ويسجّل ما جُلب. ثم الديونُ المُشار إليها إن لزم.
///
/// النتيجة: `loaded` · `offline` (لم يُسأل الخادم) · `failed` · `unsupported`
/// (لا قناة — المحليُّ هو الحقيقة). **لا يرمي.** وأيُّ فشلٍ يوقف بلا تسجيل.
final _inflightMoneyCoverage =
    Expando<Map<MoneyMonths, Future<RangeLoadResult>>>();

/// Two visible banners (e.g. mobile master + detail) can request the same
/// period. Share a single in-flight read for the account context.
Future<RangeLoadResult> ensureMoneyMonthsLoaded(
  SyncContext ctx,
  EntityRangeFetchTransport? fetcher,
  MoneyMonths m,
) {
  final flights = _inflightMoneyCoverage[ctx] ??= {};
  final existing = flights[m];
  if (existing != null) return existing;
  final pending = _ensureMoneyMonthsLoaded(ctx, fetcher, m);
  flights[m] = pending;
  return pending.whenComplete(() {
    if (identical(flights[m], pending)) flights.remove(m);
  });
}

Future<RangeLoadResult> _ensureMoneyMonthsLoaded(
  SyncContext ctx,
  EntityRangeFetchTransport? fetcher,
  MoneyMonths m,
) async {
  if (ctx.isStaleEpoch) return RangeLoadResult.failed;
  if (ctx.sparseReplication || fetcher == null) return RangeLoadResult.unsupported;
  final cov = moneyCoverage(ctx, fetcher, m);
  if (cov.covered) return RangeLoadResult.loaded;
  try {
    if (!ctx.isOnline()) return RangeLoadResult.offline;
  } catch (_) {
    return RangeLoadResult.offline;
  }
  try {
    final byEntity = <String, List<String>>{};
    for (final k in cov.missing) {
      final i = k.indexOf('|');
      if (i <= 0) continue;
      (byEntity[k.substring(0, i)] ??= <String>[]).add(k.substring(i + 1));
    }
    for (final e in kMoneyEntities) {
      final months = byEntity[e];
      if (months == null || months.isEmpty) continue;
      months.sort();
      var start = 0;
      while (start < months.length) {
        var end = start + 1;
        while (end < months.length &&
            months[end] == _nextMonth(months[end - 1])) {
          end++;
        }
        final span = months.sublist(start, end);
        final res = await _fetch(
          ctx,
          fetcher,
          e,
          '${span.first}-01',
          monthEndYmd(span.last),
        );
        if (ctx.isStaleEpoch) return RangeLoadResult.failed;
        if (res != RangeLoadResult.loaded) return res;
        markMoneyMonthsFetched(ctx, e, span);
        // H5 — ما جُلب لا يُعاد إخلاؤه 24 ساعة.
        try {
          pinMonthsFromEviction(ctx.db, e, span);
        } catch (_) {
          /* أفضلُ جهد */
        }
        _clearEvicted(ctx, e, span);
        markWindowMonthsFetched(ctx.db, e, span);
        start = end;
      }
    }
    if (fetcher is AnalysisIncomeFetchTransport) {
      final loaded = await loadMoneyIncomeMonths(
        ctx,
        fetcher as AnalysisIncomeFetchTransport,
        m,
      );
      if (loaded != RangeLoadResult.loaded) return loaded;
    }
    // الديونُ المُشار إليها — بعد السجلات والتركيبات (الإشاراتُ منها).
    final floor = '${getMetaValue(ctx.db, 'sync.window.floor.v1') ?? ''}';
    if (!hasFullHistory(ctx) || floor.isNotEmpty) {
      final result = await _loadDebtReferences(ctx, fetcher, m);
      if (result != RangeLoadResult.loaded) return result;
    }
    try {
      moneyMonthsFetchedHook?.call(
        cov.missing.map((k) => k.substring(k.indexOf('|') + 1)).toSet().toList()
          ..sort(),
      );
    } catch (_) {}
  } catch (_) {
    return RangeLoadResult.failed;
  }
  return RangeLoadResult.loaded;
}
