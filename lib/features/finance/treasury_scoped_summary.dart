/// The restricted-member treasury is a permission-scoped read-only summary.
/// It deliberately does not reuse the owner master, frozen clinic rows or net
/// cash balance: global expenses have no verified clinic allocation.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/utils/js_compat.dart' show getCurrentDate;
import '../../data/cloud/treasury_summary_transport.dart';
import '../../data/db/local_db.dart';
import '../appointments/appointments_range.dart'
    show apptRangeFetcherProvider, apptPushAckBridgeProvider;
import '../appointments/appointments_tab.dart' show apptRevProvider;
import '../auth/idle_lock.dart' show lockedProvider;
import '../patients/patients_tab.dart' show patientsRevProvider;
import '../staff/staff_gate.dart' show staffAllowed;
import 'finance_screen.dart' show financeRevProvider;
import 'treasury_month_summary.dart';
import 'treasury_tables.dart';

/// QA-only until the additive server RPC is deployed and real member
/// workflows, including readable details, have passed acceptance tests.
final scopedTreasuryRolloutProvider = Provider<bool>((ref) =>
    const bool.fromEnvironment('CLINIC_EXPERIMENTAL_SCOPED_TREASURY'));

/// In sparse QA mode an unavailable scoped summary may not fall back to
/// partial raw rows. Default/legacy replication retains the existing route.
final treasurySparseModeProvider = Provider<bool>((ref) {
  try {
    return ref.watch(sparseReplicationProvider);
  } catch (_) {
    return false;
  }
});

/// Known clinic members use this path even when permission renewal is
/// pending, the network is down, or the scoped RPC is missing. They must never
/// fall back to owner totals or cached owner configuration.
final treasuryClinicScopedModeProvider = Provider<bool>((ref) {
  if (!ref.watch(scopedTreasuryRolloutProvider) && !ref.watch(treasurySparseModeProvider)) return false;
  try {
    final membership=ref.watch(membershipProvider).membership;
    if (membership!=null) {
      return !membership.isOwner && membership.role!='admin';
    }
    // Unresolved cloud membership cannot fall through to the owner view.
    return ref.watch(cloudConfigProvider)!=null;
  } catch (_) {
    try {
      return ref.watch(cloudConfigProvider)!=null;
    } catch (_) {
      // The outer destination gate handles unknown cloud membership; no
      // cloud configuration is expected in standalone/offline tests.
      return false;
    }
  }
});

typedef ScopedTreasuryRequest = ({
  ScopedTreasurySummaryFetchTransport transport,
  String actor,
  String tenant,
  String clinic,
  int membershipEpoch,
  int permissionEpoch,
  LocalDb db,
});

final scopedTreasuryRequestProvider = Provider.autoDispose
    .family<ScopedTreasuryRequest?, String>((ref, month) {
      try {
        if (!ref.watch(scopedTreasuryRolloutProvider)) return null;
        if (!RegExp(r'^\d{4}-(0[1-9]|1[0-2])$').hasMatch(month) ||
            month.compareTo(getCurrentDate().substring(0,7)) > 0) {
          return null;
        }
        final cfg=ref.watch(appConfigProvider)['treasuryServerSummary'];
        if (cfg!=null && cfg!=true) return null;
        if (!ref.watch(onlineProvider) || ref.watch(lockedProvider)) return null;
        final auth=ref.watch(authProvider);
        if (auth is! SignedIn) return null;
        final membership=ref.watch(membershipProvider);
        final m=membership.membership;
        if (m==null || !m.isClinicScoped || !m.active ||
            membership.locked || membership.permissionLeaseExpired ||
            !m.permissions.finance || m.clinics.length!=1 ||
            m.clinics.single.trim().isEmpty || m.tenantId.isEmpty) {
          return null;
        }
        final clinic=m.clinics.single;
        // Honour local staff visibility in addition to the member grant.
        final allowed=ref.watch(clinicsProvider);
        if (allowed.length!=1 || allowed.single!=clinic) return null;
        final fetcher=ref.watch(apptRangeFetcherProvider);
        if (fetcher is! ScopedTreasurySummaryFetchTransport) return null;
        ref.watch(patientsRevProvider);
        ref.watch(financeRevProvider);
        ref.watch(apptRevProvider);
        ref.watch(apptPushAckBridgeProvider);
        final db=ref.watch(reposProvider).db;
        if (db.getOwnerUid()!=auth.user.uid || treasuryPendingWrites(db)) return null;
        return (
          transport:fetcher as ScopedTreasurySummaryFetchTransport,
          actor:auth.user.uid,tenant:m.tenantId,clinic:clinic,
          membershipEpoch:m.epoch,permissionEpoch:m.permissionEpoch,db:db,
        );
      } catch (_) {
        return null;
      }
    });

final scopedTreasuryMonthProvider = FutureProvider.autoDispose
    .family<TreasuryMonthTotals?, String>((ref,month) async {
      final request=ref.watch(scopedTreasuryRequestProvider(month));
      if (request==null) return null;
      ref.watch(patientsRevProvider);
      ref.watch(financeRevProvider);
      ref.watch(apptRevProvider);
      var disposed=false;
      ref.onDispose(()=>disposed=true);
      try {
        final ctx=ref.read(syncContextProvider);
        final payload=await request.transport.fetchScopedTreasuryMonthSummary(month,request.clinic)
            .timeout(const Duration(seconds:8));
        if (disposed || ctx.isStaleEpoch ||
            request.db.getOwnerUid()!=request.actor || treasuryPendingWrites(request.db) ||
            ref.read(scopedTreasuryRequestProvider(month))!=request) {
          return null;
        }
        return TreasuryMonthTotals.parseScoped(payload,month:month,
            actor:request.actor,tenant:request.tenant,clinic:request.clinic);
      } catch (_) {
        return null;
      }
    });

/// Both platforms use the same scope-only view. No raw history is registered,
/// no consolidated net is implied, and an unavailable result isn't shown as 0.
class ScopedTreasurySummaryView extends ConsumerWidget {
  const ScopedTreasurySummaryView({super.key,required this.month});
  final String month;
  @override
  Widget build(BuildContext context,WidgetRef ref) {
    final request=ref.watch(scopedTreasuryRequestProvider(month));
    final remote=request==null ? null : ref.watch(scopedTreasuryMonthProvider(month));
    if (remote?.isLoading==true) return const TreasurySummarySkeleton();
    final totals=remote?.asData?.value;
    if (request==null || totals==null) {
      return Center(
        key:const Key('treasury-scoped-unavailable'),
        child:Padding(
          padding:const EdgeInsets.all(20),
          child:Column(mainAxisSize:MainAxisSize.min,children:[
            const Icon(Icons.cloud_off_rounded),
            const SizedBox(height:12),
            const Text('تعذر التحقق من ملخص العيادة المحددة',textAlign:TextAlign.center),
            const Text('يلزم اتصال وصلاحية مالية لعيادة واحدة وبيانات متزامنة. لا نعرض أرقاماً غير مؤكدة.',textAlign:TextAlign.center),
            TextButton.icon(onPressed:(){
              ref.invalidate(scopedTreasuryRequestProvider(month));
              ref.invalidate(scopedTreasuryMonthProvider(month));
            },icon:const Icon(Icons.refresh),label:const Text('إعادة تحميل')),
          ]),
        ),
      );
    }
    return ListView(
      key:const Key('treasury-scoped-summary'),
      padding:const EdgeInsets.all(12),
      children:[
        TreasuryTotalsTable(
          month:month,
          clinicsCash:totals.amount('clinicCash'),clinicsXfer:totals.amount('clinicXfer'),
          prosCash:totals.amount('prosCash'),prosXfer:totals.amount('prosXfer'),
          analCash:totals.amount('analCash'),analXfer:totals.amount('analXfer'),
          expCash:totals.amount('expCash'),expXfer:totals.amount('expXfer'),
          expTotal:totals.expenseTotal,det:staffAllowed('treasury.details'),
          scopedClinic:request.clinic,
          scopedActor:request.actor,scopedTenant:request.tenant,
          scopedPermissionEpoch:request.permissionEpoch,
        ),
        const SizedBox(height:8),
        const Text('ملخص العيادة فقط: المصروفات المسندة إليها دون المصروفات المشتركة. لا يمثل رصيداً أو صافي ربح، ولا يتضمن تفاصيل سجلات المرضى.',textAlign:TextAlign.center),
      ],
    );
  }
}
