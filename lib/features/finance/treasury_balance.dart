import '../../core/money.dart' show fromCents, toCents;

/// Movement for a single period, separate from its opening balance.
/// Transfers between cash and bank must net to zero across both channels.
class TreasuryBalance {
  const TreasuryBalance({required this.cashCents, required this.transferCents});

  factory TreasuryBalance.movement({
    required num clinicCash,
    required num clinicTransfer,
    required num prostheticCash,
    required num prostheticTransfer,
    required num analysisCash,
    required num analysisTransfer,
    required num expenseCash,
    required num expenseTransfer,
  }) => TreasuryBalance(
    cashCents: toCents(clinicCash) + toCents(prostheticCash) +
        toCents(analysisCash) - toCents(expenseCash),
    transferCents: toCents(clinicTransfer) + toCents(prostheticTransfer) +
        toCents(analysisTransfer) - toCents(expenseTransfer),
  );

  final int cashCents, transferCents;
  num get cash => fromCents(cashCents);
  num get transfer => fromCents(transferCents);
  num get total => fromCents(cashCents + transferCents);

  TreasuryBalance close({
    required TreasuryBalance opening,
    int cashToBankCents = 0,
  }) => TreasuryBalance(
    cashCents: opening.cashCents + cashCents - cashToBankCents,
    transferCents: opening.transferCents + transferCents + cashToBankCents,
  );
}
