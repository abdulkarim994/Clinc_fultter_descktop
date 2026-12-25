/// ============================================================================
///  م-مرحلة6 — **قراءةُ المواعيد بنطاقٍ تاريخي + جلبُ الأسبوع البعيد +
///  شارة «بانتظار الرفع»** (هاتفاً وسطحَ مكتب)
/// ============================================================================
///
/// ## ① النطاق بدل الجدول كلِّه (الهاتف)
/// كان تبويبُ الهاتف يقرأ `appointments.getAll()` كاملاً. الآن يقرأ:
///   • الأسبوعَ الحاليَّ + الأسبوعين التاليين ([kApptDefaultWeeks]) — أسابيعُ
///     تقويميةٌ تبدأ بالسبت (`weekStartOf`)؛
///   • + نافذةَ الشريط الذي ينتقل إليه المستخدم (أسبوعان من أسبوع اليوم
///     المختار) إن كانت خارج ما سبق.
/// كلاهما عبر `getByDateRange` القائمة في المستودع. و«القادمة» تُقرأ من
/// `getUpcoming` (من اليوم فصاعداً) فلا تتقلّص للنطاق، وبحثُ ملف المريض
/// (`getByPatientId`) لم يُمَس.
///
/// ## ② الأسبوع خارج التغطية المحلية
/// [ApptWeekLoader] يجلب **ذلك الأسبوعَ وحده** من الخادم
/// (`fetch_entity_range` — `data/sync/range_fetch.dart`) ويدمجه بـ`mergePage`
/// فيُخزَّن محلياً، ويسجّله في `sync_meta` فلا يُعاد جلبه. بلا اتصال:
/// «غير محمّل — يحتاج اتصال». أثناء الجلب: مؤشّر تحميل.
///
/// ## ③ «بانتظار الرفع»
/// صفُّ موعدٍ `_dirty = 1` (كُتب محلياً ولم يُقِرّه الخادم بعد) يحمل شارةً
/// صغيرةً على بطاقته — ولا نصَّ «حُفظ في السحابة» قبل الإقرار.
library;

import 'dart:async' show unawaited;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart'
    show
        appConfigProvider,
        reposProvider,
        syncContextProvider,
        syncEngineProvider,
        transportProvider;
import '../../core/utils/js_compat.dart';
import '../../core/utils/week_start.dart';
import '../../data/cloud/supabase_range_fetch.dart'
    show SupabaseEntityRangeFetch;
import '../../data/cloud/supabase_transport.dart' show SupabaseTransport;
import '../../data/repositories/appointments_repository.dart'
    show AppointmentsRepository;
import '../../data/sync/context.dart' show SyncContext;
import '../../data/sync/engine.dart' show EngineStatus;
import '../../data/sync/range_fetch.dart';
import 'appointments_logic.dart' show JMap;
import 'appointments_tab.dart' show apptRevProvider;

/// عددُ الأسابيع المحمّلة افتراضياً: الحالي + أسبوعان.
const int kApptDefaultWeeks = 3;

/// أيامُ شريط الهاتف: أسبوعان تقويميان (سبت→جمعة ×2).
const int kApptStripDays = 14;

/// سقفُ «القادمة» من المستودع (المرشِّح الأصليُّ يأخذ 12 بعد الفلترة).
const int kApptUpcomingLimit = 500;

/// الكيانُ المجلوب.
const String kApptEntity = 'appointments';

/// نصُّ الأسبوع غير المحمّل دون اتصال.
const String kApptWeekOfflineText = 'غير محمّل — يحتاج اتصال';

/// نصُّ شارة الصفِّ غير المرفوع.
const String kApptPendingLabel = 'بانتظار الرفع';

// ══════════════════════════ النطاق ══════════════════════════

/// نافذةُ قراءة الهاتف: الافتراضي [from..to] + نافذةُ الشريط [extraFrom..
/// extraTo] إن خرجت عنه (وإلا null).
typedef ApptWindow = ({
  String from,
  String to,
  String? extraFrom,
  String? extraTo,
});

/// يحسب نافذة القراءة. [today] و[stripStart] نصوص `YYYY-MM-DD`.
ApptWindow apptPhoneWindow({
  required String today,
  required String stripStart,
  int startWeekday = DateTime.saturday,
}) {
  final from = weekStartYmd(today, startWeekday: startWeekday);
  final to = addDaysYmd(from, kApptDefaultWeeks * 7 - 1);
  final sFrom = weekStartYmd(stripStart, startWeekday: startWeekday);
  final sTo = addDaysYmd(sFrom, kApptStripDays - 1);
  final inside = sFrom.compareTo(from) >= 0 && sTo.compareTo(to) <= 0;
  return (
    from: from,
    to: to,
    extraFrom: inside ? null : sFrom,
    extraTo: inside ? null : sTo,
  );
}

/// صفوفُ النافذة من المستودع (`getByDateRange` فقط — لا `getAll`)، بلا
/// تكرارٍ عند تداخل النطاقين، مرتّبةً بالتاريخ ثم الوقت.
List<JMap> apptRowsForWindow(AppointmentsRepository repo, ApptWindow w) {
  final seen = <String>{};
  final out = <JMap>[];
  void addAll(Iterable<Map<String, Object?>> rows) {
    for (final r in rows) {
      if (seen.add('${r['id']}')) out.add(r);
    }
  }

  addAll(repo.getByDateRange(w.from, w.to).cast<Map<String, Object?>>());
  final ef = w.extraFrom;
  final et = w.extraTo;
  if (ef != null && et != null) {
    addAll(repo.getByDateRange(ef, et).cast<Map<String, Object?>>());
    out.sort((a, b) {
      final c = '${a['date'] ?? ''}'.compareTo('${b['date'] ?? ''}');
      return c != 0 ? c : '${a['time'] ?? ''}'.compareTo('${b['time'] ?? ''}');
    });
  }
  return out;
}

/// صفوفُ تبويب الهاتف لشريطٍ يبدأ بـ[stripStart] (مفتاح العائلة).
/// يُبطَل بنبضة `apptRev` كجدول المواعيد القديم حرفياً.
final apptPhoneRangeRowsProvider =
    Provider.autoDispose.family<List<JMap>, String>((ref, stripStart) {
  ref.watch(apptRevProvider);
  final sw = weekStartWeekdayOf(ref.watch(appConfigProvider));
  final w = apptPhoneWindow(
    today: getCurrentDate(),
    stripStart: stripStart,
    startWeekday: sw,
  );
  return apptRowsForWindow(ref.watch(reposProvider).appointments, w);
});

/// «القادمة» من اليوم فصاعداً (لا تتقلّص لنطاق الشريط).
final apptUpcomingRowsProvider = Provider.autoDispose<List<JMap>>((ref) {
  ref.watch(apptRevProvider);
  return ref
      .watch(reposProvider)
      .appointments
      .getUpcoming(kApptUpcomingLimit)
      .cast<Map<String, Object?>>();
});

// ══════════════════════════ «بانتظار الرفع» ══════════════════════════

/// هل الصفُّ كُتب محلياً ولم يُقِرّه الخادم بعد؟ (`_dirty = 1`). الصفوفُ
/// المشتقة من السجلات (`_src = 'rec'`) ليست صفوفَ مواعيد ⇒ لا.
bool apptPendingUpload(JMap a) =>
    a['_src'] != 'rec' && jsNumber(a['_dirty']) == 1;

/// شارةٌ صغيرة «بانتظار الرفع». [compact] = أيقونةٌ فقط (بطاقاتٌ ضيّقة).
class ApptPendingBadge extends StatelessWidget {
  const ApptPendingBadge({super.key, this.compact = false});

  final bool compact;

  @override
  Widget build(BuildContext context) {
    const color = Color(0xFFB45309);
    return Tooltip(
      message: kApptPendingLabel,
      child: Container(
        padding: EdgeInsets.symmetric(horizontal: compact ? 2 : 5, vertical: 1),
        decoration: BoxDecoration(
          color: color.withValues(alpha: .12),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: color.withValues(alpha: .35), width: .6),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.cloud_upload_outlined,
                size: compact ? 10 : 11, color: color),
            if (!compact) ...[
              const SizedBox(width: 3),
              const Text(
                kApptPendingLabel,
                style: TextStyle(
                  fontSize: 9.5,
                  fontWeight: FontWeight.w700,
                  color: color,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// جسرُ إقرار الدفع: دورةُ مزامنةٍ اكتملت ودفعت صفوفاً ⇒ نبضة `apptRev`
/// فتختفي شارةُ «بانتظار الرفع» فور الإقرار (لا عند إعادة بناءٍ عارضة).
/// إسقاطُ السحب لا ينبض إلا عند الدمج، والدفعُ وحدَه لم يكن ينبض شيئاً.
/// أفضلُ جهد: تعذُّر بناء المحرك (بيئةٌ بلا مزامنة) ⇒ false بلا رمي.
final apptPushAckBridgeProvider = Provider<bool>((ref) {
  try {
    final engine = ref.watch(syncEngineProvider);
    final rev = ref.read(apptRevProvider.notifier);
    void onStatus(EngineStatus s) {
      if (s.phase == 'complete' && (s.pushed ?? 0) > 0) {
        try {
          rev.state++;
        } catch (_) {/* حاويةٌ مُغلقة */}
      }
    }

    engine.statusListeners.add(onStatus);
    ref.onDispose(() => engine.statusListeners.remove(onStatus));
    return true;
  } catch (_) {
    return false;
  }
});

// ══════════════════════════ جلبُ الأسبوع البعيد ══════════════════════════

/// قناةُ جلب النطاق للتطبيق: Supabase ⇒ المحوّل؛ نقلٌ ينفّذ الواجهةَ
/// نفسَها ⇒ هو؛ وإلا (الوضع المحلي بالخادم المزيّف) ⇒ null = المحليُّ هو
/// الحقيقة كلُّها فلا «غير محمّل» أبداً. تتجاوزه الاختبارات بنظيرٍ عدّاد.
final apptRangeFetcherProvider = Provider<EntityRangeFetchTransport?>((ref) {
  final t = ref.watch(transportProvider);
  if (t is EntityRangeFetchTransport) return t as EntityRangeFetchTransport;
  if (t is SupabaseTransport) {
    final f = SupabaseEntityRangeFetch(t);
    ref.onDispose(f.close);
    return f;
  }
  return null;
});

/// هل أسبوعُ [weekStart] مغطّى محلياً؟ (لا جلبَ مطلوب.)
///  • لا قناةَ جلب ⇒ نعم (الوضع المحلي).
///  • ضمن النافذة الافتراضية (الحالي + أسبوعان) ⇒ نعم — يصلها السحبُ العادي.
///  • جُلب سابقاً (مسجَّلٌ في `sync_meta`) ⇒ نعم — والسحبُ يبقيه محدَّثاً.
bool apptWeekCovered({
  required SyncContext ctx,
  required EntityRangeFetchTransport? fetcher,
  required String weekStart,
  required String today,
  int startWeekday = DateTime.saturday,
}) {
  // A sparse patient cursor and a legacy range watermark never certify
  // global week coverage. Sparse UI uses the ephemeral calendar transport.
  if (ctx.sparseReplication) return false;
  if (fetcher == null) return true;
  final from = weekStartYmd(today, startWeekday: startWeekday);
  final to = addDaysYmd(from, kApptDefaultWeeks * 7 - 1);
  if (weekStart.compareTo(from) >= 0 && weekStart.compareTo(to) <= 0) {
    return true;
  }
  return isWeekFetched(ctx, kApptEntity, weekStart);
}

/// يضمن تحميل أسبوعٍ **واحد**: مغطّى (النافذة الافتراضية أو مجلوبٌ سابقاً)
/// ⇒ لا نداءَ للخادم ويعيد `loaded`. وإلا يجلب `[weekStart..weekStart+6]`
/// وحده ويدمجه ويسجّله في `sync_meta` عند النجاح — فلا يُعاد جلبه.
/// النتيجة: loaded | offline | failed | unsupported. لا يرمي.
Future<RangeLoadResult> ensureApptWeekLoaded(
  SyncContext ctx,
  EntityRangeFetchTransport? fetcher, {
  required String weekStart,
  required String today,
  int startWeekday = DateTime.saturday,
}) async {
  // Never silently merge broad date-range rows into sparse canonical tables,
  // even if a legacy caller accidentally invokes this helper.
  if (ctx.sparseReplication) return RangeLoadResult.failed;
  if (apptWeekCovered(
    ctx: ctx,
    fetcher: fetcher,
    weekStart: weekStart,
    today: today,
    startWeekday: startWeekday,
  )) {
    return RangeLoadResult.loaded;
  }
  final r = await loadEntityRange(
    ctx,
    fetcher,
    entity: kApptEntity,
    from: weekStart,
    to: weekEndYmd(weekStart),
  );
  if (r.result == RangeLoadResult.loaded) {
    markWeekFetched(ctx, kApptEntity, weekStart);
  }
  return r.result;
}

/// حالةُ أسبوعٍ غير مغطّى للعرض.
enum ApptWeekStatus { idle, loading, offline, failed }

/// منسّقُ جلب الأسابيع لشاشةٍ واحدة (يملكه `State` الشاشة).
///
/// [ensure] يُنادى من `build` بأسبوع اليوم المختار: إن لم يكن مغطّى ولا
/// جارياً بدأ جلبَه **هو وحده** (لا الأسابيع بينه وبين اليوم). بلا اتصال
/// يُعلَّم «غير محمّل» فوراً بلا نداء، ويُعاد المحاولة عند عودة الاتصال
/// (الشاشة تراقب `onlineProvider`). الفشلُ لا يُعاد آلياً — زرُّ «إعادة».
class ApptWeekLoader {
  final Map<String, ApptWeekStatus> _status = {};

  ApptWeekStatus statusOf(String weekStart) =>
      _status[weekStart] ?? ApptWeekStatus.idle;

  /// إعادةُ المحاولة بعد فشل (زرُّ اللافتة).
  void retry(String weekStart) => _status.remove(weekStart);

  ApptWeekStatus ensure(
    WidgetRef ref,
    String weekStart, {
    required int startWeekday,
    required void Function() onChanged,
  }) {
    final fetcher = ref.read(apptRangeFetcherProvider);
    final ctx = ref.read(syncContextProvider);
    if (apptWeekCovered(
      ctx: ctx,
      fetcher: fetcher,
      weekStart: weekStart,
      today: getCurrentDate(),
      startWeekday: startWeekday,
    )) {
      _status.remove(weekStart);
      return ApptWeekStatus.idle;
    }
    final st = statusOf(weekStart);
    if (st == ApptWeekStatus.loading || st == ApptWeekStatus.failed) return st;
    if (!ctx.isOnline()) {
      _status[weekStart] = ApptWeekStatus.offline;
      return ApptWeekStatus.offline;
    }
    _status[weekStart] = ApptWeekStatus.loading;
    // يُلتقط قبل أيِّ await: الشاشة قد تُغلق أثناء الجلب.
    final rev = ref.read(apptRevProvider.notifier);
    void bump() {
      try {
        rev.state++;
      } catch (_) {/* حاويةٌ مُغلقة */}
    }

    unawaited(_run(ctx, fetcher, weekStart, startWeekday, bump, onChanged));
    return ApptWeekStatus.loading;
  }

  Future<void> _run(
    SyncContext ctx,
    EntityRangeFetchTransport? fetcher,
    String weekStart,
    int startWeekday,
    void Function() bump,
    void Function() onChanged,
  ) async {
    final result = await ensureApptWeekLoaded(
      ctx,
      fetcher,
      weekStart: weekStart,
      today: getCurrentDate(),
      startWeekday: startWeekday,
    );
    switch (result) {
      case RangeLoadResult.loaded:
        _status.remove(weekStart);
      case RangeLoadResult.unsupported:
        _status.remove(weekStart);
      case RangeLoadResult.offline:
        _status[weekStart] = ApptWeekStatus.offline;
      case RangeLoadResult.failed:
        _status[weekStart] = ApptWeekStatus.failed;
    }
    if (result == RangeLoadResult.loaded) bump();
    onChanged();
  }
}

/// لافتةُ حالة الأسبوع (فارغةٌ حين يكون مغطّى).
class ApptWeekBanner extends StatelessWidget {
  const ApptWeekBanner({super.key, required this.status, this.onRetry});

  final ApptWeekStatus status;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    if (status == ApptWeekStatus.idle) return const SizedBox.shrink();
    const amber = Color(0xFFB45309);
    const red = Color(0xFFDC2626);
    final (Key key, Widget lead, String text, Color color) = switch (status) {
      ApptWeekStatus.loading => (
          const Key('appt-range-loading'),
          const SizedBox(
            width: 13,
            height: 13,
            child: CircularProgressIndicator(strokeWidth: 1.8),
          ),
          'جارٍ تحميل هذا الأسبوع من الخادم…',
          amber,
        ),
      ApptWeekStatus.offline => (
          const Key('appt-range-offline'),
          const Icon(Icons.cloud_off_rounded, size: 15, color: amber),
          kApptWeekOfflineText,
          amber,
        ),
      _ => (
          const Key('appt-range-failed'),
          const Icon(Icons.error_outline_rounded, size: 15, color: red),
          'تعذّر تحميل هذا الأسبوع من الخادم',
          red,
        ),
    };
    return Container(
      key: key,
      margin: const EdgeInsets.fromLTRB(4, 2, 4, 6),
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
            child: Text(
              text,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: color,
              ),
            ),
          ),
          if (status == ApptWeekStatus.failed && onRetry != null)
            TextButton(
              key: const Key('appt-range-retry'),
              onPressed: onRetry,
              child: const Text('إعادة المحاولة',
                  style: TextStyle(fontSize: 11.5)),
            ),
        ],
      ),
    );
  }
}
