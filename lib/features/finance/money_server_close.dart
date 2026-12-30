/// Shared server reads for phone and desktop. Only an explicit empty
/// marker can stand in for a zero month within the returned period.
library;

import '../../app/payment_revision.dart';
import 'financial_changes.dart';
import 'dart:async';
import 'dart:convert';
import '../../data/db/local_db.dart';
import '../../data/rates/rate_snapshot.dart' show resolveDoctorPct;
import '../../data/sync/db_sync.dart' show getMetaValue;
import '../../widgets/app_skeleton.dart';
import '../staff/staff_session.dart' show currentStaffProvider;
import 'package:flutter/material.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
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
  const ServerClosedMonth(this.money, this.doctorPct, {this.live = false});
  final bool live;
  // Closed amounts belong to the rate frozen at close. An explicitly
  // verified empty month has no split to validate against today's rate.
  bool acceptsRate(num current) => !live || doctorPct == current;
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
  if (rows.any((r) => r.month != month || !okSource(r) || r.pendingReclose ||
      r.source != rows.first.source || r.revision != rows.first.revision)) {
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
  return ServerClosedMonth(parsed.money, parsed.doctorPct,
      live: rows.first.source == 'live');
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
      months.add(
        MonthProfitRow(
          month: m,
          idx: i,
          revenue: 0,
          doctor: 0,
          clinic: 0,
          expenses: 0,
          lab: 0,
          analyses: 0,
        ),
      );
      continue;
    }
    final f = c.money.main;
    final r = f['report/grandTotal'] ?? 0;
    final d = f['report/doctorTotal'] ?? 0;
    final cl = f['report/clinicTotal'] ?? 0;
    final lb = f['report/prosLabCost'] ?? 0;
    final ex = f['exp/total'] ?? 0;
    var an = f['yr/analyses'] ?? 0;
    var rv = r, dv = d, cv = cl;
    // عياداتٌ محذوفةٌ مجمّدة (م170): كما في buildHybridYearView تماماً.
    for (final fz in frozenRowsOf?.call(m) ?? const <ClinicProfitRow>[]) {
      rv += toCents(fz.revenue);
      dv += toCents(fz.doctor);
      cv += toCents(fz.clinicShare);
      an += toCents(fz.frozenExtras);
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

/// Compatibility with callers inspecting legacy close status.
class ServerYear {
  const ServerYear({
    required this.months,
    this.unclosed = const {},
    this.empty = const {},
    this.gaveUp = false,
  });
  static const none = ServerYear(months: {});
  final Map<String, ServerClosedMonth> months;
  final Set<String> unclosed, empty;
  final bool gaveUp;
  bool get waitingClose => unclosed.isNotEmpty && !gaveUp;
}

ServerClosedMonth? verifiedMonth(List<ClosedMonthRow> rows, String month) {
  if (rows.length == 1 &&
      rows.single.month == month &&
      rows.single.source == 'empty' &&
      !rows.single.pendingReclose &&
      rows.single.fields['empty_verified'] == true &&
      rows.single.doctorPct != null) {
    return ServerClosedMonth(
      const MonthMoney({'exp/total': 0}, []),
      rows.single.doctorPct!,
    );
  }
  return serverClosedMonthFromRows(rows, month, allowLive: true);
}

/// Cloud summaries stay separate from locally reconstructed snapshots.
class ProfitMonthStore {
  ProfitMonthStore(this.db, this.uid, this.scope);
  final LocalDb db;
  final String uid, scope;
  String _key(String month) => 'profit.v1.${jsonEncode([uid, scope, month])}';

  ({List<ClosedMonthRow> rows, DateTime at})? read(String month) {
    if (db.getOwnerUid() != uid) return null;
    try {
      final raw = getMetaValue(db, _key(month));
      if (raw is! String) return null;
      final data = jsonDecode(raw);
      final rows = [
        for (final r in data['rows'] as List) ClosedMonthRow.fromJson(r),
      ];
      if (verifiedMonth(rows, month) == null) return null;
      return (rows: rows, at: DateTime.parse(data['at']));
    } catch (_) {
      return null;
    }
  }

  void write(Map<String, List<ClosedMonthRow>> batches, DateTime at) {
    if (db.getOwnerUid() != uid) return;
    db.transaction(() {
      for (final entry in batches.entries) {
        if (verifiedMonth(entry.value, entry.key) == null) {
          throw const FormatException('Incomplete monthly summary');
        }
        final encoded = jsonEncode({
          'at': at.toUtc().toIso8601String(),
          'rows': entry.value,
        });
        db.execute(
          'INSERT OR REPLACE INTO sync_meta(key,value,user_id,updated_at) '
          "VALUES(?,?,?,datetime('now'))",
          [_key(entry.key), encoded, uid],
        );
      }
    });
  }
}

typedef ProfitPeriod = ({
  Map<String, ServerClosedMonth> months,
  int pending,
  DateTime? saved,
  bool stale,
});

/// Refresh an open report at the local calendar boundary. The server still
/// decides which accounting periods are eligible to close.
final profitCalendarProvider = Provider.autoDispose<DateTime>((ref) {
  final now = DateTime.now();
  final next = DateTime(now.year, now.month + 1);
  Timer? timer;
  void cancel() => timer?.cancel();
  void schedule() {
    cancel();
    timer = Timer(next.difference(DateTime.now()), ref.invalidateSelf);
  }
  schedule();
  ref.onCancel(cancel);
  ref.onResume(schedule);
  ref.onDispose(cancel);
  return DateTime(now.year, now.month);
});

final profitPeriodProvider = StreamProvider.autoDispose
    .family<ProfitPeriod, String>((ref, period) async* {
      if (!ref.mounted) return;
      final transport = ref.watch(moneyCloseTransportProvider);
      if (transport == null) return;
      final session = ref.watch(authProvider);
      final db = ref.watch(localDbProvider);
      final access = ref.watch(
        membershipProvider.select(
          (v) => (
            v.locked,
            v.permissionLeaseExpired,
            v.membership?.tenantId,
            v.membership?.permissionEpoch,
            v.membership?.isClinicScoped,
            v.membership?.active,
            v.membership?.epoch,
          ),
        ),
      );
      final staff = ref.watch(currentStaffProvider);
      ref.watch(accountEpochProvider);
      final rev = ref.watch(periodMoneyRevision(period));
      final localUnsent = ref.watch(unsentMoneyProvider);
      final rate = ref.watch(appConfigProvider.select((cfg) =>
          resolveDoctorPct(cfg)));
      final online = ref.watch(onlineProvider);
      if (session is! SignedIn ||
          session.user.uid != db.getOwnerUid() ||
          access.$1 ||
          access.$2 ||
          access.$5 == true ||
          access.$6 != true) {
        throw StateError('Invalid finance scope');
      }
      final store = ProfitMonthStore(
        db,
        session.user.uid,
        jsonEncode([
          access.$3,
          access.$4,
          access.$7,
          staff?['id'],
          staff?['role'],
          staff?['perms'],
          kMoneySnapshotCalcVersion,
        ]),
      );
      // A push acknowledgement can arrive without a new local edit.
      // While uploads are outstanding do not certify a live cache revision.
      final monthly = period.length == 7;
      final keys = monthly
          ? [period]
          : [
              for (var i = 1; i <= 12; i++)
                '$period-${i.toString().padLeft(2, '0')}',
            ];
      final cached = {for (final m in keys) m: ?store.read(m)};
      final prior = {
        for (final e in cached.entries)
          e.key: verifiedMonth(e.value.rows, e.key)!,
      };
      if (localUnsent != false) {
        for (final m in keys) {
          _liveRevisions[db]?.remove(store._key(m));
        }
      }
      final complete = cached.length == keys.length;
      final saved = complete
          ? cached.values
                .map((e) => e.at)
                .reduce((a, b) => a.isBefore(b) ? a : b)
          : null;
      if (complete) {
        yield (months: prior, pending: 0, saved: saved, stale: true);
      }
      if (!ref.mounted) return;
      // Upload acknowledgements drive the first meaningful revalidation.
      // Never re-fetch an unchanged server copy before a pending local push.
      if (complete && localUnsent == true && ref.isReload) {
        // Still check for another device's changes if an upload stalls.
        final age = DateTime.now().difference(saved!);
        if (!age.isNegative && age < const Duration(minutes: 2)) {
          final timer = Timer(const Duration(minutes: 2) - age, ref.invalidateSelf);
          ref.onDispose(timer.cancel);
          return;
        }
      }
      if (!online) {
        if (!complete) throw StateError('Offline');
        return;
      }
      void scheduleRefresh() {
        final refresh = Timer(const Duration(minutes: 2), ref.invalidateSelf);
        ref.onDispose(refresh.cancel);
      }

      try {
        var changed = keys;
        if (cached.isNotEmpty) {
          try {
            final versions = await transport.versions(keys);
            if (!ref.mounted) return;
            changed = keys.where((m) {
              final local = cached[m];
              if (local == null) return true;
              final row = local.rows.first;
              if (row.source == 'live' && versions[m] == -1) {
                final age = DateTime.now().difference(local.at);
                return row.doctorPct != rate || age.isNegative ||
                    age >= const Duration(minutes: 2) ||
                    _liveRevisions[db]?[store._key(m)] != rev;
              }
              return row.source == 'empty'
                  ? versions[m] != 0
                  : row.source != 'closed' || versions[m] != row.revision;
            }).toList();
          } on MoneyCloseException catch (e) {
            // Failure to read the version index cannot certify cached totals.
            // Read the requested summaries directly in that case.
            if (e.statusCode != 404 && !e.transient) rethrow;
          }
        }
        for (var attempt = 0; attempt <= 15 && ref.mounted; attempt++) {
          final fetched = changed.isEmpty
              ? <ClosedMonthRow>[]
              : changed.length == 1
              ? await transport.readMonth(changed.single)
              : changed.length == 12
              ? await transport.getYear(period)
              : await transport.getMonths(changed);
          if (!ref.mounted) return;
          if (fetched.any((r) => !changed.contains(r.month))) {
            throw const FormatException();
          }
          final now = DateTime.now();
          final missing = <String>{};
          final pending = <String>{};
          final batches = <String, List<ClosedMonthRow>>{};
          for (final m in changed) {
            final batch = fetched.where((r) => r.month == m).toList();
            if (batch.isEmpty) throw StateError('Missing requested month');
            if (batch.any((r) => r.source == 'unclosed')) missing.add(m);
            if (missing.contains(m) || batch.any((r) => r.pendingReclose)) {
              pending.add(m);
              continue;
            }
            if (verifiedMonth(batch, m) == null) {
              throw StateError('Incomplete profit period');
            }
            batches[m] = batch;
          }
          if (batches.isNotEmpty) {
            store.write(batches, now);
            for (final e in batches.entries) {
              cached[e.key] = (rows: e.value, at: now);
              if (localUnsent == false && e.value.first.source == 'live') {
                (_liveRevisions[db] ??= {})[store._key(e.key)] = rev;
              }
            }
          }
          if (pending.isEmpty) {
            final months = {
              for (final m in keys) m: verifiedMonth(cached[m]!.rows, m)!,
            };
            scheduleRefresh();
            yield (
              months: months,
              pending: 0,
              saved: saved ?? now,
              stale: false,
            );
            return;
          }
          changed = pending.toList()..sort();
          if (attempt == 15 || (missing.isNotEmpty && ref.read(subscriptionReadOnlyProvider))) {
            scheduleRefresh();
            if (!complete) throw StateError('Pending month close');
            yield (
              months: prior,
              pending: pending.length,
              saved: saved,
              stale: true,
            );
            return;
          }
          if (attempt == 0 && missing.isNotEmpty) {
            await transport.requestClose(missing.toList()..sort());
            if (!ref.mounted) return;
          }
          yield (
            months: complete ? prior : <String, ServerClosedMonth>{},
            pending: pending.length,
            saved: saved,
            stale: true,
          );
          if (!ref.mounted) return;
          final wake = Completer<void>();
          final timer = Timer(const Duration(seconds: 20), wake.complete);
          ref.onDispose(() {
            timer.cancel();
            if (!wake.isCompleted) wake.complete();
          });
          await wake.future;
        }
      } on MoneyCloseException catch (e) {
        if (!ref.mounted) return;
        if (!complete || e.forbidden || e.statusCode == 401) rethrow;
        scheduleRefresh();
        yield (months: prior, pending: 0, saved: saved, stale: true);
      }
    }, retry: (_, _) => null);

final _liveRevisions = Expando<Map<String, int>>();

/// Null selects the existing local-only configuration.
Widget? serverProfitBody(
  WidgetRef ref,
  String period,
  num pct,
  Widget Function(Map<String, ServerClosedMonth>) render,
) {
  if (!moneyServerCloseEnabled(ref.watch(appConfigProvider)) ||
      ref.watch(moneyCloseTransportProvider) == null) {
    return null;
  }
  final provider = profitPeriodProvider(period);
  final state = ref.watch(provider);
  final data = state.value;
  if (state.isLoading && (data == null || !state.isRefreshing)) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: AppSkeleton(
        variant: AppSkeletonVariant.tableRow,
        itemCount: period.length == 4 ? 8 : 5,
      ),
    );
  }
  if (!state.hasError && data != null) {
    if (data.pending > 0 && data.months.isEmpty) {
      return Center(
        child: TextButton.icon(
          key: const Key('money-closing-placeholder'),
          onPressed: () => ref.invalidate(provider),
          icon: const Icon(Icons.refresh),
          label: Text('بانتظار إقفال الأشهر المتبقية (${data.pending})، إعادة التحقق'),
        ),
      );
    }
    if (data.months.values.every((m) => m.acceptsRate(pct))) {
      if (!data.stale) {
        return Column(children: [
          const FinancialSourceNote(server: true),
          Expanded(child: render(data.months)),
        ]);
      }
      final date = data.saved?.toLocal().toString().substring(0, 16);
      return Column(
        children: [
          const FinancialSourceNote(server: true),
          TextButton.icon(
            onPressed: () => ref.invalidate(provider),
            icon: const Icon(Icons.refresh),
            label: Text(
              data.pending > 0
                  ? 'جارٍ تحديث الإغلاق · آخر حفظ $date'
                  : 'آخر حفظ $date · تحديث',
            ),
          ),
          Expanded(child: render(data.months)),
        ],
      );
    }
  }
  return Center(
    child: TextButton.icon(
      onPressed: () => ref.invalidate(provider),
      icon: const Icon(Icons.refresh),
      label: Text(data != null && !state.hasError
          ? 'تغيّرت نسبة الطبيب. أعد تحميل الملخص'
          : 'تعذر التحقق من ملخص الأرباح، إعادة تحميل'),
    ),
  );
}
