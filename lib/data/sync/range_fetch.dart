/// ============================================================================
///  م-مرحلة6 — **جلبُ نطاقٍ تاريخيٍّ عند الطلب** (`fetch_entity_range`)
/// ============================================================================
///
/// ## لماذا
/// شاشةُ المواعيد صارت تقرأ **نطاقاً** محلياً (الأسبوع الحالي + أسبوعان)
/// لا الجدولَ كلَّه. فإن انتقل المستخدمُ إلى أسبوعٍ خارج التغطية المحلية
/// (بعد إخلاءٍ، أو جهازٌ جديدٌ لم يُكمل سحبَ التاريخ) يُجلب **ذلك الأسبوعُ
/// وحده** من الخادم ويُدمَج بالمسار نفسه (`mergePage`) — فيُخزَّن محلياً
/// كما يُخزَّن أيُّ صفٍّ مسحوب، ويبقى محدَّثاً بالسحب العادي بعدها.
///
/// ## العقد مع الخادم (هجرة 0113 — نسخةٌ مراجَعةٌ من 0106)
/// `fetch_entity_range(p_entity, p_from, p_to, p_after_date, p_after_id,
/// p_limit)` ⇒ `SETOF sync_rows` مرتّبةً على `(date, id)` بـkeyset إجباري.
/// **الشواهد مشمولة** (`_deleted = true`) عمداً: حذفٌ تمّ على جهازٍ آخر
/// يجب أن يصل فيُطبَّق هنا ولا يُحيي الدمجُ صفاً ميتاً.
///
/// ## 🔴 التمييزُ بين «فارغ» و«تعذّر»
/// قناةُ النطاق كـ`fetchEntityMonth` **ترمي عند التعذّر** — فـ«أسبوعٌ لا
/// مواعيدَ فيه» يُسجَّل مجلوباً، و«لم
/// أستطع السؤال» لا يُسجَّل ويُقال للمستخدم «غير محمّل — يحتاج اتصال».
///
/// ## لماذا ملفٌّ جديدٌ لا تعديلٌ على `transport.dart`/`fake_server.dart`
/// مرحلةٌ أخرى تعدّل ناقل Supabase؛ فالواجهةُ ونظيرُها المزيّف هنا، ومحوّلُ
/// Supabase في `data/cloud/supabase_range_fetch.dart` — **صفرُ سطرٍ** في
/// الملفات المشتركة.
library;

import 'dart:convert';

import 'context.dart' show SyncContext;
import 'db_sync.dart' show getMetaValue, setMetaValue;
import 'fake_server.dart' show FakeSyncServer, SrvRow;
import 'pull.dart' show mergePageInBatches;
import 'transport.dart' show PullRow;

/// الكيانات المسموحة (القائمة البيضاء نفسها في الدالة الخادمية).
const Set<String> kRangeEntities = {
  'records',
  'prosthetics',
  'expenses',
  'debts',
  'appointments',
};

/// قناةُ جلب النطاق. **ترمي عند التعذّر** (شبكة/خادم) وتعيد قائمةً (قد
/// تكون فارغةً) عند النجاح.
abstract interface class EntityRangeFetchTransport {
  Future<List<PullRow>> fetchEntityRange(
    String entity,
    String from,
    String to, {
    String? afterDate,
    String? afterId,
    int limit,
  });
}

/// Exact linked-debt reads. Implementations must preserve the tenant/clinic
/// visibility and projection of the ordinary sync read, including tombstones.
abstract interface class DebtReferenceFetchTransport {
  Future<List<PullRow>> fetchDebtReferences({
    required List<String> debtIds,
    required List<String> prostheticIds,
    String? afterId,
    int limit,
  });
}

/// Analyses whose effective income month differs from their clinical date.
/// The server returns only selected-month cross-date analysis rows.
abstract interface class AnalysisIncomeFetchTransport {
  Future<List<PullRow>> fetchAnalysisIncomeMonth(
    String month, {
    String? afterId,
    int limit,
  });
}

/// نتيجةُ تحميل نطاق.
enum RangeLoadResult {
  /// جُلب ودُمج (حتى لو كان فارغاً) ⇒ يُسجَّل مجلوباً.
  loaded,

  /// بلا اتصال ⇒ لم يُسأل الخادم.
  offline,

  /// لا قناةَ جلب (الوضع المحلي) ⇒ المحليُّ هو الحقيقة كلُّها.
  unsupported,

  /// سُئل الخادم فتعذّر الرد.
  failed,
}

/// يجلب [entity] في [from..to] (شاملاً) صفحةً بعد صفحة ويدمجها محلياً.
/// **لا يرمي أبداً** — النتيجة تقول ما حدث.
Future<({RangeLoadResult result, int merged, int fetched})> loadEntityRange(
  SyncContext ctx,
  EntityRangeFetchTransport? fetcher, {
  required String entity,
  required String from,
  required String to,
  int pageLimit = 1000,
  int maxPages = 20,
}) async {
  if (ctx.isStaleEpoch) {
    return (result: RangeLoadResult.failed, merged: 0, fetched: 0);
  }
  if (fetcher == null) {
    return (result: RangeLoadResult.unsupported, merged: 0, fetched: 0);
  }
  if (!ctx.isOnline()) {
    return (result: RangeLoadResult.offline, merged: 0, fetched: 0);
  }
  var merged = 0;
  var fetched = 0;
  var exhausted = false;
  try {
    String? afterDate;
    String? afterId;
    for (var page = 0; page < maxPages; page++) {
      final rows = await fetcher.fetchEntityRange(
        entity,
        from,
        to,
        afterDate: afterDate,
        afterId: afterId,
        limit: pageLimit,
      );
      if (ctx.isStaleEpoch) {
        return (
          result: RangeLoadResult.failed,
          merged: merged,
          fetched: fetched,
        );
      }
      fetched += rows.length;
      if (rows.isNotEmpty) merged += await mergePageInBatches(ctx, rows);
      if (ctx.isStaleEpoch) {
        return (
          result: RangeLoadResult.failed,
          merged: merged,
          fetched: fetched,
        );
      }
      if (rows.length < pageLimit) {
        exhausted = true;
        break;
      }
      final last = rows.last;
      afterDate = '${last.payload['date'] ?? ''}';
      afterId = last.id;
    }
  } catch (_) {
    return (result: RangeLoadResult.failed, merged: merged, fetched: fetched);
  }
  return (
    result: exhausted ? RangeLoadResult.loaded : RangeLoadResult.failed,
    merged: merged,
    fetched: fetched,
  );
}

// ── سجلُّ الأسابيع المجلوبة (sync_meta — محليٌّ للجهاز، لا يُزامَن) ─────────

/// مفتاح `sync_meta`: قائمة JSON بعناصر `entity|weekStart`.
const String kFetchedWeeksKey = 'range.fetchedWeeks.v1';

/// سقفُ السجل (الأحدث يبقى) — لا ينمو بلا حد.
const int kFetchedWeeksCap = 400;

List<String> _readFetched(SyncContext ctx) {
  final raw = '${getMetaValue(ctx.db, kFetchedWeeksKey) ?? ''}';
  if (raw.isEmpty || raw == 'null') return <String>[];
  try {
    return [for (final e in (jsonDecode(raw) as List)) '$e'];
  } catch (_) {
    return <String>[];
  }
}

/// هل جُلب أسبوع [weekStart] للكيان [entity] سابقاً؟
bool isWeekFetched(SyncContext ctx, String entity, String weekStart) =>
    _readFetched(ctx).contains('$entity|$weekStart');

/// يسجّل أسبوعاً مجلوباً (بلا تكرار، بسقف).
void markWeekFetched(SyncContext ctx, String entity, String weekStart) {
  final cur = _readFetched(ctx)..remove('$entity|$weekStart');
  cur.add('$entity|$weekStart');
  final trimmed = cur.length > kFetchedWeeksCap
      ? cur.sublist(cur.length - kFetchedWeeksCap)
      : cur;
  setMetaValue(ctx.db, kFetchedWeeksKey, jsonEncode(trimmed));
}

// ── النظير المزيّف (للاختبارات) ─────────────────────────────────────────────

/// نظيرُ `fetch_entity_range` فوق [FakeSyncServer] بدلالته حرفياً:
/// قائمةٌ بيضاء · تاريخٌ غير فارغ · `from <= date <= to` · keyset على
/// `(date, id)` · سقف 1..2000 · **الشواهد مشمولة**.
/// يعدّ النداءاتِ ويسجّل كلَّ نطاقٍ طُلب (شاهدُ «أسبوعٌ واحدٌ فقط»).
class FakeEntityRangeFetch
    implements
        EntityRangeFetchTransport,
        DebtReferenceFetchTransport,
        AnalysisIncomeFetchTransport {
  FakeEntityRangeFetch(this.server);

  final FakeSyncServer server;

  /// كلُّ نداءٍ: (entity, from, to).
  final List<({String entity, String from, String to})> calls = [];

  final List<({List<String> debtIds, List<String> prostheticIds})>
  debtReferenceCalls = [];
  bool failNextDebtReference = false;

  @override
  Future<List<PullRow>> fetchDebtReferences({
    required List<String> debtIds,
    required List<String> prostheticIds,
    String? afterId,
    int limit = 200,
  }) async {
    debtReferenceCalls.add((
      debtIds: List.of(debtIds),
      prostheticIds: List.of(prostheticIds),
    ));
    if (failNextDebtReference) {
      failNextDebtReference = false;
      throw StateError('fake debt reference fetch: injected failure');
    }
    final rows =
        (server.rows['debts'] ?? const <String, SrvRow>{}).entries
            .where(
              (e) =>
                  (afterId == null || e.key.compareTo(afterId) > 0) &&
                  (debtIds.contains(e.key) ||
                      prostheticIds.contains(e.value.payload['prostheticId'])),
            )
            .toList()
          ..sort((a, b) => a.key.compareTo(b.key));
    return [
      for (final e in rows.take(limit))
        PullRow(
          entity: 'debts',
          id: e.key,
          payload: e.value.payload,
          clinicId: e.value.clinicId,
          hlc: e.value.hlc,
          deleted: e.value.deleted,
          origin: e.value.origin,
          serverSeq: e.value.serverSeq,
          txid: e.value.txid,
        ),
    ];
  }

  final List<String> incomeCalls = [];

  @override
  Future<List<PullRow>> fetchAnalysisIncomeMonth(
    String month, {
    String? afterId,
    int limit = 200,
  }) async {
    incomeCalls.add(month);
    final rows =
        (server.rows['records'] ?? const <String, SrvRow>{}).entries.where((e) {
          final p = e.value.payload;
          final flag = p['isAnalysis'];
          return (flag == true || flag == 1 || flag == '1' || flag == 'true') &&
              '${p['incomeDate'] ?? ''}'.startsWith(month) &&
              !'${p['date'] ?? ''}'.startsWith(month) &&
              (afterId == null || e.key.compareTo(afterId) > 0);
        }).toList()..sort((a, b) => a.key.compareTo(b.key));
    return [
      for (final e in rows.take(limit))
        PullRow(
          entity: 'records',
          id: e.key,
          payload: e.value.payload,
          clinicId: e.value.clinicId,
          hlc: e.value.hlc,
          deleted: e.value.deleted,
          origin: e.value.origin,
          serverSeq: e.value.serverSeq,
          txid: e.value.txid,
        ),
    ];
  }

  /// يحاكي تعذّر الشبكة: النداءُ التالي يرمي.
  bool failNext = false;

  @override
  Future<List<PullRow>> fetchEntityRange(
    String entity,
    String from,
    String to, {
    String? afterDate,
    String? afterId,
    int limit = 1000,
  }) async {
    calls.add((entity: entity, from: from, to: to));
    if (failNext) {
      failNext = false;
      throw Exception('fake range fetch: injected failure');
    }
    if (!kRangeEntities.contains(entity)) return const [];
    final lim = limit < 1 ? 1 : (limit > 2000 ? 2000 : limit);
    final out = <({String date, String id, SrvRow r})>[];
    (server.rows[entity] ?? const <String, SrvRow>{}).forEach((id, r) {
      final d = '${r.payload['date'] ?? ''}';
      if (d.isEmpty) return;
      if (d.compareTo(from) < 0 || d.compareTo(to) > 0) return;
      if (afterDate != null) {
        final c = d.compareTo(afterDate);
        if (c < 0 || (c == 0 && id.compareTo(afterId ?? '') <= 0)) return;
      }
      out.add((date: d, id: id, r: r));
    });
    out.sort((a, b) {
      final c = a.date.compareTo(b.date);
      return c != 0 ? c : a.id.compareTo(b.id);
    });
    return [
      for (final e in out.take(lim))
        PullRow(
          entity: entity,
          id: e.id,
          payload: e.r.payload,
          clinicId: e.r.clinicId,
          hlc: e.r.hlc,
          deleted: e.r.deleted,
          origin: e.r.origin,
          serverSeq: e.r.serverSeq,
          txid: e.r.txid,
        ),
    ];
  }
}
