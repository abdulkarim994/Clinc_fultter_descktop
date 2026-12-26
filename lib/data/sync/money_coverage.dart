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
/// ## 🔴 والديونُ المُشار إليها — القرارُ وسببُه
/// دفعةُ دينٍ في المدى قد تُشير (`debtId`) إلى دينٍ تاريخُه **قبل** المدى، ودينُ
/// تركيبةٍ في المدى قد يكون مؤرَّخاً بغير تاريخها. فجلبُ ديون المدى وحدَها لا
/// يكفي. والخياراتُ:
///   • `fetch_patient_history` لكلِّ مريضٍ ناقص: نداءٌ لكلِّ مريض ويجلب تاريخَه
///     كلَّه (سجلاتٍ وأشعةً…) — كلفةٌ بلا سقفٍ وكياناتٌ لا تلزم.
///   • **جلبُ الديون بمدى تاريخها `['' .. نهاية المدى]`** — المختار: الدَّينُ
///     يُنشأ لحظةَ العلاج/التركيبة **فتاريخُه ≤ تاريخ أيِّ دفعةٍ عليه**؛
///     وجدولُ الديون صغيرٌ نسبياً ولا يُبرَّد أبداً (قرارُ المالك)، والجلبُ
///     مُصفَّحٌ بـkeyset ومدمجٌ بـ`mergePage`. ويُجرى **مرّةً** فقط وحين يُكشف
///     نقصٌ فعليّ (إشارةٌ لا يجدها محلياً) وبلا تاريخٍ كامل. وبعدها أيُّ
///     إشارةٍ باقيةٍ يتيمةٌ **على الخادم أيضاً** — فالمحليُّ يطابق الخادم.
///     ويُسجَّل [kDebtsHistoryUpToKey] = آخرُ شهرٍ غطّاه.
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
import 'transport.dart' show PullRow;
import 'range_fetch.dart'
    show EntityRangeFetchTransport, MoneyReferenceTransport, RangeLoadResult, loadEntityRange;
import 'local_window.dart' show pinMonthsFromEviction, markWindowMonthsFetched, windowFetchedKeys;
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
    SyncContext ctx, String entity, Iterable<String> months) {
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
    final cur = [for (final e in evictedIndex(ctx.db)) '${e.entity}|${e.month}'];
    final kept = [for (final k in cur) if (!drop.contains(k)) k];
    if (kept.length != cur.length) {
      setMetaValue(ctx.db, evictedIndexKey, jsonEncode(kept));
    }
  } catch (_) {/* أفضلُ جهد — الفهرسُ يبقى كما هو فيُعاد جلبُه لاحقاً */}
}

// ── التغطية ──────────────────────────────────────────────────────────────

/// نتيجةُ فحص التغطية: [missing] عناصرُ `entity|YYYY-MM` الناقصة، و
/// [debtRefsMissing] = إشاراتُ ديونٍ لا تُوجد محلياً (بلا تاريخٍ كامل).
typedef MoneyCoverage = ({
  bool covered,
  List<String> missing,
  bool debtRefsMissing,
});

/// إشاراتُ ديونٍ ناقصة في المدى: دفعةٌ `debtId` لا دَينَ له محلياً، أو
/// تركيبةٌ دَينيةٌ لا دَينَ يحمل معرّفَها. قراءةٌ مقصورةٌ على المدى.
({List<String> debts,List<String> prosthetics}) _missingLinks(SyncContext ctx, MoneyMonths m) {
  final from = m.first;
  final toExcl = _nextMonth(m.last);
  final repos = ctx.repos;
  final recs = repos.records
      .getForRange(from, toExcl)
      .cast<Map<String, Object?>>();
  final wantIds = <String>{
    for (final r in recs)
      if (jsTruthy(r['debtId']) && '${r['debtId']}' != 'null') '${r['debtId']}',
  };
  if (wantIds.isNotEmpty) {
    final have = {
      for (final d in repos.debts
          .getByIds(wantIds.toList())
          .cast<Map<String, Object?>>())
        '${d['id']}',
    };
    wantIds.removeAll(have);
  }
  final prosIds = <String>{
    for (final p in repos.prosthetics
        .getForRange(from, toExcl)
        .cast<Map<String, Object?>>())
      if (jsTruthy(p['isDebt']) && p['id'] != null) '${p['id']}',
  };
  if (prosIds.isNotEmpty) {
    final linked = {
      for (final d in repos.debts
          .getByJsonFieldIn('prostheticId', prosIds.toList())
          .cast<Map<String, Object?>>())
        '${d['prostheticId']}',
    };
    prosIds.removeAll(linked);
  }
  return (debts: wantIds.toList(), prosthetics: prosIds.toList());
}

bool _debtRefsMissing(SyncContext ctx, MoneyMonths m) {
  final missing = _missingLinks(ctx,m);
  return missing.debts.isNotEmpty || missing.prosthetics.isNotEmpty;
}

Future<void> _readLinks(SyncContext ctx,
    Future<List<PullRow>> Function(String?,int) read, {bool Function()? current}) async {
  const limit = 100;
  String? cursor;
  final seen = <String>{};
  for (var i = 0; i < kMoneyFetchMaxPages; i++) {
    if (ctx.isStaleEpoch || current?.call() == false) throw StateError('Stale request');
    final rows = await read(cursor, limit);
    if (ctx.isStaleEpoch || current?.call() == false || rows.length > limit ||
        rows.any((r) => !seen.add(r.id))) {
      throw StateError('Invalid financial continuation');
    }
    if (rows.isNotEmpty) await mergePageInBatches(ctx,rows);
    if (ctx.isStaleEpoch) throw StateError('Stale account');
    if (rows.length < limit) return;
    cursor = rows.last.id;
  }
  throw StateError('Incomplete financial dependencies');
}

/// The statement uses transaction dates, not the profit income month. Resolve
/// only the older debts referenced by payments inside this inclusive range.
List<String> _statementDebts(SyncContext ctx, String from, String to) {
  final owner = ctx.db.ownerClause();
  final rows = ctx.db.query('''
    SELECT DISTINCT coalesce(json_extract(data, '\$.debtId'), debtId) AS linked
    FROM records WHERE _deleted=0 AND date>=? AND date<=? ${owner.sql}
    AND coalesce(json_extract(data, '\$.isDebtPayment'), isDebtPayment, 0) <> 0
  ''', [from, to, ...owner.params]);
  final ids = <String>{
    for (final r in rows)
      if (jsTruthy(r['linked']) && r['linked'] != 'null') '${r['linked']}',
  };
  if (ids.isNotEmpty) {
    final found = ctx.repos.debts.getByIds(ids.toList());
    ids.removeAll(found.map((d) => '${d['id']}'));
  }
  return ids.toList();
}

/// A successful partial range must never stamp a whole month as complete.
Future<RangeLoadResult> loadStatementRange(
  SyncContext ctx, EntityRangeFetchTransport fetcher,
  String from, String to, {required bool Function() current}
) async {
  final months = moneyMonthsOfClosed(from, to);
  if (months == null || !current() || ctx.isStaleEpoch) return RangeLoadResult.failed;
  if (fetcher is! MoneyReferenceTransport) {
    return ensureMoneyMonthsLoaded(ctx, fetcher, months);
  }
  final remote = fetcher as MoneyReferenceTransport;
  try {
    final coverage = moneyCoverage(ctx, fetcher, months, statement: (from: from, to: to));
    if (coverage.covered) return RangeLoadResult.loaded;
    if (coverage.missing.contains('?')) return RangeLoadResult.failed;
    for (final entity in ['records', 'prosthetics']) {
      if (!coverage.missing.any((key) => key.startsWith('$entity|'))) continue;
      final result = await loadEntityRange(ctx, fetcher, entity: entity,
          from: from, to: to, pageLimit: kMoneyFetchPage,
          maxPages: kMoneyFetchMaxPages, current: current);
      if (result.result != RangeLoadResult.loaded || !current() || ctx.isStaleEpoch) {
        return RangeLoadResult.failed;
      }
    }
    final missing = _statementDebts(ctx, from, to);
    for (var i = 0; i < missing.length; i += 100) {
      if (!current() || ctx.isStaleEpoch) return RangeLoadResult.failed;
      final keys = missing.skip(i).take(100).toList();
      await _readLinks(ctx, (after, limit) =>
          remote.fetchDebtLinks(keys, const [], after, limit), current: current);
    }
    if (!current() || ctx.isStaleEpoch ||
        (missing.isNotEmpty && _statementDebts(ctx, from, to).isNotEmpty)) {
      return RangeLoadResult.failed;
    }
    return RangeLoadResult.loaded;
  } catch (_) {
    return RangeLoadResult.failed;
  }
}

/// 🔴 **هل يغطّي المحليُّ المدى [m] كلَّه؟** (نقيٌّ — قراءاتُ `sync_meta` وقراءةٌ
/// مقصورةٌ واحدة عند غياب التاريخ الكامل). لا يرمي: أيُّ عطلٍ ⇒ «غير مغطّى»
/// (الأمانُ أن نُنبّه لا أن نعلن اكتمالاً).
MoneyCoverage moneyCoverage(
  SyncContext ctx,
  EntityRangeFetchTransport? fetcher,
  MoneyMonths m, {
  ({String from, String to})? statement,
}) {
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
      if (statement != null && e != 'records' && e != 'prosthetics') continue;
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
      final upTo = '${getMetaValue(ctx.db, kDebtsHistoryUpToKey) ?? ''}';
      if (fetcher is MoneyReferenceTransport || upTo.compareTo(m.last) < 0) {
        refs = statement == null ? _debtRefsMissing(ctx, m)
            : missing.isEmpty && _statementDebts(ctx, statement.from, statement.to).isNotEmpty;
      }
    }
    return (
      covered: missing.isEmpty && !refs,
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
Future<RangeLoadResult> ensureMoneyMonthsLoaded(
  SyncContext ctx,
  EntityRangeFetchTransport? fetcher,
  MoneyMonths m,
) async {
  if (ctx.isStaleEpoch) return RangeLoadResult.failed;
  if (fetcher == null) return RangeLoadResult.unsupported;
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
        if (e == 'records' && fetcher is MoneyReferenceTransport) {
          final remote = fetcher as MoneyReferenceTransport;
          for (final month in span) {
            await _readLinks(ctx,(after,limit) => remote.fetchAnalysisIncome(month,after,limit));
          }
        }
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
    try {
      moneyMonthsFetchedHook?.call(cov.missing
          .map((k) => k.substring(k.indexOf('|') + 1))
          .toSet()
          .toList()
        ..sort());
    } catch (_) {}
    // الديونُ المُشار إليها — بعد السجلات والتركيبات (الإشاراتُ منها).
    final floor = '${getMetaValue(ctx.db, 'sync.window.floor.v1') ?? ''}';
    if (!hasFullHistory(ctx) || floor.isNotEmpty) {
      final upTo = '${getMetaValue(ctx.db, kDebtsHistoryUpToKey) ?? ''}';
      if (fetcher is MoneyReferenceTransport) {
        final remote = fetcher as MoneyReferenceTransport;
        final missing = _missingLinks(ctx,m);
        // The RPC caps the combined number of keys at 100.
        for (var i=0; i<missing.debts.length || i<missing.prosthetics.length; i+=50) {
          final debts = missing.debts.skip(i).take(50).toList();
          final pros = missing.prosthetics.skip(i).take(50).toList();
          await _readLinks(ctx,(after,limit) => remote.fetchDebtLinks(debts,pros,after,limit));
        }
        if (_debtRefsMissing(ctx,m)) return RangeLoadResult.failed;
      } else if (upTo.compareTo(m.last) < 0 && _debtRefsMissing(ctx, m)) {
        final res =
            await _fetch(ctx, fetcher, 'debts', '', monthEndYmd(m.last));
        if (ctx.isStaleEpoch) return RangeLoadResult.failed;
        if (res != RangeLoadResult.loaded) return res;
        setMetaValue(ctx.db, kDebtsHistoryUpToKey, m.last);
      }
    }
  } catch (_) {
    return RangeLoadResult.failed;
  }
  return RangeLoadResult.loaded;
}
