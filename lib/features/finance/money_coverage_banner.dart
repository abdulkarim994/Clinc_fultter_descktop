/// ============================================================================
///  م-مرحلة5 — **لافتةُ تغطية بيانات المال** (الخزينة · الأرباح · الكشف)
///  هاتفاً (`FinanceSectionScreen`) ومكتباً (`DesktopFinanceScreen` ·
///  `DesktopTreasuryScreen`)
/// ============================================================================
///
/// ## ما تفعله
/// تقرأ الأمديةَ المعروضةَ الآن من [MoneyCoverageRegistry] (يُعلنها مزوّدا المال
/// نفسُهما)، وتسأل لكلٍّ منها [moneyCoverage]:
///   • مغطّى ⇒ لا شيء (لا لافتة).
///   • غيرُ مغطّى ومتصل ⇒ تجلب الناقصَ وحدَه ([ensureMoneyMonthsLoaded]) وتعرض
///     «جارٍ جلب البيانات من السحابة…» — ثم نبضةُ بيانات فيُعاد الحساب.
///   • غيرُ مغطّى وبلا اتصال ⇒ «الأرقام غير مكتملة — يحتاج اتصال»، ويُعاد
///     الجلبُ تلقائياً لحظةَ عودة الاتصال (`onlineProvider`).
///   • تعذّر الجلب ⇒ «تعذّر جلب البيانات…» مع زرِّ «إعادة المحاولة».
///
/// ## 🔴 لماذا «الأرقامُ ظاهرةٌ مع لافتةٍ صريحة» لا «إخفاءُ الأرقام»
/// قرارُ المالك: «لا تُعرض أرقامٌ ناقصةٌ **كأنها نهائية**». والخياران:
///   ١) **إخفاءُ الأرقام**: يمنع المالكَ — بلا اتصال — من رؤية حتى ما سجّله
///      اليومَ على هذا الجهاز (وهو صحيحٌ كاملٌ لليوم)، ويحوّل شاشةً تعمل
///      محلياً إلى شاشةٍ فارغة. وهو نقيضُ «قِس ولا تُخفِ» (م297) الذي يحكم
///      علَمَ `YearReport.complete` في المشروع نفسه.
///   ٢) **الأرقامُ + لافتةٌ ملوّنةٌ فوقها في كلِّ شاشة مال** — المختار: الرقمُ
///      لا يُقرأ نهائياً لأن اللافتةَ تقول نصّاً إنه غيرُ مكتمل، وتختفي فورَ
///      اكتمال الجلب (فلا تنبيهَ كاذبٌ ولا رقمٌ صامت).
/// ⚠️ الطباعةُ من الشاشة أثناء النقص تطبع الأرقامَ الظاهرة — موثَّقٌ في
/// CHANGES كحدٍّ معروف (لا تُعدَّل مساراتُ الطباعة في هذه المرحلة).
library;

import 'dart:async' show unawaited;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/data_revision.dart' show bumpDataRevision;
import '../../app/providers.dart'
    show
        appConfigProvider,
        onlineProvider,
        ratesEnabledProvider,
        syncContextProvider;
import '../../data/sync/context.dart' show SyncContext;
import '../../data/sync/money_coverage.dart'
    show MoneyMonths, ensureMoneyMonthsLoaded, moneyCoverage, monthsIn;
import '../../data/sync/range_fetch.dart'
    show EntityRangeFetchTransport, RangeLoadResult;
import '../../data/sync/transport.dart' show MoneySnapshotTransport;
import '../appointments/appointments_range.dart' show apptRangeFetcherProvider;
import 'money_snapshots.dart' show moneyDoctorPctOf;
import 'money_snapshot_serving.dart'
    show
        moneySnapshotServiceProvider,
        moneySnapshotsFlagProvider,
        snapshotPrefetcherProvider;
import 'money_coverage_registry.dart'
    show MoneyCoverageRegistry, moneyCoverageRegistryProvider;

/// نصوصُ الحالات (ثابتةٌ للاختبارات).
const String kMoneyFetchingText = 'جارٍ جلب البيانات من السحابة…';
const String kMoneyFetchingHint = 'الأرقام المعروضة مؤقتة حتى يكتمل الجلب';
/// R3 — تقدّمُ الجلب بالأشهر.
String moneyFetchProgressText(int done, int total) =>
    'جارٍ جلب الأشهر: $done من $total';

const String kMoneyIncompleteText = 'الأرقام غير مكتملة — يحتاج اتصال';
const String kMoneyFailedText =
    'تعذّر جلب البيانات من السحابة — الأرقام غير مكتملة';

/// حالةُ اللافتة المجمَّعة لكلِّ الأمدية المعروضة.
enum MoneyCoverageView { complete, fetching, incomplete, failed }

enum _RangeState { loading, offline, failed }

/// تجميعُ الحالات: الجلبُ الجاري أولاً، ثم الفشل، ثم النقص بلا اتصال.
MoneyCoverageView aggregateMoneyCoverage({
  required bool anyLoading,
  required bool anyFailed,
  required bool anyOffline,
}) =>
    anyLoading
        ? MoneyCoverageView.fetching
        : anyFailed
            ? MoneyCoverageView.failed
            : anyOffline
                ? MoneyCoverageView.incomplete
                : MoneyCoverageView.complete;

class MoneyCoverageBanner extends ConsumerStatefulWidget {
  const MoneyCoverageBanner({super.key});

  @override
  ConsumerState<MoneyCoverageBanner> createState() =>
      _MoneyCoverageBannerState();
}

class _MoneyCoverageBannerState extends ConsumerState<MoneyCoverageBanner> {
  MoneyCoverageRegistry? _registry;
  final Map<MoneyMonths, _RangeState> _status = {};
  MoneyCoverageView _view = MoneyCoverageView.complete;
  // R3 — أشهرٌ يجري جلبُها في هذه الجولة (الكلُّ / المنجَز).
  final Set<String> _allMonths = {};
  final Set<String> _doneMonths = {};

  @override
  void initState() {
    super.initState();
    try {
      // `a = b..c()` تُقرأ `(a = b)..c()` فتقع الدالةُ على الحقل القابل للـnull.
      final reg = ref.read(moneyCoverageRegistryProvider);
      reg.addListener(_evaluate);
      _registry = reg;
    } catch (_) {/* بيئةٌ بلا حاوية — لا لافتة */}
    // الأمديةُ قد تكون مُعلنةً قبل تركيب اللافتة.
    Future.microtask(_evaluate);
  }

  @override
  void dispose() {
    _registry?.removeListener(_evaluate);
    super.dispose();
  }

  bool _monthSatisfiedBySnapshot(String mo) {
    if (_registry?.requiresRawMonth(mo) ?? false) return false;
    try {
      if (!ref.read(moneySnapshotsFlagProvider)) return false;
      final svc = ref.read(moneySnapshotServiceProvider);
      if (!svc.isOldMonth(mo)) return false;
      final pct = moneyDoctorPctOf(
          ref.read(appConfigProvider), ref.read(ratesEnabledProvider));
      return svc.readValid(mo, pct) != null;
    } catch (_) {
      return false;
    }
  }

  bool _rangeCoveredOrSnapshotted(
    SyncContext ctx,
    EntityRangeFetchTransport fetcher,
    MoneyMonths m,
  ) {
    if (moneyCoverage(ctx, fetcher, m).covered) return true;
    try {
      if (!ref.read(moneySnapshotsFlagProvider)) return false;
      for (final mo in monthsIn(m)) {
        if (!_monthSatisfiedBySnapshot(mo) &&
            !moneyCoverage(ctx, fetcher, (first: mo, last: mo)).covered) {
          return false;
        }
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  void _evaluate() {
    if (!mounted) return;
    final previousTotal = _allMonths.length;
    final previousDone = _doneMonths.length;
    final reg = _registry;
    var next = MoneyCoverageView.complete;
    try {
      final EntityRangeFetchTransport? fetcher =
          ref.read(apptRangeFetcherProvider);
      if (reg != null && fetcher != null) {
        final ctx = ref.read(syncContextProvider);
        final live = reg.live.toSet();
        final liveMonths = {for (final range in live) ...monthsIn(range)};
        _allMonths.retainAll(liveMonths);
        _doneMonths.retainAll(liveMonths);
        var anyLoading = false, anyFailed = false, anyOffline = false;
        for (final m in live) {
          final st = _status[m];
          if (st == _RangeState.loading) {
            anyLoading = true;
            continue;
          }
          if (_rangeCoveredOrSnapshotted(ctx, fetcher, m)) {
            _status.remove(m);
            continue;
          }
          if (st == _RangeState.failed) {
            anyFailed = true;
            continue;
          }
          var online = false;
          try {
            online = ctx.isOnline();
          } catch (_) {/* بوابةٌ عاطلة ⇒ نعدّه بلا اتصال */}
          if (!online) {
            _status[m] = _RangeState.offline;
            anyOffline = true;
            continue;
          }
          _status[m] = _RangeState.loading;
          anyLoading = true;
          _allMonths.addAll(monthsIn(m));
          unawaited(_load(ctx, fetcher, m));
        }
        // أمديةٌ لم تعد معروضة: لا حالةَ لها (إلا جلبٌ جارٍ يُكمل وحده).
        _status.removeWhere(
            (k, v) => !live.contains(k) && v != _RangeState.loading);
        next = aggregateMoneyCoverage(
          anyLoading: anyLoading,
          anyFailed: anyFailed,
          anyOffline: anyOffline,
        );
      }
    } catch (_) {
      next = MoneyCoverageView.complete; // لا لافتةَ كاذبة من عطلٍ داخلي
    }
    if (next == MoneyCoverageView.complete) {
      _allMonths.clear();
      _doneMonths.clear();
    }
    if (mounted && (next != _view || previousTotal != _allMonths.length ||
        previousDone != _doneMonths.length)) {
      setState(() => _view = next);
    }
  }

  Future<void> _load(
    SyncContext ctx,
    EntityRangeFetchTransport fetcher,
    MoneyMonths m,
  ) async {
    // Complete recent months first. Waiting for the entire snapshot queue here
    // kept the counter at 0/12 and blocked even an unrelated monthly report.
    final ms = monthsIn(m).reversed.toList();
    var r = RangeLoadResult.loaded;
    for (final mo in ms) {
      await Future<void>.delayed(Duration.zero);
      if (!mounted || ctx.isStaleEpoch) return;
      if (!(_registry?.live.contains(m) ?? false)) {
        _status.remove(m);
        _evaluate();
        return;
      }
      final one = (first: mo, last: mo);
      // Prefer a verified snapshot for this month only; keep the existing
      // parity/fingerprint guards and never await another report's queue.
      try {
        if (!(_registry?.requiresRawMonth(mo) ?? false) &&
            ref.read(moneySnapshotsFlagProvider) &&
            ctx.transport is MoneySnapshotTransport &&
            !_rangeCoveredOrSnapshotted(ctx, fetcher, one)) {
          final svc = ref.read(moneySnapshotServiceProvider);
          if (svc.isOldMonth(mo)) {
            final pf = ref.read(snapshotPrefetcherProvider);
            final pct = moneyDoctorPctOf(
              ref.read(appConfigProvider),
              ref.read(ratesEnabledProvider),
            );
            pf.request([mo], pct);
            await pf.settleMonths([mo]);
          }
        }
      } catch (_) {
        /* Fall back to this month's raw rows. */
      }
      if (!mounted || ctx.isStaleEpoch) return;
      if (!(_registry?.live.contains(m) ?? false)) {
        _status.remove(m);
        _evaluate();
        return;
      }
      if (!_monthSatisfiedBySnapshot(mo) &&
          !moneyCoverage(ctx, fetcher, one).covered) {
        r = await ensureMoneyMonthsLoaded(ctx, fetcher, one);
        if (r != RangeLoadResult.loaded && r != RangeLoadResult.unsupported) {
          break;
        }
        if (r == RangeLoadResult.loaded && mounted) {
          try {
            bumpDataRevision(ref);
          } catch (_) {
            /* حاويةٌ مُغلقة */
          }
        }
      }
      _doneMonths.add(mo);
      if (mounted) setState(() {});
    }
    switch (r) {
      case RangeLoadResult.loaded:
        // حارسُ الحلقة: «جُلب» ولم يكتمل (حالةٌ لا يُفترض وقوعها) ⇒ فشلٌ
        // ظاهرٌ بزرّ إعادة، لا جلبٌ يتكرّر بلا نهاية.
        if (_rangeCoveredOrSnapshotted(ctx, fetcher, m)) {
          _status.remove(m);
        } else {
          _status[m] = _RangeState.failed;
        }
      case RangeLoadResult.unsupported:
        _status.remove(m);
      case RangeLoadResult.offline:
        _status[m] = _RangeState.offline;
      case RangeLoadResult.failed:
        _status[m] = _RangeState.failed;
    }
    if (!mounted) return;
    // الصفوفُ دُمجت ⇒ نبضةُ بيانات: مزوّدا المال يُعيدان القراءة فيظهر الرقم
    // المكتمل، ثم يُعاد تقييمُ اللافتة (إعادةُ الإعلان تُشعر السجلّ).
    if (r == RangeLoadResult.loaded) {
      try {
        bumpDataRevision(ref);
      } catch (_) {
        /* حاويةٌ مُغلقة */
      }
    }
    _evaluate();
  }

  void _retry() {
    _status.removeWhere((_, v) => v == _RangeState.failed);
    _evaluate();
  }

  @override
  Widget build(BuildContext context) {
    // عودةُ الاتصال ⇒ تُجلب الأمديةُ الناقصةُ تلقائياً.
    ref.listen<bool>(onlineProvider, (prev, next) {
      if (next && prev != next) {
        _status.removeWhere((_, v) => v == _RangeState.offline);
        Future.microtask(_evaluate);
      }
    });
    return MoneyCoverageBannerView(
        view: _view,
        onRetry: _retry,
        done: _doneMonths.length,
        total: _allMonths.length);
  }
}

/// الجزءُ المرئيُّ وحدَه (نقيٌّ — للاختبار بلا مزامنة).
class MoneyCoverageBannerView extends StatelessWidget {
  const MoneyCoverageBannerView(
      {super.key,
      required this.view,
      this.onRetry,
      this.done = 0,
      this.total = 0});

  final int done;
  final int total;

  final MoneyCoverageView view;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    if (view == MoneyCoverageView.complete) return const SizedBox.shrink();
    const amber = Color(0xFFB45309);
    const red = Color(0xFFDC2626);
    final (Key key, Widget lead, String text, String? hint, Color color) =
        switch (view) {
      MoneyCoverageView.fetching => (
          const Key('money-coverage-fetching'),
          const SizedBox(
            width: 13,
            height: 13,
            child: CircularProgressIndicator(strokeWidth: 1.8),
          ),
          total >= 2 ? moneyFetchProgressText(done, total) : kMoneyFetchingText,
          kMoneyFetchingHint,
          amber,
        ),
      MoneyCoverageView.incomplete => (
          const Key('money-coverage-incomplete'),
          const Icon(Icons.cloud_off_rounded, size: 15, color: red),
          kMoneyIncompleteText,
          null,
          red,
        ),
      _ => (
          const Key('money-coverage-failed'),
          const Icon(Icons.error_outline_rounded, size: 15, color: red),
          kMoneyFailedText,
          null,
          red,
        ),
    };
    return Container(
      key: key,
      margin: const EdgeInsets.fromLTRB(8, 6, 8, 4),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: .10),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: .35)),
      ),
      child: Row(
        children: [
          lead,
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  text,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    color: color,
                  ),
                ),
                if (hint != null)
                  Text(
                    hint,
                    style: TextStyle(fontSize: 10.5, color: color),
                  ),
              ],
            ),
          ),
          if (view == MoneyCoverageView.failed && onRetry != null)
            TextButton(
              key: const Key('money-coverage-retry'),
              onPressed: onRetry,
              child: const Text('إعادة المحاولة',
                  style: TextStyle(fontSize: 11.5)),
            ),
        ],
      ),
    );
  }
}
