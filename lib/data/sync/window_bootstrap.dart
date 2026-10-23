/// S6 — **المزامنةُ الأولى السريعة** لجهازٍ جديد (`bootstrap_window`).
///
/// جهازٌ لم يسحب قط (لا مؤشّر) يطلب من الخادم **النافذة** فقط: آخر 6 أشهر
/// + الديون المفتوحة ومرتبطاتها + المواعيد (من اليوم−31 والمستقبل) + سجلّ
/// المرضى/الإعدادات/الموظفين، ثم يضبط مؤشّرَ السحب على `high_water` فيكمل
/// السحبُ العاديُّ من «الآن».
///
/// ## الأمان
/// * أيُّ شكٍّ ⇒ لا شيءَ يتغيّر ⇒ السحبُ الكاملُ كما كان:
///   العلمُ مطفأ · النقلُ لا يدعم · الدالةُ غائبة (تُوسَم «غيرُ مدعومة» للجلسة)
///   · فشلان سابقان · أيُّ استثناء.
/// * ذرّية: المؤشّرُ **لا يُكتب إلا بعد** دمجِ كلِّ الصفحات. الفشلُ في المنتصف
///   يترك المؤشّرَ فارغاً (الدمجُ مُحايدُ التكرار عبر HLC) فيُعاد التمهيدُ، وبعد
///   فشلين متتاليين يُترك للسحب الكامل.
/// * الأشهرُ الأقدم من النافذة تُوسَم «بعيدةً» في فهرس الإخلاء
///   (`clinical.evicted.v1`، لكلِّ كيانٍ ماليّ) **و** تُسجَّل عتبةُ النافذة
///   ([windowFloorKey]) التي تقرؤها التغطيةُ لما هو أقدم من نطاق الفهرس —
///   فلا يُعرض شهرٌ قديمٌ كأنه مكتمل (المؤشّرُ الموجب وحده كان يعني «تاريخٌ كامل»).
library;

import 'context.dart';
import 'db_sync.dart' show getMetaValue, setMetaValue;
import 'feature_flags.dart' show isFastFirstSyncEnabled;
import 'money_coverage.dart' show kMoneyEntities;
import 'pull.dart' show cursorKey, mergePage;
import 'space_maintenance.dart' show addEvictedIndexInTx;
import 'transport.dart'
    show
        BootstrapCursor,
        BootstrapWindowTransport,
        BootstrapWindowUnavailable;

/// عتبةُ النافذة `YYYY-MM`: أولُ شهرٍ محلّيٌّ كاملٌ. ما قبلها «بعيدٌ».
const windowFloorKey = 'sync.window.floor.v1';

/// عدّادُ فشل التمهيد المتتالي (يُمسح عند النجاح).
const fastBootFailKey = 'sync.fast_boot.fails';

/// كم شهراً قبل العتبة يُوسَم صراحةً في فهرس الإخلاء (ما أقدمُ فتغطّيه العتبة).
const int kWindowIndexMonths = 36;

const int kFastBootMaxFails = 2;
const int kFastBootMonths = 6;

final Expando<bool> _unsupported = Expando<bool>('fastBootUnsupported');

String _ym(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}';
String _ymd(DateTime d) => '${_ym(d)}-${d.day.toString().padLeft(2, '0')}';

/// أولُ يومٍ من الشهر قبل [months] شهراً.
DateTime windowSince(DateTime now, [int months = kFastBootMonths]) =>
    DateTime(now.year, now.month - months, 1);

/// أكبرُ حجمِ صفحةٍ يسمح به الخادم (0127: `least(..., 2000)`).
const int kBootstrapPageSize = 2000;

/// R4 — تقدّمُ التمهيد (للواجهة عبر حالة المحرّك).
/// [stage] 1 = الشهرُ الحاليّ + الديون/المواعيد/السجلّات، 2 = بقيّةُ الأشهر
/// في الخلفية. [coreReady] صحيحٌ بعد دمج المرحلة 1 (الشاشاتُ تُعرض).
/// [done] صحيحٌ بعد المرحلة 2 وكتابةِ المؤشّر.
typedef BootstrapProgress = ({
  int stage,
  int rows,
  int pages,
  int monthsDone,
  int monthsTotal,
  bool coreReady,
  bool done,
});

/// عددُ أشهر النافذة بما فيها الشهرُ الحاليّ.
int bootstrapMonthsTotal([int months = kFastBootMonths]) => months + 1;

/// المرحلةُ 2 تبدأ من المرحلة 3 (records) وتتخطّى 6 (المواعيد: غطّتها المرحلة 1
/// كاملةً) وتقف قبل 9 (الديون المفتوحة القديمة: مجموعةٌ جزئيّةٌ مما جلبته المرحلة 1).
int _stage2NextPhase(int p) => p == 6 ? 7 : p;

/// يشغّل التمهيد السريع على مرحلتين. يعيد عددَ الصفوف المدموجة، أو `null` إن لم
/// يُنفَّذ/فشل (والمنادي يكمل بالسحب الكامل العاديّ). لا يرمي أبداً.
///
/// المرحلة 1: `since` = أولُ الشهر الحاليّ (+ ديونٌ مفتوحةٌ قديمة ومرتبطاتها
/// كاملةً — العقدُ لا يسمح باستثنائها بثمنٍ زهيد؛ الصحّةُ أولاً). بعدها
/// [onProgress] بـ `coreReady`. المؤشّرُ **لا يُكتب**.
/// المرحلة 2: `since` = بدايةُ النافذة؛ المؤشّرُ = `high_water` **النداء الأول**.
Future<int?> runWindowBootstrap(
  SyncContext ctx, {
  DateTime? now,
  void Function(BootstrapProgress p)? onProgress,
}) async {
  try {
    if (!isFastFirstSyncEnabled()) return null;
    final t = ctx.transport;
    if (t is! BootstrapWindowTransport) return null;
    if (_unsupported[t] == true) return null;
    if (getMetaValue(ctx.db, cursorKey) != null &&
        '${getMetaValue(ctx.db, cursorKey)}'.isNotEmpty &&
        '${getMetaValue(ctx.db, cursorKey)}' != '0') {
      return null; // سحبٌ سابق — ليس جهازاً جديداً
    }
    final fails =
        int.tryParse('${getMetaValue(ctx.db, fastBootFailKey) ?? ''}') ?? 0;
    if (fails >= kFastBootMaxFails) return null;
    if (!ctx.isOnline()) return null;
    if (ctx.isStaleEpoch) return null;

    final n = now ?? DateTime.now();
    final since = windowSince(n);
    final apptSince = _ymd(n.subtract(const Duration(days: 31)));
    final sinceStr = _ymd(since);
    final coreSinceStr = _ymd(DateTime(n.year, n.month, 1));
    final total = bootstrapMonthsTotal();

    var merged = 0;
    var pages = 0;
    var monthsDone = 0;
    void report(int stage, {bool core = false, bool done = false}) {
      if (onProgress == null) return;
      try {
        onProgress((
          stage: stage,
          rows: merged,
          pages: pages,
          monthsDone: monthsDone,
          monthsTotal: total,
          coreReady: core,
          done: done,
        ));
      } catch (_) {}
    }

    BootstrapCursor? after;
    int? highWater;
    final bt = t as BootstrapWindowTransport;

    // ── المرحلة 1 ──
    report(1);
    for (var i = 0; i < 100000; i++) {
      final pg = await bt.bootstrapWindow(
        since: coreSinceStr,
        apptSince: apptSince,
        after: after,
        highWater: highWater,
        limit: kBootstrapPageSize,
      );
      highWater ??= pg.highWater;
      if (pg.rows.isNotEmpty) merged += mergePage(ctx, pg.rows);
      pages++;
      report(1);
      await Future<void>.delayed(Duration.zero); // أسلِم الخيطَ للواجهة
      if (pg.next == null) {
        after = null;
        break;
      }
      after = pg.next;
      if (i == 99999) throw StateError('bootstrap_window: page cap');
    }
    final hw = highWater;
    if (hw == null || hw <= 0) throw StateError('bootstrap_window: no high_water');
    monthsDone = 1;
    report(1, core: true);

    // ── المرحلة 2 (الأشهر المتبقّية) ──
    after = const BootstrapCursor(phase: 3);
    for (var i = 0; i < 100000; i++) {
      final pg = await bt.bootstrapWindow(
        since: sinceStr,
        apptSince: apptSince,
        after: after,
        highWater: hw,
        limit: kBootstrapPageSize,
      );
      if (pg.rows.isNotEmpty) merged += mergePage(ctx, pg.rows);
      pages++;
      final nx = pg.next;
      // الأشهرُ المنجزة: مؤشّرُ records (المرحلة 3) مرتّبٌ بالتاريخ تصاعدياً.
      if (nx != null && nx.phase == 3 && nx.a != null && nx.a!.length >= 7) {
        final y = int.tryParse(nx.a!.substring(0, 4));
        final m = int.tryParse(nx.a!.substring(5, 7));
        if (y != null && m != null) {
          final fromWin = (y - since.year) * 12 + (m - since.month);
          // تقريبٌ صادق: الأشهرُ المقطوعة من الأقدم = fromWin، + الحاليّ.
          monthsDone = (fromWin + 1).clamp(1, total - 1);
        }
      } else if (nx != null && nx.phase > 3) {
        monthsDone = total - 1; // الأشهرُ مدموجة؛ بقيت كياناتٌ أخرى
      }
      report(2, core: true);
      await Future<void>.delayed(Duration.zero);
      if (nx == null) break;
      final np = _stage2NextPhase(nx.phase);
      if (np >= 9) break;
      after = np == nx.phase ? nx : BootstrapCursor(phase: np);
      if (i == 99999) throw StateError('bootstrap_window: page cap');
    }

    // الأشهرُ البعيدة + العتبة + المؤشّر — معاً في معاملةٍ واحدة.
    final floor = _ym(since);
    final months = <String>[];
    for (var k = 1; k <= kWindowIndexMonths; k++) {
      months.add(_ym(DateTime(since.year, since.month - k, 1)));
    }
    ctx.db.transaction(() {
      addEvictedIndexInTx(ctx.db, [
        for (final e in kMoneyEntities)
          for (final m in months) (entity: e, month: m),
      ]);
      setMetaValue(ctx.db, windowFloorKey, floor);
      setMetaValue(ctx.db, fastBootFailKey, '0');
      setMetaValue(ctx.db, cursorKey, '$hw'); // الأخير: «كلُّ ما دونه مطبَّق»
    });
    monthsDone = total;
    report(2, core: true, done: true);
    return merged;
  } on BootstrapWindowUnavailable {
    try {
      _unsupported[ctx.transport] = true;
    } catch (_) {}
    return null;
  } catch (_) {
    try {
      final f =
          int.tryParse('${getMetaValue(ctx.db, fastBootFailKey) ?? ''}') ?? 0;
      setMetaValue(ctx.db, fastBootFailKey, '${f + 1}');
    } catch (_) {}
    return null;
  }
}
