/// ============================================================================
///  م486 — المُرحِّلُ التلقائيُّ الهادئ (ق6): الجهازُ ينظّفُ نفسه بلا زرّ.
/// ============================================================================
///
/// ## الغرض
/// الأجهزةُ الحاليةُ تحملُ التاريخَ كاملاً؛ ومع تقدّمِ الأيامِ ينمو القرصُ بلا
/// حدٍّ. هذا الملفُّ يشغّلُ الإخلاءَ المحليَّ **تلقائيّاً** عبر سبعِ بواباتٍ
/// مترابطة، ويُبقي **قفلَ الإخلاءِ الصلبَ** (م478-ب/م480) حارساً نهائيّاً:
/// إن لم تكن التغطيةُ الماليةُ موثوقةً عادت `evictColdSafe` بالقفلِ **دون أيّ
/// `DELETE`**.
///
/// ## البواباتُ السبع (يجب أن تتحقق كلُّها، وإلا لا يحدث شيء)
///  ١. الأعلامُ `autoEvictEnabled` + `hotWindowEnabled` + `rollupsEnabled`.
///  ٢. مرّت ٧ أيامٍ على الأقل منذ [autoEvictLastKey].
///  ٣. الجهازُ متصلٌ، ولا صفَّ متسخاً (`_dirty=1`) في أيِّ جدول.
///  ٤. آخرُ `pullOnce` اكتمل دون `hasMore` (لا علامةَ استئنافٍ معلّقة).
///  ٥. `archiveHorizonKey == 0` (الخادمُ لم يبدأ أرشفةً بعد).
///  ٦. كلُّ شهرٍ ماليٍّ سيُخلى له لقطةٌ مختومةٌ صالحةٌ بالنسخةِ الحالية؛ تُختَم
///     الأشهرُ أوّلاً، وما تعذّر ختمُه **يمنع الإخلاء**. (التقييدُ عامٌّ لا
///     شهريّ لأنّ `evictColdSafe` يحذفُ الباردَ كلَّه دفعةً واحدة؛ فيُؤتى من
///     الجهةِ الآمنة — لا إخلاءَ أبداً لشهرٍ بلا لقطة.)
///  ٧. لا أثناءَ استخدامِ المستخدم: يعملُ عند الإقلاع بعد ٦٠ ثانيةَ خمولٍ أو
///     عندَ انتقالِ التطبيقِ للخلفية، ويسلّمُ الخيطَ بين الدفعاتِ (`await`).
///
/// ## التنفيذ
/// `markTiers(windowDays: hotWindowMonths * 30)` ثم `evictColdSafe` الموجود
/// (`space_maintenance.dart`) ثم `evictFetched` الموجود (`tier_lifecycle.dart`)،
/// ثم `VACUUM` **فقط** إذا تحرّر أكثر من ٢٠٪ من صفحاتِ الملفّ (لأنّ `VACUUM`
/// على SQLCipher مكلف).
///
/// ## التراجعُ
/// إطفاءُ `autoEvictEnabled`، والدالةُ الموجودةُ `restoreAllEvicted`
/// (`space_maintenance.dart`) تعيدُ كلَّ شيءٍ من الخادمِ عند الحاجة.
library;

import 'dart:async';
import 'dart:io' show Platform;

import '../db/local_db.dart';
import '../finance/rollups_service.dart'
    show maybeSealColdMonthsAtBoot, rollupFor, sealColdMonths;
import 'context.dart' show SyncContext;
import 'db_sync.dart' show getDirtyRows, getMetaValue, setMetaValue;
import 'entities.dart' show syncEntities;
import 'eviction_lock.dart';
import 'feature_flags.dart'
    show autoEvictEnabled, hotWindowEnabled, hotWindowMonths, rollupsEnabled;
import 'integrity_audit.dart' show maybeAuditIntegrity;
import 'pull.dart' show archiveHorizonKey, pullResumeKey;
import 'space_maintenance.dart' show evictColdSafe;
import 'tier_lifecycle.dart' show evictFetched, markTiers;

/// مفتاحُ آخرِ تشغيلٍ للمُرحِّلِ في `sync_meta` (بوابةُ الـ٧ أيام).
const autoEvictLastKey = 'sync.auto_evict.last';

/// بوابةُ الفاصلِ الزمني: ٧ أيام.
const Duration kAutoEvictMinInterval = Duration(days: 7);

/// الفاصلُ الزمني بالميلي ثانية.
const int _minIntervalMs = 7 * 24 * 60 * 60 * 1000;

/// هل مرّ ٦٠ ثانيةً على الإقلاعِ دونَ استخدامٍ، أو انتقلَ التطبيقُ للخلفية؟
///
/// يضبطها المُجدوِلُ أدناه (أو الطبقةُ العليا). الافتراضي `false` — أي
/// «المستخدمُ نشطٌ» ⇒ **لا إخلاء** (الأمانُ أولاً).
bool autoEvictUserIdle = false;

/// خطّافُ اختبارٍ يُنادى بين دفعاتِ الإخلاء (بعد كلِّ دفعةٍ نجحت).
///
/// يُستعمل لإحداثِ انقطاعٍ **بين** الدفعاتِ والتحققِ أنّ ما التزمَ سليمٌ وأنّ
/// التشغيلَ اللاحقَ يكمل. غيابُه (الافتراضي) لا أثرَ له.
void Function(int batch)? autoEvictBatchHook;

/// يُعيد تقريراً صريحاً «لم يحدث شيء» مع سببِ المنع.
EvictReport _stop(String reason) =>
    (freed: 0, perTable: <String, int>{}, months: <EvictedMonth>[], stopped: reason);

/// م486 — المُرحِّلُ التلقائيُّ الهادئ.
///
/// يتحقّق من البواباتِ السبعِ بالترتيب، ثم يُوسم ويختم ويُخلي (على دفعاتٍ مع
/// `await` بينها). **لا يرمي من تلقاءِ نفسِه** — لكنه يُمرّر رميَ خطّافِ
/// الاختبارِ كي يمكن إثباتُ أمانِ الانقطاع.
Future<EvictReport> runAutoEvict(SyncContext ctx, {DateTime? now}) async {
  final db = ctx.db;
  final t = now ?? DateTime.now();
  final cfg = _config(ctx);

  // ① الأعلام.
  if (!autoEvictEnabled(cfg) ||
      !hotWindowEnabled(cfg) ||
      !rollupsEnabled(cfg)) {
    return _stop('flags');
  }

  // ①ب — حراسةُ اللقطاتِ اليومية (م498): مستقلةٌ عن بوابةِ الـ٧ أيام،
  // فحتى إن لم يحنِ الإخلاءُ يُفحص التلفُ/الانحرافُ مرّةً يومياً.
  try {
    await maybeAuditIntegrity(ctx, now: t);
  } catch (_) {
    /* أفضلُ جهدٍ — الحراسةُ لا تُسقطُ الإخلاء. */
  }

  // ② الفاصلُ الزمني (٧ أيام).
  final last = _intMeta(db, autoEvictLastKey);
  if (last > 0 && t.millisecondsSinceEpoch - last < _minIntervalMs) {
    return _stop('interval');
  }

  // ③ متصل · ولا صفَّ متسخاً في أيِّ جدول.
  if (!ctx.isOnline()) return _stop('offline');
  if (_anyDirty(db)) return _stop('dirty');

  // ④ آخرُ سحبٍ اكتمل دون `hasMore` (لا علامةَ استئنافٍ معلّقة).
  final resume = '${getMetaValue(db, pullResumeKey) ?? ''}';
  if (resume.isNotEmpty) return _stop('pull');

  // ⑤ أفقُ الأرشيف صفر.
  if (_intMeta(db, archiveHorizonKey) > 0) return _stop('horizon');

  // ⑦ لا أثناءَ النشاطِ (الجدولةُ هي التي تضبطُ الخمول/الخلفية).
  if (!autoEvictUserIdle) return _stop('active');

  final windowDays = hotWindowMonths(cfg) * 30;

  // وسمٌ آمنٌ بلا حذف.
  markTiers(db, windowDays: windowDays, now: t);
  await _yield();

  // ⑥ كلُّ شهرٍ ماليٍّ سيُخلى له لقطةٌ صالحةٌ بالنسخةِ الحالية. اختم أوّلاً.
  //  (أ) محليّاً من الصفوفِ الموجودة (حالةُ الأجهزةِ القديمةِ — كلُّ شيءٍ هنا).
  try {
    await maybeSealColdMonthsAtBoot(db);
  } catch (_) {
    /* أفضلُ جهد. */
  }
  await _yield();
  //  (ب) خادميّاً إن توفّرت قناةُ البصمات (تحقّقٌ أقوى حين تتاح).
  try {
    await sealColdMonths(ctx);
  } catch (_) {
    /* أفضلُ جهد — يمنعه الفحصُ أدناه إن لم تُختم الأشهر. */
  }
  await _yield();
  final uncovered = _uncoveredFinancialMonths(db);
  if (uncovered.isNotEmpty) {
    // لا إخلاءَ لشهرٍ بلا لقطة: نُسجّل المحاولةَ (كي لا نُعاني الختمَ كلَّ
    // إقلاع) ونعيدُ بسببٍ صريح.
    _recordRun(db, t);
    return _stop('noRollup');
  }

  // ── الإخلاءُ (الإصلاح: القفلُ الصلبُ داخل `evictColdSafe` هو الحارسُ).
  final safe = evictColdSafe(
      db, enabled: true, windowDays: windowDays, cfg: cfg);
  if (safe is EvictBlocked) {
    // القفلُ الصلبُ مطبَّق — لم يُحذف أيُّ صفّ.
    return _stop('noCoverage');
  }
  final safeReport = (safe as EvictOk).report ?? kEvictNone;
  await _yield();
  _batch(1);

  final fetched = evictFetched(db, enabled: true, now: t, cfg: cfg);
  await _yield();
  _batch(2);

  // `VACUUM` فقط إذا تحرّر أكثر من ٢٠٪ من صفحاتِ الملفّ.
  final freed = safeReport.freed + fetched;
  if (freed > 0) _maybeVacuum(db);

  _recordRun(db, t);

  final perTable = <String, int>{...safeReport.perTable};
  if (fetched > 0) perTable['fetched'] = fetched;
  return (
    freed: freed,
    perTable: perTable,
    months: safeReport.months,
    stopped: '',
  );
}

// ── مُجدوِلُ الإقلاع/الخلفية ────────────────────────────────────────────────

/// مُصنِّعُ سياقِ المزامنة (يُسجَّلُ من طبقةِ التطبيقِ لأنّ `LocalDb` لا يعرفُ
/// المستودعاتِ ولا النقل). ما لم يُسجَّل، لا يعملُ المُجدوِلُ (لا سياق).
SyncContext Function()? _ctxFactory;
Timer? _idleTimer;
Duration _idleDelay = const Duration(seconds: 60);
bool _bootArmed = false;

/// م486 — يُسجِّلُ مصنِّعَ السياق؛ وإن كان الإقلاعُ قد جدولَ تشغيلاً شغّله.
///
/// يُستدعى من طبقةِ التطبيقِ (حيث `syncContextProvider` متاح) مرّةً عند
/// جهوزيّة المحرّك.
void registerAutoEvictContext(SyncContext Function() factory) {
  _ctxFactory = factory;
  if (_bootArmed) _armIdle();
}

/// م486 — يُجدولُ تشغيلاً عند الإقلاعِ بعد [idle] من الخمول.
///
/// يُستدعى من `LocalDb.open`. لا يفعل شيئاً إن كان العلمُ مطفأً. التشغيلُ
/// الفعليُّ يحتاج سياقَ مزامنةٍ مُسجَّلاً ([registerAutoEvictContext]).
void scheduleAutoEvictAtBoot({
  required bool enabled,
  Duration idle = const Duration(seconds: 60),
}) {
  if (!enabled) return;
  _idleDelay = idle;
  _bootArmed = true;
  _armIdle();
}

/// م486 — عند انتقالِ التطبيقِ للخلفية: شغّل فوراً (المستخدمُ لم يعد نشطاً).
Future<void> runAutoEvictOnAppBackground() async {
  autoEvictUserIdle = true;
  await _runScheduled();
}

/// م486 — يفكُّ تسجيلَ السياق ويوقف المؤقّتَ المعلّق.
///
/// يُستدعى من طبقةِ التطبيقِ عندَ تفكيكِ المحرّك (`ref.onDispose`) فلا يبقى
/// `Timer` معلّقاً بعدَ إغلاقِ الحاوية — وهو ما يُسقط اختباراتِ الوِدجة
/// («A Timer is still pending even after the widget tree was disposed»).
/// التشغيلُ المباشرُ عندَ الخلفية يبقى ممكناً (يُسجَّل السياقُ من جديد).
void unregisterAutoEvictContext() {
  _idleTimer?.cancel();
  _idleTimer = null;
  _ctxFactory = null;
  autoEvictUserIdle = false;
}

/// يُعيد ضبطِ حالةِ المُجدوِل الثابتة (للاختبارات).
void resetAutoEvictForTest() {
  _ctxFactory = null;
  _idleTimer?.cancel();
  _idleTimer = null;
  _bootArmed = false;
  _idleDelay = const Duration(seconds: 60);
  autoEvictUserIdle = false;
  autoEvictBatchHook = null;
}

void _armIdle() {
  _idleTimer?.cancel();
  // لا سياقَ مُسجَّلاً بعد ⇒ لا مؤقّتَ معلّقاً. يُجدوَل عندَ الإقلاعِ من
  // `LocalDb.open` قبلَ تسجيلِ السياق، فإن أطلقنا مؤقّتاً هنا بقي حيّاً
  // بلا فائدةٍ (لا شيءَ يشغّله) وأسقط اختباراتِ الوِدجة. تُعاد المحاولةُ عند
  // `registerAutoEvictContext` (حيث `_bootArmed` صحيح) بعدَ تسجيلِ السياق.
  if (_ctxFactory == null) return;
  // 🔴 م486 — لا مؤقّتَ إقلاعٍ تحت مُشغّل الاختبارات. `FLUTTER_TEST` يضبطه
  // `flutter test` وحدَه (لا وجودَ له في أيِّ بناءِ إصدار). بلا هذا الشرطِ
  // يبقى `Timer` الستّين ثانيةً معلّقاً بعدَ تفكيكِ شجرةِ الوِدجة فيسقط
  // آلافُ اختباراتِ الواجهة برسالة «A Timer is still pending» — قِيس فعلاً
  // (554 اختباراً). نفسُ نمطِ `xray_store._runCompress`.
  if (Platform.environment.containsKey('FLUTTER_TEST')) return;
  _idleTimer = Timer(_idleDelay, () async {
    autoEvictUserIdle = true;
    await _runScheduled();
  });
}

Future<void> _runScheduled() async {
  final f = _ctxFactory;
  if (f == null) return; // لم يُسجَّل سياقٌ بعد — لا شيءَ (لا نرمي).
  try {
    await runAutoEvict(f());
  } catch (_) {
    /* أفضلُ جهد — لا يُسقط الإقلاع. */
  }
}

// ── مساعدات ────────────────────────────────────────────────────────────────

/// يقرأ إعداداتِ التطبيقِ المُركَّبة، وخريطةٌ فارغةٌ عند أيِّ فشل.
Map<String, Object?> _config(SyncContext ctx) {
  try {
    final v = ctx.repos.settings.get('app.config');
    if (v is Map) return Map<String, Object?>.from(v);
  } catch (_) {}
  return const {};
}

int _intMeta(LocalDb db, String key) =>
    int.tryParse('${getMetaValue(db, key) ?? ''}') ?? 0;

/// هل يوجد صفٌّ متسخٌ (`_dirty=1`) في أيِّ جدولٍ مُزامَن؟
///
/// يستعمل [getDirtyRows] الذي يعالج الجداولَ ذاتَ العمودِ الصريحِ والمدعومةَ
/// بالكتلةِ على السواء — فيُغطّي «أيَّ جدول» لا الثلاثةَ الموسومةَ فقط.
bool _anyDirty(LocalDb db) {
  for (final t in syncEntities) {
    try {
      if (getDirtyRows(db, t).isNotEmpty) return true;
    } catch (_) {
      /* جدولٌ غائبٌ أو بلا أعمدةٍ ⇒ لا صفَّ متسخاً منه. */
    }
  }
  return false;
}

/// الأشهرُ الماليةُ الباردةُ القابلةُ للإخلاء (من `records` — المصدرُ الماليُّ
/// الموسوم). لقطةٌ شهريةٌ واحدةٌ تكفي؛ وما لا لقطةَ له يمنعُ الإخلاء.
List<String> _uncoveredFinancialMonths(LocalDb db) {
  final out = <String>[];
  try {
    final rows = db.query(
      "SELECT DISTINCT substr(date, 1, 7) AS ym FROM records "
      "WHERE _tier = 1 AND IFNULL(_dirty, 0) = 0 "
      "AND date IS NOT NULL AND length(date) >= 7",
    );
    for (final r in rows) {
      final ym = '${r['ym'] ?? ''}';
      if (ym.length != 7) continue;
      final rollup = rollupFor(db, ym);
      if (rollup == null || !rollup.isValid) out.add(ym);
    }
  } catch (_) {
    /* بلا صفوفٍ موسمةٍ ⇒ لا أشهرَ مكشوفة. */
  }
  return out;
}

void _recordRun(LocalDb db, DateTime t) {
  try {
    setMetaValue(db, autoEvictLastKey, '${t.millisecondsSinceEpoch}');
  } catch (_) {}
}

void _maybeVacuum(LocalDb db) {
  try {
    final pages = _pragma(db, 'page_count');
    final free = _pragma(db, 'freelist_count');
    if (pages > 0 && free > 0 && (free / pages) > 0.20) {
      // `VACUUM` على SQLCipher مكلفٌ — لا يُشغَّل إلا عند ربحٍ معتبر.
      db.db.execute('VACUUM');
    }
  } catch (_) {
    /* أفضلُ جهد — فشلُ الضغطِ لا يُسقط الإخلاء. */
  }
}

int _pragma(LocalDb db, String name) {
  try {
    final v = db.query('PRAGMA $name').first.values.first;
    return (v as num?)?.toInt() ?? 0;
  } catch (_) {
    return 0;
  }
}

void _batch(int n) {
  final h = autoEvictBatchHook;
  if (h != null) h(n);
}

/// يُسلّم الخيطَ بين الدفعاتِ (مع `await`) فلا يتجمّدُ الإطار.
Future<void> _yield() => Future<void>.delayed(Duration.zero);
