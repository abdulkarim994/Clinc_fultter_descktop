/// Selected-month treasury totals. The server returns only whole minor units.
/// A missing/malformed response is never interpreted as zero.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/money.dart' show fromCents, toCents;
import '../../core/utils/js_compat.dart' show getCurrentDate;
import '../../data/cloud/treasury_summary_transport.dart';
import '../../data/db/local_db.dart';
import '../../data/db/schema_sql.dart' show MigrationFlags;
import '../appointments/appointments_range.dart'
    show apptRangeFetcherProvider, apptPushAckBridgeProvider;
import '../appointments/appointments_tab.dart' show apptRevProvider;
import '../auth/idle_lock.dart' show lockedProvider;
import '../patients/patients_tab.dart' show patientsRevProvider;
import 'analyses_filter.dart' show monthAnalysesTotals;
import 'finance_screen.dart' show financeRevProvider;
import 'treasury_logic.dart';

const treasuryTotalKeys = [
  'clinicCash',
  'clinicXfer',
  'prosCash',
  'prosXfer',
  'analCash',
  'analXfer',
  'expCash',
  'expXfer',
];

class TreasuryMonthTotals {
  TreasuryMonthTotals(Map<String, int> figures, Map<String, int> clinics)
    : cents = Map.unmodifiable(figures),
      clinicCents = Map.unmodifiable(clinics);

  final Map<String, int> cents;
  final Map<String, int> clinicCents;

  num amount(String key) => fromCents(cents[key]!);
  num clinicTotal(String clinic) => fromCents(clinicCents[clinic] ?? 0);
  num get expenseTotal => fromCents(cents['expCash']! + cents['expXfer']!);

  /// Explicit auth identity, tenant and full scope are part of the contract.
  static TreasuryMonthTotals? parse(
    Object? json, {
    required String month,
    required String owner,
  }) {
    if (json is! Map ||
        json['version'] != 1 ||
        json['month'] != month ||
        json['actor'] != owner ||
        json['tenant'] != owner ||
        json['allScope'] != true ||
        json['clinics'] is! Map) {
      return null;
    }
    return _parseAmounts(json);
  }

  /// Restricted member: only the single explicitly granted clinic and its
  /// directly assigned expenses. Owner totals or a scope mismatch are invalid.
  static TreasuryMonthTotals? parseScoped(
    Object? json, {
    required String month,
    required String actor,
    required String tenant,
    required String clinic,
  }) {
    if (json is! Map ||
        json['version'] != 1 ||
        json['month'] != month ||
        json['actor'] != actor ||
        json['tenant'] != tenant ||
        json['allScope'] != false ||
        json['clinic'] != clinic ||
        json['expenseScope'] != 'assigned_only' ||
        json['clinics'] is! Map) {
      return null;
    }
    final parsed = _parseAmounts(json);
    if (parsed == null || parsed.clinicCents.length != 1 ||
        !parsed.clinicCents.containsKey(clinic)) {
      return null;
    }
    final cents = parsed.cents;
    // Bound intermediate sums on native and web; never lose a cent through
    // overflow or large-value cancellation in the scoped display/print.
    var remaining=9007199254740991;
    for(final value in cents.values) {
      if(value.abs()>remaining) return null;
      remaining-=value.abs();
    }
    // Check the claimed clinic gross total against independent categories.
    final gross = cents['clinicCash']! + cents['clinicXfer']! +
        cents['prosCash']! + cents['prosXfer']!;
    if (gross != parsed.clinicCents[clinic]) return null;
    return parsed;
  }

  static TreasuryMonthTotals? _parseAmounts(Map json) {
    // Preserve exact integer precision on both Dart native and web.
    bool valid(Object? n) =>
        n is int && n >= -9007199254740991 && n <= 9007199254740991;
    final figures = <String, int>{};
    for (final key in treasuryTotalKeys) {
      final n = json[key];
      if (!valid(n)) return null;
      figures[key] = n as int;
    }
    final clinic = <String, int>{};
    for (final entry in (json['clinics'] as Map).entries) {
      if (entry.key is! String || !valid(entry.value)) return null;
      clinic[entry.key as String] = entry.value as int;
    }
    return TreasuryMonthTotals(figures, clinic);
  }

  /// Same authoritative local logic used before the summary RPC.
  static TreasuryMonthTotals local({
    required TreasurySlice slice,
    required List<JMap> records,
    required num expenseCash,
    required num expenseXfer,
  }) {
    final t = treasuryTotals(slice);
    final p = prosPaidByMethod(slice.pros, slice.pdPays);
    final a = monthAnalysesTotals(records, month: slice.month);
    final clinics = <String>{
      for (final row in [
        ...slice.recs,
        ...slice.regDebtPays,
        ...slice.pros,
        ...slice.pdPays,
      ])
        if (row['clinic'] is String) row['clinic'] as String,
    };
    return TreasuryMonthTotals(
      {
        'clinicCash': toCents(t.cash),
        'clinicXfer': toCents(t.xfer),
        'prosCash': toCents(p.cash),
        'prosXfer': toCents(p.xfer),
        'analCash': toCents(a.cash),
        'analXfer': toCents(a.transfer),
        'expCash': toCents(expenseCash),
        'expXfer': toCents(expenseXfer),
      },
      {
        for (final clinic in clinics)
          clinic: toCents(
            clinicCash(slice, clinic) +
                clinicXfer(slice, clinic) +
                clinicProsTotalPaid(slice, clinic),
          ),
      },
    );
  }
}

/// Conservative whole-account guard: a debt adjusted today can affect an
/// old receipt. Do not substitute server totals while ANY financial mutation
/// is dirty or queued, even a tombstone or an operation for a different month.
bool treasuryPendingWrites(LocalDb db) {
  try {
    for (final flag in [MigrationFlags.phase1b, MigrationFlags.phase1bRest]) {
      if (db.queryFirst('SELECT 1 FROM metadata WHERE key=?', [flag]) == null) {
        return true;
      }
    }
    const tables = ['records', 'prosthetics', 'debts', 'expenses', 'settings'];
    for (final table in tables) {
      if (db.queryFirst('SELECT 1 FROM $table WHERE _dirty = 1 LIMIT 1') !=
          null) {
        return true;
      }
    }
    return db.queryFirst(
          "SELECT 1 FROM sync_queue WHERE table_name IN ('records','prosthetics','debts','expenses','settings') "
          "AND COALESCE(status,'pending') <> 'done' LIMIT 1",
        ) !=
        null;
  } catch (_) {
    return true;
  }
}

typedef TreasurySummaryRequest = ({
  TreasurySummaryFetchTransport transport,
  String owner,
  LocalDb db,
});

/// Historical owner summaries and the sparse-mode hot month only. Conventional
/// current-month screens retain the existing pending-aware local path. A config flag is an emergency off
/// switch, not an opt-in prerequisite for the verified owner contract.
final treasuryServerRequestProvider = Provider.autoDispose
    .family<TreasurySummaryRequest?, String>((ref, month) {
      try {
        final current=getCurrentDate().substring(0,7);
        if (!RegExp(r'^\d{4}-(0[1-9]|1[0-2])$').hasMatch(month) ||
            month.compareTo(current)>0 ||
            (month==current && !ref.watch(sparseReplicationProvider))) {
          return null;
        }
        final cfg = ref.watch(appConfigProvider)['treasuryServerSummary'];
        if (cfg != null && cfg != true) return null;
        final online = ref.watch(onlineProvider);
        if (!online) return null;
        final fetcher = ref.watch(apptRangeFetcherProvider);
        if (fetcher is! TreasurySummaryFetchTransport) return null;
        final auth = ref.watch(authProvider);
        if (auth is! SignedIn || ref.watch(lockedProvider)) return null;
        final membership = ref.watch(membershipProvider);
        final m = membership.membership;
        if (m == null ||
            !m.isOwner ||
            !m.active ||
            membership.locked ||
            (m.tenantId.isNotEmpty && m.tenantId != auth.user.uid)) {
          return null;
        }
        ref.watch(patientsRevProvider);
        ref.watch(financeRevProvider);
        ref.watch(apptRevProvider);
        ref.watch(apptPushAckBridgeProvider);
        final db = ref.watch(reposProvider).db;
        if (db.getOwnerUid() != auth.user.uid || treasuryPendingWrites(db)) {
          return null;
        }
        return (
          transport: fetcher as TreasurySummaryFetchTransport,
          owner: auth.user.uid,
          db: db,
        );
      } catch (_) {
        return null;
      }
    });

final treasuryServerMonthProvider = FutureProvider.autoDispose
    .family<TreasuryMonthTotals?, String>((ref, month) async {
      final request = ref.watch(treasuryServerRequestProvider(month));
      if (request == null) return null;
      // Remote pushes/pulls and local edits invalidate the selected month only.
      ref.watch(patientsRevProvider);
      ref.watch(financeRevProvider);
      ref.watch(apptRevProvider);
      var disposed = false;
      ref.onDispose(() => disposed = true);
      try {
        final ctx = ref.read(syncContextProvider);
        final payload = await request.transport
            .fetchTreasuryMonthSummary(month)
            .timeout(const Duration(seconds: 8));
        if (disposed ||
            ctx.isStaleEpoch ||
            request.db.getOwnerUid() != request.owner ||
            treasuryPendingWrites(request.db) ||
            ref.read(treasuryServerRequestProvider(month)) != request) {
          return null;
        }
        return TreasuryMonthTotals.parse(
          payload,
          month: month,
          owner: request.owner,
        );
      } catch (_) {
        // Fall back to the explicitly covered raw month. Never expose a transport
        // error or private data in logs.
        return null;
      }
    });

/// Retain approximate row dimensions while the historical summary request
/// completes. No raw month coverage is registered solely by this widget.
class TreasurySummarySkeleton extends StatelessWidget {
  const TreasurySummarySkeleton({super.key});
  @override
  Widget build(BuildContext context) => ListView(
    shrinkWrap: true,
    children: [
      const LinearProgressIndicator(),
      const Padding(
        padding: EdgeInsets.all(8),
        child: Text('جارٍ جلب ملخص الخزينة…', textAlign: TextAlign.center),
      ),
      for (var i = 0; i < 4; i++)
        Container(
          height: 48,
          margin: const EdgeInsets.fromLTRB(14, 4, 14, 4),
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(8),
          ),
        ),
    ],
  );
}

/// No trustworthy aggregate or locally complete data in sparse QA mode.
class SparseTreasuryUnavailable extends ConsumerWidget {
  const SparseTreasuryUnavailable({super.key,required this.month});
  final String month;
  @override
  Widget build(BuildContext context, WidgetRef ref) => Center(
    key:const Key('treasury-sparse-unavailable'),
    child:Padding(
      padding:const EdgeInsets.all(20),
      child:Column(mainAxisSize:MainAxisSize.min,children:[
        const Icon(Icons.cloud_off_rounded),
        const SizedBox(height:12),
        const Text('ملخص الخزينة غير متاح لهذا الشهر',textAlign:TextAlign.center),
        const Text('لن نعرض أرقاماً ناقصة من النسخة المحلية التجريبية.',textAlign:TextAlign.center),
        TextButton.icon(onPressed:(){
          ref.invalidate(treasuryServerRequestProvider(month));
          ref.invalidate(treasuryServerMonthProvider(month));
        },icon:const Icon(Icons.refresh),label:const Text('إعادة تحميل')),
      ]),
    ),
  );
}
