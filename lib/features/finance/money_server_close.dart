/// ربط الأرباح الشهرية/السنوية بفهرس الإقفال على الخادم
/// (`get_money_months` / `get_money_year`).
///
/// قواعد السلامة (المال أولاً):
///  • لا يُخزَّن ولا يُعدَّل أي رقم: هذه قراءة فقط لعرض أشهر **مقفلة** وغير
///    معلّقة بإعادة فتح.
///  • الصيغة نفسها صيغة اللقطات (calc v3): يمرّ كل شهر على
///    [parseMoneySnapshotRows] الصارم؛ أي فشل تحليل ⇒ الشهر يسقط إلى المسار
///    المحلي القديم (احتياطي).
///  • أي فرق في نسبة الطبيب عن المستعملة محلياً ⇒ المسار القديم.
///  • فشل الخادم/انقطاع ⇒ المسار القديم، بلا رسالة خطأ.
///  • مفتاح الإطفاء: `app.config.moneyServerClose = false`.
library;

import 'dart:async' show Timer;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/error_log.dart' show recordError;
import '../../core/money.dart' show fromCents, toCents;
import '../../data/cloud/money_close_transport.dart';
import '../../data/sync/transport.dart' show ServerSnapshotRow;
import 'money_snapshots.dart';
import 'profits_logic.dart';

/// الغائب ⇒ مُشغَّل. `false` فقط ⇒ مطفأ. أي نوع آخر ⇒ مطفأ (لا نثق بما لا نفهم).
bool moneyServerCloseEnabled(Map<String, Object?> config) {
  final v = config['moneyServerClose'];
  if (v == null) return true;
  return v is bool && v;
}

/// شهرٌ مقفلٌ مخدومٌ من الخادم.
class ServerClosedMonth {
  const ServerClosedMonth(this.money, this.doctorPct);
  final MonthMoney money;
  final num doctorPct;
}

/// يحوّل صفوف شهرٍ واحد من الخادم إلى [MonthMoney]، أو null إن لم يكن مقفلاً
/// سليماً. لا يخمّن: أي نقص ⇒ null.
ServerClosedMonth? serverClosedMonthFromRows(
  List<ClosedMonthRow> rows,
  String month, {
  bool allowLive = false,
}) {
  if (rows.isEmpty) return null;
  bool okSource(ClosedMonthRow r) =>
      r.source == 'closed' || (allowLive && r.source == 'live');
  if (rows.any((r) => r.month != month || !okSource(r) || r.pendingReclose)) {
    return null;
  }
  // يحتاج ordinal العيادة (ord) ضمن الحقول — يأتي من الخادم كما في اللقطات.
  final snapRows = [
    for (final r in rows)
      ServerSnapshotRow(
        clinicKey: r.clinicKey,
        month: r.month,
        calcVersion: kMoneySnapshotCalcVersion,
        fields: r.fields,
        usesFallback: false,
        doctorPct: r.doctorPct,
      ),
  ];
  final parsed = parseMoneySnapshotRows(snapRows, month);
  if (parsed == null) return null;
  return ServerClosedMonth(parsed.money, parsed.doctorPct);
}

/// أشهر سنةٍ كاملة: month → مقفل مخدوم. الأشهر الحيّة/المعلّقة/غير السليمة غائبة.
Map<String, ServerClosedMonth> serverClosedMonthsOfYear(
  List<ClosedMonthRow> rows, {
  bool allowLive = false,
}) {
  final byMonth = <String, List<ClosedMonthRow>>{};
  for (final r in rows) {
    byMonth.putIfAbsent(r.month, () => []).add(r);
  }
  final out = <String, ServerClosedMonth>{};
  for (final e in byMonth.entries) {
    final m = serverClosedMonthFromRows(e.value, e.key, allowLive: allowLive);
    if (m != null) out[e.key] = m;
  }
  return out;
}

/// المطابقة بالسنت: فارغٌ = تطابقٌ تام.
Map<String, String> moneyParityDiff(MonthMoney server, MonthMoney local) =>
    server.diff(local);

/// تقريرٌ سنويٌّ من أشهر مقفلة بالكامل. null إن لم تتوفر الأشهر الاثنا عشر
/// كلُّها (الأحدث الحيّ يبقى على المسار المحلي القديم) — لا خلطَ بين مصدرين
/// داخل السنة الواحدة.
({YearReport report, List<ClinicProfitRow> clinicRows})? serverYearView(
  String year,
  Map<String, ServerClosedMonth> closed, {
  List<ClinicProfitRow> Function(String month)? frozenRowsOf,
  Set<String> confirmedEmpty = const {},
}) {
  final months = <MonthProfitRow>[];
  var rev = 0, doc = 0, clin = 0, exp = 0, lab = 0, ana = 0;
  final acc = <String, List<int>>{};
  for (var i = 0; i < 12; i++) {
    final m = '$year-${'${i + 1}'.padLeft(2, '0')}';
    final c = closed[m];
    // A missing, malformed or pending month is NOT a zero. Only an explicit
    // verified empty marker may contribute zero (including frozen clinics).
    if (c == null && !confirmedEmpty.contains(m)) return null;
    final f = c?.money.main ?? const <String, int>{};
    final r = f['report/grandTotal'] ?? 0;
    final d = f['report/doctorTotal'] ?? 0;
    final cl = f['report/clinicTotal'] ?? 0;
    final lb = f['report/prosLabCost'] ?? 0;
    final ex = f['exp/total'] ?? 0;
    final an = f['yr/analyses'] ?? 0;
    var rv = r, dv = d, cv = cl;
    // عياداتٌ محذوفةٌ مجمّدة (م170): كما في buildHybridYearView تماماً.
    for (final fz in frozenRowsOf?.call(m) ?? const <ClinicProfitRow>[]) {
      rv += toCents(fz.revenue);
      dv += toCents(fz.doctor);
      cv += toCents(fz.clinicShare);
      final a = acc.putIfAbsent(fz.name, () => [0, 0, 0, 0]);
      a[0] += toCents(fz.revenue);
      a[1] += toCents(fz.doctor);
      a[2] += toCents(fz.clinicShare);
      a[3] += toCents(fz.lab);
    }
    for (final k in c?.money.clinics ?? const <ClinicCents>[]) {
      final a = acc.putIfAbsent(k.name, () => [0, 0, 0, 0]);
      a[0] += k.revenue;
      a[1] += k.doctor;
      a[2] += k.clinicShare;
      a[3] += k.lab;
    }
    months.add(
      MonthProfitRow(
        month: m,
        idx: i,
        revenue: fromCents(rv),
        doctor: fromCents(dv),
        clinic: fromCents(cv),
        expenses: fromCents(ex),
        lab: fromCents(lb),
        analyses: fromCents(an),
      ),
    );
    rev += rv;
    doc += dv;
    clin += cv;
    exp += ex;
    lab += lb;
    ana += an;
  }
  final report = YearReport(
    year: year,
    revenue: fromCents(rev),
    doctor: fromCents(doc),
    clinic: fromCents(clin),
    expenses: fromCents(exp),
    lab: fromCents(lab),
    analyses: fromCents(ana),
    months: months,
    complete: true,
  );
  final clinicRows = [
    for (final e in acc.entries)
      if (e.value.any((c) => c != 0))
        ClinicProfitRow(
          e.key,
          fromCents(e.value[0]),
          fromCents(e.value[1]),
          fromCents(e.value[2]),
          fromCents(e.value[3]),
        ),
  ]..sort((a, b) => b.revenue.compareTo(a.revenue));
  return (report: report, clinicRows: clinicRows);
}

/// حالةُ سنةٍ من الخادم.
class ServerYear {
  const ServerYear({
    required this.months,
    this.unclosed = const {},
    this.empty = const {},
    this.gaveUp = false,
  });
  static const none = ServerYear(months: {});

  /// مقفلٌ (أو الشهر الحاليّ حيّاً من الخادم) ⇒ يُعرض بلا إعادة حساب.
  final Map<String, ServerClosedMonth> months;

  /// أشهرٌ ماضيةٌ بياناتُها موجودةٌ وتنتظر الإقفال (طُلب إقفالُها).
  final Set<String> unclosed;

  /// أشهرٌ بلا بيانات مالية أصلاً.
  final Set<String> empty;

  /// استنفدنا مدةَ الانتظار ⇒ المسارُ المحلي القديم (لا حجبَ للأبد).
  final bool gaveUp;

  bool get waitingClose => unclosed.isNotEmpty && !gaveUp;
}

class _ClosePollState {
  int attempts = 0;
  bool requested = false;
}

// One counter per transport/account and requested period, not a process-wide
// map. Disposing a report releases its polling state.
final _closePollStateProvider = Provider.autoDispose
    .family<_ClosePollState, (MoneyCloseTransport, String)>((ref, key) {
      return _ClosePollState();
    });
const int kCloseMaxPolls = 15;
const Duration kClosePollEvery = Duration(seconds: 20);

/// سنةٌ من الخادم. الأشهر الماضية غير المقفلة تُطلَب للإقفال (مرةً واحدة لكل
/// جهاز/شهر على الخادم) ثم تُستطلع كل 20ث حتى تُقفل — بعدها تُقرأ من الفهرس
/// فوراً بلا حساب. أي خطأ ⇒ [ServerYear.none] (المسار القديم).
final serverClosedYearProvider = FutureProvider.autoDispose
    .family<ServerYear, String>((ref, period) async {
      if (!ref.watch(appConfigProvider.select(moneyServerCloseEnabled))) {
        return ServerYear.none;
      }
      final t = ref.watch(moneyCloseTransportProvider);
      if (t == null) return ServerYear.none;
      final poll = ref.watch(_closePollStateProvider((t, period)));
      Timer? timer;
      var disposed = false;
      ref.onDispose(() {
        disposed = true;
        timer?.cancel();
      });
      try {
        // Monthly view must not query or queue all twelve months.
        final rows = period.length == 7
            ? await t.getMonths([period])
            : await t.getYear(period);
        if (disposed) return ServerYear.none;
        final unclosed = {
          for (final r in rows)
            if (r.source == 'unclosed') r.month,
        };
        // Older RPC versions did not check cross-month analysis income dates.
        // Do not trust their unverified empty markers as a definitive zero.
        final empty = {
          for (final r in rows)
            if (r.source == 'empty' &&
                !r.pendingReclose &&
                r.fields['empty_verified'] == true &&
                rows.where((other) => other.month == r.month).length == 1)
              r.month,
        };
        final months = serverClosedMonthsOfYear(rows, allowLive: true);
        if (unclosed.isEmpty) {
          poll.attempts = 0;
          poll.requested = false;
          return ServerYear(months: months, empty: empty);
        }
        poll.attempts++;
        if (poll.attempts > kCloseMaxPolls) {
          return ServerYear(
            months: months,
            unclosed: unclosed,
            empty: empty,
            gaveUp: true,
          );
        }
        if (!poll.requested) {
          try {
            await t.requestClose(unclosed.toList()..sort());
            poll.requested = true;
          } catch (e, st) {
            if (!disposed) recordError(e, st, context: 'requestMoneyClose');
          }
        }
        if (disposed) return ServerYear.none;
        timer = Timer(kClosePollEvery, () {
          if (!disposed) ref.invalidateSelf();
        });
        return ServerYear(months: months, unclosed: unclosed, empty: empty);
      } catch (e, st) {
        if (!disposed) recordError(e, st, context: 'serverClosedYearProvider');
        return ServerYear.none;
      }
    });

/// Explicit retry restarts the bounded poll budget, instead of reusing the
/// exhausted counter. The server's queue remains idempotent.
void retryServerProfit(WidgetRef ref, String period) {
  final t = ref.read(moneyCloseTransportProvider);
  if (t != null) ref.invalidate(_closePollStateProvider((t, period)));
  ref.invalidate(serverClosedYearProvider(period));
}

/// The server result is usable only if every month is present or verified
/// empty and every returned month's rate matches the local rate.
({YearReport report, List<ClinicProfitRow> clinicRows})? completeServerYearView(
  String year,
  ServerYear data,
  num doctorPct, {
  List<ClinicProfitRow> Function(String month)? frozenRowsOf,
}) {
  if (data.waitingClose ||
      data.months.values.any((m) => m.doctorPct != doctorPct)) {
    return null;
  }
  return serverYearView(
    year,
    data.months,
    confirmedEmpty: data.empty,
    frozenRowsOf: frozenRowsOf,
  );
}

/// Do not start a raw history download on a failed report request. A missing
/// summary or unavailable network is not a zero-profit month.
class ServerProfitUnavailable extends StatelessWidget {
  const ServerProfitUnavailable({super.key, required this.onRetry});
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.cloud_off_rounded),
          const SizedBox(height: 12),
          const Text(
            'تعذّر جلب الملخص المالي الموثوق من الخادم',
            key: Key('server-profit-unavailable'),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 8),
          const Text(
            'لن تُعرض أرقام غير مؤكدة ولن تُنزّل سجلات المرضى لحساب الأرباح.',
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: onRetry,
            icon: const Icon(Icons.refresh),
            label: const Text('إعادة تحميل الملخص'),
          ),
        ],
      ),
    ),
  );
}
