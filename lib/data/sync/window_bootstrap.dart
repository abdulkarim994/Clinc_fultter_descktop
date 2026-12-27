/// S6 — **المزامنةُ الأولى السريعة** لجهازٍ جديد (`bootstrap_window`).
///
/// جهازٌ لم يسحب قط (لا مؤشّر) يطلب من الخادم **النافذة** فقط: الشهر الحالي والسابق
/// + الديون المفتوحة ومرتبطاتها + المواعيد (من بداية الشهر السابق والمستقبل) + سجلّ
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

import '../cloud/supabase_transport.dart' show TransportException;
import '../cloud/membership_transport.dart' show MembershipRevokedException;
import 'context.dart';
import 'patient_retention.dart' show retainedPreviousMonths;
import 'db_sync.dart' show getMetaValue, setMetaValue;
import 'feature_flags.dart' show isFastFirstSyncEnabled;
import 'local_window.dart' show clearWindowEvicted;
import 'money_coverage.dart' show kMoneyEntities;
import 'pull.dart' show cursorKey, mergePageInBatches;
import 'recovery_reset.dart' show isHotReplayPending;
import 'space_maintenance.dart' show addEvictedIndexInTx;
import 'transport.dart'
    show
        BootstrapWindowPage,
        BootstrapCursor,
        BootstrapWindowTransport,
        BootstrapWindowUnavailable;

/// عتبةُ النافذة `YYYY-MM`: أولُ شهرٍ محلّيٌّ كاملٌ. ما قبلها «بعيدٌ».
const windowFloorKey = 'sync.window.floor.v1';

/// T2 — أرضيّةُ ترقيم الملفّات: أعلى تسلسل رقم ملفٍّ على الخادم وقت التمهيد.
/// سجلُّ المرضى المحلّيُّ جزئيٌّ (0130) فلا يكفي «أعلى المحلّيّ» لمنح رقمٍ حرّ؛
/// المرضى الجدد/المعدَّلون بعدها يصلون بالسحب العاديّ فتبقى الأرضيةُ كافية.
const fileCodeFloorKey = 'filecode.server_floor.v1';

/// عدّادُ فشل التمهيد المتتالي (يُمسح عند النجاح).
const fastBootFailKey = 'sync.fast_boot.fails';

/// كم شهراً قبل العتبة يُوسَم صراحةً في فهرس الإخلاء (ما أقدمُ فتغطّيه العتبة).
const int kWindowIndexMonths = 36;

const int kFastBootMaxFails = 2;
const int kFastBootMonths = retainedPreviousMonths;

final Expando<bool> _unsupported = Expando<bool>('fastBootUnsupported');

String _ym(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}';
String _ymd(DateTime d) => '${_ym(d)}-${d.day.toString().padLeft(2, '0')}';

/// أولُ يومٍ من الشهر قبل [months] شهراً.
DateTime windowSince(DateTime now, [int months = kFastBootMonths]) =>
    DateTime(now.year, now.month - months, 1);

/// أكبرُ حجمِ صفحةٍ يسمح به الخادم (0127: `least(..., 2000)`).
const int kBootstrapPageSize = 2000;
/// Keep the background working set small while the clinic is already usable.
/// The cursor must still cover every open debt, linked payment and booking.
const int kBackgroundBootstrapPageSize = 400;

/// R4 — تقدّمُ التمهيد (للواجهة عبر حالة المحرّك).
/// [stage] 1 = سجلات الشهر الحالي والسابق، 2 = المواعيد وارتباطات الديون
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

// Retry only a server-cancelled read, at the same cursor and snapshot.
// A client-side timeout can leave work running and must not spawn duplicates.
Future<BootstrapWindowPage> _startupPage(
  SyncContext ctx,
  BootstrapWindowTransport transport, {
  required String since,
  required BootstrapCursor after,
  required int? highWater,
  String? apptSince,
}) async {
  for (var retry = 0; ; retry++) {
    if (ctx.isStaleEpoch || !ctx.isOnline()) {
      throw StateError('Inactive startup context');
    }
    try {
      final page = await transport.bootstrapWindow(
        since: since,
        apptSince: apptSince,
        after: after,
        highWater: highWater,
        limit: (after.phase == 6 || after.phase >= 9
            ? kBackgroundBootstrapPageSize
            : kBootstrapPageSize) >> retry,
      );
      if (after.phase == 1 || after.phase == 2) {
        final expected = after.phase == 1 ? 'settings' : 'employees';
        if (page.rows.any((row) => row.entity != expected)) {
          throw const FormatException('Unexpected startup entity');
        }
      }
      return page;
    } on TransportException catch (e) {
      if (e.code != '57014' || retry >= 2) rethrow;
      await Future<void>.delayed(Duration(milliseconds: 250 << retry));
    }
  }
}

/// Load settings and staff before clinical pages. Commit the high-water
/// mark only after all phases. Membership revocation stops the entire cycle.
Future<int?> runWindowBootstrap(
  SyncContext ctx, {
  DateTime? now,
  bool retryStartup = false,
  void Function(BootstrapProgress p)? onProgress,
}) async {
  if (ctx.isStaleEpoch) return null;
  try {
    if (!isFastFirstSyncEnabled()) return null;
    // الإصلاح يعيد كل البيانات الساخنة المتاحة، لا نافذةً انتقائيةً جديدة.
    if (isHotReplayPending(ctx.db)) return null;
    final t = ctx.transport;
    if (t is! BootstrapWindowTransport) return null;
    if (_unsupported[t] == true) return null;
    final n = now ?? DateTime.now();
    final start = windowSince(n);
    final floor = _ym(start);
    final cursor = '${getMetaValue(ctx.db, cursorKey) ?? ''}';
    final upgrade = cursor.isNotEmpty && cursor != '0';
    // The previous release installed a current-month-only window. Widen
    // that exact floor once without ever advancing an existing delta cursor.
    if (upgrade && (getMetaValue(ctx.db, windowFloorKey) != _ym(n) ||
        (int.tryParse(cursor) ?? 0) <= 0)) {
      return null;
    }
    final fails =
        int.tryParse('${getMetaValue(ctx.db, fastBootFailKey) ?? ''}') ?? 0;
    if (fails >= kFastBootMaxFails && !retryStartup) return null;
    if (!ctx.isOnline()) return null;
    if (ctx.isStaleEpoch) return null;

    final coreSinceStr = _ymd(start);
    final apptSince = coreSinceStr;
    final total = bootstrapMonthsTotal();
    var merged = 0;
    var pages = 0;
    var monthsDone = 0;
    var coreDone = false;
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

    int? highWater;
    int? fileFloor;
    final bt = t as BootstrapWindowTransport;

    // ── بلاغ 2026-10-23 23:20 — مرحلتان على **الأطوار** نفسها:
    // (أ) النواة: المرضى/الإعدادات/الموظفون + سجلات الشهرين وتركيباتهما
    //     ومصروفاته وديونُه المؤرَّخةُ فيه + الطابور ⇒ تُعلَن الجاهزيّة فتظهر
    //     الشاشات.
    // (ب) في الخلفية (الدورةُ نفسُها، والواجهةُ تعمل): المواعيد، ثم الديونُ
    //     المفتوحةُ القديمةُ ومرتبطاتُها وما بلا تاريخ (سلسلةُ الخادم من 9).
    // المؤشّرُ = high_water من **أولِ** نداء، ولا يُكتب إلا بعد اكتمال (ب).
    Future<void> runPhase(int phase, {bool chain = false}) async {
      if (ctx.isStaleEpoch) throw StateError('bootstrap_window: stale epoch');
      var cur = BootstrapCursor(phase: phase);
      for (var i = 0; i < 100000; i++) {
        final pg = await _startupPage(
          ctx, bt,
          since: coreSinceStr,
          apptSince: apptSince,
          after: cur,
          highWater: highWater,
        );
        if (ctx.isStaleEpoch) throw StateError('bootstrap_window: stale epoch');
        highWater ??= pg.highWater;
        final pf = pg.maxFileSeq;
        final ff0 = fileFloor;
        if (pf != null && (ff0 == null || pf > ff0)) fileFloor = pf;
        if (pg.rows.isNotEmpty) merged += await mergePageInBatches(ctx, pg.rows);
        if (ctx.isStaleEpoch) throw StateError('bootstrap_window: stale epoch');
        pages++;
        report(coreDone ? 2 : 1, core: coreDone);
        await Future<void>.delayed(Duration.zero); // أسلِم الخيطَ للواجهة
        if (ctx.isStaleEpoch) throw StateError('bootstrap_window: stale epoch');
        final nx = pg.next;
        if (nx == null) return;
        if (!chain && nx.phase != phase) return;
        cur = nx;
        if (i == 99999) throw StateError('bootstrap_window: page cap');
      }
    }

    if (!upgrade) ctx.startupAccessReady = false;
    report(1);
    // A scoped session opens on the calendar. Load appointments and queue
    // before enabling edits. Permissions are only a request optimization.
    // The server still filters and projects every returned row.
    final scope = ctx.clinicPermissions?.call();
    final phases = scope == null
        ? const [1, 2, 0, 3, 4, 5, 7, 8]
        : [
            1, 6, 8, 0,
            if (scope.patientsRecords || scope.finance) ...[3, 4],
            if (scope.finance) ...[5, 7],
          ];
    for (final ph in phases) {
      if (upgrade && !retryStartup && (ph == 1 || ph == 2)) continue;
      await runPhase(ph);
      if (ph == (scope == null ? 2 : 1)) {
        ctx.startupAccessReady = true;
        report(1);
      }
    }
    final hw0 = highWater;
    if (hw0 == null || hw0 <= 0) {
      throw StateError('bootstrap_window: no high_water');
    }
    coreDone = true;
    monthsDone = total;
    report(1, core: true); // ⇐ الشاشاتُ تظهر هنا

    if (scope == null) await runPhase(6);
    if (!upgrade) {
      if (scope == null || scope.finance) {
        await runPhase(9, chain: true); // Includes undated rows and X-rays.
      } else {
        await runPhase(12);
      }
    }
    if (ctx.isStaleEpoch) return null;
    final hw = highWater;
    if (hw == null || hw <= 0) throw StateError('bootstrap_window: no high_water');
    // الأشهر الأقدم تُجلب عند الطلب.
    // الأشهرُ البعيدة + العتبة + المؤشّر — معاً في معاملةٍ واحدة.
    if (upgrade && '${getMetaValue(ctx.db, cursorKey)}' != cursor) return null;
    final months = <String>[];
    for (var k = total; !upgrade && k < kWindowIndexMonths + total; k++) {
      months.add(_ym(DateTime(n.year, n.month - k, 1)));
    }
    ctx.db.transaction(() {
      if (upgrade) {
        for (final entity in kMoneyEntities) {
          if (scope != null && !scope.finance &&
              (!scope.patientsRecords || !const {'records','prosthetics'}.contains(entity))) {
            continue;
          }
          clearWindowEvicted(ctx.db, entity, [floor]);
        }
      } else {
        addEvictedIndexInTx(ctx.db, [
          for (final e in kMoneyEntities)
            for (final m in months) (entity: e, month: m),
        ]);
      }
      setMetaValue(ctx.db, windowFloorKey, floor);
      final ff = fileFloor;
      if (ff != null) {
        final old = int.tryParse('${getMetaValue(ctx.db, fileCodeFloorKey) ?? ''}') ?? 0;
        if (ff > old) setMetaValue(ctx.db, fileCodeFloorKey, '$ff');
      }
      setMetaValue(ctx.db, fastBootFailKey, '0');
      if (!upgrade) setMetaValue(ctx.db, cursorKey, '$hw'); // الأخير: «كلُّ ما دونه مطبَّق»
    });
    monthsDone = total;
    report(1, core: true, done: true);
    return merged;
  } on MembershipRevokedException {
    rethrow;
  } on BootstrapWindowUnavailable {
    if (ctx.isStaleEpoch) return null;
    try {
      _unsupported[ctx.transport] = true;
    } catch (_) {}
    return null;
  } catch (_) {
    if (ctx.isStaleEpoch) return null;
    try {
      final f =
          int.tryParse('${getMetaValue(ctx.db, fastBootFailKey) ?? ''}') ?? 0;
      setMetaValue(ctx.db, fastBootFailKey, '${f + 1}');
    } catch (_) {}
    return null;
  }
}


/// Recover login prerequisites when the window was skipped (existing cursor,
/// hot replay) or interrupted. Never certify clinical coverage or move cursors.
Future<bool> recoverStartupAccess(SyncContext ctx) async {
  final transport = ctx.transport;
  if (ctx.isStaleEpoch || !ctx.isOnline() ||
      transport is! BootstrapWindowTransport) {
    return false;
  }
  final api = transport as BootstrapWindowTransport;
  final now = DateTime.now();
  final since = _ymd(DateTime(now.year, now.month));
  int? water;
  try {
    for (final phase in [1, 2]) {
      var cursor = BootstrapCursor(phase: phase);
      final seen = <(String?, String?)>{};
      while (true) {
        if (ctx.isStaleEpoch || seen.length >= 32 ||
            !seen.add((cursor.a, cursor.b))) {
          return false;
        }
        final page = await _startupPage(
          ctx, api, since: since, after: cursor, highWater: water,
        );
        if (ctx.isStaleEpoch || page.highWater <= 0) return false;
        water ??= page.highWater;
        if (page.rows.isNotEmpty) await mergePageInBatches(ctx, page.rows);
        if (ctx.isStaleEpoch) return false;
        final next = page.next;
        if (next == null || next.phase != phase) break;
        cursor = next;
      }
    }
    return true;
  } on MembershipRevokedException {
    rethrow;
  } catch (_) {
    return false;
  }
}
