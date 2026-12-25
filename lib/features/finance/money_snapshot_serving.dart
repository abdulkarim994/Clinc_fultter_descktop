/// F2 — **خدمةُ اللقطات للشاشات**: التقريرُ السنويُّ وقائمةُ الأرشيف.
///
/// المنطقُ الماليُّ لا يتغيّر: كلُّ رقمٍ يأتي إمّا من اللقطة (التي بُنيت بنفس
/// دوالّ الشاشات — انظر money_snapshots.dart) أو من الحساب الحيّ نفسِه.
///
/// القاعدة لكلِّ شهرٍ في السنة ([MoneySnapshotService.serveMonth]):
///   • ضمن آخر 6 أشهر ⇒ حيٌّ كما هو اليوم.
///   • أقدمُ + لقطةٌ صالحة ⇒ اللقطة (+ مطابقةٌ ظليةٌ عند التطوير/الاختبار).
///   • أقدمُ + بلا لقطةٍ + الصفوفُ محلية ⇒ حيٌّ **وبناءُ اللقطة لاحقاً**
///     (طابورٌ: شهرانِ كحدٍّ أقصى لكلِّ دورةِ مؤقِّت — لا حجبَ للواجهة).
///   • أقدمُ + الصفوفُ غيرُ محلية ⇒ «يلزم جلب»: نرجع إلى المسار القديم كاملاً
///     فيُعلَن المدى للافتة التغطية فتجلب الناقص.
///
/// مفتاحُ الإطفاء: `app.config.moneySnapshots` (الغائبُ = مُشغَّل · `false` =
/// حسابٌ كاملٌ كما كان).
library;

import 'dart:async' show Timer;
import 'dart:collection' show Queue;

import 'package:flutter/foundation.dart' show kReleaseMode;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/data_pulses.dart' show revsForLocalTable;
import '../../app/providers.dart';
import '../../data/cloud/membership_transport.dart' show Membership;
import 'money_snapshot_sync.dart';
import 'money_coverage_registry.dart' show trackMoneyRange;
import '../../core/error_log.dart' show recordError;
import '../../data/db/local_db.dart' show LocalDb, parseRowDataInPlace;
import '../../data/sync/context.dart' show SyncContext;
import '../../data/sync/money_coverage.dart' show moneyCoverage;
import '../../data/sync/space_maintenance.dart' show evictedIndex;
import '../appointments/appointments_range.dart' show apptRangeFetcherProvider;
import '../appointments/appointments_tab.dart' show apptRevProvider;
import '../archive/month_stats.dart' show MonthData;
import '../patients/patients_tab.dart' show patientsRevProvider;
import 'finance_screen.dart' show financeRevProvider;
import 'money_snapshots.dart';
import 'profits_logic.dart';
import 'profits_section.dart' show frozenClinicProfitRows;

typedef JM = Map<String, Object?>;

/// المفتاح مُشغَّلٌ؟ (الغائبُ = نعم.)
final moneySnapshotsFlagProvider = Provider<bool>(
    (ref) => moneySnapshotsEnabled(ref.watch(appConfigProvider)));

/// نسبةُ المطابقة الظلية. تتجاوزها الاختباراتُ/القياسُ.
final moneyShadowRateProvider =
    Provider<double>((ref) => kReleaseMode ? 0.02 : 1.0);

/// نسبةُ الطبيب كما تحسبها شاشةُ الأرباح (مطفأةُ الميزة ⇒ 0).
num moneyDoctorPct(Ref ref) {
  return moneyDoctorPctOf(
      ref.read(appConfigProvider), ref.read(ratesEnabledProvider));
}

/// طابورُ بناءِ اللقطات: شهرانِ لكلِّ دورةِ مؤقِّتٍ، ويُلغى بتخلُّص الحاوية.
class SnapshotBuildQueue {
  SnapshotBuildQueue(this.svc, {this.perTick = 2});
  final MoneySnapshotService svc;
  final int perTick;
  final Queue<(String, num)> _q = Queue();
  final Set<String> _pending = {};
  Timer? _t;
  bool _disposed = false;
  int built = 0;

  int get pending => _q.length;

  void enqueue(String month, num pct) {
    if (_disposed || !_pending.add(month)) return;
    _q.add((month, pct));
    _kick();
  }

  void _kick() {
    if (_t != null || _disposed || _q.isEmpty) return;
    _t = Timer(Duration.zero, () {
      _t = null;
      if (_disposed) return;
      drain(perTick);
      _kick();
    });
  }

  /// يبني حتى [max] أشهرٍ الآن (متزامناً). يُعيد ما بُني. للاختبارات أيضاً.
  int drain(int max) {
    var n = 0;
    while (n < max && _q.isNotEmpty) {
      final (m, pct) = _q.removeFirst();
      _pending.remove(m);
      try {
        // يُعاد الحسابُ على البيانات الحالية لحظةَ التخزين (متزامنٌ بلا
        // تداخل) ⇒ لا لقطةَ بائدة. ويُتحقَّق مجدداً من الشروط.
        if (svc.enabled &&
            svc.isOldMonth(m) &&
            svc.rowsLocal(m) &&
            svc.readValid(m, pct) == null) {
          svc.buildMonth(m, pct);
          built++;
        }
      } catch (e, s) {
        recordError(e, s, context: 'money_snapshots:build');
      }
      n++;
    }
    return n;
  }

  void dispose() {
    _disposed = true;
    _t?.cancel();
    _t = null;
    _q.clear();
    _pending.clear();
  }
}

/// صفوفُ [month] محليةٌ كاملةً؟ **مغلقةُ الفشل**: أيُّ استثناءٍ ⇒ لا. وفهرسُ
/// الإخلاء يُستشار دائماً (حتى بلا قناةِ جلب): شهرٌ مُخلى ⇒ غيرُ محلي.
bool _rowsLocal(Ref ref, String month) {
  try {
    final repos = ref.read(reposProvider);
    final evicted = evictedIndex(repos.db).any((e) => e.month == month);
    final f = ref.read(apptRangeFetcherProvider);
    if (f == null) return !evicted; // بلا قناةٍ: المحليُّ كلُّ الحقيقة إلا المُخلى
    final ctx = ref.read(syncContextProvider);
    return moneyCoverage(ctx, f, (first: month, last: month)).covered;
  } catch (_) {
    return false;
  }
}

final moneySnapshotServiceProvider = Provider<MoneySnapshotService>((ref) {
  final repos = ref.watch(reposProvider);
  final svc = MoneySnapshotService(
    repos,
    enabled: () => ref.read(moneySnapshotsFlagProvider),
    rowsPresent: (m) => _rowsLocal(ref, m),
    shadowSampleRate: ref.read(moneyShadowRateProvider),
    buildOnServe: false,
  );
  return svc;
});

final snapshotBuildQueueProvider = Provider<SnapshotBuildQueue>((ref) {
  final q = SnapshotBuildQueue(ref.watch(moneySnapshotServiceProvider));
  ref.onDispose(q.dispose);
  return q;
});


// ═══════════════════════════════════════════════════════════════════════
//  R2 — لقطاتُ الخادم: تنزيلٌ قبل الجلب الخام + رفعٌ بعد المزامنة
// ═══════════════════════════════════════════════════════════════════════

/// ينزّل لقطاتِ أشهرٍ ناقصةٍ من الخادم مرةً لكلِّ شهرٍ في الجلسة (فلا حلقةَ
/// إن لم يملكها الخادم)، ثم ينبّه الواجهة لتعيد القراءة.
class SnapshotPrefetcher {
  SnapshotPrefetcher(this.read, this.onChanged, {this.serverCalc});

  /// T4 — إعداداتُ حسابِ الخادم (null ⇒ مُطفأ).
  final ServerCalcOptions? Function()? serverCalc;
  final ({SyncContextLike ctx, MoneySnapshotService svc}) Function() read;
  final void Function() onChanged;
  final Set<String> attempted = {};
  final List<Future<void>> _inflight = [];
  final Map<String, Future<void>> _monthInflight = {};

  bool get busy => _inflight.isNotEmpty;

  void request(Iterable<String> months, num pct) {
    final fresh = [for (final m in months) if (!attempted.contains(m)) m];
    if (fresh.isEmpty) return;
    attempted.addAll(fresh);
    final f = Future<void>(() async {
      try {
        final r = read();
        final owner = r.ctx.db.getOwnerUid();
        var evidenceChanged = false;
        final got = await downloadMoneySnapshots(r.ctx, r.svc, fresh, pct,
            serverCalc: serverCalc?.call(),
            onEvidenceChanged: () => evidenceChanged = true);
        // A concurrent unrelated cache write / cursor advance may invalidate
        // one clean snapshot read. Retry once with fresh evidence before
        // downloading raw history. Do not retry genuine absence or failures.
        if (evidenceChanged && !r.ctx.isStaleEpoch &&
            r.ctx.db.getOwnerUid() == owner) {
          final rest = [for (final m in fresh) if (!got.contains(m)) m];
          if (rest.isNotEmpty) {
            got.addAll(await downloadMoneySnapshots(r.ctx, r.svc, rest, pct,
                serverCalc: serverCalc?.call()));
          }
        }
        if (got.isNotEmpty) onChanged();
      } catch (_) {
        /* أفضلُ جهد */
      }
    });
    _inflight.add(f);
    for (final m in fresh) {
      _monthInflight[m] = f;
    }
    f.whenComplete(() {
      _inflight.remove(f);
      for (final m in fresh) {
        if (identical(_monthInflight[m], f)) _monthInflight.remove(m);
      }
    });
  }

  /// ينتظر التنزيلات الجارية (للافتة التغطية: لا جلبَ خاماً قبلها).
  Future<void> settle() async {
    while (_inflight.isNotEmpty) {
      await Future.wait(List.of(_inflight));
    }
  }

  /// Wait only for the requested months, without holding the selected year
  /// behind an unrelated archive/comparison download.
  Future<void> settleMonths(Iterable<String> months) async {
    final pending = <Future<void>>{
      for (final month in months)
        ?_monthInflight[month],
    };
    await Future.wait(pending);
  }
}

typedef SyncContextLike = SyncContext;

final snapshotPrefetcherProvider = Provider<SnapshotPrefetcher>((ref) {
  return SnapshotPrefetcher(
    () => (
      ctx: ref.read(syncContextProvider),
      svc: ref.read(moneySnapshotServiceProvider)
    ),
    () {
      try {
        for (final p in revsForLocalTable(null)) {
          ref.read(p.notifier).state++;
        }
      } catch (_) {/* حاويةٌ مُخلّصة */}
    },
    serverCalc: () => ServerCalcOptions(
      // كالرفع (T1): العضويةُ المجهولةُ مسموحة؛ الخادمُ يقصر العضوَ على عياداته.
      isOwner: () => !ref.read(membershipProvider).isMember,
      enabled: () => serverMoneyCalcEnabled(ref.read(appConfigProvider)),
      verifyMonths: () {
        final svc = ref.read(moneySnapshotServiceProvider);
        final n = DateTime.now();
        String ym(DateTime d) =>
            '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}';
        return {
          ...localOldMoneyMonths(ref.read(reposProvider).db, svc),
          ym(n),
          ym(DateTime(n.year, n.month - 1, 1)),
        };
      },
    ),
  );
});

/// أشهرٌ قديمةٌ محليةٌ (مرشّحاتُ الرفع).
List<String> localOldMoneyMonths(LocalDb db, MoneySnapshotService svc) {
  // مسحٌ فهرسيٌّ «قافزٌ»: MIN(date) ≥ بدايةِ الشهر التالي — بحثةٌ لكل شهرٍ
  // موجودٍ بدل DISTINCT على الجدول كلِّه (يعتمد فهارسَ date).
  final oc = db.ownerClause();
  final cutoff = svc.windowStartMonth();
  final set = <String>{};
  for (final t in const ['records', 'prosthetics', 'expenses']) {
    var cur = '0000-01';
    for (var guard = 0; guard < 2400; guard++) {
      final r = db.queryFirst(
          'SELECT MIN(date) d FROM $t WHERE date >= ? AND date < ?${oc.sql}',
          [cur, cutoff, ...oc.params]);
      final d = '${r?['d'] ?? ''}';
      if (d.length < 7) break;
      final m = d.substring(0, 7);
      if (RegExp(r'^\d{4}-\d{2}$').hasMatch(m)) set.add(m);
      final y = int.tryParse(m.substring(0, 4)) ?? 0;
      final mo = int.tryParse(m.substring(5, 7)) ?? 12;
      cur = mo >= 12
          ? '${(y + 1).toString().padLeft(4, '0')}-01'
          : '${y.toString().padLeft(4, '0')}-${(mo + 1).toString().padLeft(2, '0')}';
    }
  }
  return set.toList()..sort();
}

/// T1 — مجهولةُ العضوية ⇒ مسموح؛ يُتخطّى العضوُ المعروفُ فقط.
/// (تبقى للاختبارات وتوصيف السياسة؛ لم يعد في الإنتاج رافعٌ من العميل.)
bool snapshotUploadAllowed(Membership? m) => m == null || !m.isMember;

// 0134 — أُزيل رافعُ اللقطات من العميل: البناءُ صار على الخادم عبر pg_cron
// (build_money_snapshots)، والعميلُ يقرأ get_money_snapshots فقط. سببُ الإزالة:
// الرفعُ كان يفشل دائماً بسقف 8 ثوانٍ مقابل 21–30 ثانية، فيُعاد كلَّ دورة.

/// تقريرُ سنةٍ مخدومٌ + صفوفُ عياداتها.
typedef YearProfitView = ({
  YearReport report,
  List<ClinicProfitRow> clinicRows,
  int snapshotMonths,
  int liveMonths,
});

typedef YearKey = ({String year, num pct});

/// R3 — خدمةُ السنة الخام (تُشارك بين العرض والأشهر المعلّقة). null ⇔ المفتاح
/// مطفأ. لا تُسجّل مدىً ولا تجلب شيئاً (الجلبُ للافتة التغطية وحدها).
final yearServeProvider = Provider.autoDispose
    .family<YearServe?, YearKey>((ref, key) {
  if (!ref.watch(moneySnapshotsFlagProvider)) return null;
  // نفسُ النبضات التي يراقبها المصدرُ الكامل — فلا يُفقد إبطال.
  ref.watch(patientsRevProvider);
  ref.watch(financeRevProvider);
  ref.watch(apptRevProvider);
  final cfg = ref.watch(appConfigProvider);
  final svc = ref.watch(moneySnapshotServiceProvider);
  final queue = ref.watch(snapshotBuildQueueProvider);
  final ys = svc.serveYear(key.year, key.pct,
      frozenRowsOf: (m) => frozenClinicProfitRows(cfg, m));
  for (final m in ys.months) {
    if (m.source == MoneySource.live && svc.isOldMonth(m.month)) {
      queue.enqueue(m.month, key.pct);
    }
  }
  return ys;
});

/// Only the displayed year registers a load. Comparison years stay read-only;
/// coverage registration does not read or decode raw annual tables.
final yearProfitCoverageProvider = Provider.autoDispose.family<void, String>(
  (ref, year) => trackMoneyRange(
    ref,
    '$year-01',
    '${(int.parse(year) + 1).toString().padLeft(4, '0')}-01',
  ),
);

/// R3 — الأشهرُ التي ما زالت ناقصةً محلياً (تُعرض «…» لا «—»).
/// فارغةٌ ⇒ السنةُ مكتملة (أو المفتاحُ مطفأ).
final yearPendingMonthsProvider = Provider.autoDispose
    .family<Set<String>, YearKey>((ref, key) {
  final ys = ref.watch(yearServeProvider(key));
  return ys == null ? const <String>{} : ys.needsFetchMonths.toSet();
});

/// null ⇔ شهرٌ ناقصٌ محلياً يلزم جلبُه (أو المفتاح مطفأ).
/// R3: لا يُسجَّل به أيُّ جلب — فالسنةُ السابقةُ للمقارنة تُقرأ منه فقط.
final yearProfitsProvider = Provider.autoDispose
    .family<YearProfitView?, YearKey>((ref, key) {
  final ys = ref.watch(yearServeProvider(key));
  if (ys == null) return null;
  final rep = ys.report;
  if (rep == null) return null;
  return (
    report: rep,
    clinicRows: ys.clinicRows,
    snapshotMonths:
        ys.months.where((m) => m.source == MoneySource.snapshot).length,
    liveMonths: ys.months.where((m) => m.source == MoneySource.live).length,
  );
});

// ═══════════════════════════════════════════════════════════════════════
//  الأرشيف
// ═══════════════════════════════════════════════════════════════════════

/// أشهرُ الأرشيف: `DISTINCT` من القاعدة (سجلاتٌ + تركيبات) ∪ أشهرُ اللقطات
/// الصالحة (أشهرٌ أُخليت صفوفُها). تنازلياً — كـ`monthsOf`.
List<String> archiveMonthIndex(LocalDb db, MoneySnapshotService svc) {
  final oc = db.ownerClause();
  final set = <String>{};
  for (final t in const ['records', 'prosthetics']) {
    final rows = db.query(
        'SELECT DISTINCT substr(date, 1, 7) m FROM $t '
        "WHERE _deleted = 0 AND date IS NOT NULL AND length(date) >= 7${oc.sql}",
        oc.params);
    for (final r in rows) {
      final m = '${r['m'] ?? ''}';
      if (m.length == 7) set.add(m);
    }
  }
  final owner = db.getOwnerUid() ?? '';
  final snaps = db.query(
      'SELECT DISTINCT month FROM money_snapshots WHERE owner_uid = ? '
      "AND stale = 0 AND clinic_key = '*'",
      [owner]);
  for (final r in snaps) {
    final m = '${r['month'] ?? ''}';
    if (m.length == 7) set.add(m);
  }
  return set.toList()..sort((a, b) => b.compareTo(a));
}

/// أرقامُ الأرشيف لكلِّ الأشهر من اللقطات/الحيّ. null لشهرٍ يلزم جلبُه ⇒
/// يُحذف من القائمة (لا رقمَ ناقصٌ).
Map<String, MonthData> archiveDataFor(
    List<String> months, MoneySnapshotService svc, SnapshotBuildQueue queue, num pct) {
  final out = <String, MonthData>{};
  for (final m in months) {
    final s = svc.serveMonth(m, pct);
    if (s.source == MoneySource.live && svc.isOldMonth(m)) {
      queue.enqueue(m, pct);
    }
    final d = svc.archiveMonth(m, pct, served: s);
    if (d != null) out[m] = d;
  }
  return out;
}

/// ديونُ تفصيلِ شهرٍ في الأرشيف: ما تُشير إليه سجلاتُ الشهر (من القراءة
/// المقصورة) ∪ **كلُّ الديون غير المسدَّدة** (قائمةُ الطباعة) ∪ ديونُ تاريخ
/// الشهر. الديونُ لا تُبرَّد ولا تُقصَّر — هذا مسارٌ مقصورٌ بلا مسحٍ كامل.
List<JM> archiveDetailDebts(
    MoneySnapshotService svc, String month, List<JM> referenced) {
  final db = svc.db;
  final oc = db.ownerClause();
  final rows = db.query(
      'SELECT * FROM debts WHERE _deleted = 0 AND '
      "(COALESCE(json_extract(data, '\$.status'), '') <> 'paid' "
      "OR substr(json_extract(data, '\$.date'), 1, 7) = ?)${oc.sql}",
      [month, ...oc.params]);
  final byId = <String, JM>{
    for (final d in referenced) '${d['id']}': d,
  };
  for (final r in rows) {
    final d = parseRowDataInPlace(Map<String, Object?>.from(r));
    byId.putIfAbsent('${d['id']}', () => d);
  }
  return byId.values.toList();
}
