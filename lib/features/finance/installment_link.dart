import '../../core/money.dart' show toCents;
import '../../core/utils/js_compat.dart' show jsTruthy;
import '../../data/repositories/repositories.dart' show Repositories;
import '../../data/sync/merge/recompute.dart' show recomputeDebts;

bool samePayment(Map a, Map b) =>
    jsTruthy(a['date']) &&
    a['date'] == b['date'] &&
    toCents(a['_fullAmount'] ?? a['amount']) == toCents(b['amount']) &&
    (!jsTruthy(a['payment']) ||
        !jsTruthy(b['payment']) ||
        a['payment'] == b['payment']);

// Prefer a durable link. A legacy match must be unique on BOTH sides.
// A date alone cannot distinguish two payments on the same day.
int matchingInstallment(
  Repositories repos,
  List<dynamic> items,
  Map<String, Object?> row, {
  List<Map<String, Object?>>? receipts,
}) {
  final id = row['id'];
  if (!jsTruthy(id) || !jsTruthy(row['debtId'])) return -1;
  final exact = <int>[], legacy = <int>[];
  for (var i = 0; i < items.length; i++) {
    final x = items[i];
    if (x is! Map || jsTruthy(x['_deleted'])) continue;
    if (x['recordId'] == id) {
      exact.add(i);
    } else if (!jsTruthy(x['recordId']) && samePayment(row, x)) {
      legacy.add(i);
    }
  }
  if (exact.isNotEmpty) {
    if (exact.length != 1) return -1;
    final item = items[exact.single] as Map;
    return toCents(row['_fullAmount'] ?? row['amount']) ==
            toCents(item['amount'])
        ? exact.single
        : -1;
  }
  if (legacy.length != 1) return -1;
  final item = items[legacy.single] as Map;
  final peers = receipts ?? repos.records.getByDebtId('${row['debtId']}');
  if (peers.any(
    (p) =>
        p['id'] != id && jsTruthy(p['isDebtPayment']) && samePayment(p, item),
  )) {
    return -1;
  }
  return legacy.single;
}

bool completeInstallments(Map<String, Object?> debt) =>
    debt['paidAmount'] == null ||
    toCents(debt['paidAmount']) == toCents(recomputeDebts(debt)['paidAmount']);
