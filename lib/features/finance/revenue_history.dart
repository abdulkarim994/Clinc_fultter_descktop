import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/providers.dart';
import '../../data/sync/context.dart';
import '../../data/sync/pull.dart' show mergePageInBatches;
import '../../data/sync/transport.dart';
import 'treasury_overview.dart';
import '../staff/staff_session.dart' show currentStaffProvider, staffCan;
import 'finance_screen.dart' show financeRevProvider;

final revenueAccessProvider = Provider<bool>((ref) {
  final staff = ref.watch(currentStaffProvider);
  return ref.watch(clinicDestinationAllowedProvider('treasury')) &&
      (staff == null || staffCan(staff, 'treasury.view'));
});

/// Fetch only receipts missing from this device's current working set.
/// Do not mark a month complete and never replace unacknowledged writes.
Future<void> hydrateRevenueHistory(
  SyncContext ctx,
  String owner,
  bool Function() current,
  void Function() changed,
) async {
  final transport = ctx.transport;
  if (transport is! RevenueHistoryTransport) return;
  bool active() =>
      current() && !ctx.isStaleEpoch && ctx.db.getOwnerUid() == owner;
  JsonMap? cursor;
  final seen = <String>{};
  var updated = false;
  try {
    do {
      if (!active()) return;
      if (!ctx.isOnline()) throw StateError('offline');
      final page = await (transport as RevenueHistoryTransport)
          .revenuePage(owner, cursor)
          .timeout(const Duration(seconds: 15));
      if (!active()) return;
      if (page.rows.length > 200 ||
          (page.next != null &&
              (page.rows.isEmpty || page.next!['id'] != page.rows.last.id))) {
        throw const FormatException('Invalid receipt page');
      }
      for (final r in page.rows) {
        if (r.entity != 'records' ||
            r.deleted ||
            r.id.isEmpty ||
            r.serverSeq <= 0 ||
            !seen.add(r.id) ||
            !const [true, 1, '1', 'true'].contains(r.payload['isAnalysis'])) {
          throw const FormatException('Invalid receipt');
        }
      }
      if (page.rows.isEmpty) break;
      final ids = [for (final r in page.rows) r.id];
      final local = {
        for (final entry in ctx.db.query(
          'select id,server_seq,_dirty,_deleted from records where id in (${List.filled(ids.length, '?').join(',')}) and owner_uid=?',
          [...ids, owner],
        ))
          entry['id']: entry,
      };
      final missing = page.rows.where((r) {
        final v = local[r.id];
        return v == null ||
            (v['_dirty'] != 1 &&
                v['_deleted'] != 1 &&
                ((v['server_seq'] as int?) ?? 0) < r.serverSeq);
      }).toList();
      if (missing.isNotEmpty) {
        updated = true;
        await mergePageInBatches(ctx, missing);
      }
      cursor = page.next;
    } while (cursor != null);
  } finally {
    if (updated && active()) changed();
  }
}

final revenueHistoryProvider = FutureProvider.autoDispose<void>((ref) async {
  if (ref.watch(cloudConfigProvider) == null) return;
  ref.watch(onlineProvider);
  final owner = ref.watch(treasurySessionProvider('revenue-registry')).uid;
  if (owner == null) return;
  final ctx = ref.watch(syncContextProvider);
  var alive = true;
  ref.onDispose(() => alive = false);
  await hydrateRevenueHistory(ctx, owner, () => alive, () {
    ref.read(financeRevProvider.notifier).state++;
  });
  // A rapid round trip to settings or a patient must not download the
  // entire history again. Auth, membership and connectivity still invalidate.
  if (alive && !ctx.isStaleEpoch) {
    final link = ref.keepAlive();
    final expiry = Timer(const Duration(minutes: 5), link.close);
    ref.onDispose(expiry.cancel);
  }
}, retry: (_, _) => null);
