/// م473-أحدث — **الأشهرُ الأخيرةُ أولاً**: التمهيدُ بالحديث قبل استنزافِ القديم.
///
/// ## البلاغ
/// التحميلُ على دفعاتٍ بعد الفتح صار أسرع، لكن السحبَ أقدمُ-أولاً إجبارياً
/// (الخادمُ `ORDER BY txid`، والمؤشرُ «كلُّ ما دونَه مطبَّق») ⇒ السجلاتُ
/// الحديثةُ (ملفاتُ مرضى · مواعيدُ · خزينة) لا تظهر إلا بعد تحميلِ كلِّ
/// البيانات. وقلبُ الترتيب في البروتوكول يكسر مؤشّرَ الاستئناف ويفقد صفوفاً.
///
/// ## الحلُّ من العميل وحده — بلا مساسٍ بالخادم ولا بالبروتوكول
/// قناةُ `fetch_entity_month` (تعريفُها الحيُّ: `payload->>'date' LIKE
/// 'YYYY-MM%' لأيِّ كيان) تجلب الأشهرَ الأخيرةَ أوّلاً، وتُدمَج بالمسار
/// نفسِه (`mergePage` — مُحايدُ التكرار عبر HLC)، والسحبُ العاديُّ يُكمل
/// القديمَ على دورات. فالمؤشرُ والاستئنافُ والنوافذُ **كما هي حرفياً** —
/// والشاشاتُ تفرز الأحدثَ أوّلاً أصلاً، فما إن تُدمَج الأشهرُ الأخيرةُ حتى
/// تظهر.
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

import 'context.dart' show SyncContext;
import 'db_sync.dart' show getMetaValue, setMetaValue;
import 'pull.dart' show cursorKey, mergePage;
import 'transport.dart' show MonthFetchTransport, PullRow;

/// وسمُ التمهيد في `meta` — وُجد ⇒ سكتَ للأبد.
const recentBootKey = 'sync.recent_boot.v1';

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
  final hist = recentBootstrapMonths(t, back: 2);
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
Future<int> runRecentBootstrap(
  SyncContext ctx, {
  DateTime? now,
  int limit = 5000,
}) async {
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
  try {
    if (!ctx.isOnline()) return 0;
  } catch (_) {
    return 0;
  }
  final fetch = t as MonthFetchTransport;
  final plan = recentBootstrapPlan(now: now);
  var degraded = false;
  // الجلبُ متوازٍ (شبكة)، والدمجُ متسلسلٌ بعده (قرص).
  final batches = await Future.wait(
    plan.map((e) async {
      try {
        return await fetch.fetchEntityMonth(e.$1, e.$2, limit: limit);
      } catch (_) {
        degraded = true;
        return const <PullRow>[];
      }
    }),
    eagerError: false,
  );
  var merged = 0;
  for (final rows in batches) {
    if (rows.isEmpty) continue;
    try {
      merged += mergePage(ctx, rows);
    } catch (_) {
      degraded = true;
    }
  }
  // الوسمُ بإثباتِ وصولٍ فقط (انظر أعلى الملف) — وبلا تدهور.
  if (merged > 0 && !degraded) {
    try {
      setMetaValue(ctx.db, recentBootKey, '1');
    } catch (_) {
      /* وسمٌ ضائعٌ يُعاد التمهيدُ — مُحايدُ التكرار يحمي */
    }
  }
  return merged;
}
