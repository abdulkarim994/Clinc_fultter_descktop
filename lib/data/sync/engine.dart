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
import 'dart:convert';
import 'dart:math';

import '../db/local_db.dart' show Row;
import '../db/active_patient_cache.dart';
import '../cloud/membership_transport.dart' show MembershipRevokedException;
import 'context.dart';
import 'cold_history_cache.dart';
import 'db_sync.dart';
import 'feature_flags.dart';
import 'window_bootstrap.dart';
import 'pull.dart';
import 'push.dart';
import 'active_bootstrap.dart' show runActiveBootstrap;
import 'server_search.dart' show ServerSearchPage, fetchServerSearchPage;
import 'recent_bootstrap.dart' show runRecentBootstrap, runTailBootstrap;
import 'transport.dart' show ColdPatientReadTransport, PullRow;
import 'sparse_sync.dart';
import 'active_patient_hydration.dart';
import 'independent_runtime_fence.dart';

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
    this.sparseControlReady = false,
  });

  /// Only the scoped settings/employee read was completed, not a global
  /// replica. Used by the sparse startup gate instead of a global cursor.
  final bool sparseControlReady;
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
    this.sparseControlReady = false,
    this.sparseControlBlocked = false,
  });

  final bool sparseControlReady;
  final bool sparseControlBlocked;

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

/// Account/context-local query: both inputs matter because the old RPC
/// supports exact ID plus historical name aliases.
typedef _ColdHistoryRequest = ({String? owner, String key, String name, int? eviction});

/// بادئةُ وسم آخر جلبٍ لملف مريض في `meta`، ونافذةُ صلاحيته (ساعة).
const coldHistMetaPrefix = coldHistoryProofPrefix;
const coldHistTtlMs = 60 * 60 * 1000;

class SyncEngine {
  SyncEngine(this.ctx, {int? pollBaseMs, int Function()? idleCapMs})
      : _pollBase = pollBaseMs ?? timerMs,
        _idleCapMs = idleCapMs ?? (() => idlePollMaxMs);

  final SyncContext ctx;
  final _coldHistoryFlights = <_ColdHistoryRequest,Completer<PatientHistoryOutcome>>{};
  int _coldHistoryGeneration = 0;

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
  bool _pausedByLifecycle = false;
  int _engineGeneration = 0;
  Future<CycleResult>? _runningFuture;
  String? _lastPhase;
  bool _kickAfterCurrent = false;
  bool _sparseStartupFinished = false;

  // First sparse cycle is control-only. Later cycles hydrate bounded exact
  // active-cache generations; the thin remote directory is independent.
  late final ActivePatientHydrator _activeHydrator = ActivePatientHydrator(ctx);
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
    for (final cb in changeListeners) {
      try {
        cb(entity);
      } catch (_) {/* ignore */}
    }
    if (isSyncV2Enabled()) kickSync();
  }

  void _emitStatus(EngineStatus s) {
    _lastPhase = s.phase;
    for (final cb in List.of(statusListeners)) {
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
    BootstrapProgress? boot,
    bool sparseControlReady = false,
    bool sparseControlBlocked = false,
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
      boot: boot,
      sparseControlReady: sparseControlReady,
      sparseControlBlocked: sparseControlBlocked,
    );
  }

  /// Bound a future so a hung transport can never wedge a cycle open.
  Future<T> _withTimeout<T>(Future<T> f, int ms, String label) =>
      f.timeout(Duration(milliseconds: ms),
          onTimeout: () => throw TimeoutException('$label timed out'));

  /// Run one push-then-pull cycle. Single-flight; explicit status on no-op.
  Future<CycleResult> runCycle(String reason, {bool force = false}) async {
    // سياق الإصلاح متقاعد نهائياً، حتى للطلبات القسرية المنتظرة.
    if (ctx.isStaleEpoch) return _stoppedCycle;
    if (!ctx.replicationAdmitted) {
      return const CycleResult(
          ok: false, status: 'admission-pending', pushed: 0, merged: 0);
    }
    if (!isSyncV2Enabled()) {
      return const CycleResult(
          ok: false, status: 'disabled', pushed: 0, merged: 0);
    }
    final genAtEntry = _engineGeneration;
    // Coalesce with the in-flight cycle. EXCEPTION: a forced sync awaits it
    // then runs a fresh cycle so the newest edits push and newest rows pull.
    final active = _runningFuture;
    if (active != null) {
      if (!force) return active;
      try {
        await active;
      } catch (_) {/* fall through to a fresh forced cycle */}
      if (ctx.isStaleEpoch || genAtEntry != _engineGeneration) {
        return _stoppedCycle;
      }
      // The first forced waiter starts the follow-up. Other simultaneous
      // waiters join it instead of each starting their own push/pull.
      final followUp = _runningFuture;
      if (followUp != null) return followUp;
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

    final maintenanceWork=IndependentMaintenanceRuntime.of(ctx.db).beginActivity();
    _running = true;
    // Publish the shared flight before entering the synchronous portion of
    // _runCycleInner (status listeners can themselves request a cycle).
    final flight = Completer<CycleResult>();
    _runningFuture = flight.future;
    try {
      final result = await Zone.current
          .fork(zoneValues: {_inCycleZoneKey: true})
          .run(() => _runCycleInner(reason, genAtEntry));
      flight.complete(result);
      return result;
    } catch (error, stack) {
      flight.completeError(error, stack);
      return await flight.future;
    } finally {
      maintenanceWork.close();
      if (identical(_runningFuture, flight.future)) {
        _running = false;
        _runningFuture = null;
        final kick = _kickAfterCurrent;
        _kickAfterCurrent = false;
        if (kick && genAtEntry == _engineGeneration && !ctx.isStaleEpoch &&
            !_pausedByLifecycle && !_membershipRevoked) {
          // Presence/reconnect kicks share the current pull. Only outstanding
          // local writes need another cycle: a write during the pull may
          // already have been acknowledged by this cycle's push.
          try {
            if (getPendingCount(ctx) > 0) kickSync();
          } catch (_) {
            // The regular poll remains the recovery path for a failed read.
          }
        }
      }
    }
  }

  /// Never rejects: errors are caught and reported as status 'error'.
  Future<CycleResult> _runCycleInner(String reason, int genAtStart) async {
    _emitStatus(_buildCounts(phase: 'start', reason: reason));

    var pushed = 0;
    var merged = 0;
    var ok = true;
    var drainMore = false;
    var revoked = false;
    var sparseControlReady = false;
    var sparseControlBlocked = false;
    var sparseActiveIncomplete = false;
    var sparseActiveFailed = false;
    bool Function(String entity, Row row)? scopedEligible;
    try {
      if (ctx.sparseReplication) {
        // Never call bootstrap_window, active/tail/recent prefetch or global
        // pull_changes in explicit sparse mode, including on failure/repair.
        final owner = ctx.db.getOwnerUid();
        if (owner == null || owner.isEmpty) throw StateError('Missing scoped owner');
        var lease = true;
        bool current() => lease && !ctx.isStaleEpoch &&
            genAtStart == _engineGeneration;
        final control = await pullSparseStartup(ctx, ownerUid: owner,
            isScopeCurrent: current).timeout(
              const Duration(milliseconds: cycleTimeoutMs),
              onTimeout: () {
                lease = false;
                throw TimeoutException('Scoped control pull timed out');
              },
            );
        if (!current()) return _stoppedCycle;
        merged += control.merged;
        _syncedTotal += control.merged;
        sparseControlReady = control.complete;
        if (!control.complete) {
          // The durable scoped resume point is retained for a genuine retry;
          // do not mark a partial settings pull as a completed startup.
          throw StateError('Scoped control pull incomplete');
        }
        _emitStatus(_buildCounts(
            phase: 'running', reason: reason,
            syncedTotal: _syncedTotal, sparseControlReady: true));
        final alreadyStarted = _sparseStartupFinished;
        _sparseStartupFinished = true;
        List<SparseScope> completedScopes = const [];
        if (alreadyStarted) {
          final active = await _activeHydrator.run(isCurrent: current);
          if (!current()) return _stoppedCycle;
          merged += active.merged;
          _syncedTotal += active.merged;
          sparseActiveFailed = active.failedScopes > 0;
          sparseActiveIncomplete = active.incompleteScopes > 0;
          completedScopes = active.completedScopes;
          // The normal poll continues the bounded sweep. Do not schedule
          // immediate cycles for every remaining active marker.
        }
        // Unknown/legacy dirty rows must remain pending rather than being
        // pushed without first reconciling their exact remote state.
        scopedEligible = (entity, row) => current() &&
            ((entity == 'settings' && sparseControlDirtySettingAllowed(row)) ||
                completedScopes.any((scope) =>
                    _eligibleInSparseScope(scope, entity, row)));
      } else {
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
        var fastDone = false;
        try {
          final fb = await runWindowBootstrap(ctx, onProgress: (p) {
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
        } catch (_) {/* سحبٌ كاملٌ كما كان */}
        try {
          final ab = fastDone ? 0 : await runActiveBootstrap(ctx);
          if (ctx.isStaleEpoch) return _stoppedCycle;
          if (ab > 0) {
            merged += ab;
            _syncedTotal += ab;
          }
        } catch (_) {/* تخطٍّ — السحبُ العاديُّ يغطّي */}
        final pl = await _withTimeout(
            pullOnce(ctx,
                budgetMs: pullBudgetMs, maxPages: pullMaxPagesPerCycle),
            cycleTimeoutMs,
            'pull');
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
        drainMore = pl.hasMore;
      }
      // In sparse mode the control scope has completed or thrown above.
      // Restrict the unchanged idempotent push path to eligible rows.
      final pr = await _withTimeout(
          ctx.sparseReplication
              ? pushOnce(ctx, eligible: scopedEligible!)
              : pushOnce(ctx),
          cycleTimeoutMs, 'push');
      if (ctx.isStaleEpoch) return _stoppedCycle;
      pushed = pr.pushed;
      // م472-بطء — «بقيت صفوف» من السحب أيضاً ⇒ دورةٌ فورية تُكمل (فيبقى
      // التطبيق حيّاً: كلُّ دورةٍ مقنَّنةٌ تُسلّم الخيط).
      drainMore = drainMore || pr.hasMore;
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

      if (ctx.sparseReplication && getQuarantinedCount(ctx) > 0) {
        // A completed read window is not a completed write reconciliation.
        // Keep the independent control proof for an admitted shell, but do
        // not advance the successful-sync timestamp or report full success.
        sparseActiveIncomplete = true;
      }
      if (sparseActiveFailed) {
        throw StateError('One or more active patient scopes failed');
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
      if (!sparseActiveIncomplete) {
        setMetaValue(
            ctx.db, lastSyncKey, '${DateTime.now().millisecondsSinceEpoch}');
      }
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
    } catch (error) {
      if (ctx.isStaleEpoch) return _stoppedCycle;
      sparseControlBlocked = ctx.sparseReplication && !sparseControlReady &&
          (error is SparseControlUnsupportedException || error is FormatException);
      ok = false;
      _cycleRetries += 1;
      _backoffUntil = DateTime.now().millisecondsSinceEpoch + _nextBackoff();
    } finally {
      if (!ctx.isStaleEpoch) {
        _emitStatus(_buildCounts(
          phase: ok
              ? (sparseActiveIncomplete ? 'partial' : 'complete')
              : (revoked ? 'revoked' : 'error'),
          reason: reason,
          pushed: pushed,
          merged: merged,
          syncedTotal: _syncedTotal,
          sparseControlReady: sparseControlReady,
          sparseControlBlocked: sparseControlBlocked,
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
        !ctx.sparseReplication &&
        !drainMore) {
      var pending = 0;
      try {
        pending = getPendingCount(ctx);
      } catch (_) {/* ignore */}
      if (pending > 0) kickSync(kickDebounceMs);
    }
    return CycleResult(
        ok: ok && !sparseActiveIncomplete,
        status: ok ? (sparseActiveIncomplete ? 'partial' : 'ok')
            : (revoked ? 'revoked' : 'error'),
        pushed: pushed,
        merged: merged,
        sparseControlReady: sparseControlReady);
  }

  bool _eligibleInSparseScope(SparseScope scope, String entity, Row row) {
    // A previously completed scope cannot authorize writes for a new cache
    // generation. Read the marker immediately before building each operation.
    final marker = ActivePatientCache(ctx.db).activity(
        clinicId: scope.clinicId!, patientId: scope.patientId!);
    if (marker?['generation'] != scope.generation ||
        row['owner_uid'] != scope.ownerUid) {
      return false;
    }
    if (entity == 'patients') return row['id'] == scope.patientId;
    return const {
      'records', 'prosthetics', 'debts', 'appointments', 'xrays',
      'queue_patients',
    }.contains(entity) &&
        row['patient_id'] == scope.patientId &&
        row['clinic_id'] == scope.clinicId;
  }

  /// Debounced trigger (after local writes / `kickSync`).
  void kickSync([int delay = kickDebounceMs]) {
    if (!isSyncV2Enabled() || _pausedByLifecycle) return;
    _pollDelay = _pollBase; // local activity → fast cadence
    _kickT?.cancel();
    final gen = _engineGeneration;
    _kickT = Timer(Duration(milliseconds: delay), () {
      _kickT = null;
      if (gen != _engineGeneration || _pausedByLifecycle) return;
      if (_runningFuture != null) {
        // A write after the current push batch was read must not be lost by
        // merely joining this cycle. Check for outstanding writes at the end
        // rather than automatically running another pull for a presence kick.
        _kickAfterCurrent = true;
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
    ctx.db.setSyncKicker(kickSync);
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
    IndependentMaintenanceRuntime.of(ctx.db).invalidate();
    final stopGeneration = ++_engineGeneration;
    _coldHistoryGeneration++;
    // Release waiters immediately; the old network response is fenced before
    // every merge batch and may not write freshness to a stopped database.
    for (final flight in _coldHistoryFlights.values) {
      if (!flight.isCompleted) {
        flight.complete(const PatientHistoryOutcome(merged:0,ok:false,capped:false));
      }
    }
    _coldHistoryFlights.clear();
    _started = false;
    _kickAfterCurrent = false;
    _pausedByLifecycle = false;
    _timer?.cancel();
    _timer = null;
    _startTimer?.cancel();
    _startTimer = null;
    _kickT?.cancel();
    _kickT = null;
    _backoffUntil = 0;
    _cycleRetries = 0;
    _pollDelay = _pollBase;
    ctx.db.setSyncKicker(null);
    final inflight = _runningFuture;
    if (inflight != null && Zone.current[_inCycleZoneKey] != true) {
      try {
        await inflight;
      } catch (_) {}
    }
    if (stopGeneration != _engineGeneration) return;
    if (_runningFuture == null) _running = false;
    // A stopped engine has no work in flight. Clear the header's progress
    // even when no successful cycle follows (offline, logout, auto-sync off).
    if (emitStatus && !ctx.isStaleEpoch) {
      _emitStatus(_buildCounts(phase: 'stopped'));
    }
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
      // Sparse directory results are ephemeral. Never merge a broad legacy
      // name lookup merely because the user viewed/searches a patient.
      if (!ctx.replicationAdmitted || ctx.sparseReplication ||
          !isColdNameSearchEnabled()) {
        return const [];
      }
      final q = query.trim();
      if (q.length < 2) return const [];
      if (!ctx.isOnline()) return const [];
      final t = ctx.transport;
      if (t is! ColdPatientReadTransport) return const [];
      final found =
          await (t as ColdPatientReadTransport).searchPatientsByName(q);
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
  Future<PatientHistoryOutcome> fetchPatientHistoryOutcome(
      {String? key, String? name}) async {
    const fail = PatientHistoryOutcome(merged: 0, ok: false, capped: false);
    if (ctx.isStaleEpoch || !ctx.replicationAdmitted || ctx.sparseReplication) {
      return fail;
    }
    try {
      if (!isHistoryOnOpenEnabled()) return fail;
      final request = (owner:ctx.db.getOwnerUid(),key:(key??'').trim(),
          name:(name??'').trim(),eviction:coldHistoryEvictionGeneration(ctx.db));
      if (request.key.isEmpty && request.name.isEmpty) return fail;
      final t = ctx.transport;
      if (t is! ColdPatientReadTransport) return fail;
      final joined = _coldHistoryFlights[request];
      if (joined != null) {
        final generation = _coldHistoryGeneration;
        final outcome = await joined.future;
        if (ctx.isStaleEpoch || ctx.db.getOwnerUid()!=request.owner ||
            generation!=_coldHistoryGeneration ||
            coldHistoryEvictionGeneration(ctx.db)!=request.eviction) {
          return fail;
        }
        // Same source truth, no duplicate merged-row count.
        return PatientHistoryOutcome(merged:0,ok:outcome.ok,capped:outcome.capped);
      }
      if (!ctx.isOnline()) return fail;
      if (_coldHistoryFresh(request)) {
        return const PatientHistoryOutcome(merged: 0, ok: true, capped: false);
      }
      final flight = Completer<PatientHistoryOutcome>();
      _coldHistoryFlights[request] = flight;
      final generation = _coldHistoryGeneration;
      bool current() {
        try {
          return !ctx.isStaleEpoch && ctx.replicationAdmitted &&
              !ctx.sparseReplication && isHistoryOnOpenEnabled() &&
              ctx.db.getOwnerUid()==request.owner && generation==_coldHistoryGeneration &&
              coldHistoryEvictionGeneration(ctx.db)==request.eviction;
        } catch (_) { return false; }
      }
      unawaited(() async {
        var result = fail;
        try {
          final found = await (t as ColdPatientReadTransport).fetchPatientHistory(
              key:request.key,name:request.name);
          if (!current()) return;
          final capped = found.length>=kPatientHistoryRowCap;
          var merged = 0;
          try {
            merged = await mergePageInBatches(ctx,found,isCurrent:current);
          } on IncompleteMergePageException catch (error) {
            merged = error.merged;
            if (current() && merged>0) {
              _notifyProjection((merged:merged,reason:'cold-history'));
            }
            result = PatientHistoryOutcome(merged:merged,ok:false,capped:capped);
            return;
          } catch (_) {
            result = PatientHistoryOutcome(merged:merged,ok:false,capped:capped);
            return;
          }
          if (!current()) return;
          if (!capped) _markColdHistory(request);
          if (merged>0) _notifyProjection((merged:merged,reason:'cold-history'));
          result = PatientHistoryOutcome(merged:merged,ok:true,capped:capped);
        } catch (_) {
          // Never stamp on failed or incomplete responses.
        } finally {
          if (identical(_coldHistoryFlights[request],flight)) {
            _coldHistoryFlights.remove(request);
          }
          if (!flight.isCompleted) flight.complete(current()?result:fail);
        }
      }());
      return await flight.future;
    } catch (_) { return fail; }
  }

  /// م475/ه-2 — صفحةُ بحثٍ خادميٍّ مقسَّمٍ (اسم/هاتف/رقم ملف)، تُدمَج محلياً.
  /// لا ترمي أبداً (تعيد صفحةً فارغةً عند أيِّ عطل).
  Future<ServerSearchPage> searchServerPatients({
    required String query,
    String? afterId,
    int limit = 25,
  }) async {
    try {
      if (!ctx.replicationAdmitted || ctx.sparseReplication ||
          !isColdNameSearchEnabled()) {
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

  String _coldHistoryMetaKey(_ColdHistoryRequest request) =>
      '$coldHistMetaPrefix${request.key.isNotEmpty?request.key:request.name}';

  /// Old timestamps did not identify the exact request pair or owner.
  void _markColdHistory(_ColdHistoryRequest request) {
    if (ctx.isStaleEpoch || ctx.db.getOwnerUid()!=request.owner || request.eviction==null) {
      return;
    }
    try {
      setMetaValue(ctx.db,_coldHistoryMetaKey(request),jsonEncode({
        'version':2,'owner':request.owner,'key':request.key,'name':request.name,
        'epoch':ctx.accountEpoch,'eviction':request.eviction,
        'at':DateTime.now().millisecondsSinceEpoch,
      }),request.owner??'');
    } catch (_) {/* lost stamp is a safe extra fetch */}
  }

  bool _coldHistoryFresh(_ColdHistoryRequest request) {
    if (request.eviction==null) return false;
    try {
      final row = ctx.db.queryFirst('SELECT value,user_id FROM sync_meta WHERE key=?',
          [_coldHistoryMetaKey(request)]);
      if (row==null || row['user_id']!=(request.owner??'')) return false;
      final proof = jsonDecode('${row['value']}');
      if (proof is! Map || proof['version']!=2 || proof['owner']!=request.owner ||
          proof['key']!=request.key || proof['name']!=request.name ||
          proof['epoch']!=ctx.accountEpoch || proof['eviction']!=request.eviction ||
          proof['at'] is! int) {
        return false;
      }
      final age = DateTime.now().millisecondsSinceEpoch-(proof['at'] as int);
      return age>=0 && age<coldHistTtlMs;
    } catch (_) { return false; }
  }

  bool isColdHistoryLoading(String key) {
    if (ctx.isStaleEpoch) return false;
    try {
      final owner = ctx.db.getOwnerUid();
      final eviction = coldHistoryEvictionGeneration(ctx.db);
      return _coldHistoryFlights.keys.any((request)=>request.owner==owner &&
          request.eviction==eviction &&
          (request.key.isNotEmpty?request.key:request.name)==key.trim());
    } catch (_) { return false; }
  }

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
        phase: _running ? 'running' : (_lastPhase ?? 'idle'),
        cursor: ctx.sparseReplication ? null : getCursor(ctx),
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
