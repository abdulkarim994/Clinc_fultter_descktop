/// م473-أحدث — **الأشهرُ الأخيرةُ أولاً**: التمهيدُ بالحديث قبل استنزافِ القديم.
///
/// ## البلاغ
/// التحميلُ على دفعاتٍ بعد الفتح صار أسرع، لكن السحبَ أقدمُ-أولاً إجبارياً
/// (الخادمُ `ORDER BY txid`، والمؤشرُ «كلُّ ما دونَه مطبَّق») ⇒ السجلاتُ
/// الحديثةُ (ملفاتُ مرضى · مواعيدُ · خزينة) لا تظهر إلا بعد تحميلِ كلِّ
/// البيانات. وقلبُ الترتيب في البروتوكول يكسر مؤشّرَ الاستئناف ويفقد صفوفاً.
///
/// ## الحلُّ من العميل وحده — بلا مساسٍ بالبروتوكول (م474: ودالّتَي قراءةٍ
/// فقط على الخادم بنمط 0097 — `pull_tail` للذيل، ولا تمسّ `pull_changes`)
/// قناةُ `fetch_entity_month` (تعريفُها الحيُّ: `payload->>'date' LIKE
/// 'YYYY-MM%' لأيِّ كيان) تجلب الأشهرَ الأخيرةَ أوّلاً، وتُدمَج بالمسار
/// نفسِه (`mergePage` — مُحايدُ التكرار عبر HLC)، والسحبُ العاديُّ يُكمل
/// القديمَ على دورات. فالمؤشرُ والاستئنافُ والنوافذُ **كما هي حرفياً** —
/// والشاشاتُ تفرز الأحدثَ أوّلاً أصلاً، فما إن تُدمَج الأشهرُ الأخيرةُ حتى
/// تظهر.
/// م474: وقبلَها الذيلُ (`runTailBootstrap` — `pull_tail`: الأحدثُ إدخالاً
/// أوّلاً لأيِّ تاريخ، فيصل «سجلُّ إدخالِ اليوم» كاملاً فوراً).
///
///
/// ## متى يعمل (مرّةٌ واحدةٌ للجهاز)
/// 1. لا وسمَ تمهيدٍ (`sync.recent_boot.v1`) — وإلا سكت.
/// 2. لا مؤشّرَ سحبٍ بعد (`sync.cursor.txid`) — أي جهازٌ لم يسحب قطّ (جديدٌ
///    أو أُعيد تنصيبُه). بعد أوّلِ سحبٍ ناجحٍ يتقدّم المؤشرُ فلا يعود أبداً.
/// 3. مفتاحُ `recentFirst` في `app.config` غيرُ مطفأ (الغيابُ تشغيلٌ ·
///    `false` مخرجُ الطوارئ). يُقرأ فقط في هذا المسار النادر (مرّةٌ للجهاز).
/// 4. النقلُ ينفّذ `MonthFetchTransport` — وإلا فلا قناةَ أصلاً (محليٌّ/قديم).
///
/// ## ضماناتُ الأمان
/// • **لا يرمي أبداً**: كلُّ نداءٍ وكلُّ دمجٍ داخلَ `try` — الفشلُ يُعادل
///   التخطّي، والسحبُ العاديُّ يغطّي الكلَّ لاحقاً.
/// • **الوسمُ فقط بإثباتِ وصول** (`merged > 0`): دونَ ذلك يُعاد في الإقلاع
///   التالي (ما دام المؤشرُ غائباً) — فإقلاعٌ أوفلاين لا يُسقط الميزةَ
///   للأبد. والحسابُ الفارغُ فعلاً يتوقّف بأوّلِ سحبٍ ناجحٍ (المؤشرُ يتقدّم).
/// • **حدودٌ صارمة**: شهران ماضيان + الحاليُّ لكيانات التاريخ، وشهران
///   قادمان إضافيّان للمواعيد (القادمةُ تواريخُها مستقبلية!)، و`limit`
///   لكلِّ نداء. كيانٌ بلا `date` في حمولته يُرجِع الخادمُ له فراغاً —
///   سكوتٌ آمنٌ لا خطأ.
/// • **متسلسلٌ مع الدورة** (يُناديه المحرّك بعد السحب قبل الدفع): لا كتابةَ
///   متوازيةَ مع دمجِ السحب على الاتصال نفسه. والمدموجُ نظيفٌ (غيرُ متّسخ)
///   فالدفعُ اللاحقُ لا يتأثّر.
library;

import 'dart:async' show TimeoutException;

import '../settings/config_rows.dart' show kLogoLeafKey;
import 'context.dart' show SyncContext;
import 'patient_retention.dart' show retainedPreviousMonths;
import 'db_sync.dart' show getMetaValue, setMetaValue;
import 'feature_flags.dart' show isTailBootEnabled;
import 'pull.dart' show cursorKey, kSyncMergeBatchSize, mergePageInBatches;
import 'transport.dart' show MonthFetchTransport, PullRow, TailFetchTransport, StartupImageTransport;

/// وسمُ التمهيد في `meta` — وُجد ⇒ سكتَ للأبد.
const recentBootKey = 'sync.recent_boot.v1';

/// م474 — وسمُ تمهيدِ الذيلِ (مستقلٌّ عن الشهريّ: أجهزةٌ مهّدت أشهرَ م473
/// تنال الذيلَ أيضاً، وذاتُ الوسمِ لا تُعيد الشهريةَ).
const tailBootKey = 'sync.tail_boot.v1';

/// م474 — مفتاحُ تمهيدِ الذيلِ في `app.config` (الغيابُ تشغيلٌ · `false`
/// مخرجُ الطوارئ — توأمُ `recentFirstEnabled` حرفياً).
bool tailBootEnabled(Map<String, Object?>? config) {
  if (config == null) return true;
  final v = config['tailBoot'];
  if (v is bool) return v;
  return v == null;
}

/// كياناتُ التاريخ الحديث (ملفاتُ مرضى وخزينة): الحاليُّ وشهران ماضيان.
const recentHistoryEntities = [
  'records',
  'prosthetics',
  'debts',
  'xrays',
  'expenses',
];

/// المواعيدُ: ماضٍ قريبٌ + الحاليُّ + **ثلاثةُ أشهرٍ قادمة** (القادمةُ
/// تواريخُها مستقبليةٌ — بجلب الماضي وحده لا تظهر!).
const recentAppointmentEntities = ['appointments'];

/// مفتاحُ التمهيد بالأحدث في `app.config`.
///
/// الغيابُ تشغيلٌ · `false` مخرجُ الطوارئ · نوعٌ غريبٌ إطفاء.
/// 🔴 و`null` (جهازٌ جديدٌ بلا إعدادٍ بعدُ) **تشغيل**: الإضافةُ آمنةٌ
/// (عكسُ الإخلاء الذي يتعطّل بلا إعداد)، وبدونها لا يعمل التمهيدُ أبداً
/// حيث يلزم أكثر — على الجهاز النظيف.
bool recentFirstEnabled(Map<String, Object?>? config) {
  if (config == null) return true;
  final v = config['recentFirst'];
  if (v is bool) return v;
  return v == null;
}

String _ym(int year, int month) =>
    '$year-${month.toString().padLeft(2, '0')}';

/// أشهرُ `back` ماضيةً والحاليُّ و`forward` قادمةً بصيغةِ `YYYY-MM`.
/// (تبدأ من الأحدث: الأهمُّ يُطلَب أوّلاً.)
List<String> recentBootstrapMonths(
  DateTime now, {
  int back = 2,
  int forward = 0,
}) {
  final out = <String>[];
  for (var d = forward; d >= -back; d--) {
    var y = now.year;
    var m = now.month + d;
    while (m < 1) {
      m += 12;
      y--;
    }
    while (m > 12) {
      m -= 12;
      y++;
    }
    out.add(_ym(y, m));
  }
  return out;
}

/// خطّةُ التمهيد: (كيان، شهر) — الأحدثُ أوّلاً.
List<(String entity, String month)> recentBootstrapPlan({DateTime? now}) {
  final t = now ?? DateTime.now();
  final plan = <(String entity, String month)>[];
  final hist = recentBootstrapMonths(t, back: retainedPreviousMonths);
  for (final e in recentHistoryEntities) {
    for (final m in hist) {
      plan.add((e, m));
    }
  }
  final appt = recentBootstrapMonths(t, back: 1, forward: 3);
  for (final e in recentAppointmentEntities) {
    for (final m in appt) {
      plan.add((e, m));
    }
  }
  return plan;
}

/// يجلب الأشهرَ الأخيرةَ ويدمجها. يعيد عددَ ما دُمج.
///
/// **لا يرمي أبداً** — أيُّ عطلٍ (نقلٍ أو دمجٍ أو قراءةِ وسم) يعني التخطّي
/// (`0`)، والسحبُ العاديُّ يبقى المسؤولَ عن الاكتمال.
/// ميزانيةُ [timeBudget] تشمل انتظار الشبكة والدمج وتسليم حلقة الأحداث؛ عند
/// نفادها تعود الدورة إلى عملها المعتاد دون وسم اكتمال أو دمج ردود متأخرة.
Future<int> runRecentBootstrap(
  SyncContext ctx, {
  DateTime? now,
  int limit = 5000,
  Duration timeBudget = const Duration(seconds: 30),
}) async {
  final watch = Stopwatch()..start();
  Duration remaining() => timeBudget - watch.elapsed;
  bool expired() => remaining() <= Duration.zero;
  try {
    if (getMetaValue(ctx.db, recentBootKey) != null) return 0;
  } catch (_) {
    return 0;
  }
  try {
    if (getMetaValue(ctx.db, cursorKey) != null) return 0;
  } catch (_) {
    return 0;
  }
  // مفتاحُ الطوارئ — يُقرأ فقط هنا (مرّةٌ للجهاز)، لا في كلِّ دورة.
  try {
    if (!recentFirstEnabled(ctx.repos.settings.assembledConfig())) return 0;
  } catch (_) {
    return 0;
  }
  final t = ctx.transport;
  if (t is! MonthFetchTransport) return 0;
  bool canFetch() {
    if (ctx.isStaleEpoch || expired()) return false;
    try {
      return ctx.isOnline();
    } catch (_) {
      return false;
    }
  }
  if (!canFetch()) return 0;
  final fetch = t as MonthFetchTransport;
  final plan = recentBootstrapPlan(now: now);
  var degraded = false;
  Future<List<PullRow>> fetchMonth((String, String) entry) async {
    try {
      return await fetch.fetchEntityMonth(entry.$1, entry.$2, limit: limit);
    } catch (_) {
      degraded = true;
      return const <PullRow>[];
    }
  }

  // طلبان فقط قيد الانتظار: لا نُغرق Supabase بعشرين طلباً عند الإقلاع،
  // ولا نحتفظ بجميع الأشهر في الذاكرة قبل دمج أول ردّ. الدمج بترتيب الخطة
  // ومتسلسل على SQLite؛ أخطاء الطلبات المنتظرة ممسوكة حتى إن تقاعد السياق.
  final pending = <Future<List<PullRow>>>[];
  var next = 0;
  void fillPending() {
    while (pending.length < 2 && next < plan.length && canFetch()) {
      pending.add(fetchMonth(plan[next++]));
    }
  }

  fillPending();
  var merged = 0;
  while (pending.isNotEmpty) {
    if (expired()) return merged;
    List<PullRow> rows;
    try {
      rows = await pending.removeAt(0).timeout(remaining());
    } on TimeoutException {
      return merged;
    }
    if (ctx.isStaleEpoch || expired()) return merged;
    // ننتظر اكتمال كل دفعة ولا نهجر Future دمج قد يكتب بعد رجوع الدالة.
    // الفحص بين الدفعات يحسب وقت SQLite وتسليم الأحداث ضمن الميزانية أيضاً.
    for (var start = 0; start < rows.length; start += kSyncMergeBatchSize) {
      if (ctx.isStaleEpoch || expired()) return merged;
      final end = start + kSyncMergeBatchSize;
      try {
        merged += await mergePageInBatches(ctx,
            rows.sublist(start, end > rows.length ? rows.length : end));
      } catch (_) {
        degraded = true;
      }
    }
    if (!canFetch()) return merged;
    fillPending();
  }
  // الوسمُ بإثباتِ وصولٍ فقط (انظر أعلى الملف) — وبلا تدهور.
  if (merged > 0 && !degraded && !ctx.isStaleEpoch) {
    try {
      setMetaValue(ctx.db, recentBootKey, '1');
    } catch (_) {
      /* وسمٌ ضائعٌ يُعاد التمهيدُ — مُحايدُ التكرار يحمي */
    }
  }
  return merged;
}

/// م474-ذيل — **أحدثُ الإدخالاتِ أوّلاً** (مرّةٌ واحدةٌ للجهاز).
///
/// ## لماذا الذيلُ بعد الأشهر
/// تمهيدُ م473 يجلب حسب **تاريخِ السجلّ** — فسجلٌّ قديمُ التاريخِ حديثُ
/// الإدخالِ (مريضٌ قديمٌ عولج اليومَ، دينٌ قديمٌ سُدّد اليومَ) يبقى في دفعةٍ
/// قديمةٍ ولا يظهر في «سجلِّ إدخالِ اليوم» إلا بعد سحبِ التاريخِ كلِّه.
/// والذيلُ يجلب حسب **الإدخالِ** (`txid` تنازلياً — رتبةُ الوصولِ إلى
/// الخادم): أيُّ صفٍّ دخل اليومَ — ولو تاريخُه 2019 — يصل فوراً.
///
/// ## والفروقُ عن الشهريِّ مقصودة
/// • **بلا شرطِ غيابِ المؤشّر**: الذيلُ ينفع أيَّ جهازٍ (حتى هاتفِ المالكِ
///   القائمِ بذاته) — دمجٌ مُحايدُ التكرارِ لا يمسّ المؤشّرَ أصلاً، فشرطُ
///   «لم يسحب قطّ» لا معنى له هنا.
/// • وسمٌ مستقلٌّ (`tailBootKey`) + مفتاحٌ مستقلٌّ (`tailBoot`) + علمٌ
///   مستقلٌّ (`tailBoot`) — إطفاءُ أيِّ طبقةٍ يُسكت الذيلَ وحده ويُبقي
///   الشهريةَ والخلفيةَ كما هما.
/// • **لا يرمي أبداً** كأخيه: أيُّ عطلٍ تخطٍّ (`0`).
Future<int> runTailBootstrap(
  SyncContext ctx, {
  int count = 1500,
}) async {
  try {
    if (getMetaValue(ctx.db, tailBootKey) != null) return 0;
  } catch (_) {
    return 0;
  }
  try {
    if (!isTailBootEnabled()) return 0;
    if (!tailBootEnabled(ctx.repos.settings.assembledConfig())) return 0;
  } catch (_) {
    return 0;
  }
  final t = ctx.transport;
  if (t is! TailFetchTransport) return 0;
  try {
    if (!ctx.isOnline()) return 0;
  } catch (_) {
    return 0;
  }
  List<PullRow> rows;
  try {
    if (ctx.isStaleEpoch) return 0;
    if (t is StartupImageTransport) {
      final owner = ctx.db.ownerClause();
      final logo = ctx.db.queryFirst(
        'SELECT _hlc FROM settings WHERE id = ? AND _dirty=0 AND _deleted=0 '
        'AND value IS NOT NULL${owner.sql}', [kLogoLeafKey, ...owner.params]);
      rows = await (t as StartupImageTransport).pullTail(
        count: count, knownLogoHlc: logo?['_hlc'] as String?);
    } else {
      rows = await (t as TailFetchTransport).pullTail(count: count);
    }
  } catch (_) {
    return 0;
  }
  if (ctx.isStaleEpoch || rows.isEmpty) return 0;
  var merged = 0;
  try {
    merged = await mergePageInBatches(ctx, rows);
  } catch (_) {
    return 0;
  }
  // الوسمُ بإثباتِ وصولٍ فقط — كالشهريةِ حرفياً.
  if (merged > 0 && !ctx.isStaleEpoch) {
    try {
      setMetaValue(ctx.db, tailBootKey, '1');
    } catch (_) {
      /* وسمٌ ضائعٌ يُعاد التمهيدُ — مُحايدُ التكرار يحمي */
    }
  }
  return merged;
}
