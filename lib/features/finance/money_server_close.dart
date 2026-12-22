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

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/error_log.dart' show recordError;
import '../../core/money.dart' show fromCents, toCents;
import '../../data/cloud/money_close_transport.dart';
import '../../data/db/schema_sql.dart' show kMoneySnapshotCalcVersion;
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
  bool lenient = false,
}) {
  final months = <MonthProfitRow>[];
  var rev = 0, doc = 0, clin = 0, exp = 0, lab = 0, ana = 0;
  final acc = <String, List<int>>{};
  for (var i = 0; i < 12; i++) {
    final m = '$year-${'${i + 1}'.padLeft(2, '0')}';
    final c = closed[m];
    if (c == null) {
      // lenient: الخادم أجاب عن كل أشهر السنة وهذا الشهر «فارغ» (لا بيانات مالية)
      // أو لاحق للشهر الحالي ⇒ صفرٌ مؤكَّد لا تخمين.
      if (!lenient) return null;
      months.add(MonthProfitRow(
        month: m,
        idx: i,
        revenue: 0,
        doctor: 0,
        clinic: 0,
        expenses: 0,
        lab: 0,
        analyses: 0,
      ));
      continue;
    }
    final f = c.money.main;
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
    for (final k in c.money.clinics) {
      final a = acc.putIfAbsent(k.name, () => [0, 0, 0, 0]);
      a[0] += k.revenue;
      a[1] += k.doctor;
      a[2] += k.clinicShare;
      a[3] += k.lab;
    }
    months.add(MonthProfitRow(
      month: m,
      idx: i,
      revenue: fromCents(rv),
      doctor: fromCents(dv),
      clinic: fromCents(cv),
      expenses: fromCents(ex),
      lab: fromCents(lb),
      analyses: fromCents(an),
    ));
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

final _closeAttempts = <String, int>{};
const int kCloseMaxPolls = 15;
const Duration kClosePollEvery = Duration(seconds: 20);

/// سنةٌ من الخادم. الأشهر الماضية غير المقفلة تُطلَب للإقفال (مرةً واحدة لكل
/// جهاز/شهر على الخادم) ثم تُستطلع كل 20ث حتى تُقفل — بعدها تُقرأ من الفهرس
/// فوراً بلا حساب. أي خطأ ⇒ [ServerYear.none] (المسار القديم).
final serverClosedYearProvider = FutureProvider.autoDispose
    .family<ServerYear, String>((ref, year) async {
  if (!moneyServerCloseEnabled(ref.watch(appConfigProvider))) {
    return ServerYear.none;
  }
  final t = ref.watch(moneyCloseTransportProvider);
  if (t == null) return ServerYear.none;
  try {
    final rows = await t.getYear(year);
    final unclosed = {
      for (final r in rows)
        if (r.source == 'unclosed') r.month,
    };
    final empty = {
      for (final r in rows)
        if (r.source == 'empty') r.month,
    };
    final months = serverClosedMonthsOfYear(rows, allowLive: true);
    if (unclosed.isEmpty) {
      _closeAttempts.remove(year);
      return ServerYear(months: months, empty: empty);
    }
    final n = (_closeAttempts[year] ?? 0) + 1;
    _closeAttempts[year] = n;
    if (n > kCloseMaxPolls) {
      return ServerYear(months: months, unclosed: unclosed, empty: empty, gaveUp: true);
    }
    if (n == 1) {
      try {
        await t.requestClose(unclosed.toList()..sort());
      } catch (e, st) {
        recordError(e, st, context: 'requestMoneyClose');
      }
    }
    final timer = Timer(kClosePollEvery, ref.invalidateSelf);
    ref.onDispose(timer.cancel);
    return ServerYear(months: months, unclosed: unclosed, empty: empty);
  } catch (e, st) {
    recordError(e, st, context: 'serverClosedYearProvider');
    return ServerYear.none;
  }
});
