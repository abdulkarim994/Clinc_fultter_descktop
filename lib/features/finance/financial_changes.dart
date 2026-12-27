import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../data/db/local_db.dart';
import '../../data/sync/db_sync.dart' show pendingWhere;
import 'finance_screen.dart' show financeRevProvider;

/// Account-wide on purpose. A moved or deleted entry can affect an earlier
/// month and a debt can affect payments made on several different dates.
/// Check for existence only, including tombstones, without loading payloads.
bool hasUnsentMoney(LocalDb db) {
  final owner = db.ownerClause();
  for (final table in const ['records', 'prosthetics', 'expenses', 'debts']) {
    if (db.queryFirst(
      'SELECT 1 FROM $table WHERE ${pendingWhere(db, table)}${owner.sql} LIMIT 1',
      owner.params,
    ) != null) {
      return true;
    }
  }
  return false;
}

final unsentMoneyProvider = Provider.autoDispose<bool?>((ref) {
  ref.watch(accountEpochProvider);
  ref.watch(financeRevProvider);
  ref.watch(syncUiProvider.select((s) => (s.syncing, s.pending, s.lastOk)));
  final db = ref.watch(localDbProvider);
  if (db.getOwnerUid() == null) return false;
  try {
    return hasUnsentMoney(db);
  } catch (_) {
    return null;
  }
});

class FinancialSourceNote extends ConsumerWidget {
  const FinancialSourceNote({super.key, required this.server});
  final bool server;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pending = ref.watch(unsentMoneyProvider);
    if (pending == false) return const SizedBox.shrink();
    final label = server ? 'أرقام الخادم' : 'بيانات الجهاز';
    final state = pending == null
        ? 'تعذّر التحقق من التغييرات المحلية'
        : 'توجد تغييرات مالية على الجهاز بانتظار المزامنة';
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Text('$label · $state', textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.bodySmall),
    );
  }
}
