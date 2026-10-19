/// ============================================================================
///  م472/P2 — **وصلُ الإخلاء المحليّ فعليّاً**: معاينةٌ · إخلاءٌ آمنٌ · استرجاع.
/// ============================================================================
///
/// ## لماذا ملفٌّ جديدٌ ولا تعديلٌ على `tier_lifecycle.dart`
/// `tier_lifecycle.dart` فيه المحرّكُ المُختبَر (`markTiers` · `evictCold` ·
/// `fetchEvictedMonth`) — ويبقى كما هو. وهنا **الوصلُ الآمنُ القبل-إنتاجيّ**:
/// إخلاءٌ يحفظ قائمةَ المرضى والهوية، وفهرسُ أشهرٍ للإرجاع، واسترجاعٌ فعليّ.
///
/// ## 🔴 الخطرُ المقيس (وهو سببُ وجود هذا الملف)
/// `evictCold` يمحو الصفوفَ الباردة، **وقائمةُ العيادة تُبنى من كلِّ الصفوف**
/// (`clinicOrderRows`). فمريضٌ كلُّ سجلّه قديمٌ بلا دَين **يختفي من القائمة**
/// بعد الإخلاء. قِيس فعلاً: مريضٌ بسجلٍّ واحدٍ قديمٍ ⇒ غاب عن `clinicOrderRows`.
/// وهذا عطلُ عرضٍ صامت — لا يجوز.
///
/// ## الضمانُ البنيوي (الحرس)
/// الإخلاءُ هنا **لا يمحو صفَّ (اسم، عيادة، هاتف) الأخير**: يُبقي لكلِّ ثلاثيّةٍ
/// صفاً واحداً (الأحدثَ). فيبقى الاسمُ في `clinicOrderRows`، ويبقى مفتاحُ
/// النشاطِ (الأقصى = الأحدث المحفوظ)، وتبقى **مجموعةُ الهواتف المتميّزة**
/// كاملةً (فلا ينقلب قرارُ انقسام الهوية م90). والأشعةُ والمواعيدُ ليست في
/// `clinicOrderRows` أصلاً (تُثبِت ذلك قائمتُها) فيُبقي لكلِّ مريضٍ صورةً/موعداً
/// واحداً **حيطةً** (لا يفرغ المعرضُ تماماً).
///
/// ## الإرجاع
/// يُسجَّل كلُّ (كيان، شهر) أُخلي، فيُسترجَع بنداءٍ واحد خلال `fetch_entity_month`
/// ثم يُدمَج بالمسار نفسِه (`mergePage`) — فيعود كلُّ ما ذهب. **صفرُ ضياع** ما
/// دام الخادمُ يملك كلَّ شيء (أفقُ الأرشيف صفر، وإلا يتوقّف الإخلاءُ ذاتياً).
library;

import 'dart:convert';

import '../db/local_db.dart';
import '../finance/rollups_service.dart' show rollupFor;
import 'context.dart' show SyncContext;
import 'coverage_guard.dart' show clearEvictedMonth, logEvictedMonths;
import 'db_sync.dart' show getMetaValue, setMetaValue;
import 'eviction_lock.dart';
import 'feature_flags.dart' show rollupsEnabled;
import 'pull.dart' show archiveHorizonKey, mergePage;
import 'tier_lifecycle.dart' show markTiers;
import 'transport.dart' show MonthFetchTransport, PullRow;

/// مفتاحُ فهرس الأشهر المُخلاة في `sync_meta` (محليٌّ للجهاز — لا يُزامَن).
const String evictedIndexKey = 'clinical.evicted.v1';

/// الجداولُ التي **يُخلّيها** هذا الملفُّ (وهي `kTieredTables` عدا ما يُدار
/// بشرطٍ خاصّ). `prosthetics` خارجُها: غيرُ موسومٍ في `markTiers` فيُدار لاحقاً.
const List<String> kSpaceTables = ['records', 'xrays', 'appointments'];

/// (كيان، شهر) مُخلى — للاسترجاع. (يُستورد من `eviction_lock.dart` منذ م478-ب.)

/// معاينةُ الإخلاء: عددُ الصفوف الباردة النظيفة القابلة للإزاحة، لكلِّ جدول.
/// **غيرُ مُدمِّرة** (قراءةُ عدٍّ فقط) — تُعرض في الواجهة قبل الإخلاء.
Map<String, int> previewCold(LocalDb db, {int windowDays = 180}) {
  final cutoff = _cutoffMs(windowDays);
  final out = <String, int>{};
  for (final t in kSpaceTables) {
    try {
      final c = db
          .query(
            'SELECT COUNT(*) c FROM $t WHERE _deleted = 0 '
            'AND IFNULL(_dirty,0) = 0 AND _mod <= ?',
            [cutoff],
          )
          .first['c'];
      out[t] = (c as num?)?.toInt() ?? 0;
    } catch (_) {
      out[t] = 0;
    }
  }
  return out;
}

int _cutoffMs(int windowDays) =>
    DateTime.now().subtract(Duration(days: windowDays)).millisecondsSinceEpoch;

/// 🔴 **الإخلاءُ الآمن** — البديلُ الموصولُ لـ`evictCold`.
///
/// الشروطُ مجتمعة: **القفلُ الصلبُ مفتوحٌ (م478-ب: مقفلٌ دائماً حتى م480)** ·
/// مفتاحٌ صريح · أفقُ الأرشيف صفر (وإلا **توقّفٌ ذاتيّ**) ·
/// صفٌّ نظيفٌ باردٌ · **حرسُ البقاء** (لا يُزال آخرُ صفٍّ لكلِّ اسم/عيادة/هاتف).
/// ويُسجّل (كيان، شهر) المُخلى للاسترجاع.
///
/// تعيد `EvictResult.blockedNoCoverage` **دون أيِّ DELETE** متى كان القفلُ
/// مطبَّقاً — وهذا هو التغييرُ السلوكيُّ الوحيدُ في م478-ب.
EvictResult evictColdSafe(
  LocalDb db, {
  required bool enabled,
  int windowDays = 180,
  Map<String, Object?>? cfg,
}) {
  // م478-ب — القفلُ الصلب (1-ج): أوّلُ سطرٍ، قبلَ أيِّ منطقٍ وبلا DELETE.
  if (!financialCoverageReliable(cfg ?? const {}, db)) {
    return EvictResult.blockedNoCoverage;
  }
  if (!enabled) return const EvictOk(0, report: kEvictNone);
  // بوابةُ المتانة: الخادمُ يحتفظ بكلِّ شيءٍ اليومَ (الأفقُ صفر) ⇒ المُزاحُ
  // يُسترجَع عبر الخادم. ومتى أرشفَ الخادمُ (الأفقُ > 0) ⇒ توقّفٌ ذاتيّ.
  final horizon =
      int.tryParse('${getMetaValue(db, archiveHorizonKey) ?? ''}') ?? 0;
  if (horizon > 0) {
    return const EvictOk(
      0,
      report: (
        freed: 0,
        perTable: <String, int>{},
        months: <EvictedMonth>[],
        stopped: 'horizon',
      ),
    );
  }
  // تأكيدُ حداثةِ الوسم قبل الحذف (لا يعتمد على وسمٍ قديم).
  markTiers(db, windowDays: windowDays);

  // م494 — **البوابةُ الصارمة**: لا يُمحى شهرُ سجلاتٍ (بياناتٌ مالية) بلا
  // لقطةِ أرباحٍ مختومةٍ صالحة. تعذّرُ الفحصِ ⇒ منعٌ (أمانٌ أوّلاً) — فلا
  // يُمسّ صفٌّ. الجسرُ نفسُه في `auto_evictor` (بوابة ⑥) يُختم قبل الاستدعاء.
  if (rollupsEnabled(cfg ?? const {})) {
    final unsealed = _unsealedEvictMonths(db);
    if (unsealed == null || unsealed.isNotEmpty) {
      return const EvictOk(
        0,
        report: (
          freed: 0,
          perTable: <String, int>{},
          months: <EvictedMonth>[],
          stopped: 'noRollup',
        ),
      );
    }
  }

  final perTable = <String, int>{};
  final months = <String, EvictedMonth>{};
  var total = 0;
  for (final t in kSpaceTables) {
    try {
      final spec = _spec(t);
      // ① الأشهرُ التي ستُخلى (قبل الحذف) — تُقاد إلى الفهرس للاسترجاع.
      final ms = db.query(
        'SELECT DISTINCT substr(d0, 1, 7) m FROM ('
        'SELECT ${spec.dateExpr} AS d0, '
        'ROW_NUMBER() OVER (PARTITION BY ${spec.part} ORDER BY ${spec.order}) rn '
        'FROM $t WHERE ${spec.cold}'
        ') WHERE rn > 1 AND d0 IS NOT NULL AND length(d0) >= 7',
      );
      final tableMonths = <String>[];
      for (final r in ms) {
        final m = '${r['m'] ?? ''}';
        if (m.length == 7) {
          months['$t|$m'] = (entity: t, month: m);
          tableMonths.add(m);
        }
      }
      // ② م480 — التسجيلُ والحذفُ في **المعاملةِ نفسِها**: لا حذفَ بلا سجلٍّ،
      // ولا سجلَّ بلا حذفٍ. (الشاهدُ السالبُ (أ) يفصلُهما فيسقط الاختبارُ.)
      final before = _count(db, t);
      db.transaction(() {
        if (tableMonths.isNotEmpty) {
          logEvictedMonths(db, [for (final m in tableMonths) (t, m)]);
        }
        db.execute(
          'DELETE FROM $t WHERE rowid IN ('
          'SELECT rowid FROM ('
          'SELECT rowid, ROW_NUMBER() OVER (PARTITION BY ${spec.part} '
          'ORDER BY ${spec.order}) rn FROM $t WHERE ${spec.cold}'
          ') WHERE rn > 1)',
        );
      });
      final after = _count(db, t);
      final freed = (before - after).clamp(0, 1 << 31);
      perTable[t] = freed;
      total += freed;
    } catch (_) {
      /* أفضلُ جهدٍ لكلِّ جدول — لا يُسقط الإخلاءَ كلَّه */
    }
  }
  if (months.isNotEmpty) _addMonths(db, months.values);
  return EvictOk(
    total,
    report: (
      freed: total,
      perTable: perTable,
      months: months.values.toList(),
      stopped: '',
    ),
  );
}

/// عدّاد صفوفٍ حيّة (بلا حذف).
int _count(LocalDb db, String t) =>
    ((db.query('SELECT COUNT(*) c FROM $t WHERE _deleted = 0').first['c'])
            as num?)
        ?.toInt() ??
    0;

/// م494 — أشهرُ جدولِ السجلاتِ التي سيُحذف منها صفٌّ فعلاً (نفسُ شرطِ الحذفِ
/// أعلاه: `rn > 1` مع حرسِ البقاء) وليس لها لقطةُ أرباحٍ صالحة.
///
/// `null` = تعذّرَ الفحص ⇒ يُمنع الإخلاءُ احتياطاً ولا يُمسّ صف.
List<String>? _unsealedEvictMonths(LocalDb db) {
  try {
    final spec = _spec('records');
    final rows = db.query(
      'SELECT DISTINCT substr(d0, 1, 7) m FROM ('
      'SELECT ${spec.dateExpr} AS d0, '
      'ROW_NUMBER() OVER (PARTITION BY ${spec.part} ORDER BY ${spec.order}) rn '
      'FROM records WHERE ${spec.cold}'
      ') WHERE rn > 1 AND d0 IS NOT NULL AND length(d0) >= 7',
    );
    final out = <String>[];
    for (final r in rows) {
      final m = '${r['m'] ?? ''}';
      if (m.length != 7) continue;
      if (rollupFor(db, m) == null) out.add(m);
    }
    return out;
  } catch (_) {
    return null;
  }
}

/// مواصفةُ الحرس لكلِّ جدول: `part`=مفتاحُ البقاء · `order`=الأحدث ·
/// `dateExpr`=استخراجُ الشهر · `cold`=شرطُ المرشّحين.
({String part, String order, String dateExpr, String cold}) _spec(String t) {
  const cold = '_deleted = 0 AND IFNULL(_dirty,0) = 0 AND _tier = 1';
  const nm = "json_extract(data, '\$.name')";
  const ph = "json_extract(data, '\$.phone')";
  const act = "COALESCE(json_extract(data, '\$._activityAt'), 0)";
  switch (t) {
    case 'records':
      // 🔴 قائمةُ العيادة تُبنى من (اسم، عيادة) وتقسم الهويةَ بالهاتف ⇒
      // الحرسُ يبقي لكلِّ (اسم، عيادة، هاتف) الأحدثَ.
      return (
        part: "$nm, IFNULL(clinic, ''), IFNULL($ph, '')",
        order: '$act DESC, IFNULL(date, \'\') DESC, rowid DESC',
        dateExpr: "IFNULL(date, json_extract(data, '\$.date'))",
        cold: cold,
      );
    case 'xrays':
      // خارج `clinicOrderRows` (فلا خطرَ قائمة) — يُبقى صفٌّ واحدٌ لكلِّ مريضٍ
      // حتى لا يفرغ المعرضُ تماماً.
      return (
        part: "IFNULL(patient_name, json_extract(data, '\$.patient_name'))",
        order: "IFNULL(created_at, '') DESC, rowid DESC",
        dateExpr: "IFNULL(created_at, json_extract(data, '\$.created_at'))",
        cold: cold,
      );
    case 'appointments':
      return (
        part: "IFNULL(patient_name, json_extract(data, '\$.patient_name'))",
        order: "IFNULL(date, '') DESC, rowid DESC",
        dateExpr: "IFNULL(date, json_extract(data, '\$.date'))",
        cold: cold,
      );
    default:
      return (part: 'rowid', order: 'rowid', dateExpr: 'created_at', cold: cold);
  }
}

/// يقرأ فهرس الأشهر المُخلاة.
List<EvictedMonth> evictedIndex(LocalDb db) {
  final raw = '${getMetaValue(db, evictedIndexKey) ?? ''}';
  if (raw.isEmpty || raw == 'null') return const [];
  try {
    final list = (jsonDecode(raw) as List).cast<Object?>();
    final out = <EvictedMonth>[];
    for (final e in list) {
      final s = '$e';
      final i = s.indexOf('|');
      if (i > 0 && i < s.length - 1) {
        out.add((entity: s.substring(0, i), month: s.substring(i + 1)));
      }
    }
    return out;
  } catch (_) {
    return const [];
  }
}

void _addMonths(LocalDb db, Iterable<EvictedMonth> add) {
  final cur = <String>{...evictedIndex(db).map((e) => '${e.entity}|${e.month}')};
  cur.addAll(add.map((e) => '${e.entity}|${e.month}'));
  setMetaValue(db, evictedIndexKey, jsonEncode(cur.toList()));
}

/// 🔴 **الاسترجاع**: يجلب كلَّ (كيان، شهر) مُخلى من الخادم ويُدمجه بالمسار
/// نفسه، ثم يُفرغ الفهرسَ مما نجح. **صفرُ ضياع**: ما فشل جلبُه يبقى في الفهرس.
///
/// [transport] يجب أن ينفّذ القناتين (`SyncTransport` للدمج + `MonthFetchTransport`).
Future<int> restoreAllEvicted({
  required SyncContext ctx,
  required MonthFetchTransport transport,
  int limit = 5000,
  void Function(int done, int total)? onProgress,
}) async {
  final idx = evictedIndex(ctx.db);
  if (idx.isEmpty) return 0;
  final remaining = <String>[];
  var restored = 0;
  var done = 0;
  for (final e in idx) {
    done++;
    List<PullRow> rows;
    try {
      rows = await transport.fetchEntityMonth(e.entity, e.month, limit: limit);
    } catch (_) {
      rows = const [];
    }
    if (rows.isEmpty) {
      // فشلٌ أو شهرٌ فارغٌ فعلاً: نُبقيه ليُعاد (لا نحذف فهرساً بلا إثبات).
      remaining.add('${e.entity}|${e.month}');
      continue;
    }
    try {
      restored += mergePage(ctx, rows);
      // م480 — مسحُ سجلِّ الجدولِ **بعدَ نجاحِ الدمجِ فقط**.
      clearEvictedMonth(ctx.db, e.entity, e.month);
    } catch (_) {
      remaining.add('${e.entity}|${e.month}');
    }
    onProgress?.call(done, idx.length);
  }
  setMetaValue(ctx.db, evictedIndexKey, jsonEncode(remaining));
  return restored;
}
