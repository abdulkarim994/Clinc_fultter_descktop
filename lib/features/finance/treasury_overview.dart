import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/providers.dart';
import '../../core/money.dart' show fromCents;
import '../../widgets/app_skeleton.dart';
import '../staff/staff_session.dart' show currentStaffProvider, staffIsAdmin;
import 'finance_screen.dart' show financeRevProvider;

/// Exact integer cents. A missing category must never turn into an implicit zero.
class TreasuryOverview {
  TreasuryOverview._(this._values, this._clinics);
  final Map<String, int> _values, _clinics;
  num amount(String key) => fromCents(_values[key]!);
  num clinic(String key) => fromCents(_clinics[key] ?? 0);
  num get expenses => fromCents(_values['expCash']! + _values['expXfer']!);
  num get analyses => fromCents(_values['analCash']! + _values['analXfer']!);

  factory TreasuryOverview.parse(Object? json, String uid, String month) {
    if (json is! Map ||
        json['actor'] != uid ||
        json['tenant'] != uid ||
        json['version'] != 1 ||
        json['allScope'] != true ||
        json['month'] != month ||
        json['clinics'] is! Map) {
      throw const FormatException('Invalid treasury scope');
    }
    int cents(Object? value) {
      if (value is! int) throw const FormatException('Invalid cents');
      return value;
    }

    return TreasuryOverview._(
      {
        for (final key in const [
          'clinicCash',
          'clinicXfer',
          'prosCash',
          'prosXfer',
          'analCash',
          'analXfer',
          'expCash',
          'expXfer',
        ])
          key: cents(json[key]),
      },
      {
        for (final entry in (json['clinics'] as Map).entries)
          entry.key as String: cents(entry.value),
      },
    );
  }
}

final treasuryMonthProvider = FutureProvider.autoDispose
    .family<TreasuryOverview, String>((ref, month) async {
      final client = ref.watch(moneyCloseTransportProvider)!;
      final account = ref.watch(authProvider);
      final member = ref.watch(membershipProvider);
      final staff = ref.watch(currentStaffProvider);
      ref.watch(accountEpochProvider);
      if (account is! SignedIn ||
          ref.watch(localDbProvider).getOwnerUid() != account.user.uid ||
          !member.isOwner ||
          member.locked ||
          member.permissionLeaseExpired ||
          member.membership?.active != true ||
          (staff != null && !staffIsAdmin(staff))) {
        throw StateError('Treasury scope unavailable');
      }
      ref.watch(financeRevProvider);
      final result = TreasuryOverview.parse(
        await client.treasury(month),
        account.user.uid,
        month,
      );
      // Reuse a verified month for a short return trip. A finance update or
      // identity change invalidates the provider even during this grace period.
      if (ref.mounted) {
        final link = ref.keepAlive();
        final expiry = Timer(const Duration(seconds: 90), link.close);
        ref.onDispose(expiry.cancel);
      }
      return result;
    }, retry: (_, _) => null);

/// Only owners may use the account-wide RPC. The detail pane separately
/// acquires the selected month when opened.
AsyncValue<TreasuryOverview>? treasuryOverview(WidgetRef ref, String month) {
  final member = ref.watch(membershipProvider);
  final staff = ref.watch(currentStaffProvider);
  final now = DateTime.now();
  final current = '${now.year}-${now.month.toString().padLeft(2, "0")}';
  if (month.compareTo(current) >= 0 ||
      ref.watch(moneyCloseTransportProvider) == null ||
      !member.isOwner ||
      member.locked ||
      member.permissionLeaseExpired ||
      (staff != null && !staffIsAdmin(staff)) ||
      !ref.watch(syncContextProvider).isOnline()) {
    return null;
  }
  return ref.watch(treasuryMonthProvider(month));
}

Widget treasuryPending(WidgetRef ref, String month, bool failed) => Center(
  child: failed
      ? TextButton.icon(
          onPressed: () => ref.invalidate(treasuryMonthProvider(month)),
          icon: const Icon(Icons.refresh),
          label: const Text('تعذر التحقق من الخزينة، إعادة تحميل'),
        )
      : const AppSkeleton(variant: AppSkeletonVariant.tableRow, itemCount: 4),
);
