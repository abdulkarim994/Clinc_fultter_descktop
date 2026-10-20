/// ============================================================================
///  Delta Sync Engine — literal port of sync/engine.js (behind SYNC_V2)
/// ============================================================================
///
///  Single-flight, push-then-pull reconciler: the local DB is authoritative;
///  the network is a background reconciler. Preserved semantics:
///   - single-flight guard: callers arriving mid-cycle AWAIT the in-flight
///     cycle (no phantom "check connection" failures)
///   - forced (user) sync bypasses backoff and re-runs after a ride-along
///   - exponential backoff (cap 5 min) on failure; rows never dropped
///   - hard per-cycle timeout so a hung RPC can never wedge a cycle open
///   - adaptive background poll: fast while active, relaxing when idle
///   - backlog drain: a capped push batch immediately kicks another cycle
library;

import 'dart:async';
import 'dart:math';

import '../db/local_db.dart' show Row;
import '../db/local_tiers.dart' show kTieredTables;
import 'context.dart';
import 'db_sync.dart';
import 'feature_flags.dart';
import 'pull.dart';
import 'push.dart';
import 'active_bootstrap.dart' show runActiveBootstrap;
import 'hot_window_bootstrap.dart'
    show runHotWindowBootstrap, runHotWindowBootstrapPhaseA;
import 'server_search.dart' show ServerSearchPage, fetchServerSearchPage;
import 'recent_bootstrap.dart' show runRecentBootstrap, runTailBootstrap;
import 'tier_lifecycle.dart'
    show existingTierRowIds, markRangeFetchedTier;
import 'transport.dart'
    show
        ColdPatientReadTransport,
        EntityRangeFetchTransport,
        MonthFetchTransport,
        PullRow;

const timerMs = 30 * 1000;
const idlePollMaxMs = 5 * 60 * 1000;
const kickDebounceMs = 600;
const backoffBase = 2 * 1000;
const backoffCap = 5 * 60 * 1000;
const lastSyncKey = 'sync.lastSyncTs';
const cycleTimeoutMs = 20 * 1000;

/// م472-بطء — سقفُ عمل السحب في الدورة الواحدة: نُسلّم الخيط بسرعة (يُرسم
/// الإطار) ثم نُكمل من نفس العلامة. كلاهما صغيرٌ عمداً كي لا تُشبَع الواجهة.
const int pullBudgetMs = 4000; // 4 ثوانٍ كحدٍّ أعلى لعمل السحب في الدورة
const int pullMaxPagesPerCycle = 8; // 8×500 = 4000 صفّاً كحدٍّ أعلى للدورة

/// نتيجةُ صفحةِ جلبِ نطاقٍ (م493/م498): عددُ المدمَج، وهل بقيَ ما يُجلب،
/// وموضعُ الاستئناف `(date,id)` لزرِّ «جلب المزيد».
class RangeFetchBatch {
  const RangeFetchBatch({
    required this.merged,
    required this.hasMore,
    this.afterDate,
    this.afterId,
  });

  final int merged;
  final bool hasMore;
  final String? afterDate;
  final String? afterId;
}

class CycleResult {
  const CycleResult({
    required this.ok,
    required this.status,
    required this.pushed,
    required this.merged,
  });

  final bool ok;

  /// ok | offline | error | backoff | disabled
  final String status;
  final int pushed;
  final int merged;
}

class EngineStatus {
  const EngineStatus({
    required this.online,
    required this.pending,
    required this.quarantined,
    this.lastSyncTs,
    this.phase,
    this.reason,
    this.pushed,
    this.merged,
    this.cursor,
    this.syncedTotal,
  });

  final bool online;
  final int pending;
  final int quarantined;
  final int? lastSyncTs;
  final String? phase;
  final String? reason;
  final int? pushed;
  final int? merged;
  final int? cursor;

  /// م472/P0 — مجموعُ ما دُمج منذ بدء المحرّك (تراكميّ عبر الدورات).
  /// وهو مادةُ مؤشّر التقدّم في الواجهة («تم تحميل N صفاً»): ينمو مع العمل
  /// الحقيقيّ لا مع الزمن، ويُصفَّر بإعادة تشغيل المحرّك. لا يُستعمل لأيِّ
  /// قرارِ مزامنة (المؤشّرُ الدائمُ `cursor` وحده).
  final int? syncedTotal;
}

/// م475/و-3 — مفاتيحُ الملفات القديمة الجارية الآن (للمؤشّر وعدم التكرار).
final Set<String> coldHistoryInFlight = <String>{};

/// بادئةُ وسم آخر جلبٍ لملف مريض في `meta`، ونافذةُ صلاحيته (ساعة).
const coldHistMetaPrefix = 'cold_hist.';
const coldHistTtlMs = 60 * 60 * 1000;

class SyncEngine {
  SyncEngine(this.ctx, {int? pollBaseMs, int Function()? idleCapMs})
      : _pollBase = pollBaseMs ?? timerMs,
        _idleCapMs = idleCapMs ?? (() => idlePollMaxMs);

  final SyncContext ctx;

  /// قاعدة الاستطلاع الدوري — أصل المحرك (timerMs = ٣٠ث): الإيقاع السريع
  /// أثناء النشاط. م54 — كانت تُحقن بإعداد «فاصل المزامنة» (syncMin
  /// بالدقائق، أرضية ٥) فانقلب التصميم رأساً على عقب: «الإيقاع السريع»
  /// صار ٥–٣٠ دقيقة، والجهاز المستقبِل لا يرى معالجة أُضيفت على الجهاز
  /// الآخر إلا بعد دقائق طويلة. syncMin يُحقن الآن سقفاً للخمول عبر
  /// [_idleCapMs] (انظر أدناه) فيبقى للمستخدم التحكم بأقصى فاصل.
  final int _pollBase;

  /// م54 — سقف تراخي الاستطلاع عند الخمول: دالة تُقرأ عند كل نبضة
  /// (فيسري تغيير الإعداد حياً بلا إعادة تشغيل). الافتراضي سقف الأصل
  /// (idlePollMaxMs = ٥ دقائق)، والموفر يمررها قارئةً syncMin.
  final int Function() _idleCapMs;

  /// م54 — مقرآن تشخيصيان (للاختبارات): يثبّتان أن القاعدة عادت لأصل
  /// المحرك (٣٠ث) وأن سقف الخمول يُقرأ حياً من الإعدادات.
  int get debugPollBaseMs => _pollBase;
  int get debugIdleCapMs => _idleCapMs();

  bool _started = false;
  bool _running = false;
  Future<CycleResult>? _runningFuture;
  Timer? _timer;
  Timer? _kickT;
  int _backoffUntil = 0;
  int _cycleRetries = 0;
  // م472/P0 — مجموعُ ما دُمج منذ بدء المحرّك (تراكميّ). مادةُ مؤشّر التقدّم
  // في الواجهة. لا يُستعمل لأيِّ قرارِ مزامنة.
  int _syncedTotal = 0;
  late int _pollDelay = _pollBase;
  final _rand = Random();

  // ── Event buses (JS listener-set twins) ───────────────────────────────────
  final List<void Function(String entity)> changeListeners = [];
  final List<void Function(EngineStatus s)> statusListeners = [];
  final List<void Function(({int merged, String reason}) info)>
      projectionListeners = [];

  /// م195 — خطافُ نهاية الدورة: يناديه المضيف لفحصٍ دوريٍّ خفيف (تحقق
  /// ترخيص) فيلتقط تغييرَ الخطة من اللوحة والتطبيقُ مفتوح. null = صمت.
  Future<void> Function()? onCycleComplete;

  /// م193 — خطاف رفض القراءة-فقط: يُستدعى بعدد العمليات المحجورة كي يعيد
  /// المضيف تحققَ الترخيص (تلوين الواجهة فوراً) ويُعلم المستخدم. null = صمت.
  Future<void> Function(int count)? onReadonlyRejected;

  void emitChanged(String entity) {
    for (final cb in changeListeners) {
      try {
        cb(entity);
      } catch (_) {/* ignore */}
    }
    if (isSyncV2Enabled()) kickSync();
  }

  void _emitStatus(EngineStatus s) {
    for (final cb in statusListeners) {
      try {
        cb(s);
      } catch (_) {/* ignore */}
    }
  }

  void _notifyProjection(({int merged, String reason}) info) {
    for (final cb in projectionListeners) {
      try {
        cb(info);
      } catch (_) {/* ignore */}
    }
  }

  int _nextBackoff() {
    final base =
        min(backoffBase * pow(2, _cycleRetries).toInt(), backoffCap);
    return base + _rand.nextInt(1000);
  }

  EngineStatus _buildCounts({
    String? phase,
    String? reason,
    int? pushed,
    int? merged,
    int? cursor,
    int? syncedTotal,
  }) {
    var pending = 0;
    var quarantined = 0;
    int? lastSyncTs;
    try {
      pending = getPendingCount(ctx);
    } catch (_) {/* ignore */}
    try {
      quarantined = getQuarantinedCount(ctx);
    } catch (_) {/* ignore */}
    try {
      final v = num.tryParse('${getMetaValue(ctx.db, lastSyncKey) ?? ''}');
      lastSyncTs = (v != null && v > 0) ? v.toInt() : null;
    } catch (_) {/* ignore */}
    return EngineStatus(
      online: ctx.isOnline(),
      pending: pending,
      quarantined: quarantined,
      lastSyncTs: lastSyncTs,
      phase: phase,
      reason: reason,
      pushed: pushed,
      merged: merged,
      cursor: cursor,
      syncedTotal: syncedTotal,
    );
  }

  /// Bound a future so a hung transport can never wedge a cycle open.
  Future<T> _withTimeout<T>(Future<T> f, int ms, String label) =>
      f.timeout(Duration(milliseconds: ms),
          onTimeout: () => throw TimeoutException('$label timed out'));

  /// Run one push-then-pull cycle. Single-flight; explicit status on no-op.
  Future<CycleResult> runCycle(String reason, {bool force = false}) async {
    if (!isSyncV2Enabled()) {
      return const CycleResult(
          ok: false, status: 'disabled', pushed: 0, merged: 0);
    }
    // Coalesce with the in-flight cycle. EXCEPTION: a forced sync awaits it
    // then runs a fresh cycle so the newest edits push and newest rows pull.
    if (_running && _runningFuture != null) {
      if (!force) return _runningFuture!;
      try {
        await _runningFuture;
      } catch (_) {/* fall through to a fresh forced cycle */}
    }
    if (!ctx.isOnline()) {
      return const CycleResult(
          ok: false, status: 'offline', pushed: 0, merged: 0);
    }
    // Forced sync bypasses the backoff gate (explicit "try now").
    if (!force && DateTime.now().millisecondsSinceEpoch < _backoffUntil) {
      return const CycleResult(
          ok: false, status: 'backoff', pushed: 0, merged: 0);
    }

    _running = true;
    _runningFuture = _runCycleInner(reason);
    try {
      return await _runningFuture!;
    } finally {
      _running = false;
      _runningFuture = null;
    }
  }

  /// Never rejects: errors are caught and reported as status 'error'.
  Future<CycleResult> _runCycleInner(String reason) async {
    _emitStatus(_buildCounts(phase: 'start', reason: reason));

    var pushed = 0;
    var merged = 0;
    var ok = true;
    var drainMore = false;
    try {
      // م18/2 — عزل «أول مزامنة على جهاز فارغ»: جهاز لم يسحب قط (لا مؤشر
      // بعد) يسحب أولاً قبل أول دفع. التوأم الدلالي لملء loadAfterSync عند
      // الدخول في الأصل: حالة الحساب تصل محلياً وتُدمج (بنيوياً للإعدادات)
      // قبل أن يسافر أي صف محلي، فلا يسبق دفعُ config شبه فارغ بساعة أحدث
      // إعداداتِ الحساب على الخادم فيمسح خطط العلاج وقوائم العيادات.
      // بعد نجاح أول سحب يتقدم المؤشر فتعود الدورة push→pull حرفياً.
      // v31 — **سحب ثم دفع** (كان دفعاً ثم سحباً): الخادم يحسم الصف كاملاً
      // بالدفعة الأخيرة، فمن يدفع أولاً كان يفقد تعديله إذا دفع الآخر
      // لقطةً أقدم بعده. بالسحب أولاً يُدمج ما على الخادم حقلاً بحقل في
      // صفنا المحلي، ثم نَدفع **النتيجة المدموجة** — فلا يُمسح عمل أحد.
      // م475 — المرضى النشطون أولاً (مرّةً للجهاز): قبل السحب الكامل كي
      // تظهر قائمتهم فوراً. المؤشّرُ لا يُمسّ — السحبُ العاديُّ يكمل بعده.
      // لا يرمي أبداً (أفضلُ جهد).
      // م482 — النافذةُ الساخنةُ بدلاً منه إن كان العلَمُ مفعّلاً.
      // (العلَمُ مطفأٌ افتراضياً ⇒ سلوكُ م477 حرفياً حتى التفعيلِ.)
      // م487 — مفعَّلٌ افتراضياً؛ الإعدادُ الصريحُ `false` مخرجُ طوارئ.
      // (محروسٌ هنا كي لا يُسقط فشلُ قراءةِ الإعداداتِ الدورةَ كلَّها.)
      var hwOn = false;
      try {
        final cfg = ctx.repos.settings.get('app.config');
        hwOn =
            hotWindowEnabled(cfg is Map ? Map<String, Object?>.from(cfg) : null);
      } catch (_) {
        hwOn = false;
      }
      try {
        // م482/م475 — النافذةُ الساخنةُ **بديلٌ** لا مقدّمة: متى كان العلمُ
        // مفعَّلاً فالتمهيدُ النشطُ لا يُشغَّل إطلاقاً (وإلا أُعيد دمجُ صفوفه
        // في كلِّ دورةٍ بصمت — «وميضُ عدّادات» بلا دمجٍ جديد).
        final int ab;
        if (hwOn) {
          // م496 — الحاجزُ القصيرُ أوّلاً (صفحةُ سحبٍ أولى للمرجعيةِ
          // والإعدادات + بادئةُ النافذةِ بميزانيةٍ زمنيّة): ثم يمرّ السحبُ
          // وتُفتح الواجهةُ ≤ 3s، وبقيةُ النافذةِ (ب) تُكسَح في الخلفية.
          ab = await runHotWindowBootstrapPhaseA(ctx);
        } else {
          ab = await runActiveBootstrap(ctx);
        }
        if (ab > 0) {
          merged += ab;
          _syncedTotal += ab;
        }
      } catch (_) {/* تخطٍّ — السحبُ العاديُّ يغطّي */}
      // م496/ب — بقيةُ النافذةِ بعد الحاجز: تُشغَّل قبل السحبِ الرئيسيِّ
      // مباشرةً (الواجهةُ فُتحت سلفاً بإعداداتِ أ) فلا يتأخّر وصولُ الصفحةِ
      // الأولى خلف كسحِ التاريخِ كلِّه.
      // طورُ «backfill» يقود مؤشّرَ الهيدر الهادئ؛ وبلا رميٍ أبداً — فانقطاعٌ
      // هنا يترك موضعَ استئنافٍ وتُكمل الدورةُ التالية.
      if (hwOn) {
        _emitStatus(_buildCounts(phase: 'backfill', reason: reason));
        final bb = await runHotWindowBootstrap(ctx, enabled: true);
        if (bb > 0) {
          merged += bb;
          _syncedTotal += bb;
        }
      }
      final pl = await _withTimeout(
          pullOnce(ctx,
              budgetMs: pullBudgetMs, maxPages: pullMaxPagesPerCycle),
          cycleTimeoutMs,
          'pull');
      // م478-ب — تراكمٌ لا إحلال: تمهيدُ النافذةِ/النشطين سبق السحبَ وصفوفُه
      // اندمجت فعلاً، فمحوُها بـ`=` يُسقطها من عدّاد الدورةِ (وكان يخالفُ
      // العقدَ المجمَّد في حارسِ م478-ب).
      merged += pl.merged;
      // م472/P0 — تراكمٌ للعرض فقط (لا قرار). يُحفَظ بعد نجاح السحب.
      _syncedTotal += pl.merged;
      // م473-أحدث — الأشهرُ الأخيرةُ أوّلاً (مرّةٌ واحدةٌ للجهاز): بعد
      // السحب (فالإعداداتُ تصل أوّلاً وتفتح البوابة) وقبل الدفع (المدموجُ
      // نظيفٌ فلا يتأثّر). متسلسلٌ عمداً — لا كتابةَ متوازيةَ مع دمجِ
      // السحب. وفي العادةِ يُسكَت فوراً (وسمٌ أو مؤشّرٌ موجودان).
      // م474 — وقبلَ الأشهرِ الذيلُ (الأحدثُ إدخالاً أوّلاً لأيِّ تاريخ:
      // «سجلُّ إدخالِ اليوم» كاملاً فوراً، ومريضٌ قديمٌ عولج اليومَ حديثٌ).
      // 🔴 لا يعطّل الدورةَ أبداً: أفضلُ جهدٍ، والاكتمالُ للسحب العاديّ.
      try {
        final tb = await runTailBootstrap(ctx);
        if (tb > 0) {
          merged += tb;
          _syncedTotal += tb;
        }
        final rb = await runRecentBootstrap(ctx);
        if (rb > 0) {
          merged += rb;
          _syncedTotal += rb;
        }
      } catch (_) {
        /* تمهيدٌ فاشلٌ = سحبٌ عاديٌّ كما كان */
      }
      final pr =
          await _withTimeout(pushOnce(ctx), cycleTimeoutMs, 'push');
      pushed = pr.pushed;
      // م472-بطء — «بقيت صفوف» من السحب أيضاً ⇒ دورةٌ فورية تُكمل (فيبقى
      // التطبيق حيّاً: كلُّ دورةٍ مقنَّنةٌ تُسلّم الخيط).
      drainMore = pr.hasMore || pl.hasMore;
      // م193 — رفض الخادم عملياتِ عيادةٍ قراءة-فقط (تخبئة باردة التقطت
      // أوفلاين قبل وصول التخفيض): الشفاء الذاتي يعيد تحقق الترخيص.
      if (pr.rejectedReadonly > 0) {
        final hook = onReadonlyRejected;
        if (hook != null) {
          try {
            await hook(pr.rejectedReadonly);
          } catch (_) {/* أفضل جهد */}
        }
      }

      _cycleRetries = 0;
      _backoffUntil = 0;
      // م195 — فحصٌ دوريٌّ خفيف بعد دورةٍ ناجحة (المضيف يكبح تواتره).
      final tick = onCycleComplete;
      if (tick != null) {
        try {
          await tick();
        } catch (_) {/* أفضل جهد */}
      }
      setMetaValue(
          ctx.db, lastSyncKey, '${DateTime.now().millisecondsSinceEpoch}');
    } catch (_) {
      ok = false;
      _cycleRetries += 1;
      _backoffUntil = DateTime.now().millisecondsSinceEpoch + _nextBackoff();
    } finally {
      _emitStatus(_buildCounts(
        phase: ok ? 'complete' : 'error',
        reason: reason,
        pushed: pushed,
        merged: merged,
        syncedTotal: _syncedTotal,
      ));
    }
    // Reactive projection: a pull that merged rows must refresh the UI.
    //
    // م199 — الشرط كان `ok && merged > 0`، و`ok=false` يشمل **فشل الدفع
    // بعد سحبٍ ناجح**. فصفوفٌ اندمجت فعلاً (والدمج يُثبَّت لكل صفحةٍ على
    // حدة) لا تُبلَّغ للواجهة، ومخبأُ الإعدادات لا يُبطَل — فتقرأ البوابة
    // خريطةً فارغة وتحكم «حسابٌ جديد» على حسابٍ وصلت إعداداته إلى القاعدة
    // تحت أنفها (بلاغ المالك). الدمجُ حقيقةٌ حصلت: يُبلَّغ عنها كيفما
    // انتهت بقيةُ الدورة.
    if (merged > 0) _notifyProjection((merged: merged, reason: reason));
    // Backlog drain: the push batch was capped — kick another cycle now.
    if (ok && drainMore) kickSync(kickDebounceMs);
    // v28 — دورة أنتجت دمجاً وتركت صفوفاً غير مدفوعة (نتيجة الدمج نفسها
    // تُكتب محلياً بساعة جديدة): ادفعها **فوراً** بدل انتظار المؤقّت —
    // فيكفي ضغط «مزامنة» على الجهازين ليتطابقا بدل نصف دقيقة انتظار.
    if (ok && merged > 0 && !drainMore) {
      var pending = 0;
      try {
        pending = getPendingCount(ctx);
      } catch (_) {/* ignore */}
      if (pending > 0) kickSync(kickDebounceMs);
    }
    return CycleResult(
        ok: ok, status: ok ? 'ok' : 'error', pushed: pushed, merged: merged);
  }

  /// Debounced trigger (after local writes / `kickSync`).
  void kickSync([int delay = kickDebounceMs]) {
    if (!isSyncV2Enabled()) return;
    _pollDelay = _pollBase; // local activity → fast cadence
    _kickT?.cancel();
    _kickT = Timer(Duration(milliseconds: delay), () => runCycle('kick'));
  }

  void _schedulePoll(int delay) {
    _timer?.cancel();
    _timer = null;
    if (!_started) return;
    _timer = Timer(Duration(milliseconds: delay), _runPoll);
  }

  Future<void> _runPoll() async {
    _timer = null;
    if (!_started) return;
    if (ctx.isOnline()) {
      final r = await runCycle('timer');
      if (r.pushed > 0 || r.merged > 0) {
        _pollDelay = _pollBase;
      } else {
        // م54 — التراخي عند الخمول يتوقف عند سقف قابل للحقن (syncMin)،
        // ولا ينزل السقف تحت القاعدة مهما صغُر الإعداد.
        _pollDelay = min(_pollDelay * 2, max(_idleCapMs(), _pollBase));
      }
    }
    _schedulePoll(_pollDelay);
  }

  /// Start the engine (idempotent; no-op when SYNC_V2 is off). Also registers
  /// the LocalDb kick hook so repository writes trigger a debounced reconcile.
  void startEngine() {
    if (!isSyncV2Enabled() || _started) return;
    _started = true;
    ctx.db.setSyncKicker(kickSync);
    _pollDelay = _pollBase;
    _schedulePoll(_pollDelay);
    Timer(const Duration(milliseconds: 300), () => runCycle('start'));
  }

  /// Stop the engine and release timers (call on logout).
  void stopEngine() {
    _started = false;
    _running = false;
    _timer?.cancel();
    _timer = null;
    _kickT?.cancel();
    _backoffUntil = 0;
    _cycleRetries = 0;
    _pollDelay = _pollBase;
    ctx.db.setSyncKicker(null);
  }

  /// Force a reconcile now (user-initiated by default: bypasses backoff).
  Future<CycleResult> syncNow({bool force = true}) =>
      runCycle('manual', force: force);

  /// م474 — بحثٌ اسميٌّ بارد: مريضٌ قديمٌ لا يجدُه المحليُّ يُسأل عنه
  /// الخادمُ (`search_patients_by_name`) ويُدمَج بالمسار نفسِه — فيُفتَح
  /// ملفُّه بلا انتظارِ سحبِ التاريخ. يعيد الصفوفَ للعرضِ الفوريّ (والمدموجُ
  /// في القاعدة يُلتقط بإعادةِ القراءةِ المعتادة)، ويُبلَّغ الإسقاطُ
  /// فيُعاد بناءُ الشاشاتِ المفتوحة.
  ///
  /// ## البواباتُ (كلُّها أفضلُ جهدٍ تُعيد فراغاً)
  /// علمٌ (`coldNameSearch`) · استعلامٌ مُطبَّعٌ طولُه ≥ 2 (حرفٌ واحدٌ
  /// يطابق الآلافَ — حدُّ إساءةٍ لا تقييدَ وظيفة) · شبكةٌ · نقلٌ يدعم
  /// القناةَ. **ولا ترمي أبداً.**
  Future<List<Row>> searchColdPatientsNow(String query) async {
    try {
      if (!isColdNameSearchEnabled()) return const [];
      final q = query.trim();
      if (q.length < 2) return const [];
      if (!ctx.isOnline()) return const [];
      final t = ctx.transport;
      if (t is! ColdPatientReadTransport) return const [];
      final found =
          await (t as ColdPatientReadTransport).searchPatientsByName(q);
      if (found.isEmpty) return const [];
      var merged = 0;
      try {
        merged = mergePage(ctx, found);
      } catch (_) {/* دُمج ما دُمج */}
      if (merged > 0) _notifyProjection((merged: merged, reason: 'cold-search'));
      return [for (final PullRow sr in found) reconstruct(sr)];
    } catch (_) {
      return const [];
    }
  }

  /// م474 — ملفُّ مريضٍ كاملٌ عند الفتح (`fetch_patient_history`): كلُّ ما
  /// يرتبط بالمفتاحِ أو الاسمِ يُدمَج — فتظهر سجلاتُه وديونُه ومواعيدُه
  /// القديمةُ في ملفِّه بلا انتظارِ سحبِ التاريخ. يعيد عددَ ما دُمج.
  /// **لا يرمي أبداً.**
  Future<int> fetchPatientHistoryNow({String? key, String? name}) async {
    try {
      if (!isHistoryOnOpenEnabled()) return 0;
      if ((key ?? '').trim().isEmpty && (name ?? '').trim().isEmpty) {
        return 0;
      }
      if (!ctx.isOnline()) return 0;
      final t = ctx.transport;
      if (t is! ColdPatientReadTransport) return 0;
      final memKey = (key ?? '').trim().isNotEmpty ? key!.trim() : name!.trim();
      // م475/و-3 — لا جلبَ مزدوجاً لمريضٍ جارٍ، ولا إعادةَ جلبٍ ضمن نافذة
      // الصلاحية (تُخزَّن محلياً في meta بوسمِ الوقت، فتبقى دون اتصال).
      if (coldHistoryInFlight.contains(memKey)) return 0;
      if (_coldHistoryFresh(memKey)) return 0;
      coldHistoryInFlight.add(memKey);
      try {
        final found = await (t as ColdPatientReadTransport)
            .fetchPatientHistory(key: key, name: name);
        if (found.isEmpty) {
          _markColdHistory(memKey);
          return 0;
        }
        var merged = 0;
        try {
          merged = mergePage(ctx, found);
        } catch (_) {/* دُمج ما دُمج */}
        _markColdHistory(memKey);
        if (merged > 0) {
          _notifyProjection((merged: merged, reason: 'cold-history'));
        }
        return merged;
      } finally {
        coldHistoryInFlight.remove(memKey);
      }
    } catch (_) {
      return 0;
    }
  }

  /// م493 — جلبُ نطاقٍ تاريخيّ عند الطلب (الكشفُ/الخزينةُ/السدادات).
  /// يعيد عددَ ما دُمج فقط (توافقٌ قائم). **لا يرمي أبداً** ويعيد 0 عند عطل.
  Future<int> fetchRangeNow({
    required String entity,
    required String from,
    required String to,
    int pageLimit = 500,
    int maxPages = 16,
  }) async {
    final r = await fetchRangePage(
      entity: entity,
      from: from,
      to: to,
      pageLimit: pageLimit,
      maxPages: maxPages,
    );
    return r.merged;
  }

  /// م493/م498 — صفحةُ جلبٍ بنطاقٍ مع **موضعِ استئنافٍ** لزرِّ «جلب المزيد»
  /// (r4-2): يتوقف بسقفِ الصفحات ويُعيد `hasMore` وآخرَ `(date,id)`، فيكمل
  /// النداءُ التالي من حيث توقف بلا إعادةِ كسحٍ (محايدُ التكرارِ إن أُعيد).
  ///
  /// صفوفُ الجداولِ الموسومةِ تُوسم كطبقةِ كاش 2 (TTL 7 أيام، م498) — إلا
  /// الديونَ والتركيباتَ والمصروفاتَ فدائمة. **لا يرمي أبداً.**
  Future<RangeFetchBatch> fetchRangePage({
    required String entity,
    required String from,
    required String to,
    int pageLimit = 500,
    int maxPages = 16,
    String? afterDate,
    String? afterId,
  }) async {
    const none = RangeFetchBatch(merged: 0, hasMore: false);
    try {
      if (from.isEmpty || to.isEmpty) return none;
      if (!ctx.isOnline()) return none;
      final t = ctx.transport;
      if (t is! EntityRangeFetchTransport) return none;
      final rt = t as EntityRangeFetchTransport;
      final now = DateTime.now();
      var merged = 0;
      var hasMore = false;
      for (var page = 0; page < maxPages; page++) {
        final rows = await rt.fetchEntityRange(
          entity,
          from: from,
          to: to,
          afterDate: afterDate,
          afterId: afterId,
          limit: pageLimit,
        );
        if (rows.isEmpty) break;
        // م498 — كاشُ النطاق: نعرف الموجودَ **قبل** الدمج كي لا نخفضَ صفاً
        // ساخناً قائماً؛ الجديدُ فقط يُوسم طبقة 2 ليقصّه TTL (سجلات/أشعة/
        // مواعيد فقط؛ الماليةُ الدائمةُ خارج kTieredTables).
        if (kTieredTables.contains(entity)) {
          final ids = [for (final r in rows) r.id];
          final existing = existingTierRowIds(ctx.db, entity, ids);
          merged += mergePage(ctx, rows);
          markRangeFetchedTier(
            ctx.db,
            entity,
            ids.where((id) => !existing.contains(id)),
            now: now,
          );
        } else {
          merged += mergePage(ctx, rows);
        }
        final last = rows.last;
        afterDate = '${last.payload['date'] ?? ''}';
        afterId = last.id;
        if (rows.length < pageLimit) break;
        if (page == maxPages - 1) hasMore = true;
      }
      if (merged > 0) {
        _notifyProjection((merged: merged, reason: 'range-fetch'));
      }
      return RangeFetchBatch(
        merged: merged,
        hasMore: hasMore,
        afterDate: hasMore ? afterDate : null,
        afterId: hasMore ? afterId : null,
      );
    } catch (_) {
      return none;
    }
  }

  /// م493 — جلبُ شهرٍ عند الطلب (الخزينةُ: سجلاتٌ/تركيباتٌ/مصروفات) عبر
  /// قناة الشهر القائمة (`fetch_entity_month`، م472) بنفس الدمجِ المحايد.
  /// يعيد عددَ ما دُمج. **لا يرمي أبداً** ويعيد 0 عند أيِّ عطل.
  Future<int> fetchMonthNow({
    required String entity,
    required String month,
  }) async {
    try {
      if (month.isEmpty) return 0;
      if (!ctx.isOnline()) return 0;
      final t = ctx.transport;
      if (t is! MonthFetchTransport) return 0;
      final rows =
          await (t as MonthFetchTransport).fetchEntityMonth(entity, month);
      if (rows.isEmpty) return 0;
      final merged = mergePage(ctx, rows);
      if (merged > 0) {
        _notifyProjection((merged: merged, reason: 'month-fetch'));
      }
      return merged;
    } catch (_) {
      return 0;
    }
  }

  /// م475/ه-2 — صفحةُ بحثٍ خادميٍّ مقسَّمٍ (اسم/هاتف/رقم ملف)، تُدمَج محلياً.
  /// لا ترمي أبداً (تعيد صفحةً فارغةً عند أيِّ عطل).
  Future<ServerSearchPage> searchServerPatients({
    required String query,
    String? afterId,
    int limit = 25,
  }) async {
    try {
      if (!isColdNameSearchEnabled()) {
        return const ServerSearchPage(
            rows: [], hasMore: false, lastId: null, merged: 0);
      }
      final page = await fetchServerSearchPage(ctx,
          query: query, afterId: afterId, limit: limit);
      if (page.merged > 0) {
        _notifyProjection((merged: page.merged, reason: 'server-search'));
      }
      return page;
    } catch (_) {
      return const ServerSearchPage(
          rows: [], hasMore: false, lastId: null, merged: 0);
    }
  }

  /// م475/و-3 — وسمُ آخرِ جلبٍ لملفِ مريضٍ في `meta` (`cold_hist.<key>`).
  void _markColdHistory(String memKey) {
    try {
      setMetaValue(ctx.db, '$coldHistMetaPrefix$memKey',
          '${DateTime.now().millisecondsSinceEpoch}');
    } catch (_) {/* وسمٌ ضائعٌ = جلبٌ إضافيٌّ آمن */}
  }

  bool _coldHistoryFresh(String memKey) {
    try {
      final v = getMetaValue(ctx.db, '$coldHistMetaPrefix$memKey');
      final at = int.tryParse('${v ?? ''}');
      if (at == null) return false;
      return DateTime.now().millisecondsSinceEpoch - at < coldHistTtlMs;
    } catch (_) {
      return false;
    }
  }

  /// م475/و-3 — هل ملفُ المريض قيد الجلب الآن؟ (لمؤشّر التحميل في الواجهة).
  bool isColdHistoryLoading(String key) =>
      coldHistoryInFlight.contains(key.trim());

  /// Re-arm quarantined rows then reconcile.
  ///
  /// م211 — `force: true` وجوباً: الحَجرُ لا يولد إلا بعد فشلٍ متكرر،
  /// وبعده يكون `_backoffUntil` في المستقبل (حتى خمس دقائق). كانت الدورةُ
  /// هنا بلا force فيبتلعها التراجعُ (`status: backoff`) وتعرض الواجهةُ
  /// «أُعيدت المحاولة» وقد أُعيد **لا شيء** — زرٌّ كاذبٌ في اللحظة الوحيدة
  /// التي يحتاجه المستخدمُ فيها. (قِيس في م211 مع انسداد إعادة التسمية.)
  Future<CycleResult> retryFailedAndSync() async {
    retryQuarantined(ctx);
    return runCycle('retry', force: true);
  }

  /// Snapshot of engine status (one-off reads).
  EngineStatus getEngineStatus() => _buildCounts(
        phase: _running ? 'running' : 'idle',
        cursor: getCursor(ctx),
        syncedTotal: _syncedTotal,
      );
}
