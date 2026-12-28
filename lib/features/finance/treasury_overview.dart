import '../../app/payment_revision.dart';
import 'financial_changes.dart';
import '../appointments/appointments_range.dart' show apptRangeFetcherProvider;
import '../../data/sync/money_coverage.dart' show moneyCoverage;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/providers.dart';
import '../../data/cloud/money_close_transport.dart' show MoneyCloseException;
import '../../core/money.dart' show fromCents;
import '../../widgets/app_skeleton.dart';
import '../staff/staff_session.dart' show currentStaffProvider, staffIsAdmin;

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

// Session state is owned by the visible month, not by a refresh request.
// Changing the actor, staff session, permission epoch or month starts empty.
final treasurySessionProvider = Provider.autoDispose
    .family<TreasurySession, String>((ref, month) {
      final uid = ref.watch(
        authProvider.select(
          (state) => state is SignedIn ? state.user.uid : null,
        ),
      );
      final db = ref.watch(localDbProvider);
      ref.watch(accountEpochProvider);
      final staff = ref.watch(currentStaffProvider);
      final scope = ref.watch(
        membershipProvider.select(
          (s) => (
            tenant: s.membership?.tenantId,
            epoch: s.membership?.epoch,
            permissions: s.membership?.permissionEpoch,
            owner: s.isOwner,
            active:
                s.membership?.active == true &&
                !s.locked &&
                !s.revoked &&
                !s.permissionLeaseExpired,
          ),
        ),
      );
      final enabled = ref.watch(
        moneyCloseTransportProvider.select((client) => client != null),
      );
      if (uid == null ||
          !scope.active ||
          !scope.owner ||
          scope.tenant != uid ||
          db.getOwnerUid() != uid ||
          (staff != null && !staffIsAdmin(staff)) ||
          !enabled) {
        return TreasurySession(null);
      }
      return TreasurySession(uid);
    });

class TreasurySession {
  TreasurySession(this.uid);
  final String? uid;
  TreasuryOverview? overview;
  final details = <String, Object>{};
  final revisions = <String, int>{};

  void forget() {
    overview = null;
    details.clear();
    revisions.clear();
  }

  bool canKeep(Object error) {
    if (error is MoneyCloseException &&
        (error.transient ||
            error.code == 'read timeout' ||
            (error.statusCode ?? 0) >= 500)) {
      return true;
    }
    forget();
    return false;
  }
}

final treasuryMonthProvider = FutureProvider.autoDispose
    .family<TreasuryOverview, String>((ref, month) async {
      final session = ref.watch(treasurySessionProvider(month));
      final uid = session.uid;
      if (uid == null) throw const _MissingMonth();
      ref.watch(periodMoneyRevision(month));
      final pending = ref.watch(unsentMoneyProvider);
      if (ref.isReload && pending == true && session.overview != null) {
        return session.overview!;
      }
      final client = ref.watch(moneyCloseTransportProvider)!;
      if (!ref.watch(onlineProvider)) {
        return session.overview ?? (throw const _MissingMonth());
      }
      try {
        final result = TreasuryOverview.parse(
          await client.treasury(month),
          uid,
          month,
        );
        if (ref.mounted) session.overview = result;
        return result;
      } catch (e) {
        if (ref.mounted && session.canKeep(e) && session.overview != null) {
          return session.overview!;
        }
        rethrow;
      }
    }, retry: (_, _) => null);

AsyncValue<TreasuryOverview>? treasuryOverview(WidgetRef ref, String month) {
  final now = DateTime.now();
  final current = '${now.year}-${now.month.toString().padLeft(2, "0")}';
  final pending = ref.watch(initialDataPendingProvider);
  if (month.compareTo(current) >= 0 && !pending) return null;
  if (ref.watch(moneyCloseTransportProvider) == null) return null;
  final session = ref.watch(treasurySessionProvider(month));
  final online = ref.watch(onlineProvider);
  if (session.uid == null || !online) {
    if (session.uid != null && session.overview != null) {
      return AsyncData(session.overview!);
    }
    final member = ref.watch(membershipProvider);
    if (!pending &&
        member.membership?.active == true &&
        !member.locked &&
        !member.revoked &&
        !member.permissionLeaseExpired &&
        moneyCoverage(
          ref.watch(syncContextProvider),
          ref.watch(apptRangeFetcherProvider),
          (first: month, last: month),
        ).covered) {
      return null;
    }
    return AsyncError(const _MissingMonth(), StackTrace.current);
  }
  final request = ref.watch(treasuryMonthProvider(month));
  return session.overview == null ? request : AsyncData(session.overview!);
}

class _MissingMonth {
  const _MissingMonth();
}

Widget treasuryPending(
  WidgetRef ref,
  String month,
  AsyncValue<TreasuryOverview> value,
) {
  if (value.error is _MissingMonth) {
    return const Center(
      child: Text(
        'بيانات هذا الشهر غير مكتملة على الجهاز. يتطلب عرضها اتصالاً وصلاحية الخزينة.',
      ),
    );
  }
  return Center(
    child: value.hasError
        ? TextButton.icon(
            onPressed: () => ref.invalidate(treasuryMonthProvider(month)),
            icon: const Icon(Icons.refresh),
            label: const Text('تعذر التحقق من الخزينة، إعادة تحميل'),
          )
        : const AppSkeleton(variant: AppSkeletonVariant.tableRow, itemCount: 4),
  );
}
