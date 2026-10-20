/// م482 — تمهيدُ الجهازِ الجديدِ بالنافذةِ الساخنةِ.
///
/// الجهازُ الجديدُ لا يسحب تاريخَ 10 سنواتٍ أبداً — يسحب «الحاضرَ» فقط عبر
/// `pull_hot_window` (م481)، ثم يقصُّ نقطةَ بدايةِ السحبِ (`cursorKey`) على
/// العلامةِ المائيةِ.
///
/// القواعدُ (من الخطةِ):
/// - اخرج فوراً إذا: العلَمُ مطفأٌ، أو التمهيدُ تمَّ (`hotBootKey`)، أو النقلُ
///   لا يطبّق `HotWindowTransport`، أو الجهازُ غيرُ متصلٍ، أو `cursorKey != 0`
///   (جهازٌ قديمٌ — تعالجُه ق6).
/// - اقرأ العلامةَ **قبلَ** أيِّ سحبٍ.
/// - اسحب صفحاتٍ وادمج كلَّ صفحةٍ فوراً (لا تجمع في الذاكرةِ). احفظ موضعَ
///   الاستئنافِ بعدَ كلِّ صفحةٍ.
/// - بعدَ الاكتمالِ فقط: اكتب `cursorKey = w` و`hotBootKey` و`historyFloorKey`.
/// - عندَ الفشلِ: لا يُكتَب `cursorKey` ولا `hotBootKey`، والاستئنافُ يكمل.
library;

import 'context.dart';
import 'db_sync.dart' show getMetaValue, setMetaValue;
import 'feature_flags.dart' show hotWindowMonths;
import 'pull.dart'
    show cursorKey, mergePage, pullOnce, pullResumeKey;
import 'transport.dart' show HotWindowTransport;

/// مفتاحُ إتمامِ التمهيدِ الساخنِ.
///
/// م496 — صار **علامةَ اكتمالِ المرحلةِ ب** (بقيةُ الستة أشهرِ والمرجعية).
/// الاسمُ القديمُ محفوظٌ عمداً: أجهزةٌ سبقَ تمهيدُها تحملُ هذا المفتاحَ
/// بالفعل، فلو غيّرناه لأُعيد تمهيدُها كلِّها بلا سبب.
const hotBootKey = 'sync.hot_boot.v1';

/// م496 — علامةُ اكتمالِ المرحلةِ أ (آخرُ 30 يوماً + الديونُ المفتوحة).
///
/// لا تقرؤها بوابةُ الإقلاعِ كشرطِ فتحٍ — الواجهةُ تُفتح بوصولِ الإعداداتِ
/// كما في م472/P0 (أسرعُ)، وهذه العلامةُ تُثبّت أنّ الحاجزَ القصيرَ تمَّ
/// فلا يُعاد، ويقرؤها مؤشّرُ «تُحمَّل بقية البيانات» ليعرف أنّ ب لم تبدأ
/// بعد.
const hotBootAKey = 'sync.hot_boot.a.v1';

/// موضعُ استئنافِ المرحلةِ أ (منفصلٌ عن ب عمداً: لكلٍّ أفقُه ومساره).
const hotBootResumeAKey = 'sync.hot_boot.resume.a';

/// م496 — «بدأ التمهيدُ على هذا الجهاز».
///
/// يُميَّز به الجهازُ الجديدُ عن الجهازِ القديمِ (`cursorKey != 0` سابقاً على
/// وجودِ تاريخ) بعد أن صار السحبُ يتقدّمُ بين أ و ب. فبعد بدءِ أ لا قيمةَ
/// للمؤشّرِ في قرارِ التخطّي: التمهيدُ ملكُ هذا الجهازِ حتى تكتمل ب.
const hotBootStartedKey = 'sync.hot_boot.started';

/// مفتاحُ موضعِ الاستئنافِ (آخرُ صفحةٍ مدموجةٍ + العلامةُ).
const hotBootResumeKey = 'sync.hot_boot.resume';

/// مفتاحُ أرضيةِ التاريخِ (أقدمُ ما يملكُه الجهازُ).
const historyFloorKey = 'sync.history_floor';

/// سقفُ أمانٍ لعددِ الصفحاتِ.
const _maxPages = 2000;

/// حجمُ الصفحةِ.
const _pageLimit = 500;

/// م496 — أفقُ المرحلةِ أ = أفقُ ب نفسُه (يُحفظ ويُقرأ).
///
/// الوثيقةُ قالت «30 يوماً»، والعقدُ (0104 ونظيرُه المزيّف) **يقصُّ الأفقَ
/// إلى 3..24 شهراً**. والأهمُّ: لو اختلف أفقُ أ عن ب لوقع **فجوةُ صفوفٍ**
/// بين موضعِ استئنافِ أ (مقيّدٍ بأفقٍ أضيق) وبدايةِ ب — فالتوحيدُ شرطُ
/// سلامةٍ لا تحسين. تبديلُ الواجهةِ السريعِ يضمنُه صفحةُ السحبِ الأولى
/// (المرجعيةُ أقدمُ الصفوفِ عادةً) + ميزانيةُ الوقتِ أدناه.
const hotBootMonthsKey = 'sync.hot_boot.months';

/// م496 — ميزانيةُ المرحلةِ أ الزمنيّة (مللي ثانية).
///
/// الصفحةُ الأولى (نداءٌ واحد) تسبقها؛ فالسقفُ العمليُّ للفتح ≈ زمنُ نداءٍ
/// واحد + 1.8s < 3s. وما بقي يُكسَح في ب في الخلفية.
const hotWindowPhaseABudgetMs = 1800;

/// م482 — تمهيدُ النافذةِ الساخنةِ.
///
/// [enabled]: علَمُ `hotWindowEnabled` — مطفأٌ افتراضياً (سلوكُ م477).
/// تعيد عددَ الصفوفِ المدموجةِ، أو صفراً عندَ التخطي أو الفشلِ (لا ترمي).
///
/// م496 — هذه صارت **المرحلةَ ب** (بقيةُ الستة أشهرِ والمرجعية)، وتعمل
/// كاملةً بلا ميزانيةٍ زمنيّةٍ كما كانت؛ والحاجزُ القصيرُ هو
/// [runHotWindowBootstrapPhaseA].
Future<int> runHotWindowBootstrap(SyncContext ctx, {bool enabled = false}) async {
  if (!enabled) return 0;
  try {
    return await _run(ctx);
  } catch (_) {
    return 0;
  }
}

/// م496 — **المرحلةُ أ: الحاجزُ القصيرُ** — آخرُ 30 يوماً + الديونُ المفتوحة.
///
/// تعيدُ عددَ الصفوفِ المدموجةِ (0 = تخطٍّ/فشل)، ولا ترمي أبداً. تُستدعى من
/// دورةِ المزامنةِ **قبل السحب** كي لا يُحجبَ وصولُ الإعداداتِ (شرطُ فتحِ
/// الواجهةِ) خلفَ تمهيدٍ طويل.
///
/// 🔴 **وأ تمتدّ حتى نهاية الأفق أو الميزانية** — لا أفقاً أضيق: العقد
/// يقصّ الشهورَ إلى 3..24، والأهمُّ أنّ أفقاً مختلفاً عن ب يُنتج **فجوةَ
/// صفوفٍ** بين موضعِ استئنافِ أ وبدايةِ ب. فإن أتمّت أ الأفقَ كاملاً
/// (بياناتٌ صغيرة) فهي **ب نفسُها**: تُختم بالعلامةِ النهائيةِ ويرجع ب صفراً.
Future<int> runHotWindowBootstrapPhaseA(SyncContext ctx) async {
  try {
    return await _runPhaseA(ctx);
  } catch (_) {
    return 0;
  }
}

Future<int> _runPhaseA(SyncContext ctx) async {
  final db = ctx.db;
  final transport = ctx.transport;

  if (transport is! HotWindowTransport) return 0;
  if (!ctx.isOnline()) return 0;
  if ('${getMetaValue(db, hotBootKey) ?? ''}'.isNotEmpty) return 0; // ب تمّت
  if ('${getMetaValue(db, hotBootAKey) ?? ''}'.isNotEmpty) return 0; // أ تمّت
  final started =
      '${getMetaValue(db, hotBootStartedKey) ?? ''}'.isNotEmpty;
  final cursor = int.tryParse('${getMetaValue(db, cursorKey) ?? ''}') ?? 0;
  // جهازٌ قديمٌ (مؤشّرٌ موجودٌ قبل بدءِ التمهيد) — ق6.
  if (cursor != 0 && !started) return 0;
  if (!started) setMetaValue(db, hotBootStartedKey, '1');

  final t = transport as HotWindowTransport;
  final w = await t.hotWindowWatermark();

  // م496/أ-٠ — **صفحةُ سحبٍ واحدةٌ أوّلاً**: مرجعيةُ الحسابِ (والإعداداتُ
  // خاصّةً) أقدمُ صفوفِ الحسابِ عادةً ⇒ تصل في أوّلِ نداءٍ بدل أن تنتظرَ
  // كسحَ النافذةِ كلِّها (ترتيبُ 0104 على `(entity, id)` يضعُ settings بعد
  // المرضى والسجلات). وهي مقيّدةٌ بصفحةٍ واحدةٍ فالجهازُ الجديدُ لا يسحب
  // تاريخاً: ما بعدها يكفله ب.
  var merged = 0;
  if (!started) {
    try {
      final first = await pullOnce(ctx, budgetMs: 3000, maxPages: 1);
      merged += first.merged;
      if (!first.hasMore) {
        // الحسابُ صغيرٌ: الصفحةُ الأولى = الحسابُ كلُّه ⇒ لا كسحَ نافذةٍ
        // ثانٍ يعيد دمجَ ما دُمج. (وسحبٌ لاحقٌ من مؤشّرِ الصفحةِ لا يجد شيئاً.)
        final months0 = _monthsFromConfig(ctx);
        setMetaValue(db, hotBootMonthsKey, '$months0');
        setMetaValue(db, hotBootAKey, '1');
        _finish(ctx, w, months0);
        return merged;
      }
    } catch (_) {/* أفضل جهد — ب تكفل البقية */}
  }

  // الاستئنافُ من آخرِ موضعٍ للمرحلةِ أ (إن وُجد) — بنفسِ العلامة.
  String? afterEntity;
  String? afterId;
  final resume = '${getMetaValue(db, hotBootResumeAKey) ?? ''}';
  if (resume.isNotEmpty) {
    final parts = resume.split('|');
    if (parts.length == 3 && int.tryParse(parts[0]) == w) {
      afterEntity = parts[1].isEmpty ? null : parts[1];
      afterId = parts[2].isEmpty ? null : parts[2];
    }
  }

  // أفقٌ موحّدٌ يُحفظ لب: أولُ نداءٍ يقرأ الإعداداتِ المحليّةَ (قد تكونُ
  // وصلت للتوّ) والبقيةُ تستعملُ نفسَ القيمةِ حرفياً.
  final months = _monthsFromConfig(ctx);
  setMetaValue(db, hotBootMonthsKey, '$months');

  final deadline = DateTime.now().add(
    const Duration(milliseconds: hotWindowPhaseABudgetMs),
  );
  var pages = 0;
  var done = false;

  while (pages < _maxPages) {
    if (DateTime.now().isAfter(deadline)) break; // الميزانيةُ انتهت
    final rows = await t.pullHotWindow(
      months: months,
      afterEntity: afterEntity,
      afterId: afterId,
      limit: _pageLimit,
    );
    if (rows.isEmpty) {
      done = true;
      break;
    }
    merged += mergePage(ctx, rows);
    final last = rows.last;
    afterEntity = last.entity;
    afterId = last.id;
    setMetaValue(db, hotBootResumeAKey, '$w|$afterEntity|$afterId');
    pages++;
    if (rows.length < _pageLimit) {
      done = true;
      break;
    }
  }

  if (done) {
    setMetaValue(db, hotBootAKey, '1');
    setMetaValue(db, hotBootResumeAKey, '');
    // أتمّت الأفقَ ⇒ هي ب: الختمُ النهائيُّ هنا لا في نداءٍ ثانٍ يعيد الكسح.
    _finish(ctx, w, months);
  }
  return merged;
}

/// الختمُ النهائيُّ بعدَ كسحِ الأفقِ كاملاً (تناديه أ عند إتمامها وب عندها).
///
/// لا يُرجِع مؤشّرَ السحبِ للخلف: `pullOnce` قد يكونُ تقدّمَ (صفحةُ الحاجزِ
/// تُسبقُ ب) فيُكتبُ المؤشّرُ فقط إن كان صفراً — أي حين يكونُ التمهيدُ مالكَه.
void _finish(SyncContext ctx, int w, int months) {
  final db = ctx.db;
  final cutoff = DateTime.now().subtract(Duration(days: months * 30));
  final cutoffStr =
      '${cutoff.year}-${cutoff.month.toString().padLeft(2, '0')}-01';
  final curNow = int.tryParse('${getMetaValue(db, cursorKey) ?? ''}') ?? 0;
  if (curNow == 0) setMetaValue(db, cursorKey, '$w');
  setMetaValue(db, hotBootKey, '1');
  setMetaValue(db, historyFloorKey, cutoffStr);
  setMetaValue(db, hotBootResumeKey, '');
  setMetaValue(db, pullResumeKey, '');
  setMetaValue(db, hotBootResumeAKey, '');
  setMetaValue(db, hotBootMonthsKey, '');
}

/// أفقُ النافذةِ من إعداداتِ الحسابِ الحيّة (م478-ب) — مقصوصاً 3..24 داخل
/// [hotWindowMonths]. مشتركٌ بين أ وب كي لا يختلفا.
int _monthsFromConfig(SyncContext ctx) {
  Map<String, Object?> cfg = const {};
  try {
    final v = ctx.repos.settings.get('app.config');
    if (v is Map) cfg = Map<String, Object?>.from(v);
  } catch (_) {/* أفضل جهد — الثابتُ الافتراضيُّ داخل hotWindowMonths */}
  return hotWindowMonths(cfg);
}

Future<int> _run(SyncContext ctx) async {
  final db = ctx.db;
  final transport = ctx.transport;

  // 1. شروطُ الخروجِ الفوريِّ.
  if (transport is! HotWindowTransport) return 0;
  if (!ctx.isOnline()) return 0;
  if ('${getMetaValue(db, hotBootKey) ?? ''}'.isNotEmpty) return 0;

  final aDone = '${getMetaValue(db, hotBootAKey) ?? ''}'.isNotEmpty;
  final started = '${getMetaValue(db, hotBootStartedKey) ?? ''}'.isNotEmpty;
  final cursor = int.tryParse('${getMetaValue(db, cursorKey) ?? ''}') ?? 0;
  // جهازٌ قديمٌ لم يبدأ عليه تمهيدٌ قطُّ (ق6). أمّا جهازٌ بدأ عليه أ أو
  // تقدّم مؤشّرُه بسحبٍ بين أ و ب فهو ملكُ التمهيدِ حتى تكتمل ب.
  if (cursor != 0 && !aDone && !started) return 0;
  if (!started) setMetaValue(db, hotBootStartedKey, '1');

  final t = transport as HotWindowTransport;

  // 2. العلامةُ المائيةُ **قبلَ** أيِّ سحبٍ.
  final w = await t.hotWindowWatermark();

  // 3. الاستئنافُ من آخرِ موضعٍ (إن وُجد).
  //
  // م496 — موضعُ أ المعلَّقُ يُورَّث لب أوّلاً (أفقُهما موحّدٌ بنصِّ العقد
  // أعلاه)، فلا يُعاد كسحُ ما دمجته أ. ثم موضعُ ب نفسِه لاستئنافِ انقطاعٍ
  // سابق. علامةٌ مختلفةٌ (لقطةٌ جديدة) ⇒ من الصفر.
  String? afterEntity;
  String? afterId;
  for (final key in const [hotBootResumeAKey, hotBootResumeKey]) {
    final resume = '${getMetaValue(db, key) ?? ''}';
    if (resume.isEmpty) continue;
    final parts = resume.split('|');
    if (parts.length != 3) continue;
    final resumeW = int.tryParse(parts[0]) ?? -1;
    if (resumeW == w) {
      afterEntity = parts[1].isEmpty ? null : parts[1];
      afterId = parts[2].isEmpty ? null : parts[2];
      break;
    }
  }

  // م496 — أفقُ ب = الأفقُ الذي بدأت به أ حرفياً (فإن اختلفا وقعت فجوةٌ
  // بين موضعِ استئنافِ أ وبدايةِ ب). ونداءٌ مباشرٌ بلا أ يقرأ الإعدادات.
  final storedMonths =
      int.tryParse('${getMetaValue(db, hotBootMonthsKey) ?? ''}');
  final months = storedMonths ?? _monthsFromConfig(ctx);

  var merged = 0;
  var pages = 0;

  while (pages < _maxPages) {
    final rows = await t.pullHotWindow(
      months: months,
      afterEntity: afterEntity,
      afterId: afterId,
      limit: _pageLimit,
    );
    if (rows.isEmpty) break;

    // ادمج فوراً — لا تجمع في الذاكرةِ.
    merged += mergePage(ctx, rows);

    // احفظ موضعَ الاستئنافِ (مع العلامةِ نفسِها).
    final last = rows.last;
    afterEntity = last.entity;
    afterId = last.id;
    setMetaValue(db, hotBootResumeKey, '$w|$afterEntity|$afterId');

    pages++;
    if (rows.length < _pageLimit) break; // الصفحةُ الأخيرةُ.
  }

  // 4. بعدَ الاكتمالِ الناجحِ فقط.
  _finish(ctx, w, months);

  return merged;
}
