import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';

import '../features/finance/finance_screen.dart' show financeRevProvider;
import '../features/patients/patients_tab.dart' show patientsRevProvider;
import 'data_pulses.dart';
import 'providers.dart' show accountEpochProvider;

/// Only the committed payment path can prove a narrow change. Unknown writes,
/// account switches, sync, reversals and an expired history invalidate broadly.
typedef PaymentScope = ({String clinic, String date, String incomeDate});

class PaymentJournal {
  final _history = <StateProvider<int>, Map<int, PaymentScope>>{};

  void record(StateProvider<int> source, int next, PaymentScope scope) {
    final changes = _history.putIfAbsent(source, () => {});
    if (changes.isNotEmpty && changes.keys.last != next - 1) changes.clear();
    changes[next] = scope;
    if (changes.length > 64) changes.remove(changes.keys.first);
  }

  int lastRelevant(
    StateProvider<int> source,
    int revision,
    bool Function(PaymentScope) affects,
  ) {
    final changes = _history[source];
    while (changes != null && revision > 0) {
      final receipt = changes[revision];
      if (receipt == null || affects(receipt)) break;
      revision--;
    }
    return revision;
  }
}

final paymentJournalProvider = Provider((ref) {
  ref.watch(accountEpochProvider);
  return PaymentJournal();
});

/// Called once after SQLite committed both the installment and its receipt.
/// Never record a name, a patient identifier, or any amount in this journal.
void publishPayment(WidgetRef ref, PaymentScope scope) {
  final journal = ref.read(paymentJournalProvider);
  for (final p in revsForLocalTable('debts')) {
    final counter = ref.read(p.notifier);
    journal.record(p, counter.state + 1, scope);
    counter.state++;
  }
}

int _revision(
  Ref ref,
  StateProvider<int> pulse,
  bool Function(PaymentScope) affects,
) {
  final journal = ref.watch(paymentJournalProvider);
  return ref.watch(
    pulse.select((n) => journal.lastRelevant(pulse, n, affects)),
  );
}

final clinicPatientsRevision = Provider.autoDispose.family<int, String>(
  (ref, clinic) => _revision(
    ref,
    patientsRevProvider,
    (p) => p.clinic.isEmpty || clinic.isEmpty || p.clinic == clinic,
  ),
);

final periodMoneyRevision = Provider.autoDispose.family<int, String>(
  (ref, period) => _revision(
    ref,
    financeRevProvider,
    (p) =>
        p.date.length < 10 ||
        p.incomeDate.length < 10 ||
        p.date.startsWith(period) ||
        p.incomeDate.startsWith(period),
  ),
);

/// An installment creates a receipt without an appointment flag. The separate
/// debt lookup still observes finance changes for patients with appointments.
final appointmentSourceRevision = Provider.autoDispose(
  (ref) => (
    _revision(ref, patientsRevProvider, (_) => false),
    _revision(ref, financeRevProvider, (_) => false),
  ),
);
