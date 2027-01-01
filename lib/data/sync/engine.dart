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
import '../license/clinic_access.dart' show subscriptionReadOnly;
import '../cloud/supabase_transport.dart' show interruptedStartupRead;
import '../cloud/membership_transport.dart' show MembershipRevokedException;
import 'context.dart';
import 'conflict.dart' show mergeRemoteRow;
import 'db_sync.dart';
import 'patient_retention.dart' show HistoryCopies;
import 'feature_flags.dart';
import 'window_bootstrap.dart';
import 'pull.dart';
import 'push.dart';
import 'active_bootstrap.dart' show runActiveBootstrap;
import 'server_search.dart' show ServerSearchPage, fetchServerSearchPage;
import 'recent_bootstrap.dart' show runRecentBootstrap, runTailBootstrap;
import 'transport.dart' show BatchedHistoryTransport, ColdPatientReadTransport, PullRow, RegistryMatchTransport, PatientSearchCancellation;

const timerMs = 30 * 1000;
const idlePollMaxMs = 5 * 60 * 1000;
const kickDebounceMs = 600;
const backoffBase = 2 * 1000;
const backoffCap = 5 * 60 * 1000;
const lastSyncKey = 'sync.lastSyncTs';
const cycleTimeoutMs = 20 * 1000;

const _stoppedCycle = CycleResult(
    ok: false, status: 'stopped', pushed: 0, merged: 0);

/// م472-بطء — سقفُ عمل السحب في الدورة الواحدة: نُسلّم الخيط بسرعة (يُرسم
/// الإطار) ثم نُكمل من نفس العلامة. كلاهما صغيرٌ عمداً كي لا تُشبَع الواجهة.
const int pullBudgetMs = 4000; // 4 ثوانٍ كحدٍّ أعلى لعمل السحب في الدورة
const int pullMaxPagesPerCycle = 8; // 8×500 = 4000 صفّاً كحدٍّ أعلى للدورة

class CycleResult {
  const CycleResult({
    required this.ok,
    required this.status,
    required this.pushed,
    required this.merged,
  });

  final bool ok;

  /// ok | offline | error | backoff | disabled | revoked
  /// (`revoked` = م-عزل: حساب هذه العيادة أُوقف — المزامنة متوقفة.)
  final String status;
  final int pushed;
  final int merged;
}

/// حدثُ الإسقاط: عددُ المدموج + السبب + كياناتُه (فارغة = مجهولة).
typedef ProjectionInfo = ({int merged, String reason, Set<String> entities});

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
    this.boot,
  });

  /// R4 — تقدّمُ التمهيد الأول (null خارج التمهيد).
  final BootstrapProgress? boot;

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

  /// R4 — يكتمل عند جاهزيّة البيانات الأساسية (بعد المرحلة 1 من التمهيد).
  /// لا يُعاد ضبطه؛ من ينتظره يجمعه مع اكتمال الدورة (`Future.any`).
  final Completer<void> _coreReady = Completer<void>();
  Future<void> get coreReady => _coreReady.future;

  static final Object _inCycleZoneKey = Object();

  bool _started = false;
  bool _running = false;
  int _stalledPushes = 0;
  bool _pausedByLifecycle = false;
  int _engineGeneration = 0;
  Future<CycleResult>? _runningFuture;
  Timer? _timer;
  Timer? _startTimer;
  Timer? _kickT;

  /// Whether timer polling / background sync is currently paused due to lifecycle.
  bool get isPausedByLifecycle => _pausedByLifecycle;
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
  final List<void Function(ProjectionInfo info)>
      projectionListeners = [];

  /// م195 — خطافُ نهاية الدورة: يناديه المضيف لفحصٍ دوريٍّ خفيف (تحقق
  /// ترخيص) فيلتقط تغييرَ الخطة من اللوحة والتطبيقُ مفتوح. null = صمت.
  Future<void> Function()? onCycleComplete;

  /// م193 — خطاف رفض القراءة-فقط: يُستدعى بعدد العمليات المحجورة كي يعيد
  /// المضيف تحققَ الترخيص (تلوين الواجهة فوراً) ويُعلم المستخدم. null = صمت.
  Future<void> Function(int count)? onReadonlyRejected;

  /// م-عزل — خطاف «أُوقف حساب العيادة»: يُستدعى مرةً حين يعيد الخادم
  /// `membership_revoked` من السحب. المضيف يُظهر شاشة القفل. null = صمت.
  Future<void> Function()? onMembershipRevoked;

  bool _membershipRevoked = false;

  /// م-عزل — هل أوقف المحرّك نفسه لأن العضوية موقوفة؟ (للاختبار والواجهة.)
  bool get membershipRevoked => _membershipRevoked;

  /// م-عزل — بعد أن يعيد المالكُ تفعيل الحساب: يُرفع الإيقاف ويُعاد التشغيل.
  void resumeAfterReactivation() {
    _membershipRevoked = false;
    startEngine();
  }

  void emitChanged(String entity) {
    for (final cb in changeListeners.toList(growable: false)) {
      try {
        cb(entity);
      } catch (_) {/* ignore */}
    }
    if (isSyncV2Enabled()) kickSync();
  }

  void _emitStatus(EngineStatus s) {
    for (final cb in statusListeners.toList(growable: false)) {
      try {
        cb(s);
      } catch (_) {/* ignore */}
    }
  }

  void _notifyProjection(({int merged, String reason}) base) {
    // G3 — الكياناتُ المدموجة؛ فارغةٌ = مجهولٌ ⇒ تُنبَض كلُّ المزوّدات.
    final info = (
      merged: base.merged,
      reason: base.reason,
      entities: ctx.drainTouchedEntities(),
    );
    for (final cb in projectionListeners.toList(growable: false)) {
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
    BootstrapProgress? boot,
    bool recordCompletion = false,
  }) {
    var pending = 0;
    var quarantined = 0;
    int? lastSyncTs;
    try {
      pending = getPendingCount(ctx);
      quarantined = getQuarantinedCount(ctx);
      // Only a fully drained cycle can advance the displayed completion time.
      if (recordCompletion && pending == 0 && quarantined == 0) {
        writeMetaValue(ctx.db, lastSyncKey, '${DateTime.now().millisecondsSinceEpoch}');
      }
    } catch (_) {
      // Missing queue state must never be presented as successful delivery.
      if (phase == 'complete') phase = 'error';
    }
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
      boot: boot,
    );
  }

  // Bound transport waits inside pull/push. Timing out the entire merge
  // would leave its local writes running alongside the next cycle.
  Future<CycleResult> runCycle(String reason, {bool force = false}) async {
    // سياق الإصلاح متقاعد نهائياً، حتى للطلبات القسرية المنتظرة.
    if (ctx.isStaleEpoch) return _stoppedCycle;
    if (!isSyncV2Enabled()) {
      return const CycleResult(
          ok: false, status: 'disabled', pushed: 0, merged: 0);
    }
    final genAtEntry = _engineGeneration;
    // Coalesce with the in-flight cycle. EXCEPTION: a forced sync awaits it
    // then runs a fresh cycle so the newest edits push and newest rows pull.
    if (_running && _runningFuture != null) {
      if (!force) return _runningFuture!;
      try {
        await _runningFuture;
      } catch (_) {/* fall through to a fresh forced cycle */}
      if (ctx.isStaleEpoch || genAtEntry != _engineGeneration) {
        return const CycleResult(
            ok: false, status: 'stopped', pushed: 0, merged: 0);
      }
      // Multiple forced callers waiting for the same cycle share one follow-up.
      final next = _runningFuture;
      if (next != null) {
        // A manual refresh may have won the race for the next slot. It does
        // not retry quarantined edits, so keep the explicit retry queued.
        if (reason == 'retry') return runCycle(reason, force: true);
        return next;
      }
    }
    if (_pausedByLifecycle && !force && reason != 'manual') {
      return const CycleResult(
          ok: false, status: 'paused', pushed: 0, merged: 0);
    }
    // م-عزل — عضويةٌ موقوفة: لا شبكة ولا دورات. التعديلات المحلية تبقى
    // على الجهاز (لا مسح) ولا تُرفع حتى يعيد المالك تفعيل الحساب.
    if (_membershipRevoked) {
      return const CycleResult(
          ok: false, status: 'revoked', pushed: 0, merged: 0);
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
    // Listeners can re-enter runCycle synchronously on the start event.
    final shared = Completer<CycleResult>();
    final cycleFuture = _runningFuture = shared.future;
    shared.complete(Zone.current
        .fork(zoneValues: {_inCycleZoneKey: true})
        .run(() => _runCycleInner(reason, genAtEntry)));
    try {
      return await cycleFuture;
    } finally {
      if (identical(_runningFuture, cycleFuture)) {
        _running = false;
        _runningFuture = null;
      }
    }
  }

  /// Never rejects: errors are caught and reported as status 'error'.
  Future<CycleResult> _runCycleInner(String reason, int genAtStart) async {
    if (reason != 'logout') ctx.startupAccessReady = false;
    _emitStatus(_buildCounts(phase: 'start', reason: reason));

    var pushed = 0;
    var merged = 0;
    var ok = true;
    var drainMore = false;
    var recordCompletion = false;
    var revoked = false;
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
      // S6 — جهازٌ جديد: نافذةٌ سريعة ثم مؤشّرٌ عند high_water. أيُّ إخفاقٍ ⇒
      // null ⇒ المسارُ القديمُ حرفياً (تمهيد النشطين ثم السحب الكامل).
      if (reason == 'logout') {
        // The normal cycle merges changes before sending whole rows. Never
        // bypass that protection during logout. Check one bounded delta,
        // leaving the cursor and any conflicts for the normal merge path.
        final lower = int.tryParse('${getMetaValue(ctx.db, cursorKey)}') ?? 0;
        const blocked = CycleResult(
            ok: false, status: 'pending', pushed: 0, merged: 0);
        if (subscriptionReadOnly(ctx.db) || lower <= 0 ||
            '${getMetaValue(ctx.db, pullResumeKey) ?? ''}'.isNotEmpty) {
          ok = false;
          return blocked;
        }
        final delta = await ctx.transport
            .pullChanges(lower: lower, pageSeq: 0, limit: pageSize)
            .timeout(const Duration(seconds: 8));
        if (ctx.isStaleEpoch || genAtStart != _engineGeneration) {
          return _stoppedCycle;
        }
        if (delta.safe < lower || delta.rows.length >= pageSize ||
            pendingBatchOverlaps(ctx, {
              for (final row in delta.rows) (row.entity, row.id),
            })) {
          ok = false;
          return blocked;
        }
        final page = await _send(requestTimeout: const Duration(seconds: 8));
        if (ctx.isStaleEpoch || genAtStart != _engineGeneration) return _stoppedCycle;
        pushed = page.pushed;
        ok = page.failed == 0 && page.rejectedReadonly == 0 && page.notApplied == 0;
        return CycleResult(ok: ok, status: ok ? 'sent' : 'pending',
            pushed: pushed, merged: 0);
      }
      // Only new unacknowledged bookings may jump ahead of historical reads.
      // Existing rows still merge the remote revision before being pushed.
      if (reason == 'kick' &&
          (int.tryParse('${getMetaValue(ctx.db, cursorKey)}') ?? 0) > 0 &&
          '${getMetaValue(ctx.db, pullResumeKey) ?? ''}'.isEmpty) {
        final urgent = await _send(
          newBookingsOnly: true,
          requestTimeout: const Duration(seconds: 8),
        );
        if (ctx.isStaleEpoch || genAtStart != _engineGeneration) {
          return _stoppedCycle;
        }
        pushed += urgent.pushed;
        if (urgent.rejectedReadonly > 0) {
          await onReadonlyRejected?.call(urgent.rejectedReadonly);
        }
      }
      var fastDone = false;
      try {
        final fb = await runWindowBootstrap(ctx, retryStartup: _accessRequested, onProgress: (p) {
          if (p.coreReady && !_coreReady.isCompleted) _coreReady.complete();
          _emitStatus(_buildCounts(
              phase: 'bootstrap',
              reason: reason,
              syncedTotal: _syncedTotal + p.rows,
              boot: p));
        });
        if (ctx.isStaleEpoch) return _stoppedCycle;
        if (fb != null) {
          fastDone = true;
          merged += fb;
          _syncedTotal += fb;
        }
      } on MembershipRevokedException {
        rethrow;
      } catch (e) {
        if (interruptedStartupRead(e)) rethrow;
      }
      if (_accessRequested) await _ensureStartupAccess(reason);
      if (ctx.isStaleEpoch) return _stoppedCycle;
      try {
        final ab = fastDone ? 0 : await runActiveBootstrap(ctx);
        if (ctx.isStaleEpoch) return _stoppedCycle;
        if (ab > 0) {
          merged += ab;
          _syncedTotal += ab;
        }
      } catch (_) {/* تخطٍّ — السحبُ العاديُّ يغطّي */}
      final pl = await pullOnce(ctx, budgetMs: pullBudgetMs,
          maxPages: pullMaxPagesPerCycle,
          requestTimeout: const Duration(milliseconds: cycleTimeoutMs));
      if (ctx.isStaleEpoch) return _stoppedCycle;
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
        if (ctx.isStaleEpoch) return _stoppedCycle;
        if (tb > 0) {
          merged += tb;
          _syncedTotal += tb;
        }
        final rb = await runRecentBootstrap(ctx);
        if (ctx.isStaleEpoch) return _stoppedCycle;
        if (rb > 0) {
          merged += rb;
          _syncedTotal += rb;
        }
      } catch (_) {
        /* تمهيدٌ فاشلٌ = سحبٌ عاديٌّ كما كان */
      }
      // Reset failed work only once the previous cycle has committed and
      // the retry has successfully pulled. A failed pull leaves it untouched.
      if (reason == 'retry' && !subscriptionReadOnly(ctx.db)) {
        if (ctx.isStaleEpoch || genAtStart != _engineGeneration) return _stoppedCycle;
        if (!ctx.isOnline()) {
          ok = false;
          return const CycleResult(ok: false, status: 'offline', pushed: 0, merged: 0);
        }
        retryQuarantined(ctx);
      }
      final pr =
          await _send(requestTimeout: const Duration(milliseconds: cycleTimeoutMs));
      if (ctx.isStaleEpoch) return _stoppedCycle;
      pushed += pr.pushed;
      // م472-بطء — «بقيت صفوف» من السحب أيضاً ⇒ دورةٌ فورية تُكمل (فيبقى
      // التطبيق حيّاً: كلُّ دورةٍ مقنَّنةٌ تُسلّم الخيط).
      // A batch rejected in full by newer server clocks needs a fresh
      // pull. Limit immediate retries when that pull makes no progress.
      final stalled = pr.notApplied > 0 && pr.pushed == 0 && pl.merged == 0;
      _stalledPushes = stalled ? _stalledPushes + 1 : 0;
      drainMore = pl.hasMore || (pr.hasMore && _stalledPushes < 2);
      // م193 — رفض الخادم عملياتِ عيادةٍ قراءة-فقط (تخبئة باردة التقطت
      // أوفلاين قبل وصول التخفيض): الشفاء الذاتي يعيد تحقق الترخيص.
      if (pr.rejectedReadonly > 0) {
        final hook = onReadonlyRejected;
        if (hook != null) {
          try {
            await hook(pr.rejectedReadonly);
            if (ctx.isStaleEpoch) return _stoppedCycle;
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
      if (ctx.isStaleEpoch) return _stoppedCycle;
      // The gate may have joined after this cycle already began pulling.
      if (_accessRequested) await _ensureStartupAccess(reason);
      if (ctx.isStaleEpoch) return _stoppedCycle;
      recordCompletion = genAtStart == _engineGeneration &&
          !pl.hasMore && !pr.hasMore && pr.failed == 0 &&
          pr.rejectedReadonly == 0 && pr.notApplied == 0;
    } on MembershipRevokedException {
      if (ctx.isStaleEpoch) return _stoppedCycle;
      // م-عزل — الخادم يقول إن هذا الحساب أُوقف: لا تراجعٌ أُسّي ولا إعادة
      // محاولة (كلُّها بلا جدوى) — نوقف المحرّك ونُعلم المضيف مرةً واحدة.
      ok = false;
      revoked = true;
      if (!_membershipRevoked) {
        _membershipRevoked = true;
        stopEngine();
        final hook = onMembershipRevoked;
        if (hook != null) {
          try {
            await hook();
          } catch (_) {/* أفضل جهد */}
        }
      }
    } catch (_) {
      if (ctx.isStaleEpoch) return _stoppedCycle;
      ok = false;
      _cycleRetries += 1;
      _backoffUntil = DateTime.now().millisecondsSinceEpoch + _nextBackoff();
    } finally {
      if (!ctx.isStaleEpoch) {
        _emitStatus(_buildCounts(
          // Logout checks must not launch post-pull retention/archive jobs.
          recordCompletion: ok && recordCompletion,
          phase: ok ? (reason == 'logout' ? 'stopped' : 'complete')
              : (revoked ? 'revoked' : 'error'),
          reason: reason,
          pushed: pushed,
          merged: merged,
          syncedTotal: _syncedTotal,
        ));
      }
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
    final stillActiveGeneration = genAtStart == _engineGeneration;
    // Backlog drain: the push batch was capped — kick another cycle now.
    if (stillActiveGeneration && !_pausedByLifecycle && ok && drainMore) {
      kickSync(kickDebounceMs);
    }
    // v28 — دورة أنتجت دمجاً وتركت صفوفاً غير مدفوعة (نتيجة الدمج نفسها
    // تُكتب محلياً بساعة جديدة): ادفعها **فوراً** بدل انتظار المؤقّت —
    // فيكفي ضغط «مزامنة» على الجهازين ليتطابقا بدل نصف دقيقة انتظار.
    if (stillActiveGeneration &&
        !_pausedByLifecycle &&
        ok &&
        merged > 0 &&
        !drainMore) {
      var pending = 0;
      try {
        pending = getPendingCount(ctx);
      } catch (_) {/* ignore */}
      if (pending > 0) kickSync(kickDebounceMs);
    }
    return CycleResult(
        ok: ok,
        status: ok ? 'ok' : (revoked ? 'revoked' : 'error'),
        pushed: pushed,
        merged: merged);
  }

  /// A verified transition back online bypasses the old offline backoff.
  /// Auto-sync must still be enabled and the engine must be in the foreground.
  void onReconnect() {
    if (!_started || _pausedByLifecycle || ctx.isStaleEpoch ||
        _membershipRevoked || !ctx.isOnline()) {
      return;
    }
    _backoffUntil = 0;
    _pollDelay = _pollBase;
    _schedulePoll(_pollDelay);
    kickSync(0);
  }

  Future<PushResult>? _sending;
  Timer? _bookingTimer;

  // Serialize writers, not readers. A slow history pull must not delay a new
  // booking. Each send re-selects dirty versions AFTER any preceding receipt.
  Future<PushResult> _send({required Duration requestTimeout,
      bool newBookingsOnly = false, bool background = false}) async {
    final generation = _engineGeneration;
    while (_sending != null) {
      try { await _sending; } catch (_) {}
    }
    if (generation != _engineGeneration || ctx.isStaleEpoch || _membershipRevoked ||
        (background && !_canSendBookings())) {
      return const PushResult(pushed: 0, failed: 0, attempted: 0, hasMore: false);
    }
    final sending = _sending = pushOnce(ctx, requestTimeout: requestTimeout,
        newBookingsOnly: newBookingsOnly);
    try {
      return await sending;
    } finally {
      if (identical(_sending, sending)) _sending = null;
    }
  }

  bool _canSendBookings() => _started && !_pausedByLifecycle &&
      !ctx.isStaleEpoch && !_membershipRevoked && isSyncV2Enabled() &&
      ctx.isOnline() && !subscriptionReadOnly(ctx.db) &&
      (int.tryParse('${getMetaValue(ctx.db, cursorKey)}') ?? 0) > 0 &&
      '${getMetaValue(ctx.db, pullResumeKey) ?? ''}'.isEmpty;

  // Reuse the original op_id on a lost reply. Do not clear _dirty until the
  // server confirms the exact version. Edits and deletes always merge first.
  void _scheduleBookings([int attempt = 0]) {
    if (!_started || _pausedByLifecycle) return;
    const delays = [35, 800, 2000, 5000, 12000];
    if (attempt >= delays.length) return;
    final generation = _engineGeneration;
    _bookingTimer?.cancel();
    _bookingTimer = Timer(Duration(milliseconds: delays[attempt]), () async {
      _bookingTimer = null;
      if (generation != _engineGeneration || !_canSendBookings()) return;
      try {
        final result = await _send(newBookingsOnly: true, background: true,
            requestTimeout: const Duration(seconds: 6));
        if (generation != _engineGeneration || ctx.isStaleEpoch) return;
        if (result.rejectedReadonly > 0) {
          await onReadonlyRejected?.call(result.rejectedReadonly);
        }
        if (result.hasMore && result.pushed > 0 && _bookingTimer == null) {
          _scheduleBookings();
        }
      } on MembershipRevokedException {
        if (generation != _engineGeneration || ctx.isStaleEpoch) return;
        _membershipRevoked = true;
        unawaited(stopEngine());
        try { await onMembershipRevoked?.call(); } catch (_) {}
      } catch (_) {
        if (generation == _engineGeneration && _bookingTimer == null && !ctx.isStaleEpoch) {
          _scheduleBookings(attempt + 1);
        }
      }
    });
  }

  /// Debounced trigger (after local writes / `kickSync`).
  void kickSync([int delay = kickDebounceMs]) => _kick(delay);

  // Only a remote booking change needs a second pull when the local outbox
  // is empty. Startup and resume kicks continue to share the active cycle.
  void wakeForBookings() => _kick(0, remoteBooking: true);

  void _kick(int delay, {bool remoteBooking = false}) {
    if (!isSyncV2Enabled() || _pausedByLifecycle) return;
    _pollDelay = _pollBase; // local activity → fast cadence
    _kickT?.cancel();
    final gen = _engineGeneration;
    _kickT = Timer(Duration(milliseconds: delay), () {
      _kickT = null;
      if (gen != _engineGeneration || _pausedByLifecycle) return;
      if (_running) {
        final active = _runningFuture;
        if (active != null) {
          unawaited(active.then((_) {
            if (gen == _engineGeneration && !ctx.isStaleEpoch &&
                !_pausedByLifecycle && _kickT == null && !_running &&
                (remoteBooking || getPendingCount(ctx) > 0)) {
              // A realtime wake during a pull must not be lost on a clean device.
              kickSync(35);
            }
          }));
        }
        return;
      }
      unawaited(runCycle('kick'));
    });
  }

  void _schedulePoll(int delay) {
    _timer?.cancel();
    _timer = null;
    if (!_started || _pausedByLifecycle) return;
    _timer = Timer(Duration(milliseconds: delay), _runPoll);
  }

  Future<void> _runPoll() async {
    _timer = null;
    if (!_started || _pausedByLifecycle) return;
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
    _pausedByLifecycle = false;
    final gen = ++_engineGeneration;
    ctx.db.setSyncKicker(() {
      if (ctx.db.bookingKick) _scheduleBookings();
      kickSync(ctx.db.bookingKick ? 35 : kickDebounceMs);
    });
    _pollDelay = _pollBase;
    _schedulePoll(_pollDelay);
    _startTimer?.cancel();
    _startTimer = Timer(const Duration(milliseconds: 300), () {
      _startTimer = null;
      if (!_started || _pausedByLifecycle || gen != _engineGeneration) return;
      unawaited(runCycle('start'));
    });
  }

  /// Pause periodic polling and debounced kicks while the app is backgrounded.
  void pauseByLifecycle() {
    if (_pausedByLifecycle) return;
    _pausedByLifecycle = true;
    _timer?.cancel();
    _timer = null;
    _startTimer?.cancel();
    _startTimer = null;
    _kickT?.cancel();
    _kickT = null;
    _bookingTimer?.cancel();
    _bookingTimer = null;
  }

  /// Resume periodic polling when returning to foreground (and optionally run one
  /// catch-up sync cycle immediately if started and online).
  void resumeByLifecycle({bool triggerCycle = true}) {
    if (!_pausedByLifecycle) return;
    _pausedByLifecycle = false;
    if (!_started || _membershipRevoked) return;
    _pollDelay = _pollBase;
    _schedulePoll(_pollDelay);
    if (triggerCycle && ctx.isOnline()) {
      unawaited(runCycle('resume'));
    }
  }

  /// Stop the engine and release timers (call on logout).
  /// Awaits any in-flight sync cycle (unless invoked re-entrantly from within
  /// that cycle) so shutdown/DB close cannot race with background push/pull.
  /// [emitStatus] is false during provider disposal: neither status callbacks
  /// nor the network-status reader may access a disposed provider container.
  Future<void> stopEngine({bool emitStatus = true}) async {
    _engineGeneration++;
    _started = false;
    _pausedByLifecycle = false;
    _timer?.cancel();
    _timer = null;
    _startTimer?.cancel();
    _startTimer = null;
    _kickT?.cancel();
    _kickT = null;
    _bookingTimer?.cancel();
    _bookingTimer = null;
    _backoffUntil = 0;
    _cycleRetries = 0;
    _pollDelay = _pollBase;
    ctx.db.setSyncKicker(null);
    final writing = _sending;
    if (writing != null && Zone.current[_inCycleZoneKey] != true) {
      try { await writing; } catch (_) {}
    }
    final inflight = _runningFuture;
    if (inflight != null && Zone.current[_inCycleZoneKey] != true) {
      try {
        await inflight;
      } catch (_) {}
    }
    _running = false;
    // A stopped engine has no work in flight. Clear the header's progress
    // even when no successful cycle follows (offline, logout, auto-sync off).
    if (emitStatus && !ctx.isStaleEpoch) {
      _emitStatus(_buildCounts(phase: 'stopped'));
    }
  }

  bool _accessRequested = false;

  Future<void> _ensureStartupAccess(String reason) async {
    _accessRequested = false;
    if (!ctx.startupAccessReady && !await recoverStartupAccess(ctx)) return;
    if (ctx.isStaleEpoch) return;
    ctx.startupAccessReady = true;
    _emitStatus(_buildCounts(phase: 'bootstrap', reason: reason));
  }

  // A user retry bypasses backoff, but still joins any in-flight cycle.
  /// Join a running cycle once. Subsequent pages only send pending writes.
  Future<void> flushForLogout(Duration budget) async {
    final watch = Stopwatch()..start();
    final generation = _engineGeneration;
    final current = _runningFuture;
    if (current != null) {
      await current.timeout(const Duration(seconds: 8));
    }
    while (!ctx.isStaleEpoch && generation == _engineGeneration &&
        watch.elapsed < budget && getPendingCount(ctx) > 0) {
      final page = await runCycle('logout', force: true);
      if (!page.ok || page.pushed == 0) break;
    }
  }

  void retryStartup() => _backoffUntil = 0;

  Future<CycleResult> syncStartup({required bool needsAccess}) {
    // Login may follow a failed background cycle. Start immediately but
    // still join a running cycle instead of forcing a second download.
    retryStartup();
    if (needsAccess) _accessRequested = true;
    return syncNow(force: false);
  }

  /// Force a reconcile now (user-initiated by default: bypasses backoff).
  Future<CycleResult> syncNow({bool force = true}) =>
      runCycle('manual', force: force);

  /// A directory hit is already ranked and authorized. The compatibility
  /// lookup can return namesakes. Never import them into the visit editor.
  // A page is already authorized, bounded and validated by the transport.
  // Don't advance the incremental cursor or mark the whole history as fresh.
  int mergeProfileRows(List<PullRow> rows, bool Function() current) {
    if (rows.isEmpty || ctx.isStaleEpoch || !current()) return 0;
    final merged = ctx.db.transaction(() {
      final copies = HistoryCopies.capture(ctx.db, rows);
      for (final row in rows) {
        mergeRemoteRow(ctx, row.entity, reconstruct(row));
      }
      copies?.mark(ctx.db);
      return rows.length;
    });
    ctx.touchedEntities.addAll(rows.map((row) => row.entity));
    if (merged > 0 && !ctx.isStaleEpoch && current()) {
      _notifyProjection((merged: merged, reason: 'cold-history'));
    }
    return merged;
  }

  Future<void> loadSelectedRegistryRow({
    required String id,
    required String name,
    required bool Function() isCurrent,
  }) async {
    final transport = ctx.transport;
    if (id.trim().isEmpty || name.trim().isEmpty ||
        !isColdNameSearchEnabled() || ctx.isStaleEpoch || !isCurrent() ||
        !ctx.isOnline() || transport is! ColdPatientReadTransport) {
      return;
    }
    final cancel = PatientSearchCancellation();
    final List<PullRow> matches;
    try {
      matches = await (transport is RegistryMatchTransport
          ? (transport as RegistryMatchTransport).registryMatch(name, id: id, cancellation: cancel)
          : (transport as ColdPatientReadTransport).searchPatientsByName(name.trim()))
          .timeout(const Duration(seconds: 12));
    } finally {
      cancel.cancel();
    }
    if (ctx.isStaleEpoch || !isCurrent()) return;
    final selected = matches.where((r) => r.entity == 'patients' &&
        r.id == id && !r.deleted).toList();
    if (selected.length != 1) return;
    final merged = await mergePageInBatches(ctx, selected);
    if (!ctx.isStaleEpoch && merged > 0) {
      _notifyProjection((merged: merged, reason: 'cold-search'));
    }
  }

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
          await (t as ColdPatientReadTransport).searchPatientsByName(q)
              .timeout(const Duration(seconds: 6));
      if (ctx.isStaleEpoch) return const [];
      if (found.isEmpty) return const [];
      var merged = 0;
      try {
        merged = await mergePageInBatches(ctx, found);
      } catch (_) {/* دُمج ما دُمج */}
      if (ctx.isStaleEpoch) return const [];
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
  Future<int> fetchPatientHistoryNow({String? key, String? name}) async =>
      (await fetchPatientHistoryOutcome(key: key, name: name)).merged;

  /// S1 — كـ[fetchPatientHistoryNow] لكن يُفرّق بين «نجح» و«لم يُجلب»
  /// (بلا اتصال/مُطفأ/جارٍ/خطأ) و«بلغ سقف الصفوف» فلا يُعرض كشفٌ ناقصٌ كأنه
  /// كاملٌ. **لا يرمي أبداً.**
  final _historyReads = <String, Future<PatientHistoryOutcome>>{};

  Future<PatientHistoryOutcome> fetchPatientHistoryOutcome(
      {String? key, String? name}) {
    final id = (key ?? '').trim();
    final target = id.isEmpty ? 'name:${name?.trim()}' : 'id:$id';
    return _historyReads.putIfAbsent(target, () =>
        Future.microtask(() => _fetchHistory(key: key, name: name))
            .whenComplete(() { _historyReads.remove(target); }));
  }

  Future<PatientHistoryOutcome> _fetchHistory(
      {String? key, String? name}) async {
    const fail = PatientHistoryOutcome(merged: 0, ok: false, capped: false);
    if (ctx.isStaleEpoch) return fail;
    try {
      if (!isHistoryOnOpenEnabled()) return fail;
      if ((key ?? '').trim().isEmpty && (name ?? '').trim().isEmpty) {
        return fail;
      }
      if (!ctx.isOnline()) return fail;
      final t = ctx.transport;
      if (t is! ColdPatientReadTransport) return fail;
      final memKey = (key ?? '').trim().isNotEmpty ? key!.trim() : name!.trim();
      // م475/و-3 — لا جلبَ مزدوجاً لمريضٍ جارٍ، ولا إعادةَ جلبٍ ضمن نافذة
      // الصلاحية (تُخزَّن محلياً في meta بوسمِ الوقت، فتبقى دون اتصال).
      if (_coldHistoryFresh(memKey)) {
        return const PatientHistoryOutcome(merged: 0, ok: true, capped: false);
      }
      var merged = 0;
      var capped = false;
      Future<void> accept(List<PullRow> rows) async {
        if (ctx.isStaleEpoch) throw StateError('Expired history read');
        if (rows.isEmpty) return;
        final copies = HistoryCopies.capture(ctx.db, rows);
        merged += await mergePageInBatches(ctx, rows);
        if (!ctx.isStaleEpoch) copies?.mark(ctx.db);
      }
      try {
        if (t case final BatchedHistoryTransport paged) {
          capped = !await paged.readHistoryBatches(
            key: key, name: name, accept: accept,
            current: () => !ctx.isStaleEpoch,
          );
        } else {
          final rows = await (t as ColdPatientReadTransport)
              .fetchPatientHistory(key: key, name: name);
          capped = rows.length >= kPatientHistoryRowCap;
          await accept(rows);
        }
        if (ctx.isStaleEpoch) return fail;
        if (!capped) _markColdHistory(memKey);
        return PatientHistoryOutcome(merged: merged, ok: true, capped: capped);
      } catch (_) {
        return PatientHistoryOutcome(merged: merged, ok: false, capped: capped);
      } finally {
        if (!ctx.isStaleEpoch && merged > 0) {
          _notifyProjection((merged: merged, reason: 'cold-history'));
        }
      }
    } catch (_) {
      return fail;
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
    if (ctx.isStaleEpoch) return;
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
      final age = DateTime.now().millisecondsSinceEpoch - at;
      return age >= 0 && age < coldHistTtlMs;
    } catch (_) {
      return false;
    }
  }

  /// م475/و-3 — هل ملفُ المريض قيد الجلب الآن؟ (لمؤشّر التحميل في الواجهة).
  bool isColdHistoryLoading(String key) =>
      _historyReads.containsKey('id:${key.trim()}') ||
      _historyReads.containsKey('name:${key.trim()}');

  /// Re-arm quarantined rows then reconcile.
  ///
  /// م211 — `force: true` وجوباً: الحَجرُ لا يولد إلا بعد فشلٍ متكرر،
  /// وبعده يكون `_backoffUntil` في المستقبل (حتى خمس دقائق). كانت الدورةُ
  /// هنا بلا force فيبتلعها التراجعُ (`status: backoff`) وتعرض الواجهةُ
  /// «أُعيدت المحاولة» وقد أُعيد **لا شيء** — زرٌّ كاذبٌ في اللحظة الوحيدة
  /// التي يحتاجه المستخدمُ فيها. (قِيس في م211 مع انسداد إعادة التسمية.)
  Future<CycleResult>? _retrying;
  Future<CycleResult> retryFailedAndSync() {
    return _retrying ??= _retryBatch().whenComplete(() => _retrying = null);
  }

  Future<CycleResult> _retryBatch() async {
    if (ctx.isStaleEpoch || _membershipRevoked) return _stoppedCycle;
    if (!ctx.isOnline()) {
      return const CycleResult(ok:false,status:'offline',pushed:0,merged:0);
    }
    return runCycle('retry', force: true);
  }

  /// Snapshot of engine status (one-off reads).
  EngineStatus getEngineStatus() => _buildCounts(
        phase: _running ? 'running' : 'idle',
        cursor: getCursor(ctx),
        syncedTotal: _syncedTotal,
      );
}

/// سقفُ صفوف `fetch_patient_history` على الخادم.
const int kPatientHistoryRowCap = 2000;

/// نتيجةُ جلب تاريخ مريض: [ok] = اكتمل الاستدعاءُ فعلاً، [capped] = بلغ السقف.
class PatientHistoryOutcome {
  const PatientHistoryOutcome(
      {required this.merged, required this.ok, required this.capped});
  final int merged;
  final bool ok;
  final bool capped;
}
